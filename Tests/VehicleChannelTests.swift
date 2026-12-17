import CoreBluetooth
import XCTest
@testable import NinebotDebug

/**
 * 类描述：验证车辆通知订阅前的通道选择和故障分类。
 */
final class VehicleChannelTests: XCTestCase {
    /**
     * 方法描述：验证双服务的自动和手动选择。
     * @return 无
     */
    func testPreferredChannel() {
        // 被测方法：getPreferred。
        // 测试场景：双服务、九号单服务以及手动指定不可用的服务。
        let both: Set<VehicleChannel> = [.ninebot, .nordic]
        // 断言条件：自动与上游顺序一致，手动选择严格匹配，不自动切换。
        XCTAssertEqual(VehicleChannel.getPreferred(both, requested: nil), .nordic)
        XCTAssertEqual(VehicleChannel.getPreferred(both, requested: .ninebot), .ninebot)
        XCTAssertEqual(VehicleChannel.getPreferred([.ninebot], requested: nil), .ninebot)
        XCTAssertNil(VehicleChannel.getPreferred([.ninebot], requested: .nordic))
    }

    /**
     * 方法描述：验证通知和指示两种接收能力。
     * @return 无
     */
    func testIndicateAndNotify() {
        // 被测方法：getEndpoints。
        // 测试场景：接收特征先出现，支持通知或仅支持指示，另有同名只读特征。
        for channel in VehicleChannel.allCases {
            for flag in [CBCharacteristicProperties.notify, .indicate] {
                let pair = channel.getEndpoints([(channel.rx, .read), (channel.rx, flag), (channel.tx, .writeWithoutResponse)])
                // 断言条件：准确使用可写和可订阅的两个端点。
                XCTAssertEqual(pair?.tx, 2)
                XCTAssertEqual(pair?.rx, 1)
            }
        }
    }

    /**
     * 方法描述：拒绝属性不符或者跨服务拼出的无效通道。
     * @return 无
     */
    func testMixedOrReadOnly() {
        // 被测方法：getEndpoints。
        // 测试场景：接收特征只读、属于另一服务或写通道不可写。
        let c = VehicleChannel.nordic
        // 断言条件：三个场景都不能启动订阅。
        XCTAssertNil(c.getEndpoints([(c.tx, .write), (c.rx, .read)]))
        XCTAssertNil(c.getEndpoints([(c.tx, .write), (VehicleChannel.ninebot.rx, .notify)]))
        XCTAssertNil(c.getEndpoints([(c.tx, .read), (c.rx, .indicate)]))
    }

    /**
     * 方法描述：验证系统错误域和诊断脱敏。
     * @return 无
     */
    func testSubscriptionError() {
        // 被测方法：getFailure。
        // 测试场景：两个错误域返回相同编号，底层说明含有不应记录的设备名称。
        let code = CBATTError.insufficientAuthentication.rawValue
        let first = NSError(domain: CBATTErrorDomain, code: code, userInfo: [NSLocalizedDescriptionKey: "完整设备名称"])
        let second = NSError(domain: CBErrorDomain, code: code)
        // 断言条件：仅属性协议错误提示加密，并保留出错阶段和错误编号。
        let message = LinkStep.subscribing.getFailure(first)
        XCTAssertTrue(message.contains("订阅车辆通知失败"))
        XCTAssertTrue(message.contains("加密连接"))
        XCTAssertTrue(message.contains("\(CBATTErrorDomain) \(code)"))
        XCTAssertFalse(message.contains("完整设备名称"))
        XCTAssertFalse(LinkStep.subscribing.getFailure(second).contains("加密连接"))
    }
}
