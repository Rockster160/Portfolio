import UIKit
import WidgetKit

/// What the site's pages can ask of the phone inside the Lists app, through the `lists` message
/// handler. Each answer is a plain dictionary the page gets back from its promise.
@MainActor
enum AppBridge {
  static func handle(_ name: String, _ args: [String: Any]) async throws -> Any? {
    switch name {
    case "listQueue":
      // The page's whole queue, on every write. It waits for this answer before a change stops
      // looking unsaved, so the answer comes only once the App Group file is written.
      let data = try JSONSerialization.data(withJSONObject: args["queue"] ?? [])
      Outbox.mirror(listQueue: try SharedStore.decoder.decode([JSONValue].self, from: data))
      return ["ok": true]
    case "opened":
      // A lists page came up: the index, or one list, which also goes to the front of the recents.
      AppModel.shared.uncover()
      if let path = args["path"] as? String,
        path == AppModel.indexPath || path.hasPrefix("\(AppModel.indexPath)/")
      {
        OpensTo.lastPath = path
      }
      guard let id = (args["list_id"] as? NSNumber)?.intValue ?? (args["list_id"] as? String).flatMap(Int.init)
      else { return nil }
      ListRecents.opened(id: id, name: args["name"] as? String ?? ListCatalog.find(id)?.name ?? "List")
      QuickActions.apply()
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
      // A settings page saved something, like the long-press menu: take it now.
      await DeviceSync.push()
      await QuickActions.refresh()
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
      _ = try? await ListCatalog.refresh()
      WidgetCenter.shared.reloadAllTimelines()
    default:
      ActivityLog.add("Unknown device task: \(task)")
    }
  }
}
