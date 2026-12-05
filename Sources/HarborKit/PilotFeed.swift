import CryptoKit
import Foundation

/// The list of pilots (#106) the app may use: `pilots.json`, `{"sequence": <number>, "pilots": [<pilot>, …]}`,
/// with a detached Ed25519 signature `pilots.json.sig`, published as assets of the release `feed` in
/// `harbor-pilots`.
///
/// Trust: the list must carry a valid signature from the pilot key this Harbor ships with, which is not the
/// runtime's. The last list that did is kept in `cacheDirectory` beside its signature, and is verified again
/// every time it is read: a file changed on disk is not a list. A fetched list with a smaller `sequence` than
/// the highest one kept so far is refused, so an old signed list served again can't bring a withdrawn pilot
/// back. That number has a file of its own: it must outlive a kept pair that no longer verifies (Harbor quit
/// between the two writes).
public struct PilotFeed: Sendable {
    public static let defaultListURL = URL(string: "https://github.com/maxweilbuchner/harbor-pilots/releases/download/feed/pilots.json")!
    public static let defaultCacheDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appending(path: "Harbor/Pilots")
    /// The least time between two looks at the server.
    static let interval: TimeInterval = 3600

    public let listURL: URL
    public let publicKey: Curve25519.Signing.PublicKey
    public let cacheDirectory: URL

    public init(listURL: URL = PilotFeed.defaultListURL, publicKey: Curve25519.Signing.PublicKey,
                cacheDirectory: URL = PilotFeed.defaultCacheDirectory) {
        self.listURL = listURL
        self.publicKey = publicKey
        self.cacheDirectory = cacheDirectory
    }

    var listFile: URL { cacheDirectory.appending(path: "pilots.json") }
    var signatureFile: URL { cacheDirectory.appending(path: "pilots.json.sig") }
    /// The highest sequence of any list kept here, as text. Only ever raised.
    var sequenceFile: URL { cacheDirectory.appending(path: "sequence") }
    /// Its modification time is when the server was last asked.
    var attemptFile: URL { cacheDirectory.appending(path: "last-attempt") }

    /// A list as its bytes say, once they match their signature: its sequence and its entries, undecoded.
    struct Verified {
        var sequence: Int
        var entries: [Any]
    }

    /// nil unless `signature` (base64 text) is this key's over exactly `list` and `list` is a list of pilots.
    func verify(list: Data, signature: Data) -> Verified? {
        guard let raw = Data(base64Encoded: String(decoding: signature, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)),
              publicKey.isValidSignature(raw, for: list),
              let object = try? JSONSerialization.jsonObject(with: list) as? [String: Any],
              // (`true` would read as 1.)
              let number = object["sequence"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let sequence = object["sequence"] as? Int, let entries = object["pilots"] as? [Any] else { return nil }
        return Verified(sequence: sequence, entries: entries)
    }

    /// The kept list, if it still matches its signature.
    func cached() -> Verified? {
        guard let list = try? Data(contentsOf: listFile), let signature = try? Data(contentsOf: signatureFile) else { return nil }
        return verify(list: list, signature: signature)
    }

    /// The pilots of the kept list that this Harbor can read and that keep the format's rules. One that doesn't
    /// (a later format, a broken rule) is left out; the others stay. A second entry under an id is left out too.
    public func pilots() -> [Pilot] {
        var seen = Set<String>()
        return (cached()?.entries ?? []).compactMap { entry in
            guard JSONSerialization.isValidJSONObject(entry), let data = try? JSONSerialization.data(withJSONObject: entry),
                  let pilot = try? Pilot.decode(data), seen.insert(pilot.id).inserted else { return nil }
            return pilot
        }
    }

    /// Fetches the list and its signature and keeps them if they are a newer or equal list signed with the
    /// pilot key. Anything else (no network, an error page, another key's signature, an older list) leaves what
    /// is kept as it is, and is nobody's problem to see: Harbor then works with the list it has, or without.
    /// Asks the server at most once per `interval`, however often it is called (`force`: now, whatever the time).
    public func refresh(now: Date = Date(), force: Bool = false) async {
        let fm = FileManager.default
        // A time in the future (the clock was set back) doesn't hold the next look off.
        if !force, let last = (try? fm.attributesOfItem(atPath: attemptFile.path))?[.modificationDate] as? Date,
           now.timeIntervalSince(last) < Self.interval, now >= last { return }
        try? fm.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        fm.createFile(atPath: attemptFile.path, contents: nil, attributes: [.modificationDate: now])
        try? fm.setAttributes([.modificationDate: now], ofItemAtPath: attemptFile.path)
        // Not from the URL cache: the two files are replaced one after the other when a list is published.
        func fetch(_ url: URL) async -> Data? {
            guard let (data, response) = try? await URLSession.shared.data(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)),
                  (try? RuntimeInstaller.checkStatus(response)) != nil else { return nil }
            return data
        }
        guard let list = await fetch(listURL), let signature = await fetch(listURL.appendingPathExtension("sig")),
              let fetched = verify(list: list, signature: signature) else { return }
        let kept = cached()
        let highest = max(kept?.sequence ?? .min, (try? String(contentsOf: sequenceFile, encoding: .utf8)).flatMap { Int($0) } ?? .min)
        if fetched.sequence < highest { return }
        if (try? Data(contentsOf: listFile)) == list, (try? Data(contentsOf: signatureFile)) == signature { return }
        // Under one number there is one list: another under the kept one's would be a way back to it later.
        // (With nothing usable kept, the list of that number is how the cache recovers.)
        if kept != nil, fetched.sequence == highest { return }
        // Before the pair: from here on nothing older is taken, whatever becomes of the two writes below.
        try? Data(String(fetched.sequence).utf8).write(to: sequenceFile, options: .atomic)
        // The signature first: between the two writes the pair doesn't verify, and a list that doesn't is no list.
        try? signature.write(to: signatureFile, options: .atomic)
        try? list.write(to: listFile, options: .atomic)
    }
}
