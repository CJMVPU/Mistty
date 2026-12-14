import AppKit
import Metal
import QuartzCore
import Synchronization
import os

/// Main-thread geometry and membership. The worker receives values, never NSViews.
/// Each window owns one layer, one display link and one Metal 4 submission queue.
final class WindowCompositor {
    private static let owners = NSMapTable<NSWindow, WindowCompositor>.weakToStrongObjects()
    private weak var window: NSWindow?
    private var views: [UUID: WeakView] = [:]
    let host: HostView
    let worker: WindowCompositorWorker
    private var closeObserver: NSObjectProtocol?
    private var geometryObservers: [NSObjectProtocol] = []

    private struct WeakView { weak var value: NSView? }

    static func attach(
        view: NSView, id: UUID, surface: any CompositorSurface, window: NSWindow,
        content: NSView, installHost: (NSView) -> Void
    ) throws -> WindowCompositor {
        let owner: WindowCompositor
        if let existing = owners.object(forKey: window) {
            owner = existing
        } else {
            owner = try WindowCompositor(window: window, content: content, latency: surface.compositorLatency, installHost: installHost)
            owners.setObject(owner, forKey: window)
        }
        owner.views[id] = WeakView(value: view)
        owner.worker.add(id: id, surface: surface)
        owner.updateGeometry()
        return owner
    }

    private init(window: NSWindow, content: NSView, latency: Float, installHost: (NSView) -> Void) throws {
        self.window = window
        worker = try WindowCompositorWorker(latency: latency)
        host = HostView(frame: content.bounds)
        host.layer = worker.layer
        host.wantsLayer = true
        host.autoresizingMask = [.width, .height]
        installHost(host)
        host.owner = self
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification] {
            geometryObservers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateGeometry(forceRedraw: name == NSWindow.didChangeScreenNotification) }
            })
        }
        worker.start()
    }

    func detach(id: UUID) {
        views.removeValue(forKey: id)
        worker.remove(id: id)
        // SwiftUI can temporarily detach every pane while rebuilding its tree.
        // Keep the window clock/cache owner until the window actually closes.
        updateGeometry()
    }

    func updateGeometry(forceRedraw: Bool = false) {
        guard let window else { return }
        let scale = window.backingScaleFactor
        host.layer?.contentsScale = scale
        let size = CGSize(width: (host.bounds.width * scale).rounded(), height: (host.bounds.height * scale).rounded())
        var geometry: [UUID: WindowCompositorWorker.Geometry] = [:]
        for (id, reference) in views {
            guard let view = reference.value, view.window === window else { continue }
            // Host is flipped: both viewport and texture rows start at the top.
            let rect = host.convert(view.bounds, from: view)
            let clip = host.convert(view.visibleRect, from: view).intersection(host.bounds)
            geometry[id] = .init(rect: Self.pixels(rect, scale: scale), clip: Self.pixels(clip, scale: scale),
                                 visible: !view.isHiddenOrHasHiddenAncestor && window.occlusionState.contains(.visible))
        }
        worker.updateRefreshRate(Float(window.screen?.maximumFramesPerSecond ?? 60),
                                 screen: (window.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0)
        worker.update(size: size, geometry: geometry, forceRedraw: forceRedraw)
    }

    private static func pixels(_ rect: CGRect, scale: CGFloat) -> CGRect {
        guard !rect.isNull, !rect.isInfinite else { return .zero }
        let origin = CGPoint(x: (rect.minX * scale).rounded(), y: (rect.minY * scale).rounded())
        return CGRect(x: origin.x, y: origin.y, width: (rect.maxX * scale).rounded() - origin.x,
                      height: (rect.maxY * scale).rounded() - origin.y)
    }

    isolated deinit {
        worker.stop()
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        geometryObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    private func close() {
        if let observer = closeObserver { NotificationCenter.default.removeObserver(observer); closeObserver = nil }
        geometryObservers.forEach { NotificationCenter.default.removeObserver($0) }
        geometryObservers.removeAll()
        worker.stop()
        host.removeFromSuperview()
        if let window { Self.owners.removeObject(forKey: window) }
        self.window = nil
        views.removeAll()
    }

    final class HostView: NSView {
        weak var owner: WindowCompositor?
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func layout() { super.layout(); owner?.updateGeometry() }
        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            owner?.updateGeometry(forceRedraw: true)
        }
    }
}
