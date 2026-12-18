import AppKit
import WebKit

@main
struct BrowserNavigationChecks {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let probe = NavigationProbe()
        app.delegate = probe
        withExtendedLifetime(probe) { app.run() }
    }
}

private final class FixtureSchemeHandler: NSObject, WKURLSchemeHandler {
    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        switch urlSchemeTask.request.url?.path {
        case "/slow": return
        case "/broken":
            urlSchemeTask.didFailWithError(URLError(.cannotConnectToHost))
            return
        default: break
        }
        let response = URLResponse(url: urlSchemeTask.request.url!, mimeType: "text/html",
            expectedContentLength: -1, textEncodingName: "utf-8")
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(Data("<p>Navigation fixture</p>".utf8))
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}
}

@MainActor
private final class LoadObserver: NSObject, WKNavigationDelegate {
    let navigation: BrowserNavigation

    init(_ navigation: BrowserNavigation) { self.navigation = navigation }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation load: WKNavigation!) {
        navigation.started(load, in: webView)
    }

    func webView(_ webView: WKWebView, didFinish load: WKNavigation!) {
        navigation.finished(load, in: webView)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation load: WKNavigation!, withError error: Error) {
        navigation.finished(load, in: webView, error: error)
    }
}

@MainActor
private final class NavigationProbe: NSObject, NSApplicationDelegate {
    private var window: WebKitTestWindow!

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            do {
                let navigation = BrowserNavigation()
                let observer = LoadObserver(navigation)
                let configuration = WKWebViewConfiguration()
                configuration.websiteDataStore = .nonPersistent()
                configuration.setURLSchemeHandler(FixtureSchemeHandler(), forURLScheme: "fixture")
                let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 400), configuration: configuration)
                webView.navigationDelegate = observer
                window = WebKitTestWindow(contentRect: webView.frame, styleMask: [.titled], backing: .buffered, defer: false)
                window.contentView = webView
                window.show()
                navigation.attach(to: webView)
                precondition(!navigation.canGoBack && !navigation.canGoForward)
                navigation.goBack()
                navigation.goForward()

                // Same-document navigation must update buttons without a page load.
                webView.load(URLRequest(url: URL(string: "fixture://preview/first")!))
                try await until { !webView.isLoading && webView.url != nil }
                _ = try await webView.evaluateJavaScript("history.pushState({}, '', '#second'); 0")
                try await until { navigation.canGoBack && !navigation.canGoForward }
                navigation.goBack()
                try await until { !navigation.canGoBack && navigation.canGoForward }
                navigation.goForward()
                try await until { navigation.canGoBack && !navigation.canGoForward }

                navigation.goBack()
                try await until { navigation.canGoForward }
                _ = try await webView.evaluateJavaScript("history.pushState({}, '', '#third'); 0")
                try await until { navigation.canGoBack && !navigation.canGoForward }
                precondition(webView.url?.fragment == "third")

                // Full document navigation and reload retain the same history.
                webView.load(URLRequest(url: URL(string: "fixture://preview/document")!))
                try await until { !webView.isLoading && webView.url?.path == "/document" }
                navigation.goBack()
                try await until { webView.url?.fragment == "third" && navigation.canGoForward }
                navigation.goForward()
                try await until { webView.url?.path == "/document" && !navigation.canGoForward }
                let historyCount = webView.backForwardList.backList.count
                webView.reload()
                try await until { !webView.isLoading }
                precondition(webView.backForwardList.backList.count == historyCount)
                precondition(navigation.canGoBack && !navigation.canGoForward)

                // Replacing a provisional load must not leave a cancellation error on a healthy page.
                let superseded = webView.load(URLRequest(url: URL(string: "fixture://preview/slow")!))
                try await until { navigation.isCurrent(superseded, in: webView) && navigation.loadState == .loading }
                let recovered = webView.load(URLRequest(url: URL(string: "fixture://preview/recovered")!))
                // The URL can change while the cancelled load still owns the idle state.
                try await until {
                    navigation.isCurrent(recovered, in: webView) && navigation.loadState == .idle && webView.url?.path == "/recovered"
                }
                precondition(!navigation.finished(superseded, in: webView, error: URLError(.cannotConnectToHost)))
                precondition(navigation.loadState == .idle)
                webView.load(URLRequest(url: URL(string: "fixture://preview/broken")!))
                try await until {
                    if case .failed = navigation.loadState { return true }
                    return false
                }

                // Old observations and dismantle callbacks must not affect a replacement.
                let replacement = WKWebView(frame: webView.frame, configuration: configuration)
                replacement.navigationDelegate = observer
                navigation.detach(from: webView)
                navigation.attach(to: replacement)
                navigation.detach(from: webView)
                try await until { !navigation.canGoBack && !navigation.canGoForward }
                try await until { navigation.loadState == .idle }
                replacement.load(URLRequest(url: URL(string: "fixture://preview/replacement")!))
                window.contentView = replacement
                try await until { !replacement.isLoading && replacement.url != nil }
                _ = try await replacement.evaluateJavaScript("history.pushState({}, '', '#replacement'); 0")
                try await until { navigation.canGoBack }
                _ = try await webView.evaluateJavaScript("history.back(); 0")
                try await until { webView.canGoForward }
                precondition(navigation.canGoBack && !navigation.canGoForward)
                navigation.goBack()
                try await until { !navigation.canGoBack && navigation.canGoForward }
                navigation.detach(from: replacement)
                try await until { !navigation.canGoBack && !navigation.canGoForward }
                navigation.goBack()
                navigation.goForward()
                print("PASS: preview buttons follow back/forward and branching SPA history, and reset safely on replacement")
                exit(0)
            } catch {
                fputs("FAIL: \(error)\n", stderr)
                exit(1)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
            fputs("FAIL: browser navigation checks timed out\n", stderr)
            exit(1)
        }
    }

    private func until(line: Int = #line, _ condition: () -> Bool) async throws {
        for _ in 0..<240 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 16_000_000)
        }
        throw NSError(domain: "BrowserNavigationChecks", code: line, userInfo: [NSLocalizedDescriptionKey: "Condition timed out at line \(line)"])
    }
}
