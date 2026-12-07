import Foundation
import Testing
@testable import HarborKit

/// The pilot format (#106, #107): what decodes, what each rule refuses, what a dropped file matches, and the
/// record a bottle keeps. No Wine here.
@Suite struct PilotTests {
    /// A pilot that uses every field of format 1 and keeps every rule.
    static func full() -> [String: Any] {
        [
            "format": 1, "id": "fixture-app", "name": "Fixture App", "revision": 3,
            "requires": ["runtime": 11, "appBuild": 200],
            "listed": true,
            "match": [["originalFilename": "FixtureSetup.exe", "companyName": "Fixture Corporation"]],
            "matchNote": "Harbor can set up Fixture App.",
            "windowsVersion": "win10",
            "dpi": 168,
            "components": ["vcrun2022"],
            "overrides": ["riched20": "native,builtin", "gdiplus": "disabled"],
            "registry": [
                ["key": #"HKCU\Software\Fixture\Graphics"#, "name": "DisableHardwareAcceleration", "type": "dword", "value": 1],
                ["key": #"HKLM\Software\Fixture"#, "name": "Channel", "type": "string", "value": "Current"],
                ["key": #"HKCU\Software\Fixture"#, "name": "Old", "type": "delete"],
            ],
            "files": [["path": "odt/fixture.xml", "text": "<Configuration/>"]],
            "installer": [
                "download": ["url": "https://example.com/setup.exe", "sha256": String(repeating: "ab", count: 32), "size": 12, "saveAs": "odt/setup.exe"],
                "run": [[#"C:\odt\setup.exe"#, "/configure", #"C:\odt\fixture.xml"#]],
                "successCodes": [0, 3010],
                "staysRunning": true,
                "size": 5_000_000_000,
                "minutes": 40,
            ],
            "programs": ["main": [#"Program Files\Fixture\App.exe"#]],
            "verify": [["file": "Program Files/Fixture/App.exe"]],
        ]
    }

    /// `full()` with one change, as the file's bytes.
    static func data(_ change: (inout [String: Any]) -> Void = { _ in }) throws -> Data {
        var object = full()
        change(&object)
        return try JSONSerialization.data(withJSONObject: object)
    }

    /// The error decoding `full()` with `change` ends in.
    func refusal(_ change: (inout [String: Any]) -> Void) throws -> PilotError {
        let data = try Self.data(change)
        do {
            _ = try Pilot.decode(data)
        } catch let error as PilotError {
            return error
        }
        Issue.record("the pilot was accepted")
        throw CancellationError()
    }

    // protects=a pilot using every field of format 1 decodes with the values the file holds, and its state steps
    // come in the order they are applied; fails_when=a field is dropped, misread or reordered;
    // no_claim=nothing about applying it.
    @Test func aPilotWithEveryFieldDecodes() throws {
        let pilot = try Pilot.decode(try Self.data())
        #expect(pilot.id == "fixture-app" && pilot.name == "Fixture App" && pilot.revision == 3)
        #expect(pilot.requires == Pilot.Requires(runtime: 11, appBuild: 200))
        #expect(pilot.listed == true && pilot.matchNote == "Harbor can set up Fixture App.")
        #expect(pilot.installer?.download?.saveAs == "odt/setup.exe" && pilot.installer?.successCodes == [0, 3010]
                && pilot.installer?.staysRunning == true
                && pilot.installer?.size == 5_000_000_000 && pilot.installer?.minutes == 40)
        #expect(pilot.installer?.run == [[#"C:\odt\setup.exe"#, "/configure", #"C:\odt\fixture.xml"#]])
        #expect(pilot.programs.main == [#"Program Files\Fixture\App.exe"#] && pilot.verify == [Pilot.Verify(file: "Program Files/Fixture/App.exe")])
        #expect(pilot.steps.map(\.description) == [
            "windowsVersion win10", "dpi 168", "component vcrun2022", "override gdiplus=disabled", "override riched20=native,builtin",
            #"registry HKCU\Software\Fixture\Graphics\DisableHardwareAcceleration"#, #"registry HKLM\Software\Fixture\Channel"#,
            #"registry HKCU\Software\Fixture\Old"#, "file odt/fixture.xml",
        ])
        #expect(pilot.registry?.first?.value == .number(1) && pilot.registry?[1].value == .text("Current") && pilot.registry?[2].value == nil)
    }

    // protects=only the required fields are required; fails_when=a pilot without the optional ones is refused;
    // no_claim=none beyond protects.
    @Test func theSmallestPilotDecodes() throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "format": 1, "id": "a", "name": "A", "revision": 1, "programs": ["main": ["a.exe"]], "verify": [["file": "a.exe"]],
        ] as [String: Any])
        let pilot = try Pilot.decode(data)
        #expect(pilot.steps.isEmpty && pilot.installer == nil && pilot.listed == nil)
    }

    // protects=rule 1: a key the format doesn't know refuses the pilot, at the top and inside any part, and the
    // message names the key; fails_when=an unknown key is skipped the way Swift's decoder does;
    // no_claim=DLL names under "overrides" are data, not keys.
    @Test func anUnknownKeyIsRefused() throws {
        #expect(try refusal { $0["environment"] = ["WINEDEBUG": "+all"] } == .unknownKey("environment"))
        #expect(try refusal { $0["installer"] = ["download": ["url": "https://example.com/a", "sha256": "", "size": 1, "saveAs": "a", "unpack": true]] }
                == .unknownKey("installer.download.unpack"))
        #expect(try refusal { $0["registry"] = [["key": #"HKCU\Software\A"#, "name": "a", "type": "delete", "view": 32]] } == .unknownKey("registry.view"))
        #expect(String(describing: try refusal { $0["script"] = "x" }).contains("Rule 1"))
    }

