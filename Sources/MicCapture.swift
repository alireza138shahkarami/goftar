//
//  MicCapture.swift
//  persianstt
//

import AVFoundation
import Foundation

enum AudioFormat {
    /// tinyasr, GTCRN and the spectrum meter all run on 16 kHz mono PCM.
    nonisolated static let sampleRate = 16_000
}

enum MicCaptureError: LocalizedError {
    case unsupportedInputFormat
    case converterUnavailable
    case conversionFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedInputFormat:
            "The microphone format is not supported."
        case .converterUnavailable:
            "Could not convert microphone audio to 16 kHz."
        case .conversionFailed(let reason):
            "Audio conversion failed: \(reason)"
        }
    }
}

/// `AVAudioEngine` input tap resampled to 16 kHz mono `Float`, buffered until the pipeline consumes it.
/// The tap callback runs on a Core Audio thread, so all buffer access goes through `lock`.
nonisolated final class MicCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = ContiguousArray<Float>()
    private var engine: AVAudioEngine?
    private var converter: AVAudioConverter?
    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: Double(AudioFormat.sampleRate),
        channels: 1,
        interleaved: false)!

    var sampleCount: Int {
        lock.withLock { buffer.count }
    }

    /// Up to `maxCount` samples starting at `start` (clamped to what is buffered).
    func samples(from start: Int, maxCount: Int = .max) -> [Float] {
        lock.withLock {
            let lower = min(max(0, start), buffer.count)
            let upper = lower + min(maxCount, buffer.count - lower)
            return Array(buffer[lower..<upper])
        }
    }

    func lastSamples(_ count: Int) -> [Float] {
        lock.withLock { Array(buffer.suffix(count)) }
    }

    /// Drops the oldest `count` samples (already consumed by the pipeline).
    func dropFirst(_ count: Int) {
        lock.withLock {
            buffer.removeFirst(min(max(0, count), buffer.count))
        }
    }

    func purge(keepingLast count: Int) {
        lock.withLock {
            let drop = buffer.count - min(max(0, count), buffer.count)
            buffer.removeFirst(drop)
        }
    }

    /// Clears the buffer and starts a fresh tap. Call off the main actor: `AVAudioEngine.start` is synchronous.
    func start() throws {
        stop()
        lock.withLock { buffer.removeAll(keepingCapacity: true) }
        try startEngine()
    }

    /// Restarts the tap after an interruption, keeping buffered audio.
    func resume() throws {
        stop()
        try startEngine()
    }

    func stop() {
        guard let engine else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        self.engine = nil
        converter = nil
    }

    private func startEngine() throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw MicCaptureError.unsupportedInputFormat
        }
        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw MicCaptureError.converterUnavailable
        }
        let bufferSize = AVAudioFrameCount(inputFormat.sampleRate * 0.1)
        input.installTap(onBus: 0, bufferSize: bufferSize, format: inputFormat) { [weak self] pcm, _ in
            self?.append(pcm, converter: converter)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        self.engine = engine
        self.converter = converter
    }

    private func append(_ pcm: AVAudioPCMBuffer, converter: AVAudioConverter) {
        guard let converted = try? Self.convert(pcm, with: converter, to: targetFormat) else { return }
        lock.withLock { buffer.append(contentsOf: converted) }
    }

    private static func convert(
        _ input: AVAudioPCMBuffer,
        with converter: AVAudioConverter,
        to format: AVAudioFormat) throws -> [Float] {
        let ratio = format.sampleRate / input.format.sampleRate
        let capacity = AVAudioFrameCount(Double(input.frameLength) * ratio) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            throw MicCaptureError.converterUnavailable
        }
        var consumed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if consumed {
                inputStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            inputStatus.pointee = .haveData
            return input
        }
        if status == .error {
            throw MicCaptureError.conversionFailed(error?.localizedDescription ?? "unknown")
        }
        guard let channel = output.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }

    static func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    /// Any file `AVAudioFile` can read, as 16 kHz mono `Float`.
    static func loadAudioFile(at url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let target = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(AudioFormat.sampleRate),
            channels: 1,
            interleaved: false)!
        guard let converter = AVAudioConverter(from: file.processingFormat, to: target),
              let input = AVAudioPCMBuffer(
                pcmFormat: file.processingFormat,
                frameCapacity: AVAudioFrameCount(file.length)) else {
            throw MicCaptureError.converterUnavailable
        }
        try file.read(into: input)
        let ratio = target.sampleRate / file.processingFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(file.length) * ratio) + 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else {
            throw MicCaptureError.converterUnavailable
        }
        var consumed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if consumed {
                inputStatus.pointee = .endOfStream
                return nil
            }
            consumed = true
            inputStatus.pointee = .haveData
            return input
        }
        if status == .error {
            throw MicCaptureError.conversionFailed(error?.localizedDescription ?? "unknown")
        }
        guard let channel = output.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }
}
