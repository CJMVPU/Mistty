// Return borrowed ranges in request order. The targets marker can occur
// after all available output slots have been filled.
nonisolated enum KittyClipboardRead {
    static func requestedTypes(
        in bytes: UnsafeBufferPointer<UInt8>, limit: Int, listTargets: inout Bool,
        store: (Int, Range<Int>) -> Void
    ) -> Int {
        var count = 0
        var start = 0
        listTargets = false
        for end in 0...bytes.count {
            if end < bytes.count {
                let byte = bytes[end]
                if byte != 32 && !(9...13).contains(byte) { continue }
            }
            if start < end {
                if end - start == 1 && bytes[start] == UInt8(ascii: ".") {
                    listTargets = true
                } else if count < limit {
                    store(count, start..<end)
                    count += 1
                }
            }
            start = end + 1
        }
        return count
    }
}
