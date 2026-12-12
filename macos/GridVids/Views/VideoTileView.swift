import AppKit
import CoreGraphics
import QuartzCore
import SwiftUI

/// Lightweight CoreAnimation `NSView` that displays `CGImage` video frames delivered by `MPVPlayerInstance`.
final class PlayerContainerView: NSView {
    private let handlerID = UUID()
    private weak var boundPlayer: MPVPlayerInstance?

    var hideUntilReady: Bool = false {
        didSet {
            updateVisibility()
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.contentsGravity = .resizeAspectFill
        layer?.masksToBounds = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        boundPlayer?.setFrameHandler(id: handlerID, nil)
    }

    override func layout() {
        super.layout()
        if bounds.width > 10 && bounds.height > 10 {
            boundPlayer?.updateRenderSize(pointsSize: bounds.size)
        }
    }

    func setPlayer(_ player: MPVPlayerInstance?) {
        if boundPlayer === player { return }
        boundPlayer?.setFrameHandler(id: handlerID, nil)
        boundPlayer = player

        if player == nil {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.contents = nil
            CATransaction.commit()
        }

        if let player {
            if bounds.width > 10 && bounds.height > 10 {
                player.updateRenderSize(pointsSize: bounds.size)
            }
            player.setFrameHandler(id: handlerID) { [weak self, weak player] image in
                guard let self, self.boundPlayer === player else { return }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.layer?.contents = image
                if self.hideUntilReady {
                    self.layer?.opacity = 1
                }
                CATransaction.commit()
            }
        }

        updateVisibility()
    }

    private func updateVisibility() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if hideUntilReady {
            layer?.backgroundColor = NSColor.clear.cgColor
            let ready = boundPlayer?.hasVideoFrame ?? false
            layer?.opacity = ready ? 1 : 0
        } else {
            layer?.backgroundColor = NSColor.black.cgColor
            layer?.opacity = 1
        }
        CATransaction.commit()
    }
}

struct VideoTileView: NSViewRepresentable {
    let player: MPVPlayerInstance?
    var hideUntilReady: Bool = false

    func makeNSView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        view.hideUntilReady = hideUntilReady
        view.setPlayer(player)
        return view
    }

    func updateNSView(_ nsView: PlayerContainerView, context: Context) {
        if nsView.hideUntilReady != hideUntilReady {
            nsView.hideUntilReady = hideUntilReady
        }
        nsView.setPlayer(player)
    }
}
