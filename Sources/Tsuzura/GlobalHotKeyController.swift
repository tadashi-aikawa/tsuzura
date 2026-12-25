import AppKit
import Carbon.HIToolbox
import TsuzuraCore

@MainActor
final class GlobalHotKeyController {
    typealias Register = @MainActor (GlobalHotKey, @escaping @MainActor () -> Void) -> (() -> Void)?

    struct Application {
        let isTerminated: @MainActor () -> Bool
        let yieldActivation: @MainActor () -> Void
        let activate: @MainActor () -> Void
    }

    struct Environment {
        var isActive: @MainActor () -> Bool = { NSApp.isActive }
        var frontmostApplication: @MainActor () -> Application? = {
            guard let application = NSWorkspace.shared.frontmostApplication,
                  application.processIdentifier != NSRunningApplication.current.processIdentifier else { return nil }
            return Application(isTerminated: { application.isTerminated },
                               yieldActivation: { NSApp.yieldActivation(to: application) },
                               activate: { _ = application.activate(options: []) })
        }
        var visibleFrameAtPointer: @MainActor () -> NSRect? = {
            GlobalHotKeyController.visibleFrame(at: NSEvent.mouseLocation,
                                                in: NSScreen.screens.map { ($0.frame, $0.visibleFrame) })
                ?? NSScreen.main?.visibleFrame
        }
        var show: @MainActor (NSWindow) -> Void = { window in
            if NSApp.isHidden { NSApp.unhideWithoutActivation() }
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
        var activate: @MainActor (NSApplication.ActivationOptions) -> Bool = { options in
            NSRunningApplication.current.activate(options: options)
        }
        var hide: @MainActor () -> Void = { NSApp.hide(nil) }
        var activationTimeout: Duration = .seconds(1)
    }

    private weak var browser: BrowserWindowController?
    private let environment: Environment
    private let register: Register
    private var registered: (binding: GlobalHotKey, unregister: () -> Void)?
    private var previousApplication: Application?
    private var activationWatchdog: Task<Void, Never>?
    private var originalPresentation: (behavior: NSWindow.CollectionBehavior, level: NSWindow.Level)?

    init(browser: BrowserWindowController, configuration: Result<GlobalHotKey?, TsuzuraConfig.LoadError> = .success(nil),
         environment: Environment = Environment(),
         register: @escaping Register = GlobalHotKeyController.registerWithCarbon) {
        self.browser = browser
        self.environment = environment
        self.register = register
        browser.hideApplication = { [weak self] in self?.hide() }
        let error: String? = switch configuration {
        case .success(let binding): configure(binding)
        case .failure(let error): error.localizedDescription
        }
        if let error { browser.activePane.setStatus(error) }
    }

    /// 登録するキーを替える。登録できなければ前のキーに触れず、理由を返す。
    func configure(_ binding: GlobalHotKey?) -> String? {
        guard binding != registered?.binding else { return nil }
        var next: (binding: GlobalHotKey, unregister: () -> Void)?
        if let binding {
            // 新しいキーを確保してから前のキーを外す。先に外すと、登録し直しも失敗して両方を失うことがある。
            guard let unregister = register(binding, { [weak self] in self?.toggle() }) else {
                return "グローバルホットキーを登録できません"
            }
            next = (binding, unregister)
        }
        registered?.unregister()
        registered = next
        return nil
    }

    isolated deinit {
        activationWatchdog?.cancel()
        registered?.unregister()
    }

    func applicationDidBecomeActive() {
        if activationWatchdog == nil {
            previousApplication = nil
            showWindowIfNeeded()
        }
        cancelActivationWatchdog()
    }

    func showWindowIfNeeded() {
        guard let window = browser?.window, !isWindowVisible(window) else { return }
        environment.show(window)
    }

    private func isWindowVisible(_ window: NSWindow) -> Bool {
        !NSApp.isHidden && window.isVisible && !window.isMiniaturized
    }

    func applicationDidResignActive() {
        cancelActivationWatchdog()
        previousApplication = nil
        restorePresentation()
    }

    private func cancelActivationWatchdog() {
        activationWatchdog?.cancel()
        activationWatchdog = nil
    }

    static func visibleFrame(at pointer: NSPoint, in screens: [(frame: NSRect, visibleFrame: NSRect)]) -> NSRect? {
        screens.first { NSMouseInRect(pointer, $0.frame, false) }?.visibleFrame
    }

    private func toggle() {
        guard let window = browser?.window else { return }
        let isOnActiveSpace = window.isOnActiveSpace
        if environment.isActive(), isWindowVisible(window), isOnActiveSpace {
            hide()
            return
        }

        applicationDidResignActive()
        previousApplication = environment.frontmostApplication()
        // アクティブ化の要求が受理されても、アプリが前面に出るとは限らない。
        activationWatchdog = Task { [weak self, timeout = environment.activationTimeout] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled, let self else { return }
            if environment.isActive() { applicationDidBecomeActive() }
            else { applicationDidResignActive() }
        }
        // フルスクリーンのウィンドウは専用のSpaceにあるため、通常の呼び出しの配置を適用しない。
        if !window.styleMask.contains(.fullScreen) { prepareForActiveSpace(window) }
        environment.show(window)
        // 別のSpaceにウィンドウがある場合は、アプリがアクティブでもそのウィンドウの前面化を要求する。
        if !isOnActiveSpace || !environment.isActive() {
            let options: NSApplication.ActivationOptions = isOnActiveSpace ? [] : .activateAllWindows
            if !environment.activate(options) { applicationDidResignActive() }
        }
    }

