import AppKit
import Quartz
import SwiftUI

/// Once-and-for-all suppression of the empty rounded-rectangle popup
/// that appears the first time any field-editor or menu surface
/// initializes in a window on macOS 15. The popup is whatever
/// predictive-text / Apple Intelligence subsystem AppKit warms up when
/// it first creates the window's shared field editor — by providing
/// our own pre-configured editor *before* AppKit gets a chance to
/// instantiate the default one, the warm-up has nothing to render.
///
/// The interception happens via NSWindowDelegate's
/// `windowWillReturnFieldEditor(_:to:)` — when that returns non-nil,
/// AppKit uses it in place of its own default editor. SwiftUI assigns
/// its own internal delegate to the windows it creates, so we wrap
/// that delegate via a forwarding NSObject (`responds(to:)` +
/// `forwardingTarget(for:)`) and only add this single method on top.
/// Everything SwiftUI's delegate did before still happens; we just
/// inject one extra hook.

/// The pre-configured field editor returned by every wrapped window.
/// One per app — NSText/NSTextView field editors are designed to be
/// shared; AppKit checks that the returned editor isn't already in
/// use elsewhere and falls back to its own pool when it is, so a
/// shared instance plus the same disabled flags is the canonical
/// shape.
@MainActor
private let sharedNoAutoFillFieldEditor: NSTextView = {
    let editor = NSTextView()
    editor.isFieldEditor = true
    configureNoAutoFill(editor)
    return editor
}()

@MainActor
private func configureNoAutoFill(_ editor: NSTextView) {
    editor.isAutomaticTextCompletionEnabled = false
    editor.isAutomaticSpellingCorrectionEnabled = false
    editor.isAutomaticTextReplacementEnabled = false
    editor.isContinuousSpellCheckingEnabled = false
    editor.isAutomaticQuoteSubstitutionEnabled = false
    editor.isAutomaticDashSubstitutionEnabled = false
    editor.isAutomaticDataDetectionEnabled = false
    editor.isAutomaticLinkDetectionEnabled = false
    if #available(macOS 14.0, *) {
        editor.inlinePredictionType = .no
    }
    if #available(macOS 15.0, *) {
        editor.writingToolsBehavior = .none
        editor.allowedWritingToolsResultOptions = []
    }
}

/// Returns the shared pre-configured field editor for custom `NSWindow`/`NSPanel`
/// subclasses that override `fieldEditor(_:for:)` directly.
@MainActor
func sharedFieldEditor(for object: Any?) -> NSText? {
    configureNoAutoFill(sharedNoAutoFillFieldEditor)
    return sharedNoAutoFillFieldEditor
}

/// Forwarding NSObject that wraps an existing NSWindowDelegate and
/// adds `windowWillReturnFieldEditor`. All other delegate calls are
/// forwarded transparently so SwiftUI's window machinery (drag, key
/// equivalents, restoration, etc.) keeps working.
final class FieldEditorInterceptor: NSObject, NSWindowDelegate {
    weak var wrapped: NSObject?

    init(wrapping wrapped: NSObject?) {
        self.wrapped = wrapped
        super.init()
    }

    /// Tell AppKit we respond to a selector if EITHER we implement it
    /// directly, or the wrapped delegate does. Without this AppKit
    /// won't even attempt forwarding for selectors we don't define.
    override func responds(to aSelector: Selector!) -> Bool {
        if super.responds(to: aSelector) { return true }
        return wrapped?.responds(to: aSelector) ?? false
    }

    /// Route any selector this interceptor doesn't define to the
    /// wrapped delegate. Selectors we DO define (notably
    /// windowWillReturnFieldEditor) get handled here.
    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        guard let wrapped, wrapped.responds(to: aSelector) else { return nil }
        return wrapped
    }

    @MainActor
    func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? {
        // Re-apply flags every time AppKit asks for the editor — some
        // of these are reset between editor uses, and Sequoia in
        // particular re-enables `inlinePredictionType` on reuse.
        configureNoAutoFill(sharedNoAutoFillFieldEditor)
        return sharedNoAutoFillFieldEditor
    }
}

/// Strong references to installed interceptors, keyed by window
/// identity. Without this the wrapped objects would dealloc as soon
/// as `installFieldEditorInterceptor` returns since NSWindow.delegate
/// is a weak reference.
@MainActor
private var installedInterceptors: [ObjectIdentifier: FieldEditorInterceptor] = [:]

