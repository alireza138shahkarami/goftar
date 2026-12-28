//
//  TinyASRStreamer.swift
//  persianstt
//

import Darwin
import Foundation
internal import TinyASR

enum TinyASRError: LocalizedError {
    case loadFailed(String)
    case sessionFailed

    var errorDescription: String? {
        switch self {
        case .loadFailed(let reason):
            "tinyasr load failed: \(reason)"
        case .sessionFailed:
            "tinyasr could not start a session."
        }
    }
}

/// tinyasr en-fa Zipformer live session (GPL-3.0).
/// Its own Silero VAD and end-of-turn head decide sentence ends; objects are not thread-safe, hence the actor.
actor TinyASRStreamer: StreamingRecognizer {
    nonisolated(unsafe) private let models: OpaquePointer
    nonisolated(unsafe) private var session: OpaquePointer?
    /// `"fa"` when the model lists it, else nil (all of the model's languages).
    private let langs: String?
    private var hasAudio = false
    private let decoder = JSONDecoder()

    private struct RawWord: Decodable {
        let text: String
        let end: Double
        let join: Bool?
    }

    private struct RawEvent: Decodable {
        let type: String
        let words: [RawWord]?
        let open: [RawWord]?
        let tail: [RawWord]?
        let at: Double?
        let p: Double?
    }

    init(modelURL: URL, vadURL: URL) throws {
        let asr = try Data(contentsOf: modelURL, options: .alwaysMapped)
        let vad = try Data(contentsOf: vadURL, options: .alwaysMapped)
        var err = [CChar](repeating: 0, count: 512)
        let loaded = asr.withUnsafeBytes { asrBytes in
            vad.withUnsafeBytes { vadBytes in
                tinyasr_load(
                    asrBytes.bindMemory(to: UInt8.self).baseAddress, asrBytes.count,
                    vadBytes.bindMemory(to: UInt8.self).baseAddress, vadBytes.count,
                    &err, err.count)
            }
        }
        guard let loaded else {
            let reason = err.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            throw TinyASRError.loadFailed(reason)
        }
        tinyasr_set_threads(loaded, Self.performanceCoreCount())

        let codes = (0..<tinyasr_lang_count(loaded)).compactMap { index in
            tinyasr_lang(loaded, index).map { String(cString: $0) }
        }
        models = loaded
        langs = codes.contains { $0.lowercased() == "fa" } ? "fa" : nil
    }

    deinit {
        if let session {
            tinyasr_session_free(session)
        }
        tinyasr_free(models)
    }

    func reset() {
        if let session {
            tinyasr_session_free(session)
        }
        // beam 0: default 4 for full-context re-decodes; live stream text is always greedy.
        session = tinyasr_session_new(models, langs, nil, Self.monotonicSeconds, 0, 0)
        hasAudio = false
    }

    func push(_ samples: [Float]) throws -> [StreamingEvent] {
        guard !samples.isEmpty else { return [] }
        if session == nil {
            reset()
        }
        guard let session else { throw TinyASRError.sessionFailed }
        hasAudio = true
        let json = samples.withUnsafeBufferPointer { pcm in
            tinyasr_session_push(session, pcm.baseAddress, pcm.count)
        }
        return try events(from: json)
    }

    func finish() throws -> [StreamingEvent] {
        guard let session, hasAudio else { return [] }
        let result = try events(from: tinyasr_session_finish(session))
        reset()
        return result
    }

    private func events(from json: UnsafePointer<CChar>?) throws -> [StreamingEvent] {
        guard let json else { return [] }
        let data = Data(bytes: json, count: strlen(json))
        return try decoder.decode([RawEvent].self, from: data).compactMap { raw in
            switch raw.type {
            case "commit":
                let words = raw.words ?? []
                return .commit(text: Self.text(words), end: words.last?.end ?? 0)
            case "partial":
                return .partial(Self.text((raw.open ?? []) + (raw.tail ?? [])))
            case "eou":
                return .endOfTurn(at: raw.at ?? 0, probability: raw.p ?? 0)
            default:
                return nil
            }
        }
    }

    private static func text(_ words: [RawWord]) -> String {
        var text = ""
        for word in words {
            if !text.isEmpty, word.join != true {
                text += " "
            }
            text += word.text
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let monotonicSeconds: @convention(c) () -> Double = {
        Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000
    }

    private static func performanceCoreCount() -> UInt32 {
        var count: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("hw.perflevel0.physicalcpu", &count, &size, nil, 0) == 0, count > 0 else {
            return 2
        }
        return UInt32(count)
    }
}
