// Cut the macOS icon shape (824px rounded square at 100, radius 185) out of a 1024 render, with a soft shadow.
import AppKit
let a = CommandLine.arguments
let src = NSImage(contentsOf: URL(fileURLWithPath: a[1]))!.cgImage(forProposedRect: nil, context: nil, hints: nil)!
let S = 1024
let ctx = CGContext(data: nil, width: S, height: S, bitsPerComponent: 8, bytesPerRow: S * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let rect = CGRect(x: 100, y: 100, width: 824, height: 824)
let path = CGPath(roundedRect: rect, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: CGColor(gray: 0, alpha: 0.32))
ctx.addPath(path); ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fillPath()
ctx.restoreGState()
ctx.addPath(path); ctx.clip()
ctx.interpolationQuality = .high
ctx.draw(src, in: CGRect(x: 0, y: 0, width: S, height: S))
try! NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: a[2]))
