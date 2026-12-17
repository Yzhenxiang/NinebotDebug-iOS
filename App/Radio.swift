import CoreBluetooth
import SwiftUI
import Security

/// 类描述：保存扫描到的广播及信号信息。
struct Device: Identifiable {
    /// 蓝牙外设
    let peripheral: CBPeripheral
    /// 广播名
    let name: String
    /// 信号强度
    let signal: Int
    /// 服务及厂商信息
    let details: String
    var id: UUID { peripheral.identifier }
    var code: String { String(name.uppercased().prefix(4)) }
    var model: String? { Catalog.shared.models[code] }
    var candidate: Bool {
        let upper = name.uppercased()
        return !name.hasPrefix("NBNavi") && ((model != nil && upper.range(of:"^[A-Z0-9]{12,16}$",options:.regularExpression) != nil) || upper.range(of:"^0W[A-Z0-9]{12}$",options:.regularExpression) != nil)
    }
}

/// 类描述：管理单车蓝牙连接、串行收发、配对及当前操作。
@MainActor final class Radio: NSObject, ObservableObject, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    private static let stageTimeout = 15
    private static let pairingTimeout = 60
    private static let handshakeTimeout = 6
    private static let preparationCount = 3
    private static let preparationDelay = 510
    private static let accepted: UInt8 = 1
    private static let waiting: UInt8 = 0
    let journal = ConnectionJournal()
    @Published private(set) var dualDevice: UUID?
    private var requested: VehicleChannel?
    private var step = LinkStep.connecting
    private var pendingServices = Set<ObjectIdentifier>()
    private var endpoints = [VehicleChannel: (CBCharacteristic, CBCharacteristic)]()
    @Published var profile = Profile.mix {
        didSet { if profile != oldValue { manualNetwork = nil } }
    }
    /// 当前认证车辆的手动热点资料，断线或切换车型时立即清除。
    @Published var manualNetwork: HotspotDetails?
    @Published var devices = [Device]()
    @Published var selected: Device?
    @Published var serial = ""
    @Published var ready = false
    @Published var busy = false
    @Published var scanning = false
    @Published var status = "开启蓝牙，发现附近车辆"
    @Published var logs = [String]()
    @Published var transfer: Transfer?
    @Published var speed: Bool?
    @Published var saved = false
    private(set) var epoch = UUID()
    private var central: CBCentralManager?
    private var scanAll = false
    private var wantsScan = false
    private var scanRaw = 0
    private var scanSeen = [UUID: String]()
    private var timer: Task<Void,Never>?
    private var tx: CBCharacteristic?
    private var rx: CBCharacteristic?
    private var crypto: Encryption2?
    private var stream = FrameBuffer()
    private var notificationCount = 0
    private var next = 2, highest = -1
    private var auth = Bytes(), sn = Bytes()
    private var response: AsyncThrowingStream<Bytes,Error>.Continuation?
    private var writeAck: AsyncThrowingStream<Bool,Error>.Continuation?
    private var mode: CBCharacteristicWriteType = .withoutResponse
    var maximum: Int { selected?.peripheral.maximumWriteValueLength(for:mode) ?? 0 }
    var usable: Bool { ready && !busy }
    var code: String { String(serial.prefix(4)) }
    var isMZ3: Bool { Profile.automatic[code] == .mz3 }

    /// 更新状态并保留最近的操作记录|text 状态描述
    func note(_ text: String) {
        status = text
        logs.append(Date.now.formatted(date:.omitted,time:.standard)+"  "+text)
        if logs.count > 300 { logs.removeFirst() }
    }
    /// 串行执行操作并隔离断线前的回调|job 异步任务
    func run(_ job: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        let token = epoch
        Task {
            guard token == epoch else { return }
            defer { if token == epoch { busy = false } }
            do { try await job() } catch { if token == epoch { note(error.localizedDescription) } }
        }
    }
    /// 请求扫描蓝牙外设|all 是否显示全部设备
    func scan(_ all: Bool) {
        guard selected == nil, !busy else { return }
        stopScan()
        journal.begin()
        step = .scanning
        trace(all ? "扫描全部设备" : "扫描九号车辆", result: "正在扫描")
        devices = []
        scanRaw = 0
        scanSeen = [:]
        scanAll = all
        wantsScan = true
        if let central { centralManagerDidUpdateState(central) }
        else { central = CBCentralManager(delegate:self,queue:.main) }
    }
    /// 停止扫描并取消计时
    func stopScan() {
        timer?.cancel()
        if scanning {
            central?.stopScan()
            let named = scanSeen.values.filter { !$0.isEmpty }
            trace("扫描结束：收到 \(scanRaw) 次广播，\(scanSeen.count) 台设备，\(named.count) 台有名称，显示 \(devices.count) 台",
                  result: "找到 \(devices.count) 台设备")
            note("已找到 \(devices.count) 台设备（[SCAN] raw=\(scanRaw) unique=\(scanSeen.count) named=\(named.count)）")
        }
        scanning = false
        wantsScan = false
    }
    /// 根据系统蓝牙授权和电源状态启动扫描|central 蓝牙管理器
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .unknown || central.state == .resetting { return }
        guard central.state == .poweredOn else {
            stopScan()
            close(central.state == .unauthorized ? "请在系统设置中允许蓝牙访问" : central.state == .unsupported ? "当前设备不支持蓝牙，请使用真机" : "请先打开蓝牙")
            return
        }
        guard wantsScan else { return }
        scanning = true
        trace("系统蓝牙可用，开始接收广播")
        note(scanAll ? "正在扫描全部设备…" : "正在查找九号车辆…")
        central.scanForPeripherals(withServices:nil,options:[CBCentralManagerScanOptionAllowDuplicatesKey:true])
        timer = Task { try? await Task.sleep(for:.seconds(10)); if !Task.isCancelled { stopScan() } }
    }
    /// 合并同一外设的多次广播|central 蓝牙管理器|peripheral 外设|info 广播字段|RSSI 信号强度
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData info: [String:Any], rssi RSSI: NSNumber) {
        guard scanning else { return }
        let signal = RSSI.intValue
        guard signal != 127, signal != 0 else { return }
        scanRaw += 1
        let old = devices.first { $0.id == peripheral.identifier }
        let name = (info[CBAdvertisementDataLocalNameKey] as? String ?? old?.name ?? peripheral.name ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        if !name.isEmpty || scanSeen[peripheral.identifier] == nil { scanSeen[peripheral.identifier] = name }
        var details = Set(old?.details.components(separatedBy:" · ").filter { !$0.isEmpty } ?? [])
        if let data = info[CBAdvertisementDataManufacturerDataKey] as? Data, data.count >= 2 { details.insert(String(format:"厂商 %04X",Bytes(data).getWord(0))) }
        let services = (info[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []) + (info[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID] ?? [])
        for id in services { details.insert(id.uuidString) }
        let d = Device(peripheral:peripheral,name:name,signal:signal,details:details.sorted().joined(separator:" · "))
        guard scanAll || d.candidate else { return }
        devices.removeAll { $0.id == d.id }
        devices.append(d)
        devices.sort { $0.signal > $1.signal }
    }
    /**
     * 方法描述：为一次连接绑定所选车辆和通道，按阶段计时。
     * @param device 选中的外设
     * @param channel 用户指定的串口，默认按原版优先级选择
     * @return 无
     */
    func connect(_ device: Device, channel: VehicleChannel? = nil) {
        guard !busy, selected == nil, !device.name.isEmpty, central?.state == .poweredOn else { return }
        stopScan()
        if dualDevice != device.id { dualDevice = nil }
        requested = channel
        selected = device
        if journal.active == nil { journal.begin() }
        let prefix = device.model == nil ? "未知" : device.code
        trace("选择车辆：\(prefix) · \(device.signal) dBm · 通道：\(channel?.rawValue ?? "自动")")
        if let match = Profile.automatic[device.code] { profile = match }
        devices = []
        busy = true
        enter(.connecting)
        device.peripheral.delegate = self
        central?.connect(device.peripheral)
    }
    /**
     * 方法描述：主动结束时保留已有故障摘要，异常断线时记录中断阶段。
     * @param reason 受控的系统或业务错误，空值表示用户主动断开
     * @return 无
     */
    func close(_ reason: String? = nil) {
        timer?.cancel()
        epoch = UUID()
        manualNetwork = nil
        let message = reason ?? "已断开连接"
        if journal.active != nil {
            trace("结束阶段：\(step.rawValue)")
            journal.finish(message, failed: reason != nil)
        }
        pendingServices.removeAll()
        endpoints.removeAll()
        requested = nil
        if let p = selected?.peripheral {
            p.delegate = nil
            if p.state != .disconnected { central?.cancelPeripheralConnection(p) }
        }
        response?.finish(throwing:Fault(message)); writeAck?.finish(throwing:Fault(message))
        response = nil; writeAck = nil; selected = nil; tx = nil; rx = nil
        stream = FrameBuffer(); crypto = nil; next = 2; highest = -1
        ready = false; saved = false; serial = ""; auth = []; sn = []; speed = nil
        if transfer?.running != true { busy = false }
        note(message)
    }
    /**
     * 方法描述：追加连接阶段记录，不采集普通业务日志。
     * @param text 不含设备名称或用户凭据的事件
     * @param result 可选的阶段结果
     * @param failed 是否为异常事件
     * @return 无
     */
    private func trace(_ text: String, result: String? = nil, failed: Bool = false) {
        journal.record(text, result: result, failed: failed)
    }

    /**
     * 方法描述：分别限制连接、服务发现和订阅耗时，防止早期流程占用后续超时额度。
     * @param stage 当前通信阶段
     * @return 无
     */
    private func enter(_ stage: LinkStep) {
        timer?.cancel()
        step = stage
        trace("\(stage.rawValue) · 超时 \(Self.stageTimeout) 秒", result: stage.rawValue)
        note("正在\(stage.rawValue)…")
        let token = epoch
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(Self.stageTimeout)) } catch { return }
            guard let self, !Task.isCancelled, token == epoch, step == stage else { return }
            close("\(stage.rawValue)超时")
        }
    }

    /**
     * 方法描述：建立链路后只查询受支持的串口服务。
     * @param central 蓝牙管理器
     * @param p 已连接外设
     * @return 无
     */
    func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        guard p === selected?.peripheral, step == .connecting else { return }
        enter(.services)
        p.discoverServices(VehicleChannel.allCases.map(\.service))
    }

    /**
     * 方法描述：保留连接阶段的系统错误编号。
     * @param central 蓝牙管理器
     * @param p 外设
     * @param error 连接错误
     * @return 无
     */
    func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        guard p === selected?.peripheral else { return }
        close(error.map(step.getFailure) ?? "连接车辆失败")
    }

    /**
     * 方法描述：在断开时保留实际中断阶段。
     * @param central 蓝牙管理器
     * @param p 外设
     * @param error 断开错误
     * @return 无
     */
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        guard p === selected?.peripheral else { return }
        close(error.map(step.getFailure) ?? "\(step.rawValue)时蓝牙已断开")
    }

    /**
     * 方法描述：发现所有已知串口，等待各自的读写能力清单后再选择。
     * @param p 外设
     * @param error 服务发现失败原因
     * @return 无
     */
    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard p === selected?.peripheral, step == .services else { return }
        if let error { close(step.getFailure(error)); return }
        let services = p.services ?? []
        let found = VehicleChannel.allCases.filter { channel in services.contains { $0.uuid == channel.service } }
        trace("发现服务：" + found.map(\.rawValue).joined(separator: "、"))
        guard !found.isEmpty else { close("未发现车辆串口，请确认选择的是车辆而非导航设备"); return }
        if let requested, !found.contains(requested) { close("未发现指定的\(requested.rawValue)服务"); return }
        enter(.characteristics)
        for service in services {
            guard let channel = found.first(where: { $0.service == service.uuid }),
                  requested == nil || requested == channel else { continue }
            pendingServices.insert(ObjectIdentifier(service))
            p.discoverCharacteristics([channel.tx, channel.rx], for: service)
        }
    }

    /**
     * 方法描述：只在同一服务中配对完整特征，按原项目优先级选择一个串口。
     * @param p 外设
     * @param service 已完成特征发现的服务
     * @param error 特征发现错误
     * @return 无
     */
    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard p === selected?.peripheral, step == .characteristics,
              pendingServices.remove(ObjectIdentifier(service)) != nil,
              let channel = VehicleChannel.allCases.first(where: { $0.service == service.uuid }) else { return }
        if let error { close(step.getFailure(error)); return }
        let chars = service.characteristics ?? []
        let attrs = chars.map { ($0.uuid, $0.properties) }
        let fields = attrs.map { id, properties in
            let name = id == channel.tx ? "写入" : id == channel.rx ? "接收" : "其他"
            return name + String(format: "=0x%02X", properties.rawValue)
        }
        trace(channel.rawValue + "：" + (fields.isEmpty ? "未找到特征" : fields.joined(separator: "，")))
        if let pair = channel.getEndpoints(attrs) {
            endpoints[channel] = (chars[pair.tx], chars[pair.rx])
        }
        guard pendingServices.isEmpty else { return }
        let available = Set(endpoints.keys)
        if available.count > 1 { dualDevice = p.identifier }
        guard let chosen = VehicleChannel.getPreferred(available, requested: requested),
              let (send, receive) = endpoints[chosen] else {
            close("未找到同时支持写入与通知的车辆通道，请复制连接诊断")
            return
        }
        tx = send
        rx = receive
        mode = send.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        trace("选用\(chosen.rawValue)，\(mode == .withResponse ? "有应答" : "无应答")写入，单次上限 \(maximum) 字节")
        enter(.subscribing)
        // 系统已建立订阅时直接复用，避免对同一特征重复启用通知。
        if receive.isNotifying {
            trace("复用系统现有订阅")
            beginIdentity()
        } else {
            trace("已请求系统启用通知，等待订阅回调")
            p.setNotifyValue(true, for: receive)
        }
    }

    /**
     * 方法描述：仅接受当前接收特征的订阅结果，每次连接只启动一次身份读取。
     * @param p 当前车辆外设
     * @param c 系统更新的特征
     * @param error 订阅错误
     * @return 无
     */
    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        guard p === selected?.peripheral, c === rx else { return }
        trace("订阅回调：通知\(c.isNotifying ? "已启用" : "未启用")")
        if let error { close(LinkStep.subscribing.getFailure(error)); return }
        guard c.isNotifying else {
            close(step == .subscribing ? "订阅车辆通知失败：系统未启用通知" : "车辆通知已停止")
            return
        }
        beginIdentity()
    }

    /**
     * 方法描述：确认通知生效后发起只读身份握手，丢弃旧连接的异步结果。
     * @return 无
     */
    private func beginIdentity() {
        guard step == .subscribing, let name = selected?.name, rx?.isNotifying == true else { return }
        timer?.cancel()
        step = .identity
        trace("通知已启用，开始读取身份", result: step.rawValue)
        note("通知已启用，正在读取车辆身份…")
        let token = epoch
        Task {
            guard epoch == token else { return }
            do {
                crypto = try Encryption2(name)
                let f = try await request(Wire.frame(Wire.controller, Wire.identity), timeout: Self.handshakeTimeout) {
                    $0[3] == Wire.controller && $0[5] == Wire.identity
                }
                guard epoch == token else { return }
                guard f.count >= 37, let value = String(bytes: f[23..<37], encoding: .ascii)?.uppercased(),
                      value.range(of: "^[A-Z0-9]{14}$", options: .regularExpression) != nil else {
                    throw Fault("车辆序列号无效")
                }
                serial = value
                auth = Array(f[7..<23])
                sn = Array(f[23..<37])
                if let match = Profile.automatic[code] { profile = match }
                let vehiclePaired = f[6] != Self.waiting
                saved = vehiclePaired && (try? getSecret()) != nil
                let model = Catalog.shared.models[code] == nil ? "未收录" : code
                trace("身份校验通过 · 车型 \(model) · 车辆配对记录：\(vehiclePaired ? "有" : "无")")
                step = .connected
                trace(saved ? "可用本机记录直接认证" : "需要临时配对", result: "身份已读取，待认证")
                busy = false
                note("已读取身份，请完成认证")
            } catch {
                guard token == epoch else { return }
                if let fault = error as? Fault { close("读取车辆身份失败：" + fault.localizedDescription) }
                else { close(step.getFailure(error)) }
            }
        }
    }
    /// 接收完整密文并交给当前请求|p 外设|c 通知特征|error 接收错误
    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard p === selected?.peripheral, c === rx else { return }
        if let error { close(step.getFailure(error)); return }
        guard let data = c.value else { close("接收数据失败"); return }
        if response != nil { notificationCount += 1 }
        for frame in stream.listFrames(Bytes(data)) { response?.yield(frame) }
    }
    /// 接收有应答写入完成通知|p 外设|c 写入特征|error 写入错误
    func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        guard p === selected?.peripheral, c === tx else { return }
        if let error { writeAck?.finish(throwing:error) } else { writeAck?.yield(true) }
    }
    /// 由系统通知恢复无应答发送|p 当前外设
    func peripheralIsReady(toSendWriteWithoutResponse p: CBPeripheral) {
        if p == selected?.peripheral && mode == .withoutResponse { writeAck?.yield(true) }
    }
    /// 按系统可写长度和背压信号分片|plain 明文帧
    func send(_ plain: Bytes) async throws {
        guard let p = selected?.peripheral, let tx, let crypto, maximum > 0 else { throw Fault("蓝牙未连接") }
        let token = epoch
        let initial = plain[5] == Wire.identity
        let wire = try initial ? crypto.initial(plain) : crypto.transform(plain,next)
        if !initial { next += 1 }
        let limit = maximum
        for i in stride(from:0,to:wire.count,by:limit) {
            try Task.checkCancellation()
            let data = Data(wire[i..<min(i+limit,wire.count)])
            if mode == .withResponse || !p.canSendWriteWithoutResponse {
                let (events, sink) = AsyncThrowingStream<Bool,Error>.makeStream()
                writeAck = sink
                let deadline = Task { try? await Task.sleep(for:.seconds(3)); if !Task.isCancelled { sink.finish(throwing:Fault("蓝牙发送超时")) } }
                defer { deadline.cancel(); sink.finish(); if token == epoch { writeAck = nil } }
                if mode == .withResponse { p.writeValue(data,for:tx,type:mode) }
                var iterator = events.makeAsyncIterator()
                guard try await iterator.next() == true, token == epoch else { throw Fault("发送中断") }
            }
            if mode == .withoutResponse { p.writeValue(data,for:tx,type:mode) }
        }
    }
    /**
     * 方法描述：等待协议应答，仅在握手期间汇总帧统计，不记录任何报文内容。
     * @param plain 请求帧
     * @param timeout 应答超时秒数
     * @param match 应答筛选条件
     * @return 已通过协议校验的匹配应答
     */
    func request(_ plain: Bytes, timeout: Int = 3, match: (Bytes) -> Bool) async throws -> Bytes {
        guard response == nil, let crypto else { throw Fault("未连接或已有请求在执行") }
        let token = epoch
        let stage = step
        let tracing = [LinkStep.identity, .confirmation, .authentication, .displayRead].contains(stage)
        notificationCount = 0
        var frames = 0, invalid = 0, repeated = 0, interim = false
        let started = ProcessInfo.processInfo.systemUptime
        let (events,sink) = AsyncThrowingStream<Bytes,Error>.makeStream()
        response = sink
        let deadline = Task { try? await Task.sleep(for:.seconds(timeout)); if !Task.isCancelled { sink.finish(throwing:Fault("等待车辆应答超时")) } }
        defer {
            deadline.cancel()
            sink.finish()
            if epoch == token {
                response = nil
                if tracing {
                    let elapsed = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
                    trace("\(stage.rawValue)耗时 \(elapsed) 毫秒 · 通知 \(notificationCount) · 完整帧 \(frames) · 校验不通过 \(invalid) · 重复或乱序 \(repeated)")
                }
            }
        }
        try await send(plain)
        guard epoch == token else { throw Fault("车辆连接已切换") }
        if tracing { trace("\(stage.rawValue)请求已发送，等待应答（\(timeout) 秒）") }
        for try await raw in events {
            guard epoch == token else { throw Fault("车辆连接已切换") }
            frames += 1
            let frame: Bytes
            if plain[5] == Wire.identity { frame = try crypto.initial(raw,decode:true) }
            else {
                let count = Int(raw[raw.count-2])*256 + Int(raw.last!)
                // 配对切换密钥时可能仍收到旧会话数据，绝不接受未通过校验的应答。
                do { frame = try crypto.transform(raw,count,decode:true) }
                catch {
                    invalid += 1
                    if [Wire.login,Wire.pair].contains(plain[5]) { continue }
                    throw error
                }
                guard count > highest else { repeated += 1; continue }
                highest = count; next = max(next,count+1)
            }
            if stage == .confirmation, !interim, frame[3] == Wire.controller,
               frame[5] == Wire.pair, frame[6] == Self.waiting {
                interim = true
                trace("车辆已收到配对请求，等待实体按键确认")
            }
            if match(frame) { return frame }
        }
        throw Fault("车辆请求已取消")
    }
    private var query: [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"NinebotDebug.Encryption2",kSecAttrAccount as String:serial]
    }
    /**
     * 方法描述：读取配对数据，失败时仅记录系统状态码。
     * @return 本机配对材料
     */
    private func getSecret() throws -> Bytes {
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary,&item)
        guard status == errSecSuccess, let data = item as? Data, data.count == 16 else {
            trace("钥匙串读取未成功，系统状态 \(status)")
            throw Fault("未找到可用的本机配对记录")
        }
        return Bytes(data)
    }
    /// 在本机钥匙串新增或更新认证数据|secret 已完成认证的密钥
    private func save(_ secret: Bytes) throws {
        let values = [kSecValueData as String:Data(secret) as Any,kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var result = SecItemAdd(query.merging(values) { _,v in v } as CFDictionary,nil)
        if result == errSecDuplicateItem { result = SecItemUpdate(query as CFDictionary,values as CFDictionary) }
        guard result == errSecSuccess else { throw Fault("钥匙串保存失败，系统状态 \(result)") }
        saved = true
    }
    /**
     * 方法描述：记录认证阶段切换，同时更新车辆页提示。
     * @param stage 当前执行阶段
     * @param message 用户可见的进度
     * @return 无
     */
    private func progress(_ stage: LinkStep, _ message: String) {
        step = stage
        trace(message, result: message)
        note(message)
    }

    /**
     * 方法描述：执行临时配对或直接认证，区分认证前失败和认证后的附加操作失败。
     * @param pair 是否使用临时配对
     * @return 无
     */
    func authenticate(pair: Bool) async throws {
        let token = epoch
        progress(pair ? .pairing : .authentication, pair ? "开始临时配对" : "使用本机记录直接认证")
        defer { if epoch == token { step = .connected } }
        do {
            guard !serial.isEmpty, let pairing = crypto?.pairing else { throw Fault("尚未读取车辆身份") }
            let login = Wire.frame(Wire.controller, Wire.login, 0, sn)
            let secret: Bytes
            if pair {
                var random = Bytes(repeating: 0, count: 32)
                guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else {
                    throw Fault("随机数不可用")
                }
                secret = Array(random.prefix(16))
                try crypto?.establish(secret, auth)
                highest = -1
                next = 2
                for index in 1...Self.preparationCount {
                    try await send(login)
                    guard epoch == token else { throw Fault("配对会话已过期") }
                    trace("配对准备已发送 \(index)/\(Self.preparationCount)")
                    try await Task.sleep(for: .milliseconds(Self.preparationDelay))
                    guard epoch == token else { throw Fault("配对会话已过期") }
                }
                try crypto?.establish(pairing, auth)
                stream = FrameBuffer()
                progress(.confirmation, "请在 \(Self.pairingTimeout) 秒内按车辆按键确认配对")
                let reply = try await request(Wire.frame(Wire.controller, Wire.pair, 0, random), timeout: Self.pairingTimeout) {
                    $0[3] == Wire.controller && $0[5] == Wire.pair && $0[6] != Self.waiting
                }
                guard epoch == token else { throw Fault("配对会话已过期") }
                guard reply[6] == Self.accepted else { throw Fault("车辆拒绝配对，状态码 \(reply[6])") }
                trace("车辆已确认配对")
                stream = FrameBuffer()
            } else {
                secret = try getSecret()
                trace("本机配对记录读取成功")
                highest = -1
                next = 2
            }
            progress(.authentication, "正在验证车辆身份")
            try crypto?.establish(secret, auth)
            let reply = try await request(login, timeout: Self.handshakeTimeout) {
                $0[3] == Wire.controller && $0[5] == Wire.login
            }
            guard epoch == token else { throw Fault("认证会话已过期") }
            guard reply[6] == Self.accepted else { throw Fault("车辆拒绝认证，状态码 \(reply[6])，请重新配对") }
            ready = true
            trace("车辆认证成功", result: "认证成功")
            if pair {
                step = .keyStorage
                try save(secret)
                trace("配对记录已保存到本机钥匙串")
            }
            note("认证成功，车辆已就绪")
            if isMZ3 {
                step = .displayRead
                trace("认证后读取 MZ3 速度显示设置")
                try await mzSpeed(nil)
                guard epoch == token else { throw Fault("连接已切换") }
                trace("MZ3 速度显示读取成功", result: "认证成功，已读取速度显示设置")
            }
        } catch {
            // 主动断开已保存中断阶段；迟到的异步错误不能污染下一次记录。
            guard token == epoch else { throw error }
            let message = step.getDiagnostic(error, authenticated: ready)
            trace(message, result: message, failed: true)
            throw Fault(message)
        }
    }
}
