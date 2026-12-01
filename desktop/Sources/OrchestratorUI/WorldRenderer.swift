import AppKit
import Metal

/// A pane of glass in the world. Everything about its look is here.
struct PanePart: Equatable {
    var frame: CGRect
    var radius: CGFloat = Theme.Radius.panel
    var look = PaneLook()
    var opacity: Double = 1
}

/// How a pane looks. Colors are with their own strength, not premultiplied.
struct PaneLook: Equatable {
    /// Light over the body, at its upper corner and from its middle on.
    var sheen: SIMD2<Float> = [0.10, 0.03]
    var body: SIMD4<Float> = [4 / 255, 18 / 255, 22 / 255, 0.42]
    var border: SIMD4<Float> = [1, 1, 1, 0.13]
    /// The bright line along the inside of the upper edge.
    var highlight: Float = 0.25
    var shadow: Float = 0.25
    /// Light around it.
    var halo: SIMD4<Float> = .zero
    var haloSize: Float = 13
    /// Light inside along its edge.
    var inner: SIMD4<Float> = .zero
    var innerSize: Float = 18
    /// What lies over it, for what is done.
    var veil: SIMD4<Float> = .zero
}

/// The world behind everything: a field of light, and panes one sees through.
@MainActor
final class WorldRenderer {
    let device: MTLDevice
    private let commands: MTLCommandQueue
    private let worldPipeline: MTLRenderPipelineState
    private let panePipeline: MTLRenderPipelineState
    private let backdropPipeline: MTLRenderPipelineState
    /// The field as it was drawn last, at a quarter of the window's points.
    private var field: (texture: MTLTexture, light: Light)?
    /// How often the field itself was drawn.
    private(set) var fieldsDrawn = 0

    struct Light: Equatable {
        var base: SIMD4<Float>
        var first: SIMD4<Float>
        var second: SIMD4<Float>
        var third: SIMD4<Float>
        var tint: SIMD4<Float>
        /// The window in the field: its size and where it is in it.
        var field: SIMD4<Float>
        /// Saturation, unused, opaque panes, unused.
        var numbers: SIMD4<Float>
        /// How far each light is from its middle.
        var sway = SIMD4<Float>.zero
    }

    private struct PaneUniform {
        var frame: SIMD4<Float>
        var window: SIMD4<Float>
        var body: SIMD4<Float>
        var border: SIMD4<Float>
        var halo: SIMD4<Float>
        var inner: SIMD4<Float>
        var veil: SIMD4<Float>
        /// Radius, sheen at the corner, sheen from the middle, highlight.
        var a: SIMD4<Float>
        /// Shadow, halo size, inner size, opacity.
        var b: SIMD4<Float>
    }

