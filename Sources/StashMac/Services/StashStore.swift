import SwiftUI
import Foundation
import AVFoundation
import OSLog
import UniformTypeIdentifiers

private let logger = Logger(subsystem: "com.msjurseth.stash", category: "store")

/// Pending failover state waiting for user approval.
struct PendingFailover: Identifiable, Sendable {
    var id: String { "\(operation)-\(itemID ?? "")" }
    var operation: String
    var itemID: String?
    var durationHours: Int
    var retryAction: (@Sendable () async -> Void)?

    init(
        operation: String = "identify",
        itemID: String? = nil,
        durationHours: Int = 24,
        retryAction: (@Sendable () async -> Void)? = nil
    ) {
        self.operation = operation
        self.itemID = itemID
        self.durationHours = durationHours
        self.retryAction = retryAction
    }
}

@Observable
@MainActor
final class StashStore {
    var items: [StashItem] = [] {
        didSet {
            itemsByID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
            itemIndexByID = Dictionary(uniqueKeysWithValues: items.enumerated().map { ($0.element.id, $0.offset) })
        }
    }
    private var itemsByID: [String: StashItem] = [:]
    @ObservationIgnored
    private var itemIndexByID: [String: Int] = [:]
    @ObservationIgnored
    private var prewarmTask: Task<Void, Never>?

