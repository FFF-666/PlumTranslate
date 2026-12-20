// Pixelate an icon (majority vote per cell): sample the 824px squircle area onto an N×N grid, snap each cell to a fixed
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

let palette: [(Int, Int, Int)] = [
    (0xF5, 0xEC, 0xD9),  // rice paper, one flat tone
    (0x2B, 0x23, 0x20), (0x5A, 0x48, 0x40),                      // ink, ink edge
    (0xE0, 0x31, 0x4F), (0xF0, 0x6A, 0x80), (0x9C, 0x1C, 0x34),  // petal red, light, dark
    (0xF7, 0xC6, 0x4B), (0xC6, 0x2B, 0x32),                      // gold stamens, seal red
    (0xFC, 0xF8, 0xEE),                                          // petal outline white
]
func nearest(_ r: Int, _ g: Int, _ b: Int) -> (Int, Int, Int) {
    palette.min { a, c in
        let da = (a.0 - r) * (a.0 - r) * 3 + (a.1 - g) * (a.1 - g) * 4 + (a.2 - b) * (a.2 - b) * 2
        let dc = (c.0 - r) * (c.0 - r) * 3 + (c.1 - g) * (c.1 - g) * 4 + (c.2 - b) * (c.2 - b) * 2
        return da < dc
    }!
}


// Per cell: snap every source pixel to the palette and take the most common colour.
// Small details (gold stamens, light petal outlines, ink) win if they cover enough of the cell.
let detailBoost: [Int: Double] = [6: 3.0, 4: 2.2, 1: 1.6, 8: Double(ProcessInfo.processInfo.environment["OB"] ?? "2.5")!]   // palette index → weight
var cell = [Int](repeating: 0, count: N * N)
let srcCtx = bitmap(S, S)
srcCtx.draw(src, in: CGRect(x: 0, y: 0, width: S, height: S))
let spx = srcCtx.data!.bindMemory(to: UInt8.self, capacity: S * S * 4)
func nearestIndex(_ r: Int, _ g: Int, _ b: Int) -> Int {
    var best = 0, bd = Int.max
    for (k, c) in palette.enumerated() {
        let d = (c.0 - r) * (c.0 - r) * 3 + (c.1 - g) * (c.1 - g) * 4 + (c.2 - b) * (c.2 - b) * 2
        if d < bd { bd = d; best = k }
    }
    return best
}
for cy in 0..<N {
    for cx in 0..<N {
        var votes = [Double](repeating: 0, count: palette.count)
        let x0 = off + cx * side / N, x1 = off + (cx + 1) * side / N
        let y0 = off + cy * side / N, y1 = off + (cy + 1) * side / N
        for y in y0..<y1 { for x in x0..<x1 {
            let i = (y * S + x) * 4
            let a = Int(spx[i + 3]); if a < 128 { continue }
            let k = nearestIndex(Int(spx[i]) * 255 / a, Int(spx[i + 1]) * 255 / a, Int(spx[i + 2]) * 255 / a)
            votes[k] += detailBoost[k] ?? 1
        } }
        cell[cy * N + cx] = votes.indices.max { votes[$0] < votes[$1] }!
    }
}
// outline white only belongs between petals: elsewhere (lighter paper in a corner) it is paper
let petal: Set<Int> = [3, 4, 5]
for cy in 0..<N { for cx in 0..<N where cell[cy * N + cx] == 8 {
    var near = false
    for dy in -2...2 { for dx in -2...2 {
        let x = cx + dx, y = cy + dy
        if x >= 0, y >= 0, x < N, y < N, petal.contains(cell[y * N + x]) { near = true }
    } }
    if !near { cell[cy * N + cx] = 0 }
} }
let out = bitmap(S, S)
let op = out.data!.bindMemory(to: UInt8.self, capacity: S * S * 4)
for y in 0..<S {
    for x in 0..<S {
        let i = (y * S + x) * 4
        let a = Int(fullPx[i + 3])
        if a == 0 { continue }
        let cx = min(N - 1, max(0, (x - off) * N / side)), cy = min(N - 1, max(0, (y - off) * N / side))
        let (r, g, b) = palette[cell[cy * N + cx]]
        op[i] = UInt8(r * a / 255); op[i + 1] = UInt8(g * a / 255); op[i + 2] = UInt8(b * a / 255); op[i + 3] = UInt8(a)
    }
}
let rep = NSBitmapImageRep(cgImage: out.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: outURL)
print("wrote \(args[2])")
