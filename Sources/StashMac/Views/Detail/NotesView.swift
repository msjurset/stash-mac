import SwiftUI
import AppKit

struct NotesView: View {
    @Environment(StashStore.self) private var store
    @Environment(AIPrefsStore.self) private var aiPrefs
    let text: String
    let itemID: String

    @State private var isExpanded = false
    @State private var showEditor = false
    @State private var editedText = ""
    @State private var originalText = ""
    @State private var editingItemID: String? = nil
    @State private var isFocused = false
    @State private var focusCursor: Int? = nil
    @State private var isShowingAIChat = false
    @State private var aiQuestion = ""
    @State private var aiInputHeight: CGFloat = 22
    @State private var mediaDuration: Double? = nil

    private var isTruncated: Bool { text.count > 500 }

    private var displayText: String {
        let baseText = (isTruncated && !isExpanded) ? String(text.prefix(500)) + "..." : text
        
        // Dynamic speaker name replacement
        guard let item = store.items.first(where: { $0.id == itemID })
                ?? store.fetchedItem.flatMap({ $0.id == itemID ? $0 : nil }),
              let map = item.speakerMap, !map.isEmpty else {
            return baseText
        }
        
        var processed = baseText
        // Support #### SPEAKER X and Speaker X: (anywhere in text to catch timeline lists)
        let replacements = [
            (pattern: "#### SPEAKER (\\d+)", template: "#### %@"),
            (pattern: "Speaker\\s+(\\d+):", template: "%@:"),
            (pattern: "\\bSpeaker\\s+(\\d+)\\b", template: "%@")
        ]
        
        for rep in replacements {
            if let regex = try? NSRegularExpression(pattern: rep.pattern, options: [.caseInsensitive]) {
                var offset = 0
                let nsRange = NSRange(processed.startIndex..<processed.endIndex, in: processed)
                let matches = regex.matches(in: processed, options: [], range: nsRange)
                
                for match in matches {
                    if match.numberOfRanges > 1,
                       let idRange = Range(match.range(at: 1), in: processed) {
                        let id = String(processed[idRange])
                        if let name = map[id] {
                            let replacement = String(format: rep.template, name.uppercased())
                            let fullNSRange = NSRange(location: match.range.location + offset, length: match.range.length)
                            if let fullRange = Range(fullNSRange, in: processed) {
                                processed.replaceSubrange(fullRange, with: replacement)
                                offset += replacement.count - match.range.length
                            }
                        }
                    }
                }
            }
        }
        
        return processed
    }

