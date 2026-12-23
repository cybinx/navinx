import Foundation

/// Reads bits, most significant first, from bytes that may stop short (N87): past the end it reads zeros
/// and the caller checks `overran`.
struct BitCursor {
    let base: UnsafePointer<UInt8>
    let count: Int
    private var next: Int
    private var window: UInt64 = 0
    private var held = 0
    private(set) var ranOut = false

    init(_ base: UnsafePointer<UInt8>, count: Int, at start: Int = 0) {
        self.base = base
        self.count = count
        next = start
    }

    @inline(__always) private mutating func refill() {
        while held <= 56 {
            let byte: UInt64 = next < count ? UInt64(base[next]) : 0
            window |= byte &<< UInt64(56 - held)
            next += 1
            held += 8
        }
    }

    /// 0...32 bits.
    @inline(__always) mutating func read(_ bits: Int) -> UInt32 {
        if bits == 0 { return 0 }
        if held < bits { refill() }
        let value = UInt32(truncatingIfNeeded: window &>> UInt64(64 - bits))
        window = window &<< UInt64(bits)
        held -= bits
        return value
    }

    /// 0...32 bits, as a two's-complement number of that width.
    @inline(__always) mutating func readSigned(_ bits: Int) -> Int32 {
        if bits == 0 { return 0 }
        let value = read(bits)
        let shift = UInt32(32 - bits)
        return Int32(bitPattern: value &<< shift) &>> Int32(shift)
    }

    /// 0...33 bits, as a two's-complement number of that width (N91: a 32-bit FLAC's side channel carries 33).
    @inline(__always) mutating func readWide(_ bits: Int) -> Int64 {
        guard bits > 32 else { return Int64(readSigned(bits)) }
        let high = UInt64(read(bits - 32))
        let low = UInt64(read(32))
        let shift = UInt64(64 - bits)
        return Int64(bitPattern: ((high << 32) | low) &<< shift) &>> Int64(shift)
    }

    /// The number of zero bits before the next one bit.
    @inline(__always) mutating func unary() -> Int {
        var zeros = 0
        while true {
            if window == 0 {
                zeros += held
                held = 0
                if next >= count + 8 {
                    ranOut = true
                    return zeros
                }
                refill()
                continue
            }
            let leading = window.leadingZeroBitCount
            zeros += leading
            window = leading == 63 ? 0 : window &<< UInt64(leading + 1)
            held -= leading + 1
            return zeros
        }
    }

    mutating func alignToByte() {
        let rest = held & 7
        if rest > 0 {
            window = window &<< UInt64(rest)
            held -= rest
        }
    }

    /// The index of the next unread byte (after `alignToByte`).
    var byteIndex: Int { next - held / 8 }
    var overran: Bool { ranOut || byteIndex > count }
}

/// FLAC's two checksums: CRC-8 over a frame's header, CRC-16 over the whole frame.
enum FrameChecks {
    private static let table8: [UInt8] = (0..<256).map { index in
        var value = UInt8(index)
        for _ in 0..<8 { value = (value & 0x80) != 0 ? (value << 1) ^ 0x07 : value << 1 }
        return value
    }

    private static let table16: [UInt16] = (0..<256).map { index in
        var value = UInt16(index) << 8
        for _ in 0..<8 { value = (value & 0x8000) != 0 ? (value << 1) ^ 0x8005 : value << 1 }
        return value
    }

    static func crc8(_ bytes: UnsafePointer<UInt8>, _ count: Int) -> UInt8 {
        table8.withUnsafeBufferPointer { table in
            var value: UInt8 = 0
            for index in 0..<count { value = table[Int(value ^ bytes[index])] }
            return value
        }
    }

    static func crc16(_ bytes: UnsafePointer<UInt8>, _ count: Int) -> UInt16 {
        table16.withUnsafeBufferPointer { table in
            var value: UInt16 = 0
            for index in 0..<count {
                value = (value << 8) ^ table[Int(UInt8(truncatingIfNeeded: value >> 8) ^ bytes[index])]
            }
            return value
        }
    }
}
