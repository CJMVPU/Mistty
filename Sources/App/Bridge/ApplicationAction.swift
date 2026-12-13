/// A binding and its arguments travel together through dispatch.
nonisolated enum ApplicationAction {
    case quit
    case newWindow
    case newTab
    case closeTab(ActionCloseTabMode)
    case newSplit(SplitTree<TerminalRuntime.SurfaceView>.NewDirection)
    case closeAllWindows
    case toggleMaximize
    case toggleQuickTerminal
    case toggleCommandPalette
    case toggleVisibility
    case toggleBackgroundOpacity
    case moveTab(Int)
    case gotoTab(TerminalRuntime.TabDestination)
    case gotoSplit(TerminalRuntime.SplitFocusDirection)
    case gotoWindow(ActionGotoWindow)
    case resizeSplit(TerminalRuntime.SplitResizeDirection, amount: UInt16)
    case equalizeSplits
    case toggleSplitZoom
    case presentTerminal
    case resetWindowSize
    case setTitle(String)
    case setTabTitle(String)
    case setWindowTitle(String)
    case promptTitle(TerminalRuntime.Action.PromptTitle)
    case rendererHealth(ActionRendererHealth)
    case openConfig
    case floatWindow(TerminalRuntime.SetFloatWindow)
    case secureInput(TerminalRuntime.SetSecureInput)
    case closeWindow
    case undo
    case redo
    case checkForUpdates
    case copyTitleToClipboard
    case moveTabToNewWindow
}

nonisolated enum ActionCloseTabMode: Int { case this, other, right }
nonisolated enum ActionGotoWindow: Int { case previous, next }
nonisolated enum ActionRendererHealth { case healthy, unhealthy }
