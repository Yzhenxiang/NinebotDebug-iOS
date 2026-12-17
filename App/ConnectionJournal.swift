import SwiftUI
import UniformTypeIdentifiers

/**
 * 类描述：一次扫描及其后续连接的脱敏记录，保留首次环境与最近的操作结果。
 */
struct ConnectionReport: Codable, Identifiable {
    /// 本机生成的记录编号，与蓝牙外设无关。
    let id: UUID
    /// 开始时间，旧版纯文本没有日期。
    let started: Date?
    /// 应用版本和系统信息。
    let environment: String
    /// 已过滤敏感信息的事件。
    var lines: [String]
    /// 最近一次操作结果。
    var summary: String
    /// 是否因异常中断或存在待处理错误。
    var failed: Bool
    /// 可读日期时间。
    var title: String {
        guard let started else { return "升级前的记录" }
        return started.formatted(date: .numeric, time: .standard)
    }
    /// 复制、分享和导出的统一内容。
    var text: String {
        (["九号调试 · 连接诊断", title, environment, "结果：" + summary, ""] + lines).joined(separator: "\n")
    }
}

/**
 * 类描述：将每次连接独立保存到本机，断线和重启后仍可查看。
 */
@MainActor final class ConnectionJournal: ObservableObject {
    static let capacity = 10
    private static let maxLines = 160
    private static let historyKey = "车辆连接诊断历史.1"
    private static let legacyKey = "最近一次仪表连接诊断"
    private let defaults: UserDefaults
    private let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()
    @Published private(set) var reports: [ConnectionReport] = []
    @Published private(set) var storageError: String?
    private(set) var active: UUID?

    /**
     * 方法描述：读取历史记录并一次性迁移旧版诊断，历史数据不接收新会话回调。
     * @param defaults 本机存储区域
     * @return 诊断记录管理器
     */
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.historyKey) {
            do { reports = try JSONDecoder().decode([ConnectionReport].self, from: data) }
            catch { storageError = "历史诊断读取失败" }
        } else if let old = defaults.string(forKey: Self.legacyKey), !old.isEmpty {
            reports = [ConnectionReport(id: UUID(), started: nil, environment: "iOS 2.8.8", lines: [old],
                                        summary: "旧版连接记录", failed: false)]
            persist()
            if storageError == nil { defaults.removeObject(forKey: Self.legacyKey) }
        }
    }

    /**
     * 方法描述：开始新记录，重试不覆盖上一次失败。
     * @return 无
     */
    func begin() {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "未知"
        let build = info?["CFBundleVersion"] as? String ?? "未知"
        let environment = "应用 \(version)（\(build)） · iOS \(UIDevice.current.systemVersion)"
        let report = ConnectionReport(id: UUID(), started: Date(), environment: environment,
                                      lines: [], summary: "开始扫描", failed: false)
        active = report.id
        reports = [report] + Array(reports.prefix(Self.capacity - 1))
    }

    /**
     * 方法描述：只接收调用方构造的诊断摘要，保留断开前的失败原因。
     * @param message 事件正文
     * @param result 阶段结果，未提供时沿用前一个结果
     * @param failed 是否出错
     * @return 无
     */
    func record(_ message: String, result: String? = nil, failed: Bool = false) {
        guard let active, var report = reports.first, report.id == active else { return }
        if report.lines.count >= Self.maxLines {
            // 保留初次协商记录和近期重试，明确标出中间被省略的部分。
            let boundary = Self.maxLines / 4
            report.lines.removeSubrange(boundary..<(boundary + 2))
            report.lines.insert("……已省略较早的重复操作……", at: boundary)
        }
        report.lines.append(clock.string(from: Date()) + "  " + message)
        if let result {
            report.summary = result
            report.failed = failed
        }
        reports[0] = report
        persist()
    }

    /**
     * 方法描述：结束本次诊断，避免系统后续状态覆盖已有结论。
     * @param reason 本次结束原因
     * @param failed 是否异常终止
     * @return 无
     */
    func finish(_ reason: String, failed: Bool) {
        let preserve = reports.first?.failed == true && !failed
        record(reason, result: preserve ? nil : reason, failed: failed)
        active = nil
    }

    /**
     * 方法描述：保存有界的本机历史记录，失败时向查看页报告。
     * @return 无
     */
    private func persist() {
        do {
            defaults.set(try JSONEncoder().encode(reports), forKey: Self.historyKey)
            storageError = nil
        } catch { storageError = "诊断记录未能保存，请在离开前导出" }
    }
}

