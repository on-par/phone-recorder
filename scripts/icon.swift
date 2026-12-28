// Draws the app icon. Run: swift scripts/icon.swift App/Assets.xcassets/AppIcon.appiconset/icon.png
import AppKit

let n = 1024.0
let space = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(n), height: Int(n), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
func c(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor { CGColor(colorSpace: space, components: [r, g, b, a])! }
func gradient(_ colors: [CGColor], _ stops: [CGFloat]) -> CGGradient { CGGradient(colorsSpace: space, colors: colors as CFArray, locations: stops)! }

// Backdrop: deep ink, lit from the top.
ctx.drawLinearGradient(gradient([c(0.16, 0.17, 0.23), c(0.035, 0.035, 0.06)], [0, 1]),
                       start: CGPoint(x: 300, y: n), end: CGPoint(x: 700, y: 0), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

// Phone.
let phone = CGRect(x: 238, y: 162, width: 400, height: 700)
let body = CGPath(roundedRect: phone, cornerWidth: 96, cornerHeight: 96, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -26), blur: 70, color: c(0, 0, 0, 0.6))
ctx.addPath(body); ctx.setFillColor(c(1, 1, 1)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(body); ctx.clip()
ctx.drawLinearGradient(gradient([c(1, 1, 1), c(0.80, 0.82, 0.88)], [0, 1]), start: CGPoint(x: 300, y: 862), end: CGPoint(x: 690, y: 162), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
ctx.restoreGState()
let glass = CGPath(roundedRect: phone.insetBy(dx: 34, dy: 34), cornerWidth: 64, cornerHeight: 64, transform: nil)
ctx.saveGState()
ctx.addPath(glass); ctx.clip()
ctx.drawLinearGradient(gradient([c(0.20, 0.21, 0.29), c(0.06, 0.06, 0.10)], [0, 1]), start: CGPoint(x: 330, y: 830), end: CGPoint(x: 660, y: 190), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
ctx.restoreGState()

// The record dot doubles as the face-cam bubble, cut cleanly out of the phone's corner.
let dot = CGPoint(x: 624, y: 330), r = 166.0
func circle(_ r: Double) -> CGRect { CGRect(x: dot.x - r, y: dot.y - r, width: r * 2, height: r * 2) }
ctx.saveGState()
ctx.addEllipse(in: circle(r + 34)); ctx.clip()
ctx.drawLinearGradient(gradient([c(0.16, 0.17, 0.23), c(0.035, 0.035, 0.06)], [0, 1]),
                       start: CGPoint(x: 300, y: n), end: CGPoint(x: 700, y: 0), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
ctx.restoreGState()
ctx.saveGState()
ctx.setShadow(offset: .zero, blur: 90, color: c(1, 0.27, 0.23, 0.55))
ctx.addEllipse(in: circle(r)); ctx.setFillColor(c(1, 0.27, 0.23)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addEllipse(in: circle(r)); ctx.clip()
ctx.drawRadialGradient(gradient([c(1, 0.56, 0.42), c(1, 0.27, 0.23), c(0.86, 0.12, 0.20)], [0, 0.55, 1]),
                       startCenter: CGPoint(x: dot.x - 60, y: dot.y + 80), startRadius: 0,
                       endCenter: dot, endRadius: r * 1.15, options: .drawsAfterEndLocation)
ctx.restoreGState()

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