    static let shader = """
        #include <metal_stdlib>
        using namespace metal;
        struct Light { float4 base, first, second, third, tint, field, numbers, sway; };
        struct Pane { float4 frame, window, body, border, halo, inner, veil, a, b; };
        struct V { float4 position [[position]]; float2 at; };

        static float3 saturated(float3 c, float k) {
            float l = dot(c, float3(0.213, 0.715, 0.072));
            return clamp(l + (c - l) * k, 0.0, 1.0);
        }
        // A soft light in the field, full in its middle and gone at its edge.
        static float3 lit(float3 under, float2 p, float2 field, float4 light, float2 middle, float2 reach) {
            float d = length((p - middle * field) / (reach * field));
            float k = clamp(1.0 - d, 0.0, 1.0);
            return mix(under, light.rgb, k * light.a);
        }
        static float3 world(float2 at, constant Light &l) {
            float2 field = l.field.xy, p = at + l.field.zw;
            float3 c = l.base.rgb;
            c = lit(c, p, field, l.third, float2(0.70 + l.sway.x, 0.10), float2(0.40, 0.50));
            c = lit(c, p, field, l.second, float2(0.85, 0.80 + l.sway.y), float2(0.55, 0.70));
            c = lit(c, p, field, l.first, float2(0.18, 0.20 + l.sway.z), float2(0.60, 0.60));
            c = saturated(c, l.numbers.x);
            return mix(c, l.tint.rgb, l.tint.a);
        }
        static float noise(float2 p) {
            return fract(sin(dot(floor(p), float2(12.9898, 78.233))) * 43758.5453) - 0.5;
        }
        vertex V world_vertex(uint i [[vertex_id]], constant float4 &window [[buffer(0)]]) {
            float2 c = float2(i & 1, i >> 1);
            V o; o.at = c * window.xy; o.position = float4(c.x * 2 - 1, 1 - c.y * 2, 0, 1); return o;
        }
        fragment float4 world_fragment(V in [[stage_in]], constant Light &l [[buffer(0)]]) {
            return float4(world(in.at, l), 1);
        }
        // The field is drawn small and only when it changed. It has no detail, a
        // grain under one step of the display keeps it from banding.
        fragment float4 backdrop_fragment(
            V in [[stage_in]], constant float4 &window [[buffer(0)]], texture2d<float> field [[texture(0)]]) {
            constexpr sampler smooth_(filter::linear, address::clamp_to_edge);
            return float4(field.sample(smooth_, in.at / window.xy).rgb + noise(in.position.xy) * 1.2 / 255, 1);
        }
        vertex V pane_vertex(uint i [[vertex_id]], constant Pane &p [[buffer(0)]]) {
            float2 c = float2(i & 1, i >> 1);
            float2 at = p.frame.xy - 70 + c * (p.frame.zw + 140);
            V o; o.at = at; float2 n = at / p.window.xy;
            o.position = float4(n.x * 2 - 1, 1 - n.y * 2, 0, 1); return o;
        }
        static float box(float2 p, float2 half_, float r) {
            float2 q = abs(p) - half_ + r;
            return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
        }
        static float2 erf2(float2 x) {
            float2 s = sign(x), a = abs(x);
            x = 1.0 + (0.278393 + (0.230389 + 0.078108 * (a * a)) * a) * a;
            x *= x; return s - s / (x * x);
        }
        static float shadowX(float x, float y, float sigma, float corner, float2 half_) {
            float delta = min(half_.y - corner - abs(y), 0.0);
            float curved = half_.x - corner + sqrt(max(0.0, corner * corner - delta * delta));
            float2 integral = 0.5 + 0.5 * erf2((x + float2(-curved, curved)) * (0.70710678 / sigma));
            return integral.y - integral.x;
        }
        // How much of a blurred rounded box covers a point.
        static float blurred(float2 p, float2 half_, float sigma, float corner) {
            float low = p.y - half_.y, high = p.y + half_.y;
            float start = clamp(-3.0 * sigma, low, high), end = clamp(3.0 * sigma, low, high);
            float s = (end - start) / 4.0, y = start + s * 0.5, v = 0.0;
            for (int i = 0; i < 4; i++) {
                v += shadowX(p.x, p.y - y, sigma, corner, half_) * exp(-(y * y) / (2 * sigma * sigma)) / (2.5066283 * sigma) * s;
                y += s;
            }
            return v;
        }
        static float4 over(float4 under, float3 color, float a) {
            return float4(color * a + under.rgb * (1 - a), a + under.a * (1 - a));
        }
        fragment float4 pane_fragment(V in [[stage_in]], constant Pane &p [[buffer(0)]], constant Light &l [[buffer(1)]]) {
            float2 half_ = p.frame.zw * 0.5, q = in.at - p.frame.xy - half_;
            float r = min(p.a.x, min(half_.x, half_.y));
            float d = box(q, half_, r);
            float inside = clamp(0.5 - d * p.window.z, 0.0, 1.0);
            float4 o = float4(0);
            // Beyond this nothing of its shadow or its light is left.
            if (d > 58) discard_fragment();
            if (inside < 1) {
                float s = p.b.x * blurred(q - float2(0, 12), half_, 15, r);
                o = over(o, l.numbers.z > 0.5 ? float3(0.05, 0.16, 0.18) : float3(0), s);
                if (p.halo.a > 0) o = over(o, p.halo.rgb, p.halo.a * blurred(q, half_, p.b.y, r));
                o *= 1 - inside;
            }
            if (inside > 0) {
                float4 b = float4(0);
                b = over(b, p.body.rgb, p.body.a);
                float2 way = float2(0.34202, 0.93969);
                float t = dot(q, way) / (p.frame.z * way.x + p.frame.w * way.y) + 0.5;
                b = over(b, float3(1), mix(p.a.y, p.a.z, clamp(t / 0.45, 0.0, 1.0)));
                // Away from the edge there is only the body.
                if (d < -3 && p.inner.a == 0) return over(b, p.veil.rgb, p.veil.a) * p.b.w;
                float pad = box(q, half_ - 1, max(r - 1, 0.0));
                float within = clamp(0.5 - pad * p.window.z, 0.0, 1.0);
                if (p.inner.a > 0) b = over(b, p.inner.rgb, p.inner.a * (1 - blurred(q, half_ - 1, p.b.z, max(r - 1, 0.0))) * within);
                float below = box(q - float2(0, 1), half_ - 1, max(r - 1, 0.0));
                b = over(b, float3(1), p.a.w * within * clamp(0.5 + below * p.window.z, 0.0, 1.0));
                b = over(b, p.veil.rgb, p.veil.a);
                b = over(b, p.border.rgb, p.border.a * (1 - within));
                o += b * inside;
            }
            return o * p.b.w;
        }
        """

