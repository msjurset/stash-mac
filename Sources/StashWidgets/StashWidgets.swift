import SwiftUI
import WidgetKit

// MARK: - Shared Snapshot Model

struct WidgetSnapshot: Codable {
    var updatedAt: Date
    var totalCount: Int
    var recent: [WidgetItem]
    var later: [WidgetItem]
    var favorites: [WidgetItem]
    var recipes: [WidgetItem]
    var resurface: [WidgetItem]

    static let empty = WidgetSnapshot(
        updatedAt: Date(),
        totalCount: 0,
        recent: [],
        later: [],
        favorites: [],
        recipes: [],
        resurface: []
    )

    static let placeholder = WidgetSnapshot(
        updatedAt: Date(),
        totalCount: 142,
        recent: [
            WidgetItem(id: "p1", title: "Italian Wedding Soup", type: "url", domain: "cooking.example.com", dateLabel: "Today", tags: ["recipe"], rating: 4.8, cookCount: 3, totalTime: "45 min", isVerified: true),
            WidgetItem(id: "p2", title: "SwiftUI WidgetKit Deep Dive", type: "url", domain: "developer.apple.com", dateLabel: "Yesterday", tags: ["read-later"], rating: nil, cookCount: 0, totalTime: nil, isVerified: false),
            WidgetItem(id: "p3", title: "Chanterelle Field Notes", type: "image", domain: nil, dateLabel: "Dec 20", tags: ["favorite", "mushroom"], rating: nil, cookCount: 0, totalTime: nil, isVerified: false),
        ],
        later: [
            WidgetItem(id: "p2", title: "SwiftUI WidgetKit Deep Dive", type: "url", domain: "developer.apple.com", dateLabel: "Yesterday", tags: ["read-later"], rating: nil, cookCount: 0, totalTime: nil, isVerified: false),
            WidgetItem(id: "p4", title: "Cast Iron Seasoning Guide", type: "url", domain: "youtube.com", dateLabel: "Dec 18", tags: ["watch-later"], rating: nil, cookCount: 0, totalTime: nil, isVerified: false),
        ],
        favorites: [
            WidgetItem(id: "p3", title: "Chanterelle Field Notes", type: "image", domain: nil, dateLabel: "Dec 20", tags: ["favorite"], rating: nil, cookCount: 0, totalTime: nil, isVerified: false),
            WidgetItem(id: "p1", title: "Italian Wedding Soup", type: "url", domain: "cooking.example.com", dateLabel: "Today", tags: ["favorite", "recipe"], rating: 4.8, cookCount: 3, totalTime: "45 min", isVerified: true),
        ],
        recipes: [
            WidgetItem(id: "p1", title: "Italian Wedding Soup", type: "url", domain: "cooking.example.com", dateLabel: "Today", tags: ["recipe"], rating: 4.8, cookCount: 3, totalTime: "45 min", isVerified: true),
            WidgetItem(id: "p5", title: "Trout Amandine", type: "url", domain: "lila.example.com", dateLabel: "Dec 16", tags: ["recipe"], rating: 5.0, cookCount: 1, totalTime: "30 min", isVerified: true),
        ],
        resurface: [
            WidgetItem(id: "p6", title: "Sourdough Starter Schedule", type: "snippet", domain: nil, dateLabel: "Jun 4", tags: ["baking"], rating: nil, cookCount: 0, totalTime: nil, isVerified: false),
            WidgetItem(id: "p7", title: "Home Network VLAN Notes", type: "snippet", domain: nil, dateLabel: "May 12", tags: ["homelab"], rating: nil, cookCount: 0, totalTime: nil, isVerified: false),
        ]
    )
}

struct WidgetItem: Codable, Identifiable {
    var id: String
    var title: String
    var type: String
    var domain: String?
    var dateLabel: String
    var tags: [String]
    var rating: Double?
    var cookCount: Int
    var totalTime: String?
    var isVerified: Bool

    var itemURL: URL {
        URL(string: "stash://item/\(id)") ?? URL(string: "stash://section/recent")!
    }

    var typeSymbol: String {
        switch type.lowercased() {
        case "url": return tags.contains(where: { $0.lowercased() == "watch-later" }) ? "play.rectangle.fill" : "globe"
        case "image": return "photo.fill"
        case "audio": return "waveform"
        case "snippet": return "doc.text.fill"
        case "email": return "envelope.fill"
        default: return "doc.fill"
        }
    }
}