    // protects=rule 3: a download must be https and carry a 64-digit sha256 and a size above 0, and the message
    // names rule 3; fails_when=an http address, a missing or short hash or a missing size is accepted;
    // no_claim=nothing is fetched here.
    @Test func aDownloadWithoutHttpsHashOrSizeIsRefused() throws {
        func download(_ change: (inout [String: Any]) -> Void) throws -> PilotError {
            try refusal {
                var installer = $0["installer"] as! [String: Any]
                var download = installer["download"] as! [String: Any]
                change(&download)
                installer["download"] = download
                $0["installer"] = installer
            }
        }
        #expect(try download { $0["url"] = "http://example.com/setup.exe" } == .downloadRefused("http://example.com/setup.exe", why: "not an https address"))
        #expect(try download { $0["sha256"] = nil } == .downloadRefused("https://example.com/setup.exe", why: "no sha256"))
        #expect(try download { $0["size"] = nil } == .downloadRefused("https://example.com/setup.exe", why: "no size"))
        #expect(try download { $0["sha256"] = "abc" } == .downloadRefused("https://example.com/setup.exe", why: "sha256 is not 64 hex digits"))
        #expect(try download { $0["size"] = 0 } == .downloadRefused("https://example.com/setup.exe", why: "size is not greater than 0"))
        #expect(String(describing: try download { $0["url"] = "file:///tmp/setup.exe" }).contains("Rule 3"))
    }

