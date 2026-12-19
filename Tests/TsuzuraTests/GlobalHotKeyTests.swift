import AppKit
import Testing
@testable import Tsuzura
import TsuzuraCore

private let fixtureBinding = GlobalHotKey("ctrl+opt+space")

private class HotKeyWindow: BrowserWindow {
    var simulatedVisible = false
    var simulatedActiveSpace = true
    var simulatedMiniaturized = false
    var simulatedZoomed = false
    private(set) var windowActions: [String] = []
    override var isVisible: Bool { simulatedVisible }
    override var isOnActiveSpace: Bool { simulatedActiveSpace }
    override var isMiniaturized: Bool { simulatedMiniaturized }
    override var isZoomed: Bool { simulatedZoomed }

    override func deminiaturize(_ sender: Any?) {
        windowActions.append("deminiaturize")
        simulatedMiniaturized = false
    }

    override func makeKeyAndOrderFront(_ sender: Any?) {
        windowActions.append("order front")
        simulatedVisible = true
        if collectionBehavior.contains(.moveToActiveSpace) { simulatedActiveSpace = true }
    }

    override func close() {
        windowActions.append("close")
        super.close()
    }
}

@MainActor
private func withHotKeyBrowser(window: HotKeyWindow = HotKeyWindow(), defaults: UserDefaults? = nil,
                               _ test: @MainActor (BrowserWindowController, HotKeyWindow) async throws -> Void) async throws {
    let visibleFrame = NSRect(x: 0, y: 40, width: 1440, height: 900)
    try await withBrowser(fixtureExtension: "txt", window: window, defaults: defaults, startupVisibleFrame: visibleFrame,
                          keyWindowCheck: { _ in true }) { browser, _ in
        defer { window.simulatedVisible = false }
        try await test(browser, window)
    }
}

@MainActor
private final class HotKeyFixture {
    let window: HotKeyWindow
    var active = false
    var activationAccepted = true
    var becomesActive = true
    var activationTimeout: Duration = .seconds(1)
    var previousTerminated = false
    var registrationSucceeds = true
    var revealedFrame: NSRect?
    var visibleFrame = NSRect(x: 50, y: 60, width: 1400, height: 900)
    private(set) var bindings: [GlobalHotKey] = []
    private(set) var actions: [String] = []
    private(set) var activationOptions: [NSApplication.ActivationOptions] = []
    private(set) var press: (@MainActor () -> Void)?

    init(_ window: HotKeyWindow) { self.window = window }

