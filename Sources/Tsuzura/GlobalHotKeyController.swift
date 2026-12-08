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
        var activate: @MainActor () -> Bool = {
            if NSApp.isHidden { NSApp.unhideWithoutActivation() }
            return NSApp.isActive || NSRunningApplication.current.activate(options: [])
        }
        var hide: @MainActor () -> Void = { NSApp.hide(nil) }
        var activationTimeout: Duration = .seconds(1)
    }

    private weak var browser: BrowserWindowController?
    private let environment: Environment
    private var unregister: (() -> Void)?
    private var previousApplication: Application?
    private var activationWatchdog: Task<Void, Never>?
    private var originalPresentation: (behavior: NSWindow.CollectionBehavior, level: NSWindow.Level)?

    init(browser: BrowserWindowController, configuration: Result<GlobalHotKey?, TsuzuraConfig.LoadError>,
         environment: Environment = Environment(),
         register: Register = GlobalHotKeyController.registerWithCarbon) {
        self.browser = browser
        self.environment = environment
        let binding: GlobalHotKey?
        switch configuration {
        case .success(let value):
            binding = value
        case .failure(let error):
            browser.activePane.setStatus(error.localizedDescription)
            return
        }
        guard let binding else { return }
        unregister = register(binding) { [weak self] in self?.toggle() }
        if unregister == nil { browser.activePane.setStatus("グローバルホットキーを登録できません") }
    }

    isolated deinit {
        activationWatchdog?.cancel()
        unregister?()
    }

    func applicationDidBecomeActive() {
        if activationWatchdog == nil { previousApplication = nil }
        cancelActivationWatchdog()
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
        guard let browser, let window = browser.window else { return }
        if environment.isActive() {
            browser.panes.forEach { $0.cancelInput() }
            let returningTo = previousApplication
            previousApplication = nil
            if let returningTo, !returningTo.isTerminated() { returningTo.yieldActivation() }
            environment.hide()
            applicationDidResignActive()
            if let returningTo, !returningTo.isTerminated() { returningTo.activate() }
        } else {
            applicationDidResignActive()
            previousApplication = environment.frontmostApplication()
            // アクティブ化の要求が受理されても、アプリが前面に出るとは限らない。
            activationWatchdog = Task { [weak self, timeout = environment.activationTimeout] in
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled, let self else { return }
                if environment.isActive() { applicationDidBecomeActive() }
                else { applicationDidResignActive() }
            }
            if !window.styleMask.contains(.fullScreen) {
                showInActiveSpace(window)
            }
            if !environment.activate() { applicationDidResignActive() }
        }
    }

    private func showInActiveSpace(_ window: NSWindow) {
        originalPresentation = (window.collectionBehavior, window.level)
        // 呼び出し中だけ、今のSpaceとほかのアプリのフルスクリーンへ参加する。
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .canJoinAllApplications]
        window.level = .floating
        if let visible = environment.visibleFrameAtPointer() {
            let width = min(window.frame.width, visible.width)
            let height = min(window.frame.height, visible.height)
            window.setFrame(NSRect(x: visible.midX - width / 2, y: visible.midY - height / 2,
                                   width: width, height: height), display: false)
        }
        environment.show(window)
    }

    private func restorePresentation() {
        if let originalPresentation, let window = browser?.window {
            window.level = originalPresentation.level
            window.collectionBehavior = originalPresentation.behavior
        }
        originalPresentation = nil
    }

    private static func registerWithCarbon(_ binding: GlobalHotKey, action: @escaping @MainActor () -> Void) -> (() -> Void)? {
        guard let code = keyCode(for: binding.key) else { return nil }
        let target = GetApplicationEventTarget()
        let context = EventContext(action: action)
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        var handler: EventHandlerRef?
        let installed = InstallEventHandler(target, { _, event, data in
            guard let event, let data else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr, id.signature == EventContext.signature, id.id == EventContext.id else {
                return OSStatus(eventNotHandledErr)
            }
            let context = Unmanaged<EventContext>.fromOpaque(data).takeUnretainedValue()
            MainActor.assumeIsolated { context.action() }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(context).toOpaque(), &handler)
        guard installed == noErr, let handler else { return nil }

        var modifiers: UInt32 = 0
        if binding.modifiers.contains(.command) { modifiers |= UInt32(cmdKey) }
        if binding.modifiers.contains(.control) { modifiers |= UInt32(controlKey) }
        if binding.modifiers.contains(.option) { modifiers |= UInt32(optionKey) }
        if binding.modifiers.contains(.shift) { modifiers |= UInt32(shiftKey) }

        var reference: EventHotKeyRef?
        let id = EventHotKeyID(signature: EventContext.signature, id: EventContext.id)
        let registered = RegisterEventHotKey(code, modifiers, id, target, OptionBits(kEventHotKeyExclusive), &reference)
        guard registered == noErr, let reference else {
            RemoveEventHandler(handler)
            return nil
        }
        return {
            withExtendedLifetime(context) {
                UnregisterEventHotKey(reference)
                RemoveEventHandler(handler)
            }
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

    @MainActor
    private final class EventContext {
        nonisolated static let signature: OSType = 0x54535A52
        nonisolated static let id: UInt32 = 1
        let action: @MainActor () -> Void

        init(action: @escaping @MainActor () -> Void) { self.action = action }
    }
}
