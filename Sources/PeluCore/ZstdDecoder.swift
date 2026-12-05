import Foundation

/// Minimal streaming Zstandard decoder (RFC 8878), enough to read Codex's
/// `*.jsonl.zst` rollouts. macOS ships no zstd library, and Pelu takes no
/// third-party dependencies, so this decodes frames itself.
///
/// Supported: raw / RLE / compressed blocks, Huffman literals (1 or 4
/// streams, treeless repeats), predefined / RLE / FSE / repeat sequence
/// tables, repeat offsets, skippable frames. Not supported: dictionaries.
/// The content checksum is skipped, not verified. Memory stays bounded by
/// the frame's window (rejected above `maximumWindowBytes`) plus two blocks.
public enum ZstdDecoder {
    public enum Failure: Error, Equatable {
        case malformed(String)
        case unsupported(String)
    }

    public static let defaultMaximumWindowBytes = 16 << 20
    static let maximumBlockBytes = 128 << 10

    /// Decompress everything `read` yields; `emit` gets the output in order,
    /// at most one block (128 KiB) at a time. `read(n)` returns up to `n`
    /// bytes and empty data at end of input.
    public static func decompress(
        maximumWindowBytes: Int = defaultMaximumWindowBytes,
        read: (Int) throws -> Data,
        emit: (UnsafeBufferPointer<UInt8>) throws -> Void
    ) throws {
        try withoutActuallyEscaping(read) { read in
            let source = ByteSource(read: read)
            while try !source.atEnd() {
                let magic = try source.uint32()
                if magic == 0xFD2F_B528 {
                    try FrameDecoder(source: source, maximumWindowBytes: maximumWindowBytes).run(emit: emit)
                } else if magic & 0xFFFF_FFF0 == 0x184D_2A50 {
                    try source.skip(Int(try source.uint32()))
                } else {
                    throw Failure.malformed("bad magic")
                }
            }
        }
    }

    /// Whole-buffer convenience, for tests and small inputs.
    public static func decompress(_ data: Data, maximumWindowBytes: Int = defaultMaximumWindowBytes) throws -> Data {
        var offset = data.startIndex
        var output = Data()
        try decompress(maximumWindowBytes: maximumWindowBytes, read: { count in
            let end = min(data.endIndex, offset + count)
            defer { offset = end }
            return data[offset..<end]
        }, emit: { output.append($0) })
        return output
    }
}

// MARK: - Input

private final class ByteSource {
    private let readChunk: (Int) throws -> Data
    private var buffer = [UInt8]()
    private var position = 0
    private var exhausted = false

    init(read: @escaping (Int) throws -> Data) { readChunk = read }

    private func fill(_ needed: Int) throws {
        guard buffer.count - position < needed else { return }
        if position > 0 {
            buffer.removeSubrange(0..<position)
            position = 0
        }
        while buffer.count < needed, !exhausted {
            let chunk = try autoreleasepool { try readChunk(max(needed - buffer.count, 64 << 10)) }
            if chunk.isEmpty { exhausted = true } else { buffer.append(contentsOf: chunk) }
        }
    }

    func atEnd() throws -> Bool {
        try fill(1)
        return position >= buffer.count
    }

    func bytes(_ count: Int) throws -> ArraySlice<UInt8> {
        guard count >= 0 else { throw ZstdDecoder.Failure.malformed("negative size") }
        try fill(count)
        guard buffer.count - position >= count else { throw ZstdDecoder.Failure.malformed("truncated") }
        defer { position += count }
        return buffer[position..<(position + count)]
    }

    func byte() throws -> UInt8 { try bytes(1).first! }

    func uint32() throws -> UInt32 {
        try bytes(4).reversed().reduce(0) { $0 << 8 | UInt32($1) }
    }

    func skip(_ count: Int) throws {
        var remaining = count
        while remaining > 0 {
            let step = min(remaining, 64 << 10)
            _ = try bytes(step)
            remaining -= step
        }
    }
}

// MARK: - Bit readers

private func highBit(_ value: UInt32) -> Int { 31 - value.leadingZeroBitCount }

/// Little-endian, LSB-first reader for FSE table descriptions.
private struct ForwardBitReader {
    let bytes: [UInt8]
    var bitOffset = 0

