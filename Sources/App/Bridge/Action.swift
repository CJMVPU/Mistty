import SwiftUI

extension TerminalRuntime {
    struct Action {}
}

extension TerminalRuntime.Action {
    struct ColorChange {
        let kind: Kind
        let color: Color

        enum Kind {
            case foreground
            case background
            case cursor
            case palette(index: UInt8)
        }

        init(c: ActionColorChange) {
            switch c.kind {
            case ActionColorKind.foreground:
                self.kind = .foreground
            case ActionColorKind.background:
                self.kind = .background
            case ActionColorKind.cursor:
                self.kind = .cursor
            default:
                self.kind = .palette(index: UInt8(c.kind.rawValue))
            }

            self.color = Color(red: Double(c.r) / 255, green: Double(c.g) / 255, blue: Double(c.b) / 255)
        }
    }

    struct MoveTab {
        let amount: Int

        init(c: ActionMoveTab) {
            self.amount = c.amount
        }
    }

    struct ProgressReport {
        enum State {
            case remove
            case set
            case error
            case indeterminate
            case pause

            init(_ c: ActionProgressReportState) {
                switch c {
                case ActionProgressReportState.remove:
                    self = .remove
                case ActionProgressReportState.set:
                    self = .set
                case ActionProgressReportState.error:
                    self = .error
                case ActionProgressReportState.indeterminate:
                    self = .indeterminate
                case ActionProgressReportState.pause:
                    self = .pause
                default:
                    self = .remove
                }
            }
        }

        let state: State
        let progress: UInt8?
    }

    nonisolated struct Scrollbar: Sendable {
        let total: UInt64
        let offset: UInt64
        let len: UInt64

        init(c: ActionScrollbar) {
            total = c.total
            offset = c.offset
            len = c.len
        }
    }

    struct StartSearch {
        let needle: String?

        init(needle: String?) { self.needle = needle }
    }

    enum PromptTitle {
        case surface
        case tab

        init(_ c: ActionPromptTitle) {
            switch c {
            case ActionPromptTitle.tab:
                self = .tab
            default:
                self = .surface
            }
        }
    }

    enum KeyTable {
        case activate(name: String)
        case deactivate
        case deactivateAll
    }
}

// Putting the initializer in an extension preserves the automatic one.
extension TerminalRuntime.Action.ProgressReport {
    init(c: ActionProgressReport) {
        self.state = State(c.state)
        self.progress = c.progress >= 0 ? UInt8(c.progress) : nil
    }
}
