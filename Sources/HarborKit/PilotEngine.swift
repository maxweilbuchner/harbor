import Foundation

/// Applying a pilot (`Pilot`) to a bottle. Its state steps (Windows version, components, DLL overrides, registry
/// values, text files) are each checked and put back on their own, any number of times; its installer runs once.
///
/// Nothing here asks whether the pilot keeps the format's rules: that is `Pilot.decode`'s, and every pilot
/// from outside comes through it.
extension WineLauncher {
    /// A registry value as `reg query` prints it.
    struct RegistryData: Equatable {
        var type: String
        var data: String
    }

    /// The values of the first key in `reg query <key>` output, by lower-cased name:
    /// `    <name>    <type>    <data>` under the key's own line. Subkeys follow as lines of their own.
    static func registryValues(inQueryOutput text: String) -> [String: RegistryData] {
        var values: [String: RegistryData] = [:]
        var keys = 0
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            if line.hasPrefix("HKEY_") {
                keys += 1
                if keys > 1 { break }
            }
            guard keys == 1, line.hasPrefix("    ") else { continue }
            let parts = line.dropFirst(4).components(separatedBy: "    ")
            guard parts.count >= 2 else { continue }
            values[parts[0].lowercased()] = RegistryData(type: parts[1], data: parts.dropFirst(2).joined(separator: "    "))
        }
        return values
    }

    /// What `key` holds in the bottle; nothing when the key isn't there (`reg query` then ends with status 1).
    func registryValues(of key: String, in bottle: Bottle) async throws -> [String: RegistryData] {
        let listing = FileManager.default.temporaryDirectory.appending(path: "harbor-reg-\(UUID().uuidString).txt")
        FileManager.default.createFile(atPath: listing.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: listing) }
        do {
            try await execute(bottle, arguments: ["reg", "query", key], label: "pilot", output: try FileHandle(forWritingTo: listing))
        } catch is WineExitError {
            return [:]
        }
        return Self.registryValues(inQueryOutput: String(decoding: (try? Data(contentsOf: listing)) ?? Data(), as: UTF8.self))
    }

    static let overridesKey = #"HKCU\Software\Wine\DllOverrides"#

    /// Whether what the registry holds is what the pilot's value asks for.
    static func holds(_ found: RegistryData?, _ wanted: Pilot.RegistryValue) -> Bool {
        switch (wanted.type, wanted.value) {
        case (.delete, _): found == nil
        case (.string, .text(let text)): found == RegistryData(type: "REG_SZ", data: text)
        case (.dword, .number(let number)):
            found?.type == "REG_DWORD" && found.flatMap { UInt32($0.data.dropFirst($0.data.hasPrefix("0x") ? 2 : 0), radix: 16) } == UInt32(exactly: number)
        default: false
        }
    }

    /// The state steps of `pilot` that `bottle` doesn't fulfil right now, in the order they'd be applied.
    public func unmetSteps(of pilot: Pilot, in bottle: Bottle) async throws -> [Pilot.Step] {
        var keys: [String: [String: RegistryData]] = [:]
        func value(_ name: String, of key: String) async throws -> RegistryData? {
            if keys[key.lowercased()] == nil { keys[key.lowercased()] = try await registryValues(of: key, in: bottle) }
            return keys[key.lowercased()]?[name.lowercased()]
        }
        var unmet: [Pilot.Step] = []
        for step in pilot.steps {
            let met: Bool
            switch step {
            case .windowsVersion(let version):
                let presented = try await value("Version", of: #"HKCU\Software\Wine"#)
                met = bottle.settings.windowsVersion.rawValue == version && presented == RegistryData(type: "REG_SZ", data: version)
            case .dpi(let dpi):
                met = bottle.settings.dpi == dpi       // the registry's part follows the display: `applyDPI`
            case .component(let id):
                met = Recipe.named(id)?.isInstalled(in: bottle) ?? false
            case .override(let dll, let word):
                let found = try await value(dll, of: Self.overridesKey)
                met = found == Pilot.overrideData[word].map { RegistryData(type: "REG_SZ", data: $0) }
            case .registry(let wanted):
                let found = try await value(wanted.name, of: wanted.key)
                met = Self.holds(found, wanted)
            case .file(let file):
                met = (try? Data(contentsOf: try bottle.location(belowDriveC: file.path))) == Data(file.text.utf8)
            }
            if !met { unmet.append(step) }
        }
        return unmet
    }

    /// Brings `bottle` to the state `pilot` describes, touching only the steps that aren't met. Returns those.
    /// A changed Windows version is saved in the bottle's settings too, hence `inout`.
    @discardableResult
    public func applyState(of pilot: Pilot, in bottle: inout Bottle,
                           cache: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "Harbor/Recipes"),
                           progress: @Sendable (AddProgram.Step) -> Void = { _ in }) async throws -> [Pilot.Step] {
        let unmet = try await unmetSteps(of: pilot, in: bottle)
        guard !unmet.isEmpty else { return [] }
        // One log for all of it: a log per setting would push the programs' own out of the 20 a bottle keeps.
        let log = try bottle.newLog(label: "pilot")
        defer { try? log.handle.close() }
        func reg(_ arguments: [String]) async throws {
            try await execute(bottle, arguments: ["reg"] + arguments, label: "pilot", output: log.handle)
        }
        for step in unmet {
            try Task.checkCancellation()
            switch step {
            case .windowsVersion(let version):
                guard let known = WindowsVersion(rawValue: version) else { throw PilotError.invalid(field: "windowsVersion", value: version, why: "unknown") }
                bottle.settings.windowsVersion = known
                try bottle.save()
                try await reg(["add", #"HKCU\Software\Wine"#, "/v", "Version", "/d", version, "/f"])
            case .dpi(let dpi):
                bottle.settings.dpi = dpi
                try bottle.save()
                // The launch after this one writes the file itself (`applyDPI`), which it can't under the session
                // these commands leave behind for a moment: here, through Windows.
                try await reg(["add", #"HKCU\Software\Wine\Mac Driver"#, "/v", "RetinaMode", "/d", "y", "/f"])
                try await reg(["add", #"HKCU\Control Panel\Desktop"#, "/v", "LogPixels", "/t", "REG_DWORD", "/d", String(displayDPI(for: dpi)), "/f"])
            case .component(let id):
                guard let recipe = Recipe.named(id) else { throw PilotError.unknownComponent(id) }
                progress(.installingComponent(name: recipe.name))
                try await install(recipe, in: bottle, cache: cache)
            case .override(let dll, let word):
                try await reg(["add", Self.overridesKey, "/v", dll, "/d", Pilot.overrideData[word] ?? word, "/f"])
            case .registry(let wanted):
                switch (wanted.type, wanted.value) {
                case (.string, .text(let text)): try await reg(["add", wanted.key, "/v", wanted.name, "/t", "REG_SZ", "/d", text, "/f"])
                case (.dword, .number(let number)): try await reg(["add", wanted.key, "/v", wanted.name, "/t", "REG_DWORD", "/d", String(number), "/f"])
                case (.delete, _): try await reg(["delete", wanted.key, "/v", wanted.name, "/f"])
                default: throw PilotError.invalid(field: "registry.value", value: "\(wanted.key)\\\(wanted.name)", why: "doesn't fit its type")
                }
            case .file(let file):
                let target = try bottle.location(belowDriveC: file.path)
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(file.text.utf8).write(to: target, options: .atomic)
            }
        }
        return unmet
    }

    /// Puts back what the bottle's pilot describes, after something may have changed it (Wine updated the
    /// prefix) or the pilot itself changed (a higher revision in `pilots`, the verified list): applies the
    /// unmet state steps and records the listed revision. The installer never runs here. Returns false, having
    /// done nothing, for a bottle set up without a pilot or by one the list doesn't hold (any more).
    /// Not for a bottle that is running: the callers look first.
    @discardableResult
    public func restorePilot(_ bottle: Bottle, from pilots: [Pilot]) async throws -> Bool {
        // The settings as they are now: the caller's copy may be from before the user changed something.
        var bottle = (try? Bottle.load(from: bottle.root)) ?? bottle
        guard let record = bottle.settings.pilot, let pilot = pilots.first(where: { $0.id == record.id }) else { return false }
        try await applyState(of: pilot, in: &bottle)
        if pilot.revision > record.revision {
            // Into the settings as they are by now: applying may have taken minutes (a component's download).
            bottle = (try? Bottle.load(from: bottle.root)) ?? bottle
            bottle.settings.pilot = PilotRecord(id: pilot.id, revision: pilot.revision)
            try bottle.save()
        }
        return true
    }

    /// Runs the pilot's installer in `bottle` and waits until all it started has ended: the pilot's download
    /// (fetched into `cache`, checked against its size and SHA-256 before a byte of it reaches the bottle), or
    /// else `dropped`, the file the user gave. Throws when a command ends with a status the pilot doesn't count
    /// as success, or when a file it promises (`verify`) is missing afterwards.
    public func runInstaller(of pilot: Pilot, in bottle: Bottle, dropped: URL?, mediaRoot: URL? = nil,
                             cache: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "Harbor/Recipes"),
                             progress: @Sendable (AddProgram.Step) -> Void = { _ in }) async throws {
        let installer: String
        var commands = pilot.installer?.run
        // Commands of the pilot's own run without a window to finish; an installer merely opened shows its own.
        let running: AddProgram.Step = commands == nil ? .runningInstaller(name: pilot.name) : .installing(name: pilot.name, size: pilot.installer?.size, minutes: pilot.installer?.minutes)
        if let download = pilot.installer?.download {
            progress(.downloading(name: pilot.name))
            let file = try await Self.fetch(download, into: cache)
            let target = try bottle.location(belowDriveC: download.saveAs)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.copyItem(at: file, to: target)
            installer = Pilot.windowsPath(download.saveAs)
            commands = commands ?? [["{installer}"]]
        } else if let dropped {
            // `mediaRoot`: the folder the user dropped, if the installer was found in it; it gets all of it.
            let local = try bottle.importForRunning(dropped, withFolder: true, mediaRoot: mediaRoot)
            installer = bottle.windowsPath(for: local) ?? local.path
            commands = commands ?? [Self.arguments(toOpen: local, windowsPath: bottle.windowsPath(for: local))]
        } else {
            throw PilotError.noInstaller
        }
        progress(running)
        let codes = (pilot.installer?.successCodes ?? [0]).flatMap { [Int32(truncatingIfNeeded: $0), Int32($0 & 0xff)] }
        for command in commands ?? [] {
            try Task.checkCancellation()
            let arguments = command.map { $0.replacingOccurrences(of: "{installer}", with: installer) }
            var status: Int32 = 0
            do {
                try await execute(bottle, arguments: arguments, label: "pilot-installer")
            } catch let error as WineExitError {
                status = error.status
            }
            // A process's status reaches macOS as its low byte only (as in `Recipe.installerSucceeded`).
            guard codes.contains(status) else {
                throw PilotError.installerFailed(command: arguments.joined(separator: " "), status: status)
            }
            // Bootstrappers start the real setup and exit at once (as in `AddProgram.install`). After each
            // command, not only the last: the next one would start while Windows is still shutting down from
            // this one, and no service can be started then (#115). An installer that leaves a service running
            // would keep this wait forever; its pilot says so, and the session is ended instead (`wineserver -k`
            // exits 1 when nothing runs).
            if pilot.installer?.staysRunning == true { try? shutdown(bottle) }
            try await waitForShutdown(bottle)
        }
        bottle.clearImports()
        for check in pilot.verify {
            guard let file = bottle.unixPath(forWindowsPath: Pilot.windowsPath(check.file)),
                  FileManager.default.fileExists(atPath: file.path) else { throw PilotError.verifyFailed(check.file) }
        }
    }

    /// The pilot's download, from the cache when it is still the file the pilot names.
    static func fetch(_ download: Pilot.Download, into cache: URL) async throws -> URL {
        guard let url = URL(string: download.url) else { throw PilotError.downloadRefused(download.url, why: "not an address") }
        func isTheFile(_ data: Data) -> Bool { data.count == download.size && sha256(data) == download.sha256.lowercased() }
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let file = cache.appending(path: "\(download.sha256.lowercased())-\(url.lastPathComponent)")
        if let data = try? Data(contentsOf: file), isTheFile(data) { return file }
        let (temp, response) = try await URLSession.shared.download(from: url)
        defer { try? FileManager.default.removeItem(at: temp) }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw URLError(.badServerResponse) }
        guard isTheFile(try Data(contentsOf: temp)) else { throw PilotError.downloadMismatch(download.url) }
        try? FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: temp, to: file)
        return file
    }
}

extension Bottle {
    /// Where `path` (below drive C:, `/` or `\` between its parts) is, or would be made: names that exist are
    /// matched as Windows does, whatever their case. Throws when a link on the way leads out of drive C:
    /// (older bottles link Documents to the Mac's).
    func location(belowDriveC path: String) throws -> URL {
        let fm = FileManager.default
        var url = driveC, deepest = driveC
        for part in Pilot.components(of: path) {
            // The name as the folder holds it (on a Mac's usual disk any case would open it; the path returned
            // is the one Windows programs see in listings).
            let names = (try? fm.contentsOfDirectory(atPath: url.path)) ?? []
            let name = names.contains(part) ? part : names.first { $0.caseInsensitiveCompare(part) == .orderedSame } ?? part
            url = url.appending(path: name)
            if fm.fileExists(atPath: url.path) { deepest = url }
        }
        let root = driveC.resolvingSymlinksInPath().path, real = deepest.resolvingSymlinksInPath().path
        guard real == root || real.hasPrefix(root + "/") else { throw PilotError.outsideDriveC(path) }
        return url
    }
}

extension AddProgram {
    /// Sets up a new bottle the way `pilot` describes: its state, then its installer (`dropped` when the pilot
    /// downloads none), then its main programs as the library entries. Returns the bottle and those programs.
    /// A failure keeps nothing: the bottle is removed, or goes to the Trash once the installer was reached.
    public func add(_ pilot: Pilot, installer dropped: URL? = nil, mediaRoot: URL? = nil, cache: URL? = nil,
                    progress: @Sendable (Step) -> Void = { _ in },
                    created: @Sendable (Bottle) -> Void = { _ in }) async throws -> (Bottle, [Program]) {
        try pilot.validate()
        if let failure = unmetRequirement(of: pilot) { throw failure }
        let cache = cache ?? downloads
        if pilot.installer?.download == nil, dropped == nil { throw PilotError.noInstaller }
        progress(.preparingWindows(name: pilot.name))
        let (launcher, template) = (self.launcher, self.template)
        var release: @Sendable () -> Void = {}
        defer { release() }
        var bottle = try await store.create(name: pilot.name) {
            release = $0.claim()
            created($0)
            try await launcher.initialize($0, template: template)
        }
        do {
            try await launcher.applyState(of: pilot, in: &bottle, cache: cache, progress: progress)
            try Task.checkCancellation()
        } catch {
            delete(bottle)
            throw error
        }
        let programs: [Program]
        do {
            try await launcher.runInstaller(of: pilot, in: bottle, dropped: dropped, mediaRoot: mediaRoot, cache: cache, progress: progress)
            try Task.checkCancellation()
            progress(.findingPrograms)
            programs = Self.mainPrograms(of: pilot, in: bottle)
            if programs.isEmpty { throw Failure.installerFoundNothing(name: pilot.name) }
        } catch {
            try? launcher.shutdown(bottle)
            _ = try? store.moveToTrash(bottle)
            throw error
        }
        bottle.settings.pilot = PilotRecord(id: pilot.id, revision: pilot.revision)
        try bottle.save()
        try bottle.savePrograms(programs)
        return (bottle, programs)
    }

    /// The pilot's main programs that are in the bottle, each as its Start Menu shortcut describes it (name,
    /// arguments, icon), or else under the pilot's name.
    static func mainPrograms(of pilot: Pilot, in bottle: Bottle) -> [Program] {
        let shortcuts = bottle.startMenuPrograms(includingAuxiliary: true)
        var programs: [Program] = []
        for path in pilot.programs.main {
            let windows = Pilot.windowsPath(path)
            if let shortcut = shortcuts.first(where: { $0.windowsPath.caseInsensitiveCompare(windows) == .orderedSame }) {
                programs.append(shortcut)
            } else if let exe = try? bottle.location(belowDriveC: path), FileManager.default.fileExists(atPath: exe.path) {
                let program = Program(name: pilot.name, windowsPath: bottle.windowsPath(for: exe) ?? windows, isGame: Bottle.looksLikeGame(exe))
                bottle.saveIcon(for: program, from: exe)
                programs.append(program)
            }
        }
        // The scan saved an icon for every shortcut; those of entries that aren't kept go again.
        for shortcut in shortcuts where !programs.contains(shortcut) { try? FileManager.default.removeItem(at: bottle.iconFile(for: shortcut)) }
        return programs
    }
}
