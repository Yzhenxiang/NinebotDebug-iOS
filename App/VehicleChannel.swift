import CoreBluetooth
import Foundation

/**
 * 类描述：限定仪表串口的服务和特征组合，保持与安卓端相同的选择顺序。
 */
enum VehicleChannel: String, CaseIterable {
    case nordic = "Nordic"
    case ninebot = "九号"

    /// 同一服务下收发特征使用相同后缀。
    private var suffix: String {
        switch self {
        case .nordic: return "-B5A3-F393-E0A9-E50E24DCCA9E"
        case .ninebot: return "-0000-0000-006E-696E65626F74"
        }
    }
    /// 车辆串口服务。
    var service: CBUUID { CBUUID(string: "6E400001" + suffix) }
    /// 手机写入特征。
    var tx: CBUUID { CBUUID(string: "6E400002" + suffix) }
    /// 手机接收通知或指示的特征。
    var rx: CBUUID { CBUUID(string: "6E400003" + suffix) }

    /**
     * 方法描述：匹配同一服务内具备实际收发能力的特征，忽略发现顺序。
     * @param attributes 当前服务内的特征标识和能力
     * @return 写入和接收特征的数组下标，不匹配时为空
     */
    func getEndpoints(_ attributes: [(CBUUID, CBCharacteristicProperties)]) -> (tx: Int, rx: Int)? {
        let writable: CBCharacteristicProperties = [.write, .writeWithoutResponse]
        let subscriptions: CBCharacteristicProperties = [.notify, .indicate, .notifyEncryptionRequired, .indicateEncryptionRequired]
        guard let send = attributes.firstIndex(where: { $0.0 == tx && !$0.1.intersection(writable).isEmpty }),
              let receive = attributes.firstIndex(where: { $0.0 == rx && !$0.1.intersection(subscriptions).isEmpty }) else { return nil }
        return (send, receive)
    }

    /**
     * 方法描述：从完整的车机串口中按协议优先级选择一个，手动指定时严格匹配。
     * @param available 已确认可用的串口集合
     * @param requested 用户指定的串口
     * @return 唯一选中的串口，未匹配则为空
     */
    static func getPreferred(_ available: Set<Self>, requested: Self?) -> Self? {
        if let requested { return available.contains(requested) ? requested : nil }
        return allCases.first { available.contains($0) }
    }
}

/**
 * 类描述：区分蓝牙连接各阶段的错误，保留系统错误域和编号。
 */
enum LinkStep: String {
    case scanning = "扫描车辆"
    case connecting = "连接车辆"
    case services = "发现仪表服务"
    case characteristics = "检查读写通道"
    case subscribing = "订阅车辆通知"
    case identity = "读取车辆身份"
    case pairing = "准备临时配对"
    case confirmation = "等待车辆按键确认"
    case authentication = "车辆认证"
    case keyStorage = "保存配对记录"
    case displayRead = "读取 MZ3 速度显示"
    case connected = "车辆通信"

    /**
     * 方法描述：根据蓝牙错误域解释同号不同义的错误，不记录设备标识、明文或密钥。
     * @param error 系统回调提供的错误
     * @return 带阶段和原始错误编号的中文诊断
     */
    func getFailure(_ error: Error) -> String {
        let e = error as NSError
        let detail: String
        switch (e.domain, e.code) {
        case (CBATTErrorDomain, CBATTError.insufficientAuthentication.rawValue),
             (CBATTErrorDomain, CBATTError.insufficientEncryption.rawValue),
             (CBATTErrorDomain, CBATTError.insufficientEncryptionKeySize.rawValue):
            detail = "车机要求加密连接，请留意 iOS 蓝牙配对提示"
        case (CBATTErrorDomain, CBATTError.insufficientAuthorization.rawValue):
            detail = "车机未授权本次访问"
        case (CBATTErrorDomain, CBATTError.writeNotPermitted.rawValue):
            detail = "车机不允许写入当前属性"
        case (CBATTErrorDomain, CBATTError.requestNotSupported.rawValue),
             (CBErrorDomain, CBError.operationNotSupported.rawValue):
            detail = "当前通道不支持此操作"
        case (CBErrorDomain, CBError.peerRemovedPairingInformation.rawValue):
            detail = "车辆已移除系统配对信息"
        case (CBErrorDomain, CBError.connectionTimeout.rawValue):
            detail = "等待连接超时"
        case (CBErrorDomain, CBError.peripheralDisconnected.rawValue),
             (CBErrorDomain, CBError.notConnected.rawValue):
            detail = "蓝牙连接已断开"
        default:
            detail = "系统未能完成此操作"
        }
        return "\(rawValue)失败：\(detail)（\(e.domain) \(e.code)）"
    }

    /**
     * 方法描述：区分业务拒绝、系统错误和认证成功后的附加读取错误。
     * @param error 经过应用控制的业务错误或系统错误
     * @param authenticated 本次会话是否已经认证
     * @return 可用于界面和诊断报告的阶段说明
     */
    func getDiagnostic(_ error: Error, authenticated: Bool) -> String {
        let prefix = authenticated ? "车辆已认证；" : ""
        if let fault = error as? Fault { return prefix + rawValue + "失败：" + fault.localizedDescription }
        return prefix + getFailure(error)
    }
}