    // protects=rule 5: every path of a pilot stays below drive C: (no "..", no drive, not absolute) and a file's
    // text is at most 65536 bytes; fails_when=such a path or a larger text is accepted, in files, saveAs,
    // programs.main or verify; no_claim=links inside a bottle are PilotEngineTests'.
    @Test func aPathOutOfDriveCOrALargeTextIsRefused() throws {
        #expect(try refusal { $0["files"] = [["path": "odt/../../escape.txt", "text": ""]] } == .pathRefused("odt/../../escape.txt", field: "files.path"))
        #expect(try refusal { $0["files"] = [["path": #"..\escape.txt"#, "text": ""]] } == .pathRefused(#"..\escape.txt"#, field: "files.path"))
        #expect(try refusal { $0["files"] = [["path": "/etc/hosts", "text": ""]] } == .pathRefused("/etc/hosts", field: "files.path"))
        #expect(try refusal { $0["files"] = [["path": #"Z:\Users\x"#, "text": ""]] } == .pathRefused(#"Z:\Users\x"#, field: "files.path"))
        #expect(try refusal { $0["programs"] = ["main": ["../a.exe"]] } == .pathRefused("../a.exe", field: "programs.main"))
        #expect(try refusal { $0["verify"] = [["file": #"C:\a.exe"#]] } == .pathRefused(#"C:\a.exe"#, field: "verify.file"))
        #expect(try refusal {
            var installer = $0["installer"] as! [String: Any]
            var download = installer["download"] as! [String: Any]
            download["saveAs"] = "../setup.exe"
            installer["download"] = download
            $0["installer"] = installer
        } == .pathRefused("../setup.exe", field: "installer.download.saveAs"))
        #expect(try refusal { $0["files"] = [["path": "big.txt", "text": String(repeating: "ä", count: 32769)]] } == .fileTooLarge("big.txt", bytes: 65538))
        _ = try Pilot.decode(try Self.data { $0["files"] = [["path": "big.txt", "text": String(repeating: "a", count: 65536)]] })
        let startup = "ProgramData/Microsoft/Windows/Start Menu/Programs/StartUp/a.bat"
        #expect(try refusal { $0["files"] = [["path": startup, "text": "x"]] } == .pathRefused(startup, field: "files.path"))
        guard case .invalid("files.path", _, _) = try refusal({ $0["files"] = [["path": "a\u{0}.txt", "text": ""]] }) else { Issue.record("a NUL in a path was accepted"); return }
    }

    // protects=rule 4: registry keys start with HKCU\Software\ or HKLM\Software\, and never name Wine's DLL
    // overrides or a Run / RunOnce key, whatever the case; fails_when=such a key is accepted;
    // no_claim=a key merely containing "Run" in a longer name stays allowed.
    @Test func aRegistryKeyOutsideSoftwareOrForOverridesOrAutostartIsRefused() throws {
        func key(_ key: String) throws -> PilotError { try refusal { $0["registry"] = [["key": key, "name": "a", "type": "string", "value": "b"]] } }
        for refused in [#"HKCU\Software\Microsoft\Windows\CurrentVersion\Run"#, #"hklm\software\microsoft\windows\currentversion\RUNONCE"#,
                        #"HKCU\Software\Wine\DllOverrides"#, #"HKCU\Software\Wine\AppDefaults\a.exe\dlloverrides"#,
                        #"HKCU\Software\Microsoft\Windows\CurrentVersion\Run\"#, #"HKCU\Software\\Wine\DllOverrides"#,
                        #"HKLM\Software\Microsoft\Windows\CurrentVersion\RunServices"#, #"HKCU\Software\Wow6432Node\Microsoft\Windows\CurrentVersion\Run\Sub"#,
                        #"HKLM\System\CurrentControlSet\Services\x"#, #"HKCU\Environment"#, #"HKCR\.txt"#, #"HKCU\Software"#] {
            let error = try key(refused)
            guard case .registryKeyRefused(refused, _) = error else { Issue.record("\(refused): \(error)"); continue }
            #expect(String(describing: error).contains("Rule 4"))
        }
        _ = try Pilot.decode(try Self.data { $0["registry"] = [["key": #"HKCU\Software\Fixture\Runtime"#, "name": "a", "type": "string", "value": "b"]] })
    }

    // protects=rule 2: a component id that Recipe.all doesn't hold refuses the pilot by rule 2's name;
    // fails_when=an unknown component is accepted and would be skipped at apply; no_claim=none beyond protects.
    @Test func anUnknownComponentIsRefused() throws {
        let error = try refusal { $0["components"] = ["vcrun2022", "msxml9"] }
        #expect(error == .unknownComponent("msxml9"))
        #expect(String(describing: error).contains("Rule 2"))
    }

    // protects=a format other than 1 is refused as that, before any other rule is looked at; fails_when=a
    // format-2 file is read by format 1's rules or reported for an unknown key; no_claim=none beyond protects.
    @Test func anotherFormatIsRefusedBeforeAnythingElse() throws {
        #expect(try refusal { $0["format"] = 2; $0["scripts"] = ["x"] } == .unsupportedFormat(2))
    }

    // protects=rule 7: "listed" needs a download; fails_when=a menu item could exist for a pilot that needs a
    // file from the user; no_claim=none beyond protects.
    @Test func listedWithoutADownloadIsRefused() throws {
        let error = try refusal { $0["installer"] = ["run": [["{installer}", "/S"]]] }
        #expect(error == .listedWithoutDownload)
        #expect(String(describing: error).contains("Rule 7"))
        _ = try Pilot.decode(try Self.data { $0["installer"] = nil; $0["listed"] = false })
    }

    // protects=the remaining field checks: id's alphabet, revision from 1, a known Windows version, override
    // words, a registry value that fits its type, non-empty commands, programs and verify, an installer's size
    // and minutes above 0;
    // fails_when=one of these reaches the engine; no_claim=none beyond protects.
    @Test func fieldsOutsideTheirValuesAreRefused() throws {
        func field(_ change: (inout [String: Any]) -> Void) throws -> String {
            guard case .invalid(let field, _, _) = try refusal(change) else { return "another error" }
            return field
        }
        #expect(try field { $0["id"] = "Fixture App" } == "id")
        #expect(try field { $0["name"] = " " } == "name")
        #expect(try field { $0["revision"] = 0 } == "revision")
        #expect(try field { $0["windowsVersion"] = "win95" } == "windowsVersion")
        #expect(try field { $0["dpi"] = 95 } == "dpi")
        #expect(try field { $0["dpi"] = 193 } == "dpi")
        #expect(try field { $0["overrides"] = ["riched20": "n,b"] } == "overrides.riched20")
        #expect(try field { $0["overrides"] = [#"..\x"#: "native"] } == "overrides")
        #expect(try field { $0["registry"] = [["key": #"HKCU\Software\A"#, "name": "a", "type": "dword", "value": "1"]] } == "registry.value")
        #expect(try field { $0["registry"] = [["key": #"HKCU\Software\A"#, "name": "a", "type": "dword", "value": -1]] } == "registry.value")
        #expect(try field { $0["registry"] = [["key": #"HKCU\Software\A"#, "name": "a", "type": "delete", "value": "x"]] } == "registry.value")
        #expect(try field { $0["match"] = [[String: String]()] } == "match")
        #expect(try field { $0["programs"] = ["main": [String]()] } == "programs.main")
        #expect(try field { $0["verify"] = [[String: String]]() } == "verify")
        #expect(try field {
            var installer = $0["installer"] as! [String: Any]
            installer["run"] = [[String]()]
            $0["installer"] = installer
        } == "installer.run")
        for key in ["size", "minutes"] {
            #expect(try field {
                var installer = $0["installer"] as! [String: Any]
                installer[key] = 0
                $0["installer"] = installer
            } == "installer.\(key)")
        }
    }

    // protects=rule 6: a command is an argument array whose program is the installer, msiexec or a program on
    // drive C: outside C:\windows, and no argument is a path outside Wine's drives or holds a control character;
    // fails_when=a shell line decodes as a command, or cmd, reg, regedit or start can be the program (a way
    // around rules 4 and 5); no_claim=what the installer itself does: it is the vendor's code, fixed by its hash.
    @Test func aShellLineIsNotACommand() throws {
        let error = try refusal {
            var installer = $0["installer"] as! [String: Any]
            installer["run"] = ["setup.exe /S && del x"]
            $0["installer"] = installer
        }
        guard case .malformed = error else { Issue.record("\(error)"); return }
        func run(_ commands: [[String]]) throws -> PilotError {
            try refusal {
                var installer = $0["installer"] as! [String: Any]
                installer["run"] = commands
                $0["installer"] = installer
            }
        }
        for program in ["cmd", "reg", "regedit", "start", #"C:\windows\system32\cmd.exe"#, #"c:/Windows/regedit.exe"#, #"Z:\Users\x\a.exe"#,
                        #"C:\odt\..\windows\system32\cmd.exe"#, "setup.exe"] {
            #expect(try run([[program, "/c", "x"]]) == .commandRefused(program))
        }
        #expect(try run([["{installer}", #"\\?\unix\Users\x\Library\LaunchAgents\a.plist"#]]) == .commandRefused(#"\\?\unix\Users\x\Library\LaunchAgents\a.plist"#))
        guard case .invalid("installer.run", _, _) = try run([["{installer}", "a\u{0}b"]]) else { Issue.record("a NUL in an argument was accepted"); return }
        #expect(String(describing: try run([["cmd"]])).contains("Rule 6"))
        _ = try Pilot.decode(try Self.data {
            var installer = $0["installer"] as! [String: Any]
            installer["run"] = [["{installer}", "/S"], ["msiexec", "/i", "{installer}", "/qn"], [#"C:\Program Files\Fixture\finish.exe"#]]
            $0["installer"] = installer
        })
    }

    // protects=a pilot matches a dropped file when all version strings of one alternative equal the file's,
    // whatever the case; fails_when=one agreeing field is enough, a missing string counts as equal, or a pilot
    // without "match" matches; no_claim=reading the strings out of a real installer.
    @Test func aDroppedFileMatchesByAllStringsOfOneAlternative() throws {
        var pilot = try Pilot.decode(try Self.data {
            $0["match"] = [["originalFilename": "FixtureSetup.exe", "companyName": "Fixture Corporation"], ["productName": "Fixture Suite"]]
        })
        var file = ProgramAnalysis(architecture: .x64, isGUI: true, imports: [])
        #expect(!pilot.matches(file))
        file.originalFilename = "fixturesetup.EXE"
        #expect(!pilot.matches(file))
        file.companyName = "Someone Else"
        #expect(!pilot.matches(file))
        file.companyName = "fixture corporation"
        #expect(pilot.matches(file))
        var suite = ProgramAnalysis(architecture: .x86, isGUI: true, imports: [])
        suite.productName = "FIXTURE SUITE"
        #expect(pilot.matches(suite))
        pilot.match = nil
        #expect(!pilot.matches(file))
    }

    // protects=bottle.json: a file without "pilot" loads with none, the record survives save and load as
    // {"id","revision"}, and new bottles are written as schema 2; fails_when=the record is lost, misnamed, or an
    // older file stops loading; no_claim=0.1.9 itself isn't run: its decoder skips keys it doesn't know
    // (HarborKitTests.toleratesUnknownAndMissingSettings covers that path, which this change leaves as it was).
    @Test func aBottleKeepsItsPilotRecord() throws {
        let store = BottleStore(directory: FileManager.default.temporaryDirectory.appending(path: "harbor-pilot-record-\(UUID().uuidString)"))
        defer { try? FileManager.default.removeItem(at: store.directory) }
        var bottle = try store.create(name: "Recorded")
        #expect(bottle.settings.pilot == nil && bottle.settings.schemaVersion == 2)
        #expect(try !String(contentsOf: bottle.settingsFile, encoding: .utf8).contains("pilot"))
        bottle.settings.pilot = PilotRecord(id: "fixture-app", revision: 3)
        try bottle.save()
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: bottle.settingsFile)) as? [String: Any])
        #expect((json["pilot"] as? [String: Any])?.count == 2 && (json["pilot"] as? [String: Any])?["id"] as? String == "fixture-app")
        #expect((json["pilot"] as? [String: Any])?["revision"] as? Int == 3 && json["schemaVersion"] as? Int == 2)
        #expect(try Bottle.load(from: bottle.root).settings.pilot == PilotRecord(id: "fixture-app", revision: 3))
        try Data(#"{"name":"Old","schemaVersion":1}"#.utf8).write(to: bottle.settingsFile)
        #expect(try Bottle.load(from: bottle.root).settings.pilot == nil)
        try Data(#"{"name":"Odd","pilot":"fixture-app"}"#.utf8).write(to: bottle.settingsFile)
        #expect(try Bottle.load(from: bottle.root).settings.pilot == nil)
    }

    // protects=what `reg query` prints is read as it is: the first key's values by name whatever the case, a
    // dword as its number, text with runs of spaces whole, subkeys left out (the text is Wine 26.3's own output,
    // copied on 2026-12-05); fails_when=a value is missed, cut or taken from a subkey;
    // no_claim=other Wine versions' wording; WindowsTests/pilot runs the real thing.
    @Test func regQueryOutputIsReadAsWinePrintsIt() {
        let output = "\r\nHKEY_CURRENT_USER\\Software\\Harbor Probe\r\n    Empty    REG_SZ    \r\n    Num    REG_DWORD    0x1\r\n"
            + "    Two Words    REG_SZ    a    b\r\n\r\nHKEY_CURRENT_USER\\Software\\Harbor Probe\\Sub\r\n    X    REG_SZ    y\r\n"
        let values = WineLauncher.registryValues(inQueryOutput: output)
        #expect(values == ["empty": .init(type: "REG_SZ", data: ""), "num": .init(type: "REG_DWORD", data: "0x1"),
                           "two words": .init(type: "REG_SZ", data: "a    b")])
        let dword = Pilot.RegistryValue(key: "k", name: "Num", type: .dword, value: .number(1))
        #expect(WineLauncher.holds(values["num"], dword))
        #expect(!WineLauncher.holds(.init(type: "REG_SZ", data: "0x1"), dword) && !WineLauncher.holds(.init(type: "REG_DWORD", data: "0x2"), dword))
        #expect(WineLauncher.holds(nil, Pilot.RegistryValue(key: "k", name: "Gone", type: .delete, value: nil)))
        #expect(!WineLauncher.holds(values["empty"], Pilot.RegistryValue(key: "k", name: "Empty", type: .delete, value: nil)))
    }
}