    private func hide() {
        guard let browser else { return }
        browser.panes.forEach { $0.cancelInput() }
        browser.saveWindowState()
        let returningTo = previousApplication
        previousApplication = nil
        if let returningTo, !returningTo.isTerminated() { returningTo.yieldActivation() }
        environment.hide()
        applicationDidResignActive()
        if let returningTo, !returningTo.isTerminated() { returningTo.activate() }
    }

    private func prepareForActiveSpace(_ window: NSWindow) {
        originalPresentation = (window.collectionBehavior, window.level)
        // 呼び出し中だけ、今のSpaceとほかのアプリのフルスクリーンへ参加する。
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .canJoinAllApplications]
        window.level = .floating
        if let visible = environment.visibleFrameAtPointer() {
            browser?.positionWindow(in: visible)
        }
    }

    private func restorePresentation() {
        if let originalPresentation, let window = browser?.window {
            window.level = originalPresentation.level
            window.collectionBehavior = originalPresentation.behavior
        }
        originalPresentation = nil
    }

    private static func registerWithCarbon(_ binding: GlobalHotKey, action: @escaping @MainActor () -> Void) -> (() -> Void)? {
        guard let code = keyCode(for: binding.key), CarbonHotKeys.installHandler() else { return nil }
        var modifiers: UInt32 = 0
        if binding.modifiers.contains(.command) { modifiers |= UInt32(cmdKey) }
        if binding.modifiers.contains(.control) { modifiers |= UInt32(controlKey) }
        if binding.modifiers.contains(.option) { modifiers |= UInt32(optionKey) }
        if binding.modifiers.contains(.shift) { modifiers |= UInt32(shiftKey) }

        var reference: EventHotKeyRef?
        let id = CarbonHotKeys.add(action)
        let registered = RegisterEventHotKey(code, modifiers, EventHotKeyID(signature: CarbonHotKeys.signature, id: id),
                                             GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &reference)
        guard registered == noErr, let reference else {
            CarbonHotKeys.actions[id] = nil
            return nil
        }
        return {
            UnregisterEventHotKey(reference)
            CarbonHotKeys.actions[id] = nil
        }
    }

    private static func keyCode(for key: GlobalHotKey.Key) -> UInt32? {
        switch key {
        case .character(let character): return ASCIIKeyboardLayout()?.keyCode(for: character).map(UInt32.init)
        case .function(let number):
            let codes = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12]
            return UInt32(codes[number - 1])
        case .escape: return UInt32(kVK_Escape)
        case .tab: return UInt32(kVK_Tab)
        case .returnKey: return UInt32(kVK_Return)
        case .delete: return UInt32(kVK_Delete)
        case .forwardDelete: return UInt32(kVK_ForwardDelete)
        case .left: return UInt32(kVK_LeftArrow)
        case .right: return UInt32(kVK_RightArrow)
        case .up: return UInt32(kVK_UpArrow)
        case .down: return UInt32(kVK_DownArrow)
        case .home: return UInt32(kVK_Home)
        case .end: return UInt32(kVK_End)
        case .pageUp: return UInt32(kVK_PageUp)
        case .pageDown: return UInt32(kVK_PageDown)
        }
    }

    /// 登録したキーと操作の対応。Carbonは同じハンドラーを重ねて置けないので、1つを終了まで使い、番号でキーを見分ける。
    /// 番号が別なら、前のキーを外す前に次のキーを登録できる。
    @MainActor
    private enum CarbonHotKeys {
        nonisolated static let signature: OSType = 0x54535A52
        static var actions: [UInt32: @MainActor () -> Void] = [:]
        private static var lastID: UInt32 = 0
        private static var handler: EventHandlerRef?

        static func add(_ action: @escaping @MainActor () -> Void) -> UInt32 {
            lastID += 1
            actions[lastID] = action
            return lastID
        }

        static func installHandler() -> Bool {
            if handler != nil { return true }
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            return InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                guard let event else { return OSStatus(eventNotHandledErr) }
                var id = EventHotKeyID()
                let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                               nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
                guard status == noErr, id.signature == CarbonHotKeys.signature else { return OSStatus(eventNotHandledErr) }
                let number = id.id
                return MainActor.assumeIsolated {
                    guard let action = CarbonHotKeys.actions[number] else { return OSStatus(eventNotHandledErr) }
                    action()
                    return noErr
                }
            }, 1, &type, nil, &handler) == noErr
        }
    }
}
