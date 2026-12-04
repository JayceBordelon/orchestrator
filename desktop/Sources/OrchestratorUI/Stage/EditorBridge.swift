import AppKit
import OrchestratorCore
import WebKit

/// Where the editor's page and Monaco lie. In the app they are in its Resources, in a
/// build from the sources they are where the sources have them.
enum EditorFiles {
    static let scheme = "orchestrator-editor"
    static let page = URL(string: "\(scheme)://page/editor.html")!

    /// The folders a file of the page is looked for in, in order.
    static let roots: [URL] = {
        let fm = FileManager.default
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("editor"), fm.fileExists(atPath: bundled.appendingPathComponent("editor.html").path) {
            return [bundled]
        }
        let desktop = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let web = desktop.appendingPathComponent("web"), monaco = desktop.appendingPathComponent("vendor/monaco-editor/min")
        return fm.fileExists(atPath: web.appendingPathComponent("editor.html").path) ? [web, monaco] : []
    }()

    static func type(_ name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "html": "text/html"
        case "js": "text/javascript"
        case "css": "text/css"
        case "json": "application/json"
        case "ttf": "font/ttf"
        case "svg": "image/svg+xml"
        default: "application/octet-stream"
        }
    }

    /// The file a path of the page names, never one outside the roots.
    static func file(_ path: String, roots: [URL] = roots) -> URL? {
        let parts = path.split(separator: "/").map(String.init)
        guard !parts.isEmpty, !parts.contains(".."), !parts.contains(".") else { return nil }
        for root in roots {
            let url = parts.reduce(root) { $0.appendingPathComponent($1) }
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue { return url }
        }
        return nil
    }
}

/// Serves the page from the app's own files. The page has no other source.
final class EditorFileServer: NSObject, WKURLSchemeHandler {
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url, let file = EditorFiles.file(url.path), let data = try? Data(contentsOf: file) else {
            task.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let response = HTTPURLResponse(
            url: url, statusCode: 200, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": EditorFiles.type(file.lastPathComponent), "Content-Length": "\(data.count)", "Cache-Control": "no-store"])
        if let response { task.didReceive(response) }
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}
}

/// The web view of the editor. It says when the look of the system changes.
final class EditorWebView: WKWebView {
    var onLook: () -> Void = {}

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onLook()
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The one crossing between the app and the editor page. It sends `EditorCommand`s
/// and takes `EditorEvent`s, and nothing else goes either way.
@MainActor
final class EditorBridge: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    let view: EditorWebView
    private(set) var isReady = false
    /// Why the page is not there, where it is not.
    private(set) var failure: String?
    var onEvent: (EditorEvent) -> Void = { _ in }
    /// What a refused message of the page was refused for.
    var onRefusal: (EditorEvent.Refusal) -> Void = { Log.shared.info($0.reason) }
    var scale: CGFloat = 1
    private var waiting: [(EditorCommand, (EditorReply) -> Void)] = []
    private var colorIDs: [String] = []
    private let server = EditorFileServer()

