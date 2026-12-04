import Foundation
import CoreBluetooth

enum VehicleBleError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let text): return text
        }
    }
}

struct VehicleIdentity {
    let serialBytes: Data
    let serial: String
    let authParameter: Data
    let savedKey: Bool
}

protocol OtaListener: AnyObject {
    func onStage(_ message: String)
    func onProgress(percent: Int, packetIndex: Int, packetCount: Int)
    /// Completion hook. Android used the returned future's `whenComplete`; the
    /// Swift port reports the same event here, always on the main queue.
    func onFinished(error: Error?)
}

extension OtaListener {
    func onFinished(error: Error?) {}
}

/// Port of VehicleBleClient.java — GATT transport, Encryption2 handshake,
/// DIS/TFT IAP firmware writes and handle light commands.
///
/// Threading model mirrors the Android original: one serial queue owns all
/// connection and cipher state and receives every CoreBluetooth delegate
/// callback. Callers that need a synchronised request/response (handshake,
/// pairing, OTA packets) block on a semaphore from their own thread, never
/// from the BLE queue, so delegate callbacks can always be delivered.
final class VehicleBleClient: NSObject {
    protocol Listener: AnyObject {
        func onStatus(_ message: String)
        func onLog(_ message: String)
        func onIdentity(_ identity: VehicleIdentity)
        func onAuthenticated()
        func onDisconnected(_ reason: String)
    }

    private static let disBoardId: UInt8 = 0x01
    private static let tftBoardId: UInt8 = 0x23
    private static let protocol2BtId: UInt8 = 0x3E
    private static let cmdIapBegin: UInt8 = 7
    private static let cmdIapWrite: UInt8 = 8
    private static let cmdIapCrc: UInt8 = 9
    private static let cmdIapReset: UInt8 = 10
    private static let cmdWriteNr: UInt8 = 3
    private static let disHandleRgb1Index: UInt8 = 142
    private static let disHandleRgb2Index: UInt8 = 157
    private static let disIapLength = 128
    private static let tftIapLength = 128
    private static let tftSmallPacketIntervalMs = 10
    private static let disBeginTimeoutMs = 3000.0
    private static let disWriteTimeoutMs = 5000.0
    private static let disCrcTimeoutMs = 5000.0
    private static let tftBeginTimeoutMs = 5000.0
    private static let tftWriteTimeoutMs = 5000.0
    private static let tftCrcTimeoutMs = 5000.0
    private static let iapGattCallbackWaitMs = 250.0
    private static let iapResetSettleMs = 1.5
    private static let handleRgbWriteIntervalMs = 0.12

    private static let serviceNordic = CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E")
    private static let txNordic = CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E")
    private static let rxNordic = CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E")
    private static let serviceNinebot = CBUUID(string: "6E400001-0000-0000-006E-696E65626F74")
    private static let txNinebot = CBUUID(string: "6E400002-0000-0000-006E-696E65626F74")
    private static let rxNinebot = CBUUID(string: "6E400003-0000-0000-006E-696E65626F74")

    private let listener: Listener
    private let queueKey = DispatchSpecificKey<UInt8>()
    private lazy var bleQueue: DispatchQueue = {
        let queue = DispatchQueue(label: "ninebot.ble")
        queue.setSpecific(key: queueKey, value: 1)
        return queue
    }()

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var tx: CBCharacteristic?
    private var rx: CBCharacteristic?

    private var encryption: NinebotEncryption2?
    private var deviceName = ""
    private var authParameter: Data?
    private var serialBytes: Data?
    private var serial = ""
    private var savedKey = false

    private var counter = 2
    private var highestReceived = -1
    private var authenticated = false
    private var writeInProgress = false
    private var receiveBuffer = Data()

    private var pending: PendingRequest?
    private var otaInProgress = false

    /// Signalled from `peripheralIsReady(toSendWriteWithoutResponse:)`.
    private let writeReady = DispatchSemaphore(value: 0)
    /// Set by `fail(_:)` so the pending `didDisconnectPeripheral` callback does
    /// not overwrite the real reason (e.g. a CBError) with a generic one. Only
    /// the first report reaches the listener.
    private var pendingDisconnectReason: String?
    /// The scan result's peripheral came from `BluetoothScanner`'s own
    /// `CBCentralManager`. A `CBPeripheral` is only reliably connectable through
    /// the manager that discovered it, so keep the identifier and resolve it on
    /// our central once it reaches `.poweredOn`.
    private var pendingPeripheralIdentifier: UUID?
    private var lastWriteError: Error?

    init(listener: Listener) {
        self.listener = listener
        super.init()
        bleQueue.setSpecific(key: queueKey, value: 1)
    }

    // MARK: - Public state

    var isAuthenticated: Bool { onQueue { authenticated } }

    var isOtaInProgress: Bool { onQueue { otaInProgress } }

    var hasVehicleIdentity: Bool { onQueue { !serial.isEmpty } }

    func maskedSerial() -> String {
        let value = onQueue { serial }
        guard value.count >= 4 else { return "****" }
        return "****" + String(value.suffix(4))
    }

    // MARK: - Connection