    func peek(_ count: Int) -> UInt32 {
        var value: UInt64 = 0
        let first = bitOffset >> 3
        for index in 0..<8 where first + index < bytes.count {
            value |= UInt64(bytes[first + index]) << (8 * index)
        }
        return UInt32((value >> UInt64(bitOffset & 7)) & ((1 << UInt64(count)) - 1))
    }

    mutating func read(_ count: Int) -> UInt32 {
        defer { bitOffset += count }
        return peek(count)
    }

    var bytesConsumed: Int { (bitOffset + 7) >> 3 }
}

/// Zstd's backward bitstreams: read from the end, starting just below the
/// final byte's highest set bit. Reading past the start yields zeros and
/// makes `isOverflowed` true.
private struct BackwardBitReader {
    let base: UnsafePointer<UInt8>
    let count: Int
    var position: Int

    init(_ buffer: UnsafeBufferPointer<UInt8>) throws {
        guard let base = buffer.baseAddress, let last = buffer.last, last != 0 else {
            throw ZstdDecoder.Failure.malformed("empty bitstream")
        }
        self.base = base
        count = buffer.count
        position = (buffer.count - 1) * 8 + highBit(UInt32(last))
    }

    @inline(__always) private func word(at byte: Int) -> UInt64 {
        if byte + 8 <= count {
            return UnsafeRawPointer(base + byte).loadUnaligned(as: UInt64.self).littleEndian
        }
        var value: UInt64 = 0
        var index = 0
        while byte + index < count, index < 8 {
            value |= UInt64(base[byte + index]) << (8 * index)
            index += 1
        }
        return value
    }

    @inline(__always) private func bits(from start: Int, _ width: Int) -> UInt64 {
        let mask: UInt64 = (1 << UInt64(width)) - 1
        if start >= 0 { return (word(at: start >> 3) >> UInt64(start & 7)) & mask }
        let shift = -start
        return shift >= 64 ? 0 : (word(at: 0) << UInt64(shift)) & mask
    }

    @inline(__always) func peek(_ width: Int) -> Int { Int(bits(from: position - width, width)) }

    @inline(__always) mutating func skip(_ width: Int) { position -= width }

    @inline(__always) mutating func read(_ width: Int) -> Int {
        guard width > 0 else { return 0 }
        position -= width
        return Int(bits(from: position, width))
    }

    var isOverflowed: Bool { position < 0 }
    var isFinished: Bool { position == 0 }
}

// MARK: - FSE

private struct FSETable {
    var symbols: [UInt8]
    var bitCounts: [UInt8]
    var baseStates: [UInt16]
    var accuracyLog: Int

    static func rle(_ symbol: UInt8) -> FSETable {
        FSETable(symbols: [symbol], bitCounts: [0], baseStates: [0], accuracyLog: 0)
    }

    init(symbols: [UInt8], bitCounts: [UInt8], baseStates: [UInt16], accuracyLog: Int) {
        self.symbols = symbols
        self.bitCounts = bitCounts
        self.baseStates = baseStates
        self.accuracyLog = accuracyLog
    }

    init(normalized: [Int], accuracyLog: Int) throws {
        let size = 1 << accuracyLog
        var symbols = [UInt8](repeating: 0, count: size)
        var next = [Int](repeating: 0, count: normalized.count)
        var high = size - 1
        for (symbol, count) in normalized.enumerated() where count == -1 {
            guard high >= 0 else { throw ZstdDecoder.Failure.malformed("fse overfull") }
            symbols[high] = UInt8(symbol)
            high -= 1
            next[symbol] = 1
        }
        let step = (size >> 1) + (size >> 3) + 3
        var position = 0
        for (symbol, count) in normalized.enumerated() where count > 0 {
            next[symbol] = count
            for _ in 0..<count {
                symbols[position] = UInt8(symbol)
                repeat { position = (position + step) & (size - 1) } while position > high
            }
        }
        guard position == 0 else { throw ZstdDecoder.Failure.malformed("fse spread") }
        var bitCounts = [UInt8](repeating: 0, count: size)
        var baseStates = [UInt16](repeating: 0, count: size)
        for state in 0..<size {
            let symbol = Int(symbols[state])
            let nextState = next[symbol]
            next[symbol] += 1
            guard nextState > 0 else { throw ZstdDecoder.Failure.malformed("fse state") }
            let bits = accuracyLog - highBit(UInt32(nextState))
            bitCounts[state] = UInt8(bits)
            baseStates[state] = UInt16((nextState << bits) - size)
        }
        self.init(symbols: symbols, bitCounts: bitCounts, baseStates: baseStates, accuracyLog: accuracyLog)
    }

