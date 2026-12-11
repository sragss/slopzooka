import Combine
import WebKit

enum BrowserLoadState: Equatable {
    case idle
    case loading
    case failed(String)
}

/// Browser state from the attached WebView, independently of window lifecycle.
@MainActor
final class BrowserNavigation: ObservableObject {
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    @Published private(set) var loadState: BrowserLoadState = .idle

    private weak var webView: WKWebView?
    private var latestNavigation: WKNavigation?
    private var observations: [NSKeyValueObservation] = []

    func attach(to webView: WKWebView) {
        self.webView = webView
        latestNavigation = nil
        scheduleUpdate(from: webView, resetLoadState: true)
        // Observe history directly: pushState and same-document navigation do not
        // necessarily finish a document load or call the navigation delegate.
        observations = [
            webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self] webView, _ in
                self?.scheduleUpdate(from: webView)
            },
            webView.observe(\.canGoForward, options: [.initial, .new]) { [weak self] webView, _ in
                self?.scheduleUpdate(from: webView)
            },
        ]
    }

    func detach(from webView: WKWebView) {
        guard self.webView === webView else { return }
        observations.removeAll()
        self.webView = nil
        latestNavigation = nil
        scheduleUpdate(from: nil, resetLoadState: true)
    }

    func started(_ navigation: WKNavigation?, in webView: WKWebView) {
        guard self.webView === webView, let navigation else { return }
        latestNavigation = navigation
        loadState = .loading
    }

    /// Returns whether the current navigation failed and should be logged.
    @discardableResult
    func finished(_ navigation: WKNavigation?, in webView: WKWebView, error: Error? = nil) -> Bool {
        guard isCurrent(navigation, in: webView) else { return false }
        if let error, (error as? URLError)?.code != .cancelled {
            loadState = .failed(error.localizedDescription)
            return true
        }
        loadState = .idle
        return false
    }

    func isCurrent(_ navigation: WKNavigation?, in webView: WKWebView) -> Bool {
        self.webView === webView && navigation != nil && latestNavigation === navigation
    }

    func goBack() {
        guard let webView, webView.canGoBack else { return }
        webView.goBack()
    }

    func goForward() {
        guard let webView, webView.canGoForward else { return }
        webView.goForward()
    }

    nonisolated private func scheduleUpdate(from webView: WKWebView?, resetLoadState: Bool = false) {
        // KVO can fire while SwiftUI creates the view. Publish on the next turn,
        // and ignore callbacks queued by a WebView that has since been replaced.
        DispatchQueue.main.async { [weak self, weak webView] in
            guard let self, self.webView === webView else { return }
            if resetLoadState, self.latestNavigation == nil { self.loadState = .idle }
            self.canGoBack = webView?.canGoBack ?? false
            self.canGoForward = webView?.canGoForward ?? false
        }
    }
}
