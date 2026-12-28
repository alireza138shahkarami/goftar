//
//  StreamingRecognizer.swift
//  persianstt
//

import Foundation

enum StreamingEvent: Sendable, Equatable {
    /// Final words of a sentence; `end` is where its last word ends in the session's audio (s).
    case commit(text: String, end: Double)
    /// Words not final yet; replaces the previous partial.
    case partial(String)
    /// End-of-turn head at a pause (`probability` > 0.5: the sentence ends).
    case endOfTurn(at: Double, probability: Double)
}

/// Push-based recognizer that segments (its own Silero VAD) and commits on its own.
nonisolated protocol StreamingRecognizer: AnyObject, Sendable {
    /// Drops the current session and starts a new one.
    func reset() async
    /// 16 kHz mono PCM, any chunk size.
    func push(_ samples: [Float]) async throws -> [StreamingEvent]
    /// Commits the open sentence, then starts a new session.
    func finish() async throws -> [StreamingEvent]
}

/// Running totals per pass for the Debug stats panel.
struct STTDecodeStats: Equatable {
    var count = 0
    var audioSeconds: Double = 0
    var decodeSeconds: Double = 0

    var averageMilliseconds: Double {
        count == 0 ? 0 : decodeSeconds / Double(count) * 1000
    }

    /// Processing time / audio duration (lower is faster).
    var realTimeFactor: Double {
        audioSeconds == 0 ? 0 : decodeSeconds / audioSeconds
    }

    mutating func record(audioSeconds: Double, decodeSeconds: Double) {
        count += 1
        self.audioSeconds += audioSeconds
        self.decodeSeconds += decodeSeconds
    }
}

struct STTEngineStats: Equatable {
    /// Session pushes.
    var push = STTDecodeStats()
    /// Session finishes.
    var finish = STTDecodeStats()
    var commitCount = 0
    /// Audio heard after the last committed word, plus compute, summed (s).
    var commitDelaySeconds: Double = 0

    var isEmpty: Bool {
        push.count == 0 && finish.count == 0 && commitCount == 0
    }

    var averageCommitDelay: Double {
        commitCount == 0 ? 0 : commitDelaySeconds / Double(commitCount)
    }

    mutating func recordCommit(delay: Double) {
        commitCount += 1
        commitDelaySeconds += max(0, delay)
    }
}