enum WidgetSnapshotReader {
    static func load() -> WidgetSnapshot {
        let candidates: [URL] = [
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
                .appendingPathComponent("widget-snapshot.json"),
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".stash", isDirectory: true)
                .appendingPathComponent("widget-snapshot.json"),
        ].compactMap { $0 }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        for url in candidates {
            if let data = try? Data(contentsOf: url),
               let snap = try? decoder.decode(WidgetSnapshot.self, from: data) {
                return snap
            }
        }
        return .empty
    }
}

// MARK: - Timeline Provider

struct StashTimelineEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
}

struct StashTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> StashTimelineEntry {
        StashTimelineEntry(date: Date(), snapshot: .placeholder)
    }

    func getSnapshot(in context: Context, completion: @escaping (StashTimelineEntry) -> Void) {
        let snap = context.isPreview ? .placeholder : WidgetSnapshotReader.load()
        completion(StashTimelineEntry(date: Date(), snapshot: snap.totalCount > 0 ? snap : .placeholder))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<StashTimelineEntry>) -> Void) {
        let snap = WidgetSnapshotReader.load()
        let entry = StashTimelineEntry(date: Date(), snapshot: snap)
        let nextRefresh = Calendar.current.date(byAdding: .minute, value: 30, to: Date()) ?? Date().addingTimeInterval(1800)
        completion(Timeline(entries: [entry], policy: .after(nextRefresh)))
    }
}

// MARK: - Shared Widget Building Blocks

private struct WidgetHeaderRow: View {
    let icon: String
    let iconColor: Color
    let title: String
    let trailingText: String?
    let deepLink: URL

