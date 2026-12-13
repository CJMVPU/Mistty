import Compression
import Darwin

public nonisolated func historyLZ4WorkspaceSize() -> Int {
    compression_encode_scratch_buffer_size(COMPRESSION_LZ4_RAW)
}

/// Raw LZ4 blocks carry no size or frame header. A nil workspace borrows
/// temporary storage for this call; benchmark callers can reuse their own.
public nonisolated func encodeHistoryLZ4(
    _ source: UnsafeRawPointer, _ count: Int, _ destination: UnsafeMutableRawPointer,
    _ capacity: Int, _ workspace: UnsafeMutableRawPointer?
) -> Int {
    guard capacity > 0, count <= 0x7e000000 else { return 0 }
    let output = destination.assumingMemoryBound(to: UInt8.self)
    guard count > 0 else { output[0] = 0; return 1 }
    let input = source.assumingMemoryBound(to: UInt8.self)
    let written: Int
    if let workspace {
        written = compression_encode_buffer(output, capacity, input, count, workspace, COMPRESSION_LZ4_RAW)
    } else {
        written = withUnsafeTemporaryAllocation(byteCount: historyLZ4WorkspaceSize(), alignment: 16) { scratch in
            compression_encode_buffer(output, capacity, input, count, scratch.baseAddress, COMPRESSION_LZ4_RAW)
        }
    }
    if written > 0 { return written }

    // Apple's encoder needs working room in the destination for short blocks.
    // A literal-only sequence still fits the published LZ4 bound, including
    // extension lengths that are exact multiples of 255.
    let extensions = count < 15 ? 0 : (count - 15) / 255 + 1
    let required = 1 + extensions + count
    guard required <= capacity else { return 0 }
    output.pointee = UInt8(min(count, 15) << 4)
    if extensions != 0 {
        memset(output + 1, 255, extensions - 1)
        output[extensions] = UInt8((count - 15) % 255)
    }
    memcpy(output + 1 + extensions, input, count)
    return required
}

private nonisolated enum BlockError: UInt8 {
    case truncated = 1, invalidOffset, outputTooSmall, sizeMismatch
}

// Extension bytes are bounded by the compressed buffer. The final zero for
// an exact multiple of 255 is significant; an unterminated extension fails.
@inline(__always)
private nonisolated func blockLength(_ nibble: Int, _ input: UnsafePointer<UInt8>, _ index: inout Int, _ end: Int) -> Int? {
    guard nibble == 15 else { return nibble }
    var length = 15
    while index < end {
        let byte = Int(input[index])
        index &+= 1
        let (next, overflow) = length.addingReportingOverflow(byte)
        if overflow { return nil }
        length = next
        if byte != 255 { return length }
    }
    return nil
}

@inline(__always)
private nonisolated func copyHistoryMatch(_ target: UnsafeMutableRawPointer, offset: Int, count: Int, available: Int) {
    let source = target - offset
    if offset >= count && count >= 64 {
        memcpy(target, source, count)
        return
    }
    if offset == 1 && count >= 32 {
        memset(target, Int32(source.load(as: UInt8.self)), count)
        return
    }
    var copied = 0
    switch offset {
    case 1, 2, 4, 8:
        let pattern: UInt64
        switch offset {
        case 1: pattern = UInt64(source.load(as: UInt8.self)) &* 0x0101010101010101
        case 2: pattern = UInt64(source.loadUnaligned(as: UInt16.self)) &* 0x0001000100010001
        case 4: pattern = UInt64(source.loadUnaligned(as: UInt32.self)) &* 0x0000000100000001
        default: pattern = source.loadUnaligned(as: UInt64.self)
        }
        while copied < count && copied <= available - 8 {
            (target + copied).storeBytes(of: pattern, as: UInt64.self)
            copied &+= 8
        }
    case 3, 5, 6, 7:
        // The raw system encoder uses six- and seven-byte distances for
        // repeated cell padding. Seed one vector, then advance by a whole
        // number of periods so each store has the same phase.
        if count >= 16 {
            for index in 0..<16 {
                (target + index).storeBytes(of: (source + index).load(as: UInt8.self), as: UInt8.self)
            }
            let pattern = target.loadUnaligned(as: SIMD16<UInt8>.self)
            let step = 16 - 16 % offset
            copied = step
            while copied < count && copied <= available - 16 {
                (target + copied).storeBytes(of: pattern, as: SIMD16<UInt8>.self)
                copied &+= step
            }
        }
    default:
        if offset >= 16 {
            while copied < count && copied <= available - 16 {
                (target + copied).storeBytes(of: (source + copied).loadUnaligned(as: SIMD16<UInt8>.self), as: SIMD16<UInt8>.self)
                copied &+= 16
            }
        } else if offset >= 8 {
            while copied < count && copied <= available - 8 {
                (target + copied).storeBytes(of: (source + copied).loadUnaligned(as: UInt64.self), as: UInt64.self)
                copied &+= 8
            }
        }
    }
    while copied < count {
        (target + copied).storeBytes(of: (source + copied).load(as: UInt8.self), as: UInt8.self)
        copied &+= 1
    }
}

/// Decode into exactly the promised page size. The system buffer decoder can
/// return the destination size for a longer block, which would silently accept
/// corrupted size metadata. These checks also retain the historical acceptance
/// of a final match without a trailing literal sequence.
public nonisolated func decodeHistoryLZ4(
    _ source: UnsafeRawPointer?, _ count: Int, _ destination: UnsafeMutableRawPointer, _ capacity: Int
) -> UInt8 {
    if count == 0 { return capacity == 0 ? 0 : BlockError.sizeMismatch.rawValue }
    guard let source else { return BlockError.truncated.rawValue }
    let input = source.assumingMemoryBound(to: UInt8.self)
    var read = 0, written = 0
    while read < count {
        let token = Int(input[read])
        read &+= 1
        let literal = token >> 4
        if literal < 15 && count - read >= 16 && capacity - written >= 16 {
            (destination + written).storeBytes(of: (source + read).loadUnaligned(as: SIMD16<UInt8>.self), as: SIMD16<UInt8>.self)
            read &+= literal
            written &+= literal
        } else {
            guard let length = blockLength(literal, input, &read, count), length <= count - read else { return BlockError.truncated.rawValue }
            guard length <= capacity - written else { return BlockError.outputTooSmall.rawValue }
            memcpy(destination + written, input + read, length)
            read &+= length
            written &+= length
        }
        if read == count { break }
        guard count - read >= 2 else { return BlockError.truncated.rawValue }
        let offset = Int((source + read).loadUnaligned(as: UInt16.self))
        read &+= 2
        guard offset > 0, offset <= written else { return BlockError.invalidOffset.rawValue }

        let match = token & 15
        if match < 15 && offset >= 8 && capacity - written >= 18 {
            let target = destination + written, prior = target - offset
            target.storeBytes(of: prior.loadUnaligned(as: UInt64.self), as: UInt64.self)
            (target + 8).storeBytes(of: (prior + 8).loadUnaligned(as: UInt64.self), as: UInt64.self)
            (target + 16).storeBytes(of: (prior + 16).loadUnaligned(as: UInt16.self), as: UInt16.self)
            written &+= match + 4
        } else {
            guard let extra = blockLength(match, input, &read, count) else { return BlockError.truncated.rawValue }
            guard capacity - written >= 4, extra <= capacity - written - 4 else { return BlockError.outputTooSmall.rawValue }
            let length = extra + 4
            copyHistoryMatch(destination + written, offset: offset, count: length, available: capacity - written)
            written &+= length
        }
    }
    return written == capacity ? 0 : BlockError.sizeMismatch.rawValue
}
