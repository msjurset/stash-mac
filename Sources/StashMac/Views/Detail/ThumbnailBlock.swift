import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 128pt thumbnail square + Finder-style overlay action menu and
/// drop target. The "Thumbnail" section title is intentionally
/// dropped — when an image is showing it labels itself, and when
/// none exists the type-icon placeholder makes the affordance clear.
///
/// Optional `onPlay` overlays a play-button when set (used by
/// video-file tap-to-play).
struct ThumbnailTile: View {
    let item: StashItem
    @Binding var importDialogPresented: Bool
    var onEditCrop: ((NSImage) -> Void)? = nil
    var onPlay: (() -> Void)? = nil
    @Environment(StashStore.self) private var store

    /// Loaded thumbnail image. Reset whenever the item or its
    /// thumbnailPath changes so the .task below reloads. Decoded
    /// off-thread to keep navigation responsive — previously we
    /// loaded inline in body via NSImage(contentsOf:), which
    /// stalled the main thread for the duration of the file read +
    /// image decode on every selection change. With many items
    /// (and especially with larger og:image thumbnails) the
    /// cumulative effect read as the sidebar going "disabled"
    /// because the runloop was busy.
    @State private var loadedThumb: NSImage?
    @State private var isHoveringImage = false
    @State private var anchorBox = PreviewAnchorBox()

