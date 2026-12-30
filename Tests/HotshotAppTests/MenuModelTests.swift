import HotshotCore
import XCTest

@testable import HotshotApp

/// Covers the status-bar menu decisions extracted from the app delegate in
/// #143: item order and titles, which pref drives each checkmark, the
/// target item's tag, the Save-to label, and which watcher a toggle
/// starts or stops.
final class MenuModelTests: XCTestCase {
    private let allOff = MenuPrefs(
        autoFocus: false, autoReturn: false, notifications: false, autoWatch: false,
        clipboardWatch: false, checkForUpdates: false)

    private func items(
        _ prefs: MenuPrefs, dir: String = "~/Desktop", overridden: Bool = true,
        update: UpdateStatus = .available(ReleaseVersion(tag: "v0.4.0")!)
    ) -> [MenuModel.Item] {
        MenuModel.items(
            prefs: prefs, screenshotDir: dir, screenshotDirIsOverridden: overridden,
            version: "0.3.1-30-gbfeae15", update: update)
    }

    private func item(_ action: MenuAction, in items: [MenuModel.Item]) -> MenuModel.Item? {
        items.first { $0.action == action }
    }

    // MARK: - items

    func testItemOrderTitlesAndSeparators() {
        let titles = items(allOff).map { $0.isSeparator ? "---" : $0.title }
        XCTAssertEqual(
            titles,
            [
                "Target: none",
                "Save to: ~/Desktop (custom)",
                "---",
                "Auto-focus terminal after paste",
                "Auto-press Return after paste",
                "Show notifications",
                "Auto-inject new screenshots (⌘⇧3/4)",
                "Auto-inject from clipboard (⌃⌘⇧3/4)",
                "Check for updates",
                "---",
                "Inject last screenshot",
                "Inject clipboard image (Ctrl-V)",
                "---",
                "Change screenshot folder\u{2026}",
                "Use macOS default folder",
                "---",
                "Update to v0.4.0\u{2026}",
                "Hotshot v0.3.1-30-gbfeae15",
                "---",
                "Quit Hotshot",
            ])
    }

    func testVersionLineIsAlwaysShownAndCannotBeClicked() {
        for update in [UpdateStatus.none, .updating(ReleaseVersion(tag: "v0.4.0")!, .building)] {
            let line = items(allOff, update: update).first { $0.title == "Hotshot v0.3.1-30-gbfeae15" }
            XCTAssertEqual(line?.isEnabled, false)
            XCTAssertNil(line?.action)
        }
        XCTAssertEqual(MenuModel.versionTitle("dev"), "Hotshot dev")
    }

    func testUpdateItemShowsOnlyWhenThereIsANewerRelease() {
        let menu = items(allOff, update: .none)
        XCTAssertNil(item(.installUpdate, in: menu))
        XCTAssertFalse(menu.contains { $0.title.contains("Updat") })
    }

    func testProgressReplacesTheUpdateItem() {
        let menu = items(allOff, update: .updating(ReleaseVersion(tag: "v0.4.0")!, .downloading))
        XCTAssertNil(item(.installUpdate, in: menu))
        let line = menu.first { $0.title == "Updating to v0.4.0: downloading\u{2026}" }
        XCTAssertEqual(line?.isEnabled, false)
        XCTAssertNil(line?.action)
    }

    func testEveryActionAppearsExactlyOnce() {
        let actions = items(allOff).compactMap(\.action)
        XCTAssertEqual(actions, MenuAction.allCases)
    }

    func testTargetItemIsTaggedLabel() {
        let target = items(allOff)[0]
        XCTAssertEqual(target.title, MenuModel.initialTargetTitle)
        XCTAssertEqual(target.tag, MenuModel.targetItemTag)
        XCTAssertEqual(MenuModel.targetItemTag, 100)
        XCTAssertNil(target.action)
        XCTAssertNil(target.isOn)
        XCTAssertTrue(target.isEnabled)
        let tagged = items(allOff).filter { $0.tag == MenuModel.targetItemTag }
        XCTAssertEqual(tagged.count, 1)
    }

    func testSaveToLabelShowsDirectoryAndIsDisabled() {
        let dir = items(allOff, dir: "/Users/me/Shots")[1]
        XCTAssertEqual(dir.title, "Save to: /Users/me/Shots (custom)")
        XCTAssertFalse(dir.isEnabled)
        XCTAssertNil(dir.action)
        XCTAssertEqual(dir.tag, MenuModel.saveToItemTag)
    }

