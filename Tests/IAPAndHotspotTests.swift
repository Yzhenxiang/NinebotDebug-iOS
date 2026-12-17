import XCTest
import CryptoKit
import Network
@testable import NinebotDebug

/// 类描述：验证固件升级状态机、热点帧编解码、旧版校准和会话保护。
@MainActor final class IAPAndHotspotTests: XCTestCase {
    /**
     * 方法描述：验证手动核对不能覆盖系统明确返回的热点名称。
     * @return 无
     */
    func testManualNetworkIdentity() throws {
        // 测试方法：核对手动连接的热点与已认证车辆。
        // 测试场景：系统无名称、名称匹配、另一网络，以及外观一致但字节不同的名称。
        let session = UUID()
        let target = HotspotDetails(session:session,profile:.mz3,ssid:"测试é",password:"",address:"192.168.1.1")
        // 断言条件：缺少名称时只标记为人工核对；名称已知时必须字节一致。
        XCTAssertFalse(try target.validate(current:nil,session:session,profile:.mz3,latest:target.id))
        XCTAssertTrue(try target.validate(current:target.ssid,session:session,profile:.mz3,latest:target.id))
        for other in ["另一台仪表","测试e\u{301}","测试é "] {
            XCTAssertThrowsError(try target.validate(current:other,session:session,profile:.mz3,latest:target.id))
        }
    }

    /**
     * 方法描述：验证手动加入所用的资料不会沿用到其他车或连接。
     * @return 无
     */
    func testManualNetworkSessionIsolation() {
        // 测试方法：检查热点资料的会话、车型和读取批次。
        // 测试场景：更换车型、断线、同车重新读取热点，以及未认证时尝试发起测试。
        let radio = Radio()
        radio.profile = .mz3
        let target = HotspotDetails(session:radio.epoch,profile:.mz3,ssid:"模拟热点",password:"模拟口令",address:"192.168.1.1")
        radio.manualNetwork = target
        radio.testHotspot(join:.confirmed(target))
        // 断言条件：未认证时不启动测试，不接受过期确认，断线清除凭据，日志无口令。
        XCTAssertFalse(radio.busy)
        XCTAssertThrowsError(try target.validate(current:nil,session:radio.epoch,profile:.mz3,latest:UUID()))
        radio.profile = .mix
        XCTAssertNil(radio.manualNetwork)
        XCTAssertThrowsError(try target.validate(current:nil,session:radio.epoch,profile:.mix,latest:target.id))
        radio.profile = .mz3
        radio.manualNetwork = target
        radio.close()
        XCTAssertNil(radio.manualNetwork)
        XCTAssertThrowsError(try target.validate(current:target.ssid,session:radio.epoch,profile:.mz3,latest:target.id))
        XCTAssertFalse(radio.logs.joined().contains(target.password))
    }

    private func makeFirmware(_ bytes: Bytes, board: Board) throws -> Firmware {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("test-\(UUID().uuidString).bin")
        try Data(bytes).write(to:url)
        defer { try? FileManager.default.removeItem(at:url) }
        return try Firmware(url,board:board)
    }

    private func ackFrame(_ board: UInt8, status: UInt8 = 0, payload: Bytes = []) -> Bytes {
        [0x5a,0xa5,UInt8(payload.count),board,Wire.phone,Wire.ack,status] + payload
    }

    func testChunkPlanningSectorAlignment() {
        // 224B 高速模式不能跨越 4096B 扇区边界：4096 = 18 * 224 + 64
        let fast = IAP.listChunks(4200,IAP.fast)
        XCTAssertEqual(fast.count,20)
        XCTAssertEqual(fast[17],3808..<4032)
        XCTAssertEqual(fast[18],4032..<4096)
        XCTAssertEqual(fast[19],4096..<4200)
        for range in fast {
            XCTAssertEqual(range.lowerBound / IAP.sector,(range.upperBound - 1) / IAP.sector)
        }
        let standard = IAP.listChunks(300,IAP.unit)
        XCTAssertEqual(standard,[0..<128,128..<256,256..<300])
    }

    func testChecksumMatchesNotSumLittleEndian() {
        let data = Data([1,2,3,4]) // sum = 10, ~10 = -11 = 0xFFFFFFF5
        XCTAssertEqual(IAP.checksum(data),[0xf5,0xff,0xff,0xff])
    }

