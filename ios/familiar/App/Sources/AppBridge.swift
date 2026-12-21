import SwiftUI
#if os(iOS)
import UIKit
#endif

/// What the site's pages can ask of the phone inside the app (see familiar_app.js). Each answer is a
/// plain dictionary or array the page gets back from its promise.
@MainActor
enum AppBridge {
  static func handle(_ name: String, _ args: [String: Any]) async throws -> Any? {
    switch name {
    case "signedIn":
      return try signedIn(args)
    case "requestPermission":
      guard let raw = args["feature"] as? String, let feature = Feature(rawValue: raw) else {
        throw WebShell.BridgeError.missing("feature")
      }
      let state = await FeatureManager.shared.requestPermission(feature)
      return ["state": state.rawValue]
    case "outbox":
      // The summary is worked out from the item rather than stored, so it's added by hand. The
      // device's own reports (location, battery, workouts) are left off: the queue shown is
      // what was pressed.
      return Outbox.items.filter { !$0.isBackground }.map { item in
        var row = WebShell.plain(item) as? [String: Any] ?? [:]
        row["summary"] = item.summary
        return row
      }
    case "outboxRetry":
      Outbox.retry(try id(args))
      Task { await Outbox.flush() }
      return nil
    case "outboxRemove":
      Outbox.remove(try id(args))
      return nil
    case "syncSettings":
      // A settings page saved something: take it now, and the watch with it.
      await DeviceSync.push()
      return nil
    case "outboxFlush":
      return ["sent": await Outbox.flush()]
    case "familiarQueue":
      let data = try JSONSerialization.data(withJSONObject: args["entries"] ?? [])
      Outbox.mirror(familiarQueue: try SharedStore.decoder.decode([Outbox.FamiliarQueueEntry].self, from: data))
      return nil
    case "symbols":
      return symbols(args["names"] as? [String] ?? [], color: args["color"] as? String)
    case "send":
      return try await send(args)
    case "activity":
      return WebShell.plain(Array(ActivityLog.entries.prefix(150)))
    case "clearActivity":
      ActivityLog.clear()
      return nil
    case "runTask":
      guard let task = args["task"] as? String else { throw WebShell.BridgeError.missing("task") }
      await FeatureManager.shared.run(task: task)
      return nil
    case "voiceStart":
      try await VoiceListener.shared.start(hints: args["hints"] as? [String] ?? [])
      return nil
    case "voiceCut":
      VoiceListener.shared.cut()
      return nil
    case "voiceSpeakers":
      try await VoiceListener.shared.speakers()
      return nil
    case "voiceStop":
      VoiceListener.shared.stop()
      return nil
    case "voiceRecord":
      guard let session = args["session"] as? String else { throw WebShell.BridgeError.missing("session") }
      let conversation = (args["conversation_id"] as? NSNumber)?.stringValue ?? args["conversation_id"] as? String
      VoiceListener.shared.record(
        session: session,
        conversationId: conversation,
        style: args["style"] as? String ?? "notes",
      )
      return nil
    case "voiceRecordStop":
      VoiceListener.shared.stopRecording()
      return nil
    case "voiceCall":
      // A button pressed on the call ask that the page hasn't started on yet.
      return CallWatcher.shared.take()
    case "voiceCallAnswer":
      // A button pressed on Familiar's question about a call, heard over the Familiar page's socket.
      guard let style = args["style"] as? String else { throw WebShell.BridgeError.missing("style") }
      CallWatcher.shared.answer(
        style: style,
        device: (args["device"] as? NSNumber)?.stringValue ?? args["device"] as? String,
        call: args["call"] as? String,
      )
      return nil
    case "signOut":
      await AppModel.shared.signOut()
      return nil
    case "copy":
      AppPlatform.copy(args["text"] as? String ?? "")
      return nil
    case "labelPrinter":
      return try await labelPrinter(args)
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
      primaryConversationId: reply.primaryConversationId,
    )
    // None for an account that follows the device, which clears what an earlier sign-in kept.
    SharedStore.defaults.set(args["dark_mode"] as? Bool, forKey: SharedStore.Key.darkMode)
    AppModel.shared.signedInNow()
    return nil
  }

