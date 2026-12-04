import Foundation
import CryptoKit

/// Port of the firmware constants and asset dispatch in VehicleHandshakeActivity.java.
enum FirmwareProfile: String, CaseIterable {
    case mzMix2024 = "MZMIX2024"
    case mzMixUntested = "未测试固件"
    case mz3_30 = "MZ3 30"
    case mmax2_110P = "Mmax2 110P"
    case mzMix25 = "MZ MIX 25"

    var isMzMixProfile: Bool { self == .mzMix2024 || self == .mzMixUntested }
    var isMz3Profile: Bool { self == .mz3_30 }
    var isMmax2Profile: Bool { self == .mmax2_110P }
    var isMzMix25Profile: Bool { self == .mzMix25 }

    /// Third-party uploads are only the speed-unlock images for these two.
    var isThirdPartySpeedProfile: Bool { isMmax2Profile || isMzMix25Profile }

    var hasTftFirmware: Bool { isMzMixProfile }

    var operationProfileLabel: String {
        if isMmax2Profile { return "Mmax2 110P v6.4.1" }
        if isMzMix25Profile { return "MZ MIX 25 v3.1.5" }
        if isMz3Profile { return "MZ3 30" }
        return "MZMIX2024"
    }
}

struct FirmwareAsset {
    let name: String
    let sha256: String
    let expectedSize: Int
}

enum FirmwareError: LocalizedError {
    case unsupportedProfile(String)
    case assetMissing(String)
    case sizeMismatch(String, Int, Int)
    case digestMismatch(String)
    case emptyFile
    case removedTftFirmware
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedProfile(let value): return "不支持的固件型号：\(value)"
        case .assetMissing(let name): return "内置固件缺失：\(name)"
        case .sizeMismatch(let name, let expected, let actual):
            return "内置 DIS 固件大小不正确：\(name) 期望 \(expected)，实际 \(actual)"
        case .digestMismatch(let name): return "内置 DIS 固件 SHA-256 不匹配：\(name)"
        case .emptyFile: return "固件文件为空"
        case .removedTftFirmware: return "该开机动画固件已被禁用"
        case .unreadable(let reason): return "固件读取失败：\(reason)"
        }
    }
}

enum FirmwareLibrary {
    static let disStock = FirmwareAsset(
        name: "DIS_WMDLB25FKA0960_v601_blueEncrypt.bin",
        sha256: "7b1fe3e991e46bd17ae0f5bfd817efcaa00b94a4c895b58752c1e3742321e6f5",
        expectedSize: 385024
    )
    static let disSpeed = FirmwareAsset(
        name: "DIS_WMDLB25FKA0960_v601_speed.bin",
        sha256: "896707acff852ba2c8902ad6c9b424690130e72b3b2f5094ea0f0b3939b99973",
        expectedSize: 385024
    )
    static let disUnlockVoltageV1 = FirmwareAsset(
        name: "DIS_WMDLB25FKA0960_v601_display_full_v4_time_voltage_v1_blueEncrypt.bin",
        sha256: "aa3f4c55aab061a9b5f76fc685369572c4e5a19d352325501c93997c66763260",
        expectedSize: 385024
    )
    static let disUnlockVoltageV2 = FirmwareAsset(
        name: "DIS_WMDLB25FKA0960_v601_display_full_v4_time_voltage_v2_index33_blueEncrypt.bin",
        sha256: "eefcb3c7a4a13f295e041a79b0ff09ac0cc434e37a0f8db7102446c5ae1c74dc",
        expectedSize: 385024
    )
    static let disStockVoltageV1 = FirmwareAsset(
        name: "DIS_WMDLB25FKA0960_v601_time_voltage_v1_blueEncrypt.bin",
        sha256: "406b2d3bc67ca73159d2308975d3db827d80671427859fbf133c3147034d803a",
        expectedSize: 385024
    )
    static let disStockVoltageV2 = FirmwareAsset(
        name: "DIS_WMDLB25FKA0960_v601_time_voltage_v2_index33_blueEncrypt.bin",
        sha256: "9374be930b5c176270a3c2e0001a9fbfe8b1ac5095c890a1db170822beaf23e5",
        expectedSize: 385024
    )
    static let mz3Original = FirmwareAsset(
        name: "MZ3_30_original.bin",
        sha256: "05ce8df3d7e987291254e627da1e5dcac31f27fdbb03bb125ce5d23c099cd1ac",
        expectedSize: 418104
    )
    static let mz3Speed = FirmwareAsset(
        name: "MZ3_30_speed.bin",
        sha256: "120cae28f60ea52fcf0f595800867916f84127822aebfc741eb09438649a6d24",
        expectedSize: 418104
    )
    static let mmax2Stock = FirmwareAsset(
        name: "MMAX2_110P_stock.bin",
        sha256: "412b037f2ddc043316cfb90625535be7cca685c630ff4b65d0d29f38c536d28c",
        expectedSize: 431312
    )
    static let mmax2Speed = FirmwareAsset(
        name: "MMAX2_110P_speed.bin",
        sha256: "0e463517e5e06d547525681e459807b21bc81496dd5c38d7d322e5e330a82641",
        expectedSize: 431312
    )
    static let mzMix25Stock = FirmwareAsset(
        name: "MZMIX25_stock.bin",
        sha256: "10c06f9fb2fafeeefa9d6b5b5f2a23a571afa5b0392d961de9343c7299b835fe",
        expectedSize: 412736
    )
    static let mzMix25Speed = FirmwareAsset(
        name: "MZMIX25_speed.bin",
        sha256: "c0023c8fbddc0ad9cc258203511becc8228633adf437f8a322c0b1369bc519bc",
        expectedSize: 412736
    )
    static let tftStock = FirmwareAsset(
        name: "TFT_Z019CYX25E8C8297_v341_blueEncrypt.bin",
        sha256: "6610f143cc2c11b0ede7815db923e775f0751aea42653995b7eb063c02583bfa",
        expectedSize: 1791280
    )

