import AppKit
import SwiftUI

/// A Control Center–style glass panel that hangs under the status item.
/// From DayNight, by the same author.
final class PanelController {
    var onVisibilityChange: ((Bool) -> Void)?

    private let model: AppModel
    private let panel = FloatingPanel()
    private let viewport = PanelViewport()
    private let content: NSHostingView<MeasuredPanel<PanelView>>
    private var anchor: NSRect = .zero
    private var screen: NSScreen?
    /// Retry the item after a display change, even if setup began in the top corner.
    private weak var button: NSStatusBarButton?
    private var monitors: [Any] = []
    private var observers: [(NotificationCenter, any NSObjectProtocol)] = []
    /// When the panel last closed, in system uptime.
    private var closedAt: TimeInterval = 0

    private static let cornerRadius: CGFloat = 22

    init(model: AppModel) {
        self.model = model
        content = NSHostingView(rootView: MeasuredPanel(content: PanelView(model: model, shortcuts: panel.shortcuts)))
        content.sizingOptions = [.intrinsicContentSize]

        let glass = NSGlassEffectView()
        glass.cornerRadius = Self.cornerRadius
        viewport.documentView = content
        glass.contentView = viewport
        panel.contentView = RoundedClipView(content: glass, cornerRadius: Self.cornerRadius)

        content.rootView.onResize = { [weak self] in self?.fit() }
        panel.onCancel = { [weak self] in self?.close() }
        panel.onNumber = { [weak model] number in model?.chooseShortcut(number) ?? false }
    }

    var isVisible: Bool { panel.isVisible }

    /// A click on the status item while the panel is open closes it. On
    /// macOS 26 and later that click can also reach the outside-click monitor,
    /// which closes the panel a moment before this runs; without the check the
    /// same click would then open it again.
    func toggle(below button: NSStatusBarButton) {
        if isVisible {
            close()
        } else if ProcessInfo.processInfo.systemUptime - closedAt > 0.25 {
            show(below: button)
        }
    }

    /// `takingFocus` is false when nobody clicked to open the panel (at launch): it must
    /// not take the keyboard from whatever the person is typing in. A click inside it does.
    func show(below button: NSStatusBarButton?, takingFocus: Bool = true) {
        if isVisible {
            if takingFocus {
                panel.allowsKeyboardFocus = true
                panel.orderFrontRegardless()
                panel.makeKey()
            }
            return
        }
        guard let position = PanelAnchor.menuBar(button) ?? PanelAnchor.topRight() else { return }
        self.button = button
        anchor = position.rect
        screen = position.screen
        model.isPanelVisible = true
        Task { await model.refresh() }
        fit()
        content.scroll(.zero)

        let fade = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.alphaValue = fade ? 0 : 1
        panel.allowsKeyboardFocus = takingFocus
        panel.orderFrontRegardless()
        if takingFocus {
            panel.makeKey()
            // Nothing starts out focused: otherwise the first row, or the one
            // clicked last time, opens looking hovered. Tab still moves in.
            panel.makeFirstResponder(nil)
        }
        if fade {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                panel.animator().alphaValue = 1
            }
        }
        refreshShadow()
        startMonitoring()
        onVisibilityChange?(true)
    }

    func close() {
        guard panel.isVisible else { return }
        stopMonitoring()
        panel.orderOut(nil)
        panel.shortcuts.reset()
        screen = nil
        button = nil
        closedAt = ProcessInfo.processInfo.systemUptime
        model.isPanelVisible = false
        onVisibilityChange?(false)
    }

    /// A click elsewhere, or another app coming forward, closes the panel. Not while a
    /// permission is missing: allowing one means working in System Settings or answering
    /// a prompt, and the panel is what says what is left. Esc and the status item still close it.
    private func closeForOutsideActivity() {
        guard !model.needsPermission else { return }
        close()
    }

    /// A display change can leave the anchor on a screen that moved or is gone. Outside
    /// setup that closes the panel, as in the sibling apps. During setup it stays open
    /// and moves back under the status item.
    private func screenParametersChanged() {
        guard model.needsPermission else { return close() }
        // The status item's window moves after this notification arrives.
        DispatchQueue.main.async { [weak self] in
            guard let self, panel.isVisible else { return }
            guard let position = PanelAnchor.menuBar(button) ?? PanelAnchor.topRight() else { return close() }
            anchor = position.rect
            screen = position.screen
            fit()
        }
    }

    /// Sizes the panel to its content, centred under the status item and kept
    /// inside the visible frame of that item's screen.
    private func fit() {
        guard let screen else { return }
        let frame = viewport.fit(content.fittingSize, below: anchor, in: screen.visibleFrame)
        guard frame != panel.frame else { return }
        panel.setFrame(frame, display: true)
        refreshShadow()
    }

    /// The window server traces the shadow and edge from what the window has
    /// drawn, so recompute it once the glass has rendered at its new size.
    private func refreshShadow() {
        DispatchQueue.main.async { [panel] in panel.invalidateShadow() }
    }

    private func startMonitoring() {
        // A click anywhere outside this app. A click on our own status item
        // may or may not arrive here; `toggle` handles both.
        if let monitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown],
            handler: { [weak self] _ in MainActor.assumeIsolated { self?.closeForOutsideActivity() } }
        ) {
            monitors.append(monitor)
        }
        observe(NSApplication.didResignActiveNotification, on: .default)
        observe(NSWorkspace.didActivateApplicationNotification, on: NSWorkspace.shared.notificationCenter)
        let center = NotificationCenter.default
        let observer = center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screenParametersChanged() }
        }
        observers.append((center, observer))
    }

    private func stopMonitoring() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        for (center, observer) in observers { center.removeObserver(observer) }
        observers.removeAll()
    }

    private func observe(_ name: Notification.Name, on center: NotificationCenter) {
        let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let isSelf = app?.processIdentifier == ProcessInfo.processInfo.processIdentifier
            MainActor.assumeIsolated {
                if !isSelf { self?.closeForOutsideActivity() }
            }
        }
        observers.append((center, observer))
    }
}

