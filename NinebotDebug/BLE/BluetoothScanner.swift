import Combine
import CoreBluetooth
import Foundation

/// One row of the scan result list — the iOS counterpart of
/// `VehicleHandshakeActivity.ScanHit`.
struct ScanHit {
    let peripheral: CBPeripheral
    let advertisedName: String?
    let rssi: Int
    let services: [CBUUID]
    let manufacturerIds: [UInt16]

    var identifier: UUID { peripheral.identifier }

    var shortAddress: String {
        let value = peripheral.identifier.uuidString.replacingOccurrences(of: "-", with: "")
        guard value.count >= 5 else { return "****" }
        return "****" + String(value.suffix(5))
    }

    var displayName: String {
        guard let advertisedName, !advertisedName.isEmpty else { return "(unnamed)" }
        return advertisedName
    }

    var modelLabel: String? {
        guard let advertisedName, !advertisedName.isEmpty else { return nil }
        return VehicleModelCatalog.scanLabel(advertisedName)
    }

    /// Multi-line label for the chooser dialog. Mirrors `inventoryLabel()`.
    var inventoryLabel: String {
        var lines: [String] = []
        if let modelLabel {
            lines.append(modelLabel)
        }
        var detail = "\(displayName)  \(rssi) dBm  [\(shortAddress)]"
        if let advertisedName, advertisedName.hasPrefix("NBNavi") {
            detail += " 仪表导航通道"
        }
        if !manufacturerIds.isEmpty {
            let codes = manufacturerIds.prefix(2).map { String(format: "0x%04X", $0) }
            detail += " mfg=" + codes.joined(separator: ",")
        }
        if !services.isEmpty {
            let names = services.prefix(2).map { uuid -> String in
                let text = uuid.uuidString
                return text.count > 18 ? String(text.prefix(18)) : text
            }
            detail += " svc=" + names.joined(separator: ",")
        }
        lines.append(detail)
        return lines.joined(separator: "\n")
    }

    /// `isVehicleCandidate()`: named advertisements whose serial prefix is known,
    /// or the `0W…` fallback pattern. `NBNavi` is the dashboard's nav channel and
    /// never a writable target.
    var isVehicleCandidate: Bool {
        guard let name = advertisedName, !name.isEmpty else { return false }
        if name.hasPrefix("NBNavi") { return false }
        if VehicleModelCatalog.isKnownSerial(name) { return true }
        return name.range(of: "^0W[A-Z0-9]{12}$", options: .regularExpression) != nil
    }

    /// Looser variant used only when the strict rule rejects every hit.
    ///
    /// Android's `isKnownSerial` demands exactly 15 characters while the serial
    /// read during the handshake is 14, so a vehicle only survives the strict
    /// filter via the 14-character `0W…` fallback. iOS adds a second trap:
    /// CoreBluetooth frequently omits `CBAdvertisementDataLocalNameKey`, which
    /// turns every row into `(unnamed)`. Accepting "known 4-char code + 12…16
    /// alphanumerics" keeps real vehicles reachable instead of silently
    /// presenting an empty list.
    var isLikelyVehicle: Bool {
        guard let name = advertisedName, !name.isEmpty else { return false }
        if name.hasPrefix("NBNavi") { return false }
        let normalized = VehicleModelCatalog.normalize(name)
        guard (12...16).contains(normalized.count) else { return false }
        guard normalized.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return false }
        return VehicleModelCatalog.match(normalized) != nil
    }
}

/// Wraps `CBCentralManager` scanning with the original's fixed 8-second window
/// and its "collect everything, filter afterwards" behaviour.
final class BluetoothScanner: NSObject {

    enum Failure: LocalizedError {
        case bluetoothOff
        case unauthorized
        case unsupported
        case alreadyScanning
        case notReady

        var errorDescription: String? {
            switch self {
            case .bluetoothOff: return "请先开启系统蓝牙。"
            case .unauthorized: return "蓝牙权限被系统拒绝，请在设置中允许本应用使用蓝牙。"
            case .unsupported: return "此设备没有可用的蓝牙硬件。"
            case .alreadyScanning: return "扫描正在进行，请等待本次扫描结束。"
            case .notReady: return "蓝牙尚未就绪，请稍后重试。"
            }
        }
    }

    /// Exposed so the caller can report why a scan could not start.
    var state: CBManagerState { central?.state ?? .unknown }

    static func describe(_ state: CBManagerState) -> String {
        switch state {
        case .poweredOn: return "poweredOn"
        case .poweredOff: return "poweredOff"
        case .unauthorized: return "unauthorized"
        case .unsupported: return "unsupported"
        case .resetting: return "resetting"
        case .unknown: return "unknown"
        @unknown default: return "unknown(\(state.rawValue))"
        }
    }

    static let scanDuration: TimeInterval = 8

