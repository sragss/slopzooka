import Foundation

/// Text belongs to an utterance, whose lifetime can be shorter than a speech task.
/// On-device recognition can publish utterance metadata without setting isFinal,
/// then replace its hypothesis with the next utterance (or an empty final result).
struct SpeechRecognitionSegment {
    private(set) var transcript = ""

    /// Returns whether this utterance should be committed before accepting more audio.
    mutating func receive(_ text: String, isFinal: Bool, hasUtteranceMetadata: Bool,
        isFinishing: Bool = false, hasError: Bool = false) -> Bool {
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            transcript = text
        }
        // endAudio can report an error instead of a final result; the last
        // nonempty hypothesis still completes the requested Send or rotation.
        return isFinal || (hasUtteranceMetadata && !transcript.isEmpty) || (isFinishing && hasError)
    }

    /// Leave time to finalize and rearm before the framework's one-minute task limit.
    static func shouldRotate(elapsed: TimeInterval, progressive: Bool = false) -> Bool { !progressive && elapsed >= 50 }
}

/// Only restore known spellings present in this hold. Never interpret thread text as a regex.
struct SpeechSpelling {
    private let rules: [(NSRegularExpression, String)]

    init(hints: [String]) {
        let names = Set(hints)
        let aliases = [
            "SlopZooka": "slop ?zooka", "SwiftUI": "swift ?ui", "WebKit": "web ?kit",
            "visionOS": "vision ?os", "macOS": "mac ?os", "GitHub": "git ?hub",
            "OpenAI": "open ?ai", "ChatGPT": "chat ?gpt", "TypeScript": "type ?script",
            "SpeechTranscriber": "speech ?transcriber", "SpeechAnalyzer": "speech ?analyzer",
        ]
        var candidates = aliases.filter { names.contains($0.key) }
        for name in names where name.range(of: #"^GPT-[0-9]+\.[0-9]+ [A-Za-z]+$"#, options: .regularExpression) != nil {
            candidates[name] = "GPT[- ]?" + NSRegularExpression.escapedPattern(for: String(name.dropFirst(4)))
        }
        rules = candidates.compactMap { name, alias in
            let pattern = #"(?<![\w./@-])"# + alias + #"(?![\w/@-]|\.\w)"#
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
            return (regex, name)
        }
    }

    func apply(_ text: String) -> String {
        rules.reduce(text) { result, rule in
            rule.0.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: rule.1)
        }
    }
}
