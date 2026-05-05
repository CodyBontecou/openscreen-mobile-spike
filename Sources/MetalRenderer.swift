import Metal
import CoreVideo
import simd

enum MetalRendererError: LocalizedError {
    case noDevice
    case libraryUnavailable
    case pipelineFailed(String)
    case textureCacheFailed
    case textureFromBufferFailed
    case commandBufferFailed

    var errorDescription: String? {
        switch self {
        case .noDevice: return "Metal is not available on this device."
        case .libraryUnavailable: return "Default Metal library is missing."
        case .pipelineFailed(let m): return "Pipeline state failed: \(m)"
        case .textureCacheFailed: return "Couldn't create CVMetalTextureCache."
        case .textureFromBufferFailed: return "Couldn't bind CVPixelBuffer as MTLTexture."
        case .commandBufferFailed: return "Metal command buffer failed."
        }
    }
}

struct FrameUniforms {
    var videoOrigin: SIMD2<Float>
    var videoSize: SIMD2<Float>
    var zoomFocus: SIMD2<Float>
    var zoomScale: Float
    var sourceRotation: Int32
    var _pad0: Int32 = 0
    var _pad1: Int32 = 0
    var _pad2: Int32 = 0
    var gradientTop: SIMD4<Float>
    var gradientBottom: SIMD4<Float>
}

final class MetalRenderer {
    let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipelineState: MTLRenderPipelineState
    private let sampler: MTLSamplerState
    private var textureCache: CVMetalTextureCache

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw MetalRendererError.noDevice
        }
        self.device = device

        guard let queue = device.makeCommandQueue() else {
            throw MetalRendererError.pipelineFailed("makeCommandQueue returned nil")
        }
        self.commandQueue = queue

        guard let library = device.makeDefaultLibrary() else {
            throw MetalRendererError.libraryUnavailable
        }
        guard let vfn = library.makeFunction(name: "quadVertex"),
              let ffn = library.makeFunction(name: "quadFragment") else {
            throw MetalRendererError.pipelineFailed("Shader functions missing")
        }

        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vfn
        desc.fragmentFunction = ffn
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        do {
            self.pipelineState = try device.makeRenderPipelineState(descriptor: desc)
        } catch {
            throw MetalRendererError.pipelineFailed(error.localizedDescription)
        }

        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear
        sd.magFilter = .linear
        sd.sAddressMode = .clampToEdge
        sd.tAddressMode = .clampToEdge
        guard let s = device.makeSamplerState(descriptor: sd) else {
            throw MetalRendererError.pipelineFailed("makeSamplerState returned nil")
        }
        self.sampler = s

        var cacheOut: CVMetalTextureCache?
        let status = CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cacheOut)
        guard status == kCVReturnSuccess, let cache = cacheOut else {
            throw MetalRendererError.textureCacheFailed
        }
        self.textureCache = cache
    }

    func render(source: CVPixelBuffer,
                destination: CVPixelBuffer,
                uniforms: FrameUniforms) throws {
        let srcW = CVPixelBufferGetWidth(source)
        let srcH = CVPixelBufferGetHeight(source)
        let dstW = CVPixelBufferGetWidth(destination)
        let dstH = CVPixelBufferGetHeight(destination)

        guard let srcTex = makeTexture(from: source, width: srcW, height: srcH) else {
            throw MetalRendererError.textureFromBufferFailed
        }
        guard let dstTex = makeTexture(from: destination, width: dstW, height: dstH) else {
            throw MetalRendererError.textureFromBufferFailed
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = dstTex
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        pass.colorAttachments[0].storeAction = .store

        guard let cmd = commandQueue.makeCommandBuffer(),
              let enc = cmd.makeRenderCommandEncoder(descriptor: pass) else {
            throw MetalRendererError.commandBufferFailed
        }

        enc.setRenderPipelineState(pipelineState)
        enc.setFragmentTexture(srcTex, index: 0)
        enc.setFragmentSamplerState(sampler, index: 0)

        var u = uniforms
        enc.setFragmentBytes(&u, length: MemoryLayout<FrameUniforms>.stride, index: 0)

        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        enc.endEncoding()

        cmd.commit()
        cmd.waitUntilCompleted()

        if let err = cmd.error {
            throw MetalRendererError.pipelineFailed(err.localizedDescription)
        }
    }

    private func makeTexture(from buffer: CVPixelBuffer, width: Int, height: Int) -> MTLTexture? {
        var cvTex: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            textureCache,
            buffer,
            nil,
            .bgra8Unorm,
            width,
            height,
            0,
            &cvTex
        )
        guard status == kCVReturnSuccess, let cvTex else { return nil }
        return CVMetalTextureGetTexture(cvTex)
    }

    func flushCache() {
        CVMetalTextureCacheFlush(textureCache, 0)
    }
}
