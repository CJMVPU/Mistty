extension TerminalRuntime {
    enum TabDestination: Equatable {
        case previous, next, last
        case index(Int)

        /// Clamp the offset without negating Int.min.
        static func movedIndex(from index: Int, by offset: Int, count: Int) -> Int {
            index + min(count - 1 - index, max(-index, offset))
        }
    }
}
