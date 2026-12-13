extension TerminalRuntime.SurfaceCallbackContext {
    func flushSearch() {
        guard let result = search?.take() else { return }
        view?.receiveSearchTotal(result.total)
        view?.receiveSearchSelected(result.selected)
    }

    func applySearch(_ action: SurfaceSearchAction, text: UnsafeRawPointer? = nil, count: Int = 0) -> SurfaceSearchResult {
        switch action {
        case .query where count > 0:
            if let search { return search.submit(.query, text: text, count: count) }
            guard let channel = sessionGrid, let renderer = workers?.renderer, let app = surface?.app else { return .stopped }
            let session = SessionSearch(channel: channel, redraw: { renderer.notify() },
                                        wake: { [weak app] in app?.requestTick() })
            let result = session.submit(.query, text: text, count: count)
            if result == .performed { search = session } else { session.stop() }
            return result
        case .next, .previous:
            return search?.submit(action == .next ? .next : .previous, text: nil, count: 0) ?? .unchanged
        case .query, .clear, .dismiss:
            let current = search
            search = nil
            if let current {
                current.stop()
                view?.receiveSearchTotal(nil)
                view?.receiveSearchSelected(nil)
            }
            if action == .dismiss { view?.receiveEndSearch() }
            return current == nil ? .unchanged : .performed
        }
    }
}