    /// Starts a fresh GATT connection. Mirrors connect(): all cipher state is
    /// reset before the central manager is created.
    func connect(peripheral target: CBPeripheral, advertisedName: String?) {
        let trimmed = (advertisedName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmed.isEmpty ? (target.name ?? "") : trimmed
        guard !resolvedName.isEmpty else {
            fail("蓝牙广播名称不可用，无法派生 Encryption2 初始密钥")
            return
        }

        onQueue {
            self.closeGatt()
            self.deviceName = resolvedName
            self.counter = 2
            self.highestReceived = -1
            self.authenticated = false
            self.writeInProgress = false
            self.encryption = nil
            self.authParameter = nil
            self.serialBytes = nil
            self.serial = ""
            self.savedKey = false
            self.receiveBuffer = Data()
            self.pending = nil
            self.otaInProgress = false
            self.peripheral = target
            target.delegate = self
        }

        onQueue { self.pendingDisconnectReason = nil }
        listener.onLog("selected_device_name=\(resolvedName) address=\(VehicleBleClient.maskAddress(target.identifier.uuidString))")
        listener.onStatus("正在建立 GATT 连接…")

        onQueue {
            self.pendingPeripheralIdentifier = target.identifier
            if self.central == nil {
                // The manager reports its state asynchronously through
                // centralManagerDidUpdateState, which performs the connect.
                self.central = CBCentralManager(delegate: self, queue: self.bleQueue)
            } else if self.central?.state == .poweredOn {
                self.connectPendingPeripheral()
            } else if self.central?.state == .unauthorized {
                self.fail("蓝牙权限被系统拒绝，请在设置中允许本应用使用蓝牙。")
            } else if self.central?.state == .unsupported {
                self.fail("此设备没有可用的蓝牙硬件。")
            } else {
                // poweredOff / resetting / unknown: the state callback retries.
                self.listener.onLog("等待蓝牙就绪（state=\(VehicleBleClient.describe(self.central?.state ?? .unknown))）")
            }
        }
    }

    /// Resolves the remembered identifier on our own central and connects.
    private func connectPendingPeripheral() {
        guard let manager = central, manager.state == .poweredOn else { return }
        guard let identifier = pendingPeripheralIdentifier else { return }
        let resolved = manager.retrievePeripherals(withIdentifiers: [identifier]).first
        guard let resolved else {
            fail("找不到该车辆（蓝牙缓存已失效），请重新扫描")
            return
        }
        onQueue {
            self.peripheral = resolved
            resolved.delegate = self
        }
        manager.connect(resolved, options: nil)
        startConnectWatchdog()
    }

    /// `CBCentralManager.connect` never times out; without this the UI can wait
    /// on "正在连接" forever when the vehicle is out of range.
    private func startConnectWatchdog() {
        let expected = pendingPeripheralIdentifier
        bleQueue.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self else { return }
            let stillPending = self.pendingPeripheralIdentifier == expected
                && self.peripheral?.state != .connected
            guard stillPending else { return }
            self.fail("连接车辆超时，请确认车辆通电且在附近后重试")
        }
    }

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

    func disconnect() {
        disconnect(reason: "已断开车辆连接")
    }

    private func disconnect(reason: String) {
        let alreadyReported = onQueue { () -> Bool in
            let reported = self.pendingDisconnectReason != nil
            self.pendingDisconnectReason = reason
            self.authenticated = false
            self.completeExceptionally(VehicleBleError.message("Bluetooth disconnected"))
            self.closeGatt()
            return reported
        }
        guard !alreadyReported else { return }
        listener.onDisconnected(reason)
    }

    private func closeGatt() {
        if let target = peripheral, let manager = central {
            manager.cancelPeripheralConnection(target)
        }
        peripheral?.delegate = nil
        peripheral = nil
        // Forget the target too, otherwise a later state change would reconnect
        // to a vehicle the user explicitly disconnected from.
        pendingPeripheralIdentifier = nil
        tx = nil
        rx = nil
        receiveBuffer = Data()
        writeInProgress = false
    }

    static func maskAddress(_ value: String) -> String {
        let trimmed = value.replacingOccurrences(of: "-", with: "")
        guard trimmed.count > 5 else { return "****" }
        return "****" + String(trimmed.suffix(5))
    }

    // MARK: - Handshake

    /// Blocks the calling thread (never the BLE queue) until the vehicle
    /// answers the precomm exchange.
    func startHandshake() throws {
        let name = onQueue { deviceName }
        guard let cipher = NinebotEncryption2(bluetoothName: name) as NinebotEncryption2? else {
            throw VehicleBleError.message("Encryption2 初始化失败")
        }
        onQueue { self.encryption = cipher }
        listener.onStatus("蓝牙通道已连接，正在识别车辆…")
        try precomm()
    }

    private func precomm() throws {
        let request = try newPending(timeout: 6.0, isInitial: true) { frame in
            frame.count >= 37 && frame[3] == 0x04 && frame[5] == 0x5B
        }
        do {
            try sendInitial(Data([0x5A, 0xA5, 0x00, 0x3E, 0x04, 0x5B, 0x00]))
        } catch {
            // A failed write must not leave `pending` occupied, or every later
            // request fails with "上一条 BLE 请求尚未完成".
            completeExceptionally(error)
            throw error
        }
        let frame = try awaitRequest(request, label: "车辆身份读取")

        let hasSavedKey = frame[6] != 0
        let auth = Data(frame[7..<23])
        let serialData = Data(frame[23..<37])
        var text = String(decoding: serialData, as: UTF8.self)
        text = text.replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased()
        guard text.range(of: "^[A-Z0-9]{14}$", options: .regularExpression) != nil else {
            throw VehicleBleError.message("车辆未返回有效的 14 字节序列号")
        }

        onQueue {
            self.savedKey = hasSavedKey
            self.authParameter = auth
            self.serialBytes = serialData
            self.serial = text
        }
        listener.onIdentity(VehicleIdentity(
            serialBytes: serialData,
            serial: text,
            authParameter: auth,
            savedKey: hasSavedKey
        ))
    }

    /// Logs in with a previously stored pairing secret.
    func login(identity: VehicleIdentity, key16: Data) throws {
        guard onQueue({ savedKey }) else {
            throw VehicleBleError.message("车辆没有已保存的 BLE 密码，请先临时配对")
        }
        listener.onStatus("正在使用本机保存的密钥认证…")
        onQueue {
            try? self.encryption?.establish(password16: key16, auth16: identity.authParameter)
            self.counter = 2
            self.highestReceived = -1
        }
        try authenticate(identity: identity)
    }

