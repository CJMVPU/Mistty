extension CursorStyle {
    init?(coreShape shape: ActionMouseShape) {
        switch shape {
        case ActionMouseShape.default:
            self = .default

        case ActionMouseShape.text:
            self = .horizontalText

        case ActionMouseShape.grab:
            self = .grabIdle

        case ActionMouseShape.grabbing:
            self = .grabActive

        case ActionMouseShape.pointer:
            self = .link

        case ActionMouseShape.wResize:
            self = .resizeLeft

        case ActionMouseShape.eResize:
            self = .resizeRight

        case ActionMouseShape.nResize:
            self = .resizeUp

        case ActionMouseShape.sResize:
            self = .resizeDown

        case ActionMouseShape.nsResize:
            self = .resizeUpDown

        case ActionMouseShape.ewResize:
            self = .resizeLeftRight

        case ActionMouseShape.verticalText:
            self = .verticalText

        case ActionMouseShape.contextMenu:
            self = .contextMenu

        case ActionMouseShape.crosshair:
            self = .crosshair

        case ActionMouseShape.notAllowed:
            self = .operationNotAllowed

        default:
            // We ignore unknown shapes.
            return nil
        }
    }

}