    private var canOpenPreview: Bool {
        loadedThumb != nil && onPlay == nil && item.thumbnailPath != nil
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            base
                .background(PreviewScreenFrameAnchor(box: anchorBox))
                .contentShape(RoundedRectangle(cornerRadius: 6))
                .onTapGesture {
                    guard canOpenPreview,
                          let rel = item.thumbnailPath,
                          let url = FilePathResolver.resolveRelative(rel) else { return }
                    ImagePreviewPresenter.present(
                        urls: [url],
                        initialIndex: 0,
                        sourceRect: anchorBox.screenRect()
                    )
                }
                .onHover { hovering in
                    guard canOpenPreview else {
                        if isHoveringImage {
                            isHoveringImage = false
                            NSCursor.pop()
                        }
                        return
                    }
                    if hovering && !isHoveringImage {
                        isHoveringImage = true
                        NSCursor.pointingHand.push()
                    } else if !hovering && isHoveringImage {
                        isHoveringImage = false
                        NSCursor.pop()
                    }
                }
                .onDisappear {
                    if isHoveringImage {
                        isHoveringImage = false
                        NSCursor.pop()
                    }
                }
            if let onPlay {
                Button(action: onPlay) {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(.white, .black.opacity(0.55))
                        .symbolRenderingMode(.palette)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .help("Play video")
            }
            actionsButton
                .padding(6)
        }
        .frame(width: 128, height: 128)
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(.quaternary, lineWidth: 1)
        )
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            store.setThumbnail(itemID: item.id, fileURL: url)
            return true
        }
        .help(canOpenPreview ? "Click to open in viewer · Drop an image to replace" : (item.thumbnailPath != nil ? "Drop an image to replace" : "Drop an image to set"))
        // Keyed on (id, thumbnailPath) — re-runs both when the user
        // navigates to a different item and when the same item's
        // thumbnail is regenerated/cleared/imported. The id-only
        // key would miss thumbnail mutations on the focused item.
        .task(id: thumbnailIdentity) {
            await loadThumbnail()
        }
    }

    /// Identity used by .task(id:) — combines the item id, thumbnail path,
    /// and per-item thumbnail revision so overwriting a thumbnail in place
    /// (same relative path) immediately triggers a fresh reload.
    private var thumbnailIdentity: String {
        let rev = store.thumbnailVersions[item.id] ?? 0
        return "\(item.id)|\(item.thumbnailPath ?? "")|\(rev)"
    }

    @ViewBuilder
    private var base: some View {
        ZStack {
            if let thumb = loadedThumb {
                Image(nsImage: thumb)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 128, height: 128)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                TypeStyledPlaceholder(item: item)
                    .frame(width: 128, height: 128)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            
            if store.generatingThumbnailIDs.contains(item.id) {
                Color.black.opacity(0.4)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                ProgressView()
            }
        }
    }

    /// Resolve the thumbnail path and load via the shared cache.
    /// Cache hits return synchronously; misses decode off-thread.
    /// Either way, the state set is dropped if the user has
    /// navigated to a different item mid-load.
    private func loadThumbnail() async {
        guard let rel = item.thumbnailPath,
              let url = FilePathResolver.resolveRelative(rel) else {
            loadedThumb = nil
            return
        }
        let path = url.path
        if let cached = ThumbnailCache.shared.image(forPath: path) {
            loadedThumb = cached
            return
        }
        let capturedID = item.id
        let img = await ThumbnailCache.shared.loadAsync(path: path)
        guard capturedID == item.id else { return }
        loadedThumb = img
    }

    private var actionsButton: some View {
        Menu {
            if canGenerate {
                Button(item.thumbnailPath == nil ? "Generate" : "Regenerate") {
                    store.generateThumbnail(for: item)
                }
            }
            if canImport {
                Button(item.thumbnailPath == nil ? "Choose from Page…" : "Choose from Page…") {
                    importDialogPresented = true
                }
            }
            if let thumb = loadedThumb, let onEditCrop {
                Button("Edit / Crop…") {
                    onEditCrop(thumb)
                }
            }
            Button("Use file…") {
                chooseLocalFile()
            }
            if item.thumbnailPath != nil {
                Divider()
                Button("Clear", role: .destructive) {
                    store.clearThumbnail(itemID: item.id)
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle.fill")
                .font(.system(size: 18))
                .foregroundStyle(.white, .black.opacity(0.55))
                .symbolRenderingMode(.palette)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Thumbnail actions")
    }

    private var canGenerate: Bool {
        switch item.type {
        case .image, .file, .audio: return true
        case .url, .snippet, .email: return false
        }
    }

    private var canImport: Bool { item.type == .url }

    private func chooseLocalFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK, let url = panel.url {
            store.setThumbnail(itemID: item.id, fileURL: url)
        }
    }
}

/// Interactive visual image picker backing "Choose from Page…".
/// Fetches the page URL, extracts all candidate images (JSON-LD Recipe/Article,
/// OpenGraph, and `<img>` elements), renders a live preview grid with pixel
/// dimensions, and lets the user either apply the chosen image directly or
/// crop/rotate it first.
struct ThumbnailImportSheet: View {
    let item: StashItem
    let onSelectFile: (URL) -> Void
    let onSelectImageForCrop: (NSImage) -> Void
    let onFallbackImportURL: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var sourceURL: String
    @State private var candidates: [PageImageCandidate] = []
    @State private var loadedImages: [URL: PageImageExtractor.DecodedImage] = [:]
    @State private var failedURLs: Set<URL> = []
    @State private var showAllImages: Bool = false
    @State private var selectedURL: URL? = nil
    @State private var isLoadingPage: Bool = false
    @State private var isLoadingPreviews: Bool = false
    @State private var loadTask: Task<Void, Never>? = nil
    @State private var errorMessage: String? = nil

    private let columns = [
        GridItem(.adaptive(minimum: 136, maximum: 170), spacing: 12)
    ]

    init(
        item: StashItem,
        onSelectFile: @escaping (URL) -> Void,
        onSelectImageForCrop: @escaping (NSImage) -> Void,
        onFallbackImportURL: @escaping (String) -> Void
    ) {
        self.item = item
        self.onSelectFile = onSelectFile
        self.onSelectImageForCrop = onSelectImageForCrop
        self.onFallbackImportURL = onFallbackImportURL
        _sourceURL = State(initialValue: item.url ?? "")
    }

    private func isFilteredChrome(_ candidate: PageImageCandidate) -> Bool {
        if candidate.source == .direct { return false }
        if candidate.isLikelyChrome { return true }
        if let decoded = loadedImages[candidate.url], decoded.isLikelyChromeGeometry {
            return true
        }
        return false
    }

    private var nonFailedCandidates: [PageImageCandidate] {
        candidates.filter { !failedURLs.contains($0.url) }
    }

    private var visibleCandidates: [PageImageCandidate] {
        if showAllImages {
            return nonFailedCandidates
        }
        return nonFailedCandidates.filter { !isFilteredChrome($0) }
    }

    private var hiddenChromeCount: Int {
        nonFailedCandidates.filter { isFilteredChrome($0) }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "photo.on.rectangle.angled")
                    .foregroundStyle(.orange)
                    .font(.headline)
                Text("Choose Thumbnail from Page")
                    .font(.headline)
                Spacer()
                if isLoadingPreviews {
                    HStack(spacing: 5) {
                        ProgressView()
                            .controlSize(.mini)
                        let visibleLoaded = visibleCandidates.filter { loadedImages[$0.url] != nil }.count
                        Text("\(visibleLoaded) of \(visibleCandidates.count) loaded")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                } else if !visibleCandidates.isEmpty {
                    Text("\(visibleCandidates.count) image\(visibleCandidates.count == 1 ? "" : "s")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if hiddenChromeCount > 0 {
                    Button(showAllImages ? "Hide site chrome" : "Show all (+\(hiddenChromeCount))") {
                        showAllImages.toggle()
                        if showAllImages {
                            ensureMissingPreviewsLoaded()
                        }
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .focusable(false)
                    .help("Toggle site logos, banners, icons, and nav/footer images")
                }
            }

            HStack(spacing: 8) {
                FilterField(
                    placeholder: "https://…",
                    text: $sourceURL,
                    isBordered: true,
                    backgroundColor: .textBackgroundColor,
                    autoFocus: false,
                    onSubmit: { startLoading() }
                )
                .frame(height: 24)

                Button {
                    startLoading()
                } label: {
                    if isLoadingPage {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 68)
                    } else {
                        Text("Fetch")
                            .frame(width: 68)
                    }
                }
                .buttonStyle(.bordered)
                .disabled(trimmedURL.isEmpty || isLoadingPage)
                .focusable(false)
            }

            Divider()

            Group {
                if isLoadingPage && visibleCandidates.isEmpty {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("Scanning page for images…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage, visibleCandidates.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.title2)
                            .foregroundStyle(.orange)
                        Text(errorMessage)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if visibleCandidates.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "photo")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                        Text("No suitable images found on this page.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(visibleCandidates) { candidate in
                                candidateCard(candidate)
                            }
                        }
                        .padding(4)
                    }
                }
            }
            .frame(minHeight: 320, maxHeight: 400)

            Divider()

            HStack(spacing: 8) {
                Button("Auto-Import URL") {
                    guard !trimmedURL.isEmpty else { return }
                    onFallbackImportURL(trimmedURL)
                    dismiss()
                }
                .buttonStyle(.bordered)
                .focusable(false)
                .disabled(trimmedURL.isEmpty)
                .help("Fall back to server-side default thumbnail import")

                Spacer()

                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)

                Button {
                    if let img = selectedImage {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                            onSelectImageForCrop(img)
                        }
                    }
                } label: {
                    Label("Crop & Use…", systemImage: "crop")
                }
                .buttonStyle(.bordered)
                .focusable(false)
                .disabled(selectedImage == nil)

                Button("Use Selected") {
                    commitSelectedImage()
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .keyboardShortcut(.defaultAction)
                .disabled(selectedImage == nil)
            }
        }
        .padding(18)
        .frame(width: 660, height: 520)
        .onAppear {
            if !trimmedURL.isEmpty {
                startLoading()
            }
        }
        .onDisappear {
            loadTask?.cancel()
            loadTask = nil
        }
    }

    private var trimmedURL: String {
        sourceURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var selectedImage: NSImage? {
        guard let selectedURL else { return nil }
        return loadedImages[selectedURL]?.image
    }

    private func candidateCard(_ candidate: PageImageCandidate) -> some View {
        let decoded = loadedImages[candidate.url]
        let isSelected = selectedURL == candidate.url

        return VStack(alignment: .leading, spacing: 5) {
            ZStack(alignment: .topTrailing) {
                ZStack {
                    Color.primary.opacity(0.05)
                    if let decoded {
                        Image(nsImage: decoded.image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(height: 112)
                            .clipped()
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                .frame(height: 112)
                .clipShape(RoundedRectangle(cornerRadius: 6))

                Text(candidate.source.rawValue)
                    .font(.system(size: 9, weight: .bold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.65), in: Capsule())
                    .foregroundStyle(.white)
                    .padding(5)
            }

            HStack(spacing: 4) {
                if let decoded {
                    Text("\(decoded.pixelWidth)×\(decoded.pixelHeight)")
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    Text("Loading…")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(isSelected ? Color.orange.opacity(0.12) : Color.primary.opacity(0.025))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isSelected ? Color.orange : Color.secondary.opacity(0.18), lineWidth: isSelected ? 2 : 1)
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            selectedURL = candidate.url
            commitSelectedImage()
        }
        .onTapGesture(count: 1) {
            selectedURL = candidate.url
        }
    }

    private func startLoading() {
        loadTask?.cancel()
        loadTask = Task {
            await loadCandidates()
        }
    }

    private func loadCandidates() async {
        guard !trimmedURL.isEmpty else { return }
        isLoadingPage = true
        isLoadingPreviews = false
        errorMessage = nil
        candidates = []
        loadedImages = [:]
        failedURLs = []
        selectedURL = nil

        let found: [PageImageCandidate]
        do {
            found = try await PageImageExtractor.fetchCandidates(from: trimmedURL)
        } catch {
            if !Task.isCancelled {
                errorMessage = "Could not load page: \(error.localizedDescription)"
                isLoadingPage = false
            }
            return
        }

        if Task.isCancelled { return }
        isLoadingPage = false

        guard !found.isEmpty else {
            errorMessage = "No candidate images were found on that page. You can paste a direct image URL or use Auto-Import."
            return
        }

        candidates = found
        showAllImages = false

        // Prioritize non-chrome candidates so content photos appear immediately.
        let primary = found.filter { !$0.isLikelyChrome }
        let toFetchInitially = primary.isEmpty ? found : primary
        if primary.isEmpty {
            showAllImages = true
        }

        await fetchPreviews(for: toFetchInitially)

        // If every primary image was filtered out by geometry (e.g., all banners/icons) or failed,
        // automatically reveal chrome candidates so the user isn't left with an empty grid.
        if !Task.isCancelled && visibleCandidates.isEmpty && !nonFailedCandidates.isEmpty {
            showAllImages = true
            let remaining = nonFailedCandidates.filter { loadedImages[$0.url] == nil }
            await fetchPreviews(for: remaining)
        }

        if !Task.isCancelled && loadedImages.isEmpty {
            errorMessage = "Found \(found.count) image link\(found.count == 1 ? "" : "s"), but none could be loaded. Try Auto-Import URL or paste a direct image link."
        }
    }

    private func ensureMissingPreviewsLoaded() {
        let missing = nonFailedCandidates.filter { loadedImages[$0.url] == nil }
        guard !missing.isEmpty else { return }
        loadTask?.cancel()
        loadTask = Task {
            await fetchPreviews(for: missing)
        }
    }

    private func fetchPreviews(for batch: [PageImageCandidate]) async {
        guard !batch.isEmpty else { return }
        isLoadingPreviews = true
        let pageReferer = URL(string: trimmedURL)
        let maxConcurrent = 6

        await withTaskGroup(of: (URL, PageImageExtractor.DecodedImage?).self) { group in
            var nextIndex = 0

            func enqueueNext() {
                guard nextIndex < batch.count, !Task.isCancelled else { return }
                let candidate = batch[nextIndex]
                nextIndex += 1
                let allowSmall = candidate.source == .direct
                group.addTask {
                    let decoded = await PageImageExtractor.fetchImage(
                        url: candidate.url,
                        referer: pageReferer,
                        allowSmall: allowSmall
                    )
                    return (candidate.url, decoded)
                }
            }

            for _ in 0..<min(maxConcurrent, batch.count) {
                enqueueNext()
            }

            for await (url, decoded) in group {
                if Task.isCancelled { break }
                if let decoded {
                    loadedImages[url] = decoded
                    if selectedURL == nil && (!decoded.isLikelyChromeGeometry || showAllImages) {
                        selectedURL = url
                    }
                } else {
                    failedURLs.insert(url)
                    if selectedURL == url {
                        selectedURL = visibleCandidates.first(where: { loadedImages[$0.url] != nil })?.url
                    }
                }
                enqueueNext()
            }
        }

        if !Task.isCancelled {
            isLoadingPreviews = false
            if selectedURL == nil {
                selectedURL = visibleCandidates.first(where: { loadedImages[$0.url] != nil })?.url
            }
        }
    }

    private func commitSelectedImage() {
        guard let img = selectedImage,
              let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return
        }
        let rep = NSBitmapImageRep(cgImage: cg)
        guard let jpegData = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9]) else {
            return
        }
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("stash-thumb-\(UUID().uuidString).jpg")
        if (try? jpegData.write(to: tempURL, options: .atomic)) != nil {
            onSelectFile(tempURL)
            dismiss()
        }
    }
}
