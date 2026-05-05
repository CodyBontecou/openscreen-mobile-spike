import AVFoundation
import CoreMedia
import Observation
import UIKit
import simd

@Observable
final class EditorState {
    let metadata: AssetMetadata
    let player: AVPlayer

    @ObservationIgnored
    private var playerItem: AVPlayerItem
    @ObservationIgnored
    private var resolved: ResolvedComposition
    @ObservationIgnored
    private var lastSpeedRegions: [SpeedRegion] = []
    @ObservationIgnored
    private var timeObserver: Any?
    @ObservationIgnored
    private var rebuildTask: Task<Void, Never>?

    var config: EditConfig {
        didSet { applyConfig() }
    }

    /// Always exposed in original-asset time, even when a speed-stretched composition is playing.
    var currentTime: CMTime = .zero
    var isPlaying: Bool = false

    var thumbnails: [UIImage] = []
    var thumbnailsLoading: Bool = false

    var selectedZoomIndex: Int?
    var selectedSpeedIndex: Int?

    init(metadata: AssetMetadata) {
        self.metadata = metadata
        let initialConfig = EditConfig.defaults(asset: metadata)
        self.config = initialConfig

        // Bootstrap with a no-speed composition so we have a stable trackID and asset to play.
        let bootstrap = AVMutableComposition()
        let bootstrapTrack = bootstrap.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        )
        let bootstrapResolved = ResolvedComposition(
            asset: bootstrap,
            trackID: bootstrapTrack?.trackID ?? metadata.trackID,
            duration: metadata.duration
        )
        self.resolved = bootstrapResolved
        self.playerItem = AVPlayerItem(asset: metadata.asset)
        self.player = AVPlayer(playerItem: playerItem)

        setupTimeObserver()

