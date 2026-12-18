import Foundation
import UserNotifications

/// An event invitation's notification (`aps.category` "calendar.invite"), answered from its
/// buttons without opening the app. The answer goes through the outbox like any notification
/// button's, so one tapped with no signal still lands.
enum Invitation {
  static let category = "calendar.invite"

  /// Each answer's id is what the server files it under, and its title is what the button says.
  static let answers: [(id: String, title: String)] = [
    (id: "accepted", title: "Going"),
    (id: "tentative", title: "Maybe"),
    (id: "declined", title: "Can't go"),
  ]

  static var notificationCategory: UNNotificationCategory {
    let actions = answers.map { answer in
      UNNotificationAction(
        identifier: answer.id,
        title: answer.title,
        options: answer.id == "declined" ? [.destructive] : [],
      )
    }
    return UNNotificationCategory(identifier: category, actions: actions, intentIdentifiers: [], options: [])
  }

  /// The same answer Familiar sends for a notification's button: which button, the push's tag
  /// and channel, and every key of its `answer`, which is what names the invitation.
  static func answer(_ actionId: String, info: [AnyHashable: Any]) async {
    let title = answers.first { $0.id == actionId }?.title ?? actionId
    var data: [String: JSONValue] = [
      "action": .string(actionId),
      "title": .string(title),
      "value": .string(actionId),
      "tag": JSONValue(info["tag"]),
      "channel": JSONValue(info["channel"]),
    ]
    if let answer = info["answer"] as? [String: Any] {
      for (key, value) in answer { data[key] = JSONValue(value) }
    }
    Outbox.enqueue(OutboxItem(kind: .answer, text: title, data: .object(data), source: "notification"))
    await Outbox.flush()
  }
}
