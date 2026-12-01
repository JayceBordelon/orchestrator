import AppKit
import BuildCore
import Metal

/// Draws strands and lights into any texture, for the window and for pictures.
@MainActor
final class StrandRenderer {
    let device: MTLDevice
    private let commands: MTLCommandQueue
    private let strandPipeline: MTLRenderPipelineState
    private let ringPipeline: MTLRenderPipelineState
    private var buffers: [MTLBuffer] = []
    private var turn = 0

    static let shader = """
        #include <metal_stdlib>
        using namespace metal;
        struct In { float2 position; float2 offset; float4 color; float soft; };
        struct Out { float4 position [[position]]; float2 offset; float4 color; float soft [[flat]]; };
        vertex Out strand_vertex(const device In *in [[buffer(0)]], constant float4 &area [[buffer(1)]], uint i [[vertex_id]]) {
            Out out;
            float2 p = (in[i].position - area.zw) / area.xy * 2 - 1;
            out.position = float4(p.x, -p.y, 0, 1);
            out.offset = in[i].offset; out.color = in[i].color; out.soft = in[i].soft;
            return out;
        }
        fragment float4 strand_fragment(Out in [[stage_in]]) {
            float d = length(in.offset) / in.soft;
            return in.color * exp(-d * d);
        }
        struct OrbitIn { float2 position; float across; float along; };
        struct OrbitOut { float4 position [[position]]; float across; float along; };
        struct Light { float4 area; float4 tail; float4 body; float4 head; float4 numbers; };
        vertex OrbitOut orbit_vertex(const device OrbitIn *in [[buffer(0)]], constant Light &l [[buffer(1)]], uint i [[vertex_id]]) {
            OrbitOut out;
            float2 p = (in[i].position - l.area.zw) / l.area.xy * 2 - 1;
            out.position = float4(p.x, -p.y, 0, 1);
            out.across = in[i].across; out.along = in[i].along;
            return out;
        }
        fragment float4 orbit_fragment(OrbitOut in [[stage_in]], constant Light &l [[buffer(1)]]) {
            float d = abs(in.across);
            float k = 1, e = 0.5;
            if (l.numbers.y > 0) {
                float back = fmod(l.numbers.x * l.numbers.z - in.along + 2 * l.numbers.z, l.numbers.z);
                k = 1 - back / l.numbers.y;
                if (k <= 0) discard_fragment();
                e = sin(M_PI_F * pow(k, 1.7));
            }
            // A thin bright line in a wide soft glow.
            float shape = 0.80 * exp(-d * d / 1.1) + 0.16 * exp(-d * d / 9.0) + 0.10 * exp(-d * d / 60.0);
            shape *= smoothstep(18.0, 12.0, d);
            float3 color = mix(l.tail.rgb, l.body.rgb, smoothstep(0.55, 0.8, k));
            color = mix(color, l.head.rgb, smoothstep(0.82, 0.96, k));
            if (l.numbers.y <= 0) color = l.tail.rgb;
            float a = shape * e * l.numbers.w;
            return float4(color * a, a);
        }
        """

