// A successful mapping acquires one reference per destination cell. The
// caller may reuse a known ID while earlier cells on that page keep it alive.
nonisolated struct PageStyleTransfer {
    let sourceItems: UnsafeRawPointer
    let table: PageReferenceTable<PageStyleKeys>

    func acquire(_ id: UInt16, known: UInt16, count: UInt16) -> Int32 {
        if known != 0 {
            table.retain(known, count: count)
            return Int32(known)
        }
        let key = sourceItems + Int(id) * table.values.stride + table.values.valueOffset
        let result = table.add(key, preferred: id)
        guard result >= 0 else { return result }
        let chosen = result == 0 ? id : UInt16(result)
        if count > 1 { table.retain(chosen, count: count - 1) }
        return Int32(chosen)
    }

    static func writeRun(
        source: UnsafePointer<UInt64>, destination: UnsafeMutablePointer<UInt64>, count: Int, original: UInt16, chosen: UInt16
    ) {
        if original == chosen {
            UnsafeMutableRawPointer(destination).copyMemory(from: source, byteCount: count * 8)
        } else {
            let mask = UInt64(UInt16.max) << CellWord.styleShift
            let bits = UInt64(chosen) << CellWord.styleShift
            for index in 0..<count { destination[index] = (source[index] & ~mask) | bits }
        }
    }
}
