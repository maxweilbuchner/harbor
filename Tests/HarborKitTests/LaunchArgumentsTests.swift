import Foundation
import Testing
@testable import HarborKit

/// What `WineLauncher.launch` hands to Wine for a library program (#85).
@Suite struct LaunchArgumentsTests {
    let fm = FileManager.default

    /// Launches `program`, whose file is put at `file` on drive C:, with a "wine" that writes down its arguments,
    /// and returns them.
    func arguments(launching program: Program, at file: String) async throws -> [String] {
        let f = try LaunchExitTests().fixture(wine: #"for a in "$@"; do printf '%s\n' "$a"; done > "$0.args""#)
        defer { try? fm.removeItem(at: f.base) }
        let exe = f.bottle.driveC.appending(path: file)
        try fm.createDirectory(at: exe.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("MZ".utf8).write(to: exe)
        let _: WineExit = try await withCheckedThrowingContinuation { done in
            do { try f.launcher.launch(program, in: f.bottle) { done.resume(returning: $0) } } catch { done.resume(throwing: error) }
        }
        let written = try String(contentsOf: f.launcher.runtime.wine.appendingPathExtension("args"), encoding: .utf8)
        // The program's place on the Mac is the fixture's; what matters is that it is the file, after `/unix`
        // (spelt as the library entry spells it, where the disk doesn't tell upper from lower case).
        return written.split(separator: "\n").map { $0.lowercased() == exe.path.lowercased() ? "<file>" : String($0) }
    }

    @Test func aProgramIsStartedByItsFileAndWaitedFor() async throws {
        let program = Program(name: "Game", windowsPath: #"C:\Games\Thing\Game.exe"#)
        #expect(try await arguments(launching: program, at: "Games/Thing/Game.exe") == ["start", "/wait", "/unix", "<file>"])
    }

    /// The folder to start in comes before the file (it is `start`'s option), the user's arguments after it:
    /// split like a Windows command line, quotes gone, backslashes kept.
    @Test func theStartFolderComesBeforeTheFileAndTheUsersArgumentsAfterIt() async throws {
        let program = Program(name: "Game", windowsPath: #"C:\Games\Thing\Game.exe"#,
                              arguments: #"-windowed  -name "Max Power" -saves C:\Saves\"#, workingDirectory: #"C:\Games\Thing\Data"#)
        #expect(try await arguments(launching: program, at: "Games/Thing/Game.exe")
                == ["start", "/wait", "/d", #"C:\Games\Thing\Data"#, "/unix", "<file>", "-windowed", "-name", "Max Power", "-saves", #"C:\Saves\"#])
        // Arguments that are only spaces are none.
        let blank = Program(name: "Game", windowsPath: #"C:\Games\Thing\Game.exe"#, arguments: "  ")
        #expect(try await arguments(launching: blank, at: "Games/Thing/Game.exe") == ["start", "/wait", "/unix", "<file>"])
    }

    /// What a program needs under Wine is added after the user's own arguments, by the file's name whatever
    /// its case, and not a second time when the user gave it already.
    @Test func knownArgumentsAreAddedOnce() async throws {
        let steam = "Program Files (x86)/Steam/Steam.exe"
        var program = Program(name: "Steam", windowsPath: #"c:\program files (x86)\steam\STEAM.EXE"#)
        #expect(try await arguments(launching: program, at: steam) == ["start", "/wait", "/unix", "<file>", "-cef-disable-gpu"])
        program.arguments = "-silent"
        #expect(try await arguments(launching: program, at: steam) == ["start", "/wait", "/unix", "<file>", "-silent", "-cef-disable-gpu"])
        program.arguments = "-cef-disable-gpu -silent"
        #expect(try await arguments(launching: program, at: steam) == ["start", "/wait", "/unix", "<file>", "-cef-disable-gpu", "-silent"])
        // Another program of that name's beginning gets nothing added.
        let other = Program(name: "Steam Helper", windowsPath: #"C:\Games\steamhelper.exe"#, arguments: "-silent")
        #expect(try await arguments(launching: other, at: "Games/steamhelper.exe") == ["start", "/wait", "/unix", "<file>", "-silent"])
    }

    // protects=a stopped bottle with a dpi has the Mac driver's Retina mode and that dpi in its registry file
    // when its program starts, 96 on a main display with one pixel per point, without a Wine command of its
    // own, and a bottle without a dpi keeps its file (#118); fails_when=the values are missing or wrong for
    // the display, another key's value of the same name is changed, or Wine is started for it;
    // no_claim=that Wine then draws sharply (seen on real Wine with Excel, see the issue), and nothing about a
    // running bottle, which the fixture can't be.
    @Test func aBottlesDPIIsInItsRegistryWhenItsProgramStartsAndFollowsTheDisplay() async throws {
        let before = #"""
        WINE REGISTRY Version 2

        [Control Panel\\Desktop] 1796641166
        #time=1dc6e3c1a2b3c4d
        "LogPixels"=dword:00000060
        "Wallpaper"=""

        [Software\\Wine\\Fonts] 1796641166
        "LogPixels"=dword:00000060

        """#
        func launched(dpi: Int?, retina: Bool, registry: String = before) async throws -> (registry: String, calls: [String]) {
            let f = try LaunchExitTests().fixture(wine: #"echo "$1" >> "$0.calls""#)
            defer { try? fm.removeItem(at: f.base) }
            let exe = f.bottle.driveC.appending(path: "App.exe")
            try fm.createDirectory(at: exe.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("MZ".utf8).write(to: exe)
            let file = f.bottle.prefix.appending(path: "user.reg")
            try registry.write(to: file, atomically: true, encoding: .utf8)
            var bottle = f.bottle, launcher = f.launcher
            bottle.settings.dpi = dpi
            launcher.mainDisplayIsRetina = { retina }
            let _: WineExit = try await withCheckedThrowingContinuation { done in
                do { try launcher.launch(Program(name: "App", windowsPath: #"C:\App.exe"#), in: bottle) { done.resume(returning: $0) } }
                catch { done.resume(throwing: error) }
            }
            return (try String(contentsOf: file, encoding: .utf8),
                    try String(contentsOf: launcher.runtime.wine.appendingPathExtension("calls"), encoding: .utf8).split(separator: "\n").map(String.init))
        }
        let sharp = try await launched(dpi: 168, retina: true)
        #expect(sharp.calls == ["start"])
        #expect(sharp.registry.hasPrefix(before.replacingOccurrences(of: "[Control Panel\\\\Desktop] 1796641166\n#time=1dc6e3c1a2b3c4d\n\"LogPixels\"=dword:00000060",
                                                                    with: "[Control Panel\\\\Desktop] 1796641166\n#time=1dc6e3c1a2b3c4d\n\"LogPixels\"=dword:000000a8")))
        #expect(sharp.registry.contains("\n[Software\\\\Wine\\\\Mac Driver] ") && sharp.registry.hasSuffix("\n\"RetinaMode\"=\"y\"\n"))
        #expect(sharp.registry.contains("[Software\\\\Wine\\\\Fonts] 1796641166\n\"LogPixels\"=dword:00000060\n"))
        // Launched again from that file: on a display with one pixel per point the dpi is 96, and the Retina
        // mode's value is found where it is, not written a second time.
        let plain = try await launched(dpi: 168, retina: false, registry: sharp.registry)
        #expect(plain.registry == sharp.registry.replacingOccurrences(of: "dword:000000a8", with: "dword:00000060"))
        // A key without the value gets it before its other values, after its own lines.
        let fresh = try await launched(dpi: 144, retina: true, registry: before.replacingOccurrences(of: "\"LogPixels\"=dword:00000060\n\"Wallpaper\"", with: "\"Wallpaper\""))
        #expect(fresh.registry.contains("#time=1dc6e3c1a2b3c4d\n\"LogPixels\"=dword:00000090\n\"Wallpaper\"=\"\"\n"))
        let none = try await launched(dpi: nil, retina: true)
        #expect(none.registry == before && none.calls == ["start"])
    }

    /// A program whose file is gone, or lies outside drive C:, isn't handed to Wine at all.
    @Test func aProgramWithoutItsFileIsNotStarted() throws {
        let f = try LaunchExitTests().fixture(wine: #"touch "$0.started""#)
        defer { try? fm.removeItem(at: f.base) }
        try fm.createDirectory(at: f.bottle.driveC.appending(path: "Games"), withIntermediateDirectories: true)
        for path in [#"C:\Games\Gone.exe"#, #"C:\Games\..\..\..\wine\bin\wine"#, #"Z:\bin\ls"#] {
            #expect(throws: CocoaError.self, "\(path)") { try f.launcher.launch(Program(name: "Gone", windowsPath: path), in: f.bottle) }
        }
        #expect(!fm.fileExists(atPath: f.launcher.runtime.wine.appendingPathExtension("started").path))
        #expect(f.bottle.logs().isEmpty)
    }
}
