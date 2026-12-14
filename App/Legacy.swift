import SwiftUI

/// 类描述：保存旧版油门触发灯光的输入校准值。
struct Calibration {
    /// 是否启用触发灯光
    var enabled = false
    /// 触发比例
    var threshold = 50
    /// 输入来源
    var source = 0
    /// 对应灯色
    var color = Light.parking.first
    /// 松开端点读数
    var low = 0
    /// 满量程端点读数
    var high = 0
    static let channels = ["主控手把","本地采样","总线手把","参考电压"]
    /// 检查端点范围和通道位宽|>写入载荷
    func encode() throws -> Bytes {
        let maxValue = source == 0 ? 255 : 65535
        guard (0...2).contains(source), (0...100).contains(threshold), (0...maxValue).contains(low), (0...maxValue).contains(high), !enabled || low != high else { throw Fault("油门灯光来源或端点无效") }
        let header: Bytes = [Field.legacy,enabled ? 1 : 0,UInt8(threshold),UInt8(source)]
        return header + color + Wire.le(low) + Wire.le(high) + [Field.marker]
    }
    /// 回读旧版灯光校准|b 设置字段|>已校验的设置
    static func parse(_ b: Bytes) throws -> Self {
        guard b.count == 12 else { throw Fault("校准数据长度错误") }
        let c = Self(enabled:b[1] == 1,threshold:Int(b[2]),source:Int(b[3]),color:Array(b[4...6]),low:b.getWord(7),high:b.getWord(9))
        guard try c.encode() == b else { throw Fault("校准数据格式无效") }
        return c
    }
}

/// 类描述：单独提供上游旧版灯色和油门通道协议。
struct LegacyScreen: View {
    @EnvironmentObject private var r: Radio
    @State private var breath = Light.parking.first
    @State private var handles = [Light.parking.first,Light.running.first]
    @State private var white = [UInt8(0),UInt8(0)]
    @State private var c = Calibration()
    @State private var inputs = [Int?]()
    @State private var loaded = false
    var body: some View {
        Form {
            Section { Text(r.status) } footer: { Text("仅用于实现相应指令的旧版固件。油门读数用于灯光触发。") }
            Section("P 档呼吸灯") {
                RGBPicker(title:"呼吸灯",bytes:$breath)
                Button("读取颜色") { color([]) }
                Button("应用颜色") { color(breath+[Field.marker]) }
                Button("恢复默认") { color([0,0,0,0]) }
            }
            Section("手把灯条") {
                ForEach(0..<2,id:\.self) { i in
                    RGBPicker(title:"灯条 \(i+1)",bytes:$handles[i])
                    Stepper("第四通道 · \(white[i])",value:$white[i],in:0...255)
                }
                Button("发送两组灯色") {
                    r.run {
                        let token = r.epoch
                        for (i,reg) in [UInt8(142),UInt8(157)].enumerated() {
                            guard r.epoch == token, r.ready else { throw Fault("连接失效") }
                            try await r.send(Wire.frame(Wire.dis,3,reg,handles[i]+[white[i]]))
                            if i == 0 { try await Task.sleep(for:.milliseconds(120)) }
                        }
                        r.note("灯色已发送，该指令无回执")
                    }
                }
            }
            Section("油门输入") {
                Button("读取四路原始值") { r.run {
                    let b = try await r.config(.inputs)
                    guard b.count == 10, b.first == Field.legacy, b[1] <= 15, b.last == Field.marker else { throw Fault("输入数据无效") }
                    let values = [Int(b[2]),b.getWord(3),b.getWord(5),b.getWord(7)]
                    inputs = values.indices.map { b[1] & (1 << $0) != 0 ? values[$0] : nil }
                    r.note("已读取油门输入")
                } }
                ForEach(inputs.indices,id:\.self) { i in LabeledContent(Calibration.channels[i],value:inputs[i].map(String.init) ?? "无效") }
            }
            Section("油门触发灯光") {
                Button("读取设置") { calibration(false,false) }
                if loaded {
                    Picker("来源",selection:Binding(get:{ c.source },set:{ c.source = $0; c.low = 0; c.high = 0; c.enabled = false })) {
                        ForEach(0..<3,id:\.self) { Text(Calibration.channels[$0]).tag($0) }
                    }
                    if inputs.count == 4, let reading = inputs[c.source] {
                        Button("记录为松开端点") { c.low = reading; c.enabled = false }
                        Button("记录为满量程端点") { c.high = reading; c.enabled = false }
                    }
                    Text("松开 \(c.low) · 满量程 \(c.high)")
                    Toggle("启用油门灯效",isOn:$c.enabled).disabled(c.low == c.high)
                    Stepper("阈值 \(c.threshold)%",value:$c.threshold,in:0...100)
                    RGBPicker(title:"触发颜色",bytes:$c.color)
                    Button("应用校准") { calibration(true,false) }
                    Button("重置校准") { calibration(false,true) }
                }
            }
        }.scrollContentBackground(.hidden).background(Theme.background).disabled(!r.usable).navigationTitle("兼容工具")
    }
    /// 发送旧版呼吸灯命令并校验回执|body 指令内容
    private func color(_ body: Bytes) {
        r.run {
            let b = try await r.config(.breath,body)
            guard b.count == 4, b.last == Field.marker, body.isEmpty || (body.last == 0 ? Light.parking.first+[Field.marker] : body) == b else { throw Fault("呼吸灯回复异常") }
            breath = Array(b.prefix(3)); r.note("呼吸灯颜色已确认")
        }
    }
    /// 读取或更新校准值|write 是否写入|reset 是否重置
    private func calibration(_ write: Bool, _ reset: Bool) {
        r.run {
            let data = try write ? c.encode() : (reset ? Bytes(repeating:0,count:12) : [])
            let b = try await r.config(.throttle,data)
            guard !write || data == b else { throw Fault("校准反馈不一致") }
            c = try Calibration.parse(b); loaded = true; r.note("已确认校准参数")
        }
    }
}
