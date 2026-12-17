import SwiftUI
import UniformTypeIdentifiers

/// 类描述：绑定两次确认期间的车辆、方案和文件。
struct Proposal: Identifiable {
    /// 固件快照
    let file: Firmware
    /// 当前会话标识
    let session: UUID
    /// 车型方案
    let profile: Profile
    var id: UUID { file.id }
}

/// 类描述：浏览原厂包和扩展包，选择本地固件并查看运行记录。
struct Library: View {
    @EnvironmentObject private var r: Radio
    @State private var importing = false
    @State private var target = Board.dis
    @State private var custom: [Board:Firmware] = [:]
    @State private var proposal: Proposal?
    @State private var pendingFlash: (Firmware, Route, UUID, Profile, HotspotJoin)?
    @State private var manual = false
    @State private var loading = false
    @State private var problem: String?
    var body: some View {
        List {
            ModelPicker()
            Section {
                Label(r.ready ? "车辆已认证" : "请先在车辆页完成认证",systemImage:r.ready ? "checkmark.shield" : "lock").font(.subheadline)
                Text(r.status).font(.footnote).foregroundStyle(.secondary)
                if r.profile.choices.contains(where:{ $0.board == .tft }) {
                    Button { r.testHotspot() } label: {
                        Label("测试车机 Wi-Fi",systemImage:"wifi")
                    }.disabled(!r.usable || loading)
                }
                Button { manual = true } label: {
                    Label("手动连接车机热点",systemImage:"wifi.router")
                }.disabled(!r.usable || loading)
                Text("仅适用于支持热点的 TFT 仪表。测试不写入固件，可在「车辆 → 连接诊断」导出结果。").font(.caption).foregroundStyle(.secondary)
            }
            Section {
                DisclosureGroup("原厂恢复",isExpanded:$stock) {
                    ForEach(Board.allCases) { board in
                        if let choice = r.profile.choices.first(where:{ $0.original && $0.board == board }) { row(choice) }
                        else { Text(board.rawValue+" · 暂无固件").foregroundStyle(.secondary) }
                    }
                }
                if r.profile.choices.contains(where: { !$0.original }) {
                    DisclosureGroup("其他固件",isExpanded:$extras) {
                        ForEach(r.profile.choices.filter { !$0.original }) { row($0) }
                    }
                }
            } header: { Text("推荐固件 · "+r.profile.rawValue) }
            Section {
                DisclosureGroup("本地文件",isExpanded:$local) {
                    ForEach(Board.allCases) { board in
                        Button("选择 "+board.rawValue+" 文件") { target = board; importing = true }.disabled(loading || r.busy)
                        if let file = custom[board] {
                            VStack(alignment:.leading,spacing:6) {
                                Text(file.name).bold()
                                Text(file.known.map { "匹配推荐包："+$0 } ?? "自定义固件 · 未确认兼容性").font(.caption)
                                Text(file.sha).font(.caption2.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                            Button("写入 "+board.rawValue) { present(file) }.disabled(!r.usable || loading)
                        }
                    }
                }
                DisclosureGroup("运行记录") {
                    if r.logs.isEmpty { Text("暂无记录").foregroundStyle(.secondary) }
                    else {
                        ShareLink(item:r.logs.joined(separator:"\n")) { Label("分享记录",systemImage:"square.and.arrow.up") }
                        Text(r.logs.reversed().joined(separator:"\n\n")).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
            }
        }.scrollContentBackground(.hidden).background(Theme.background).navigationTitle("固件")
        .overlay { if loading { ProgressView("正在校验文件").padding().background(.regularMaterial,in:RoundedRectangle(cornerRadius:16)) } }
        .fileImporter(isPresented:$importing,allowedContentTypes:[.data]) { result in
            do { load(try result.get(),target,bundled:false) } catch { problem = error.localizedDescription }
        }
        .sheet(isPresented:$manual) { ManualNetworkView() }
        .sheet(item:$proposal,onDismiss: {
            if let job = pendingFlash {
                pendingFlash = nil
                r.flash(job.0,job.1,job.2,job.3,join:job.4)
            }
        }) { p in Review(proposal:p) { pendingFlash = $0 } }
        .alert("无法使用此固件",isPresented:Binding(get:{ problem != nil },set:{ if !$0 { problem = nil } })) { Button("知道了") {} } message: { Text(problem ?? "") }
    }
    @State private var stock = true
    @State private var extras = true
    @State private var local = false
    /// 展示固件与来源|choice 操作选项|>可选固件行
    private func row(_ choice: Choice) -> some View {
        Button {
            guard let url = Bundle.main.url(forResource:choice.name,withExtension:nil,subdirectory:"Firmware") else { problem = "内置资源缺失"; return }
            load(url,choice.board,bundled:true)
        } label: {
            HStack(spacing:12) {
                Text(choice.board.rawValue).font(.caption.bold().monospaced()).padding(6).background(Theme.accent.opacity(0.12),in:RoundedRectangle(cornerRadius:7))
                VStack(alignment:.leading,spacing:4) {
                    Text(choice.title).foregroundStyle(.primary)
                    if r.profile.thirdParty(choice) { Text("第三方用户上传固件").font(.caption).foregroundStyle(.orange) }
                }
            }
        }.disabled(loading || r.busy)
    }
    /// 加载并校验用户指定的固件|url 资源地址|board 目标板|bundled 是否来自内置目录
    private func load(_ url: URL, _ board: Board, bundled: Bool) {
        loading = true
        let token = r.epoch, profile = r.profile
        if !bundled { custom[board] = nil }
        Task {
            defer { loading = false }
            do {
                let file = try await Task.detached { try Firmware(url,board:board,bundled:bundled) }.value
                if bundled {
                    guard r.epoch == token, r.profile == profile else { throw Fault("车型或连接已更换") }
                    present(file)
                } else { custom[board] = file; r.note("已加载 \(board.rawValue) · \(file.name) · \(file.data.count) 字节 · \(file.sha)") }
            } catch { problem = error.localizedDescription }
        }
    }
    /// 绑定待确认的设备和文件|file 校验后的固件
    private func present(_ file: Firmware) {
        if let match = file.known, !r.profile.choices.contains(where:{ $0.name == match }) { problem = "已识别为其他方案的固件，请重新选择车型"; return }
        proposal = Proposal(file:file,session:r.epoch,profile:r.profile)
    }
}

/// 类描述：独立核对固件和目标后进行最终写入确认。
struct Review: View {
    @EnvironmentObject private var r: Radio
    @Environment(\.dismiss) private var dismiss
    let proposal: Proposal
    let onConfirm: ((Firmware, Route, UUID, Profile, HotspotJoin)) -> Void
    @State private var route = Route.ble
    @State private var confirm = false
    @State private var manual = false
    @State private var checked: UUID?
    private var file: Firmware { proposal.file }
    private var valid: Bool { r.usable && r.epoch == proposal.session && r.profile == proposal.profile }
    private var join: HotspotJoin? {
        guard route == .wifi, manual else { return .automatic }
        guard let details = r.manualNetwork, checked == details.id else { return nil }
        return .confirmed(details)
    }
    var body: some View {
        NavigationStack {
            List {
                Section("目标设备") {
                    LabeledContent("方案",value:proposal.profile.rawValue)
                    LabeledContent("车辆",value:r.serial.isEmpty ? "未连接" : r.code+" •••••• "+r.serial.suffix(4))
                    LabeledContent("目标板",value:file.board == .dis ? "DIS · 0x01" : "TFT · 0x23")
                    if let p = Profile.automatic[r.code], p != proposal.profile { Text("识别到 \(p.rawValue)，与所选方案不一致。").foregroundStyle(.orange) }
                }
                Section("文件信息") {
                    if let item = proposal.profile.choices.first(where:{ $0.name == file.known }) {
                        Text(item.title).bold()
                        if proposal.profile.thirdParty(item) { Text("第三方用户上传固件").foregroundStyle(.orange) }
                    } else { Text("自定义文件，未确认适配性").foregroundStyle(.orange) }
                    Text(file.name).textSelection(.enabled)
                    Text("\(file.data.count) 字节")
                    Text("SHA-256\n"+file.sha).font(.footnote.monospaced()).textSelection(.enabled)
                }
                if file.board == .tft {
                    Picker("传输方式",selection:$route) { ForEach(Route.allCases,id:\.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                    if route == .wifi {
                        Picker("加入热点",selection:$manual) {
                            Text("自动加入").tag(false)
                            Text("手动连接").tag(true)
                        }.pickerStyle(.segmented)
                        if manual {
                            ManualNetworkFields(checked:$checked)
                        }
                    }
                }
                Section {
                    Text(valid ? "请确认车型和板卡匹配，保持车辆供电，勿锁车或切换应用。" : "请先在车辆页配对认证，再重新选择固件。")
                    Button("已核对，继续") { confirm = true }.disabled(!valid || join == nil)
                }
            }.navigationTitle("核对固件").navigationBarTitleDisplayMode(.inline)
            .onAppear {
                if file.board == .tft, r.manualNetwork != nil { route = .wifi; manual = true }
            }
            .onChange(of:route) { checked = nil }
            .onChange(of:manual) { checked = nil }
            .toolbar { Button("关闭") { dismiss() } }
            .alert("最后确认写入",isPresented:$confirm) {
                Button("取消",role:.cancel) {}
                Button("确认写入",role:.destructive) {
                    guard valid, let join else { return }
                    onConfirm((file,route,proposal.session,proposal.profile,join))
                    dismiss()
                }
            } message: {
                let mode = route == .wifi ? (manual ? "Wi-Fi 手动连接" : "Wi-Fi 自动加入") : route.rawValue
                Text("\(proposal.profile.rawValue) · \(file.board.rawValue) · \(mode)\n\(file.name)\n误刷可能导致仪表无法启动。")
            }
        }
    }
}

/// 类描述：持续展示板端进度并区分传输与设备重启。
struct ProgressScreen: View {
    @EnvironmentObject private var r: Radio
    var body: some View {
        if let t = r.transfer {
            VStack(alignment:.leading,spacing:22) {
                Text(t.total == 0 ? (t.running ? "正在准备" : "准备中断") : (t.running ? "正在写入" : t.success ? "传输完成" : "写入中断")).font(.largeTitle.bold())
                Text(t.file).font(.footnote.monospaced())
                if t.total > 0 {
                    Text(t.success ? "100%" : "\(min(99,t.done*100/t.total))%").font(.system(size:56,weight:.semibold,design:.rounded)).foregroundStyle(Theme.accent)
                    ProgressView(value: t.success ? 1 : min(0.99,Double(t.done)/Double(t.total)))
                    Text("\(t.done) / \(t.total) 包").monospacedDigit()
                } else if t.running {
                    ProgressView("尚未发送写入请求")
                }
                if t.running, let seconds = t.remaining { Text("预计剩余 \(seconds/60) 分 \(seconds%60) 秒") }
                Text(t.stage)
                if !t.running { Button("返回固件页") { r.transfer = nil }.buttonStyle(.borderedProminent).foregroundStyle(.white) }
            }.padding(28).interactiveDismissDisabled()
        }
    }
}
