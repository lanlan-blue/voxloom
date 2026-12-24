import CAudioBridge
import CoreAudio
import Foundation
import VoxDSP

public enum AudioError: LocalizedError {
    case invalidRoute
    case invalidRate
    case deviceChanged(String)
    case notRunning
    case recordingActive
    case processor(String)
    case system(String, OSStatus)

    public var errorDescription: String? {
        switch self {
        case .invalidRoute:
            return "请选择实体麦克风作为输入、虚拟声卡作为输出，并使用耳机监听。"
        case .invalidRate:
            return "无法建立音频流。请检查设备采样率是否在 8–192 kHz 之间。"
        case let .deviceChanged(name):
            return "「\(name)」已断开或采样率已改变，请重新选择音频设备。"
        case .notRunning:
            return "请先启动麦克风。"
        case .recordingActive:
            return "请先结束录音再切换音频设备。"
        case let .processor(message):
            return "AI 变声异常。\(message)"
        case let .system(context, status):
            return "\(context)（Core Audio \(status)）"
        }
    }
}

/// Control-plane methods are serialized. The HAL callbacks run exclusively
/// in C and never contend for this lock or call into Swift or the UI.
public final class LiveAudio {
    private let lock = NSLock()
    private var stream: OpaquePointer?
    private var active: [SoundDevice] = []
    private var recording = false
    private var worker: ProcessorWorker?

    public init() {}
    deinit { stop() }

    public func start(input: SoundDevice, output: SoundDevice?,
                      monitor: SoundDevice?, params: VLParams, processor: LiveProcessor? = nil) throws {
        try lock.withLock {
            guard !recording else { throw AudioError.recordingActive }
            try Self.validate(input: input, output: output, monitor: monitor)
            let route = [input, output, monitor].compactMap { $0 }
            try Self.verify(route)
            close()
            guard let pending = vl_stream_create(input.sampleRate, output?.sampleRate ?? 0,
                                                 monitor?.sampleRate ?? 0, params) else {
                throw AudioError.invalidRate
            }
            do {
                let task = try processor.map { try ProcessorWorker(stream: pending, processor: $0) }
                let status = vl_stream_start(pending, input.id, output?.id ?? 0, monitor?.id ?? 0)
                guard status == noErr else {
                    throw AudioError.system("启动失败，请检查麦克风权限和设备状态", status)
                }
                stream = pending
                active = route
                worker = task
                task?.start()
            } catch {
                vl_stream_destroy(pending)
                throw error
            }
        }
    }

    static func validate(input: SoundDevice, output: SoundDevice?, monitor: SoundDevice?) throws {
        guard input.hasInput, !input.isVirtual else { throw AudioError.invalidRoute }
        if let output, !output.isVirtual || !output.hasOutput || output.uid == input.uid {
            throw AudioError.invalidRoute
        }
        if let monitor, monitor.isVirtual || !monitor.hasOutput || monitor.uid == output?.uid {
            throw AudioError.invalidRoute
        }
    }

    private static func verify(_ route: [SoundDevice]) throws {
        let current = devices()
        for device in route where !current.contains(device) {
            throw AudioError.deviceChanged(device.name)
        }
    }

    public func stop() {
        lock.withLock { close() }
    }

    /// Capture to converted output, excluding DSP, the endpoint FIFOs and
    /// any internal model lookahead. Returns zero before the first reply.
    public var processorLatency: TimeInterval {
        lock.withLock { worker?.latency ?? 0 }
    }

    private func close() {
        worker?.cancel()
        worker = nil
        if let stream { vl_stream_destroy(stream) }
        stream = nil
        active = []
        recording = false
    }

    public func update(_ params: VLParams) {
        lock.withLock {
            if let stream { vl_stream_update(stream, params) }
        }
    }

    public func trigger(_ index: Int) {
        guard (0..<6).contains(index) else { return }
        lock.withLock {
            if let stream { vl_stream_trigger(stream, Int32(index)) }
        }
    }

    public func levels() -> (input: Float, output: Float) {
        lock.withLock {
            var input: Float = 0, output: Float = 0
            if let stream { vl_stream_levels(stream, &input, &output) }
            return (input, output)
        }
    }

    /// Check once per second. If this throws, stop and offer a device refresh.
    public func checkHealth() throws {
        try lock.withLock {
            guard let stream else { return }
            try worker?.checkHealth()
            let status = vl_stream_health(stream)
            guard status == noErr else { throw AudioError.system("音频流或录音异常", status) }
            try Self.verify(active)
        }
    }

    /// Provide a new file URL or one explicitly selected with NSSavePanel.
    /// An existing file at this URL is replaced. Call endRecording to check
    /// for asynchronous disk errors before declaring the WAV saved.
    public func beginRecording(to url: URL) throws {
        try lock.withLock {
            guard let stream else { throw AudioError.notRunning }
            guard !recording else { throw AudioError.recordingActive }
            guard url.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
            let status = vl_stream_record(stream, url as CFURL)
            guard status == noErr else { throw AudioError.system("无法创建录音文件", status) }
            recording = true
        }
    }

    public func endRecording() throws {
        try lock.withLock {
            guard let stream else { return }
            let status = vl_stream_finish(stream)
            recording = false
            guard status == noErr else { throw AudioError.system("录音未完整保存", status) }
        }
    }
}
