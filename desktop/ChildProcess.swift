import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

enum ChildEvent {
    case lines([Data], diagnostic: Bool)
    case exit(Int32)
    case failed(String)
}

final class ChildProcess {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let diagnostic = Pipe()
    private let writer = DispatchQueue(label: "claudette.desktop.stdin")
    private let workers = DispatchQueue(label: "claudette.desktop.readers", attributes: .concurrent)
    private let pendingWrites = DispatchSemaphore(value: 32)
    private let doctor: Bool
    private let deliver: (ChildEvent) -> Void

    init(executable: URL, project: URL, host: String, doctor: Bool,
         deliver: @escaping (ChildEvent) -> Void) throws {
        self.doctor = doctor
        self.deliver = deliver
        process.executableURL = executable
        process.currentDirectoryURL = project
        process.environment = try Launch.environment(host: host, source: ProcessInfo.processInfo.environment)
        process.arguments = try Launch.args(doctor: doctor)
        if doctor { process.standardInput = FileHandle.nullDevice } else { process.standardInput = input }
        process.standardOutput = output
        process.standardError = diagnostic
        try process.run()
        let readers = DispatchGroup()
        for (pipe, isDiagnostic) in [(output, false), (diagnostic, true)] {
            readers.enter()
            workers.async { [self] in
                read(pipe.fileHandleForReading, isDiagnostic: isDiagnostic)
                readers.leave()
            }
        }
        workers.async { [self] in
            process.waitUntilExit()
            let ready = readers.wait(timeout: .now() + 3)
            if ready == .timedOut {
                deliver(.failed("客户端已退出，但输出没有及时关闭。"))
            }
            deliver(.exit(process.terminationStatus))
            writer.async { [input] in try? input.fileHandleForWriting.close() }
        }
    }

    var pid: Int32 { process.processIdentifier }
    var running: Bool { process.isRunning }

    func send(_ frame: Frame) {
        guard !doctor, process.isRunning else { return }
        guard pendingWrites.wait(timeout: .now()) == .success else {
            deliver(.failed("发送队列已满。"))
            return
        }
        writer.async { [self] in
            defer { pendingWrites.signal() }
            guard process.isRunning else { return }
            do {
                var data = try JSONSerialization.data(withJSONObject: frame, options: [.sortedKeys])
                data.append(10)
                try input.fileHandleForWriting.write(contentsOf: data)
            } catch {
                deliver(.failed("客户端连接已断开，消息可能未发出。"))
            }
        }
    }

    func terminate() {
        if process.isRunning { process.terminate() }
    }

    private func read(_ handle: FileHandle, isDiagnostic: Bool) {
        defer { try? handle.close() }
        var reader = LineReader()
        var outputRejected = false
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = buffer.withUnsafeMutableBytes { bytes -> Int in
                #if canImport(Darwin)
                return Darwin.read(handle.fileDescriptor, bytes.baseAddress, bytes.count)
                #else
                return Glibc.read(handle.fileDescriptor, bytes.baseAddress, bytes.count)
                #endif
            }
            if count < 0 {
                if errno == EINTR { continue }
                if process.isRunning { deliver(.failed("客户端输出读取失败。")) }
                return
            }
            if count == 0 { break }
            if outputRejected { continue }
            do {
                let lines = try reader.feed(Data(buffer.prefix(count)))
                if !lines.isEmpty { deliver(.lines(lines, diagnostic: isDiagnostic)) }
            } catch {
                outputRejected = true
                deliver(.failed(error.localizedDescription))
            }
        }
        let remaining = reader.finish()
        if !outputRejected, !remaining.isEmpty { deliver(.lines([remaining], diagnostic: isDiagnostic)) }
    }
}
