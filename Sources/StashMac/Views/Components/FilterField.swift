import SwiftUI
import AppKit
import OSLog

private let log = Logger(subsystem: "com.msjurseth.stash", category: "phantom-diagnostics")

/// Keys the suggestion / auto-complete infrastructure cares about.
/// Shared across `FilterField` and `TagAwareSearchField` so every
/// input type maps the same way.
enum SuggestKey {
    case tab, shiftTab, toggleResultsFocus, arrowDown, arrowUp, ctrlJ, ctrlK, enter, escape
}

extension NSTextView {
    /// Disables AppKit's autofill/autocomplete popup and every other
    /// "helpful" automatic text feature. All eight legacy auto-* flags
    /// must be disabled, plus the macOS 14 inline-prediction trait and
    /// the macOS 15 Writing Tools traits.
    func disableAutoFeatures() {
        let className = NSStringFromClass(type(of: self))
        let windowTitle = window?.title ?? "<no-window>"
        log.debug("[PHANTOM] disableAutoFeatures for \(className) in \"\(windowTitle)\"")

        self.isAutomaticTextCompletionEnabled = false
        self.isAutomaticSpellingCorrectionEnabled = false
        self.isAutomaticTextReplacementEnabled = false
        self.isContinuousSpellCheckingEnabled = false
        self.isAutomaticQuoteSubstitutionEnabled = false
        self.isAutomaticDashSubstitutionEnabled = false
        self.isAutomaticDataDetectionEnabled = false
        self.isAutomaticLinkDetectionEnabled = false

        // macOS 14 added an inline-prediction surface that renders as the
        // empty rounded ghost popup beneath the field on focus. None of
        // the legacy auto-* flags affect it.
        if #available(macOS 14.0, *) {
            self.inlinePredictionType = .no
        }
        // macOS 15 routes predictive text through Apple Intelligence
        // Writing Tools — the popup reappears here unless we explicitly
        // opt out at the per-editor level.
        if #available(macOS 15.0, *) {
            self.writingToolsBehavior = .none
            self.allowedWritingToolsResultOptions = []
        }

        self.isHorizontallyResizable = true
        self.isVerticallyResizable = false
        self.textContainer?.widthTracksTextView = false
        self.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    }

    /// Configures a field editor for word-wrapped multiline auto-growing `NoAutoFillTextField` instances.
    func configureWrappingMode(enabled: Bool, fieldWidth: CGFloat) {
        if enabled {
            self.isHorizontallyResizable = false
            self.isVerticallyResizable = true
            self.textContainer?.widthTracksTextView = true
            let w = max(40, fieldWidth)
            self.textContainer?.containerSize = NSSize(width: w, height: CGFloat.greatestFiniteMagnitude)
        } else {
            self.isHorizontallyResizable = true
            self.isVerticallyResizable = false
            self.textContainer?.widthTracksTextView = false
            self.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        }
    }
}

