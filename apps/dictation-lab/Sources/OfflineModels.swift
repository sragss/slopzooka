import AVFAudio
import Foundation
import whisper

enum LabError: LocalizedError {
    case audio, model, decode
    var errorDescription: String? {
        switch self {
        case .audio: "No usable audio. Try another take."
        case .model: "Couldn't load the bundled model."
        case .decode: "Transcription failed. Try a shorter take."
        }
    }
}

// Each actor owns one decoder. Reuse weights between partials, never recognition history.
private final class Weights {
    let pointer: OpaquePointer
    let isWhisper: Bool
    init(_ model: URL, whisper: Bool) throws {
        isWhisper = whisper
        #if targetEnvironment(simulator)
        let gpu = false
        #else
        let gpu = true
        #endif
        if whisper {
            var options = whisper_context_default_params()
            options.use_gpu = gpu
            guard let p = whisper_init_from_file_with_params(model.path, options) else { throw LabError.model }
            pointer = p
        } else {
            var options = parakeet_context_default_params()
            options.use_gpu = gpu
            guard let p = parakeet_init_from_file_with_params(model.path, options) else { throw LabError.model }
            pointer = p
        }
    }
    deinit {
        if isWhisper { whisper_free(pointer) } else { parakeet_free(pointer) }
    }
}

actor OfflineModels {
    private var weights: Weights?
    func decode(_ pcm: [Float], model: URL, prompt: String?, partial: Bool) throws -> String {
        try Task.checkCancellation()
        guard !pcm.isEmpty else { throw LabError.audio }
        if weights == nil { weights = try Weights(model, whisper: prompt != nil) }
        guard let context = weights?.pointer else { throw LabError.model }
        try Task.checkCancellation()
        let count = Int32(pcm.count)
        if let prompt {
            var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
            params.n_threads = 3
            params.print_progress = false
            params.print_realtime = false
            params.print_timestamps = false
            params.no_context = true
            if partial {
                // Keep the trained audio context and default retry policy. Shortening
                // the encoder window can turn a partial into a repetition loop.
                params.single_segment = true
            }
            let status = prompt.withCString { hint in
                params.initial_prompt = prompt.isEmpty ? nil : hint
                return whisper_full(context, params, pcm, count)
            }
            guard status == 0 else { throw LabError.decode }
            return (0..<whisper_full_n_segments(context)).map {
                String(cString: whisper_full_get_segment_text(context, $0))
            }.joined()
        }
        var params = parakeet_full_default_params(PARAKEET_SAMPLING_GREEDY)
        params.n_threads = 3
        params.no_context = true
        guard parakeet_full(context, params, pcm, count) == 0 else { throw LabError.decode }
        return (0..<parakeet_full_n_segments(context)).map {
            String(cString: parakeet_full_get_segment_text(context, $0))
        }.joined(separator: " ")
    }
}
