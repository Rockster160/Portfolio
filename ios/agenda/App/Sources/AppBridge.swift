import Foundation
import WidgetKit

/// What the site's pages can ask of the device inside the Agenda app, through the `agenda`
/// message handler. Each answer is a plain dictionary the page gets back from its promise.
@MainActor
enum AppBridge {
  static func handle(_ name: String, _ args: [String: Any]) async throws -> Any? {
    switch name {
    case "opened":
      return nil
    case "signedIn":
      return try signedIn(args)
    case "signOut":
      await AppModel.shared.signOut()
      return nil
    case "requestPermission":
      guard (args["feature"] as? String) == "push" else { throw WebShell.BridgeError.missing("feature") }
      _ = await PushService.shared.enable()
      let state = await PushService.shared.permission()
      await DeviceSync.push(turnOn: state == "granted" ? ["push"] : [])
      return ["state": state]
    case "syncSettings":
      await DeviceSync.push()
      return nil
    case "reloadWidgets":
      // An event was added, moved or answered on the page: the Up next widget shows it now.
      WidgetCenter.shared.reloadAllTimelines()
      return nil
    case "runTask":
      guard let task = args["task"] as? String else { throw WebShell.BridgeError.missing("task") }
      await DeviceTasks.run(task)
      return nil
    case "outboxFlush":
      return ["sent": await Outbox.flush()]
    default:
      throw WebShell.BridgeError.unknown(name)
    }
  }

  /// The login page's hand-off: the device token, kept in the keychain, and who signed in.
  private static func signedIn(_ args: [String: Any]) throws -> Any? {
    let data = try JSONSerialization.data(withJSONObject: args)
    let reply = try SharedStore.decoder.decode(SignInReply.self, from: data)
    Session.token = reply.token
    Session.current = Session(
      deviceId: reply.device.id,
      deviceName: reply.device.name,
      userId: reply.user.id,
      username: reply.user.username,
      primaryConversationId: nil,
    )
    // None for an account that follows the device, which clears what an earlier sign-in kept.
    SharedStore.defaults.set(args["dark_mode"] as? Bool, forKey: SharedStore.Key.darkMode)
    AppModel.shared.signedInNow()
    return nil
  }
}

/// The phone's own tasks, run from its device page or a push from the site.
enum DeviceTasks {
  @MainActor
  static func run(_ task: String) async {
    switch task {
    case "refresh_widgets":
      WidgetCenter.shared.reloadAllTimelines()
    default:
      ActivityLog.add("Unknown device task: \(task)")
    }
  }
}