    func testDisStandardPadsTailAndCompletesReset() async throws {
        let payload = Bytes(repeating:0x42,count:200) // 2 包：128 + 72（尾包补齐至 128）
        let fw = try makeFirmware(payload,board:.dis)
        var sent = [Bytes]()
        var stages = [String]()
        let iap = IAP(file:fw,route:.ble,maximum:180,exchange: { frame, reply, _, _ in
            sent.append(frame)
            if !reply { return [] }
            return self.ackFrame(Wire.dis,status:0)
        },report: { stage, _, _ in stages.append(stage) })
        try await iap.start()

        XCTAssertEqual(sent.map { $0[5] },[Wire.begin,Wire.packet,Wire.packet,Wire.verify,Wire.reset])
        XCTAssertEqual(sent[0].payload,Wire.le(200,4))
        XCTAssertEqual(sent[1].payload.count,128)
        XCTAssertEqual(sent[2].payload.count,128)
        XCTAssertEqual(Array(sent[2].payload.prefix(72)),Bytes(repeating:0x42,count:72))
        XCTAssertEqual(Array(sent[2].payload.dropFirst(72)),Bytes(repeating:0,count:56))
        XCTAssertEqual(sent[3].payload,IAP.checksum(Data(payload)))
        XCTAssertTrue(stages.contains { $0.contains("重启") })
    }

    func testDisFastModeDoesNotPadTail() async throws {
        let payload = Bytes(repeating:0x11,count:250) // 2 包：224 + 26（不补零）
        let fw = try makeFirmware(payload,board:.dis)
        var packetLengths = [Int]()
        let iap = IAP(file:fw,route:.ble,maximum:IAP.fast + Wire.extra,exchange: { frame, reply, _, _ in
            if frame[5] == Wire.packet { packetLengths.append(frame.payload.count) }
            return reply ? self.ackFrame(Wire.dis,status:0) : []
        },report: { _, _, _ in })
        try await iap.start()
        XCTAssertEqual(packetLengths,[224,26])
    }

