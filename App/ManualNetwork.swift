import SwiftUI
import UniformTypeIdentifiers

/**
 * 类描述：在独立测试和写入核对页展示本车热点，确认仅由所在页面持有。
 */
struct ManualNetworkFields: View {
    /// 已认证车辆。
    @EnvironmentObject private var radio: Radio
    /// 用来隐藏后台凭据并撤销此前的核对。
    @Environment(\.scenePhase) private var phase
    /// 本次操作已核对的热点标识。
    @Binding var checked: UUID?
    /// 用户是否主动展开密码。
    @State private var reveal = false
    /// 复制结果反馈。
    @State private var copied = false
    /// 密码仅在本机剪贴板保留一分钟。
    private static let clipboardSeconds: TimeInterval = 60

    var body: some View {
        Section {
            Button {
                checked = nil
                radio.readManualNetwork()
            } label: {
                Label(radio.manualNetwork == nil ? "读取车机热点" : "重新读取车机热点",systemImage:"arrow.clockwise")
            }.disabled(!radio.usable)
            if let details = radio.manualNetwork, phase == .active {
                LabeledContent("热点名称") {
                    Text(verbatim:details.ssid).font(.body.monospaced()).textSelection(.enabled)
                }
                if details.password.isEmpty {
                    LabeledContent("密码",value:"无需密码")
                } else {
                    HStack {
                        Text("密码")
                        Spacer()
                        Text(verbatim:reveal ? details.password : "••••••••").monospaced()
                        Button { reveal.toggle() } label: {
                            Image(systemName:reveal ? "eye.slash" : "eye")
                        }.accessibilityLabel(reveal ? "隐藏密码" : "显示密码")
                        Button(copied ? "已复制" : "复制密码") {
                            UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier:details.password]],
                                options:[.localOnly:true,.expirationDate:Date().addingTimeInterval(Self.clipboardSeconds)])
                            copied = true
                        }
                    }.buttonStyle(.borderless)
                }
                LabeledContent("仪表地址",value:details.address)
                Text("打开「设置 → 无线局域网」，加入上面的热点。即使提示无互联网也请保持连接，确认打勾的名称一致后回到这里。")
                    .font(.subheadline)
                Toggle("我已在设置里核对热点名称",isOn:Binding(
                    get:{ checked == details.id },
                    set:{ checked = $0 ? details.id : nil }
                )).disabled(!radio.usable)
            }
            if radio.busy { ProgressView() }
            Text(radio.ready ? radio.status : "蓝牙已断开，请重新认证后读取热点。")
                .font(.footnote).foregroundStyle(.secondary)
        } header: {
            Text("手动连接车机热点")
        } footer: {
            Text("系统可能无法提供当前 Wi-Fi 名称，请逐字核对。口令仅复制到本机，有效期 1 分钟。")
        }
        .onChange(of:phase) { resetCheck() }
        .onChange(of:radio.manualNetwork?.id) { resetCheck() }
    }

    /**
     * 方法描述：切换应用或更换热点后重新隐藏口令并要求用户再次核对。
     * @return 无
     */
    private func resetCheck() {
        reveal = false
        copied = false
        checked = nil
    }
}

/**
 * 类描述：引导用户手动加入热点并测试端口，不持有任何待写入的固件。
 */
struct ManualNetworkView: View {
    /// 当前车辆。
    @EnvironmentObject private var radio: Radio
    /// 返回固件页。
    @Environment(\.dismiss) private var dismiss
    /// 本次测试的独立核对状态。
    @State private var checked: UUID?
    var body: some View {
        NavigationStack {
            List {
                ManualNetworkFields(checked:$checked)
                Section {
                    Button("已连接，测试车机 Wi-Fi") {
                        guard let details = radio.manualNetwork, checked == details.id else { return }
                        checked = nil
                        radio.testHotspot(join:.confirmed(details))
                    }.disabled(!radio.usable || checked == nil || checked != radio.manualNetwork?.id)
                } footer: {
                    Text("只连接仪表端口，不发送固件。返回后选择 TFT 文件，写入前须再次核对热点。")
                }
            }
            .navigationTitle("手动连接").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
            .onAppear { if radio.manualNetwork == nil { radio.readManualNetwork() } }
        }
    }
}