    init?(device: MTLDevice?) {
        guard let device, let commands = device.makeCommandQueue(),
            let library = try? device.makeLibrary(source: Self.shader, options: nil)
        else { return nil }
        func pipeline(
            _ name: String, vertex: String? = nil, blends: Bool, format: MTLPixelFormat = .bgra8Unorm
        ) -> MTLRenderPipelineState? {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: (vertex ?? name) + "_vertex")
            descriptor.fragmentFunction = library.makeFunction(name: name + "_fragment")
            let target = descriptor.colorAttachments[0]!
            target.pixelFormat = format
            target.isBlendingEnabled = blends
            target.sourceRGBBlendFactor = .one
            target.sourceAlphaBlendFactor = .one
            target.destinationRGBBlendFactor = .oneMinusSourceAlpha
            target.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try? device.makeRenderPipelineState(descriptor: descriptor)
        }
        guard let world = pipeline("world", blends: false, format: .rgba16Float), let pane = pipeline("pane", blends: true),
            let backdrop = pipeline("backdrop", vertex: "world", blends: false)
        else { return nil }
        backdropPipeline = backdrop
        self.device = device
        self.commands = commands
        worldPipeline = world
        panePipeline = pane
    }

    struct Frame: Equatable {
        var size: CGSize
        var scale: CGFloat
        var dark: Bool
        /// One solid tone, with transparency reduced.
        var flat = false
        /// The whole field with nothing over it, as it is around the window.
        var isPage = false
        /// Slow time, in which the lights drift.
        var drift: Double = 0
    }

    /// The window is a part of a larger field, as if it stood in it.
    static func light(_ frame: Frame) -> Light {
        let tones = Theme.world(dark: frame.dark)
        if frame.isPage {
            return Light(
                base: tones.base, first: tones.first, second: tones.second, third: tones.third, tint: .zero,
                field: SIMD4(Float(frame.size.width), Float(frame.size.height), 0, 0), numbers: SIMD4(1, 0, 0, 0))
        }
        if frame.flat {
            let tone = Theme.Glass.ground(dark: frame.dark)
            return Light(
                base: tone, first: .zero, second: .zero, third: .zero, tint: .zero, field: SIMD4(1, 1, 0, 0),
                numbers: SIMD4(1, 0, frame.dark ? 0 : 1, 0))
        }
        let field = CGSize(width: frame.size.width / 0.95, height: frame.size.height / 0.90)
        return Light(
            base: tones.base, first: tones.first, second: tones.second, third: tones.third, tint: tones.tint,
            field: SIMD4(
                Float(field.width), Float(field.height), Float(field.width * 0.025), Float(field.height * 0.03)),
            numbers: SIMD4(tones.saturation, 0, frame.dark ? 0 : 1, 0),
            sway: SIMD4(
                Float(0.015 * sin(frame.drift * 0.7)), Float(0.015 * sin(frame.drift * 0.5 + 2)),
                Float(0.012 * sin(frame.drift * 0.6 + 4)), 0))
    }

    func draw(
        _ panes: [PanePart], _ frame: Frame, into texture: MTLTexture, present: (MTLCommandBuffer) -> Void = { _ in }
    ) -> MTLCommandBuffer? {
        guard let buffer = commands.makeCommandBuffer() else { return nil }
        var light = Self.light(frame)
        var window = SIMD4<Float>(Float(frame.size.width), Float(frame.size.height), Float(frame.scale), 0)
        guard let field = backdrop(light, window, frame, buffer) else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        encoder.setRenderPipelineState(backdropPipeline)
        encoder.setVertexBytes(&window, length: 16, index: 0)
        encoder.setFragmentBytes(&window, length: 16, index: 0)
        encoder.setFragmentTexture(field, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.setRenderPipelineState(panePipeline)
        encoder.setFragmentBytes(&light, length: MemoryLayout<Light>.stride, index: 1)
        for pane in panes where pane.opacity > 0 && pane.frame.width > 1 && pane.frame.height > 1 {
            var uniform = Self.uniform(pane, window)
            encoder.setVertexBytes(&uniform, length: MemoryLayout<PaneUniform>.stride, index: 0)
            encoder.setFragmentBytes(&uniform, length: MemoryLayout<PaneUniform>.stride, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        encoder.endEncoding()
        present(buffer)
        buffer.commit()
        return buffer
    }

    /// The field, drawn again only if a light moved or the window changed.
    private func backdrop(
        _ light: Light, _ window: SIMD4<Float>, _ frame: Frame, _ buffer: MTLCommandBuffer
    ) -> MTLTexture? {
        let width = max(Int(frame.size.width / 2), 1), height = max(Int(frame.size.height / 2), 1)
        if let field, field.light == light, field.texture.width == width, field.texture.height == height { return field.texture }
        var texture = field?.texture
        if texture?.width != width || texture?.height != height {
            let options = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
            options.usage = [.renderTarget, .shaderRead]
            options.storageMode = .private
            texture = device.makeTexture(descriptor: options)
        }
        guard let texture else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        var light = light, window = window
        encoder.setRenderPipelineState(worldPipeline)
        encoder.setVertexBytes(&window, length: 16, index: 0)
        encoder.setFragmentBytes(&light, length: MemoryLayout<Light>.stride, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        field = (texture, light)
        fieldsDrawn += 1
        return texture
    }

    private static func uniform(_ pane: PanePart, _ window: SIMD4<Float>) -> PaneUniform {
        let look = pane.look
        return PaneUniform(
            frame: SIMD4(
                Float(pane.frame.minX), Float(pane.frame.minY), Float(pane.frame.width), Float(pane.frame.height)),
            window: window, body: look.body, border: look.border, halo: look.halo, inner: look.inner, veil: look.veil,
            a: SIMD4(Float(pane.radius), look.sheen.x, look.sheen.y, look.highlight),
            b: SIMD4(look.shadow, look.haloSize, look.innerSize, Float(pane.opacity)))
    }

    /// A picture of the world, drawn off screen.
    func image(_ panes: [PanePart], _ frame: Frame) -> CGImage? {
        let width = Int(frame.size.width * frame.scale), height = Int(frame.size.height * frame.scale)
        guard let texture = device.makePicture(width, height), let buffer = draw(panes, frame, into: texture) else {
            return nil
        }
        buffer.waitUntilCompleted()
        return buffer.status == .completed ? texture.picture() : nil
    }
}

extension MTLDevice {
    /// A texture one can draw into and read.
    func makePicture(_ width: Int, _ height: Int) -> MTLTexture? {
        guard width > 0, height > 0 else { return nil }
        let options = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        options.usage = .renderTarget
        options.storageMode = .shared
        return makeTexture(descriptor: options)
    }
}

extension MTLTexture {
    func picture() -> CGImage? {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        let layout = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: layout),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
