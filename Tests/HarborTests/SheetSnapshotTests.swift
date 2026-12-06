import AppKit
import SwiftUI
import Testing
@testable import Harbor
@testable import HarborKit

/// Pictures of the add sheet's states, drawn off screen: no window appears and the model has a library of its
/// own, so this can run beside a Harbor that is at work (which a second Harbor on the real library must not).
///   HARBOR_SNAPSHOT_DIR=<folder> swift test --filter SheetSnapshotTests
/// Without the variable nothing is drawn. Alerts over the sheet are not in the picture.
@MainActor
struct SheetSnapshotTests {
    static let states: [(String, AddProgram.Step, Double?)] = [
        ("install-plain", .installing(name: "Thing"), nil),
        ("install-start", .installing(name: "Excel", size: 5_000_000_000, minutes: 40), 0),
        ("install-bar", .installing(name: "Excel", size: 5_000_000_000, minutes: 40), 0.42),
        ("install-size-only", .installing(name: "Excel", size: 5_000_000_000), 0.9),
    ]

    @Test(.enabled(if: ProcessInfo.processInfo.environment["HARBOR_SNAPSHOT_DIR"] != nil))
    func theAddSheetsStatesAreDrawn() throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["HARBOR_SNAPSHOT_DIR"]!)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let f = try AppModelFixture()
        defer { f.cleanUp() }
        let model = f.model()
        _ = NSApplication.shared
        // The Dock icon's bar, over the generic icon a test process has.
        let icon = NSImage(named: NSImage.applicationIconName)
        let dock = DockProgressView(fraction: 0.42, icon: icon)
        let picture = try #require(dock.bitmapImageRepForCachingDisplay(in: dock.bounds))
        dock.cacheDisplay(in: dock.bounds, to: picture)
        try #require(picture.representation(using: .png, properties: [:])).write(to: folder.appending(path: "dock.png"))
        // The tile an unattended install has in the library: at the start, on the way, without a stated size,
        // finishing, and failed.
        let installing = AddProgram.Step.installing(name: "Excel", size: 5_000_000_000, minutes: 40)
        let tiles: [(AppModel.AddState.Phase, Double?)] = [(.working(installing), 0), (.working(installing), 0.42),
                                                           (.working(.installing(name: "Excel")), nil),
                                                           (.working(.findingPrograms), 0.97), (.failed("no"), nil)]
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let row = HStack(alignment: .top, spacing: 16) {
                ForEach(Array(tiles.enumerated()), id: \.offset) { _, tile in
                    InstallTile(state: .init(fileName: "Excel", phase: tile.0, installed: tile.1, asTile: true)).frame(width: 130)
                }
            }
            try Self.draw(row.padding(20).background(Color(nsColor: .windowBackgroundColor)), appearance,
                          to: folder.appending(path: "tiles-\(appearance == .aqua ? "light" : "dark").png"))
        }
        for (name, step, installed) in Self.states {
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                let state = AppModel.AddState(fileName: "Excel", phase: .working(step), installed: installed)
                try Self.draw(AddProgressSheet(state: state).environment(model).background(Color(nsColor: .windowBackgroundColor)),
                              appearance, to: folder.appending(path: "\(name)-\(appearance == .aqua ? "light" : "dark").png"))
            }
        }
    }

    static func draw(_ content: some View, _ appearance: NSAppearance.Name, to file: URL) throws {
        let view = NSHostingView(rootView: content)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: appearance)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try #require(bitmap.representation(using: .png, properties: [:])).write(to: file)
    }
}
