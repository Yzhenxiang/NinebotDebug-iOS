import SwiftUI
import CryptoKit

/// 类描述：记录固件写入阶段与动态剩余时间。
struct Transfer {
    /// 固件名称
    let file: String
    /// 当前阶段
    var stage = "正在准备"
    /// 已确认包数
    var done = 0
    /// 总包数
    var total = 0
    /// 估计秒数
    var remaining: Int?
    /// 是否正在操作
    var running = true
    /// 设备校验是否通过且已发出重启指令
    var success = false
}

/// 类描述：传输模式决定分片和应答规则。
enum Route: String, CaseIterable {
    case ble = "蓝牙", wifi = "Wi-Fi 高速"
}

/// 类描述：独立于传输通道的仪表固件升级过程。
@MainActor struct IAP {
    typealias Exchange = (Bytes, Bool, Int, Int) async throws -> Bytes
    /// 固件快照
    let file: Firmware
    /// 传输方式
    let route: Route
    /// 蓝牙最大载荷
    let maximum: Int
    /// 请求和应答的传输函数
    let exchange: Exchange
    /// 更新进度
    let report: (String,Int,Int) -> Void
    static let unit = 128, fast = 224, sector = 4096, resend: UInt8 = 5
    private static let tftBLERejection: UInt8 = 11
    /// 计算不跨越擦除扇区的分包范围|length 载荷字节数|width 单包上限|>各包字节范围
    static func listChunks(_ length: Int, _ width: Int) -> [Range<Int>] {
        var ranges = [Range<Int>]()
        var offset = 0
        while offset < length {
            let end = offset + min(width,length-offset,sector-offset%sector)
            ranges.append(offset..<end)
            offset = end
        }
        return ranges
    }
    /// 计算校验值|data 完整原始载荷|>按字节累加后取反的小端值
    nonisolated static func checksum(_ data: Data) -> Bytes {
        Wire.le(~data.reduce(0) { $0 + Int($1) },4)
    }
    /**
     * 方法描述：分别记录应答指令和状态，仪表拒绝后立即停止。
     * @param frame 板卡应答
     * @param phase 当前操作阶段
     * @return 无
     */
    private func check(_ frame: Bytes, _ phase: String) throws {
        guard frame.count >= Wire.prefixSize else { throw Fault("\(phase)失败，仪表应答不完整") }
        guard frame[6] == 0 else {
            let command = String(format:"0x%02X",frame[5])
            let code = String(format:"0x%02X",frame[6])
            let hint = file.board == .tft && route == .ble && frame[6] == Self.tftBLERejection
                ? "。请先在固件页测试车机 Wi-Fi，勿反复尝试蓝牙写入。" : ""
            throw Fault("\(file.board.rawValue) \(phase)失败，设备状态 \(frame[6])（\(code)），应答指令 \(command)，已停止\(hint)")
        }
    }
    /// 启动传输并在校验通过后下发重启
    func start() async throws {
        let tft = file.board == .tft, wifi = route == .wifi
        guard !wifi || tft else { throw Fault("DIS 仅支持蓝牙") }
        let board = file.board.address, data = file.data
        let width = !tft && maximum >= Self.fast + Wire.extra ? Self.fast : Self.unit
        let chunks = Self.listChunks(data.count,width), total = chunks.count
        let crc = await Task.detached { Self.checksum(data) }.value
        let begin = Wire.le(data.count,4) + (tft ? Bytes(Insecure.MD5.hash(data:data)) : [])
        report("请求写入 · 每包 \(width) 字节",0,total)
        let response = try await exchange(Wire.frame(board,Wire.begin,0,begin),true,-1,wifi ? 8 : (tft ? 5 : 3))
        try check(response,"准备写入")
        let info = response.payload
        let modern = tft && info.count >= 3
        let rawWindow = modern ? info.getWord(1) : (wifi ? Self.unit : 0)
        let window = wifi && (rawWindow <= 0 || rawWindow > 255) ? Self.unit : rawWindow
        guard window <= 255, !wifi || window > 0 else { throw Fault("无效的应答窗口") }
        let resume = tft && info.count >= 7 ? info.getInt(3) : -1
        var index = resume >= (wifi ? 0 : 1) ? resume+1 : 0
        guard index <= total else { throw Fault("续传位置超出固件长度") }
        var retries = 0, lastConfirmed = index
        let ceiling = wifi ? 5 : 3
        report("正在传输",index,total)
        while index < total {
            try Task.checkCancellation()
            let wait = window == 0 || (index+1)%window == 0 || index+1 == total
            let number = window > 0 ? index%window : (modern ? 0 : index)
            var bytes = Bytes(data[chunks[index]])
            // 只有标准模式的仪表控制器需要补齐尾包。
            if !tft && width == Self.unit { bytes += Bytes(repeating:0,count:width-bytes.count) }
            let minimum = tft ? max(0,index-max(1,window)+1) : -1
            let ack = try await exchange(Wire.frame(board,Wire.packet,UInt8(truncatingIfNeeded:number),bytes),wait,minimum,wifi ? 10 : 5)
            if wait {
                guard ack.count >= Wire.prefixSize else { throw Fault("分包应答被截断") }
                if ack[6] == Self.resend && retries < ceiling {
                    retries += 1
                    if tft && ack.payload.count >= 4 {
                        let acknowledged = ack.payload.getInt(0)
                        guard acknowledged >= -1, acknowledged < index else { throw Fault("设备请求了无效的重传位置") }
                        index = acknowledged+1
                    } else if tft && window > 0 { index = index/window*window }
                    report("设备请求重传 \(retries)/\(ceiling)",index,total)
                    continue
                }
                try check(ack,"第 \(index+1) 包")
                if index+1 > lastConfirmed { retries = 0; lastConfirmed = index+1 }
                report("正在传输",index+1,total)
            }
            index += 1
            if tft && !wifi && index < total { try await Task.sleep(for:.milliseconds(10)) }
        }
        report("等待设备校验",total,total)
        let verified = try await exchange(Wire.frame(board,Wire.verify,0,crc),true,-1,wifi ? 20 : 5)
        try check(verified,"固件校验")
        report("设备校验通过，发送重启指令",total,total)
        _ = try await exchange(Wire.frame(board,Wire.reset),false,-1,3)
        try await Task.sleep(for:.milliseconds(wifi ? 600 : 1500))
    }
}

