import LinkCore
import SwiftUI
import WebKit

/// The hidden browser. It holds your YouTube Music sign-in, and asks for your pages (Home,
/// your library, your playlists) from inside music.youtube.com itself, so the app's own code
/// never handles the cookies or the password. Nothing of it leaves this iPhone.
@MainActor
final class YouTubeAccount: NSObject, ObservableObject {
    enum Phase: Equatable { case starting, signedOut, signingIn, ready, failed }

    @Published private(set) var phase = Phase.starting
    /// The account's name, as last seen.
    @Published private(set) var name = UserDefaults.standard.string(forKey: "youtube name")
    /// Signed in, or was the last time and hasn't been found otherwise yet.
    @Published private(set) var signedIn = UserDefaults.standard.bool(forKey: "youtube signed in") {
        didSet { UserDefaults.standard.set(signedIn, forKey: "youtube signed in") }
    }
    /// The site on screen while signing in, so it's clear whose page asks for the password.
    @Published private(set) var host = ""

    /// Made only for a sign-in: without one, no browser runs.
    private(set) lazy var web = makeWeb()
    /// Whether signing in again unseen was tried since the app opened.
    private var reconnected = false
    private static let music = URL(string: "https://music.youtube.com/")!
    private static let signIn = URL(string: "https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fmusic.youtube.com%2F")!

    override init() {
        super.init()
        if signedIn { start() } else { phase = .signedOut }
    }

    private func makeWeb() -> WKWebView {
        let config = WKWebViewConfiguration()
        // Kept between launches, in this app's own storage on the iPhone.
        config.websiteDataStore = .default()
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.allowsInlineMediaPlayback = true
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = self
        web.uiDelegate = self
        return web
    }

    private func start() {
        phase = .starting
        web.load(URLRequest(url: Self.music, timeoutInterval: 30))
    }

    func beginSignIn() {
        phase = .signingIn
        web.load(URLRequest(url: Self.signIn, timeoutInterval: 30))
    }

    /// The sign-in was closed before it was done.
    func cancelSignIn() {
        guard phase != .ready else { return }
        web.stopLoading()
        if signedIn { start() } else { phase = .signedOut }
    }

    func signOut() async {
        web.stopLoading()
        signedIn = false
        phase = .signedOut
        name = nil
        UserDefaults.standard.removeObject(forKey: "youtube name")
        await web.configuration.websiteDataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        web.load(URLRequest(url: URL(string: "about:blank")!))
    }

    /// The page didn't load without a connection: it does now.
    func netCameBack() {
        if signedIn, phase == .failed { start() }
    }

    /// For `YouTube`: an endpoint's answer as the signed-in account, nil when nobody is.
    func answer(_ endpoint: String, _ body: [String: String]) async throws -> Data? {
        guard signedIn else { return nil }
        if phase == .failed { start() }
        // Just opened: the page takes a moment.
        for _ in 0 ..< 60 where phase == .starting { try await Task.sleep(for: .milliseconds(200)) }
        guard phase == .ready else {
            if !signedIn { return nil }
            throw LinkError.refused("YouTube Music didn't open. Pull down to try again.")
        }
        return try await ask(endpoint, body)
    }

    private func findName() async {
        guard let data = try? await ask("account/account_menu", [:]), let found = YouTube.accountName(in: data) else { return }
        name = found
        UserDefaults.standard.set(found, forKey: "youtube name")
    }

    // MARK: - Asking

