import Network
import NetworkExtension
import Foundation
import Darwin
import UIKit

/**
 * 类描述：只在本次蓝牙认证期间保留仪表热点资料，不写入日志或磁盘。
 */
struct HotspotDetails: Identifiable {
    /// 每次重新读取都会使上一次核对失效。
    let id = UUID()
    /// 当前蓝牙会话标识。
    let session: UUID
    /// 读取资料时选择的车型。
    let profile: Profile
    /// 仪表热点原始名称。
    let ssid: String
    /// 仪表热点口令，空值代表开放网络。
    let password: String
    /// 由仪表报告的局域网地址。
    let address: String

    /**
     * 方法描述：校验手动连接目标，已知名称不一致时禁止继续。
     * @param current 系统读取到的名称，未获授权时可能为空
     * @param session 当前连接标识
     * @param profile 当前车型
     * @param latest 最近一次读取的热点标识
     * @return 系统是否提供了匹配的热点名称，未提供时须由用户核对
     */
    func validate(current: String?, session: UUID, profile: Profile, latest: UUID?) throws -> Bool {
        guard self.session == session, self.profile == profile, id == latest else {
            throw Fault("车辆、方案或热点已变更，请重新读取热点")
        }
        guard let current else { return false }
        // 无线网络名称按字节区分，不能把外观相同的不同编码当成同一个热点。
        guard current.utf8.elementsEqual(ssid.utf8) else {
            throw Fault("当前 Wi-Fi 不是本车热点，请在「设置 → 无线局域网」重新选择")
        }
        return true
    }
}

/**
 * 类描述：绑定本次操作的加入方式，手动确认不沿用到下一次操作。
 */
enum HotspotJoin {
    case automatic
    case confirmed(HotspotDetails)

    /**
     * 方法描述：手动模式下核对前台状态、蓝牙会话和当前热点。
     * @param radio 当前已认证车辆
     * @return 由系统或用户完成核对的脱敏说明
     */
    @MainActor func verify(_ radio: Radio) async throws -> String {
        guard case .confirmed(let target) = self else { return "热点配置已完成" }
        guard UIApplication.shared.applicationState == .active else { throw Fault("请回到前台后重新核对热点") }
        let current = await NEHotspotNetwork.fetchCurrent()
        try Task.checkCancellation()
        guard radio.ready, UIApplication.shared.applicationState == .active else {
            throw Fault("请保持蓝牙认证和应用前台状态，重新核对热点")
        }
        let matched = try target.validate(current:current?.ssid,session:radio.epoch,profile:radio.profile,latest:radio.manualNetwork?.id)
        return matched ? "系统已核对车机热点" : "系统未提供热点名称，本次由用户手动核对"
    }
}

/// 类描述：连接由仪表临时开启的热点并传输带校验的明文协议帧。
@MainActor final class Hotspot {
    private static let port: Network.NWEndpoint.Port = 16868
    private static let joinSeconds = 45, networkSeconds = 12, connectSeconds = 15
    private static let pollInterval = Duration.milliseconds(250)
    private static let ssid: UInt8 = 0xe3, password: UInt8 = 0xeb, address: UInt8 = 0xef
    private var socket: NWConnection?
    private var pending = Bytes()
    private var incoming = FrameBuffer()
    private var queued = [Bytes]()
    /**
     * 方法描述：识别车机返回的大小端局域网地址，拒绝无效地址，不猜网关。
     * @param ip 地址寄存器的原始数据
     * @return 车机局域网地址
     */
    nonisolated static func parseIP(_ ip: Bytes) throws -> String {
        guard ip.count >= MemoryLayout<in_addr>.size else { throw Fault("车机热点地址不完整") }
        let bytes = Array(ip.prefix(MemoryLayout<in_addr>.size))
        // 车机通常以小端返回；保留按标准网络字节序返回地址的车型。
        let reversed = Array(bytes.reversed())
        let octets = bytes.starts(with:[192,168]) || !isPrivate(reversed) ? bytes : reversed
        guard isPrivate(octets) else { throw Fault("车机未返回有效的局域网地址，请检查仪表热点") }
        return octets.map(String.init).joined(separator:".")
    }

    /**
     * 方法描述：按局域网保留地址段限制连接目标。
     * @param bytes 四字节网络序地址
     * @return 是否属于私有地址段
     */
    private nonisolated static func isPrivate(_ bytes: Bytes) -> Bool {
        bytes.starts(with:[192,168]) || bytes[0] == 10 || (bytes[0] == 172 && (16...31).contains(bytes[1]))
    }

    /**
     * 方法描述：按实际网络掩码确认手机和仪表直连，拒绝自身、网络号和广播地址。
     * @param local 本机网络序地址
     * @param mask 无线接口网络序掩码
     * @param target 车机网络序地址
     * @return 是否可从该接口直达仪表地址
     */
    nonisolated static func matchesNetwork(local: in_addr_t, mask: in_addr_t, target: in_addr_t) -> Bool {
        let network = local & mask
        return mask != 0 && local != target && network == (target & mask) && target != network && target != (network | ~mask)
    }

