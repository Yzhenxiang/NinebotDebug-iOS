import SwiftUI

/// 类描述：读取上游版本与公告，独立于本机配对数据。
struct Release: Codable, Identifiable {
    /// 发布编号
    let versionCode: Int
    /// 展示版本号
    let versionName: String
    /// 上游最低版本
    let minSupportedVersionCode: Int?
    /// 更新内容
    let releaseNotes: String?
    /// 公告开关
    let fd: Bool?
    /// 公告题目
    let fdTitle: String?
    /// 公告正文
    let fdContent: String?
    /// 公告联系信息
    let fdContact: String?
    var id: String { versionName }
    var enabled: Bool { fd == true && !(fdContent ?? "").trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
}

/// 类描述：检查上游发布并管理七天有效的启动公告。
@MainActor final class Updates: ObservableObject {
    static let source = URL(string:"https://gitee.com/EVWD1337/NinebotDebug/raw/master/version.json")!
    static let releases = URL(string:"https://github.com/EVWD1337/NinebotDebug/releases")!
    static let baseline = 79, lifetime: TimeInterval = 7*86400
    static let cache = "上游版本", stamp = "获取时间"
    @Published var summary = "尚未检查"
    @Published var info: Release?
    @Published var notice: Release?
    @Published var checking = false
    @Published var showUpdate = false
    /// 获取公开版本信息，断网时仅按原产品规则展示有效公告|automatic 是否启动检查
    func check(automatic: Bool) async {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        let store = UserDefaults.standard
        do {
            let (data,response) = try await URLSession.shared.data(for:URLRequest(url:Self.source,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:8))
            guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 65536 else { throw Fault("版本服务返回异常") }
            let release = try JSONDecoder().decode(Release.self,from:data)
            info = release
            store.set(data,forKey:Self.cache); store.set(Date(),forKey:Self.stamp)
            let newer = release.versionCode > Self.baseline
            summary = newer ? "上游已发布 \(release.versionName)" : "已对齐上游 \(release.versionName)"
            showUpdate = newer && automatic
        } catch {
            summary = "检查上游失败："+error.localizedDescription
            if let date = store.object(forKey:Self.stamp) as? Date, (0..<Self.lifetime).contains(Date().timeIntervalSince(date)), let cache = store.data(forKey:Self.cache) { info = try? JSONDecoder().decode(Release.self,from:cache) }
        }
        if automatic, let info, info.enabled { notice = info }
    }
}

/// 类描述：展示远程公告与内置照片。
struct Announcement: View {
    @Environment(\.dismiss) private var dismiss
    let info: Release
    @State private var seconds = 5
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    Text(String((info.fdTitle ?? "公告").prefix(160))).font(.title2.bold())
                    Image("lost_dog.jpg").resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius:18))
                    Text(String((info.fdContent ?? "").prefix(6000)))
                    Text(String((info.fdContact ?? "").prefix(300))).textSelection(.enabled)
                }.padding()
            }.toolbar { Button(seconds > 0 ? "关闭（\(seconds)）" : "关闭") { dismiss() }.disabled(seconds > 0) }
        }.interactiveDismissDisabled(seconds > 0).task {
            while seconds > 0 && !Task.isCancelled { try? await Task.sleep(for:.seconds(1)); seconds -= 1 }
        }
    }
}

/// 类描述：提供版本来源、贡献人员与软件授权信息。
struct Preferences: View {
    @EnvironmentObject private var updates: Updates
    var body: some View {
        List {
            Section {
                HStack {
                    Theme.badge(60)
                    VStack(alignment:.leading) { Text("九号调试").font(.title2.bold()); Text("iOS · 2.8.11 (83)").foregroundStyle(.secondary) }
                }
                NavigationLink("贡献人员") {
                    List(Catalog.shared.people,id:\.name) { p in VStack(alignment:.leading,spacing:6) { Text(p.name).bold(); Text(p.role).font(.footnote).foregroundStyle(.secondary) } }.navigationTitle("贡献人员")
                }
                NavigationLink("关于") {
                    List {
                        Text("九号调试 iOS 版\n移植自恶世科技 Ninebot Debug 2.8.7\n原项目 © 2026 ReaWork")
                        Text("本工具为非官方项目。九号相关商标、协议和固件归各自权利人所有。")
                        Link("原项目源码",destination:Updates.releases.deletingLastPathComponent())
                        if let url = Bundle.main.url(forResource:"LICENSE",withExtension:nil), let license = try? String(contentsOf:url,encoding:.utf8) { Text(license).font(.caption) }
                    }.navigationTitle("关于")
                }
            }
            Section("上游版本") {
                Button(updates.checking ? "正在检查…" : "检查上游更新") { Task { await updates.check(automatic:false) } }.disabled(updates.checking)
                Text(updates.summary)
                if let info = updates.info {
                    if (info.minSupportedVersionCode ?? 0) > Updates.baseline { Text("上游已停止支持当前基线版本").foregroundStyle(.orange) }
                    Text(info.releaseNotes ?? "").font(.footnote)
                    if info.enabled { Button("查看公告") { updates.notice = info } }
                }
                Link("查看 Android 发布页",destination:Updates.releases)
            }
        }.scrollContentBackground(.hidden).background(Theme.background).navigationTitle("设置")
    }
}
