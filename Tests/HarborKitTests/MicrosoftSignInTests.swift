import Foundation
import Synchronization
import Testing
@testable import HarborKit

/// Signing a bottle in to a Microsoft account (#97). Microsoft is played by the test, the Keychain by a store
/// in memory; every token and address here is made up.
@Suite struct MicrosoftSignInTests {
    /// Microsoft's token address: records what it is sent and answers with `answer`.
    final class Microsoft: Sendable {
        let bodies = Mutex<[String]>([])
        let answer: Mutex<String>
        init(_ answer: String) { self.answer = Mutex(answer) }

        var send: @Sendable (URLRequest) async throws -> (Data, Int) {
            { request in
                #expect(request.url?.absoluteString == "https://login.live.com/oauth20_token.srf")
                #expect(request.httpMethod == "POST")
                self.bodies.withLock { $0.append(String(decoding: request.httpBody ?? Data(), as: UTF8.self)) }
                return (Data(self.answer.withLock { $0 }.utf8), 200)
            }
        }
    }

    static let client = "11111111-2222-3333-4444-555555555555"
    static let scope = "https://augloop.office.com/v2/AugLoop.All openid profile"
    /// An id token whose middle part says `{"oid":"00000000-0000-0000-1234-56789abcdef0","email":"anna@example.com"}`.
    static let idToken = "head." + MicrosoftSignIn.base64URL(Data(#"{"oid":"00000000-0000-0000-1234-56789abcdef0","email":"anna@example.com"}"#.utf8)) + ".sig"
    static let granted = #"{"token_type":"bearer","expires_in":3600,"scope":"https://augloop.office.com/v2/AugLoop.All","access_token":"ACCESS+1","refresh_token":"REFRESH/1","id_token":"\#(idToken)","client_info":"SU5GTw"}"#
    static let redirect = URL(string: "https://login.live.com/oauth20_desktop.srf?code=M.C5_BAY.2%21abc&lc=1033")!

    let store = SignInStore.memory()
    func signIn(_ microsoft: Microsoft, bottle: String = "/bottles/a/prefix") -> MicrosoftSignIn {
        MicrosoftSignIn(store: store, key: bottle, send: microsoft.send)
    }
    let anna = MicrosoftSignIn.Session(refreshToken: "REFRESH/0", userName: "anna@example.com", accountID: "00000000-0000-0000-1234-56789abcdef0")

    // MARK: Signing in

    @Test func theSignInPageAsksForARefreshTokenAndFillsInTheAddress() {
        let request = MicrosoftSignIn.Request(mode: .interactive, clientID: Self.client, scope: Self.scope, hint: "anna@example.com")
        #expect(MicrosoftSignIn.signInAddress(request)?.absoluteString
                == "https://login.live.com/oauth20_authorize.srf?client_id=11111111-2222-3333-4444-555555555555"
                + "&scope=https%3A%2F%2Faugloop.office.com%2Fv2%2FAugLoop.All%20openid%20profile%20offline_access"
                + "&response_type=code&redirect_uri=https%3A%2F%2Flogin.live.com%2Foauth20_desktop.srf&client_info=1"
                + "&login_hint=anna%40example.com")
    }

    /// The old `service::` scopes get a refresh token anyway, and Microsoft refuses them with anything added.
    @Test func offlineAccessIsAddedOnlyWhereItIsNeeded() {
        #expect(MicrosoftSignIn.asked("service::officeapps.live.com::MBI_SSL") == "service::officeapps.live.com::MBI_SSL")
        #expect(MicrosoftSignIn.asked("openid offline_access") == "openid offline_access")
        #expect(MicrosoftSignIn.asked(Self.scope) == Self.scope + " offline_access")
    }

    @Test func aSignInExchangesItsCodeAndKeepsTheRefreshToken() async {
        let microsoft = Microsoft(Self.granted)
        let request = MicrosoftSignIn.Request(mode: .interactive, clientID: Self.client, scope: Self.scope)
        let reply = await signIn(microsoft).answer(request) { start in
            #expect(start.absoluteString.hasPrefix("https://login.live.com/oauth20_authorize.srf?client_id="))
            return Self.redirect
        }
        #expect(microsoft.bodies.withLock { $0 } == [
            "client_id=11111111-2222-3333-4444-555555555555&grant_type=authorization_code&code=M.C5_BAY.2%21abc"
            + "&redirect_uri=https%3A%2F%2Flogin.live.com%2Foauth20_desktop.srf"
            + "&scope=https%3A%2F%2Faugloop.office.com%2Fv2%2FAugLoop.All%20openid%20profile%20offline_access&client_info=1"])
        #expect(reply.status == .success)
        #expect(reply.userName == "anna@example.com")
        #expect(reply.accountID == "00000000-0000-0000-1234-56789abcdef0")
        // What Office is handed, field by field as the spike's stand-in wrote it.
        #expect(reply.token == "access_token=ACCESS%2B1&id_token=\(Self.idToken)&token_type=bearer"
                + "&scope=https%3A%2F%2Faugloop.office.com%2Fv2%2FAugLoop.All&client_info=SU5GTw&expires_in=3600")
        #expect(store.load("/bottles/a/prefix") == MicrosoftSignIn.Session(
            refreshToken: "REFRESH/1", userName: "anna@example.com", accountID: "00000000-0000-0000-1234-56789abcdef0"))
    }

    @Test func aClosedWindowOrARefusalIsACancelledSignIn() async {
        let microsoft = Microsoft(Self.granted)
        let request = MicrosoftSignIn.Request(mode: .interactive, clientID: Self.client, scope: Self.scope)
        #expect(await signIn(microsoft).answer(request) { _ in nil } == MicrosoftSignIn.Reply(status: .userCancel))
        let refused = URL(string: "https://login.live.com/oauth20_desktop.srf?error=access_denied&error_description=x")!
        #expect(MicrosoftSignIn.isRedirect(refused))
        #expect(await signIn(microsoft).answer(request) { _ in refused } == MicrosoftSignIn.Reply(status: .userCancel))
        #expect(microsoft.bodies.withLock { $0 }.isEmpty)
        #expect(store.load("/bottles/a/prefix") == nil)
    }

    /// Only the address the sign-in ends on stops the page: not the pages before it, not a look-alike.
    @Test func onlyTheLastAddressEndsASignIn() {
        #expect(MicrosoftSignIn.isRedirect(Self.redirect))
        #expect(!MicrosoftSignIn.isRedirect(URL(string: "https://login.live.com/oauth20_desktop.srf")!))
        #expect(!MicrosoftSignIn.isRedirect(URL(string: "https://login.live.com/oauth20_authorize.srf?code=1")!))
        #expect(!MicrosoftSignIn.isRedirect(URL(string: "https://login.live.com.example.org/oauth20_desktop.srf?code=1")!))
        #expect(!MicrosoftSignIn.isRedirect(URL(string: "https://example.org/?next=https://login.live.com/oauth20_desktop.srf?code=1")!))
    }

    /// Microsoft leaves `client_info` out for some scopes; Office needs the account's ids from it.
    @Test func aMissingClientInfoIsBuiltFromTheIdToken() async throws {
        let microsoft = Microsoft(#"{"access_token":"A","refresh_token":"R","id_token":"\#(Self.idToken)","expires_in":"1200"}"#)
        let request = MicrosoftSignIn.Request(mode: .interactive, clientID: Self.client, scope: "service::officeapps.live.com::MBI_SSL")
        let reply = await signIn(microsoft).answer(request) { _ in Self.redirect }
        let fields = MicrosoftSignIn.fields(reply.token)
        let info = try #require(fields["client_info"])
        #expect(MicrosoftSignIn.claims("x.\(info).y") as? [String: String]
                == ["uid": "00000000-0000-0000-1234-56789abcdef0", "utid": "9188040d-6c67-4c5b-b112-36a304b66dad"])
        #expect(fields["scope"] == "service::officeapps.live.com::MBI_SSL")
        #expect(fields["token_type"] == "bearer")
        #expect(fields["expires_in"] == "1200")
    }

    /// The program has its token, but there is nothing to stay signed in with.
    @Test func aSignInWithoutARefreshTokenKeepsNothing() async {
        let microsoft = Microsoft(#"{"access_token":"A","id_token":"\#(Self.idToken)"}"#)
        let request = MicrosoftSignIn.Request(mode: .interactive, clientID: Self.client, scope: Self.scope)
        #expect(await signIn(microsoft).answer(request) { _ in Self.redirect }.status == .success)
        #expect(store.load("/bottles/a/prefix") == nil)
    }

    // MARK: Without asking

    @Test func aSilentRequestWithNobodySignedInAsksNobody() async {
        let microsoft = Microsoft(Self.granted)
        let request = MicrosoftSignIn.Request(mode: .silent, clientID: Self.client, scope: Self.scope)
        #expect(await signIn(microsoft).answer(request) { _ in Self.redirect } == MicrosoftSignIn.Reply(status: .userInteractionRequired))
        #expect(microsoft.bodies.withLock { $0 }.isEmpty)
    }

    @Test func aSilentRequestIsAnsweredFromTheRefreshTokenAndKeepsTheNewOne() async throws {
        try store.save("/bottles/a/prefix", anna)
        let microsoft = Microsoft(#"{"access_token":"A2","refresh_token":"REFRESH/2","expires_in":3600}"#)
        let request = MicrosoftSignIn.Request(mode: .silent, clientID: Self.client, scope: "service::officeapps.live.com::MBI_SSL")
        let reply = await signIn(microsoft).answer(request) { _ in nil }
        #expect(microsoft.bodies.withLock { $0 } == [
            "client_id=11111111-2222-3333-4444-555555555555&grant_type=refresh_token"
            + "&scope=service%3A%3Aofficeapps.live.com%3A%3AMBI_SSL&client_info=1&refresh_token=REFRESH%2F0"])
        #expect(reply.status == .success)
        #expect(reply.userName == "anna@example.com")
        #expect(reply.accountID == anna.accountID)
        #expect(reply.token == "access_token=A2&token_type=bearer&scope=service%3A%3Aofficeapps.live.com%3A%3AMBI_SSL&expires_in=3600")
        #expect(store.load("/bottles/a/prefix")?.refreshToken == "REFRESH/2")
    }

    /// Signed out at Microsoft, or the password changed: the bottle's session is over too.
    @Test func aRefreshTokenMicrosoftNoLongerTakesMeansSigningInAgain() async throws {
        try store.save("/bottles/a/prefix", anna)
        let microsoft = Microsoft(#"{"error":"invalid_grant","error_description":"The user has signed out."}"#)
        let request = MicrosoftSignIn.Request(mode: .silent, clientID: Self.client, scope: Self.scope)
        #expect(await signIn(microsoft).answer(request) { _ in nil } == MicrosoftSignIn.Reply(status: .userInteractionRequired))
        #expect(store.load("/bottles/a/prefix") == nil)
        #expect(await signIn(microsoft).answer(.init(mode: .account)) { _ in nil }.status == .userInteractionRequired)
    }

    /// Another error, an answer that isn't one, or no network: an error, and the session stays.
    @Test func anErrorKeepsTheSession() async throws {
        try store.save("/bottles/a/prefix", anna)
        let request = MicrosoftSignIn.Request(mode: .silent, clientID: Self.client, scope: Self.scope)
        for answer in [#"{"error":"temporarily_unavailable"}"#, "<html>Bad Gateway</html>", "{}"] {
            #expect(await signIn(Microsoft(answer)).answer(request) { _ in nil } == MicrosoftSignIn.Reply(status: .providerError))
        }
        let offline = MicrosoftSignIn(store: store, key: "/bottles/a/prefix") { _ in throw URLError(.notConnectedToInternet) }
        #expect(await offline.answer(request) { _ in nil } == MicrosoftSignIn.Reply(status: .providerError))
        #expect(store.load("/bottles/a/prefix") == anna)
    }

    /// Only personal accounts are signed in here; a work account's provider is told to ask the user.
    @Test func aWorkAccountsProviderIsNotAnsweredSilently() async throws {
        try store.save("/bottles/a/prefix", anna)
        let microsoft = Microsoft(Self.granted)
        let request = MicrosoftSignIn.Request(mode: .silent, clientID: Self.client, scope: Self.scope, authority: "organizations")
        #expect(await signIn(microsoft).answer(request) { _ in nil } == MicrosoftSignIn.Reply(status: .userInteractionRequired))
        #expect(microsoft.bodies.withLock { $0 }.isEmpty)
        #expect(store.load("/bottles/a/prefix") == anna)
    }

    // MARK: The account

    @Test func whoIsSignedInAndSigningOut() async throws {
        let microsoft = Microsoft(Self.granted)
        try store.save("/bottles/a/prefix", anna)
        #expect(await signIn(microsoft).answer(.init(mode: .account)) { _ in nil }
                == MicrosoftSignIn.Reply(status: .success, userName: "anna@example.com", accountID: anna.accountID))
        // Another bottle has its own account, or none.
        #expect(await signIn(microsoft, bottle: "/bottles/b/prefix").answer(.init(mode: .account)) { _ in nil }.status == .userInteractionRequired)
        #expect(await signIn(microsoft, bottle: "/bottles/b/prefix").answer(.init(mode: .signOut)) { _ in nil }.status == .success)
        #expect(store.load("/bottles/a/prefix") == anna)
        #expect(await signIn(microsoft).answer(.init(mode: .signOut)) { _ in nil }.status == .success)
        #expect(store.load("/bottles/a/prefix") == nil)
        #expect(microsoft.bodies.withLock { $0 }.isEmpty)
    }

    @Test func aBottlesKeyIsItsPrefixHoweverItIsWritten() {
        #expect(SignInStore.key(prefix: URL(filePath: "/Users/anna/Bottles/Office/prefix/")) == "/Users/anna/Bottles/Office/prefix")
        #expect(SignInStore.key(prefix: URL(filePath: "/Users/anna/Bottles/Office/x/../prefix")) == "/Users/anna/Bottles/Office/prefix")
    }

    // MARK: The lines between the bottle and the helper

    @Test func aRequestIsReadFromItsLine() {
        #expect(MicrosoftSignIn.Request(form: "mode=interactive&client_id=\(Self.client)&scope=openid%20profile&hint=anna%40example.com\r\n")
                == MicrosoftSignIn.Request(mode: .interactive, clientID: Self.client, scope: "openid profile", hint: "anna@example.com"))
        #expect(MicrosoftSignIn.Request(form: "mode=silent&scope=a%26b%3Dc&authority=organizations")
                == MicrosoftSignIn.Request(mode: .silent, scope: "a&b=c", authority: "organizations"))
        #expect(MicrosoftSignIn.Request(form: "mode=sign-out")?.mode == .signOut)
        #expect(MicrosoftSignIn.Request(form: "mode=everything") == nil)
        #expect(MicrosoftSignIn.Request(form: "") == nil)
    }

    @Test func aReplyIsOneLineThatReadsBackAsItWas() {
        let reply = MicrosoftSignIn.Reply(status: .success, userName: "anna@example.com", accountID: "id-1", token: "access_token=A%2B1&scope=a%20b")
        #expect(reply.form == "status=0&user_name=anna%40example.com&account_id=id-1&token=access_token%3DA%252B1%26scope%3Da%2520b")
        #expect(MicrosoftSignIn.fields(reply.form)["token"] == reply.token)
        #expect(MicrosoftSignIn.Reply(status: .userInteractionRequired).form == "status=3")
        #expect(MicrosoftSignIn.Reply(form: reply.form + "\n") == reply)
        #expect(MicrosoftSignIn.Reply(form: "user_name=anna") == nil && MicrosoftSignIn.Reply(form: "status=2") == nil)
    }

    /// Harbor asks the helper the way the bottle does: the bottle in WINEPREFIX, one line in, one line out.
    @Test func harborAsksTheHelperAboutABottle() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appending(path: "harbor-signin-\(UUID().uuidString)")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let helper = base.appending(path: "helper")
        try """
        #!/bin/sh
        read -r request
        echo "noise" >&2
        case "$request $WINEPREFIX" in
        "mode=account /bottles/a/prefix") echo "status=0&user_name=anna%40example.com&account_id=id-1";;
        "mode=sign-out /bottles/a/prefix") echo "status=0";;
        "mode=account /bottles/silent/prefix") ;;
        *) echo "status=3";;
        esac
        """.write(to: helper, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)

        #expect(MicrosoftSignIn.ask(helper, .account, prefix: URL(filePath: "/bottles/a/prefix"))
                == MicrosoftSignIn.Reply(status: .success, userName: "anna@example.com", accountID: "id-1"))
        #expect(MicrosoftSignIn.ask(helper, .signOut, prefix: URL(filePath: "/bottles/a/prefix"))?.status == .success)
        #expect(MicrosoftSignIn.ask(helper, .account, prefix: URL(filePath: "/bottles/b/prefix"))?.status == .userInteractionRequired)
        #expect(MicrosoftSignIn.ask(helper, .account, prefix: URL(filePath: "/bottles/silent/prefix")) == nil)
        #expect(MicrosoftSignIn.ask(base.appending(path: "missing"), .account, prefix: URL(filePath: "/bottles/a/prefix")) == nil)
    }
}
