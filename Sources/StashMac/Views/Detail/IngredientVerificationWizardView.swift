import SwiftUI
import AppKit

/// Interactive side-by-side Recipe Ingredient Verification Wizard.
/// Lets the user inspect the original recipe scan/photos (or raw OCR text) on the left while
/// stepping through or editing every ingredient on the right, with one-click fraction pills
/// (`¼`, `⅓`, `½`, `⅔`, `¾`, `⅛`), automatic fraction normalization, and a "Mark Verified ✓" commit.
struct IngredientVerificationWizardView: View {
    @Environment(\.dismiss) private var dismiss

    let item: StashItem
    let initialRecipe: RecipeData
    var onSaveVerified: (_ updatedRecipe: RecipeData, _ syncToNotes: Bool) -> Void

    struct EditableIngredient: Identifiable, Equatable {
        let id = UUID()
        var text: String
        var section: String?
        var isConfirmed: Bool
        var hasOCRSuspicion: Bool
    }

    @State private var draftTitle: String
    @State private var draftYield: String
    @State private var draftPrepTime: String
    @State private var draftCookTime: String
    @State private var draftIngredients: [EditableIngredient]
    @State private var activeIndex: Int = 0
    @State private var inlineEditingIndex: Int? = nil
    @State private var inlineFocusTrigger: Int = 0
    @State private var selectedPhotoIndex: Int = 0
    @State private var zoomScale: CGFloat = 1.0
    @State private var pinchBaseZoom: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var dragStartOffset: CGSize = .zero
    @State private var isDraggingImage: Bool = false
    @State private var keyMonitor: Any? = nil
    @State private var showRawTextTab: Bool = false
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

        let initialRows: [EditableIngredient] = recipe.ingredients.map { ing in
            let formatted = FractionFormatter.format(ing.text)
            let suspicious = Self.detectSuspiciousIngredientLine(ing.text) || (formatted != ing.text)
            return EditableIngredient(
                text: formatted,
                section: ing.section,
                isConfirmed: recipe.isVerified && !suspicious,
                hasOCRSuspicion: suspicious
            )
        }
        self._draftIngredients = State(initialValue: initialRows)

