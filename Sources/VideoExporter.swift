import AVFoundation
import CoreMedia

enum VideoExportError: LocalizedError {
    case noVideoTrack
    case sessionUnavailable
    case sessionFailed(String)

    var errorDescription: String? {
        switch self {
        case .noVideoTrack: return "Source has no video track."
        case .sessionUnavailable: return "Couldn't create AVAssetExportSession."
        case .sessionFailed(let msg): return msg
        }
    }
}

enum VideoExporter {
    /// Exports the asset under the given EditConfig. Speed regions are baked into the underlying
    /// AVComposition; zoom regions are baked into the AVVideoComposition driving the Metal compositor;
    /// trim is applied via AVAssetExportSession.timeRange (in composition time).
    static func export(metadata: AssetMetadata, config: EditConfig) async throws -> URL {
        let resolved = try await config.resolveComposition(metadata: metadata)
        let videoComposition = config.makeVideoComposition(metadata: metadata, resolved: resolved)

        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("openscreen-edit-\(Int(Date().timeIntervalSince1970)).mp4")
        try? FileManager.default.removeItem(at: outputURL)

        guard let session = AVAssetExportSession(
            asset: resolved.asset,
            presetName: AVAssetExportPresetHighestQuality
        ) else {
            throw VideoExportError.sessionUnavailable
        }
        session.videoComposition = videoComposition
        session.outputURL = outputURL
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true

        // Trim → composition time.
        let speedMap = SpeedMap(regions: config.speedRegions)
        let compTrimStart = speedMap.compositionTime(forOriginal: config.trimStart)
        let compTrimEnd = speedMap.compositionTime(forOriginal: config.trimEnd)
        let trimDuration = CMTimeSubtract(compTrimEnd, compTrimStart)
        if CMTimeCompare(trimDuration, .zero) > 0 {
            session.timeRange = CMTimeRange(start: compTrimStart, duration: trimDuration)
        }

        try await session.export(to: outputURL, as: .mp4)
        return outputURL
    }
}
