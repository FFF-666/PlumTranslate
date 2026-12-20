// Test driver for the Segmenter in app/main.swift. Run ./run.sh (it builds and runs this).
// Usage: harness <speaker rms> <background loudness relative to speaker> <gap between sentences, s>
func load(_ p: String) -> [Float] {
    let f = try! AVAudioFile(forReading: URL(fileURLWithPath: p), commonFormat: .pcmFormatFloat32, interleaved: false)
    let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length))!
    try! f.read(into: b)
    return Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)))
}
func rms(_ a: [Float]) -> Float { var s: Float = 0; for x in a { s += x*x }; return (s / Float(max(1,a.count))).squareRoot() }
let args = CommandLine.arguments
let fgGain = Float(args[1])!, bgRel = Float(args[2])!, gap = Double(args[3])!   // bgRel: background loudness relative to the speaker
var clips = (1...8).map { load("c\($0).wav") }
var bg = load("bg.wav")
// speaker: scale so speech rms ~ fgGain
var timeline: [Float] = [Float](repeating: 0, count: 16000)
var truth: [(Double, Double)] = []
for c in clips {
    let alt: Float = ProcessInfo.processInfo.environment["ALT"].map { !$0.isEmpty } == true && truth.count % 2 == 1 ? 0.5 : 1
    let g = fgGain * alt / rms(c.filter { abs($0) > 0.01 })
    let start = Double(timeline.count) / 16000
    timeline += c.map { $0 * g }
    truth.append((start, Double(timeline.count) / 16000))
    timeline += [Float](repeating: 0, count: Int(gap * 16000))
}
timeline += [Float](repeating: 0, count: 16000)
// background chatter, looped, plus a little hiss
let bgG = fgGain * bgRel / rms(bg.filter { abs($0) > 0.01 })
var seed: UInt32 = 1
for k in 0..<timeline.count {
    seed = seed &* 1664525 &+ 1013904223
    let hiss = (Float(seed >> 8) / Float(1 << 24) - 0.5) * 0.0006
    timeline[k] += bg[k % bg.count] * bgG + hiss
}
let s = Segmenter(); s.endSilence = 0.45
var t = 0, segs: [(Double, Double)] = []
s.onStart = { }
s.onFinal = { a, _ in
    let end = Double(t) / 16000
    segs.append((end - Double(a.count) / 16000 - 0.45, a.isEmpty ? -1 : end))
}
let chunk = 1600
while t < timeline.count { let n = min(chunk, timeline.count - t); s.feed(Array(timeline[t..<t+n])); t += n }
let kept = segs.filter { $0.1 >= 0 }
if ProcessInfo.processInfo.environment["V"] != nil { print("truth", truth.map { String(format: "%.2f–%.2f", $0.0, $0.1) }); print("found", segs.map { String(format: "%.2f–%.2f", $0.0, $0.1) }) }
print(String(format: "fg=%.3f bg=%.0f%% gap=%.1fs → %d sentences found (8 spoken)%@", fgGain, bgRel*100, gap, kept.count,
             kept.count == 8 ? "" : "  ✗"))
for (i, tr) in truth.enumerated() {
    // which detected segment covers this sentence, and is it whole?
    if let sg = kept.first(where: { $0.1 > tr.0 && $0.0 < tr.1 }) {
        let whole = sg.0 <= tr.0 + 0.05 && sg.1 >= tr.1 - 0.05
        let others = truth.filter { $0.0 < sg.1 && $0.1 > sg.0 }.count
        if !whole || others > 1 { print(String(format: "   sentence %d: %@%@", i+1, whole ? "" : "cut short ", others > 1 ? "merged with \(others-1) other(s)" : "")) }
    } else { print("   sentence \(i+1): missed") }
}
