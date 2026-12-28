// Goftar, GPL-3.0-or-later. Uses speech code from Pech Pech (c) 2026 Maysam Shahsavari.
import AVFoundation
import SwiftUI

@MainActor @Observable final class Recorder {
    enum Mode { case idle, recording, paused }
    var state = Mode.idle
    var status = "در حال آماده‌سازی…"
    var partial = ""
    var ready: Bool { streamer != nil }
    private var streamer: TinyASRStreamer?
    private let mic = MicCapture()
    private var loop: Task<Void, Never>?
    private var store: Store?
    private var starting = false

    func load(into store: Store) async {
        guard streamer == nil else { return }
        self.store = store
        do {
            let folder = Bundle.main.resourceURL!.appending(path: "TinyASR")
            streamer = try TinyASRStreamer(modelURL: folder.appending(path: "en-fa.tzf"),
                                           vadURL: folder.appending(path: "silero_vad.onnx"))
            status = "آماده"
            NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in if self?.state == .recording { self?.pause() } }
            }
        } catch { status = "خطا: \(error.localizedDescription)" }
    }

    func start() async {
        guard let streamer, !starting, state != .recording else { return }
        starting = true
        defer { starting = false }
        guard await MicCapture.requestPermission() else { status = "دسترسی میکروفون لازم است"; return }
        await loop?.value
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .default)
            try session.setActive(true)
            await streamer.reset()
            try mic.start()
        } catch { status = "ضبط آغاز نشد: \(error.localizedDescription)"; return }
        state = .recording
        status = "در حال ضبط"
        loop = Task { await run(streamer) }
    }

    func pause() { mic.stop(); state = .paused; status = "مکث" }
    func stop() { mic.stop(); state = .idle; status = "آماده" }

    private func run(_ streamer: TinyASRStreamer) async {
        var sentence = ""
        var lastWords = Date()
        var last = false
        while !last {
            last = state != .recording
            let chunk = mic.samples(from: 0)
            mic.dropFirst(chunk.count)
            var events: [StreamingEvent] = []
            var open = ""
            var ended = false
            do {
                events = try await streamer.push(chunk)
                if last { events += try await streamer.finish() }
            } catch { store?.error = error.localizedDescription }
            for event in events {
                switch event {
                case .commit(let text, _): sentence += (sentence.isEmpty ? "" : " ") + text; lastWords = Date()
                case .partial(let text): open = text; partial = text; if !text.isEmpty { lastWords = Date() }
                case .endOfTurn(_, let p): if p > 0.5 { ended = true }
                }
            }
            if !events.isEmpty { partial = sentence + " " + open }
            // Save a whole phrase at a pause, so spoken labels are recognised.
            if !sentence.isEmpty, last || ended || Date().timeIntervalSince(lastWords) > 1.5 {
                store?.add(sentence)
                sentence = ""
                partial = open
            }
            if !last { try? await Task.sleep(for: .milliseconds(100)) }
        }
        partial = ""
    }
}
