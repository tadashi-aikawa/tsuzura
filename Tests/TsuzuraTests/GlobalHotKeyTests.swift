import AppKit
import Testing
@testable import Tsuzura
import TsuzuraCore

private let fixtureBinding = GlobalHotKey("ctrl+opt+space")

@MainActor
private final class HotKeyFixture {
    var active = false
    var activationAccepted = true
    var becomesActive = true
    var activationTimeout: Duration = .seconds(1)
    var previousTerminated = false
    var registrationSucceeds = true
    var revealedFrame: NSRect?
    var visibleFrame = NSRect(x: 50, y: 60, width: 900, height: 650)
    private(set) var bindings: [GlobalHotKey] = []
    private(set) var actions: [String] = []
    private(set) var press: (@MainActor () -> Void)?

    var environment: GlobalHotKeyController.Environment {
        .init(isActive: { self.active }, frontmostApplication: {
            .init(isTerminated: { self.previousTerminated },
                  yieldActivation: { self.actions.append("yield") },
                  activate: { self.actions.append("activate previous") })
        }, visibleFrameAtPointer: { self.visibleFrame }, show: { window in
            self.revealedFrame = window.frame
            self.actions.append("show")
        }, activate: {
            self.actions.append("activate TSUZURA")
            self.active = self.activationAccepted && self.becomesActive
            return self.activationAccepted
        }, hide: {
            self.actions.append("hide")
            self.active = false
        }, activationTimeout: activationTimeout)
    }

    func register(_ binding: GlobalHotKey, action: @escaping @MainActor () -> Void) -> (() -> Void)? {
        bindings.append(binding)
        guard registrationSucceeds else { return nil }
        press = action
        return { self.press = nil }
    }
}

@Test @MainActor func pointerOnDisplayTopEdgeUsesThatDisplay() {
    let upper = NSRect(x: 0, y: 0, width: 1000, height: 800)
    let lower = NSRect(x: 0, y: -800, width: 1000, height: 800)
    let upperVisible = upper.insetBy(dx: 0, dy: 20)
    let lowerVisible = lower.insetBy(dx: 0, dy: 30)
    let screens = [(upper, upperVisible), (lower, lowerVisible)]
    #expect(GlobalHotKeyController.visibleFrame(at: NSPoint(x: 100, y: lower.maxY), in: screens) == lowerVisible)
    #expect(GlobalHotKeyController.visibleFrame(at: NSPoint(x: 100, y: lower.maxY + 1), in: screens) == upperVisible)
}

@Test(arguments: [false, true]) @MainActor
func globalHotKeyCentersExistingWindowAndFitsTheVisibleFrame(oversized: Bool) async throws {
    try await withBrowser { browser, window in
        let fixture = HotKeyFixture()
        if oversized { fixture.visibleFrame.size = NSSize(width: 610, height: 380) }
        let previousSize = window.frame.size
        let previousPane = browser.activePane
        _ = previousPane.handle(key: KeyStroke("w", modifiers: .control))
        _ = previousPane.handle(key: KeyStroke("s"))
        let active = browser.activePane
        try #require(active !== previousPane)
        let directoryPath = active.directoryPath
        let controller = GlobalHotKeyController(browser: browser, configuration: .success(fixtureBinding),
                                               environment: fixture.environment, register: fixture.register)
        withExtendedLifetime(controller) { fixture.press?() }
        #expect(fixture.bindings == [fixtureBinding])
        let frame = try #require(fixture.revealedFrame)
        #expect(frame.midX == fixture.visibleFrame.midX && frame.midY == fixture.visibleFrame.midY)
        #expect(frame.size == (oversized ? fixture.visibleFrame.size : previousSize))
        #expect(window.collectionBehavior.contains([.moveToActiveSpace, .canJoinAllApplications, .fullScreenAuxiliary]))
        #expect(browser.activePane === active && browser.panes.contains { $0 === previousPane })
        #expect(active.directoryPath == directoryPath)
    }
}

private final class FullScreenHotKeyWindow: BrowserWindow {
    var simulatedFullScreen = false
    override var styleMask: NSWindow.StyleMask {
        get { simulatedFullScreen ? super.styleMask.union(.fullScreen) : super.styleMask }
        set { super.styleMask = newValue.subtracting(.fullScreen) }
    }
}

@Test @MainActor func globalHotKeyOnlyActivatesAnAlreadyFullScreenWindow() async throws {
    let window = FullScreenHotKeyWindow()
    try await withBrowser(window: window) { browser, _ in
        let pane = browser.activePane
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(pane.pathLeadingInset == 84)
        window.simulatedFullScreen = true
        browser.windowDidEnterFullScreen(Notification(name: NSWindow.didEnterFullScreenNotification, object: window))
        window.collectionBehavior = .fullScreenPrimary
        let frame = window.frame
        let level = window.level
        let fixture = HotKeyFixture()
        let controller = GlobalHotKeyController(browser: browser, configuration: .success(fixtureBinding),
                                               environment: fixture.environment, register: fixture.register)
        let press = try #require(fixture.press)
        press()
        #expect(fixture.actions == ["activate TSUZURA"])
        controller.applicationDidBecomeActive()
        press()
        withExtendedLifetime(controller) { press() }
        #expect(fixture.actions == ["activate TSUZURA", "yield", "hide", "activate previous", "activate TSUZURA"])
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(pane.pathLeadingInset == 18)
        #expect(window.frame == frame && window.level == level)
        #expect(window.collectionBehavior == .fullScreenPrimary)
        #expect(!window.isVisible)
        window.simulatedFullScreen = false
        browser.windowDidExitFullScreen(Notification(name: NSWindow.didExitFullScreenNotification, object: window))
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(pane.pathLeadingInset == 84)
    }
}

