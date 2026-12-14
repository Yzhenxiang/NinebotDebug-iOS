import SwiftUI

/// 类描述：在系统取色器和仪表三通道颜色之间转换。
struct RGBPicker: View {
    let title: String
    @Binding var bytes: Bytes
    var body: some View {
        ColorPicker(selection:Binding(get:{ Color(.sRGB,red:Double(bytes[0])/255,green:Double(bytes[1])/255,blue:Double(bytes[2])/255) },set:{ color in
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            if UIColor(color).getRed(&red,green:&green,blue:&blue,alpha:&alpha) {
                bytes = [red,green,blue].map { UInt8(clamping:Int(($0*255).rounded())) }
            }
        }),supportsOpacity:false) {
            HStack { Text(title); Spacer(); Text("#"+bytes.map { String(format:"%02X",$0) }.joined()).font(.caption.monospaced()).foregroundStyle(.secondary) }
        }
        DisclosureGroup("精确调整 "+title) {
            ForEach(0..<3,id:\.self) { i in
                Stepper(["红","绿","蓝"][i]+" · \(bytes[i])",value:$bytes[i],in:0...255)
            }
        }
    }
}

/// 类描述：复用五种灯光模式和频率设置。
struct Effects: View {
    @Binding var light: Light
    var body: some View {
        Picker("模式",selection:$light.mode) {
            ForEach(Light.modes.indices,id:\.self) { Text(Light.modes[$0]).tag($0) }
        }.pickerStyle(.segmented).onChange(of:light.mode) {
            if light.mode == 3 && light.second == light.first { light.second = light.first.map { ~$0 } }
        }
        if light.mode == 1 { Stepper("爆闪频率 · \(light.hz) Hz",value:$light.hz,in:1...10) }
        if light.mode != 4 { RGBPicker(title:"主色",bytes:$light.first) }
        if light.mode == 3 { RGBPicker(title:"交替色",bytes:$light.second) }
    }
}

/// 类描述：读取并独立应用停车和行车灯效。
struct LightScreen: View {
    @EnvironmentObject private var r: Radio
    let zone: Int
    @State private var light = Light.parking
    @State private var loaded = false
    var body: some View {
        Form {
            if loaded {
                Section { Effects(light:$light) } footer: { Text(zone == 0 ? "黑色关闭本组灯光。" : "常亮沿用原厂功率变色。动画使用所选颜色。") }
                Section {
                    Button("应用设置") { sync(light) }
                    Button("恢复默认") { sync(zone == 0 ? .parking : .running) }
                } footer: { Text("设置仅本次开机有效。") }
                if zone == 1 { NavigationLink("功率触发灯效") { PowerScreen(rule:true) } }
            }
            Button("重新读取") { sync(nil) }
            Text(r.status).font(.footnote)
        }.scrollContentBackground(.hidden).background(Theme.background).disabled(!r.usable).navigationTitle(zone == 0 ? "P 档灯" : "行车灯").onAppear { if !loaded { sync(nil) } }
    }
    /// 加载或提交单区设置|value 待写设置或空查询
    private func sync(_ value: Light?) {
        r.run {
            r.note(value == nil ? "读取灯效中…" : "等待灯效回执…")
            light = try await r.getLight(zone,setting:value)
            loaded = true; r.note(value == nil ? "已读取灯效" : "设置已确认")
        }
    }
}

/// 类描述：轮询原始功率和本次开机峰值，编辑触发规则。
struct PowerScreen: View {
    @EnvironmentObject private var r: Radio
    @Environment(\.scenePhase) private var phase
    let rule: Bool
    @State private var sample: Sample?
    @State private var polling = true
    @State private var enabled = false
    @State private var threshold = 50
    @State private var light = Light.peak
    @State private var warning = ""
    @State private var submitting = false
    @State private var visible = false
    var body: some View {
        Form {
            Section {
                Text(rule ? "当前 / 本次峰值" : "当前原始值").foregroundStyle(.secondary)
                Text(polling && warning.isEmpty && r.ready ? number(sample?.raw)+(rule ? " / "+number(sample?.peak) : "") : "—").font(.largeTitle.bold().monospacedDigit()).foregroundStyle(Theme.accent)
                if let s = sample {
                    if rule {
                        LabeledContent(s.triggered ? "已触发" : "未触发",value:s.percent.map { "\($0)%" } ?? "—")
                    } else {
                        DisclosureGroup("详细数据") {
                            LabeledContent("车速字段",value:number(s.divisor))
                            LabeledContent("功率 / 车速比值",value:number(s.ratio))
                            LabeledContent("采样时钟",value:String(s.tick))
                        }
                    }
                    Text("上次回执 "+s.time.formatted(date:.omitted,time:.standard)).font(.caption)
                }
                if !warning.isEmpty { Text(warning).foregroundStyle(.orange) }
                Button(!r.ready ? "已断开" : polling ? "暂停读取" : "继续读取") { polling.toggle() }
            } footer: { Text(rule ? "超过本次峰值的设定比例后触发，回落后恢复行车灯设置。" : "原始值未标定为瓦数。回执时间不代表车辆采样时间。") }
            if rule && sample != nil {
                Section("功率动画") {
                    Toggle("启用功率灯效",isOn:$enabled)
                    Stepper("触发阈值 · \(threshold)%",value:$threshold,in:0...100)
                    Effects(light:$light)
                }
                Section {
                    Button("应用设置") { submit(clear:false) }
                    Button("重新学习峰值") { submit(clear:true) }
                    Text(r.status).font(.footnote)
                } footer: { Text("峰值与设置在关机后重置。") }
            }
        }.scrollContentBackground(.hidden).background(Theme.background).disabled(!r.ready || submitting)
        .navigationTitle(rule ? "功率触发灯效" : "功率诊断")
        .onAppear { visible = true }
        .onDisappear { visible = false }
        .task(id:visible && polling && r.ready && phase == .active) {
            while visible && polling && r.ready && phase == .active && !Task.isCancelled {
                if r.usable && !submitting { refresh() }
                try? await Task.sleep(for:.milliseconds(500))
            }
        }
    }
    /// 格式化无效采样|value 可选数值|>展示文字
    private func number(_ value: Int?) -> String { value.map(String.init) ?? "—" }
    /// 仅首次获取参数时初始化草稿，避免轮询覆盖编辑
    private func refresh() {
        r.run {
            do {
                let s = try Sample(await r.config(rule ? .peak : .power),rule:rule)
                if sample == nil { enabled = s.enabled; threshold = s.threshold; light = s.light }
                sample = s; warning = ""
            } catch { warning = error.localizedDescription; polling = false }
        }
    }
    /// 等待本次采样结束后独占通道提交规则|clear 是否仅重新学习峰值
    private func submit(clear: Bool) {
        submitting = true
        let token = r.epoch
        Task {
            while r.busy && visible && r.ready { try? await Task.sleep(for:.milliseconds(50)) }
            guard visible, token == r.epoch, r.usable else { submitting = false; return }
            r.run {
                defer { submitting = false }
                let config: Bytes = [Field.peakVersion,enabled ? 1 : 0,UInt8(threshold)] + light.bytes + [Field.marker]
                let s = try Sample(await r.config(.peak,clear ? Bytes(repeating:0,count:8) : config),rule:true)
                guard clear || (s.enabled == enabled && s.threshold == threshold && s.light == light) else { throw Fault("功率灯效回执不一致") }
                sample = s; warning = ""; r.note(clear ? "已请求重新学习峰值" : "功率灯效设置已确认")
            }
        }
    }
}
