import Foundation

/// 类描述：定义灯效、功率和显示控制的协议索引。
enum Field: UInt8 {
    case breath = 0xf0, light, throttle, inputs, power, peak, cap = 0xf7, speed = 0xfe
    static let marker: UInt8 = 0xa5, command: UInt8 = 0x70, reply: UInt8 = 0x71
    static let unlocked = 0x5a01, locked = 0x5a00
    static let hue: UInt8 = 4, peakVersion: UInt8 = 3, legacy: UInt8 = 1, capVersion: UInt8 = 2
}

/// 类描述：将颜色、动画和频率编码为灯效记录。
struct Light: Equatable {
    /// 动画编号
    var mode: Int
    /// 主色三通道
    var first: Bytes
    /// 交替色三通道
    var second: Bytes
    /// 闪烁频率
    var hz = 4
    static let modes = ["常亮","爆闪","呼吸","交替","彩虹"]
    static let parking = Light(mode:2,first:[255,105,180],second:[0,215,255])
    static let running = Light(mode:0,first:[135,206,250],second:[255,79,216])
    static let peak = Light(mode:1,first:parking.first,second:parking.second)
    var bytes: Bytes { [UInt8(mode | ((hz-1)<<3))] + first + second }
    /// 解析并验证一组灯效|b 七字节设置|>可编辑灯效
    static func parse(_ b: Bytes) throws -> Self {
        guard b.count == 7, b[0]&7 <= 4, b[0]>>3 < 10 else { throw Fault("灯效模式或频率无效") }
        return Light(mode:Int(b[0]&7),first:Array(b[1...3]),second:Array(b[4...6]),hz:Int(b[0]>>3)+1)
    }
    /// 验证双区灯效回复|b 载荷|>按停车与行车顺序排列的设置
    static func listLights(_ b: Bytes) throws -> [Light] {
        guard b.count == 16, b.first == Field.hue, b.last == Field.marker else { throw Fault("请确认已安装配套灯效固件") }
        return try [parse(Array(b[1...7])),parse(Array(b[8...14]))]
    }
}

/// 类描述：解析功率采样及功率触发设置。
struct Sample {
    /// 当前值
    var raw: Int?
    /// 车速字段
    var divisor: Int?
    /// 归一化值
    var ratio: Int?
    /// 已学习峰值
    var peak: Int?
    /// 峰值比例
    var percent: Int?
    /// 当前是否已触发
    var triggered = false
    /// 采样时钟
    var tick: UInt32 = 0
    /// 已读取的阈值
    var threshold = 50
    /// 是否启用触发
    var enabled = false
    /// 触发灯效
    var light = Light.peak
    /// 接收时间
    let time = Date()
    /// 解析指定类型的功率反馈|b 设备载荷|rule 是否为峰值读数
    init(_ b: Bytes, rule: Bool) throws {
        let invalid = Fault("功率数据格式或状态无效")
        guard b.count == (rule ? 21 : 13), b[0] == (rule ? Field.peakVersion : Field.legacy), b.last == Field.marker else { throw invalid }
        if !rule {
            let flags = b[1], speed = Int(Int16(truncatingIfNeeded:b.getWord(6)))
            guard flags <= 7, flags&1 == 0 || (flags == 7 && speed > 0) else { throw invalid }
            raw = flags&2 == 0 ? nil : Int(Int16(truncatingIfNeeded:b.getWord(4)))
            divisor = flags&4 == 0 ? nil : speed
            ratio = flags&1 == 0 ? nil : Int(Int16(truncatingIfNeeded:b.getWord(2)))
            tick = UInt32(truncatingIfNeeded:b.getInt(8))
            return
        }
        enabled = b[1] == 1; threshold = Int(b[2]); light = try Light.parse(Array(b[3...9]))
        let flags = b[10], value = Int(Int16(truncatingIfNeeded:b.getWord(11))), high = b.getWord(13)
        tick = UInt32(truncatingIfNeeded:b.getInt(16))
        guard b[1] <= 1, threshold <= 100, flags <= 15, (flags&2 != 0) == (high > 0), high <= 32767, flags&8 != 0 || (flags == 0 && value == 0 && high == 0 && tick == 0), flags&1 != 0 || value == 0, value <= high else { throw invalid }
        triggered = enabled && value > 0 && value*100 > threshold*high
        let actual = value > 0 ? value*100/high : 0
        guard (flags&4 != 0) == triggered, actual == Int(b[15]) else { throw invalid }
        if flags&1 != 0 { raw = value }
        if high > 0 { peak = high; if raw != nil && value >= 0 { percent = actual } }
    }
}

