import XCTest
import CoreBluetooth
@testable import NinebotDebug

/**
 * 类描述：验证连接诊断跨会话保存、故障分类及导出内容。
 */
final class ConnectionJournalTests: XCTestCase {
    /**
     * 方法描述：验证重试和重启后仍可导出上一次失败记录。
     * @return 无
     */
    @MainActor func testRetryAndRestart() throws {
        // 被测方法：begin、record、finish 和重新加载。
        // 测试场景：配对失败后用户主动断开，再连接成功，随后重新启动应用。
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let journal = ConnectionJournal(defaults: defaults)
        journal.begin()
        journal.record("订阅已生效")
        journal.record("已读取身份")
        journal.record("配对超时", result: "配对超时", failed: true)
        journal.finish("已断开连接", failed: false)
        journal.record("迟到的事件")
        journal.begin()
        journal.record("直接认证完成", result: "认证成功")
        let reports = ConnectionJournal(defaults: defaults).reports
        // 断言条件：两个会话隔离，失败结论不被主动断开覆盖，导出包含完整时间线。
        XCTAssertEqual(reports.count, 2)
        let first = try XCTUnwrap(reports.last)
        XCTAssertEqual(first.summary, "配对超时")
        XCTAssertTrue(first.failed)
        XCTAssertTrue(first.text.contains("已读取身份"))
        XCTAssertTrue(first.text.contains("已断开连接"))
        XCTAssertFalse(first.text.contains("迟到的事件"))
        XCTAssertFalse(first.text.contains("直接认证完成"))
        XCTAssertFalse(try XCTUnwrap(reports.first).text.contains("配对超时"))
        XCTAssertEqual(DiagnosticFile(text: first.text).text, first.text)
    }

    /**
     * 方法描述：检查历史记录上限和旧版升级迁移。
     * @return 无
     */
    @MainActor func testMigrationAndLimit() throws {
        // 被测方法：初始化迁移和容量控制。
        // 测试场景：旧版最后一次订阅失败，升级后多次重试。
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("上次订阅失败", forKey: "最近一次仪表连接诊断")
        let journal = ConnectionJournal(defaults: defaults)
        // 断言条件：迁移后原始文本只出现一次，超出容量时仅删除最旧内容。
        XCTAssertTrue(try XCTUnwrap(journal.reports.first).text.contains("上次订阅失败"))
        XCTAssertEqual(ConnectionJournal(defaults: defaults).reports.count, 1)
        for index in 0...ConnectionJournal.capacity {
            journal.begin()
            journal.finish("失败 \(index)", failed: true)
        }
        let reports = ConnectionJournal(defaults: defaults).reports
        XCTAssertEqual(reports.count, ConnectionJournal.capacity)
        XCTAssertEqual(reports.last?.summary, "失败 1")
        XCTAssertEqual(reports.first?.summary, "失败 \(ConnectionJournal.capacity)")
    }

    /**
     * 方法描述：确认配对与认证后操作分别报告且不泄露底层错误内容。
     * @return 无
     */
    func testStagesAndPrivacy() {
        // 被测方法：getDiagnostic。
        // 测试场景：用户按键超时、系统拒绝认证、认证成功后速度显示回读失败。
        let timeout = Fault("等待车辆应答超时")
        let error = NSError(domain: CBATTErrorDomain, code: CBATTError.insufficientAuthentication.rawValue,
                            userInfo: [NSLocalizedDescriptionKey: "不应导出的敏感内容"])
        let confirmation = LinkStep.confirmation.getDiagnostic(timeout, authenticated: false)
        let login = LinkStep.authentication.getDiagnostic(error, authenticated: false)
        let display = LinkStep.displayRead.getDiagnostic(timeout, authenticated: true)
        // 断言条件：原因精确到阶段，保留错误码，不导出系统原始说明。
        XCTAssertTrue(confirmation.contains("按键确认失败"))
        XCTAssertTrue(login.contains("车辆认证失败"))
        XCTAssertTrue(login.contains(CBATTErrorDomain))
        XCTAssertFalse(login.contains("敏感内容"))
        XCTAssertTrue(display.contains("车辆已认证"))
        XCTAssertTrue(display.contains("MZ3 速度显示失败"))
        XCTAssertFalse(display.contains("认证失败"))
    }
}
