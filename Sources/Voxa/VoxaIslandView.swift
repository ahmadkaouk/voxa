import AppKit
import SwiftUI

/// Everything the dictation cycle shows, in one host window: the live words, the wait, then the
/// review. It is one shape that changes size, so nothing is replaced and the bottom edge stays put.
struct VoxaIslandView: View {
    @ObservedObject var activity: ActivityOverlayModel
    let feedback: FeedbackController
    var maximumHeight: CGFloat = 680
    var allowsDragging = false
    /// The height the review needs. Every other size comes from DictationLayout.
    var onReviewHeight: (CGFloat) -> Void = { _ in }
    var onMove: (CGPoint, CGPoint, Bool) -> Void = { _, _, _ in }

    var body: some View {
        ZStack {
            if let presentation = activity.presented, presentation != .hidden {
                DictationWindowView(activity: activity, presentation: presentation,
                                    review: .init(feedback), maximumHeight: maximumHeight,
                                    onReviewHeight: onReviewHeight, onMove: allowsDragging ? onMove : nil)
                    .padding(DictationLayout.margin)
            }
        }
        // The native window may be larger than the shape while the shape is still changing size.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
}

/// Hover that keeps working while another app is frontmost, as it is throughout
/// dictation. A resize under a resting pointer is reported too.
struct InactiveHover: NSViewRepresentable {
    var onChange: (Bool) -> Void

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: TrackingView, context: Context) { view.onChange = onChange }

    final class TrackingView: NSView {
        var onChange: (Bool) -> Void = { _ in }
        private var inside = false

        // Tracking only: clicks and drags belong to the SwiftUI content above.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero,
                options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
            if let window {
                report(bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)))
            }
        }

        override func mouseEntered(with event: NSEvent) { report(true) }
        override func mouseExited(with event: NSEvent) { report(false) }

        private func report(_ value: Bool) {
            guard value != inside else { return }
            inside = value
            // Tracking areas are rebuilt during layout; state changes wait for it to finish.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.inside == value else { return }
                self.onChange(value)
            }
        }
    }
}

/// Applied only to text/background so gestures leave the action buttons usable.
struct IslandMoveHandle: ViewModifier {
    var onMove: ((CGPoint, CGPoint, Bool) -> Void)?
    @ViewBuilder func body(content: Content) -> some View {
        if let onMove {
            content.contentShape(Rectangle())
                .simultaneousGesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
                    .onChanged { onMove($0.startLocation, $0.location, false) }
                    .onEnded { onMove($0.startLocation, $0.location, true) })
        } else { content }
    }
}

extension ActivityOverlayPhase {
    var islandActivity: IslandPresentation.Activity {
        switch self {
        case .idle: return .idle
        case .listening: return .listening
        case .transcribing: return .transcribing
        case .outputting: return .outputting
        }
    }
}