/// Drop-in replacement for SwiftUI's `TextField` on macOS that suppresses
/// AppKit's autofill / autocomplete "phantom box" — the empty rounded
/// rectangle that appears under a focused SwiftUI TextField and can't be
/// hidden by any SwiftUI modifier.
///
/// Use `FilterField` for **every** editable text input in this project.
/// Any plain `TextField` will bring the phantom box back.
struct FilterField: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String
    var font: NSFont = .preferredFont(forTextStyle: .body)
    var isBordered: Bool = false
    var backgroundColor: NSColor = .clear
    var alignment: NSTextAlignment = .left
    /// When `true`, wraps long text onto multiple lines and automatically grows the field's vertical height to fit.
    var wraps: Bool = false
    /// Makes the field the window's first responder after it appears.
    var autoFocus: Bool = false
    /// Bumping this integer requests that the field become first responder.
    var focusTrigger: Int = 0
    /// One-shot caret move request. When non-nil, positions the caret and clears the binding.
    var pendingCursor: Binding<Int?> = .constant(nil)
    var onSelectionChanged: ((Int) -> Void)? = nil
    var onSubmit: (() -> Void)?
    /// Return `true` to consume the key event; `false` to let AppKit
    /// handle it (e.g. default Tab focus navigation).
    var onKey: ((SuggestKey) -> Bool)?
    var onBeginEditing: (() -> Void)?
    var onEndEditing: (() -> Void)?

    func makeNSView(context: Context) -> NoAutoFillTextField {
        let field = NoAutoFillTextField()
        field.placeholderString = placeholder
        field.font = font
        field.isBordered = isBordered
        field.backgroundColor = backgroundColor
        field.drawsBackground = backgroundColor != .clear
        field.alignment = alignment
        field.focusRingType = .none
        field.wrapsText = wraps
        field.usesSingleLineMode = !wraps
        field.lineBreakMode = wraps ? .byWordWrapping : .byTruncatingTail
        field.cell?.lineBreakMode = wraps ? .byWordWrapping : .byTruncatingTail
        field.cell?.wraps = wraps
        field.cell?.isScrollable = !wraps
        if wraps {
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            field.setContentHuggingPriority(.required, for: .vertical)
            field.setContentCompressionResistancePriority(.required, for: .vertical)
        }
        field.delegate = context.coordinator
        field.stringValue = text
        context.coordinator.lastFocusTrigger = focusTrigger
        // Route the field's "I just became first responder" event through
        // the coordinator so callers' `onBeginEditing` fires on click-in
        // (focus arrival) — not just on the first text edit, which is
        // when NSText's `controlTextDidBeginEditing` would fire.
        field.onFocusReceived = { [weak coord = context.coordinator] in
            coord?.handleFocusReceived()
        }
        if autoFocus {
            DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
        }
        context.coordinator.installCtrlJKMonitor(on: field)
        return field
    }

    static func dismantleNSView(_ nsView: NoAutoFillTextField, coordinator: Coordinator) {
        coordinator.removeCtrlJKMonitor()
    }

    func updateNSView(_ nsView: NoAutoFillTextField, context: Context) {
        context.coordinator.parent = self
        let isFocused = nsView.window?.firstResponder == nsView ||
            (nsView.currentEditor() != nil && nsView.window?.firstResponder == nsView.currentEditor())

        if let editor = nsView.currentEditor() as? NSTextView,
           let storage = editor.textStorage,
           !editor.hasMarkedText() {
            if storage.string != text {
                context.coordinator.isProgrammaticEdit = true
                storage.beginEditing()
                storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: text)
                let fullRange = NSRange(location: 0, length: storage.length)
                if let textColor = nsView.textColor {
                    storage.addAttribute(.foregroundColor, value: textColor, range: fullRange)
                }
                if let font = nsView.font {
                    storage.addAttribute(.font, value: font, range: fullRange)
                }
                storage.endEditing()
                nsView.stringValue = text
                context.coordinator.isProgrammaticEdit = false
            }
            if let cursor = pendingCursor.wrappedValue {
                let target = cursor
                let cursorBinding = pendingCursor
                context.coordinator.isProgrammaticEdit = true
                editor.selectedRange = NSRange(location: max(0, min(target, storage.length)), length: 0)
                context.coordinator.isProgrammaticEdit = false
                DispatchQueue.main.async {
                    if let e = nsView.currentEditor() as? NSTextView,
                       let s = e.textStorage {
                        let clamped = max(0, min(target, s.length))
                        context.coordinator.isProgrammaticEdit = true
                        e.selectedRange = NSRange(location: clamped, length: 0)
                        context.coordinator.isProgrammaticEdit = false
                    }
                    cursorBinding.wrappedValue = nil
                }
            }
        } else {
            if nsView.stringValue != text {
                context.coordinator.isProgrammaticEdit = true
                nsView.stringValue = text
                context.coordinator.isProgrammaticEdit = false
            }
            if let cursor = pendingCursor.wrappedValue {
                let target = cursor
                let cursorBinding = pendingCursor
                DispatchQueue.main.async {
                    nsView.window?.makeFirstResponder(nsView)
                    if let e = nsView.currentEditor() as? NSTextView,
                       let s = e.textStorage {
                        let clamped = max(0, min(target, s.length))
                        context.coordinator.isProgrammaticEdit = true
                        e.selectedRange = NSRange(location: clamped, length: 0)
                        context.coordinator.isProgrammaticEdit = false
                    }
                    cursorBinding.wrappedValue = nil
                }
            }
        }

        if focusTrigger != context.coordinator.lastFocusTrigger {
            context.coordinator.lastFocusTrigger = focusTrigger
            let hasPendingCursor = (pendingCursor.wrappedValue != nil)
            DispatchQueue.main.async {
                if nsView.currentEditor() == nil {
                    nsView.window?.makeFirstResponder(nsView)
                }
                if !hasPendingCursor {
                    nsView.currentEditor()?.selectAll(nil)
                }
            }
        } else if autoFocus && !isFocused && nsView.window != nil && !context.coordinator.didInitialAutoFocus {
            context.coordinator.didInitialAutoFocus = true
            DispatchQueue.main.async {
                let nowFocused = nsView.window?.firstResponder == nsView ||
                    (nsView.currentEditor() != nil && nsView.window?.firstResponder == nsView.currentEditor())
                if !nowFocused {
                    nsView.window?.makeFirstResponder(nsView)
                }
            }
        }
        if nsView.placeholderString != placeholder {
            nsView.placeholderString = placeholder
        }
        if nsView.alignment != alignment {
            nsView.alignment = alignment
        }
        if nsView.font != font {
            nsView.font = font
        }
        if nsView.wrapsText != wraps {
            nsView.wrapsText = wraps
            nsView.usesSingleLineMode = !wraps
            nsView.lineBreakMode = wraps ? .byWordWrapping : .byTruncatingTail
            nsView.cell?.lineBreakMode = wraps ? .byWordWrapping : .byTruncatingTail
            nsView.cell?.wraps = wraps
            nsView.cell?.isScrollable = !wraps
        }
        if wraps {
            (nsView.currentEditor() as? NSTextView)?.configureWrappingMode(enabled: true, fieldWidth: nsView.bounds.width)
            nsView.invalidateIntrinsicContentSize()
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NoAutoFillTextField, context: Context) -> CGSize? {
        guard wraps else { return nil }
        guard let proposedWidth = proposal.width, proposedWidth.isFinite, proposedWidth > 20 else {
            return nil
        }
        let currentString = (nsView.currentEditor() as? NSTextView)?.string ?? text
        let displayString = currentString.isEmpty ? (placeholder.isEmpty ? "Ag" : placeholder) : currentString
        let height = nsView.measuredWrappedHeight(for: displayString, width: proposedWidth)
        return CGSize(width: proposedWidth, height: height)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate, NSTextViewDelegate {
        var parent: FilterField
        var lastFocusTrigger: Int = 0
        var isProgrammaticEdit = false
        var didInitialAutoFocus = false
        private var eventMonitor: Any?
        private weak var field: NSTextField?

        init(_ parent: FilterField) {
            self.parent = parent
        }

        func installCtrlJKMonitor(on field: NSTextField) {
            self.field = field
            guard eventMonitor == nil else { return }
            eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                guard let field = self.field,
                      let editor = field.currentEditor(),
                      field.window?.firstResponder === editor else { return event }
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if event.keyCode == 48 && (flags.contains(.control) || flags.contains(.option)) && !flags.contains(.command) {
                    let consumed = MainActor.assumeIsolated { self.parent.onKey?(.toggleResultsFocus) ?? false }
                    return consumed ? nil : event
                }
                guard flags.contains(.control) else { return event }
                let char = event.charactersIgnoringModifiers
                let key: SuggestKey?
                switch char {
                case "j": key = .ctrlJ
                case "k": key = .ctrlK
                default: key = nil
                }
                guard let key else { return event }
                let consumed = MainActor.assumeIsolated { self.parent.onKey?(key) ?? false }
                return consumed ? nil : event
            }
        }

        func removeCtrlJKMonitor() {
            if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
            eventMonitor = nil
        }

        func controlTextDidChange(_ obj: Notification) {
            guard !isProgrammaticEdit else { return }
            guard let field = obj.object as? NSTextField else { return }
            let newValue = (field.currentEditor() as? NSTextView)?.string ?? field.stringValue
            parent.text = newValue
            if parent.wraps {
                field.invalidateIntrinsicContentSize()
            }
            if let editor = field.currentEditor() as? NSTextView {
                parent.onSelectionChanged?(editor.selectedRange().location)
            }
            reapPredictivePanels()
            for delay in [0.05, 0.15, 0.35, 0.7] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    reapPredictivePanels()
                }
            }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isProgrammaticEdit else { return }
            if let textView = notification.object as? NSTextView {
                parent.onSelectionChanged?(textView.selectedRange().location)
            }
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            // Fires on the first edit (typing), not on click-in. The
            // focus-on-arrival path (`handleFocusReceived`) is what most
            // callers want. Keep this notification too for compatibility
            // with any caller that genuinely wants "started editing".
            parent.onBeginEditing?()
        }

        /// Called by `NoAutoFillTextField.becomeFirstResponder` so that
        /// `onBeginEditing` fires on focus arrival (click-in / programmatic
        /// focus), not just on the first edit. SwiftUI popover-on-focus
        /// patterns depend on this — `controlTextDidBeginEditing` is too
        /// late.
        func handleFocusReceived() {
            parent.onBeginEditing?()
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            parent.onEndEditing?()
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            let flags = (NSApp.currentEvent?.modifierFlags ?? []).intersection(.deviceIndependentFlagsMask)
            let isModifiedTab = (flags.contains(.control) || flags.contains(.option)) && !flags.contains(.command)
            let key: SuggestKey?
            switch commandSelector {
            case #selector(NSResponder.insertNewline(_:)):     key = .enter
            case #selector(NSResponder.insertTab(_:)):         key = isModifiedTab ? .toggleResultsFocus : .tab
            case #selector(NSResponder.insertTabIgnoringFieldEditor(_:)): key = .toggleResultsFocus
            case #selector(NSResponder.insertBacktab(_:)):     key = isModifiedTab ? .toggleResultsFocus : .shiftTab
            case #selector(NSResponder.moveDown(_:)):          key = .arrowDown
            case #selector(NSResponder.moveUp(_:)):            key = .arrowUp
            case #selector(NSResponder.cancelOperation(_:)):   key = .escape
            default: key = nil
            }
            // onKey gets first shot on every mapped key, including Enter.
            if let key, let onKey = parent.onKey, onKey(key) { return true }
            // Fall through: Enter fires onSubmit (if set) after onKey declines it.
            if key == .enter, let onSubmit = parent.onSubmit {
                onSubmit()
                return true
            }
            return false
        }
    }
}

