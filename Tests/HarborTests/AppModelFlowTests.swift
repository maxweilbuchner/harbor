import CryptoKit
import Foundation
import Testing
@testable import Harbor
@testable import HarborKit

/// What the app model decides when a shortcut's link comes in and when a program is added, opened, removed or
/// ends (#85). The library, the Trash, the shortcuts and Wine are the fixture's.
@MainActor @Suite struct AppModelFlowTests {
    let fm = FileManager.default

    /// A "program" that runs until its file says how to end: the first one started reads `go1`, the next `go2`.
    static let waits = """
        if mkdir "$BIN/first" 2>/dev/null; then go="$BIN/go1"; else go="$BIN/go2"; fi
        n=0; while [ ! -s "$go" ] && [ -d "$BIN" ] && [ $n -lt 1200 ]; do sleep 0.05; n=$((n+1)); done
        exit "$(cat "$go" 2>/dev/null || echo 0)"
        """

    /// An "installer" that installs `C:\\Games\\Thing\\Thing.exe` once `go` is there.
    static let installsWhenTold = """
        touch "$BIN/started"
        n=0; while [ ! -f "$BIN/go" ] && [ -d "$BIN" ] && [ $n -lt 1200 ]; do sleep 0.05; n=$((n+1)); done
        [ -d "$BIN" ] || exit 0
        mkdir -p "$C/Games/Thing"; cp "$APP" "$C/Games/Thing/Thing.exe"
        """

    func end(_ go: String, with status: Int, in f: AppModelFixture) throws {
        try "\(status)\n".write(to: f.bin.appending(path: go), atomically: true, encoding: .utf8)
    }

    // MARK: Statistics (#50)

    /// A program that ends is counted and the record sent only after the user agreed; before, nothing leaves.
    @Test(.timeLimit(.minutes(1))) func programsAreCountedOnlyAfterAgreeing() async throws {
        let f = try AppModelFixture(start: "exit 0")
        defer { f.cleanUp() }
        _ = try f.bottle("Thing", programs: ["Thing"])
        let model = f.model()
        let item = try await f.item("Thing", in: model)
        #expect(model.sharesStatistics == nil && model.nextStatistics == nil)
        model.open(item)
        try await f.wait(for: "the first end") { f.calls().count == 1 && model.running.isEmpty }
        model.shareStatistics(false)
        model.open(item)
        try await f.wait(for: "the second end") { f.calls().count == 2 && model.running.isEmpty }
        #expect(model.nextStatistics == nil && f.sent().isEmpty)

        model.shareStatistics(true)
        model.open(item)
        try await f.wait(for: "the record") { f.sent().count == 1 }
        #expect(f.sent()[0].hasPrefix("statistics {") && f.sent()[0].contains(#""ran" : 1"#))
        #expect(!f.sent()[0].contains("Thing"))
        try await f.wait(for: "the counts to be taken off") { model.nextStatistics == nil }
    }

    // MARK: harbor://launch/<id>

    @Test(.timeLimit(.minutes(1))) func aShortcutsLinkOpensItsProgram() async throws {
        let f = try AppModelFixture(start: Self.waits)
        defer { f.cleanUp() }
        let made = try f.bottle("Suite", programs: ["Word", "Sheet"])
        let model = f.model()
        model.handle(AppShortcuts.launchURL(for: made.programs[1]))
        try await f.wait(for: "the start") { f.calls().count == 1 }
        #expect(f.calls().first?.hasPrefix("start /wait /unix /") == true)
        #expect(f.calls().first?.hasSuffix("/bottles/suite/prefix/drive_c/Games/Sheet.exe") == true)
        #expect(model.running == [made.programs[1].id] && model.status == nil)
    }

