import Foundation
import UIKit

/// Which kind of device the app is on. One app runs on all three: the Mac through Mac Catalyst.
enum DeviceKind: String {
  case phone
  case ipad
  case mac

  @MainActor
  static var current: DeviceKind {
    if ProcessInfo.processInfo.isMacCatalystApp { return .mac }
    return UIDevice.current.userInterfaceIdiom == .pad ? .ipad : .phone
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

  /// A name to sign in under. iOS only hands apps a generic "iPhone" or "iPad"; a Mac gives its
  /// network name, which is the name it was given in System Settings.
  @MainActor
  static var deviceName: String {
    guard current == .mac else { return UIDevice.current.name }
    let host = ProcessInfo.processInfo.hostName
    let name = host.replacingOccurrences(of: ".local", with: "").replacingOccurrences(of: "-", with: " ")
    return name.isEmpty ? "Mac" : name
  }

  @MainActor
  static var model: String {
    current == .mac ? "Mac" : UIDevice.current.model
  }
}
