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
    static let suffixes = ["-0000-0000-006e-696e65626f74","-b5a3-f393-e0a9-e50e24dcca9e"]
    @Published var profile = Profile.mix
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
            defer { if token == epoch { busy = false } }
            do { try await job() } catch { if token == epoch { note(error.localizedDescription) } }
        }
    }
    /// 请求扫描蓝牙外设|all 是否显示全部设备
    func scan(_ all: Bool) {
        guard selected == nil, !busy else { return }
        stopScan()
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
            let sample = named.isEmpty ? "" : " names=\(named.prefix(4).joined(separator:","))"
            note("已找到 \(devices.count) 台设备（[SCAN] raw=\(scanRaw) unique=\(scanSeen.count) named=\(named.count)\(sample)）")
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
    /// 建立连接并启动服务发现超时保护|device 选中的设备
    func connect(_ device: Device) {
        guard !busy, selected == nil, !device.name.isEmpty, central?.state == .poweredOn else { return }
        stopScan()
        selected = device
        if let match = Profile.automatic[device.code] { profile = match }
        devices = []
        busy = true
        note("正在建立蓝牙通道…")
        device.peripheral.delegate = self
        central?.connect(device.peripheral)
        timer = Task { try? await Task.sleep(for:.seconds(15)); if !Task.isCancelled { close("连接或服务发现超时") } }
    }
    /// 作废会话并终止所有等待|reason 断开原因
    func close(_ reason: String = "已断开连接") {
        timer?.cancel()
        epoch = UUID()
        if let p = selected?.peripheral {
            p.delegate = nil
            if p.state != .disconnected { central?.cancelPeripheralConnection(p) }
        }
        response?.finish(throwing:Fault(reason)); writeAck?.finish(throwing:Fault(reason))
        response = nil; writeAck = nil; selected = nil; tx = nil; rx = nil
        stream = FrameBuffer(); crypto = nil; next = 2; highest = -1
        ready = false; saved = false; serial = ""; auth = []; sn = []; speed = nil
        if transfer?.running != true { busy = false }
        note(reason)
    }
    /// 仅发现支持的两组串口服务|central 蓝牙管理器|p 已连接设备
    func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        guard p == selected?.peripheral else { return }
        p.discoverServices(Self.suffixes.map { CBUUID(string:"6e400001"+$0) })
    }
    /// 报告连接失败|central 蓝牙管理器|p 外设|error 失败原因
    func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        if p == selected?.peripheral { close(error?.localizedDescription ?? "连接失败") }
    }
    /// 响应断开事件|central 蓝牙管理器|p 外设|error 断开原因
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        if p == selected?.peripheral { close(error?.localizedDescription ?? "蓝牙已断开") }
    }
    /// 选择匹配服务|p 外设|error 发现错误
    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard p == selected?.peripheral else { return }
        for suffix in Self.suffixes {
            if let service = p.services?.first(where: { $0.uuid == CBUUID(string:"6e400001"+suffix) }), error == nil {
                p.discoverCharacteristics([CBUUID(string:"6e400002"+suffix),CBUUID(string:"6e400003"+suffix)],for:service)
                return
            }
        }
        close("未发现九号或北欧串口服务")
    }
    /// 检查写入能力并订阅通知|p 外设|service 串口服务|error 发现错误
    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard p == selected?.peripheral else { return }
        guard error == nil, let chars = service.characteristics, let send = chars.first(where: { $0.uuid.uuidString.hasPrefix("6E400002") }), let receive = chars.first(where: { $0.uuid.uuidString.hasPrefix("6E400003") }), !send.properties.intersection([.write,.writeWithoutResponse]).isEmpty else { close("设备缺少可用读写通道"); return }
        tx = send; rx = receive
        mode = send.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        p.setNotifyValue(true,for:receive)
    }
    /// 通知就绪后发起身份读取|p 外设|c 通知特征|error 订阅错误
    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        guard p == selected?.peripheral, c == rx else { return }
        guard c.isNotifying, error == nil, let name = selected?.name else { close("无法订阅车辆通知"); return }
        timer?.cancel()
        let token = epoch
        Task {
            do {
                crypto = try Encryption2(name)
                let f = try await request(Wire.frame(Wire.controller,Wire.identity), timeout:6) { $0[3] == Wire.controller && $0[5] == Wire.identity }
                guard f.count >= 37, let value = String(bytes:f[23..<37],encoding:.ascii)?.uppercased(), value.range(of:"^[A-Z0-9]{14}$",options:.regularExpression) != nil else { throw Fault("车辆序列号无效") }
                serial = value; auth = Array(f[7..<23]); sn = Array(f[23..<37])
                if let match = Profile.automatic[code] { profile = match }
                saved = f[6] != 0 && (try? getSecret()) != nil
                busy = false; note("已读取身份，请完成认证")
            } catch { if token == epoch { close(error.localizedDescription) } }
        }
    }
    /// 接收完整密文并交给当前请求|p 外设|c 通知特征|error 接收错误
    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard p == selected?.peripheral, c == rx else { return }
        guard let data = c.value, error == nil else { close("接收数据失败"); return }
        for frame in stream.listFrames(Bytes(data)) { response?.yield(frame) }
    }
    /// 接收有应答写入完成通知|p 外设|c 写入特征|error 写入错误
    func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        guard p == selected?.peripheral, c == tx else { return }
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
    /// 先注册应答再发送并过滤无关帧及重复包|plain 请求|timeout 超时秒数|match 应答条件|>已验证的明文
    func request(_ plain: Bytes, timeout: Int = 3, match: (Bytes) -> Bool) async throws -> Bytes {
        guard response == nil, let crypto else { throw Fault("未连接或已有请求在执行") }
        let token = epoch
        let (events,sink) = AsyncThrowingStream<Bytes,Error>.makeStream()
        response = sink
        let deadline = Task { try? await Task.sleep(for:.seconds(timeout)); if !Task.isCancelled { sink.finish(throwing:Fault("等待车辆应答超时")) } }
        defer { deadline.cancel(); sink.finish(); if epoch == token { response = nil } }
        try await send(plain)
        for try await raw in events {
            guard epoch == token else { throw Fault("车辆连接已切换") }
            let frame: Bytes
            if plain[5] == Wire.identity { frame = try crypto.initial(raw,decode:true) }
            else {
                let count = Int(raw[raw.count-2])*256 + Int(raw.last!)
                // 配对切换密钥时可能仍收到旧会话数据，绝不接受未通过校验的应答。
                do { frame = try crypto.transform(raw,count,decode:true) }
                catch { if [Wire.login,Wire.pair].contains(plain[5]) { continue }; throw error }
                guard count > highest else { continue }
                highest = count; next = max(next,count+1)
            }
            if match(frame) { return frame }
        }
        throw Fault("车辆请求已取消")
    }
    private var query: [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"NinebotDebug.Encryption2",kSecAttrAccount as String:serial]
    }
    /// 按车辆身份读取本机配对数据|>配对材料
    private func getSecret() throws -> Bytes {
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary,&item) == errSecSuccess, let data = item as? Data, data.count == 16 else { throw Fault("未找到本机配对记录") }
        return Bytes(data)
    }
    /// 在本机钥匙串新增或更新认证数据|secret 已完成认证的密钥
    private func save(_ secret: Bytes) throws {
        let values = [kSecValueData as String:Data(secret) as Any,kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var result = SecItemAdd(query.merging(values) { _,v in v } as CFDictionary,nil)
        if result == errSecDuplicateItem { result = SecItemUpdate(query as CFDictionary,values as CFDictionary) }
        guard result == errSecSuccess else { throw Fault("已认证，但钥匙串保存失败") }
        saved = true
    }
    /// 执行实体按键配对或使用已保存的密钥登录|pair 是否重新配对
    func authenticate(pair: Bool) async throws {
        guard !serial.isEmpty, let pairing = crypto?.pairing else { throw Fault("尚未读取车辆身份") }
        let token = epoch
        let login = Wire.frame(Wire.controller,Wire.login,0,sn)
        var random = Bytes(repeating:0,count:32)
        guard SecRandomCopyBytes(kSecRandomDefault,random.count,&random) == errSecSuccess else { throw Fault("随机数不可用") }
        let secret = try pair ? Array(random.prefix(16)) : getSecret()
        try crypto?.establish(secret,auth)
        highest = -1; next = 2
        if pair {
            note("准备配对，请在车辆按键上确认")
            for _ in 0..<3 {
                try await send(login)
                try await Task.sleep(for:.milliseconds(510))
                guard epoch == token else { throw Fault("配对会话已过期") }
            }
            try crypto?.establish(pairing,auth)
            stream = FrameBuffer()
            let reply = try await request(Wire.frame(Wire.controller,Wire.pair,0,random),timeout:60) { $0[3] == Wire.controller && $0[5] == Wire.pair && $0[6] != 0 }
            guard reply[6] == 1 else { throw Fault("车辆拒绝配对") }
            try crypto?.establish(secret,auth)
            stream = FrameBuffer()
        }
        let reply = try await request(login,timeout:6) { $0[3] == Wire.controller && $0[5] == Wire.login }
        guard reply[6] == 1 else { throw Fault("车辆拒绝认证，请重新配对") }
        ready = true
        if pair { try save(secret) }
        note("认证成功，车辆已就绪")
        if isMZ3 { try await mzSpeed(nil) }
    }
}