    /// Holds the bridge weakly, as the web view keeps its handler for good.
    private final class Ear: NSObject, WKScriptMessageHandler {
        weak var bridge: EditorBridge?
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            bridge?.userContentController(controller, didReceive: message)
        }
    }

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.setURLSchemeHandler(server, forURLScheme: EditorFiles.scheme)
        configuration.suppressesIncrementalRendering = true
        Self.unlockFrames(configuration.preferences)
        let ear = Ear()
        configuration.userContentController.add(ear, name: "orchestrator")
        view = EditorWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: configuration)
        super.init()
        ear.bridge = self
        // Nothing of the page is seen before Monaco stands: no white, no black.
        view.setValue(false, forKey: "drawsBackground")
        view.underPageBackgroundColor = Theme.clearNS
        view.alphaValue = 0
        view.navigationDelegate = self
        view.allowsMagnification = false
        view.allowsBackForwardNavigationGestures = false
        view.setAccessibilityLabel("Editor")
        view.onLook = { [weak self] in self?.lookChanged() }
        isSeen = { [weak view] in view?.window?.occlusionState.contains(.visible) ?? false }
        if StageTrace.folder != nil { Self.takeAsSeen(view) }
        load()
    }

    /// WebKit draws a page at about 60 frames a second also on a display that shows 120,
    /// unless this feature of it is switched off. With it off the editor scrolls and
    /// types at the display's own rate. Where WebKit does not have the switch, nothing
    /// happens and the page stays at 60.
    static func unlockFrames(_ preferences: WKPreferences) {
        let list = NSSelectorFromString("_features"), set = NSSelectorFromString("_setEnabled:forFeature:")
        guard let type = object_getClass(WKPreferences.self), class_getClassMethod(type, list) != nil,
            let method = class_getInstanceMethod(WKPreferences.self, set),
            let features = (WKPreferences.self as AnyObject).perform(list)?.takeUnretainedValue() as? [NSObject]
        else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool, AnyObject) -> Void
        for feature in features where (feature.value(forKey: "key") as? String) == "PreferPageRenderingUpdatesNear60FPSEnabled" {
            unsafeBitCast(method_getImplementation(method), to: Setter.self)(preferences, set, false, feature)
        }
    }

    /// In a test run that proves from outside what the page shows: WebKit takes the
    /// window as seen though it is out of sight, so the page's clocks run as on a screen.
    static func takeAsSeen(_ view: WKWebView) {
        let selector = Selector(("_setWindowOcclusionDetectionEnabled:"))
        guard let method = class_getInstanceMethod(WKWebView.self, selector) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(method_getImplementation(method), to: Setter.self)(view, selector, false)
    }

    /// A page that was replaced is closed: WebKit ends its process and lets its memory go
    /// now, not when the last thing that knows the view forgets it.
    static func end(_ view: NSView) {
        guard let web = view as? WKWebView else { return }
        web.navigationDelegate = nil
        web.configuration.userContentController.removeAllScriptMessageHandlers()
        let close = NSSelectorFromString("_close")
        if web.responds(to: close) { web.perform(close) }
    }

    func load() {
        isReady = false
        failure = nil
        guard !EditorFiles.roots.isEmpty else {
            failure = "The editor's files are not in this app."
            onEvent(.failed(failure ?? ""))
            return
        }
        view.load(URLRequest(url: EditorFiles.page))
    }

    // MARK: To the page

    /// Sends when the page is ready, in the order it was asked. The answer comes later.
    func tell(_ command: EditorCommand, then: @escaping (EditorReply) -> Void = { _ in }) {
        guard isReady else {
            waiting.append((command, then))
            return
        }
        deliver(command, then)
    }

    func ask(_ command: EditorCommand) async -> EditorReply {
        await withCheckedContinuation { done in tell(command) { done.resume(returning: $0) } }
    }

    private func deliver(_ command: EditorCommand, _ then: @escaping (EditorReply) -> Void) {
        view.callAsyncJavaScript(
            "return window.orchestratorEditor.receive(message)", arguments: ["message": command.object], in: nil, in: .page
        ) { result in
            switch result {
            case let .success(value): then(EditorReply(value as? [String: Any] ?? [:]))
            case let .failure(error):
                Log.shared.error("the editor page did not take \(command.name): \(error.localizedDescription)")
                then(EditorReply(["ok": false, "reason": "page"]))
            }
        }
    }

    var isDark: Bool { view.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

    /// Whether someone sees the page: its window on the screen and not hidden behind
    /// others. Tests say it of a window nobody sees.
    var isSeen: () -> Bool = { false }
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private var mayEase: Bool { isSeen() && !Self.reduced }

    /// The page as it was drawn in the look before, over the page while it fades away.
    private(set) var cover: NSImageView?

    /// The system's look changed. The page takes it a moment later, when its message
    /// has come, so what it drew before lies over it and fades: the look crosses over
    /// and is never seen to jump.
    func lookChanged() {
        guard isReady, mayEase, view.superview != nil else { return sendTheme() }
        view.takeSnapshot(with: nil) { [weak self] image, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard let image, let holder = self.view.superview else { return self.sendTheme() }
                self.cover?.removeFromSuperview()
                let cover = NSImageView(frame: self.view.frame)
                cover.image = image
                cover.imageScaling = .scaleAxesIndependently
                cover.autoresizingMask = [.width, .height]
                holder.addSubview(cover, positioned: .above, relativeTo: self.view)
                self.cover = cover
                self.sendTheme { [weak self] in
                    Stage.Motion.fade(cover, to: 0, Stage.Motion.panel, reduced: !(self?.mayEase ?? false)) {
                        cover.removeFromSuperview()
                        if self?.cover === cover { self?.cover = nil }
                    }
                }
            }
        }
    }

    func sendTheme(then done: (() -> Void)? = nil) {
        guard isReady else { return }
        let theme = EditorLook.theme(dark: isDark, reduced: Self.reduced, ids: colorIDs, scale: scale)
        deliver(.theme(theme)) { _ in done?() }
    }

    // MARK: From the page

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let raw = message.body as? String else { return onRefusal(.notJSON) }
        switch EditorEvent.decode(raw) {
        case let .failure(refusal): onRefusal(refusal)
        case let .success(event): take(event)
        }
    }

    private func take(_ event: EditorEvent) {
        switch event {
        case .ready:
            // Every color Monaco knows gets one of the app's before anything is seen.
            deliver(.colors) { [weak self] reply in
                guard let self else { return }
                self.colorIDs = reply.values["ids"] as? [String] ?? []
                self.isReady = true
                self.sendTheme()
                let queued = self.waiting
                self.waiting = []
                for (command, then) in queued { self.deliver(command, then) }
                self.onEvent(event)
                self.reveal()
            }
        case let .failed(text):
            failure = text
            onEvent(event)
        case let .log(text):
            Log.shared.info("editor: \(text)")
            onEvent(event)
        default:
            onEvent(event)
        }
    }

    /// Monaco stands: the page fades in, at once with motion reduced or where nobody sees it.
    private func reveal() {
        Stage.Motion.fade(view, to: 1, Stage.Motion.quick, reduced: !mayEase)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }

    private func failed(_ error: Error) {
        failure = "The editor could not be loaded."
        Log.shared.error("the editor page did not load: \(error.localizedDescription)")
        onEvent(.failed(failure ?? ""))
    }

    /// The page goes nowhere else.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        action.request.url?.scheme == EditorFiles.scheme ? .allow : .cancel
    }

    /// The page's process ended. It is loaded anew, and what was open is opened again
    /// by who holds the bridge.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Log.shared.error("the editor page's process ended, it is loaded again")
        view.alphaValue = 0
        onEvent(.failed("reload"))
        load()
    }
}