/// `NSTextField` subclass that suppresses AppKit's autofill/autocomplete
/// popup and every other "helpful" automatic text feature on its field
/// editor. All eight legacy auto-* flags must be disabled, plus the macOS
/// 14 inline-prediction trait and the macOS 15 Writing Tools traits, and
/// they have to be re-disabled in *four* lifecycle points — the field
/// editor is re-initialized across responder transitions and restores
/// defaults each time. The cell-level hook (layer 4) is the only place
/// early enough to suppress the popup on first focus per session.
final class NoAutoFillTextField: NSTextField {
    /// Fires when the field actually becomes first responder (i.e. on
    /// click into / programmatic focus), as opposed to NSText's
    /// `controlTextDidBeginEditing` which only fires on the first edit
    /// operation. Used by the popover-on-focus pattern in InlineEditField
    /// and the regex-guide trigger.
    var onFocusReceived: (() -> Void)?

    /// When `true`, the field wraps text across multiple lines and auto-grows vertically.
    var wrapsText: Bool = false

    /// Force the cell to be our subclass so the cell-level
    /// `setUpFieldEditorAttributes` override gets installed. Without this
    /// override AppKit hands the field its default `NSTextFieldCell` and
    /// the popup appears on the first focus per session before any of the
    /// instance-level lifecycle hooks fire.
    override class var cellClass: AnyClass? {
        get { NoAutoFillTextFieldCell.self }
        set {}
    }

