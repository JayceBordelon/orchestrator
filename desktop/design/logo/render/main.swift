// render <metal source> <out dir> [size]: the three directions at full size.
import AppKit
import Metal

struct Params { var scene, strands, points, size, tileY, tileH, aa, light: Int32 }

let source = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
let out = URL(fileURLWithPath: CommandLine.arguments[2])
let size = CommandLine.arguments.count > 3 ? Int(CommandLine.arguments[3])! : 1024
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let device = MTLCreateSystemDefaultDevice()!
let queue = device.makeCommandQueue()!
let library = try device.makeLibrary(source: source, options: nil)
let pipeline = try device.makeComputePipelineState(function: library.makeFunction(name: "render")!)

typealias P = SIMD4<Float>
func ease(_ x: Float) -> Float { let t = min(max(x, 0), 1); return t * t * (3 - 2 * t) }

/// The spine of the b: the trunk, tangent into its bowl. 0 to 1.
func spine(_ t: Float, sweep: Float = 4.55) -> (SIMD2<Float>, SIMD2<Float>) {
    let left: Float = -0.46, center = SIMD2<Float>(0.0, -0.28), radius: Float = 0.46, top: Float = 0.82
    let straight = top - center.y, arc = radius * sweep, total = straight + arc, at = t * total
    if at < straight { return (SIMD2(left, top - at), SIMD2(1, 0)) }
    let angle = Float.pi + (at - straight) / radius
    let normal = SIMD2<Float>(cos(angle), sin(angle))
    return (center + normal * radius, -normal)
}

func ribbonB(_ count: Int) -> [[P]] {
    (0..<3).map { strand in
        let k = Float(strand) - 1
        return (0..<count).map { index in
            let t = Float(index) / Float(count - 1)
            let (point, normal) = spine(t)
            // One trunk, three ribbons in the bowl, one tip.
            let spread = ease((t - 0.20) / 0.22) * (1 - ease((t - 0.80) / 0.18))
            let weave = sin((t - 0.2) * 7.2 + k * 2.1)
            let offset = normal * (k * 0.185 * spread)
            let z = spread * (0.12 * weave + 0.05 * k)
            let width = 0.152 - 0.080 * spread
            return P(point.x + offset.x + 0.02, point.y + offset.y, z, width)
        }
    }
}

/// One trunk opens into three ribbons that twist around each other and meet
/// again in one tip, like a flame.
func splitTrunk(_ count: Int) -> [[P]] {
    (0..<3).map { strand in
        let phase = Float(strand) * 2 * .pi / 3 + 0.5
        return (0..<count).map { index in
            let t = Float(index) / Float(count - 1)
            let open = sin(.pi * ease((t - 0.16) / 0.80))
            let turn = phase + t * 3.0
            let width = 0.165 - 0.085 * open - 0.075 * ease((t - 0.72) / 0.28)
            return P(0.40 * open * cos(turn), -0.80 + 1.62 * t, 0.30 * open * sin(turn), width)
        }
    }
}

func cutB(_ count: Int) -> [[P]] {
    [(0..<count).map { index in
        let (p, _) = spine(Float(index) / Float(count - 1))
        return P(p.x * 0.66 + 0.02, p.y * 0.66, 0, 0.088)
    }]
}

for (scene, name, strands) in [
    (0, "a-ribbon", ribbonB(150)), (1, "b-trunk", splitTrunk(130)), (2, "c-block", cutB(120)),
] {
    let points = strands.flatMap { $0 }
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .rgba8Unorm, width: size, height: size, mipmapped: false)
    descriptor.usage = [.shaderWrite, .shaderRead]
    descriptor.storageMode = .shared
    let texture = device.makeTexture(descriptor: descriptor)!
    let buffer = device.makeBuffer(bytes: points, length: points.count * MemoryLayout<P>.stride)!
    let tile = 8
    for y in stride(from: 0, to: size, by: tile) {
        var params = Params(
            scene: Int32(scene), strands: Int32(strands.count), points: Int32(strands[0].count),
            size: Int32(size), tileY: Int32(y), tileH: Int32(tile), aa: 2, light: 0)
        let commands = queue.makeCommandBuffer()!
        let encoder = commands.makeComputeCommandEncoder()!
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(texture, index: 0)
        encoder.setBytes(&params, length: MemoryLayout<Params>.stride, index: 0)
        encoder.setBuffer(buffer, offset: 0, index: 1)
        encoder.dispatchThreads(
            MTLSize(width: size, height: min(tile, size - y), depth: 1),
            threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { fatalError("\(error)") }
    }
    var pixels = [UInt8](repeating: 0, count: size * size * 4)
    texture.getBytes(
        &pixels, bytesPerRow: size * 4, from: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0)
    let provider = CGDataProvider(data: Data(pixels) as CFData)!
    let image = CGImage(
        width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
        decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
        .write(to: out.appendingPathComponent("\(name).png"))
    print(name)
}
