import SwiftUI
import AVFoundation
import CoreMedia
import UIKit

private let timelineSpace = "OpenScreenTimeline"

struct Timeline: View {
    @Bindable var state: EditorState
    private let stripHeight: CGFloat = 64
    private let speedRowHeight: CGFloat = 14
    private let trimHandleWidth: CGFloat = 14
    private let regionHandleWidth: CGFloat = 10

    @State private var scrubX: CGFloat?

    private var totalHeight: CGFloat { stripHeight + speedRowHeight + 6 }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width

            ZStack(alignment: .topLeading) {
                // 1. Thumbnail strip + scrub
                ThumbnailStrip(images: state.thumbnails, loading: state.thumbnailsLoading)
                    .frame(width: width, height: stripHeight)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(timelineSpace))
                        .onChanged { v in
                            if state.isPlaying { state.pause() }
                            let x = clamp(v.location.x, 0, width)
                            scrubX = x
                            state.seek(to: xToTime(x, totalWidth: width))
                        }
                        .onEnded { _ in scrubX = nil })

                // 2. Trim dimming
                let trimStartX = timeToX(state.config.trimStart, totalWidth: width)
                let trimEndX = timeToX(state.config.trimEnd, totalWidth: width)
                if trimStartX > 0 {
                    Color.black.opacity(0.55)
                        .frame(width: trimStartX, height: stripHeight)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .allowsHitTesting(false)
                }
                if trimEndX < width {
                    Color.black.opacity(0.55)
                        .frame(width: max(0, width - trimEndX), height: stripHeight)
                        .offset(x: trimEndX)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .allowsHitTesting(false)
                }

                // 3. Zoom region bars (sit on the lower edge of the thumbnail strip)
                ForEach(state.config.zoomRegions.indices, id: \.self) { i in
                    zoomRegionView(index: i, totalWidth: width)
                }

                // 4. Trim handles
                TrimHandle(side: .leading, height: stripHeight)
                    .frame(width: trimHandleWidth, height: stripHeight + 12)
                    .offset(x: trimStartX - trimHandleWidth / 2, y: -6)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(timelineSpace))
                        .onChanged { v in
                            if state.isPlaying { state.pause() }
                            state.setTrimStart(xToTime(v.location.x, totalWidth: width))
                        })
                TrimHandle(side: .trailing, height: stripHeight)
                    .frame(width: trimHandleWidth, height: stripHeight + 12)
                    .offset(x: trimEndX - trimHandleWidth / 2, y: -6)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(timelineSpace))
                        .onChanged { v in
                            if state.isPlaying { state.pause() }
                            state.setTrimEnd(xToTime(v.location.x, totalWidth: width))
                        })

                // 5. Speed region row (below the strip)
                ZStack(alignment: .topLeading) {
                    Color.black.opacity(0.0001) // hit-testable but invisible spacer
                        .frame(width: width, height: speedRowHeight)
                    ForEach(state.config.speedRegions.indices, id: \.self) { i in
                        speedRegionView(index: i, totalWidth: width)
                    }
                }
                .frame(width: width, height: speedRowHeight)
                .offset(y: stripHeight + 4)

                // 6. Playhead — runs through both rows
                let playheadX = timeToX(state.currentTime, totalWidth: width)
                Playhead(height: stripHeight + speedRowHeight + 8)
                    .offset(x: playheadX - 1, y: -4)
                    .allowsHitTesting(false)

                // 7. Scrub thumbnail popup
                if let sx = scrubX {
                    ScrubFrame(
                        image: nearestThumbnail(for: xToTime(sx, totalWidth: width)),
                        time: xToTime(sx, totalWidth: width)
                    )
                    .offset(x: clamp(sx - 45, 4, width - 94), y: -110)
                    .allowsHitTesting(false)
                }
            }
            .frame(width: width, height: totalHeight)
            .coordinateSpace(name: timelineSpace)
        }
        .frame(height: totalHeight + 8)
    }

    // MARK: - Region rendering

    @ViewBuilder
    private func zoomRegionView(index: Int, totalWidth width: CGFloat) -> some View {
        let region = state.config.zoomRegions[index]
        let x = timeToX(region.start, totalWidth: width)
        let w = max(regionHandleWidth * 2 + 4, timeToX(region.end, totalWidth: width) - x)
        let selected = state.selectedZoomIndex == index

        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 4)
                .fill(LinearGradient(
                    colors: [Color.cyan.opacity(0.85), Color.blue.opacity(0.85)],
                    startPoint: .leading, endPoint: .trailing
                ))
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(selected ? Color.white : Color.white.opacity(0.4),
                                lineWidth: selected ? 2 : 0.5)
                )
                .overlay(alignment: .center) {
                    if w > 38 {
                        Text(String(format: "%.1f×", region.scale))
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: w, height: 14)
                .contentShape(Rectangle())
                .onTapGesture {
                    state.selectZoomRegion(selected ? nil : index)
                }
            RegionHandle(color: .white)
                .frame(width: regionHandleWidth, height: 22)
                .offset(x: -regionHandleWidth / 2, y: -4)
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(timelineSpace))
                    .onChanged { v in
                        if state.isPlaying { state.pause() }
                        state.moveZoomStart(at: index, to: xToTime(v.location.x, totalWidth: width))
                    })
            RegionHandle(color: .white)
                .frame(width: regionHandleWidth, height: 22)
                .offset(x: w - regionHandleWidth / 2, y: -4)
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(timelineSpace))
                    .onChanged { v in
                        if state.isPlaying { state.pause() }
                        state.resizeZoomEnd(at: index, to: xToTime(v.location.x, totalWidth: width))
                    })
        }
        .offset(x: x, y: stripHeight - 18)
    }

    @ViewBuilder
    private func speedRegionView(index: Int, totalWidth width: CGFloat) -> some View {
        let region = state.config.speedRegions[index]
        let x = timeToX(region.start, totalWidth: width)
        let w = max(regionHandleWidth * 2 + 4, timeToX(region.end, totalWidth: width) - x)
        let selected = state.selectedSpeedIndex == index

        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 4)
                .fill(LinearGradient(
                    colors: [Color.orange.opacity(0.95), Color.red.opacity(0.85)],
                    startPoint: .leading, endPoint: .trailing
                ))
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(selected ? Color.white : Color.white.opacity(0.4),
                                lineWidth: selected ? 2 : 0.5)
                )
                .overlay(alignment: .center) {
                    if w > 38 {
                        Text(String(format: "%.2f×", region.speed))
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: w, height: speedRowHeight)
                .contentShape(Rectangle())
                .onTapGesture {
                    state.selectSpeedRegion(selected ? nil : index)
                }
            RegionHandle(color: .white)
                .frame(width: regionHandleWidth, height: speedRowHeight + 8)
                .offset(x: -regionHandleWidth / 2, y: -4)
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(timelineSpace))
                    .onChanged { v in
                        if state.isPlaying { state.pause() }
                        state.moveSpeedStart(at: index, to: xToTime(v.location.x, totalWidth: width))
                    })
            RegionHandle(color: .white)
                .frame(width: regionHandleWidth, height: speedRowHeight + 8)
                .offset(x: w - regionHandleWidth / 2, y: -4)
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(timelineSpace))
                    .onChanged { v in
                        if state.isPlaying { state.pause() }
                        state.resizeSpeedEnd(at: index, to: xToTime(v.location.x, totalWidth: width))
                    })
        }
        .offset(x: x, y: 0)
    }

    // MARK: - Math + helpers

    private func timeToX(_ t: CMTime, totalWidth: CGFloat) -> CGFloat {
        let dur = state.metadata.duration.seconds
        guard dur > 0 else { return 0 }
        return CGFloat(max(0, min(1, t.seconds / dur))) * totalWidth
    }

    private func xToTime(_ x: CGFloat, totalWidth: CGFloat) -> CMTime {
        guard totalWidth > 0 else { return .zero }
        let dur = state.metadata.duration.seconds
        let frac = Double(clamp(x, 0, totalWidth)) / Double(totalWidth)
        return CMTime(seconds: dur * frac, preferredTimescale: 600)
    }

    private func clamp(_ v: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat {
        max(lo, min(hi, v))
    }

    private func nearestThumbnail(for time: CMTime) -> UIImage? {
        let count = state.thumbnails.count
        guard count > 0 else { return nil }
        let dur = state.metadata.duration.seconds
        guard dur > 0 else { return state.thumbnails.first }
        let frac = max(0, min(1, time.seconds / dur))
        let idx = min(count - 1, Int(round(frac * Double(count - 1))))
        return state.thumbnails[idx]
    }
}