    /// Parses a table description; returns the table and bytes consumed.
    static func read(_ bytes: ArraySlice<UInt8>, maximumSymbol: Int, maximumAccuracyLog: Int) throws -> (FSETable, Int) {
        guard !bytes.isEmpty else { throw ZstdDecoder.Failure.malformed("fse header") }
        var reader = ForwardBitReader(bytes: Array(bytes.prefix(512)))
        let accuracyLog = Int(reader.read(4)) + 5
        guard accuracyLog <= maximumAccuracyLog else { throw ZstdDecoder.Failure.malformed("fse accuracy") }
        var remaining = (1 << accuracyLog) + 1
        var threshold = 1 << accuracyLog
        var bitCount = accuracyLog + 1
        var normalized: [Int] = []
        var previousZero = false
        while remaining > 1 {
            if previousZero {
                var repeats = 0
                while true {
                    let flag = Int(reader.read(2))
                    repeats += flag
                    if flag != 3 { break }
                }
                normalized.append(contentsOf: repeatElement(0, count: repeats))
                previousZero = false
                guard normalized.count <= maximumSymbol + 1 else { throw ZstdDecoder.Failure.malformed("fse symbols") }
                continue
            }
            let maximum = 2 * threshold - 1 - remaining
            var count: Int
            let low = Int(reader.peek(bitCount - 1))
            if low < maximum {
                count = low
                reader.bitOffset += bitCount - 1
            } else {
                count = Int(reader.peek(bitCount))
                if count >= threshold { count -= maximum }
                reader.bitOffset += bitCount
            }
            count -= 1
            remaining -= abs(count)
            normalized.append(count)
            previousZero = count == 0
            guard normalized.count <= maximumSymbol + 1, remaining >= 1 else {
                throw ZstdDecoder.Failure.malformed("fse counts")
            }
            while remaining < threshold {
                bitCount -= 1
                threshold >>= 1
            }
        }
        guard remaining == 1, reader.bytesConsumed <= bytes.count else { throw ZstdDecoder.Failure.malformed("fse total") }
        return (try FSETable(normalized: normalized, accuracyLog: accuracyLog), reader.bytesConsumed)
    }
}

// MARK: - Huffman

private struct HuffmanTable {
    var symbols: [UInt8]
    var bitCounts: [UInt8]
    var maximumBits: Int

    init(weights given: [Int]) throws {
        var weights = given
        var total = 0
        for weight in weights where weight > 0 {
            guard weight <= 11 else { throw ZstdDecoder.Failure.malformed("huffman weight") }
            total += 1 << (weight - 1)
        }
        guard total > 0 else { throw ZstdDecoder.Failure.malformed("huffman empty") }
        let maximumBits = highBit(UInt32(total)) + 1
        let rest = (1 << maximumBits) - total
        guard maximumBits <= 11, rest > 0, rest & (rest - 1) == 0 else {
            throw ZstdDecoder.Failure.malformed("huffman total")
        }
        weights.append(highBit(UInt32(rest)) + 1)
        let size = 1 << maximumBits
        var symbols = [UInt8](repeating: 0, count: size)
        var bitCounts = [UInt8](repeating: 0, count: size)
        var position = 0
        for weight in 1...maximumBits {
            for (symbol, value) in weights.enumerated() where value == weight {
                let span = 1 << (weight - 1)
                guard position + span <= size else { throw ZstdDecoder.Failure.malformed("huffman table") }
                for index in position..<(position + span) {
                    symbols[index] = UInt8(symbol)
                    bitCounts[index] = UInt8(maximumBits + 1 - weight)
                }
                position += span
            }
        }
        guard position == size else { throw ZstdDecoder.Failure.malformed("huffman fill") }
        self.symbols = symbols
        self.bitCounts = bitCounts
        self.maximumBits = maximumBits
    }

