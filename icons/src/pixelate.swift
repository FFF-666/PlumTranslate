// Pixelate an icon: sample the 824px squircle area onto an N×N grid, snap each cell to a fixed
// palette, scale back up without smoothing, keep the original (smooth) squircle alpha.
// usage: swift pixelate.swift in.png out.png N
import AppKit
import CoreGraphics

let args = CommandLine.arguments
let inURL = URL(fileURLWithPath: args[1]), outURL = URL(fileURLWithPath: args[2])
let N = Int(args[3])!
let S = 1024, off = 100, side = 824

guard let src = NSImage(contentsOf: inURL)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fatalError("cannot read \(args[1])")
}
func bitmap(_ w: Int, _ h: Int) -> CGContext {
    CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}
// full-size copy, for the alpha mask
let full = bitmap(S, S)
full.draw(src, in: CGRect(x: 0, y: 0, width: S, height: S))
let fullPx = full.data!.bindMemory(to: UInt8.self, capacity: S * S * 4)

// downsample the squircle area to N×N (averaging)
let small = bitmap(N, N)
small.interpolationQuality = .high
let crop = src.cropping(to: CGRect(x: off * src.width / S, y: off * src.height / S,
                                   width: side * src.width / S, height: side * src.height / S))!
small.draw(crop, in: CGRect(x: 0, y: 0, width: N, height: N))
let sp = small.data!.bindMemory(to: UInt8.self, capacity: N * N * 4)

let palette: [(Int, Int, Int)] = [
    (0xF5, 0xEC, 0xD9),  // rice paper, one flat tone
    (0x2B, 0x23, 0x20), (0x5A, 0x48, 0x40),                      // ink, ink edge
    (0xE0, 0x31, 0x4F), (0xF0, 0x6A, 0x80), (0x9C, 0x1C, 0x34),  // petal red, light, dark
    (0xF7, 0xC6, 0x4B), (0xC6, 0x2B, 0x32),                      // gold stamens, seal red
]
func nearest(_ r: Int, _ g: Int, _ b: Int) -> (Int, Int, Int) {
    palette.min { a, c in
        let da = (a.0 - r) * (a.0 - r) * 3 + (a.1 - g) * (a.1 - g) * 4 + (a.2 - b) * (a.2 - b) * 2
        let dc = (c.0 - r) * (c.0 - r) * 3 + (c.1 - g) * (c.1 - g) * 4 + (c.2 - b) * (c.2 - b) * 2
        return da < dc
    }!
}

let out = bitmap(S, S)
let op = out.data!.bindMemory(to: UInt8.self, capacity: S * S * 4)
for y in 0..<S {
    for x in 0..<S {
        let i = (y * S + x) * 4
        let a = Int(fullPx[i + 3])
        if a == 0 { continue }
        let cx = min(N - 1, max(0, (x - off) * N / side)), cy = min(N - 1, max(0, (y - off) * N / side))
        let j = (cy * N + cx) * 4
        let sa = max(1, Int(sp[j + 3]))
        let (r, g, b) = nearest(Int(sp[j]) * 255 / sa, Int(sp[j + 1]) * 255 / sa, Int(sp[j + 2]) * 255 / sa)
        op[i] = UInt8(r * a / 255); op[i + 1] = UInt8(g * a / 255); op[i + 2] = UInt8(b * a / 255); op[i + 3] = UInt8(a)
    }
}
let rep = NSBitmapImageRep(cgImage: out.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: outURL)
print("wrote \(args[2])")