    var environment: GlobalHotKeyController.Environment {
        .init(isActive: { self.active }, frontmostApplication: {
            .init(isTerminated: { self.previousTerminated },
                  yieldActivation: { self.actions.append("yield") },
                  activate: { self.actions.append("activate previous") })
        }, visibleFrameAtPointer: { self.visibleFrame }, show: { window in
            self.revealedFrame = window.frame
            self.actions.append("show")
            window.makeKeyAndOrderFront(nil)
        }, activate: { options in
            self.actions.append("activate TSUZURA")
            self.activationOptions.append(options)
            self.active = self.activationAccepted && self.becomesActive
            if self.active, options.contains(.activateAllWindows) { self.window.simulatedActiveSpace = true }
            return self.activationAccepted
        }, hide: {
            self.actions.append("hide")
            self.active = false
            self.window.simulatedVisible = false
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
    try await withHotKeyBrowser { browser, window in
        let fixture = HotKeyFixture(window)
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

private final class FullScreenHotKeyWindow: HotKeyWindow {
    var simulatedFullScreen = false
    override var styleMask: NSWindow.StyleMask {
        get { simulatedFullScreen ? super.styleMask.union(.fullScreen) : super.styleMask }
        set { super.styleMask = newValue.subtracting(.fullScreen) }
    }
}

@Test @MainActor func globalHotKeyRevealsAnAlreadyFullScreenWindowInPlace() async throws {
    let window = FullScreenHotKeyWindow()
    let defaults = MemoryDefaults()
    let saved = try JSONEncoder().encode(NSSize(width: 970, height: 610))
    defaults.set(saved, forKey: BrowserWindowController.windowSizeKey)
    try await withHotKeyBrowser(window: window, defaults: defaults) { browser, _ in
        let pane = browser.activePane
        window.simulatedFullScreen = true
        window.collectionBehavior = .fullScreenPrimary
        resizeWindowAsUser(browser, window: window, to: NSRect(x: 0, y: 0, width: 1360, height: 800))
        let frame = window.frame
        let level = window.level
        let fixture = HotKeyFixture(window)
        let controller = GlobalHotKeyController(browser: browser, configuration: .success(fixtureBinding),
                                               environment: fixture.environment, register: fixture.register)
        let press = try #require(fixture.press)
        press()
        #expect(fixture.actions == ["show", "activate TSUZURA"])
        controller.applicationDidBecomeActive()
        press()
        #expect(defaults.data(forKey: BrowserWindowController.windowSizeKey) == saved)
        #expect(defaults.string(forKey: BrowserWindowController.lastDirectoryKey) == pane.directoryPath)
        let delegate = AppDelegate(browser: browser)
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification, object: NSApp))
        #expect(defaults.data(forKey: BrowserWindowController.windowSizeKey) == saved)
        withExtendedLifetime(controller) { press() }
        #expect(fixture.actions == ["show", "activate TSUZURA", "yield", "hide", "activate previous", "show", "activate TSUZURA"])
        #expect(window.frame == frame && window.level == level)
        #expect(window.collectionBehavior == .fullScreenPrimary)
        #expect(window.isVisible)
    }
}

@Test(arguments: [false, true]) @MainActor
func globalHotKeyRestoresThePreferredSizeAfterHidingOnASmallDisplay(userResized: Bool) async throws {
    let defaults = MemoryDefaults()
    try await withHotKeyBrowser(defaults: defaults) { browser, window in
        let adjusted = NSSize(width: 990, height: 660)
        let preferred = userResized ? adjusted : NSSize(width: 1120, height: 700)
        if userResized {
            resizeWindowAsUser(browser, window: window, to: NSRect(origin: window.frame.origin, size: adjusted))
        }
        let fixture = HotKeyFixture(window)
        let largeDisplay = fixture.visibleFrame
        fixture.visibleFrame.size = NSSize(width: 680, height: 420)
        let controller = GlobalHotKeyController(browser: browser, configuration: .success(fixtureBinding),
                                               environment: fixture.environment, register: fixture.register)
        let press = try #require(fixture.press)
        press()
        #expect(window.frame.size == fixture.visibleFrame.size)
        controller.applicationDidBecomeActive()
        press()
        #expect(!window.isVisible)
        let saved = try defaults.data(forKey: BrowserWindowController.windowSizeKey)
            .map { try JSONDecoder().decode(NSSize.self, from: $0) }
        #expect(saved == (userResized ? adjusted : nil))
        fixture.visibleFrame = largeDisplay
        withExtendedLifetime(controller) { press() }
        #expect(window.isVisible && window.frame.size == preferred)
    }
}

@Test @MainActor func hidingAndQuittingWithoutMovingTheDividerLeaveThePreviewFractionUnset() async throws {
    let defaults = MemoryDefaults()
    try await withHotKeyBrowser(defaults: defaults) { browser, window in
        let fixture = HotKeyFixture(window)
        fixture.active = true
        window.simulatedVisible = true
        let controller = GlobalHotKeyController(browser: browser, environment: fixture.environment)
        let delegate = AppDelegate(browser: browser, globalHotKey: controller)
        window.performClose(nil)
        #expect(!window.isVisible)
        #expect(defaults.object(forKey: BrowserWindowController.previewFractionKey) == nil)
        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification, object: NSApp))
        #expect(defaults.object(forKey: BrowserWindowController.previewFractionKey) == nil)
    }
}

@Test @MainActor func hidingTheAppSavesThePreviewFractionWithoutAWindowResize() async throws {
    let defaults = MemoryDefaults()
    try await withHotKeyBrowser(defaults: defaults) { browser, window in
        let fixture = HotKeyFixture(window)
        fixture.active = true
        window.simulatedVisible = true
        let controller = GlobalHotKeyController(browser: browser, environment: fixture.environment)
        let preview = browser.preview.view
        let split = try #require(preview.superview as? NSSplitView)
        split.setPosition(650, ofDividerAt: 0)
        let fraction = preview.frame.width / (split.bounds.width - split.dividerThickness)
        withExtendedLifetime(controller) { window.performClose(nil) }
        #expect(!window.isVisible)
        #expect(defaults.object(forKey: BrowserWindowController.previewFractionKey) as? Double == Double(fraction))
        #expect(defaults.data(forKey: BrowserWindowController.windowSizeKey) == nil)
    }
}

@Test @MainActor func hidingAZoomedWindowPreservesTheUserSizeForNextLaunch() async throws {
    let defaults = MemoryDefaults()
    let adjusted = NSSize(width: 940, height: 600)
    try await withHotKeyBrowser(defaults: defaults) { browser, window in
        let fixture = HotKeyFixture(window)
        fixture.active = true
        window.simulatedVisible = true
        resizeWindowAsUser(browser, window: window, to: NSRect(origin: window.frame.origin, size: adjusted))
        window.simulatedZoomed = true
        resizeWindowAsUser(browser, window: window, to: fixture.visibleFrame)
        let controller = GlobalHotKeyController(browser: browser, environment: fixture.environment)
        withExtendedLifetime(controller) { window.performClose(nil) }
        #expect(!window.isVisible)
        let saved = try #require(defaults.data(forKey: BrowserWindowController.windowSizeKey))
        #expect(try JSONDecoder().decode(NSSize.self, from: saved) == adjusted)
    }
    try await withHotKeyBrowser(defaults: defaults) { _, window in
        #expect(window.frame.size == adjusted)
    }
}

@Test @MainActor func globalHotKeyRequestsTheFullScreenSpaceEvenWhenTheAppIsActive() async throws {
    let window = FullScreenHotKeyWindow()
    try await withHotKeyBrowser(window: window) { browser, _ in
        window.simulatedFullScreen = true
        window.simulatedVisible = true
        window.simulatedActiveSpace = false
        window.collectionBehavior = .fullScreenPrimary
        let frame = window.frame
        let level = window.level
        let fixture = HotKeyFixture(window)
        fixture.active = true
        let controller = GlobalHotKeyController(browser: browser, configuration: .success(fixtureBinding),
                                               environment: fixture.environment, register: fixture.register)
        let press = try #require(fixture.press)
        withExtendedLifetime(controller) { press() }
        #expect(fixture.actions == ["show", "activate TSUZURA"])
        #expect(fixture.activationOptions == [.activateAllWindows])
        #expect(window.isOnActiveSpace && window.styleMask.contains(.fullScreen))
        #expect(window.collectionBehavior == .fullScreenPrimary && window.frame == frame && window.level == level)
    }
}

private enum PreviousApplicationState: CaseIterable {
    case available, terminated, manuallyReactivated
}

@Test(arguments: PreviousApplicationState.allCases) @MainActor
private func globalHotKeyHidesAndReturnsToTheRememberedApplication(_ state: PreviousApplicationState) async throws {
    try await withHotKeyBrowser { browser, window in
        let fixture = HotKeyFixture(window)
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
    try await withHotKeyBrowser { browser, window in
        let fixture = HotKeyFixture(window)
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
    try await withHotKeyBrowser { browser, window in
        let fixture = HotKeyFixture(window)
        fixture.active = true
        window.simulatedVisible = true
        let controller = GlobalHotKeyController(browser: browser, configuration: .success(fixtureBinding),
                                               environment: fixture.environment, register: fixture.register)
        let press = try #require(fixture.press)
        let pane = browser.activePane
        _ = pane.handle(key: entry == "rename" ? KeyStroke("c") : KeyStroke("l", modifiers: .command))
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

private enum WindowCloseAction: CaseIterable {
    case closeButton, closeMenu, commandW
}

@MainActor
private func commandW(in window: NSWindow) throws -> NSEvent {
    try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
        timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "w",
        charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13))
}

@Test(arguments: WindowCloseAction.allCases) @MainActor
private func closingHidesTheExistingWindowAndTheHotKeyReopensIt(_ action: WindowCloseAction) async throws {
    let defaults = MemoryDefaults()
    try await withHotKeyBrowser(defaults: defaults) { browser, window in
        let fixture = HotKeyFixture(window)
        let controller = GlobalHotKeyController(browser: browser, configuration: .success(fixtureBinding),
                                               environment: fixture.environment, register: fixture.register)
        let delegate = AppDelegate(browser: browser, globalHotKey: controller)
        #expect(!delegate.applicationShouldTerminateAfterLastWindowClosed(NSApp))
        let press = try #require(fixture.press)
        press()
        delegate.applicationDidBecomeActive(Notification(name: NSApplication.didBecomeActiveNotification, object: NSApp))
        var pane = browser.activePane
        _ = pane.handle(key: KeyStroke("w", modifiers: .control))
        _ = pane.handle(key: KeyStroke("s"))
        pane = browser.activePane
        try await waitFor { !pane.isLoading }
        resizeWindowAsUser(browser, window: window,
                           to: NSRect(origin: window.frame.origin, size: NSSize(width: 930, height: 610)))
        _ = pane.handle(key: KeyStroke("l", modifiers: .command))
        let editor = try #require(window.firstResponder as? NSTextView)
        editor.string = "unconfirmed"

        let mainMenu = TsuzuraApp.makeMainMenu()
        let fileMenu = try #require(mainMenu.items.compactMap(\.submenu).first { $0.title == "ファイル" })
        let close = try #require(fileMenu.item(withTitle: "閉じる"))
        #expect(close.target == nil && close.action == #selector(NSWindow.performClose(_:)))
        close.target = window
        switch action {
        case .closeButton:
            try #require(window.standardWindowButton(.closeButton)).performClick(nil)
        case .closeMenu:
            fileMenu.performActionForItem(at: fileMenu.index(of: close))
        case .commandW:
            let event = try commandW(in: window)
            // ウィンドウが処理しなかったキーを、非表示テストでは明示した送り先のメニューに渡す。
            try #require(!window.performKeyEquivalent(with: event))
            try #require(fileMenu.performKeyEquivalent(with: event))
        }
        #expect(fixture.actions == ["show", "activate TSUZURA", "yield", "hide", "activate previous"])
        #expect(!window.isVisible && window.windowActions == ["order front"])
        #expect(window.firstResponder !== editor)
        #expect(defaults.string(forKey: BrowserWindowController.lastDirectoryKey) == pane.directoryPath)
        let size = try #require(defaults.data(forKey: BrowserWindowController.windowSizeKey))
        #expect(try JSONDecoder().decode(NSSize.self, from: size) == window.frame.size)
        press()
        #expect(window.isVisible && browser.window === window)
        #expect(browser.activePane === pane && browser.panes.count == 2)
        #expect(window.windowActions == ["order front", "order front"])
        withExtendedLifetime(delegate) {}
    }
}

@Test(arguments: [KeyStroke(":"), KeyStroke("w", modifiers: .control)]) @MainActor
func commandWCancelsPendingPrefixWithoutHidingTheWindow(_ prefix: KeyStroke) async throws {
    try await withHotKeyBrowser { browser, window in
        window.simulatedVisible = true
        let pane = browser.activePane
        try #require(pane.handle(key: prefix) && pane.awaitingPrefixKey)
        let event = try commandW(in: window)
        #expect(window.performKeyEquivalent(with: event))
        #expect(!pane.awaitingPrefixKey && window.isVisible)
    }
}

@Test @MainActor func globalHotKeyRestoresAMinimizedWindowEvenWhileTheAppIsActive() async throws {
    try await withHotKeyBrowser { browser, window in
        let fixture = HotKeyFixture(window)
        fixture.active = true
        window.simulatedMiniaturized = true
        var environment = fixture.environment
        environment.show = GlobalHotKeyController.Environment().show
        let controller = GlobalHotKeyController(browser: browser, configuration: .success(fixtureBinding),
                                               environment: environment, register: fixture.register)
        let press = try #require(fixture.press)
        withExtendedLifetime(controller) { press() }
        #expect(window.windowActions == ["deminiaturize", "order front"])
        #expect(!window.isMiniaturized && window.isVisible && browser.window === window)
        #expect(fixture.activationOptions.isEmpty)
    }
}

@Test @MainActor func globalHotKeyBringsAWindowOnAnotherSpaceToTheActiveSpace() async throws {
    try await withHotKeyBrowser { browser, window in
        window.simulatedVisible = true
        window.simulatedActiveSpace = false
        let fixture = HotKeyFixture(window)
        fixture.active = true
        let controller = GlobalHotKeyController(browser: browser, configuration: .success(fixtureBinding),
                                               environment: fixture.environment, register: fixture.register)
        let press = try #require(fixture.press)
        withExtendedLifetime(controller) { press() }
        #expect(fixture.actions == ["show", "activate TSUZURA"])
        #expect(window.collectionBehavior.contains(.moveToActiveSpace))
        #expect(window.isVisible && window.isOnActiveSpace)
    }
}

@Test(arguments: [false, true]) @MainActor
func dockAndAppActivationRevealTheHiddenWindowWithNoGlobalHotKey(fromDock: Bool) async throws {
    try await withHotKeyBrowser { browser, window in
        window.simulatedVisible = true
        let fixture = HotKeyFixture(window)
        fixture.active = true
        let controller = GlobalHotKeyController(browser: browser, environment: fixture.environment, register: fixture.register)
        let delegate = AppDelegate(browser: browser, globalHotKey: controller)
        window.performClose(nil)
        #expect(!window.isVisible && fixture.bindings.isEmpty)
        fixture.active = true
        let becomeActive = Notification(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        if fromDock {
            #expect(!delegate.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false))
        } else {
            delegate.applicationDidBecomeActive(becomeActive)
        }
        #expect(window.isVisible && browser.window === window)
        #expect(fixture.actions == ["hide", "show"])
        delegate.applicationDidBecomeActive(becomeActive)
        #expect(window.windowActions == ["order front"])
    }
}

private enum HotKeySetting: CaseIterable {
    case missing, invalid, fileError, registrationFailure
}

@Test(arguments: HotKeySetting.allCases) @MainActor
private func globalHotKeyReadsOptionalConfigurationAndReportsErrors(_ setting: HotKeySetting) async throws {
    try await withHotKeyBrowser { browser, window in
        let fixture = HotKeyFixture(window)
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