/// Heuristic class-name fragments that identify AppKit predictive /
/// Writing-Tools / inline-suggestion panels. Match is substring
/// `contains`-based since Apple namespaces these with private
/// underscore-prefixed classes and the exact names vary by macOS
/// version. False positives would orderOut some other AppKit panel
/// but the fragments are specific enough — "InlinePrediction",
/// "WritingTools", "InlineSuggestion", "PredictionPanel" — that no
/// legitimate panel in our app would match.
@MainActor
private let predictivePanelFragments: [String] = [
    "InlinePrediction",
    "InlineSuggestion",
    "PredictionPanel",
    "WritingTools",
    "TextCompletion",
    // macOS 26's empty-rounded autofill popup — confirmed via
    // reaper diagnostics (~/.recruit/reaper.log). Animates from
    // ~312×237 to ~332×265 right after a layout change (cold
    // launch or console expand). The "SP" prefix isn't Sparkle —
    // Sparkle uses SU/SPU. This is the system predictive surface
    // that none of the documented per-editor flags suppress.
    "SPRoundedWindow",
]

/// Order-out any visible panel whose class name matches a known
/// predictive-text fragment. Cheap to call (NSApp.windows is small)
/// and idempotent so multiple triggers per second are fine.
///
/// Diagnostic mode: when `verbose` is true, also logs the class
/// name of every visible window — used to identify new predictive
/// panel variants on macOS upgrades. Tap into this by setting the
/// flag below; output goes to stderr so it shows up under
/// `make deploy` console / Console.app.
@MainActor
private let reaperLogPath: String = {
    // Always-on diagnostic file at a known path so the user
    // doesn't need to mess with stderr redirection. Truncated on
    // app launch via O_TRUNC equivalent so the log reflects only
    // the current session.
    let path = NSHomeDirectory() + "/.stash/reaper.log"
    try? "".write(toFile: path, atomically: true, encoding: .utf8)
    return path
}()

@MainActor
private func reapLog(_ s: String) {
    let line = s + "\n"
    if let h = try? FileHandle(forWritingTo: URL(fileURLWithPath: reaperLogPath)) {
        h.seekToEndOfFile()
        h.write(Data(line.utf8))
        try? h.close()
    } else {
        // First call: file may have been deleted; recreate.
        try? line.write(toFile: reaperLogPath, atomically: true, encoding: .utf8)
    }
}

@MainActor
func reapPredictivePanels() {
    for window in NSApp.windows where window.isVisible {
        let name = NSStringFromClass(type(of: window))
        if predictivePanelFragments.contains(where: { name.contains($0) }) {
            reapLog("[reaper] KILLED \(name) frame=\(window.frame)")
            window.orderOut(nil)
        }
    }
}

/// Window / delegate class-name fragments belonging to AppKit/ViewBridge remote
/// view services (e.g. NSOpenPanel, NSSavePanel, Share sheets, Quick Look
/// rendezvous windows). Replacing `window.delegate` on these breaks ViewBridge's
/// `-[NSRendezvousWindowRemoteViewDelegate disengageFromWindow]` assertion on
/// dealloc and crashes the process via `_HIE_Crash`.
private let excludedInterceptorClassFragments: [String] = [
    "Rendezvous",
    "RemoteView",
    "ViewBridge",
    "NSVB",
    "ServiceView",
]

/// Install (or replace) the interceptor on a window. Idempotent —
/// safe to call repeatedly when SwiftUI re-assigns the delegate.
@MainActor
func installFieldEditorInterceptor(on window: NSWindow) {
    if window is NSOpenPanel || window is NSSavePanel {
        return
    }
    let windowClassName = NSStringFromClass(type(of: window))
    if excludedInterceptorClassFragments.contains(where: { windowClassName.contains($0) }) {
        return
    }
    let currentDelegate = window.delegate as? NSObject
    if let currentDelegate {
        let delegateClassName = NSStringFromClass(type(of: currentDelegate))
        if excludedInterceptorClassFragments.contains(where: { delegateClassName.contains($0) }) {
            return
        }
    }
    let key = ObjectIdentifier(window)
    // If we've already wrapped this window's current delegate, leave it
    // alone. Detect by checking whether the current delegate IS our
    // interceptor for this window.
    if let existing = installedInterceptors[key],
       window.delegate === existing {
        return
    }
    suppressToolbarFocusRings(in: window)
    let interceptor = FieldEditorInterceptor(wrapping: currentDelegate)
    installedInterceptors[key] = interceptor
    window.delegate = interceptor
}

// MARK: - Global Focus Ring Suppression