    /**
     * 方法描述：等待无线接口分配到车机所在网段的地址，不要求热点能上互联网。
     * @param address 已校验的仪表地址
     * @return 已分配到车机网段的本机地址集合
     */
    private func listLocalAddresses(_ address: String) async throws -> Set<in_addr_t> {
        let target = inet_addr(address)
        let deadline = ContinuousClock.now.advanced(by:.seconds(Self.networkSeconds))
        var hasIP = false
        repeat {
            try Task.checkCancellation()
            var candidates = Set<in_addr_t>()
            var head: UnsafeMutablePointer<ifaddrs>?
            guard getifaddrs(&head) == 0 else { throw Fault("无法读取手机的无线网络地址") }
            if let head {
                defer { freeifaddrs(head) }
                for entry in sequence(first:head,next:{ $0.pointee.ifa_next }) {
                    let item = entry.pointee
                    // 无互联网的热点不一定是默认路径；按实际接口地址等待分配，排除蜂窝隧道和回环。
                    guard item.ifa_flags & UInt32(IFF_UP | IFF_BROADCAST) == UInt32(IFF_UP | IFF_BROADCAST),
                          item.ifa_flags & UInt32(IFF_LOOPBACK | IFF_POINTOPOINT) == 0,
                          let ip = item.ifa_addr, ip.pointee.sa_family == AF_INET,
                          let mask = item.ifa_netmask else { continue }
                    let local = ip.withMemoryRebound(to:sockaddr_in.self,capacity:1) { $0.pointee.sin_addr.s_addr }
                    let bits = mask.withMemoryRebound(to:sockaddr_in.self,capacity:1) { $0.pointee.sin_addr.s_addr }
                    hasIP = true
                    if Self.matchesNetwork(local:local,mask:bits,target:target) { candidates.insert(local) }
                }
            }
            if !candidates.isEmpty { return candidates }
            try await Task.sleep(for:Self.pollInterval)
        } while ContinuousClock.now < deadline
        throw Fault(hasIP ? "手机与车机地址 \(address) 不在同一可用网段，请确认仍连接车机热点" : "手机没有取得热点 IPv4 地址，请在无线局域网中确认已加入车机热点并保持连接")
    }

    /**
     * 方法描述：对系统异步操作设置独立的超时和中断提示。
     * @param seconds 最长等待秒数
     * @param stage 操作阶段
     * @param start 发起操作
     * @return 首次成功回调的结果
     */
    private func awaitEvent<T>(_ seconds: Int, _ stage: String, _ start: (AsyncThrowingStream<T,Error>.Continuation) -> Void) async throws -> T {
        let (events,sink) = AsyncThrowingStream<T,Error>.makeStream()
        let timer = Task {
            try await Task.sleep(for:.seconds(seconds))
            sink.finish(throwing:Fault("\(stage)超时（\(seconds) 秒）"))
        }
        defer { timer.cancel(); sink.finish() }
        start(sink)
        var iterator = events.makeAsyncIterator()
        guard let value = try await iterator.next() else { throw Fault("\(stage)时连接中断") }
        return value
    }

    /**
     * 方法描述：提取系统明确报告的权限问题，不把普通网络等待误判为拒绝。
     * @param reason 当前网络路径不可用的原因
     * @return 对应的设置指引，其他情况为空
     */
    nonisolated static func getDenial(_ reason: Network.NWPath.UnsatisfiedReason?) -> String? {
        switch reason {
        case .localNetworkDenied: return "本地网络访问被拒绝，请在「设置 → 隐私与安全性 → 本地网络」允许九号调试"
        case .wifiDenied: return "无线局域网访问被拒绝，请检查九号调试的网络权限"
        default: return nil
        }
    }

    /**
     * 方法描述：从已认证仪表读取热点资料，不发起网络连接。
     * @param radio 已认证的车辆
     * @return 绑定当前车型和连接的热点资料
     */
    static func getDetails(_ radio: Radio) async throws -> HotspotDetails {
        let token = radio.epoch, profile = radio.profile
        let name = try await radio.getRegister(Wire.tft,Self.ssid,16)
        let pass = try await radio.getRegister(Wire.tft,Self.password,8)
        let address = try Self.parseIP(await radio.getRegister(Wire.tft,Self.address,4))
        guard token == radio.epoch, profile == radio.profile, radio.ready else { throw Fault("车型或蓝牙会话已变更") }
        guard let ssid = String(bytes:name.prefix(while:{ $0 != 0 }),encoding:.utf8), !ssid.isEmpty,
              let password = String(bytes:pass.prefix(while:{ $0 != 0 }),encoding:.utf8) else { throw Fault("车机热点参数不完整") }
        return HotspotDetails(session:token,profile:profile,ssid:ssid,password:password,address:address)
    }

