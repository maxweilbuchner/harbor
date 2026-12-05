import CryptoKit
import Foundation
import Testing
@testable import HarborKit

/// The signed list of pilots (#108): what is kept, what is refused, and what a kept list yields. Files stand
/// in for the server throughout (a `file:` address), so nothing here proves the published address works.
@Suite struct PilotFeedTests {
    let fm = FileManager.default
    let key = RuntimeSigning.newPrivateKey()

    func pilot(_ id: String, format: Int = 1) -> [String: Any] {
        ["format": format, "id": id, "name": id.capitalized, "revision": 1, "programs": ["main": ["\(id).exe"]], "verify": [["file": "\(id).exe"]]]
    }

    /// A server folder and a feed that keeps its list in a cache folder of its own, both below `base`.
    func fixture() throws -> (feed: PilotFeed, server: URL, base: URL) {
        let base = fm.temporaryDirectory.appending(path: "harbor-feed-\(UUID().uuidString)")
        let server = base.appending(path: "server")
        try fm.createDirectory(at: server, withIntermediateDirectories: true)
        let feed = PilotFeed(listURL: server.appending(path: "pilots.json"),
                             publicKey: try RuntimeSigning.publicKey(try RuntimeSigning.publicKey(forPrivate: key)),
                             cacheDirectory: base.appending(path: "cache"))
        return (feed, server, base)
    }

    /// Puts a list on the server, signed with `signer` (this suite's pilot key unless told otherwise).
    func publish(_ pilots: [[String: Any]], sequence: Int, on server: URL, signer: String? = nil) throws {
        let data = try JSONSerialization.data(withJSONObject: ["sequence": sequence, "pilots": pilots] as [String: Any])
        try data.write(to: server.appending(path: "pilots.json"))
        try Data(try RuntimeSigning.sign(data, privateKey: signer ?? key).utf8).write(to: server.appending(path: "pilots.json.sig"))
    }

