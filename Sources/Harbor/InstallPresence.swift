import AppKit
import UserNotifications

/// What a long install by a pilot shows outside Harbor's window: progress on the Dock icon and a notification
/// when it has ended. Closures, so that tests see what was said without a Dock or a notification centre.
struct InstallPresence {
    /// The installer starts: the moment to ask whether Harbor may notify.
    var started: @MainActor () -> Void
    /// 0…1 on the Dock icon; nil takes the bar away.
    var progress: @MainActor (Double?) -> Void
    var ended: @MainActor (_ title: String, _ body: String) -> Void

    static let none = InstallPresence(started: {}, progress: { _ in }, ended: { _, _ in })

    /// Nothing outside an app bundle (tests, the command line): there is no Dock icon there, and the
    /// notification centre raises an exception in a process without a bundle identifier.
    static let live = InstallPresence(
        started: {
            guard NSApp != nil, Bundle.main.bundleIdentifier != nil else { return }
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        },
        progress: { fraction in
            guard let app = NSApp else { return }
            app.dockTile.contentView = fraction.map { DockProgressView(fraction: $0, icon: app.applicationIconImage) }
            app.dockTile.display()
        },
        ended: { title, body in
            guard NSApp != nil, Bundle.main.bundleIdentifier != nil else { return }
            // macOS shows no banner for the app in front, which is what is wanted: the sheet says it there.
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        })
}

/// The app's icon with a progress bar across its lower part, as Finder and Safari show theirs.
final class DockProgressView: NSView {
    let fraction: Double
    let icon: NSImage?

    init(fraction: Double, icon: NSImage?) {
        self.fraction = fraction
        self.icon = icon
        super.init(frame: NSRect(x: 0, y: 0, width: 128, height: 128))
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        icon?.draw(in: bounds)
        let track = NSRect(x: bounds.width * 0.14, y: bounds.height * 0.12, width: bounds.width * 0.72, height: bounds.height * 0.085)
        let radius = track.height / 2
        NSColor.black.withAlphaComponent(0.55).setFill()
        NSBezierPath(roundedRect: track, xRadius: radius, yRadius: radius).fill()
        var bar = track.insetBy(dx: 1.5, dy: 1.5)
        bar.size.width = max(bar.height, bar.width * min(1, max(0, fraction)))
        NSColor.white.setFill()
        NSBezierPath(roundedRect: bar, xRadius: bar.height / 2, yRadius: bar.height / 2).fill()
    }
}