    /// Reads a tree description; returns the table and bytes consumed.
    static func read(_ bytes: ArraySlice<UInt8>) throws -> (HuffmanTable, Int) {
        guard let header = bytes.first.map(Int.init) else { throw ZstdDecoder.Failure.malformed("huffman header") }
        var weights: [Int] = []
        let consumed: Int
        if header >= 128 {
            let count = header - 127
            consumed = 1 + (count + 1) / 2
            guard bytes.count >= consumed else { throw ZstdDecoder.Failure.malformed("huffman direct") }
            for index in 0..<count {
                let byte = Int(bytes[bytes.startIndex + 1 + index / 2])
                weights.append(index % 2 == 0 ? byte >> 4 : byte & 15)
            }
        } else {
            consumed = 1 + header
            guard header > 0, bytes.count >= consumed else { throw ZstdDecoder.Failure.malformed("huffman fse size") }
            let body = bytes[(bytes.startIndex + 1)..<(bytes.startIndex + consumed)]
            let (table, used) = try FSETable.read(body, maximumSymbol: 255, maximumAccuracyLog: 6)
            let stream = Array(body.dropFirst(used))
            try stream.withUnsafeBufferPointer { buffer in
                var reader = try BackwardBitReader(buffer)
                var first = reader.read(table.accuracyLog)
                var second = reader.read(table.accuracyLog)
                func step(_ state: inout Int) {
                    weights.append(Int(table.symbols[state]))
                    state = Int(table.baseStates[state]) + reader.read(Int(table.bitCounts[state]))
                }
                while true {
                    guard weights.count < 255 else { throw ZstdDecoder.Failure.malformed("huffman weights") }
                    step(&first)
                    if reader.isOverflowed { weights.append(Int(table.symbols[second])); break }
                    guard weights.count < 255 else { throw ZstdDecoder.Failure.malformed("huffman weights") }
                    step(&second)
                    if reader.isOverflowed { weights.append(Int(table.symbols[first])); break }
                }
            }
        }
        return (try HuffmanTable(weights: weights), consumed)
    }

    func decode(_ stream: ArraySlice<UInt8>, count: Int, into output: inout [UInt8]) throws {
        guard count > 0 else { return }
        try Array(stream).withUnsafeBufferPointer { buffer in
            var reader = try BackwardBitReader(buffer)
            try symbols.withUnsafeBufferPointer { symbols in
                try bitCounts.withUnsafeBufferPointer { bitCounts in
                    for _ in 0..<count {
                        let index = reader.peek(maximumBits)
                        output.append(symbols[index])
                        reader.skip(Int(bitCounts[index]))
                    }
                    guard reader.isFinished else { throw ZstdDecoder.Failure.malformed("huffman stream") }
                }
            }
        }
    }
}

// MARK: - Sequences

private enum SequenceCodes {
    static let literalBase: [Int] = Array(0...15) + [16, 18, 20, 22, 24, 28, 32, 40, 48, 64, 128, 256, 512, 1024, 2048, 4096,
                                                     8192, 16384, 32768, 65536]
    static let literalBits: [Int] = Array(repeating: 0, count: 16) + [1, 1, 1, 1, 2, 2, 3, 3, 4, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16]
    static let matchBase: [Int] = Array(3...34) + [35, 37, 39, 41, 43, 47, 51, 59, 67, 83, 99, 131, 259, 515, 1027, 2051,
                                                  4099, 8195, 16387, 32771, 65539]
    static let matchBits: [Int] = Array(repeating: 0, count: 32) + [1, 1, 1, 1, 2, 2, 3, 3, 4, 4, 5, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16]

    static let literalDefault = try! FSETable(normalized: [
        4, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2, 2, 3, 2, 1, 1, 1, 1, 1, -1, -1, -1, -1,
    ], accuracyLog: 6)
    static let matchDefault = try! FSETable(normalized: [
        1, 4, 3, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
        1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1, -1, -1,
    ], accuracyLog: 6)
    static let offsetDefault = try! FSETable(normalized: [
        1, 1, 1, 1, 1, 1, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1,
    ], accuracyLog: 5)
}

// MARK: - Frame

private final class FrameDecoder {
    private let source: ByteSource
    private let maximumWindowBytes: Int
    private var window: UnsafeMutablePointer<UInt8>?
    private var capacity = 0
    private var count = 0
    private var windowSize = 0
    private var repeatOffsets = [1, 4, 8]
    private var huffman: HuffmanTable?
    private var literalTable: FSETable?
    private var offsetTable: FSETable?
    private var matchTable: FSETable?

    init(source: ByteSource, maximumWindowBytes: Int) {
        self.source = source
        self.maximumWindowBytes = maximumWindowBytes
    }

    deinit { window?.deallocate() }