/**
 * 类描述：将选中记录冻结为可分享的 UTF-8 文本文件。
 */
struct DiagnosticFile: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    /// 导出时选定的一次连接全文。
    let text: String

    /**
     * 方法描述：冻结选定记录，避免导出时混入下一次连接。
     * @param text 诊断文本
     * @return 文件快照
     */
    init(text: String) { self.text = text }

    /**
     * 方法描述：读取纯文本文件内容。
     * @param configuration 系统提供的文件
     * @return 纯文本文件
     */
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents, let text = String(data: data, encoding: .utf8) else {
            throw Fault("诊断文本格式错误")
        }
        self.text = text
    }

    /**
     * 方法描述：向系统文件选择器提供可保存的文件。
     * @param configuration 系统指定的文件格式
     * @return 纯文本数据
     */
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

/**
 * 类描述：独立展示诊断历史和逐步时间线，不依赖车辆连接或认证状态。
 */
struct ConnectionHistory: View {
    @ObservedObject var journal: ConnectionJournal
    @State private var selected: UUID?
    @State private var export: DiagnosticFile?
    @State private var exporting = false
    @State private var feedback: String?
    private var current: ConnectionReport? {
        journal.reports.first { $0.id == selected } ?? journal.reports.first
    }
    var body: some View {
        List {
            if let problem = journal.storageError { Text(problem).foregroundStyle(.red) }
            if let report = current {
                Section {
                    Menu {
                        ForEach(journal.reports) { item in
                            Button {
                                selected = item.id
                                feedback = nil
                            } label: {
                                Label(item.title + " · " + item.summary, systemImage: item.id == report.id ? "checkmark" : "clock")
                            }
                        }
                    } label: {
                        HStack {
                            Label(report.title, systemImage: "clock.arrow.circlepath")
                            Spacer()
                            Text("换一条").font(.footnote)
                            Image(systemName: "chevron.up.chevron.down").font(.caption)
                        }
                    }.disabled(journal.reports.count < 2)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(report.summary).font(.headline).foregroundStyle(report.failed ? Color.red : Theme.ink)
                        Text(report.environment).font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        Button {
                            UIPasteboard.general.string = report.text
                            feedback = "已复制连接诊断"
                        } label: { Label("复制", systemImage: "doc.on.doc") }
                        Spacer()
                        Button {
                            export = DiagnosticFile(text: report.text)
                            exporting = true
                        } label: { Label("导出", systemImage: "arrow.down.doc") }
                        Spacer()
                        ShareLink(item: report.text) { Label("分享", systemImage: "square.and.arrow.up") }
                    }.buttonStyle(.borderless)
                    if let feedback { Text(feedback).font(.footnote).foregroundStyle(.secondary) }
                } footer: {
                    Text("本机保留最近 \(ConnectionJournal.capacity) 次记录。导出内容不含完整序列号、配对密钥或原始报文。")
                }
                Section("连接过程 · 按时间排序") {
                    ForEach(report.lines.indices, id: \.self) { index in
                        Text(report.lines[index]).font(.footnote.monospacedDigit()).textSelection(.enabled)
                    }
                }
            } else {
                ContentUnavailableView("暂无连接记录", systemImage: "antenna.radiowaves.left.and.right",
                                       description: Text("在车辆页开始扫描后，可在这里查看每一步的结果。"))
            }
        }
        .navigationTitle("连接诊断").navigationBarTitleDisplayMode(.inline)
        .scrollContentBackground(.hidden).background(Theme.background)
        .fileExporter(isPresented: $exporting, document: export, contentType: .plainText,
                      defaultFilename: "九号调试-连接诊断") { result in
            switch result {
            case .success: feedback = "诊断文件已保存"
            case .failure(let error): feedback = "保存失败：" + error.localizedDescription
            }
        }
    }
}
