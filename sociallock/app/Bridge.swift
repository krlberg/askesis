// Askesis: the private pipe to the Python engine (`social-lock bridge`).
//
// One JSON request per line on stdin, one JSON reply per line on stdout. No network, no port:
// only this app can talk to the engine it started. Passwords never come back over this pipe
// except when you press "Show" after the unlock date.

import Foundation

/// The demo build runs on throwaway vaults. Only it listens to the SOCIALLOCK_ test settings: in the real app they
/// could be used to skip Touch ID or to swap in another engine.
let isDemo = Bundle.main.bundleIdentifier == "local.sociallock.demo"
let env = isDemo ? ProcessInfo.processInfo.environment : [:]
let bundleInfo = Bundle.main.infoDictionary ?? [:]
/// What the engine gets to see: the basics, nothing that can change how it runs.
let engineEnv = isDemo ? ProcessInfo.processInfo.environment
    : ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "en_US.UTF-8", "TMPDIR": NSTemporaryDirectory()]
/// The engine ships inside the app (Contents/Resources/engine). SOCIALLOCK_LAUNCHER overrides it for tests.
let launcherPath = env["SOCIALLOCK_LAUNCHER"]
    ?? Bundle.main.resourceURL.map { $0.appendingPathComponent("engine/social-lock").path }
    ?? ""

struct BridgeError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

final class Bridge: @unchecked Sendable {
    private let proc = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var buffer = Data()
    private var nextId = 1
    private var waiting: [Int: (Result<Data, BridgeError>) -> Void] = [:]
    var onStop: (() -> Void)?

    var isRunning: Bool { proc.isRunning }

    func start() throws {
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = [launcherPath, "bridge"]
        proc.environment = engineEnv
        proc.standardInput = input
        proc.standardOutput = output
        proc.standardError = FileHandle.standardError
        output.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }  // the engine is gone: left in place, macOS calls this again and again
            DispatchQueue.main.async { self?.consume(d) }
        }
        proc.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                for (_, reply) in self.waiting {
                    reply(.failure(BridgeError(message: "Askesis's engine stopped. Quit and open the app again.")))
                }
                self.waiting.removeAll()
                self.onStop?()
            }
        }
        try proc.run()
    }

    /// Sends one request; the reply's "data" comes back as JSON bytes.
    func send(_ path: String, _ body: [String: Any] = [:], reply: @escaping (Result<Data, BridgeError>) -> Void) {
        guard proc.isRunning else {
            reply(.failure(BridgeError(message: "Askesis's engine isn't running. Quit and open the app again.")))
            return
        }
        let id = nextId
        nextId += 1
        let req: [String: Any] = ["id": id, "path": path, "body": body]
        guard var line = try? JSONSerialization.data(withJSONObject: req) else {
            reply(.failure(BridgeError(message: "Couldn't send that request.")))
            return
        }
        waiting[id] = reply
        line.append(10)
        input.fileHandleForWriting.write(line)
    }

    func call(_ path: String, _ body: [String: Any] = [:]) async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            DispatchQueue.main.async {
                self.send(path, body) { cont.resume(with: $0.mapError { $0 as Error }) }
            }
        }
    }

    private func consume(_ d: Data) {
        buffer.append(d)
        while let nl = buffer.firstIndex(of: 10) {
            let line = buffer.subdata(in: buffer.startIndex..<nl)
            buffer.removeSubrange(buffer.startIndex...nl)
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let id = obj["id"] as? Int, let reply = waiting.removeValue(forKey: id) else { continue }
            if (obj["ok"] as? Bool) == true {
                let payload = obj["data"] ?? NSNull()
                let data = (try? JSONSerialization.data(withJSONObject: payload, options: [.fragmentsAllowed])) ?? Data("null".utf8)
                reply(.success(data))
            } else {
                reply(.failure(BridgeError(message: (obj["error"] as? String) ?? "Something went wrong.")))
            }
        }
    }

    func stop() {
        try? input.fileHandleForWriting.close()  // the Python side clears the clipboard and exits
        let deadline = Date().addingTimeInterval(3)
        while proc.isRunning && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
    }
}