private func isAllowedTextInputView(_ view: AnyObject?) -> Bool {
    guard let v = view as? NSView else { return false }
    if v is NSTextField || v is NSTextView { return true }
    let c = v.className
    return c.contains("FieldEditor") || c.contains("TextView") || c.contains("TextField")
}

private func swizzleMethod(cls: AnyClass, orig: Selector, swiz: Selector) {
    guard let origMethod = class_getInstanceMethod(cls, orig),
          let swizMethod = class_getInstanceMethod(cls, swiz) else {
        return
    }
    method_exchangeImplementations(origMethod, swizMethod)
}

@MainActor
private var swizzledFocusRingClassNames = Set<String>()

@MainActor
func swizzleDynamicFocusRingClasses() {
    var count: UInt32 = 0
    if let list = objc_copyClassList(&count) {
        let classes = UnsafeBufferPointer(start: list, count: Int(count))
        for cls in classes {
            let name = NSStringFromClass(cls)
            if name.contains("FocusRingView") && !swizzledFocusRingClassNames.contains(name) {
                swizzledFocusRingClassNames.insert(name)
                if let m = class_getInstanceMethod(cls, #selector(getter: NSView.focusRingMaskBounds)) {
                    let blk: @convention(block) (AnyObject) -> NSRect = { _ in .zero }
                    method_setImplementation(m, imp_implementationWithBlock(blk))
                }
                if let m = class_getInstanceMethod(cls, #selector(NSView.drawFocusRingMask)) {
                    let blk: @convention(block) (AnyObject) -> Void = { _ in }
                    method_setImplementation(m, imp_implementationWithBlock(blk))
                }
            }
        }
        free(UnsafeMutableRawPointer(mutating: list))
    }
}

/// Suppresses focus rings and first-responder capture on toolbar controls,
/// including AppKit-managed items like NavigationSplitView's toggleSidebar
/// button whose `NSToolbarItem.view` is nil and lives inside `NSToolbarView`.
@MainActor
func suppressToolbarFocusRings(in window: NSWindow) {
    if let toolbar = window.toolbar {
        for item in toolbar.items {
            if let view = item.view {
                suppressFocusRingsInHierarchy(view)
            }
        }
    }
    if let themeFrame = window.contentView?.superview {
        suppressToolbarContainers(in: themeFrame)
    }
}

@MainActor
private func suppressToolbarContainers(in view: NSView) {
    let name = view.className
    if name.contains("Toolbar") {
        suppressFocusRingsInHierarchy(view)
        return
    }
    // Avoid descending into the window's main contentView; only inspect
    // titlebar/chrome subviews on NSThemeFrame.
    if view === view.window?.contentView {
        return
    }
    for subview in view.subviews {
        suppressToolbarContainers(in: subview)
    }
}

@MainActor
private func suppressFocusRingsInHierarchy(_ view: NSView) {
    let name = view.className
    if name.contains("FocusRingView") {
        view.isHidden = true
    }
    if !isAllowedTextInputView(view) {
        view.focusRingType = .none
        if let control = view as? NSControl {
            control.refusesFirstResponder = true
        }
    }
    for subview in view.subviews {
        suppressFocusRingsInHierarchy(subview)
    }
}

@MainActor
private var hasSwizzledFocusRing = false

