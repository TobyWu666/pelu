import Foundation

/// Codex rollout files: `~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl` while
/// a thread is live, and `*.jsonl.zst` once Codex compresses it (current
/// Codex / ChatGPT.app compresses finished threads; `state_5.sqlite` still
/// lists the `.jsonl` path).
public enum CodexRollout {
    public static func isRolloutFile(_ url: URL) -> Bool {
        url.pathExtension == "jsonl" || url.lastPathComponent.hasSuffix(".jsonl.zst")
    }

    static func rolloutFiles(under root: URL, modifiedSince since: Date) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var result: [URL] = []
        for case let url as URL in enumerator where isRolloutFile(url) {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard values?.isRegularFile == true, (values?.contentModificationDate ?? .distantPast) >= since else { continue }
            result.append(url)
        }
        return result
    }

    static func isCompressed(_ url: URL) -> Bool { url.pathExtension == "zst" }

    /// Streams complete lines (without the newline) to `body`, reading 64 KiB
    /// at a time. Lines over `maximumLineBytes` are skipped, never buffered.
    /// Returns the splitter, for its statistics.
    @discardableResult
    static func forEachLine(
        in handle: FileHandle,
        compressed: Bool,
        maximumLineBytes: Int,
        readChunkBytes: Int = 64 * 1024,
        statistics: ((Int) -> Void)? = nil,
        body: (Data) -> Void
    ) throws -> LineSplitter {
        var splitter = LineSplitter(maximumLineBytes: maximumLineBytes)
        if compressed {
            try ZstdDecoder.decompress(read: { try handle.read(upToCount: $0) ?? Data() }) { bytes in
                statistics?(bytes.count)
                splitter.feed(bytes, body)
            }
        } else {
            while let chunk = try autoreleasepool(invoking: { try handle.read(upToCount: readChunkBytes) }), !chunk.isEmpty {
                statistics?(chunk.count)
                chunk.withUnsafeBytes { splitter.feed($0.bindMemory(to: UInt8.self), body) }
            }
        }
        splitter.finish(body)
        return splitter
    }

    /// Splits a byte stream into lines while holding at most one line.
    struct LineSplitter {
        let maximumLineBytes: Int
        private var line = Data()
        private var discarding = false
        private(set) var oversizedLines = 0
        private(set) var maximumBufferedBytes = 0

        init(maximumLineBytes: Int) { self.maximumLineBytes = maximumLineBytes }

        mutating func feed(_ bytes: UnsafeBufferPointer<UInt8>, _ onLine: (Data) -> Void) {
            var cursor = 0
            while cursor < bytes.count {
                let newline = bytes[cursor...].firstIndex(of: 10)
                let end = newline ?? bytes.count
                if !discarding {
                    if line.count + end - cursor > maximumLineBytes {
                        line.removeAll(keepingCapacity: true)
                        discarding = true
                        oversizedLines += 1
                    } else {
                        line.append(UnsafeBufferPointer(rebasing: bytes[cursor..<end]))
                        maximumBufferedBytes = max(maximumBufferedBytes, line.count)
                    }
                }
                guard newline != nil else { break }
                if !discarding, !line.isEmpty { autoreleasepool { onLine(line) } }
                line.removeAll(keepingCapacity: true)
                discarding = false
                cursor = end + 1
            }
        }

        /// A final line without a newline still counts.
        mutating func finish(_ onLine: (Data) -> Void) {
            if !discarding, !line.isEmpty { onLine(line) }
            line.removeAll()
            discarding = false
        }
    }
}
