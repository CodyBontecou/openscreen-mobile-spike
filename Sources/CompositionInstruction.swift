import AVFoundation
import CoreMedia
import simd

/// One zoom region inside the timeline, time-relative to the instruction start.
struct ZoomRegion {
    var start: CMTime
    var end: CMTime
    var rampDuration: CMTime   // ease-in/out duration
    var focus: SIMD2<Float>    // normalized focus point in source-uv coords
    var scale: Float           // peak zoom (1.0 = no zoom)
}

struct GradientBackground {
    var top: SIMD4<Float>
    var bottom: SIMD4<Float>
}

/// Carries everything the custom compositor needs to render a frame.
final class ZoomCompositionInstruction: NSObject, AVVideoCompositionInstructionProtocol {
    let timeRange: CMTimeRange
    let enablePostProcessing: Bool = false
    let containsTweening: Bool = true
    let requiredSourceTrackIDs: [NSValue]!
    let passthroughTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid

    let sourceTrackID: CMPersistentTrackID
    let videoOrigin: SIMD2<Float>
    let videoSize: SIMD2<Float>
    let sourceRotation: Int32
    let gradient: GradientBackground
    let zoomRegions: [ZoomRegion]

    init(timeRange: CMTimeRange,
         sourceTrackID: CMPersistentTrackID,
         videoOrigin: SIMD2<Float>,
         videoSize: SIMD2<Float>,
         sourceRotation: Int32,
         gradient: GradientBackground,
         zoomRegions: [ZoomRegion]) {
        self.timeRange = timeRange
        self.sourceTrackID = sourceTrackID
        self.videoOrigin = videoOrigin
        self.videoSize = videoSize
        self.sourceRotation = sourceRotation
        self.gradient = gradient
        self.zoomRegions = zoomRegions
        self.requiredSourceTrackIDs = [NSNumber(value: sourceTrackID)]
        super.init()
    }

    /// Compute zoom focus + scale at a given composition time using smoothstep ease.
    func zoomState(at compositionTime: CMTime) -> (focus: SIMD2<Float>, scale: Float) {
        let defaultFocus = SIMD2<Float>(0.5, 0.5)
        var focus = defaultFocus
        var scale: Float = 1.0

        for region in zoomRegions {
            let t = compositionTime.seconds
            let s = region.start.seconds
            let e = region.end.seconds
            let r = region.rampDuration.seconds
            // Outside region (with ramp window).
            if t < s - r || t > e + r { continue }

            // Weight ramps in over [s-r, s], holds [s, e], ramps out over [e, e+r].
            let weight: Float
            if t < s {
                weight = smoothstep(Float((t - (s - r)) / r))
            } else if t > e {
                weight = smoothstep(Float(((e + r) - t) / r))
            } else {
                weight = 1.0
            }

            let interpScale = 1.0 + (region.scale - 1.0) * weight
            // Take the strongest active region; for the spike there's only one anyway.
            if interpScale > scale {
                scale = interpScale
                focus = mix(defaultFocus, region.focus, t: weight)
            }
        }
        return (focus, scale)
    }

    private func smoothstep(_ x: Float) -> Float {
        let c = max(0.0, min(1.0, x))
        return c * c * (3.0 - 2.0 * c)
    }

    private func mix(_ a: SIMD2<Float>, _ b: SIMD2<Float>, t: Float) -> SIMD2<Float> {
        return a + (b - a) * t
    }
}
