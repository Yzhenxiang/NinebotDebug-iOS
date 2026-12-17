import SwiftUI

/// 类描述：管理应用全局连接和公告状态。
@main struct Ninebot: App {
    @StateObject private var radio = Radio()
    @StateObject private var updates = Updates()
    var body: some Scene {
        WindowGroup {
            Dashboard().environmentObject(radio).environmentObject(updates)
                .preferredColorScheme(.light).tint(Theme.accent)
        }
    }
}

/// 类描述：协调启动确认和三个独立导航栈。
struct Dashboard: View {
    @EnvironmentObject private var radio: Radio
    @EnvironmentObject private var updates: Updates
    @State private var accepted = false
    @State private var stopped = false
    var body: some View {
        Group {
            if !accepted {
                ScrollView {
                    VStack(alignment:.leading,spacing:22) {
                        Theme.badge(78)
                        Text("九号调试").font(.largeTitle.bold()).foregroundStyle(Theme.ink)
                        Text(stopped ? "已退出调试" : "免责声明").font(.title2.bold())
                        if stopped {
                            Text("调试功能已关闭。你可以返回主屏幕，或重新阅读说明。")
                            Button("重新阅读") { stopped = false }
                        } else {
                            Text("本工具用于个人设备调试与维护。写入前请确认车型、仪表和固件匹配。误刷可能导致仪表或车辆不可用、失去保修，后果由使用者承担。")
                            Text("第三方固件请自行核验来源与完整性。写入时请停车，保持车辆供电，并让应用保持在前台。")
                            Text("本工具免费。倒卖和任何收费与开发者无关，请勿付费获取。") .foregroundStyle(.secondary)
                            Button { accepted = true } label: { Text("我已知晓并继续").frame(maxWidth:.infinity) }.buttonStyle(.borderedProminent).controlSize(.large).foregroundStyle(.white)
                            Button("退出调试") { stopped = true }.frame(maxWidth:.infinity)
                        }
                    }.lineSpacing(5).frame(maxWidth:510,alignment:.leading).padding(28)
                }.frame(maxWidth:.infinity).background(Theme.background)
            } else {
                TabView {
                    NavigationStack { Garage() }.tabItem { Label("车辆",systemImage:"scooter") }
                    NavigationStack { Library() }.tabItem { Label("固件",systemImage:"cpu") }
                    NavigationStack { Preferences() }.tabItem { Label("设置",systemImage:"gearshape") }
                }.task { await updates.check(automatic:true) }
                .sheet(item:$updates.notice) { Announcement(info:$0) }
                .fullScreenCover(isPresented:Binding(get:{ radio.transfer != nil },set:{ _ in })) { ProgressScreen() }
            }
        }
    }
}

