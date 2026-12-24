import Foundation
import AudioKitCore
import StudioCore

/// The HAL thread never touches the engine. Swap prepared models only at a
/// block boundary on the dedicated inference worker. Never substitute dry audio.
final class NeuralSession: @unchecked Sendable {
    private let lock = NSLock()
    private var engine: NeuralEngine
    private let rate: Double
    let delay: TimeInterval
    let block: Int

    init(_ voice: NeuralVoice, rate: Double) throws {
        self.rate = rate
        let stream = try NeuralEngine(voice: voice, rate: rate)
        engine = stream
        delay = Double(stream.delayFrames) / rate
        block = stream.blockFrames
    }

    func replace(_ voice: NeuralVoice) throws {
        let next = try NeuralEngine(voice: voice, rate: rate)
        lock.withLock { engine = next }
    }

    var processor: LiveProcessor {
        LiveProcessor(blockFrames: block, timeout: 1.5) { [self] input in
            let current = lock.withLock { engine }
            return try current.process(input)
        }
    }
}
