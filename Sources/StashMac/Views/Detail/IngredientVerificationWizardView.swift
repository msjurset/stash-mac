import SwiftUI
import AppKit
import WebKit
import UniformTypeIdentifiers

/// Lightweight read-only WKWebView wrapper used inside the Recipe Verification Wizard
/// so URL-captured recipes (or recipes with a `sourceURL`) can be verified directly
/// against the live source webpage on the left pane.
struct VerificationWebPageView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.allowsBackForwardNavigationGestures = true
        webView.load(URLRequest(url: url))
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        if webView.url != url && webView.url?.absoluteString != url.absoluteString {
            webView.load(URLRequest(url: url))
        }
    }
}

/// Interactive two-phase side-by-side Recipe Verification Wizard:
///   - **Step 1: Verify Ingredients** — check quantities, fractions, and OCR flags against the scan/web/text source.
///   - **Step 2: Verify Instructions (Cooking Steps)** — check step titles, prose, temperatures, timers, and embedded fractions.
/// Supports image scans (pinch/double-click zoom, mouse drag & arrow-key pan), URL captures (live Web Page tab + extracted text),
/// and text/snippet captures.
struct IngredientVerificationWizardView: View {
    @Environment(\.dismiss) private var dismiss

    let item: StashItem
    let initialRecipe: RecipeData
    var onSaveVerified: (_ updatedRecipe: RecipeData, _ syncToNotes: Bool) -> Void

    enum VerificationStage: String, CaseIterable {
        case ingredients
        case instructions
    }

    enum ReferenceSourceTab: String, Equatable {
        case scan
        case webpage
        case text
    }

    struct EditableIngredient: Identifiable, Equatable {
        let id = UUID()
        var text: String
        var section: String?
        var isConfirmed: Bool
        var hasOCRSuspicion: Bool
    }

    struct EditableInstruction: Identifiable, Equatable {
        let id = UUID()
        var title: String
        var text: String
        var section: String?
        var isConfirmed: Bool
        var hasOCRSuspicion: Bool
    }

    @State private var stage: VerificationStage = .ingredients
    @State private var referenceTab: ReferenceSourceTab = .scan
    @State private var draftTitle: String
    @State private var draftYield: String
    @State private var draftPrepTime: String
    @State private var draftCookTime: String
    @State private var draftTotalTime: String

    // Phase 1: Ingredients state
    @State private var draftIngredients: [EditableIngredient]
    @State private var activeIndex: Int = 0
    @State private var inlineEditingIndex: Int? = nil
    @State private var inlineFocusTrigger: Int = 0
    @State private var draggedIngredientID: UUID? = nil
    @State private var editingSectionStartIndex: Int? = nil
    @State private var insertingSectionAtIndex: Int? = nil
    @State private var editingSectionDraft: String = ""
    @State private var sectionFocusTrigger: Int = 0

    // Phase 2: Instructions (Steps) state
    @State private var draftInstructions: [EditableInstruction]
    @State private var activeStepIndex: Int = 0
    @State private var inlineEditingStepIndex: Int? = nil
    @State private var inlineStepFocusTrigger: Int = 0
    @State private var draggedStepID: UUID? = nil

    // Left reference pane state
    @State private var selectedPhotoIndex: Int = 0
    @State private var zoomScale: CGFloat = 1.0
    @State private var pinchBaseZoom: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var dragStartOffset: CGSize = .zero
    @State private var isDraggingImage: Bool = false
    @State private var keyMonitor: Any? = nil
    @State private var syncToNotes: Bool = true
    @State private var isMaximized: Bool = false

    init(
        item: StashItem,
        recipe: RecipeData,
        onSaveVerified: @escaping (_ updatedRecipe: RecipeData, _ syncToNotes: Bool) -> Void
    ) {
        self.item = item
        self.initialRecipe = recipe
        self.onSaveVerified = onSaveVerified
        self._draftTitle = State(initialValue: recipe.title)
        self._draftYield = State(initialValue: recipe.yield ?? "")
        self._draftPrepTime = State(initialValue: recipe.prepTime ?? "")
        self._draftCookTime = State(initialValue: recipe.cookTime ?? "")
        self._draftTotalTime = State(initialValue: recipe.totalTime ?? "")

        let initialIngRows: [EditableIngredient] = recipe.ingredients.map { ing in
            let formatted = FractionFormatter.format(ing.text)
            let suspicious = Self.detectSuspiciousIngredientLine(ing.text) || (formatted != ing.text)
            return EditableIngredient(
                text: formatted,
                section: ing.section,
                isConfirmed: recipe.isVerified && !suspicious,
                hasOCRSuspicion: suspicious
            )
        }
        self._draftIngredients = State(initialValue: initialIngRows)
        let firstSuspiciousIng = initialIngRows.firstIndex(where: { $0.hasOCRSuspicion }) ?? 0
        self._activeIndex = State(initialValue: firstSuspiciousIng)

        let initialStepRows: [EditableInstruction] = recipe.instructions.map { step in
            let formattedText = FractionFormatter.format(step.text)
            let formattedTitle = FractionFormatter.format(step.displayTitle ?? "")
            let suspicious = Self.detectSuspiciousInstructionLine(step.text) || (formattedText != step.text)
            return EditableInstruction(
                title: formattedTitle,
                text: formattedText,
                section: step.section,
                isConfirmed: recipe.isVerified && !suspicious,
                hasOCRSuspicion: suspicious
            )
        }
        self._draftInstructions = State(initialValue: initialStepRows)
        let firstSuspiciousStep = initialStepRows.firstIndex(where: { $0.hasOCRSuspicion }) ?? 0
        self._activeStepIndex = State(initialValue: firstSuspiciousStep)
    }

    /// True when the item has a primary local file or attached photo files (i.e. a genuine image/document scan).
    private var hasPrimaryOrAttachedScan: Bool {
        if item.storePath.flatMap({ FilePathResolver.resolve(storePath: $0) }) != nil {
            return true
        }
        if let files = item.files, files.contains(where: { FilePathResolver.resolve(storePath: $0.storePath) != nil }) {
            return true
        }
        return false
    }

    /// Resolves all image URLs attached to `item` (primary + attached files, or hero thumbnail fallback).
    private var photoURLs: [URL] {
        var urls: [URL] = []
        if let primary = item.storePath.flatMap({ FilePathResolver.resolve(storePath: $0) }) {
            urls.append(primary)
        }
        if let files = item.files?.sorted(by: { $0.position < $1.position }) {
            for f in files {
                if let u = FilePathResolver.resolve(storePath: f.storePath), !urls.contains(u) {
                    urls.append(u)
                }
            }
        }
        if urls.isEmpty,
           let thumbRel = item.thumbnailPath, !thumbRel.isEmpty,
           let thumbURL = FilePathResolver.resolveRelative(thumbRel),
           FileManager.default.fileExists(atPath: thumbURL.path) {
            urls.append(thumbURL)
        }
        return urls
    }

    /// Web URL for URL-captured items or recipes with `sourceURL`.
    private var webURL: URL? {
        if let u = item.url, !u.isEmpty, let parsed = URL(string: u) {
            return parsed
        }
        if let u = initialRecipe.sourceURL, !u.isEmpty, let parsed = URL(string: u) {
            return parsed
        }
        return nil
    }

    private var confirmedIngredientCount: Int {
        draftIngredients.filter(\.isConfirmed).count
    }

    private var suspiciousIngredientCount: Int {
        draftIngredients.filter { $0.hasOCRSuspicion && !$0.isConfirmed }.count
    }

    private var confirmedStepCount: Int {
        draftInstructions.filter(\.isConfirmed).count
    }

    private var suspiciousStepCount: Int {
        draftInstructions.filter { $0.hasOCRSuspicion && !$0.isConfirmed }.count
    }

    private var wizardSize: CGSize {
        if let screen = NSScreen.main?.visibleFrame {
            if isMaximized {
                return CGSize(width: max(980, screen.width - 36), height: max(680, screen.height - 44))
            }
            let w = min(max(980, screen.width * 0.84), 1440)
            let h = min(max(680, screen.height * 0.84), 960)
            return CGSize(width: w, height: h)
        }
        return isMaximized ? CGSize(width: 1400, height: 900) : CGSize(width: 1160, height: 780)
    }

    var body: some View {
        let size = wizardSize
        VStack(spacing: 0) {
            headerBar

            Divider()

            HStack(spacing: 0) {
                leftReferencePane
                    .frame(width: size.width * 0.46)

                Divider()

                rightVerificationPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider()

            footerBar
        }
        .frame(width: size.width, height: size.height)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            configureInitialReferenceTab()
            installKeyboardMonitor()
            DispatchQueue.main.async {
                if let sheetWindow = NSApp.keyWindow ?? NSApp.mainWindow?.attachedSheet {
                    sheetWindow.styleMask.insert(.resizable)
                }
            }
        }
        .onDisappear {
            removeKeyboardMonitor()
        }
    }

    private func configureInitialReferenceTab() {
        let urls = photoURLs
        // For image/cookbook scans with 2+ photos (e.g. cover photo + recipe text scan), default to Scan tab on Photo #2.
        if hasPrimaryOrAttachedScan && !urls.isEmpty {
            referenceTab = .scan
            if urls.count >= 2 {
                selectedPhotoIndex = 1
            }
        } else if webURL != nil {
            // For URL captures (which only have a dish og:image thumbnail, not a scanned text page),
            // default to the extracted text or live web page so the user can immediately compare ingredients & steps.
            let hasText = (item.extractedText?.isEmpty == false) || (item.notes?.isEmpty == false)
            referenceTab = hasText ? .text : .webpage
        } else if !urls.isEmpty {
            referenceTab = .scan
        } else {
            referenceTab = .text
        }
    }