    func run(emit: (UnsafeBufferPointer<UInt8>) throws -> Void) throws {
        let descriptor = try source.byte()
        let sizeFlag = Int(descriptor >> 6)
        let singleSegment = descriptor & 0x20 != 0
        let hasChecksum = descriptor & 0x04 != 0
        guard descriptor & 0x08 == 0 else { throw ZstdDecoder.Failure.malformed("reserved bit") }
        let dictionaryBytes = [0, 1, 2, 4][Int(descriptor & 3)]
        var declaredWindow = 0
        if !singleSegment {
            let byte = Int(try source.byte())
            let log = 10 + (byte >> 3)
            guard log <= 31 else { throw ZstdDecoder.Failure.unsupported("window") }
            declaredWindow = (1 << log) + ((1 << log) / 8) * (byte & 7)
        }
        let dictionary = try source.bytes(dictionaryBytes)
        guard dictionary.allSatisfy({ $0 == 0 }) else { throw ZstdDecoder.Failure.unsupported("dictionary") }
        let sizeBytes = [singleSegment ? 1 : 0, 2, 4, 8][sizeFlag]
        var contentSize = 0
        for (index, byte) in try source.bytes(sizeBytes).enumerated() { contentSize |= Int(byte) << (8 * index) }
        if sizeBytes == 2 { contentSize += 256 }
        if singleSegment { declaredWindow = contentSize }
        guard declaredWindow <= maximumWindowBytes else { throw ZstdDecoder.Failure.unsupported("window too large") }
        windowSize = declaredWindow
        capacity = max(windowSize, 1) + 2 * ZstdDecoder.maximumBlockBytes
        window = .allocate(capacity: capacity)

        var last = false
        while !last {
            let header = try source.bytes(3)
            let value = Int(header[header.startIndex]) | Int(header[header.startIndex + 1]) << 8 | Int(header[header.startIndex + 2]) << 16
            last = value & 1 != 0
            let size = value >> 3
            makeRoom()
            let start = count
            switch (value >> 1) & 3 {
            case 0:
                try append(source.bytes(size))
            case 1:
                guard size <= ZstdDecoder.maximumBlockBytes else { throw ZstdDecoder.Failure.malformed("rle size") }
                let byte = try source.byte()
                (window! + count).initialize(repeating: byte, count: size)
                count += size
            case 2:
                guard size <= ZstdDecoder.maximumBlockBytes else { throw ZstdDecoder.Failure.malformed("block size") }
                try decodeCompressed(Array(source.bytes(size)))
            default:
                throw ZstdDecoder.Failure.malformed("reserved block")
            }
            try emit(UnsafeBufferPointer(start: window! + start, count: count - start))
        }
        if hasChecksum { _ = try source.bytes(4) }
    }

    /// Keep only the last `windowSize` bytes before a block may add 128 KiB.
    private func makeRoom() {
        guard count + ZstdDecoder.maximumBlockBytes > capacity else { return }
        let keep = min(count, windowSize)
        (window!).update(from: window! + (count - keep), count: keep)
        count = keep
    }

    private func append<C: Collection>(_ bytes: C) throws where C.Element == UInt8 {
        guard count + bytes.count <= capacity else { throw ZstdDecoder.Failure.malformed("block overflow") }
        var index = count
        for byte in bytes { window![index] = byte; index += 1 }
        count = index
    }

    private func decodeCompressed(_ block: [UInt8]) throws {
        let (literals, used) = try decodeLiterals(block[...])
        try decodeSequences(block[used...], literals: literals)
    }

