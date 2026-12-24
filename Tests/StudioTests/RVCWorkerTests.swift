#if DEBUG
import AVFoundation
@testable import StudioCore
import Testing

struct RVCWorkerTests {
    private func child(_ program: String) -> Process {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = ["-I", "-B", "-c", """
            import sys, os, signal, struct, time
            source, sink = sys.stdin.buffer, sys.stdout.buffer
            def send(data):
                sink.write(data)
                sink.flush()
            def ready():
                send(b'VL')
                send(b'R1' + struct.pack('<I', 1234))
            \(program)
            """]
        return p
    }

    private func expectExit(_ p: Process) async throws {
        for _ in 0..<100 where p.isRunning { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!p.isRunning)
    }

    @Test func supportsInstalledCartoonModels() throws {
        let requested = Set(["xiongda", "xionger", "guangtouqiang", "huitailang", "sunwukong", "labixiaoxin"])
        #expect(requested.isSubset(of: RVCWorker.roles))
        #expect(RVCWorker.roles.isSubset(of: Set(Voice.bank.map(\.id))))
        for role in RVCWorker.roles {
            let v = try NeuralVoice(vector: [], referenceHz: 0, source: "test", training: nil, rvcRole: role)
            #expect(v.valid && v.tuning(for: .conversation) == Patch())
            #expect(v.badge == (role == "labixiaoxin" ? "RVC·日版" : "RVC·待核"))
        }
    }

    @Test func codecRolesAreSeparateFromRVC() throws {
        let v = try NeuralVoice(vector: [], referenceHz: 0, source: "test", training: nil, codecRole: "huitailang")
        #expect(v.workerRole == "huitailang" && v.engineName == "BiCodec" && v.rvcRole == nil)
        #expect(v.valid && v.tuning(for: .quality) == Patch())
        #expect(!RVCWorker.installed(role: "haimianbaobao", backend: .codec))
        #expect(!RVCWorker.hasProjection(role: "../huitailang", backend: .codec))
        #expect(throws: NeuralError.self) {
            try NeuralVoice(vector: [], referenceHz: 0, source: "", training: nil, rvcRole: "paidaxing", codecRole: "huitailang")
        }
        #expect(throws: NeuralError.self) {
            try NeuralVoice(vector: [], referenceHz: 0, source: "", training: nil, codecRole: "sunwukong")
        }
    }

    @Test func optionalReferenceCannotReplaceSavedVoiceOrLaunchWorker() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = root.appendingPathComponent("Candidates")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = NeuralFiles(runtime: root, models: root, directory: root)
        let url = dir.appendingPathComponent("xiongda.json")
        let voice = try NeuralVoice(vector: Array(repeating: 0.1, count: 256), referenceHz: 135, source: "对白 · 来源待核")
        try JSONEncoder().encode(voice).write(to: url)
        #expect(files.candidate(for: "xiongda")?.badge == "AI·待核")
        #expect(files.candidate(for: "../Candidates/xiongda") == nil)
        #expect(try files.read().isEmpty)
        let worker = try NeuralVoice(vector: [], referenceHz: 0, source: "来源待核", training: nil, rvcRole: "xiongda")
        try JSONEncoder().encode(worker).write(to: url)
        #expect(files.candidate(for: "xiongda") == nil)
        try Data(repeating: 1, count: 16385).write(to: url)
        #expect(files.candidate(for: "xiongda") == nil)
    }

    @Test func rejectUnknownRoles() {
        for role in ["../haimianbaobao", "haimianbaobao/", "xiongda/..", "", "lanyangyang.py"] {
            #expect(!RVCWorker.installed(role: role))
            #expect(throws: NeuralError.self) { try RVCWorker(role: role, rate: 48_000) }
        }
        #expect(throws: NeuralError.self) { try RVCWorker(role: "paidaxing", rate: .nan) }
    }

    @Test func framedPipeHandlesPartialReadsAndLargeWrites() async throws {
        let p = child("""
            ready()
            while True:
                data = source.read(38400 * 4)
                if not data: break
                samples = struct.unpack('<38400f', data)
                out = struct.pack('<38400f', *[-v for v in samples])
                send(out[:13])
                send(out[13:])
            """)
        do {
            let worker = try RVCWorker(testing: p, rate: 192_000)
            #expect(worker.blockFrames == 38_400)
            #expect(worker.delayFrames == 1234)
            let input = [Float](repeating: 0.125, count: worker.blockFrames)
            let result = try worker.process(input)
            #expect(result.count == input.count)
            #expect(result.allSatisfy { $0 == -0.125 })
            let silence = [Float](repeating: 0, count: worker.blockFrames)
            let quiet = try worker.process(silence)
            #expect(quiet.elementsEqual(silence))
        }
        try await expectExit(p)
    }

    @Test func rejectStartupFailure() async throws {
        for program in ["send(b'badmagic')", "send(b'VLR')", "time.sleep(30)"] {
            let p = child(program)
            let start = DispatchTime.now()
            #expect(throws: NeuralError.self) {
                try RVCWorker(testing: p, rate: 44_100, startup: 0.3)
            }
            #expect(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds < 2_000_000_000)
            try await expectExit(p)
        }
    }

    @Test func failClosedOnInvalidFrameOrLostConnection() async throws {
        for action in ["send(data)", "send(data[:12])", "send(bytes(6404))", "send(struct.pack('<f', 2) * 1600)",
                       "send(struct.pack('<f', float('nan')) * 1600)",
                       "time.sleep(30)", "os._exit(1)"] {
            let p = child("ready()\ndata = source.read(6400)\n" + action)
            let worker = try RVCWorker(testing: p, rate: 8_000, timeout: 0.25)
            let samples = [Float](repeating: 0.1, count: 1600)
            #expect(throws: NeuralError.self) { try worker.process(samples) }
            #expect(throws: CancellationError.self) { try worker.process(samples) }
            try await expectExit(p)
        }
    }

    @Test func cancelStartupWithoutWaitingForHandshake() async throws {
        let p = child("time.sleep(30)")
        let launch = Task.detached { try RVCWorker(testing: p, rate: 48_000, startup: 10) }
        for _ in 0..<100 where !p.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        launch.cancel()
        await #expect(throws: CancellationError.self) { try await launch.value }
        try await expectExit(p)
    }

    @Test func timeOutBlockedWriteAndReapUnresponsiveChild() async throws {
        let p = child("signal.signal(signal.SIGTERM, signal.SIG_IGN)\nready()\ntime.sleep(30)")
        let worker = try RVCWorker(testing: p, rate: 192_000, timeout: 0.1)
        let input = [Float](repeating: 0.2, count: worker.blockFrames)
        #expect(throws: NeuralError.self) { try worker.process(input) }
        try await expectExit(p)
    }

    @Test func cancelInterruptsBlockedRead() async throws {
        let p = child("ready()\nsource.read(35280)\ntime.sleep(30)")
        let worker = try RVCWorker(testing: p, rate: 44_100, timeout: 10)
        #expect(worker.blockFrames == 8820)
        let work = Task.detached {
            try worker.process([Float](repeating: 0.125, count: worker.blockFrames))
        }
        try await Task.sleep(for: .milliseconds(50))
        let start = DispatchTime.now()
        worker.cancel()
        worker.cancel()
        await #expect(throws: (any Error).self) { try await work.value }
        #expect(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds < 1_000_000_000)
        try await expectExit(p)
    }
}
#endif
