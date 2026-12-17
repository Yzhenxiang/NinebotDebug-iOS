import XCTest

/// 类描述：在模拟器端到端验证冷启动、三页导航、车型切换、固件核对和后台恢复。
final class FlowUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /**
     * 方法描述：从冷启动进入应用并等待可操作的车辆页。
     * @return 已启动的模拟器应用
     */
    @MainActor private func getApplication() -> XCUIApplication {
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

        XCTAssertTrue(app.navigationBars["车辆"].waitForExistence(timeout:5))
        return app
    }

    /**
     * 方法描述：验证未认证时自动、手动网络入口及写入操作受到限制。
     * @return 无
     */
    @MainActor func testColdStartTabsProfilesAndBackgroundRecovery() {
        // 被测方法：固件页网络入口和写入核对。
        // 测试场景：冷启动后没有已认证车辆。
        // 断言条件：两种网络入口及写入均不可用，但仍可查看方案和固件。
        let app = getApplication()
        // 3. 切到固件页：验证推荐固件、核对弹窗与未认证锁定
        app.tabBars.buttons["固件"].tap()
        XCTAssertTrue(app.navigationBars["固件"].waitForExistence(timeout:5))
        let probe = app.buttons["测试车机 Wi-Fi"]
        XCTAssertTrue(probe.waitForExistence(timeout:3))
        XCTAssertFalse(probe.isEnabled)
        let manual = app.buttons["手动连接车机热点"]
        XCTAssertTrue(manual.waitForExistence(timeout:3))
        XCTAssertFalse(manual.isEnabled)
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
        // 车型菜单在展开动画中已存在，但此时还不能接收点击。
        XCTAssertTrue(mz3.wait(for:\.isHittable,toEqual:true,timeout:10))
        mz3.tap()
        XCTAssertTrue(mz3.waitForNonExistence(timeout:10))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format:"label CONTAINS '2.37.8412'")).firstMatch.waitForExistence(timeout:10))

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

    /**
     * 方法描述：独立验证系统文件选择器中的连接诊断导出。
     * @return 无
     */
    @MainActor func testDiagnosticExport() {
        let app = getApplication()
        // 3. 三页导航：车辆页及模拟器蓝牙不可用提示
        XCTAssertTrue(app.navigationBars["车辆"].waitForExistence(timeout:5))
        app.buttons["扫描车辆"].tap()
        XCTAssertTrue(app.staticTexts["当前设备不支持蓝牙，请使用真机"].waitForExistence(timeout:5))

        // 被测方法：车辆页打开连接诊断、复制并导出本次记录。
        // 测试场景：蓝牙不可用，未连接也未完成配对认证。
        app.buttons["连接诊断"].tap()
        XCTAssertTrue(app.navigationBars["连接诊断"].waitForExistence(timeout: 5))
        // 断言条件：失败原因可查看，复制生效，导出打开文件选择器且可取消返回。
        XCTAssertTrue(app.staticTexts["当前设备不支持蓝牙，请使用真机"].waitForExistence(timeout: 5))
        app.buttons["复制"].tap()
        XCTAssertTrue(app.staticTexts["已复制连接诊断"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["分享"].exists)
        app.buttons["导出"].tap()
        // 不同保存目录下系统可隐藏文件名输入框，以选择器中的保存操作确认已进入导出流程。
        let picker = app.navigationBars["FullDocumentManagerViewControllerNavigationBar"]
        XCTAssertTrue(picker.waitForExistence(timeout:45))
        let save = picker.buttons.matching(NSPredicate(format:"label IN %@",["保存","Save"])).firstMatch
        XCTAssertTrue(save.wait(for:\.isHittable,toEqual:true,timeout:15))
        // 从系统面板的顶部拖动条下拉到屏幕底部，避免短滑动被文件列表接收。
        let origin = picker.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0))
            .withOffset(CGVector(dx:0,dy:-6))
        let bottom = app.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.95))
        origin.press(forDuration:0.2,thenDragTo:bottom)
        XCTAssertTrue(picker.waitForNonExistence(timeout:15))
        app.navigationBars["连接诊断"].buttons.element(boundBy: 0).tap()

    }
}
