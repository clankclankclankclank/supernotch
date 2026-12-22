// Draws Resources/AppIcon.icns. Run `swift icon.swift` after changing it.
import Cocoa

func color(_ hex: Int, _ a: CGFloat = 1) -> CGColor {
  CGColor(
    srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255,
    blue: CGFloat(hex & 255) / 255, alpha: a)
}
func draw(_ g: CGContext) {
  let tile = CGPath(
    roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 184,
    cornerHeight: 184, transform: nil)
  let space = CGColorSpace(name: CGColorSpace.sRGB)!
  g.addPath(tile)
  g.clip()
  g.setFillColor(CGColor(gray: 0.023, alpha: 1))
  g.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024))
  func glow(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ col: CGColor) {
    g.saveGState()
    g.translateBy(x: x, y: y)
    g.scaleBy(x: w, y: h)
    g.drawRadialGradient(
      CGGradient(
        colorsSpace: space,
        colors: [col, col.copy(alpha: 0.48)!, col.copy(alpha: 0.1)!, col.copy(alpha: 0)!]
          as CFArray, locations: [0, 0.36, 0.74, 1])!, startCenter: .zero, startRadius: 0,
      endCenter: .zero, endRadius: 1, options: [])
    g.restoreGState()
  }

  glow(475, 636, 680, 530, color(0x234EAC))
  glow(287, 665, 375, 318, color(0x13DAFF))
  glow(730, 663, 420, 362, color(0xAB40FF))
  glow(500, 650, 340, 154, color(0xC0CBFF))
  let notch = CGMutablePath()
  notch.move(to: CGPoint(x: 126, y: 941))
  notch.addCurve(
    to: CGPoint(x: 210, y: 785), control1: CGPoint(x: 215, y: 880),
    control2: CGPoint(x: 210, y: 838))
  notch.addQuadCurve(to: CGPoint(x: 342, y: 654), control: CGPoint(x: 210, y: 654))
  notch.addLine(to: CGPoint(x: 682, y: 654))
  notch.addQuadCurve(to: CGPoint(x: 814, y: 785), control: CGPoint(x: 814, y: 654))
  notch.addCurve(
    to: CGPoint(x: 898, y: 941), control1: CGPoint(x: 814, y: 838),
    control2: CGPoint(x: 809, y: 880))
  g.addPath(notch)
  g.setFillColor(CGColor(gray: 0, alpha: 1))
  g.setStrokeColor(CGColor(gray: 1, alpha: 0.84))
  g.setLineWidth(4)
  g.setShadow(offset: .zero, blur: 19, color: color(0xD9FAFF))
  g.drawPath(using: .fillStroke)
  g.setShadow(offset: .zero, blur: 0, color: nil)
  glow(512, 800, 20, 20, color(0x395584))
  glow(507, 806, 6, 6, color(0xDDFBFF))

  g.addPath(tile)
  g.setLineWidth(5)
  g.setStrokeColor(CGColor(gray: 1, alpha: 0.23))
  g.strokePath()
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
    let png = NSBitmapImageRep(cgImage: g.makeImage()!).representation(
      using: .png, properties: [:])!
    if s == 1024 { try! png.write(to: URL(fileURLWithPath: "docs/logo.png")) }
    try! png.write(to: set.appendingPathComponent("icon_\(n)x\(n)\(scale == 2 ? "@2x" : "").png"))
  }
}
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
tool.arguments = ["pack.py", set.path, "Resources/AppIcon.icns"]
try! tool.run()
tool.waitUntilExit()
try? FileManager.default.removeItem(at: set)
exit(tool.terminationStatus)
