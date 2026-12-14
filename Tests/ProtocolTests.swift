import XCTest
@testable import NinebotDebug

/// 将十六进制文本转为字节|text 十六进制|>字节
private func hex(_ text: String) -> Bytes {
    var out = Bytes(), chars = Array(text.lowercased())
    while chars.count >= 2 { out.append(UInt8(String(chars.prefix(2)),radix:16)!); chars.removeFirst(2) }
    return out
}
/// 将字节转为小写十六进制|value 字节|>文本
private func text(_ value: Bytes) -> String { value.map { String(format:"%02x",$0) }.joined() }

/// 类描述：用上游 Java 实现生成的固定向量核对帧格式与加密。
final class ProtocolTests: XCTestCase {
    func testFrameAndLittleEndian() {
        XCTAssertEqual(text(Wire.frame(Wire.controller,Wire.identity)),"5aa5003e045b00")
        XCTAssertEqual(Wire.le(0x5a01),[0x01,0x5a])
        XCTAssertEqual(Wire.le(-1,4),[0xff,0xff,0xff,0xff])
        let b: Bytes = [0x34,0x12,0xff,0xff,0xff,0x7f]
        XCTAssertEqual(b.getWord(0),0x1234)
        XCTAssertEqual(b.getInt(2),0x7fffffff)
        XCTAssertEqual(Bytes([0xff,0xff,0xff,0xff]).getInt(0),-1)
        XCTAssertEqual(hex("5aa5003e045b0099").payload,[0x99])
    }

    func testFrameBufferJoinsFragmentsAndSkipsNoise() {
        let one = hex("5aa5003e045b00") + Bytes(repeating:0xaa,count:6)
        let two = hex("5aa5023e015b00abcd") + Bytes(repeating:0x11,count:6)
        let stream = [0x00,0x13] + one + two
        for cut in 1..<stream.count {
            var buffer = FrameBuffer()
            let first = buffer.listFrames(Array(stream.prefix(cut)))
            let rest = buffer.listFrames(Array(stream.dropFirst(cut)))
            XCTAssertEqual(first + rest,[one,two],"cut \(cut)")
        }
        var tcp = FrameBuffer()
        XCTAssertEqual(tcp.listFrames(hex("5aa5013e015b0042") + [1,2],extra:Wire.tcpExtra),[hex("5aa5013e015b0042") + [1,2]])
    }

    /// 向量来源：NinebotEncryption2 v2.8.7（.work/Vector.java）
    func testEncryptionMatchesUpstreamVectors() throws {
        var codec = try Encryption2("0WDA0000000000")
        let identity = hex("5aa5003e045b00")
        let initial = try codec.initial(identity)
        XCTAssertEqual(text(initial),"5aa5008a7f10f2000062ff0000")
        XCTAssertEqual(try codec.initial(initial,decode:true),identity)

        try codec.establish(hex("000102030405060708090a0b0c0d0e0f"),hex("101112131415161718191a1b1c1d1e1f"))
        let light = Wire.frame(Wire.dis,Field.command,Field.light.rawValue,[Field.hue] + Light.parking.bytes + Light.running.bytes + [Field.marker])
        XCTAssertEqual(text(light),"5aa5103e0170f1041aff69b400d7ff1887cefaff4fd8a5")
        let wire = try codec.transform(light,513)
        XCTAssertEqual(text(wire),"5aa510e8bdec2b5376424740610f3d0a159c242b7fd05603d74d130201")
        XCTAssertEqual(try codec.transform(wire,513,decode:true),light)
    }

    func testEncryptionRejectsTamperAndBadInput() throws {
        var codec = try Encryption2("NINEBOT_TEST")
        XCTAssertThrowsError(try codec.transform(hex("5aa5003e0170f5"),2),"无会话不得加密")
        try codec.establish(Bytes(repeating:0,count:16),Bytes(repeating:0,count:16))
        let request = hex("5aa5003e0170f5")
        let wire = try codec.transform(request,2)
        XCTAssertEqual(wire.count,request.count+6)
        for i in 3..<(wire.count-2) {
            var bad = wire; bad[i] ^= 1
            XCTAssertThrowsError(try codec.transform(bad,2,decode:true),"byte \(i)")
        }
        XCTAssertThrowsError(try codec.transform(request,65536))
        XCTAssertThrowsError(try Encryption2(""))
        XCTAssertThrowsError(try codec.establish([1],Bytes(repeating:0,count:16)))
        // 广播名超过 16 字节时配对材料取尾部
        XCTAssertEqual(try Encryption2("ABCDEFGHIJKLMNOPQR").pairing,Array("CDEFGHIJKLMNOPQR".utf8))
        XCTAssertEqual(try Encryption2("AB").pairing,Array("AB".utf8) + Bytes(repeating:0,count:14))
    }
}