extension Radio {
    /**
     * 方法描述：同步显示连接阶段并将脱敏结果存入本次车辆诊断。
     * @param message 连接或写入阶段
     * @param failed 是否失败
     * @return 无
     */
    private func recordStage(_ message: String, failed: Bool = false) {
        note(message)
        journal.record(message,result:message,failed:failed)
    }

    /**
     * 方法描述：读取手动连接所需的热点资料，重新读取时清除旧数据。
     * @return 无
     */
    func readManualNetwork() {
        guard usable else { return }
        let token = epoch
        manualNetwork = nil
        run { [self] in
            recordStage("手动连接 · 通过蓝牙读取车机热点")
            do {
                let details = try await Hotspot.getDetails(self)
                guard epoch == token, ready else { return }
                manualNetwork = details
                recordStage("热点资料已读取，请在设置中手动加入车机热点")
            } catch {
                if token == epoch { recordStage("读取车机热点失败：" + error.localizedDescription, failed:true) }
            }
        }
    }

    /**
     * 方法描述：认证后单独测试车机连接，端口连通即释放，不创建写入任务。
     * @param join 仅供这次测试的热点选择
     * @return 无
     */
    func testHotspot(join: HotspotJoin = .automatic) {
        guard usable else { return }
        let token = epoch
        run { [self] in
            let hotspot = Hotspot()
            defer { hotspot.close() }
            do {
                try await hotspot.connect(self,join:join) { stage in
                    if token == epoch { recordStage("Wi-Fi 测试 · " + stage) }
                }
                recordStage("Wi-Fi 测试通过，车机端口可达，未发送写入指令")
            } catch {
                if token == epoch { recordStage("Wi-Fi 测试失败：" + error.localizedDescription,failed:true) }
            }
        }
    }

    /**
     * 方法描述：固定连接、车型和本次热点选择后执行写入。
     * @param file 已确认的固件
     * @param route 用户选择的通道
     * @param token 两次确认时的连接标识
     * @param model 确认时的方案
     * @param join 本次写入的热点选择
     * @return 无
     */
    func flash(_ file: Firmware, _ route: Route, _ token: UUID, _ model: Profile, join: HotspotJoin = .automatic) {
        guard usable, epoch == token, profile == model else { note("连接或方案已变更，请重新确认"); return }
        busy = true
        UIApplication.shared.isIdleTimerDisabled = true
        transfer = Transfer(file:file.name)
        note("\(model.rawValue) · \(route.rawValue) · \(file.board.rawValue) · \(file.name) · \(file.data.count) 字节 · \(file.sha)")
        Task {
            let hotspot = Hotspot()
            defer {
                hotspot.close()
                UIApplication.shared.isIdleTimerDisabled = false
                transfer?.running = false
                busy = false
            }
            do {
                if route == .wifi {
                    try await hotspot.connect(self,join:join) { stage in
                        transfer?.stage = stage
                        if epoch == token { recordStage(stage) }
                    }
                }
                var last = Date.distantPast, start = Date(), baseline = 0
                let iap = IAP(file:file,route:route,maximum:maximum,exchange: { [self] frame, reply, minimum, timeout in
                    guard epoch == token, ready else { throw Fault("写入连接已失效") }
                    if route == .wifi {
                        // 计算固件校验值期间也可能切换网络，首帧前重新检查。
                        if frame[5] == Wire.begin, case .confirmed = join {
                            _ = try await join.verify(self)
                            guard epoch == token, ready, profile == model else { throw Fault("写入连接已失效") }
                        }
                        return try await hotspot.exchange(frame,reply,timeout)
                    }
                    if !reply { try await send(frame); return [] }
                    return try await request(frame,timeout:timeout) { f in
                        guard f[3] == frame[4], f[4] == Wire.phone, (Wire.begin...Wire.ack).contains(f[5]) else { return false }
                        return minimum < 0 || f[6] != 0 || f.count < 11 || f.getInt(7) >= minimum
                    }
                },report: { [self] stage, done, total in
                    let changed = transfer?.stage != stage
                    if changed {
                        if epoch == token { recordStage("\(route.rawValue) · \(file.board.rawValue) · \(stage) · \(done)/\(total) 包") }
                        baseline = done; start = Date()
                    }
                    guard changed || Date().timeIntervalSince(last) >= 0.15 || done == total else { return }
                    last = Date()
                    transfer?.stage = stage; transfer?.done = done; transfer?.total = total
                    transfer?.remaining = done > baseline ? Int(ceil(last.timeIntervalSince(start)*Double(total-done)/Double(done-baseline))) : nil
                })
                try await iap.start()
                transfer?.success = true
                transfer?.stage = "校验通过，已发送重启指令。请等待仪表重启后核对版本。"
            } catch {
                let prefix = transfer?.total == 0 ? "尚未发起写入" : "写入未完成"
                transfer?.stage = "\(prefix)：\(error.localizedDescription)"
            }
            if let transfer, epoch == token { recordStage(transfer.stage,failed:!transfer.success) }
        }
    }
}
