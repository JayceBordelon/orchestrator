import AppKit
import Combine
import OrchestratorCore
import WebKit

/// The web view of the Preview pane and the one crossing to the page in it: what the
/// page says (where it is, what it threw, what was marked) and what it is asked to do
/// (go, reload, mark). The page is the agent's app: what it says is untrusted text.
@MainActor
final class PreviewBridge: NSObject, ObservableObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
    let view: PreviewWebView
    @Published private(set) var isLoading = false
    @Published private(set) var progress = 0.0
    /// Why the page is not there, in plain words, where it is not.
    @Published private(set) var failure: String?
    /// The page was drawn at least once.
    @Published private(set) var hasPage = false
    /// The width the app is looked at in.
    @Published var device: Live.Device = .full

    var onRoute: (String) -> Void = { _ in }
    var onProblem: (LiveProblem) -> Void = { _ in }
    var onLoaded: () -> Void = {}
    /// The page outlined what changed, at this time (seconds since 1970, the page's clock).
    var onMarked: (Double, Int) -> Void = { _, _ in }

    private var base: URL?
    /// The app's address the page was opened on, so a pane drawn again does not load it again.
    private(set) var opened: URL?

    func forget() { opened = nil }
    private var watches: Set<AnyCancellable> = []

    /// Holds the bridge weakly, as the web view keeps its handler for good.
    private final class Ear: NSObject, WKScriptMessageHandler {
        weak var bridge: PreviewBridge?
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            MainActor.assumeIsolated { bridge?.userContentController(controller, didReceive: message) }
        }
    }

    override init() {
        let configuration = WKWebViewConfiguration()
        // Each preview has a store of its own: one agent's app does not see another's cookies.
        configuration.websiteDataStore = .nonPersistent()
        EditorBridge.unlockFrames(configuration.preferences)
        configuration.preferences.isElementFullscreenEnabled = true
        let ear = Ear()
        let content = configuration.userContentController
        content.add(ear, name: PreviewScript.handler)
        content.addUserScript(WKUserScript(source: PreviewScript.source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        content.addUserScript(WKUserScript(source: PreviewScript.quiet, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        view = PreviewWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        super.init()
        ear.bridge = self
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
        view.allowsMagnification = true
        view.underPageBackgroundColor = Stage.groundNS
        view.setAccessibilityLabel("Preview of the app")
        if StageTrace.folder != nil || TestRun.isOn { EditorBridge.takeAsSeen(view) }
        view.publisher(for: \.estimatedProgress).receive(on: RunLoop.main).sink { [weak self] value in
            guard let self, abs(self.progress - value) > 0.01 || value == 1 else { return }
            self.progress = value
        }.store(in: &watches)
        view.publisher(for: \.isLoading).receive(on: RunLoop.main).sink { [weak self] value in
            if self?.isLoading != value { self?.isLoading = value }
        }.store(in: &watches)
    }

    // MARK: Asked by the pane

    /// Shows the app at `url`. A file URL is a static page, read from its folder only.
    func open(_ url: URL, path: String? = nil) {
        failure = nil
        opened = url
        if url.isFileURL {
            base = url.deletingLastPathComponent()
            let target = path.flatMap { $0 == "/" ? nil : base?.appendingPathComponent(String($0.dropFirst())) } ?? url
            view.loadFileURL(target, allowingReadAccessTo: url.deletingLastPathComponent())
            return
        }
        base = url
        view.load(URLRequest(url: address(path ?? "/")))
    }

    /// The address of a path of the app.
    func address(_ path: String) -> URL {
        guard let base else { return URL(string: "about:blank")! }
        if base.isFileURL {
            let clean = LiveRoute.normalize(path)
            return clean == "/" ? base.appendingPathComponent("index.html") : base.appendingPathComponent(String(clean.dropFirst()))
        }
        var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)
        let split = path.split(separator: "?", maxSplits: 1)
        parts?.path = split.first.map { $0.hasPrefix("/") ? String($0) : "/" + $0 } ?? "/"
        parts?.query = split.count > 1 ? String(split[1]) : nil
        return parts?.url ?? base
    }

    func go(_ path: String) {
        guard base != nil else { return }
        failure = nil
        let target = address(path)
        if target.isFileURL, let base {
            view.loadFileURL(target, allowingReadAccessTo: base)
        } else {
            view.load(URLRequest(url: target))
        }
    }

    func reload() {
        failure = nil
        if view.url == nil, let base { open(base.isFileURL ? base.appendingPathComponent("index.html") : base) } else { view.reload() }
    }

    func back() { view.goBack() }

    /// What changes in the page in the next moment is outlined.
    /// The mark asked for last, given again to a page that loads while it lasts.
    private var marking: (dark: Bool, hints: [String], until: Date)?

    func mark(dark: Bool, hints: [String] = [], again: Bool = false) {
        if !again { marking = (dark, hints, Date().addingTimeInterval(Live.Mark.arm)) }
        let ink = Live.Mark.ink(dark: dark)
        let options: [String: Any] = [
            "ink": ["line": ink.line, "glow": ink.glow, "wash": ink.wash], "arm": Live.Mark.arm * 1000, "hold": Live.Mark.hold * 1000,
            "fade": Live.Mark.fade * 1000, "most": Live.Mark.most, "before": again ? 0 : Live.Mark.before * 1000, "hints": hints, "stroke": Double(Live.Mark.stroke), "radius": Double(Live.Mark.radius),
        ]
        view.callAsyncJavaScript(
            "return window.__orchestratorLive ? window.__orchestratorLive.arm(options) : false", arguments: ["options": options], in: nil, in: .page
        ) { _ in }
    }

    /// For tests and the trace: what the page is and how many marks are up.
    func state(_ done: @escaping ([String: Any]) -> Void) {
        view.callAsyncJavaScript("return window.__orchestratorLive ? window.__orchestratorLive.state() : null", arguments: [:], in: nil, in: .page) { result in
            if case let .success(value) = result, let object = value as? [String: Any] { done(object) } else { done([:]) }
        }
    }

    func end() {
        view.stopLoading()
        view.navigationDelegate = nil
        view.uiDelegate = nil
        EditorBridge.end(view)
    }

    // MARK: Said by the page

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any], let kind = body["kind"] as? String else { return }
        switch kind {
        case "route":
            if let path = body["path"] as? String { onRoute(String(Text.clean(path).prefix(500))) }
        case "error", "console":
            guard let raw = body["message"] as? String else { return }
            // What the dev tools say in the console repeats the build error, or is no error.
            let noise = ["[vite]", "[hmr]", "[HMR]", "[Fast Refresh]", "Download the React DevTools", "[webpack-dev-server]", "[astro]"]
            if kind == "console", noise.contains(where: { raw.hasPrefix($0) }) { return }
            onProblem(Self.problem(message: raw, file: body["file"] as? String, line: body["line"] as? Int, stack: body["stack"] as? String, base: base, console: kind == "console"))
        case "marked":
            onMarked((body["at"] as? Double ?? 0) / 1000, body["count"] as? Int ?? 0)
        default:
            break
        }
    }

    /// The page's error in plain words: the message, and the file of the app it came from.
    static func problem(message raw: String, file: String?, line: Int?, stack: String?, base: URL?, console: Bool) -> LiveProblem {
        // Line by line: cleaning takes out every control character, the line ends with them.
        let messageLines = raw.components(separatedBy: .newlines).map { Text.clean($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let message = messageLines.joined(separator: "\n")
        // "./app/page.tsx:72:1" then the message: the place is the file, the next line the words.
        var firstLine = messageLines.first ?? message
        if firstLine.range(of: #"^\.?/?[\w./\[\]()@-]+\.\w+(:\d+)*$"#, options: .regularExpression) != nil, messageLines.count > 1 {
            firstLine = messageLines[1]
        }
        // A file of the app named in the stack (its own, not node_modules or the dev server's).
        var place: (String, Int?)?
        let lines = [file.map { "\($0):\(line ?? 0)" } ?? ""] + messageLines.prefix(1).map { "/" + $0.replacingOccurrences(of: "./", with: "") } + (stack ?? "").components(separatedBy: .newlines)
        let shape = try? NSRegularExpression(pattern: #"/((?:src|app|pages|components|routes|lib)/[^\s?:)]+)(?:\?[^\s:)]*)?:(\d+)"#)
        for entry in lines {
            guard let shape, let match = shape.firstMatch(in: entry, range: NSRange(entry.startIndex..., in: entry)),
                let path = Range(match.range(at: 1), in: entry), let number = Range(match.range(at: 2), in: entry)
            else { continue }
            place = (String(entry[path]), Int(entry[number]))
            break
        }
        // A script of another origin only says "Script error.": say that in words.
        if message == "Script error." {
            return LiveProblem(source: .page, title: "A script of another origin threw an error it does not show", detail: message)
        }
        var title = firstLine
        if title.hasPrefix("Uncaught ") { title = String(title.dropFirst("Uncaught ".count)) }
        if let range = title.range(of: #"^(\w*Error): "#, options: .regularExpression), !title.contains("is not defined") {
            let kind = title[range].dropLast(2)
            title = String(title[range.upperBound...]) + (kind == "Error" ? "" : " (\(kind))")
        } else if let range = title.range(of: #"^ReferenceError: "#, options: .regularExpression) {
            title = String(title[range.upperBound...])
        }
        if let place { title += " in \(place.0)" + (place.1.map { ", line \($0)" } ?? "") }
        if title.count > 160 { title = String(title.prefix(157)) + "…" }
        if console, place == nil, !title.lowercased().contains("error") && !title.lowercased().contains("warning") { title = "The page logged: " + title }
        let stackLines = (stack ?? "").components(separatedBy: .newlines).map { Text.clean($0) }.filter { !$0.isEmpty }
        let detail = (messageLines + stackLines).prefix(10).joined(separator: "\n")
        return LiveProblem(source: .page, title: title, detail: detail, file: place?.0, line: place?.1)
    }

    // MARK: Navigation

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { return decisionHandler(.cancel) }
        // The app's own pages stay here, a link elsewhere opens in the browser.
        if url.isFileURL || url.scheme == "about" || url.scheme == "data" || url.scheme == "blob" || isSameOrigin(url) || action.targetFrame?.isMainFrame == false {
            return decisionHandler(.allow)
        }
        if action.navigationType == .linkActivated, ["http", "https"].contains(url.scheme ?? "") { NSWorkspace.shared.open(url) }
        decisionHandler(.cancel)
    }

    func isSameOrigin(_ url: URL) -> Bool {
        guard let base else { return false }
        return url.scheme == base.scheme && url.host == base.host && url.port == base.port
    }

    /// target=_blank: in the browser for another origin, here for the app's own.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url {
            if isSameOrigin(url) { webView.load(action.request) } else if ["http", "https"].contains(url.scheme ?? "") { NSWorkspace.shared.open(url) }
        }
        return nil
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        failure = nil
        onLoaded()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if !hasPage { hasPage = true }
        // Hot reload that reloads the page (a module it can not swap): the new page marks
        // what the write put in it.
        if let marking, marking.until > Date(), !marking.hints.isEmpty { mark(dark: marking.dark, hints: marking.hints, again: true) }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failed(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        failure = "The page stopped. Reload to show it again."
    }

    private func failed(_ error: Error) {
        let code = (error as NSError).code
        // A navigation that the next one replaced is no failure.
        if code == NSURLErrorCancelled || (error as NSError).domain == "WebKitErrorDomain" && code == 102 { return }
        failure =
            switch code {
            case NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost: "The app is not answering. Its dev server may be starting again."
            case NSURLErrorTimedOut: "The app took too long to answer."
            default: "The page could not be shown: \(Text.clean(error.localizedDescription))"
            }
    }
}

/// The web view of the preview. It says when the look of the system changes.
final class PreviewWebView: WKWebView {
    var onLook: () -> Void = {}

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onLook()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