        // Real composition build (async, but we kick it off immediately).
        Task { @MainActor in
            await rebuildResolvedComposition(seekTo: .zero)
        }
    }

    deinit {
        if let t = timeObserver { player.removeTimeObserver(t) }
        rebuildTask?.cancel()
    }

    // MARK: - Playback (in original time)

    func togglePlay() { isPlaying ? pause() : play() }

    func play() {
        let outOfWindow = CMTimeCompare(currentTime, config.trimEnd) >= 0
                       || CMTimeCompare(currentTime, config.trimStart) < 0
        if outOfWindow {
            seek(to: config.trimStart)
        }
        player.play()
        isPlaying = true
    }

    func pause() {
        player.pause()
        isPlaying = false
    }

    func seek(to originalTime: CMTime) {
        let speedMap = SpeedMap(regions: config.speedRegions)
        let compTime = speedMap.compositionTime(forOriginal: originalTime)
        player.seek(to: compTime, toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = originalTime
    }

    // MARK: - Selection

    func selectZoomRegion(_ index: Int?) {
        selectedZoomIndex = index
        if index != nil { selectedSpeedIndex = nil }
    }

    func selectSpeedRegion(_ index: Int?) {
        selectedSpeedIndex = index
        if index != nil { selectedZoomIndex = nil }
    }

    // MARK: - Zoom region editing

    func addZoomAtPlayhead() {
        let regionDuration = CMTime(seconds: 2.0, preferredTimescale: 600)
        let ramp = CMTime(seconds: 0.4, preferredTimescale: 600)
        let end = CMTimeMinimum(CMTimeAdd(currentTime, regionDuration), metadata.duration)
        let region = ZoomRegion(
            start: currentTime,
            end: end,
            rampDuration: ramp,
            focus: SIMD2<Float>(0.5, 0.5),
            scale: 1.6
        )
        config.zoomRegions.append(region)
        selectZoomRegion(config.zoomRegions.count - 1)
    }

    func removeZoom(at index: Int) {
        guard index < config.zoomRegions.count else { return }
        config.zoomRegions.remove(at: index)
        if selectedZoomIndex == index { selectedZoomIndex = nil }
        else if let s = selectedZoomIndex, s > index { selectedZoomIndex = s - 1 }
    }

    func setZoomScale(at index: Int, to scale: Float) {
        guard index < config.zoomRegions.count else { return }
        config.zoomRegions[index].scale = max(1.0, min(4.0, scale))
    }

    func setZoomFocus(at index: Int, to focus: SIMD2<Float>) {
        guard index < config.zoomRegions.count else { return }
        config.zoomRegions[index].focus = SIMD2<Float>(
            max(0, min(1, focus.x)),
            max(0, min(1, focus.y))
        )
    }

    func resizeZoomEnd(at index: Int, to time: CMTime) {
        guard index < config.zoomRegions.count else { return }
        let r = config.zoomRegions[index]
        let minEnd = CMTimeAdd(r.start, CMTime(value: 1, timescale: 5))
        let clamped = CMTimeMinimum(metadata.duration, CMTimeMaximum(time, minEnd))
        config.zoomRegions[index].end = clamped
    }

    func moveZoomStart(at index: Int, to time: CMTime) {
        guard index < config.zoomRegions.count else { return }
        let r = config.zoomRegions[index]
        let maxStart = CMTimeSubtract(r.end, CMTime(value: 1, timescale: 5))
        let clamped = CMTimeMaximum(.zero, CMTimeMinimum(time, maxStart))
        config.zoomRegions[index].start = clamped
    }

    // MARK: - Speed region editing

    func addSpeedAtPlayhead() {
        let regionDuration = CMTime(seconds: 2.0, preferredTimescale: 600)
        let proposedStart = currentTime
        let proposedEnd = CMTimeMinimum(CMTimeAdd(proposedStart, regionDuration), metadata.duration)
        let region = SpeedRegion(start: proposedStart, end: proposedEnd, speed: 2.0)

        // Reject if it would overlap an existing speed region.
        guard !overlapsExistingSpeedRegion(start: proposedStart, end: proposedEnd) else { return }

        config.speedRegions.append(region)
        selectSpeedRegion(config.speedRegions.count - 1)
    }

    func removeSpeed(at index: Int) {
        guard index < config.speedRegions.count else { return }
        config.speedRegions.remove(at: index)
        if selectedSpeedIndex == index { selectedSpeedIndex = nil }
        else if let s = selectedSpeedIndex, s > index { selectedSpeedIndex = s - 1 }
    }

    func setSpeedValue(at index: Int, to speed: Float) {
        guard index < config.speedRegions.count else { return }
        config.speedRegions[index].speed = max(0.25, min(3.0, speed))
    }

    func moveSpeedStart(at index: Int, to time: CMTime) {
        guard index < config.speedRegions.count else { return }
        let r = config.speedRegions[index]
        let maxStart = CMTimeSubtract(r.end, CMTime(value: 1, timescale: 5))
        var clamped = CMTimeMaximum(.zero, CMTimeMinimum(time, maxStart))
        // Don't cross a neighbor.
        for (i, other) in config.speedRegions.enumerated() where i != index {
            if CMTimeCompare(other.end, r.start) <= 0,
               CMTimeCompare(clamped, other.end) < 0 {
                clamped = other.end
            }
        }
        config.speedRegions[index].start = clamped
    }

    func resizeSpeedEnd(at index: Int, to time: CMTime) {
        guard index < config.speedRegions.count else { return }
        let r = config.speedRegions[index]
        let minEnd = CMTimeAdd(r.start, CMTime(value: 1, timescale: 5))
        var clamped = CMTimeMinimum(metadata.duration, CMTimeMaximum(time, minEnd))
        for (i, other) in config.speedRegions.enumerated() where i != index {
            if CMTimeCompare(other.start, r.end) >= 0,
               CMTimeCompare(clamped, other.start) > 0 {
                clamped = other.start
            }
        }
        config.speedRegions[index].end = clamped
    }

    private func overlapsExistingSpeedRegion(start: CMTime, end: CMTime) -> Bool {
        for r in config.speedRegions {
            let aStart = max(r.start.seconds, start.seconds)
            let aEnd = min(r.end.seconds, end.seconds)
            if aEnd - aStart > 0.05 { return true }
        }
        return false
    }

    // MARK: - Trim editing

    func setTrimStart(_ time: CMTime) {
        let clamped = CMTimeMaximum(.zero, CMTimeMinimum(time, CMTimeSubtract(config.trimEnd, CMTime(value: 1, timescale: 30))))
        config.trimStart = clamped
    }

    func setTrimEnd(_ time: CMTime) {
        let clamped = CMTimeMinimum(metadata.duration, CMTimeMaximum(time, CMTimeAdd(config.trimStart, CMTime(value: 1, timescale: 30))))
        config.trimEnd = clamped
    }

    // MARK: - Thumbnails

    func loadThumbnails(count: Int) async {
        await MainActor.run { thumbnailsLoading = true }
        let gen = AVAssetImageGenerator(asset: metadata.asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 200, height: 200)
        gen.requestedTimeToleranceBefore = CMTime(seconds: 0.2, preferredTimescale: 600)
        gen.requestedTimeToleranceAfter = CMTime(seconds: 0.2, preferredTimescale: 600)

        let totalSeconds = metadata.duration.seconds
        guard totalSeconds > 0 else {
            await MainActor.run { thumbnailsLoading = false }
            return
        }

        var collected: [UIImage] = []
        for i in 0..<count {
            let t = CMTime(seconds: totalSeconds * Double(i) / Double(count - 1), preferredTimescale: 600)
            do {
                let cg = try await gen.image(at: t).image
                collected.append(UIImage(cgImage: cg))
            } catch {
                continue
            }
        }
        let final = collected
        await MainActor.run {
            thumbnails = final
            thumbnailsLoading = false
        }
    }

    // MARK: - Internal: applying config + composition rebuild

    private func applyConfig() {
        if config.speedRegions != lastSpeedRegions {
            lastSpeedRegions = config.speedRegions
            // Cancel any in-flight rebuild and start a fresh one.
            rebuildTask?.cancel()
            rebuildTask = Task { @MainActor [weak self] in
                guard let self else { return }
                let t = self.currentTime
                let wasPlaying = self.isPlaying
                self.pause()
                await self.rebuildResolvedComposition(seekTo: t)
                if wasPlaying { self.play() }
            }
        } else {
            applyVideoCompositionToCurrentItem()
        }
    }

    @MainActor
    private func rebuildResolvedComposition(seekTo originalTime: CMTime) async {
        do {
            let result = try await config.resolveComposition(metadata: metadata)
            let item = AVPlayerItem(asset: result.asset)
            item.videoComposition = config.makeVideoComposition(metadata: metadata, resolved: result)
            self.resolved = result
            self.playerItem = item
            self.player.replaceCurrentItem(with: item)
            let speedMap = SpeedMap(regions: config.speedRegions)
            let compTime = speedMap.compositionTime(forOriginal: originalTime)
            await self.player.seek(to: compTime, toleranceBefore: .zero, toleranceAfter: .zero)
            self.currentTime = originalTime
        } catch {
            // Surface failures via state if needed; for the spike, swallow.
        }
    }

    private func applyVideoCompositionToCurrentItem() {
        playerItem.videoComposition = config.makeVideoComposition(metadata: metadata, resolved: resolved)
    }

    private func setupTimeObserver() {
        let interval = CMTime(value: 1, timescale: 30)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] compTime in
            guard let self else { return }
            let speedMap = SpeedMap(regions: self.config.speedRegions)
            let originalTime = speedMap.originalTime(forComposition: compTime)
            self.currentTime = originalTime

            if self.isPlaying && CMTimeCompare(originalTime, self.config.trimEnd) >= 0 {
                self.pause()
                let clampedComp = speedMap.compositionTime(forOriginal: self.config.trimEnd)
                self.player.seek(to: clampedComp, toleranceBefore: .zero, toleranceAfter: .zero)
            }
        }
    }
}
