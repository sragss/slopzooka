import AppKit
import WebKit

@main
struct ThreadRendererChecks {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let probe = Probe()
        app.delegate = probe
        withExtendedLifetime(probe) { app.run() }
    }
}

@MainActor
final class Probe: NSObject, NSApplicationDelegate, WKScriptMessageHandlerWithReply {
    private var window: NSWindow?
    private var web: WKWebView?
    private var controls: [String: String] = [:]
    private var awaitingInitialSnapshot = true
    private var hasOlderTurns = false
    private var updated = false
    private var unavailable = false
    private var saved = false
    private var provider = "codex"
    private var sentOptions: [String: String]?
    private var questionRequests: [String] = []
    private var seen: [(String, String)] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "thread")
        config.userContentController.addUserScript(WKUserScript(
            source: "window.slzThreadMicClearance = 156;",
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 820, height: 620), configuration: config)
        let frame = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 820, height: 620),
                             styleMask: [.titled], backing: .buffered, defer: false)
        frame.contentView = view
        frame.orderBack(nil)
        window = frame
        web = view
        let entry = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("index.html")
        view.loadFileURL(entry, allowingReadAccessTo: entry.deletingLastPathComponent())
        Task { @MainActor in
            do {
                try await checkControls(status: "connecting", details: "false", available: false)
                try await check("!document.querySelector('.dashboard-rail') && document.querySelector('#catalog').hidden && document.querySelector('#toggle-catalog').hidden")
                try await check("document.querySelector('#title').textContent === '' && document.querySelector('#thread-loading').hidden")
                awaitingInitialSnapshot = false
                try await check("document.getElementById('title').textContent === 'Review the release notes' && document.querySelector('.commentary')?.textContent.includes('workspace') && document.querySelector('summary .text-shimmer')?.textContent === 'Running git diff --stat' && Array.from(document.querySelectorAll('.text-shimmer')).some(node => node.textContent === 'Writing notes.md') && document.querySelector('summary[data-kind=Images]')?.textContent === 'Viewed 2 images' && document.querySelectorAll('#turns .turn > .commentary').length === 2 && document.querySelector('#send').getAttribute('aria-label') === 'Stop turn'")
                guard try await view.evaluateJavaScript("document.querySelector('#load-older').hidden") as? Bool == true else {
                    throw NSError(domain: "A first turn displayed Load older messages", code: 1)
                }
                hasOlderTurns = true
                try await check("!document.querySelector('#load-older').hidden")
                try await check("document.querySelector('.question-title')?.textContent === 'How should older messages load?' && document.querySelector('.question-send').disabled")
                _ = try await view.evaluateJavaScript("document.querySelectorAll('.question-option')[1].click(); document.querySelector('.question-send').click(); document.querySelector('#load-older').click(); 0")
                try await check("document.querySelector('.thread-question .notice')?.textContent === 'Reply lost' && !document.querySelector('.question-send').disabled")
                _ = try await view.evaluateJavaScript("document.querySelector('.question-send').click(); 0")
                try await check("!document.querySelector('.thread-question') && document.querySelector('#turns .turn:first-child').textContent.includes('An older prompt') && document.querySelector('#turns .turn:last-child').textContent.includes('release notes')")
                try await check("document.querySelector('#load-older').hidden")
                precondition(seen.contains(where: { $0.0 == "answer-question" && $0.1 == "Button" }))
                precondition(questionRequests.count == 2 && Set(questionRequests).count == 1)
                try await check("document.querySelector('#toggle-details').hidden && document.querySelector('#connection').hidden")
                try await check("document.querySelector('summary[data-kind=Tool] .activity-icon img')?.naturalWidth > 0 && document.querySelector('summary[data-kind=Tool] .text-shimmer')?.textContent === 'Using Gmail' && !!document.querySelector('summary[data-kind=Command] .activity-icon svg')")
                frame.appearance = NSAppearance(named: .darkAqua)
                try await check("getComputedStyle(document.querySelector('.delegated-attribution'), '::before').backgroundImage.includes('chatgpt-white.svg')")
                try await check("document.querySelector('summary[data-kind=Tool] .activity-icon img')?.currentSrc.startsWith('data:image/svg+xml')")
                frame.appearance = NSAppearance(named: .aqua)
                try await check("getComputedStyle(document.querySelector('.delegated-attribution'), '::before').backgroundImage.includes('chatgpt-black.svg')")
                try await check("document.querySelector('.delegated-attribution').textContent === 'Sent by ChatGPT from another chat' && document.querySelector('.delegated-toggle').getAttribute('aria-expanded') === 'false' && document.querySelector('.delegated-actions time').dateTime === '2026-12-04T01:21:11.687Z' && !document.querySelector('.delegated-text b')")
                _ = try await view.evaluateJavaScript("document.querySelector('.delegated-toggle').click(); document.querySelector('.delegated-copy').click(); 0")
                try await check("document.querySelector('.delegated-toggle').textContent === 'Show less' && document.querySelector('.delegated-copy').title === 'Copied'")
                precondition(seen.contains(where: { $0.0 == "copy" && $0.1.hasSuffix("<b>Literal text</b>") }))
                try await check("document.querySelector('summary[data-kind=Tool] .activity-icon img')?.currentSrc.startsWith('data:image/png')")
                try await check("document.querySelector('summary[data-kind=Web] .activity-icon img')?.naturalWidth > 0")
                try await check("document.querySelector('summary[data-kind=MCP] .activity-icon img')?.naturalWidth > 0")
                try await check("(() => { const row = document.querySelector('summary[data-kind=Summary]'); return row?.textContent === 'Send eight approved emails' && row.querySelector('.text-shimmer') && row.querySelector('img')?.naturalWidth > 0 && !row.parentElement.open && row.parentElement.querySelectorAll('.activity-item').length === 3 && document.querySelectorAll('summary[data-kind=Summary]').length === 1; })()")
                _ = try await view.evaluateJavaScript("document.querySelector('summary[data-kind=Summary]').click(); 0")
                try await check("document.querySelector('summary[data-kind=Summary]').parentElement.open")
                precondition(seen.count(where: { $0.0 == "icon" && $0.1 == "connector_fixture" }) == 1,
                    "The summary and expanded row share one app icon lookup")
                try await checkControls(status: "live", details: "false")
                try await check("(() => { const style = getComputedStyle(document.querySelector('.text-shimmer')); return matchMedia('(prefers-reduced-motion: reduce)').matches ? style.animationName === 'none' : style.animationName === 'tool-shimmer'; })()")
                try await check("Array.from(document.querySelectorAll('.viewed-images .viewed-thumbnail img')).filter(img => img.naturalWidth > 0).length === 2")
                _ = try await view.evaluateJavaScript("document.querySelector('.viewed-images .viewed-thumbnail').click(); 0")
                try await check("document.querySelector('dialog img')?.naturalWidth > 0")
                _ = try await view.evaluateJavaScript("document.querySelector('dialog').close(); 0")
                _ = try await view.evaluateJavaScript("document.querySelector('details').open = true; document.querySelector('#send').click(); 0")
                precondition(seen.contains(where: { $0.0 == "interrupt" && $0.1 == "turn" }))
                _ = try await view.evaluateJavaScript("window.dispatchEvent(new Event('slz-toggle-thread-details')); 0")
                try await check("document.querySelector('#details-body').textContent.includes('fixture · main') && document.querySelector('#details-body').textContent.includes('+12') && document.querySelector('#details-body').textContent.includes('Writing notes.md') && document.querySelector('#details-body').textContent.includes('Sources')")
                try await checkControls(status: "live", details: "true")
                try await check("document.querySelector('.details-source-image img')?.naturalWidth > 0")
                try await check("document.querySelector('#details-body a[href*=developer] .activity-icon img')?.naturalWidth > 0")
                precondition(seen.count(where: { $0.0 == "icon" && $0.1 == "developer.apple.com" }) == 1,
                    "The transcript and Sources share one favicon lookup")
                _ = try await view.evaluateJavaScript("window.dispatchEvent(new Event('slz-toggle-thread-details')); 0")
                try await check("document.querySelector('#thread-details').hidden")
                try await checkControls(status: "live", details: "false")
                unavailable = true
                try await check("document.querySelector('#turns').hasAttribute('data-stale') && getComputedStyle(document.querySelector('.text-shimmer')).animationName === 'none' && document.querySelector('#send').disabled")
                _ = try await view.evaluateJavaScript("document.querySelector('textarea').dispatchEvent(new Event('input')); 0")
                try await check("document.querySelector('#send').disabled")
                try await checkControls(status: "reconnecting", details: "false")
                unavailable = false
                updated = true
                try await check("!!document.querySelector('.answer h2') && document.querySelector('details').open && document.querySelector('summary').textContent === 'Worked for 24s' && !document.querySelector('.text-shimmer') && !document.querySelector('.answer script') && !document.querySelector('.answer img')")
                try await check("Array.from(document.querySelectorAll('summary[data-kind=Summary]')).map(row => row.textContent).join('|') === 'Send eight approved emails|Updated the tracker' && document.querySelector('summary[data-kind=Summary]').parentElement.open")
                try await check("""
                Array.from(document.querySelectorAll('.activity-item')).some(row =>
                  row.textContent.includes('Checked the <Overview> tab') &&
                  row.querySelector('.activity-icon svg') && !row.querySelector('overview'))
                """)
                _ = try await view.evaluateJavaScript("window.dispatchEvent(new Event('slz-toggle-thread-details')); 0")
                try await check("Array.from(document.querySelectorAll('#details-body button')).some(b => b.textContent.includes('Daily notes'))")
                _ = try await view.evaluateJavaScript("Array.from(document.querySelectorAll('#details-body button')).find(b => b.textContent.includes('Daily notes')).click(); 0")
                try await check("document.querySelector('dialog h1')?.textContent === 'Day preview'")
                _ = try await view.evaluateJavaScript("document.querySelector('dialog').close(); window.dispatchEvent(new Event('slz-toggle-thread-details')); 0")
                try await check("document.querySelector('.delivery a').href === 'https://example.com/report' && document.querySelector('.code-block figcaption').textContent.includes('sh')")
                try await check("document.querySelector('.table-scroll table')?.rows.length === 2 && getComputedStyle(document.querySelector('td.cell-end')).textAlign === 'end' && getComputedStyle(document.querySelector('td.cell-center')).textAlign === 'center' && !document.querySelector('td[style]')")
                try await check("!!document.querySelector('.preview-math math')")
                try await check("document.querySelector('[data-widget]')?.dataset.widget === 'workspace-visualization/work/header-options.html'")
                _ = try await view.evaluateJavaScript("document.querySelector('.copy-code').click(); 0")
                try await check("document.querySelector('.copy-code').textContent === 'Copied'")
                precondition(seen.contains(where: { $0.0 == "copy" && $0.1 == "git diff --stat\n" }))
                precondition(seen.contains(where: { $0.0 == "snapshot" && $0.1 == "fixture:1" }))
                _ = try await view.evaluateJavaScript("document.querySelector('#model-picker').click(); 0")
                try await check("Array.from(document.querySelector('#model-select').options).some(option => option.value === 'fixture-model')")
                _ = try await view.evaluateJavaScript("""
                document.querySelector('#model-select').value = 'fixture-model';
                document.querySelector('#model-select').dispatchEvent(new Event('change'));
                document.querySelector('#effort-select').value = '1';
                document.querySelector('#effort-select').dispatchEvent(new Event('input'));
                document.querySelector('#model-options').hidePopover();
                const draft = document.querySelector('#input');
                draft.value = 'Follow up';
                draft.dispatchEvent(new Event('input'));
                0
                """)
                try await check("document.querySelector('#model-title').textContent === 'Fixture Model' && document.querySelector('#effort-title').textContent === 'High'")
                try await check("document.querySelector('#dictate').hidden && document.body.hasAttribute('data-native-voice')")
                let centered = """
                (() => {
                  const main = document.querySelector('#conversation').getBoundingClientRect();
                  const history = document.querySelector('#history').getBoundingClientRect();
                  const box = document.querySelector('#composer').getBoundingClientRect();
                  return main.left === 0 && main.right === innerWidth && history.right === innerWidth
                    && Math.abs(box.left + box.right - innerWidth) < 1;
                })()
                """
                guard try await view.evaluateJavaScript(centered) as? Bool == true else {
                    throw NSError(domain: "The native thread does not fill the window with a centered composer", code: 1)
                }
                let composerClearsMic = """
                (() => {
                  const box = document.querySelector('#composer').getBoundingClientRect();
                  const bottomGap = innerHeight - box.bottom;
                  return bottomGap >= 12 && bottomGap <= 15 && box.right <= innerWidth - 156;
                })()
                """
                try await check(composerClearsMic)
                frame.setContentSize(NSSize(width: 620, height: 620))
                try await check("innerWidth === 620 && (\(centered)) && (\(composerClearsMic))")
                frame.setContentSize(NSSize(width: 620, height: 800))
                try await check("innerWidth === 620 && innerHeight > 620 && (\(centered)) && (\(composerClearsMic))")
                frame.setContentSize(NSSize(width: 480, height: 800))
                try await check("innerWidth === 480 && (\(composerClearsMic)) && document.querySelector('#composer').getBoundingClientRect().width >= 300")
                frame.setContentSize(NSSize(width: 900, height: 620))
                try await check("innerWidth === 900 && (\(centered)) && (\(composerClearsMic))")
                frame.setContentSize(NSSize(width: 820, height: 620))
                try await check("innerWidth === 820")
                try await check("document.querySelector('textarea').value === 'Follow up'")
                _ = try await view.evaluateJavaScript("document.querySelector('.prompt-image-strip').scrollIntoView({block: 'center'}); 0")
                try await check("document.querySelector('.prompt-image-strip img')?.naturalWidth > 0")
                _ = try await view.evaluateJavaScript("""
                const files = new DataTransfer();
                files.items.add(new File([new Uint8Array([1])], 'keep.png', {type: 'image/png'}));
                files.items.add(new File([new Uint8Array([2])], 'remove.png', {type: 'image/png'}));
                const picker = document.querySelector('#image-picker');
                picker.files = files.files;
                picker.dispatchEvent(new Event('change'));
                0
                """)
                try await check("document.querySelectorAll('.draft-image').length === 2 && getComputedStyle(document.querySelector('.remove-draft-image')).opacity === '0'")
                _ = try await view.evaluateJavaScript("""
                document.querySelectorAll('.draft-image')[1].dispatchEvent(
                  new PointerEvent('pointerup', { pointerType: 'touch', bubbles: true })
                );
                0
                """)
                try await check("getComputedStyle(document.querySelectorAll('.remove-draft-image')[1]).opacity === '1'")
                _ = try await view.evaluateJavaScript("document.querySelectorAll('.remove-draft-image')[1].click(); 0")
                try await check("document.querySelectorAll('.draft-image').length === 1")

                _ = try await view.evaluateJavaScript("document.querySelector('#composer').requestSubmit(); 0")
                try await check("document.querySelector('textarea').value === ''")
                precondition(seen.contains(where: { $0.0 == "send" && $0.1 == "Follow up" }))
                precondition(sentOptions?["model"] == "fixture-model" && sentOptions?["effort"] == "high")
                precondition(sentOptions?["images"] == #"["uploaded-image"]"#)
                precondition(seen.filter { $0.0 == "upload-image" }.map { $0.1 } == ["keep.png"])
                try await check("document.querySelector('#draft-images').hidden")
                saved = true
                try await check("document.querySelector('#connection').textContent === 'Saved history' && !document.querySelector('.text-shimmer, .working')")
                try await checkControls(status: "saved", details: "false")
                try await check("document.querySelector('#composer-fields').inert && !document.querySelector('#branch-saved-chat').hidden")
                _ = try await view.evaluateJavaScript("document.querySelector('#enable-writing').click(); 0")
                try await check("document.querySelector('#lock-message').textContent === 'This thread is open in another Codex app.' && document.querySelector('#enable-writing').textContent === '↻'")
                _ = try await view.evaluateJavaScript("document.querySelector('#branch-saved-chat').click(); 0")
                try await check("!document.querySelector('#branch-saved-chat').disabled")
                precondition(seen.filter { $0.0 == "attach" || $0.0 == "branch" }.map { $0.0 } == ["attach", "branch"])
                provider = "claude"
                view.configuration.userContentController.removeAllUserScripts()
                view.loadFileURL(entry, allowingReadAccessTo: entry.deletingLastPathComponent())
                try await check("document.querySelector('#provider').textContent === 'Claude Code' && !document.body.hasAttribute('data-native-voice')")
                try await check("document.querySelector('#composer').getBoundingClientRect().right > innerWidth - 156")
                try await checkDashboard(view, entry: entry)
                print("PASS: bundled real WebKit renderer reconnects by revision, renders safe Markdown, keeps activity expanded, and sends, interrupts, and copies through its bridge")
                exit(0)
            } catch {
                print("FAIL: \(error)")
                exit(1)
            }
        }
    }

    private func checkDashboard(_ view: WKWebView, entry: URL) async throws {
        let controller = view.configuration.userContentController
        controller.removeScriptMessageHandler(forName: "thread", contentWorld: .page)
        controller.addUserScript(WKUserScript(source: """
        const threads = ['First', 'Second', 'Branch'].map(title =>
          ({ provider: 'codex', id: title, title, cwd: '/tmp', canResumeTerminal: true }));
        window.catalogLoads = 0;
        window.fetch = async path => {
          if (path === '/api/threads') {
            catalogLoads++;
            return Response.json({threads: threads.slice(0, 2), warnings: {}, workspaces: []});
          }
          if (path.endsWith('/branch')) {
            if (!window.releaseBranch) await new Promise(resolve => window.releaseBranch = resolve);
            return Response.json({thread: threads[2]});
          }
          if (path.endsWith('/viewer-close')) return Response.json({});
          const thread = threads.find(t => path.includes('/' + t.id + '?'));
          return Response.json({snapshot: {thread, revision: '1', turns: [], approvals: [], canSend: true}});
        };
        """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        view.loadFileURL(entry, allowingReadAccessTo: entry.deletingLastPathComponent())
        try await check("document.querySelectorAll('.thread-row').length === 2")
        _ = try await view.evaluateJavaScript("document.querySelector('.thread-row').click(); 0")
        try await check("document.querySelector('#title').textContent === 'First'")
        _ = try await view.evaluateJavaScript("document.querySelector('#branch-chat').click(); document.querySelectorAll('.thread-row')[1].click(); 0")
        try await check("document.querySelector('#title').textContent === 'Second' && !document.querySelector('#branch-chat').disabled")
        _ = try await view.evaluateJavaScript("document.querySelector('.thread-row').click(); 0")
        try await check("document.querySelector('#title').textContent === 'First'")
        _ = try await view.evaluateJavaScript("document.querySelector('#input').value = 'New draft'; releaseBranch(); 0")
        try await check("catalogLoads === 2 && document.querySelector('#title').textContent === 'First' && document.querySelector('#input').value === 'New draft'")
        _ = try await view.evaluateJavaScript("document.querySelector('#branch-chat').click(); 0")
        try await check("document.querySelector('#title').textContent === 'Branch'")
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        guard let body = message.body as? [String: String], let action = body["action"] else {
            replyHandler(nil, "invalid message"); return
        }
        seen.append((action, body["text"] ?? body["turnId"] ?? body["after"] ?? body["id"] ?? body["name"] ?? ""))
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
            let answers = try! JSONDecoder().decode([ThreadQuestionAnswer].self, from: Data(body["answers"]!.utf8))
            seen.append((action, answers.first?.answer ?? ""))
            questionRequests.append(body["requestId"]!)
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
            replyHandler(#"{"light":"data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jR1sAAAAASUVORK5CYII=","dark":"\#(dark)"}"#, nil)
            return
        }
        if action == "icon", (body["kind"] == "site" && body["id"] == "developer.apple.com")
            || (body["kind"] == "mcp" && body["id"] == "fixture_mcp_tool") {
            replyHandler(#"{"light":"data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jR1sAAAAASUVORK5CYII="}"#, nil)
            return
        }
        if action == "artifact", body["reference"] == "outputs/daily.md" {
            replyHandler(##"{"name":"daily.md","type":"text/markdown","text":"# Day preview"}"##, nil)
            return
        }
        if action == "artifact", let reference = body["reference"], reference.hasPrefix("viewed") {
            replyHandler(#"{"name":"fixture.png","type":"image/png","base64":"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jR1sAAAAASUVORK5CYII="}"#, nil)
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
        let revision = saved ? "history:3" : updated ? "fixture:2" : hasOlderTurns ? "fixture:older" : "fixture:1"
        if body["after"] == revision { replyHandler("{}", nil); return }
        let active: [[String: Any]] = [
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
        let items = active + (updated ? [
            ["id": "summary-tracker", "kind": "summary", "text": "Updating the tracker", "completedLabel": "Updated the tracker"],
            ["id": "write-tracker", "kind": "activity", "label": "Files", "text": "tracker.md"],
            ["id": "browser-completion", "kind": "activity", "label": "Browser", "text": "Checked the <Overview> tab"],
            ["id": "answer", "kind": "answer",
            "text": "I checked the release notes against the changes. The reconnect behavior is covered, and the remaining headset check is called out in the review.\n\n## Release review\n\n| Project | State | Checks |\n| --- | :---: | ---: |\n| Companion | Ready | 8 |\n\n$$\n\\sqrt{12}\n$$\n\n```sh\ngit diff --stat\n```\n\n[Open the report](https://example.com/report)\n\nSee [Daily notes](/workspace/slopzooka/outputs/daily.md).\n\n<script>throw 1</script> ![image](https://example.com/image.png)\n\n" +
                "\u{E200}visualize\u{E202}{\"path\":\"/workspace/slopzooka/work/header-options.html\"}\u{E201}"]] : [])
        var snapshot: [String: Any] = [
            "thread": ["provider": provider, "id": "fixture", "title": "Review the release notes", "cwd": "/workspace/slopzooka", "updatedAt": 1, "canResumeTerminal": true],
            "revision": revision, "turns": [["id": "turn", "state": updated && !saved ? "completed" : "running", "items": items, "startedAt": Date().timeIntervalSince1970 * 1000 - 24_000, "durationMs": 24_000]],
            "approvals": [], "busy": !updated, "canSend": !saved, "canEnableWriting": saved, "canAttachImages": !saved,
            "questions": [["id": "question-fixture", "questions": [["id": "choice", "title": "How should older messages load?",
                "options": [["label": "Automatic"], ["label": "Button"]], "allowOther": true]]]]]
        if hasOlderTurns { snapshot["hasOlderTurns"] = true }
        let data = try! JSONSerialization.data(withJSONObject: ["snapshot": snapshot])
        let native = try! JSONDecoder().decode(ThreadUpdate.self, from: data)
        replyHandler(String(decoding: try! JSONEncoder().encode(native), as: UTF8.self), nil)
    }

    private func checkControls(status: String, details: String, available: Bool = true) async throws {
        let limit = Date().addingTimeInterval(6)
        while Date() < limit {
            if controls["status"] == status && controls["details"] == details && controls["available"] == String(available) { return }
            try await Task.sleep(for: .milliseconds(30))
        }
        throw NSError(domain: "Native thread controls did not reach \(status) / \(details)", code: 1)
    }

    private func check(_ source: String) async throws {
        let limit = Date().addingTimeInterval(6)
        while Date() < limit {
            if let web, (try? await web.evaluateJavaScript(source)) as? Bool == true { return }
            try await Task.sleep(for: .milliseconds(30))
        }
        throw NSError(domain: source, code: 1)
    }
}
