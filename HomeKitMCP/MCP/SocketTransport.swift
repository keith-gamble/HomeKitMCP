import Darwin
import Foundation
import Logging
import MCP

/// Newline-delimited JSON-RPC over one accepted socket, the same framing as stdio.
/// Reads are driven by a dispatch source, so an idle connection costs nothing.
actor SocketTransport: Transport {
    nonisolated let logger = Logger(
        label: "homekitmcp.transport.socket",
        factory: { _ in SwiftLogNoOpLogHandler() })

    private let fd: Int32
    private let queue = DispatchQueue(label: "homekitmcp.socket.read")
    private var source: DispatchSourceRead?
    private var isConnected = false
    private var closed = false
    private let stream: AsyncThrowingStream<Data, Swift.Error>
    private let continuation: AsyncThrowingStream<Data, Swift.Error>.Continuation

    init(fileDescriptor: Int32) {
        fd = fileDescriptor
        (stream, continuation) = AsyncThrowingStream.makeStream()
    }

    func connect() async throws {
        guard !isConnected else { return }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        isConnected = true

        let fd = self.fd
        let continuation = self.continuation
        let reader = LineReader()
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [source] in
            var buffer = [UInt8](repeating: 0, count: 16 * 1024)
            while true {
                let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
                if n > 0 {
                    for line in reader.append(buffer[..<n]) {
                        continuation.yield(line)
                    }
                } else if n < 0 && (errno == EAGAIN || errno == EINTR) {
                    return
                } else {
                    // EOF or a hard error: the client has gone.
                    continuation.finish()
                    source.cancel()
                    return
                }
            }
        }
        source.resume()
        self.source = source
    }

    func disconnect() async {
        guard isConnected else { return }
        isConnected = false
        continuation.finish()
        source?.cancel()
        source = nil
        if !closed {
            closed = true
            close(fd)
        }
    }

    func send(_ message: Data) async throws {
        guard isConnected else { throw MCPError.transportError(POSIXError(.ENOTCONN)) }
        var remaining = message
        remaining.append(UInt8(ascii: "\n"))
        while !remaining.isEmpty {
            let n = remaining.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            if n > 0 {
                remaining = remaining.dropFirst(n)
            } else if n < 0 && (errno == EAGAIN || errno == EINTR) {
                try await Task.sleep(for: .milliseconds(5))
            } else {
                throw MCPError.transportError(POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO))
            }
        }
    }

    func receive() -> AsyncThrowingStream<Data, Swift.Error> {
        stream
    }
}

/// Splits a byte stream into newline-terminated messages. Only touched from the read queue.
nonisolated private final class LineReader: @unchecked Sendable {
    private var pending = Data()

    func append(_ bytes: ArraySlice<UInt8>) -> [Data] {
        pending.append(contentsOf: bytes)
        var lines: [Data] = []
        while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
            let line = pending[pending.startIndex..<newline]
            pending = Data(pending[(newline + 1)...])
            if !line.isEmpty { lines.append(Data(line)) }
        }
        return lines
    }
}
