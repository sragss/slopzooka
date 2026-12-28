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
final class Probe: ThreadRendererFixture, NSApplicationDelegate {
    private let draftDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var loseSendReply = false
    private var drafts: ThreadComposerDraftStore {
        ThreadComposerDraftStore(target: .init(hostID: "studio", provider: .codex, threadID: "fixture"),
                                 directory: draftDirectory)!
    }

    override func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
                                       replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        if let body = message.body as? [String: String] {
            if body["action"] == "composer-draft" {
                precondition(provider == "codex")
                drafts.receive(body, replyHandler: replyHandler)
                return
            }
            if body["action"] == "send", let id = UUID(uuidString: body["draftId"] ?? "") {
                try! drafts.sending(id, confirmed: false)
                if loseSendReply {
                    replyHandler(nil, "Delivery uncertain")
                    return
                }
                try! drafts.sending(id, confirmed: true)
            }
        }
        super.userContentController(controller, didReceive: message, replyHandler: replyHandler)
    }

    // Cross the transport boundary twice without remounting the animated row.
    private func checkSavedParity(_ view: WKWebView) async throws {
        _ = try await view.evaluateJavaScript("""
        window.row = document.querySelector('summary[data-kind=Summary] .text-shimmer');
        window.motion = row.getAnimations()[0];
        document.querySelector('#history').scrollTop = 12;
        0
        """)
        saved = true
        try await checkControls(status: "saved", details: "false")
        try await check("document.querySelector('#composer-fields').inert && document.querySelector('#send').disabled && document.querySelector('#send').dataset.mode === 'send'")
        savedProgress = true
        try await check("document.querySelector('#turns').textContent.includes('External progress')")
        let stable = """
        entries.length === (matchMedia('(prefers-reduced-motion: reduce)').matches ? 0 : 1) &&
        document.querySelector('.agent-activity summary') === window.agentSummary &&
        !window.agentSummary.closest('details').open &&
        document.querySelectorAll('summary[data-kind=Summary] .text-shimmer').length === 1 &&
        document.querySelector('summary[data-kind=Summary] .text-shimmer') === row &&
        row.getAnimations()[0] === motion && row.closest('details').open &&
        document.querySelector('#history').scrollTop === 12 &&
        document.querySelector('#turns .turn:first-child').textContent.includes('An older prompt')
        """
        try await check(stable)
        saved = false
        try await checkControls(status: "live", details: "false")
        try await check(stable)
        savedProgress = false
        _ = try await view.evaluateJavaScript("entries.length = 0; document.querySelector('#jump').click(); 0")
        precondition(!seen.contains { ["attach", "interrupt", "send"].contains($0.0) })
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Stress a wider reservation than the shipping profile in the visual lab.
        let (frame, view) = makeWindow(micClearance: 156)
        let entry = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("index.html")
        // Start small, then restore a full-sized window without recreating the viewer.
        frame.setContentSize(NSSize(width: 225, height: 190))
        view.loadFileURL(entry, allowingReadAccessTo: entry.deletingLastPathComponent())
        Task { @MainActor in
            do {
                try await checkControls(status: "connecting", details: "false", available: false)
                func checkSurface(_ width: Int, _ height: Int) async throws {
                    try await self.check("""
                    innerWidth === \(width) && innerHeight === \(height) &&
                    [document.body, document.querySelector('#conversation')].every(node => {
                      const rect = node.getBoundingClientRect();
                      return rect.left === 0 && rect.top === 0 &&
                        rect.right === innerWidth && rect.bottom === innerHeight;
                    })
                    """)
                }
                try await checkSurface(225, 190)
                frame.setContentSize(NSSize(width: 900, height: 760))
                try await checkSurface(900, 760)
                frame.setContentSize(NSSize(width: 820, height: 620))
                try await checkSurface(820, 620)
                try await check("!document.querySelector('.dashboard-rail') && document.querySelector('#catalog').hidden && document.querySelector('#toggle-catalog').hidden")
                try await check("document.querySelector('#title').textContent === '' && document.querySelector('#thread-loading').hidden")
                _ = try await view.evaluateJavaScript("""
                window.entries = [];
                const animateBlock = Element.prototype.animate;
                Element.prototype.animate = function(frames, options) {
                  if (this.matches('.commentary, .answer, details')) entries.push(this.tagName);
                  return animateBlock.call(this, frames, options);
                }; 0
                """)
                awaitingInitialSnapshot = false
                try await check("document.querySelector('#conversation-header').hidden && !document.getElementById('title').textContent && document.querySelector('.commentary')?.textContent.includes('workspace') && document.querySelector('summary .text-shimmer')?.textContent === 'Running git diff --stat' && Array.from(document.querySelectorAll('.text-shimmer')).some(node => node.textContent === 'Writing notes.md') && document.querySelector('summary[data-kind=Images]')?.textContent === 'Viewed 2 images' && document.querySelectorAll('#turns .turn > .commentary').length === 2 && document.querySelector('#send').getAttribute('aria-label') === 'Stop turn'")
                guard try await view.evaluateJavaScript("document.querySelector('#load-older').hidden") as? Bool == true else {
                    throw NSError(domain: "A first turn displayed Load older messages", code: 1)
                }
                try await check("entries.length === 0")
                insertLiveBlocks = true
                includeAgents = true
                try await check("""
                (() => {
                  const input = document.querySelector('#input');
                  const frame = document.querySelector('#composer').getBoundingClientRect();
                  const field = input.getBoundingClientRect();
                  const tools = document.querySelector('.composer-tools').getBoundingClientRect();
                  return parseFloat(getComputedStyle(input).borderRadius) > 0 &&
                    Math.abs(field.bottom - frame.bottom) <= 2 &&
                    document.elementFromPoint(tools.left + 6, tools.top + tools.height / 2) === input &&
                    ['add-image', 'model-picker', 'send'].every(id => {
                      const button = document.getElementById(id);
                      const r = button.getBoundingClientRect();
                      return button.hidden || button.contains(document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2));
                    });
                })()
                """)
                hasOlderTurns = true
                try await check("!document.querySelector('#load-older').hidden")
                try await check("document.querySelector('.question-title')?.textContent === 'How should older messages load?' && document.querySelector('.question-send').disabled")
                try await check("entries.length === (matchMedia('(prefers-reduced-motion: reduce)').matches ? 0 : 2)")
                _ = try await view.evaluateJavaScript("entries.length = 0")
                try await check("""
                document.querySelectorAll('.turn > .agent-activity .activity-icon svg').length === 2 &&
                document.querySelector('.agent-heading .text-shimmer')?.textContent === 'Waiting for 3 agents' &&
                document.querySelector('.agent-activity details')?.open &&
                document.querySelector('.agent-activity summary').getBoundingClientRect().height >= 44 &&
                Array.from(document.querySelectorAll('.agent-targets li'), row => row.textContent).join('|') ===
                  'CatalogCompleted|VoiceRunning|Agent 3Failed'
                """)
                _ = try await view.evaluateJavaScript("window.agentSummary = document.querySelector('.agent-activity summary'); window.agentSummary.click(); 0")
                try await submitQuestion(view, loadOlder: true)
                try await retryQuestion(view)
                try await check("document.querySelector('#turns .turn:first-child').textContent.includes('An older prompt') && document.querySelector('#turns .turn:last-child').textContent.includes('release notes')")
                try await check("document.querySelector('#load-older').hidden")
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
                try await checkSavedParity(view)
                try await waitForViewedThumbnails()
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
                failFirstImageRead = true
                updated = true
                try await check("!!document.querySelector('.answer h2') && document.querySelector('details').open && document.querySelector('summary').textContent === 'Worked for 24s' && !document.querySelector('.text-shimmer') && !document.querySelector('.answer script') && document.querySelectorAll('.answer .inline-preview').length === 1")
                try await check("""
                document.querySelector('.turn > .agent-activity summary')?.textContent === 'Finished waiting for 3 agents' &&
                document.querySelector('.agent-activity summary') === window.agentSummary &&
                !document.querySelector('.agent-activity details').open &&
                document.querySelectorAll('.agent-state[data-state=completed]').length === 2 &&
                !document.querySelector('.agent-activity .text-shimmer')
                """)
                _ = try await view.evaluateJavaScript("document.querySelector('.answer .inline-preview').scrollIntoView({block:'center'}); 0")
                try await check("document.querySelector('.inline-preview[aria-busy=true]')?.textContent === ''")
                try await check("document.querySelectorAll('.answer img').length === 1 && document.querySelector('.answer img')?.alt === 'Threads before and after' && document.querySelector('.answer img').naturalWidth > 0")
                precondition(workspaceImageReads == 2, "One failed image read should recover without user input")
                _ = try await view.evaluateJavaScript("window.loadedPreview = document.querySelector('.inline-preview img'); 0")
                moreAnswerText = true
                try await check("document.querySelector('.answer').textContent.includes('Finished checking.') && document.querySelector('.inline-preview img') === window.loadedPreview && window.loadedPreview.naturalWidth > 0")
                _ = try await view.evaluateJavaScript("document.querySelector('.inline-preview button').click(); 0")
                try await check("document.querySelector('dialog img')?.naturalWidth > 0")
                _ = try await view.evaluateJavaScript("document.querySelector('dialog').close(); 0")
                precondition(workspaceImageReads == 2)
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
                try await check("entries.length === 0")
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
                for _ in 0..<100 where !dictationHints.contains("Fixture Model") {
                    try await Task.sleep(for: .milliseconds(20))
                }
                precondition(["Fixture Model", "fixture", "main", "release"].allSatisfy { term in
                    dictationHints.contains { $0.lowercased() == term.lowercased() }
                }, "The native microphone needs the selected model, repository, branch and thread title terms")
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
                try await checkSurface(620, 620)
                try await check("innerWidth === 620 && (\(centered)) && (\(composerClearsMic))")
                frame.setContentSize(NSSize(width: 620, height: 800))
                try await checkSurface(620, 800)
                try await check("innerWidth === 620 && innerHeight > 620 && (\(centered)) && (\(composerClearsMic))")
                frame.setContentSize(NSSize(width: 480, height: 800))
                try await checkSurface(480, 800)
                try await check("innerWidth === 480 && (\(composerClearsMic)) && document.querySelector('#composer').getBoundingClientRect().width >= 300")
                frame.setContentSize(NSSize(width: 900, height: 620))
                try await checkSurface(900, 620)
                try await check("innerWidth === 900 && (\(centered)) && (\(composerClearsMic))")
                frame.setContentSize(NSSize(width: 820, height: 620))
                try await checkSurface(820, 620)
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
                precondition(workspaceImageReads == 2, "A status change should preserve the loaded preview")
                try await check("document.querySelector('#composer-fields').inert && !document.querySelector('#branch-saved-chat').hidden")
                try await check("document.querySelector('#conversation-header').hidden && document.querySelector('#history').getBoundingClientRect().top === 0")
                _ = try await view.evaluateJavaScript("document.querySelector('#enable-writing').click(); 0")
                try await check("document.querySelector('#lock-message').textContent === 'This thread is open in another Codex app.' && document.querySelector('#enable-writing').textContent === '↻'")
                _ = try await view.evaluateJavaScript("document.querySelector('#branch-saved-chat').click(); 0")
                try await check("!document.querySelector('#branch-saved-chat').disabled")
                precondition(seen.filter { $0.0 == "attach" || $0.0 == "branch" }.map { $0.0 } == ["attach", "branch"])
                saved = false
                questions[0]["options"] = [
                    ["label": "Automatic", "description": String(repeating: "Fetch earlier messages. ", count: 36)],
                    ["label": "Button"]
                ]
                questions.append(["id": "note", "title": "Add a note", "options": [], "allowOther": true])
                view.loadFileURL(entry, allowingReadAccessTo: entry.deletingLastPathComponent())
                try await check("document.querySelector('.question-heading')?.textContent.includes('1 of 2')")
                _ = try await view.evaluateJavaScript("""
                const card = document.querySelector('.thread-question');
                card.scrollTop = card.scrollHeight;
                if (card.scrollTop === 0 || card.getBoundingClientRect().bottom > innerHeight ||
                    card.querySelector('.question-send').getBoundingClientRect().bottom > card.getBoundingClientRect().bottom)
                  throw Error('The last controls on a long card must be reachable');
                card.scrollTop = 0;
                const firstChoice = document.querySelector('.question-option');
                firstChoice.click();
                firstChoice.click();
                0
                """)
                try await check("document.querySelector('.question-title')?.textContent === 'Add a note'")
                _ = try await view.evaluateJavaScript("""
                const note = document.querySelector('.question-footer textarea');
                note.value = 'Keep the current position';
                note.dispatchEvent(new Event('input'));
                0
                """)
                try await check("!document.querySelector('.question-send').disabled")
                precondition(questionRequests.count == 2, "A partial answer group must stay local")
                _ = try await view.evaluateJavaScript("document.querySelector('.question-send').click(); 0")
                try await check("!document.querySelector('.thread-question')")
                precondition(questionRequests.count == 3)
                precondition(questionRequests[2].answers.map(\.id) == ["choice", "note"])
                precondition(questionRequests[2].answers.map(\.answer) == ["Automatic", "Keep the current position"])
                try await checkDraftRecovery(view, entry: entry)
                provider = "claude"
                view.configuration.userContentController.removeAllUserScripts()
                view.loadFileURL(entry, allowingReadAccessTo: entry.deletingLastPathComponent())
                try await check("document.querySelector('#conversation-header').hidden && document.querySelector('#rename-thread').hidden && !document.body.hasAttribute('data-native-voice')")
                try await check("document.querySelector('#composer').getBoundingClientRect().right > innerWidth - 156")
                _ = try await view.evaluateJavaScript("document.querySelector('.question-option').click(); 0")
                try await check("document.querySelector('.question-option')?.getAttribute('aria-pressed') === 'true' && !document.querySelector('.question-send').disabled")
                try await checkDashboard(view, entry: entry)
                print("PASS: bundled real WebKit renderer reconnects by revision, renders safe Markdown, keeps activity expanded, and sends, interrupts, and copies through its bridge")
                exit(0)
            } catch {
                print("FAIL: \(error)")
                exit(1)
            }
        }
    }

    private func checkDraftRecovery(_ view: WKWebView, entry: URL) async throws {
        defer { try? FileManager.default.removeItem(at: draftDirectory) }
        func reload() async throws {
            _ = try await view.evaluateJavaScript("window.leaving = true; 0")
            view.loadFileURL(entry, allowingReadAccessTo: entry.deletingLastPathComponent())
            try await check("!window.leaving && !document.querySelector('#composer').hidden")
        }
        func edit(_ value: String) async throws {
            _ = try await view.callAsyncJavaScript("""
            const input = document.getElementById('input');
            input.value = value;
            input.dispatchEvent(new Event('input'));
            // The edit posts its save asynchronously. A read on the same bridge
            // drains the native draft queue before Swift inspects the result.
            await window.webkit.messageHandlers.thread.postMessage({action: 'composer-draft', threadId: 'fixture'});
            """, arguments: ["value": value], in: nil, contentWorld: .page)
        }
        let initial = try drafts.load()
        precondition(initial == nil, "Confirmed text and attachments must be retired")
        try await edit("  Keep this draft  ")
        guard let original = try drafts.load() else {
            throw NSError(domain: "No draft after the native bridge acknowledged the edit", code: 1)
        }
        precondition(original.text == "  Keep this draft  ")
        for (host, id) in [("laptop", "fixture"), ("studio", "other")] {
            let other = ThreadComposerDraftStore(target: .init(hostID: host, provider: .codex, threadID: id),
                                                 directory: draftDirectory)!
            let unrelated = try other.load()
            precondition(unrelated == nil)
        }
        try await reload()
        try await check("document.querySelector('#input').value === '  Keep this draft  '")
        _ = try await view.evaluateJavaScript("""
        const attachment = new DataTransfer();
        attachment.items.add(new File([new Uint8Array([1])], "attach.png", {type: "image/png"}));
        document.querySelector('#image-picker').files = attachment.files;
        document.querySelector('#image-picker').dispatchEvent(new Event('change'));
        0
        """)
        try await check("document.querySelectorAll('.draft-image').length === 1")
        try await reload()
        try await check("document.querySelector('#input').value === '  Keep this draft  ' && document.querySelector('#message').textContent.includes('Reattach') && !document.querySelector('.draft-image')")
        try await edit("Newer draft")
        try drafts.sending(original.id, confirmed: true)
        let newer = try drafts.load()
        precondition(newer?.text == "Newer draft", "Late delivery cannot remove the next edit")
        loseSendReply = true
        _ = try await view.evaluateJavaScript("document.querySelector('#composer').requestSubmit(); 0")
        try await check("document.querySelector('#message').textContent.includes('Delivery uncertain')")
        loseSendReply = false
        try await reload()
        try await check("document.querySelector('#input').value === 'Newer draft' && document.querySelector('#message').textContent.includes('wasn’t confirmed')")
        precondition(seen.filter { $0.0 == "send" }.count == 1, "Recovery cannot initiate another send")
        try await edit("")
        try await reload()
        try await check("document.querySelector('#input').value === '' && document.querySelector('#send').disabled")
        let erased = try drafts.load()
        precondition(erased == nil)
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
          const questions = [{id: 'browser', questions: [{id: 'pick', title: 'Pick one',
            options: [{label: 'Automatic'}, {label: 'Button'}], allowOther: true}]}];
          const approvals = window.approval ? [{id: 'request', title: 'Approve', detail: 'Test task'}] : [];
          return Response.json({snapshot: {thread, revision: '1', turns: [], approvals,
            questions: thread?.id === 'Second' ? [] : questions, canSend: true}});
        };
        """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        view.loadFileURL(entry, allowingReadAccessTo: entry.deletingLastPathComponent())
        try await check("document.querySelectorAll('.thread-row').length === 2")
        _ = try await view.evaluateJavaScript("document.querySelector('.thread-row').click(); 0")
        try await check("document.querySelector('#title').textContent === 'First'")
        try await check("document.title.startsWith('First · Open question') && document.querySelector('link[rel=icon]').dataset.state === 'question'")
        _ = try await view.evaluateJavaScript("window.approval = true; 0")
        try await check("document.title.startsWith('First · Needs approval') && document.querySelector('link[rel=icon]').dataset.state === 'alert'")
        _ = try await view.evaluateJavaScript("window.approval = false; document.querySelector('#branch-chat').click(); document.querySelectorAll('.thread-row')[1].click(); 0")
        try await check("document.querySelector('#title').textContent === 'Second' && !document.querySelector('#branch-chat').disabled")
        try await check("document.title === 'Second · SlopZooka' && document.querySelector('link[rel=icon]').dataset.state === 'default'")
        _ = try await view.evaluateJavaScript("document.querySelector('.thread-row').click(); 0")
        try await check("document.querySelector('#title').textContent === 'First'")
        _ = try await view.evaluateJavaScript("document.querySelector('#input').value = 'New draft'; releaseBranch(); 0")
        try await check("catalogLoads === 2 && document.querySelector('#title').textContent === 'First' && document.querySelector('#input').value === 'New draft'")
        _ = try await view.evaluateJavaScript("document.querySelector('#branch-chat').click(); 0")
        try await check("document.querySelector('#title').textContent === 'Branch'")
        _ = try await view.evaluateJavaScript("document.querySelector('.question-option').click(); 0")
        try await check("document.querySelector('.question-option')?.getAttribute('aria-pressed') === 'true' && !document.querySelector('.question-send').disabled")
    }
}
