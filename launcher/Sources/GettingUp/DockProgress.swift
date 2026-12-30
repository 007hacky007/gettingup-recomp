import AppKit

/// A bar on the app's Dock icon while there is work going on.
@MainActor
final class DockProgress {
    private let view = DockIcon(frame: NSRect(x: 0, y: 0, width: 128, height: 128))
    private var shown: Int?

    /// 0 to 1; nil for the plain icon.
    func show(_ fraction: Double?) {
        let percent = fraction.map { Int((min(1, max(0, $0)) * 100).rounded()) }
        guard percent != shown else { return }  // drawing it is not free, and it is told often
        shown = percent
        view.fraction = Double(percent ?? 0) / 100
        NSApp.dockTile.contentView = percent == nil ? nil : view
        NSApp.dockTile.display()
    }
}

final class DockIcon: NSView {
    var fraction = 0.0
    var icon: NSImage?

    override func draw(_ dirtyRect: NSRect) {
        (icon ?? NSApp.applicationIconImage)?.draw(in: bounds)
        // On the icon's tile, which has a margin of a tenth.
        let u = bounds.width / 128
        let track = NSRect(x: 20 * u, y: 20 * u, width: 88 * u, height: 13 * u)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: track, xRadius: track.height / 2, yRadius: track.height / 2).fill()
        NSColor.white.withAlphaComponent(0.9).setStroke()
        let edge = NSBezierPath(roundedRect: track.insetBy(dx: u / 2, dy: u / 2), xRadius: track.height / 2, yRadius: track.height / 2)
        edge.lineWidth = u
        edge.stroke()
        var bar = track.insetBy(dx: 2.5 * u, dy: 2.5 * u)
        bar.size.width = max(bar.height, bar.width * fraction)  // never less than a dot
        NSColor(red: 1, green: 0.62, blue: 0.15, alpha: 1).setFill()
        NSBezierPath(roundedRect: bar, xRadius: bar.height / 2, yRadius: bar.height / 2).fill()
    }
}
