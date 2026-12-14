import XCTest

/// 类描述：在模拟器端到端验证冷启动、三页导航、车型切换、固件核对和后台恢复。
final class FlowUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor func testColdStartTabsProfilesAndBackgroundRecovery() {
        let app = XCUIApplication()
        app.launch()

        // 1. 冷启动免责声明、退出调试与重新阅读
        XCTAssertTrue(app.staticTexts["免责声明"].waitForExistence(timeout:5))
        app.buttons["退出调试"].tap()
        XCTAssertTrue(app.staticTexts["已退出调试"].waitForExistence(timeout:3))
        app.buttons["重新阅读"].tap()
        XCTAssertTrue(app.staticTexts["免责声明"].waitForExistence(timeout:3))
        app.buttons["我已知晓并继续"].tap()

        // 2. 若自动拉取到远程公告，验证 5 秒倒计时完成后可关闭
        let countdownOrClose = app.buttons.matching(NSPredicate(format:"label BEGINSWITH '关闭'")).firstMatch
        if countdownOrClose.waitForExistence(timeout:4) {
            let closeButton = app.buttons["关闭"]
            XCTAssertTrue(closeButton.waitForExistence(timeout:8),"5 秒倒计时结束后应出现可点的关闭按钮")
            XCTAssertTrue(closeButton.isEnabled)
            closeButton.tap()
        }

        // 3. 三页导航：车辆页及模拟器蓝牙不可用提示
        XCTAssertTrue(app.navigationBars["车辆"].waitForExistence(timeout:5))
        app.buttons["扫描车辆"].tap()
        XCTAssertTrue(app.staticTexts["当前设备不支持蓝牙，请使用真机"].waitForExistence(timeout:5))

        // 3. 切到固件页：验证推荐固件、核对弹窗与未认证锁定
        app.tabBars.buttons["固件"].tap()
        XCTAssertTrue(app.navigationBars["固件"].waitForExistence(timeout:5))
        let stockRow = app.buttons.matching(NSPredicate(format:"label CONTAINS '原厂恢复 v601'")).firstMatch
        XCTAssertTrue(stockRow.waitForExistence(timeout:5))
        stockRow.tap()
        XCTAssertTrue(app.navigationBars["核对固件"].waitForExistence(timeout:5))
        XCTAssertTrue(app.staticTexts["DIS_WMDLB25FKA0960_v601_blueEncrypt.bin"].waitForExistence(timeout:3))
        let continueButton = app.buttons["已核对，继续"]
        XCTAssertTrue(continueButton.exists)
        XCTAssertFalse(continueButton.isEnabled,"未认证时必须禁止继续写入")
        app.buttons["关闭"].tap()

        // 4. 切换车型方案：切至 MZ3 30 并核对推荐包变化
        let picker = app.buttons.matching(NSPredicate(format:"label CONTAINS '车型方案'")).firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout:3))
        picker.tap()
        let mz3 = app.buttons["MZ3 30"]
        XCTAssertTrue(mz3.waitForExistence(timeout:3))
        mz3.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format:"label CONTAINS '2.37.8412'")).firstMatch.waitForExistence(timeout:5))

        // 5. 设置页：贡献人员与关于页
        app.tabBars.buttons["设置"].tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout:5))
        app.buttons["贡献人员"].tap()
        XCTAssertTrue(app.navigationBars["贡献人员"].waitForExistence(timeout:3))
        app.navigationBars.buttons.element(boundBy:0).tap()
        app.buttons["关于"].tap()
        XCTAssertTrue(app.navigationBars["关于"].waitForExistence(timeout:3))
        app.navigationBars.buttons.element(boundBy:0).tap()

        // 6. 切后台后恢复状态（保持在已同意后的主界面与当前标签页）
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout:5))
        XCTAssertFalse(app.staticTexts["免责声明"].exists)
    }
}
