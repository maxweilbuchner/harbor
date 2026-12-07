import Foundation

/// One program's setup, as data (format 1, #106): what its Windows environment has to hold (a state Harbor can
/// check and put back) and how its installer runs. A pilot carries no code: every step is one of the kinds
/// below, and `validate` refuses whatever reaches outside them.
///
/// `Pilot.decode` is the way in: it refuses keys the format doesn't know, which Swift's own decoding would skip.
public struct Pilot: Codable, Sendable, Equatable {
    public static let supportedFormat = 1

    public struct Requires: Codable, Sendable, Equatable {
        public var runtime: Int?
        public var appBuild: Int?
    }

    /// Version strings of an installer; those given must all equal the dropped file's, whatever the case.
    public struct Match: Codable, Sendable, Equatable {
        public var productName: String?
        public var companyName: String?
        public var originalFilename: String?
        public var fileDescription: String?
    }

    public struct RegistryValue: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable { case string, dword, delete }
        public enum Value: Codable, Sendable, Equatable {
            case text(String)
            case number(Int)

            public init(from decoder: any Decoder) throws {
                let c = try decoder.singleValueContainer()
                if let n = try? c.decode(Int.self) { self = .number(n) } else { self = .text(try c.decode(String.self)) }
            }

            public func encode(to encoder: any Encoder) throws {
                var c = encoder.singleValueContainer()
                switch self {
                case .text(let s): try c.encode(s)
                case .number(let n): try c.encode(n)
                }
            }
        }