    func indexOfItem(id: String) -> Int? {
        itemIndexByID[id]
    }
    var tags: [StashTag] = []
    var collections: [StashCollection] = []
    /// Sidebar's cap-at-3 Static Collections slice — populated
    /// from `stash collection list --sort recent|frequent --limit 3`
    /// per the current `collectionsSortMode`. Smart Collections
    /// stay fully listed and aren't part of this; this is just
    /// what we surface in the sidebar's headline collection row.
    var topCollections: [StashCollection] = []
    /// How many Static Collections the sidebar shows by default.
    /// "See all" lives behind a popover icon so this stays small.
    let collectionsCapForSidebar = 3
    /// Recent-vs-Frequent toggle for the sidebar's top-N list.
    /// Persisted across launches via UserDefaults; UI binds through
    /// the matching binding helper below.
    var collectionsSortMode: CollectionsSortMode {
        get {
            let raw = UserDefaults.standard.string(forKey: "collectionsSortMode") ?? CollectionsSortMode.recent.rawValue
            return CollectionsSortMode(rawValue: raw) ?? .recent
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "collectionsSortMode")
            // Re-fetch the top-N list with the new sort. Cheap —
            // it's `stash collection list --sort X --limit 3`.
            Task {
                topCollections = (try? await cli.listCollections(
                    sortedBy: newValue.cliSort,
                    limit: collectionsCapForSidebar
                )) ?? topCollections
            }
        }
    }

    /// User-facing sort modes for the sidebar's Static Collections
    /// strip. Names map onto the CLI's `--sort` values one-to-one
    /// via `cliSort`.
    enum CollectionsSortMode: String, CaseIterable, Identifiable {
        case recent
        case frequent
        var id: String { rawValue }
        var label: String {
            switch self {
            case .recent:   return "Recent"
            case .frequent: return "Frequent"
            }
        }
        var cliSort: StashCLI.CollectionSort {
            switch self {
            case .recent:   return .recent
            case .frequent: return .frequent
            }
        }
    }

    func getCLIVersion() async throws -> String {
        try await cli.version()
    }

    /// Call when the user navigates to a collection so the
    /// view_count signal underlying the "Frequent" sort tracks
    /// reality. Fire-and-forget — failures here would just stale
    /// the sort, not block navigation.
    func touchCollection(name: String) {
        Task { try? await cli.touchCollection(name: name) }
    }

    /// Inbox state — feed candidates pulled from watched sources, the
    /// "to read & watch" queue (items tagged read-later / watch-later),
    /// and the resurface picks computed from forgotten stash items.
    /// All three sections of the Inbox scene read from these arrays.
    var feedCandidates: [FeedCandidate] = []
    var queueItems: [StashItem] = []
    var resurfaceItems: [StashItem] = []
    /// Mirror of the InboxView's highlighted row so the detail pane
    /// (`InboxDetailView`) can render a preview without sharing state
    /// directly across NavigationSplitView columns. At most one is
    /// non-nil at a time; both nil = nothing selected (empty inbox).
    var inboxSelectedCandidate: FeedCandidate?
    var inboxSelectedResurfaceItem: StashItem?
    /// Set when the user clicks a post-meal cook rating follow-up notification
    /// so the detail pane opens the inline rating editor for that cook entry.
    var pendingRatingItemID: String? = nil
    var pendingRatingCookAt: String? = nil
    /// Set when the user clicks the Verified/Unverified badge in the list or grid
    /// so `ItemDetailView` opens the Verification Wizard reliably even when
    /// switching selection from another item.
    var pendingVerifyItemID: String? = nil

    /// Currently-focused suggestion in the Trips view. Bound by the
    /// suggestion-card tap; consumed by `TripDetailView` in the
    /// detail column to render the cluster's items as a grid.
    var selectedMoment: StashCLI.MomentSuggestion?
    /// Per-item check state inside the focused trip suggestion.
    /// Owned by the Trips detail pane (the right column) but read
    /// by the middle pane's Accept button so the user's edits to
    /// "what goes into this collection?" survive the round trip
    /// through the Accept sheet. Defaults to every item when the
    /// focused suggestion changes.
    var selectedMomentItemIDs: Set<String> = []
    /// Cached `stash trip-suggest` results. Cached on the store so
    /// the Trips middle pane renders instantly on every revisit
    /// (back/forward from a drilled item, sidebar reselection) and
    /// only re-runs the CLI when the user explicitly refreshes or
    /// flips the scan-all-history toggle.
    var moments: [StashCLI.MomentSuggestion] = []
    /// Last scope `moments` was loaded with. Drives the
    /// "do I need to re-fetch on toggle flip" decision.
    var momentsScanAll: Bool = false

    @Observable
    final class DurationWrapper {
        var value: Double?
        init(_ value: Double? = nil) {
            self.value = value
        }
    }

    @ObservationIgnored
    private var durationWrappers: [String: DurationWrapper] = [:]

    func durationWrapper(for id: String) -> DurationWrapper {
        if let wrapper = durationWrappers[id] {
            return wrapper
        }
        let wrapper = DurationWrapper()
        durationWrappers[id] = wrapper
        return wrapper
    }

    /// Asynchronously loads and caches the duration for the given item ID if not already cached.
    func loadMediaDuration(id: String) {
        let wrapper = durationWrapper(for: id)
        guard wrapper.value == nil else { return }
        Task {
            if let duration = await getMediaDuration(id: id) {
                wrapper.value = duration
            }
        }
    }

    /// Gets the duration of a media file in seconds.
    func getMediaDuration(id: String) async -> Double? {
        if let cached = durationWrappers[id]?.value { return cached }
        guard let item = items.first(where: { $0.id == id })
                ?? fetchedItem.flatMap({ $0.id == id ? $0 : nil }),
              let storePath = item.storePath,
              let url = FilePathResolver.resolve(storePath: storePath)
        else { return nil }
        
        let mime = mediaMIMEHint(forSourcePath: item.sourcePath, mimeType: item.mimeType)
        return await Task.detached {
            let opts: [String: Any]? = mime.map {
                ["AVURLAssetOutOfBandMIMETypeKey": $0]
            }
            let asset = AVURLAsset(url: url, options: opts)
            return (try? await asset.load(.duration))?.seconds
        }.value
    }

    private func mediaMIMEHint(forSourcePath sourcePath: String?, mimeType: String?) -> String? {
        if let sourcePath {
            let ext = (sourcePath as NSString).pathExtension
            if !ext.isEmpty,
               let utType = UTType(filenameExtension: ext),
               let mime = utType.preferredMIMEType {
                return mime
            }
        }
        return mimeType
    }
    /// True while the trip-suggest CLI call is in flight. Backs the
    /// header spinner in MomentSuggestionsView.
    var momentsLoading: Bool = false
    /// Last error from `stash trip-suggest`, surfaced inline in the
    /// view. Cleared on the next successful refresh.
    var momentsError: String?

    /// Per-cluster vision hints keyed by Moment signature. Populated
    /// asynchronously after a fresh `loadMoments` so the cluster
    /// cards render immediately and the hint badges fade in once
    /// the on-device classifier returns. Nil signature entry =
    /// "vision found no high-coverage label" (don't surface).
    var momentVisionHints: [String: MomentVision.ClusterHint] = [:]

    // MARK: - Navigation history (back / forward)

    /// Snapshot of the user-visible navigation state. Used by the
    /// back/forward stack to restore prior drill-downs across views.
    /// Adapted from upkeep-mac's NavigationSnapshot pattern.
    struct NavigationSnapshot: Equatable, Sendable {
        let navigation: NavigationItem?
        let selectedItemID: String?
        let selectedMoment: StashCLI.MomentSuggestion?
        let selectedMomentItemIDs: Set<String>
    }

    var navigationHistory: [NavigationSnapshot] = []
    var navigationForward: [NavigationSnapshot] = []
    var isApplyingNavigationHistory = false
    /// Wall-clock of the last successful feed poll. Drives "Last
    /// polled X min ago" in the Inbox header.
    var lastFeedPoll: Date?
    /// In-app polling timer interval. Sourced from UserDefaults so
    /// the user can change it in Settings; default 30 minutes when
    /// unset. 0 means "never poll from the app" (use Runbook instead).
    private var feedPollTimer: Timer?

    var searchQuery = ""
    var globalSearchTick: Int = 0
    var filterType: ItemType?
    var filterTags: Set<String> = []
    var filterCollection: String?
    enum SortMode: String, CaseIterable {
        /// Curated: items use the order returned by the CLI as-is.
        /// For collections the CLI returns ic.position-ordered rows
        /// (the user's drag-and-drop order); for other navigation
        /// it's the same as newest-first since that's the CLI
        /// default. Default sort when entering a collection.
        case curated = "Curated"
        case newestFirst = "Newest"
        case oldestFirst = "Oldest"
        case titleAZ = "Title A-Z"
        case titleZA = "Title Z-A"

        var next: SortMode {
            let all = SortMode.allCases
            let idx = all.firstIndex(of: self)!
            return all[(idx + 1) % all.count]
        }

        var icon: String {
            switch self {
            case .curated: return "hand.draw"
            case .newestFirst: return "chevron.down"
            case .oldestFirst: return "chevron.up"
            case .titleAZ: return "textformat.abc"
            case .titleZA: return "textformat.abc"
            }
        }
    }

    var sortMode: SortMode = .newestFirst
    var regexMode = false

    enum ViewMode: String, CaseIterable {
        case list, grid
    }

    /// View mode for the middle pane.
    var viewMode: ViewMode = .list {
        didSet {
            if let nav = navigation {
                sectionViewModes[nav.persistenceKey] = viewMode
                saveViewModeMemory()
            }
        }
    }

    private var sectionViewModes: [String: ViewMode] = {
        let saved = UserDefaults.standard.dictionary(forKey: "stashSectionViewModesV4") as? [String: String] ?? [:]
        return saved.compactMapValues { ViewMode(rawValue: $0) }
    }()

    private var lastSaveTask: Task<Void, Never>?
    private var lastSeenSaveTask: Task<Void, Never>?

    private func saveViewModeMemory() {
        let stringMap = sectionViewModes.mapValues { $0.rawValue }
        UserDefaults.standard.set(stringMap, forKey: "stashSectionViewModesV4")
    }

    func toggleViewMode() {
        viewMode = viewMode == .list ? .grid : .list
    }

    var tagGraphData: TagGraphData?
    var savedSearches: [SavedSearch] = []
    var dupeResults: [DupeResult] = []
    var isDupeRunning = false
    var statsData: StashStatsResponse?
    var checkResult: CheckResult?
    var isCheckRunning = false
    var selectedItems: Set<String> = []

    /// True while the user is drag-and-dropping item rows / tiles.
    /// Set by the drag-payload closure on the source side and
    /// cleared by a one-shot `leftMouseUp` event monitor. The
    /// sidebar reads this to grey out drop targets that don't
    /// accept items (Tools, Rules, Tags, Smart Collections, …) so
    /// the valid targets (Static Collections, Tags) visually stand
    /// out during a drag.
    var isDraggingItems = false
    /// IDs of the items currently being dragged. Set on drag start
    /// from the source side; cleared on `endDragTracking`. The
    /// masonry view reads this to compute a live drop-preview that
    /// reflows surrounding tiles to show the proposed placement.
    var draggingItemIDs: Set<String> = []
    private var dragMouseUpMonitor: Any?

    private var dragEndPollTimer: Timer?
    /// Tracks whether mouseDown occurred in the items pane — the
    /// prerequisite for "this might become an item drag." First
    /// `.leftMouseDragged` after arming flips the drag-tracking flag;
    /// a plain click clears it on mouseUp without ever flipping.
    private var dragArmed = false
    private var dragMonitor: Any?


    /// Install the mouse-event monitor that drives the sidebar
    /// grey-out cue. `.draggable`'s autoclosure fires on mouseDown
    /// (before we know whether a drag will actually happen), and
    /// `.onDrag` doesn't compose with `.draggable`, so we observe
    /// the raw event stream and decide ourselves: a drag is in
    /// progress when the mouse moved past a threshold while a
    /// selection existed at mouseDown time. Idempotent — called by
    /// `ItemListView.onAppear`.
    func installItemDragMonitor() {
        guard dragMonitor == nil else { return }
        dragMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        ) { [weak self] event in
            guard let self else { return event }
            switch event.type {
            case .leftMouseDown:
                // Double-click on a row: open the item in its default
                // app. We do this at the AppKit level because SwiftUI's
                // `.onTapGesture(count: 2)` either misses non-hittable
                // child views (text/tags) or captures single clicks
                // during its tap-count window (breaking row selection
                // and drag). `event.clickCount == 2` is reliable and
                // doesn't interfere.
                //
                // Scope: only fire when (a) a row is currently focused
                // (`selectedItemID` is set, meaning the prior tap-1
                // selected a row in the items list), and (b) no text
                // field has key focus (a double-click in the filter
                // field is "select word", not "open item").
                if event.clickCount == 2,
                   let id = self.selectedItemID,
                   !Self.aTextFieldHasFocus(in: event.window),
                   Self.clickIsInItemsList(event) {
                    Task { @MainActor in self.openItem(id: id) }
                }
                // mouseDown is an unambiguous "new user gesture starting"
                // signal that arrives BEFORE AppKit's drag-and-drop loop
                // hijacks the event stream. If we still think a drag is
                // in progress here, the previous drag's mouseUp was
                // swallowed by AppKit's tracking loop and our 200ms
                // polling timer hasn't fired yet — that's the stale-
                // state leak that caused the next single-row drag to
                // skip `beginDragTracking` (guard `!isDraggingItems`)
                // and inherit the prior drag's `draggingItemIDs`.
                if self.isDraggingItems {
                    Task { @MainActor in self.endDragTracking() }
                }
                self.dragArmed = true
            case .leftMouseDragged:
                // First mouseDragged after arming is enough to flip the
                // grey-out flag — we don't accumulate distance any more
                // because SwiftUI's `.draggable` hands off to AppKit's
                // drag session after only 2–3 pixels of movement on
                // single-row drags, before a 6-pixel accumulator could
                // possibly trip. False-positives from click-jitter are
                // cleared on mouseUp (or 200ms later via the poll
                // timer if AppKit ate the mouseUp).
                guard self.dragArmed, !self.isDraggingItems else { break }
                // Capture the selection snapshot now; the dragged set
                // is empty for an unselected-row drag (the `.draggable`
                // payload uses the row's own id directly), which is
                // fine — only the grey-out flag matters for sidebar
                // dim-out, and `draggingItemIDs` is consumed only by
                // the masonry-grid drop preview which falls back
                // gracefully when empty.
                let ids = self.selectedItems
                Task { @MainActor in self.beginDragTracking(ids: ids) }
            case .leftMouseUp:
                self.dragArmed = false
                // isDraggingItems is cleared either here implicitly
                // (when AppKit lets us see the mouseUp — i.e. no real
                // drag started) by the timer, or proactively on the
                // next mouseDown if AppKit's drag loop swallowed it.
                if self.isDraggingItems {
                    Task { @MainActor in self.endDragTracking() }
                }
            default:
                break
            }
            return event
        }
    }

    /// True if the mouseDown event landed on something inside the
    /// items list (an `NSTableView` ancestor). Used to gate the
    /// AppKit-level double-click → `openItem` path so a double-click
    /// in the detail pane (e.g. on Notes) doesn't silently launch
    /// Preview.app for the currently selected item. Uses AppKit
    /// hit-testing rather than tracking a SwiftUI frame because any
    /// SwiftUI overlay added for frame tracking risks intercepting
    /// list clicks (icon-tap thumbnail popover, drag-arming).
    private static func clickIsInItemsList(_ event: NSEvent) -> Bool {
        guard let hit = event.window?.contentView?.hitTest(event.locationInWindow) else {
            return false
        }
        var v: NSView? = hit
        while let cur = v {
            if cur is NSTableView { return true }
            v = cur.superview
        }
        return false
    }

    /// True when a text field (or its field editor) is the first
    /// responder of `window` (or the key window when nil). Used to
    /// gate AppKit-level double-click → openItem so we don't open the
    /// focused row when the user is double-clicking inside the filter
    /// field to select a word.
    private static func aTextFieldHasFocus(in window: NSWindow?) -> Bool {
        let target = window ?? NSApp.keyWindow
        guard let responder = target?.firstResponder else { return false }
        if responder is NSTextField { return true }
        // Field editor case — NSTextView whose delegate is the
        // owning NSTextField.
        if let editor = responder as? NSText, editor.delegate is NSTextField {
            return true
        }
        return false
    }

    func removeItemDragMonitor() {
        if let m = dragMonitor {
            NSEvent.removeMonitor(m)
            dragMonitor = nil
        }
        dragArmed = false
    }

    func beginDragTracking(ids: Set<String> = []) {
        draggingItemIDs = ids
        if isDraggingItems { return }
        isDraggingItems = true

        // Poll `NSEvent.pressedMouseButtons` (system mouse state) for
        // drag-end. AppKit's drag-and-drop loop runs the runloop in
        // `.eventTracking` mode and swallows leftMouseUp before any
        // local NSEvent monitor sees it, so the previous monitor
        // approach left the grey-out stuck after cancelled drags.
        // Critically, the timer must be added in `.common` modes —
        // `.scheduledTimer` defaults to `.default`, which is paused
        // during the drag loop.
        dragEndPollTimer?.invalidate()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] timer in
            guard NSEvent.pressedMouseButtons == 0 else { return }
            timer.invalidate()
            Task { @MainActor in self?.endDragTracking() }
        }
        RunLoop.main.add(timer, forMode: .common)
        dragEndPollTimer = timer
    }

    func endDragTracking() {
        isDraggingItems = false
        draggingItemIDs = []
        dragEndPollTimer?.invalidate()
        dragEndPollTimer = nil
        if let m = dragMouseUpMonitor {
            NSEvent.removeMonitor(m)
            dragMouseUpMonitor = nil
        }
    }
    var navigation: NavigationItem? = StashStore.initialNavigation() {
        didSet {
            if let nav = navigation {
                UserDefaults.standard.set(nav.persistenceKey, forKey: "stashNavigation")
            }
        }
    }
    /// One-shot signal set on first launch and consumed by
    /// `loadAll()` after the lookup arrays (tags/collections/saved
    /// searches) are populated. Only set for parameterized cases
    /// (tag/collection/savedSearch/type) that can't be resolved
    /// until the CLI lookups finish — top-level cases are restored
    /// eagerly in `initialNavigation()` so there's no flash.
    private var pendingRestoreNavigationKey: String? = StashStore.initialPendingKey()

    /// Top-level (no-data-needed) cases are restored eagerly here so
    /// the user lands on the section they quit from without a flash
    /// of All Items first. Parameterized cases (tag/collection/
    /// savedSearch/type) return `.allItems` here and rely on
    /// `loadAll()` to upgrade once the lookup arrays are populated.
    private static func initialNavigation() -> NavigationItem {
        guard let key = UserDefaults.standard.string(forKey: "stashNavigation") else {
            return .allItems
        }
        // Resolve without lookup data; only top-level cases succeed.
        if let nav = NavigationItem.from(
            persistenceKey: key,
            tags: [],
            collections: [],
            savedSearches: []
        ) {
            return nav
        }
        return .allItems
    }

    /// Returns the persisted key only when it references a
    /// parameterized case that requires lookup data. Eagerly-
    /// resolvable keys are already applied in `initialNavigation()`,
    /// so leaving the pending slot empty for those avoids
    /// re-asserting the same value after `loadAll`.
    private static func initialPendingKey() -> String? {
        guard let key = UserDefaults.standard.string(forKey: "stashNavigation") else {
            return nil
        }
        if NavigationItem.from(
            persistenceKey: key,
            tags: [],
            collections: [],
            savedSearches: []
        ) != nil {
            return nil
        }
        return key
    }
    var selectedItemID: String? {
        didSet {
            if let id = selectedItemID {
                markSeen(id)
                prewarmAdjacentItems(around: id)
            }
        }
    }

    private func prewarmAdjacentItems(around id: String) {
        prewarmTask?.cancel()
        prewarmTask = Task {
            do {
                // Debounce selection: wait 100ms before doing look-ahead pre-warming.
                // This completely removes background overhead during rapid scrolling.
                try await Task.sleep(nanoseconds: 100 * 1_000_000)
                
                guard let index = itemIndexByID[id] else { return }
                
                // 1. Prewarm adjacent media durations (up to 5 items in each direction)
                let durationStart = max(0, index - 5)
                let durationEnd = min(items.count - 1, index + 5)
                for i in durationStart...durationEnd {
                    let item = items[i]
                    if item.type == .file, let mime = item.mimeType, (mime.hasPrefix("audio/") || mime.hasPrefix("video/")) {
                        loadMediaDuration(id: item.id)
                    }
                }
                
                // 2. Prewarm adjacent thumbnails and images (up to 3 items in each direction)
                let thumbStart = max(0, index - 3)
                let thumbEnd = min(items.count - 1, index + 3)
                for i in thumbStart...thumbEnd {
                    guard i != index else { continue }
                    let item = items[i]
                    
                    // Warm up thumbnail if present
                    if let rel = item.thumbnailPath,
                       let url = FilePathResolver.resolveRelative(rel) {
                        await ThumbnailCache.shared.loadAsync(path: url.path)
                    }
                    
                    // Warm up full preview if it's an image
                    if item.type == .image,
                       let storePath = item.storePath {
                        // Avoid synchronous file existence check in FilePathResolver.resolve on the main thread
                        let resolvedURL = await Task.detached(priority: .background) {
                            FilePathResolver.resolve(storePath: storePath)
                        }.value
                        if let resolvedURL {
                            await ThumbnailCache.shared.loadAsync(path: resolvedURL.path)
                        }
                    }
                }
            } catch {
                // Cancelled
            }
        }
    }
    /// One-shot signal: when set, ItemListView's ScrollViewReader
    /// scrolls the matching row into view and clears the value.
    /// Cleared instead of left set so the same id can be re-requested
    /// later (e.g. user re-commits the same result from QuickSearch).
    var pendingRevealID: String?
    var revealTrigger: Int = 0
    /// Rules loaded from the CLI. Populated lazily by `loadRules()`; the
    /// rules sidebar entry kicks off the first load. Both `RulesView` (the
    /// list) and `RuleDetailView` (the form) read from this.
    var rules: [Rule] = []
    var rulesLoading = false
    var rulesError: String?
    /// Currently selected rule. Drives `RuleDetailView`. `__new__` is a
    /// sentinel for an unsaved draft created via the "+" button — the
    /// detail pane shows a blank form bound to `draftRule`.
    var selectedRuleName: String?
    /// Working copy for an unsaved new rule. Created when the user clicks
    /// "+" in the rules list. Discarded if the user navigates away
    /// without saving.
    var draftRule: Rule?

    /// Rule activity events loaded from `stash rules log --json`. The
    /// activity view triggers loads with the current filter set and the
    /// store re-reads on `.stashDidIngest` so newly-fired events appear
    /// without manual refresh.
    var ruleEvents: [RuleEvent] = []
    var ruleEventsLoading = false
    var ruleEventsError: String?
    /// Stable id of the selected event in `RuleActivityView`, used to
    /// drive `RuleActivityDetailView` in the right column.
    var selectedRuleEventID: String?
    var isLoading = false
    var error: String?
    var flashMessage: String?
    var pendingFailover: PendingFailover?

    func approveFailover(hours: Int = 24) async {
        guard let pending = pendingFailover else { return }
        AIPrefsStore().approveFailover(hours: hours)
        try? await StashCLI.shared.approveFailover(operation: pending.operation, durationHours: hours)
        let retry = pending.retryAction
        pendingFailover = nil
        if let retry {
            await retry()
        }
    }

    func approveFailoverOnce() async {
        guard let pending = pendingFailover else { return }
        AIPrefsStore().approveFailoverOnce()
        try? await StashCLI.shared.approveFailover(operation: pending.operation, durationHours: 1)
        let retry = pending.retryAction
        pendingFailover = nil
        if let retry {
            await retry()
        }
    }

    func dismissFailover() {
        pendingFailover = nil
    }
    @ObservationIgnored
    var seenItemIDs: Set<String> = {
        Set(UserDefaults.standard.stringArray(forKey: "seenItemIDs") ?? [])
    }()

    @Observable
    final class SeenWrapper {
        var isUnseen: Bool = true
        init(_ isUnseen: Bool = true) {
            self.isUnseen = isUnseen
        }
    }

    @ObservationIgnored
    private var seenWrappers: [String: SeenWrapper] = [:]

    func seenWrapper(for id: String) -> SeenWrapper {
        if let wrapper = seenWrappers[id] {
            return wrapper
        }
        let isUnseen = !seenItemIDs.contains(id)
        let wrapper = SeenWrapper(isUnseen)
        seenWrappers[id] = wrapper
        return wrapper
    }
    /// IDs of items that have received new AI follow-up content
    /// since they were last marked as seen. Drives the "new content"
    /// indicator in the UI.
    var updatedItemIDs: Set<String> = []

    let cli = StashCLI.shared
    private var searchTask: Task<Void, Never>?
    private var suppressNavigationChange = false
    private var ingestObserver: NSObjectProtocol?

    /// Polls ~/.stash/stash.db for modification-time changes so the
    /// All-items view refreshes when an item lands via stash serve
    /// (Android sync), a CLI in another terminal, or any out-of-
    /// process writer. 5-second cadence — the latency is well under
    /// what feels "live" while keeping idle CPU near zero. Posts
    /// the existing `.stashDidIngest` notification, so every
    /// downstream observer reacts the same way it does for in-app
    /// captures (loadAll, smart-collection refresh, etc).
    private var dbPollTask: Task<Void, Never>?
    private var lastDBModTime: Date?

    var fetchedItem: StashItem?
    var disableCLIFetch: Bool = false
    var initialRuleDetailEditMode: Bool = false
    var syntheticRelatedItems: [String: [StashItem]] = [:]
    var syntheticProvenance: [String: [ProvenanceEvent]] = [:]

    init(disableCLIFetch: Bool = false) {
        self.disableCLIFetch = disableCLIFetch
        guard !disableCLIFetch else { return }
        ingestObserver = NotificationCenter.default.addObserver(
            forName: .stashDidIngest,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleIngest() }
        }
        startDatabasePolling()
    }

    /// Background task that watches `~/.stash/stash.db` (+ its WAL
    /// sidecar) for modification-time changes — fires when items
    /// land via `stash serve` (Android sync), the CLI from a
    /// terminal, or any other writer. Posts `.stashDidIngest` so
    /// the existing observer chain (loadAll, smart-collection
    /// refresh, rule-activity panel, etc.) reacts the same way it
    /// already does for in-app captures.
    @MainActor
    private func startDatabasePolling() {
        dbPollTask?.cancel()
        dbPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, !Task.isCancelled else { break }
                self.checkDatabaseModification()
            }
        }
    }

    @MainActor
    private func checkDatabaseModification() {
        let paths: [String] = [
            "stash.db", "stash.db-wal",
        ].map { (NSString(string: "~/.stash/\($0)") as NSString).expandingTildeInPath }
        let latest = paths.compactMap { path -> Date? in
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else {
                return nil
            }
            return attrs[.modificationDate] as? Date
        }.max()
        guard let latest else { return }
        // First sample seeds the baseline — don't fire a refresh
        // on app launch just because we've never seen the file
        // before.
        guard let previous = lastDBModTime else {
            lastDBModTime = latest
            return
        }
        if latest > previous {
            lastDBModTime = latest
            NotificationCenter.default.post(name: .stashDidIngest, object: nil)
        }
    }

    /// Run an export through the CLI and post the result to the
    /// `lastExportResult` slot for the success banner UI. Errors land
    /// in `self.error` for the standard alert path.
    func exportItems(scope: StashCLI.ExportScope, to outPath: String, includeArchived: Bool = false) {
        Task {
            do {
                let result = try await cli.exportItems(
                    scope: scope,
                    outPath: outPath,
                    includeArchived: includeArchived
                )
                lastExportResult = result
            } catch {
                self.error = "Export failed: \(error.localizedDescription)"
            }
        }
    }

    /// Holds the most recent successful export so the UI can render
    /// a "Reveal in Finder / Open archive" toast. Cleared by the
    /// banner's dismiss action.
    var lastExportResult: StashCLI.ExportResult?

    /// Run an import through the CLI and refresh the items list on
    /// success so the new rows appear immediately. Errors land in
    /// `self.error`; non-fatal per-item errors are surfaced in the
    /// banner alongside the success count.
    func importArchive(path: String, policy: StashCLI.ImportPolicy = .newID) {
        Task {
            do {
                let summary = try await cli.importArchive(path: path, policy: policy)
                lastImportSummary = summary
                loadAll()
            } catch {
                self.error = "Import failed: \(error.localizedDescription)"
            }
        }
    }

    /// Holds the most recent successful import for the success
    /// banner. Same lifecycle as `lastExportResult`.
    var lastImportSummary: StashCLI.ImportSummary?


    /// Run a `fetch-url --pick` through the CLI and refresh once the
    /// items land. The picker sheet drives the UI; this just wires
    /// the call + post-import reload + error surfacing.
    func fetchURLPick(
        pageURL: String,
        picks: [String],
        linkSource: Bool,
        clique: Bool = false,
        archive: Bool,
        tags: [String],
        collection: String?
    ) async -> StashCLI.FetchURLPickResult? {
        do {
            let result = try await cli.fetchURLPick(
                pageURL: pageURL,
                picks: picks,
                linkSource: linkSource,
                clique: clique,
                archive: archive,
                tags: tags,
                collection: collection
            )
            await MainActor.run { loadAll() }
            return result
        } catch {
            await MainActor.run {
                self.error = "Fetch failed: \(error.localizedDescription)"
            }
            return nil
        }
    }

    /// Auto-refresh path triggered on every successful capture. If the
    /// user is currently viewing a Smart Collection, re-run that
    /// specifically so the list reflects newly-captured matches without
    /// losing the filter. Otherwise fall back to the generic loadAll()
    /// so other views stay in sync.
    private func handleIngest() {
        if case .savedSearch(let ss) = navigation {
            loadSavedSearches()
            runSavedSearch(name: ss.name)
            return
        }
        loadAll()
    }

    var selectedItem: StashItem? {
        guard let id = selectedItemID else { return nil }
        if let item = itemsByID[id] { return item }
        return fetchedItem?.id == id ? fetchedItem : nil
    }

    func loadAll() {
        guard !disableCLIFetch, !isLoading else { return }
        itemsCache.removeAll()
        Task {
            isLoading = true
            error = nil
            do {
                // 1. Essential: Fetch items immediately for responsiveness
                items = try await fetchFilteredItems()
                applySortMode()
                publishWidgetSnapshotIfUnfiltered()
                
                // 2. Secondary: Fetch lookups concurrently in background
                Task {
                    do {
                        let tagsRes = try await cli.listTags()
                        let collsRes = try await cli.listCollections()
                        let topCollsRes = try await cli.listCollections(
                            sortedBy: collectionsSortMode.cliSort,
                            limit: collectionsCapForSidebar
                        )
                        let graphRes = try await cli.tagGraph()
                        let savedRes = try await cli.listSavedSearches()
                        
                        await MainActor.run {
                            tags = tagsRes
                            collections = collsRes
                            topCollections = topCollsRes
                            tagGraphData = graphRes
                            savedSearches = savedRes
                        }
                    } catch {
                        print("Failed background lookups: \(error)")
                    }
                }

                // Restore/Init logic (Keep as is, needs tags/collections)
                // Note: For absolute speed, this part might need further
                // refactoring to not depend on lookup arrays.
                
            } catch {
                self.error = error.localizedDescription
            }
            isLoading = false
        }
    }

    func debouncedRefresh() {
        searchTask?.cancel()
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            refresh()
        }
    }

    private var refreshTask: Task<Void, Never>?

    /// Writes the compact desktop widget snapshot (`~/.stash/widget-snapshot.json`)
    /// whenever the store holds the unfiltered item list (or uses the cached unfiltered
    /// slice), and notifies WidgetKit to reload timelines.
    func publishWidgetSnapshotIfUnfiltered() {
        let isUnfiltered = searchQuery.isEmpty && filterTags.isEmpty && filterCollection == nil && filterType == nil && navigation != .archive
        let source = isUnfiltered ? items : (itemsCache[nil] ?? items)
        guard !source.isEmpty else { return }
        WidgetSnapshotWriter.write(allItems: source, resurfaceItems: resurfaceItems)
    }

    func refresh() {
        guard !disableCLIFetch else { return }
        itemsCache.removeAll()
        refreshTask?.cancel()
        refreshTask = Task {
            isLoading = true
            error = nil
            do {
                let fetched = try await fetchFilteredItems()
                guard !Task.isCancelled else { return }
                items = fetched
                applySortMode()
                publishWidgetSnapshotIfUnfiltered()
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
            if !Task.isCancelled {
                isLoading = false
            }
        }
    }

    private var itemsCache: [ItemType?: [StashItem]] = [:]

    /// Fetch items honoring the current sidebar filters and search query.
    /// Inline `tag:foo` tokens in the search box are extracted and merged with
    /// the sidebar tag filter. Used by both `refresh()` (items only) and
    /// `loadAll()` (items + tags/collections/saved-searches/graph).
    private func fetchFilteredItems() async throws -> [StashItem] {
        // If searching, we cannot use the simple type-filter cache
        if regexMode || !searchQuery.isEmpty || !filterTags.isEmpty || filterCollection != nil || navigation == .archive {
            return try await performFetch()
        }
        
        if let cached = itemsCache[filterType] {
            return cached
        }
        
        let fetched = try await performFetch()
        itemsCache[filterType] = fetched
        return fetched
    }
    
    nonisolated static func resolveItemType(from raw: String) -> ItemType? {
        switch raw.lowercased() {
        case "url", "urls", "link", "links": return .url
        case "snippet", "snippets", "note", "notes", "text": return .snippet
        case "file", "files", "pdf", "doc", "docs": return .file
        case "image", "images", "photo", "photos", "img": return .image
        case "audio", "voice", "sound", "music": return .audio
        case "email", "emails", "mail": return .email
        default: return nil
        }
    }

    nonisolated static func matchesIsPredicates(_ item: StashItem, predicates: [String], seenIDs: Set<String>) -> Bool {
        for raw in predicates {
            let p = raw.lowercased()
            switch p {
            case "recipe", "recipes":
                if !item.isRecipe { return false }
            case "unread", "unseen", "new":
                if seenIDs.contains(item.id) { return false }
            case "read", "seen":
                if !seenIDs.contains(item.id) { return false }
            case "located", "geotagged", "map", "location":
                if item.location == nil { return false }
            case "annotated", "notes", "noted":
                if item.notes?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true { return false }
            case "archived":
                if item.archived != true { return false }
            case "fav", "starred", "favorite":
                if !(item.tags?.contains(where: { $0.name.lowercased() == "fav" }) ?? false) { return false }
            default:
                break
            }
        }
        return true
    }

    private func performFetch() async throws -> [StashItem] {
        let currentQuery = searchQuery
        let currentFilterType = filterType
        var currentFilterTags = filterTags
        let currentFilterCollection = filterCollection
        let currentArchived = navigation == .archive
        let currentSeenIDs = seenItemIDs
        
        if navigation == .starred {
            currentFilterTags.insert("fav")
        }

        let currentRegexMode = regexMode

        return try await Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return [] }

            var allTags = Array(currentFilterTags)
            var excludeTags: [String] = []
            var effectiveFilterType = currentFilterType
            var effectiveCollection = currentFilterCollection
            var effectiveArchived = currentArchived
            var isPredicates: [String] = []
            var textQuery = currentQuery.trimmingCharacters(in: .whitespaces)

            if !currentRegexMode && !currentQuery.isEmpty {
                var freeTokens: [String] = []
                for token in SearchTokenHelper.extractTokens(from: currentQuery) {
                    if let colon = token.firstIndex(of: ":") {
                        let rawKey = String(token[token.startIndex..<colon]).lowercased()
                        var val = String(token[token.index(after: colon)...])
                        if val.hasPrefix("\"") { val.removeFirst() }
                        if val.hasSuffix("\"") { val.removeLast() }
                        if ["!tag", "-tag", "^tag"].contains(rawKey) {
                            if !val.isEmpty { excludeTags.append(val) }
                            continue
                        }
                        switch rawKey {
                        case "tag", "t":
                            if !val.isEmpty { allTags.append(val) }
                            continue
                        case "collection", "col", "c":
                            if !val.isEmpty { effectiveCollection = val }
                            continue
                        case "type":
                            if let resolved = Self.resolveItemType(from: val) {
                                effectiveFilterType = resolved
                            }
                            continue
                        case "is":
                            let lowerVal = val.lowercased()
                            if lowerVal == "archived" {
                                effectiveArchived = true
                            } else if lowerVal == "fav" || lowerVal == "starred" {
                                allTags.append("fav")
                            } else if !lowerVal.isEmpty {
                                isPredicates.append(lowerVal)
                            }
                            continue
                        default:
                            break
                        }
                    }
                    freeTokens.append(token)
                }
                textQuery = freeTokens.joined(separator: " ").trimmingCharacters(in: .whitespaces)
            }

            let isSemantic = !currentRegexMode && textQuery.hasPrefix("~")
            if isSemantic {
                textQuery = String(textQuery.dropFirst()).trimmingCharacters(in: .whitespaces)
            }

            let fetched: [StashItem]
            // For regex mode, strip exactly one pair of wrapping slashes
            if currentRegexMode {
                if textQuery.hasPrefix("/") && textQuery.hasSuffix("/") && textQuery.count >= 2 {
                    textQuery = String(textQuery.dropFirst().dropLast())
                }
                let rawPattern = textQuery.hasPrefix("!")
                    ? String(textQuery.dropFirst()).trimmingCharacters(in: .whitespaces)
                    : textQuery.trimmingCharacters(in: .whitespaces)

                // Empty pattern (e.g. just toggled * or typed //) falls back to listItems
                if rawPattern.isEmpty {
                    fetched = try await self.cli.listItems(
                        type: effectiveFilterType,
                        tags: allTags,
                        excludeTags: excludeTags,
                        collection: effectiveCollection,
                        archived: effectiveArchived,
                        limit: 10000
                    )
                } else if (try? NSRegularExpression(pattern: rawPattern)) == nil {
                    // Client-side syntax check so an incomplete regex mid-typing (e.g. "[")
                    // returns empty rather than all 10,000 items.
                    return []
                } else {
                    fetched = try await self.cli.searchItems(
                        query: "",
                        type: effectiveFilterType,
                        tags: allTags,
                        excludeTags: excludeTags,
                        collection: effectiveCollection,
                        archived: effectiveArchived,
                        limit: 10000,
                        regex: textQuery,
                        semantic: false
                    )
                }
            } else if textQuery.isEmpty {
                fetched = try await self.cli.listItems(
                    type: effectiveFilterType,
                    tags: allTags,
                    excludeTags: excludeTags,
                    collection: effectiveCollection,
                    archived: effectiveArchived,
                    limit: 10000
                )
            } else {
                fetched = try await self.cli.searchItems(
                    query: textQuery,
                    type: effectiveFilterType,
                    tags: allTags,
                    excludeTags: excludeTags,
                    collection: effectiveCollection,
                    archived: effectiveArchived,
                    limit: 10000,
                    regex: nil,
                    semantic: isSemantic
                )
            }

            if isPredicates.isEmpty {
                return fetched
            }
            return fetched.filter { Self.matchesIsPredicates($0, predicates: isPredicates, seenIDs: currentSeenIDs) }
        }.value

    }

    private func applySortMode() {
        switch sortMode {
        case .curated, .newestFirst:
            // Curated uses the CLI's as-fetched order (ic.position
            // for collections, created_at DESC otherwise). Newest
            // First is the same outside collections; inside them
            // it's effectively redundant with curated for now.
            break
        case .oldestFirst:
            items.reverse()
        case .titleAZ:
            items.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .titleZA:
            items.sort { $0.title.localizedStandardCompare($1.title) == .orderedDescending }
        }
    }

    func cycleSortMode() {
        var next = sortMode.next
        // Skip `.curated` when not in a collection — there it just
        // duplicates `.newestFirst`. Inside a collection, all modes
        // are reachable so users can flip out of curated to scan by
        // date / title and back.
        let inCollection: Bool
        if case .collection = navigation { inCollection = true }
        else { inCollection = false }
        if next == .curated && !inCollection {
            next = next.next
        }
        sortMode = next
        refresh()
    }

    func addURL(url: String, title: String?, tags: [String], note: String?, collection: String?) {
        Task {
            do {
                let item = try await cli.addURL(url: url, title: title, tags: tags, note: note, collection: collection)
                loadAll()
                // Capture-time thumbnail auto-import. Best-effort —
                // failures (no og:image, network hiccup, paywall) are
                // silent; user can re-trigger via the detail view.
                _ = try? await cli.thumbnailImport(id: item.id)

                // Opportunistic recipe extraction on URL capture:
                // if the URL hosts a recipe (JSON-LD / Microdata / WPRM),
                // automatically attach the structured recipe card and tag #recipe.
                if let u = URL(string: url),
                   let recipe = try? await RecipeExtractor.extract(from: u) {
                    await saveRecipe(recipe, for: item.id)
                }
                loadAll()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func addFile(path: String, title: String?, tags: [String], note: String?, collection: String?) {
        Task {
            do {
                let item = try await cli.addFile(path: path, title: title, tags: tags, note: note, collection: collection)
                loadAll()
                // Auto-generate a thumbnail for image/file/audio/video
                // captures so the list row and detail block render
                // something useful immediately. URL items wait for
                // Phase 2's HTML extraction.
                if shouldAutoThumbnail(item) {
                    _ = try? await ThumbnailService.shared.generate(for: item)
                    loadAll()
                }
                // Opportunistic OCR — when the user drag-drops or
                // file-picks a photo that happens to contain text
                // (book page, sign, handwritten note), pull the
                // text into `extracted_text` so search finds it and
                // the detail view's "Recognized text" section
                // surfaces it. Threshold suppresses casual photos
                // with no meaningful text — Vision's accurate
                // recognizer would otherwise grab single words
                // from signs / watermarks that pollute the field.
                if item.type == .image, item.extractedText?.isEmpty ?? true {
                    if let recognized = await TextRecognizer.recognize(fileURL: URL(fileURLWithPath: path)),
                       TextRecognizer.looksSubstantial(recognized) {
                        try? await editItem(
                            id: item.id,
                            title: nil,
                            note: nil,
                            extractedText: recognized,
                            addTags: [],
                            removeTags: [],
                            collection: nil
                        )
                    }
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func shouldAutoThumbnail(_ item: StashItem) -> Bool {
        guard item.thumbnailPath == nil else { return false }
        switch item.type {
        case .image, .file, .audio: return true
        case .url, .snippet, .email: return false
        }
    }

    func addSnippet(text: String, title: String?, tags: [String], note: String?, collection: String?) {
        Task {
            do {
                _ = try await cli.addSnippet(text: text, title: title, tags: tags, note: note, collection: collection)
                loadAll()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func editItem(
        id: String,
        title: String? = nil,
        note: String? = nil,
        extractedText: String? = nil,
        url: String? = nil,
        addTags: [String] = [],
        removeTags: [String] = [],
        collection: String? = nil,
        location: ItemLocation? = nil,
        clearLocation: Bool = false,
        speakerMap: [String: String]? = nil,
        metadataJSON: String? = nil
    ) {
        Task {
            do {
                try await editItem(
                    id: id,
                    title: title,
                    note: note,
                    extractedText: extractedText,
                    url: url,
                    addTags: addTags,
                    removeTags: removeTags,
                    collection: collection,
                    location: location,
                    clearLocation: clearLocation,
                    speakerMap: speakerMap,
                    metadataJSON: metadataJSON
                )
            } catch {
                await MainActor.run { self.error = error.localizedDescription }
            }
        }
    }

    func editItem(
        id: String,
        title: String? = nil,
        note: String? = nil,
        extractedText: String? = nil,
        url: String? = nil,
        addTags: [String] = [],
        removeTags: [String] = [],
        collection: String? = nil,
        location: ItemLocation? = nil,
        clearLocation: Bool = false,
        speakerMap: [String: String]? = nil,
        metadataJSON: String? = nil
    ) async throws {
        let updated = try await cli.editItem(
            id: id,
            title: title,
            note: note,
            extractedText: extractedText,
            url: url,
            addTags: addTags,
            removeTags: removeTags,
            collection: collection,
            location: location,
            clearLocation: clearLocation,
            speakerMap: speakerMap,
            metadataJSON: metadataJSON
        )
        
        await MainActor.run {
            if let idx = self.items.firstIndex(where: { $0.id == id }) {
                self.items[idx] = updated
            }
            if self.fetchedItem?.id == id {
                self.fetchedItem = updated
            }
            loadAll()
        }
        
        // If the URL changed and an active health check has
        // this item in its broken-URLs list, re-check just
        // this one URL and prune the row if it now responds.
        if url != nil, let bru = checkResult?.brokenUrls,
           bru.contains(where: { $0.id == id }) {
            await recheckBrokenURLAndPrune(id: id)
        }
    }

    /// Attaches structured recipe metadata to an item and ensures it is tagged #recipe.
    func saveRecipe(_ recipe: RecipeData, for itemID: String, extraTags: [String] = [], collection: String? = nil, updatedNote: String? = nil) async {
        do {
            let enc = JSONEncoder()
            let data = try enc.encode(["recipe": recipe])
            guard let metaStr = String(data: data, encoding: .utf8) else { return }
            var allTags = extraTags
            if !allTags.contains(where: { $0.lowercased() == "recipe" }) {
                allTags.append("recipe")
            }
            try await editItem(
                id: itemID,
                title: recipe.title.isEmpty ? nil : recipe.title,
                note: updatedNote,
                addTags: allTags,
                collection: collection,
                metadataJSON: metaStr
            )
        } catch {
            await MainActor.run { self.error = "Failed to save recipe: \(error.localizedDescription)" }
        }
    }

    /// Saves a verified recipe from `IngredientVerificationWizardView`, optionally syncing
    /// the clean, fraction-formatted recipe back to the item's `notes`.
    func saveVerifiedRecipe(_ recipe: RecipeData, for item: StashItem, syncToNotes: Bool) async {
        var updatedNote: String? = nil
        if syncToNotes {
            var lines: [String] = []
            if let desc = recipe.description?.trimmingCharacters(in: .whitespacesAndNewlines), !desc.isEmpty {
                lines.append(desc)
            }
            if let prep = recipe.prepTime, !prep.isEmpty {
                lines.append("Prep Time: \(prep)")
            }
            if let cook = recipe.cookTime, !cook.isEmpty {
                lines.append("Cook Time: \(cook)")
            }
            if let total = recipe.totalTime, !total.isEmpty {
                lines.append("Total Time: \(total)")
            }
            if let yld = recipe.yield, !yld.isEmpty {
                lines.append("Servings: \(yld)")
            }
            if !lines.isEmpty {
                lines.append("")
            }
            lines.append("Ingredients:")
            var currentSec: String? = nil
            for ing in recipe.ingredients {
                if let sec = ing.section?.trimmingCharacters(in: .whitespacesAndNewlines), !sec.isEmpty, sec != currentSec {
                    currentSec = sec
                    lines.append("\(sec):")
                }
                lines.append("- \(ing.text)")
            }
            if !recipe.instructions.isEmpty {
                lines.append("")
                lines.append("Instructions:")
                var instSec: String? = nil
                for (idx, step) in recipe.instructions.enumerated() {
                    if let sec = step.section?.trimmingCharacters(in: .whitespacesAndNewlines), !sec.isEmpty, sec != instSec {
                        instSec = sec
                        lines.append("\(sec):")
                    }
                    let num = step.stepNumber > 0 ? step.stepNumber : (idx + 1)
                    if let t = step.displayTitle, !t.isEmpty {
                        lines.append("\(num). \(t): \(step.text)")
                    } else {
                        lines.append("\(num). \(step.text)")
                    }
                }
            }
            updatedNote = lines.joined(separator: "\n")
        }
        await saveRecipe(recipe, for: item.id, updatedNote: updatedNote)
        await MainActor.run {
            self.flashMessage = "Recipe verified ✓"
        }
    }

    /// Appends a cook session entry to a recipe's `cookHistory`, saves the updated recipe metadata,
    /// tags the item with `#cooked` and `#recipe`, and optionally schedules a post-meal follow-up reminder.
    @discardableResult
    func logRecipeCooked(
        for itemID: String,
        recipe: RecipeData,
        rating: Int? = nil,
        note: String? = nil,
        followUpMinutes: Int? = nil
    ) async -> String {
        var updatedRecipe = recipe
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let cookedAt = formatter.string(from: Date())
        let cleanRating = (rating ?? 0) >= 1 && (rating ?? 0) <= 5 ? rating : nil
        let trimmedNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNote = (trimmedNote?.isEmpty == false) ? trimmedNote : nil
        let entry = RecipeCookEntry(
            cookedAt: cookedAt,
            rating: cleanRating,
            note: cleanNote
        )
        updatedRecipe.cookHistory.append(entry)
        await saveRecipe(updatedRecipe, for: itemID, extraTags: ["cooked"])
        if let delay = followUpMinutes, delay > 0 {
            CookRatingReminderService.scheduleFollowUp(
                itemID: itemID,
                recipeTitle: updatedRecipe.title,
                cookedAt: cookedAt,
                delayMinutes: delay
            )
        }
        await MainActor.run {
            if let delay = followUpMinutes, delay > 0 {
                self.flashMessage = "Logged as cooked ✓ (rating reminder in \(delay)m)"
            } else {
                self.flashMessage = "Logged as cooked ✓"
            }
        }
        return cookedAt
    }

    /// Updates an existing cook history entry's rating and note, persisting the recipe metadata.
    func updateCookEntry(
        at index: Int,
        for itemID: String,
        recipe: RecipeData,
        rating: Int?,
        note: String?
    ) async {
        guard index >= 0 && index < recipe.cookHistory.count else { return }
        var updatedRecipe = recipe
        let cleanRating = (rating ?? 0) >= 1 && (rating ?? 0) <= 5 ? rating : nil
        let trimmedNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNote = (trimmedNote?.isEmpty == false) ? trimmedNote : nil
        let cookedAt = updatedRecipe.cookHistory[index].cookedAt
        updatedRecipe.cookHistory[index].rating = cleanRating
        updatedRecipe.cookHistory[index].note = cleanNote
        await saveRecipe(updatedRecipe, for: itemID)
        if cleanRating != nil {
            CookRatingReminderService.cancelFollowUp(itemID: itemID, cookedAt: cookedAt)
        }
        await MainActor.run {
            self.flashMessage = "Cook log updated ✓"
        }
    }

    /// Deletes a cook history entry at `index` and persists the updated recipe metadata.
    func deleteCookEntry(
        at index: Int,
        for itemID: String,
        recipe: RecipeData
    ) async {
        guard index >= 0 && index < recipe.cookHistory.count else { return }
        var updatedRecipe = recipe
        let removed = updatedRecipe.cookHistory.remove(at: index)
        CookRatingReminderService.cancelFollowUp(itemID: itemID, cookedAt: removed.cookedAt)
        await saveRecipe(updatedRecipe, for: itemID)
        await MainActor.run {
            self.flashMessage = "Cook log entry removed"
        }
    }

    /// Removes recipe metadata from an item.
    func removeRecipe(for itemID: String) async {
        do {
            // Setting recipe key to null in metadata removes it
            let metaStr = "{\"recipe\":null}"
            try await editItem(
                id: itemID,
                removeTags: ["recipe"],
                metadataJSON: metaStr
            )
        } catch {
            await MainActor.run { self.error = "Failed to remove recipe: \(error.localizedDescription)" }
        }
    }

    /// Stashes or enriches a URL item with extracted recipe data from `FetchURLSheet`.
    func stashRecipeFromURL(
        pageURL: String,
        recipe: RecipeData,
        linkedItemID: String?,
        extraTags: [String],
        collection: String?
    ) async -> StashItem? {
        do {
            let targetID: String
            if let linked = linkedItemID, !linked.isEmpty {
                targetID = linked
            } else if let existing = items.first(where: { $0.url == pageURL }) {
                targetID = existing.id
            } else {
                var tags = extraTags
                if !tags.contains(where: { $0.lowercased() == "recipe" }) {
                    tags.append("recipe")
                }
                let created = try await cli.addURL(
                    url: pageURL,
                    title: recipe.title,
                    tags: tags,
                    note: nil,
                    collection: collection
                )
                targetID = created.id
            }

            await saveRecipe(recipe, for: targetID, extraTags: extraTags, collection: collection)
            if let imgURL = recipe.imageURL, !imgURL.isEmpty {
                _ = try? await cli.thumbnailSet(id: targetID, url: imgURL)
            } else {
                _ = try? await cli.thumbnailImport(id: targetID)
            }
            let updated = try await getItem(id: targetID)
            loadAll()
            return updated
        } catch {
            await MainActor.run {
                self.error = "Failed to stash recipe: \(error.localizedDescription)"
            }
            return nil
        }
    }

    /// Extracts or refreshes a recipe for an existing item.
    /// - When `forceResetFromOriginalSource` is `false` (the default):
    ///   - Incorporates user edits from `item.notes` first whenever the recipe has already been verified
    ///     or when `item.notes` contains a structured recipe block, preserving `verifiedAt`, `cookHistory`,
    ///     and rich metadata (`imageURL`, `author`, `category`, `cuisine`, `nutrition`, `sourceURL`).
    /// - When `forceResetFromOriginalSource` is `true` ("Reset from Original Source"):
    ///   - Explicitly bypasses `item.notes`, re-extracting fresh from the original URL webpage or raw OCR
    ///     `extractedText` (with AI fallback if needed) and clearing `verifiedAt` (`nil`) while keeping `cookHistory`.
    func extractRecipeForItem(
        _ item: StashItem,
        prefs: AIPrefsStore,
        forceResetFromOriginalSource: Bool = false
    ) async -> RecipeData? {
        identifyingItemIDs.insert(item.id)
        defer { identifyingItemIDs.remove(item.id) }

        let existingRecipe = item.recipe
        let existingCookHistory = existingRecipe?.cookHistory ?? []
        let existingVerifiedAt = forceResetFromOriginalSource ? nil : existingRecipe?.verifiedAt
        let trimmedNotes = item.notes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedExtracted = item.extractedText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        func preserveExistingMetadata(into target: inout RecipeData,verifiedAt: String?) {
            if target.cookHistory.isEmpty && !existingCookHistory.isEmpty {
                target.cookHistory = existingCookHistory
            }
            target.verifiedAt = verifiedAt
            if let existing = existingRecipe {
                if target.imageURL == nil { target.imageURL = existing.imageURL }
                if target.author == nil { target.author = existing.author }
                if target.sourceURL == nil { target.sourceURL = existing.sourceURL ?? item.url }
                if target.category == nil { target.category = existing.category }
                if target.cuisine == nil { target.cuisine = existing.cuisine }
                if target.nutrition == nil { target.nutrition = existing.nutrition }
                if (target.description == nil || target.description?.isEmpty == true) {
                    target.description = existing.description
                }
            }
        }

        // Default Path: If NOT forcing a reset from the original source, check `item.notes` FIRST
        // whenever the item already has a recipe (or verified recipe) so user edits in Notes / Verifier
        // are always incorporated instead of being overwritten by a remote URL or raw OCR.
        if !forceResetFromOriginalSource,
           !trimmedNotes.isEmpty,
           (existingRecipe != nil || item.url == nil || item.url?.isEmpty == true),
           var fromNotes = RecipeExtractor.extractFromPlaintext(
               trimmedNotes,
               fallbackTitle: existingRecipe?.title ?? item.title,
               sourceURL: existingRecipe?.sourceURL ?? item.url
           ) {
            // If notes had no ingredient sections yet but the item has a source URL,
            // backfill section headers from the webpage DOM while keeping all user edits in notes.
            if !fromNotes.ingredients.isEmpty,
               !fromNotes.ingredients.contains(where: { !($0.section ?? "").isEmpty }),
               let urlStr = existingRecipe?.sourceURL ?? item.url,
               !urlStr.isEmpty,
               let u = URL(string: urlStr),
               let remote = try? await RecipeExtractor.extract(from: u),
               remote.ingredients.contains(where: { !($0.section ?? "").isEmpty }) {
                fromNotes.ingredients = RecipeExtractor.applyDOMIngredientSections(
                    to: fromNotes.ingredients,
                    domItems: remote.ingredients
                )
            }
            preserveExistingMetadata(into: &fromNotes, verifiedAt: existingVerifiedAt)
            await saveRecipe(fromNotes, for: item.id)
            flashMessage = existingVerifiedAt != nil ? "Recipe synced from verified notes ✓" : "Recipe synced from notes ✓"
            return fromNotes
        }

        // 1. Try deterministic URL extraction if the item has a URL
        if let urlStr = item.url, !urlStr.isEmpty, let u = URL(string: urlStr) {
            if var recipe = try? await RecipeExtractor.extract(from: u) {
                preserveExistingMetadata(into: &recipe, verifiedAt: existingVerifiedAt)
                await saveRecipe(recipe, for: item.id)
                if item.thumbnailPath == nil, let imgURL = recipe.imageURL, !imgURL.isEmpty {
                    _ = try? await cli.thumbnailSet(id: item.id, url: imgURL)
                    loadAll()
                }
                flashMessage = forceResetFromOriginalSource ? "Recipe reset from original URL ✓" : "Recipe extracted ✓"
                return recipe
            }
        }

        // 2. Try deterministic plaintext heuristics on candidate texts.
        //    When `forceResetFromOriginalSource` is true and raw `extractedText` exists, prefer `extractedText`
        //    over `notes` so the user gets a genuine reset from the raw OCR scan.
        let combinedText = [trimmedNotes, trimmedExtracted]
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")

        let textCandidates: [String]
        if forceResetFromOriginalSource && !trimmedExtracted.isEmpty {
            textCandidates = [trimmedExtracted, trimmedNotes, combinedText].filter { !$0.isEmpty }
        } else {
            textCandidates = [trimmedNotes, trimmedExtracted, combinedText].filter { !$0.isEmpty }
        }

        for candidate in textCandidates {
            if var recipe = RecipeExtractor.extractFromPlaintext(
                candidate,
                fallbackTitle: item.title,
                sourceURL: item.url
            ) {
                preserveExistingMetadata(into: &recipe, verifiedAt: existingVerifiedAt)
                await saveRecipe(recipe, for: item.id)
                flashMessage = forceResetFromOriginalSource ? "Recipe reset from original text ✓" : "Recipe extracted ✓"
                return recipe
            }
        }

        // 3. Fallback to AI extraction if user has an API key configured
        let aiSourceText = (forceResetFromOriginalSource && !trimmedExtracted.isEmpty) ? trimmedExtracted : combinedText
        if !aiSourceText.isEmpty && prefs.hasKey {
            do {
                if var recipe = try await RecipeExtractor.extractWithAI(
                    text: aiSourceText,
                    fallbackTitle: item.title,
                    sourceURL: item.url,
                    prefs: prefs
                ) {
                    preserveExistingMetadata(into: &recipe, verifiedAt: existingVerifiedAt)
                    await saveRecipe(recipe, for: item.id)
                    flashMessage = forceResetFromOriginalSource ? "Recipe reset from original source with AI ✓" : "Recipe extracted with AI ✓"
                    return recipe
                }
            } catch let failoverErr as GeminiFailoverApprovalRequiredError {
                self.pendingFailover = PendingFailover(
                    operation: failoverErr.operation,
                    itemID: item.id,
                    durationHours: failoverErr.durationHours,
                    retryAction: { [weak self] in
                        _ = await self?.extractRecipeForItem(
                            item,
                            prefs: prefs,
                            forceResetFromOriginalSource: forceResetFromOriginalSource
                        )
                    }
                )
                return nil
            } catch {
                self.error = friendlyIdentifyErrorMessage(
                    provider: prefs.activeProvider.displayName,
                    error: error
                )
                return nil
            }
        }

        self.error = "Couldn't extract a structured recipe from this item."
        return nil
    }

    /// Re-check a single broken-URL row on demand. Wired to the
    /// per-row refresh button in the Health Check view so the user
    /// can re-verify a row after editing it (or after fixing the
    /// underlying server) without running the whole check pass.
    /// Uses the same recheckBrokenURLAndPrune path the URL-edit
    /// flow uses, so behavior is consistent.
    func recheckBrokenURL(id: String) {
        Task { await recheckBrokenURLAndPrune(id: id) }
    }

    /// Update only an item's URL — focused entry point for the
    /// Health Check "Edit URL…" workflow. Calls editItem (which
    /// schedules its own recheck), so this is just the convenience
    /// wrapper.
    func updateURL(id: String, url: String) {
        Task {
            try? await editItem(id: id, title: nil, note: nil, url: url, addTags: [], removeTags: [], collection: nil)
        }
    }

    /// Re-fetch the URL for a single item via `stash check --urls
    /// --id <id>`. Drops the broken-URLs row if the new URL now
    /// responds; otherwise refreshes the row's detail in place so
    /// the user sees the *current* failure mode (e.g. a switch from
    /// DNS error to 404). Cheap (one HTTP request) compared to
    /// running the whole check.
    private func recheckBrokenURLAndPrune(id: String) async {
        do {
            let stillBroken = try await cli.recheckURL(id: id)
            guard var current = checkResult else { return }
            if let issue = stillBroken {
                if let idx = current.brokenUrls?.firstIndex(where: { $0.id == id }) {
                    current.brokenUrls?[idx] = issue
                }
            } else {
                current.brokenUrls?.removeAll { $0.id == id }
            }
            checkResult = current
        } catch {
            // Don't bury the failure — the user just edited the URL
            // and is waiting to see Health Check update. If we can't
            // tell whether the new URL works, mark the row "recheck
            // failed" so the user knows something didn't complete
            // (vs. the row appearing to stick around silently). Next
            // manual Run Check or per-row refresh will resolve it.
            guard var current = checkResult else { return }
            if let idx = current.brokenUrls?.firstIndex(where: { $0.id == id }) {
                let prev = current.brokenUrls?[idx].detail ?? ""
                current.brokenUrls?[idx].detail = "recheck failed: \(error.localizedDescription) — last known: \(prev)"
                checkResult = current
            }
        }
    }

    /// Copy a single field of an item to the system clipboard via
    /// the `stash copy` subcommand. Best-effort — errors land in
    /// `self.error` for the same surfacing as other CLI failures.
    func copyItemField(id: String, field: String) {
        Task {
            do {
                try await cli.copyItemField(id: id, field: field)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func deleteItem(id: String) {
        Task {
            do {
                // Find the next item before deleting
                var nextID: String?
                if selectedItemID == id, let idx = items.firstIndex(where: { $0.id == id }) {
                    if idx + 1 < items.count {
                        nextID = items[idx + 1].id
                    } else if idx > 0 {
                        nextID = items[idx - 1].id
                    }
                }
                try await cli.deleteItem(id: id)
                selectedItemID = nextID
                pruneCheckResult(removingIDs: [id])
                loadAll()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// Archive one or more items (soft-delete). Used by Health Check
    /// row context menus and by future bulk operations. Optimistically
    /// removes archived rows from the active health-check result
    /// without re-running the check — re-running re-fetches every URL
    /// in the library, which is expensive. The next manual `Run
    /// Check` is the source of truth.
    func archiveItems(ids: [String]) {
        guard !ids.isEmpty else { return }
        Task {
            do {
                try await cli.archiveItems(ids: ids)
                if ids.contains(selectedItemID ?? "") { selectedItemID = nil }
                pruneCheckResult(removingIDs: Set(ids))
                loadAll()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func unarchiveItems(ids: [String]) {
        guard !ids.isEmpty else { return }
        Task {
            do {
                for id in ids {
                    _ = try await cli.patchItem(id: id, archived: false)
                }
                await MainActor.run {
                    // Force a refresh to pull the newly-unarchived
                    // rows back into whichever non-archive view
                    // the user was in, and clear them from the
                    // active Archive view if that's where we are.
                    refresh()
                }
            } catch {
                await MainActor.run { self.error = error.localizedDescription }
            }
        }
    }

    func handleGlobalAction(_ action: GlobalAction) {
        switch action {
        case .showStats:
            applyNavigation(.stats)
        case .showCheck:
            applyNavigation(.check)
        case .showLogs:
            applyNavigation(.ruleActivity)
        case .showDupes:
            applyNavigation(.dupes)
        case .openDataDir:
            let home = FileManager.default.homeDirectoryForCurrentUser
            let url = home.appending(path: ".stash")
            NSWorkspace.shared.open(url)
        case .backup:
            Task {
                do {
                    try await cli.createBackup(dbOnly: true)
                    flashMessage = "Backup complete ✓"
                } catch {
                    self.error = "Backup failed: \(error.localizedDescription)"
                }
            }
        case .reindex:
            flashMessage = "Reindexing…"
            Task {
                do {
                    try await cli.reindex()
                    flashMessage = "Reindex complete ✓"
                } catch {
                    self.error = "Reindex failed: \(error.localizedDescription)"
                }
            }
        case .cleanOrphans:
            flashMessage = "Scanning for orphans…"
            Task {
                do {
                    let count = try await cli.cleanOrphans()
                    flashMessage = "Deleted \(count) orphaned file(s) ✓"
                } catch {
                    self.error = "Cleanup failed: \(error.localizedDescription)"
                }
            }
        case .sendToPhone:
            guard let item = selectedItem else {
                self.error = "Select an item first to send to a device"
                return
            }
            flashMessage = "Sending \"\(item.title)\"…"
            Task {
                let targets = await PhoneHandoffService.shared.fetchTargets()
                let target = PhoneHandoffService.shared.preferredTarget(for: item.isRecipe, targets: targets)
                let autoCook = PhoneHandoffService.shared.defaultAutoCook(for: item.isRecipe)
                let res = await PhoneHandoffService.shared.send(
                    payload: .from(item: item),
                    push: true,
                    target: target,
                    autoCook: autoCook
                )
                let dest = res.targetName ?? target?.name ?? "device"
                if res.liveDelivered == true {
                    flashMessage = "Opened \"\(item.title)\" live on \(dest) ✓"
                } else if res.pushSent {
                    flashMessage = "Sent \"\(item.title)\" to \(dest) ✓"
                } else if target?.kind == "tablet" {
                    flashMessage = "Queued \"\(item.title)\" for \(dest) ✓"
                } else {
                    flashMessage = "Mobile reader ready for \"\(item.title)\""
                }
            }
        }
    }

    func fixSpelling(itemID: String, text: String) {
        flashMessage = "Fixing spelling…"
        Task {
            do {
                let fixed = try await cli.fixSpelling(text: text)
                _ = try await cli.editItem(id: itemID, note: fixed)
                refresh()
                flashMessage = "Fixed ✓"
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func summarize(itemID: String, text: String) {
        flashMessage = "Summarizing…"
        Task {
            do {
                let summary = try await cli.summarize(text: text)
                _ = try await cli.editItem(id: itemID, note: summary)
                refresh()
                flashMessage = "Summarized ✓"
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func suggestTags(itemID: String, text: String) {
        flashMessage = "Getting tags…"
        Task {
            do {
                let tagsStr = try await cli.suggestTags(text: text)
                let tags = tagsStr.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
                _ = try await cli.editItem(id: itemID, addTags: tags)
                refresh()
                flashMessage = "Suggested: \(tagsStr) ✓"
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// Finds tags that appear as words or phrases within `text`
    /// (case-insensitive). Useful for backfilling tag suggestions
    /// after an identify run without a separate model call.
    func matchTags(in text: String, exclude: [String]) -> [String] {
        let content = text.lowercased()
        let excludeSet = Set(exclude.map { $0.lowercased() })
        
        return tags
            .filter { !excludeSet.contains($0.name.lowercased()) }
            .filter { tag in
                let lowerTag = tag.name.lowercased()
                // Word boundary check
                let pattern = "\\b\(NSRegularExpression.escapedPattern(for: lowerTag))\\b"
                guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else {
                    return false
                }
                let range = NSRange(location: 0, length: content.utf16.count)
                return regex.firstMatch(in: content, options: [], range: range) != nil
            }
            .sorted { $0.name.count > $1.name.count } // Prefer longer matches
            .map { $0.name }
    }

    /// Add (or remove) one tag across many items in a single CLI
    /// call. Used by the sidebar drop-destination (drag items onto
    /// a tag row) and the tag-picker popover. Refreshes the items
    /// list so the new tag appears in row chips immediately.
    /// Add a set of items to a named collection in one CLI call. Used by
    /// the sidebar drag-and-drop receiver — drag rows from the list (or
    /// tiles from the grid / masonry) onto a Collection row to add them
    /// all in one go. Items can belong to multiple collections, so this
    /// is purely additive — no implicit removal from any other collection.
    func bulkAddToCollection(ids: [String], collection: String) {
        guard !ids.isEmpty, !collection.isEmpty else { return }
        Task {
            do {
                try await cli.bulkCollect(ids: ids, collection: collection)
                loadAll()
            } catch { self.error = error.localizedDescription }
        }
    }

    /// Reorder a collection by inserting `droppedIDs` immediately
    /// before `targetID` in the current curated order. Used by drag-
    /// to-reorder in the masonry / list view when the user is
    /// navigated to a collection. Optimistic: updates `items`
    /// in-place and persists via the CLI; refreshes from the store
    /// on success so any rule-driven side effects show up.
    func reorderCollectionInsertBefore(droppedIDs: Set<String>, targetID: String?) {
        guard case .collection(let col) = navigation else { return }
        guard !droppedIDs.isEmpty else { return }
        let current = items
        let filtered = current.filter { !droppedIDs.contains($0.id) }
        let droppedItems = current.filter { droppedIDs.contains($0.id) }

        var newOrder: [StashItem] = []
        var inserted = false
        if let targetID, !droppedIDs.contains(targetID) {
            for item in filtered {
                if item.id == targetID && !inserted {
                    newOrder.append(contentsOf: droppedItems)
                    inserted = true
                }
                newOrder.append(item)
            }
        } else {
            newOrder = filtered
        }
        if !inserted {
            newOrder.append(contentsOf: droppedItems)
        }

        let ids = newOrder.map(\.id)
        items = newOrder
        // Clear drag state synchronously so the ghost preview clears
        // the instant the drop fires. Otherwise we wait for the
        // NSEvent leftMouseUp monitor — which AppKit's drag system
        // sometimes consumes during a drop, leaving the ghost
        // styling stuck until the next user click.
        endDragTracking()
        Task {
            do {
                try await cli.collectionReorder(name: col.name, ids: ids)
                loadAll()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func bulkAddTag(ids: [String], tag: String) {
        guard !ids.isEmpty, !tag.isEmpty else { return }
        Task {
            do {
                try await cli.bulkTag(ids: ids, addTags: [tag])
                loadAll()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func bulkApplyTagChanges(ids: [String], addTags: [String], removeTags: [String]) {
        guard !ids.isEmpty, !addTags.isEmpty || !removeTags.isEmpty else { return }
        Task {
            do {
                try await cli.bulkTag(ids: ids, addTags: addTags, removeTags: removeTags)
                loadAll()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    // MARK: - Thumbnails

    /// Auto-generate a thumbnail for the item from its existing
    /// content (file via QuickLook, video via frame grab, audio via
    /// embedded artwork). Surfaces a friendly error when macOS has
    /// no generator for the file type — common for archives — so
    /// the user understands why nothing changed.
    func generateThumbnail(for item: StashItem) {
        Task {
            do {
                try await generateThumbnailAwaitable(for: item)
            } catch ThumbnailService.SourceError.noContent {
                self.error = "macOS can't preview this file type. Use 'Import…' or drop an image to set a thumbnail manually."
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// Awaitable form of generateThumbnail — used by bulk-fetch
    /// callers that need to know per-item success/failure rather
    /// than relying on the fire-and-forget error binding (which can
    /// only show one error at a time and gets overwritten by
    /// successive failures). Same logic as the fire-and-forget
    /// variant; throws instead of swallowing into self.error.
    func generateThumbnailAwaitable(for item: StashItem) async throws {
        generatingThumbnailIDs.insert(item.id)
        defer { generatingThumbnailIDs.remove(item.id) }
        
        if let rel = item.thumbnailPath,
           let url = FilePathResolver.resolveRelative(rel) {
            ThumbnailCache.shared.invalidate(path: url.path)
        }
        _ = try await ThumbnailService.shared.generate(for: item)
        markThumbnailUpdated(itemID: item.id)
        loadAll()
    }

    /// Set the thumbnail from a user-chosen local file.
    func setThumbnail(itemID: String, fileURL: URL) {
        invalidateCachedThumbnail(itemID: itemID)
        Task {
            do {
                let rel = try await ThumbnailService.shared.setFromFile(fileURL, for: itemID)
                markThumbnailUpdated(itemID: itemID, writtenPath: rel)
                loadAll()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// Set the thumbnail from a remote image URL.
    func setThumbnail(itemID: String, imageURL: URL) {
        invalidateCachedThumbnail(itemID: itemID)
        Task {
            do {
                let rel = try await ThumbnailService.shared.setFromImageURL(imageURL, for: itemID)
                markThumbnailUpdated(itemID: itemID, writtenPath: rel)
                loadAll()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func clearThumbnail(itemID: String) {
        invalidateCachedThumbnail(itemID: itemID)
        Task {
            do {
                try await ThumbnailService.shared.clear(itemID: itemID)
                markThumbnailUpdated(itemID: itemID)
                loadAll()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func invalidateCachedThumbnail(itemID: String, writtenPath: String? = nil) {
        if let item = itemsByID[itemID],
           let rel = item.thumbnailPath,
           let url = FilePathResolver.resolveRelative(rel) {
            ThumbnailCache.shared.invalidate(path: url.path)
        }
        if let writtenPath,
           let url = FilePathResolver.resolveRelative(writtenPath) {
            ThumbnailCache.shared.invalidate(path: url.path)
        }
    }

    private func markThumbnailUpdated(itemID: String, writtenPath: String? = nil) {
        invalidateCachedThumbnail(itemID: itemID, writtenPath: writtenPath)
        thumbnailVersions[itemID, default: 0] += 1
    }

    /// Import a thumbnail by fetching a URL (defaults to item.url).
    /// Goes through the CLI's `stash thumbnail import` for the HTML
    /// scrape and direct-image branches. If the URL points to a
    /// document type the CLI can't render (PDF, Office, video, …),
    /// fall back to a Mac-side path that downloads the file and uses
    /// QuickLook to make a thumbnail.
    func importThumbnail(itemID: String, from: String? = nil) {
        Task {
            do {
                try await importThumbnailAwaitable(itemID: itemID, from: from)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// Awaitable form of importThumbnail — see generateThumbnailAwaitable
    /// for rationale. Routes "unsupported content-type" failures
    /// through the QuickLook fallback the same way the
    /// fire-and-forget variant does, so callers don't have to
    /// reimplement that logic.
    func importThumbnailAwaitable(itemID: String, from: String? = nil) async throws {
        if let item = itemsByID[itemID],
           let rel = item.thumbnailPath,
           let url = FilePathResolver.resolveRelative(rel) {
            ThumbnailCache.shared.invalidate(path: url.path)
        }

        do {
            _ = try await cli.thumbnailImport(id: itemID, from: from)
            markThumbnailUpdated(itemID: itemID)
            loadAll()
        } catch let error as CLIError {
            // Fallback chain when the CLI scrape fails:
            //   - "no thumbnail candidates found" — HTML loaded but
            //     yielded no og:image / twitter:image / in-page <img>.
            //     JS-heavy sites (Amazon product pages, SPAs) hit
            //     this constantly. WKWebView runs the same engine as
            //     Safari and snapshots the rendered viewport, so it
            //     captures what the user actually sees. If WebKit
            //     itself fails (timeout, snapshot null, network
            //     refused), drop through to QuickLook on the raw
            //     HTML as a thinner-but-better-than-nothing last
            //     resort.
            //   - "unsupported content-type" — the URL points at a
            //     non-HTML file (PDF, Office, video, …) that the
            //     scraper can't read but QuickLook can. Skip the
            //     WebKit step here since rendering a non-HTML URL
            //     in WebKit would just download or refuse.
            if case .failed(let msg) = error {
                let lower = msg.lowercased()
                // Trigger WebKit fallback for parsing failures (no tags found) 
                // OR for access denials (403). Real browsers bypass the 403.
                if lower.contains("no thumbnail candidates") ||
                   lower.contains("403") || 
                   lower.contains("forbidden") {
                    if await tryWebKitFallback(itemID: itemID, from: from) {
                        return
                    }
                    await importViaQuickLookFallback(itemID: itemID, from: from)
                    return
                }
                if lower.contains("unsupported content-type") {
                    await importViaQuickLookFallback(itemID: itemID, from: from)
                    return
                }
            }
            throw error
        }
    }

    /// Try the WKWebView render path. Returns true on success so the
    /// caller can short-circuit further fallbacks; on any error we
    /// log to self.error and return false so the caller can try
    /// QuickLook next.
    private func tryWebKitFallback(itemID: String, from: String?) async -> Bool {
        do {
            let item = try await cli.getItem(id: itemID)
            let urlString = (from?.isEmpty == false ? from! : (item.url ?? ""))
            guard let url = URL(string: urlString), !urlString.isEmpty else {
                return false
            }
            _ = try await ThumbnailService.shared.importViaWebKit(url, for: itemID)
            loadAll()
            return true
        } catch {
            // Don't surface — caller will try QuickLook next, which
            // produces its own error if it also fails.
            return false
        }
    }

    /// Resolve the source URL (explicit `from`, else item.url),
    /// hand it to ThumbnailService.importViaQuickLook for download +
    /// QL rendering, and refresh.
    private func importViaQuickLookFallback(itemID: String, from: String?) async {
        do {
            let item = try await cli.getItem(id: itemID)
            let urlString = (from?.isEmpty == false ? from! : (item.url ?? ""))
            guard let url = URL(string: urlString), !urlString.isEmpty else {
                self.error = "No source URL to fetch"
                return
            }
            _ = try await ThumbnailService.shared.importViaQuickLook(url, for: itemID)
            loadAll()
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Bulk delete (permanent). Caller should confirm before invoking.
    /// Same optimistic-prune semantics as `archiveItems`.
    func deleteItems(ids: [String]) {
        guard !ids.isEmpty else { return }
        Task {
            do {
                try await cli.bulkDelete(ids: ids)
                if ids.contains(selectedItemID ?? "") { selectedItemID = nil }
                pruneCheckResult(removingIDs: Set(ids))
                loadAll()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// Remove the given item ids from every list inside the active
    /// `checkResult`. Called after archive/delete/url-fix so the
    /// rows disappear immediately without a full re-check.
    private func pruneCheckResult(removingIDs ids: Set<String>) {
        guard var current = checkResult else { return }
        current.brokenUrls?.removeAll { ids.contains($0.id) }
        current.missingFiles?.removeAll { ids.contains($0.id) }
        if var groups = current.duplicateHashes {
            for i in groups.indices {
                groups[i].items.removeAll { ids.contains($0.id) }
            }
            // Drop dupe groups that no longer have ≥2 members.
            groups.removeAll { $0.items.count < 2 }
            current.duplicateHashes = groups
        }
        checkResult = current
    }

    func refetchURLContent(id: String) {
        Task {
            do {
                _ = try await cli.refreshItem(id: id)
                loadAll()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func openItem(id: String) {
        Task {
            do {
                try await cli.openItem(id: id)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func linkItems(from: String, to: String, label: String? = nil, directed: Bool = false) {
        Task {
            do {
                try await cli.linkItems(from: from, to: to, label: label, directed: directed)
                loadAll()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func unlinkItems(idA: String, idB: String) {
        Task {
            do {
                try await cli.unlinkItems(idA: idA, idB: idB)
                loadAll()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func renameTag(old: String, new: String) {
        Task {
            do {
                try await cli.renameTag(old: old, new: new)
                if filterTags.contains(old) {
                    filterTags.remove(old)
                    filterTags.insert(new)
                }
                loadAll()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func createCollection(name: String, description: String?) {
        Task {
            do {
                _ = try await cli.createCollection(name: name, description: description)
                loadAll()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func deleteCollection(name: String) {
        Task {
            do {
                try await cli.deleteCollection(name: name)
                loadAll()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// Fold one or more collections into a survivor. CLI runs the
    /// operation in a transaction; we just reload top-level state
    /// afterward so the sidebar reflects the new shape.
    func mergeCollections(survivor: String, others: [String]) async {
        guard !others.isEmpty else { return }
        do {
            try await cli.mergeCollections(survivor: survivor, others: others)
            loadAll()
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
        }
    }

    /// Add items from sources (Static or Smart) to one or more
    /// Static destinations, optionally creating a new destination
    /// inline. Idempotent on the CLI side — items already in a
    /// destination collapse silently.
    func addItemsToCollections(
        from sources: [String],
        to destinations: [String],
        createNew: String?,
        newDescription: String?
    ) async {
        do {
            try await cli.addItemsToCollections(
                from: sources,
                to: destinations,
                createNew: createNew,
                newDescription: newDescription
            )
            loadAll()
        } catch {
            self.error = (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
        }
    }

    // MARK: - Rules

    func loadRules() {
        guard !disableCLIFetch else { return }
        Task {
            rulesLoading = true
            defer { rulesLoading = false }
            do {
                rules = try await cli.listRules()
                rulesError = nil
            } catch {
                rulesError = error.localizedDescription
            }
        }
    }

    /// Begin a new-rule draft. Sets `draftRule` to a blank Rule and
    /// selects it via the `__new__` sentinel so the detail pane shows the
    /// form. The draft persists across selection changes until saved or
    /// discarded.
    func startNewRuleDraft() {
        let blank = Rule(
            name: "",
            enabled: nil,
            match: RuleMatch(),
            actions: [RuleAction()]
        )
        draftRule = blank
        selectedRuleName = "__new__"
    }

    /// Begin a new-rule draft pre-populated from a Suggest-Rules
    /// proposal. Switches navigation to the Rules section and selects
    /// the draft sentinel so the detail pane immediately shows the
    /// editor with the proposal filled in. Nothing is written to
    /// rules.yaml until the user clicks Create in the editor — Cancel
    /// discards entirely.
    func startRuleDraft(from rule: Rule) {
        draftRule = rule
        selectedRuleName = "__new__"
        navigation = .rules
    }

    func discardDraft() {
        draftRule = nil
        if selectedRuleName == "__new__" {
            selectedRuleName = nil
        }
    }

    func saveRule(_ rule: Rule) {
        Task {
            do {
                try await cli.saveRule(rule)
                rules = try await cli.listRules()
                draftRule = nil
                selectedRuleName = rule.name
                rulesError = nil
            } catch {
                rulesError = "Failed to save \(rule.name): \(error.localizedDescription)"
            }
        }
    }

    func deleteRule(name: String) {
        Task {
            do {
                try await cli.removeRule(name: name)
                rules = try await cli.listRules()
                if selectedRuleName == name { selectedRuleName = nil }
                rulesError = nil
            } catch {
                rulesError = "Failed to delete \(name): \(error.localizedDescription)"
            }
        }
    }

    /// Rename a rule. Re-selects the renamed rule and refreshes the
    /// activity feed so per-rule history stays attached after the log
    /// rewrite. Errors land in `rulesError`.
    func renameRule(oldName: String, newName: String) {
        Task {
            do {
                try await cli.renameRule(oldName: oldName, newName: newName)
                rules = try await cli.listRules()
                if selectedRuleName == oldName {
                    selectedRuleName = newName
                }
                // Reload activity so any open feed picks up the rewritten
                // rule names.
                loadRuleEvents()
                rulesError = nil
            } catch {
                rulesError = "Failed to rename \(oldName) → \(newName): \(error.localizedDescription)"
            }
        }
    }

    /// Load activity-log events with the given filters. `since` accepts
    /// the same syntax as `stash rules log --since` (`30m`, `1h`, `7d`,
    /// `1w`). Errors land in `ruleEventsError` so the view can surface
    /// them without crashing.
    func loadRuleEvents(
        type: RuleEvent.EventType? = nil,
        rule: String? = nil,
        since: String? = nil,
        limit: Int = 200
    ) {
        guard !disableCLIFetch else { return }
        Task {
            ruleEventsLoading = true
            defer { ruleEventsLoading = false }
            do {
                ruleEvents = try await cli.listRuleEvents(
                    type: type, rule: rule, limit: limit, since: since
                )
                ruleEventsError = nil
            } catch {
                ruleEventsError = error.localizedDescription
            }
        }
    }

    func setRuleEnabled(name: String, enabled: Bool) {
        Task {
            do {
                try await cli.setRuleEnabled(name: name, enabled: enabled)
                if let idx = rules.firstIndex(where: { $0.name == name }) {
                    rules[idx].enabled = enabled
                }
            } catch {
                rulesError = "Failed to toggle \(name): \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Stats & Check

    func loadStats() {
        guard !disableCLIFetch else { return }
        Task {
            do {
                statsData = try await cli.stats()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func runCheck() {
        guard !disableCLIFetch, !isCheckRunning else { return }
        Task {
            isCheckRunning = true
            error = nil
            checkResult = CheckResult()
            do {
                for try await event in cli.checkStream() {
                    apply(event)
                }
            } catch {
                self.error = error.localizedDescription
            }
            isCheckRunning = false
        }
    }

    func deleteOrphanedFiles(relativePaths: [String]) {
        let filesDir = (NSString(string: "~/.stash/files") as NSString).expandingTildeInPath
        Task {
            for rel in relativePaths {
                let abs = (filesDir as NSString).appendingPathComponent(rel)
                try? FileManager.default.removeItem(atPath: abs)
            }
            // Optimistically prune the results so the UI updates
            // immediately without a full re-scan (which is slow).
            if var current = checkResult, let orphans = current.orphanedFiles {
                let set = Set(relativePaths)
                current.orphanedFiles = orphans.filter { !set.contains($0) }
                checkResult = current
            }
        }
    }

    private func apply(_ event: CheckEvent) {
        var result = checkResult ?? CheckResult()
        switch event.type {
        case "broken_url":
            if let issue = event.issue {
                var list = result.brokenUrls ?? []
                list.append(issue)
                result.brokenUrls = list
            }
        case "missing_file":
            if let issue = event.issue {
                var list = result.missingFiles ?? []
                list.append(issue)
                result.missingFiles = list
            }
        case "orphaned_file":
            if let path = event.path {
                var list = result.orphanedFiles ?? []
                list.append(path)
                result.orphanedFiles = list
            }
        case "duplicate_group":
            if let group = event.group {
                var list = result.duplicateHashes ?? []
                list.append(group)
                result.duplicateHashes = list
            }
        default:
            // phase_start, progress, done — no accumulation needed.
            break
        }
        checkResult = result
    }

    // MARK: - Saved Searches

    func loadSavedSearches() {
        Task {
            do {
                savedSearches = try await cli.listSavedSearches()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func runSavedSearch(name: String) {
        Task {
            isLoading = true
            error = nil
            do {
                items = try await cli.runSavedSearch(name: name)
                applySortMode()
            } catch {
                self.error = error.localizedDescription
            }
            isLoading = false
        }
    }

    func deleteSavedSearch(name: String) {
        Task {
            do {
                try await cli.deleteSavedSearch(name: name)
                loadSavedSearches()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// Create or update a Smart Collection from the Mac UI. When
    /// `originalName` differs from `name`, the saved search is
    /// renamed in place first (atomic UPDATE on saved_searches.name)
    /// before the upsert applies the rest of the filter changes.
    /// Calls back on the main actor with `nil` on success or a
    /// human-readable error string.
    func saveSearchFromMac(
        name: String,
        originalName: String? = nil,
        query: String,
        filter: SavedSearch.SearchFilter,
        completion: @escaping (String?) -> Void
    ) {
        Task {
            do {
                if let original = originalName, !original.isEmpty, original != name {
                    try await cli.renameSavedSearch(oldName: original, newName: name)
                }
                try await cli.saveSearch(name: name, query: query, filter: filter)
                loadSavedSearches()
                completion(nil)
            } catch {
                completion(error.localizedDescription)
            }
        }
    }

    // MARK: - Duplicates

    func loadDupes() {
        guard !isDupeRunning else { return }
        Task {
            isDupeRunning = true
            error = nil
            do {
                dupeResults = try await cli.dupes()
            } catch {
                self.error = error.localizedDescription
            }
            isDupeRunning = false
        }
    }

    func markSeen(_ id: String) {
        updatedItemIDs.remove(id)
        if seenItemIDs.insert(id).inserted {
            seenWrapper(for: id).isUnseen = false
            // Keep the set from growing unbounded — trim to last 2000
            if seenItemIDs.count > 2000 {
                seenItemIDs = Set(Array(seenItemIDs).suffix(1500))
            }
            
            // Debounce the save to UserDefaults to avoid blocking the main thread
            // on every arrow-key navigation or quick click.
            lastSeenSaveTask?.cancel()
            lastSeenSaveTask = Task {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                let array = Array(seenItemIDs)
                UserDefaults.standard.set(array, forKey: "seenItemIDs")
            }
        }
    }

    func isUnseen(_ id: String) -> Bool {
        seenWrapper(for: id).isUnseen
    }

    func hasUpdate(_ id: String) -> Bool {
        updatedItemIDs.contains(id)
    }

    func addTagToItem(id: String, tag: String) {
        Task {
            do {
                let updated = try await cli.editItem(id: id, addTags: [tag])
                if let idx = self.items.firstIndex(where: { $0.id == id }) {
                    self.items[idx] = updated
                }
                if self.fetchedItem?.id == id {
                    self.fetchedItem = updated
                }
                loadAll()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func addTagsToItem(id: String, tags: [String]) {
        Task {
            do {
                let updated = try await cli.editItem(id: id, addTags: tags)
                if let idx = self.items.firstIndex(where: { $0.id == id }) {
                    self.items[idx] = updated
                }
                if self.fetchedItem?.id == id {
                    self.fetchedItem = updated
                }
                loadAll()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func addCollectionsToItem(id: String, collections: [String]) {
        Task {
            do {
                // CLI edit -c is additive but only supports one at a time.
                // Call sequentially to ensure all are added.
                var lastUpdated: StashItem? = nil
                for col in collections {
                    lastUpdated = try await cli.editItem(id: id, collection: col)
                }
                if let updated = lastUpdated {
                    if let idx = self.items.firstIndex(where: { $0.id == id }) {
                        self.items[idx] = updated
                    }
                    if self.fetchedItem?.id == id {
                        self.fetchedItem = updated
                    }
                }
                loadAll()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// Toggle the canonical favorite tag (see `FavoriteTag.name`)
    /// on an item. Idempotent — passing `true` adds the tag,
    /// `false` removes it; the CLI's edit verb is a no-op if the
    /// tag is already in the requested state. Drives the star
    /// button in the detail toolbar (⌘F) and the row indicator
    /// in the list view.
    func setFavorite(itemID: String, favorite: Bool) {
        Task {
            do {
                let updated = try await cli.editItem(
                    id: itemID,
                    addTags: favorite ? [FavoriteTag.name] : [],
                    removeTags: favorite ? [] : [FavoriteTag.name]
                )
                if let idx = self.items.firstIndex(where: { $0.id == itemID }) {
                    self.items[idx] = updated
                }
                if self.fetchedItem?.id == itemID {
                    self.fetchedItem = updated
                }
                loadAll()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// Focus an item by id. Sets BOTH the focus id (drives the
    /// detail pane) and the multi-selection set (drives the list-row
    /// highlight). The List binds to selectedItems, so without the
    /// Set the row never lights up after a programmatic selection.
    ///
    /// `revealInList` controls the navigation switch. Default is
    /// false because Health Check / Dupes / Suggest Rules want to
    /// show the item in the detail pane WITHOUT yanking the user
    /// out of those views. Pass true from QuickSearchView's
    /// commit-result path so a global search hit lands in the list
    /// where the highlight is visible.
    func getItem(id: String) async throws -> StashItem {
        let updated = try await cli.getItem(id: id)
        await MainActor.run {
            if let idx = self.items.firstIndex(where: { $0.id == id }) {
                self.items[idx] = updated
            }
            if self.fetchedItem?.id == id {
                self.fetchedItem = updated
            }
        }
        return updated
    }

    func selectItemByID(_ id: String, revealInList: Bool = false) {
        selectedItemID = id
        selectedItems = [id]

        if revealInList {
            let visibleHere = items.contains(where: { $0.id == id })
            if !visibleHere && navigation != .allItems {
                navigation = .allItems
            }
            pendingRevealID = id
            revealTrigger &+= 1
        }

        if items.first(where: { $0.id == id }) == nil {
            Task {
                do {
                    fetchedItem = try await cli.getItem(id: id)
                } catch {
                    self.error = error.localizedDescription
                }
            }
        }
    }

    func dismissDupeGroup(_ group: DupeResult) {
        let ids = group.items.map(\.id)
        Task {
            do {
                // Dismiss all pairs in the group
                for i in 0..<ids.count {
                    for j in (i+1)..<ids.count {
                        try await cli.dismissDupePair(idA: ids[i], idB: ids[j])
                    }
                }
                // Remove the group from results
                dupeResults.removeAll { $0.id == group.id }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func deleteItemFromDupes(id: String) {
        // Find the title before deleting for the flash message
        let title = dupeResults.flatMap(\.items).first { $0.id == id }?.title ?? shortID(id)
        Task {
            do {
                try await cli.deleteItem(id: id)
                // Remove the item from dupe results locally
                for i in dupeResults.indices.reversed() {
                    dupeResults[i].items.removeAll { $0.id == id }
                    if dupeResults[i].items.count < 2 {
                        dupeResults.remove(at: i)
                    }
                }
                if selectedItemID == id {
                    selectedItemID = nil
                    fetchedItem = nil
                }
                flashMessage = "Deleted \"\(title)\""
                Task {
                    try? await Task.sleep(for: .seconds(3))
                    if flashMessage?.contains(title) == true {
                        flashMessage = nil
                    }
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func shortID(_ id: String) -> String {
        String(id.prefix(10))
    }

    // MARK: - Bulk Operations

    func bulkTag(addTags: [String] = [], removeTags: [String] = []) {
        let ids = Array(selectedItems)
        guard !ids.isEmpty else { return }
        Task {
            do {
                try await cli.bulkTag(ids: ids, addTags: addTags, removeTags: removeTags)
                selectedItems.removeAll()
                loadAll()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func bulkDelete() {
        let ids = Array(selectedItems)
        guard !ids.isEmpty else { return }
        Task {
            do {
                try await cli.bulkDelete(ids: ids)
                selectedItems.removeAll()
                if let sel = selectedItemID, ids.contains(sel) {
                    selectedItemID = nil
                }
                loadAll()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func bulkCollect(collection: String, remove: Bool = false) {
        let ids = Array(selectedItems)
        guard !ids.isEmpty else { return }
        Task {
            do {
                try await cli.bulkCollect(ids: ids, collection: collection, remove: remove)
                selectedItems.removeAll()
                loadAll()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func toggleSelection(_ id: String) {
        if selectedItems.contains(id) {
            selectedItems.remove(id)
        } else {
            selectedItems.insert(id)
        }
    }

    func selectAll() {
        selectedItems = Set(items.map(\.id))
    }

    func clearSelection() {
        selectedItems.removeAll()
    }

    func filterByTag(_ name: String, additive: Bool = false) {
        if additive {
            // Cmd+Click: toggle this tag in the multi-selection
            if filterTags.contains(name) {
                filterTags.remove(name)
            } else {
                filterTags.insert(name)
            }
            filterType = nil
            filterCollection = nil
            searchQuery = ""
            if filterTags.isEmpty && navigation != .tagGraph {
                suppressNavigationChange = true
                navigation = .allItems
                suppressNavigationChange = false
            }
            refresh()
            return
        }

        // Regular click: if already the sole filter, deselect
        if filterTags == [name] {
            filterTags = []
            searchQuery = ""
            if navigation != .tagGraph {
                suppressNavigationChange = true
                navigation = .allItems
                suppressNavigationChange = false
            }
            refresh()
            return
        }

        // Regular click: replace selection with just this tag
        filterType = nil
        filterTags = [name]
        filterCollection = nil
        searchQuery = ""
        if navigation != .tagGraph {
            let tag = tags.first(where: { $0.name == name }) ?? StashTag(id: 0, name: name)
            suppressNavigationChange = true
            navigation = .tag(tag)
            suppressNavigationChange = false
        }
        refresh()
    }

    func handleNavigationChange(_ item: NavigationItem) {
        guard !suppressNavigationChange else { return }
        // Re-route to applyNavigation so back/forward restorations
        // skip the normal "user-initiated change, clear filter state"
        // pipeline that lives there.
        if isApplyingNavigationHistory { return }
        applyNavigation(item)
    }

    // MARK: - Trip suggestions

    /// Refresh `moments` from the CLI. If `forceReload` is
    /// false AND there's already a cached set loaded with the same
    /// scope (scanAll), this is a no-op — the user is revisiting the
    /// view via back/forward and the cards should appear instantly
    /// rather than waiting for a re-fetch. The explicit Refresh
    /// button passes forceReload=true.
    func loadMoments(scanAll: Bool, forceReload: Bool = false) async {
        guard !disableCLIFetch else { return }
        if !forceReload,
           !moments.isEmpty,
           momentsScanAll == scanAll {
            return
        }
        momentsLoading = true
        momentsError = nil
        defer { momentsLoading = false }
        do {
            let fresh = try await StashCLI.shared.momentSuggestions(scanAll: scanAll)
            moments = fresh.sorted { $0.start > $1.start }
            momentsScanAll = scanAll
            // Reconcile the focused suggestion with what came back.
            // If it's gone (accepted into a collection, scope
            // shrunk), fall forward to the first remaining one so
            // the detail pane stays useful instead of going blank.
            if let current = selectedMoment,
               !fresh.contains(where: { $0.id == current.id }) {
                selectedMoment = fresh.first
            } else if selectedMoment == nil {
                selectedMoment = fresh.first
            }
            // Hint enrichment runs in a separate task so the
            // cards render immediately and the badges fade in as
            // results land. Force-reloads also reset the hint
            // dict; cache hits inside MomentVision keep per-item
            // results across runs even when the hint dict is
            // cleared at the cluster level.
            if forceReload {
                momentVisionHints.removeAll()
            }
            Task { await refreshMomentVisionHints(for: fresh) }
        } catch {
            momentsError = (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
            moments = []
        }
    }

    /// Run Apple's on-device scene classifier across each Moment
    /// cluster, write the dominant label (when coverage clears the
    /// threshold) into `momentVisionHints`. Per-cluster; the
    /// SuggestionCard reads the dict and renders a small ✨ badge.
    private func refreshMomentVisionHints(for suggestions: [StashCLI.MomentSuggestion]) async {
        for suggestion in suggestions {
            // Skip already-hinted clusters unless they re-clustered
            // (different signature = different items = re-run).
            if momentVisionHints[suggestion.signature] != nil { continue }
            if let hint = await MomentVision.enrich(suggestion) {
                momentVisionHints[suggestion.signature] = hint
            }
        }
    }

    // MARK: - Back / forward navigation

    var canGoBack: Bool { !navigationHistory.isEmpty }
    var canGoForward: Bool { !navigationForward.isEmpty }

    /// Snapshot of the right-now navigation state. Used both by the
    /// recordNavigationHistory push and the goBack/goForward shuttle.
    private func currentNavigationSnapshot() -> NavigationSnapshot {
        NavigationSnapshot(
            navigation: navigation,
            selectedItemID: selectedItemID,
            selectedMoment: selectedMoment,
            selectedMomentItemIDs: selectedMomentItemIDs
        )
    }

    /// Push the current state onto the history stack so a subsequent
    /// drill-down (e.g. opening an item from the Trips detail grid)
    /// has somewhere to go back to. Clears the forward stack — a new
    /// branch invalidates any redo path. Idempotent against the
    /// most-recent snapshot so repeat pushes don't bloat history.
    func recordNavigationHistory() {
        let snap = currentNavigationSnapshot()
        if let last = navigationHistory.last, last == snap { return }
        navigationHistory.append(snap)
        navigationForward.removeAll()
        // Cap depth — 50 entries is plenty for "I want to back out of
        // a few drill-downs" without growing unbounded.
        if navigationHistory.count > 50 {
            navigationHistory.removeFirst(navigationHistory.count - 50)
        }
    }

    /// Pop the most recent history entry and restore it; push the
    /// current state onto the forward stack so the user can redo.
    func goBack() {
        guard let prev = navigationHistory.popLast() else { return }
        navigationForward.append(currentNavigationSnapshot())
        applyNavigationSnapshot(prev)
    }

    /// Inverse of goBack — re-apply a snapshot from the forward
    /// stack and push the current state back onto history.
    func goForward() {
        guard let next = navigationForward.popLast() else { return }
        navigationHistory.append(currentNavigationSnapshot())
        applyNavigationSnapshot(next)
    }

    /// Drive the navigation + selection state directly to a snapshot.
    /// Sets `isApplyingNavigationHistory` so the .onChange handlers
    /// on `navigation` don't trigger their normal "you switched
    /// sections, clear out filter state" cleanup — back/forward needs
    /// to restore the prior state intact.
    private func applyNavigationSnapshot(_ snapshot: NavigationSnapshot) {
        isApplyingNavigationHistory = true
        suppressNavigationChange = true
        defer {
            suppressNavigationChange = false
            // Defer clearing the history flag so any .onChange that
            // fires from the navigation write sees it still set.
            Task { @MainActor in
                self.isApplyingNavigationHistory = false
            }
        }
        if let nav = snapshot.navigation {
            navigation = nav
        }
        selectedItemID = snapshot.selectedItemID
        selectedMoment = snapshot.selectedMoment
        selectedMomentItemIDs = snapshot.selectedMomentItemIDs
    }

    func applyNavigation(_ item: NavigationItem) {
        suppressNavigationChange = true
        defer { suppressNavigationChange = false }
        navigation = item

        if let savedMode = sectionViewModes[item.persistenceKey] {
            viewMode = savedMode
        } else {
            viewMode = .list
        }

        switch item {
        case .tagGraph:
            // Keep current filter state — the graph view manages its own filtering
            return
        case .stats:
            loadStats()
            return
        case .check:
            selectedItemID = nil
            return
        case .dupes:
            loadDupes()
            return
        case .savedSearch(let ss):
            runSavedSearch(name: ss.name)
            return
        default:
            filterType = nil
            filterTags = []
            filterCollection = nil
            searchQuery = ""
        }

        switch item {
        case .allItems:
            break
        case .type(let t):
            filterType = t
        case .tag(let t):
            filterTags = [t.name]
        case .collection(let c):
            filterCollection = c.name
            // Bump view_count for the Frequent sort, but only when
            // it's a user-initiated nav (not the history restore
            // path — going Back/Forward shouldn't inflate the
            // "frequently accessed" count).
            if !isApplyingNavigationHistory {
                touchCollection(name: c.name)
            }
        case .archive, .starred, .tagGraph, .stats, .check, .dupes, .savedSearch, .rules, .ruleActivity, .inbox, .moments:
            break
        }
        refresh()
    }

    // MARK: - Inbox

    /// Load all three Inbox sections in parallel (feed candidates,
    /// read/watch queue, resurface picks). Idempotent; safe to call
    /// on view appear and after polls/triage actions.
    ///
    /// Queue slice is intentionally tiny — top 2 newest + bottom 1
    /// oldest = 3 max. Recent commitments stay visible *and* an old
    /// debt rotates back as a nag. The "Show all" header link opens
    /// the full list filtered to both queue tags.
    func loadInbox() {
        guard !disableCLIFetch else { return }
        Task {
            do {
                async let cands = cli.listFeedCandidates(state: "unread", limit: 200)
                async let queueAll = cli.listReadWatchQueue(limit: 500)
                async let picks = cli.pickResurfaceItems(limit: 8)
                self.feedCandidates = try await cands
                self.queueItems     = pickQueueSlice(try await queueAll)
                self.resurfaceItems = try await picks
                publishWidgetSnapshotIfUnfiltered()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// Compose the inbox queue from a full sorted-newest-first list:
    /// 2 newest + 1 oldest, deduped, capped at 3 total. Returns the
    /// full list verbatim when there are <=3 items overall.
    private func pickQueueSlice(_ all: [StashItem]) -> [StashItem] {
        guard all.count > 3 else { return all }
        let newest = Array(all.prefix(2))
        let oldest = all.last!
        // Dedup just in case the oldest happens to be in the newest
        // slice (impossible at count > 3 but cheap insurance).
        if newest.contains(where: { $0.id == oldest.id }) {
            return newest
        }
        return newest + [oldest]
    }

    /// Switch the items list to All Items filtered by the queue tags
    /// (OR semantics — items with either tag are shown). Used by the
    /// Inbox's "Show all" link to take the user from the tiny slice
    /// to the full list.
    ///
    /// Sets the search query rather than `filterTags` directly so the
    /// active filter is visible in the search box — `fetchFilteredItems`
    /// extracts `tag:...` tokens and merges them into the tag filter at
    /// query time. Navigation change runs first; SwiftUI's `.onChange`
    /// fires `applyNavigation(.allItems)` which clears filters, so the
    /// query set is deferred to the next main-actor tick to land
    /// AFTER that reset.
    func showReadWatchList() {
        navigation = .allItems
        Task { @MainActor in
            filterTags = []
            filterType = nil
            filterCollection = nil
            searchQuery = "tag:read-later tag:watch-later"
            refresh()
        }
    }

    /// "Mark done" for a queue item: removes whichever of the queue
    /// tags (`read-later`, `watch-later`) the item currently has, then
    /// reloads the Inbox so the row drops out.
    func markQueueItemDone(_ item: StashItem) {
        let queueTags = ["read-later", "watch-later"]
        let toRemove = (item.tags ?? []).map(\.name).filter { queueTags.contains($0) }
        
        Task {
            do {
                // 1. Remove triage tags via editItem
                if !toRemove.isEmpty {
                    _ = try await cli.editItem(id: item.id, removeTags: toRemove)
                }
                
                // 2. Archive the item via archiveItems (this moves it to processed)
                _ = try await cli.archiveItems(ids: [item.id])
                
                // 3. Force a reload of ALL data to ensure the item drops out of the main list
                self.loadAll()
                self.loadInbox()
                
                // Also update local reference if it's still floating around
                if let i = items.firstIndex(where: { $0.id == item.id }) {
                    items[i].archived = true
                }
                
                ToastCenter.shared.show("Processsed and archived", kind: .success)
            } catch {
                self.error = "Mark Done failed: \(error.localizedDescription)"
                ToastCenter.shared.show("Archive failed", kind: .error)
            }
        }
    }

    /// Fire `stash feeds refresh` and re-load the Inbox. Used by the
    /// auto-poll timer, the manual refresh button, and (optionally)
    /// the menubar quick-action.
    func pollFeeds() {
        guard !disableCLIFetch else { return }
        Task {
            do {
                try await cli.refreshFeeds()
                self.lastFeedPoll = Date()
                self.loadInbox()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// Install / restart the in-app polling timer. Reads
    /// `feedPollIntervalMinutes` from UserDefaults; 0 means disabled
    /// (the user delegated polling to Runbook). Default is 30
    /// minutes when unset.
    func startFeedPollTimer() {
        guard !disableCLIFetch else { return }
        feedPollTimer?.invalidate()
        feedPollTimer = nil
        let stored = UserDefaults.standard.object(forKey: "feedPollIntervalMinutes") as? Int
        let minutes = stored ?? 30
        guard minutes > 0 else { return }
        let timer = Timer(timeInterval: TimeInterval(minutes * 60), repeats: true) { [weak self] _ in
            Task { @MainActor in self?.pollFeeds() }
        }
        RunLoop.main.add(timer, forMode: .common)
        feedPollTimer = timer
        // Fire one immediate poll so a fresh launch fills the inbox
        // without waiting for the first interval to elapse.
        pollFeeds()
    }

    func stopFeedPollTimer() {
        feedPollTimer?.invalidate()
        feedPollTimer = nil
    }

    /// Triage actions used by InboxView; thin wrappers around StashCLI
    /// that refresh the local cache after a successful CLI call.

    func stashCandidate(_ c: FeedCandidate, extraTags: [String] = []) {
        Task {
            do {
                _ = try await cli.stashFeedCandidate(id: c.id, extraTags: extraTags)
                self.loadInbox()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func dismissCandidate(_ c: FeedCandidate) {
        Task {
            do {
                try await cli.dismissFeedCandidate(id: c.id)
                self.loadInbox()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func snoozeCandidate(_ c: FeedCandidate, duration: String) {
        Task {
            do {
                try await cli.snoozeFeedCandidate(id: c.id, duration: duration)
                self.loadInbox()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func dismissResurface(_ item: StashItem) {
        Task {
            do {
                try await cli.dismissResurfaceItem(id: item.id)
                self.loadInbox()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    func snoozeResurface(_ item: StashItem, duration: String) {
        Task {
            do {
                try await cli.snoozeResurfaceItem(id: item.id, duration: duration)
                self.loadInbox()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// IDs currently being identified (right-click → Identify with
    /// the active AI provider). The detail pane reads this to show a
    /// small spinner next to the title while the call's in flight.
    var identifyingItemIDs: Set<String> = []

    /// IDs currently generating thumbnails. Drives a spinner overlay on
    /// their grid/list tiles.
    var generatingThumbnailIDs: Set<String> = []
    /// Per-item monotonic counter bumped whenever a thumbnail is replaced,
    /// imported, generated, or cleared. Forces `ThumbnailTile` to reload even
    /// when the new thumbnail overwrites the exact same relative file path.
    var thumbnailVersions: [String: Int] = [:]

    /// Set when the most-recent identify call exhausted its retry
    /// budget AND was due to a transient/recoverable cause (model
    /// overloaded, rate limited, network blip). Holding a closure
    /// here lets the error alert offer a single-click "Retry" so
    /// the user doesn't have to right-click → Identify again to
    /// kick off another round of attempts. Cleared on success,
    /// on manual retry, and when the alert is dismissed.
    var identifyRetry: (() -> Void)?

    /// Right-click → Identify with <provider> on an image item.
    /// Reads the image bytes from the local file store, sends them
    /// to the active AI provider with the user's configured prompt
    /// + key, parses the response, then updates the item:
    ///   - Title is filled only when currently blank (don't clobber
    ///     a user-typed value).
    ///   - Notes gets the new prose appended below any existing
    ///     notes, separated by a blank line.
    /// All errors land in `self.error` via the standard alert path.
    func identifyImageItem(id: String, with prefs: AIPrefsStore) {
        guard let item = items.first(where: { $0.id == id })
                ?? fetchedItem.flatMap({ $0.id == id ? $0 : nil })
        else {
            self.error = "Item not found."
            return
        }
        guard item.type == .image else {
            self.error = "Identify only works on image items."
            return
        }
        let provider = prefs.activeProvider
        let key = prefs.apiKey
        guard !key.isEmpty else {
            self.error = "Set a \(provider.displayName) API key in Settings → AI first."
            return
        }
        guard let storePath = item.storePath, !storePath.isEmpty,
              let url = FilePathResolver.resolve(storePath: storePath)
        else {
            self.error = "Couldn't resolve the image file on disk."
            return
        }
        let mime = item.mimeType ?? "image/jpeg"
        var prompt = prefs.promptText
        if let loc = item.location, (loc.lat != 0 || loc.lon != 0) {
            prompt += "\n\nLocation context: GPS coordinates (\(loc.lat), \(loc.lon))"
        }
        // Collect the primary blob plus every attached file in
        // carousel order. Multi-photo items (mushroom top/side/
        // bottom, flower-plus-leaves) identify much better when
        // the model sees every angle in one request.
        let attachedURLs: [(URL, String)] = (item.files ?? []).compactMap { f in
            FilePathResolver.resolve(storePath: f.storePath).map { ($0, f.mimeType ?? "image/jpeg") }
        }

        identifyingItemIDs.insert(id)
        // Fresh invocation clears any prior Retry closure — only the
        // most recent failure should be retryable. (The previous
        // closure may have captured stale prefs anyway.)
        identifyRetry = nil
        let shortened = shortID(id)
        flashMessage = "Identifying \(shortened) with \(provider.displayName)…"

        Task { [weak self] in
            defer { Task { @MainActor in self?.identifyingItemIDs.remove(id) } }

            // Retry policy: transient errors (HTTP 503 / 429 / network
            // blips) get up to 5 automatic retries with progressive
            // backoff (3s, 7s, 15s, 30s, 60s) — total ~2 minutes of
            // waiting. Most Gemini overload windows clear inside
            // that envelope. Permanent errors (bad key, quota
            // exceeded) skip the retry loop and surface
            // immediately. Once the budget is exhausted, the final
            // error is rewritten to a friendlier sentence AND the
            // store stashes a Retry closure so the alert can offer
            // a one-click re-attempt.
            let backoffs: [UInt64] = [
                3_000_000_000,
                7_000_000_000,
                15_000_000_000,
                30_000_000_000,
                60_000_000_000,
            ]
            var attempt = 0
            var lastError: Error? = nil
            while attempt <= backoffs.count {
                do {
                    // `op://` references resolve here, just before the
                    // network call — the actual secret never leaves
                    // 1Password's keychain.
                    let resolvedKey = try await AIKeyResolver.resolve(key)
                    let resolvedPaidKey = prefs.hasPaidKey ? try? await AIKeyResolver.resolve(prefs.paidApiKey) : nil
                    var media: [AIMedia] = []
                    let primaryBytes = try Data(contentsOf: url)
                    media.append(AIMedia(data: primaryBytes, mimeType: mime))
                    for (fileURL, fileMime) in attachedURLs {
                        let data = try Data(contentsOf: fileURL)
                        media.append(AIMedia(data: data, mimeType: fileMime))
                    }
                    // Only downscale when bundling multiple — a single
                    // media item at native quality gives the model the most
                    // detail and has always fit fine in the request
                    // budget. Stored blobs are never modified by this.
                    let sendMedia = media.count > 1
                        ? media.map { downscaleForIdentify($0) }
                        : media
                    let result = try await provider.identify(
                        apiKey: resolvedKey,
                        paidApiKey: resolvedPaidKey,
                        isFailoverApproved: prefs.isFailoverApproved,
                        media: sendMedia,
                        promptText: prompt
                    )
                    await self?.applyIdentifyResult(itemID: id, result: result)
                    return
                } catch {
                    lastError = error
                    if isTransientIdentifyError(error), attempt < backoffs.count {
                        // Surface a quieter status while we wait so the
                        // user knows it's still trying.
                        await MainActor.run { [weak self] in
                            self?.flashMessage =
                                "Identifying \(shortened) with \(provider.displayName)… (\(provider.displayName) is busy, retrying)"
                        }
                        try? await Task.sleep(nanoseconds: backoffs[attempt])
                        attempt += 1
                        continue
                    }
                    break
                }
            }

            if let failoverErr = lastError as? GeminiFailoverApprovalRequiredError {
                await MainActor.run { [weak self] in
                    self?.flashMessage = nil
                    self?.pendingFailover = PendingFailover(
                        operation: failoverErr.operation,
                        itemID: id,
                        durationHours: failoverErr.durationHours,
                        retryAction: { [weak self] in
                            await self?.identifyImageItem(id: id, with: prefs)
                        }
                    )
                }
                return
            }
            if case .failoverRequired(let op, let dur) = (lastError as? CLIError) {
                await MainActor.run { [weak self] in
                    self?.flashMessage = nil
                    self?.pendingFailover = PendingFailover(
                        operation: op,
                        itemID: id,
                        durationHours: dur,
                        retryAction: { [weak self] in
                            await self?.identifyImageItem(id: id, with: prefs)
                        }
                    )
                }
                return
            }

            await MainActor.run { [weak self] in
                self?.flashMessage = nil
                self?.error = friendlyIdentifyErrorMessage(
                    provider: provider.displayName,
                    error: lastError
                )
                // If the failure was transient, the alert path can
                // offer a Retry — kicks the same call again with a
                // fresh retry budget. Permanent errors (auth/quota)
                // don't get the Retry button since the call would
                // just fail the same way.
                if let lastError, isTransientIdentifyError(lastError) {
                    self?.identifyRetry = { [weak self] in
                        self?.identifyImageItem(id: id, with: prefs)
                    }
                }
            }
        }
    }

    @MainActor
    func transcribeMediaItem(id: String, with prefs: AIPrefsStore, fullVideo: Bool = false) {
        guard let item = items.first(where: { $0.id == id })
                ?? fetchedItem.flatMap({ $0.id == id ? $0 : nil })
        else {
            self.error = "Item not found."
            return
        }
        
        let provider = prefs.activeProvider
        let key = prefs.apiKey
        guard !key.isEmpty else {
            self.error = "Set a \(provider.displayName) API key in Settings → AI first."
            return
        }
        guard let storePath = item.storePath, !storePath.isEmpty,
              let url = FilePathResolver.resolve(storePath: storePath)
        else {
            self.error = "Couldn't resolve the media file on disk."
            return
        }
        let mime = item.mimeType ?? (isAudioMIME(item.mimeType ?? "") ? "audio/mpeg" : "video/mp4")
        let isVideo = item.mimeType?.hasPrefix("video/") == true
        let prompt = (isVideo && fullVideo) ? AIPrompts.defaultVideoTranscribe : AIPrompts.defaultTranscribe

        identifyingItemIDs.insert(id)
        identifyRetry = nil
        let shortened = shortID(id)
        flashMessage = "\((isVideo && fullVideo) ? "Analyzing" : "Transcribing") \(shortened) with \(provider.displayName)…"

        Task { [weak self] in
            defer { Task { @MainActor in self?.identifyingItemIDs.remove(id) } }

            // Cost safety: block transcription of extremely long videos (> 60m)
            // unless Lite mode is used. 60m full video = ~$0.35.
            if isVideo && fullVideo {
                let dur = await self?.getMediaDuration(id: id) ?? 0
                if dur > 3600 {
                    await MainActor.run {
                        self?.error = "Video is too long for full analysis (max 60m). Use 'Lite' (audio-only) mode instead."
                    }
                    return
                }
            }

            let backoffs: [UInt64] = [
                3_000_000_000,
                7_000_000_000,
                15_000_000_000,
                30_000_000_000,
                60_000_000_000,
            ]
            var attempt = 0
            var lastError: Error? = nil
            var result: AIIdentifyResult? = nil
            while attempt <= backoffs.count {
                do {
                    let resolvedKey = try await AIKeyResolver.resolve(key)
                    let resolvedPaidKey = prefs.hasPaidKey ? try? await AIKeyResolver.resolve(prefs.paidApiKey) : nil
                    let mediaToSend: AIMedia
                    
                    if isVideo && !fullVideo {
                        // Lite Mode: Extract audio locally
                        let audioBytes = try await AudioExtractor.extractAudio(from: url)
                        mediaToSend = AIMedia(data: audioBytes, mimeType: "audio/m4a")
                    } else {
                        // Full Video or native Audio
                        let mediaBytes = try Data(contentsOf: url)
                        mediaToSend = AIMedia(data: mediaBytes, mimeType: mime)
                    }
                    
                    result = try await provider.identify(
                        apiKey: resolvedKey,
                        paidApiKey: resolvedPaidKey,
                        isFailoverApproved: prefs.isFailoverApproved,
                        media: [mediaToSend],
                        promptText: prompt
                    )
                    lastError = nil
                    break
                } catch {
                    lastError = error
                    if isTransientIdentifyError(error), attempt < backoffs.count {
                        await MainActor.run {
                            self?.flashMessage =
                                "\((isVideo && fullVideo) ? "Analyzing" : "Transcribing") \(shortened) with \(provider.displayName)… (\(provider.displayName) is busy, retrying)"
                        }
                        try? await Task.sleep(nanoseconds: backoffs[attempt])
                        attempt += 1
                        continue
                    }
                    break
                }
            }

            if let result {
                await self?.applyTranscribeResult(itemID: id, result: result)
            } else if let lastError {
                if let failoverErr = lastError as? GeminiFailoverApprovalRequiredError {
                    await MainActor.run { [weak self] in
                        self?.flashMessage = nil
                        self?.pendingFailover = PendingFailover(
                            operation: failoverErr.operation,
                            itemID: id,
                            durationHours: failoverErr.durationHours,
                            retryAction: { [weak self] in
                                await self?.transcribeMediaItem(id: id, with: prefs, fullVideo: fullVideo)
                            }
                        )
                    }
                    return
                }
                if case .failoverRequired(let op, let dur) = (lastError as? CLIError) {
                    await MainActor.run { [weak self] in
                        self?.flashMessage = nil
                        self?.pendingFailover = PendingFailover(
                            operation: op,
                            itemID: id,
                            durationHours: dur,
                            retryAction: { [weak self] in
                                await self?.transcribeMediaItem(id: id, with: prefs, fullVideo: fullVideo)
                            }
                        )
                    }
                    return
                }
                let msg = friendlyIdentifyErrorMessage(
                    provider: provider.displayName,
                    error: lastError
                )
                await MainActor.run {
                    self?.identifyRetry = { [weak self] in
                        self?.transcribeMediaItem(id: id, with: prefs, fullVideo: fullVideo)
                    }
                    self?.error = msg
                    self?.flashMessage = nil
                }
            }
        }
    }

    private func applyTranscribeResult(itemID: String, result: AIIdentifyResult) async {
        guard let item = items.first(where: { $0.id == itemID })
                ?? fetchedItem.flatMap({ $0.id == itemID ? $0 : nil })
        else { return }

        // If the title matches the default "Voice Stash", "Audio Stash",
        // or "Video Stash" patterns, replace it with the better label
        // from Gemini.
        // Matches: "Voice Stash - May 25, 2026...", "Audio Stash...", "Video Stash..."
        let currentTitle = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let isDefaultTitle = currentTitle.hasPrefix("Voice Stash") || 
                            currentTitle.hasPrefix("Audio Stash") ||
                            currentTitle.hasPrefix("Video Stash") ||
                            currentTitle.isEmpty
        
        let newTitle: String? = {
            guard isDefaultTitle else { return nil }
            let t = result.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (t?.isEmpty == false) ? t : nil
        }()

        let existingNotes = item.notes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let combinedNotes: String
        if existingNotes.isEmpty || existingNotes == "Recorded via Wear OS" {
            combinedNotes = result.notes
        } else {
            combinedNotes = existingNotes + "\n\n" + result.notes
        }

        let newExtracted: String? = {
            let t = result.transcript?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (t?.isEmpty == false) ? t : nil
        }()

        do {
            try await editItem(
                id: itemID,
                title: newTitle,
                note: combinedNotes,
                extractedText: newExtracted,
                addTags: [],
                removeTags: [],
                collection: nil
            )
            await MainActor.run {
                flashMessage = "Transcribed ✓"
            }
        } catch {
            await MainActor.run {
                flashMessage = nil
                self.error = "Couldn't save transcription result: \(error.localizedDescription)"
            }
        }
    }

    private func applyIdentifyResult(itemID: String, result: AIIdentifyResult) async {
        guard let item = items.first(where: { $0.id == itemID })
                ?? fetchedItem.flatMap({ $0.id == itemID ? $0 : nil })
        else { return }
        // Right-click "Identify with X" is an explicit user action
        // asking for a fresh identification — including the title.
        // Earlier this path preserved any existing title to avoid
        // clobbering a user-typed one, but most items hitting this
        // path are auto-titled (filename like "1000003715.jpg") and
        // the user expects the better label. The EditItemSheet
        // Identify button has always replaced the title; right-click
        // now matches that. Users who want partial updates can edit
        // post-hoc.
        let newTitle: String? = {
            let t = result.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (t?.isEmpty == false) ? t : nil
        }()
        let existingNotes = item.notes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let combinedNotes: String
        if existingNotes.isEmpty {
            combinedNotes = result.notes
        } else {
            combinedNotes = existingNotes + "\n\n" + result.notes
        }
        // Transcript (Gemini's vision-OCR) replaces extractedText
        // wholesale when present. The right-click Identify path is
        // most often used as a *rescue* for items whose Android-side
        // identify failed (e.g. capture-time Gemini 503s left the
        // item with ML Kit's mediocre OCR or no transcript at all).
        // Wholesale replace is the right call there. When the model
        // returns no transcript (NONE / image has no text), pass
        // nil so editItem leaves the field untouched.
        let newExtracted: String? = {
            let t = result.transcript?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (t?.isEmpty == false) ? t : nil
        }()
        let natureMetadataJSON: String? = {
            guard let raw = result.natureJSON, !raw.isEmpty else { return nil }
            return "{\"nature\":\(raw)}"
        }()
        do {
            let updated = try await cli.editItem(
                id: itemID,
                title: newTitle?.isEmpty == false ? newTitle : nil,
                note: combinedNotes,
                extractedText: newExtracted,
                addTags: [],
                removeTags: [],
                metadataJSON: natureMetadataJSON
            )
            if let idx = items.firstIndex(where: { $0.id == itemID }) {
                items[idx] = updated
            }
            if fetchedItem?.id == itemID {
                fetchedItem = updated
            }
            if updated.recipe == nil,
               let recipe = RecipeExtractor.extractFromPlaintext(
                   combinedNotes,
                   fallbackTitle: updated.title,
                   sourceURL: updated.url
               ) {
                await saveRecipe(recipe, for: itemID)
            }
            flashMessage = "Identified ✓"
            refresh()
        } catch {
            flashMessage = nil
            self.error = "Couldn't save identify result: \(error.localizedDescription)"
        }
    }

    /// Drive `stash heal` to re-fetch a missing content blob from
    /// the item's source URL. Awaited by the detail-pane
    /// MissingBlobBanner so the button can flip back to "Heal"
    /// when the call completes. Errors land in self.error like
    /// every other CLI failure.
    func healItem(id: String) async {
        do {
            try await cli.healItem(id: id)
            let updated = try await cli.getItem(id: id)
            if let idx = items.firstIndex(where: { $0.id == id }) {
                items[idx] = updated
            }
            if fetchedItem?.id == id {
                fetchedItem = updated
            }
            flashMessage = "Healed ✓"
            refresh()
        } catch {
            self.error = "Heal failed: \(error.localizedDescription)"
        }
    }

    // MARK: - Multi-file items

    /// Edit the caption of a file in a multi-file item. `index` 0
    /// is the primary cover; index > 0 are attachments.
    func editFileCaption(in itemID: String, index: Int, caption: String) {
        Task {
            do {
                _ = try await cli.editFileCaption(itemID: itemID, index: index, caption: caption)
                
                // Update local store for immediate UI reactivity
                if let itemIndex = items.firstIndex(where: { $0.id == itemID }) {
                    if index == 0 {
                        items[itemIndex].caption = caption
                    } else if var files = items[itemIndex].files, let fileIndex = files.firstIndex(where: { $0.position == index }) {
                        files[fileIndex].caption = caption
                        items[itemIndex].files = files
                    }
                }
                
                // Keep delay to ensure backend persistence
                try? await Task.sleep(for: .milliseconds(500))
                refresh() // Still call refresh to ensure everything is synced
            } catch {
                self.error = "Couldn't update caption: \(error.localizedDescription)"
            }
        }
    }

    /// Attach a local file to an item as an additional photo
    /// (carousel slide). Flash-messages the result and refreshes
    /// the store so the detail pane re-renders with the new file.
    func attachFile(to itemID: String, path: String, caption: String? = nil) {
        flashMessage = "Attaching…"
        Task {
            do {
                _ = try await cli.attachFile(itemID: itemID, path: path, caption: caption)
                flashMessage = "File attached ✓"
                refresh()
            } catch {
                flashMessage = nil
                self.error = "Couldn't attach file: \(error.localizedDescription)"
            }
        }
    }

    /// Detach an attached file by its 1-based attachment index
    /// (0 = primary, can't be detached this way).
    func detachFile(from itemID: String, index: Int) {
        Task {
            do {
                _ = try await cli.detachFile(itemID: itemID, index: index)
                flashMessage = "File detached ✓"
                refresh()
            } catch {
                self.error = "Couldn't detach file: \(error.localizedDescription)"
            }
        }
    }

    /// Promote an attached file to be the new primary/cover.
    func promoteFile(in itemID: String, index: Int) {
        if let item = itemsByID[itemID],
           let rel = item.thumbnailPath,
           let url = FilePathResolver.resolveRelative(rel) {
            ThumbnailCache.shared.invalidate(path: url.path)
        }

        Task {
            do {
                _ = try await cli.promoteFile(itemID: itemID, index: index)
                flashMessage = "Primary set ✓"
                refresh()
            } catch {
                self.error = "Couldn't set primary: \(error.localizedDescription)"
            }
        }
    }

    /// Merge a list of source items into the target. Used by the
    /// "Merge into…" context-menu action — typical case: two
    /// captures of the same subject collapsed into one item with
    /// the duplicate's photo as a second slide.
    func mergeItems(targetID: String, sourceIDs: [String]) {
        guard !sourceIDs.isEmpty else { return }
        flashMessage = "Merging \(sourceIDs.count) item(s)…"
        Task {
            do {
                _ = try await cli.mergeItems(targetID: targetID, sourceIDs: sourceIDs)
                flashMessage = "Merged ✓"
                refresh()
            } catch {
                flashMessage = nil
                self.error = "Couldn't merge: \(error.localizedDescription)"
            }
        }
    }

    func askAI(id: String, question: String) {
        identifyingItemIDs.insert(id)
        Task {
            do {
                let updated = try await cli.askAI(itemID: id, question: question)
                if let idx = items.firstIndex(where: { $0.id == id }) {
                    items[idx] = updated
                }
                if fetchedItem?.id == id {
                    fetchedItem = updated
                }
                updatedItemIDs.insert(id)
                identifyingItemIDs.remove(id)
            } catch {
                self.error = error.localizedDescription
                identifyingItemIDs.remove(id)
            }
        }
    }
}
