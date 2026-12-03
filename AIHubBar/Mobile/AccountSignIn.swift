import AppKit
import AuthenticationServices
import CryptoKit
import Foundation

// Asking Apple or Google who the person is (docs/specs/SPEC-accounts.md «Signing in»): the provider's page in the
// system's sign-in window gives an identity token carrying this device's nonce; the relay checks it and never sees a
// password. Google: PKCE and no client secret. Apple: its web sign-in with the Services ID — the system sheet needs an
// entitlement Apple does not give to apps signed with Developer ID (DECISIONS.md 2026-12-02) — and Apple's answer
// comes back through the relay's return address (protocol README «Accounts»).

enum AccountSignIn {
    enum Failure: Error, Equatable, Sendable {
        case cancelled
        case failed
    }

    @MainActor private static var web: WebSignIn?

    /// The provider's page in the system sign-in window; the link it ended on.
    @MainActor
    private static func callback(from url: URL, scheme: String) async -> Result<URL, Failure> {
        let flow = WebSignIn()
        web = flow
        defer { web = nil }
        return await flow.callback(from: url, scheme: scheme)
    }

    @MainActor
    static func googleToken(nonce: String) async -> Result<String, Failure> {
        let state = GoogleFlow.random(), verifier = GoogleFlow.random()
        guard let url = GoogleFlow.authorizationURL(nonce: nonce, state: state, challenge: GoogleFlow.challenge(verifier: verifier))
        else { return .failure(.failed) }
        let answer = await callback(from: url, scheme: GoogleFlow.scheme)
        guard case .success(let callback) = answer else { return answer.map { _ in "" } }
        guard let code = GoogleFlow.code(from: callback, state: state),
              let request = GoogleFlow.tokenRequest(code: code, verifier: verifier) else { return .failure(.failed) }
        let web = URLSession(configuration: .ephemeral)
        defer { web.finishTasksAndInvalidate() }
        guard let (data, response) = try? await web.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200,
              let token = GoogleFlow.identityToken(data) else {
            AppLog.error("Account: Google did not give an identity token")
            return .failure(.failed)
        }
        return .success(token)
    }

    /// `relay` is where Apple sends its answer: only the relay registered at Apple (the built-in one) will do.
    @MainActor
    static func appleToken(nonce: String, relay: String) async -> Result<String, Failure> {
        let state = GoogleFlow.random()
        guard let url = AppleFlow.authorizationURL(relay: relay, nonce: nonce, state: state) else { return .failure(.failed) }
        let answer = await callback(from: url, scheme: AppleFlow.scheme)
        guard case .success(let callback) = answer else { return answer.map { _ in "" } }
        switch AppleFlow.token(from: callback, state: state) {
        case .token(let token): return .success(token)
        case .cancelled: return .failure(.cancelled)
        case .none: return .failure(.failed)
        }
    }

    /// The window the sign-in sheet belongs to.
    @MainActor
    fileprivate static var anchor: NSWindow {
        NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible } ?? NSWindow()
    }
}

/// Apple's web sign-in as plain values.
enum AppleFlow {
    /// The Services ID «AI Hub Bar» at Apple, grouped with the App ID `com.demishev.aihubbar`; one of the audiences the
    /// relay accepts (`APPLE_AUDIENCES`). Its return URL there is the built-in relay's `/v1/account/apple/return`.
    static let clientID = "com.demishev.aihubbar.signin"
    /// The link the relay hands Apple's answer to: `aihubbar://signin/apple?state=…&id_token=…` (or `&error=1`).
    static let scheme = "aihubbar"

    enum Answer: Equatable {
        case token(String)
        case cancelled
        case none
    }

