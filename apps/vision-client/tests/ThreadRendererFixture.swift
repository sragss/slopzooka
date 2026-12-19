import AppKit
import WebKit

/// The native Threads bridge with synthetic replies, shared by the regression suite and visual lab.
@MainActor
class ThreadRendererFixture: NSObject, WKScriptMessageHandlerWithReply {
    private var window: NSWindow?
    private var web: WKWebView?
    private var controls: [String: String] = [:]
    var awaitingInitialSnapshot = true
    var hasOlderTurns = false
    var insertLiveBlocks = false
    var includeAgents = false
    var updated = false
    var unavailable = false
    var saved = false
    var savedProgress = false
    var provider = "codex"
    var dictationHints: [String] = []
    var sentOptions: [String: String]?
    var questions: [[String: Any]] = [
        ["id": "choice", "title": "How should older messages load?",
         "options": [["label": "Automatic"], ["label": "Button"]], "allowOther": true]
    ]
    var questionRequests: [(id: String, answers: [ThreadQuestionAnswer])] = []
    var workspaceImageReads = 0
    var failFirstImageRead = false
    var moreAnswerText = false
    var seen: [(String, String)] = []

    func makeWindow(micClearance: Int) -> (WebKitTestWindow, WKWebView) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "thread")
        config.userContentController.addUserScript(WKUserScript(
            source: "window.slzThreadMicClearance = \(micClearance);",
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 820, height: 620), configuration: config)
        let frame = WebKitTestWindow(contentRect: NSRect(x: 40, y: 40, width: 820, height: 620),
                             styleMask: [.titled], backing: .buffered, defer: false)
        frame.contentView = view
        frame.show(behind: true)
        window = frame
        web = view
        return (frame, view)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        guard let body = message.body as? [String: String], let action = body["action"] else {
            replyHandler(nil, "invalid message"); return
        }
        seen.append((action, body["text"] ?? body["turnId"] ?? body["after"] ?? body["id"] ?? body["name"] ?? ""))
        if action == "composer-draft" {
            replyHandler("null", nil)
            return
        }
        if action == "dictation-hints", let terms = body["terms"] {
            dictationHints = (try? JSONDecoder().decode([String].self, from: Data(terms.utf8))) ?? []
            replyHandler("{}", nil)
            return
        }
        if action == "models" {
            replyHandler(#"{"models":[{"id":"fixture-model","label":"Fixture Model","isDefault":true,"efforts":["low","high"],"defaultEffort":"low"}]}"#, nil)
            return
        }
        if action == "history" {
            let data = Data(#"{"turns":[{"id":"older","state":"completed","items":[{"id":"older-prompt","kind":"prompt","text":"An older prompt"}]}]}"#.utf8)
            let page = try! JSONDecoder().decode(ThreadHistoryPage.self, from: data)
            replyHandler(String(decoding: try! JSONEncoder().encode(page), as: UTF8.self), nil)
            return
        }
        if action == "answer-question" {
            guard let id = body["requestId"], !id.isEmpty, let data = body["answers"]?.data(using: .utf8),
                  let answers = try? JSONDecoder().decode([ThreadQuestionAnswer].self, from: data) else {
                replyHandler(nil, "Invalid question request")
                return
            }
            questionRequests.append((id, answers))
            if questionRequests.count == 1 {
                replyHandler(nil, "Reply lost")
                return
            }
            replyHandler("{}", nil)
            return
        }
        if action == "upload-image" {
            replyHandler(#"{"id":"uploaded-image"}"#, nil)
            return
        }
        if action == "send" {
            sentOptions = body
            replyHandler(#"{"ok":true}"#, nil)
            return
        }
        if action == "attach" {
            replyHandler(nil, "This thread is open in another Codex app.")
            return
        }
        if ["branch", "interrupt", "copy"].contains(action) { replyHandler("{}", nil); return }
        if action == "window-controls" {
            controls = body
            replyHandler("{}", nil)
            return
        }
        if action == "context" {
            replyHandler(#"{"repository":{"name":"fixture","branch":"main","changes":{"added":12,"removed":2,"files":1}}}"#, nil)
            return
        }
        if action == "icon", body["kind"] == "app", body["id"] == "connector_fixture" {
            let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><rect width="16" height="16" fill="gold"/></svg>"#
            let dark = "data:image/svg+xml;base64," + Data(svg.utf8).base64EncodedString()
            replyHandler(#"{"light":"data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII=","dark":"\#(dark)"}"#, nil)
            return
        }
        if action == "icon", (body["kind"] == "site" && body["id"] == "developer.apple.com")
            || (body["kind"] == "mcp" && body["id"] == "fixture_mcp_tool") {
            replyHandler(#"{"light":"data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+ip1sAAAAASUVORK5CYII="}"#, nil)
            return
        }
        if action == "artifact", body["reference"] == "outputs/daily.md" {
            replyHandler(##"{"name":"daily.md","type":"text/markdown","text":"# Day preview"}"##, nil)
            return
        }
        if action == "artifact", let reference = body["reference"], reference.hasPrefix("workspace-image/") {
            guard reference == "workspace-image/.build/launcher-review/compare-threads.png",
                  body["turnId"] == "turn", body["itemId"] == "answer" else {
                replyHandler(nil, "Unexpected workspace image")
                return
            }
            workspaceImageReads += 1
            if failFirstImageRead && workspaceImageReads == 1 {
                replyHandler(nil, "Preview unavailable")
                return
            }
        }
        if action == "artifact", let reference = body["reference"],
           reference.hasPrefix("viewed") || reference.hasPrefix("workspace-image/") {
            replyHandler(#"{"name":"fixture.png","type":"image/png","base64":"iVBORw0KGgoAAAANSUhEUgAAABAAAAAKCAIAAAAy3EnLAAAAMklEQVR4nGNYsOU2SYhhOGgITJmIjLAqQlaArgFTD5osFg3IejClsGuA6MEqjlMDLgQAeA8jMAJAmuUAAAAASUVORK5CYII="}"#, nil)
            return
        }
        if action == "snapshot", awaitingInitialSnapshot {
            replyHandler("{}", nil)
            return
        }
        if unavailable {
            replyHandler(nil, "fixture connection dropped")
            return
        }
        let revision = saved ? "history:\(updated)-\(savedProgress)" : moreAnswerText ? "fixture:more" : updated ? "fixture:2" : hasOlderTurns ? "fixture:older" : "fixture:1"
        if body["after"] == revision { replyHandler("{}", nil); return }
        var active: [[String: Any]] = [
            ["id": "prompt", "kind": "prompt", "text": "Check the release notes against the changes and send me the review.", "sources": [["id":"prompt:source:0", "name":"notes.png"]]],
            ["id": "delegation", "kind": "prompt",
                "text": String(repeating: "Review the thread changes and write a short summary. ", count: 12) + "<b>Literal text</b>",
                "delegation": ["sentAt": 1_796_347_271_687]],
            ["id": "progress", "kind": "commentary", "text": "I found the changes in the workspace. I’ll check them against the release notes and flag anything that still needs verification."],
            ["id": "command", "kind": "activity", "label": "Command", "text": "git diff --stat", "activeLabel": "Running git diff --stat"],
            ["id": "file", "kind": "activity", "label": "Files", "text": "notes.md", "activeLabel": "Writing notes.md"],
            ["id": "connector", "kind": "activity", "label": "Tool", "text": "gmail.search",
                "activeLabel": "Using Gmail", "icon": ["kind": "app", "id": "connector_fixture", "name": "Gmail"]],
            ["id": "site", "kind": "activity", "label": "Web", "text": "https://developer.apple.com/documentation",
                "activeLabel": "Opening developer.apple.com", "icon": ["kind": "site", "id": "developer.apple.com"],
                "href": "https://developer.apple.com/documentation"],
            ["id": "mcp", "kind": "activity", "label": "MCP", "text": "inspect_record", "activeLabel": "Using inspect_record",
                "icon": ["kind": "mcp", "id": "fixture_mcp_tool", "name": "fixture_mcp"]],
            ["id": "image-1", "kind": "activity", "imageName": "one.png", "text": ""],
            ["id": "image-2", "kind": "activity", "imageName": "two.png", "text": ""],
            ["id": "progress-2", "kind": "commentary", "text": "The reconnect behavior has coverage. I’m checking which headset interactions still need a manual pass."],
            ["id": "summary-mail", "kind": "summary", "text": "Send eight approved emails"],
            ["id": "check-drafts", "kind": "activity", "label": "Command", "text": "Check drafts"],
            ["id": "send-one", "kind": "activity", "label": "Tool", "text": "gmail.send_email", "activeLabel": "Using Gmail",
                "icon": ["kind": "app", "id": "connector_fixture", "name": "Gmail"]],
            ["id": "send-two", "kind": "activity", "label": "Tool", "text": "gmail.send_email",
                "icon": ["kind": "app", "id": "connector_fixture", "name": "Gmail"]]]
        if insertLiveBlocks && hasOlderTurns {
            active.insert(contentsOf: [
                ["id": "live-text", "kind": "commentary", "text": "Checking the diff."],
                ["id": "live-tool", "kind": "activity", "label": "Command", "text": "git status", "activeLabel": "Checking status"]
            ], at: active.firstIndex { $0["id"] as? String == "summary-mail" }!)
        }
        if includeAgents {
            let heading = updated ? "Finished waiting for 3 agents" : "Waiting for 3 agents"
            var wait: [String: Any] = [
                "id": "wait", "kind": "activity", "label": "Agents", "text": heading,
                "agent": ["action": "wait", "status": updated ? "completed" : "inProgress",
                          "targets": [["name": "Catalog", "status": "completed"],
                                      ["name": "Voice", "status": updated ? "completed" : "running"],
                                      ["status": "errored"]]] as [String: Any]]
            if !updated { wait["activeLabel"] = heading }
            active.insert(contentsOf: [
                ["id": "spawn", "kind": "activity", "label": "Agents", "text": "Started Catalog",
                 "agent": ["action": "spawn", "status": "completed", "targets": [["name": "Catalog"]]] as [String: Any]],
                wait
            ], at: active.firstIndex { $0["id"] as? String == "summary-mail" }!)
        }
        if savedProgress {
            active.insert(["id": "external", "kind": "commentary", "text": "External progress"],
                          at: active.firstIndex { $0["id"] as? String == "summary-mail" }!)
        }
        let items = active + (updated ? [
            ["id": "summary-tracker", "kind": "summary", "text": "Updating the tracker", "completedLabel": "Updated the tracker"],
            ["id": "write-tracker", "kind": "activity", "label": "Files", "text": "tracker.md"],
            ["id": "browser-completion", "kind": "activity", "label": "Browser", "text": "Checked the <Overview> tab"],
            ["id": "answer", "kind": "answer",
            "text": "I checked the release notes against the changes. The reconnect behavior is covered, and the remaining headset check is called out in the review.\n\n## Release review\n\n| Project | State | Checks |\n| --- | :---: | ---: |\n| Companion | Ready | 8 |\n\n$$\n\\sqrt{12}\n$$\n\n```sh\ngit diff --stat\n```\n\n[Open the report](https://example.com/report)\n\nSee [Daily notes](/workspace/slopzooka/outputs/daily.md).\n\n<script>throw 1</script> ![image](https://example.com/image.png)\n\n" +
                "![Threads before and after](</workspace/slopzooka/.build/launcher-review/compare-threads.png>)\n\n" +
                (moreAnswerText ? "Finished checking.\n\n" : "") +
                "![Private](/workspace/other/.build/launcher-review/private.png)\n\n" +
                "\u{E200}visualize\u{E202}{\"path\":\"/workspace/slopzooka/work/header-options.html\"}\u{E201}"]] : [])
        var snapshot: [String: Any] = [
            "thread": ["provider": provider, "id": "fixture", "title": "Review the release notes", "cwd": "/workspace/slopzooka", "updatedAt": 1, "canResumeTerminal": true],
            "revision": revision, "turns": [["id": "turn", "state": updated ? "completed" : "running", "items": items, "startedAt": Date().timeIntervalSince1970 * 1000 - 24_000, "durationMs": 24_000]],
            "approvals": [], "busy": !updated && !saved, "canSend": !saved, "canEnableWriting": saved, "canAttachImages": !saved,
            "questions": [["id": "question-fixture", "questions": questions]]]
        if hasOlderTurns { snapshot["hasOlderTurns"] = true }
        let data = try! JSONSerialization.data(withJSONObject: ["snapshot": snapshot])
        let native = try! JSONDecoder().decode(ThreadUpdate.self, from: data)
        replyHandler(String(decoding: try! JSONEncoder().encode(native), as: UTF8.self), nil)
    }

    func checkControls(status: String, details: String, available: Bool = true) async throws {
        let limit = Date().addingTimeInterval(6)
        while Date() < limit {
            if controls["status"] == status && controls["details"] == details && controls["available"] == String(available) { return }
            try await Task.sleep(for: .milliseconds(30))
        }
        throw NSError(domain: "Native thread controls did not reach \(status) / \(details)", code: 1)
    }

    func submitQuestion(_ view: WKWebView, loadOlder: Bool = false) async throws {
        _ = try await view.evaluateJavaScript("""
        const choice = document.querySelectorAll('.question-option')[1];
        choice.click();
        if (!choice.disabled) throw Error('Expected choice to submit immediately');
        choice.click();
        if (\(loadOlder)) document.querySelector('#load-older').click();
        0
        """)
        try await check("""
        document.querySelector('.thread-question .notice')?.textContent === 'Reply lost' &&
        document.querySelectorAll('.question-option')[1].getAttribute('aria-pressed') === 'true' &&
        !document.querySelector('.question-send').disabled
        """)
    }

    func retryQuestion(_ view: WKWebView) async throws {
        _ = try await view.evaluateJavaScript("document.querySelector('.question-send').click(); 0")
        try await check("!document.querySelector('.thread-question')")
        guard questionRequests.count == 2, questionRequests[0].id == questionRequests[1].id,
              questionRequests.allSatisfy({ request in
                  request.answers.count == 1 && request.answers[0].id == "choice" && request.answers[0].answer == "Button"
              }) else {
            throw NSError(domain: "Expected two submissions of the selected answer with the same request ID", code: 1)
        }
    }

    func waitForViewedThumbnails() async throws {
        try await check("Array.from(document.querySelectorAll('.viewed-images .viewed-thumbnail img')).filter(img => img.naturalWidth > 0).length === 2")
    }

    func check(_ source: String) async throws {
        let limit = Date().addingTimeInterval(6)
        while Date() < limit {
            if let web, (try? await web.evaluateJavaScript(source)) as? Bool == true { return }
            try await Task.sleep(for: .milliseconds(30))
        }
        throw NSError(domain: source, code: 1)
    }
}
