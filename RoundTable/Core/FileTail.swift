import Foundation

/// Reads only the end of a file. Codex/Claude thread files can be over a gigabyte; the app only ever
/// needs their latest part (recent messages, latest usage), so it never loads them whole.
nonisolated enum FileTail {
    /// The last `maxBytes` of the file, starting at a line boundary.
    static func data(_ url: URL, maxBytes: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let start = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
        try? handle.seek(toOffset: start)
        guard var data = try? handle.readToEnd() else { return nil }
        // Drop the partial first line when we started mid-file.
        if start > 0, let newline = data.firstIndex(of: UInt8(ascii: "\n")) {
            data = data.subdata(in: data.index(after: newline)..<data.endIndex)
        }
        return data
    }

    /// Up to `maxBytes` ending at `end` (the file's end if nil), starting at a line boundary, and the
    /// offset it starts at: the `end` for reading the part before it. nil if the file can't be read.
    static func window(_ url: URL, maxBytes: Int, endingAt end: UInt64?) -> (Data, UInt64)? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let stop = min(end ?? size, size)
        var start = stop > UInt64(maxBytes) ? stop - UInt64(maxBytes) : 0
        try? handle.seek(toOffset: start)
        guard var data = try? handle.read(upToCount: Int(stop - start)) else { return nil }
        // Drop the partial first line when we started mid-file; the next page ends where this one begins,
        // so that line is read whole there. A partial line taking most of the window is one huge line
        // (megabytes of tool output or image data): skip it, or the next page would creep back a few bytes at a time.
        if start > 0 {
            if let newline = data.firstIndex(of: UInt8(ascii: "\n")) {
                let dropped = data.distance(from: data.startIndex, to: newline) + 1
                data = data.subdata(in: data.index(after: newline)..<data.endIndex)
                if dropped < maxBytes / 2 { start += UInt64(dropped) }
            } else {
                data = Data()   // all one partial line
            }
        }
        return (data, start)
    }

    /// The last lines (as JSON objects) within `maxBytes` of the end of the file.
    static func jsonLines(_ url: URL, maxBytes: Int) -> [[String: Any]] {
        guard let data = data(url, maxBytes: maxBytes) else { return [] }
        return data.split(separator: UInt8(ascii: "\n")).compactMap {
            try? JSONSerialization.jsonObject(with: Data($0)) as? [String: Any]
        }
    }

    static func size(_ url: URL) -> UInt64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? UInt64) ?? 0
    }
}
