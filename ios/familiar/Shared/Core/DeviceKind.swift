import Foundation
#if os(iOS)
import UIKit
#endif

/// Which kind of device the app is on: the same app on all three, the Mac's built for macOS.
enum DeviceKind: String {
  case phone
  case ipad
  case mac

  @MainActor
  static var current: DeviceKind {
    #if os(macOS)
    return .mac
    #else
    return UIDevice.current.userInterfaceIdiom == .pad ? .ipad : .phone
    #endif
  }

  /// Whether this is the Mac app, known when it's built.
  static var isMac: Bool {
    #if os(macOS)
    return true
    #else
    return false
    #endif
  }

  /// What the server files the device under (AppDevice::PLATFORMS).
  var platform: String {
    switch self {
    case .phone: return "ios"
    case .ipad: return "ipados"
    case .mac: return "macos"
    }
  }

  /// The dashboard's name for the device's own battery.
  var batteryKey: String { rawValue }

  /// A name to sign in under. iOS only hands apps a generic "iPhone" or "iPad"; a Mac gives the
  /// name it was given in System Settings.
  @MainActor
  static var deviceName: String {
    #if os(macOS)
    return Host.current().localizedName ?? "Mac"
    #else
    return UIDevice.current.name
    #endif
  }

  @MainActor
  static var model: String {
    #if os(macOS)
    return "Mac"
    #else
    return UIDevice.current.model
    #endif
  }

  /// The system's version, as the server shows it beside the device.
  @MainActor
  static var osVersion: String {
    #if os(macOS)
    let version = ProcessInfo.processInfo.operatingSystemVersion
    return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    #else
    return UIDevice.current.systemVersion
    #endif
  }
}