extension Radio {
    /// 查询板卡寄存器|board 目标板|reg 寄存器|length 读取长度|>数据区
    func getRegister(_ board: UInt8, _ reg: UInt8, _ length: UInt8) async throws -> Bytes {
        guard ready else { throw Fault("请先认证") }
        let reply = try await request(Wire.frame(board,Wire.read,reg,[length]),timeout:4) { $0[3] == board && $0[4] == Wire.phone && $0[5] == Wire.readAck && $0[6] == reg }
        return reply.payload
    }
    /// 修改或查询可控速度显示并回读验证|target 新状态，空值表示只读
    func mzSpeed(_ target: Bool?) async throws {
        guard ready, isMZ3 else { throw Fault("请连接 MZ3 30") }
        speed = nil
        let reg = Field.speed.rawValue, token = epoch
        if let target {
            let data = Wire.le(target ? Field.unlocked : Field.locked)
            _ = try await request(Wire.frame(Wire.dis,Wire.write,reg,data)) { f in
                f[3] == Wire.dis && f[4] == Wire.phone && f[5] == Wire.writeAck && (f[6] == reg || f.payload.first == reg || (f.count == 7 && f[6] == 0))
            }
            try await Task.sleep(for:.milliseconds(150))
            guard token == epoch else { throw Fault("连接已切换") }
        }
        let b = try await getRegister(Wire.dis,reg,2)
        guard b.count >= 2 else { throw Fault("速度显示回读不完整") }
        let actual = b.getWord(0) == Field.unlocked
        guard target == nil || actual == target else { throw Fault("速度显示回读不一致，请核对可控显示固件") }
        speed = actual
        note("速度显示已读取")
    }
    /// 交换仪表配置|field 功能索引|data 设置内容或空查询|>匹配的应答载荷
    func config(_ field: Field, _ data: Bytes = []) async throws -> Bytes {
        guard ready, profile == .mix else { throw Fault("请先认证并选择 MZMIX2024") }
        let reply = try await request(Wire.frame(Wire.dis,Field.command,field.rawValue,data)) { $0[3] == Wire.dis && $0[4] == Wire.phone && $0[5] == Field.reply && $0[6] == field.rawValue }
        return reply.payload
    }
    /// 写入前重新读取两组设置，避免覆盖另一区|zone 区域序号|light 新灯效或空查询|>当前灯效
    func getLight(_ zone: Int, setting light: Light? = nil) async throws -> Light {
        var all = try Light.listLights(await config(.light))
        if let light {
            all[zone] = light
            let body = [Field.hue] + all.flatMap(\.bytes) + [Field.marker]
            guard try Light.listLights(await config(.light,body)) == all else { throw Fault("灯效回执不一致") }
        }
        return all[zone]
    }
    /// 读取或切换仪表数字显示上限|target 目标状态|>已验证的实际状态
    func getCap(_ target: Bool? = nil) async throws -> Bool {
        let payload: Bytes = target.map { [Field.capVersion,$0 ? 1 : 0,Field.marker] } ?? []
        let b = try await config(.cap,payload)
        guard b.count == 3, b[0] == Field.capVersion, b[1] <= 1, b[2] == 25, target == nil || target == (b[1] == 1) else { throw Fault("显示修复回执无效") }
        return b[1] == 1
    }
}
