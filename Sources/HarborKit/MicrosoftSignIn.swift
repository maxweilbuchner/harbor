import Foundation

/// Signing a Windows program in to a personal Microsoft account (issue #97). Office asks Windows' account
/// broker for its tokens; in a bottle the stand-in for that broker starts `harbor-signin`, which hands one
/// request to `answer` and prints the reply. Everything secret stays on this side: the refresh token goes from
/// Microsoft to the Keychain (`SignInStore`) and back to Microsoft, never into the bottle.
///
/// Nothing here writes a log: tokens, one-time codes and the account's address are only ever in a request to
/// `login.live.com`, in the Keychain or in the reply.
public struct MicrosoftSignIn: Sendable {
    /// What the stand-in asks for, as one line of `name=value` pairs joined by `&`, values percent-encoded.
    public struct Request: Sendable, Equatable {
        public enum Mode: String, Sendable {
            /// A token without showing anything; "interaction required" when nobody is signed in.
            case silent
            /// A token after the user signed in in a window.
            case interactive
            /// Who is signed in, without a token.
            case account
            case signOut = "sign-out"
        }
        public var mode: Mode
        /// The asking program's own client id and scope, passed to Microsoft as they are.
        public var clientID: String
        public var scope: String
        /// The address the user already typed in the program, to fill the sign-in page's first field.
        public var hint: String
        /// The account provider's authority. Only `consumers` (personal accounts) is answered silently.
        public var authority: String

        public init(mode: Mode, clientID: String = "", scope: String = "", hint: String = "", authority: String = MicrosoftSignIn.consumers) {
            self.mode = mode
            self.clientID = clientID
            self.scope = scope
            self.hint = hint
            self.authority = authority
        }

        public init?(form: String) {
            let fields = MicrosoftSignIn.fields(form.trimmingCharacters(in: .whitespacesAndNewlines))
            guard let mode = fields["mode"].flatMap(Mode.init(rawValue:)) else { return nil }
            self.init(mode: mode, clientID: fields["client_id"] ?? "", scope: fields["scope"] ?? "",
                      hint: fields["hint"] ?? "", authority: fields["authority"] ?? MicrosoftSignIn.consumers)
        }
    }

    /// Windows' `WebTokenRequestStatus`, by its numbers.
    public enum Status: Int, Sendable {
        case success = 0
        case userCancel = 1
        case userInteractionRequired = 3
        case providerError = 5
    }

    public struct Reply: Sendable, Equatable {
        public var status: Status
        public var userName: String
        public var accountID: String
        /// What the program gets as its token: Microsoft's answer as `access_token=…&id_token=…&…`.
        public var token: String

        public init(status: Status, userName: String = "", accountID: String = "", token: String = "") {
            self.status = status
            self.userName = userName
            self.accountID = accountID
            self.token = token
        }

        /// A reply as the helper printed it.
        public init?(form: String) {
            let fields = MicrosoftSignIn.fields(form.trimmingCharacters(in: .whitespacesAndNewlines))
            guard let status = fields["status"].flatMap(Int.init).flatMap(Status.init(rawValue:)) else { return nil }
            self.init(status: status, userName: fields["user_name"] ?? "", accountID: fields["account_id"] ?? "",
                      token: fields["token"] ?? "")
        }

        /// One line for the stand-in, in the form of a `Request`.
        public var form: String {
            var out = "status=\(status.rawValue)"
            for (name, value) in [("user_name", userName), ("account_id", accountID), ("token", token)] where !value.isEmpty {
                out += "&\(name)=\(MicrosoftSignIn.encode(value))"
            }
            return out
        }
    }

    /// What is kept between requests: Microsoft's refresh token and whose it is.
    public struct Session: Codable, Sendable, Equatable {
        public var refreshToken: String
        public var userName: String
        public var accountID: String

        public init(refreshToken: String, userName: String, accountID: String) {
            self.refreshToken = refreshToken
            self.userName = userName
            self.accountID = accountID
        }
    }

    public static let consumers = "consumers"
    /// The tenant every personal Microsoft account is in.
    static let personalTenant = "9188040d-6c67-4c5b-b112-36a304b66dad"
    static let authorize = "https://login.live.com/oauth20_authorize.srf"
    static let token = URL(string: "https://login.live.com/oauth20_token.srf")!
    /// Where Microsoft sends a desktop program's sign-in when it is over. Nothing is served there; the
    /// address itself carries the one-time code.
    static let redirect = "https://login.live.com/oauth20_desktop.srf"

