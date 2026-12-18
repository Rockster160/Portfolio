#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The app's calls into the system that the phone and the Mac make differently, said once.
@MainActor
enum AppPlatform {
  /// A link that isn't one of the app's own pages, opened where it lives: Safari, Maps, Mail.
  static func open(_ url: URL) {
    #if os(macOS)
    NSWorkspace.shared.open(url)
    #else
    UIApplication.shared.open(url)
    #endif
  }

  static func registerForPush() {
    #if os(macOS)
    NSApplication.shared.registerForRemoteNotifications()
    #else
    UIApplication.shared.registerForRemoteNotifications()
    #endif
  }

  static func unregisterForPush() {
    #if os(macOS)
    NSApplication.shared.unregisterForRemoteNotifications()
    #else
    UIApplication.shared.unregisterForRemoteNotifications()
    #endif
  }

  static func copy(_ text: String) {
    #if os(macOS)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    #else
    UIPasteboard.general.string = text
    #endif
  }

  /// Whether the app is the one in front.
  static var isActive: Bool {
    #if os(macOS)
    NSApplication.shared.isActive
    #else
    UIApplication.shared.applicationState == .active
    #endif
  }

  #if os(macOS)
  private static var awake: NSObjectProtocol?
  #endif

  /// Keeps the screen from sleeping while something is being listened to.
  static func keepAwake(_ on: Bool) {
    #if os(macOS)
    if on, awake == nil {
      awake = ProcessInfo.processInfo.beginActivity(options: .idleDisplaySleepDisabled, reason: "Listening")
    } else if !on, let activity = awake {
      ProcessInfo.processInfo.endActivity(activity)
      awake = nil
    }
    #else
    UIApplication.shared.isIdleTimerDisabled = on
    #endif
  }
}