    private func decodeLiterals(_ block: ArraySlice<UInt8>) throws -> ([UInt8], Int) {
        guard let first = block.first.map(Int.init) else { throw ZstdDecoder.Failure.malformed("literals") }
        let type = first & 3
        let format = (first >> 2) & 3
        func byte(_ index: Int) throws -> Int {
            guard index < block.count else { throw ZstdDecoder.Failure.malformed("literals header") }
            return Int(block[block.startIndex + index])
        }
        if type < 2 {
            let headerSize: Int
            let size: Int
            switch format {
            case 0, 2: headerSize = 1; size = first >> 3
            case 1: headerSize = 2; size = (first >> 4) + (try byte(1) << 4)
            default: headerSize = 3; size = (first >> 4) + (try byte(1) << 4) + (try byte(2) << 12)
            }
            guard size <= ZstdDecoder.maximumBlockBytes else { throw ZstdDecoder.Failure.malformed("literal size") }
            if type == 0 {
                guard headerSize + size <= block.count else { throw ZstdDecoder.Failure.malformed("raw literals") }
                let start = block.startIndex + headerSize
                return (Array(block[start..<(start + size)]), headerSize + size)
            }
            return ([UInt8](repeating: UInt8(try byte(headerSize)), count: size), headerSize + 1)
        }
        let headerSize: Int
        let regenerated: Int
        let compressed: Int
        let streams = format == 0 ? 1 : 4
        switch format {
        case 0, 1:
            headerSize = 3
            let value = try first | byte(1) << 8 | byte(2) << 16
            regenerated = (value >> 4) & 0x3FF
            compressed = (value >> 14) & 0x3FF
        case 2:
            headerSize = 4
            let value = try first | byte(1) << 8 | byte(2) << 16 | byte(3) << 24
            regenerated = (value >> 4) & 0x3FFF
            compressed = (value >> 18) & 0x3FFF
        default:
            headerSize = 5
            let value = try first | byte(1) << 8 | byte(2) << 16 | byte(3) << 24 | byte(4) << 32
            regenerated = (value >> 4) & 0x3FFFF
            compressed = (value >> 22) & 0x3FFFF
        }
        guard regenerated <= ZstdDecoder.maximumBlockBytes, headerSize + compressed <= block.count else {
            throw ZstdDecoder.Failure.malformed("compressed literals")
        }
        var payload = block[(block.startIndex + headerSize)..<(block.startIndex + headerSize + compressed)]
        if type == 2 {
            let (table, used) = try HuffmanTable.read(payload)
            huffman = table
            payload = payload.dropFirst(used)
        }
        guard let table = huffman else { throw ZstdDecoder.Failure.malformed("treeless without table") }
        var output = [UInt8]()
        output.reserveCapacity(regenerated)
        if streams == 1 {
            try table.decode(payload, count: regenerated, into: &output)
        } else {
            guard payload.count >= 6 else { throw ZstdDecoder.Failure.malformed("jump table") }
            let jump = payload.prefix(6).map(Int.init)
            let sizes = [jump[0] | jump[1] << 8, jump[2] | jump[3] << 8, jump[4] | jump[5] << 8]
            var start = payload.startIndex + 6
            let perStream = (regenerated + 3) / 4
            for index in 0..<4 {
                let end = index < 3 ? start + sizes[index] : payload.endIndex
                guard end <= payload.endIndex, start <= end else { throw ZstdDecoder.Failure.malformed("stream size") }
                let symbols = index < 3 ? perStream : regenerated - 3 * perStream
                guard symbols >= 0 else { throw ZstdDecoder.Failure.malformed("stream count") }
                try table.decode(payload[start..<end], count: symbols, into: &output)
                start = end
            }
        }
        return (output, headerSize + compressed)
    }

    private func table(mode: Int, from bytes: ArraySlice<UInt8>, offset: inout Int, previous: FSETable?, predefined: FSETable,
                       maximumSymbol: Int, maximumAccuracyLog: Int) throws -> FSETable {
        switch mode {
        case 0:
            return predefined
        case 1:
            guard offset < bytes.count else { throw ZstdDecoder.Failure.malformed("rle table") }
            let symbol = bytes[bytes.startIndex + offset]
            guard Int(symbol) <= maximumSymbol else { throw ZstdDecoder.Failure.malformed("rle symbol") }
            offset += 1
            return .rle(symbol)
        case 2:
            let (table, used) = try FSETable.read(bytes.dropFirst(offset), maximumSymbol: maximumSymbol,
                                                  maximumAccuracyLog: maximumAccuracyLog)
            offset += used
            return table
        default:
            guard let previous else { throw ZstdDecoder.Failure.malformed("repeat table") }
            return previous
        }
    }