    func testDefaultFolderItemAppearsOnlyWhileOverridden() {
        let overridden = items(allOff, overridden: true)
        XCTAssertEqual(
            item(.useDefaultScreenshotDir, in: overridden)?.title, "Use macOS default folder")
        let index = overridden.firstIndex { $0.action == .chooseScreenshotDir }!
        XCTAssertEqual(overridden[index + 1].action, .useDefaultScreenshotDir)

        let notOverridden = items(allOff, dir: "/Users/me/Desktop", overridden: false)
        XCTAssertNil(item(.useDefaultScreenshotDir, in: notOverridden))
        XCTAssertEqual(notOverridden[1].title, "Save to: /Users/me/Desktop (macOS default)")
    }

    func testAllPrefsOffUncheckToggles() {
        let menu = items(allOff)
        for action in [
            MenuAction.toggleAutoFocus, .toggleAutoReturn, .toggleNotifications, .toggleAutoWatch,
            .toggleClipboardWatch, .toggleUpdateCheck,
        ] {
            XCTAssertEqual(item(action, in: menu)?.isOn, false, "\(action)")
        }
    }

    func testEachCheckmarkFollowsOnlyItsOwnPref() {
        let toggles: [(MenuAction, WritableKeyPath<MenuPrefs, Bool>)] = [
            (.toggleAutoFocus, \.autoFocus),
            (.toggleAutoReturn, \.autoReturn),
            (.toggleNotifications, \.notifications),
            (.toggleAutoWatch, \.autoWatch),
            (.toggleClipboardWatch, \.clipboardWatch),
            (.toggleUpdateCheck, \.checkForUpdates),
        ]
        for (onAction, keyPath) in toggles {
            var prefs = allOff
            prefs[keyPath: keyPath] = true
            let menu = items(prefs)
            for (action, _) in toggles {
                XCTAssertEqual(
                    item(action, in: menu)?.isOn, action == onAction,
                    "\(action) with only \(onAction) on")
            }
        }
    }

    func testNonToggleItemsHaveNoCheckmarkAndOnlyQuitHasKeyEquivalent() {
        let menu = items(allOff)
        for action in [MenuAction.injectLastScreenshot, .injectClipboardNow, .chooseScreenshotDir, .useDefaultScreenshotDir, .installUpdate, .quit] {
            XCTAssertNil(item(action, in: menu)?.isOn, "\(action)")
            XCTAssertEqual(item(action, in: menu)?.isEnabled, true, "\(action)")
        }
        XCTAssertEqual(item(.quit, in: menu)?.keyEquivalent, "q")
        XCTAssertEqual(menu.filter { !$0.keyEquivalent.isEmpty }.count, 1)
    }

    func testSeparatorShape() {
        let separator = MenuModel.Item.separator
        XCTAssertTrue(separator.isSeparator)
        XCTAssertNil(separator.action)
        XCTAssertNil(separator.isOn)
        XCTAssertEqual(items(allOff).filter(\.isSeparator).count, 5)
    }

    // MARK: - targetTitle

    func testTargetTitleUsesNameOrUnknown() {
        XCTAssertEqual(MenuModel.targetTitle("zsh"), "Target: zsh")
        XCTAssertEqual(MenuModel.targetTitle(nil), "Target: unknown")
    }

    // MARK: - toggle

    func testSimpleTogglesFlipOnlyTheirPrefWithNoWatcherCommand() {
        let cases: [(MenuAction, WritableKeyPath<MenuPrefs, Bool>)] = [
            (.toggleAutoFocus, \.autoFocus),
            (.toggleAutoReturn, \.autoReturn),
            (.toggleNotifications, \.notifications),
            (.toggleUpdateCheck, \.checkForUpdates),
        ]
        for (action, keyPath) in cases {
            var expectedOn = allOff
            expectedOn[keyPath: keyPath] = true
            XCTAssertEqual(
                MenuModel.toggle(action, prefs: allOff),
                MenuModel.ToggleResult(prefs: expectedOn, command: nil), "\(action) on")
            XCTAssertEqual(
                MenuModel.toggle(action, prefs: expectedOn),
                MenuModel.ToggleResult(prefs: allOff, command: nil), "\(action) off")
        }
    }

