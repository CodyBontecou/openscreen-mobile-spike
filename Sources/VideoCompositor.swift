import AVFoundation
import CoreVideo

final class VideoCompositor: NSObject, AVVideoCompositing {

    private let renderQueue = DispatchQueue(label: "com.openscreen.mobilespike.render")
    private var renderContext: AVVideoCompositionRenderContext?
    private var renderer: MetalRenderer?

    let sourcePixelBufferAttributes: [String : Any]? = [
        kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
        kCVPixelBufferMetalCompatibilityKey as String: true,
        kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()
    ]

    let requiredPixelBufferAttributesForRenderContext: [String : Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
        kCVPixelBufferMetalCompatibilityKey as String: true,
        kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()
    ]

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {
        renderQueue.sync {
            self.renderContext = newRenderContext
        }
    }

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        renderQueue.async {
            do {
                if self.renderer == nil {
                    self.renderer = try MetalRenderer()
                }
                guard let renderer = self.renderer,
                      let instruction = request.videoCompositionInstruction as? ZoomCompositionInstruction else {
                    request.finish(with: NSError(
                        domain: "VideoCompositor",
                        code: -1,
                        userInfo: [NSLocalizedDescriptionKey: "Missing renderer or instruction"]
                    ))
                    return
                }
                guard let sourceFrame = request.sourceFrame(byTrackID: instruction.sourceTrackID) else {
                    request.finish(with: NSError(
                        domain: "VideoCompositor",
                        code: -2,
                        userInfo: [NSLocalizedDescriptionKey: "Source frame missing for track"]
                    ))
                    return
                }
                guard let dest = request.renderContext.newPixelBuffer() else {
                    request.finish(with: NSError(
                        domain: "VideoCompositor",
                        code: -3,
                        userInfo: [NSLocalizedDescriptionKey: "Couldn't allocate destination buffer"]
                    ))
                    return
                }

                let (focus, scale) = instruction.zoomState(at: request.compositionTime)
                let uniforms = FrameUniforms(
                    videoOrigin: instruction.videoOrigin,
                    videoSize: instruction.videoSize,
                    zoomFocus: focus,
                    zoomScale: scale,
                    sourceRotation: instruction.sourceRotation,
                    gradientTop: instruction.gradient.top,
                    gradientBottom: instruction.gradient.bottom
                )

                try renderer.render(source: sourceFrame, destination: dest, uniforms: uniforms)
                request.finish(withComposedVideoFrame: dest)
            } catch {
                request.finish(with: error)
            }
        }
    }

    func cancelAllPendingVideoCompositionRequests() {
        renderQueue.sync { /* nothing buffered for the spike */ }
    }
}