extension NSView {
    @MainActor
    static func swizzleFocusRingTypeOnce() {
        guard !hasSwizzledFocusRing else { return }
        hasSwizzledFocusRing = true

        // 1. Swizzle NSView
        swizzleMethod(
            cls: NSView.self,
            orig: #selector(getter: NSView.focusRingType),
            swiz: #selector(getter: NSView.swizzled_focusRingType)
        )
        swizzleMethod(
            cls: NSView.self,
            orig: #selector(getter: NSView.focusRingMaskBounds),
            swiz: #selector(getter: NSView.swizzled_focusRingMaskBounds)
        )
        swizzleMethod(
            cls: NSView.self,
            orig: #selector(NSView.drawFocusRingMask),
            swiz: #selector(NSView.swizzled_drawFocusRingMask)
        )

        // 2. Swizzle NSControl
        swizzleMethod(
            cls: NSControl.self,
            orig: #selector(getter: NSControl.focusRingType),
            swiz: #selector(getter: NSControl.swizzled_control_focusRingType)
        )
        swizzleMethod(
            cls: NSControl.self,
            orig: #selector(getter: NSControl.focusRingMaskBounds),
            swiz: #selector(getter: NSControl.swizzled_control_focusRingMaskBounds)
        )
        swizzleMethod(
            cls: NSControl.self,
            orig: #selector(NSControl.drawFocusRingMask),
            swiz: #selector(NSControl.swizzled_control_drawFocusRingMask)
        )

        // 3. Swizzle NSCell
        swizzleMethod(
            cls: NSCell.self,
            orig: #selector(getter: NSCell.focusRingType),
            swiz: #selector(getter: NSCell.swizzled_cell_focusRingType)
        )

        // 4. Swizzle SwiftUI.KeyViewProxy designatedFocusRingView
        if let keyProxyCls = NSClassFromString("SwiftUI.KeyViewProxy") {
            let desSel = Selector(("designatedFocusRingView"))
            if let method = class_getInstanceMethod(keyProxyCls, desSel) {
                let blk: @convention(block) (AnyObject) -> AnyObject? = { _ in nil }
                method_setImplementation(method, imp_implementationWithBlock(blk))
            }
        }

        // 5. Swizzle all FocusRingView classes currently loaded
        swizzleDynamicFocusRingClasses()

        // 6. Swizzle _NSAutomaticFocusRing showForView: and showForView:forceRect:isAccessibilityRequest:
        if let afClass = NSClassFromString("_NSAutomaticFocusRing") {
            typealias Show1Fn = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
            typealias Show2Fn = @convention(c) (AnyObject, Selector, AnyObject?, NSRect, Bool) -> Void
            var origShow1Imp: IMP?
            var origShow2Imp: IMP?

            let b1: @convention(block) (AnyObject, AnyObject?) -> Void = { meta, view in
                if isAllowedTextInputView(view) {
                    if let imp = origShow1Imp {
                        let fn = unsafeBitCast(imp, to: Show1Fn.self)
                        fn(meta, Selector(("showForView:")), view)
                    }
                } else {
                    _ = (meta as AnyObject).perform(Selector(("_clearOldFocusRing")))
                    if let v = view {
                        _ = (meta as AnyObject).perform(Selector(("hideForView:")), with: v)
                    }
                }
            }

            let b2: @convention(block) (AnyObject, AnyObject?, NSRect, Bool) -> Void = { meta, view, rect, a11y in
                if isAllowedTextInputView(view) {
                    if let imp = origShow2Imp {
                        let fn = unsafeBitCast(imp, to: Show2Fn.self)
                        fn(meta, Selector(("showForView:forceRect:isAccessibilityRequest:")), view, rect, a11y)
                    }
                } else {
                    _ = (meta as AnyObject).perform(Selector(("_clearOldFocusRing")))
                    if let v = view {
                        _ = (meta as AnyObject).perform(Selector(("hideForView:")), with: v)
                    }
                }
            }

            if let m1 = class_getClassMethod(afClass, Selector(("showForView:"))) {
                origShow1Imp = method_setImplementation(m1, imp_implementationWithBlock(b1))
            }
            if let m2 = class_getClassMethod(afClass, Selector(("showForView:forceRect:isAccessibilityRequest:"))) {
                origShow2Imp = method_setImplementation(m2, imp_implementationWithBlock(b2))
            }
        }
    }

    @objc var swizzled_focusRingType: NSFocusRingType {
        if isAllowedTextInputView(self) {
            return self.swizzled_focusRingType
        }
        return .none
    }

    @objc var swizzled_focusRingMaskBounds: NSRect {
        if isAllowedTextInputView(self) {
            return self.swizzled_focusRingMaskBounds
        }
        return .zero
    }

    @objc func swizzled_drawFocusRingMask() {
        if isAllowedTextInputView(self) {
            self.swizzled_drawFocusRingMask()
        }
    }
}

extension NSControl {
    @objc var swizzled_control_focusRingType: NSFocusRingType {
        if isAllowedTextInputView(self) {
            return self.swizzled_control_focusRingType
        }
        return .none
    }

    @objc var swizzled_control_focusRingMaskBounds: NSRect {
        if isAllowedTextInputView(self) {
            return self.swizzled_control_focusRingMaskBounds
        }
        return .zero
    }

    @objc func swizzled_control_drawFocusRingMask() {
        if isAllowedTextInputView(self) {
            self.swizzled_control_drawFocusRingMask()
        }
    }
}

extension NSCell {
    @objc var swizzled_cell_focusRingType: NSFocusRingType {
        if self is NSTextFieldCell || self.className.contains("TextField") {
            return self.swizzled_cell_focusRingType
        }
        return .none
    }
}


