import Foundation
import Testing
@testable import HarborKit

/// The MSXML 6 component (#111) as Harbor describes it. Microsoft's package itself is WindowsTests/msxml6's.
@Suite struct Msxml6RecipeTests {
    let fm = FileManager.default

    // protects=a pilot or the menu can name "msxml6": it is in Recipe.all, comes from Microsoft over https under
    // a 64-digit hash, switches msxml6 to Microsoft's, and asks for Windows XP to be presented to its installer
    // (on newer versions Microsoft's installer stops); fails_when=the id is gone, the address isn't
    // Microsoft's, the override or the asked-for version is dropped; no_claim=that the address still serves
    // these bytes, that the installer works, or that the bottle's own Windows version comes back afterwards:
    // WindowsTests/msxml6/run.sh, with the network.
    @Test func theComponentIsListedAndPinnedToMicrosoftsPackage() throws {
        let recipe = try #require(Recipe.named("msxml6"))
        #expect(Recipe.all.contains(recipe) && recipe.name == "MSXML 6")
        #expect(recipe.overrides == ["msxml6"] && recipe.marker == "msxml6.dll")
        let download = try #require(recipe.downloads.first)
        #expect(recipe.downloads.count == 1 && download.url.scheme == "https" && download.url.host() == "download.microsoft.com")
        #expect(download.sha256.count == 64 && download.sha256.allSatisfy(\.isHexDigit))
        #expect(download.arguments == ["/q"] && download.windowsVersion == "winxp64")
        #expect(recipe.overridesRegistryFile.contains("\"msxml6\"=\"native,builtin\"\r\n"))
    }

    // protects=the component counts as installed only with Microsoft's msxml6.dll in system32: not without the
    // file and not with Wine's own, which every bottle has; fails_when=a fresh bottle reports it installed (it
    // would never be installed) or Microsoft's isn't recognised (it would be installed again each time);
    // no_claim=a file with Wine's mark stands in for Wine's library, any other bytes for Microsoft's.
    @Test func onlyMicrosoftsLibraryCountsAsInstalled() throws {
        let store = BottleStore(directory: fm.temporaryDirectory.appending(path: "harbor-msxml6-\(UUID().uuidString)"))
        defer { try? fm.removeItem(at: store.directory) }
        let bottle = try store.create(name: "XML")
        let system32 = bottle.driveC.appending(path: "windows/system32")
        try fm.createDirectory(at: system32, withIntermediateDirectories: true)
        #expect(!Recipe.msxml6.isInstalled(in: bottle))
        try Data("MZ…Wine builtin DLL…".utf8).write(to: system32.appending(path: "msxml6.dll"))
        #expect(!Recipe.msxml6.isInstalled(in: bottle))
        #expect(Recipe.msxml6.removeBuiltinCopies(in: bottle).map(\.lastPathComponent) == ["msxml6.dll"])
        try Data("MZ…Microsoft…".utf8).write(to: system32.appending(path: "msxml6.dll"))
        #expect(Recipe.msxml6.isInstalled(in: bottle))
        #expect(Recipe.msxml6.removeBuiltinCopies(in: bottle).isEmpty)
    }
}