    /// Every file of the cache but the note of the last look, with its content's hash.
    func kept(_ feed: PilotFeed) -> [String: String] {
        var files: [String: String] = [:]
        for name in (try? fm.contentsOfDirectory(atPath: feed.cacheDirectory.path)) ?? [] where name.hasPrefix("pilots.json") {
            let data = (try? Data(contentsOf: feed.cacheDirectory.appending(path: name))) ?? Data()
            files[name] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        return files
    }

    /// A look at the server an hour and a second after the one before, so that it isn't held off.
    func later(_ n: Int) -> Date { Date(timeIntervalSinceNow: Double(n) * (PilotFeed.interval + 1)) }

    // protects=a list signed with the pilot key is kept and its pilots are what `pilots()` returns, in the
    // list's order; before any list there are none; fails_when=a good list isn't kept or its pilots don't come
    // back; no_claim=a file: address stands in for the server.
    @Test func aListSignedWithThePilotKeyIsKeptAndReturned() async throws {
        let f = try fixture()
        defer { try? fm.removeItem(at: f.base) }
        #expect(f.feed.pilots().isEmpty)
        try publish([pilot("excel"), pilot("word")], sequence: 10, on: f.server)
        await f.feed.refresh()
        #expect(f.feed.pilots().map(\.id) == ["excel", "word"])
        #expect(Set(kept(f.feed).keys) == ["pilots.json", "pilots.json.sig"])
    }

    // protects=a fetched list that isn't one changes nothing: with a signature that isn't the list's, cut
    // short, replaced by an error page, or without its signature, every kept file stays byte for byte and the
    // previous pilots stay in use; fails_when=the kept list is replaced, emptied or half-written;
    // no_claim=a file: address stands in for the server, so HTTP statuses aren't exercised.
    @Test func aListThatDoesNotVerifyChangesNothing() async throws {
        let f = try fixture()
        defer { try? fm.removeItem(at: f.base) }
        try publish([pilot("excel")], sequence: 10, on: f.server)
        await f.feed.refresh()
        let before = kept(f.feed)
        let list = f.server.appending(path: "pilots.json"), signature = f.server.appending(path: "pilots.json.sig")
        let goodSignature = try Data(contentsOf: signature)

        try publish([pilot("word")], sequence: 11, on: f.server)
        try goodSignature.write(to: signature)                       // the new list beside the old signature
        await f.feed.refresh(now: later(1))
        #expect(kept(f.feed) == before)

        try publish([pilot("word")], sequence: 12, on: f.server)
        try Data(try Data(contentsOf: list).dropLast(5)).write(to: list)    // cut short
        await f.feed.refresh(now: later(2))
        #expect(kept(f.feed) == before)

        try Data("<html><body>Not Found</body></html>".utf8).write(to: list)
        try Data("<html><body>Not Found</body></html>".utf8).write(to: signature)
        await f.feed.refresh(now: later(3))
        #expect(kept(f.feed) == before)

        try publish([pilot("word")], sequence: 13, on: f.server)
        try fm.removeItem(at: signature)
        await f.feed.refresh(now: later(4))
        #expect(kept(f.feed) == before)
        #expect(f.feed.pilots().map(\.id) == ["excel"])
    }

    // protects=a correctly signed list with a smaller sequence than the kept one is refused, so an old list
    // served again can't bring back a pilot that was withdrawn; a larger one replaces it;
    // fails_when=the older list is taken; no_claim=with the cache deleted there is nothing to compare with.
    @Test func anOlderListIsRefusedAndANewerOneTaken() async throws {
        let f = try fixture()
        defer { try? fm.removeItem(at: f.base) }
        try publish([pilot("excel")], sequence: 10, on: f.server)
        await f.feed.refresh()
        let before = kept(f.feed)
        try publish([pilot("excel"), pilot("withdrawn")], sequence: 9, on: f.server)
        await f.feed.refresh(now: later(1))
        #expect(kept(f.feed) == before && f.feed.pilots().map(\.id) == ["excel"])
        try publish([pilot("word")], sequence: 11, on: f.server)
        await f.feed.refresh(now: later(2))
        #expect(f.feed.pilots().map(\.id) == ["word"])
    }

    // protects=the refusal of older lists outlives a kept pair that no longer verifies (Harbor quit between
    // writing the signature and the list): an older signed list is still refused, and the list of the kept
    // number brings the cache back; under one number only one list is taken; fails_when=a torn cache accepts
    // any signed list of any age, never recovers, or a second list under the kept number replaces the first;
    // no_claim=two refreshes writing at the same moment aren't exercised.
    @Test func theHighestSequenceOutlivesATornCache() async throws {
        let f = try fixture()
        defer { try? fm.removeItem(at: f.base) }
        try publish([pilot("excel")], sequence: 10, on: f.server)
        await f.feed.refresh()
        try publish([pilot("excel"), pilot("extra")], sequence: 10, on: f.server)     // another list under 10
        await f.feed.refresh(now: later(1))
        #expect(f.feed.pilots().map(\.id) == ["excel"])
        try Data("torn".utf8).write(to: f.feed.cacheDirectory.appending(path: "pilots.json"))
        #expect(f.feed.pilots().isEmpty)
        try publish([pilot("withdrawn")], sequence: 9, on: f.server)
        await f.feed.refresh(now: later(2))
        #expect(f.feed.pilots().isEmpty)
        try publish([pilot("excel")], sequence: 10, on: f.server)
        await f.feed.refresh(now: later(3))
        #expect(f.feed.pilots().map(\.id) == ["excel"])
    }

    // protects=a kept list whose bytes were changed on disk, or whose signature file is gone, yields no pilot
    // at all; fails_when=an edited cache file is trusted because it once verified;
    // no_claim=none beyond protects.
    @Test func aKeptListChangedOnDiskIsNotUsed() async throws {
        let f = try fixture()
        defer { try? fm.removeItem(at: f.base) }
        try publish([pilot("excel")], sequence: 10, on: f.server)
        await f.feed.refresh()
        let file = f.feed.cacheDirectory.appending(path: "pilots.json")
        let original = try Data(contentsOf: file)
        try Data(String(decoding: original, as: UTF8.self).replacingOccurrences(of: "excel.exe", with: "other.exe").utf8).write(to: file)
        #expect(f.feed.pilots().isEmpty)
        try original.write(to: file)
        #expect(f.feed.pilots().map(\.id) == ["excel"])
        try fm.removeItem(at: f.feed.cacheDirectory.appending(path: "pilots.json.sig"))
        #expect(f.feed.pilots().isEmpty)
    }

    // protects=one pilot this Harbor can't use (a later format, a broken rule, an id used twice) is left out and
    // the rest of the list stays in use; fails_when=one bad entry empties the list, or is used;
    // no_claim=none beyond protects.
    @Test func aPilotThatCannotBeUsedIsLeftOutAndTheOthersStay() async throws {
        let f = try fixture()
        defer { try? fm.removeItem(at: f.base) }
        var broken = pilot("broken")
        broken["registry"] = [["key": #"HKCU\Software\Microsoft\Windows\CurrentVersion\Run"#, "name": "a", "type": "string", "value": "b"]]
        var second = pilot("excel")
        second["name"] = "Another Excel"
        try publish([pilot("excel"), pilot("future", format: 2), broken, second, pilot("word")], sequence: 10, on: f.server)
        await f.feed.refresh()
        #expect(f.feed.pilots().map(\.name) == ["Excel", "Word"])
    }

    // protects=the server is asked at most once an hour, a failed look included, and again after the hour;
    // fails_when=every launch or add fetches, or a list published meanwhile is never fetched;
    // no_claim=the look is seen through what it brings: a file: address stands in for the server.
    @Test func theServerIsAskedAtMostOnceAnHour() async throws {
        let f = try fixture()
        defer { try? fm.removeItem(at: f.base) }
        let start = Date()
        await f.feed.refresh(now: start)                              // nothing published yet: a failed look
        try publish([pilot("excel")], sequence: 10, on: f.server)
        await f.feed.refresh(now: start.addingTimeInterval(PilotFeed.interval - 1))
        #expect(f.feed.pilots().isEmpty)
        await f.feed.refresh(now: start.addingTimeInterval(PilotFeed.interval + 1))
        #expect(f.feed.pilots().map(\.id) == ["excel"])
        try publish([pilot("word")], sequence: 11, on: f.server)
        await f.feed.refresh(now: start.addingTimeInterval(PilotFeed.interval + 60))
        #expect(f.feed.pilots().map(\.id) == ["excel"])
        await f.feed.refresh(now: start, force: true)
        #expect(f.feed.pilots().map(\.id) == ["word"])
    }

    // protects=a list signed with another of Harbor's keys (the runtime's) is no list of pilots: nothing is
    // kept; fails_when=whoever holds the runtime key can publish pilots; no_claim=a second generated key
    // stands in for the runtime's.
    @Test func aListSignedWithAnotherKeyIsRefused() async throws {
        let f = try fixture()
        defer { try? fm.removeItem(at: f.base) }
        try publish([pilot("excel")], sequence: 10, on: f.server, signer: RuntimeSigning.newPrivateKey())
        await f.feed.refresh()
        #expect(f.feed.pilots().isEmpty && kept(f.feed).isEmpty)
    }

    // protects=only {"sequence": number, "pilots": [...]} is a list, even correctly signed: a signed file of
    // another shape is not kept; fails_when=a signed runtime list or bare array is taken for a list of pilots
    // and later read as one; no_claim=none beyond protects.
    @Test func aSignedFileOfAnotherShapeIsNotAList() async throws {
        let f = try fixture()
        defer { try? fm.removeItem(at: f.base) }
        for text in [#"[{"format":1}]"#, #"{"pilots":[]}"#, #"{"sequence":"10","pilots":[]}"#, #"{"sequence":true,"pilots":[]}"#, #"{"sequence":10,"components":[]}"#] {
            let data = Data(text.utf8)
            try data.write(to: f.server.appending(path: "pilots.json"))
            try Data(try RuntimeSigning.sign(data, privateKey: key).utf8).write(to: f.server.appending(path: "pilots.json.sig"))
            await f.feed.refresh(force: true)
            #expect(kept(f.feed).isEmpty, "\(text)")
        }
    }
}
