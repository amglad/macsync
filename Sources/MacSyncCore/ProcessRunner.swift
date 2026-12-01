import Foundation

public struct ProcessResult: Sendable {
    public var exitCode: Int32
    public var stdout: String
    public var stderr: String
    public var wasCancelled: Bool

    public var succeeded: Bool { exitCode == 0 && !wasCancelled }
}

/// Runs a subprocess on a background thread, streaming stdout lines.
/// Never touches the main thread; callers hop back to the MainActor themselves.
public final class ProcessRunner: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    public init() {}

    public func cancel() {
        lock.lock()
        cancelled = true
        let p = process
        lock.unlock()
        if let p, p.isRunning { p.terminate() }
    }

    /// - Parameter onLine: called (on a background queue) for each complete stdout line.
    public func run(
        executable: String,
        arguments: [String],
        onLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> ProcessResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    continuation.resume(returning: try self.runBlocking(executable: executable, arguments: arguments, onLine: onLine))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func runBlocking(
        executable: String,
        arguments: [String],
        onLine: (@Sendable (String) -> Void)?
    ) throws -> ProcessResult {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        p.standardInput = FileHandle.nullDevice
        // Make sure ssh can never fall back to a GUI/askpass password prompt.
        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "SSH_ASKPASS")
        env["LC_ALL"] = "en_US.UTF-8"
        p.environment = env

        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe

        let outBuffer = LineBuffer(onLine: onLine)
        let errBuffer = LineBuffer(onLine: nil)
        outPipe.fileHandleForReading.readabilityHandler = { h in outBuffer.append(h.availableData) }
        errPipe.fileHandleForReading.readabilityHandler = { h in errBuffer.append(h.availableData) }

        lock.lock()
        if cancelled {
            lock.unlock()
            return ProcessResult(exitCode: -1, stdout: "", stderr: "", wasCancelled: true)
        }
        process = p
        lock.unlock()

        try p.run()
        p.waitUntilExit()

        outPipe.fileHandleForReading.readabilityHandler = nil
        errPipe.fileHandleForReading.readabilityHandler = nil
        // Drain anything left after the handlers were removed.
        outBuffer.append(outPipe.fileHandleForReading.readDataToEndOfFile())
        errBuffer.append(errPipe.fileHandleForReading.readDataToEndOfFile())
        outBuffer.finish()
        errBuffer.finish()

        lock.lock()
        let wasCancelled = cancelled
        process = nil
        lock.unlock()

        return ProcessResult(
            exitCode: p.terminationStatus,
            stdout: outBuffer.text,
            stderr: errBuffer.text,
            wasCancelled: wasCancelled
        )
    }
}

/// Thread-safe accumulator that splits incoming bytes into lines.
private final class LineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var all = Data()
    private var pending = Data()
    private let onLine: (@Sendable (String) -> Void)?

    init(onLine: (@Sendable (String) -> Void)?) { self.onLine = onLine }

    func append(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        all.append(data)
        var lines: [String] = []
        if onLine != nil {
            pending.append(data)
            while let nl = pending.firstIndex(of: 0x0A) {
                lines.append(String(decoding: pending[pending.startIndex..<nl], as: UTF8.self))
                pending.removeSubrange(pending.startIndex...nl)
            }
        }
        lock.unlock()
        lines.forEach { onLine?($0) }
    }

    func finish() {
        lock.lock()
        let rest = pending
        pending = Data()
        lock.unlock()
        if !rest.isEmpty { onLine?(String(decoding: rest, as: UTF8.self)) }
    }

    var text: String {
        lock.lock(); defer { lock.unlock() }
        return String(decoding: all, as: UTF8.self)
    }
}
