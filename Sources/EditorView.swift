import SwiftUI
import AVFoundation
import CoreMedia
import Photos
import simd

struct EditorView: View {
    let sourceURL: URL
    let onDismiss: () -> Void

    @State private var state: EditorState?
    @State private var loadError: String?
    @State private var isExporting = false
    @State private var exportStatus: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let state {
                LoadedEditor(state: state,
                             isExporting: $isExporting,
                             exportStatus: $exportStatus,
                             onDismiss: onDismiss)
            } else if let loadError {
                VStack(spacing: 16) {
                    Text("Couldn't load video").font(.headline)
                    Text(loadError).font(.footnote).foregroundStyle(.secondary)
                    Button("Back", action: onDismiss).buttonStyle(.bordered)
                }
                .foregroundStyle(.white)
            } else {
                ProgressView("Loading…").tint(.white).foregroundStyle(.white)
            }
        }
        .task {
            do {
                let metadata = try await AssetMetadata.load(from: sourceURL)
                let s = EditorState(metadata: metadata)
                self.state = s
                Task { await s.loadThumbnails(count: 30) }
            } catch {
                loadError = error.localizedDescription
            }
        }
    }
}

private struct LoadedEditor: View {
    @Bindable var state: EditorState
    @Binding var isExporting: Bool
    @Binding var exportStatus: String?
    let onDismiss: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            topBar
            previewSection.padding(.horizontal, 8)
            transportRow
            Timeline(state: state).padding(.horizontal)
            detailPanel
            if let exportStatus {
                Text(exportStatus)
                    .font(.footnote)
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal)
                    .multilineTextAlignment(.center)
            }
            Spacer(minLength: 8)
        }
        .animation(.easeInOut(duration: 0.18), value: state.selectedZoomIndex)
        .animation(.easeInOut(duration: 0.18), value: state.selectedSpeedIndex)
    }

    private var topBar: some View {
        HStack {
            Button(action: onDismiss) {
                Image(systemName: "chevron.left")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
            }
            Spacer()
            Text("Editor").font(.headline).foregroundStyle(.white)
            Spacer()
            Button {
                Task { await runExport() }
            } label: {
                if isExporting {
                    ProgressView().tint(.white)
                } else {
                    Text("Export").bold().foregroundStyle(.black)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Capsule().fill(.white))
                }
            }
            .disabled(isExporting)
        }
        .padding(.horizontal)
        .padding(.top, 8)
    }

    @ViewBuilder
    private var previewSection: some View {
        let aspect = state.metadata.displaySize
        ZStack(alignment: .topLeading) {
            PreviewView(player: state.player, onTap: handlePreviewTap)
                .aspectRatio(aspect, contentMode: .fit)

            if let idx = state.selectedZoomIndex,
               idx < state.config.zoomRegions.count {
                GeometryReader { geo in
                    let region = state.config.zoomRegions[idx]
                    let cfg = state.config
                    let canvasX = CGFloat(cfg.videoOrigin.x) + CGFloat(region.focus.x) * CGFloat(cfg.videoSize.x)
                    let canvasY = CGFloat(cfg.videoOrigin.y) + CGFloat(region.focus.y) * CGFloat(cfg.videoSize.y)
                    FocusCrosshair()
                        .position(x: canvasX * geo.size.width,
                                  y: canvasY * geo.size.height)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var transportRow: some View {
        HStack(spacing: 10) {
            Button { state.togglePlay() } label: {
                Image(systemName: state.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 38))
                    .foregroundStyle(.white)
            }
            Text(formatTime(state.currentTime))
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(.white.opacity(0.85))
            Text("/").foregroundStyle(.white.opacity(0.5))
            Text(formatTime(state.metadata.duration))
                .font(.system(.footnote, design: .monospaced))
                .foregroundStyle(.white.opacity(0.85))
            Spacer()
            Button { state.addZoomAtPlayhead() } label: {
                Label("Zoom", systemImage: "plus.magnifyingglass")
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Capsule().fill(Color.cyan.opacity(0.55)))
                    .foregroundStyle(.white)
            }
            Button { state.addSpeedAtPlayhead() } label: {
                Label("Speed", systemImage: "gauge.with.dots.needle.67percent")
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(Capsule().fill(Color.orange.opacity(0.55)))
                    .foregroundStyle(.white)
            }
        }
        .padding(.horizontal)
    }

    @ViewBuilder
    private var detailPanel: some View {
        if let idx = state.selectedZoomIndex,
           idx < state.config.zoomRegions.count {
            ZoomRegionDetail(
                region: state.config.zoomRegions[idx],
                index: idx,
                onScaleChange: { state.setZoomScale(at: idx, to: $0) },
                onDelete: { state.removeZoom(at: idx) },
                onClose: { state.selectZoomRegion(nil) }
            )
            .padding(.horizontal)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if let idx = state.selectedSpeedIndex,
                  idx < state.config.speedRegions.count {
            SpeedRegionDetail(
                region: state.config.speedRegions[idx],
                index: idx,
                onCommit: { state.setSpeedValue(at: idx, to: $0) },
                onDelete: { state.removeSpeed(at: idx) },
                onClose: { state.selectSpeedRegion(nil) }
            )
            .padding(.horizontal)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    // MARK: - Actions

    private func handlePreviewTap(_ canvasUV: CGPoint) {
        guard let idx = state.selectedZoomIndex,
              idx < state.config.zoomRegions.count else { return }
        let cfg = state.config
        let sx = (canvasUV.x - CGFloat(cfg.videoOrigin.x)) / CGFloat(cfg.videoSize.x)
        let sy = (canvasUV.y - CGFloat(cfg.videoOrigin.y)) / CGFloat(cfg.videoSize.y)
        state.setZoomFocus(at: idx, to: SIMD2<Float>(Float(sx), Float(sy)))
    }

    private func runExport() async {
        isExporting = true
        exportStatus = "Exporting…"
        do {
            let outURL = try await VideoExporter.export(
                metadata: state.metadata,
                config: state.config
            )
            await saveToPhotos(outURL)
            exportStatus = "Saved to Photos: \(outURL.lastPathComponent)"
        } catch {
            exportStatus = "Export failed: \(error.localizedDescription)"
        }
        isExporting = false
    }

    private func saveToPhotos(_ url: URL) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { _ in
                PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                } completionHandler: { _, _ in cont.resume() }
            }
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

// MARK: - Region detail panels

private struct ZoomRegionDetail: View {
    let region: ZoomRegion
    let index: Int
    let onScaleChange: (Float) -> Void
    let onDelete: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "plus.magnifyingglass")
                Text("Zoom region \(index + 1)")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("Tap preview to set focus")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.6))
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
            .foregroundStyle(.white)

            HStack(spacing: 10) {
                Text("Scale")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 44, alignment: .leading)
                Slider(
                    value: Binding(
                        get: { Double(region.scale) },
                        set: { onScaleChange(Float($0)) }
                    ),
                    in: 1.0...4.0, step: 0.05
                )
                .tint(.cyan)
                Text(String(format: "%.2f×", region.scale))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.white)
                    .frame(width: 50, alignment: .trailing)
            }

            HStack {
                Text(String(format: "Focus: (%.2f, %.2f)", region.focus.x, region.focus.y))
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.6))
                Spacer()
                Button(role: .destructive, action: onDelete) {
                    Label("Delete", systemImage: "trash")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Capsule().fill(Color.red.opacity(0.85)))
                        .foregroundStyle(.white)
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.08)))
    }
}

