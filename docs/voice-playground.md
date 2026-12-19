# Voice Playground

A separate Vision Pro app for trying terminal voice interactions alongside
SlopZooka. Open **Voice Playground** on the headset; no Mac pairing is needed.

1. Choose **Enable Microphone** and allow speech recognition and microphone access.
2. Look at the microphone at the bottom right, then pinch and hold while speaking.
3. Release. Once the last words settle, a bar fills around the transcript box for
   two seconds.
4. Tap **×** above the microphone to cancel during that window. Otherwise the message appears
   in the demo with a short mechanical click and a soft border pulse. The transcript
   fades out in place, keeping its position and last words as it disappears.
5. Hold again for another message. Pauses while holding keep the same draft.

Long drafts follow the newest words at the bottom, with older lines fading at
the top. Scroll back to review; new transcription brings the latest line back
into view. The microphone stays free of a visible text label, and recording never
adds a separate Send button during pauses or recognition handoffs.

Messages only appear in this app and clear when its process exits. There is no
companion connection, account, terminal process, or command execution. Allowing
permissions happens before the first hold so permission dialogs do not interrupt
the interaction. If a permission was denied, enable it for Voice Playground in
Settings and try **Enable Microphone** again.

Try a short message, a pause mid-sentence, × near the end of the countdown,
and repeated sends. Check whether two seconds feels right and whether the click
and flash feel satisfying. The feedback is sound and visual motion; this prototype
does not provide physical hand haptics.

The app has its own bundle ID, `com.samragsdale.SlopZookaVoicePlayground`, and
microphone icon. Installing it leaves SlopZooka and its pairing alone. The demo builds the same voice controls and microphone controller as the production
app, with delivery routed to its local message list.

Development and verification commands are in [CONTRIBUTING](../CONTRIBUTING.md#voice-playground).

## Dictation Lab

Open **Dictation Lab** for a four-way comparison. Dictation is the existing
Apple engine. Transcriber is Apple's newer SpeechTranscriber with progressive
results. It may need a one-time US English asset download. All recognition runs
on the headset. The lab never sends a message or reads another app's window.

**Thread terms** shows a snapshot of ranked terms when supplied for testing.
Otherwise **View terms** shows the starter vocabulary. This editable list stays
fixed until edited or refreshed. To supply a snapshot, copy a JSON array of up to
40 short terms into the app container at `tmp/dictation-hints.json` with
`xcrun devicectl device copy to`. The lab consumes the file between takes.

1. Turn **Hints** off for a baseline. Choose **Record**, grant microphone and
   speech access, and speak when the button changes to **Stop**. The first launch warms both bundled models before recording is available.
2. Try “In SlopZooka, open WindowGateway and check the WebKit worktree.”
   Pause, correct yourself, or use your own prompt. Stop within 30 seconds
   or let recording end automatically.
3. Compare spelling, missing words and invented details across the four
   columns. Apple streams partial results. Whisper and Parakeet independently
   analyze the growing 16 kHz mono recording whenever free, with at least
   0.6 seconds of new audio between attempts. Each column shows time from
   recording start to first text, how many distinct draft updates appeared,
   and time from Stop to final. **At stop** preserves the last draft when
   it differs from the final. **No live words** means nothing appeared before Stop.
4. Enable **Hints**, edit the comma-separated vocabulary, then choose **Rerun**.
   The previous result stays below each new one. Dictation takes up to 100 short
   phrases. SpeechTranscriber receives the same list through AnalysisContext,
   but Apple does not guarantee it biases this model. Whisper gets the first
   24 terms as its prompt. Parakeet stays unprompted as a control.
5. **New take** replaces the recording. **Clear** discards the take and results.
   Audio stays in memory and clears on background or close. The bounded
   diagnostics in Library/Caches/timings contain per-engine timing, counts
   and completion status. Audio, vocabulary and transcript text are excluded.

Apple requires US English on-device recognition. If unavailable, the two bundled
models can still run. Rerun measures final transcription only. Use a new take to test live updates.

To build, run `apps/dictation-lab/prepare.sh` with XcodeGen installed. It checks
the downloads against pinned SHA-256 digests and generates
`apps/dictation-lab/DictationLab.xcodeproj`. Select your development team and
run the DictationLab scheme. The local build includes [whisper.cpp v1.9.2](https://github.com/ggml-org/whisper.cpp/releases/tag/v1.9.2),
[Whisper small.en Q5](https://huggingface.co/ggerganov/whisper.cpp) and
[Parakeet TDT 0.6B v3 Q4_K](https://huggingface.co/ggml-org/parakeet-GGUF).
The generated project, framework and weights stay out of Git.

For a simulator smoke test, place a mono 16 kHz WAV in the installed app's
Documents folder as `sample.wav` and launch the Debug build with
`-compareSample`. This bypasses microphone capture and permission prompts.
