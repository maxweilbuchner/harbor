import Foundation
import Testing
@testable import HarborKit

struct InstallProgressTests {
    // protects=the bar is the growth since the installer started against the pilot's size, never below 0 and
    // never full while the installer runs; fails_when=an environment that shrank or a size of 0 gives a
    // negative or endless value, or an installer that wrote more than stated shows 100 %; no_claim=none
    // beyond protects.
    @Test func theFractionIsTheGrowthAgainstTheStatedSizeAndNeverFull() {
        #expect(InstallProgress.fraction(start: 1000, now: 1000, expected: 4000) == 0)
        #expect(InstallProgress.fraction(start: 1000, now: 2000, expected: 4000) == 0.25)
        #expect(InstallProgress.fraction(start: 1000, now: 900, expected: 4000) == 0)
        #expect(InstallProgress.fraction(start: 1000, now: 9000, expected: 4000) == InstallProgress.most)
        #expect(InstallProgress.most < 1)
        #expect(InstallProgress.fraction(start: 0, now: 10, expected: 0) == 0)
    }

    // protects=the measured size counts the files of every folder below and doesn't follow a link out of the
    // folder; fails_when=a nested file is left out, or a linked folder's files are counted (a prefix links to
    // the Mac's folders); no_claim=the exact number is the file system's allocation, so only bounds are asked.
    @Test func theSizeCountsNestedFilesAndFollowsNoLink() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appending(path: "install-progress-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: base) }
        let folder = base.appending(path: "prefix"), outside = base.appending(path: "outside")
        try fm.createDirectory(at: folder.appending(path: "a/b"), withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        #expect(InstallProgress.bytes(below: folder) == 0)
        try Data(count: 300_000).write(to: folder.appending(path: "a/b/file"))
        let one = InstallProgress.bytes(below: folder)
        #expect(one >= 300_000 && one < 400_000)
        try Data(count: 5_000_000).write(to: outside.appending(path: "big"))
        try fm.createSymbolicLink(at: folder.appending(path: "link"), withDestinationURL: outside)
        #expect(InstallProgress.bytes(below: folder) == one)
        #expect(InstallProgress.bytes(below: base.appending(path: "missing")) == 0)
    }
}
