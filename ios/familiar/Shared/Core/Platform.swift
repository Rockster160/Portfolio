import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// The few types that differ between the phone and the Mac, named once, so code drawing an image or
// reading a color says it the same way on both.

#if os(macOS)
typealias PlatformImage = NSImage
typealias PlatformColor = NSColor
typealias PlatformView = NSView
#else
typealias PlatformImage = UIImage
typealias PlatformColor = UIColor
typealias PlatformView = UIView
#endif

extension Image {
  init(platformImage image: PlatformImage) {
    #if os(macOS)
    self.init(nsImage: image)
    #else
    self.init(uiImage: image)
    #endif
  }
}

extension PlatformImage {
  /// An SF Symbol by name, or nil when the system has none by that name.
  static func symbol(_ name: String) -> PlatformImage? {
    #if os(macOS)
    return NSImage(systemSymbolName: name, accessibilityDescription: nil)
    #else
    return UIImage(systemName: name)
    #endif
  }

  /// The picture as PNG data.
  var png: Data? {
    #if os(macOS)
    guard let tiff = tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
    return bitmap.representation(using: .png, properties: [:])
    #else
    return pngData()
    #endif
  }

  /// The picture as JPEG data, `quality` from 0 to 1.
  func jpeg(quality: CGFloat) -> Data? {
    #if os(macOS)
    guard let tiff = tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
    return bitmap.representation(using: .jpeg, properties: [.compressionFactor: quality])
    #else
    return jpegData(compressionQuality: quality)
    #endif
  }

  /// A copy `width` points wide, in the same proportions.
  func scaled(toWidth width: CGFloat) -> PlatformImage {
    let size = CGSize(width: width, height: width * self.size.height / max(self.size.width, 1))
    #if os(macOS)
    return NSImage(size: size, flipped: false) { rect in
      self.draw(in: rect)
      return true
    }
    #else
    return UIGraphicsImageRenderer(size: size).image { _ in draw(in: CGRect(origin: .zero, size: size)) }
    #endif
  }

  /// A smaller copy for keeping on disk, at most `size`.
  func thumbnail(fitting size: CGSize) -> PlatformImage {
    #if os(macOS)
    let scale = min(1, size.width / max(self.size.width, 1), size.height / max(self.size.height, 1))
    let target = CGSize(width: self.size.width * scale, height: self.size.height * scale)
    return NSImage(size: target, flipped: false) { rect in
      self.draw(in: rect)
      return true
    }
    #else
    return preparingThumbnail(of: size) ?? self
    #endif
  }
}

extension Color {
  /// The color's red, green, blue and alpha, each 0 to 1, or nil for one that has none (a material,
  /// a pattern).
  var rgba: (red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat)? {
    var red: CGFloat = 0
    var green: CGFloat = 0
    var blue: CGFloat = 0
    var alpha: CGFloat = 0
    #if os(macOS)
    guard let color = NSColor(self).usingColorSpace(.sRGB) else { return nil }
    color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
    #else
    guard UIColor(self).getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return nil }
    #endif
    return (red, green, blue, alpha)
  }
}