    /// Runs in the page. It uses the page's own settings, and signs the request the way the
    /// site does.
    private static let request = """
    const get = (k) => window.ytcfg.get(k);
    const context = JSON.parse(JSON.stringify(get('INNERTUBE_CONTEXT')));
    const origin = location.origin;
    const cookie = (name) => {
        const all = document.cookie.split('; ').find((c) => c.startsWith(name + '='));
        return all ? all.slice(name.length + 1) : null;
    };
    const time = Math.floor(Date.now() / 1000);
    const signed = [];
    for (const [scheme, name] of [['SAPISIDHASH', 'SAPISID'], ['SAPISID1PHASH', '__Secure-1PAPISID'], ['SAPISID3PHASH', '__Secure-3PAPISID']]) {
        const value = cookie(name);
        if (!value) continue;
        const bytes = new TextEncoder().encode(`${time} ${value} ${origin}`);
        const sum = new Uint8Array(await crypto.subtle.digest('SHA-1', bytes));
        signed.push(`${scheme} ${time}_${Array.from(sum, (b) => b.toString(16).padStart(2, '0')).join('')}`);
    }
    const headers = {
        'Content-Type': 'application/json',
        'X-Origin': origin,
        'X-Goog-AuthUser': String(get('SESSION_INDEX') || 0),
        'X-YouTube-Client-Name': String(get('INNERTUBE_CONTEXT_CLIENT_NAME') || 67),
        'X-YouTube-Client-Version': String(get('INNERTUBE_CONTEXT_CLIENT_VERSION') || context.client.clientVersion),
    };
    if (signed.length) headers['Authorization'] = signed.join(' ');
    if (get('DELEGATED_SESSION_ID')) headers['X-Goog-PageId'] = get('DELEGATED_SESSION_ID');
    if (get('VISITOR_DATA')) headers['X-Goog-Visitor-Id'] = get('VISITOR_DATA');
    const stop = new AbortController();
    const timer = setTimeout(() => stop.abort(), 20000);
    try {
        const answer = await fetch(`/youtubei/v1/${endpoint}?prettyPrint=false`, {
            method: 'POST', credentials: 'include', headers, signal: stop.signal,
            body: JSON.stringify({ ...body, context }),
        });
        return { status: answer.status, signed: signed.length, text: await answer.text() };
    } finally {
        clearTimeout(timer);
    }
    """

    private func ask(_ endpoint: String, _ body: [String: String]) async throws -> Data {
        guard web.url?.host == Self.music.host else { throw LinkError.refused("YouTube Music didn't open. Pull down to try again.") }
        let answer = try await run(Self.request, ["endpoint": endpoint, "body": body])
        guard let answer = answer as? [String: Any], let status = answer["status"] as? Int, let text = answer["text"] as? String else {
            throw LinkError.refused("YouTube Music gave an answer this app doesn't know.")
        }
        guard status == 200 else { throw LinkError.refused("YouTube Music refused (HTTP \(status)). Try again in a moment.") }
        return Data(text.utf8)
    }

