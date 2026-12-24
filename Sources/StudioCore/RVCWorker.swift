import Darwin
import Foundation

/// One local RVC process per session. Open and process on a background worker.
/// Cancellation is safe from the control thread, including during pipe I/O.
public final class RVCWorker: @unchecked Sendable {
    public static let root = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/VoxLoom/RVC", isDirectory: true)
    private static let python = root.appendingPathComponent("venv/bin/python")
    private static let script = root.appendingPathComponent("worker.py")

    public static func installed(role: String) -> Bool {
        guard ["haimianbaobao", "paidaxing", "lanyangyang"].contains(role) else { return false }
        let fm = FileManager.default
        func owned(_ url: URL, _ type: FileAttributeType) -> Bool {
            guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                  attrs[.type] as? FileAttributeType == type,
                  let owner = attrs[.ownerAccountID] as? NSNumber,
                  let mode = attrs[.posixPermissions] as? NSNumber else { return false }
            return owner.uint32Value == geteuid() && mode.intValue & 0o022 == 0
        }
        guard owned(root, .typeDirectory), owned(script, .typeRegular),
              fm.isReadableFile(atPath: script.path), fm.isExecutableFile(atPath: python.path),
              (try? python.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
        else { return false }
        let models = root.appendingPathComponent("models", isDirectory: true)
        return ["\(role).npz", "\(role).json", "hubert.npz", "rmvpe.npz"].allSatisfy { name in
            let path = models.appendingPathComponent(name).path
            guard let attrs = try? fm.attributesOfItem(atPath: path),
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  let size = attrs[.size] as? NSNumber else { return false }
            return size.int64Value > 0 && fm.isReadableFile(atPath: path)
        }
    }

    public let blockFrames: Int
    public let delayFrames: Int
    private let channel: RVCChannel
    private let timeout: TimeInterval

    public convenience init(role: String, rate: Double) throws {
        guard (8_000...192_000).contains(rate), Self.installed(role: role) else {
            throw NeuralError("RVC 角色未安装或采样率不受支持。")
        }
        let process = Process()
        process.executableURL = Self.python
        process.currentDirectoryURL = Self.root
        process.arguments = ["-I", "-B", Self.script.path, role, String(Int(rate.rounded()))]
        process.environment = ["HOME": FileManager.default.homeDirectoryForCurrentUser.path,
                               "TMPDIR": FileManager.default.temporaryDirectory.path, "PATH": "/usr/bin:/bin"]
        try self.init(process: process, rate: rate, startup: 80, timeout: 2)
    }

    #if DEBUG
    convenience init(testing process: Process, rate: Double, startup: TimeInterval = 5, timeout: TimeInterval = 2) throws {
        try self.init(process: process, rate: rate, startup: startup, timeout: timeout)
    }
    #endif

    private init(process: Process, rate: Double, startup: TimeInterval, timeout: TimeInterval) throws {
        guard !Thread.isMainThread else { throw NeuralError("请在后台启动 RVC。") }
        guard (8_000...192_000).contains(rate) else { throw NeuralError("RVC 采样率无效。") }
        try Task.checkCancellation()
        self.timeout = timeout
        blockFrames = Int((rate * 0.2).rounded())
        let channel = try RVCChannel(process)
        var header = [UInt8](repeating: 0, count: 8)
        try header.withUnsafeMutableBytes { try channel.exchange(nil, into: $0, timeout: startup) }
        let delay = header.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) }
        guard header.prefix(4).elementsEqual("VLR1".utf8), Double(delay) <= 5 * rate else {
            throw NeuralError("RVC 启动响应无效，请检查本机安装。")
        }
        self.channel = channel
        delayFrames = Int(delay)
    }

    public func cancel() { channel.cancel() }

    public func process(_ input: [Float]) throws -> [Float] {
        guard !Thread.isMainThread else { throw NeuralError("请在后台运行 RVC。") }
        guard input.count == blockFrames, input.allSatisfy(\.isFinite) else {
            cancel()
            throw NeuralError("RVC 输入音频块无效。")
        }
        // Intel and Apple Silicon macOS both store Float in little-endian order.
        var output = [Float](repeating: 0, count: blockFrames)
        try output.withUnsafeMutableBytes { try channel.exchange(input, into: $0, timeout: timeout) }
        guard output.allSatisfy({ $0.isFinite && abs($0) <= 1 }),
              output != input || input.allSatisfy({ $0 == 0 }) else {
            cancel()
            throw NeuralError("RVC 返回异常音频或未经变声的原声，已停止传输。")
        }
        return output
    }
}

