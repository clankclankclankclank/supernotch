// Draws Resources/AppIcon.icns. Run `swift icon.swift` after changing it.
import Cocoa

func color(_ hex: Int) -> CGColor {
  CGColor(
    srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255,
    blue: CGFloat(hex & 255) / 255, alpha: 1)
}
// One notch, cut into the right edge of the tile with the same flared corners as the Mac's.
func notch() -> CGPath {
  let edge: CGFloat = 924, inner: CGFloat = 364, flare: CGFloat = 40, round: CGFloat = 63
  let bottom: CGFloat = 599, top: CGFloat = 749
  let p = CGMutablePath()
  p.move(to: CGPoint(x: edge + 16, y: top + flare))
  p.addLine(to: CGPoint(x: edge, y: top + flare))
  p.addQuadCurve(to: CGPoint(x: edge - flare, y: top), control: CGPoint(x: edge, y: top))
  p.addArc(
    tangent1End: CGPoint(x: inner, y: top), tangent2End: CGPoint(x: inner, y: bottom), radius: round
  )
  p.addArc(
    tangent1End: CGPoint(x: inner, y: bottom), tangent2End: CGPoint(x: edge, y: bottom),
    radius: round)
  p.addLine(to: CGPoint(x: edge - flare, y: bottom))
  p.addQuadCurve(to: CGPoint(x: edge, y: bottom - flare), control: CGPoint(x: edge, y: bottom))
  p.addLine(to: CGPoint(x: edge + 16, y: bottom - flare))
  p.closeSubpath()
  return p
}
// Two notches, one turned half way round, leave an S. Flat color only.
func draw(_ g: CGContext) {
  let canvas = CGRect(x: 0, y: 0, width: 1024, height: 1024)
  g.addPath(
    CGPath(
      roundedRect: canvas.insetBy(dx: 100, dy: 100), cornerWidth: 184, cornerHeight: 184,
      transform: nil))
  g.clip()
  g.setFillColor(color(0x0c0b0e))
  g.fill(canvas)
  var turn = CGAffineTransform(translationX: 1024, y: 1024).rotated(by: .pi)
  g.addRect(canvas)
  g.addPath(notch())
  g.addPath(notch().copy(using: &turn)!)
  g.setFillColor(color(0xff5b2e))
  g.fillPath(using: .evenOdd)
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