    // MARK: - Header & Phase Switcher

    private var headerBar: some View {
        let allVerified = confirmedIngredientCount == draftIngredients.count
            && confirmedStepCount == draftInstructions.count
            && (!draftIngredients.isEmpty || !draftInstructions.isEmpty)

        return HStack(spacing: 12) {
            Image(systemName: allVerified ? "checkmark.seal.fill" : "checklist.checked")
                .font(.system(size: 26))
                .foregroundStyle(allVerified ? Color.green : Color.orange)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(stage == .ingredients ? "Step 1 of 2: Verify Ingredients" : "Step 2 of 2: Verify Cooking Steps")
                        .font(.system(size: 18, weight: .bold))

                    statusBadge
                }
                Text(stage == .ingredients
                     ? "Double-click scan to zoom on point, drag or use ←↑↓→ to pan. Drag rows to reorder, or double-click any row to edit inline."
                     : "Review instruction steps, temperatures, times, and fractions. Drag steps to reorder, or double-click any step card to edit inline.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            // Two-Step Wizard Stage Switcher Pills
            stageSwitcherPills

            Button {
                formatAllFractions()
            } label: {
                Label("Auto-Format Fractions", systemImage: "wand.and.stars")
                    .font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .focusable(false)
            .help("Convert all spelled-out numbers, slash fractions (1/4), and OCR glitches (1/%) across ingredients and steps to clean Unicode fractions (¼, ½, ¾)")

            Button {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                    isMaximized.toggle()
                }
            } label: {
                Image(systemName: isMaximized ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 13, weight: .bold))
                    .frame(width: 26, height: 26)
                    .background(Color.primary.opacity(0.08), in: Circle())
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help(isMaximized ? "Restore Size" : "Maximize Window")

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help("Cancel (Esc)")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var stageSwitcherPills: some View {
        HStack(spacing: 4) {
            Button {
                inlineEditingStepIndex = nil
                withAnimation(.easeInOut(duration: 0.18)) {
                    stage = .ingredients
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: confirmedIngredientCount == draftIngredients.count && !draftIngredients.isEmpty
                          ? "checkmark.circle.fill"
                          : "1.circle.fill")
                        .foregroundStyle(stage == .ingredients ? .white : (confirmedIngredientCount == draftIngredients.count && !draftIngredients.isEmpty ? .green : .orange))
                    Text("Ingredients (\(confirmedIngredientCount)/\(draftIngredients.count))")
                        .font(.system(size: 12, weight: .semibold))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Capsule().fill(stage == .ingredients ? Color.orange : Color.primary.opacity(0.07))
                )
                .foregroundStyle(stage == .ingredients ? .white : .primary)
            }
            .buttonStyle(.plain)
            .focusable(false)

            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.tertiary)

            Button {
                inlineEditingIndex = nil
                withAnimation(.easeInOut(duration: 0.18)) {
                    stage = .instructions
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: confirmedStepCount == draftInstructions.count && !draftInstructions.isEmpty
                          ? "checkmark.circle.fill"
                          : "2.circle.fill")
                        .foregroundStyle(stage == .instructions ? .white : (confirmedStepCount == draftInstructions.count && !draftInstructions.isEmpty ? .green : .orange))
                    Text("Steps (\(confirmedStepCount)/\(draftInstructions.count))")
                        .font(.system(size: 12, weight: .semibold))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Capsule().fill(stage == .instructions ? Color.orange : Color.primary.opacity(0.07))
                )
                .foregroundStyle(stage == .instructions ? .white : .primary)
            }
            .buttonStyle(.plain)
            .focusable(false)
        }
        .padding(3)
        .background(Color.primary.opacity(0.04), in: Capsule())
    }

    @ViewBuilder
    private var statusBadge: some View {
        let confirmed = stage == .ingredients ? confirmedIngredientCount : confirmedStepCount
        let total = stage == .ingredients ? draftIngredients.count : draftInstructions.count
        let suspicious = stage == .ingredients ? suspiciousIngredientCount : suspiciousStepCount

        if confirmed == total && total > 0 {
            HStack(spacing: 4) {
                Image(systemName: "checkmark.seal.fill")
                Text("All \(total) Verified")
            }
            .font(.system(size: 11, weight: .bold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.green.opacity(0.18), in: Capsule())
            .foregroundStyle(.green)
        } else if suspicious > 0 {
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill")
                Text("\(suspicious) Flagged · \(confirmed)/\(total) Checked")
            }
            .font(.system(size: 11, weight: .bold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.orange.opacity(0.18), in: Capsule())
            .foregroundStyle(.orange)
        } else {
            Text("\(confirmed) of \(total) Checked")
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.secondary.opacity(0.15), in: Capsule())
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Left Reference Pane (Scan / Photo, Live Web Page for URL captures, or OCR / Notes Text)

    private var availableReferenceTabs: [ReferenceSourceTab] {
        var tabs: [ReferenceSourceTab] = []
        if !photoURLs.isEmpty {
            tabs.append(.scan)
        }
        if webURL != nil {
            tabs.append(.webpage)
        }
        tabs.append(.text)
        return tabs
    }

    private func referenceTabLabel(_ tab: ReferenceSourceTab) -> String {
        switch tab {
        case .scan:
            let count = photoURLs.count
            if hasPrimaryOrAttachedScan {
                return count > 1 ? "Scan (\(count))" : "Scan / Photo"
            } else {
                return "Dish Photo"
            }
        case .webpage:
            return "Web Page"
        case .text:
            return webURL != nil && !hasPrimaryOrAttachedScan ? "Page / Notes Text" : "OCR / Notes Text"
        }
    }

    private var leftReferencePane: some View {
        let urls = photoURLs
        let tabs = availableReferenceTabs
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Source Reference")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                if tabs.count > 1 {
                    Picker("", selection: $referenceTab) {
                        ForEach(tabs, id: \.self) { tab in
                            Text(referenceTabLabel(tab)).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: min(320, CGFloat(tabs.count) * 115))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color.primary.opacity(0.02))

            Divider()

            switch referenceTab {
            case .scan where !urls.isEmpty:
                scanReferenceView(urls: urls)
            case .webpage where webURL != nil:
                webPageReferenceView(url: webURL!)
            default:
                rawTextReferenceView
            }
        }
    }

    private func scanReferenceView(urls: [URL]) -> some View {
        let safeIdx = min(max(0, selectedPhotoIndex), urls.count - 1)
        let currentURL = urls[safeIdx]

        return VStack(spacing: 0) {
            // Pinch-to-zoom, double-click progressive zoom on point, & drag/arrow-key-to-pan interactive photo canvas
            GeometryReader { geo in
                ZStack {
                    Color.black.opacity(0.9)

                    if let nsImg = NSImage(contentsOf: currentURL) {
                        Image(nsImage: nsImg)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(
                                width: max(200, geo.size.width - 20),
                                height: max(200, geo.size.height - 20)
                            )
                            .scaleEffect(zoomScale)
                            .offset(x: panOffset.width, y: panOffset.height)
                    } else {
                        Text("Unable to load image")
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { location in
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    doubleClickZoom(at: location, in: geo.size)
                }
                .onTapGesture(count: 1) {
                    NSApp.keyWindow?.makeFirstResponder(nil)
                }
                .gesture(
                    DragGesture(minimumDistance: 2)
                        .onChanged { value in
                            if !isDraggingImage {
                                isDraggingImage = true
                                dragStartOffset = panOffset
                                NSApp.keyWindow?.makeFirstResponder(nil)
                            }
                            panOffset = clampPan(
                                CGSize(
                                    width: dragStartOffset.width + value.translation.width,
                                    height: dragStartOffset.height + value.translation.height
                                ),
                                in: geo.size,
                                scale: zoomScale
                            )
                        }
                        .onEnded { _ in
                            isDraggingImage = false
                            dragStartOffset = panOffset
                        }
                )
                .simultaneousGesture(
                    MagnificationGesture()
                        .onChanged { mag in
                            let nextScale = min(5.0, max(1.0, pinchBaseZoom * mag))
                            zoomScale = nextScale
                            panOffset = clampPan(panOffset, in: geo.size, scale: nextScale)
                            dragStartOffset = panOffset
                        }
                        .onEnded { _ in
                            pinchBaseZoom = zoomScale
                            if zoomScale <= 1.01 {
                                resetZoomAndPan()
                            }
                        }
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            // Bottom bar: Photo switcher + Zoom controls
            HStack(spacing: 10) {
                if urls.count > 1 {
                    ForEach(0..<urls.count, id: \.self) { idx in
                        Button {
                            selectedPhotoIndex = idx
                            resetZoomAndPan()
                        } label: {
                            Text(idx == 0 ? "Photo 1 (Cover)" : "Photo \(idx + 1)")
                                .font(.caption.weight(selectedPhotoIndex == idx ? .bold : .regular))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(
                                    Capsule().fill(selectedPhotoIndex == idx ? Color.orange : Color.primary.opacity(0.08))
                                )
                                .foregroundStyle(selectedPhotoIndex == idx ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                    }
                } else {
                    Text("Double-click or pinch to zoom · Drag or ←↑↓→ to pan")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    adjustZoom(by: -0.35)
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(zoomScale <= 1.0)
                .focusable(false)

                Text("\(Int(round(zoomScale * 100)))%")
                    .font(.caption.monospacedDigit())
                    .frame(width: 44)

                Button {
                    adjustZoom(by: 0.35)
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(zoomScale >= 5.0)
                .focusable(false)

                if zoomScale > 1.0 || panOffset != .zero {
                    Button("Reset") {
                        withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
                            resetZoomAndPan()
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .focusable(false)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(nsColor: .controlBackgroundColor))
        }
    }

    private func webPageReferenceView(url: URL) -> some View {
        VStack(spacing: 0) {
            VerificationWebPageView(url: url)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 8) {
                Image(systemName: "globe")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(url.host ?? url.absoluteString)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    Label("Open in Browser", systemImage: "arrow.up.forward.square")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .focusable(false)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(nsColor: .controlBackgroundColor))
        }
    }

    private var rawTextReferenceView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let u = webURL {
                    HStack(spacing: 8) {
                        Image(systemName: "link")
                            .foregroundStyle(.orange)
                        Text(u.absoluteString)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("View Live Web Page") {
                            referenceTab = .webpage
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .focusable(false)
                    }
                    .padding(10)
                    .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                }

                if let extracted = item.extractedText, !extracted.isEmpty {
                    Text(webURL != nil && !hasPrimaryOrAttachedScan ? "EXTRACTED PAGE TEXT" : "EXTRACTED OCR TEXT")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.orange)
                    Text(extracted)
                        .font(.system(size: 13, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let notes = item.notes, !notes.isEmpty {
                    if item.extractedText?.isEmpty == false {
                        Divider()
                    }
                    Text("ITEM NOTES")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.orange)
                    Text(notes)
                        .font(.system(size: 13, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if (item.extractedText?.isEmpty != false) && (item.notes?.isEmpty != false) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("No raw OCR transcript or notes stored on this item.")
                            .foregroundStyle(.secondary)
                        if webURL != nil {
                            Text("Switch to the 'Web Page' tab above to compare directly against the source recipe website.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Right Verification Pane (Stage 1: Ingredients / Stage 2: Cooking Steps)

    @ViewBuilder
    private var rightVerificationPane: some View {
        switch stage {
        case .ingredients:
            ingredientsVerificationPane
        case .instructions:
            instructionsVerificationPane
        }
    }

    // MARK: - Stage 1: Ingredients Pane

    private var ingredientsVerificationPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !draftIngredients.isEmpty && activeIndex >= 0 && activeIndex < draftIngredients.count {
                activeIngredientSpotlight
                Divider()
            }

            // Metadata quick fields (Servings / Prep / Cook / Total)
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    Text("Servings:")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    FilterField(placeholder: "e.g. 4", text: $draftYield)
                        .frame(width: 95)
                }
                HStack(spacing: 4) {
                    Text("Prep:")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    FilterField(placeholder: "e.g. 5 mins", text: $draftPrepTime)
                        .frame(width: 78)
                }
                HStack(spacing: 4) {
                    Text("Cook:")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    FilterField(placeholder: "e.g. 10 mins", text: $draftCookTime)
                        .frame(width: 78)
                }
                HStack(spacing: 4) {
                    Text("Total:")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    FilterField(placeholder: "e.g. 15 mins", text: $draftTotalTime)
                        .frame(width: 78)
                }
                Spacer()
                Button {
                    addNewIngredient()
                } label: {
                    Label("Add Ingredient", systemImage: "plus")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .focusable(false)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.02))

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(draftIngredients.enumerated()), id: \.element.id) { idx, ing in
                            let trimmedSec = ing.section?.trimmingCharacters(in: .whitespacesAndNewlines)
                            let prevSec = idx > 0 ? draftIngredients[idx - 1].section?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
                            if insertingSectionAtIndex == idx {
                                newSectionHeaderRow(at: idx)
                                    .id("new-section-\(idx)")
                            } else if let sec = trimmedSec, !sec.isEmpty, (idx == 0 || sec != prevSec) {
                                ingredientSectionHeaderRow(
                                    startIndex: idx,
                                    title: sec,
                                    count: Self.contiguousSectionCount(in: draftIngredients, startingAt: idx)
                                )
                            }
                            ingredientRow(index: idx, item: ing)
                                .id(ing.id)
                        }
                    }
                    .padding(14)
                }
                .onDrop(of: [UTType.text], isTargeted: nil) { _ in
                    draggedIngredientID = nil
                    return false
                }
                .onChange(of: activeIndex) { _, newIdx in
                    if newIdx >= 0 && newIdx < draftIngredients.count {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            proxy.scrollTo(draftIngredients[newIdx].id, anchor: .center)
                        }
                    }
                }
                .onChange(of: insertingSectionAtIndex) { _, newIdx in
                    if let newIdx {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            proxy.scrollTo("new-section-\(newIdx)", anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private func ingredientTextBinding(for index: Int) -> Binding<String> {
        Binding(
            get: {
                guard index >= 0 && index < draftIngredients.count else { return "" }
                return draftIngredients[index].text
            },
            set: { newValue in
                guard index >= 0 && index < draftIngredients.count else { return }
                if newValue.hasSuffix(" ") {
                    let trimmed = String(newValue.dropLast())
                    let formatted = FractionFormatter.format(trimmed)
                    if formatted != trimmed {
                        draftIngredients[index].text = formatted + " "
                        return
                    }
                }
                draftIngredients[index].text = newValue
            }
        )
    }

    private var activeIngredientSpotlight: some View {
        let current = draftIngredients[activeIndex]
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("INGREDIENT \(activeIndex + 1) OF \(draftIngredients.count)")
                    .font(.system(size: 11, weight: .bold))
                    .kerning(0.6)
                    .foregroundStyle(.orange)

                if current.hasOCRSuspicion && !current.isConfirmed {
                    HStack(spacing: 4) {
                        Image(systemName: "exclamationmark.triangle.fill")
                        Text("Check quantity / fraction against source")
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.orange.opacity(0.14), in: Capsule())
                }

                Spacer()

                HStack(spacing: 6) {
                    Button {
                        if activeIndex > 0 {
                            inlineEditingIndex = nil
                            activeIndex -= 1
                        }
                    } label: {
                        Image(systemName: "chevron.up")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(activeIndex <= 0)
                    .focusable(false)

                    Button {
                        if activeIndex + 1 < draftIngredients.count {
                            inlineEditingIndex = nil
                            activeIndex += 1
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(activeIndex + 1 >= draftIngredients.count)
                    .focusable(false)
                }
            }

            HStack(alignment: .top, spacing: 8) {
                FilterField(
                    placeholder: "Ingredient quantity, unit, and name…",
                    text: ingredientTextBinding(for: activeIndex),
                    font: .systemFont(ofSize: 15, weight: .medium),
                    wraps: true,
                    onSubmit: {
                        inlineEditingIndex = nil
                        confirmAndAdvanceIngredient()
                    }
                )
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color(nsColor: .textBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color.secondary.opacity(0.28), lineWidth: 1)
                )

                Button {
                    inlineEditingIndex = nil
                    confirmAndAdvanceIngredient()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle.fill")
                        Text(activeIndex + 1 < draftIngredients.count ? "Verify & Next" : "Verify")
                            .fontWeight(.semibold)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.large)
                .focusable(false)
                .help("Format fractions, mark this ingredient verified, and advance to the next row (Return)")
            }

            // Quick fraction & unit helper bar
            HStack(spacing: 6) {
                Text("Quick Fractions:")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)

                ForEach(["⅛", "¼", "⅓", "½", "⅔", "¾", "1 ¼", "1 ½", "2 ½"], id: \.self) { frac in
                    Button {
                        insertOrReplaceLeadingQuantity(with: frac)
                    } label: {
                        Text(frac)
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .help("Set leading quantity to \(frac)")
                }

                Spacer()

                Button("Format Text") {
                    draftIngredients[activeIndex].text = FractionFormatter.format(draftIngredients[activeIndex].text)
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.plain)
                .foregroundStyle(.orange)
                .focusable(false)
            }

            // Section divider action bar
            HStack(spacing: 8) {
                let currentSec = draftIngredients[activeIndex].section?.trimmingCharacters(in: .whitespacesAndNewlines)
                let prevSec = activeIndex > 0
                    ? draftIngredients[activeIndex - 1].section?.trimmingCharacters(in: .whitespacesAndNewlines)
                    : nil
                let startsSection = (currentSec?.isEmpty == false) && (activeIndex == 0 || currentSec != prevSec)

                if !startsSection {
                    Button {
                        beginInsertSectionHeader(at: activeIndex)
                    } label: {
                        Label("Add Section Header Above #\(activeIndex + 1)", systemImage: "text.badge.plus")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .focusable(false)
                    .help("Insert a section header above ingredient #\(activeIndex + 1); applies to ingredients below until the next header")
                }

                if let sec = currentSec, !sec.isEmpty,
                   let secStart = Self.sectionStartIndex(in: draftIngredients, for: activeIndex) {
                    HStack(spacing: 5) {
                        Image(systemName: "tag.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.orange)
                        Text(sec)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                        Button {
                            beginRenameSectionHeader(at: secStart, currentTitle: sec)
                        } label: {
                            Image(systemName: "pencil")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .help("Rename section \"\(sec)\"")

                        Button {
                            Self.removeSectionHeader(&draftIngredients, at: secStart)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .help("Remove section header \"\(sec)\"")
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.orange.opacity(0.12), in: Capsule())
                }

                Spacer()
            }
        }
        .padding(14)
        .background(Color.orange.opacity(0.07))
    }

    private func beginInsertSectionHeader(at index: Int) {
        guard index >= 0 && index < draftIngredients.count else { return }
        inlineEditingIndex = nil
        editingSectionStartIndex = nil
        activeIndex = index
        editingSectionDraft = ""
        insertingSectionAtIndex = index
        sectionFocusTrigger += 1
    }

    private func beginRenameSectionHeader(at startIndex: Int, currentTitle: String) {
        guard startIndex >= 0 && startIndex < draftIngredients.count else { return }
        inlineEditingIndex = nil
        insertingSectionAtIndex = nil
        editingSectionDraft = currentTitle
        editingSectionStartIndex = startIndex
        sectionFocusTrigger += 1
    }

    private func newSectionHeaderRow(at index: Int) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "tag.fill")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.orange)

            FilterField(
                placeholder: "Section header (e.g. For the Sauce)…",
                text: $editingSectionDraft,
                font: .systemFont(ofSize: 12, weight: .bold),
                autoFocus: true,
                focusTrigger: sectionFocusTrigger,
                onSubmit: {
                    commitNewSection(at: index)
                },
                onKey: { key in
                    if key == .escape {
                        insertingSectionAtIndex = nil
                        return true
                    }
                    return false
                },
                onEndEditing: {
                    if insertingSectionAtIndex == index {
                        commitNewSection(at: index)
                    }
                }
            )
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .frame(maxWidth: 260)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(Color.orange, lineWidth: 1.4)
            )

            Button("Add") {
                commitNewSection(at: index)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .controlSize(.mini)
            .focusable(false)
            .disabled(editingSectionDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            Button {
                insertingSectionAtIndex = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help("Cancel")

            Rectangle()
                .fill(Color.orange.opacity(0.25))
                .frame(height: 1)
        }
        .padding(.top, index == 0 ? 2 : 10)
        .padding(.bottom, 2)
        .padding(.horizontal, 4)
    }

    private func commitNewSection(at index: Int) {
        let trimmed = editingSectionDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            Self.insertSectionHeader(&draftIngredients, at: index, title: trimmed)
        }
        insertingSectionAtIndex = nil
    }

    private func ingredientSectionHeaderRow(startIndex: Int, title: String, count: Int) -> some View {
        let isEditing = editingSectionStartIndex == startIndex
        return HStack(spacing: 8) {
            Image(systemName: "tag.fill")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.orange.opacity(0.85))

            if isEditing {
                FilterField(
                    placeholder: "Section name…",
                    text: $editingSectionDraft,
                    font: .systemFont(ofSize: 12, weight: .bold),
                    autoFocus: true,
                    focusTrigger: sectionFocusTrigger,
                    onSubmit: {
                        commitSectionRename(from: startIndex)
                    },
                    onKey: { key in
                        if key == .escape {
                            editingSectionStartIndex = nil
                            return true
                        }
                        return false
                    },
                    onEndEditing: {
                        if editingSectionStartIndex == startIndex {
                            commitSectionRename(from: startIndex)
                        }
                    }
                )
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .frame(maxWidth: 220)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color(nsColor: .textBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(Color.orange, lineWidth: 1.2)
                )
            } else {
                Text(title)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.orange)
                    .onTapGesture {
                        beginRenameSectionHeader(at: startIndex, currentTitle: title)
                    }
                    .help("Click to rename this ingredient section")

                Text("\(count)")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.orange.opacity(0.85))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.orange.opacity(0.14), in: Capsule())
            }

            Rectangle()
                .fill(Color.orange.opacity(0.2))
                .frame(height: 1)

            if !isEditing {
                Button {
                    beginRenameSectionHeader(at: startIndex, currentTitle: title)
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help("Rename section")

                Button {
                    Self.removeSectionHeader(&draftIngredients, at: startIndex)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help("Remove section header (merges ingredients into the section above)")
            }
        }
        .padding(.top, startIndex == 0 ? 2 : 10)
        .padding(.bottom, 2)
        .padding(.horizontal, 4)
    }

    private func commitSectionRename(from startIndex: Int) {
        let trimmed = editingSectionDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            Self.removeSectionHeader(&draftIngredients, at: startIndex)
        } else {
            Self.renameContiguousSection(&draftIngredients, startingAt: startIndex, to: trimmed)
        }
        editingSectionStartIndex = nil
    }

    /// Inserts a section divider at `startIndex`, applying `title` to `items[startIndex]`
    /// and every contiguous row below it that previously shared `items[startIndex]`'s section.
    /// Existing sections further down the list are preserved untouched.
    static func insertSectionHeader(
        _ items: inout [EditableIngredient],
        at startIndex: Int,
        title: String
    ) {
        guard startIndex >= 0 && startIndex < items.count else { return }
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        let original = items[startIndex].section?.trimmingCharacters(in: .whitespacesAndNewlines)
        let originalNorm = (original?.isEmpty == false) ? original : nil
        var i = startIndex
        while i < items.count {
            let cur = items[i].section?.trimmingCharacters(in: .whitespacesAndNewlines)
            let curNorm = (cur?.isEmpty == false) ? cur : nil
            if curNorm != originalNorm { break }
            items[i].section = cleaned
            i += 1
        }
    }

    /// Removes the section divider at `startIndex`, merging its contiguous rows into the
    /// section immediately above (`startIndex - 1`), or clearing to `nil` if `startIndex == 0`.
    static func removeSectionHeader(
        _ items: inout [EditableIngredient],
        at startIndex: Int
    ) {
        guard startIndex >= 0 && startIndex < items.count else { return }
        let target = items[startIndex].section?.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetNorm = (target?.isEmpty == false) ? target : nil
        let inherited: String? = startIndex > 0
            ? {
                let prev = items[startIndex - 1].section?.trimmingCharacters(in: .whitespacesAndNewlines)
                return (prev?.isEmpty == false) ? prev : nil
            }()
            : nil
        var i = startIndex
        while i < items.count {
            let cur = items[i].section?.trimmingCharacters(in: .whitespacesAndNewlines)
            let curNorm = (cur?.isEmpty == false) ? cur : nil
            if curNorm != targetNorm { break }
            items[i].section = inherited
            i += 1
        }
    }

    /// Returns the starting index of the contiguous section containing `index`, or `nil` if ungrouped.
    static func sectionStartIndex(in items: [EditableIngredient], for index: Int) -> Int? {
        guard index >= 0 && index < items.count else { return nil }
        let sec = items[index].section?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let sec, !sec.isEmpty else { return nil }
        var start = index
        while start > 0 {
            let prev = items[start - 1].section?.trimmingCharacters(in: .whitespacesAndNewlines)
            if prev != sec { break }
            start -= 1
        }
        return start
    }

    /// Returns the number of contiguous rows starting at `startIndex` that share its section.
    static func contiguousSectionCount(in items: [EditableIngredient], startingAt startIndex: Int) -> Int {
        guard startIndex >= 0 && startIndex < items.count else { return 0 }
        let sec = items[startIndex].section?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let sec, !sec.isEmpty else { return 0 }
        var count = 0
        var i = startIndex
        while i < items.count {
            let cur = items[i].section?.trimmingCharacters(in: .whitespacesAndNewlines)
            if cur != sec { break }
            count += 1
            i += 1
        }
        return count
    }

    /// Reorders an ingredient and adopts the destination row's section so dragging
    /// across a section divider moves the ingredient cleanly into the target section.
    static func reorderIngredient(
        _ items: inout [EditableIngredient],
        from sourceIndex: Int,
        to destinationIndex: Int
    ) {
        guard sourceIndex != destinationIndex,
              sourceIndex >= 0, sourceIndex < items.count,
              destinationIndex >= 0, destinationIndex < items.count else {
            return
        }
        let targetSection = items[destinationIndex].section
        var moved = items.remove(at: sourceIndex)
        moved.section = targetSection
        items.insert(moved, at: destinationIndex)
    }

    /// Renames all contiguous rows starting at `startIndex` that share its section.
    static func renameContiguousSection(
        _ items: inout [EditableIngredient],
        startingAt startIndex: Int,
        to newName: String
    ) {
        guard startIndex >= 0 && startIndex < items.count else { return }
        let target = items[startIndex].section?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        let replacement: String? = cleaned.isEmpty ? nil : cleaned
        var i = startIndex
        while i < items.count {
            let cur = items[i].section?.trimmingCharacters(in: .whitespacesAndNewlines)
            if cur != target { break }
            items[i].section = replacement
            i += 1
        }
    }

    /// Clears the section on all contiguous rows starting at `startIndex` that share its section.
    static func clearContiguousSection(
        _ items: inout [EditableIngredient],
        startingAt startIndex: Int
    ) {
        renameContiguousSection(&items, startingAt: startIndex, to: "")
    }

    private func ingredientRow(index: Int, item: EditableIngredient) -> some View {
        let isCurrent = index == activeIndex
        let isInlineEditing = inlineEditingIndex == index
        let isBeingDragged = draggedIngredientID == item.id
        let hasSection = (item.section?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
        let prevSec = index > 0 ? draftIngredients[index - 1].section?.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        let startsSection = hasSection && (index == 0 || item.section?.trimmingCharacters(in: .whitespacesAndNewlines) != prevSec)

        return HStack(spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.tertiary)
                .frame(width: 14)
                .help("Drag to reorder ingredient")

            Button {
                draftIngredients[index].text = FractionFormatter.format(draftIngredients[index].text)
                draftIngredients[index].isConfirmed.toggle()
                if draftIngredients[index].isConfirmed {
                    draftIngredients[index].hasOCRSuspicion = false
                }
            } label: {
                Image(systemName: item.isConfirmed
                      ? "checkmark.circle.fill"
                      : (item.hasOCRSuspicion ? "exclamationmark.circle.fill" : "circle"))
                    .font(.system(size: 18))
                    .foregroundStyle(item.isConfirmed ? Color.green : (item.hasOCRSuspicion ? Color.orange : Color.secondary.opacity(0.6)))
            }
            .buttonStyle(.plain)
            .focusable(false)

            Text("\(index + 1).")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 22, alignment: .trailing)

            if isInlineEditing {
                FilterField(
                    placeholder: "Edit ingredient…",
                    text: ingredientTextBinding(for: index),
                    font: .systemFont(ofSize: 14, weight: .medium),
                    wraps: true,
                    autoFocus: true,
                    focusTrigger: inlineFocusTrigger,
                    onSubmit: {
                        commitInlineEdit(at: index, markVerified: true)
                    },
                    onKey: { key in
                        if key == .escape {
                            commitInlineEdit(at: index, markVerified: false)
                            return true
                        }
                        return false
                    },
                    onEndEditing: {
                        if inlineEditingIndex == index {
                            commitInlineEdit(at: index, markVerified: false)
                        }
                    }
                )
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color(nsColor: .textBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color.accentColor, lineWidth: 1.5)
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(item.text)
                    .font(.system(size: 14, weight: isCurrent ? .semibold : .regular))
                    .foregroundStyle(item.isConfirmed ? .primary : (item.hasOCRSuspicion ? Color.orange : .primary))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if item.hasOCRSuspicion && !item.isConfirmed {
                Text("Review")
                    .font(.system(size: 10, weight: .bold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.orange.opacity(0.18), in: Capsule())
                    .foregroundStyle(.orange)
            }

            if !startsSection && insertingSectionAtIndex != index {
                Button {
                    beginInsertSectionHeader(at: index)
                } label: {
                    Image(systemName: "text.badge.plus")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary.opacity(0.8))
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help("Insert section header above this ingredient")
            }

            if draftIngredients.count > 1 {
                HStack(spacing: 2) {
                    if index > 0 {
                        Button {
                            mergeIngredientWithPrevious(at: index)
                        } label: {
                            Image(systemName: "arrow.turn.left.up")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 18, height: 18)
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .help("Merge (concatenate) this line into the ingredient above")
                    }

                    Button {
                        moveIngredient(from: index, to: index - 1)
                    } label: {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .disabled(index <= 0)
                    .opacity(index <= 0 ? 0.3 : 0.85)
                    .help("Move ingredient up")

                    Button {
                        moveIngredient(from: index, to: index + 1)
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .disabled(index + 1 >= draftIngredients.count)
                    .opacity(index + 1 >= draftIngredients.count ? 0.3 : 0.85)
                    .help("Move ingredient down")
                }
            }

            Button {
                if inlineEditingIndex == index {
                    inlineEditingIndex = nil
                }
                draftIngredients.remove(at: index)
                if activeIndex >= draftIngredients.count {
                    activeIndex = max(0, draftIngredients.count - 1)
                }
            } label: {
                Image(systemName: "trash")
                    .font(.caption)
                    .foregroundStyle(.secondary.opacity(0.7))
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help("Remove ingredient")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isCurrent ? Color.orange.opacity(0.14) : (item.isConfirmed ? Color.green.opacity(0.05) : Color.primary.opacity(0.03)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isCurrent ? Color.orange : (item.hasOCRSuspicion && !item.isConfirmed ? Color.orange.opacity(0.45) : Color.clear), lineWidth: isCurrent ? 1.5 : 1)
        )
        .overlay(alignment: .leading) {
            if hasSection {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.orange.opacity(isCurrent ? 0.9 : 0.45))
                    .frame(width: 3)
                    .padding(.vertical, 5)
                    .padding(.leading, 2)
            }
        }
        .padding(.leading, hasSection ? 8 : 0)
        .opacity(isBeingDragged ? 0.55 : 1.0)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            activeIndex = index
            inlineEditingIndex = index
            inlineFocusTrigger += 1
        }
        .onTapGesture(count: 1) {
            if inlineEditingIndex != index {
                inlineEditingIndex = nil
            }
            activeIndex = index
        }
        .onDrag {
            inlineEditingIndex = nil
            draggedIngredientID = item.id
            return NSItemProvider(object: item.id.uuidString as NSString)
        }
        .onDrop(
            of: [UTType.text],
            delegate: IngredientReorderDropDelegate(
                targetItem: item,
                items: $draftIngredients,
                activeIndex: $activeIndex,
                inlineEditingIndex: $inlineEditingIndex,
                draggedID: $draggedIngredientID
            )
        )
    }

    private func moveIngredient(from sourceIndex: Int, to destinationIndex: Int) {
        guard sourceIndex != destinationIndex,
              sourceIndex >= 0, sourceIndex < draftIngredients.count,
              destinationIndex >= 0, destinationIndex < draftIngredients.count else {
            return
        }
        inlineEditingIndex = nil
        let activeID = (activeIndex >= 0 && activeIndex < draftIngredients.count)
            ? draftIngredients[activeIndex].id
            : nil
        withAnimation(.easeInOut(duration: 0.16)) {
            Self.reorderIngredient(&draftIngredients, from: sourceIndex, to: destinationIndex)
            if let activeID, let updatedActive = draftIngredients.firstIndex(where: { $0.id == activeID }) {
                activeIndex = updatedActive
            }
        }
    }

    /// Reorders `items` in-place by moving the element at `sourceIndex` to `destinationIndex`.
    static func reorderItems<T>(_ items: inout [T], from sourceIndex: Int, to destinationIndex: Int) {
        guard sourceIndex != destinationIndex,
              sourceIndex >= 0, sourceIndex < items.count,
              destinationIndex >= 0, destinationIndex < items.count else {
            return
        }
        let moved = items.remove(at: sourceIndex)
        items.insert(moved, at: destinationIndex)
    }

    private func mergeIngredientWithPrevious(at index: Int) {
        guard index > 0 && index < draftIngredients.count else { return }
        inlineEditingIndex = nil
        withAnimation(.easeInOut(duration: 0.16)) {
            Self.mergeIngredientRow(&draftIngredients, at: index)
            if activeIndex == index {
                activeIndex = index - 1
            } else if activeIndex > index {
                activeIndex -= 1
            }
        }
    }

    /// Concatenates the ingredient at `index` onto the preceding ingredient (`index - 1`) and removes `index`.
    static func mergeIngredientRow(_ items: inout [EditableIngredient], at index: Int) {
        guard index > 0 && index < items.count else { return }
        let prev = items[index - 1].text.trimmingCharacters(in: .whitespacesAndNewlines)
        let curr = items[index].text.trimmingCharacters(in: .whitespacesAndNewlines)
        let combined: String
        if prev.isEmpty {
            combined = curr
        } else if curr.isEmpty {
            combined = prev
        } else if prev.hasSuffix("-") {
            combined = "\(prev)\(curr)"
        } else {
            combined = "\(prev) \(curr)"
        }
        let formatted = FractionFormatter.format(combined)
        items[index - 1].text = formatted
        items[index - 1].hasOCRSuspicion = detectSuspiciousIngredientLine(formatted)
        items.remove(at: index)
    }

    private func commitInlineEdit(at index: Int, markVerified: Bool) {
        guard index >= 0 && index < draftIngredients.count else {
            inlineEditingIndex = nil
            return
        }
        let formatted = FractionFormatter.format(draftIngredients[index].text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        draftIngredients[index].text = formatted
        if markVerified {
            draftIngredients[index].isConfirmed = true
            draftIngredients[index].hasOCRSuspicion = false
        }
        inlineEditingIndex = nil
    }

    // MARK: - Stage 2: Instructions (Cooking Steps) Pane

    private var instructionsVerificationPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !draftInstructions.isEmpty && activeStepIndex >= 0 && activeStepIndex < draftInstructions.count {
                activeStepSpotlight
                Divider()
            }

            HStack(spacing: 12) {
                Text("Check step order, quantities, temperatures (°F/°C), and timers against the source.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    addNewInstructionStep()
                } label: {
                    Label("Add Step", systemImage: "plus")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .focusable(false)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.02))

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(draftInstructions.enumerated()), id: \.element.id) { idx, step in
                            instructionRow(index: idx, step: step)
                                .id(step.id)
                        }
                    }
                    .padding(14)
                }
                .onDrop(of: [UTType.text], isTargeted: nil) { _ in
                    draggedStepID = nil
                    return false
                }
                .onChange(of: activeStepIndex) { _, newIdx in
                    if newIdx >= 0 && newIdx < draftInstructions.count {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            proxy.scrollTo(draftInstructions[newIdx].id, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private func stepTitleBinding(for index: Int) -> Binding<String> {
        Binding(
            get: {
                guard index >= 0 && index < draftInstructions.count else { return "" }
                return draftInstructions[index].title
            },
            set: { newValue in
                guard index >= 0 && index < draftInstructions.count else { return }
                draftInstructions[index].title = newValue
            }
        )
    }

    private func stepTextBinding(for index: Int) -> Binding<String> {
        Binding(
            get: {
                guard index >= 0 && index < draftInstructions.count else { return "" }
                return draftInstructions[index].text
            },
            set: { newValue in
                guard index >= 0 && index < draftInstructions.count else { return }
                if newValue.hasSuffix(" ") {
                    let trimmed = String(newValue.dropLast())
                    let formatted = FractionFormatter.format(trimmed)
                    if formatted != trimmed {
                        draftInstructions[index].text = formatted + " "
                        return
                    }
                }
                draftInstructions[index].text = newValue
            }
        )
    }

    private var activeStepSpotlight: some View {
        let current = draftInstructions[activeStepIndex]
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("COOKING STEP \(activeStepIndex + 1) OF \(draftInstructions.count)")
                    .font(.system(size: 11, weight: .bold))
                    .kerning(0.6)
                    .foregroundStyle(.orange)

                if current.hasOCRSuspicion && !current.isConfirmed {
                    HStack(spacing: 4) {
                        Image(systemName: "exclamationmark.triangle.fill")
                        Text("Check numbers / fractions in this step")
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.orange.opacity(0.14), in: Capsule())
                }

                Spacer()

                HStack(spacing: 6) {
                    Button {
                        if activeStepIndex > 0 {
                            inlineEditingStepIndex = nil
                            activeStepIndex -= 1
                        }
                    } label: {
                        Image(systemName: "chevron.up")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(activeStepIndex <= 0)
                    .focusable(false)

                    Button {
                        if activeStepIndex + 1 < draftInstructions.count {
                            inlineEditingStepIndex = nil
                            activeStepIndex += 1
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(activeStepIndex + 1 >= draftInstructions.count)
                    .focusable(false)
                }
            }

            HStack(spacing: 8) {
                Text("Step Title:")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                FilterField(
                    placeholder: "Optional short step summary (e.g. Simmer the chili)…",
                    text: stepTitleBinding(for: activeStepIndex)
                )
                .font(.system(size: 13, weight: .semibold))

                Button {
                    inlineEditingStepIndex = nil
                    confirmAndAdvanceStep()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle.fill")
                        Text(activeStepIndex + 1 < draftInstructions.count ? "Verify Step & Next" : "Verify Step")
                            .fontWeight(.semibold)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.large)
                .focusable(false)
                .help("Format fractions, mark this cooking step verified, and advance to the next step")
            }

            FilterField(
                placeholder: "Full cooking instruction for Step \(activeStepIndex + 1)…",
                text: stepTextBinding(for: activeStepIndex),
                font: .systemFont(ofSize: 14, weight: .regular),
                wraps: true,
                onSubmit: {
                    inlineEditingStepIndex = nil
                    confirmAndAdvanceStep()
                }
            )
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Color.secondary.opacity(0.28), lineWidth: 1)
            )

            // Quick symbols & fraction helper bar for cooking steps
            HStack(spacing: 6) {
                Text("Insert in Step:")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)

                ForEach(["¼", "⅓", "½", "⅔", "¾", "°F", "°C", "–"], id: \.self) { token in
                    Button {
                        appendTokenToActiveStep(token)
                    } label: {
                        Text(token)
                            .font(.system(size: 12, weight: .semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .help("Append \(token) to step text")
                }

                Spacer()

                Button("Format Fractions in Step") {
                    draftInstructions[activeStepIndex].text = FractionFormatter.format(draftInstructions[activeStepIndex].text)
                    draftInstructions[activeStepIndex].title = FractionFormatter.format(draftInstructions[activeStepIndex].title)
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.plain)
                .foregroundStyle(.orange)
                .focusable(false)
            }
        }
        .padding(14)
        .background(Color.orange.opacity(0.07))
    }

    private func instructionRow(index: Int, step: EditableInstruction) -> some View {
        let isCurrent = index == activeStepIndex
        let isInlineEditing = inlineEditingStepIndex == index
        let isBeingDragged = draggedStepID == step.id

        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.tertiary)
                .frame(width: 14)
                .padding(.top, 5)
                .help("Drag to reorder cooking step")

            Button {
                draftInstructions[index].text = FractionFormatter.format(draftInstructions[index].text)
                draftInstructions[index].title = FractionFormatter.format(draftInstructions[index].title)
                draftInstructions[index].isConfirmed.toggle()
                if draftInstructions[index].isConfirmed {
                    draftInstructions[index].hasOCRSuspicion = false
                }
            } label: {
                Image(systemName: step.isConfirmed
                      ? "checkmark.circle.fill"
                      : (step.hasOCRSuspicion ? "exclamationmark.circle.fill" : "circle"))
                    .font(.system(size: 18))
                    .foregroundStyle(step.isConfirmed ? Color.green : (step.hasOCRSuspicion ? Color.orange : Color.secondary.opacity(0.6)))
            }
            .buttonStyle(.plain)
            .focusable(false)
            .padding(.top, 2)

            Text("\(index + 1).")
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(isCurrent ? Color.orange : .secondary)
                .frame(width: 22, alignment: .trailing)
                .padding(.top, 2)

            if isInlineEditing {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        FilterField(
                            placeholder: "Optional step title…",
                            text: stepTitleBinding(for: index),
                            font: .systemFont(ofSize: 13, weight: .semibold),
                            onSubmit: {
                                inlineStepFocusTrigger += 1
                            },
                            onKey: { key in
                                if key == .escape {
                                    commitInlineStepEdit(at: index, markVerified: false)
                                    return true
                                }
                                return false
                            }
                        )
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .textBackgroundColor)))
                        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.secondary.opacity(0.35), lineWidth: 1))

                        Button("Done") {
                            commitInlineStepEdit(at: index, markVerified: false)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .focusable(false)
                        .help("Finish inline editing (Esc)")
                    }

                    FilterField(
                        placeholder: "Edit step instructions…",
                        text: stepTextBinding(for: index),
                        font: .systemFont(ofSize: 13.5, weight: .regular),
                        wraps: true,
                        autoFocus: true,
                        focusTrigger: inlineStepFocusTrigger,
                        onSubmit: {
                            commitInlineStepEdit(at: index, markVerified: true)
                        },
                        onKey: { key in
                            if key == .escape {
                                commitInlineStepEdit(at: index, markVerified: false)
                                return true
                            }
                            return false
                        }
                    )
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor, lineWidth: 1.5))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    if !step.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(step.title)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.primary)
                    }
                    Text(step.text)
                        .font(.system(size: 13.5, weight: isCurrent ? .medium : .regular))
                        .foregroundStyle(step.isConfirmed ? .primary : (step.hasOCRSuspicion ? Color.orange : .primary))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if step.hasOCRSuspicion && !step.isConfirmed {
                Text("Review")
                    .font(.system(size: 10, weight: .bold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.orange.opacity(0.18), in: Capsule())
                    .foregroundStyle(.orange)
            }

            if draftInstructions.count > 1 {
                HStack(spacing: 2) {
                    if index > 0 {
                        Button {
                            mergeInstructionStepWithPrevious(at: index)
                        } label: {
                            Image(systemName: "arrow.turn.left.up")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 18, height: 18)
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .help("Merge (concatenate) this line into the cooking step above")
                    }

                    Button {
                        moveInstructionStep(from: index, to: index - 1)
                    } label: {
                        Image(systemName: "chevron.up")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .disabled(index <= 0)
                    .opacity(index <= 0 ? 0.3 : 0.85)
                    .help("Move cooking step up")

                    Button {
                        moveInstructionStep(from: index, to: index + 1)
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .disabled(index + 1 >= draftInstructions.count)
                    .opacity(index + 1 >= draftInstructions.count ? 0.3 : 0.85)
                    .help("Move cooking step down")
                }
                .padding(.top, 2)
            }

            Button {
                if inlineEditingStepIndex == index {
                    inlineEditingStepIndex = nil
                }
                draftInstructions.remove(at: index)
                if activeStepIndex >= draftInstructions.count {
                    activeStepIndex = max(0, draftInstructions.count - 1)
                }
            } label: {
                Image(systemName: "trash")
                    .font(.caption)
                    .foregroundStyle(.secondary.opacity(0.7))
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help("Remove cooking step")
            .padding(.top, 2)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isCurrent ? Color.orange.opacity(0.14) : (step.isConfirmed ? Color.green.opacity(0.05) : Color.primary.opacity(0.03)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isCurrent ? Color.orange : (step.hasOCRSuspicion && !step.isConfirmed ? Color.orange.opacity(0.45) : Color.clear), lineWidth: isCurrent ? 1.5 : 1)
        )
        .opacity(isBeingDragged ? 0.55 : 1.0)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            activeStepIndex = index
            inlineEditingStepIndex = index
            inlineStepFocusTrigger += 1
        }
        .onTapGesture(count: 1) {
            if inlineEditingStepIndex != index {
                inlineEditingStepIndex = nil
            }
            activeStepIndex = index
        }
        .onDrag {
            inlineEditingStepIndex = nil
            draggedStepID = step.id
            return NSItemProvider(object: step.id.uuidString as NSString)
        }
        .onDrop(
            of: [UTType.text],
            delegate: InstructionReorderDropDelegate(
                targetItem: step,
                items: $draftInstructions,
                activeIndex: $activeStepIndex,
                inlineEditingIndex: $inlineEditingStepIndex,
                draggedID: $draggedStepID
            )
        )
    }

    private func moveInstructionStep(from sourceIndex: Int, to destinationIndex: Int) {
        guard sourceIndex != destinationIndex,
              sourceIndex >= 0, sourceIndex < draftInstructions.count,
              destinationIndex >= 0, destinationIndex < draftInstructions.count else {
            return
        }
        inlineEditingStepIndex = nil
        let activeID = (activeStepIndex >= 0 && activeStepIndex < draftInstructions.count)
            ? draftInstructions[activeStepIndex].id
            : nil
        withAnimation(.easeInOut(duration: 0.16)) {
            Self.reorderItems(&draftInstructions, from: sourceIndex, to: destinationIndex)
            if let activeID, let updatedActive = draftInstructions.firstIndex(where: { $0.id == activeID }) {
                activeStepIndex = updatedActive
            }
        }
    }

    private func mergeInstructionStepWithPrevious(at index: Int) {
        guard index > 0 && index < draftInstructions.count else { return }
        inlineEditingStepIndex = nil
        withAnimation(.easeInOut(duration: 0.16)) {
            Self.mergeInstructionRow(&draftInstructions, at: index)
            if activeStepIndex == index {
                activeStepIndex = index - 1
            } else if activeStepIndex > index {
                activeStepIndex -= 1
            }
        }
    }

    /// Concatenates the instruction step at `index` onto the preceding step (`index - 1`) and removes `index`.
    static func mergeInstructionRow(_ items: inout [EditableInstruction], at index: Int) {
        guard index > 0 && index < items.count else { return }
        let prev = items[index - 1].text.trimmingCharacters(in: .whitespacesAndNewlines)
        let currTitle = items[index].title.trimmingCharacters(in: .whitespacesAndNewlines)
        let currBody = items[index].text.trimmingCharacters(in: .whitespacesAndNewlines)
        let curr: String
        if !currTitle.isEmpty && !currBody.isEmpty {
            curr = "\(currTitle): \(currBody)"
        } else if !currTitle.isEmpty {
            curr = currTitle
        } else {
            curr = currBody
        }
        let combined: String
        if prev.isEmpty {
            combined = curr
        } else if curr.isEmpty {
            combined = prev
        } else if prev.hasSuffix("-") {
            combined = "\(prev)\(curr)"
        } else {
            combined = "\(prev) \(curr)"
        }
        let formatted = FractionFormatter.format(combined)
        items[index - 1].text = formatted
        items[index - 1].hasOCRSuspicion = detectSuspiciousInstructionLine(formatted)
        items.remove(at: index)
    }

    private func commitInlineStepEdit(at index: Int, markVerified: Bool) {
        guard index >= 0 && index < draftInstructions.count else {
            inlineEditingStepIndex = nil
            return
        }
        draftInstructions[index].text = FractionFormatter.format(draftInstructions[index].text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        draftInstructions[index].title = FractionFormatter.format(draftInstructions[index].title)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if markVerified {
            draftInstructions[index].isConfirmed = true
            draftInstructions[index].hasOCRSuspicion = false
        }
        inlineEditingStepIndex = nil
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 14) {
            Toggle("Update Notes with verified ingredients & steps", isOn: $syncToNotes)
                .toggleStyle(.checkbox)
                .font(.callout)

            Spacer()

            if stage == .ingredients {
                Button("Verify All & Save ✓") {
                    commitVerifiedRecipe()
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .focusable(false)
                .help("Mark both ingredients and steps verified and save immediately")

                if !draftInstructions.isEmpty {
                    Button {
                        advanceFromIngredientsToSteps()
                    } label: {
                        HStack(spacing: 6) {
                            Text("Verify Ingredients & Next: Steps (\(draftInstructions.count))")
                                .fontWeight(.semibold)
                            Image(systemName: "arrow.right")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                    .controlSize(.large)
                    .focusable(false)
                }
            } else {
                Button {
                    inlineEditingStepIndex = nil
                    withAnimation(.easeInOut(duration: 0.18)) {
                        stage = .ingredients
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.left")
                        Text("Back to Ingredients")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .focusable(false)

                Button {
                    commitVerifiedRecipe()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.seal.fill")
                        Text("Verify All & Save Recipe ✓")
                            .fontWeight(.semibold)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .controlSize(.large)
                .focusable(false)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    // MARK: - Zoom, Pan & Arrow-Key Monitor

    private func resetZoomAndPan() {
        zoomScale = 1.0
        pinchBaseZoom = 1.0
        panOffset = .zero
        dragStartOffset = .zero
    }

    private func doubleClickZoom(at clickLocation: CGPoint, in containerSize: CGSize) {
        let maxZoom: CGFloat = 5.0
        if zoomScale >= maxZoom - 0.05 {
            withAnimation(.spring(response: 0.26, dampingFraction: 0.82)) {
                resetZoomAndPan()
            }
            return
        }

        let nextScale: CGFloat
        if zoomScale < 1.8 {
            nextScale = 2.0
        } else if zoomScale < 3.1 {
            nextScale = 3.4
        } else {
            nextScale = maxZoom
        }

        let centerX = containerSize.width * 0.5
        let centerY = containerSize.height * 0.5
        let clickDX = clickLocation.x - centerX
        let clickDY = clickLocation.y - centerY

        let imagePointX = (clickDX - panOffset.width) / max(1.0, zoomScale)
        let imagePointY = (clickDY - panOffset.height) / max(1.0, zoomScale)

        let proposedOffset = CGSize(
            width: -imagePointX * nextScale,
            height: -imagePointY * nextScale
        )

        withAnimation(.spring(response: 0.26, dampingFraction: 0.82)) {
            zoomScale = nextScale
            pinchBaseZoom = nextScale
            panOffset = clampPan(proposedOffset, in: containerSize, scale: nextScale)
            dragStartOffset = panOffset
        }
    }

    private func adjustZoom(by delta: CGFloat) {
        let next = min(5.0, max(1.0, zoomScale + delta))
        withAnimation(.easeInOut(duration: 0.16)) {
            zoomScale = next
            pinchBaseZoom = next
            if next <= 1.01 {
                panOffset = .zero
                dragStartOffset = .zero
            } else {
                let paneSize = CGSize(width: wizardSize.width * 0.46, height: wizardSize.height - 150)
                panOffset = clampPan(panOffset, in: paneSize, scale: next)
                dragStartOffset = panOffset
            }
        }
    }

    private func panImage(dx: CGFloat, dy: CGFloat) {
        let paneSize = CGSize(width: wizardSize.width * 0.46, height: wizardSize.height - 150)
        let effectiveScale: CGFloat
        if zoomScale <= 1.01 {
            effectiveScale = 1.6
            zoomScale = 1.6
            pinchBaseZoom = 1.6
        } else {
            effectiveScale = zoomScale
        }
        withAnimation(.easeOut(duration: 0.12)) {
            panOffset = clampPan(
                CGSize(width: panOffset.width + dx, height: panOffset.height + dy),
                in: paneSize,
                scale: effectiveScale
            )
            dragStartOffset = panOffset
        }
    }

    private func clampPan(_ proposed: CGSize, in containerSize: CGSize, scale: CGFloat) -> CGSize {
        guard scale > 1.0 else { return .zero }
        let maxX = max(40, (containerSize.width * (scale - 1.0)) * 0.58)
        let maxY = max(40, (containerSize.height * (scale - 1.0)) * 0.58)
        return CGSize(
            width: min(maxX, max(-maxX, proposed.width)),
            height: min(maxY, max(-maxY, proposed.height))
        )
    }

    private func installKeyboardMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let isEditingText: Bool = MainActor.assumeIsolated {
                guard let responder = NSApp.keyWindow?.firstResponder else { return false }
                return responder is NSTextView || responder is NSTextField
            }
            if isEditingText {
                if event.keyCode == 53 {
                    MainActor.assumeIsolated {
                        inlineEditingIndex = nil
                        inlineEditingStepIndex = nil
                        _ = NSApp.keyWindow?.makeFirstResponder(nil)
                    }
                    return nil
                }
                return event
            }

            let step: CGFloat = event.modifierFlags.contains(.shift) ? 130 : 65
            switch event.keyCode {
            case 123: // Left arrow
                MainActor.assumeIsolated { panImage(dx: step, dy: 0) }
                return nil
            case 124: // Right arrow
                MainActor.assumeIsolated { panImage(dx: -step, dy: 0) }
                return nil
            case 126: // Up arrow
                MainActor.assumeIsolated { panImage(dx: 0, dy: step) }
                return nil
            case 125: // Down arrow
                MainActor.assumeIsolated { panImage(dx: 0, dy: -step) }
                return nil
            case 24, 69: // '+' / '='
                MainActor.assumeIsolated { adjustZoom(by: 0.35) }
                return nil
            case 27, 78: // '-'
                MainActor.assumeIsolated { adjustZoom(by: -0.35) }
                return nil
            case 29, 82: // '0'
                MainActor.assumeIsolated {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
                        resetZoomAndPan()
                    }
                }
                return nil
            case 53: // Escape
                MainActor.assumeIsolated { dismiss() }
                return nil
            default:
                return event
            }
        }
    }

    private func removeKeyboardMonitor() {
        if let m = keyMonitor {
            NSEvent.removeMonitor(m)
            keyMonitor = nil
        }
    }

    // MARK: - Actions & Heuristics

    private func confirmAndAdvanceIngredient() {
        guard activeIndex >= 0 && activeIndex < draftIngredients.count else { return }
        let formatted = FractionFormatter.format(draftIngredients[activeIndex].text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        draftIngredients[activeIndex].text = formatted
        draftIngredients[activeIndex].isConfirmed = true
        draftIngredients[activeIndex].hasOCRSuspicion = false

        if let nextUnconfirmed = draftIngredients.indices.first(where: { $0 > activeIndex && !draftIngredients[$0].isConfirmed }) {
            activeIndex = nextUnconfirmed
        } else if let anyUnconfirmed = draftIngredients.indices.first(where: { !draftIngredients[$0].isConfirmed }) {
            activeIndex = anyUnconfirmed
        } else if activeIndex + 1 < draftIngredients.count {
            activeIndex += 1
        }
    }

    private func confirmAndAdvanceStep() {
        guard activeStepIndex >= 0 && activeStepIndex < draftInstructions.count else { return }
        draftInstructions[activeStepIndex].text = FractionFormatter.format(draftInstructions[activeStepIndex].text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        draftInstructions[activeStepIndex].title = FractionFormatter.format(draftInstructions[activeStepIndex].title)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        draftInstructions[activeStepIndex].isConfirmed = true
        draftInstructions[activeStepIndex].hasOCRSuspicion = false

        if let nextUnconfirmed = draftInstructions.indices.first(where: { $0 > activeStepIndex && !draftInstructions[$0].isConfirmed }) {
            activeStepIndex = nextUnconfirmed
        } else if let anyUnconfirmed = draftInstructions.indices.first(where: { !draftInstructions[$0].isConfirmed }) {
            activeStepIndex = anyUnconfirmed
        } else if activeStepIndex + 1 < draftInstructions.count {
            activeStepIndex += 1
        }
    }

    private func advanceFromIngredientsToSteps() {
        inlineEditingIndex = nil
        for idx in draftIngredients.indices {
            draftIngredients[idx].text = FractionFormatter.format(draftIngredients[idx].text)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            draftIngredients[idx].isConfirmed = true
            draftIngredients[idx].hasOCRSuspicion = false
        }
        withAnimation(.easeInOut(duration: 0.22)) {
            stage = .instructions
        }
    }

    private func formatAllFractions() {
        for idx in draftIngredients.indices {
            draftIngredients[idx].text = FractionFormatter.format(draftIngredients[idx].text)
        }
        for idx in draftInstructions.indices {
            draftInstructions[idx].text = FractionFormatter.format(draftInstructions[idx].text)
            draftInstructions[idx].title = FractionFormatter.format(draftInstructions[idx].title)
        }
        draftYield = FractionFormatter.format(draftYield)
    }

    private func insertOrReplaceLeadingQuantity(with fraction: String) {
        guard activeIndex >= 0 && activeIndex < draftIngredients.count else { return }
        let current = draftIngredients[activeIndex].text.trimmingCharacters(in: .whitespaces)
        let leadingQtyPattern = #"^(?:(?:\d+\s+)?[½⅓⅔¼¾⅛⅜⅝⅞]|\d+\s+\d+/\d+|\d+/\d+|\d+(?:\.\d+)?)\s+"#
        if let range = current.range(of: leadingQtyPattern, options: .regularExpression) {
            var updated = current
            updated.replaceSubrange(range, with: "\(fraction) ")
            draftIngredients[activeIndex].text = updated
        } else {
            draftIngredients[activeIndex].text = "\(fraction) \(current)"
        }
    }

    private func appendTokenToActiveStep(_ token: String) {
        guard activeStepIndex >= 0 && activeStepIndex < draftInstructions.count else { return }
        let cur = draftInstructions[activeStepIndex].text
        if cur.isEmpty || cur.hasSuffix(" ") {
            draftInstructions[activeStepIndex].text += token
        } else {
            draftInstructions[activeStepIndex].text += " \(token)"
        }
    }

    private func addNewIngredient() {
        let inheritedSection: String? = (activeIndex >= 0 && activeIndex < draftIngredients.count)
            ? draftIngredients[activeIndex].section
            : draftIngredients.last?.section
        let newIng = EditableIngredient(text: "", section: inheritedSection, isConfirmed: false, hasOCRSuspicion: false)
        draftIngredients.append(newIng)
        activeIndex = draftIngredients.count - 1
        inlineEditingIndex = activeIndex
        inlineFocusTrigger += 1
    }

    private func addNewInstructionStep() {
        let newStep = EditableInstruction(title: "", text: "", section: nil, isConfirmed: false, hasOCRSuspicion: false)
        draftInstructions.append(newStep)
        activeStepIndex = draftInstructions.count - 1
        inlineEditingStepIndex = activeStepIndex
        inlineStepFocusTrigger += 1
    }

    private func commitVerifiedRecipe() {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]

        let cleanIngredients: [RecipeIngredient] = draftIngredients.compactMap { row in
            let formatted = FractionFormatter.format(row.text).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !formatted.isEmpty else { return nil }
            let trimmedSec = row.section?.trimmingCharacters(in: .whitespacesAndNewlines)
            return RecipeIngredient(text: formatted, section: (trimmedSec?.isEmpty == false) ? trimmedSec : nil)
        }
        let cleanInstructions: [RecipeInstruction] = draftInstructions.enumerated().compactMap { idx, row in
            let formattedText = FractionFormatter.format(row.text).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !formattedText.isEmpty else { return nil }
            let formattedTitle = FractionFormatter.format(row.title).trimmingCharacters(in: .whitespacesAndNewlines)
            return RecipeInstruction(
                stepNumber: idx + 1,
                title: formattedTitle.isEmpty ? nil : formattedTitle,
                text: formattedText,
                section: row.section
            )
        }

        var updated = initialRecipe
        updated.title = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? initialRecipe.title : draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.yield = draftYield.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : FractionFormatter.format(draftYield.trimmingCharacters(in: .whitespacesAndNewlines))
        updated.prepTime = draftPrepTime.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : draftPrepTime.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.cookTime = draftCookTime.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : draftCookTime.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.totalTime = draftTotalTime.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : draftTotalTime.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.ingredients = cleanIngredients
        updated.instructions = cleanInstructions
        updated.verifiedAt = formatter.string(from: Date())

        onSaveVerified(updated, syncToNotes)
        dismiss()
    }

    /// Flags ingredient lines that likely suffered from OCR fraction corruption or lack a quantity.
    static func detectSuspiciousIngredientLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        let lower = trimmed.lowercased()

        // 1. Classic OCR fraction misreads: "%", "1/%", "V2", "34 cup", "12 tsp", "14 cup"
        if trimmed.contains("%") || lower.contains("v2 ") || lower.contains("v4 ") {
            return true
        }
        if trimmed.range(of: #"^(?:12|14|34|13|23)\s+(?:cups?|tbsp|tablespoons?|tsp|teaspoons?)\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return true
        }
        // 2. Spelled-out fraction words still unformatted
        if trimmed.range(of: #"\b(?:half|quarter|fourth|third|eighth)s?\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return true
        }
        // 3. Singular "teaspoon" / "tablespoon" / "cup" preceded by "2", "3", "4" (common when OCR drops "/" in "1/2 teaspoon" -> "2 teaspoon")
        if trimmed.range(of: #"^[2348]\s+(?:teaspoon|tablespoon|cup)\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return true
        }
        // 4. Starts directly with a unit ("cups broth", "tablespoons oil") with missing leading number
        if trimmed.range(of: #"^(?:cups?|tbsp\.?|tablespoons?|tsp\.?|teaspoons?|oz\.?|ounces?|lbs?\.?|pounds?|cans?|slices?|cloves?)\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return true
        }
        return false
    }

    /// Flags cooking step instructions that contain OCR fraction glitches, unformatted fractions, or suspiciously truncated text.
    static func detectSuspiciousInstructionLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count < 10 { return true }
        let lower = trimmed.lowercased()

        // 1. OCR fraction corruption inside step text ("1/% tsp", "V2 cup", "12 teaspoon")
        if trimmed.contains("%") || lower.contains("v2 ") || lower.contains("v4 ") {
            return true
        }
        if trimmed.range(of: #"\b(?:12|14|34|13|23|[2348])\s+(?:teaspoon|tablespoon|cup)\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return true
        }
        // 2. Unformatted ASCII slash fractions ("1/2", "1/4") or spelled-out fractions ("one-quarter")
        if FractionFormatter.format(trimmed) != trimmed {
            return true
        }
        return false
    }
}

// MARK: - Drag-to-Reorder Drop Delegates

private struct IngredientReorderDropDelegate: DropDelegate {
    let targetItem: IngredientVerificationWizardView.EditableIngredient
    @Binding var items: [IngredientVerificationWizardView.EditableIngredient]
    @Binding var activeIndex: Int
    @Binding var inlineEditingIndex: Int?
    @Binding var draggedID: UUID?

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func dropEntered(info: DropInfo) {
        guard let draggedID, draggedID != targetItem.id else { return }
        guard let fromIndex = items.firstIndex(where: { $0.id == draggedID }),
              let toIndex = items.firstIndex(where: { $0.id == targetItem.id }),
              fromIndex != toIndex else {
            return
        }
        let activeID = (activeIndex >= 0 && activeIndex < items.count)
            ? items[activeIndex].id
            : nil
        inlineEditingIndex = nil
        withAnimation(.easeInOut(duration: 0.14)) {
            IngredientVerificationWizardView.reorderIngredient(&items, from: fromIndex, to: toIndex)
            if let activeID, let newActive = items.firstIndex(where: { $0.id == activeID }) {
                activeIndex = newActive
            }
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        draggedID = nil
        return true
    }
}

private struct InstructionReorderDropDelegate: DropDelegate {
    let targetItem: IngredientVerificationWizardView.EditableInstruction
    @Binding var items: [IngredientVerificationWizardView.EditableInstruction]
    @Binding var activeIndex: Int
    @Binding var inlineEditingIndex: Int?
    @Binding var draggedID: UUID?

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func dropEntered(info: DropInfo) {
        guard let draggedID, draggedID != targetItem.id else { return }
        guard let fromIndex = items.firstIndex(where: { $0.id == draggedID }),
              let toIndex = items.firstIndex(where: { $0.id == targetItem.id }),
              fromIndex != toIndex else {
            return
        }
        let activeID = (activeIndex >= 0 && activeIndex < items.count)
            ? items[activeIndex].id
            : nil
        inlineEditingIndex = nil
        withAnimation(.easeInOut(duration: 0.14)) {
            IngredientVerificationWizardView.reorderItems(&items, from: fromIndex, to: toIndex)
            if let activeID, let newActive = items.firstIndex(where: { $0.id == activeID }) {
                activeIndex = newActive
            }
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        draggedID = nil
        return true
    }
}