    var body: some View {
        DetailSection(title: "Notes", showIndicator: store.hasUpdate(itemID)) {
            VStack(alignment: .leading, spacing: 8) {
                if !isFocused {
                    if text.isEmpty {
                        Color.clear
                            .frame(height: 44)
                            .contentShape(Rectangle())
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(Color.primary.opacity(0.04))
                            )
                            .overlay(
                                Text("Click to add notes...")
                                    .font(.system(size: 13))
                                    .foregroundStyle(.tertiary)
                                    .padding(.leading, 10)
                                    .allowsHitTesting(false),
                                alignment: .leading
                            )
                            .onTapGesture(count: 2) {
                                store.markSeen(itemID)
                                focusCursor = 0
                                isExpanded = true
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    isFocused = true
                                }
                            }
                            .onTapGesture(count: 1) {
                                store.markSeen(itemID)
                                focusCursor = 0
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    isFocused = true
                                }
                            }
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            MarkdownText(
                                displayText,
                                isSelectable: true,
                                onSingleClick: { clickedIndex in
                                    store.markSeen(itemID)
                                    focusCursor = clickedIndex ?? (editedText as NSString).length
                                    withAnimation(.easeInOut(duration: 0.18)) {
                                        isFocused = true
                                    }
                                },
                                onDoubleClick: {
                                    store.markSeen(itemID)
                                    openEditor()
                                }
                            )
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(maxHeight: isExpanded ? nil : 250)
                            .background(
                                Color.primary.opacity(0.04)
                                    .contentShape(Rectangle())
                                    .onTapGesture(count: 2) {
                                        store.markSeen(itemID)
                                        openEditor()
                                    }
                                    .onTapGesture(count: 1) {
                                        store.markSeen(itemID)
                                        focusCursor = (editedText as NSString).length
                                        withAnimation(.easeInOut(duration: 0.18)) {
                                            isFocused = true
                                        }
                                    }
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 6))

                            if isTruncated {
                                Button(isExpanded ? "Show Less" : "Show More") {
                                    store.markSeen(itemID)
                                    withAnimation { isExpanded.toggle() }
                                }
                                .font(.caption)
                                .buttonStyle(.plain)
                                .foregroundStyle(.blue)
                            }
                        }
                    }
                } else {
                    VimAwareEditor(
                        itemID: itemID,
                        text: $editedText,
                        onSubmit: {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                isFocused = false
                            }
                            saveInlineEdit()
                            NSApp.keyWindow?.makeFirstResponder(nil)
                        },
                        onFocusChanged: { focused in
                            withAnimation(.easeInOut(duration: 0.18)) {
                                isFocused = focused
                            }
                            if !focused && !showEditor {
                                saveInlineEdit()
                            }
                        },
                        badgePlacement: .topRightOverlay,
                        font: .systemFont(ofSize: 13),
                        textContainerInset: NSSize(width: 10, height: 10),
                        drawsBackground: false,
                        monospaced: false,
                        initialFocusCursor: focusCursor ?? (editedText as NSString).length,
                        onDoubleClickWhitespace: openEditor
                    )
                    .frame(minHeight: isExpanded ? 360 : 180, maxHeight: isExpanded ? 520 : 350)
                    .background(isFocused ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.04))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.accentColor, lineWidth: 1.5)
                    )
                    .onClickOutside {
                        if isFocused && !showEditor {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                isFocused = false
                            }
                            saveInlineEdit()
                            NSApp.keyWindow?.makeFirstResponder(nil)
                        }
                    }
                }

                // AI Follow-up Chat
                if aiPrefs.hasKey {
                    HStack(alignment: .top, spacing: 8) {
                        // Transcribe button for audio or video items with no transcript
                        if let item = store.items.first(where: { $0.id == itemID })
                            ?? store.fetchedItem.flatMap({ $0.id == itemID ? $0 : nil }),
                           item.type == .file,
                           let mime = item.mimeType, (isAudioMIME(mime) || mime.hasPrefix("video/")),
                           item.extractedText?.isEmpty != false {
                            
                            let isVideo = item.mimeType?.hasPrefix("video/") == true
                            Button {
                                store.transcribeMediaItem(id: itemID, with: aiPrefs, fullVideo: aiPrefs.fullVideoTranscription)
                            } label: {
                                HStack(spacing: 6) {
                                    if store.identifyingItemIDs.contains(itemID) {
                                        ProgressView()
                                            .controlSize(.small)
                                            .scaleEffect(0.6)
                                            .frame(width: 15, height: 15)
                                    } else {
                                        Image(systemName: isVideo ? "video.badge.waveform" : "sparkle")
                                            .font(.system(size: 14, weight: .semibold))
                                            .frame(width: 15, height: 15)
                                    }
                                    Text(store.identifyingItemIDs.contains(itemID) ? (isVideo && aiPrefs.fullVideoTranscription ? "Analyzing..." : "Transcribing...") : (isVideo ? (aiPrefs.fullVideoTranscription ? "Analyze Video" : "Transcribe Video") : "Transcribe with \(aiPrefs.activeProvider.displayName.replacingOccurrences(of: "Google ", with: ""))"))
                                        .font(.subheadline)
                                        .fontWeight(.medium)
                                }
                            }
                            .buttonStyle(.plain)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.accentColor.opacity(0.12))
                            .clipShape(Capsule())
                            .disabled(store.identifyingItemIDs.contains(itemID))
                            
                            if isVideo {
                                Toggle("Full Video", isOn: Bindable(aiPrefs).fullVideoTranscription)
                                    .toggleStyle(.checkbox)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)

                                if aiPrefs.fullVideoTranscription, let dur = mediaDuration, dur > 30 {
                                    HStack(spacing: 3) {
                                        Image(systemName: "info.circle")
                                        Text("Est. cost: \(estimatedCost(dur))")
                                    }
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                }
                            }
                        }

                        Button {
                            if !store.identifyingItemIDs.contains(itemID) {
                                withAnimation(.spring(duration: 0.25)) {
                                    isShowingAIChat.toggle()
                                    if isShowingAIChat {
                                        store.markSeen(itemID)
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                if store.identifyingItemIDs.contains(itemID) {
                                    ProgressView()
                                        .controlSize(.small)
                                        .scaleEffect(0.6)
                                        .frame(width: 15, height: 15)
                                } else {
                                    Image(systemName: aiPrefs.activeProvider.iconName)
                                        .font(.system(size: 14, weight: .semibold))
                                        .frame(width: 15, height: 15)
                                }

                                if !isShowingAIChat {
                                    Text(store.identifyingItemIDs.contains(itemID) ? "Thinking..." : "Ask \(aiPrefs.activeProvider.displayName.replacingOccurrences(of: "Google ", with: "").replacingOccurrences(of: "Anthropic ", with: ""))")
                                        .font(.subheadline)
                                        .fontWeight(.medium)
                                }
                            }
                            .foregroundStyle(isShowingAIChat ? Color.accentColor : Color.secondary)
                            .padding(.top, isShowingAIChat ? 3 : 0)
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .help("Ask \(aiPrefs.activeProvider.displayName) a follow-up question")
                        .disabled(store.identifyingItemIDs.contains(itemID))

                        if isShowingAIChat {
                            AskGeminiInputView(
                                placeholder: "Ask a follow-up... (Enter to send, Shift+Enter for newline)",
                                text: $aiQuestion,
                                dynamicHeight: $aiInputHeight,
                                onSubmit: {
                                    let q = aiQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
                                    guard !q.isEmpty else { return }
                                    store.askAI(id: itemID, question: q)
                                    aiQuestion = ""
                                    aiInputHeight = 22
                                    isShowingAIChat = false
                                },
                                onCancel: {
                                    isShowingAIChat = false
                                }
                            )
                            .frame(height: max(22, min(aiInputHeight, 120)))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .transition(.asymmetric(
                                insertion: .move(edge: .leading).combined(with: .opacity),
                                removal: .opacity
                            ))
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.primary.opacity(0.05))
                    .clipShape(RoundedRectangle(cornerRadius: isShowingAIChat ? 12 : 999))
                    .padding(.top, text.isEmpty ? 0 : 4)
                }
            }
            .sheet(isPresented: $showEditor) {
                editorPopover
            }
        }
        .onAppear {
            editedText = text
            originalText = text
        }
        .onChange(of: store.identifyingItemIDs.contains(itemID)) { wasIdentifying, isIdentifying in
            if wasIdentifying && !isIdentifying {
                withAnimation(.easeInOut(duration: 0.25)) {
                    isExpanded = true
                }
            }
        }
        .onChange(of: text) { oldText, newText in
            if newText.count > oldText.count {
                withAnimation(.easeInOut(duration: 0.25)) {
                    isExpanded = true
                }
            }
            if !isFocused {
                editedText = newText
                originalText = newText
            }
        }
        .task(id: itemID) {
            do {
                mediaDuration = await store.getMediaDuration(id: itemID)
            } catch {
                // Task was cancelled, do nothing
            }
        }
        .onChange(of: itemID) { _, _ in
            showEditor = false
            if !isFocused {
                editedText = text
                originalText = text
            }
        }
    }

    private func estimatedCost(_ seconds: Double) -> String {
        let minutes = seconds / 60
        let cost = minutes * 0.0057
        if cost < 0.01 {
            return "< $0.01"
        }
        return String(format: "$%.2f", cost)
    }

    private func saveInlineEdit() {
        let editID = itemID
        let formattedNote = FractionFormatter.format(editedText)
        if formattedNote != editedText {
            editedText = formattedNote
        }
        let noteToSave = editedText
        let textChanged = editedText != originalText

        if textChanged {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 50_000_000)
                try? await store.editItem(
                    id: editID,
                    title: nil,
                    note: noteToSave,
                    extractedText: nil,
                    addTags: [],
                    removeTags: [],
                    collection: nil
                )
                originalText = noteToSave
                // If this item has a recipe card or is tagged as a recipe, automatically
                // sync any updated ingredient/step edits in Notes into metadata.recipe!
                if let item = store.items.first(where: { $0.id == editID }),
                   (item.recipe != nil || item.isRecipe),
                   var reextracted = RecipeExtractor.extractFromPlaintext(noteToSave, fallbackTitle: item.title, sourceURL: item.url) {
                    if let existing = item.recipe {
                        if reextracted.cookHistory.isEmpty && !existing.cookHistory.isEmpty {
                            reextracted.cookHistory = existing.cookHistory
                        }
                        reextracted.verifiedAt = existing.verifiedAt
                    }
                    await store.saveRecipe(reextracted, for: editID)
                }
            }
        }
    }

    private func openEditor() {
        originalText = editedText
        editingItemID = itemID
        showEditor = true
    }

    private var editorPopover: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Edit Notes")
                    .font(.headline)
                Spacer()
                Button("Done") {
                    showEditor = false
                }
                .keyboardShortcut(.defaultAction)
                .controlSize(.small)
                .focusable(false)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()
            NotesTextEditor(
                itemID: itemID,
                text: $editedText,
                onSubmit: {
                    showEditor = false
                },
                onAction: { action in
                    if action.name == "archive" {
                        store.archiveItems(ids: [itemID])
                        showEditor = false
                    }
                }
            )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 780, idealWidth: 840, minHeight: 540, idealHeight: 620)
        .background(Color(nsColor: .textBackgroundColor))
        .onDisappear {
            let formattedNote = FractionFormatter.format(editedText)
            if formattedNote != editedText {
                editedText = formattedNote
            }
            if let editID = editingItemID, editedText != originalText {
                let noteToSave = editedText
                Task { @MainActor in
                    try? await store.editItem(
                        id: editID,
                        title: nil,
                        note: noteToSave,
                        extractedText: nil,
                        addTags: [],
                        removeTags: [],
                        collection: nil
                    )
                    if let item = store.items.first(where: { $0.id == editID }),
                       (item.recipe != nil || item.isRecipe),
                       var reextracted = RecipeExtractor.extractFromPlaintext(noteToSave, fallbackTitle: item.title, sourceURL: item.url) {
                        if let existing = item.recipe {
                            if reextracted.cookHistory.isEmpty && !existing.cookHistory.isEmpty {
                                reextracted.cookHistory = existing.cookHistory
                            }
                            reextracted.verifiedAt = existing.verifiedAt
                        }
                        await store.saveRecipe(reextracted, for: editID)
                    }
                }
            }
            editingItemID = nil
            originalText = ""
        }
    }
}