    /// A shortcut that outlived its program, and links that aren't a shortcut's: said, and nothing is started.
    @Test(.timeLimit(.minutes(1))) func aLinkToNoProgramOpensNothing() async throws {
        let f = try AppModelFixture(start: Self.waits)
        defer { f.cleanUp() }
        let id = try f.bottle("Thing", programs: ["Thing"]).programs[0].id.uuidString
        let model = f.model()
        // Not Harbor's kind of link at all: nothing happens, not even a line.
        model.handle(try #require(URL(string: "https://launch/\(id)")))
        for link in ["harbor://launch/\(UUID().uuidString)", "harbor://launch/not-an-id", "harbor://launch",
                     "harbor://open/\(id)", "harbor://launch/\(id)/twice"] {
            model.status = nil
            model.handle(try #require(URL(string: link)))
            try await f.wait(for: "the answer to \(link)") { model.status != nil }
            #expect(model.status == "That shortcut’s program isn’t in Harbor any more.", "\(link)")
        }
        #expect(model.running.isEmpty && f.calls().isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func aLinkWithoutWindowsSupportSaysWhatIsMissing() async throws {
        let f = try AppModelFixture()
        defer { f.cleanUp() }
        let program = try f.bottle("Thing", programs: ["Thing"]).programs[0]
        let model = f.model(wine: false)
        model.handle(AppShortcuts.launchURL(for: program))
        try await f.wait(for: "the answer") { model.status != nil }
        #expect(model.status == "Download Windows support to open Thing." && model.running.isEmpty)
    }

    // MARK: Adding

    /// The first add is still reading its file (the read is held here; a named pipe doesn't do it, reading one
    /// fails at once): a second one is refused, and Cancel then leaves nothing of the first.
    @Test(.timeLimit(.minutes(1))) func aSecondAddWhileTheFirstFileIsBeingReadIsRefused() async throws {
        let f = try AppModelFixture()
        defer { f.cleanUp() }
        let slow = try f.installer("Media/slow.exe")
        let other = try f.installer("Other/setup.exe")
        let read = DispatchSemaphore(value: 0)
        defer { read.signal() }      // a test that ends early doesn't leave the read waiting
        let model = f.model(suggestedName: { file in
            if file.lastPathComponent == "slow.exe" { read.wait() }
            return AddProgram.suggestedName(for: file)
        })
        let first = Task { await model.add(slow) }
        try await f.wait(for: "the first add") { model.addState != nil }

        await model.add(other)
        #expect(model.status == AppModel.oneAtATime)
        #expect(model.addState?.fileName == "slow.exe" && model.addState?.phase == .working(.analyzing))
        // The sheet goes at once; the add itself ends when the read does.
        model.cancelAdd()
        #expect(model.addState == nil)
        read.signal()
        await first.value
        #expect(model.addState == nil && model.pendingDuplicate == nil)
        #expect(f.store.list().isEmpty && f.trashed().isEmpty && f.calls().isEmpty)
    }

    /// A product that is in the library already is asked about, and installed a second time only on that answer.
    @Test(.timeLimit(.minutes(1))) func addingWhatIsInstalledAlreadyAsksFirst() async throws {
        let f = try AppModelFixture(start: #"mkdir -p "$C/Games/Thing"; cp "$APP" "$C/Games/Thing/Thing.exe""#)
        defer { f.cleanUp() }
        _ = try f.bottle("fixture app", programs: ["Old"])
        let model = f.model()
        let old = try await f.item("Old", in: model)
        let setup = try f.installer()
        await model.add(setup)
        let asked = try #require(model.pendingDuplicate)
        #expect(asked.file == setup && asked.existing == old && asked.name == "Fixture App")
        #expect(model.addState == nil && f.store.list().count == 1 && f.calls().isEmpty)

        // "Install Again".
        model.pendingDuplicate = nil
        await model.add(setup, allowDuplicate: true)
        #expect(model.pendingDuplicate == nil && model.addState == nil && model.status == "Added Fixture App")
        #expect(f.store.list().count == 2 && f.calls().count == 1)
        #expect(Set(model.library.map(\.program.windowsPath)) == [#"C:\Games\Old.exe"#, #"C:\Games\Thing\Thing.exe"#])
    }

    /// The installer runs and the model has heard of it: the sheet says so, and its buttons have the bottle
    /// (which the model learnt before).
    func installerRuns(in model: AppModel, _ f: AppModelFixture) async throws {
        try await f.wait(for: "the installer") {
            fm.fileExists(atPath: f.bin.appending(path: "started").path)
                && model.addState?.phase == .working(.runningInstaller(name: "Fixture App"))
        }
    }

    /// The sheet's Cancel while the installer runs: the installer is ended, and what it left goes to the Trash.
    @Test(.timeLimit(.minutes(1))) func cancellingAnAddKeepsNothingOfIt() async throws {
        let f = try AppModelFixture(start: Self.installsWhenTold, stop: #"touch "$BIN/go""#)
        defer { f.cleanUp() }
        let setup = try f.installer()
        let model = f.model()
        let add = Task { await model.add(setup) }
        try await installerRuns(in: model, f)
        model.cancelAdd()
        await add.value
        await model.reload().value
        #expect(model.addState == nil && model.status == nil && model.library.isEmpty)
        #expect(f.store.list().isEmpty && f.trashed().count == 1)
    }

    /// The sheet's Stop ends the installer the same way, but the add goes on: what was installed is added.
    @Test(.timeLimit(.minutes(1))) func stoppingAnAddKeepsWhatWasInstalled() async throws {
        let f = try AppModelFixture(start: Self.installsWhenTold, stop: #"touch "$BIN/go""#)
        defer { f.cleanUp() }
        let setup = try f.installer()
        let model = f.model()
        let add = Task { await model.add(setup) }
        try await installerRuns(in: model, f)
        model.stopAdd()
        await add.value
        #expect(model.addState == nil && model.status == "Added Fixture App")
        #expect(model.library.map(\.program.windowsPath) == [#"C:\Games\Thing\Thing.exe"#])
        #expect(f.store.list().count == 1 && f.trashed().isEmpty)
    }

    // MARK: Microsoft account

    /// Settings lists the bottles an account is signed in to, signing out takes one off the list, and a bottle
    /// that goes to the Trash doesn't leave its account behind in the Keychain (#97).
    @Test(.timeLimit(.minutes(1))) func anAccountIsListedSignedOutAndGoneWithItsBottle() async throws {
        let f = try AppModelFixture()
        defer { f.cleanUp() }
        let excel = try f.bottle("Excel", programs: ["Excel"]).bottle
        let word = try f.bottle("Word", programs: ["Word"]).bottle
        _ = try f.bottle("Other", programs: ["Other"])
        try f.signIn(excel, as: "anna%40example.com")
        try f.signIn(word, as: "ben%40example.com")
        let model = f.model()
        let item = try await f.item("Word", in: model)
        let accounts = f.base.appending(path: "accounts")

        await model.refreshMicrosoftAccounts().value
        #expect(model.microsoftAccounts.map(\.userName) == ["anna@example.com", "ben@example.com"])
        #expect(model.microsoftAccounts.map(\.bottle.settings.name) == ["Excel", "Word"])

        await model.signOut(try #require(model.microsoftAccounts.first)).value
        #expect(model.microsoftAccounts.map(\.userName) == ["ben@example.com"])
        #expect(try fm.contentsOfDirectory(atPath: accounts.path) == [word.root.lastPathComponent])

        model.remove(item)
        try await f.wait(for: "the bottle in the Trash") { f.trashed().count == 1 && (try? fm.contentsOfDirectory(atPath: accounts.path)) == [] }
    }

    // MARK: Removing

    @Test(.timeLimit(.minutes(1))) func removingABottlesOnlyProgramMovesTheBottleToTheTrash() async throws {
        let f = try AppModelFixture(stop: #"touch "$BIN/stopped""#)
        defer { f.cleanUp() }
        _ = try f.bottle("Solo", programs: ["Solo"])
        _ = try f.bottle("Other", programs: ["Other"])
        let model = f.model()
        let solo = try await f.item("Solo", in: model)
        await f.shortcutsSettled()
        #expect(Set(f.shortcuts.existing().keys) == Set(model.library.map(\.id)))
        #expect(model.removesBottle(solo))

        model.confirmRemoval(solo)
        model.remove(solo)
        // Out of the library at once, while its programs are being ended.
        #expect(model.pendingRemoval == nil && model.library.map(\.program.name) == ["Other"])
        // The removal ends with a look at the library, which is how a bottle made meanwhile gets into it.
        _ = try f.bottle("Late", programs: ["Late"])
        try await f.wait(for: "the library after the removal") { model.library.contains { $0.program.name == "Late" } }
        #expect(f.trashed().count == 1 && fm.fileExists(atPath: f.bin.appending(path: "stopped").path))
        await f.shortcutsSettled()
        #expect(f.store.list().map(\.settings.name) == ["Late", "Other"] && Set(model.library.map(\.program.name)) == ["Late", "Other"])
        #expect(Set(f.shortcuts.existing().keys) == Set(model.library.map(\.id)))
        #expect(model.status == nil)
    }

    @Test(.timeLimit(.minutes(1))) func removingOneOfABottlesProgramsLeavesTheBottle() async throws {
        let f = try AppModelFixture(stop: #"touch "$BIN/stopped""#)
        defer { f.cleanUp() }
        let suite = try f.bottle("Suite", programs: ["Word", "Sheet"]).bottle
        let model = f.model()
        let word = try await f.item("Word", in: model)
        #expect(!model.removesBottle(word))

        model.confirmRemoval(word)
        model.remove(word)
        #expect(model.pendingRemoval == nil && suite.programs().map(\.name) == ["Sheet"])
        await model.reload().value
        await f.shortcutsSettled()
        #expect(model.library.map(\.program.name) == ["Sheet"] && model.status == nil)
        #expect(Set(f.shortcuts.existing().keys) == Set(model.library.map(\.id)))
        // The bottle is where it was, and what runs in it goes on.
        #expect(f.store.list().map(\.settings.name) == ["Suite"] && f.trashed().isEmpty)
        #expect(!fm.fileExists(atPath: f.bin.appending(path: "stopped").path))
    }

    /// A list of programs with an entry Harbor can't read isn't written over: the program stays, and so does
    /// its shortcut.
    @Test(.timeLimit(.minutes(1))) func aProgramsFileThatCantBeReadWhollyIsNotWrittenTo() async throws {
        let f = try AppModelFixture()
        defer { f.cleanUp() }
        let suite = try f.bottle("Suite", programs: ["Word", "Sheet"]).bottle
        var entries = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: suite.programsFile)) as? [Any])
        entries.append(["name": 5])
        let damaged = try JSONSerialization.data(withJSONObject: entries)
        try damaged.write(to: suite.programsFile)
        let model = f.model()
        let word = try await f.item("Word", in: model)
        await f.shortcutsSettled()
        #expect(model.damaged.map(\.lastPathComponent) == ["suite"] && !model.removesBottle(word))

        model.remove(word)
        #expect(model.status?.hasPrefix("Couldn’t remove Word: ") == true && model.pendingRemoval == nil)
        #expect(try Data(contentsOf: suite.programsFile) == damaged)
        await model.reload().value
        await f.shortcutsSettled()
        #expect(Set(model.library.map(\.program.name)) == ["Word", "Sheet"])
        #expect(f.shortcuts.existing()[word.id] != nil && f.trashed().isEmpty)
    }

    /// One readable program beside an unreadable entry: the bottle is not treated as that program's alone, so
    /// removing it can't move what Harbor couldn't read to the Trash.
    @Test(.timeLimit(.minutes(1))) func theOnlyReadableProgramOfADamagedRecordDoesntTakeTheBottleAlong() async throws {
        let f = try AppModelFixture()
        defer { f.cleanUp() }
        let suite = try f.bottle("Suite", programs: ["Word"]).bottle
        var entries = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: suite.programsFile)) as? [Any])
        entries.append(["name": 5])
        let damaged = try JSONSerialization.data(withJSONObject: entries)
        try damaged.write(to: suite.programsFile)
        let model = f.model()
        let word = try await f.item("Word", in: model)
        await f.shortcutsSettled()
        #expect(!model.removesBottle(word))

        model.remove(word)
        #expect(model.status?.hasPrefix("Couldn’t remove Word: ") == true)
        #expect(try Data(contentsOf: suite.programsFile) == damaged && f.trashed().isEmpty)
    }

    // MARK: Opening

    func runtimeInstaller(_ f: AppModelFixture) throws -> RuntimeInstaller {
        // The list is a file that isn't there: looking for an update fails without asking the network.
        RuntimeInstaller(manifestURL: f.base.appending(path: "served/runtime.json"),
                         publicKey: try RuntimeSigning.publicKey(try RuntimeSigning.publicKey(forPrivate: RuntimeSigning.newPrivateKey())),
                         installedDirectory: f.base.appending(path: "installed"))
    }

    /// While a downloaded update is being switched to and proven, nothing is started or added; afterwards
    /// (here the new Wine doesn't start, and the previous support stays) programs open again.
    @Test(.timeLimit(.minutes(2))) func nothingStartsWhileWindowsSupportIsBeingSwitched() async throws {
        let f = try AppModelFixture()
        defer { f.cleanUp() }
        _ = try f.bottle("Thing", programs: ["Thing"])
        let installer = try runtimeInstaller(f)
        // The update: a Wine that takes its time to say that it doesn't work.
        let wine = installer.installedDirectory.appending(path: RuntimeInstaller.readyPrefix + "wine/bin/wine")
        try fm.createDirectory(at: wine.deletingLastPathComponent(), withIntermediateDirectories: true)
        try """
            #!/bin/sh
            touch '\(f.base.path)/proving'
            n=0; while [ ! -f '\(f.base.path)/proved' ] && [ -d '\(f.bin.path)' ] && [ $n -lt 1000 ]; do sleep 0.05; n=$((n+1)); done
            exit 1
            """.write(to: wine, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wine.path)
        try Data().write(to: installer.installedDirectory.appending(path: RuntimeInstaller.stagedMarker))
        let setup = try f.installer()
        let model = f.model(installer: installer)
        let thing = try await f.item("Thing", in: model)

        model.checkForRuntimeUpdate()
        try await f.wait(for: "the switch") { fm.fileExists(atPath: f.base.appending(path: "proving").path) }
        model.open(thing)
        #expect(model.status == "Windows support is being updated; try again in a moment." && model.running.isEmpty)
        model.status = nil
        await model.add(setup)
        #expect(model.status == "Windows support is being updated; try again in a moment." && model.addState == nil)

        try Data().write(to: f.base.appending(path: "proved"))
        try await f.wait(for: "the end of the switch") { if case .failed = model.runtimeUpdate { true } else { false } }
        #expect(f.store.list().count == 1 && f.calls().isEmpty)
        model.open(thing)
        #expect(model.running == [thing.id])
        try await f.wait(for: "the start") { f.calls().count == 1 }
    }

    /// Windows support older than this Harbor needs: the program isn't started, an update is looked for at
    /// once, and how that went replaces the first line.
    @Test(.timeLimit(.minutes(1))) func aProgramWaitsForWindowsSupportThatIsTooOld() async throws {
        let f = try AppModelFixture()
        defer { f.cleanUp() }
        _ = try f.bottle("Thing", programs: ["Thing"])
        let installer = try runtimeInstaller(f)
        try fm.createDirectory(at: installer.installedDirectory, withIntermediateDirectories: true)
        try Data("100\n".utf8).write(to: installer.installedDirectory.appending(path: RuntimeInstaller.sequenceFile))
        let model = f.model(installer: installer, minimum: 200)
        let thing = try await f.item("Thing", in: model)
        #expect(model.runtimeIsTooOld && model.runtimeUpdate == .idle)

        model.open(thing)
        #expect(model.status == "Updating Windows support first. Start Thing again when that’s done.")
        #expect(model.runtimeUpdate == .checking && model.running.isEmpty)
        try await f.wait(for: "the check") { !model.runtimeUpdate.isBusy }
        // Asked for, so its failure is told.
        #expect(model.status?.hasPrefix("Windows support couldn’t be updated: ") == true)
        #expect(model.running.isEmpty && f.calls().isEmpty)

        // The same installation under a Harbor that asks for no more than it is: started.
        let content = f.model(installer: installer, minimum: 100)
        content.open(try await f.item("Thing", in: content))
        #expect(content.running == [thing.id] && content.status == nil)
        try await f.wait(for: "the start") { f.calls().count == 1 }
    }

    // MARK: How a program ended

    /// Something the model reports for certain, and after the exits before it: once its alert is up, a line
    /// about one of those would be up too.
    func aLaterCrash(of item: LibraryItem, isReportedBy model: AppModel, _ f: AppModelFixture) async throws {
        let log = f.base.appending(path: "crash.log")
        try "wine: Unhandled page fault on read access to 0000000000000000 at address 000000014000149C (thread 00e0), starting debugger...\n"
            .write(to: log, atomically: true, encoding: .utf8)
        model.explainFailure(of: item, exit: WineExit(status: 5, duration: 1, log: log))
        try await f.wait(for: "the alert") { model.failure != nil }
        #expect(model.failure?.item == item)
    }

    @Test(.timeLimit(.minutes(1))) func aProgramThatEndsRightAfterStartingIsReported() async throws {
        let f = try AppModelFixture(start: "exit 3")
        defer { f.cleanUp() }
        _ = try f.bottle("Thing", programs: ["Thing"])
        let model = f.model()
        model.open(try await f.item("Thing", in: model))
        try await f.wait(for: "its end") { model.status != nil }
        #expect(model.status == "Thing quit unexpectedly (3)" && model.running.isEmpty && model.failure == nil)
    }

    /// The same exit code minutes after the start is an ordinary quit; right after it, or a kill, is told.
    @Test(.timeLimit(.minutes(1))) func anExitLongAfterTheStartIsNotReported() async throws {
        let f = try AppModelFixture()
        defer { f.cleanUp() }
        _ = try f.bottle("Suite", programs: ["Word", "Sheet"])
        let model = f.model()
        let word = try await f.item("Word", in: model), sheet = try await f.item("Sheet", in: model)
        model.explainFailure(of: word, exit: WineExit(status: 3, duration: 300))
        model.explainFailure(of: word, exit: WineExit(status: 9, signalled: true, duration: 300))
        try await aLaterCrash(of: sheet, isReportedBy: model, f)
        #expect(model.status == nil)

        model.explainFailure(of: word, exit: WineExit(status: 3, duration: 1))
        try await f.wait(for: "the line") { model.status != nil }
        #expect(model.status == "Word quit unexpectedly (3)")
        model.explainFailure(of: word, exit: WineExit(status: 9, signalled: true, duration: 1))
        try await f.wait(for: "the next line") { model.status != "Word quit unexpectedly (3)" }
        #expect(model.status == "Word was stopped unexpectedly")
    }

    /// Quit from its tile: the program ends with the code that is reported in the test above, and nothing is said.
    @Test(.timeLimit(.minutes(1))) func aProgramHarborQuitItselfIsNotReported() async throws {
        let f = try AppModelFixture(start: Self.waits, stop: #"echo 3 > "$BIN/go1""#)
        defer { f.cleanUp() }
        _ = try f.bottle("Thing", programs: ["Thing"])
        _ = try f.bottle("Other", programs: ["Other"])
        let model = f.model()
        let thing = try await f.item("Thing", in: model), other = try await f.item("Other", in: model)
        model.open(thing)
        try await f.wait(for: "the start") { f.calls().count == 1 }
        #expect(model.isRunning(thing) && !model.isRunning(other))
        model.quit(thing)
        try await f.wait(for: "its end") { model.running.isEmpty }
        try await aLaterCrash(of: other, isReportedBy: model, f)
        #expect(model.status == nil)
    }

    /// Opened twice, a program is running until the second of them has ended.
    @Test(.timeLimit(.minutes(1))) func aProgramOpenedTwiceRunsUntilBothHaveEnded() async throws {
        let f = try AppModelFixture(start: Self.waits)
        defer { f.cleanUp() }
        _ = try f.bottle("Thing", programs: ["Thing"])
        let model = f.model()
        let thing = try await f.item("Thing", in: model)
        model.open(thing)
        model.open(thing)
        try await f.wait(for: "both starts") { f.calls().count == 2 }
        #expect(model.running == [thing.id])
        // The first one's end is seen by what is said about it.
        try end("go1", with: 3, in: f)
        try await f.wait(for: "the first end") { model.status != nil }
        #expect(model.status == "Thing quit unexpectedly (3)" && model.running == [thing.id])
        try end("go2", with: 0, in: f)
        try await f.wait(for: "the second end") { model.running.isEmpty }
    }

    // MARK: Pilots (#110)

    /// The pilot of the bottles below, as the list holds it.
    func pilot(revision: Int, registry: [[String: Any]] = [], files: [[String: Any]] = []) -> [String: Any] {
        ["format": 1, "id": "thing", "name": "Thing", "revision": revision, "registry": registry, "files": files,
         "programs": ["main": [#"Games\Thing.exe"#]], "verify": [["file": "Games/Thing.exe"]]]
    }

    /// A bottle with one program, recorded as set up by revision 1 of that pilot.
    func pilotedBottle(_ f: AppModelFixture) throws -> Bottle {
        var bottle = try f.bottle("Thing", programs: ["Thing"]).bottle
        bottle.settings.pilot = PilotRecord(id: "thing", revision: 1)
        try bottle.save()
        return bottle
    }

    // protects=when the list carries a higher revision of a bottle's pilot, starting its program first applies
    // what the revision adds and records it, then starts the program; the next start touches the registry not
    // at all; fails_when=the program starts on the old setup, never starts, or every start pays the check's
    // Wine starts; no_claim=the fixture's script stands in for Wine and its registry, a signed file for the list.
    @Test(.timeLimit(.minutes(1))) func aNewerRevisionOfTheSetupIsAppliedBeforeTheProgramStarts() async throws {
        let f = try AppModelFixture()
        defer { f.cleanUp() }
        let bottle = try pilotedBottle(f)
        let added: [String: Any] = ["key": #"HKCU\Software\Thing"#, "name": "Added", "type": "string", "value": "yes"]
        let model = f.model(pilots: try await f.pilotFeed([pilot(revision: 2, registry: [added])]))
        let thing = try await f.item("Thing", in: model)
        model.open(thing)
        #expect(model.status == "Updating the setup of Thing before Thing starts…" && f.calls().isEmpty)
        model.open(thing)                                    // a second click meanwhile starts nothing more
        try await f.wait(for: "the start") { f.calls().count == 1 }
        #expect(f.registryCalls().contains(#"reg add HKCU\Software\Thing /v Added /t REG_SZ /d yes /f"#))
        #expect(try Bottle.load(from: bottle.root).settings.pilot == PilotRecord(id: "thing", revision: 2))
        #expect(model.status == nil)
        try await f.wait(for: "its end") { model.running.isEmpty }
        let before = f.registryCalls().count
        model.open(thing)
        try await f.wait(for: "the second start") { f.calls().count == 2 }
        #expect(f.registryCalls().count == before)
    }

    // protects=a setup that can't be refreshed is said in the status line, with the bottle's name and the
    // reason, and the program starts all the same; fails_when=the failure is silent, or keeps the program from
    // starting; no_claim=the failing step is a file whose folder is a link out of drive C:, one failure of many.
    @Test(.timeLimit(.minutes(1))) func aSetupThatCantBeRefreshedIsSaidAndTheProgramStarts() async throws {
        let f = try AppModelFixture()
        defer { f.cleanUp() }
        let bottle = try pilotedBottle(f)
        try fm.createSymbolicLink(at: bottle.driveC.appending(path: "Out"), withDestinationURL: f.base)
        let model = f.model(pilots: try await f.pilotFeed([pilot(revision: 2, files: [["path": "Out/a.txt", "text": "x"]])]))
        model.open(try await f.item("Thing", in: model))
        try await f.wait(for: "the start") { f.calls().count == 1 }
        #expect(model.status == "Couldn’t refresh the setup of Thing: Out/a.txt leads out of drive C:.")
        #expect(!fm.fileExists(atPath: f.base.appending(path: "a.txt").path))
        #expect(try Bottle.load(from: bottle.root).settings.pilot?.revision == 1)
    }

    // protects=a bottle that is running is never refreshed: its program is started (a second window) without a
    // single registry command, and the record stays; fails_when=the setup is changed under a running program;
    // no_claim=a process holding the lock Wine's server would hold stands in for a running bottle.
    @Test(.timeLimit(.minutes(1))) func aRunningBottlesSetupIsLeftAlone() async throws {
        let f = try AppModelFixture()
        defer { f.cleanUp() }
        let bottle = try pilotedBottle(f)
        // What `Bottle.isRunning` looks for: a write lock on the server folder's `lock`, held by another process.
        var info = stat()
        try #require(stat(bottle.prefix.path, &info) == 0)
        let folder = URL(filePath: "/tmp/.wine-\(getuid())/server-\(String(UInt64(bitPattern: Int64(info.st_dev)), radix: 16))-\(String(info.st_ino, radix: 16))")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let holder = Process()
        holder.executableURL = URL(filePath: "/usr/bin/python3")
        holder.arguments = ["-c", "import fcntl, sys\nf = open(sys.argv[1], 'w')\nfcntl.lockf(f, fcntl.LOCK_EX)\nprint('held', flush=True)\nsys.stdin.read()", folder.appending(path: "lock").path]
        let (input, output) = (Pipe(), Pipe())
        holder.standardInput = input
        holder.standardOutput = output
        try holder.run()
        defer { try? input.fileHandleForWriting.close(); holder.waitUntilExit() }
        try #require(String(decoding: output.fileHandleForReading.availableData, as: UTF8.self).hasPrefix("held"))
        try #require(bottle.isRunning())
        let added: [String: Any] = ["key": #"HKCU\Software\Thing"#, "name": "Added", "type": "string", "value": "yes"]
        let model = f.model(pilots: try await f.pilotFeed([pilot(revision: 2, registry: [added])]))
        model.open(try await f.item("Thing", in: model))
        try await f.wait(for: "the start") { f.calls().count == 1 }
        #expect(f.registryCalls().isEmpty)
        #expect(try Bottle.load(from: bottle.root).settings.pilot?.revision == 1)
    }

    // MARK: Pilots in the add flow (#109)

    /// What the installer of the tests below leaves: the program the pilot above wants, and another.
    static let installsThing = #"cp "$APP" "$C/Games/Thing.exe"; cp "$APP" "$C/Games/Extra.exe""#
    static let makesGames = #"mkdir -p "$C/Games"; "#

    /// The pilot above, knowing the fixture's installer (its product is "Fixture App"), with `more` keys.
    func knowingPilot(_ more: [String: Any] = [:]) -> [String: Any] {
        pilot(revision: 1).merging(["match": [["productName": "Fixture App"]]]) { $1 }.merging(more) { $1 }
    }

    /// The pilot above with an installer of its own, which is in the fixture's downloads already (no test
    /// reaches the address).
    func listedPilot(_ f: AppModelFixture, _ more: [String: Any] = [:]) throws -> [String: Any] {
        let bytes = Data("the installer".utf8), sha = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        try fm.createDirectory(at: f.base.appending(path: "downloads"), withIntermediateDirectories: true)
        try bytes.write(to: f.base.appending(path: "downloads/\(sha)-thing-setup.exe"))
        let download: [String: Any] = ["url": "https://example.invalid/thing-setup.exe", "sha256": sha, "size": bytes.count, "saveAs": "Setup/thing-setup.exe"]
        return pilot(revision: 1).merging(["listed": true, "installer": ["download": download]]) { $1 }.merging(more) { $1 }
    }

    // protects=a dropped installer whose pilot has a note turns the sheet into the question before a bottle
    // exists or Wine has started; Cancel leaves no bottle, nothing in the Trash and no line; Set Up gives one
    // bottle with the pilot's main program as its only entry and the pilot's record;
    // fails_when=something is made before the answer, Cancel leaves a bottle, or the general way runs (both
    // programs the installer left would be entries); no_claim=the fixture's script stands in for Wine and the
    // installer, a signed file for the list; the sheet's look is the screenshot's.
    @Test(.timeLimit(.minutes(1))) func aPilotsNoteIsAskedBeforeAnythingIsMade() async throws {
        let f = try AppModelFixture(start: Self.makesGames + Self.installsThing)
        defer { f.cleanUp() }
        let model = f.model(pilots: try await f.pilotFeed([knowingPilot(["matchNote": "Sign in when Thing asks."])]))
        let setup = try f.installer()
        let question = AppModel.AddState.Phase.confirm(name: "Thing", note: "Sign in when Thing asks.")
        let first = Task { await model.add(setup) }
        try await f.wait(for: "the question") { model.addState?.phase == question }
        #expect(f.store.list().isEmpty && f.calls().isEmpty)
        model.cancelAdd()
        await first.value
        #expect(model.addState == nil && model.status == nil)
        #expect(f.store.list().isEmpty && f.trashed().isEmpty && f.calls().isEmpty)

        let second = Task { await model.add(setup) }
        try await f.wait(for: "the question again") { model.addState?.phase == question }
        model.answerPilot(setUp: true)
        await second.value
        #expect(model.addState == nil && model.status == "Added Thing")
        #expect(model.library.map(\.program.windowsPath) == [#"C:\Games\Thing.exe"#])
        #expect(f.store.list().map(\.settings.pilot) == [PilotRecord(id: "thing", revision: 1)] && f.calls().count == 1)
    }

    // protects=with a list whose pilots don't know the dropped installer, the add goes the general way:
    // the product's name, every program the installer left, no question and no record of a pilot;
    // fails_when=having a list changes what an unknown file becomes; no_claim=as above.
    @Test(.timeLimit(.minutes(1))) func aFileNoPilotKnowsIsAddedAsBeforeWithAList() async throws {
        let f = try AppModelFixture(start: Self.makesGames + Self.installsThing)
        defer { f.cleanUp() }
        let other = pilot(revision: 1).merging(["match": [["productName": "Something Else"]], "matchNote": "Never asked."]) { $1 }
        let model = f.model(pilots: try await f.pilotFeed([other]))
        await model.add(try f.installer())
        #expect(model.addState == nil && model.status == "Added 2 programs")
        #expect(f.store.list().map(\.settings.name) == ["Fixture App"] && f.store.list().map(\.settings.pilot) == [nil])
    }

    // protects=a pilot with its own installer is in the menu's list and, chosen, sets the program up with no
    // file from the user: its installer is started from where the pilot saves it; chosen again, it opens what
    // is there instead of a second copy; fails_when=the item is missing, a file is asked for, or a second
    // bottle is made; no_claim=the installer is in the downloads folder beforehand, so no download happens;
    // the menu's own look is the screenshot's.
    @Test(.timeLimit(.minutes(1))) func aListedPilotIsOfferedAndSetsUpWithoutAFile() async throws {
        let f = try AppModelFixture(start: Self.makesGames + Self.installsThing)
        defer { f.cleanUp() }
        let other = knowingPilot(["id": "zeta", "name": "Zeta"])
        let model = f.model(pilots: try await f.pilotFeed([other, try listedPilot(f)]))
        #expect(model.listedPilots.map(\.name) == ["Thing"])
        await model.add(model.listedPilots[0])
        #expect(model.addState == nil && model.status == "Added Thing")
        #expect(f.calls() == [#"C:\Setup\thing-setup.exe"#])
        #expect(model.library.map(\.program.windowsPath) == [#"C:\Games\Thing.exe"#])
        #expect(f.store.list().map(\.settings.pilot) == [PilotRecord(id: "thing", revision: 1)])

        await model.add(model.listedPilots[0])
        try await f.wait(for: "the start") { f.calls().count == 2 }
        #expect(f.store.list().count == 1 && model.addState == nil)
    }

    // protects=while a pilot's own installer runs, the add is a tile in the library and no sheet (the sheet
    // comes and goes on request, and a failure stays on the tile until its sheet is asked for; a failed add
    // has no tile to go back to); the step carries the pilot's size and minutes, the
    // bar follows what the installer has written, and the end is said outside the window once: "ready" after
    // a success, the reason after a failure; an add whose installer the user clicks through says nothing
    // outside; fails_when=the sheet covers the window during the install, a failure is lost with the tile, the
    // step loses the numbers, the bar stays empty while the environment grows, the
    // Dock bar is left behind, or the end is said twice, for a cancelled add or for an add nobody waited for; no_claim=the Dock
    // icon, the notification and staying awake are macOS's and seen by hand; the script stands in for the
    // installer; the test writes 2 MB into the environment against a stated 4 MB.
    @Test(.timeLimit(.minutes(1))) func aPilotsInstallShowsHowFarItIsAndSaysWhenItEnded() async throws {
        let f = try AppModelFixture(start: #"mkdir -p "$C/Games"; while [ ! -e "$C/go" ]; do sleep 0.05; done; "# + Self.installsThing)
        defer { f.cleanUp() }
        let installer: [String: Any] = (try listedPilot(f)["installer"] as! [String: Any])
            .merging(["run": [["{installer}"]], "size": 4_194_304, "minutes": 40]) { $1 }
        let model = f.model(pilots: try await f.pilotFeed([try listedPilot(f, ["installer": installer])]))
        var said: [String] = [], bars: [Double?] = []
        model.presence = InstallPresence(started: { said.append("started") }, progress: { bars.append($0) },
                                         ended: { title, body in said.append("\(title)|\(body)") })
        model.installPollInterval = .milliseconds(100)
        let add = Task { await model.add(model.listedPilots[0]) }
        // The empty bar at once, then a first measurement: only what is written after it counts.
        try await f.wait(for: "the first measurement") { bars.count >= 2 }
        #expect(bars.allSatisfy { $0 == 0 })
        #expect(model.addState?.phase == .working(.installing(name: "Thing", size: 4_194_304, minutes: 40)))
        let driveC = try #require(f.store.list().first).driveC
        try Data(count: 2_097_152).write(to: driveC.appending(path: "Games/data"))
        try await f.wait(for: "the bar") { (model.addState?.installed ?? 0) > 0.3 }
        #expect((model.addState?.installed ?? 1) <= InstallProgress.most)
        // The install is a tile, not a sheet: the window is free. The sheet comes for a closer look and goes again.
        #expect(model.addSheet == nil && model.installTile?.fileName == "Thing" && model.installingName == "Thing")
        model.showAddAsTile(false)
        #expect(model.addSheet != nil && model.installTile == nil && model.installingName == "Thing")
        model.showAddAsTile(true)
        #expect(model.addSheet == nil && model.installTile != nil)
        // The window is free, but a second add still waits its turn.
        await model.add(model.listedPilots[0])
        #expect(model.status == AppModel.oneAtATime && model.installTile != nil)
        try Data().write(to: driveC.appending(path: "go"))
        await add.value
        #expect(model.addState == nil && model.status == "Added Thing")
        #expect(said == ["started", "Thing Is Ready|It is in Harbor’s library now."])
        #expect(bars.last == .some(nil) && bars.contains { ($0 ?? 0) > 0.3 })

        // A failure after the installer ran is said too; an installer with a window of its own is not.
        let fails = try AppModelFixture(start: "exit 3")
        defer { fails.cleanUp() }
        let failing = fails.model(pilots: try await fails.pilotFeed([try listedPilot(fails, ["installer": (try listedPilot(fails)["installer"] as! [String: Any]).merging(["run": [["{installer}"]]]) { $1 }])]))
        said = []
        failing.presence = model.presence
        await failing.add(failing.listedPilots[0])
        #expect(said.count == 2 && said[1].hasPrefix("Couldn’t Add Thing|"))
        // The failure stays on the tile until someone looks: the sheet with the reason, which OK takes away.
        #expect(failing.addSheet == nil && failing.installingName == nil)
        guard case .failed = failing.installTile?.phase else { Issue.record("no failed tile: \(String(describing: failing.addState))"); return }
        #expect(failing.status == "Couldn’t add Thing")
        failing.showAddAsTile(false)
        guard case .failed = failing.addSheet?.phase else { Issue.record("no sheet with the reason"); return }
        #expect(failing.installTile == nil)
        failing.showAddAsTile(true)
        #expect(failing.addSheet != nil)
        failing.dismissFailedAdd()
        #expect(failing.addState == nil && failing.status == nil)
        // Cancelled while installing: the Dock bar goes and nothing is said.
        let waits = try AppModelFixture(start: Self.installsWhenTold, stop: #"touch "$BIN/go""#)
        defer { waits.cleanUp() }
        let cancelled = waits.model(pilots: try await waits.pilotFeed([try listedPilot(waits, ["installer": installer])]))
        said = []; bars = []
        cancelled.presence = model.presence
        let cancelledAdd = Task { await cancelled.add(cancelled.listedPilots[0]) }
        try await waits.wait(for: "the installer") { said == ["started"] }
        try await waits.wait(for: "the tile") { cancelled.installTile != nil }
        cancelled.cancelAdd()
        #expect(cancelled.installTile?.cancelling == true)
        await cancelledAdd.value
        #expect(cancelled.addState == nil && said == ["started"] && bars.last == .some(nil))
        let own = try AppModelFixture(start: Self.makesGames + Self.installsThing)
        defer { own.cleanUp() }
        let clicked = own.model(pilots: try await own.pilotFeed([try listedPilot(own)]))
        said = []
        clicked.presence = model.presence
        await clicked.add(clicked.listedPilots[0])
        #expect(clicked.status == "Added Thing" && said.isEmpty && clicked.installingName == nil)
    }

    // protects=without a list, and with a list whose pilots bring no installer, the menu offers no program
    // beyond its fixed items; several listed ones come by name; fails_when=a pilot that needs the user's file
    // gets an item, or the order follows the list; no_claim=the three fixed items are the view's own, seen in
    // the screenshot.
    @Test(.timeLimit(.minutes(1))) func onlyPilotsWithTheirOwnInstallerAreOffered() async throws {
        let f = try AppModelFixture()
        defer { f.cleanUp() }
        #expect(f.model().listedPilots.isEmpty)
        #expect(f.model(pilots: try await f.pilotFeed([knowingPilot()])).listedPilots.isEmpty)
        let list = [try listedPilot(f, ["id": "word", "name": "word"]), knowingPilot(), try listedPilot(f, ["id": "excel", "name": "Excel"])]
        #expect(f.model(pilots: try await f.pilotFeed(list, sequence: 2)).listedPilots.map(\.name) == ["Excel", "word"])
    }

    // protects=a pilot that needs newer Windows support than is installed is still offered, and choosing it,
    // or dropping the file it knows, ends with the sentence that says so and makes nothing;
    // fails_when=the pilot is applied all the same, the item is hidden, or the file goes the general way;
    // no_claim=the fixture has no recorded Windows support, which is older than any; a newer Harbor
    // (requires.appBuild) is AddProgramInstallTests'.
    @Test(.timeLimit(.minutes(1))) func aPilotThatNeedsNewerWindowsSupportSaysSoAndMakesNothing() async throws {
        let f = try AppModelFixture(start: Self.makesGames + Self.installsThing)
        defer { f.cleanUp() }
        let needs: [String: Any] = ["requires": ["runtime": 99], "match": [["productName": "Fixture App"]]]
        let model = f.model(pilots: try await f.pilotFeed([try listedPilot(f, needs)]))
        let sentence = AppModel.AddState.Phase.failed("Thing needs newer Windows support. Check for updates in Settings.")
        #expect(model.listedPilots.count == 1)
        await model.add(model.listedPilots[0])
        #expect(model.addState?.phase == sentence && model.addState?.fileName == "Thing")
        model.addState = nil
        await model.add(try f.installer())
        #expect(model.addState?.phase == sentence)
        #expect(f.store.list().isEmpty && f.trashed().isEmpty && f.calls().isEmpty)
    }

    // protects=when the installer leaves out the file a pilot promises, the sheet says which file is missing
    // and the library gets nothing (the bottle is in the Trash); fails_when=the half-set-up program is listed,
    // or the add ends without a word; no_claim=the script's installer stands in for one that fails quietly.
    @Test(.timeLimit(.minutes(1))) func aPilotWhoseInstallerLeavesOutThePromisedFileAddsNothing() async throws {
        let f = try AppModelFixture(start: Self.makesGames + #"cp "$APP" "$C/Games/Extra.exe""#)
        defer { f.cleanUp() }
        let model = f.model(pilots: try await f.pilotFeed([knowingPilot()]))
        await model.add(try f.installer())
        #expect(model.addState?.phase == .failed("The installer finished, but Games/Thing.exe is missing."))
        #expect(model.library.isEmpty && f.store.list().isEmpty && f.trashed().count == 1)
    }
}
