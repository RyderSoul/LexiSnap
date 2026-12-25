import AppKit

/// Non-activating floating NSPanel: pops near cursor without stealing focus from the active app,
/// supports pinning, Esc dismissal, and keyboard input when user clicks into the search box.
public final class FloatingPanel: NSPanel {
    public var onEscapePressed: (() -> Void)?

    public init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView, .resizable],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        hidesOnDeactivate = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true

        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        // Explicit WindowDragArea handles header/footer dragging so mouse drags in content select text cleanly
        isMovableByWindowBackground = false

        standardWindowButton(.closeButton)?.isHidden = true
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true

        minSize = NSSize(width: 380, height: 220)
        maxSize = NSSize(width: 660, height: 780)
    }

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { false }

    public override func cancelOperation(_ sender: Any?) {
        onEscapePressed?()
    }
}
