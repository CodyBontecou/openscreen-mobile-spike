import AVFoundation
import CoreMedia
import simd

/// Time-stretch region. Does NOT live on the GPU compositor — it's applied at the
/// AVMutableComposition level via scaleTimeRange.
struct SpeedRegion: Equatable {
    var start: CMTime          // in original asset time
    var end: CMTime            // in original asset time
    var speed: Float           // 0.25 = quarter-speed, 2.0 = double-speed
}

/// Canonical description of a single-clip edit. All times are stored in **original asset time**.
/// At playback/export time, we build an AVComposition that bakes speed regions in, and remap
/// zoom region times to composition time when constructing instructions for our compositor.
struct EditConfig {
    var trimStart: CMTime
    var trimEnd: CMTime
    var zoomRegions: [ZoomRegion]
    var speedRegions: [SpeedRegion]
    var gradient: GradientBackground
    var videoOrigin: SIMD2<Float>
    var videoSize: SIMD2<Float>
    var sourceRotation: Int32
    var sourceTrackID: CMPersistentTrackID

    static func defaults(asset: AssetMetadata) -> EditConfig {
        EditConfig(
            trimStart: .zero,
            trimEnd: asset.duration,
            zoomRegions: [],
            speedRegions: [],
            gradient: GradientBackground(
                top: SIMD4<Float>(0.05, 0.10, 0.20, 1.0),
                bottom: SIMD4<Float>(0.0, 0.0, 0.0, 1.0)
            ),
            videoOrigin: SIMD2<Float>(0.10, 0.10),
            videoSize: SIMD2<Float>(0.80, 0.80),
            sourceRotation: asset.rotation,
            sourceTrackID: asset.trackID
        )
    }
}

/// Pre-loaded asset facts the editor needs.
struct AssetMetadata {
    let asset: AVURLAsset
    let duration: CMTime
    let displaySize: CGSize
    let frameDuration: CMTime
    let rotation: Int32
    let trackID: CMPersistentTrackID

    static func load(from url: URL) async throws -> AssetMetadata {
        let asset = AVURLAsset(url: url)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw VideoExportError.noVideoTrack
        }
        let naturalSize = try await videoTrack.load(.naturalSize)
        let preferredTransform = try await videoTrack.load(.preferredTransform)
        let nominalFrameRate = try await videoTrack.load(.nominalFrameRate)
        let duration = try await asset.load(.duration)

        let rotation = detectRotation(preferredTransform)
        let displaySize: CGSize = (rotation == 1 || rotation == 3)
            ? CGSize(width: naturalSize.height, height: naturalSize.width)
            : naturalSize
        let fps = nominalFrameRate > 0 ? nominalFrameRate : 30
        let frameDuration = CMTime(value: 1, timescale: CMTimeScale(round(fps)))

        return AssetMetadata(
            asset: asset,
            duration: duration,
            displaySize: displaySize,
            frameDuration: frameDuration,
            rotation: rotation,
            trackID: videoTrack.trackID
        )
    }

    private static func detectRotation(_ t: CGAffineTransform) -> Int32 {
        let eps: CGFloat = 0.01
        func eq(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < eps }
        if eq(t.a, 0) && eq(t.b, 1) && eq(t.c, -1) && eq(t.d, 0) { return 1 }
        if eq(t.a, -1) && eq(t.b, 0) && eq(t.c, 0) && eq(t.d, -1) { return 2 }
        if eq(t.a, 0) && eq(t.b, -1) && eq(t.c, 1) && eq(t.d, 0) { return 3 }
        return 0
    }
}

// MARK: - Time remapping

/// Bidirectional mapping between original asset time and composition time, given a set of
/// non-overlapping speed regions. Linear within regions, identity outside them.
struct SpeedMap {
    let regions: [SpeedRegion]

    init(regions: [SpeedRegion]) {
        self.regions = regions.sorted { $0.start.seconds < $1.start.seconds }
    }

    func compositionTime(forOriginal originalTime: CMTime) -> CMTime {
        var compSec = 0.0
        var prevEnd = 0.0
        let target = max(0, originalTime.seconds)
        for r in regions {
            let s = r.start.seconds
            let e = r.end.seconds
            if target <= s {
                compSec += target - prevEnd
                return CMTime(seconds: compSec, preferredTimescale: 600)
            }
            compSec += s - prevEnd
            if target <= e {
                let dur = max(0.001, e - s)
                let frac = (target - s) / dur
                compSec += dur / Double(r.speed) * frac
                return CMTime(seconds: compSec, preferredTimescale: 600)
            }
            compSec += (e - s) / Double(r.speed)
            prevEnd = e
        }
        compSec += target - prevEnd
        return CMTime(seconds: compSec, preferredTimescale: 600)
    }

