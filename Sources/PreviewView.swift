import SwiftUI
import AVFoundation
import UIKit

struct PreviewView: UIViewRepresentable {
    let player: AVPlayer
    /// Tap callback. Point is in canvas-uv coordinates (0..1, top-left origin).
    var onTap: ((CGPoint) -> Void)? = nil

    func makeUIView(context: Context) -> PlayerLayerView {
        let v = PlayerLayerView()
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        v.backgroundColor = .black
        v.onTapInCanvasUV = onTap
        let tap = UITapGestureRecognizer(target: v, action: #selector(PlayerLayerView.handleTap(_:)))
        v.addGestureRecognizer(tap)
        return v
    }

    func updateUIView(_ uiView: PlayerLayerView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
        uiView.onTapInCanvasUV = onTap
    }

    final class PlayerLayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        var onTapInCanvasUV: ((CGPoint) -> Void)?

        @objc func handleTap(_ rec: UITapGestureRecognizer) {
            let p = rec.location(in: self)
            let videoRect = playerLayer.videoRect
            guard videoRect.width > 0, videoRect.height > 0,
                  videoRect.contains(p) else { return }
            let u = (p.x - videoRect.minX) / videoRect.width
            let v = (p.y - videoRect.minY) / videoRect.height
            onTapInCanvasUV?(CGPoint(x: u, y: v))
        }
    }
}