        public var key: String
        public var name: String
        public var type: Kind
        /// Text for `string`, a number for `dword`, absent for `delete`.
        public var value: Value?
    }

    public struct File: Codable, Sendable, Equatable {
        /// Below drive C:.
        public var path: String
        public var text: String
    }

    public struct Download: Codable, Sendable, Equatable {
        public var url: String
        public var sha256: String
        public var size: Int
        /// Below drive C:, where the installer's commands find the file.
        public var saveAs: String
    }

    public struct Installer: Codable, Sendable, Equatable {
        public var download: Download?
        /// Commands in order, each an argument array; `{installer}` stands for the installer's Windows path.
        public var run: [[String]]?
        public var successCodes: [Int]?
        /// The installer leaves something running for good (Microsoft 365's service): Harbor ends the bottle's
        /// programs after each command instead of waiting for them to end.
        public var staysRunning: Bool?
        /// What the installer adds to the environment, in bytes, and how long it usually takes, in minutes: for
        /// what Harbor tells the user while it runs (the bar is the environment's growth against `size`).
        public var size: Int?
        public var minutes: Int?
    }

    public struct Programs: Codable, Sendable, Equatable {
        /// Below drive C:; these become the library entries.
        public var main: [String]
    }

    public struct Verify: Codable, Sendable, Equatable {
        public var file: String
    }

    /// One thing a pilot wants true of its environment, checked and put back on its own.
    public enum Step: Sendable, Equatable, CustomStringConvertible {
        case windowsVersion(String)
        case dpi(Int)
        case component(String)
        case override(dll: String, value: String)
        case registry(RegistryValue)
        case file(File)

        public var description: String {
            switch self {
            case .windowsVersion(let version): "windowsVersion \(version)"
            case .dpi(let dpi): "dpi \(dpi)"
            case .component(let id): "component \(id)"
            case .override(let dll, let value): "override \(dll)=\(value)"
            case .registry(let value): "registry \(value.key)\\\(value.name)"
            case .file(let file): "file \(file.path)"
            }
        }
    }

    public var format: Int
    public var id: String
    public var name: String
    public var revision: Int
    public var requires: Requires?
    public var listed: Bool?
    public var match: [Match]?
    public var matchNote: String?
    public var windowsVersion: String?
    /// `BottleSettings.dpi`: the program is drawn with every pixel of a Retina display, at this Windows dpi.
    public var dpi: Int?
    public var components: [String]?
    public var overrides: [String: String]?
    public var registry: [RegistryValue]?
    public var files: [File]?
    public var installer: Installer?
    public var programs: Programs
    public var verify: [Verify]

    /// The state steps, in the order they are applied.
    public var steps: [Step] {
        (windowsVersion.map { [.windowsVersion($0)] } ?? [])
            + (dpi.map { [.dpi($0)] } ?? [])
            + (components ?? []).map { .component($0) }
            + (overrides ?? [:]).sorted { $0.key < $1.key }.map { .override(dll: $0.key, value: $0.value) }
            + (registry ?? []).map { .registry($0) }
            + (files ?? []).map { .file($0) }
    }

    /// A pilot from its JSON, or the rule it breaks. `Any` is what `JSONSerialization` made of one entry of a
    /// list of pilots.
    public static func decode(_ data: Data) throws -> Pilot {
        let json: Any
        do { json = try JSONSerialization.jsonObject(with: data) } catch { throw PilotError.malformed(error.localizedDescription) }
        guard let object = json as? [String: Any] else { throw PilotError.malformed("not a JSON object") }
        // First of all: a later format may break every rule of this one.
        guard let format = object["format"] as? Int else { throw PilotError.malformed("no format number") }
        guard format == supportedFormat else { throw PilotError.unsupportedFormat(format) }
        try refuseUnknownKeys(in: object, at: "", known: knownKeys)
        // Rule 3's missing parts, by the rule's name (to the decoder below they'd be any missing key).
        if let download = (object["installer"] as? [String: Any])?["download"] as? [String: Any] {
            for key in ["sha256", "size"] where download[key] == nil || download[key] is NSNull {
                throw PilotError.downloadRefused(download["url"] as? String ?? "?", why: "no \(key)")
            }
        }
        let pilot: Pilot
        do { pilot = try JSONDecoder().decode(Pilot.self, from: data) } catch { throw PilotError.malformed(describe(error)) }
        try pilot.validate()
        return pilot
    }

    /// The keys of format 1, by where they stand ("" is the pilot itself).
    private static let knownKeys: [String: Set<String>] = [
        "": ["format", "id", "name", "revision", "requires", "listed", "match", "matchNote", "windowsVersion", "dpi", "components",
             "overrides", "registry", "files", "installer", "programs", "verify"],
        "requires": ["runtime", "appBuild"],
        "match": ["productName", "companyName", "originalFilename", "fileDescription"],
        "registry": ["key", "name", "type", "value"],
        "files": ["path", "text"],
        "installer": ["download", "run", "successCodes", "staysRunning", "size", "minutes"],
        "installer.download": ["url", "sha256", "size", "saveAs"],
        "programs": ["main"],
        "verify": ["file"],
    ]

    private static func refuseUnknownKeys(in object: [String: Any], at path: String, known: [String: Set<String>]) throws {
        // `overrides` is a table of DLL names, not of keys.
        guard let allowed = known[path] else { return }
        for key in object.keys.sorted() where !allowed.contains(key) {
            throw PilotError.unknownKey(path.isEmpty ? key : "\(path).\(key)")
        }
        for (key, value) in object {
            let below = path.isEmpty ? key : "\(path).\(key)"
            if let child = value as? [String: Any] {
                try refuseUnknownKeys(in: child, at: below, known: known)
            } else if let children = value as? [[String: Any]] {
                for child in children { try refuseUnknownKeys(in: child, at: below, known: known) }
            }
        }
    }

    private static func describe(_ error: any Error) -> String {
        func path(_ context: DecodingError.Context) -> String { context.codingPath.map(\.stringValue).joined(separator: ".") }
        switch error {
        case DecodingError.keyNotFound(let key, let context): return "\((context.codingPath.map(\.stringValue) + [key.stringValue]).joined(separator: ".")) is missing"
        case DecodingError.typeMismatch(_, let context), DecodingError.valueNotFound(_, let context), DecodingError.dataCorrupted(let context):
            return "\(path(context)): \(context.debugDescription)"
        default: return error.localizedDescription
        }
    }

    /// Throws for the first rule of #106 this pilot breaks (rule 1, unknown keys, is `decode`'s).
    public func validate() throws {
        guard format == Self.supportedFormat else { throw PilotError.unsupportedFormat(format) }
        guard !id.isEmpty, id.allSatisfy({ ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }) else {
            throw PilotError.invalid(field: "id", value: id, why: "lowercase letters, digits and hyphens only")
        }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw PilotError.invalid(field: "name", value: name, why: "empty") }
        guard revision >= 1 else { throw PilotError.invalid(field: "revision", value: String(revision), why: "starts at 1") }
        if let windowsVersion, WindowsVersion(rawValue: windowsVersion) == nil {
            throw PilotError.invalid(field: "windowsVersion", value: windowsVersion,
                                     why: "one of \(WindowsVersion.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        if let dpi, !(96...192).contains(dpi) { throw PilotError.invalid(field: "dpi", value: String(dpi), why: "from 96 to 192") }
        for alternative in match ?? [] where alternative == Match() {
            throw PilotError.invalid(field: "match", value: "{}", why: "an alternative names at least one version string")
        }
        // Rule 2.
        for id in components ?? [] where Recipe.named(id) == nil { throw PilotError.unknownComponent(id) }
        for (dll, value) in (overrides ?? [:]).sorted(by: { $0.key < $1.key }) {
            guard !dll.isEmpty, dll.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "_-.+".contains($0)) }) else {
                throw PilotError.invalid(field: "overrides", value: dll, why: "not a DLL name")
            }
            guard Self.overrideData[value] != nil else {
                throw PilotError.invalid(field: "overrides.\(dll)", value: value, why: "one of native,builtin, native, builtin, disabled")
            }
        }
        // Rule 4.
        for value in registry ?? [] {
            // By its parts, as the registry reads a key: `Run\` and `Software\\Wine` name the same keys as
            // without the extra backslash.
            let parts = value.key.lowercased().split(separator: "\\", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 3, ["hkcu", "hklm"].contains(parts[0]), parts[1] == "software", !parts.contains("") else {
                throw PilotError.registryKeyRefused(value.key, why: #"keys start with HKCU\Software\ or HKLM\Software\ and have no empty part"#)
            }
            // Wine's own table and the per-program ones (`…\Wine\AppDefaults\<program>\DllOverrides`).
            guard !(parts.contains("wine") && parts.contains("dlloverrides")) else {
                throw PilotError.registryKeyRefused(value.key, why: "DLL overrides are set with \"overrides\"")
            }
            guard !parts.contains(where: Self.autostartKeys.contains) else {
                throw PilotError.registryKeyRefused(value.key, why: "a pilot starts nothing at login")
            }
            try Self.checkText(value.key, field: "registry.key")
            try Self.checkText(value.name, field: "registry.name")
            if case .text(let text) = value.value { try Self.checkText(text, field: "registry.value") }
            guard !value.name.isEmpty else { throw PilotError.invalid(field: "registry.name", value: value.key, why: "empty") }
            switch (value.type, value.value) {
            case (.string, .text), (.delete, nil): break
            case (.dword, .number(let n)) where (0...Int(UInt32.max)).contains(n): break
            default:
                throw PilotError.invalid(field: "registry.value", value: "\(value.key)\\\(value.name)",
                                         why: "string takes text, dword a number from 0 to 4294967295, delete no value")
            }
        }
        // Rule 5.
        for file in files ?? [] {
            try Self.checkPath(file.path, field: "files.path")
            // Windows starts what lies in a Startup folder, as it does a Run key's values.
            guard !Self.components(of: file.path).contains(where: { $0.lowercased() == "startup" }) else {
                throw PilotError.pathRefused(file.path, field: "files.path")
            }
            guard file.text.utf8.count <= 65536 else { throw PilotError.fileTooLarge(file.path, bytes: file.text.utf8.count) }
        }
        // Rule 3.
        if let download = installer?.download {
            guard let url = URL(string: download.url), url.scheme?.lowercased() == "https", url.host() != nil else {
                throw PilotError.downloadRefused(download.url, why: "not an https address")
            }
            guard download.sha256.count == 64, download.sha256.allSatisfy(\.isHexDigit) else {
                throw PilotError.downloadRefused(download.url, why: "sha256 is not 64 hex digits")
            }
            guard download.size > 0 else { throw PilotError.downloadRefused(download.url, why: "size is not greater than 0") }
            try Self.checkPath(download.saveAs, field: "installer.download.saveAs")
        }
        // Rule 6 (a shell line would be a string, which doesn't decode; no key sets a variable). What a command
        // starts is the installer, a program on drive C: outside Windows' own folder, or msiexec: with `cmd` or
        // `reg` as the program a command line would be a way around rules 4 and 5.
        if let run = installer?.run, run.isEmpty { throw PilotError.invalid(field: "installer.run", value: "[]", why: "no command") }
        for command in installer?.run ?? [] {
            guard let program = command.first, !program.isEmpty else {
                throw PilotError.invalid(field: "installer.run", value: "[]", why: "a command names its program")
            }
            let parts = Self.components(of: program)
            let onDriveC = parts.count > 1 && parts[0].lowercased() == "c:" && parts[1].lowercased() != "windows"
                && !parts.dropFirst().contains { $0.isEmpty || $0 == "." || $0 == ".." || $0.contains(":") }
            guard program == "{installer}" || program == "msiexec" || onDriveC else { throw PilotError.commandRefused(program) }
            for argument in command {
                try Self.checkText(argument, field: "installer.run")
                // Wine's names for what lies outside its drives (`\\?\unix\…`).
                guard !argument.hasPrefix(#"\\"#) else { throw PilotError.commandRefused(argument) }
            }
        }
        for (field, value) in [("installer.size", installer?.size), ("installer.minutes", installer?.minutes)] {
            if let value, value <= 0 { throw PilotError.invalid(field: field, value: "\(value)", why: "is not greater than 0") }
        }
        // Rule 7.
        if listed == true, installer?.download == nil { throw PilotError.listedWithoutDownload }
        guard !programs.main.isEmpty else { throw PilotError.invalid(field: "programs.main", value: "[]", why: "names at least one program") }
        for path in programs.main { try Self.checkPath(path, field: "programs.main") }
        guard !verify.isEmpty else { throw PilotError.invalid(field: "verify", value: "[]", why: "names at least one file") }
        for check in verify { try Self.checkPath(check.file, field: "verify.file") }
    }

    /// Keys whose values Windows starts by itself.
    static let autostartKeys: Set<String> = ["run", "runonce", "runonceex", "runservices", "runservicesonce"]

    /// Refuses control characters: nothing a pilot names has any, and a NUL in an argument ends the process
    /// that tries to start Wine with it.
    private static func checkText(_ text: String, field: String) throws {
        guard !text.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else {
            throw PilotError.invalid(field: field, value: String(text.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7f }), why: "holds a control character")
        }
    }

    /// What Wine's `DllOverrides` holds for each word a pilot may use.
    static let overrideData = ["native,builtin": "native,builtin", "native": "native", "builtin": "builtin", "disabled": ""]

    /// The components of a path below drive C: (`/` and `\` both separate).
    static func components(of path: String) -> [String] {
        path.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "/" || $0 == "\\" }).map(String.init)
    }

    private static func checkPath(_ path: String, field: String) throws {
        let parts = components(of: path)
        try checkText(path, field: field)
        guard !path.isEmpty, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." || $0.contains(":") }) else {
            throw PilotError.pathRefused(path, field: field)
        }
    }

    /// The Windows path of something below drive C:.
    static func windowsPath(_ path: String) -> String { #"C:\"# + components(of: path).joined(separator: "\\") }

    /// Whether a dropped file's version strings are those of one of `match`'s alternatives.
    public func matches(_ analysis: ProgramAnalysis) -> Bool {
        func agrees(_ wanted: String?, _ found: String?) -> Bool {
            guard let wanted else { return true }
            return found.map { $0.caseInsensitiveCompare(wanted) == .orderedSame } ?? false
        }
        return (match ?? []).contains {
            agrees($0.productName, analysis.productName) && agrees($0.companyName, analysis.companyName)
                && agrees($0.originalFilename, analysis.originalFilename) && agrees($0.fileDescription, analysis.fileDescription)
        }
    }
}

