import Network
import NetworkExtension
import Foundation

/// 类描述：连接由仪表临时开启的热点并传输带校验的明文协议帧。
@MainActor final class Hotspot {
    private static let port: Network.NWEndpoint.Port = 16868
    private static let defaultIP = "192.168.1.1"
    private static let ssid: UInt8 = 0xe3, password: UInt8 = 0xeb, address: UInt8 = 0xef
    private var socket: NWConnection?
    private var pending = Bytes()
    private var incoming = FrameBuffer()
    private var queued = [Bytes]()
    /// 解析车机返回的 IPv4 寄存器字节，异常时回退默认网关|ip 寄存器字节|>点分十进制地址
    nonisolated static func parseIP(_ ip: Bytes) -> String {
        guard ip.count >= 4 else { return defaultIP }
        let octets = Array(ip.prefix(4))
        guard octets.contains(where:{ $0 != 0 }) else { return defaultIP }
        return (octets.starts(with:[192,168]) ? octets : Array(octets.reversed())).map(String.init).joined(separator:".")
    }
    /// 限制系统回调等待时间|seconds 超时秒数|start 发起操作|>首个回调的内容
    private func awaitEvent<T>(_ seconds: Int, _ start: (AsyncThrowingStream<T,Error>.Continuation) -> Void) async throws -> T {
        let (events,sink) = AsyncThrowingStream<T,Error>.makeStream()
        let timer = Task { try? await Task.sleep(for:.seconds(seconds)); if !Task.isCancelled { sink.finish(throwing:Fault("车机网络响应超时")) } }
        defer { timer.cancel(); sink.finish() }
        start(sink)
        var iterator = events.makeAsyncIterator()
        guard let value = try await iterator.next() else { throw Fault("车机网络连接已中断") }
        return value
    }
    /// 读取已认证车辆的热点参数并限定传输走无线局域网|radio 当前车辆
    func connect(_ radio: Radio) async throws {
        let name = try await radio.getRegister(Wire.tft,Self.ssid,16)
        let pass = try await radio.getRegister(Wire.tft,Self.password,8)
        let ip = (try? await radio.getRegister(Wire.tft,Self.address,4)) ?? []
        guard let rawSSID = String(bytes:name.prefix(while: { $0 != 0 }),encoding:.utf8),
              let rawPass = String(bytes:pass.prefix(while: { $0 != 0 }),encoding:.utf8) else { throw Fault("车机热点参数不完整") }
        let ssid = rawSSID.trimmingCharacters(in:.whitespacesAndNewlines)
        let password = rawPass.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !ssid.isEmpty else { throw Fault("车机热点参数不完整") }
        let address = Self.parseIP(ip)
        let config = password.isEmpty ? NEHotspotConfiguration(ssid:ssid) : NEHotspotConfiguration(ssid:ssid,passphrase:password,isWEP:false)
        config.joinOnce = true
        let _: Bool = try await awaitEvent(45) { sink in
            NEHotspotConfigurationManager.shared.apply(config) { error in
                if let error, (error as NSError).code != NEHotspotConfigurationError.alreadyAssociated.rawValue { sink.finish(throwing:error) }
                else { sink.yield(true) }
            }
        }
        try await Task.sleep(for:.milliseconds(350))
        var lastError: Error?
        for attempt in 0..<3 {
            let tcp = NWProtocolTCP.Options()
            tcp.noDelay = true
            let params = NWParameters(tls:nil,tcp:tcp)
            params.requiredInterfaceType = .wifi
            let channel = NWConnection(host:Network.NWEndpoint.Host(address),port:Self.port,using:params)
            socket = channel
            do {
                let _: Bool = try await awaitEvent(8) { sink in
                    channel.stateUpdateHandler = { state in
                        switch state {
                        case .ready: sink.yield(true)
                        case .failed(let error): sink.finish(throwing:error)
                        case .cancelled: sink.finish()
                        default: break
                        }
                    }
                    channel.start(queue:.main)
                }
                lastError = nil
                break
            } catch {
                lastError = error
                channel.cancel()
                socket = nil
                if attempt < 2 { try await Task.sleep(for:.milliseconds(400)) }
            }
        }
        if let lastError { throw lastError }
    }
    /// 关闭传输通道
    func close() { socket?.cancel(); socket = nil }
    /// 追加帧校验|plain 原始明文|>可通过网络传输的帧
    nonisolated static func encode(_ plain: Bytes) -> Bytes {
        plain + Wire.le(~plain.dropFirst(2).reduce(0) { $0 + Int($1) })
    }
    /// 校验网络应答并移除校验尾部|data 完整数据|>校验后的帧
    nonisolated static func decode(_ data: Bytes) throws -> Bytes {
        guard data.count >= Wire.tcpExtra, data.starts(with:Wire.header), data.count == Int(data[2])+Wire.tcpExtra, encode(Array(data.dropLast(2))) == data else { throw Fault("车机网络帧校验失败") }
        return Array(data.dropLast(2))
    }
    /// 窗口内每四包提交一次，窗口末读取板端回执|frame 明文帧|reply 是否等待应答|timeout 超时时长|>板卡应答
    func exchange(_ frame: Bytes, _ reply: Bool, _ timeout: Int) async throws -> Bytes {
        guard let socket else { throw Fault("车机网络未就绪") }
        pending += Self.encode(frame)
        if reply || frame[5] != Wire.packet || pending.count >= 4*(IAP.unit+Wire.tcpExtra) {
            let data = Data(pending)
            pending.removeAll(keepingCapacity:true)
            let _: Bool = try await awaitEvent(timeout) { sink in
                socket.send(content:data,completion:.contentProcessed { error in
                    if let error { sink.finish(throwing:error) } else { sink.yield(true) }
                })
            }
        }
        guard reply else { return [] }
        let limit = Date().addingTimeInterval(Double(timeout))
        while Date() < limit {
            if queued.isEmpty {
                let bytes: Data = try await awaitEvent(max(1,Int(ceil(limit.timeIntervalSinceNow)))) { sink in
                    socket.receive(minimumIncompleteLength:1,maximumLength:4096) { data,_,_,error in
                        if let error { sink.finish(throwing:error) }
                        else if let data, !data.isEmpty { sink.yield(data) } else { sink.finish() }
                    }
                }
                queued += incoming.listFrames(Bytes(bytes),extra:Wire.tcpExtra)
            }
            while !queued.isEmpty {
                let f = try Self.decode(queued.removeFirst())
                if f[3] == Wire.tft && f[5] == Wire.ack { return f }
            }
        }
        throw Fault("未收到仪表网络回执")
    }
}