    func originalTime(forComposition compTime: CMTime) -> CMTime {
        var origSec = 0.0
        var compRunning = 0.0
        let target = max(0, compTime.seconds)
        for r in regions {
            let s = r.start.seconds
            let e = r.end.seconds
            let unscaled = s - origSec
            if compRunning + unscaled >= target {
                origSec += target - compRunning
                return CMTime(seconds: origSec, preferredTimescale: 600)
            }
            compRunning += unscaled
            origSec = s
            let scaledDur = (e - s) / Double(r.speed)
            if compRunning + scaledDur >= target {
                let frac = scaledDur > 0 ? (target - compRunning) / scaledDur : 0
                origSec += (e - s) * frac
                return CMTime(seconds: origSec, preferredTimescale: 600)
            }
            compRunning += scaledDur
            origSec = e
        }
        origSec += target - compRunning
        return CMTime(seconds: origSec, preferredTimescale: 600)
    }
}

// MARK: - Composition assembly

/// Result of resolving an edit config to a playable AVComposition.
struct ResolvedComposition {
    let asset: AVAsset
    let trackID: CMPersistentTrackID
    let duration: CMTime
}

extension EditConfig {
    /// Builds an AVMutableComposition with speed regions baked in via scaleTimeRange.
    /// Always produces a composition (even when speedRegions is empty) so trackID handling stays uniform.
    func resolveComposition(metadata: AssetMetadata) async throws -> ResolvedComposition {
        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw VideoExportError.noVideoTrack
        }

        let videoTracks = try await metadata.asset.loadTracks(withMediaType: .video)
        guard let sourceVideo = videoTracks.first else {
            throw VideoExportError.noVideoTrack
        }
        videoTrack.preferredTransform = try await sourceVideo.load(.preferredTransform)
        try videoTrack.insertTimeRange(
            CMTimeRange(start: .zero, duration: metadata.duration),
            of: sourceVideo,
            at: .zero
        )

        var audioTrack: AVMutableCompositionTrack?
        if let sourceAudio = (try await metadata.asset.loadTracks(withMediaType: .audio)).first {
            audioTrack = composition.addMutableTrack(
                withMediaType: .audio,
                preferredTrackID: kCMPersistentTrackID_Invalid
            )
            try audioTrack?.insertTimeRange(
                CMTimeRange(start: .zero, duration: metadata.duration),
                of: sourceAudio,
                at: .zero
            )
        }

        // Apply speed regions in start-order, tracking cumulative time delta.
        let sorted = speedRegions.sorted { $0.start.seconds < $1.start.seconds }
        var cumDeltaSec = 0.0
        for r in sorted {
            let originalDurSec = max(0.0, r.end.seconds - r.start.seconds)
            guard originalDurSec > 0 else { continue }
            let speed = max(0.1, Float(r.speed))
            let newDurSec = originalDurSec / Double(speed)
            let compStart = CMTime(seconds: r.start.seconds + cumDeltaSec, preferredTimescale: 600)
            let originalDur = CMTime(seconds: originalDurSec, preferredTimescale: 600)
            let newDur = CMTime(seconds: newDurSec, preferredTimescale: 600)
            let range = CMTimeRange(start: compStart, duration: originalDur)
            videoTrack.scaleTimeRange(range, toDuration: newDur)
            audioTrack?.scaleTimeRange(range, toDuration: newDur)
            cumDeltaSec += newDurSec - originalDurSec
        }

        return ResolvedComposition(
            asset: composition,
            trackID: videoTrack.trackID,
            duration: composition.duration
        )
    }

    /// Builds the AVVideoComposition that drives our custom Metal compositor, with zoom-region
    /// times remapped to composition time so they line up with what the player/exporter sees.
    func makeVideoComposition(
        metadata: AssetMetadata,
        resolved: ResolvedComposition
    ) -> AVMutableVideoComposition {
        let speedMap = SpeedMap(regions: speedRegions)
        let remappedZooms = zoomRegions.map { r in
            ZoomRegion(
                start: speedMap.compositionTime(forOriginal: r.start),
                end: speedMap.compositionTime(forOriginal: r.end),
                rampDuration: r.rampDuration,
                focus: r.focus,
                scale: r.scale
            )
        }

        let instruction = ZoomCompositionInstruction(
            timeRange: CMTimeRange(start: .zero, duration: resolved.duration),
            sourceTrackID: resolved.trackID,
            videoOrigin: videoOrigin,
            videoSize: videoSize,
            sourceRotation: sourceRotation,
            gradient: gradient,
            zoomRegions: remappedZooms
        )
        let comp = AVMutableVideoComposition()
        comp.customVideoCompositorClass = VideoCompositor.self
        comp.renderSize = metadata.displaySize
        comp.frameDuration = metadata.frameDuration
        comp.instructions = [instruction]
        return comp
    }
}
