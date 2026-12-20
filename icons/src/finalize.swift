// Draw the vector seal 译 on top of a pixel render, then cut the rounded icon shape with a soft shadow.
import AppKit
let a = CommandLine.arguments
let src = NSImage(contentsOf: URL(fileURLWithPath: a[1]))!.cgImage(forProposedRect: nil, context: nil, hints: nil)!
let S: CGFloat = 1024
let img = NSImage(size: NSSize(width: S, height: S))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext
// SVG coordinates are y-down; AppKit is y-up
func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: S - y - h, width: w, height: h) }
let shape = CGPath(roundedRect: r(100, 100, 824, 824), cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: CGColor(gray: 0, alpha: 0.32))
ctx.addPath(shape); ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fillPath()
ctx.restoreGState()
ctx.addPath(shape); ctx.clip()
ctx.interpolationQuality = .none
ctx.draw(src, in: CGRect(x: 0, y: 0, width: S, height: S))
let seal = NSBezierPath(roundedRect: r(236, 196, 150, 150), xRadius: 14, yRadius: 14)
NSColor(calibratedRed: 0xC6/255.0, green: 0x2B/255.0, blue: 0x32/255.0, alpha: 1).setFill(); seal.fill()
let font = NSFont(name: "STSongti-SC-Black", size: 112) ?? NSFont(name: "STSongti-SC-Bold", size: 112) ?? NSFont.boldSystemFont(ofSize: 112)
let t = NSAttributedString(string: "译", attributes: [.font: font, .foregroundColor: NSColor(calibratedRed: 0.98, green: 0.957, blue: 0.902, alpha: 1)])
let sz = t.size()
t.draw(at: NSPoint(x: 311 - sz.width / 2, y: S - 271 - sz.height / 2))
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
// lockFocus renders at screen scale; normalise to exactly 1024×1024
let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
NSGraphicsContext.current!.imageInterpolation = .none
rep.draw(in: NSRect(x: 0, y: 0, width: 1024, height: 1024))
NSGraphicsContext.restoreGraphicsState()
try! out.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[2]))
