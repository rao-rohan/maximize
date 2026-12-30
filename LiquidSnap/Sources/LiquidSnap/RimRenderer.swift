import AppKit
import Metal
import MetalKit
import QuartzCore
import SnapCore

/// What the rim shader draws, in top-left-origin points local to the display.
struct RimScene {
    struct Window { var frame: CGRect; var radius: CGFloat; var presence: Double }
    /// The rim hugs the outside of these; their interiors are cut out.
    var windows: [Window] = []
    /// Extra liquid blended into the rims: bridge bulges and filled gaps.
    var liquid: [CGRect] = []
    var isEmpty: Bool { windows.isEmpty }
}

/// Draws rims as one signed-distance field, so shapes that come close flow together.
@MainActor
final class RimRenderer {
    static let maximumShapes = 24
    let layer = CAMetalLayer()
    private let device: any MTLDevice
    private let queue: any MTLCommandQueue
    private let pipeline: any MTLRenderPipelineState
    private let sampler: any MTLSamplerState
    private let blank: any MTLTexture
    var wallpaper: (any MTLTexture)?

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        do {
            let library = try device.makeLibrary(source: Self.source, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "rimVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "rimFragment")
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            NSLog("LiquidSnap: rim shader failed: \(error)")
            return nil
        }
        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.minFilter = .linear
        samplerDescriptor.magFilter = .linear
        let blankDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1, height: 1, mipmapped: false)
        guard let sampler = device.makeSamplerState(descriptor: samplerDescriptor),
              let blank = device.makeTexture(descriptor: blankDescriptor) else { return nil }
        self.device = device; self.queue = queue; self.sampler = sampler; self.blank = blank
        layer.device = device
        layer.pixelFormat = .bgra8Unorm
        layer.isOpaque = false
        layer.framebufferOnly = true
        // Snapshots move in Core Animation, so the rim must land in the same transaction.
        layer.presentsWithTransaction = true
    }

    func setWallpaper(_ image: CGImage) {
        wallpaper = try? MTKTextureLoader(device: device).newTexture(cgImage: image, options: [.SRGB: false])
    }

    func render(_ scene: RimScene, tuning: Tuning, scale: CGFloat) {
        let size = layer.bounds.size
        guard size.width > 0 else { return }
        layer.contentsScale = scale
        let pixels = CGSize(width: size.width * scale, height: size.height * scale)
        if layer.drawableSize != pixels { layer.drawableSize = pixels }
        guard let drawable = layer.nextDrawable(), let commands = queue.makeCommandBuffer() else { return }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }

        func rect(_ r: CGRect) -> SIMD4<Float> {
            SIMD4(Float(r.midX), Float(r.midY), Float(r.width / 2), Float(r.height / 2))
        }
        // Each shape is two float4: centre + half-size, then radius, presence, kind.
        var shapes: [SIMD4<Float>] = []
        for w in scene.windows.prefix(Self.maximumShapes) {
            shapes += [rect(w.frame), SIMD4(Float(w.radius), Float(w.presence), 0, 0)]
        }
        for l in scene.liquid.prefix(Self.maximumShapes - scene.windows.prefix(Self.maximumShapes).count) {
            shapes += [rect(l), SIMD4(Float(min(10, min(l.width, l.height) / 2)), 1, 1, 0)]
        }
        if !shapes.isEmpty {
            // Restrict shading to the area the rim can touch; most of the display is empty.
            let bounds = scene.windows.map(\.frame).reduce(CGRect.null) { $0.union($1) }
                .insetBy(dx: -80, dy: -80).intersection(CGRect(origin: .zero, size: size))
            if !bounds.isEmpty {
                encoder.setScissorRect(MTLScissorRect(
                    x: Int(bounds.minX * scale), y: Int(bounds.minY * scale),
                    width: min(Int(bounds.width * scale), Int(pixels.width) - Int(bounds.minX * scale)),
                    height: min(Int(bounds.height * scale), Int(pixels.height) - Int(bounds.minY * scale))))
                var uniforms: [SIMD4<Float>] = [
                    SIMD4(Float(size.width), Float(size.height), Float(scale), Float(shapes.count / 2)),
                    SIMD4(Float(tuning.rimWidth), Float(tuning.blendStrength), Float(tuning.glow), wallpaper == nil ? 0 : 1),
                ]
                encoder.setRenderPipelineState(pipeline)
                encoder.setFragmentBytes(&uniforms, length: MemoryLayout<SIMD4<Float>>.stride * 2, index: 0)
                encoder.setFragmentBytes(&shapes, length: MemoryLayout<SIMD4<Float>>.stride * shapes.count, index: 1)
                encoder.setFragmentTexture(wallpaper ?? blank, index: 0)
                encoder.setFragmentSamplerState(sampler, index: 0)
                encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
        }
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilScheduled()
        drawable.present()
    }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;

    vertex float4 rimVertex(uint id [[vertex_id]]) {
        return float4(id == 1 ? 3.0 : -1.0, id == 2 ? 3.0 : -1.0, 0.0, 1.0);
    }

    static float roundedBox(float2 p, float4 box, float radius) {
        float r = min(radius, min(box.z, box.w));
        float2 q = abs(p - box.xy) - box.zw + r;
        return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
    }

    static float smoothMin(float a, float b, float k) {
        float h = max(k - abs(a - b), 0.0) / k;
        return min(a, b) - h * h * k * 0.25;
    }

    struct Field { float outer; float inner; float presence; };

    static Field field(float2 p, constant float4 *shapes, int count, float rim, float k) {
        Field f = { 1e5, 1e5, 0.0 };
        for (int i = 0; i < count; i++) {
            float4 box = shapes[2 * i], info = shapes[2 * i + 1];
            float d = roundedBox(p, box, info.x);
            if (info.z < 0.5) {
                if (d < f.inner) { f.presence = info.y; }
                f.inner = min(f.inner, d);
                f.outer = smoothMin(f.outer, d - rim * info.y, k * clamp(info.y, 0.05, 1.0));
            } else {
                f.outer = smoothMin(f.outer, d, k);
            }
        }
        return f;
    }

    fragment float4 rimFragment(float4 position [[position]],
                                constant float4 *u [[buffer(0)]],
                                constant float4 *shapes [[buffer(1)]],
                                texture2d<float> wallpaper [[texture(0)]],
                                sampler smp [[sampler(0)]]) {
        float2 size = u[0].xy;
        float scale = u[0].z;
        int count = int(u[0].w);
        float rim = u[1].x, k = max(u[1].y, 0.5), glow = u[1].z;
        float2 p = position.xy / scale;

        Field f = field(p, shapes, count, rim, k);
        if (f.outer > 40.0 || f.presence <= 0.0) { return float4(0.0); }
        float cutout = clamp(f.inner * scale + 0.5, 0.0, 1.0);
        float body = clamp(0.5 - f.outer * scale, 0.0, 1.0) * cutout;

        // The surface normal bends the wallpaper lookup, which is what makes it read as glass.
        float e = 0.75;
        float2 n = float2(field(p + float2(e, 0), shapes, count, rim, k).outer - field(p - float2(e, 0), shapes, count, rim, k).outer,
                          field(p + float2(0, e), shapes, count, rim, k).outer - field(p - float2(0, e), shapes, count, rim, k).outer);
        n = length(n) > 1e-4 ? normalize(n) : float2(0.0);
        float edge = exp(-pow(f.outer / 1.3, 2.0));
        float lens = exp(f.outer / 5.0);

        float3 backdrop = u[1].w > 0.5 ? wallpaper.sample(smp, (p - n * lens * 14.0) / size).rgb : float3(0.80, 0.87, 1.0);
        // Lit from above, but only near the edge: deep inside, the normal flips abruptly.
        float light = 0.5 - 0.5 * n.y * saturate(lens);
        float3 glass = mix(backdrop, float3(1.0), 0.24 + 0.16 * light);
        glass += edge * (0.18 + 0.30 * light);
        float alpha = u[1].w > 0.5 ? 1.0 : 0.62;

        float4 color = float4(saturate(glass), 1.0) * body * alpha;
        float outside = clamp(f.outer * scale + 0.5, 0.0, 1.0) * cutout;
        float shine = glow * 0.45 * exp(-max(f.outer, 0.0) / 5.0) * outside * f.presence;
        color += float4(mix(backdrop, float3(1.0), 0.45), 1.0) * shine;
        float shade = 0.16 * exp(-max(f.outer, 0.0) / 9.0) * outside * f.presence;
        color.a = min(1.0, color.a + shade * (1.0 - color.a));
        return color;
    }
    """
}