/// Why a pilot is refused or couldn't be applied. A refusal is for whoever writes pilots (`harbor-cli pilot
/// check`), so in the format's own words and with the rule's number from #106. What can go wrong while a valid
/// pilot is applied is for the user, and in their language.
public enum PilotError: Error, CustomStringConvertible, Equatable {
    case malformed(String)
    case unsupportedFormat(Int)
    case unknownKey(String)
    case unknownComponent(String)
    case downloadRefused(String, why: String)
    case registryKeyRefused(String, why: String)
    case pathRefused(String, field: String)
    case fileTooLarge(String, bytes: Int)
    case listedWithoutDownload
    case commandRefused(String)
    case invalid(field: String, value: String, why: String)
    /// The download arrived, but isn't the file the pilot names.
    case downloadMismatch(String)
    /// Neither a download in the pilot nor a file from the user.
    case noInstaller
    case installerFailed(command: String, status: Int32)
    case verifyFailed(String)
    /// A path that leads out of drive C: through a link in the environment.
    case outsideDriveC(String)

    public var description: String {
        switch self {
        case .malformed(let why): "Not a pilot: \(why)."
        case .unsupportedFormat(let format): "Format \(format) is not supported (this Harbor reads format \(Pilot.supportedFormat))."
        case .unknownKey(let key): "Rule 1 (only known keys): unknown key \"\(key)\"."
        case .unknownComponent(let id): "Rule 2 (components exist): no component \"\(id)\"."
        case .downloadRefused(let url, let why): "Rule 3 (downloads are https with sha256 and size): \(url): \(why)."
        case .registryKeyRefused(let key, let why): "Rule 4 (registry keys): \(key): \(why)."
        case .pathRefused(let path, let field): "Rule 5 (paths stay below drive C:): \(field) \"\(path)\" must be relative, without \"..\" and without a drive."
        case .fileTooLarge(let path, let bytes): "Rule 5 (a file's text is at most 65536 bytes): \(path) has \(bytes)."
        case .commandRefused(let what): "Rule 6 (commands start the installer): \"\(what)\" is not {installer}, msiexec or a program on drive C: outside C:\\windows, or it is a path outside the drives."
        case .listedWithoutDownload: "Rule 7 (listed needs installer.download): \"listed\" is true without a download."
        case .invalid(let field, let value, let why): "\(field) \"\(value)\": \(why)."
        case .downloadMismatch(let url): String(localized: "The download of \(url) isn’t the file Harbor expects there. Nothing was installed.", bundle: Strings.bundle)
        case .noInstaller: "This pilot downloads no installer; give it one."
        case .installerFailed(let command, let status): String(localized: "The installer ended with an error (\(status)): \(command)", bundle: Strings.bundle)
        case .verifyFailed(let path): String(localized: "The installer finished, but \(path) is missing.", bundle: Strings.bundle)
        case .outsideDriveC(let path): String(localized: "\(path) leads out of drive C:.", bundle: Strings.bundle)
        }
    }
}