/// Notes editor for the detail pane. Now backed by VimAwareEditor
/// so `/vim` is available — the user can switch to vim keybindings
/// inside the notes editor without leaving the row. Visual config
/// matches the previous NotesTextEditor: monospaced 13pt, 12pt
/// container inset, transparent background.
///
/// Uses `.bottomFooter` for the vim status line — keeps the
/// indicator out of the text body and matches vim's native
/// status-bar placement.
private struct NotesTextEditor: View {
    let itemID: String?
    @Binding var text: String
    var onSubmit: (() -> Void)? = nil
    var onAction: ((ActionCommand) -> Void)? = nil

    var body: some View {
        VimAwareEditor(
            itemID: itemID,
            text: $text,
            onSubmit: onSubmit,
            onAction: onAction,
            badgePlacement: .bottomFooter,
            font: .systemFont(ofSize: 13),
            textContainerInset: NSSize(width: 12, height: 12),
            drawsBackground: false,
            monospaced: true,
            initialFocusCursor: 0
        )
    }
}

/// Auto-growing, word-wrapping multiline input for the "Ask Gemini" follow-up
/// field. Uses `NSTextView` with autofill / inline prediction / writing tools
/// disabled. Enter (or Cmd+Enter) submits; Shift+Enter inserts a newline;
/// Escape dismisses.
private struct AskGeminiInputView: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String
    @Binding var dynamicHeight: CGFloat
    var onSubmit: () -> Void
    var onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        let tv = AskGeminiTextView()
        tv.delegate = context.coordinator
        tv.onSubmit = { context.coordinator.parent.onSubmit() }
        tv.onCancel = { context.coordinator.parent.onCancel() }
        tv.placeholderText = placeholder
        tv.font = .systemFont(ofSize: 13)
        tv.textColor = .labelColor
        tv.insertionPointColor = .labelColor
        tv.drawsBackground = false
        tv.isRichText = false
        tv.importsGraphics = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        if #available(macOS 14.0, *) {
            tv.inlinePredictionType = .no
        }
        if #available(macOS 15.0, *) {
            tv.writingToolsBehavior = .none
        }
        tv.textContainerInset = NSSize(width: 0, height: 2)
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = true
        tv.isHorizontallyResizable = false
        tv.isVerticallyResizable = true
        tv.minSize = NSSize(width: 0, height: 22)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.autoresizingMask = [.width]
        tv.string = text

        scroll.documentView = tv
        context.coordinator.textView = tv

        DispatchQueue.main.async {
            tv.window?.makeFirstResponder(tv)
            context.coordinator.recalculateHeight(for: tv)
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? AskGeminiTextView else { return }
        tv.placeholderText = placeholder
        if tv.string != text {
            tv.string = text
            tv.needsDisplay = true
        }
        context.coordinator.recalculateHeight(for: tv)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: AskGeminiInputView
        weak var textView: AskGeminiTextView?

        init(_ parent: AskGeminiInputView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? AskGeminiTextView else { return }
            parent.text = tv.string
            tv.needsDisplay = true
            recalculateHeight(for: tv)
        }

        func recalculateHeight(for tv: NSTextView) {
            guard let tc = tv.textContainer, let lm = tv.layoutManager else { return }
            let width = max(tv.bounds.width, tv.enclosingScrollView?.contentSize.width ?? 200)
            if width > 10, abs(tc.containerSize.width - width) > 1 {
                tc.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
            }
            lm.ensureLayout(for: tc)
            let used = lm.usedRect(for: tc).height + tv.textContainerInset.height * 2 + 2
            let clamped = max(22, min(ceil(used), 120))
            if abs(parent.dynamicHeight - clamped) > 0.5 {
                DispatchQueue.main.async { [weak self] in
                    self?.parent.dynamicHeight = clamped
                }
            }
        }
    }
}

private final class AskGeminiTextView: NSTextView {
    var onSubmit: (() -> Void)?
    var onCancel: (() -> Void)?
    var placeholderText: String = ""

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty, !placeholderText.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font ?? NSFont.systemFont(ofSize: 13),
                .foregroundColor: NSColor.placeholderTextColor
            ]
            let pt = NSPoint(
                x: textContainerInset.width + (textContainer?.lineFragmentPadding ?? 0),
                y: textContainerInset.height
            )
            (placeholderText as NSString).draw(at: pt, withAttributes: attrs)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, event.modifierFlags.contains(.command) {
            if event.keyCode == 36 || event.keyCode == 76 {
                onSubmit?()
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        // Escape dismisses the Ask Gemini field
        if event.keyCode == 53 {
            onCancel?()
            return
        }
        // Enter (without Shift) or Cmd+Enter submits; Shift+Enter inserts newline
        if event.keyCode == 36 || event.keyCode == 76 {
            if event.modifierFlags.contains(.shift) && !event.modifierFlags.contains(.command) {
                insertNewline(nil)
                return
            }
            onSubmit?()
            return
        }
        super.keyDown(with: event)
    }
}