    func testAutoWatchToggleStartsAndStopsOnlyScreenshotWatcher() {
        var on = allOff
        on.autoWatch = true
        XCTAssertEqual(
            MenuModel.toggle(.toggleAutoWatch, prefs: allOff),
            MenuModel.ToggleResult(prefs: on, command: .startScreenshots))

        var clipOnWatchOn = on
        clipOnWatchOn.clipboardWatch = true
        var clipOnWatchOff = allOff
        clipOnWatchOff.clipboardWatch = true
        XCTAssertEqual(
            MenuModel.toggle(.toggleAutoWatch, prefs: clipOnWatchOn),
            MenuModel.ToggleResult(prefs: clipOnWatchOff, command: .stopScreenshots))
    }

    func testClipboardWatchToggleStartsAndStopsOnlyClipboardWatcher() {
        var on = allOff
        on.clipboardWatch = true
        XCTAssertEqual(
            MenuModel.toggle(.toggleClipboardWatch, prefs: allOff),
            MenuModel.ToggleResult(prefs: on, command: .startClipboard))

        var watchOnClipOn = on
        watchOnClipOn.autoWatch = true
        var watchOnClipOff = allOff
        watchOnClipOff.autoWatch = true
        XCTAssertEqual(
            MenuModel.toggle(.toggleClipboardWatch, prefs: watchOnClipOn),
            MenuModel.ToggleResult(prefs: watchOnClipOff, command: .stopClipboard))
    }

    func testNonToggleActionsLeavePrefsAndWatchersAlone() {
        let prefs = MenuPrefs(
            autoFocus: true, autoReturn: false, notifications: true, autoWatch: false,
            clipboardWatch: true, checkForUpdates: true)
        for action in [MenuAction.injectLastScreenshot, .injectClipboardNow, .chooseScreenshotDir, .useDefaultScreenshotDir, .installUpdate, .quit] {
            XCTAssertEqual(
                MenuModel.toggle(action, prefs: prefs),
                MenuModel.ToggleResult(prefs: prefs, command: nil), "\(action)")
        }
    }

    // MARK: - selectorName

    func testSelectorNamesAreDistinct() {
        let names = MenuAction.allCases.map(\.selectorName)
        XCTAssertEqual(Set(names).count, MenuAction.allCases.count)
    }

    func testSelectorNamesMatchDelegateHandlers() {
        XCTAssertEqual(
            MenuAction.allCases.map(\.selectorName),
            [
                "toggleAutoFocus",
                "toggleAutoReturn",
                "toggleNotifications",
                "toggleAutoWatch",
                "toggleClipboardWatch",
                "toggleUpdateCheck",
                "injectLastScreenshot",
                "injectClipboardNow",
                "chooseScreenshotDir",
                "useDefaultScreenshotDir",
                "installUpdate",
                "terminate:",
            ])
    }

    // MARK: - PrefKey / MenuPrefs subscript

    func testPrefKeysPersistUnderTheirUserDefaultKeys() {
        XCTAssertEqual(
            PrefKey.allCases.map(\.defaultsKey),
            [PREF_AUTO_FOCUS, PREF_AUTO_RETURN, PREF_NOTIFICATIONS, PREF_AUTO_WATCH, PREF_CLIPBOARD_WATCH, PREF_CHECK_FOR_UPDATES])
        XCTAssertEqual(Set(PrefKey.allCases.map(\.defaultsKey)).count, PrefKey.allCases.count)
    }

    func testSubscriptReadsEachPref() {
        for key in PrefKey.allCases {
            var prefs = allOff
            switch key {
            case .autoFocus: prefs.autoFocus = true
            case .autoReturn: prefs.autoReturn = true
            case .notifications: prefs.notifications = true
            case .autoWatch: prefs.autoWatch = true
            case .clipboardWatch: prefs.clipboardWatch = true
            case .checkForUpdates: prefs.checkForUpdates = true
            }
            XCTAssertEqual(PrefKey.allCases.filter { prefs[$0] }, [key])
        }
    }

    // MARK: - changedPrefs

    func testChangedPrefsIsEmptyForEqualPrefs() {
        XCTAssertEqual(MenuModel.changedPrefs(from: allOff, to: allOff), [])
    }

