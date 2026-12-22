// Draws Resources/AppIcon.icns. Run `swift icon.swift` after changing it.
import Cocoa

func star(_ c: CGPoint, _ r: CGFloat) -> CGPath {
  let p = CGMutablePath()
  let k = r * 0.13
  p.move(to: CGPoint(x: c.x, y: c.y + r))
  for (x, y) in [(1.0, 0.0), (0.0, -1.0), (-1.0, 0.0), (0.0, 1.0)] {
    let from = p.currentPoint
    p.addCurve(
      to: CGPoint(x: c.x + r * x, y: c.y + r * y),
      control1: CGPoint(x: c.x + (from.x - c.x) * 0.22 + k * x, y: c.y + (from.y - c.y) * 0.22 + k * y),
      control2: CGPoint(x: c.x + r * x * 0.22 + (from.x - c.x) / r * k, y: c.y + r * y * 0.22 + (from.y - c.y) / r * k))
  }
  p.closeSubpath()
  return p
}
func color(_ hex: Int, _ a: CGFloat = 1) -> CGColor {
  CGColor(
    srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255,
    blue: CGFloat(hex & 255) / 255, alpha: a)
}
func draw(_ g: CGContext) {  // 1024-point canvas, 824-point tile on Apple's icon grid
  let space = CGColorSpace(name: CGColorSpace.sRGB)!
  let tile = CGPath(
    roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 186,
    cornerHeight: 186, transform: nil)
  g.saveGState()
  g.setShadow(offset: CGSize(width: 0, height: -10), blur: 22, color: color(0, 0.35))
  g.addPath(tile)
  g.setFillColor(color(0x15161C))
  g.fillPath()
  g.restoreGState()
  g.saveGState()
  g.addPath(tile)
  g.clip()
  g.drawLinearGradient(
    CGGradient(colorsSpace: space, colors: [color(0x343746), color(0x101116)] as CFArray, locations: [0, 1])!,
    start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
  for (hex, x) in [(0xBFADFF, 400.0), (0x6EF2C9, 624.0)] {
    g.drawRadialGradient(
      CGGradient(colorsSpace: space, colors: [color(hex, 0.55), color(hex, 0)] as CFArray, locations: [0, 1])!,
      startCenter: CGPoint(x: x, y: 470), startRadius: 0, endCenter: CGPoint(x: x, y: 470),
      endRadius: 330, options: [])
  }
  // The notch panel hanging from the top edge.
  let notch = CGMutablePath()
  notch.move(to: CGPoint(x: 206, y: 924))
  notch.addQuadCurve(to: CGPoint(x: 250, y: 880), control: CGPoint(x: 250, y: 924))
  notch.addLine(to: CGPoint(x: 250, y: 430))
  notch.addQuadCurve(to: CGPoint(x: 350, y: 330), control: CGPoint(x: 250, y: 330))
  notch.addLine(to: CGPoint(x: 674, y: 330))
  notch.addQuadCurve(to: CGPoint(x: 774, y: 430), control: CGPoint(x: 774, y: 330))
  notch.addLine(to: CGPoint(x: 774, y: 880))
  notch.addQuadCurve(to: CGPoint(x: 818, y: 924), control: CGPoint(x: 774, y: 924))
  notch.closeSubpath()
  g.addPath(notch)
  g.setFillColor(color(0x000000))
  g.fillPath()
  g.addPath(star(CGPoint(x: 512, y: 610), 178))
  g.clip()
  g.drawLinearGradient(
    CGGradient(colorsSpace: space, colors: [color(0xCFC2FF), color(0xFFFFFF), color(0x6EF2C9)] as CFArray, locations: [0, 0.48, 1])!,
    start: CGPoint(x: 390, y: 760), end: CGPoint(x: 634, y: 460), options: [])
  g.restoreGState()
}
let set = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(UUID()).iconset")
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for n in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let s = n * scale
    let g = CGContext(
      data: nil, width: s, height: s, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    g.scaleBy(x: CGFloat(s) / 1024, y: CGFloat(s) / 1024)
    draw(g)
    let png = NSBitmapImageRep(cgImage: g.makeImage()!).representation(using: .png, properties: [:])!
    try! png.write(to: set.appendingPathComponent("icon_\(n)x\(n)\(scale == 2 ? "@2x" : "").png"))
  }
}
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", set.path, "-o", "Resources/AppIcon.icns"]
try! tool.run()
tool.waitUntilExit()
try? FileManager.default.removeItem(at: set)
exit(tool.terminationStatus)