    /// Off screen iOS can freeze the browser, and it would never answer: waited for 25 s at most.
    private func run(_ script: String, _ arguments: [String: Any]) async throws -> Any? {
        final class Once { var done = false }
        let once = Once()
        return try await withCheckedThrowingContinuation { (go: CheckedContinuation<Any?, Error>) in
            Task { @MainActor in
                let result: Result<Any?, Error>
                do {
                    result = .success(try await web.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: .page))
                } catch {
                    // A page's own error can quote addresses: it isn't shown.
                    result = .failure(LinkError.refused("YouTube Music didn't answer. Try again in a moment."))
                }
                if !once.done { once.done = true; go.resume(with: result) }
            }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(25))
                if !once.done { once.done = true; go.resume(throwing: LinkError.refused("YouTube Music didn't answer. Try again in a moment.")) }
            }
        }
    }

    // MARK: - Where the browser is

    /// Whether the page says it's signed in; nil when it doesn't say within a few seconds.
    private func saysSignedIn() async -> Bool? {
        for _ in 0 ..< 20 {
            let said = try? await run(
                "return window.ytcfg && ytcfg.get && ytcfg.get('INNERTUBE_CONTEXT') ? (ytcfg.get('LOGGED_IN') ? 'yes' : 'no') : 'wait';",
                [:]) as? String
            if said == "yes" { return true }
            if said == "no" { return false }
            try? await Task.sleep(for: .milliseconds(300))
        }
        return nil
    }

    private func arrived() async {
        guard let url = web.url else { return }
        host = url.host ?? ""
        guard phase == .starting || phase == .signingIn else { return }
        guard url.host == Self.music.host else {
            // Such as YouTube's cookie question: it can be answered while signing in.
            if phase == .starting {
                // Google's pages pass one to the next: only one that stays is a question.
                try? await Task.sleep(for: .seconds(3))
                if phase == .starting, web.url == url, !web.isLoading {
                    signedIn = false
                    phase = .signedOut
                }
            }
            return
        }
        let answer = await saysSignedIn()
        // It may have gone elsewhere, or been cancelled, while it was asked.
        guard web.url?.host == Self.music.host, phase == .starting || phase == .signingIn else { return }
        switch answer {
        case true?:
            reconnected = false
            phase = .ready
            signedIn = true
            await findName()
            await lighten()
        case false?:
            guard phase == .starting else { return }
            // Google can remember the sign-in when YouTube Music doesn't: ask it once, unseen.
            if signedIn, !reconnected {
                reconnected = true
                web.load(URLRequest(url: Self.signIn, timeoutInterval: 30))
            } else {
                signedIn = false
                phase = .signedOut
            }
        case nil:
            if phase == .starting { phase = .failed }
        }
    }

    /// Only the page's settings and sign-in are used: the site drawn behind the app would keep
    /// the iPhone busy, so what it draws is taken out.
    private func lighten() async {
        guard phase == .ready, web.url?.host == Self.music.host else { return }
        _ = try? await run("document.querySelector('ytmusic-app')?.remove(); return true;", [:])
    }

    private func couldntLoad(_ error: Error) {
        let e = error as NSError
        // A page replaced by the next one, or a link that isn't a web page: not a failure.
        if e.domain == NSURLErrorDomain, e.code == NSURLErrorCancelled { return }
        if e.domain == "WebKitErrorDomain", e.code == 102 { return }
        if phase == .starting || phase == .signingIn { phase = .failed }
    }
}

extension YouTubeAccount: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        host = webView.url?.host ?? ""
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { await arrived() }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { couldntLoad(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { couldntLoad(error) }

    /// Web pages only: nothing on them opens another app.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        ["https", "about"].contains(action.request.url?.scheme?.lowercased() ?? "") ? .allow : .cancel
    }

    /// iOS ended the browser to free memory.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if phase == .signingIn { beginSignIn() } else if signedIn { start() }
    }

    /// A link for a new window opens in this one.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil, action.request.url?.scheme == "https" { webView.load(action.request) }
        return nil
    }
}

/// Always on screen while signed in, under the app's pages: iOS puts one that's nowhere to sleep.
struct HiddenBrowser: View {
    @EnvironmentObject var youtube: YouTubeAccount

    var body: some View {
        if youtube.signedIn, youtube.phase != .signingIn {
            Browser(web: youtube.web).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

private struct Browser: UIViewRepresentable {
    let web: WKWebView

    /// In a view of its own: the one web view moves between here and the sign-in page.
    func makeUIView(context: Context) -> UIView {
        let box = UIView()
        web.frame = box.bounds
        web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        box.addSubview(web)
        return box
    }

    func updateUIView(_ view: UIView, context: Context) {}
}

/// Google's own sign-in page, with whose it is always in view.
struct YouTubeSignIn: View {
    @EnvironmentObject var youtube: YouTubeAccount
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if youtube.phase == .failed {
                    ContentUnavailableView {
                        Label("The page didn't load", systemImage: "wifi.slash")
                    } description: {
                        Text("Check your connection, then try again.")
                    } actions: {
                        Button("Try again") { youtube.beginSignIn() }.fontWeight(.semibold)
                    }
                } else {
                    Browser(web: youtube.web).ignoresSafeArea(edges: .bottom)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .principal) {
                    Label(youtube.host.isEmpty ? "Loading…" : youtube.host, systemImage: "lock.fill")
                        .labelStyle(.titleAndIcon)
                        .font(.footnote.weight(.semibold))
                }
            }
        }
        .interactiveDismissDisabled()
        .onAppear { youtube.beginSignIn() }
        .onDisappear { youtube.cancelSignIn() }
        .onChange(of: youtube.phase) { if youtube.phase == .ready { dismiss() } }
    }
}