private final class RVCChannel {
    private let process: Process
    private let input, output: FileHandle
    private let state = NSLock(), operation = NSLock()
    private var stopped = false

    init(_ process: Process) throws {
        let request = Pipe(), reply = Pipe()
        input = request.fileHandleForWriting
        output = reply.fileHandleForReading
        self.process = process
        process.standardInput = request
        process.standardOutput = reply
        process.standardError = FileHandle.nullDevice
        // A failed write must throw, never deliver SIGPIPE to the audio app.
        guard fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
            throw NeuralError("无法配置 RVC 通道。")
        }
        for fd in [input.fileDescriptor, output.fileDescriptor] {
            let flags = fcntl(fd, F_GETFL)
            guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
                throw NeuralError("无法配置 RVC 通道。")
            }
        }
        try process.run()
    }

    deinit { cancel() }

    func cancel() {
        let first = state.withLock {
            if stopped { return false }
            stopped = true
            return true
        }
        guard first else { return }
        // Leave the descriptors valid until the last poll exits. Process owns
        // reaping the child. Escalate only if this specific child is still alive.
        let queue = DispatchQueue.global(qos: .utility)
        queue.async { [process, input, output, operation] in
            if process.isRunning { process.terminate() }
            operation.withLock {
                try? input.close()
                try? output.close()
            }
            queue.asyncAfter(deadline: .now() + .milliseconds(300)) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
    }

    func exchange(_ samples: [Float]?, into reply: UnsafeMutableRawBufferPointer, timeout: TimeInterval) throws {
        guard operation.try() else {
            if state.withLock({ stopped }) { throw CancellationError() }
            throw NeuralError("RVC 正在处理上一个音频块。")
        }
        defer { operation.unlock() }
        // FileHandle.fileDescriptor raises an Objective-C exception after
        // close. Check under the same operation lock used for closing.
        if state.withLock({ stopped }) { throw CancellationError() }
        let deadline = (DispatchTime.now() + timeout).uptimeNanoseconds
        do {
            if let samples {
                try checkBoundary()
                try samples.withUnsafeBytes { bytes in
                    try transfer(input.fileDescriptor, POLLOUT, bytes.count, deadline) { fd, offset, count in
                        Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), count)
                    }
                }
            }
            try transfer(output.fileDescriptor, POLLIN, reply.count, deadline) { fd, offset, count in
                Darwin.read(fd, reply.baseAddress!.advanced(by: offset), count)
            }
            if Task.isCancelled || state.withLock({ stopped }) { throw CancellationError() }
            try checkBoundary()
        } catch {
            cancel()
            throw error
        }
    }

    // There is exactly one response per request. A stray log line or an
    // extra sample would misalign every subsequent block.
    private func checkBoundary() throws {
        var p = pollfd(fd: output.fileDescriptor, events: Int16(POLLIN), revents: 0)
        if Darwin.poll(&p, 1, 0) > 0 {
            throw NeuralError("RVC 回复长度异常或进程已退出，已停止传输。")
        }
    }

    private func transfer(_ fd: Int32, _ event: Int32, _ count: Int, _ deadline: UInt64,
                          perform: (Int32, Int, Int) -> Int) throws {
        var p = pollfd(fd: fd, events: Int16(event), revents: 0)
        var done = 0
        let failure = NeuralError("RVC 进程已断开，已停止传输。")
        while done < count {
            if Task.isCancelled || state.withLock({ stopped }) { throw CancellationError() }
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { throw NeuralError("RVC 响应超时，已停止传输。") }
            let remaining = (deadline - now + 999_999) / 1_000_000
            let n = Darwin.poll(&p, 1, Int32(min(40, remaining)))
            if n == 0 || (n < 0 && errno == EINTR) { continue }
            guard n > 0, p.revents & p.events != 0 else { throw failure }
            let transferred = perform(fd, done, count - done)
            if transferred < 0 && (errno == EAGAIN || errno == EINTR) { continue }
            guard transferred > 0 else { throw failure }
            done += transferred
        }
    }
}
