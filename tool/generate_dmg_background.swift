// Generates the playful DMG background (assets/branding/dmg_background.png).
//
// Usage:
//   swift tool/generate_dmg_background.swift [output.png] [espiga.svg]
//
// The canvas matches the Finder window in tool/make_dmg.sh (660x400 points):
// flat #E8F0E8 background, a green drag arrow between the icon slots, and the
// yellow wheat ear flipped horizontally in the bottom-right corner, slightly
// out of frame.
import AppKit
import ImageIO

let root = URL(fileURLWithPath: CommandLine.arguments[0])
  .deletingLastPathComponent()  // tool/
  .deletingLastPathComponent()  // repo root
let outPath = CommandLine.arguments.count > 1
  ? CommandLine.arguments[1]
  : root.appendingPathComponent("assets/branding/dmg_background.png").path
let wheatPath = CommandLine.arguments.count > 2
  ? CommandLine.arguments[2]
  : root.appendingPathComponent("assets/branding/espiga_amarela.svg").path

guard let wheat = NSImage(contentsOfFile: wheatPath) else {
  FileHandle.standardError.write("Cannot load \(wheatPath)\n".data(using: .utf8)!)
  exit(1)
}

let width = 660
let height = 400
let canvas = NSRect(x: 0, y: 0, width: width, height: height)

// Render straight into an sRGB bitmap so the exported PNG keeps exact colors.
guard
  let space = CGColorSpace(name: CGColorSpace.sRGB),
  let ctx = CGContext(
    data: nil,
    width: width,
    height: height,
    bitsPerComponent: 8,
    bytesPerRow: 0,
    space: space,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
  )
else {
  FileHandle.standardError.write("Cannot create bitmap context\n".data(using: .utf8)!)
  exit(1)
}

func srgb(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
  CGColor(
    srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
    green: CGFloat((hex >> 8) & 0xFF) / 255,
    blue: CGFloat(hex & 0xFF) / 255,
    alpha: alpha
  )
}

// Background (#E8F0E8).
ctx.setFillColor(srgb(0xE8F0E8))
ctx.fill(canvas)

let graphics = NSGraphicsContext(cgContext: ctx, flipped: false)
NSGraphicsContext.current = graphics

/// Draws the wheat ear inside `rect`, optionally mirrored and rotated.
func drawWheat(in rect: NSRect, alpha: CGFloat, rotation: CGFloat = 0, flip: Bool = false) {
  NSGraphicsContext.saveGraphicsState()
  let t = NSAffineTransform()
  t.translateX(by: rect.midX, yBy: rect.midY)
  t.rotate(byDegrees: rotation)
  if flip { t.scaleX(by: -1, yBy: 1) }
  t.translateX(by: -rect.midX, yBy: -rect.midY)
  t.concat()
  wheat.draw(in: rect, from: .zero, operation: .sourceOver, fraction: alpha)
  NSGraphicsContext.restoreGraphicsState()
}

/// Draws a curved arrow with a rounded head.
func drawArrow(
  from start: NSPoint,
  to end: NSPoint,
  control1: NSPoint,
  control2: NSPoint,
  color: NSColor,
  lineWidth: CGFloat
) {
  color.setStroke()

  let shaft = NSBezierPath()
  shaft.move(to: start)
  shaft.curve(to: end, controlPoint1: control1, controlPoint2: control2)
  shaft.lineWidth = lineWidth
  shaft.lineCapStyle = .round
  shaft.stroke()

  // Head oriented along the curve's final tangent (end - control2).
  let dx = end.x - control2.x
  let dy = end.y - control2.y
  let angle = atan2(dy, dx)
  let headLength = lineWidth * 3.4
  let headSpread = CGFloat.pi / 5
  let head = NSBezierPath()
  for side in [CGFloat(1), CGFloat(-1)] {
    let a = angle + .pi + side * headSpread
    head.move(to: NSPoint(x: end.x, y: end.y))
    head.line(to: NSPoint(
      x: end.x + cos(a) * headLength,
      y: end.y + sin(a) * headLength
    ))
  }
  head.lineWidth = lineWidth
  head.lineCapStyle = .round
  head.lineJoinStyle = .round
  head.stroke()
}

// Hero wheat ear: bottom-right, mirrored, deliberately clipped by the frame.
let aspect = wheat.size.width / wheat.size.height
let heroHeight: CGFloat = 246
let hero = NSRect(
  x: 478,
  y: -30,
  width: heroHeight * aspect,
  height: heroHeight
)
drawWheat(in: hero, alpha: 1.0, flip: true)

// Drag hint: from the app icon towards the Applications folder.
drawArrow(
  from: NSPoint(x: 250, y: 195),
  to: NSPoint(x: 408, y: 195),
  control1: NSPoint(x: 300, y: 214),
  control2: NSPoint(x: 358, y: 214),
  color: NSColor(srgbRed: 0.16, green: 0.62, blue: 0.28, alpha: 0.55),
  lineWidth: 3
)

NSGraphicsContext.current = nil

guard let image = ctx.makeImage() else {
  FileHandle.standardError.write("CGImage creation failed\n".data(using: .utf8)!)
  exit(1)
}

let url = URL(fileURLWithPath: outPath) as CFURL
guard
  let destination = CGImageDestinationCreateWithURL(url, "public.png" as CFString, 1, nil)
else {
  FileHandle.standardError.write("Cannot write \(outPath)\n".data(using: .utf8)!)
  exit(1)
}
CGImageDestinationAddImage(destination, image, nil)
guard CGImageDestinationFinalize(destination) else {
  FileHandle.standardError.write("PNG encoding failed\n".data(using: .utf8)!)
  exit(1)
}
print("Wrote \(outPath)")