    /// Temporary pairing: writes a new BLE password to the vehicle. The caller
    /// is expected to run this off the main thread; completion fires on main.
    func pair(identity: VehicleIdentity, completion: @escaping (Result<Data, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let key = try self.performPair(identity: identity)
                DispatchQueue.main.async { completion(.success(key)) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    private func performPair(identity: VehicleIdentity) throws -> Data {
        var secret = NinebotEncryption2.randomBytes(32)
        defer { secret.resetBytes(in: 0..<secret.count) }

        onQueue {
            try? self.encryption?.establish(password16: Data(secret.prefix(16)), auth16: identity.authParameter)
            self.counter = 2
            self.highestReceived = -1
        }
        listener.onStatus("正在准备临时配对…")

        let frame = Data([0x5A, 0xA5, 0x0E, 0x3E, 0x04, 0x5D, 0x00]) + identity.serialBytes
        for attempt in 0..<3 {
            _ = try sendEncryptedNoWait(frame, gattCallbackWaitMs: 1500)
            if attempt < 2 {
                Thread.sleep(forTimeInterval: 0.51)
            }
        }
        return try sendPairingRequest(secret: secret, identity: identity)
    }

    private func sendPairingRequest(secret: Data, identity: VehicleIdentity) throws -> Data {
        onQueue {
            try? self.encryption?.establishPairing(auth16: identity.authParameter)
            self.highestReceived = -1
        }
        let request = try newPending(
            timeout: 60.0,
            isInitial: false,
            interim: { [weak self] frame in
                if frame[6] == 0 {
                    self?.listener.onStatus("请在车辆按键上确认配对，最多等待 60 秒…")
                }
            },
            predicate: { frame in
                frame.count >= 7 && frame[3] == 0x04 && frame[5] == 0x5C && frame[6] != 0
            }
        )
        let payload = Data([0x5A, 0xA5, 0x20, 0x3E, 0x04, 0x5C, 0x00]) + secret
        _ = try sendEncryptedNoWait(payload, gattCallbackWaitMs: 1500)
        listener.onStatus("配对请求已发送，请在车辆按键上确认…")

        let reply = try awaitRequest(request, label: "配对应答")
        guard reply[6] == 1 else {
            throw VehicleBleError.message("车辆拒绝临时配对")
        }
        onQueue {
            try? self.encryption?.establish(password16: Data(secret.prefix(16)), auth16: identity.authParameter)
        }
        try authenticate(identity: identity)
        return Data(secret.prefix(16))
    }

    private func authenticate(identity: VehicleIdentity) throws {
        let request = try newPending(timeout: 6.0, isInitial: false) { frame in
            frame.count >= 7 && frame[3] == 0x04 && frame[5] == 0x5D
        }
        let frame = Data([0x5A, 0xA5, 0x0E, 0x3E, 0x04, 0x5D, 0x00]) + identity.serialBytes
        do {
            _ = try sendEncryptedNoWait(frame, gattCallbackWaitMs: 1500)
        } catch {
            completeExceptionally(error)
            throw error
        }
        let reply = try awaitRequest(request, label: "认证应答")
        guard reply[6] == 1 else {
            throw VehicleBleError.message("车辆拒绝认证")
        }
        onQueue { self.authenticated = true }
        listener.onAuthenticated()
    }

    // MARK: - Handle light

    func setHandleRgbColors(rgb1: Data, rgb2: Data) throws {
        guard onQueue({ authenticated }) else {
            throw VehicleBleError.message("车辆尚未完成 Encryption2 认证")
        }
        guard !onQueue({ otaInProgress }) else {
            throw VehicleBleError.message("已有固件操作正在执行")
        }
        guard rgb1.count == 4, rgb2.count == 4 else {
            throw VehicleBleError.message("灯条颜色必须为 4 字节 RGBA/RGBW 数据")
        }
        guard onQueue({ pending == nil }) else {
            throw VehicleBleError.message("上一条 BLE 请求尚未完成")
        }
        onQueue { self.otaInProgress = true }
        defer { onQueue { self.otaInProgress = false } }

        _ = try sendEncryptedNoWait(
            try VehicleBleClient.buildBoardPlainFrame(
                boardId: VehicleBleClient.disBoardId,
                command: VehicleBleClient.cmdWriteNr,
                index: VehicleBleClient.disHandleRgb1Index,
                data: rgb1
            ),
            gattCallbackWaitMs: VehicleBleClient.iapGattCallbackWaitMs
        )
        Thread.sleep(forTimeInterval: VehicleBleClient.handleRgbWriteIntervalMs)
        _ = try sendEncryptedNoWait(
            try VehicleBleClient.buildBoardPlainFrame(
                boardId: VehicleBleClient.disBoardId,
                command: VehicleBleClient.cmdWriteNr,
                index: VehicleBleClient.disHandleRgb2Index,
                data: rgb2
            ),
            gattCallbackWaitMs: VehicleBleClient.iapGattCallbackWaitMs
        )
    }

    // MARK: - OTA entry points

    func startDisOta(firmware: Data, listener otaListener: OtaListener) throws {
        try requireOtaStart(firmware: firmware, label: "DIS 固件为空")
        let cipher = onQueue { encryption }
        guard cipher != nil else {
            throw VehicleBleError.message("车辆尚未完成 Encryption2 认证")
        }
        onQueue { self.otaInProgress = true }
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try self.runDisOta(firmware: firmware, otaListener: otaListener)
                DispatchQueue.main.async { otaListener.onFinished(error: nil) }
            } catch {
                self.finishOta(error: error, otaListener: otaListener)
            }
        }
    }

    func startTftOta(firmware: Data, listener otaListener: OtaListener) throws {
        try requireOtaStart(firmware: firmware, label: "TFT 固件为空")
        guard onQueue({ encryption != nil }) else {
            throw VehicleBleError.message("车辆尚未完成 Encryption2 认证")
        }
        onQueue { self.otaInProgress = true }
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try self.runTftOta(firmware: firmware, otaListener: otaListener)
                DispatchQueue.main.async { otaListener.onFinished(error: nil) }
            } catch {
                self.finishOta(error: error, otaListener: otaListener)
            }
        }
    }

    private func requireOtaStart(firmware: Data, label: String) throws {
        guard onQueue({ authenticated }) else {
            throw VehicleBleError.message("车辆尚未完成 Encryption2 认证")
        }
        guard !onQueue({ otaInProgress }) else {
            throw VehicleBleError.message("已有 OTA 或诊断操作正在执行")
        }
        guard !firmware.isEmpty else {
            throw VehicleBleError.message(label)
        }
    }

    private func finishOta(error: Error, otaListener: OtaListener) {
        onQueue { self.otaInProgress = false }
        DispatchQueue.main.async { otaListener.onFinished(error: error) }
    }

    // MARK: - DIS OTA

    private func runDisOta(firmware: Data, otaListener: OtaListener) throws {
        let crc = VehicleBleClient.calculateIapCrc(firmware)
        let packetCount = (firmware.count + VehicleBleClient.disIapLength - 1) / VehicleBleClient.disIapLength
        otaListener.onStage("DIS OTA：trans_mode=1，IAP BEGIN，size=\(firmware.count)，packets=\(packetCount)")

        var beginPayload = Data()
        beginPayload.append(VehicleBleClient.littleEndianUInt32(UInt32(firmware.count)))
        let beginResponse = try sendBoardIapAndWait(
            boardId: VehicleBleClient.disBoardId,
            command: VehicleBleClient.cmdIapBegin,
            index: 0,
            data: beginPayload,
            timeoutMs: VehicleBleClient.disBeginTimeoutMs,
            stage: "DIS IAP BEGIN",
            minimumAckIndex: -1
        )
        try VehicleBleClient.requireIapSuccess(beginResponse, stage: "DIS IAP BEGIN")

        var retryCount = 0
        var packetIndex = 0
        while packetIndex < packetCount {
            let offset = packetIndex * VehicleBleClient.disIapLength
            let length = min(VehicleBleClient.disIapLength, firmware.count - offset)
            var chunk = Data(firmware[offset..<(offset + length)])
            if chunk.count < VehicleBleClient.disIapLength {
                chunk.append(Data(count: VehicleBleClient.disIapLength - chunk.count))
            }

            let response = try sendBoardIapAndWait(
                boardId: VehicleBleClient.disBoardId,
                command: VehicleBleClient.cmdIapWrite,
                index: UInt8(packetIndex & 0xFF),
                data: chunk,
                timeoutMs: VehicleBleClient.disWriteTimeoutMs,
                stage: "DIS IAP WRITE \(packetIndex)",
                minimumAckIndex: -1
            )
            let status = response[6]
            if status == 5 && retryCount < 3 {
                retryCount += 1
                otaListener.onStage("DIS 请求重传，第 \(packetIndex + 1) 包，重试 \(retryCount)/3")
                continue
            }
            if status != 0 {
                throw VehicleBleError.message("DIS IAP WRITE 失败，status=\(status)，packet=\(packetIndex)")
            }

            retryCount = 0
            packetIndex += 1
            let percent = min(99, packetIndex * 100 / packetCount)
            otaListener.onProgress(percent: percent, packetIndex: packetIndex, packetCount: packetCount)
        }

        otaListener.onStage("DIS 分包完成，发送 IAP CRC 0x" + String(format: "%08X", UInt32(bitPattern: crc)))
        let crcResponse = try sendBoardIapAndWait(
            boardId: VehicleBleClient.disBoardId,
            command: VehicleBleClient.cmdIapCrc,
            index: 0,
            data: VehicleBleClient.littleEndianUInt32(UInt32(bitPattern: crc)),
            timeoutMs: VehicleBleClient.disCrcTimeoutMs,
            stage: "DIS IAP CRC",
            minimumAckIndex: -1
        )
        try VehicleBleClient.requireIapSuccess(crcResponse, stage: "DIS IAP CRC")

        otaListener.onStage("DIS IAP CRC 成功，发送 IAP RESET")
        try sendBoardIapNoWait(
            boardId: VehicleBleClient.disBoardId,
            command: VehicleBleClient.cmdIapReset,
            index: 0,
            data: Data()
        )
        Thread.sleep(forTimeInterval: VehicleBleClient.iapResetSettleMs)
        otaListener.onProgress(percent: 100, packetIndex: packetCount, packetCount: packetCount)
        otaListener.onStage("DIS OTA 完成；若蓝牙断开，等待仪表重启")
        onQueue { self.otaInProgress = false }
    }

    // MARK: - TFT OTA

    private func runTftOta(firmware: Data, otaListener: OtaListener) throws {
        let md5 = NinebotEncryption2.md5(firmware)
        let crc = VehicleBleClient.calculateIapCrc(firmware)
        otaListener.onStage("TFT OTA：trans_mode=5，IAP BEGIN，size=\(firmware.count)")

        var beginPayload = VehicleBleClient.littleEndianUInt32(UInt32(firmware.count))
        beginPayload.append(md5)
        let beginResponse = try sendBoardIapAndWait(
            boardId: VehicleBleClient.tftBoardId,
            command: VehicleBleClient.cmdIapBegin,
            index: 0,
            data: beginPayload,
            timeoutMs: VehicleBleClient.tftBeginTimeoutMs,
            stage: "TFT IAP BEGIN",
            minimumAckIndex: -1
        )
        try VehicleBleClient.requireIapSuccess(beginResponse, stage: "TFT IAP BEGIN")

        let beginData = VehicleBleClient.iapPayload(beginResponse)
        let newProtocol = beginData.count >= 3
        let responsePacketCount = newProtocol && beginData.count >= 2
            ? Int(beginData[1]) | (Int(beginData[2]) << 8)
            : 0
        var resumeIndex = 0
        if newProtocol && beginData.count >= 7 && (beginData[6] & 0x80) == 0 {
            resumeIndex = Int(VehicleBleClient.readIntLe(beginData, offset: 3))
        }

        let packetCount = (firmware.count + VehicleBleClient.tftIapLength - 1) / VehicleBleClient.tftIapLength
        var packetIndex = resumeIndex > 0 ? resumeIndex + 1 : 0
        guard packetIndex >= 0, packetIndex <= packetCount else {
            throw VehicleBleError.message("TFT 断点索引非法：\(resumeIndex)/\(packetCount)")
        }
        otaListener.onStage(
            "TFT IAP BEGIN 成功；responsePackCount=\(responsePacketCount)，resumeIndex=\(resumeIndex)，共 \(packetCount) 包"
        )

        var retryCount = 0
        var lastPercent = -1
        while packetIndex < packetCount {
            let offset = packetIndex * VehicleBleClient.tftIapLength
            let length = min(VehicleBleClient.tftIapLength, firmware.count - offset)
            let chunk = Data(firmware[offset..<(offset + length)])
            let needResponse = !newProtocol
                || responsePacketCount == 0
                || (packetIndex + 1) % responsePacketCount == 0
                || packetIndex == packetCount - 1
            let indexField: UInt8 = !newProtocol
                ? UInt8(packetIndex & 0xFF)
                : UInt8(responsePacketCount > 0 ? packetIndex % responsePacketCount : 0)

            var ackStatus: UInt8 = 0
            var acknowledgedIndex = packetIndex
            if needResponse {
                let minimumAckIndex = newProtocol && responsePacketCount > 0
                    ? max(0, packetIndex - responsePacketCount + 1)
                    : packetIndex
                let response = try sendBoardIapAndWait(
                    boardId: VehicleBleClient.tftBoardId,
                    command: VehicleBleClient.cmdIapWrite,
                    index: indexField,
                    data: chunk,
                    timeoutMs: VehicleBleClient.tftWriteTimeoutMs,
                    stage: "TFT IAP WRITE \(packetIndex)",
                    minimumAckIndex: minimumAckIndex
                )
                ackStatus = response[6]
                let responseData = VehicleBleClient.iapPayload(response)
                if responseData.count >= 4 {
                    acknowledgedIndex = Int(VehicleBleClient.readIntLe(responseData, offset: 0))
                }
            } else {
                try sendBoardIapNoWait(
                    boardId: VehicleBleClient.tftBoardId,
                    command: VehicleBleClient.cmdIapWrite,
                    index: indexField,
                    data: chunk
                )
            }

            if ackStatus == 5 && retryCount < 3 {
                retryCount += 1
                packetIndex = acknowledgedIndex >= 0 && acknowledgedIndex < packetCount
                    ? acknowledgedIndex + 1
                    : packetIndex + 1
                otaListener.onStage("TFT 请求重传；已重试 \(retryCount)/3，从包 \(packetIndex) 继续")
                continue
            }
            if ackStatus != 0 {
                throw VehicleBleError.message("TFT IAP WRITE 失败，status=\(ackStatus)，packet=\(packetIndex)")
            }

            retryCount = 0
            packetIndex += 1
            let percent = min(99, packetIndex * 100 / packetCount)
            if percent != lastPercent || packetIndex == packetCount {
                otaListener.onProgress(percent: percent, packetIndex: packetIndex, packetCount: packetCount)
                lastPercent = percent
            }
            if packetIndex < packetCount {
                Thread.sleep(forTimeInterval: Double(VehicleBleClient.tftSmallPacketIntervalMs) / 1000.0)
            }
        }

        otaListener.onStage("TFT 分包完成，发送 IAP CRC 0x" + String(format: "%08X", UInt32(bitPattern: crc)))
        let crcResponse = try sendBoardIapAndWait(
            boardId: VehicleBleClient.tftBoardId,
            command: VehicleBleClient.cmdIapCrc,
            index: 0,
            data: VehicleBleClient.littleEndianUInt32(UInt32(bitPattern: crc)),
            timeoutMs: VehicleBleClient.tftCrcTimeoutMs,
            stage: "TFT IAP CRC",
            minimumAckIndex: -1
        )
        try VehicleBleClient.requireIapSuccess(crcResponse, stage: "TFT IAP CRC")

        otaListener.onStage("TFT IAP CRC 成功，发送 IAP RESET")
        try sendBoardIapNoWait(
            boardId: VehicleBleClient.tftBoardId,
            command: VehicleBleClient.cmdIapReset,
            index: 0,
            data: Data()
        )
        Thread.sleep(forTimeInterval: VehicleBleClient.iapResetSettleMs)
        otaListener.onProgress(percent: 100, packetIndex: packetCount, packetCount: packetCount)
        otaListener.onStage("TFT OTA 完成；若蓝牙断开，等待仪表重启")
        onQueue { self.otaInProgress = false }
    }

    // MARK: - IAP helpers

    private func sendBoardIapAndWait(
        boardId: UInt8,
        command: UInt8,
        index: UInt8,
        data: Data,
        timeoutMs: Double,
        stage: String,
        minimumAckIndex: Int
    ) throws -> Data {
        let request = try newPending(timeout: timeoutMs / 1000.0, isInitial: false) { frame in
            frame.count >= 7
                && frame[3] == boardId
                && frame[4] == VehicleBleClient.protocol2BtId
                && VehicleBleClient.isIapAckCommand(frame[5])
                && VehicleBleClient.isMatchingIapAck(frame, minimumAckIndex: minimumAckIndex)
        }
        do {
            try sendEncryptedRequest(
                try VehicleBleClient.buildBoardPlainFrame(boardId: boardId, command: command, index: index, data: data),
                request: request
            )
            return try awaitRequest(request, label: stage)
        } catch {
            completeExceptionally(error)
            throw VehicleBleError.message(stage + " 失败：" + VehicleBleClient.safeMessage(error))
        }
    }

    private func sendBoardIapNoWait(boardId: UInt8, command: UInt8, index: UInt8, data: Data) throws {
        _ = try sendEncryptedNoWait(
            VehicleBleClient.buildBoardPlainFrame(boardId: boardId, command: command, index: index, data: data),
            gattCallbackWaitMs: VehicleBleClient.iapGattCallbackWaitMs
        )
    }

    /// The length byte is a single octet, so an oversized payload would silently
    /// truncate the frame instead of failing. Callers all pass 128-byte IAP
    /// chunks; this guards against a regression and beats `precondition`, which
    /// also crashes Release builds.
    static func buildBoardPlainFrame(
        boardId: UInt8,
        command: UInt8,
        index: UInt8,
        data: Data
    ) throws -> Data {
        guard data.count <= 255 else {
            throw VehicleBleError.message("IAP 单包数据超过 255 字节")
        }
        var frame = Data([
            0x5A, 0xA5, UInt8(data.count), protocol2BtId, boardId, command, index,
        ])
        frame.append(data)
        return frame
    }

    static func isIapAckCommand(_ command: UInt8) -> Bool {
        command >= cmdIapBegin && command <= 11
    }

    static func isMatchingIapAck(_ frame: Data, minimumAckIndex: Int) -> Bool {
        if minimumAckIndex < 0 || frame[6] != 0 { return true }
        if frame.count < 11 { return true }
        return readIntLe(frame, offset: 7) >= minimumAckIndex
    }

    private static func requireIapSuccess(_ response: Data, stage: String) throws {
        guard response.count >= 7 else {
            throw VehicleBleError.message(stage + " 应答过短")
        }
        if response[6] != 0 {
            throw VehicleBleError.message(stage + " 被设备拒绝，status=\(response[6])")
        }
    }

    static func iapPayload(_ response: Data) -> Data {
        response.count <= 7 ? Data() : Data(response[7...])
    }

    static func calculateIapCrc(_ data: Data) -> Int32 {
        var sum: Int32 = 0
        for value in data {
            sum = sum &+ Int32(value)
        }
        return ~sum
    }

    private static func readIntLe(_ data: Data, offset: Int) -> Int32 {
        guard offset + 3 < data.count else { return 0 }
        let raw = UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
        return Int32(bitPattern: raw)
    }

    private static func littleEndianUInt32(_ value: UInt32) -> Data {
        Data([
            UInt8(value & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 24) & 0xFF),
        ])
    }

    private static func safeMessage(_ error: Error) -> String {
        error.localizedDescription
    }

    // MARK: - Pending request machinery

    private final class PendingRequest {
        let predicate: (Data) -> Bool
        let isInitial: Bool
        let interim: ((Data) -> Void)?
        var requestCounter = -1
        private let gate = DispatchSemaphore(value: 0)
        private var result: Result<Data, Error>?

        init(predicate: @escaping (Data) -> Bool, isInitial: Bool, interim: ((Data) -> Void)?) {
            self.predicate = predicate
            self.isInitial = isInitial
            self.interim = interim
        }

        func resolve(_ value: Result<Data, Error>) {
            if result != nil { return }
            result = value
            gate.signal()
        }

        func wait(seconds: Double) -> Result<Data, Error> {
            _ = gate.wait(timeout: .now() + seconds)
            return result ?? .failure(VehicleBleError.message("车辆响应超时，已断开连接"))
        }
    }

    private func newPending(
        timeout: Double,
        isInitial: Bool,
        interim: ((Data) -> Void)? = nil,
        predicate: @escaping (Data) -> Bool
    ) throws -> PendingRequest {
        let request = PendingRequest(predicate: predicate, isInitial: isInitial, interim: interim)
        try onQueue {
            if self.pending != nil {
                throw VehicleBleError.message("上一条 BLE 请求尚未完成")
            }
            self.pending = request
            self.bleQueue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self, let current = self.pending, current === request else { return }
                self.pending = nil
                request.resolve(.failure(VehicleBleError.message("车辆响应超时；连接已停止以确保状态确定")))
                self.fail("车辆响应超时，已断开连接")
            }
        }
        return request
    }

    private func completeExceptionally(_ error: Error) {
        onQueue {
            self.pending?.resolve(.failure(error))
            self.pending = nil
        }
    }

    private func awaitRequest(_ request: PendingRequest, label: String) throws -> Data {
        switch request.wait(seconds: 65.0) {
        case .success(let data):
            return data
        case .failure(let error):
            throw VehicleBleError.message(error.localizedDescription)
        }
    }

    // MARK: - Send helpers

    private func sendInitial(_ plain: Data) throws {
        let cipher = onQueue { encryption }
        guard let cipher else { throw VehicleBleError.message("Encryption2 初始化失败") }
        let wire = try cipher.encryptInitial(plainFrame: plain)
        try writeWire(wire, gattCallbackWaitMs: 1500)
    }

    @discardableResult
    private func sendEncryptedNoWait(_ plain: Data, gattCallbackWaitMs: Double) throws -> Int {
        let value = try onQueue { () -> (Int, Data) in
            guard let cipher = self.encryption else {
                throw VehicleBleError.message("Encryption2 初始化失败")
            }
            self.counter += 1
            let requestCounter = self.counter - 1
            if requestCounter > 0xFFFF {
                throw VehicleBleError.message("Encryption2 counter exhausted")
            }
            return (requestCounter, try cipher.encryptFrame(counter: requestCounter, plainFrame: plain))
        }
        try writeWire(value.1, gattCallbackWaitMs: gattCallbackWaitMs)
        return value.0
    }

    private func sendEncryptedRequest(_ plain: Data, request: PendingRequest) throws {
        let value = try onQueue { () -> (Int, Data) in
            guard let cipher = self.encryption else {
                throw VehicleBleError.message("Encryption2 初始化失败")
            }
            self.counter += 1
            let requestCounter = self.counter - 1
            if requestCounter > 0xFFFF {
                throw VehicleBleError.message("Encryption2 counter exhausted")
            }
            return (requestCounter, try cipher.encryptFrame(counter: requestCounter, plainFrame: plain))
        }
        request.requestCounter = value.0
        try writeWire(value.1, gattCallbackWaitMs: 1500)
    }

    private func writeWire(_ wire: Data, gattCallbackWaitMs: Double) throws {
        let channel = try onQueue { () -> (CBPeripheral, CBCharacteristic) in
            guard let peripheral = self.peripheral, let tx = self.tx, self.central != nil else {
                throw VehicleBleError.message("蓝牙写入通道不可用")
            }
            return (peripheral, tx)
        }
        let target = channel.0
        let characteristic = channel.1
        let noResponse = characteristic.properties.contains(.writeWithoutResponse)

        if noResponse {
            // CoreBluetooth silently discards a without-response write while its
            // buffer is full, and there is no callback to say so. Wait for the
            // ready signal (`peripheralIsReady) instead of writing blind.
            var waited = 0
            while !target.canSendWriteWithoutResponse, waited < 200 {
                // Wait on the caller's thread, never on bleQueue: the ready
                // callback is delivered on bleQueue and would deadlock.
                _ = self.writeReady.wait(timeout: .now() + 0.01)
                waited += 1
            }
            guard target.canSendWriteWithoutResponse else {
                throw VehicleBleError.message("蓝牙发送队列已满，未能写入数据")
            }
            target.writeValue(wire, for: characteristic, type: .withoutResponse)
            return
        }

        onQueue {
            self.writeInProgress = true
            self.lastWriteError = nil
            target.writeValue(wire, for: characteristic, type: .withResponse)
        }
        let deadline = Date().addingTimeInterval(gattCallbackWaitMs / 1000.0)
        while onQueue({ self.writeInProgress }) {
            if Date() >= deadline {
                // Do NOT treat this as success: nothing confirms the frame left
                // the radio, and the caller would then wait for an ack that can
                // never arrive, reporting a misleading "response timeout".
                onQueue {
                    self.writeInProgress = false
                    self.lastWriteError = VehicleBleError.message("GATT 写回调超时")
                }
                break
            }
            Thread.sleep(forTimeInterval: 0.005)
        }
        if let error = onQueue({ self.lastWriteError }) {
            throw error
        }
    }

    // MARK: - Notification handling

    private func handleNotification(_ value: Data) {
        receiveBuffer.append(value)
        while true {
            guard let offset = VehicleBleClient.findFrameStart(receiveBuffer) else {
                if receiveBuffer.count > 512 { receiveBuffer = Data() }
                return
            }
            if offset > 0 {
                receiveBuffer.removeSubrange(0..<offset)
            }
            guard receiveBuffer.count >= 3 else { return }
            let payloadLength = Int(receiveBuffer[2])
            let wireLength = payloadLength + 13
            guard receiveBuffer.count >= wireLength else { return }
            let wire = Data(receiveBuffer.prefix(wireLength))
            receiveBuffer.removeSubrange(0..<wireLength)
            dispatchFrame(wire)
        }
    }

    private static func findFrameStart(_ buffer: Data) -> Int? {
        guard buffer.count >= 2 else { return nil }
        for index in 0..<(buffer.count - 1) where buffer[index] == 0x5A && buffer[index + 1] == 0xA5 {
            return index
        }
        return nil
    }

    private func dispatchFrame(_ wire: Data) {
        guard let request = pending else { return }
        let cipher = onQueue { encryption }
        guard let cipher else { return }

        var decoded: DecryptedFrame?
        do {
            if request.isInitial {
                let plain = try cipher.decryptInitial(wire)
                decoded = DecryptedFrame(counter: 0, valid: true, plain: plain)
            } else {
                decoded = try cipher.decryptFrame(wire)
            }
        } catch {
            fail("车辆响应解析失败：" + error.localizedDescription)
            return
        }
        guard let frame = decoded else { return }
        guard frame.valid else {
            fail("车辆响应 MAC 校验失败")
            return
        }

        if !request.isInitial {
            if frame.counter <= onQueue({ highestReceived }) { return }
            onQueue {
                self.highestReceived = frame.counter
                self.counter = max(self.counter, frame.counter + 1)
            }
        }

        let plain = frame.plain
        guard plain.count >= 7, plain.count == Int(plain[2]) + 7 else {
            fail("车辆响应长度字段不一致")
            return
        }

        if request.predicate(plain) {
            onQueue { self.pending = nil }
            request.resolve(.success(plain))
        } else {
            request.interim?(plain)
        }
    }

    private func fail(_ message: String) {
        listener.onLog(message)
        disconnect(reason: message)
    }

    // MARK: - Queue helpers

    @discardableResult
    private func onQueue<T>(_ body: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            return try body()
        }
        return try bleQueue.sync(execute: body)
    }
}

