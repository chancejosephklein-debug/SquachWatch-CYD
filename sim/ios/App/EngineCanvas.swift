import SwiftUI
import UIKit

// Draws firmware frames and turns touches into firmware touches. It listens to
// framePublisher itself, so the parent view and its 99-entry menu do not redraw
// 30 times per second. The canvas fits within maxWidth and maxHeight, so the
// portrait firmware rotation keeps the controls below on screen. A cancelled
// gesture or a move to the background releases the finger so the firmware
// never sees a stuck press.
struct EngineCanvas: View {
    let engine: EngineController
    let maxWidth: CGFloat
    let maxHeight: CGFloat
    var fullBleed: Bool = false
    // False for a preview that only watches: touches on it are ignored, so a
    // stray finger on the Look tab cannot leave the watch on another screen.
    var interactive: Bool = true
    // False while this canvas sits on a tab that is not on screen. An idle
    // canvas ignores the 30 Hz frame stream, so only the visible display
    // decodes frames and redraws.
    var active: Bool = true

    @Environment(\.scenePhase) private var scenePhase
    @State private var frame: EngineFrame?
    @State private var visible = false
    @State private var touchActive = false
    @State private var lastX = -1
    @State private var lastY = -1

    private var nativeSize: (w: Int, h: Int) {
        (max(1, frame?.width ?? 320), max(1, frame?.height ?? 240))
    }

    private var canvasSize: CGSize {
        let n = nativeSize
        let aspect = CGFloat(n.w) / CGFloat(n.h)
        let width = min(maxWidth, maxHeight * aspect)
        return CGSize(width: max(1, width), height: max(1, width / aspect))
    }

    var body: some View {
        let size = canvasSize
        let native = nativeSize
        ZStack {
            Color.black
            if let current = frame {
                Image(uiImage: UIImage(cgImage: current.image))
                    .interpolation(.none)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                ProgressView().tint(Theme.mint)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: fullBleed ? 0 : 10, style: .continuous))
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let px = max(0, min(1, value.location.x / max(1, size.width)))
                    let py = max(0, min(1, value.location.y / max(1, size.height)))
                    let sx = min(native.w - 1, Int(px * CGFloat(native.w)))
                    let sy = min(native.h - 1, Int(py * CGFloat(native.h)))
                    if !touchActive {
                        touchActive = true
                        lastX = sx
                        lastY = sy
                        engine.touch(phase: 0, x: sx, y: sy)
                    } else if sx != lastX || sy != lastY {
                        lastX = sx
                        lastY = sy
                        engine.touch(phase: 1, x: sx, y: sy)
                    }
                }
                .onEnded { _ in
                    releaseTouch()
                },
            including: interactive ? .all : .none
        )
        .frame(maxWidth: .infinity)
        .accessibilityElement()
        .accessibilityLabel("SquatchWatch display")
        .accessibilityHint("Touch and drag to use the firmware screens")
        .onAppear {
            visible = active
            frame = engine.currentFrame
        }
        .onReceive(engine.framePublisher) { update in
            if visible { frame = update }
        }
        .onChange(of: active) { on in
            visible = on
            if on { frame = engine.currentFrame }
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active {
                releaseTouch()
            }
        }
        .onDisappear {
            visible = false
            releaseTouch()
        }
    }

    private func releaseTouch() {
        guard touchActive else { return }
        touchActive = false
        lastX = -1
        lastY = -1
        engine.touch(phase: 2, x: 0, y: 0)
    }
}
