extension TerminalRuntime {
    enum TabDestination: Equatable {
        case previous, next, last
        case index(Int)

        init?(coreValue: ActionGotoTab) {
            switch coreValue {
            case ActionGotoTab.previous: self = .previous
            case ActionGotoTab.next: self = .next
            case ActionGotoTab.last: self = .last
            default:
                guard coreValue.rawValue > 0 else { return nil }
                self = .index(Int(coreValue.rawValue))
            }
        }
    }
}