/// 类描述：对照上游 PowerPeak、Lighting 与 DisplayCap 自测的编码规则。
final class DiagnosticTests: XCTestCase {
    func testLightPackingRoundTrip() throws {
        for mode in 0...4 { for hz in 1...10 {
            let light = Light(mode:mode,first:[1,2,3],second:[4,5,6],hz:hz)
            XCTAssertEqual(try Light.parse(light.bytes),light)
        } }
        XCTAssertThrowsError(try Light.parse([5,0,0,0,0,0,0]))
        XCTAssertThrowsError(try Light.parse([10<<3,0,0,0,0,0,0]))
        XCTAssertThrowsError(try Light.parse([0,0,0]))
        let both = try Light.listLights([Field.hue] + Light.parking.bytes + Light.running.bytes + [Field.marker])
        XCTAssertEqual(both,[.parking,.running])
        XCTAssertThrowsError(try Light.listLights([Field.hue] + Light.parking.bytes + Light.running.bytes + [0]))
    }

    func testPeakRequestsMatchUpstream() {
        XCTAssertEqual(text(Wire.frame(Wire.dis,Field.command,Field.peak.rawValue)),"5aa5003e0170f5")
        let config: Bytes = [Field.peakVersion,0,50] + Light.peak.bytes + [Field.marker]
        XCTAssertEqual(text(Wire.frame(Wire.dis,Field.command,Field.peak.rawValue,config)),"5aa50b3e0170f503003219ff69b400d7ffa5")
        XCTAssertEqual(text(Wire.frame(Wire.dis,Field.command,Field.peak.rawValue,Bytes(repeating:0,count:8))),"5aa5083e0170f50000000000000000")
    }

    /// 生成峰值回复载荷，布局同上游 PowerPeakSelfTest.reply
    private func peak(enabled: Bool, threshold: Int, light: Light, flags: Int, raw: Int, peak: Int, percent: Int, tick: UInt32) -> Bytes {
        [Field.peakVersion,enabled ? 1 : 0,UInt8(threshold)] + light.bytes + [UInt8(flags)] + Wire.le(raw) + Wire.le(peak) + [UInt8(percent)] + Wire.le(Int(tick),4) + [Field.marker]
    }

    func testPeakSampleGrid() throws {
        let pairs = [(-32768,400),(-1,1),(0,0),(0,1),(1,1),(1,3),(1,32767),(2,3),(200,400),(201,400),(399,400),(400,400),(32767,32767)]
        for enabled in [false,true] { for threshold in [0,1,33,50,99,100] { for mode in 0...4 { for (raw,high) in pairs { for tick: UInt32 in [0,0x8000_0000,0xffff_ffff] {
            let light = Light(mode:mode,first:[255,105,180],second:[18,28,38])
            let hit = enabled && raw > 0 && high > 0 && raw*100 > threshold*high
            let flags = 9 | (high > 0 ? 2 : 0) | (hit ? 4 : 0)
            let percent = raw > 0 && high > 0 ? raw*100/high : 0
            let s = try Sample(peak(enabled:enabled,threshold:threshold,light:light,flags:flags,raw:raw,peak:high,percent:percent,tick:tick),rule:true)
            XCTAssertEqual(s.enabled,enabled); XCTAssertEqual(s.threshold,threshold); XCTAssertEqual(s.light,light)
            XCTAssertEqual(s.raw,raw); XCTAssertEqual(s.peak,high > 0 ? high : nil); XCTAssertEqual(s.tick,tick)
            XCTAssertEqual(s.triggered,hit)
            XCTAssertEqual(s.percent,raw >= 0 && high > 0 ? percent : nil)
        } } } } }
    }

    func testPeakSampleRejectsInconsistentData() {
        let valid = peak(enabled:true,threshold:50,light:.peak,flags:15,raw:1,peak:1,percent:100,tick:20)
        XCTAssertNoThrow(try Sample(valid,rule:true))
        for flags in [0,1,2,3,4,7,11] { var bad = valid; bad[10] = UInt8(flags); XCTAssertThrowsError(try Sample(bad,rule:true),"flags \(flags)") }
        XCTAssertThrowsError(try Sample(peak(enabled:false,threshold:50,light:.peak,flags:9,raw:2,peak:1,percent:100,tick:1),rule:true),"raw > peak")
        XCTAssertThrowsError(try Sample(peak(enabled:false,threshold:50,light:.peak,flags:11,raw:1,peak:32768,percent:0,tick:1),rule:true),"peak overflow")
        XCTAssertThrowsError(try Sample(peak(enabled:false,threshold:50,light:.peak,flags:8,raw:1,peak:0,percent:0,tick:1),rule:true),"unread raw")
        XCTAssertThrowsError(try Sample(peak(enabled:false,threshold:50,light:.peak,flags:0,raw:0,peak:0,percent:0,tick:1),rule:true),"cleared tick")
        XCTAssertThrowsError(try Sample(peak(enabled:false,threshold:101,light:.peak,flags:9,raw:0,peak:0,percent:0,tick:1),rule:true),"threshold")
        var mode = valid; mode[3] = 5; XCTAssertThrowsError(try Sample(mode,rule:true),"mode 5")
        var percent = valid; percent[15] = 99; XCTAssertThrowsError(try Sample(percent,rule:true),"percent")
        for length in [0,7,20,22] { XCTAssertThrowsError(try Sample(Array((valid + [0,0]).prefix(length)),rule:true),"length \(length)") }
    }

