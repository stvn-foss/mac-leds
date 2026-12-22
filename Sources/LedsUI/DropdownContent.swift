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
                PopoverView()
                    .onGeometryChange(for: CGSize.self, of: { $0.size }, action: { state.contentSize = $0 })
            } else {
                Color.clear.frame(width: state.contentSize.width, height: state.contentSize.height)
            }
        }
        .background(HostWindowReader { window in
            guard let window else { return }
            state.panel = window
        })
    }
}