// MARK: - Subviews

private struct ThumbnailStrip: View {
    let images: [UIImage]
    let loading: Bool
    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            let w = geo.size.width
            ZStack {
                Color(white: 0.12)
                if images.isEmpty {
                    if loading { ProgressView().tint(.white.opacity(0.7)) }
                } else {
                    let perThumbWidth = max(1, w / CGFloat(images.count))
                    HStack(spacing: 0) {
                        ForEach(images.indices, id: \.self) { i in
                            Image(uiImage: images[i])
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: perThumbWidth, height: h)
                                .clipped()
                        }
                    }
                }
            }
        }
    }
}

private struct RegionHandle: View {
    let color: Color
    var body: some View {
        ZStack {
            Color.clear
            Capsule()
                .fill(color)
                .frame(width: 6, height: 18)
                .shadow(color: .black.opacity(0.5), radius: 1)
        }
        .contentShape(Rectangle())
    }
}

private struct TrimHandle: View {
    enum Side { case leading, trailing }
    let side: Side
    let height: CGFloat
    var body: some View {
        ZStack {
            Color.clear
            RoundedRectangle(cornerRadius: 2)
                .fill(Color.yellow.opacity(0.95))
                .frame(width: 4, height: height + 6)
            Capsule()
                .fill(Color.yellow)
                .frame(width: 12, height: 24)
        }
        .contentShape(Rectangle())
    }
}

private struct Playhead: View {
    let height: CGFloat
    var body: some View {
        Rectangle()
            .fill(Color.white)
            .frame(width: 2, height: height)
            .shadow(color: .black.opacity(0.5), radius: 1)
    }
}

private struct ScrubFrame: View {
    let image: UIImage?
    let time: CMTime

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(Color.black)
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 88, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
            .frame(width: 88, height: 64)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.white.opacity(0.7), lineWidth: 1.5)
            )
            Text(formatTime(time))
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.white)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Capsule().fill(Color.black.opacity(0.6)))
        }
    }

    private func formatTime(_ t: CMTime) -> String {
        let s = max(0, t.seconds)
        let total = Int(s * 10)
        let mins = total / 600
        let secs = (total / 10) % 60
        let tenths = total % 10
        return String(format: "%d:%02d.%d", mins, secs, tenths)
    }
}
