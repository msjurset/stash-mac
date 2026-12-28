import Foundation
import WidgetKit

/// Compact, JSON-serializable snapshot shared with `StashWidgets.appex` at
/// `~/.stash/widget-snapshot.json`. Keeps the WidgetKit extension fast (<5ms)
/// and well under macOS widget memory limits without opening SQLite.
struct WidgetSnapshot: Codable {
    var updatedAt: Date
    var totalCount: Int
    var recent: [WidgetItem]
    var later: [WidgetItem]
    var favorites: [WidgetItem]
    var recipes: [WidgetItem]
    var resurface: [WidgetItem]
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
}

enum WidgetSnapshotWriter {
    static var snapshotURLs: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let legacy = home
            .appendingPathComponent(".stash", isDirectory: true)
            .appendingPathComponent("widget-snapshot.json")
        let sandboxContainer = home
            .appendingPathComponent("Library/Containers/com.msjurset.stash-mac.widgets/Data/Library/Application Support", isDirectory: true)
            .appendingPathComponent("widget-snapshot.json")
        return [legacy, sandboxContainer]
    }

    static func write(allItems: [StashItem], resurfaceItems: [StashItem]) {
        let nonArchived = allItems.filter { $0.archived != true }
        let sortedNewest = nonArchived.sorted { lhs, rhs in
            lhs.createdAt > rhs.createdAt
        }

        let recent = Array(sortedNewest.prefix(8)).map(toWidgetItem)

        let later = Array(
            sortedNewest.filter { item in
                let names = Set((item.tags ?? []).map { $0.name.lowercased() })
                return names.contains("read-later") || names.contains("watch-later")
            }.prefix(8)
        ).map(toWidgetItem)

        let favorites = Array(
            sortedNewest.filter { item in
                (item.tags ?? []).contains { $0.name.lowercased() == FavoriteTag.name }
            }.prefix(8)
        ).map(toWidgetItem)

        let recipes = Array(
            sortedNewest.filter { $0.recipe != nil }
                .sorted { lhs, rhs in
                    let rL = lhs.recipe?.averageRating ?? 0
                    let rR = rhs.recipe?.averageRating ?? 0
                    if rL != rR { return rL > rR }
                    return lhs.createdAt > rhs.createdAt
                }
                .prefix(8)
        ).map(toWidgetItem)

        let resurfaceSource: [StashItem]
        if !resurfaceItems.isEmpty {
            resurfaceSource = resurfaceItems
        } else {
            // Fall back to older items so "From Your Stash" always has meaningful picks.
            let older = sortedNewest.dropFirst(min(10, sortedNewest.count))
            resurfaceSource = Array(older.reversed().prefix(6))
        }
        let resurface = Array(resurfaceSource.prefix(6)).map(toWidgetItem)

        let snapshot = WidgetSnapshot(
            updatedAt: Date(),
            totalCount: nonArchived.count,
            recent: recent,
            later: later,
            favorites: favorites,
            recipes: recipes,
            resurface: resurface
        )

        let urls = snapshotURLs
        DispatchQueue.global(qos: .utility).async {
            do {
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                let data = try encoder.encode(snapshot)
                for url in urls {
                    let dir = url.deletingLastPathComponent()
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    try? data.write(to: url, options: .atomic)
                }
                WidgetCenter.shared.reloadAllTimelines()
            } catch {
                // Non-fatal: widgets will retry on next refresh.
            }
        }
    }

    private static func toWidgetItem(_ item: StashItem) -> WidgetItem {
        let domain: String? = item.url.flatMap { URL(string: $0)?.host }?.replacingOccurrences(of: "www.", with: "")
        let dateLabel = item.createdAt.formatted(date: .abbreviated, time: .omitted)
        let recipe = item.recipe
        let timeLabel = recipe?.totalTime?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? recipe?.cookTime?.trimmingCharacters(in: .whitespacesAndNewlines)
        return WidgetItem(
            id: item.id,
            title: item.title,
            type: item.type.rawValue,
            domain: domain,
            dateLabel: dateLabel,
            tags: (item.tags ?? []).map(\.name),
            rating: recipe?.averageRating,
            cookCount: recipe?.cookHistory.count ?? 0,
            totalTime: (timeLabel?.isEmpty == false) ? timeLabel : nil,
            isVerified: recipe?.isVerified ?? false
        )
    }
}