    /// Fired once the collection window closes, already sorted by RSSI.
    var onFinish: (([ScanHit]) -> Void)?
    var onFailure: ((Failure) -> Void)?
    var onStateChange: ((CBManagerState) -> Void)?
    var onDiscover: ((ScanHit) -> Void)?
    /// Raw diagnostics: how many advertisements CoreBluetooth actually handed
    /// over, before the vehicle-name filter runs. Without this the screen looks
    /// identical whether the radio saw nothing or saw plenty and rejected them.
    var onLog: ((String) -> Void)?

    private(set) var isScanning = false
    private var unfiltered = false
    private var central: CBCentralManager?
    private var hits: [UUID: ScanHit] = [:]
    private var finishWorkItem: DispatchWorkItem?
    private var pendingStart: (() -> Void)?
    private var rawCount = 0

    func start(unfiltered: Bool) throws {
        guard !isScanning else {
            throw Failure.alreadyScanning
        }
        self.unfiltered = unfiltered
        hits.removeAll()
        rawCount = 0

        if central == nil {
            pendingStart = { [weak self] in
                guard let self else { return }
                do {
                    try self.beginScan()
                } catch {
                    self.onFailure?(error as? Failure ?? .notReady)
                }
            }
            // Creating the manager is asynchronous; the state arrives in
            // centralManagerDidUpdateState, which is where the scan starts.
            central = CBCentralManager(delegate: self, queue: .main)
            return
        }
        try beginScan()
    }

    func stop() {
        finishWorkItem?.cancel()
        finishWorkItem = nil
        guard isScanning else { return }
        isScanning = false
        central?.stopScan()
    }

    private func beginScan() throws {
        guard let central else {
            throw Failure.unsupported
        }
        switch central.state {
        case .poweredOn:
            break
        case .unauthorized:
            throw Failure.unauthorized
        case .unsupported:
            throw Failure.unsupported
        default:
            throw Failure.bluetoothOff
        }

        isScanning = true
        onLog?("scan start state=\(BluetoothScanner.describe(central.state)) services=nil")
        central.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )

        let item = DispatchWorkItem { [weak self] in
            self?.finish()
        }
        finishWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + BluetoothScanner.scanDuration, execute: item)
    }

    private func finish() {
        guard isScanning else { return }
        isScanning = false
        central?.stopScan()
        finishWorkItem = nil

        // Hand back everything the radio saw, sorted. The name filter belongs to
        // the caller (Android filters in finishScan) so the UI can still report
        // *what* was rejected instead of showing an identical empty screen.
        let collected = Array(hits.values).sorted { $0.rssi > $1.rssi }
        let named = collected.filter { ($0.advertisedName ?? "").isEmpty == false }
        onLog?("scan done raw=\(rawCount) unique=\(collected.count) named=\(named.count) unfiltered=\(unfiltered)")
        if !named.isEmpty {
            let names = named.prefix(4).map { $0.advertisedName ?? "" }.joined(separator: ",")
            onLog?("names=" + names)
        }
        onFinish?(collected)
    }

    private func record(_ peripheral: CBPeripheral, data: [String: Any], rssi: Int) {
        rawCount += 1
        let name = data[CBAdvertisementDataLocalNameKey] as? String
        let services = data[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let overflow = data[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID] ?? []
        let manufacturerData = data[CBAdvertisementDataManufacturerDataKey] as? Data
        var manufacturerIds: [UInt16] = []
        if let manufacturerData, manufacturerData.count >= 2 {
            // CoreBluetooth hands over the payload with the company identifier
            // little-endian at the front, which is what Android reported as a
            // key in ManufacturerSpecificData.
            let low = UInt16(manufacturerData[manufacturerData.startIndex])
            let high = UInt16(manufacturerData[manufacturerData.startIndex + 1])
            manufacturerIds.append(low | (high << 8))
        }

        let hit = ScanHit(
            peripheral: peripheral,
            advertisedName: (name ?? peripheral.name)?.trimmingCharacters(in: .whitespacesAndNewlines),
            rssi: rssi,
            services: services.isEmpty ? overflow : services,
            manufacturerIds: manufacturerIds
        )
        if hits[peripheral.identifier] == nil {
            onDiscover?(hit)
        }
        hits[peripheral.identifier] = hit
    }
}

extension BluetoothScanner: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        onStateChange?(central.state)
        guard pendingStart != nil else { return }
        pendingStart = nil
        if central.state == .poweredOn {
            try? beginScan()
        } else if central.state == .unauthorized {
            onFailure?(.unauthorized)
        } else if central.state == .unsupported {
            onFailure?(.unsupported)
        } else {
            onFailure?(.bluetoothOff)
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        guard isScanning else { return }
        // 127 is the "RSSI unavailable" sentinel; Android skipped those rows too.
        guard RSSI.intValue != 127, RSSI.intValue != 0 else { return }
        record(peripheral, data: advertisementData, rssi: RSSI.intValue)
    }
}