        // Default to the first suspicious row if any exist, otherwise row 0
        let firstSuspicious = initialRows.firstIndex(where: { $0.hasOCRSuspicion }) ?? 0
        self._activeIndex = State(initialValue: firstSuspicious)
    }

    /// Resolves all image URLs attached to `item` (primary + attached files).
    /// When an item has multiple photos (e.g., cover dish photo + attached recipe page),
    /// defaults to the last attached photo if the primary is a cover thumbnail.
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

    private var confirmedCount: Int {
        draftIngredients.filter(\.isConfirmed).count
    }

    private var suspiciousCount: Int {
        draftIngredients.filter { $0.hasOCRSuspicion && !$0.isConfirmed }.count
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
            // If there are 2+ photos (e.g., cover dish photo + recipe scan page),
            // start on Photo #2 (the recipe text page) for immediate ingredient comparison.
            if photoURLs.count >= 2 {
                selectedPhotoIndex = 1
            } else if photoURLs.isEmpty {
                showRawTextTab = true
            }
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

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 12) {
            Image(systemName: confirmedCount == draftIngredients.count && !draftIngredients.isEmpty
                  ? "checkmark.seal.fill"
                  : "checklist.checked")
                .font(.system(size: 26))
                .foregroundStyle(confirmedCount == draftIngredients.count ? Color.green : Color.orange)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("Verify Recipe Ingredients")
                        .font(.system(size: 18, weight: .bold))

                    statusBadge
                }
                Text("Pinch or use +/- to zoom scan, drag or use arrow keys to pan. Double-click any ingredient row to edit inline.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                formatAllFractions()
            } label: {
                Label("Auto-Format Fractions", systemImage: "wand.and.stars")
                    .font(.system(size: 12, weight: .semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .focusable(false)
            .help("Convert all spelled-out numbers, slash fractions (1/4), and OCR glitches (1/%) to clean Unicode fractions (¼, ½, ¾)")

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

    @ViewBuilder
    private var statusBadge: some View {
        if confirmedCount == draftIngredients.count && !draftIngredients.isEmpty {
            HStack(spacing: 4) {
                Image(systemName: "checkmark.seal.fill")
                Text("All \(draftIngredients.count) Verified")
            }
            .font(.system(size: 11, weight: .bold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.green.opacity(0.18), in: Capsule())
            .foregroundStyle(.green)
        } else if suspiciousCount > 0 {
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill")
                Text("\(suspiciousCount) Flagged for Review · \(confirmedCount)/\(draftIngredients.count) Checked")
            }
            .font(.system(size: 11, weight: .bold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.orange.opacity(0.18), in: Capsule())
            .foregroundStyle(.orange)
        } else {
            Text("\(confirmedCount) of \(draftIngredients.count) Checked")
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.secondary.opacity(0.15), in: Capsule())
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Left Reference Pane (Source Photo + OCR Text)

    private var leftReferencePane: some View {
        let urls = photoURLs
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Source Reference")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                if !urls.isEmpty {
                    Picker("", selection: $showRawTextTab) {
                        Text("Scan / Photo (\(urls.count))").tag(false)
                        Text("OCR / Notes Text").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 240)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color.primary.opacity(0.02))

            Divider()

            if !showRawTextTab && !urls.isEmpty {
                let safeIdx = min(max(0, selectedPhotoIndex), urls.count - 1)
                let currentURL = urls[safeIdx]

                VStack(spacing: 0) {
                    // Pinch-to-zoom & drag/arrow-key-to-pan interactive photo canvas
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
                            // Step zoom centered on the clicked point up to max (5.0x), then reset to 1.0x
                            NSApp.keyWindow?.makeFirstResponder(nil)
                            doubleClickZoom(at: location, in: geo.size)
                        }
                        .onTapGesture(count: 1) {
                            // Clicking the image resigns any active text field so arrow keys immediately pan the photo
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
                            Text("Pinch to zoom · Drag or ←↑↓→ to pan")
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
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if let extracted = item.extractedText, !extracted.isEmpty {
                            Text("EXTRACTED OCR TEXT")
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
                            Text("No OCR transcript or notes on this item.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(16)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: - Right Verification Pane (Step-by-step Spotlight + Editable List)

    private var rightVerificationPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Active Ingredient Spotlight Card (wizard step-by-step inspector)
            if !draftIngredients.isEmpty && activeIndex >= 0 && activeIndex < draftIngredients.count {
                activeIngredientSpotlight
                Divider()
            }

            // Metadata quick fields (Servings / Prep / Cook)
            HStack(spacing: 12) {
                HStack(spacing: 4) {
                    Text("Servings:")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    FilterField(placeholder: "e.g. 4 to 6", text: $draftYield)
                        .frame(width: 110)
                }
                HStack(spacing: 4) {
                    Text("Prep:")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    FilterField(placeholder: "e.g. 15m", text: $draftPrepTime)
                        .frame(width: 85)
                }
                HStack(spacing: 4) {
                    Text("Cook:")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    FilterField(placeholder: "e.g. 30m", text: $draftCookTime)
                        .frame(width: 85)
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

            // Full checklist of ingredients
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(draftIngredients.enumerated()), id: \.element.id) { idx, ing in
                            ingredientRow(index: idx, item: ing)
                                .id(ing.id)
                        }
                    }
                    .padding(14)
                }
                .onChange(of: activeIndex) { _, newIdx in
                    if newIdx >= 0 && newIdx < draftIngredients.count {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            proxy.scrollTo(draftIngredients[newIdx].id, anchor: .center)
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
                // Live-format when trailing space is typed after a spelled-out or slash fraction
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
                        Text("Check quantity / fraction against scan")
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

            HStack(spacing: 8) {
                FilterField(
                    placeholder: "Ingredient quantity, unit, and name…",
                    text: ingredientTextBinding(for: activeIndex),
                    onSubmit: {
                        inlineEditingIndex = nil
                        confirmAndAdvance()
                    }
                )
                .font(.system(size: 15, weight: .medium))

                Button {
                    inlineEditingIndex = nil
                    confirmAndAdvance()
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
        }
        .padding(14)
        .background(Color.orange.opacity(0.07))
    }

    private func ingredientRow(index: Int, item: EditableIngredient) -> some View {
        let isCurrent = index == activeIndex
        let isInlineEditing = inlineEditingIndex == index

        return HStack(spacing: 10) {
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

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 14) {
            Toggle("Update Notes with verified ingredient list", isOn: $syncToNotes)
                .toggleStyle(.checkbox)
                .font(.callout)

            Spacer()

            Button("Verify All & Save ✓") {
                commitVerifiedRecipe()
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .controlSize(.large)
            .focusable(false)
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

        // Keep the clicked image point anchored under the cursor while zooming in,
        // and shift smoothly toward the center of the viewport so the target region is easy to read.
        let centerX = containerSize.width * 0.5
        let centerY = containerSize.height * 0.5
        let clickDX = clickLocation.x - centerX
        let clickDY = clickLocation.y - centerY

        // Unscaled offset of the clicked point relative to the image center:
        let imagePointX = (clickDX - panOffset.width) / max(1.0, zoomScale)
        let imagePointY = (clickDY - panOffset.height) / max(1.0, zoomScale)

        // Center the clicked image point in the viewport at `nextScale`:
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
        // If at 1.0x zoom and user presses an arrow key to pan, auto-bump to 1.6x so panning is immediately useful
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
                if event.keyCode == 53 { // Escape resigns first responder from text input so arrow keys can pan
                    MainActor.assumeIsolated {
                        inlineEditingIndex = nil
                        _ = NSApp.keyWindow?.makeFirstResponder(nil)
                    }
                    return nil
                }
                return event
            }

            let step: CGFloat = event.modifierFlags.contains(.shift) ? 130 : 65
            switch event.keyCode {
            case 123: // Left arrow -> pan image left (move viewport left / offset right)
                MainActor.assumeIsolated { panImage(dx: step, dy: 0) }
                return nil
            case 124: // Right arrow -> pan image right
                MainActor.assumeIsolated { panImage(dx: -step, dy: 0) }
                return nil
            case 126: // Up arrow -> pan image up
                MainActor.assumeIsolated { panImage(dx: 0, dy: step) }
                return nil
            case 125: // Down arrow -> pan image down
                MainActor.assumeIsolated { panImage(dx: 0, dy: -step) }
                return nil
            case 24, 69: // '+' / '=' -> zoom in
                MainActor.assumeIsolated { adjustZoom(by: 0.35) }
                return nil
            case 27, 78: // '-' -> zoom out
                MainActor.assumeIsolated { adjustZoom(by: -0.35) }
                return nil
            case 29, 82: // '0' -> reset zoom & pan
                MainActor.assumeIsolated {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
                        resetZoomAndPan()
                    }
                }
                return nil
            case 53: // Escape -> close wizard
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

    private func confirmAndAdvance() {
        guard activeIndex >= 0 && activeIndex < draftIngredients.count else { return }
        let formatted = FractionFormatter.format(draftIngredients[activeIndex].text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        draftIngredients[activeIndex].text = formatted
        draftIngredients[activeIndex].isConfirmed = true
        draftIngredients[activeIndex].hasOCRSuspicion = false

        // Advance to next unconfirmed ingredient, or next index
        if let nextUnconfirmed = draftIngredients.indices.first(where: { $0 > activeIndex && !draftIngredients[$0].isConfirmed }) {
            activeIndex = nextUnconfirmed
        } else if let anyUnconfirmed = draftIngredients.indices.first(where: { !draftIngredients[$0].isConfirmed }) {
            activeIndex = anyUnconfirmed
        } else if activeIndex + 1 < draftIngredients.count {
            activeIndex += 1
        }
    }

    private func formatAllFractions() {
        for idx in draftIngredients.indices {
            draftIngredients[idx].text = FractionFormatter.format(draftIngredients[idx].text)
        }
        draftYield = FractionFormatter.format(draftYield)
    }

    private func insertOrReplaceLeadingQuantity(with fraction: String) {
        guard activeIndex >= 0 && activeIndex < draftIngredients.count else { return }
        let current = draftIngredients[activeIndex].text.trimmingCharacters(in: .whitespaces)
        // Replace leading number/fraction before unit or noun if one exists, otherwise prepend
        let leadingQtyPattern = #"^(?:(?:\d+\s+)?[½⅓⅔¼¾⅛⅜⅝⅞]|\d+\s+\d+/\d+|\d+/\d+|\d+(?:\.\d+)?)\s+"#
        if let range = current.range(of: leadingQtyPattern, options: .regularExpression) {
            var updated = current
            updated.replaceSubrange(range, with: "\(fraction) ")
            draftIngredients[activeIndex].text = updated
        } else {
            draftIngredients[activeIndex].text = "\(fraction) \(current)"
        }
    }

    private func addNewIngredient() {
        let newIng = EditableIngredient(text: "", section: nil, isConfirmed: false, hasOCRSuspicion: false)
        draftIngredients.append(newIng)
        activeIndex = draftIngredients.count - 1
        inlineEditingIndex = activeIndex
        inlineFocusTrigger += 1
    }

    private func commitVerifiedRecipe() {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]

        let cleanIngredients: [RecipeIngredient] = draftIngredients.compactMap { row in
            let formatted = FractionFormatter.format(row.text).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !formatted.isEmpty else { return nil }
            return RecipeIngredient(text: formatted, section: row.section)
        }
        let cleanInstructions: [RecipeInstruction] = initialRecipe.instructions.map { step in
            var copy = step
            copy.text = FractionFormatter.format(step.text)
            return copy
        }

        var updated = initialRecipe
        updated.title = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? initialRecipe.title : draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.yield = draftYield.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : FractionFormatter.format(draftYield.trimmingCharacters(in: .whitespacesAndNewlines))
        updated.prepTime = draftPrepTime.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : draftPrepTime.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.cookTime = draftCookTime.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : draftCookTime.trimmingCharacters(in: .whitespacesAndNewlines)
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
}