private struct SpeedRegionDetail: View {
    let region: SpeedRegion
    let index: Int
    let onCommit: (Float) -> Void
    let onDelete: () -> Void
    let onClose: () -> Void

    /// Local draft so we don't trigger composition rebuilds during slider drag.
    @State private var draft: Double = 1.0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "gauge.with.dots.needle.67percent")
                Text("Speed region \(index + 1)")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("Commits on release")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.6))
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
            .foregroundStyle(.white)

            HStack(spacing: 10) {
                Text("Speed")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 44, alignment: .leading)
                Slider(
                    value: $draft,
                    in: 0.25...3.0,
                    step: 0.05,
                    onEditingChanged: { editing in
                        if !editing { onCommit(Float(draft)) }
                    }
                )
                .tint(.orange)
                Text(String(format: "%.2f×", draft))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.white)
                    .frame(width: 50, alignment: .trailing)
            }

            HStack(spacing: 8) {
                ForEach([0.5, 1.0, 1.5, 2.0], id: \.self) { preset in
                    Button {
                        draft = preset
                        onCommit(Float(preset))
                    } label: {
                        Text(String(format: "%.2g×", preset))
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Capsule().fill(Color.white.opacity(0.18)))
                            .foregroundStyle(.white)
                    }
                }
                Spacer()
                Button(role: .destructive, action: onDelete) {
                    Label("Delete", systemImage: "trash")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Capsule().fill(Color.red.opacity(0.85)))
                        .foregroundStyle(.white)
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.08)))
        .onAppear { draft = Double(region.speed) }
        .onChange(of: region.speed) { _, new in draft = Double(new) }
    }
}

// MARK: - Focus crosshair

private struct FocusCrosshair: View {
    var body: some View {
        ZStack {
            Circle().stroke(Color.cyan, lineWidth: 2).frame(width: 36, height: 36)
                .shadow(color: .black.opacity(0.6), radius: 2)
            Circle().fill(Color.cyan).frame(width: 5, height: 5)
            Rectangle().fill(Color.cyan).frame(width: 1, height: 14).offset(y: -22)
            Rectangle().fill(Color.cyan).frame(width: 1, height: 14).offset(y: 22)
            Rectangle().fill(Color.cyan).frame(width: 14, height: 1).offset(x: -22)
            Rectangle().fill(Color.cyan).frame(width: 14, height: 1).offset(x: 22)
        }
    }
}
