import Foundation
import Testing
@testable import AIHubBar

/// The account's wire on the Mac (protocol README «Accounts»): the nonce asked of Apple and Google, what the relay's
/// answers are read as, the knock's sealed code, and Google's requests.
struct MobileAccountTests {
    private func bytes(_ text: String) -> [UInt8] { Mobile.utf8(text) }

    /// The relay computes the same: `sha256("aihubbar:signin:" + device)` in lower-case hex (`relay/src/oidc.ts`).
    @Test func nonceNamesTheDevice() {
        let nonce = Mobile.signInNonce(device: "0123456789abcdef")
        // Both from `printf … | shasum -a 256`.
        #expect(nonce == "6ebb3c85f3c3bb9b45e073a71ab05800a6dea77ec08151e4b82b39c71b556c76")
        #expect(Mobile.signInNonce(device: "") == "84eddeb0713de457c139e0981ca515e61e7db660dad18a80bc6c86ee57065f59")
        #expect(nonce != Mobile.signInNonce(device: "0123456789abcdee"))
    }

    @Test func signInAnswer() {
        let good = Mobile.parseSignIn(bytes(#"{"account":"abcdefghijklmnopqrstuv","email":"a@b.c"}"#))
        #expect(good?.account == "abcdefghijklmnopqrstuv")
        #expect(good?.email == "a@b.c")
        #expect(Mobile.parseSignIn(bytes(#"{"account":"abcdefghijklmnopqrstuv","email":null}"#))?.email == nil)
        #expect(Mobile.parseSignIn(bytes(#"{"account":"short"}"#)) == nil)
        #expect(Mobile.parseSignIn(bytes(#"{"account":"abcdefghijklmnopqrstu/"}"#)) == nil)
    }

    @Test func accountView() throws {
        let body = #"""
        {"account":"abcdefghijklmnopqrstuv","sign_ins":[{"provider":"apple","email":"a@b.c"},{"provider":"google","email":null}],
         "devices":[{"device":"0123456789abcdef","platform":"macos","name":"Mac mini","added":1764420000000,"seen":1764423600000,"self":true},
                    {"device":"fedcba9876543210","platform":"ios","name":"iPad","added":1764420000000,"seen":1764420000000,"self":false},
                    {"device":"NOT-A-DEVICE","platform":"ios","name":"x","added":1,"seen":1,"self":false}]}
        """#
        let view = try #require(Mobile.parseAccount(bytes(body)))
        #expect(view.signIns == [Mobile.AccountSignIn(provider: "apple", email: "a@b.c"),
                                 Mobile.AccountSignIn(provider: "google", email: nil)])
        #expect(view.devices.map(\.name) == ["Mac mini", "iPad"])
        #expect(view.devices[0].isSelf && view.devices[0].isComputer)
        #expect(!view.devices[1].isSelf && !view.devices[1].isComputer)
        #expect(view.devices[0].seen == Date(timeIntervalSince1970: 1_764_423_600))
        #expect(Mobile.parseAccount(bytes(#"{"sign_ins":[]}"#)) == nil)
    }

    @Test func deviceName() {
        #expect(Mobile.accountName("Mac mini — Олег") == "Mac mini — Олег")
        #expect(Mobile.accountName(" two\nlines ") == "two lines")
        #expect(Mobile.accountName("") == "Mac")
        #expect(Mobile.accountName(String(repeating: "я", count: 100)).utf8.count <= 128)
    }

    @Test func notices() {
        #expect(Mobile.accountNotice(bytes(#"{"account":"knock","id":"00112233445566778899aabbccddeeff"}"#)) == "knock")
        #expect(Mobile.accountNotice(bytes(#"{"account":"devices"}"#)) == "devices")
        #expect(Mobile.accountNotice(bytes(#"{"relay":"presence"}"#)) == nil)
        #expect(Mobile.accountNotice(bytes("not json")) == nil)
    }

    /// The knocked computer's code reaches the knocker alone: sealed to its fresh key, opened with it, refused for
    /// any other key and for anything that is not a pairing code.
    @Test func knockAnswerIsSealedToTheKnocker() throws {
        let hub = Mobile.KeyPair.generate()
        let code = try Mobile.OpenCode.make(
            hubID: "fedcba9876543210", hub: hub, name: "Mac mini", relay: "https://relay.example", lan: [], now: 1_764_420_000)
        let knocker = Libsodium.kxKeyPair(), other = Libsodium.kxKeyPair()

        let knocks = Mobile.parseKnocks(bytes(#"""
        {"knocks":[{"id":"00112233445566778899aabbccddeeff","from":"0123456789abcdef","name":"iPad","platform":"ios",
                    "key":"\#(Libsodium.base64URL(knocker.publicKey))","at":1764420000000},
                   {"id":"bad","from":"0123456789abcdef","name":"x","platform":"ios","key":"AAAA","at":1}]}
        """#))
        #expect(knocks.count == 1)
        let knock = try #require(knocks.first)
        #expect(knock.name == "iPad" && knock.key == knocker.publicKey)

        let sealed = try #require(Mobile.sealKnockAnswer(url: code.url, key: knock.key))
        #expect(sealed.utf8.count >= 64 && sealed.utf8.count <= 2048) // the relay's `KNOCK_SEALED`
        #expect(Mobile.openKnockAnswer(sealed: sealed, publicKey: knocker.publicKey, secretKey: knocker.secretKey) == code.url)
        #expect(Mobile.openKnockAnswer(sealed: sealed, publicKey: other.publicKey, secretKey: other.secretKey) == nil)

        let notACode = try #require(Mobile.sealKnockAnswer(url: "https://example.com/", key: knocker.publicKey))
        #expect(Mobile.openKnockAnswer(sealed: notACode, publicKey: knocker.publicKey, secretKey: knocker.secretKey) == nil)
    }

    // MARK: Google

    /// RFC 7636, appendix B.
    @Test func pkceChallenge() {
        #expect(GoogleFlow.challenge(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
            == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    @Test func googleAuthorizationRequest() throws {
        let url = try #require(GoogleFlow.authorizationURL(nonce: "n0nce", state: "st4te", challenge: "ch4llenge"))
        #expect(url.host == "accounts.google.com")
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        func one(_ name: String) -> String? { items.first { $0.name == name }?.value }
        #expect(one("client_id") == GoogleFlow.clientID)
        #expect(one("redirect_uri") == GoogleFlow.scheme + ":/oauth2redirect")
        #expect(one("response_type") == "code")
        #expect(one("scope") == "openid email")
        #expect(one("code_challenge_method") == "S256")
        #expect(one("nonce") == "n0nce" && one("state") == "st4te" && one("code_challenge") == "ch4llenge")
        // The scheme is the client id backwards, as Google gives it to an installed app.
        #expect(GoogleFlow.scheme.split(separator: ".").reversed().joined(separator: ".") == GoogleFlow.clientID)
    }

    @Test func googleCallback() throws {
        func callback(_ query: String) throws -> URL { try #require(URL(string: GoogleFlow.scheme + ":/oauth2redirect?" + query)) }
        #expect(GoogleFlow.code(from: try callback("state=st4te&code=4/abc"), state: "st4te") == "4/abc")
        #expect(GoogleFlow.code(from: try callback("state=other&code=4/abc"), state: "st4te") == nil)
        #expect(GoogleFlow.code(from: try callback("state=st4te&error=access_denied"), state: "st4te") == nil)
        #expect(GoogleFlow.code(from: try #require(URL(string: "https://evil.example/?state=st4te&code=4/abc")), state: "st4te") == nil)
    }

    @Test func googleTokenRequest() throws {
        let request = try #require(GoogleFlow.tokenRequest(code: "4/a+b", verifier: "v3rifier"))
        #expect(request.url?.absoluteString == "https://oauth2.googleapis.com/token")
        #expect(request.httpMethod == "POST")
        let body = try #require(request.httpBody.flatMap { String(data: $0, encoding: .utf8) })
        #expect(body.contains("grant_type=authorization_code"))
        #expect(body.contains("code=4/a%2Bb"))
        #expect(body.contains("code_verifier=v3rifier"))
        #expect(!body.contains("client_secret"))
        #expect(GoogleFlow.identityToken(Data(#"{"access_token":"a","id_token":"x.y.z"}"#.utf8)) == "x.y.z")
        #expect(GoogleFlow.identityToken(Data(#"{"access_token":"a"}"#.utf8)) == nil)
    }

    // MARK: Apple

    @Test func appleAuthorizationRequest() throws {
        let url = try #require(AppleFlow.authorizationURL(relay: "https://relay.example", nonce: "n0nce", state: "st4te"))
        #expect(url.host == "appleid.apple.com" && url.path == "/auth/authorize")
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        func one(_ name: String) -> String? { items.first { $0.name == name }?.value }
        #expect(one("client_id") == "com.demishev.aihubbar.signin")
        #expect(one("redirect_uri") == "https://relay.example/v1/account/apple/return")
        #expect(one("response_type") == "code id_token")
        #expect(one("response_mode") == "form_post")
        #expect(one("scope") == "email")
        #expect(one("nonce") == "n0nce" && one("state") == "st4te")
    }

    /// What the relay hands back (`relay/src/oidc.ts`, `appleReturn`).
    @Test func appleCallback() throws {
        func link(_ text: String) throws -> URL { try #require(URL(string: text)) }
        #expect(AppleFlow.token(from: try link("aihubbar://signin/apple?state=st4te&id_token=aaa.bbb.ccc"), state: "st4te") == .token("aaa.bbb.ccc"))
        #expect(AppleFlow.token(from: try link("aihubbar://signin/apple?state=st4te&error=1"), state: "st4te") == .cancelled)
        #expect(AppleFlow.token(from: try link("aihubbar://signin/apple?state=other&id_token=aaa.bbb.ccc"), state: "st4te") == .none)
        #expect(AppleFlow.token(from: try link("aihubbar://pair?state=st4te&id_token=aaa.bbb.ccc"), state: "st4te") == .none)
        #expect(AppleFlow.token(from: try link("https://evil.example/signin/apple?state=st4te&id_token=aaa.bbb.ccc"), state: "st4te") == .none)
        #expect(AppleFlow.token(from: try link("aihubbar://signin/apple?state=st4te"), state: "st4te") == .none)
    }

    /// The hub has one open code: it goes to the knock the person is waiting on, not to one left behind.
    @Test func theNewestKnockIsAnsweredFirst() {
        let key = [UInt8](repeating: 7, count: 32)
        let old = Mobile.Knock(id: "a", from: "0123456789abcdef", name: "iPad", platform: "ios", key: key, at: 1000)
        let new = Mobile.Knock(id: "b", from: "fedcba9876543210", name: "Mac mini", platform: "macos", key: key, at: 2000)
        #expect(Mobile.nextKnock([old, new], answered: []) == new)
        #expect(Mobile.nextKnock([new, old], answered: []) == new)
        #expect(Mobile.nextKnock([old, new], answered: ["b"]) == old)
        #expect(Mobile.nextKnock([old, new], answered: ["a", "b"]) == nil)
        let read = Mobile.parseKnocks(Mobile.utf8(#"{"knocks":[{"id":"\#(String(repeating: "ab", count: 16))","from":"0123456789abcdef","name":"iPad","platform":"ios","key":"\#(Libsodium.base64URL(key))","at":1796290000000}]}"#))
        #expect(read.first?.at == 1_796_290_000_000)
    }

    /// A socket nobody answers on is told apart, so the Mac opens a new one instead of waiting on it for ever.
    @Test @MainActor func aDeadSocketDoesNotAnswerThePing() async throws {
        let task = URLSession(configuration: .ephemeral).webSocketTask(with: try #require(URL(string: "ws://127.0.0.1:1/")))
        task.resume()
        #expect(await MobileAccount.answersPing(task, within: 3) == false)
        task.cancel(with: .goingAway, reason: nil)
    }

    /// The relay is down (500 to everything: its free plan's daily limit): the account's socket waits out the pause
    /// shared with every socket to the relay, with no refresh after the refused try (both were tried every few seconds).
    @Test @MainActor func theAccountsSocketWaitsWhileTheRelayIsDown() async throws {
        let server = try RefusingRelay(status: 500)
        defer { server.stop() }
        let url = "http://127.0.0.1:\(try await server.start())"
        let folder = FileManager.default.temporaryDirectory.appending(path: "account-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let suite = "account-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let account = String(repeating: "a", count: 22)
        let saved = MobileAccount.Saved(relay: try #require(Mobile.RelaySetting.url), account: account, email: nil)
        defaults.set(Mobile.RelayKeychain.encoded(saved), forKey: MobileAccount.key)
        let auth = Mobile.RelayAuth(url: url, device: "0123456789abcdef", token: "token-1")
        let outage = Mobile.RelayOutage()
        let model = MobileAccount(
            phones: MobilePhones(store: Mobile.PairingStore(folder: folder, machine: "MAC-A")), defaults: defaults,
            downPause: .init(first: .seconds(600), cap: .seconds(600)), outage: outage, relayAuth: { _ in auth })
        #expect(model.isSignedIn)
        model.start()
        defer { model.stopListening() }
        for _ in 0..<100 where outage.pausedUntil(url) == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(outage.pausedUntil(url) != nil)
        // Earlier: the next try after 4 s, and a refresh right after each refused one.
        try await Task.sleep(for: .seconds(5))
        #expect(server.upgrades == 1)
        #expect(server.calls.filter { $0 == "/v1/accounts/\(account)" }.count <= 1, "only the launch's refresh")
    }

    /// The sign-in window answers on its own queue: an answer that belongs to the main actor stops the app there.
    @Test @MainActor func signInWindowAnswersOffTheMainQueue() async throws {
        let link = try #require(URL(string: "aihubbar://signin/apple?state=st4te&id_token=aaa.bbb.ccc"))
        let done: Result<URL, AccountSignIn.Failure> = await withCheckedContinuation { continuation in
            let answer = WebSignIn.completion(continuation)
            DispatchQueue.global().async { answer(link, nil) }
        }
        #expect(done == .success(link))
        let failed: Result<URL, AccountSignIn.Failure> = await withCheckedContinuation { continuation in
            let answer = WebSignIn.completion(continuation)
            DispatchQueue.global().async { answer(nil, nil) }
        }
        #expect(failed == .failure(.failed))
    }
}