/// 类描述：让车辆和固件页面共用所选方案。
struct ModelPicker: View {
    @EnvironmentObject private var r: Radio
    var body: some View {
        Section {
            Picker(selection:$r.profile) {
                ForEach(Profile.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            } label: { Label("车型方案",systemImage:"square.stack.3d.up") }.disabled(r.busy)
        } footer: {
            if r.code == "2PDA" { Text("2PDA 对应两款车，请手动核对方案。") }
            else if let actual = Profile.automatic[r.code], actual != r.profile { Text("当前车辆识别为 \(actual.rawValue)，请核对所选方案。").foregroundStyle(.orange) }
        }
    }
}

/// 类描述：扫描和连接附近车辆，按车型展示可用操作。
struct Garage: View {
    @EnvironmentObject private var r: Radio
    @State private var pairing = false
    @State private var cap: Bool?
    var body: some View {
        List {
            Section {
                VStack(alignment:.leading,spacing:18) {
                    HStack { Text("车辆连接").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.ink); Spacer(); Label(r.ready ? "已认证" : r.selected == nil ? "未连接" : "待认证",systemImage:"circle.fill").font(.caption.weight(.medium)).foregroundStyle(r.ready ? Theme.accent : Theme.ink).padding(.horizontal,10).padding(.vertical,6).background(.white.opacity(0.8),in:Capsule()) }
                    HStack {
                        Theme.badge(56)
                        VStack(alignment:.leading,spacing:5) {
                            Text(Catalog.shared.models[r.code] ?? r.selected?.model ?? (r.selected == nil ? "连接你的九号" : "九号仪表")).font(.title3.bold())
                            Text(r.serial.isEmpty ? (r.selected == nil ? "蓝牙连接 · 仪表维护" : "建立连接中") : r.code+" •••••• "+r.serial.suffix(4)).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if r.ready { Image(systemName:"checkmark.seal.fill").foregroundStyle(Theme.accent).accessibilityLabel("已认证") }
                        else if r.busy || r.scanning { ProgressView() }
                    }
                    Text(r.status).font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled)
                    HStack {
                        if r.selected == nil {
                            Button { if r.scanning { r.stopScan() } else { r.scan(false) } } label: { Label(r.scanning ? "停止扫描" : "扫描车辆",systemImage:"antenna.radiowaves.left.and.right").frame(maxWidth:.infinity) }.buttonStyle(.borderedProminent).foregroundStyle(.white)
                            Button("全部设备") { r.scan(true) }.buttonStyle(.bordered)
                        } else {
                            if !r.ready {
                                Button("配对认证") { pairing = true }.buttonStyle(.borderedProminent).foregroundStyle(.white).disabled(r.busy || r.serial.isEmpty)
                                if r.saved { Button("直接认证") { r.run { try await r.authenticate(pair:false) } }.buttonStyle(.bordered).disabled(r.busy) }
                            }
                            Button("断开连接",role:.destructive) { r.close() }.buttonStyle(.bordered)
                        }
                    }.controlSize(.large)
                }.padding(.vertical,9)
            }.listRowBackground(LinearGradient(colors:[Theme.sky,Theme.aqua],startPoint:.topLeading,endPoint:.bottomTrailing))
            if !r.devices.isEmpty {
                Section("附近设备") {
                    ForEach(r.devices) { d in
                        Button { r.connect(d) } label: {
                            VStack(alignment:.leading,spacing:4) {
                                HStack { Text(d.model ?? (d.name.isEmpty ? "未命名设备" : d.name)).bold(); Spacer(); Text("\(d.signal) dBm").font(.caption.monospacedDigit()) }
                                Text([d.name,d.name.hasPrefix("NBNavi") ? "仪表导航通道" : "",String(d.id.uuidString.suffix(5)),d.details].filter{ !$0.isEmpty }.joined(separator:" · ")).font(.caption).foregroundStyle(.secondary)
                            }
                        }.disabled(d.name.isEmpty)
                        if d.id == r.dualDevice {
                            Menu("指定连接通道") {
                                ForEach(VehicleChannel.allCases, id: \.self) { channel in
                                    Button(channel.rawValue) { r.connect(d, channel: channel) }
                                }
                            }
                        }
                    }
                }
            }
            ModelPicker()
            if r.profile == .mix {
                Section {
                    NavigationLink { LightScreen(zone:0) } label: { Label("P 档灯",systemImage:"parkingsign.circle") }
                    NavigationLink { LightScreen(zone:1) } label: { Label("行车灯",systemImage:"light.beacon.max") }
                    NavigationLink { PowerScreen(rule:true) } label: { Label("功率触发灯效",systemImage:"bolt.fill") }
                    NavigationLink { PowerScreen(rule:false) } label: { Label("功率诊断",systemImage:"waveform.path.ecg") }
                    if let cap {
                        Toggle("解除 25 km/h 显示上限",isOn:Binding(get:{ cap },set:{ updateCap($0) }))
                    }
                    Button { updateCap(nil) } label: { Label(cap == nil ? "读取仪表 25 显示设置" : "重新读取显示设置",systemImage:"speedometer") }
                } header: { Text("灯光与仪表") } footer: { Text(r.ready ? "需要配套灯效固件。显示修复在重启后关闭。" : "配对认证后可使用灯光和诊断功能。") }.disabled(!r.usable)
                Section("兼容工具") { NavigationLink("旧版灯光与油门输入") { LegacyScreen() } }.disabled(!r.usable)
            }
            if r.profile == .mz3 || r.isMZ3 {
                Section {
                    if let speed = r.speed { Toggle("显示实际速度",isOn:Binding(get:{ speed },set:{ value in r.run { try await r.mzSpeed(value) } })) }
                    Button("读取速度显示状态") { r.run { try await r.mzSpeed(nil) } }
                } header: { Text("MZ3 30") } footer: { Text("仅可控速度显示固件支持此开关。") }.disabled(!r.usable || !r.isMZ3)
            }
        }.scrollContentBackground(.hidden).background(Theme.background).navigationTitle("车辆").onChange(of:r.serial) { cap = nil }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink("连接诊断") { ConnectionHistory(journal: r.journal) }
            }
        }
        .alert("确认临时配对",isPresented:$pairing) {
            Button("取消",role:.cancel) {}
            Button("开始配对") { r.run { try await r.authenticate(pair:true) } }
        } message: { Text("配对会更新连接密钥。请在 60 秒内按下车辆按键确认。") }
    }
    /// 仅在收到有效反馈时改变开关|value 期望状态或空查询
    private func updateCap(_ value: Bool?) {
        r.run { cap = nil; cap = try await r.getCap(value); r.note("已确认仪表显示设置") }
    }
}

/// 类描述：统一浅色背景、深蓝标题和青蓝色操作按钮。
enum Theme {
    static let accent = Color(red:0.01, green:0.38, blue:0.68)
    static let ink = Color(red:0.05, green:0.18, blue:0.33)
    static let sky = Color(red:0.85, green:0.93, blue:1)
    static let aqua = Color(red:0.85, green:0.98, blue:0.95)
    static var background: some View { LinearGradient(colors:[sky, Color(red:0.95,green:0.97,blue:0.99),Color(red:0.92,green:0.97,blue:0.98)], startPoint:.topLeading,endPoint:.bottomTrailing).ignoresSafeArea() }
    /// 绘制上游应用标识|size 图标边长|>圆角图标
    static func badge(_ size: CGFloat) -> some View {
        Image("app_icon_eye").resizable().scaledToFit().padding(size*0.1).frame(width:size,height:size).background(ink,in:RoundedRectangle(cornerRadius:size*0.3)).shadow(color:accent.opacity(0.15),radius:8,y:4).accessibilityHidden(true)
    }
}