// MARK: - CBCentralManagerDelegate

extension VehicleBleClient: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        listener.onLog("central state=\(VehicleBleClient.describe(central.state))")
        switch central.state {
        case .poweredOn:
            // A connection requested while the radio was still starting (or
            // before the manager finished powering on) lands here.
            if onQueue({ pendingPeripheralIdentifier }) != nil {
                onQueue { self.connectPendingPeripheral() }
            }
        case .unauthorized:
            fail("蓝牙权限被系统拒绝，请在设置中允许本应用使用蓝牙。")
        case .unsupported:
            fail("此设备没有可用的蓝牙硬件。")
        case .poweredOff:
            if onQueue({ pendingPeripheralIdentifier }) != nil {
                fail("蓝牙已关闭，请开启蓝牙后重新连接。")
            }
        default:
            break
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        onQueue { self.pendingPeripheralIdentifier = nil }
        listener.onStatus("GATT 已连接，正在协商 MTU…")
        let mtu = peripheral.maximumWriteValueLength(for: .withoutResponse)
        listener.onLog("MTU=\(mtu)（CoreBluetooth 协商结果）")
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        fail("GATT 连接失败：\(error?.localizedDescription ?? "未知原因")")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        onQueue { self.authenticated = false }
        // A `fail(_:)` that already cancelled the link keeps its own message;
        // otherwise surface the CBError so the cause is not lost.
        let fallback = error == nil
            ? "车辆蓝牙已断开"
            : "车辆蓝牙已断开：\(error!.localizedDescription)"
        let alreadyReported = onQueue { () -> Bool in
            let reported = self.pendingDisconnectReason != nil
            if !reported { self.pendingDisconnectReason = fallback }
            return reported
        }
        guard !alreadyReported else { return }
        listener.onDisconnected(fallback)
    }
}