/// A borderless panel that takes key focus (for Esc, ⌘Q and Tab)
/// without activating the app.
final class FloatingPanel: NSPanel {
    let shortcuts = PanelShortcuts()
    var onNumber: ((Int) -> Bool)?
    var onCancel: (() -> Void)?

    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        level = .popUpMenu
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }

    // AppKit can make the first window key during launch, even without a call
    // to makeKey(). Keep automatic setup passive until a deliberate click.
    var allowsKeyboardFocus = false
    override var canBecomeKey: Bool { allowsKeyboardFocus }
    override var canBecomeMain: Bool { false }

    @discardableResult
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let accepted = super.makeFirstResponder(responder)
        if accepted, let view = responder as? NSView {
            (view.enclosingScrollView as? PanelViewport)?.revealFocus(view)
        }
        return accepted
    }

    override func becomeKey() {
        super.becomeKey()
        shortcuts.commandDown = PanelCommand.matches(NSEvent.modifierFlags)
    }

    override func resignKey() {
        super.resignKey()
        shortcuts.commandDown = false
    }

    // A nonactivating panel can receive its own key events while AppKit
    // still reports no key window. Never accept another window’s shortcut.
    private func owns(_ event: NSEvent) -> Bool {
        isVisible && canBecomeKey && (event.window === self || (event.window == nil && isKeyWindow))
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .flagsChanged, owns(event) {
            shortcuts.commandDown = PanelCommand.matches(event.modifierFlags)
        }
        if !allowsKeyboardFocus, Self.requestsFocus(event.type) {
            allowsKeyboardFocus = true
            makeKey()
        }
        super.sendEvent(event)
    }

    static func requestsFocus(_ type: NSEvent.EventType) -> Bool {
        type == .leftMouseDown || type == .rightMouseDown
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, owns(event),
           let command = PanelCommand(characters: event.charactersIgnoringModifiers, flags: event.modifierFlags) {
            // A held number must not act on a newly arrived device or file.
            if event.isARepeat { return true }
            switch command {
            case .choose(let number):
                if onNumber?(number) == true { return true }
            case .close:
                onCancel?()
                return true
            case .quit:
                NSApp.terminate(nil)
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Clips the window to the panel's rounded shape, so its corners are truly
/// transparent and the window's shadow and edge follow the curve.
private final class RoundedClipView: NSView {
    init(content: NSView, cornerRadius: CGFloat) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}