    func testChangedPrefsListsEveryDifferenceInOrder() {
        let allOn = MenuPrefs(
            autoFocus: true, autoReturn: true, notifications: true, autoWatch: true,
            clipboardWatch: true, checkForUpdates: true)
        XCTAssertEqual(MenuModel.changedPrefs(from: allOff, to: allOn), PrefKey.allCases)
        XCTAssertEqual(MenuModel.changedPrefs(from: allOn, to: allOff), PrefKey.allCases)
    }

    // MARK: - applyScreenshotDirectoryChange

    func testDirectoryChangeRestartsScreenshotWatcherWhenAutoWatchOn() {
        watcherCalls = []
        MenuModel.applyScreenshotDirectoryChange(autoWatch: true, watchers: watchers)
        XCTAssertEqual(watcherCalls, ["startScreenshots"])
    }

    func testDirectoryChangeDoesNothingWhenAutoWatchOff() {
        watcherCalls = []
        MenuModel.applyScreenshotDirectoryChange(autoWatch: false, watchers: watchers)
        XCTAssertEqual(watcherCalls, [])
    }

    // MARK: - applyToggle

    private var persisted: [(PrefKey, Bool)] = []
    private var watcherCalls: [String] = []

    private var watchers: WatcherControls {
        WatcherControls(
            startScreenshots: { [unowned self] in self.watcherCalls.append("startScreenshots") },
            stopScreenshots: { [unowned self] in self.watcherCalls.append("stopScreenshots") },
            startClipboard: { [unowned self] in self.watcherCalls.append("startClipboard") },
            stopClipboard: { [unowned self] in self.watcherCalls.append("stopClipboard") })
    }

    private func apply(_ action: MenuAction, _ prefs: MenuPrefs) -> MenuPrefs {
        persisted = []
        watcherCalls = []
        return MenuModel.applyToggle(
            action, prefs: prefs, persist: { [unowned self] key, value in self.persisted.append((key, value)) },
            watchers: watchers)
    }

    func testApplyTogglePersistsExactlyTheFlippedPref() {
        let cases: [(MenuAction, PrefKey)] = [
            (.toggleAutoFocus, .autoFocus),
            (.toggleAutoReturn, .autoReturn),
            (.toggleNotifications, .notifications),
            (.toggleAutoWatch, .autoWatch),
            (.toggleClipboardWatch, .clipboardWatch),
            (.toggleUpdateCheck, .checkForUpdates),
        ]
        for (action, key) in cases {
            let next = apply(action, allOff)
            XCTAssertEqual(persisted.map { $0.0 }, [key], "\(action)")
            XCTAssertEqual(persisted.map { $0.1 }, [true], "\(action)")
            XCTAssertEqual(next, MenuModel.toggle(action, prefs: allOff).prefs, "\(action)")
        }
    }

    func testApplyToggleRunsOnlyTheWatchersCommand() {
        _ = apply(.toggleAutoFocus, allOff)
        XCTAssertEqual(watcherCalls, [])

        _ = apply(.toggleAutoWatch, allOff)
        XCTAssertEqual(watcherCalls, ["startScreenshots"])

        var watching = allOff
        watching.autoWatch = true
        _ = apply(.toggleAutoWatch, watching)
        XCTAssertEqual(watcherCalls, ["stopScreenshots"])
        XCTAssertEqual(persisted.map { $0.0 }, [.autoWatch])
        XCTAssertEqual(persisted.map { $0.1 }, [false])

        _ = apply(.toggleClipboardWatch, allOff)
        XCTAssertEqual(watcherCalls, ["startClipboard"])

        var clipping = allOff
        clipping.clipboardWatch = true
        _ = apply(.toggleClipboardWatch, clipping)
        XCTAssertEqual(watcherCalls, ["stopClipboard"])
    }

    func testApplyToggleIgnoresNonToggleActions() {
        for action in [MenuAction.injectLastScreenshot, .injectClipboardNow, .chooseScreenshotDir, .useDefaultScreenshotDir, .installUpdate, .quit] {
            XCTAssertEqual(apply(action, allOff), allOff, "\(action)")
            XCTAssertTrue(persisted.isEmpty, "\(action)")
            XCTAssertEqual(watcherCalls, [], "\(action)")
        }
    }
}
