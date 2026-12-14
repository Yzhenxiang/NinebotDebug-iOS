import Foundation
import CryptoKit

/// 类描述：读取与上游版本绑定的车型、固件和贡献资料。
struct Catalog: Decodable {
    /// 固件清单
    let files: [String: Check]
    /// 车型代号
    let models: [String: String]
    /// 贡献人员
    let people: [Person]
    /// 禁用摘要
    let removed: [String]
    /// 类描述：提供内置固件校验基准。
    struct Check: Decodable {
        /// 文件字节数
        let size: Int
        /// 文件摘要
        let sha: String
    }
    /// 类描述：展示原项目贡献人。
    struct Person: Decodable {
        /// 名称
        let name: String
        /// 贡献内容
        let role: String
    }
    static let shared: Catalog = {
        guard let url = Bundle.main.url(forResource: "catalog", withExtension: "json"), let data = try? Data(contentsOf: url), let value = try? JSONDecoder().decode(Catalog.self,from: data) else { fatalError("缺少完整的固件目录") }
        return value
    }()
}

/// 类描述：指定写入目标。
enum Board: String, CaseIterable, Identifiable {
    case dis = "DIS", tft = "TFT"
    var id: String { rawValue }
    var address: UInt8 { self == .dis ? Wire.dis : Wire.tft }
}

/// 类描述：将型号与固件文件一一绑定。
struct Choice: Identifiable, Hashable {
    /// 显示标题
    let title: String
    /// 完整资源名
    let name: String
    /// 写入目标
    let board: Board
    /// 是否为原厂恢复
    let original: Bool
    var id: String { name }
    /// 绑定固件资源|title 操作名称|file 资源名|board 目标板|original 是否原厂
    init(_ title: String, _ file: String, _ board: Board = .dis, _ original: Bool = false) {
        self.title = title
        name = file + ".bin"
        self.board = board
        self.original = original
    }
}

/// 类描述：管理车型识别、推荐固件和兼容范围。
enum Profile: String, CaseIterable {
    case mix = "MZMIX2024", max25 = "MZMAX2025", mz3 = "MZ3 30", fz330 = "FZ330", fz3 = "Fz3 110"
    case mmax = "Mmax2 110P", mk2 = "MMax110MK2", mix25 = "MZ MIX 25", f2z = "F2z 110", f2max = "F2z 110 Max"
    case cz = "Cz90", nz = "NZMIX", f90 = "F90M / 老款 FZMix"
    static let automatic: [String:Self] = ["0WDA":.mix,"4LDA":.mz3,"4LDB":.mz3,"36DC":.fz330,"36DB":.fz3,"2PDE":.mix25,"2PDD":.mix25,"1RDA":.mmax,"1RDF":.mmax,"2VDA":.mk2,"0KDK":.f2max,"0MDA":.cz]
    static let sharedTFT = "MZ3_30_TFT_v607_stock"
    var choices: [Choice] {
        let stock = "原厂恢复", speed = "实际速度显示"
        let screen = Choice(self == .fz330 ? "原厂恢复 v2.5.15" : "原厂恢复 v607",Self.sharedTFT,.tft,true)
        switch self {
        case .mix:
            return [Choice(stock+" v601","DIS_WMDLB25FKA0960_v601_blueEncrypt",.dis,true),Choice(stock+" v341","TFT_Z019CYX25E8C8297_v341_blueEncrypt",.tft,true),Choice(speed,"DIS_WMDLB25FKA0960_v601_speed"),Choice("灯效与显示修复 v12","DIS_v601_v4_Lighting_BLE_v12_DisplayFix_blueEncrypt"),Choice("电压、电流与功率面板 v17","TFT_Z019CYX25E8C8297_v341_power_panel_v17_blueEncrypt",.tft)]
        case .max25: return [Choice(stock+" v3.1.5","MZMIX25_stock",.dis,true),screen,Choice("拾贰候选包 · 未经实车验证","MZMAX2025_DIS_candidate")]
        case .mz3: return [Choice(stock+" v2.37.8412","MZ3_30_original",.dis,true),screen,Choice(speed,"MZ3_30_speed"),Choice("可控速度显示 · 默认关闭","MZ3_30_speed_toggle"),Choice("车机菜单彩蛋 v607","MZ3_30_TFT_v607_egg",.tft)]
        case .fz330: return listPair("FZ330_DIS_61358","61358",suffix:"_speed_v4") + [screen]
        case .fz3: return listPair("FZ3_110_DIS_v14_1_11","v14.1.11") + [screen]
        case .mmax: return listPair("MMAX2_110P","v6.4.1")
        case .mk2: return [Choice(stock,"MMAX110_MK2_stock",.dis,true)]
        case .mix25: return listPair("MZMIX25","v3.1.5")
        case .f2z: return listPair("F2Z_DIS_v865","v865",suffix:"_25") + [Choice("兼容恢复","F2Z_DIS_v865_rescue"),Choice("临时固件 v342","F2Z_110MAX_TFT_v342",.tft,true)]
        case .f2max: return listPair("F2Z_110MAX_DIS_2401","2401")
        case .cz: return listPair("CZ90_DIS_v1323","v1323")
        case .nz: return [Choice(stock+" v3.18","NZMIX_DIS_v318_stock",.dis,true),Choice("显示 v3.14 · 第四版","NZMIX_DIS_v314_displayv4")]
        case .f90: return [Choice(speed+" v2.5.11","F90M_DIS_v2_5_11_speed")]
        }
    }
    /// 配对同版本恢复包和显示包|prefix 文件前缀|version 版本|suffix 显示包后缀|>两个选项
    private func listPair(_ prefix: String, _ version: String, suffix: String = "_speed") -> [Choice] {
        [Choice("原厂恢复 "+version,prefix+"_stock",.dis,true),Choice("实际速度显示 "+version,prefix+suffix)]
    }
    /// 检查第三方来源|item 操作选项|>是否第三方上传
    func thirdParty(_ item: Choice) -> Bool {
        self == .nz || (!item.original && [.max25,.mmax,.mix25,.cz,.f90].contains(self))
    }
}

/// 类描述：在首次确认前冻结固件内容并检查完整性。
struct Firmware: Identifiable {
    /// 本次加载标识
    let id = UUID()
    /// 对应板卡
    let board: Board
    /// 用户选择的文件名
    let name: String
    /// 不可变的载荷
    let data: Data
    /// 实测文件摘要
    let sha: String
    /// 识别到的内置文件名
    let known: String?
    /// 加载本地文件或内置固件|url 资源地址|board 写入目标|bundled 是否来自应用资源
    init(_ url: URL, board: Board, bundled: Bool = false) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let content = try Data(contentsOf:url)
        guard !content.isEmpty, UInt32(exactly:content.count) != nil else { throw Fault("文件为空或超出协议长度范围") }
        let catalog = Catalog.shared
        let hash = SHA256.hash(data:content).map { String(format:"%02x",$0) }.joined()
        guard !catalog.removed.contains(hash) else { throw Fault("此开机动画固件已被禁用") }
        let match = catalog.files.first { $0.value.sha == hash && $0.value.size == content.count }?.key
        if bundled && match != url.lastPathComponent { throw Fault("内置固件大小或摘要不匹配") }
        if let match, !Profile.allCases.flatMap(\.choices).contains(where: { $0.name == match && $0.board == board }) { throw Fault("固件目标板不符") }
        name = url.lastPathComponent
        self.board = board
        data = content
        sha = hash
        known = match
    }
}