    private func decodeSequences(_ section: ArraySlice<UInt8>, literals: [UInt8]) throws {
        func byte(_ index: Int) throws -> Int {
            guard index < section.count else { throw ZstdDecoder.Failure.malformed("sequence header") }
            return Int(section[section.startIndex + index])
        }
        var offset = 1
        var sequenceCount = try byte(0)
        if sequenceCount >= 128 {
            if sequenceCount < 255 {
                sequenceCount = ((sequenceCount - 128) << 8) + (try byte(1))
                offset = 2
            } else {
                sequenceCount = (try byte(1)) + ((try byte(2)) << 8) + 0x7F00
                offset = 3
            }
        }
        guard sequenceCount > 0 else { return try append(literals) }
        let modes = try byte(offset)
        offset += 1
        guard modes & 3 == 0 else { throw ZstdDecoder.Failure.malformed("sequence modes") }
        let literalTable = try table(mode: modes >> 6, from: section, offset: &offset, previous: self.literalTable,
                                     predefined: SequenceCodes.literalDefault, maximumSymbol: 35, maximumAccuracyLog: 9)
        let offsetTable = try table(mode: (modes >> 4) & 3, from: section, offset: &offset, previous: self.offsetTable,
                                    predefined: SequenceCodes.offsetDefault, maximumSymbol: 31, maximumAccuracyLog: 8)
        let matchTable = try table(mode: (modes >> 2) & 3, from: section, offset: &offset, previous: self.matchTable,
                                   predefined: SequenceCodes.matchDefault, maximumSymbol: 52, maximumAccuracyLog: 9)
        self.literalTable = literalTable
        self.offsetTable = offsetTable
        self.matchTable = matchTable
        guard offset <= section.count else { throw ZstdDecoder.Failure.malformed("sequence tables") }

        let stream = Array(section.dropFirst(offset))
        var literalPosition = 0
        try stream.withUnsafeBufferPointer { buffer in
            var reader = try BackwardBitReader(buffer)
            var literalState = reader.read(literalTable.accuracyLog)
            var offsetState = reader.read(offsetTable.accuracyLog)
            var matchState = reader.read(matchTable.accuracyLog)
            for index in 0..<sequenceCount {
                let offsetCode = Int(offsetTable.symbols[offsetState])
                let matchCode = Int(matchTable.symbols[matchState])
                let literalCode = Int(literalTable.symbols[literalState])
                guard offsetCode <= 31, matchCode <= 52, literalCode <= 35 else { throw ZstdDecoder.Failure.malformed("codes") }
                var offsetValue = (1 << offsetCode) + reader.read(offsetCode)
                let matchLength = SequenceCodes.matchBase[matchCode] + reader.read(SequenceCodes.matchBits[matchCode])
                let literalLength = SequenceCodes.literalBase[literalCode] + reader.read(SequenceCodes.literalBits[literalCode])

                let matchOffset: Int
                if offsetValue > 3 {
                    matchOffset = offsetValue - 3
                    repeatOffsets = [matchOffset, repeatOffsets[0], repeatOffsets[1]]
                } else {
                    if literalLength == 0 { offsetValue += 1 }
                    switch offsetValue {
                    case 1:
                        matchOffset = repeatOffsets[0]
                    case 2:
                        matchOffset = repeatOffsets[1]
                        repeatOffsets = [repeatOffsets[1], repeatOffsets[0], repeatOffsets[2]]
                    case 3:
                        matchOffset = repeatOffsets[2]
                        repeatOffsets = [repeatOffsets[2], repeatOffsets[0], repeatOffsets[1]]
                    default:
                        matchOffset = repeatOffsets[0] - 1
                        repeatOffsets = [matchOffset, repeatOffsets[0], repeatOffsets[1]]
                    }
                }

                if index < sequenceCount - 1 {
                    literalState = Int(literalTable.baseStates[literalState]) + reader.read(Int(literalTable.bitCounts[literalState]))
                    matchState = Int(matchTable.baseStates[matchState]) + reader.read(Int(matchTable.bitCounts[matchState]))
                    offsetState = Int(offsetTable.baseStates[offsetState]) + reader.read(Int(offsetTable.bitCounts[offsetState]))
                }

                guard literalPosition + literalLength <= literals.count,
                      count + literalLength + matchLength <= capacity else { throw ZstdDecoder.Failure.malformed("sequence size") }
                literals.withUnsafeBufferPointer { source in
                    (window! + count).update(from: source.baseAddress! + literalPosition, count: literalLength)
                }
                count += literalLength
                literalPosition += literalLength
                // The buffer holds only this frame's output, at least the last window of it.
                guard matchOffset > 0, matchOffset <= count else {
                    throw ZstdDecoder.Failure.malformed("match offset")
                }
                let target = window! + count
                let origin = target - matchOffset
                if matchOffset >= matchLength {
                    target.update(from: origin, count: matchLength)
                } else {
                    for position in 0..<matchLength { target[position] = origin[position] }
                }
                count += matchLength
            }
            guard reader.isFinished else { throw ZstdDecoder.Failure.malformed("sequence stream") }
        }
        try append(literals[literalPosition...])
    }

}
