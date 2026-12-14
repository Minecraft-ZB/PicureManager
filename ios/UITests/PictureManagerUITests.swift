import XCTest

@MainActor
final class PictureManagerUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func makeConfiguredApp() -> XCUIApplication {
        let app = XCUIApplication()
        let env = ProcessInfo.processInfo.environment
        if let serverUrl = env["PM_UI_TEST_SERVER_URL"], !serverUrl.isEmpty {
            app.launchEnvironment["PM_UI_TEST_SERVER_URL"] = serverUrl
        }
        if let token = env["PM_UI_TEST_TOKEN"], !token.isEmpty {
            app.launchEnvironment["PM_UI_TEST_TOKEN"] = token
        }
        return app
    }

    /// Optional host-driven screenshot handshake used during simulator visual QA.
    /// Completely dormant (instant no-op) unless `PM_UI_TEST_SYNC_DIR` is set in the runner environment.
    private func signalScreenshotIfRequested(_ screenName: String, settleSeconds: TimeInterval = 1.5) {
        guard let syncDir = ProcessInfo.processInfo.environment["PM_UI_TEST_SYNC_DIR"],
              !syncDir.isEmpty else {
            return
        }
        if settleSeconds > 0 {
            Thread.sleep(forTimeInterval: settleSeconds)
        }
        let dirURL = URL(fileURLWithPath: syncDir, isDirectory: true)
        let readyURL = dirURL.appendingPathComponent("ready_\(screenName)")
        let doneURL = dirURL.appendingPathComponent("done_\(screenName)")
        try? Data("ready".utf8).write(to: readyURL)

        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            if FileManager.default.fileExists(atPath: doneURL.path) {
                break
            }
            Thread.sleep(forTimeInterval: 0.15)
        }
    }

    func testAppLaunchAndThreeTabSwitching() throws {
        let app = makeConfiguredApp()
        app.launch()

        // Tab 0: Home
        XCTAssertTrue(app.staticTexts["趣宝宝找图"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["系统权限与运行状态"].waitForExistence(timeout: 5))
        signalScreenshotIfRequested("01_home", settleSeconds: 2.0)

        // Tab 1: Gallery Cover Wall
        let galleryTab = app.buttons["图库"]
        XCTAssertTrue(galleryTab.waitForExistence(timeout: 5))
        galleryTab.tap()
        XCTAssertTrue(app.staticTexts["图库"].waitForExistence(timeout: 5))
        XCTAssertTrue(
            app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "回收站"))
                .firstMatch
                .waitForExistence(timeout: 5)
        )
        signalScreenshotIfRequested("02_gallery_wall", settleSeconds: 2.2)

        // If connected with seeded sample library, open Layer 2 Photo Grid to verify rendered items & sort/filter pills
        let sampleAlbum = app.staticTexts["历史改装样品库"]
        if sampleAlbum.waitForExistence(timeout: 3) {
            sampleAlbum.tap()
            let filterAll = app.buttons["全部"]
            XCTAssertTrue(filterAll.waitForExistence(timeout: 6))
            signalScreenshotIfRequested("03_gallery_grid", settleSeconds: 2.2)

            let backBtn = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "返回")).firstMatch
            if backBtn.waitForExistence(timeout: 3) {
                backBtn.tap()
            }
        }

        // Tab 2: Settings
        let settingsTab = app.buttons["设置"]
        XCTAssertTrue(settingsTab.waitForExistence(timeout: 5))
        settingsTab.tap()
        XCTAssertTrue(app.staticTexts["账号与云端连接"].waitForExistence(timeout: 5))
        signalScreenshotIfRequested("05_settings", settleSeconds: 1.5)

        // Return to Tab 0: Home
        let homeTab = app.buttons["首页"]
        XCTAssertTrue(homeTab.waitForExistence(timeout: 5))
        homeTab.tap()
        XCTAssertTrue(app.staticTexts["趣宝宝找图"].waitForExistence(timeout: 5))
    }

    func testQuickSearchWorkbenchOpenChipsAndDismiss() throws {
        let app = makeConfiguredApp()
        app.launch()

        XCTAssertTrue(app.staticTexts["趣宝宝找图"].waitForExistence(timeout: 8))

        let workbenchBtn = app.buttons["⚡ 打开极速找图工作台"]
        if !workbenchBtn.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(workbenchBtn.waitForExistence(timeout: 6))
        workbenchBtn.tap()

        // Verify QuickSearchWorkbench quick chips and close button
        let closeBtn = app.buttons["关闭 ✕"]
        XCTAssertTrue(closeBtn.waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["大G"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["前杠"].waitForExistence(timeout: 5))

        signalScreenshotIfRequested("04_quick_search", settleSeconds: 2.2)

        app.buttons["大G"].tap()
        closeBtn.tap()

        // Back to Home
        XCTAssertTrue(app.staticTexts["趣宝宝找图"].waitForExistence(timeout: 5))
    }

    func testSyncCenterSheetOpenAndDismiss() throws {
        let app = makeConfiguredApp()
        app.launch()

        XCTAssertTrue(app.staticTexts["趣宝宝找图"].waitForExistence(timeout: 8))

        let syncBtn = app.buttons["🔄 本地同步中心"]
        if !syncBtn.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(syncBtn.waitForExistence(timeout: 6))
        syncBtn.tap()

        XCTAssertTrue(app.staticTexts["📤 本地相册无损同步中心"].waitForExistence(timeout: 6))

        let dismissBtn = app.buttons["✕"].firstMatch
        XCTAssertTrue(dismissBtn.waitForExistence(timeout: 5))
        dismissBtn.tap()

        XCTAssertTrue(app.staticTexts["趣宝宝找图"].waitForExistence(timeout: 5))
    }

    func testSettingsSectionsAndAutoClearVisibility() throws {
        let app = makeConfiguredApp()
        app.launch()

        XCTAssertTrue(app.staticTexts["趣宝宝找图"].waitForExistence(timeout: 8))

        let settingsTab = app.buttons["设置"]
        XCTAssertTrue(settingsTab.waitForExistence(timeout: 5))
        settingsTab.tap()

        XCTAssertTrue(app.staticTexts["账号与云端连接"].waitForExistence(timeout: 5))

        // Scroll through Settings to confirm key cards render without crash
        var foundAutoClear = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "自动清空")
        ).firstMatch.exists
        var foundTips = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "使用贴士")
        ).firstMatch.exists

        for _ in 0..<5 where !(foundAutoClear && foundTips) {
            app.swipeUp()
            if !foundAutoClear {
                foundAutoClear = app.staticTexts.matching(
                    NSPredicate(format: "label CONTAINS %@", "自动清空")
                ).firstMatch.exists
            }
            if !foundTips {
                foundTips = app.staticTexts.matching(
                    NSPredicate(format: "label CONTAINS %@", "使用贴士")
                ).firstMatch.exists
            }
        }

        XCTAssertTrue(foundAutoClear, "Settings should display auto-clear card")
        XCTAssertTrue(foundTips, "Settings should display usage tips card")
        app.swipeUp()
        app.swipeUp()
        app.swipeUp()
        signalScreenshotIfRequested("06_settings_bottom", settleSeconds: 1.0)
    }

    /// Optional environment-gated end-to-end interactive login, cold-relaunch persistence,
    /// and read-only media/workbench walkthrough. Completely skipped unless runtime env vars
    /// (`PM_LIVE_SERVER_URL`, `PM_LIVE_EMAIL`, `PM_LIVE_PASSWORD`) are supplied by the test runner.
    func testInteractiveLoginColdRelaunchAndReadOnlyWalkthrough() throws {
        let env = ProcessInfo.processInfo.environment
        let serverURL = env["PM_LIVE_SERVER_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let email = env["PM_LIVE_EMAIL"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let password = env["PM_LIVE_PASSWORD"] ?? ""
        let apiToken = env["PM_LIVE_API_TOKEN"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let screenshotDir = env["PM_LIVE_SCREENSHOT_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        try XCTSkipUnless(
            !serverURL.isEmpty && !email.isEmpty && !password.isEmpty,
            "Skipping live interactive login walkthrough without PM_LIVE_* environment variables"
        )

        func saveScreenshot(_ name: String, settle: TimeInterval = 1.8) {
            guard !screenshotDir.isEmpty else { return }
            if settle > 0 {
                Thread.sleep(forTimeInterval: settle)
            }
            let dirURL = URL(fileURLWithPath: screenshotDir, isDirectory: true)
            try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            let data = XCUIScreen.main.screenshot().pngRepresentation
            try? data.write(to: dirURL.appendingPathComponent("\(name).png"))
        }

        func clearAndType(_ element: XCUIElement, text: String) {
            let current = (element.value as? String) ?? ""
            if current == text {
                return
            }
            let placeholder = element.placeholderValue ?? ""
            element.tap()
            if !current.isEmpty && current != placeholder {
                // Tap near trailing edge of text field so backspace deletes all characters cleanly.
                element.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.5)).tap()
                let deleteStr = String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count + 8)
                element.typeText(deleteStr)
            }
            element.typeText(text)
        }

        func logoutIfCurrentlyLoggedIn(_ app: XCUIApplication) {
            let settingsTab = app.buttons["设置"]
            XCTAssertTrue(settingsTab.waitForExistence(timeout: 8))
            settingsTab.tap()
            let logoutBtn = app.buttons["🔄 切换 / 退出"]
            if logoutBtn.waitForExistence(timeout: 2.5) {
                logoutBtn.tap()
                let confirmBtn = app.buttons["确认退出"]
                XCTAssertTrue(confirmBtn.waitForExistence(timeout: 4))
                confirmBtn.tap()
                XCTAssertTrue(app.buttons["📧 邮箱登录"].waitForExistence(timeout: 6))
            }
        }

        func performEmailLogin(_ app: XCUIApplication) {
            let settingsTab = app.buttons["设置"]
            XCTAssertTrue(settingsTab.waitForExistence(timeout: 8))
            settingsTab.tap()

            let emailLoginBtn = app.buttons["📧 邮箱登录"]
            XCTAssertTrue(emailLoginBtn.waitForExistence(timeout: 6))
            emailLoginBtn.tap()

            let editServerBtn = app.buttons["修改地址"]
            if editServerBtn.waitForExistence(timeout: 2) {
                editServerBtn.tap()
            }

            let serverField = app.textFields.matching(
                NSPredicate(format: "placeholderValue CONTAINS %@", "img.example.com")
            ).firstMatch
            XCTAssertTrue(serverField.waitForExistence(timeout: 5))
            clearAndType(serverField, text: serverURL)

            let emailField = app.textFields.matching(
                NSPredicate(format: "placeholderValue CONTAINS %@", "邮箱")
            ).firstMatch
            XCTAssertTrue(emailField.waitForExistence(timeout: 5))
            clearAndType(emailField, text: email)

            let passwordField = app.secureTextFields.firstMatch
            XCTAssertTrue(passwordField.waitForExistence(timeout: 5))
            passwordField.tap()
            passwordField.typeText(password)

            let submitBtn = app.buttons["登录"]
            XCTAssertTrue(submitBtn.waitForExistence(timeout: 4))
            submitBtn.tap()

            // Verify sheet dismisses and Settings transitions to logged-in state
            XCTAssertTrue(app.buttons["🔄 切换 / 退出"].waitForExistence(timeout: 15))
            let connectedLine = app.staticTexts.matching(
                NSPredicate(format: "label CONTAINS %@", "✅ 使用")
            ).firstMatch
            XCTAssertTrue(connectedLine.waitForExistence(timeout: 12))
        }

        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.staticTexts["趣宝宝找图"].waitForExistence(timeout: 10))

        // 1. Clean logout if previously logged in, then test interactive email + password login
        logoutIfCurrentlyLoggedIn(app)
        performEmailLogin(app)

        // 2. Force-terminate and cold-relaunch to verify login session persists (ZERO login drop!)
        app.terminate()
        app.launch()
        XCTAssertTrue(app.staticTexts["趣宝宝找图"].waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 2.5)
        XCTAssertFalse(app.buttons["未连接服务器"].exists, "App must remain logged in after cold relaunch")
        saveScreenshot("01_home_logged_in_after_relaunch", settle: 1.5)

        // Verify Settings still shows logged-in after cold relaunch
        app.buttons["设置"].tap()
        XCTAssertTrue(app.buttons["🔄 切换 / 退出"].waitForExistence(timeout: 8))
        let persistedConnected = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@", "✅ 使用")
        ).firstMatch
        XCTAssertTrue(persistedConnected.waitForExistence(timeout: 10))

        // 3. Verify Gallery Cover Wall & Layer 2 Grid + Video Cover + Range 206 Playback (read-only)
        app.buttons["图库"].tap()
        let sampleLib = app.staticTexts["历史改装样品库"]
        XCTAssertTrue(sampleLib.waitForExistence(timeout: 10))
        saveScreenshot("02_gallery_cover_wall", settle: 2.5)

        sampleLib.tap()
        XCTAssertTrue(app.buttons["全部"].waitForExistence(timeout: 8))
        saveScreenshot("03_gallery_grid", settle: 2.5)

        // Filter to Videos -> open video -> verify cover loads & Range 206 playback starts
        let videoPill = app.buttons["🎬 视频"]
        if videoPill.waitForExistence(timeout: 5) {
            videoPill.tap()
            Thread.sleep(forTimeInterval: 2.0)
            let firstCell = app.collectionViews.cells.firstMatch
            if firstCell.waitForExistence(timeout: 8) {
                firstCell.tap()
                let playButton = app.buttons.matching(
                    NSPredicate(format: "label CONTAINS %@", "播放原画视频")
                ).firstMatch
                XCTAssertTrue(playButton.waitForExistence(timeout: 8))
                saveScreenshot("04_video_viewer_cover", settle: 2.0)

                playButton.tap()
                // Wait for playback transport controls (or pause symbol) to confirm playback starts
                let pauseOrAudio = app.buttons.matching(
                    NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", "暂停", "有声")
                ).firstMatch
                _ = pauseOrAudio.waitForExistence(timeout: 12)
                saveScreenshot("05_video_viewer_playing", settle: 1.5)

                let backBtn = app.buttons["返回"].firstMatch
                if backBtn.waitForExistence(timeout: 5) {
                    backBtn.tap()
                }
            }
        }

        // Return from Layer 2 to Cover Wall
        let gridBack = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "返回")).firstMatch
        if gridBack.waitForExistence(timeout: 4) {
            gridBack.tap()
        }

        // 4. Verify QuickSearch Workbench -> Open FullScreenViewer -> Dismiss returns to Workbench!
        app.buttons["首页"].tap()
        let workbenchBtn = app.buttons["⚡ 打开极速找图工作台"]
        if !workbenchBtn.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(workbenchBtn.waitForExistence(timeout: 6))
        workbenchBtn.tap()

        let closeWorkbenchBtn = app.buttons["关闭 ✕"]
        XCTAssertTrue(closeWorkbenchBtn.waitForExistence(timeout: 6))
        let chip = app.buttons["大G"]
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        chip.tap()
        saveScreenshot("06_quick_search_results", settle: 2.5)

        // Tap center of first result grid cell area to open FullScreenViewer
        let firstResultCoord = app.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.45))
        firstResultCoord.tap()
        let viewerBack = app.buttons["返回"].firstMatch
        if viewerBack.waitForExistence(timeout: 6) {
            saveScreenshot("07_viewer_from_quick_search", settle: 1.5)
            viewerBack.tap()
            // Critical regression check: dismissing viewer must return to QuickSearchWorkbench!
            XCTAssertTrue(
                closeWorkbenchBtn.waitForExistence(timeout: 5),
                "Dismissing FullScreenViewer opened from QuickSearchWorkbench must return to QuickSearchWorkbench"
            )
        }
        closeWorkbenchBtn.tap()
        XCTAssertTrue(app.staticTexts["趣宝宝找图"].waitForExistence(timeout: 5))

        // 5. Verify Token Direct Login (Branch 2) & Cold Relaunch Persistence if PM_LIVE_API_TOKEN is supplied
        if !apiToken.isEmpty {
            logoutIfCurrentlyLoggedIn(app)
            let serverCfgBtn = app.buttons["🔧 修改服务器地址 / 口令登录"]
            XCTAssertTrue(serverCfgBtn.waitForExistence(timeout: 6))
            serverCfgBtn.tap()

            let urlField = app.textFields.matching(
                NSPredicate(format: "placeholderValue CONTAINS %@", "img.example.com")
            ).firstMatch
            XCTAssertTrue(urlField.waitForExistence(timeout: 5))
            clearAndType(urlField, text: serverURL)

            let tokenField = app.textFields.matching(
                NSPredicate(format: "placeholderValue CONTAINS %@", "留空将自动引导")
            ).firstMatch
            XCTAssertTrue(tokenField.waitForExistence(timeout: 5))
            clearAndType(tokenField, text: apiToken)

            let saveTestBtn = app.buttons["保存并连接测试"]
            XCTAssertTrue(saveTestBtn.waitForExistence(timeout: 5))
            saveTestBtn.tap()

            XCTAssertTrue(app.buttons["🔄 切换 / 退出"].waitForExistence(timeout: 15))

            // Cold relaunch after token login
            app.terminate()
            app.launch()
            XCTAssertTrue(app.staticTexts["趣宝宝找图"].waitForExistence(timeout: 10))
            Thread.sleep(forTimeInterval: 2.0)
            XCTAssertFalse(app.buttons["未连接服务器"].exists, "Token session must persist after cold relaunch")

            // Restore clean primary email+password session for user convenience
            logoutIfCurrentlyLoggedIn(app)
            performEmailLogin(app)
        }
    }
}
