import Foundation

extension FileHandle {
    /// The lines a child process writes to this pipe, as they arrive; ends when the process closes it.
    ///
    /// Not `bytes.lines`: Foundation reads every `FileHandle.bytes` on one shared serial queue with a
    /// blocking read, so one quiet process (the Dispatch brain between turns) held up every agent's output,
    /// and their replies never arrived. Each pipe here is read on its own as data comes in.
    nonisolated var lines: AsyncStream<String> {
        AsyncStream { continuation in
            let buffer = LineBuffer()
            readabilityHandler = { handle in
                let chunk = handle.availableData
                if chunk.isEmpty {
                    // End of file: the process closed its side.
                    handle.readabilityHandler = nil
                    if let rest = buffer.finish() { continuation.yield(rest) }
                    continuation.finish()
                    return
                }
                for line in buffer.append(chunk) { continuation.yield(line) }
            }
            continuation.onTermination = { [weak self] _ in self?.readabilityHandler = nil }
        }
    }
}

/// Bytes waiting for the end of their line. Only touched from one pipe's readability handler, one call at a time.
private nonisolated final class LineBuffer: @unchecked Sendable {
    private var pending = Data()

    func append(_ chunk: Data) -> [String] {
        pending.append(chunk)
        var lines: [String] = []
        while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
            lines.append(Self.text(pending[pending.startIndex..<newline]))
            pending.removeSubrange(pending.startIndex...newline)
        }
        return lines
    }

    func finish() -> String? {
        defer { pending.removeAll() }
        return pending.isEmpty ? nil : Self.text(pending)
    }

    private static func text(_ bytes: Data) -> String {
        var line = String(decoding: bytes, as: UTF8.self)
        if line.hasSuffix("\r") { line.removeLast() }
        return line
    }
}