    init?(device: MTLDevice?) {
        guard let device, let commands = device.makeCommandQueue(),
            let library = try? device.makeLibrary(source: Self.shader, options: nil)
        else { return nil }
        func pipeline(_ name: String) -> MTLRenderPipelineState? {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: name + "_vertex")
            descriptor.fragmentFunction = library.makeFunction(name: name + "_fragment")
            let target = descriptor.colorAttachments[0]!
            target.pixelFormat = .bgra8Unorm
            target.isBlendingEnabled = true
            target.sourceRGBBlendFactor = .one
            target.sourceAlphaBlendFactor = .one
            target.destinationRGBBlendFactor = .oneMinusSourceAlpha
            target.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try? device.makeRenderPipelineState(descriptor: descriptor)
        }
        guard let strand = pipeline("strand"), let ring = pipeline("orbit") else { return nil }
        self.device = device
        self.commands = commands
        strandPipeline = strand
        ringPipeline = ring
    }

    struct Frame {
        var size: CGSize
        var scale: CGFloat
        var now: Double
        var dark: Bool
        var still: Bool
    }

    /// Draws the field as it is at `frame.now`. `present` adds what has to
    /// happen when the picture is done.
    func draw(
        _ field: StrandField, _ frame: Frame, into texture: MTLTexture,
        present: (MTLCommandBuffer) -> Void = { _ in }
    ) -> MTLCommandBuffer? {
        guard let buffer = commands.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        let vertices = Preferences.strands
            ? StrandScene.vertices(field, now: frame.now, dark: frame.dark, still: frame.still) : []
        if !vertices.isEmpty, let data = room(for: vertices) {
            encoder.setRenderPipelineState(strandPipeline)
            encoder.setVertexBuffer(data, offset: 0, index: 0)
            var place = SIMD4<Float>(Float(frame.size.width), Float(frame.size.height), 0, 0)
            encoder.setVertexBytes(&place, length: MemoryLayout.size(ofValue: place), index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: vertices.count)
        }
        drawOrbits(field, frame, encoder, texture)
        encoder.endEncoding()
        present(buffer)
        buffer.commit()
        return buffer
    }

    private func drawOrbits(
        _ field: StrandField, _ frame: Frame, _ encoder: MTLRenderCommandEncoder, _ texture: MTLTexture
    ) {
        guard !field.orbits.isEmpty else { return }
        encoder.setRenderPipelineState(ringPipeline)
        let scale = frame.scale
        let bounds = CGRect(origin: .zero, size: frame.size)
        let tones = Theme.orbit(dark: frame.dark)
        func tone(_ c: NSColor) -> SIMD4<Float> {
            SIMD4(Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent), 1)
        }
        for (id, orbit) in field.orbits.sorted(by: { $0.key < $1.key }) {
            // A card that is scrolled away takes its light along.
            let row = field.space.row.insetBy(dx: -20, dy: -20)
            let clip = (id == StrandField.orchestrator ? bounds : row).intersection(bounds)
            let x = Int(clip.minX * scale), y = Int(clip.minY * scale)
            let width = min(Int(clip.width * scale), texture.width - x)
            let height = min(Int(clip.height * scale), texture.height - y)
            guard !clip.isNull, width > 0, height > 0, x >= 0, y >= 0 else { continue }
            let vertices = OrbitRing.band(orbit.card, orbit.radius, reach: Theme.Orbit.reach)
            // `setVertexBytes` takes at most 4 KB.
            guard !vertices.isEmpty, vertices.count * MemoryLayout<OrbitVertex>.stride <= 4096 else { continue }
            let way = OrbitRing.length(orbit.card, orbit.radius)
            let rise = orbit.strength * orbit.strength * (3 - 2 * orbit.strength)
            var light = OrbitLight(
                area: SIMD4(Float(bounds.width), Float(bounds.height), 0, 0), tail: tone(tones.0), body: tone(tones.1),
                head: tone(tones.2),
                numbers: SIMD4(
                    Float(orbit.head), frame.still ? -1 : Float(min(way * 0.42, Theme.Orbit.tail)), Float(way), Float(rise)))
            encoder.setScissorRect(MTLScissorRect(x: x, y: y, width: width, height: height))
            encoder.setVertexBytes(vertices, length: vertices.count * MemoryLayout<OrbitVertex>.stride, index: 0)
            encoder.setVertexBytes(&light, length: MemoryLayout<OrbitLight>.stride, index: 1)
            encoder.setFragmentBytes(&light, length: MemoryLayout<OrbitLight>.stride, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: vertices.count)
        }
    }

    /// Three buffers in turn, so none is written while the GPU reads it.
    private func room(for vertices: [StrandVertex]) -> MTLBuffer? {
        let bytes = vertices.count * MemoryLayout<StrandVertex>.stride
        turn = (turn + 1) % 3
        while buffers.count < 3 {
            guard let made = device.makeBuffer(length: 1 << 16, options: .storageModeShared) else { return nil }
            buffers.append(made)
        }
        if buffers[turn].length < bytes {
            guard let made = device.makeBuffer(length: bytes * 2, options: .storageModeShared) else { return nil }
            buffers[turn] = made
        }
        vertices.withUnsafeBytes { buffers[turn].contents().copyMemory(from: $0.baseAddress!, byteCount: bytes) }
        return buffers[turn]
    }

    /// A picture of the field, drawn off screen.
    func image(_ field: StrandField, _ frame: Frame) -> CGImage? {
        let width = Int(frame.size.width * frame.scale), height = Int(frame.size.height * frame.scale)
        let options = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        options.usage = .renderTarget
        options.storageMode = .shared
        guard width > 0, height > 0, let texture = device.makeTexture(descriptor: options),
            let buffer = draw(field, frame, into: texture)
        else { return nil }
        buffer.waitUntilCompleted()
        guard buffer.status == .completed else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        texture.getBytes(
            &bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        let layout = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: layout), provider: provider,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