// MARK: - CBPeripheralDelegate

extension VehicleBleClient: CBPeripheralDelegate {
    /// CoreBluetooth only restores `canSendWriteWithoutResponse` after this
    /// callback fires, so without it the without-response path would stall and
    /// eventually write into a full buffer, which is silently dropped.
    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        writeReady.signal()
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        if let error {
            fail("服务发现失败：\(error.localizedDescription)")
            return
        }
        guard let services = peripheral.services else { return }

        var chosenService: CBService?
        var txUuid = VehicleBleClient.txNordic
        var rxUuid = VehicleBleClient.rxNordic
        if let nordic = services.first(where: { $0.uuid == VehicleBleClient.serviceNordic }) {
            chosenService = nordic
        } else if let ninebot = services.first(where: { $0.uuid == VehicleBleClient.serviceNinebot }) {
            chosenService = ninebot
            txUuid = VehicleBleClient.txNinebot
            rxUuid = VehicleBleClient.rxNinebot
        }

        guard let service = chosenService else {
            logGattInventory(services)
            fail("该设备没有官方 Ninebot GATT 服务；可能是选错 BLE 设备，未发送握手")
            return
        }
        listener.onLog("匹配 Ninebot service=\(service.uuid.uuidString)")
        peripheral.discoverCharacteristics(nil, for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error {
            fail("特征发现失败：\(error.localizedDescription)")
            return
        }
        guard let characteristics = service.characteristics else { return }
        let serviceUuid = service.uuid
        let txUuid = serviceUuid == VehicleBleClient.serviceNordic
            ? VehicleBleClient.txNordic
            : VehicleBleClient.txNinebot
        let rxUuid = serviceUuid == VehicleBleClient.serviceNordic
            ? VehicleBleClient.rxNordic
            : VehicleBleClient.rxNinebot

        let txCharacteristic = characteristics.first { $0.uuid == txUuid }
        let rxCharacteristic = characteristics.first { $0.uuid == rxUuid }
        guard let txCharacteristic, let rxCharacteristic else {
            logGattInventory(peripheral.services ?? [])
            fail("Ninebot GATT 服务存在，但没有预期的写入/通知特征")
            return
        }
        listener.onLog(String(
            format: "tx_properties=0x%02x rx_properties=0x%02x",
            txCharacteristic.properties.rawValue,
            rxCharacteristic.properties.rawValue
        ))
        // Writing with a type the characteristic does not support throws an
        // Objective-C exception that Swift cannot catch, so verify up front
        // rather than crashing the app on an unexpected GATT layout.
        let canWrite = txCharacteristic.properties.contains(.write)
            || txCharacteristic.properties.contains(.writeWithoutResponse)
        let canNotify = rxCharacteristic.properties.contains(.notify)
            || rxCharacteristic.properties.contains(.indicate)
        guard canWrite, canNotify else {
            logGattInventory(peripheral.services ?? [])
            fail(String(
                format: "GATT 特征属性不符：tx=0x%02x rx=0x%02x",
                txCharacteristic.properties.rawValue,
                rxCharacteristic.properties.rawValue
            ))
            return
        }
        onQueue {
            self.tx = txCharacteristic
            self.rx = rxCharacteristic
        }
        peripheral.setNotifyValue(true, for: rxCharacteristic)
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard characteristic === onQueue({ self.rx }) else { return }
        if let error {
            fail("启用车辆通知失败：\(error.localizedDescription)")
            return
        }
        guard characteristic.isNotifying else {
            fail("启用车辆通知失败：状态未生效")
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            do {
                try self.startHandshake()
            } catch {
                self.fail(error.localizedDescription)
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let value = characteristic.value else { return }
        handleNotification(value)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        onQueue {
            self.writeInProgress = false
            self.lastWriteError = error.map { VehicleBleError.message("GATT 写入失败：\($0.localizedDescription)") }
        }
        if let error {
            listener.onLog("GATT write error=\(error.localizedDescription)")
        }
    }

    func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor descriptor: CBDescriptor,
        error: Error?
    ) {
        onQueue { self.writeInProgress = false }
    }

    private func logGattInventory(_ services: [CBService]) {
        for (index, service) in services.enumerated() {
            listener.onLog("GATT service[\(index)] \(service.uuid.uuidString)")
            for characteristic in service.characteristics ?? [] {
                listener.onLog(String(
                    format: "  char %@ properties=0x%02x",
                    characteristic.uuid.uuidString,
                    characteristic.properties.rawValue
                ))
            }
        }
    }
}