    func testVerifyFailureNeverSendsReset() async throws {
        let fw = try makeFirmware(Bytes(repeating:0x7a,count:128),board:.dis)
        var sentCommands = [UInt8]()
        let iap = IAP(file:fw,route:.ble,maximum:180,exchange: { frame, reply, _, _ in
            sentCommands.append(frame[5])
            if frame[5] == Wire.verify { return self.ackFrame(Wire.dis,status:2) }
            return reply ? self.ackFrame(Wire.dis,status:0) : []
        },report: { _, _, _ in })
        do {
            try await iap.start()
            XCTFail("校验失败必须抛出错误")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("固件校验失败"))
        }
        XCTAssertEqual(sentCommands,[Wire.begin,Wire.packet,Wire.verify])
        XCTAssertFalse(sentCommands.contains(Wire.reset),"校验失败绝不能发送重启指令")
    }

    func testDeviceRejectionOnBeginAbortsImmediately() async throws {
        let fw = try makeFirmware(Bytes(repeating:0x55,count:64),board:.dis)
        var sentCommands = [UInt8]()
        let iap = IAP(file:fw,route:.ble,maximum:180,exchange: { frame, _, _, _ in
            sentCommands.append(frame[5])
            return self.ackFrame(Wire.dis,status:3)
        },report: { _, _, _ in })
        do {
            try await iap.start()
            XCTFail("设备拒绝准备写入时必须中断")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("准备写入失败"))
        }
        XCTAssertEqual(sentCommands,[Wire.begin])
    }

    func testDisRejectsWifiRoute() async throws {
        let fw = try makeFirmware(Bytes(repeating:0x01,count:64),board:.dis)
        let iap = IAP(file:fw,route:.wifi,maximum:180,exchange: { _, _, _, _ in
            XCTFail("不应发出任何帧")
            return []
        },report: { _, _, _ in })
        do {
            try await iap.start()
            XCTFail("DIS 不允许走 Wi-Fi")
        } catch {
            XCTAssertEqual(error.localizedDescription,"DIS 仅支持蓝牙")
        }
    }

    func testTftWifiWindowResumeRetryAndFallback() async throws {
        // 5 包（640B），窗口设为 0 测试回退至默认 128，但我们先用窗口 2 测试多窗口与重传
        let data = Bytes((0..<640).map { UInt8($0 & 0xff) })
        let fw = try makeFirmware(data,board:.tft)
        var packetIndexes = [UInt8]()
        var didResend = false
        let iap = IAP(file:fw,route:.wifi,maximum:180,exchange: { frame, reply, _, _ in
            switch frame[5] {
            case Wire.begin:
                // payload: [protocolVersion=1, window=2 (LE u16), resume=0 (LE i32)] -> 从包 1 续传
                XCTAssertEqual(frame.payload.count,20)
                return self.ackFrame(Wire.tft,status:0,payload:[1] + Wire.le(2,2) + Wire.le(0,4))
            case Wire.packet:
                packetIndexes.append(frame[6])
                if !reply { return [] }
                // 第一次窗口末请求从包 1 重传（acked = 0）
                if !didResend {
                    didResend = true
                    return self.ackFrame(Wire.tft,status:IAP.resend,payload:Wire.le(0,4))
                }
                return self.ackFrame(Wire.tft,status:0)
            case Wire.verify:
                return self.ackFrame(Wire.tft,status:0)
            default:
                return []
            }
        },report: { _, _, _ in })
        try await iap.start()
        // 续传从包 1 开始（window=2）：包 1 (indexField=1, wait) -> resend(acked=0 -> 回到包 1) -> 包 1(1, wait) -> 包 2(0), 包 3(1, wait) -> 包 4(0, wait)
        XCTAssertEqual(packetIndexes,[1,1,0,1,0])
    }

    func testTftWifiZeroWindowFallsBackToDefault128() async throws {
        let fw = try makeFirmware(Bytes(repeating:0xaa,count:256),board:.tft) // 2 包
        var waits = [Bool]()
        let iap = IAP(file:fw,route:.wifi,maximum:180,exchange: { frame, reply, _, _ in
            if frame[5] == Wire.begin {
                // window=0 应回退至 128，resume=-1 从包 0 开始
                return self.ackFrame(Wire.tft,status:0,payload:[1,0,0] + Wire.le(-1,4))
            }
            if frame[5] == Wire.packet { waits.append(reply) }
            return reply ? self.ackFrame(Wire.tft,status:0) : []
        },report: { _, _, _ in })
        try await iap.start()
        // 窗口回退 128：第 1 包不等待，第 2 包（末包）等待
        XCTAssertEqual(waits,[false,true])
    }

    /**
     * 方法描述：测试热点编解码及地址解析。
     * @return 无
     */
    func testHotspotFrameCodecAndIPParsing() throws {
        // 测试方法：热点帧编解码及地址解析。
        // 场景：正常帧、截断帧、篡改帧和不同字节序的地址。
        // 断言：合法帧可还原，校验失败或错误地址必须中断。
        let plain = Wire.frame(Wire.tft,Wire.verify,0,[1,2,3,4])
        let wire = Hotspot.encode(plain)
        XCTAssertEqual(wire.count,plain.count + 2)
        XCTAssertEqual(try Hotspot.decode(wire),plain)
        var tampered = wire
        tampered[4] ^= 1
        XCTAssertThrowsError(try Hotspot.decode(tampered))
        XCTAssertThrowsError(try Hotspot.decode([0x5a,0xa5,0]))

        XCTAssertEqual(try Hotspot.parseIP([192,168,1,1]),"192.168.1.1")
        XCTAssertEqual(try Hotspot.parseIP([1,1,168,192]),"192.168.1.1")
        XCTAssertEqual(try Hotspot.parseIP([5,1,168,192]),"192.168.1.5")
        XCTAssertEqual(try Hotspot.parseIP([10,0,0,1]),"10.0.0.1")
        XCTAssertEqual(try Hotspot.parseIP([1,2,31,172]),"172.31.2.1")
        XCTAssertThrowsError(try Hotspot.parseIP([0,0,0,0]))
        XCTAssertThrowsError(try Hotspot.parseIP([]))
        XCTAssertThrowsError(try Hotspot.parseIP([8,8,8,8]))
    }

    /**
     * 方法描述：验证热点直连及权限诊断。
     * @return 无
     */
    func testHotspotNetworkAndPermissions() {
        // 测试方法：匹配直连网段和解析网络权限。
        // 场景：非标准子网掩码、错误网段、手机自身、广播地址以及系统权限被拒。
        let local = inet_addr("192.168.1.138"), mask = inet_addr("255.255.255.128")
        // 断言：只允许同网段的单播目标，只有系统明确拒绝才能提示修改权限。
        XCTAssertTrue(Hotspot.matchesNetwork(local:local,mask:mask,target:inet_addr("192.168.1.129")))
        for ip in ["192.168.1.1","192.168.1.138","192.168.1.128","192.168.1.255"] {
            XCTAssertFalse(Hotspot.matchesNetwork(local:local,mask:mask,target:inet_addr(ip)))
        }
        XCTAssertNil(Hotspot.getDenial(.notAvailable))
        XCTAssertTrue(Hotspot.getDenial(.localNetworkDenied)?.contains("本地网络") == true)
        XCTAssertTrue(Hotspot.getDenial(.wifiDenied)?.contains("无线局域网") == true)
    }

    /**
     * 方法描述：使用内置彩蛋包验证蓝牙写入被仪表拒绝后的中断行为。
     * @return 无
     */
    func testMZ330EggBeginStatus11StopsBeforeData() async throws {
        // 测试方法：启动仪表写入并校验准备应答。
        // 场景：蓝牙请求写入真实的 607 彩蛋包，模拟仪表在第一条应答返回状态 11。
        let url = try XCTUnwrap(Bundle.main.url(forResource:"MZ3_30_TFT_v607_egg.bin",withExtension:nil,subdirectory:"Firmware"))
        let file = try Firmware(url,board:.tft,bundled:true)
        var commands = [UInt8](), total = 0
        let iap = IAP(file:file,route:.ble,maximum:180,exchange:{ frame,_,_,_ in
            commands.append(frame[5])
            return self.ackFrame(Wire.tft,status:11)
        },report:{ _,_,count in total = count })
        // 断言：记录准确的准备阶段、状态和总包数，不能发送数据或重启。
        do {
            try await iap.start()
            XCTFail("仪表拒绝时应终止")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("准备写入失败，设备状态 11"))
            XCTAssertTrue(error.localizedDescription.contains("测试车机 Wi-Fi"))
        }
        XCTAssertEqual(total,30401)
        XCTAssertEqual(commands,[Wire.begin])
    }

    func testLegacyCalibrationCodec() throws {
        let cal = Calibration(enabled:true,threshold:60,source:1,color:[255,0,128],low:100,high:4095)
        let bytes = try cal.encode()
        XCTAssertEqual(bytes.count,12)
        let parsed = try Calibration.parse(bytes)
        XCTAssertEqual(parsed.enabled,true)
        XCTAssertEqual(parsed.threshold,60)
        XCTAssertEqual(parsed.source,1)
        XCTAssertEqual(parsed.color,[255,0,128])
        XCTAssertEqual(parsed.low,100)
        XCTAssertEqual(parsed.high,4095)

        // 启用时端点相等必须拒绝
        XCTAssertThrowsError(try Calibration(enabled:true,threshold:50,source:0,color:[1,2,3],low:10,high:10).encode())
        // source == 0 最大值 255
        XCTAssertThrowsError(try Calibration(enabled:false,threshold:50,source:0,color:[1,2,3],low:0,high:256).encode())
        // source 超出 0...2
        XCTAssertThrowsError(try Calibration(enabled:false,threshold:50,source:3,color:[1,2,3],low:0,high:100).encode())
    }

    func testRadioSessionGuardsAndClose() throws {
        let radio = Radio()
        let oldEpoch = radio.epoch
        let fw = try makeFirmware(Bytes(repeating:0x33,count:64),board:.dis)
        // 未认证直接调用 flash 必须被拒绝
        radio.flash(fw,.ble,oldEpoch,.mix)
        XCTAssertNil(radio.transfer)
        XCTAssertTrue(radio.status.contains("请重新确认"))

        // 模拟已认证后连接断开（双确认期间失联）
        radio.ready = true
        radio.serial = "0WDA0000001234"
        radio.close("模拟断线")
        XCTAssertNotEqual(radio.epoch,oldEpoch)
        XCTAssertFalse(radio.ready)
        XCTAssertEqual(radio.serial,"")
        radio.flash(fw,.ble,oldEpoch,.mix)
        XCTAssertNil(radio.transfer)
    }

    func testDisabledBootAnimationsMatchCatalog() {
        XCTAssertEqual(Catalog.shared.removed.count,3)
        for sha in Catalog.shared.removed {
            XCTAssertEqual(sha.count,64)
        }
    }
}