    // The sign-in window's words (`harbor-signin`), here so that scripts/update-strings.sh finds them.
    /// The helper program: inside Harbor.app (`Contents/Helpers/Harbor Sign-In.app`), or beside the running
    /// program in a development build. `$HARBOR_SIGNIN` names another in development builds only.
    public static func helper(environment: [String: String] = ProcessInfo.processInfo.environment, bundle: Bundle = .main) -> URL? {
        #if DEBUG
        // Development only: nothing in a user's environment may point a shipped app at another program.
        if let override = environment["HARBOR_SIGNIN"] { return URL(filePath: override) }
        #endif
        let candidates = [
            bundle.bundleURL.appending(path: "Contents/Helpers/Harbor Sign-In.app/Contents/MacOS/harbor-signin"),
            bundle.executableURL?.deletingLastPathComponent().appending(path: "harbor-signin"),
        ]
        return candidates.compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Asks `helper` about the bottle with `prefix` from the Mac side, the way the stand-in in the bottle does:
    /// who is signed in (`.account`), or to sign out (`.signOut`). Harbor can't look itself: only the helper
    /// reads the Keychain item. Waits for the helper, so not for the main thread. nil when it gave no answer.
    public static func ask(_ helper: URL, _ mode: Request.Mode, prefix: URL) -> Reply? {
        let process = Process()
        let (input, output) = (Pipe(), Pipe())
        process.executableURL = helper
        process.environment = ProcessInfo.processInfo.environment.merging(["WINEPREFIX": prefix.path]) { $1 }
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        try? input.fileHandleForWriting.write(contentsOf: Data("mode=\(mode.rawValue)\n".utf8))
        try? input.fileHandleForWriting.close()
        let answer = (try? output.fileHandleForReading.readToEnd()) ?? nil
        process.waitUntilExit()
        return answer.flatMap { Reply(form: String(decoding: $0, as: UTF8.self)) }
    }

    public static var windowTitle: String { String(localized: "Sign in to Microsoft", bundle: Strings.bundle) }
    public static func pageFailed(_ reason: String) -> String {
        String(localized: "Microsoft’s sign-in page couldn’t be loaded: \(reason)", bundle: Strings.bundle)
    }
    public static var menuTitles: (edit: String, cut: String, copy: String, paste: String, selectAll: String, close: String) {
        (String(localized: "Edit", bundle: Strings.bundle), String(localized: "Cut", bundle: Strings.bundle),
         String(localized: "Copy", bundle: Strings.bundle), String(localized: "Paste", bundle: Strings.bundle),
         String(localized: "Select All", bundle: Strings.bundle), String(localized: "Close Window", bundle: Strings.bundle))
    }

    /// Sends a request and gives back the answer's body and status. Tests answer themselves.
    public var send: @Sendable (URLRequest) async throws -> (Data, Int)
    public var store: SignInStore
    /// Whose session it is in the store: the bottle's (`SignInStore.key(prefix:)`).
    public var key: String

    public init(store: SignInStore, key: String, send: @escaping @Sendable (URLRequest) async throws -> (Data, Int) = MicrosoftSignIn.live) {
        self.store = store
        self.key = key
        self.send = send
    }

    /// Without cookies or a cache, like `HarborService.live`.
    public static let live: @Sendable (URLRequest) async throws -> (Data, Int) = { request in
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// Answers one request. `present` shows Microsoft's sign-in page at the address it is given and returns
    /// the address the page ended on (`isRedirect`), or nil when the user closed the window.
    public func answer(_ request: Request, present: @MainActor (URL) async -> URL?) async -> Reply {
        switch request.mode {
        case .account:
            guard let session = store.load(key) else { return Reply(status: .userInteractionRequired) }
            return Reply(status: .success, userName: session.userName, accountID: session.accountID)
        case .signOut:
            store.remove(key)
            return Reply(status: .success)
        case .silent:
            guard request.authority == Self.consumers, let session = store.load(key) else {
                return Reply(status: .userInteractionRequired)
            }
            let body = "client_id=\(Self.encode(request.clientID))&grant_type=refresh_token&scope=\(Self.encode(request.scope))"
                + "&client_info=1&refresh_token=\(Self.encode(session.refreshToken))"
            let reply = await exchange(body, request: request, known: session)
            // Microsoft no longer takes the refresh token (signed out everywhere, password changed): the
            // session is over, and asking who is signed in must not name the account any more.
            if reply.status == .userInteractionRequired { store.remove(key) }
            return reply
        case .interactive:
            guard let start = Self.signInAddress(request), let end = await present(start),
                  let code = Self.code(in: end) else { return Reply(status: .userCancel) }
            let body = "client_id=\(Self.encode(request.clientID))&grant_type=authorization_code&code=\(code)"
                + "&redirect_uri=\(Self.encode(Self.redirect))&scope=\(Self.encode(Self.asked(request.scope)))&client_info=1"
            return await exchange(body, request: request, known: nil)
        }
    }

    /// The scope to sign in with. Microsoft hands out a refresh token only when the sign-in asks for
    /// `offline_access` (the old `service::…` scopes get one anyway); without one nothing can answer the silent
    /// requests that follow.
    static func asked(_ scope: String) -> String {
        scope.contains("offline_access") || scope.contains("service::") ? scope : scope + " offline_access"
    }

    /// Microsoft's sign-in page for `request`.
    static func signInAddress(_ request: Request) -> URL? {
        var address = "\(authorize)?client_id=\(encode(request.clientID))&scope=\(encode(asked(request.scope)))"
            + "&response_type=code&redirect_uri=\(encode(redirect))&client_info=1"
        if !request.hint.isEmpty { address += "&login_hint=\(encode(request.hint))" }
        return URL(string: address)
    }

    /// Whether `address` is the one a sign-in ends on, with its code or with Microsoft's error.
    public static func isRedirect(_ address: URL) -> Bool {
        guard address.absoluteString.split(separator: "?", maxSplits: 1).first.map(String.init) == redirect,
              let query = address.query(percentEncoded: true) else { return false }
        let names = fields(query).keys
        return names.contains("code") || names.contains("error")
    }

    /// The one-time code in the address a sign-in ended on, still percent-encoded.
    static func code(in address: URL) -> String? {
        guard isRedirect(address), let query = address.query(percentEncoded: true) else { return nil }
        for pair in query.split(separator: "&") where pair.hasPrefix("code=") { return String(pair.dropFirst(5)) }
        return nil
    }

    /// Posts `body` to Microsoft's token address and turns the answer into a reply, keeping the refresh token.
    /// `known` is the session a silent request came with; a sign-in starts a new one.
    private func exchange(_ body: String, request: Request, known: Session?) async -> Reply {
        var post = URLRequest(url: Self.token)
        post.httpMethod = "POST"
        post.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        post.httpBody = Data(body.utf8)
        guard let (data, _) = try? await send(post),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return Reply(status: .providerError) }
        func text(_ name: String) -> String? {
            (json[name] as? String) ?? (json[name] as? NSNumber)?.stringValue
        }
        if let error = text("error") {
            return Reply(status: error == "invalid_grant" || error == "interaction_required" ? .userInteractionRequired : .providerError)
        }
        guard let access = text("access_token") else { return Reply(status: .providerError) }
        let idToken = text("id_token")
        let claims = idToken.map(Self.claims) ?? [:]
        let accountID = (claims["oid"] as? String) ?? text("user_id")
        // Office reads the account's two ids out of `client_info`. Microsoft leaves it out for some scopes;
        // the id token names the same account.
        let clientInfo = text("client_info") ?? accountID.map {
            Self.base64URL(Data(#"{"uid":"\#($0)","utid":"\#((claims["tid"] as? String) ?? Self.personalTenant)"}"#.utf8))
        }

        var token = "access_token=\(Self.encode(access))"
        if let idToken { token += "&id_token=\(Self.encode(idToken))" }
        token += "&token_type=\(Self.encode(text("token_type") ?? "bearer"))&scope=\(Self.encode(text("scope") ?? request.scope))"
        if let clientInfo { token += "&client_info=\(Self.encode(clientInfo))" }
        token += "&expires_in=\(text("expires_in") ?? "3600")"

        let name = (claims["email"] as? String) ?? (claims["preferred_username"] as? String)
        var session = known ?? Session(refreshToken: "", userName: request.hint, accountID: accountID ?? "")
        if let name { session.userName = name }
        if let refresh = text("refresh_token") { session.refreshToken = refresh }
        // Without a refresh token there is no session to keep: the program has its token for now, and the
        // next silent request says that the user has to sign in.
        if !session.refreshToken.isEmpty { try? store.save(key, session) }
        return Reply(status: .success, userName: session.userName, accountID: session.accountID, token: token)
    }

    /// What an id token says about its account: the middle one of its three parts, not verified (it came
    /// straight from Microsoft over TLS and decides nothing but a name to show).
    static func claims(_ idToken: String) -> [String: Any] {
        let parts = idToken.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return [:] }
        var base64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let data = Data(base64Encoded: base64) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")

    /// Percent-encoded, everything but letters, digits and `-_.~`.
    static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    /// The pairs of a `name=value&name=value` line, values decoded.
    static func fields(_ form: String) -> [String: String] {
        var out: [String: String] = [:]
        for pair in form.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            out[String(parts[0])] = parts.count > 1 ? (String(parts[1]).removingPercentEncoding ?? "") : ""
        }
        return out
    }
}