private enum PreviousApplicationState: CaseIterable {
    case available, terminated, manuallyReactivated
}

@Test(arguments: PreviousApplicationState.allCases) @MainActor
private func globalHotKeyHidesAndReturnsToTheRememberedApplication(_ state: PreviousApplicationState) async throws {
    try await withBrowser { browser, window in
        let fixture = HotKeyFixture()
        let originalBehavior = window.collectionBehavior
        let originalLevel = window.level
        let controller = GlobalHotKeyController(browser: browser, configuration: .success(fixtureBinding),
                                               environment: fixture.environment, register: fixture.register)
        let press = try #require(fixture.press)
        press()
        controller.applicationDidBecomeActive()
        switch state {
        case .available: break
        case .terminated: fixture.previousTerminated = true
        case .manuallyReactivated:
            fixture.active = false
            controller.applicationDidResignActive()
            fixture.active = true
            controller.applicationDidBecomeActive()
        }
        withExtendedLifetime(controller) { press() }
        let summon = ["show", "activate TSUZURA"]
        let hide = state == .available ? ["yield", "hide", "activate previous"] : ["hide"]
        #expect(fixture.actions == summon + hide)
        #expect(window.collectionBehavior == originalBehavior && window.level == originalLevel)
    }
}

@Test(arguments: [false, true]) @MainActor
func failedGlobalHotKeyActivationForgetsThePreviousApplication(requestAccepted: Bool) async throws {
    try await withBrowser { browser, window in
        let fixture = HotKeyFixture()
        fixture.activationAccepted = requestAccepted
        fixture.becomesActive = false
        fixture.activationTimeout = .zero
        let originalBehavior = window.collectionBehavior
        let originalLevel = window.level
        let controller = GlobalHotKeyController(browser: browser, configuration: .success(fixtureBinding),
                                               environment: fixture.environment, register: fixture.register)
        let press = try #require(fixture.press)
        press()
        if requestAccepted { try await waitFor { window.collectionBehavior == originalBehavior } }
        #expect(window.collectionBehavior == originalBehavior && window.level == originalLevel)

        fixture.active = true
        controller.applicationDidBecomeActive()
        withExtendedLifetime(controller) { press() }
        #expect(fixture.actions == ["show", "activate TSUZURA", "hide"])
    }
}

@Test(arguments: ["rename", "path"]) @MainActor
func hidingWithTheGlobalHotKeyCancelsInput(entry: String) async throws {
    try await withBrowser { browser, window in
        let fixture = HotKeyFixture()
        fixture.active = true
        let controller = GlobalHotKeyController(browser: browser, configuration: .success(fixtureBinding),
                                               environment: fixture.environment, register: fixture.register)
        let press = try #require(fixture.press)
        let pane = browser.activePane
        _ = pane.handle(key: entry == "rename" ? KeyStroke("r") : KeyStroke("l", modifiers: .command))
        let editor = try #require(window.firstResponder as? NSTextView)
        try #require(editor.isFieldEditor)
        editor.string = "unconfirmed"
        withExtendedLifetime(controller) { press() }
        try await waitFor { !pane.isLoading }
        #expect(window.firstResponder !== editor)
        #expect(pane.previewEntry?.name == "0.txt")
        #expect(fixture.actions == ["hide"])
    }
}

private enum HotKeySetting: CaseIterable {
    case missing, invalid, fileError, registrationFailure
}

@Test(arguments: HotKeySetting.allCases) @MainActor
private func globalHotKeyReadsOptionalConfigurationAndReportsErrors(_ setting: HotKeySetting) async throws {
    try await withBrowser { browser, _ in
        let fixture = HotKeyFixture()
        fixture.registrationSucceeds = false
        let configuration: Result<GlobalHotKey?, TsuzuraConfig.LoadError> = switch setting {
        case .missing: .success(nil)
        case .invalid: .failure(.invalidGlobalHotKey)
        case .fileError: .failure(.file(path: "~/.config/tsuzura/config.toml", reason: "パスがフォルダです"))
        case .registrationFailure: .success(fixtureBinding)
        }
        let controller = GlobalHotKeyController(browser: browser, configuration: configuration,
                                               environment: fixture.environment, register: fixture.register)
        withExtendedLifetime(controller) {
            #expect(fixture.bindings.count == (setting == .registrationFailure ? 1 : 0))
            #expect(fixture.press == nil)
        }
        let footer = try #require(browser.activePane.view.subviews.compactMap { $0 as? NSStackView }.first)
        let status = try #require(footer.arrangedSubviews.compactMap { $0 as? NSTextField }.last)
        let expected = switch setting {
        case .missing: ""
        case .invalid: "グローバルホットキーの指定を読めません"
        case .fileError: "設定ファイルを読めません: ~/.config/tsuzura/config.toml: パスがフォルダです"
        case .registrationFailure: "グローバルホットキーを登録できません"
        }
        #expect(status.stringValue == expected)
    }
}
