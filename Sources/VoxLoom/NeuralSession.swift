import Foundation
import AudioKitCore
import StudioCore

/// Only the inference worker accesses the model. A new target replaces
/// the pending one if several shortcuts arrive during one microphone block.
final class NeuralSession: @unchecked Sendable {
    private let lock = NSLock()
    private let engine: NeuralEngine
    private var pending: NeuralVoice?
    let delay: TimeInterval
    let block: Int
    private let blockDurationTimeout: TimeInterval

    init(_ voice: NeuralVoice, rate: Double, mode: NeuralMode) throws {
        let stream = try NeuralEngine(voice: voice, rate: rate, mode: mode)
        engine = stream
        blockDurationTimeout = voice.workerRole == nil ? 1.5 : 2.5
        delay = Double(stream.delayFrames) / rate
        block = stream.blockFrames
    }

    func replace(_ voice: NeuralVoice) {
        lock.withLock { pending = voice }
    }

    var processor: LiveProcessor {
        LiveProcessor(blockFrames: block, timeout: blockDurationTimeout, process: { [self] input in
            let next = lock.withLock {
                defer { pending = nil }
                return pending
            }
            if let next { try engine.retarget(next) }
            return try engine.process(input)
        }, cancel: { [engine] in engine.cancel() })
    }
}
