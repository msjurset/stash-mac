import Foundation
import UserNotifications

extension Notification.Name {
    /// Posted when the user clicks a post-meal cook rating follow-up notification.
    /// `userInfo` contains `"itemID"` and optional `"cookedAt"`.
    static let stashOpenCookRatingFollowUp = Notification.Name("stashOpenCookRatingFollowUp")
}

/// Schedules and cancels local macOS follow-up notifications after a user finishes
/// cooking a recipe so they can rate taste/enjoyment after actually eating the meal.
enum CookRatingReminderService {
    static let kindKey = "kind"
    static let kindValue = "cook_rating_followup"
    static let itemIDKey = "itemID"
    static let cookedAtKey = "cookedAt"

    static func notificationIdentifier(itemID: String, cookedAt: String) -> String {
        "cook-rating-\(itemID)-\(cookedAt)"
    }

    /// Schedules a local notification `delayMinutes` from now asking how the recipe tasted.
    static func scheduleFollowUp(
        itemID: String,
        recipeTitle: String,
        cookedAt: String,
        delayMinutes: Int
    ) {
        guard delayMinutes > 0 else { return }
        let content = UNMutableNotificationContent()
        content.title = "How did \(recipeTitle) taste?"
        content.body = "Tap to add your star rating and tasting notes in Stash."
        content.sound = .default
        content.userInfo = [
            kindKey: kindValue,
            itemIDKey: itemID,
            cookedAtKey: cookedAt
        ]

        let trigger = UNTimeIntervalNotificationTrigger(
            timeInterval: TimeInterval(delayMinutes * 60),
            repeats: false
        )
        let id = notificationIdentifier(itemID: itemID, cookedAt: cookedAt)
        let request = UNNotificationRequest(identifier: id, content: content, trigger: trigger)

        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id])
        center.add(request) { _ in }
    }

    /// Cancels a pending follow-up reminder (e.g. if the user rated the cook manually first).
    static func cancelFollowUp(itemID: String, cookedAt: String) {
        let id = notificationIdentifier(itemID: itemID, cookedAt: cookedAt)
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
    }
}
