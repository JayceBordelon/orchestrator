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

/// One strand for each root, whole from the crown to its bead. Together they
/// are the trunk, below it they part.
func tree(_ count: Int, roots: [Float], open: Float, turns: Float, reach: Float, thick: Float, fine: Float) -> [[P]] {
    let top: Float = 0.82, foot: Float = 0.02
    return roots.enumerated().map { index, k in
        let phase = Float(index) * 2 * .pi / Float(roots.count) + 0.6
        return (0..<count).map { step in
            let t = Float(step) / Float(count - 1)
            let split: Float = 0.46
            if t < split {
                let u = t / split
                // The calm split: parted in the middle, whole at both ends.
                let wide = open * sin(.pi * u) * sin(.pi * u)
                let angle = phase + u * turns
                let pull = ease((u - 0.72) / 0.28)
                let x = wide * cos(angle) * (1 - pull) + k * 0.055 * pull
                let slim = open == 0 ? thick * (0.60 + 0.40 * u) : thick * (1 - 0.42 * sin(.pi * u)) * (0.72 + 0.28 * ease(u * 2.4))
                return P(x, top + (foot - top) * u, 0.8 * wide * sin(angle) * (1 - pull), slim - (slim - fine * 1.5) * pull)
            }
            // A root: straight down out of the trunk, then out and away.
            let u = (t - split) / (1 - split)
            let a = SIMD2<Float>(k * 0.055, foot)
            let b = SIMD2<Float>(k * 0.075, foot - 0.46)
            let c = SIMD2<Float>(k * reach * 0.62, foot - 0.60)
            let d = SIMD2<Float>(k * reach, foot - 0.84 + 0.17 * k * k)
            let v = 1 - u
            let at = a * (v * v * v) + b * (3 * v * v * u) + c * (3 * v * u * u) + d * (u * u * u)
            let z = 0.07 * sin(u * 3.0 + phase) * u
            let body = fine * (1.5 - 0.8 * u)
            let bead = u > 0.91 ? 0.070 * sqrt(max(0, 1 - pow((u - 0.968) / 0.058, 2))) : 0
            return P(at.x, at.y, z, max(body, bead))
        }
    }
}

for (scene, name, strands) in [
    (0, "t1-split", tree(170, roots: [-1, -0.5, 0, 0.5, 1], open: 0.21, turns: 1.8, reach: 0.74, thick: 0.102, fine: 0.052)),
    (1, "t2-twist", tree(170, roots: [-1, -0.5, 0, 0.5, 1], open: 0.15, turns: 5.4, reach: 0.74, thick: 0.088, fine: 0.052)),
    (3, "t3-plain", tree(170, roots: [-1, 0, 1], open: 0, turns: 0, reach: 0.68, thick: 0.15, fine: 0.07)),
] {
    let heads = 0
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
            size: Int32(size), tileY: Int32(y), tileH: Int32(tile), aa: 2, light: Int32(heads))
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
