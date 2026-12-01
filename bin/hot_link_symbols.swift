import AppKit

// Draws each SF Symbol named on the command line as a PNG in the output directory. Only the
// shape's alpha is used: the page paints it with a CSS mask, so it takes the theme's color.
let arguments = CommandLine.arguments.dropFirst()
guard let directory = arguments.first else {
  FileHandle.standardError.write("usage: hot_link_symbols.swift DIRECTORY NAME...\n".data(using: .utf8)!)
  exit(1)
}

// Three times the largest size the page shows one at (28pt), so it stays sharp on a Retina screen.
let side: CGFloat = 84
let configuration = NSImage.SymbolConfiguration(pointSize: 64, weight: .regular)
var missing: [String] = []

for name in arguments.dropFirst() {
  guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) else {
    missing.append(name)
    continue
  }
  let scale = min(side / symbol.size.width, side / symbol.size.height)
  let size = NSSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
  let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: Int(side), pixelsHigh: Int(side), bitsPerSample: 8,
    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
  )!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
  symbol.draw(in: NSRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
  NSGraphicsContext.restoreGraphicsState()
  try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
}

if !missing.isEmpty {
  print("No such symbol on this Mac: \(missing.joined(separator: ", "))")
  exit(1)
}