    override var intrinsicContentSize: NSSize {
        guard wrapsText else { return super.intrinsicContentSize }
        let width = bounds.width > 20 ? bounds.width : 320
        let currentString = (currentEditor() as? NSTextView)?.string ?? stringValue
        let displayString = currentString.isEmpty ? (placeholderString ?? "Ag") : currentString
        let height = measuredWrappedHeight(for: displayString, width: width)
        return NSSize(width: NSView.noIntrinsicMetric, height: height)
    }

    override func layout() {
        super.layout()
        if wrapsText {
            (currentEditor() as? NSTextView)?.configureWrappingMode(enabled: true, fieldWidth: bounds.width)
            invalidateIntrinsicContentSize()
        }
    }

    func measuredWrappedHeight(for content: String, width: CGFloat) -> CGFloat {
        let effectiveFont = self.font ?? NSFont.preferredFont(forTextStyle: .body)
        let singleLineHeight = ceil(effectiveFont.ascender - effectiveFont.descender + effectiveFont.leading) + 4
        let usableWidth = max(30, width - 6)
        let sample = content.hasSuffix("\n") ? content + "Ag" : (content.isEmpty ? "Ag" : content)
        let rect = (sample as NSString).boundingRect(
            with: NSSize(width: usableWidth, height: CGFloat.greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: effectiveFont]
        )
        return max(singleLineHeight, ceil(rect.height) + 4)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Layer-5 install at the earliest moment a field's window
        // is known. AppKit calls this synchronously the instant the
        // view is added to a window — before any focus event is
        // possible — so our shared field-editor singleton is in
        // place by the time becomeFirstResponder fires. This makes
        // the per-call-site `DispatchQueue.main.async {
        // installFieldEditorInterceptor(...) }` race patches
        // unnecessary. Sheets / popovers / new windows are all
        // covered automatically.
        if let window {
            installFieldEditorInterceptor(on: window)
        }
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            if let editor = currentEditor() as? NSTextView {
                editor.disableAutoFeatures()
                editor.configureWrappingMode(enabled: wrapsText, fieldWidth: bounds.width)
            }
            onFocusReceived?()
            reapPredictivePanels()
            for delay in [0.05, 0.15, 0.35, 0.7] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    reapPredictivePanels()
                }
            }
        }
        return ok
    }

    override func textDidBeginEditing(_ notification: Notification) {
        super.textDidBeginEditing(notification)
        if let editor = notification.object as? NSTextView {
            editor.disableAutoFeatures()
            editor.configureWrappingMode(enabled: wrapsText, fieldWidth: bounds.width)
        }
        reapPredictivePanels()
        for delay in [0.05, 0.15, 0.35, 0.7] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                reapPredictivePanels()
            }
        }
    }

    override func textShouldBeginEditing(_ textObject: NSText) -> Bool {
        let ok = super.textShouldBeginEditing(textObject)
        if let editor = textObject as? NSTextView {
            editor.disableAutoFeatures()
            editor.configureWrappingMode(enabled: wrapsText, fieldWidth: bounds.width)
        }
        reapPredictivePanels()
        for delay in [0.05, 0.15, 0.35, 0.7] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                reapPredictivePanels()
            }
        }
        return ok
    }
}

/// Cell that disables predictions on the field editor *before* it begins
/// taking input. The instance-level lifecycle hooks (`becomeFirstResponder`,
/// `textDidBeginEditing`, etc.) fire AFTER `super.becomeFirstResponder()`,
/// but on Sequoia the inline-prediction popup is scheduled inside that
/// super call — by the time the hooks run, the popup has already been laid
/// out once. `setUpFieldEditorAttributes` runs earlier, before AppKit
/// attaches the editor for input, which is the only point that suppresses
/// the popup on first focus per session.
final class NoAutoFillTextFieldCell: NSTextFieldCell {
    override func setUpFieldEditorAttributes(_ textObj: NSText) -> NSText {
        let windowTitle = textObj.window?.title ?? "<no-window>"
        log.debug("[PHANTOM] NoAutoFillTextFieldCell.setUpFieldEditorAttributes for window: \"\(windowTitle)\"")
        
        let configured = super.setUpFieldEditorAttributes(textObj)
        if let editor = configured as? NSTextView {
            editor.disableAutoFeatures()
            editor.configureWrappingMode(enabled: self.wraps, fieldWidth: editor.bounds.width)
        }
        return configured
    }
}