  /// A command or Familiar message from the console or the quick prompt, through the same path as a
  /// hot link: queued with the time it was pressed, or sent and answered straight away.
  private static func send(_ args: [String: Any]) async throws -> Any? {
    guard let text = args["text"] as? String, !text.isEmpty else { throw WebShell.BridgeError.missing("text") }
    let kind: ButtonAction.Kind = (args["kind"] as? String) == "command" ? .command : .familiar
    var data: JSONValue?
    if let raw = args["data"] as? String, let json = raw.data(using: .utf8) {
      data = try? SharedStore.decoder.decode(JSONValue.self, from: json)
    }
    let action = ButtonAction(kind: kind, prefix: args["prefix"] as? String, data: data, inline: args["inline"] as? Bool)
    switch await ActionRunner.run(action, typed: text, source: "app") {
    case .replied(let reply):
      return ["status": "replied", "reply": reply]
    case .failed(let notSent):
      await ActionRunner.notify(notSent, title: kind == .command ? "Command" : "Familiar")
      throw notSent
    case .queued(let item):
      return ["status": Outbox.items.contains(where: { $0.id == item.id }) ? "queued" : "sent"]
    case .open(let url):
      AppModel.shared.handle(url: url)
      return ["status": "opened"]
    }
  }

  /// SF Symbols as PNG data URLs, in the page's text colour, for the hot link icon picker: a
  /// browser can't draw them, the app can.
  private static func symbols(_ names: [String], color: String?) -> [String: String] {
    let tint = PlatformColor(Color(css: color) ?? .primary)
    var images: [String: String] = [:]
    for name in names {
      guard let data = symbolPNG(name, tint: tint) else { continue }
      images[name] = "data:image/png;base64,\(data.base64EncodedString())"
    }
    return images
  }

  /// One symbol at 22 points, semibold, drawn at three times its size so it's sharp on any screen.
  private static func symbolPNG(_ name: String, tint: PlatformColor) -> Data? {
    #if os(macOS)
    let configuration = NSImage.SymbolConfiguration(pointSize: 22, weight: .semibold)
      .applying(NSImage.SymbolConfiguration(paletteColors: [tint]))
    guard let symbol = PlatformImage.symbol(name)?.withSymbolConfiguration(configuration),
          let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(symbol.size.width * 3),
            pixelsHigh: Int(symbol.size.height * 3),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0,
          ) else { return nil }
    bitmap.size = symbol.size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    symbol.draw(at: .zero, from: .zero, operation: .sourceOver, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])
    #else
    let configuration = UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)
    guard let symbol = UIImage(systemName: name, withConfiguration: configuration)?
      .withTintColor(tint, renderingMode: .alwaysOriginal) else { return nil }
    let format = UIGraphicsImageRendererFormat()
    format.scale = 3
    let image = UIGraphicsImageRenderer(size: symbol.size, format: format).image { _ in symbol.draw(at: .zero) }
    return image.pngData()
    #endif
  }

  /// A QR label's card asking after the label printer: whether it's there, to go and find it, or
  /// to print a job the server built, sent as base64.
  private static func labelPrinter(_ args: [String: Any]) async throws -> Any? {
    switch args["action"] as? String {
    case "status":
      return LabelPrinter.shared.status
    case "connect":
      return await LabelPrinter.shared.connect()
    case "print":
      guard let raw = args["job"] as? String, let job = Data(base64Encoded: raw) else {
        throw WebShell.BridgeError.missing("job")
      }
      return try await LabelPrinter.shared.printJob(job)
    default:
      throw WebShell.BridgeError.missing("action")
    }
  }

  private static func id(_ args: [String: Any]) throws -> UUID {
    guard let raw = args["id"] as? String, let id = UUID(uuidString: raw) else { throw WebShell.BridgeError.missing("id") }
    return id
  }
}