    /**
     * 方法描述：仅在自动模式下请求系统加入热点。
     * @param details 当前仪表返回的资料
     * @return 无
     */
    private func joinAutomatically(_ details: HotspotDetails) async throws {
        let ssid = details.ssid, password = details.password
        let config = password.isEmpty ? NEHotspotConfiguration(ssid:ssid) : NEHotspotConfiguration(ssid:ssid,passphrase:password,isWEP:false)
        config.joinOnce = true
        let _: Bool = try await awaitEvent(Self.joinSeconds,"加入车机热点") { sink in
            NEHotspotConfigurationManager.shared.apply(config) { error in
                if let err = error as NSError?, err.domain != NEHotspotConfigurationErrorDomain || err.code != NEHotspotConfigurationError.alreadyAssociated.rawValue {
                    let message = err.domain == NEHotspotConfigurationErrorDomain && err.code == NEHotspotConfigurationError.userDenied.rawValue ? "已取消加入车机热点" : "加入车机热点失败（系统错误 \(err.code)），可在固件页选择「手动连接车机热点」"
                    sink.finish(throwing:Fault(message))
                } else { sink.yield(true) }
            }
        }
    }

    /**
     * 方法描述：按选定方式加入或核对热点，再检查局域网地址并建立车机连接。
     * @param radio 已认证的车辆
     * @param join 本次明确选择的连接方式
     * @param report 仅传递脱敏的连接阶段
     * @return 无
     */
    func connect(_ radio: Radio, join: HotspotJoin, report: (String) -> Void) async throws {
        let token = radio.epoch
        let address: String
        switch join {
        case .automatic:
            report("通过蓝牙读取车机热点参数")
            let details = try await Self.getDetails(radio)
            address = details.address
            report("正在加入车机热点，请允许连接并保留无互联网的 Wi-Fi")
            try await joinAutomatically(details)
        case .confirmed(let details):
            report("正在核对手动加入的车机热点")
            address = details.address
        }
        let verification = try await join.verify(radio)
        guard token == radio.epoch, radio.ready else { throw Fault("蓝牙连接已断开") }
        report("\(verification)，等待手机取得与 \(address) 同网段的地址")
        let addresses = try await listLocalAddresses(address)
        guard token == radio.epoch, radio.ready else { throw Fault("蓝牙连接已断开") }
        let target = "\(address):\(Self.port)"
        report("无线网络就绪，正在连接仪表 TCP \(target)，请允许本地网络访问")
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let params = NWParameters(tls:nil,tcp:tcp)
        // 允许系统选择热点直连路由，建连后核对真实的本地端点，再放行仪表指令。
        let channel = NWConnection(host:Network.NWEndpoint.Host(address),port:Self.port,using:params)
        socket = channel
        defer { channel.stateUpdateHandler = nil; channel.pathUpdateHandler = nil }
        let _: Bool = try await awaitEvent(Self.connectSeconds,"连接车机 TCP \(target)（请检查本地网络权限及 VPN 分流）") { sink in
            channel.pathUpdateHandler = { path in
                if let denial = Self.getDenial(path.unsatisfiedReason) { sink.finish(throwing:Fault(denial)) }
            }
            channel.stateUpdateHandler = { [weak channel] state in
                switch state {
                case .ready:
                    guard let path = channel?.currentPath, path.usesInterfaceType(.wifi),
                          case let .hostPort(.ipv4(local), _) = path.localEndpoint,
                          addresses.contains(local.rawValue.withUnsafeBytes { $0.loadUnaligned(as:in_addr_t.self) }) else {
                        sink.finish(throwing:Fault("实际连接未走车机 Wi-Fi 直连地址，请检查热点和 VPN 分流"))
                        return
                    }
                    sink.yield(true)
                case .failed(let error): sink.finish(throwing:Fault("连接车机 TCP \(target) 失败：\(error)"))
                case .waiting(let error):
                    if let denial = Self.getDenial(channel?.currentPath?.unsatisfiedReason) {
                        sink.finish(throwing:Fault(denial))
                    } else if error == .posix(.ECONNREFUSED) {
                        sink.finish(throwing:Fault("车机拒绝 TCP 连接：\(target)"))
                    }
                case .cancelled: sink.finish()
                default: break
                }
            }
            channel.start(queue:.main)
        }
        guard token == radio.epoch, radio.ready else { throw Fault("蓝牙连接已断开") }
        if case .confirmed = join { _ = try await join.verify(radio) }
        report("车机 TCP \(target) 已连接")
    }

    /**
     * 方法描述：释放本次操作占用的车机网络通道。
     * @return 无
     */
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
            let _: Bool = try await awaitEvent(timeout,"发送仪表数据") { sink in
                socket.send(content:data,completion:.contentProcessed { error in
                    if let error { sink.finish(throwing:error) } else { sink.yield(true) }
                })
            }
        }
        guard reply else { return [] }
        let limit = Date().addingTimeInterval(Double(timeout))
        while Date() < limit {
            if queued.isEmpty {
                let bytes: Data = try await awaitEvent(max(1,Int(ceil(limit.timeIntervalSinceNow))),"等待仪表网络回执") { sink in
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
