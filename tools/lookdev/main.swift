// Renders the drawing to PNG on the Mac without a simulator, so a change can be judged in seconds.
//   lookdev <metallib> <out.png> [key=value ...]
// keys: shot, time, from (previous shot), t0, charge, adapter, temp, cores, link, w, h, scale, yaw, pitch, frames, every, paper, focus, pin, ping, send, edge
import CoreGraphics
import Foundation
import ImageIO
import Metal
import simd
import UniformTypeIdentifiers

let args = CommandLine.arguments
var opt: [String: String] = [:]
for a in args.dropFirst(3) { let p = a.split(separator: "=", maxSplits: 1); opt[String(p[0])] = p.count > 1 ? String(p[1]) : "1" }
func num(_ k: String, _ d: Float) -> Float { opt[k].flatMap(Float.init) ?? d }

let device = MTLCreateSystemDefaultDevice()!
let library = try device.makeLibrary(URL: URL(fileURLWithPath: args[1]))
let twin = Twin()
let renderer = try StageRenderer(device: device, library: library, output: .rgba16Float, twin: twin)
let shots: [String: Shot] = ["overview": .overview, "power": .power, "system": .system, "hardware": .hardware, "control": .control]

let scene = StageScene(twin: twin, shot: shots[opt["from"] ?? opt["shot"] ?? "overview"]!)
scene.size = V2(num("w", 440), num("h", 956))
scene.pixels = num("scale", 2)
var s = StageState()
s.link = ["live": .live, "stale": .stale, "dust": .dust][opt["link"] ?? "live"]!
s.charge = opt["charge"] == "none" ? nil : num("charge", 0.63)
s.volts = s.charge.map { 3.3 + 0.85 * $0 }
s.adapter = opt["adapter"] == "none" ? nil : num("adapter", 1) > 0.5
s.rising = s.adapter
s.watts = num("watts", 4.6)
s.temperature = num("temp", 58)
let c = num("cores", 0.45)
s.cores = SIMD4(c, c * 0.45, min(1, c * 1.7), c * 0.2)
s.fan = 3600; s.network = num("net", 90_000); s.disk = num("disk", 400_000)
s.paper = num("paper", 0)
s.history = (0..<64).map { i in
    let t = Float(i)
    func n(_ k: Float) -> Float { max(0.03, 0.42 * c * 2 * (0.5 + 0.5 * sin(t * 0.21 * k + k * 2.1)) * (0.55 + 0.45 * sin(t * 0.077 * (k + 1) + k))) }
    return SIMD4(n(1), n(2.3), n(1.6), n(3.1))
}
scene.state = s
if let l = opt["leaders"], l == "1" {
    scene.leaders = [(.fanFrame, V3(16, 0, 8), V2(330, 236), 1), (.soc, V3(4, 0, 0), V2(338, 420), 1), (.upsInput, V3(0, 0, 0), V2(104, 520), -1), (.cell0, V3(20, -6, 0), V2(330, 760), 1)]
    scene.leaderAlpha.target = V2(0.8, 0)
}
scene.settle()
if let f = opt["yaw"] { _ = f; var shot = scene.shot; shot.yaw = num("yaw", 38); shot.pitch = num("pitch", shot.pitch); shot.scale = num("zoom", shot.scale); shot.fov = num("fov", shot.fov); scene.go(to: shot, animated: false) }
if opt["focus"] != nil || opt["pin"] != nil {
    var shot = scene.shot
    if let p = opt["pin"].flatMap(Int.init) { shot = .pin(p, turned: opt["turned"] != nil) }
    if let name = opt["focus"] { shot.focus = Piece.allCases.filter { "\($0)" == name } }
    scene.go(to: shot, animated: false); scene.settle()
}
if opt["from"] != nil { scene.go(to: shots[opt["shot"] ?? "overview"]!) }

if opt["picks"] != nil { // what a tap finds, on the middle of every part and on empty ground
    var wrong = 0
    for piece in Piece.allCases where ![.landscape, .pinMarker].contains(piece) {
        let at = scene.project(piece), hit = scene.pick(at)
        guard at.x > 0, at.x < scene.size.x, at.y > 0, at.y < scene.size.y else { print("\(piece) is off the screen"); continue }
        if hit == nil { wrong += 1 }
        print("\(piece) at \(Int(at.x)) \(Int(at.y)) finds \(hit.map { "\($0)" } ?? "nothing")")
    }
    for p in [V2(397, 90), V2(120, 150), V2(20, 700), V2(420, 700)] { let hit = scene.pick(p); if hit != nil { wrong += 1 }; print("empty ground at \(Int(p.x)) \(Int(p.y)) finds \(hit.map { "\($0)" } ?? "nothing")") }
    print(wrong == 0 ? "picking is right" : "\(wrong) WRONG"); exit(wrong == 0 ? 0 : 1)
}

func run(_ seconds: Float) { var left = seconds; while left > 0 { scene.advance(1.0 / 60); left -= 1.0 / 60 } }
run(num("t0", 2))
if let p = opt["ping"] { scene.ping(Piece.allCases.first { "\($0)" == p }!, color: Tint.mint) }
if let p = opt["send"] { scene.send(from: V2(220, 860), to: Piece.allCases.first { "\($0)" == p }!) }
if let to = opt["then"] { var n = s; switch to { case "unplug": n.adapter = false; n.rising = false; case "plug": n.adapter = true; n.rising = true; case "live": n.link = .live; case "dust": n.link = .dust; default: n.link = .stale }; scene.state = n }

let w = Int(scene.size.x * scene.pixels), h = Int(scene.size.y * scene.pixels)
let t = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
t.usage = [.renderTarget, .shaderRead]; t.storageMode = .shared
let target = device.makeTexture(descriptor: t)!
let frames = Int(num("frames", 1)), every = num("every", 0.2), columns = min(frames, Int(num("cols", 6)))
let rows = (frames + columns - 1) / columns
var sheet = [UInt8](repeating: 255, count: w * columns * h * rows * 4)
for i in 0..<frames {
    if i > 0 { run(every) }
    var done: MTLCommandBuffer?
    let start = Date()
    renderer.draw(scene.frame(), to: target) { done = $0 }
    done!.waitUntilCompleted()
    if i == frames - 1 { FileHandle.standardError.write("gpu \(String(format: "%.2f", (done!.gpuEndTime - done!.gpuStartTime) * 1000)) ms, wall \(String(format: "%.1f", Date().timeIntervalSince(start) * 1000)) ms, \(twin.draft.vertices.count) vertices, \(twin.draft.lines.count) lines\n".data(using: .utf8)!) }
    var half = [Float16](repeating: 0, count: w * h * 4)
    target.getBytes(&half, bytesPerRow: w * 8, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
    let x0 = (i % columns) * w, y0 = (i / columns) * h
    half.withUnsafeBufferPointer { src in sheet.withUnsafeMutableBufferPointer { dst in
        DispatchQueue.concurrentPerform(iterations: h) { y in
            for x in 0..<w { for k in 0..<3 {
                let v = min(max(Float(src[(y * w + x) * 4 + k]), 0), 1)
                let g = v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055
                dst[((y0 + y) * w * columns + x0 + x) * 4 + k] = UInt8(g * 255 + 0.5)
            } }
        }
    } }
}
let provider = CGDataProvider(data: Data(sheet) as CFData)!
let image = CGImage(width: w * columns, height: h * rows, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * columns * 4,
                    space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
let out = CGImageDestinationCreateWithURL(URL(fileURLWithPath: args[2]) as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(out, image, nil)
CGImageDestinationFinalize(out)