    /// `form_post` is the only answer Apple gives when the address is asked for, hence the relay in between.
    static func authorizationURL(relay: String, nonce: String, state: String) -> URL? {
        var parts = URLComponents(string: "https://appleid.apple.com/auth/authorize")
        parts?.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: relay + "/v1/account/apple/return"),
            URLQueryItem(name: "response_type", value: "code id_token"),
            URLQueryItem(name: "response_mode", value: "form_post"),
            URLQueryItem(name: "scope", value: "email"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "nonce", value: nonce),
        ]
        return parts?.url
    }

    /// What the relay handed back, when it answers this request (`state`).
    static func token(from callback: URL, state: String) -> Answer {
        guard callback.scheme == scheme, callback.host == "signin", callback.path == "/apple",
              let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems else { return .none }
        func one(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard let returned = one("state"), Libsodium.equal(Array(returned.utf8), Array(state.utf8)) else { return .none }
        if one("error") != nil { return .cancelled }
        guard let token = one("id_token"), !token.isEmpty, token.utf8.count <= 8192 else { return .none }
        return .token(token)
    }
}

/// Google's side as plain values, so the requests can be checked without a browser.
enum GoogleFlow {
    /// The OAuth client «AI Hub Bar (iOS and Mac)» of the Google Cloud project `ai-hub-bar`: public by design (an
    /// installed app keeps no secret), and the audience the relay accepts (`GOOGLE_AUDIENCES`).
    static let clientID = "780630112842-u2h7pgk1nkoin6v2sfou82t0cikihg7b.apps.googleusercontent.com"
    /// Google's custom scheme for an installed app: the client id backwards.
    static let scheme = "com.googleusercontent.apps.780630112842-u2h7pgk1nkoin6v2sfou82t0cikihg7b"
    static var redirect: String { scheme + ":/oauth2redirect" }

    static func random() -> String {
        Libsodium.base64URL(Libsodium.random(32))
    }

    /// PKCE: `BASE64URL(SHA256(verifier))`.
    static func challenge(verifier: String) -> String {
        Libsodium.base64URL(Array(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func authorizationURL(nonce: String, state: String, challenge: String) -> URL? {
        var parts = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")
        parts?.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirect),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "openid email"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "nonce", value: nonce),
        ]
        return parts?.url
    }

    /// The code Google sent back, when the answer is to this request (`state`) and is not an error.
    static func code(from callback: URL, state: String) -> String? {
        guard callback.scheme == scheme, let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems
        else { return nil }
        func one(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard one("error") == nil, let returned = one("state"), Libsodium.equal(Array(returned.utf8), Array(state.utf8)),
              let code = one("code"), !code.isEmpty, code.utf8.count <= 1024 else { return nil }
        return code
    }

    static func tokenRequest(code: String, verifier: String) -> URLRequest? {
        guard let url = URL(string: "https://oauth2.googleapis.com/token") else { return nil }
        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "code_verifier", value: verifier),
            URLQueryItem(name: "grant_type", value: "authorization_code"),
            URLQueryItem(name: "redirect_uri", value: redirect),
        ]
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        return request
    }

    /// The identity token of Google's answer; its access token is never used and is dropped here.
    static func identityToken(_ body: Data) -> String? {
        guard let token = (try? Mobile.parseJSON(Array(body)))?.object?["id_token"]?.string, !token.isEmpty,
              token.utf8.count <= 8192 else { return nil }
        return token
    }
}

@MainActor
final class WebSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    /// What the sign-in window calls when it is done. The system calls it on its own queue, not the main one, so it
    /// must not belong to the main actor: a closure written inside `callback(from:scheme:)` does, and the app stopped
    /// on the first real sign-in (2026-12-03).
    nonisolated static func completion(
        _ continuation: CheckedContinuation<Result<URL, AccountSignIn.Failure>, Never>
    ) -> @Sendable (URL?, (any Error)?) -> Void {
        { callback, error in
            if let callback {
                continuation.resume(returning: .success(callback))
            } else {
                let cancelled = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
                continuation.resume(returning: .failure(cancelled ? .cancelled : .failed))
            }
        }
    }

    func callback(from url: URL, scheme: String) async -> Result<URL, AccountSignIn.Failure> {
        let answer: Result<URL, AccountSignIn.Failure> = await withCheckedContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: url, callbackURLScheme: scheme, completionHandler: Self.completion(continuation))
            session.presentationContextProvider = self
            self.session = session
            if !session.start() { continuation.resume(returning: .failure(.failed)) }
        }
        session = nil
        return answer
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        AccountSignIn.anchor
    }
}
