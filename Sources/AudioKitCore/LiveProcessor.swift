import CAudioBridge
import Foundation

/// A single live session. Each call receives exactly blockFrames dry mono
/// samples at the input device's native rate, in order on one worker thread.
/// Return the same number of samples at the same rate. DSP, recording,
/// monitoring and the virtual microphone all receive the converted signal.
///
/// cancel runs on the control thread, possibly during process. It must be
/// thread-safe, interrupt any blocking I/O promptly, and never call back into
/// LiveAudio. Use a fresh session for a subsequent start.
public struct LiveProcessor {
    let blockFrames: Int
    let timeout: TimeInterval
    let process: ([Float]) throws -> [Float]
    let cancel: () -> Void

    public init(blockFrames: Int, timeout: TimeInterval = 3,
                process: @escaping ([Float]) throws -> [Float],
                cancel: @escaping () -> Void = {}) {
        self.blockFrames = blockFrames
        self.timeout = timeout
        self.process = process
        self.cancel = cancel
    }
}

/// The lifetime of the worker's port is independent of the HAL stream.
/// A model that has not returned yet cannot touch a stopped/new stream.
final class ProcessorWorker: @unchecked Sendable {
    private let port: OpaquePointer
    private let processor: LiveProcessor
    private let state = NSLock()
    private var error: AudioError?

    init(stream: OpaquePointer, processor: LiveProcessor) throws {
        guard let count = UInt32(exactly: processor.blockFrames),
              let port = vl_stream_attach_processor(stream, count, processor.timeout) else {
            throw AudioError.processor("无法创建音频缓冲，请检查模型的分块时长和超时设置。")
        }
        self.port = port
        self.processor = processor
    }

    deinit { vl_port_release(port) }

    var latency: TimeInterval { vl_port_latency(port) }

    func start() {
        DispatchQueue(label: "io.github.lanlan-blue.voxloom.model", qos: .userInitiated)
            .async { [self] in run() }
    }

    func cancel() {
        vl_port_cancel(port)
        processor.cancel()
    }

    func checkHealth() throws {
        if vl_port_timed_out(port) {
            throw AudioError.processor("模型响应超时，已停止传输。请检查模型服务或降低运算负载。")
        }
        if let failure = state.withLock({ error }) { throw failure }
    }

    private func run() {
        var block = [Float](repeating: 0, count: processor.blockFrames)
        let count = UInt32(processor.blockFrames)
        while vl_port_running(port) {
            if !vl_port_receive(port, &block, count) {
                // Keep all waiting on this thread. The HAL never dispatches
                // blocks, calls Swift or takes a lock to notify the worker.
                Thread.sleep(forTimeInterval: 0.001)
                continue
            }
            do {
                let output = try autoreleasepool { try processor.process(block) }
                guard output.count == block.count, output.allSatisfy(\.isFinite) else {
                    throw AudioError.processor("模型返回音频长度有误或包含无效采样。")
                }
                guard vl_port_submit(port, output, count) else { return }
            } catch {
                let failure = (error as? AudioError) ?? .processor(error.localizedDescription)
                state.withLock { self.error = failure }
                vl_port_cancel(port)
                return
            }
        }
    }
}
