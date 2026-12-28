// SPDX-License-Identifier: AGPL-3.0-or-later
import AuthenticationServices
import CryptoKit
import SwiftUI

/// Current track and playback control through Spotify's web API. This also works while the iPhone is locked.
/// Sign-in with PKCE: the app knows neither a password nor a client secret.
@MainActor
final class Spotify: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    static let redirect = "cfdash://spotify"

    @Published private(set) var track: Track?
    @Published private(set) var signedIn = Secrets.read("spotify") != nil
    @Published private(set) var problem: String?
    @AppStorage("spotifyClient") var clientID = ""

    /// Only poll when the display is connected or the app is open.
    var wanted = false { didSet { if wanted, !oldValue { nextPoll = .distantPast } } }
    private var token: (value: String, until: Date)?
    private var nextPoll = Date.distantPast
    private var busy = false
    private var session: ASWebAuthenticationSession?

    // MARK: Sign in

    func signIn() {
        let id = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard id.count == 32, id.allSatisfy(\.isHexDigit) else {
            problem = tr("The client ID has 32 characters (digits and a to f).")
            return
        }
        problem = nil
        clientID = id
        let verifier = Self.random(64), state = Self.random(16)
        var c = URLComponents(string: "https://accounts.spotify.com/authorize")!
        c.queryItems = [
            .init(name: "client_id", value: id), .init(name: "response_type", value: "code"), .init(name: "redirect_uri", value: Self.redirect),
            .init(name: "code_challenge_method", value: "S256"), .init(name: "code_challenge", value: Self.base64(Data(SHA256.hash(data: Data(verifier.utf8))))),
            .init(name: "scope", value: "user-read-playback-state user-read-currently-playing user-modify-playback-state"), .init(name: "state", value: state),
        ]
        let s = ASWebAuthenticationSession(url: c.url!, callbackURLScheme: "cfdash") { [weak self] back, error in
            Task { @MainActor in
                guard let self else { return }
                self.session = nil
                let q = back.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
                func value(_ n: String) -> String? { q.first { $0.name == n }?.value }
                guard let code = value("code"), value("state") == state else {
                    if (error as? ASWebAuthenticationSessionError)?.code != .canceledLogin { self.problem = tr("Spotify did not confirm the sign-in.") }
                    return
                }
                let ok = await self.grant(["grant_type": "authorization_code", "code": code, "redirect_uri": Self.redirect, "client_id": id, "code_verifier": verifier])
                self.problem = ok ? nil : tr("Spotify rejected the sign-in. Please check the client ID and the redirect address.")
                self.nextPoll = .distantPast
            }
        }
        s.presentationContextProvider = self
        session = s
        s.start()
    }

    func signOut() {
        Secrets.write("spotify", nil)
        token = nil
        signedIn = false
        show(nil)
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
    }

    private func grant(_ form: [String: String]) async -> Bool {
        var r = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        r.httpMethod = "POST"
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let ok = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        r.httpBody = Data(form.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: ok) ?? "")" }.joined(separator: "&").utf8)
        guard let reply = try? await Net.fetch(r) else { return false }
        guard reply.status == 200, let o = (try? JSONSerialization.jsonObject(with: reply.data)) as? [String: Any], let t = o["access_token"] as? String else {
            logLine("[SPOTIFY] sign-in rejected (\(reply.status))")
            if reply.status == 400 || reply.status == 401, form["grant_type"] == "refresh_token" {
                signOut()
                problem = tr("Please sign in to Spotify again.")
            }
            return false
        }
        token = (t, Date().addingTimeInterval((o["expires_in"] as? Double ?? 3600) - 90))
        if let fresh = o["refresh_token"] as? String { Secrets.write("spotify", fresh) }
        signedIn = true
        return true
    }

    private func bearer() async -> String? {
        if let t = token, t.until > Date() { return t.value }
        guard let old = Secrets.read("spotify") else { return nil }
        return await grant(["grant_type": "refresh_token", "refresh_token": old, "client_id": clientID]) ? token?.value : nil
    }

    private func call(_ method: String, _ path: String) async -> Net.Reply? {
        guard let b = await bearer() else { return nil }
        var r = URLRequest(url: URL(string: "https://api.spotify.com/v1/me/player" + path)!)
        r.httpMethod = method
        r.setValue("Bearer \(b)", forHTTPHeaderField: "Authorization")
        guard let reply = try? await Net.fetch(r) else { return nil }
        if reply.status == 401 { token = nil }
        if reply.status == 429 { nextPoll = Date().addingTimeInterval(30) }
        return reply
    }

    // MARK: Track

    /// Called every second. Polls every 5 s, every 12 s when paused and right at the end of a track.
    func tick() {
        guard wanted, signedIn, !busy, Date() >= nextPoll else { return }
        busy = true
        Task {
            await poll()
            busy = false
        }
    }

    private func poll() async {
        nextPoll = Date().addingTimeInterval(8)
        guard let r = await call("GET", "?additional_types=episode") else { return }
        if r.status == 204 { show(nil); nextPoll = Date().addingTimeInterval(15); return }
        guard r.status == 200, let o = (try? JSONSerialization.jsonObject(with: r.data)) as? [String: Any], let item = o["item"] as? [String: Any] else { return }
        let album = item["album"] as? [String: Any], podcast = item["show"] as? [String: Any]
        var t = Track()
        t.id = item["uri"] as? String ?? ""
        t.title = item["name"] as? String ?? ""
        t.artist = podcast?["name"] as? String ?? (item["artists"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.joined(separator: ", ")
        t.album = album?["name"] as? String ?? ""
        t.playing = o["is_playing"] as? Bool ?? false
        t.duration = (item["duration_ms"] as? Double ?? 0) / 1000
        t.position = (o["progress_ms"] as? Double ?? 0) / 1000
        let same = track?.id == t.id
        // When paused the old time is kept, so the music card disappears after a minute.
        if same, !t.playing, let old = track, !old.playing { t.at = old.at }
        if same, let old = track { t.cover = old.cover; t.tint = old.tint; t.next = old.next }
        show(t)
        nextPoll = Date().addingTimeInterval(t.playing ? min(5, max(1, t.duration - t.position + 0.6)) : 12)
        if !same || t.cover == nil {
            let images = album?["images"] as? [[String: Any]] ?? item["images"] as? [[String: Any]] ?? []
            let best = images.min { abs(($0["width"] as? Double ?? 0) - 300) < abs(($1["width"] as? Double ?? 0) - 300) }
            if let u = best?["url"] as? String, let d = try? await Net.get(u), let i = UIImage(data: d)?.cgImage, track?.id == t.id {
                track?.cover = i
                track?.tint = Self.tint(i)
                show(track)
            }
        }
        if !same, let q = await call("GET", "/queue"), q.status == 200, track?.id == t.id,
           let list = ((try? JSONSerialization.jsonObject(with: q.data)) as? [String: Any])?["queue"] as? [[String: Any]], let n = list.first {
            let who = (n["artists"] as? [[String: Any]])?.first?["name"] as? String
            track?.next = [n["name"] as? String, who].compactMap { $0 }.joined(separator: " · ")
            show(track)
        }
    }

    func show(_ t: Track?) {
        track = t
        DashHub.shared.update { $0.track = t }
    }

    func toggle() { control("PUT", track?.playing == true ? "/pause" : "/play") }
    func next() { control("POST", "/next") }
    func previous() { control("POST", "/previous") }

    private func control(_ method: String, _ path: String) {
        Task {
            let r = await call(method, path)
            switch r?.status {
            case 200, 202, 204: problem = nil
            case 403: problem = tr("Playback control needs Spotify Premium.")
            case 404: problem = tr("Spotify is not playing on any device. Please start it there once.")
            default: problem = tr("Spotify is not reachable right now.")
            }
            try? await Task.sleep(for: .milliseconds(400))
            nextPoll = .distantPast
        }
    }

    /// Average cover colour, darkened so white text stays readable on it.
    private static func tint(_ i: CGImage) -> CGColor? {
        var px = [UInt8](repeating: 0, count: 4)
        guard let c = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: Draw.space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.interpolationQuality = .medium
        c.draw(i, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let top = max(1, CGFloat(px[0...2].max() ?? 1)), k = min(1, 105 / top) / 255
        return CGColor(srgbRed: CGFloat(px[0]) * k, green: CGFloat(px[1]) * k, blue: CGFloat(px[2]) * k, alpha: 1)
    }

    private static func random(_ n: Int) -> String {
        let set = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        var g = SystemRandomNumberGenerator()
        return String((0..<n).map { _ in set.randomElement(using: &g)! })
    }

    private static func base64(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

/// Small secrets in this iPhone's keychain.
enum Secrets {
    private static func base(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "cfdash.secrets", kSecAttrAccount as String: key]
    }
    static func read(_ key: String) -> String? {
        var q = base(key), out: CFTypeRef?
        q[kSecReturnData as String] = true
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func write(_ key: String, _ value: String?) {
        SecItemDelete(base(key) as CFDictionary)
        guard let value else { return }
        var q = base(key)
        q[kSecValueData as String] = Data(value.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }
}
