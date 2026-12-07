import CryptoKit
import Foundation
import Testing
@testable import HarborKit

/// Applying a pilot (#107), with a script standing in for Wine: it keeps a registry of files (`reg add`,
/// `delete`, `query` in the form Wine's reg prints, see PilotTests.regQueryOutputIsReadAsWinePrintsIt), and runs
/// `installer` for anything else it is asked to start.
@Suite struct PilotEngineTests {
    let fm = FileManager.default

    /// `installer`: shell; `$C` is drive C:, `$APP` a Windows program to copy. Every start of Wine is noted in
    /// `base/calls.txt`, one line of arguments each. `base` holds everything; remove it at the end.
    func fixture(installer: String = #"mkdir -p "$C/Program Files/Fixture"; cp "$APP" "$C/Program Files/Fixture/App.exe""#)
        throws -> (flow: AddProgram, store: BottleStore, base: URL) {
        let base = fm.temporaryDirectory.appending(path: "harbor-pilot-\(UUID().uuidString)").resolvingSymlinksInPath()
        let bin = base.appending(path: "wine/bin")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        let app = try #require(Bundle.module.url(forResource: "app64", withExtension: "exe"))
        let wine = #"""
        #!/bin/sh
        C="$WINEPREFIX/drive_c"; R="$WINEPREFIX/registry"; APP='\#(app.path)'
        printf '%s\n' "$*" >> '\#(base.path)/calls.txt'
        case "$1" in
        wineboot) mkdir -p "$C/windows" "$WINEPREFIX/dosdevices";;
        reg)
          op="$2"; key="$3"; shift 3
          dir="$R/$(printf '%s' "$key" | tr 'A-Z\\' 'a-z/')"
          name=""; type=REG_SZ; data=""
          while [ $# -gt 0 ]; do
            case "$1" in /v) name="$2"; shift;; /t) type="$2"; shift;; /d) data="$2"; shift;; esac
            shift
          done
          case "$op" in
          add) mkdir -p "$dir"; [ "$type" = REG_DWORD ] && data=$(printf '0x%x' "$data"); printf '%s\n%s\n' "$type" "$data" > "$dir/$name";;
          delete) rm -f "$dir/$name";;
          query) [ -d "$dir" ] || exit 1
            printf '\r\n%s\r\n' "$(printf '%s' "$key" | sed 's/^HKCU/HKEY_CURRENT_USER/; s/^HKLM/HKEY_LOCAL_MACHINE/')"
            for f in "$dir"/*; do
              if [ -f "$f" ]; then printf '    %s    %s    %s\r\n' "$(basename "$f")" "$(sed -n 1p "$f")" "$(sed -n 2p "$f")"; fi
            done;;
          esac;;
        *)
        \#(installer)
        ;;
        esac
        """#
        let wineserver = "#!/bin/sh\nprintf '(wineserver %s)\\n' \"$*\" >> '\(base.path)/calls.txt'\n"
        for (name, script) in [("wine", wine), ("wineserver", wineserver)] {
            try script.write(to: bin.appending(path: name), atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appending(path: name).path)
        }
        var launcher = WineLauncher(runtime: WineRuntime(root: base.appending(path: "wine")),
                                    runtimesDirectory: base.appending(path: "runtimes"))
        launcher.mainDisplayIsRetina = { true }
        let store = BottleStore(directory: base.appending(path: "bottles"), trash: base.appending(path: "trash"))
        let template = PrefixTemplate(launcher: launcher, directory: base.appending(path: "templates"))
        return (AddProgram(store: store, launcher: launcher, template: template), store, base)
    }

    /// A pilot with one step of each kind that needs no download, set up from a file the user gives.
    func pilot() -> Pilot {
        Pilot(format: 1, id: "fixture-app", name: "Fixture App", revision: 3,
              windowsVersion: "win7", dpi: 168,
              overrides: ["riched20": "native,builtin", "gdiplus": "disabled"],
              registry: [.init(key: #"HKCU\Software\Fixture\Graphics"#, name: "DisableHardwareAcceleration", type: .dword, value: .number(1)),
                         .init(key: #"HKCU\Software\Fixture"#, name: "Channel", type: .string, value: .text("Current  Channel")),
                         .init(key: #"HKCU\Software\Wine\WineDbg"#, name: "ShowCrashDialog", type: .delete, value: nil)],
              files: [.init(path: "odt/fixture.xml", text: "<Configuration/>\n")],
              programs: .init(main: [#"program files\fixture\app.exe"#]),
              verify: [.init(file: "Program Files/Fixture/App.exe")])
    }

    func dropped(in base: URL) throws -> URL {
        let url = base.appending(path: "Media/FixtureSetup.exe")
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: try #require(Bundle.module.url(forResource: "app64", withExtension: "exe")), to: url)
        return url
    }

    /// The starts of Wine; `withServer`: those of the wineserver too ("(wineserver -w)" is a wait for shutdown).
    func calls(in base: URL, withServer: Bool = false) -> [String] {
        ((try? String(contentsOf: base.appending(path: "calls.txt"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
            .filter { withServer || !$0.hasPrefix("(wineserver ") }
    }

    func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    // protects=a pilot's add ends with a bottle that meets every state step, holds the pilot's record, and
    // lists exactly the pilot's main program under the pilot's name; fails_when=a step is left out, the record
    // is missing, or the library gets other entries than programs.main; no_claim=the script stands in for
    // Wine's registry and for the installer; WindowsTests/pilot does this on real Wine.
    @Test func addingByAPilotMeetsEveryStepAndRecordsIt() async throws {
        let f = try fixture()
        defer { try? fm.removeItem(at: f.base) }
        let pilot = pilot()
        let (bottle, programs) = try await f.flow.add(pilot, installer: try dropped(in: f.base))
        #expect(programs.map(\.name) == ["Fixture App"])
        #expect(programs.map(\.windowsPath) == [#"C:\Program Files\Fixture\App.exe"#])
        let saved = try Bottle.load(from: bottle.root)
        #expect(saved.settings.pilot == PilotRecord(id: "fixture-app", revision: 3))
        #expect(saved.settings.windowsVersion == .win7 && saved.settings.dpi == 168)
        #expect(saved.programs() == programs)
        #expect(try await f.flow.launcher.unmetSteps(of: pilot, in: saved) == [])
        #expect(try String(contentsOf: bottle.driveC.appending(path: "odt/fixture.xml"), encoding: .utf8) == "<Configuration/>\n")
        let registry = bottle.prefix.appending(path: "registry/hkcu/software")
        #expect(try String(contentsOf: registry.appending(path: "wine/dlloverrides/gdiplus"), encoding: .utf8) == "REG_SZ\n\n")
        #expect(try String(contentsOf: registry.appending(path: "fixture/graphics/DisableHardwareAcceleration"), encoding: .utf8) == "REG_DWORD\n0x1\n")
        #expect(!fm.fileExists(atPath: registry.appending(path: "wine/winedbg/ShowCrashDialog").path))
        #expect(!fm.fileExists(atPath: bottle.driveC.appending(path: "windows/temp/harbor-import").path))
        // The dpi (#118): kept with the bottle, and put into the registry for the launch that follows at once.
        #expect(try String(contentsOf: registry.appending(path: "wine/mac driver/RetinaMode"), encoding: .utf8) == "REG_SZ\ny\n")
        #expect(try String(contentsOf: registry.deletingLastPathComponent().appending(path: "control panel/desktop/LogPixels"), encoding: .utf8)
                == "REG_DWORD\n0xa8\n")
        var without = saved
        without.settings.dpi = nil
        #expect(try await f.flow.launcher.unmetSteps(of: pilot, in: without) == [.dpi(168)])
    }

    // protects=a state step that no longer holds is reported as unmet, alone, and put back without the
    // installer running again; steps that hold are not written again; fails_when=a changed value or file goes
    // unnoticed, everything is re-applied, or the installer runs a second time;
    // no_claim=the script stands in for Wine's registry.
    @Test func aChangedStepIsUnmetAndRestoredWithoutTheInstaller() async throws {
        let f = try fixture()
        defer { try? fm.removeItem(at: f.base) }
        let pilot = pilot(), launcher = f.flow.launcher
        var (bottle, _) = try await f.flow.add(pilot, installer: try dropped(in: f.base))
        try fm.removeItem(at: bottle.prefix.appending(path: "registry/hkcu/software/fixture/Channel"))
        try "changed".write(to: bottle.driveC.appending(path: "odt/fixture.xml"), atomically: true, encoding: .utf8)
        let unmet: [Pilot.Step] = [.registry(pilot.registry![1]), .file(pilot.files![0])]
        #expect(try await launcher.unmetSteps(of: pilot, in: bottle) == unmet)
        let before = calls(in: f.base).count
        #expect(try await launcher.applyState(of: pilot, in: &bottle) == unmet)
        let written = calls(in: f.base).dropFirst(before).filter { !$0.hasPrefix("reg query") }
        #expect(written == [#"reg add HKCU\Software\Fixture /v Channel /t REG_SZ /d Current  Channel /f"#])
        #expect(try await launcher.unmetSteps(of: pilot, in: bottle) == [])
        #expect(try await launcher.applyState(of: pilot, in: &bottle) == [])
        #expect(calls(in: f.base).filter { $0.hasPrefix("start") }.count == 1)
    }

    // protects=a download that isn't the pilot's file, by its SHA-256 or by its size, ends the install with
    // that error before anything reaches the bottle: no file at saveAs, nothing started;
    // fails_when=other bytes are copied in or run; no_claim=a file: address stands in for https (the format
    // refuses anything else, PilotTests); no server is involved.
    @Test func aDownloadThatIsNotThePilotsFileNeverReachesTheBottle() async throws {
        let f = try fixture()
        defer { try? fm.removeItem(at: f.base) }
        let bytes = Data("the installer".utf8), source = f.base.appending(path: "setup.exe")
        try bytes.write(to: source)
        let bottle = try f.store.create(name: "Fixture")
        try fm.createDirectory(at: bottle.driveC, withIntermediateDirectories: true)
        for (hash, size) in [(sha256(Data("another file".utf8)), bytes.count), (sha256(bytes), bytes.count + 1)] {
            var pilot = pilot()
            pilot.installer = .init(download: .init(url: source.absoluteString, sha256: hash, size: size, saveAs: "odt/setup.exe"))
            await #expect(throws: PilotError.downloadMismatch(source.absoluteString)) {
                try await f.flow.launcher.runInstaller(of: pilot, in: bottle, dropped: nil, cache: f.base.appending(path: "cache"))
            }
            #expect(!fm.fileExists(atPath: bottle.driveC.appending(path: "odt/setup.exe").path))
        }
        #expect(calls(in: f.base).isEmpty)
    }

    // protects=a verified download lands at saveAs and the pilot's commands run in order with {installer}
    // replaced by its Windows path; an exit status counts as success only when the pilot lists it (3010 arrives
    // as its low byte, 194), each in a Windows session of its own: the shutdown is waited for after every
    // command (#115), and ended first when the pilot says its installer stays running; fails_when=the command
    // line differs, a status the pilot doesn't list passes, the second command starts without the wait, or
    // the wait starts while such an installer's service still runs;
    // no_claim=a file: address stands in for https; the script stands in for the installer.
    @Test func aDownloadedInstallerRunsByThePilotsCommandsAndCodes() async throws {
        let f = try fixture(installer: #"mkdir -p "$C/Program Files/Fixture"; cp "$APP" "$C/Program Files/Fixture/App.exe"; exit 194"#)
        defer { try? fm.removeItem(at: f.base) }
        let bytes = Data("the installer".utf8), source = f.base.appending(path: "setup.exe")
        try bytes.write(to: source)
        var pilot = pilot()
        pilot.installer = .init(download: .init(url: source.absoluteString, sha256: sha256(bytes).uppercased(), size: bytes.count, saveAs: "odt/setup.exe"),
                                run: [["{installer}", "/configure", #"C:\odt\fixture.xml"#], ["msiexec", "/i", "{installer}"]],
                                successCodes: [0, 3010])
        let bottle = try f.store.create(name: "Fixture")
        try fm.createDirectory(at: bottle.driveC, withIntermediateDirectories: true)
        try await f.flow.launcher.runInstaller(of: pilot, in: bottle, dropped: nil, cache: f.base.appending(path: "cache"))
        #expect(try Data(contentsOf: bottle.driveC.appending(path: "odt/setup.exe")) == bytes)
        #expect(calls(in: f.base) == [#"C:\odt\setup.exe /configure C:\odt\fixture.xml"#, #"msiexec /i C:\odt\setup.exe"#])
        #expect(calls(in: f.base, withServer: true) == [#"C:\odt\setup.exe /configure C:\odt\fixture.xml"#, "(wineserver -w)",
                                                        #"msiexec /i C:\odt\setup.exe"#, "(wineserver -w)"])
        // An installer that leaves a service running: the session is ended before the wait, after each command.
        try fm.removeItem(at: f.base.appending(path: "calls.txt"))
        pilot.installer?.staysRunning = true
        try await f.flow.launcher.runInstaller(of: pilot, in: bottle, dropped: nil, cache: f.base.appending(path: "cache"))
        #expect(calls(in: f.base, withServer: true).filter { $0.hasPrefix("(") }
                == ["(wineserver -k)", "(wineserver -w)", "(wineserver -k)", "(wineserver -w)"])
        pilot.installer?.successCodes = nil
        await #expect(throws: PilotError.installerFailed(command: #"C:\odt\setup.exe /configure C:\odt\fixture.xml"#, status: 194)) {
            try await f.flow.launcher.runInstaller(of: pilot, in: bottle, dropped: nil, cache: f.base.appending(path: "cache"))
        }
    }

    // protects=an install whose promised file is missing fails with that file's name and leaves no bottle in
    // the library (it is in the Trash); a pilot that needs a file from the user and gets none fails before a
    // bottle is made; fails_when=a half-installed bottle stays listed or is recorded as set up;
    // no_claim=the script stands in for an installer that installs nothing.
    @Test func anInstallThatLeavesNoProgramKeepsNoBottle() async throws {
        let f = try fixture(installer: ":")
        defer { try? fm.removeItem(at: f.base) }
        let file = try dropped(in: f.base)
        await #expect(throws: PilotError.verifyFailed("Program Files/Fixture/App.exe")) { try await f.flow.add(pilot(), installer: file) }
        #expect(f.store.list().isEmpty)
        #expect(try fm.contentsOfDirectory(atPath: f.base.appending(path: "trash").path).count == 1)
        await #expect(throws: PilotError.noInstaller) { try await f.flow.add(pilot()) }
        // Status 0 is a success only when the pilot lists it, too (the script ends with 0).
        var strict = pilot()
        strict.installer = .init(successCodes: [3010])
        do {
            _ = try await f.flow.add(strict, installer: file)
            Issue.record("status 0 passed although the pilot lists 3010 alone")
        } catch PilotError.installerFailed(_, let status) {
            #expect(status == 0)
        }
        #expect(f.store.list().isEmpty)
        #expect(try fm.contentsOfDirectory(atPath: f.base.appending(path: "trash").path).count == 2)
    }

    // protects=after Wine updated a bottle's prefix, restorePilot puts back the registry value and the file a
    // pilot placed, and the installer doesn't run; fails_when=what the update or anything else removed stays
    // missing, or the installer runs again; no_claim=the script's wineboot removes nothing by itself: the two
    // are removed by hand. WindowsTests/pilot runs a real `wineboot -u`.
    @Test func restoringPutsBackWhatIsMissingAfterAWindowsUpdate() async throws {
        let f = try fixture()
        defer { try? fm.removeItem(at: f.base) }
        let pilot = pilot(), launcher = f.flow.launcher
        let (bottle, _) = try await f.flow.add(pilot, installer: try dropped(in: f.base))
        try fm.removeItem(at: bottle.prefix.appending(path: "registry/hkcu/software/fixture/Channel"))
        try fm.removeItem(at: bottle.driveC.appending(path: "odt/fixture.xml"))
        try await launcher.updateWindows(bottle)
        #expect(try await launcher.restorePilot(bottle, from: [pilot]))
        #expect(try await launcher.unmetSteps(of: pilot, in: try Bottle.load(from: bottle.root)) == [])
        #expect(fm.fileExists(atPath: bottle.driveC.appending(path: "odt/fixture.xml").path))
        #expect(calls(in: f.base).filter { $0.hasPrefix("start") }.count == 1)
    }

    // protects=a bottle set up without a pilot, and one whose pilot the list doesn't hold, are left alone:
    // restorePilot says false and Wine isn't started at all; fails_when=a withdrawn pilot's bottle is still
    // rewritten, or every bottle pays a Wine start after each update; no_claim=none beyond protects.
    @Test func aBottleWithoutAListedPilotIsLeftAlone() async throws {
        let f = try fixture()
        defer { try? fm.removeItem(at: f.base) }
        var other = pilot()
        other.id = "another-app"
        let plain = try f.store.create(name: "Plain")
        let (set, _) = try await f.flow.add(pilot(), installer: try dropped(in: f.base))
        let before = calls(in: f.base)
        #expect(try await !f.flow.launcher.restorePilot(plain, from: [pilot(), other]))
        #expect(try await !f.flow.launcher.restorePilot(set, from: [other]))
        #expect(try await !f.flow.launcher.restorePilot(set, from: []))
        #expect(calls(in: f.base) == before)
    }

    // protects=a higher revision in the list is applied to the bottle (only what it adds is written) and
    // recorded, and a second restore writes nothing; a setting the user changed meanwhile survives the record
    // being saved; fails_when=the new revision's step is missing, the record stays behind (it would be applied
    // at every start), or saving it puts back older settings; no_claim=the script stands in for Wine's registry.
    @Test func aNewerRevisionIsAppliedAndRecordedOnce() async throws {
        let f = try fixture()
        defer { try? fm.removeItem(at: f.base) }
        let launcher = f.flow.launcher
        let (bottle, _) = try await f.flow.add(pilot(), installer: try dropped(in: f.base))
        var changed = try Bottle.load(from: bottle.root)
        changed.settings.macFilesAccess = true
        try changed.save()
        var newer = pilot()
        newer.revision = 4
        newer.registry?.append(.init(key: #"HKCU\Software\Fixture"#, name: "Added", type: .string, value: .text("yes")))
        let before = calls(in: f.base).count
        #expect(try await launcher.restorePilot(bottle, from: [newer]))         // `bottle`: the copy from before the change
        #expect(calls(in: f.base).dropFirst(before).filter { !$0.hasPrefix("reg query") } == [#"reg add HKCU\Software\Fixture /v Added /t REG_SZ /d yes /f"#])
        let saved = try Bottle.load(from: bottle.root)
        #expect(saved.settings.pilot == PilotRecord(id: "fixture-app", revision: 4) && saved.settings.macFilesAccess)
        let after = calls(in: f.base).count
        #expect(try await launcher.restorePilot(bottle, from: [newer]))
        #expect(calls(in: f.base).dropFirst(after).allSatisfy { $0.hasPrefix("reg query") })
        #expect(try Bottle.load(from: bottle.root).settings.pilot?.revision == 4)
    }

    // protects=a path below drive C: finds existing folders whatever their case, and one that leaves drive C:
    // through a link in the bottle is refused, for reading and for writing; fails_when=a second folder differing
    // in case is made, or a pilot's file is written outside the bottle; no_claim=none beyond protects.
    @Test func aPathFollowsWindowsCaseAndNeverLeavesDriveC() throws {
        let base = fm.temporaryDirectory.appending(path: "harbor-pilot-\(UUID().uuidString)").resolvingSymlinksInPath()
        defer { try? fm.removeItem(at: base) }
        let bottle = try BottleStore(directory: base.appending(path: "bottles")).create(name: "Paths")
        let outside = base.appending(path: "outside")
        try fm.createDirectory(at: bottle.driveC.appending(path: "Program Files/Fixture"), withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: bottle.driveC.appending(path: "Documents"), withDestinationURL: outside)
        #expect(try bottle.location(belowDriveC: #"PROGRAM FILES\fixture\New\a.txt"#).path
                == bottle.driveC.appending(path: "Program Files/Fixture/New/a.txt").path)
        #expect(throws: PilotError.outsideDriveC("documents/a.txt")) { try bottle.location(belowDriveC: "documents/a.txt") }
        #expect(throws: PilotError.outsideDriveC("Documents/New/a.txt")) { try bottle.location(belowDriveC: "Documents/New/a.txt") }
    }
}
