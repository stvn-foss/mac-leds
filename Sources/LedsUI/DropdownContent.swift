import AppKit
import LedsCore
import SwiftUI

/// Whether the menu bar dropdown is on screen.
@MainActor
@Observable
public final class DropdownState {
    public static let shared = DropdownState()

    /// Mounts the dropdown's content. Starts true: the panel's content is
    /// first created when it opens, so the first open shows it at once.
    public internal(set) var isOpen = true
    /// The MenuBarExtra panel, recorded once its content is first created.
    @ObservationIgnored public internal(set) weak var panel: NSWindow?
    /// Keeps the closed panel at its last size, so reopening does not resize it.
    @ObservationIgnored var contentSize = CGSize(width: 300, height: 600)

    func panelVisibilityChanged() {
        let visible = panel?.isVisible ?? false
        if isOpen != visible { isOpen = visible }
    }

    func contentSizeChanged(_ size: CGSize) {
        contentSize = size
        // Now, not on the next turn: the panel must shrink in the same frame as
        // its content, or an empty strip flashes below it.
        fitPanelToContent()
    }

    /// A MenuBarExtra(.window) panel grows with its content but does not
    /// shrink back, which leaves an empty translucent area after collapsing
    /// "Clean disk". Resize it here, keeping the top edge at the menu bar.
    private func fitPanelToContent() {
        guard let panel, panel.isVisible, let content = panel.contentView else { return }
        let delta = contentSize.height - content.frame.height
        guard contentSize.height > 0, abs(delta) >= 1 else { return }
        var frame = panel.frame
        frame.size.height += delta
        frame.origin.y -= delta
        panel.setFrame(frame, display: false)
    }
}

/// Mounts `PopoverView` only while the panel is on screen. A
/// MenuBarExtra(.window) panel keeps its content alive when closed, so the
/// hidden dropdown would otherwise be laid out and redrawn on every sample.
public struct DropdownContent: View {
    let state = DropdownState.shared

    public init() {}

    public var body: some View {
        Group {
            if state.isOpen {
                WholePointHeight { PopoverView() }
                    .onGeometryChange(for: CGSize.self, of: { $0.size }, action: { state.contentSizeChanged($0) })
            } else {
                Color.clear.frame(width: state.contentSize.width, height: state.contentSize.height)
            }
        }
        // Pin to the top. The panel centers its content, which would jump while
        // the panel is briefly taller or shorter; a frame alignment is ignored
        // there, and this offset is resolved in the same layout pass.
        .visualEffect { content, proxy in
            content.offset(y: -proxy.frame(in: .global).minY)
        }
        .background(HostWindowReader { window in
            guard let window else { return }
            state.panel = window
        })
    }
}

/// Gives its content its own ideal height, rounded up to a whole point.
/// AppKit rounds window frames, so a fractional height would leave the
/// content a fraction of a point off, shifting text by a pixel on resize.
private struct WholePointHeight: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: size.width, height: size.height.rounded(.up))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}