    /// Boot-animation images the upstream project refuses to write.
    static let removedTftSha256: Set<String> = [
        "118da1b5c89878569c3b4229da0189fb0aa76cfa2024732cd48f87e06ab3772b",
        "307c516bbffe4619661948175d943a4b8e32e494b2f229700e60fc4a478266c9",
        "f5c44dda8567b282472304ea97029e3a687de30df9f527a8e92e6b085e040389",
    ]

    /// Human labels for firmware the project shipped with.
    private static let recommendedLabels: [String: String] = [
        "6610f143cc2c11b0ede7815db923e775f0751aea42653995b7eb063c02583bfa": "TFT 原厂 v341",
        "7b1fe3e991e46bd17ae0f5bfd817efcaa00b94a4c895b58752c1e3742321e6f5": "DIS 原厂 v601",
        "896707acff852ba2c8902ad6c9b424690130e72b3b2f5094ea0f0b3939b99973": "DIS 速度解锁固件",
        "406b2d3bc67ca73159d2308975d3db827d80671427859fbf133c3147034d803a": "DIS 原厂 + 时间电压 V1",
        "aa3f4c55aab061a9b5f76fc685369572c4e5a19d352325501c93997c66763260": "DIS 显示解锁 + 时间电压 V1",
        "9374be930b5c176270a3c2e0001a9fbfe8b1ac5095c890a1db170822beaf23e5": "DIS 原厂 + 时间电压 V2",
        "eefcb3c7a4a13f295e041a79b0ff09ac0cc434e37a0f8db7102446c5ae1c74dc": "DIS 显示解锁 + 时间电压 V2",
        "412b037f2ddc043316cfb90625535be7cca685c630ff4b65d0d29f38c536d28c": "Mmax2 110P v6.4.1 原厂",
        "0e463517e5e06d547525681e459807b21bc81496dd5c38d7d322e5e330a82641": "Mmax2 110P v6.4.1 第三方解速",
        "10c06f9fb2fafeeefa9d6b5b5f2a23a571afa5b0392d961de9343c7299b835fe": "MZ MIX 25 v3.1.5 原厂",
        "c0023c8fbddc0ad9cc258203511becc8228633adf437f8a322c0b1369bc519bc": "MZ MIX 25 v3.1.5 第三方解速",
    ]

    static func recommendedLabel(_ sha256: String) -> String? {
        recommendedLabels[sha256.lowercased()]
    }

    static func isRemovedTftFirmware(_ sha256: String) -> Bool {
        removedTftSha256.contains(sha256.lowercased())
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Selection dispatch

    static func stockAsset(for profile: FirmwareProfile) -> FirmwareAsset {
        if profile.isMz3Profile { return mz3Original }
        if profile.isMmax2Profile { return mmax2Stock }
        if profile.isMzMix25Profile { return mzMix25Stock }
        return disStock
    }

    static func speedAsset(for profile: FirmwareProfile) -> FirmwareAsset {
        if profile.isMz3Profile { return mz3Speed }
        if profile.isMmax2Profile { return mmax2Speed }
        if profile.isMzMix25Profile { return mzMix25Speed }
        return disSpeed
    }

    static func voltageAsset(for profile: FirmwareProfile, stock: Bool) throws -> FirmwareAsset {
        switch profile {
        case .mzMix2024: return stock ? disStockVoltageV1 : disUnlockVoltageV1
        case .mzMixUntested: return stock ? disStockVoltageV2 : disUnlockVoltageV2
        default: throw FirmwareError.unsupportedProfile(profile.rawValue)
        }
    }

    /// Reads a bundled image and verifies both its size and its SHA-256, the
    /// same gate the Android build applies before any write is attempted.
    static func loadBundled(_ asset: FirmwareAsset) throws -> Data {
        guard let url = Bundle.main.url(forResource: asset.name, withExtension: nil) else {
            throw FirmwareError.assetMissing(asset.name)
        }
        guard let data = try? Data(contentsOf: url) else {
            throw FirmwareError.unreadable(asset.name)
        }
        guard data.count == asset.expectedSize else {
            throw FirmwareError.sizeMismatch(asset.name, asset.expectedSize, data.count)
        }
        guard sha256Hex(data) == asset.sha256 else {
            throw FirmwareError.digestMismatch(asset.name)
        }
        return data
    }

    /// Validates a file the user picked in the document picker.
    static func loadPicked(url: URL, isTft: Bool) throws -> (data: Data, digest: String) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            throw FirmwareError.unreadable(url.lastPathComponent)
        }
        guard !data.isEmpty else { throw FirmwareError.emptyFile }
        let digest = sha256Hex(data)
        if isTft && isRemovedTftFirmware(digest) {
            throw FirmwareError.removedTftFirmware
        }
        return (data, digest)
    }

    /// Mirrors selectFirmwareForVehicle(): a known serial prefix switches the
    /// selected profile so the operator does not pick a mismatched image.
    static func profile(forSerial serial: String?, current: FirmwareProfile) -> FirmwareProfile {
        guard let serial, serial.count >= 4 else { return current }
        switch String(serial.prefix(4)).uppercased() {
        case "0WDA": return .mzMixUntested
        case "4LDA", "4LDB": return .mz3_30
        case "2PDE": return .mzMix25
        case "1RDA", "1RDF": return .mmax2_110P
        default: return current
        }
    }
}