    var body: some View {
        HStack(spacing: 6) {
            Link(destination: deepLink) {
                HStack(spacing: 5) {
                    Image(systemName: icon)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(iconColor)
                    Text(title)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if let trailingText, !trailingText.isEmpty {
                Text(trailingText)
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct StandardItemListView: View {
    let items: [WidgetItem]
    let maxItems: Int
    let accentColor: Color
    let emptyText: String
    let showRecipeMeta: Bool

    var body: some View {
        if items.isEmpty {
            Spacer(minLength: 4)
            Text(emptyText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 4)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(items.prefix(maxItems)) { item in
                    Link(destination: item.itemURL) {
                        HStack(alignment: .center, spacing: 7) {
                            Image(systemName: showRecipeMeta ? "fork.knife" : item.typeSymbol)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(accentColor)
                                .frame(width: 14)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)

                                HStack(spacing: 5) {
                                    if showRecipeMeta {
                                        if let rating = item.rating {
                                            Text("★ \(String(format: "%.1f", rating))")
                                                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                                .foregroundStyle(.orange)
                                        }
                                        if let time = item.totalTime {
                                            Text(time)
                                                .font(.system(size: 10))
                                                .foregroundStyle(.secondary)
                                        }
                                        if item.cookCount > 0 {
                                            Text("\(item.cookCount)×")
                                                .font(.system(size: 10))
                                                .foregroundStyle(.secondary)
                                        }
                                        if item.rating == nil && item.totalTime == nil && item.cookCount == 0 {
                                            Text(item.dateLabel)
                                                .font(.system(size: 10))
                                                .foregroundStyle(.secondary)
                                        }
                                    } else {
                                        if let domain = item.domain, !domain.isEmpty {
                                            Text(domain)
                                                .font(.system(size: 10))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        } else {
                                            Text(item.dateLabel)
                                                .font(.system(size: 10))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }
}

private func maxRows(for family: WidgetFamily) -> Int {
    switch family {
    case .systemSmall: return 3
    case .systemMedium: return 3
    case .systemLarge: return 7
    default: return 3
    }
}

// MARK: - 1. Recent / Quick Stash Widget

struct RecentStashWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: StashTimelineEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                WidgetHeaderRow(
                    icon: "tray.full.fill",
                    iconColor: .accentColor,
                    title: "Recent Stash",
                    trailingText: entry.snapshot.totalCount > 0 ? "\(entry.snapshot.totalCount)" : nil,
                    deepLink: URL(string: "stash://section/recent")!
                )
                if family != .systemSmall {
                    Link(destination: URL(string: "stash://search")!) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(4)
                            .background(Color.primary.opacity(0.08), in: Circle())
                    }
                }
            }

            Divider()

            StandardItemListView(
                items: entry.snapshot.recent,
                maxItems: maxRows(for: family),
                accentColor: .accentColor,
                emptyText: "Open Stash to sync your recent items.",
                showRecipeMeta: false
            )

            Spacer(minLength: 0)
        }
        .padding(2)
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

struct RecentStashWidget: Widget {
    let kind = "RecentStashWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: StashTimelineProvider()) { entry in
            RecentStashWidgetView(entry: entry)
        }
        .configurationDisplayName("Recent Stash")
        .description("Your latest stashed items with quick access to Search.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

// MARK: - 2. Read & Watch Later Widget

struct LaterQueueWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: StashTimelineEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WidgetHeaderRow(
                icon: "clock.fill",
                iconColor: .blue,
                title: "Read & Watch Later",
                trailingText: entry.snapshot.later.isEmpty ? nil : "\(entry.snapshot.later.count)",
                deepLink: URL(string: "stash://section/later")!
            )

            Divider()

            StandardItemListView(
                items: entry.snapshot.later,
                maxItems: maxRows(for: family),
                accentColor: .blue,
                emptyText: "No #read-later or #watch-later items queued.",
                showRecipeMeta: false
            )

            Spacer(minLength: 0)
        }
        .padding(2)
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

struct LaterQueueWidget: Widget {
    let kind = "LaterQueueWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: StashTimelineProvider()) { entry in
            LaterQueueWidgetView(entry: entry)
        }
        .configurationDisplayName("Read & Watch Later")
        .description("Jump straight into your #read-later and #watch-later queue.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

// MARK: - 3. Favorites Widget

struct FavoritesWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: StashTimelineEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WidgetHeaderRow(
                icon: "star.fill",
                iconColor: .yellow,
                title: "Favorites",
                trailingText: entry.snapshot.favorites.isEmpty ? nil : "\(entry.snapshot.favorites.count)",
                deepLink: URL(string: "stash://section/favorites")!
            )

            Divider()

            StandardItemListView(
                items: entry.snapshot.favorites,
                maxItems: maxRows(for: family),
                accentColor: .yellow,
                emptyText: "Star any item in Stash to pin it here.",
                showRecipeMeta: false
            )

            Spacer(minLength: 0)
        }
        .padding(2)
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

struct FavoritesWidget: Widget {
    let kind = "FavoritesWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: StashTimelineProvider()) { entry in
            FavoritesWidgetView(entry: entry)
        }
        .configurationDisplayName("Favorites")
        .description("Quick access to your starred Stash items.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

// MARK: - 4. Recipes Widget

struct RecipesWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: StashTimelineEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WidgetHeaderRow(
                icon: "fork.knife",
                iconColor: .orange,
                title: "Recipes",
                trailingText: entry.snapshot.recipes.isEmpty ? nil : "\(entry.snapshot.recipes.count)",
                deepLink: URL(string: "stash://section/recipes")!
            )

            Divider()

            StandardItemListView(
                items: entry.snapshot.recipes,
                maxItems: maxRows(for: family),
                accentColor: .orange,
                emptyText: "Stash a recipe to see your top-rated and recent dishes.",
                showRecipeMeta: true
            )

            Spacer(minLength: 0)
        }
        .padding(2)
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

struct RecipesWidget: Widget {
    let kind = "RecipesWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: StashTimelineProvider()) { entry in
            RecipesWidgetView(entry: entry)
        }
        .configurationDisplayName("Recipes")
        .description("Top-rated and recent recipes with ratings and cook times.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

// MARK: - 5. From Your Stash (Resurface) Widget

struct ResurfaceWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: StashTimelineEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WidgetHeaderRow(
                icon: "sparkles",
                iconColor: .purple,
                title: "From Your Stash",
                trailingText: nil,
                deepLink: URL(string: "stash://section/resurface")!
            )

            Divider()

            StandardItemListView(
                items: entry.snapshot.resurface,
                maxItems: maxRows(for: family),
                accentColor: .purple,
                emptyText: "Older items from your vault will resurface here.",
                showRecipeMeta: false
            )

            Spacer(minLength: 0)
        }
        .padding(2)
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

struct ResurfaceWidget: Widget {
    let kind = "ResurfaceWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: StashTimelineProvider()) { entry in
            ResurfaceWidgetView(entry: entry)
        }
        .configurationDisplayName("From Your Stash")
        .description("Rediscover forgotten items from your personal vault.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

// MARK: - Widget Bundle

@main
struct StashWidgetBundle: WidgetBundle {
    var body: some Widget {
        RecentStashWidget()
        LaterQueueWidget()
        FavoritesWidget()
        RecipesWidget()
        ResurfaceWidget()
    }
}