    func testPowerDiagnosticSample() throws {
        // 版本 1，标志 7：比值、原始值、车速均有效
        let full: Bytes = [Field.legacy,7] + Wire.le(12) + Wire.le(-300) + Wire.le(25) + Wire.le(-1,4) + [Field.marker]
        let s = try Sample(full,rule:false)
        XCTAssertEqual(s.ratio,12); XCTAssertEqual(s.raw,-300); XCTAssertEqual(s.divisor,25); XCTAssertEqual(s.tick,0xffff_ffff)
        let none = try Sample([Field.legacy,0] + Bytes(repeating:0,count:10) + [Field.marker],rule:false)
        XCTAssertNil(none.raw); XCTAssertNil(none.ratio); XCTAssertNil(none.divisor)
        var zeroSpeed = full; zeroSpeed[6] = 0; zeroSpeed[7] = 0
        XCTAssertThrowsError(try Sample(zeroSpeed,rule:false),"比值有效时车速必须为正")
        var lone = full; lone[1] = 1
        XCTAssertThrowsError(try Sample(lone,rule:false))
        var flags = full; flags[1] = 8
        XCTAssertThrowsError(try Sample(flags,rule:false))
    }
}

/// 类描述：核对内置固件目录、车型映射和写入前校验。
final class CatalogTests: XCTestCase {
    private func url(_ name: String) -> URL? { Bundle.main.url(forResource:name,withExtension:nil,subdirectory:"Firmware") }

    func testEveryChoiceIsBundledWithMatchingDigest() throws {
        let catalog = Catalog.shared
        let names = Set(Profile.allCases.flatMap(\.choices).map(\.name))
        XCTAssertEqual(names,Set(catalog.files.keys),"目录与方案引用一致")
        XCTAssertEqual(names.count,31)
        XCTAssertEqual(catalog.files.values.reduce(0) { $0 + $1.size },23_147_104)
        for profile in Profile.allCases { for choice in profile.choices {
            let file = try XCTUnwrap(url(choice.name),choice.name)
            let firmware = try Firmware(file,board:choice.board,bundled:true)
            XCTAssertEqual(firmware.known,choice.name)
            XCTAssertEqual(firmware.data.count,catalog.files[choice.name]?.size)
        } }
        XCTAssertTrue(Set(catalog.removed).isDisjoint(with:catalog.files.values.map(\.sha)))
    }

    func testWrongBoardAndCustomFiles() throws {
        let file = try XCTUnwrap(url(Profile.sharedTFT + ".bin"))
        XCTAssertThrowsError(try Firmware(file,board:.dis)) { XCTAssertEqual($0.localizedDescription,"固件目标板不符") }
        let custom = FileManager.default.temporaryDirectory.appendingPathComponent("custom.bin")
        try Data([1,2,3]).write(to:custom)
        defer { try? FileManager.default.removeItem(at:custom) }
        let firmware = try Firmware(custom,board:.dis)
        XCTAssertNil(firmware.known)
        XCTAssertEqual(firmware.sha,"039058c6f2c0cb492c533b0a4d14ef77cc0f78abccced5287d84a1a2011cfb81")
        XCTAssertThrowsError(try Firmware(custom,board:.dis,bundled:true))
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent("empty.bin")
        try Data().write(to:empty)
        defer { try? FileManager.default.removeItem(at:empty) }
        XCTAssertThrowsError(try Firmware(empty,board:.dis))
    }

    func testAutomaticProfilesAndThirdParty() {
        XCTAssertNil(Profile.automatic["2PDA"],"2PDA 必须手选")
        XCTAssertEqual(Profile.automatic.count,12)
        for code in Profile.automatic.keys { XCTAssertNotNil(Catalog.shared.models[code],code) }
        XCTAssertTrue(Profile.f90.choices.allSatisfy { !$0.original },"F90M 无原厂包")
        XCTAssertEqual(Profile.mk2.choices.map(\.original),[true])
        XCTAssertTrue(Profile.nz.choices.allSatisfy(Profile.nz.thirdParty))
        XCTAssertFalse(Profile.mix.choices.contains(where:Profile.mix.thirdParty))
    }
}
