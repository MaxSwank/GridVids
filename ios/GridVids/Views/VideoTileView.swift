import AVFoundation
import SwiftUI
import UIKit

final class PlayerContainerView: UIView {
    override class var layerClass: AnyClass {
        AVPlayerLayer.self
    }

    var playerLayer: AVPlayerLayer {
        // Guaranteed by layerClass override
        layer as! AVPlayerLayer
    }

    private var readyObservation: NSKeyValueObservation?

    var hideUntilReady: Bool = false {
        didSet {
            if hideUntilReady {
                backgroundColor = .clear
                playerLayer.backgroundColor = UIColor.clear.cgColor
                updateReadyVisibility()
            } else {
                backgroundColor = .black
                playerLayer.backgroundColor = UIColor.black.cgColor
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                playerLayer.opacity = 1
                CATransaction.commit()
            }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        playerLayer.videoGravity = .resizeAspectFill
        playerLayer.backgroundColor = UIColor.black.cgColor

        readyObservation = playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] _, _ in
            DispatchQueue.main.async {
                self?.updateReadyVisibility()
            }
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        readyObservation?.invalidate()
    }

    func updateReadyVisibility() {
        guard hideUntilReady else { return }
        let ready = (playerLayer.player != nil) && playerLayer.isReadyForDisplay
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.opacity = ready ? 1 : 0
        CATransaction.commit()
    }
}

struct VideoTileView: UIViewRepresentable {
    let player: AVPlayer?
    let videoGravity: AVLayerVideoGravity
    var hideUntilReady: Bool = false

    func makeUIView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        view.hideUntilReady = hideUntilReady
        view.playerLayer.videoGravity = videoGravity
        view.playerLayer.player = player
        view.updateReadyVisibility()
        return view
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        if uiView.hideUntilReady != hideUntilReady {
            uiView.hideUntilReady = hideUntilReady
        }
        if uiView.playerLayer.videoGravity != videoGravity {
            uiView.playerLayer.videoGravity = videoGravity
        }
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
            uiView.updateReadyVisibility()
        }
    }
}
