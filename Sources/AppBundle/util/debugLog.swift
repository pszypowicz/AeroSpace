import AppKit
import Foundation

// Throwaway debug logging - writes to /tmp/aerospace-debug.log.
// Truncated each daemon start. Local-only, do not commit/upstream.
//
//   tail -f /tmp/aerospace-debug.log
//
// Tags currently in use:
//   mouse-tick       - per-direction mouse-resize tick during a drag
//   mouse-up         - mouse-up reconcile pass per leaf window
//   layout-set       - layout pass setAxFrame call per window
//   layout-check     - post-layout sibling-pair overlap/gap detector
//   workspace-show   - workspace becomes visible (active) on a monitor

private let debugLogPath = "/tmp/aerospace-debug.log"

private nonisolated(unsafe) let debugLogStream: FileHandle? = {
    FileManager.default.createFile(atPath: debugLogPath, contents: nil)
    return FileHandle(forWritingAtPath: debugLogPath)
}()

private nonisolated(unsafe) let debugLogFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss.SSS"
    return f
}()

func debugLog(_ tag: String, _ message: @autoclosure () -> String) {
    guard let stream = debugLogStream else { return }
    let line = "\(debugLogFormatter.string(from: Date())) [\(tag)] \(message())\n"
    if let data = line.data(using: .utf8) {
        try? stream.write(contentsOf: data)
    }
}

func formatRect(_ rect: Rect) -> String {
    "(x=\(Int(rect.topLeftX.rounded())),y=\(Int(rect.topLeftY.rounded())),w=\(Int(rect.width.rounded())),h=\(Int(rect.height.rounded())))"
}

/// Snapshot of every leaf window in the workspace at a single moment:
/// id, app name, parent layout/orientation, weight along parent orientation,
/// last requested rect (what the layout pass asked for), and the actual AX
/// rect (what's on screen right now). Used to capture before/after state
/// across an event (mouse drag, workspace switch).
@MainActor
func dumpWorkspaceState(_ workspace: Workspace, tag: String) async {
    debugLog(tag, "workspace=\(workspace.name) leaves=\(workspace.allLeafWindowsRecursive.count)")
    for window in workspace.allLeafWindowsRecursive {
        let parent = window.parent as? TilingContainer
        let orientation = parent?.orientation
        let weight = orientation.map { window.getWeight($0) } ?? -1
        let lastApplied = window.lastAppliedLayoutPhysicalRect.map { formatRect($0) } ?? "nil"
        let actual = (try? await window.getAxRect()).flatMap { $0 }.map { formatRect($0) } ?? "nil"
        let parentDesc = parent.map { "\($0.layout)(\($0.orientation),\($0.children.count)c)" } ?? "?"
        debugLog(tag, "  win=\(window.windowId) app=\(window.app.name ?? "?") parent=\(parentDesc) weight=\(Int(weight.rounded())) lastApplied=\(lastApplied) actual=\(actual)")
    }
}

/// Walk the tiling tree and flag any pair of adjacent siblings whose
/// requested rects don't tile cleanly (overlap or non-gap-sized gap) along
/// their parent's orientation. Reads `lastAppliedLayoutPhysicalRect` (the
/// rect the daemon last asked for) so the check is independent of whether
/// apps have committed those rects yet. Outputs lines under tag
/// `layout-check`. Silent when tiling is clean.
@MainActor
func auditLayoutTiling(_ workspace: Workspace) {
    func walk(_ container: TilingContainer) {
        guard container.layout == .tiles else { return }
        let orientation = container.orientation
        let kids = container.children
        for i in 0 ..< kids.count - 1 {
            guard let a = kids[i].lastAppliedLayoutPhysicalRect else { continue }
            guard let b = kids[i + 1].lastAppliedLayoutPhysicalRect else { continue }
            let aEnd = orientation == .h ? a.maxX : a.maxY
            let bStart = orientation == .h ? b.minX : b.minY
            let gap = bStart - aEnd
            // Inner gap is non-zero (configurable). What we're looking for is
            // a delta meaningfully different from the configured inner gap;
            // any value outside [-1, +99] is suspicious for typical configs.
            if gap < -1 {
                debugLog("layout-check", "OVERLAP workspace=\(workspace.name) parent=\(container.layout)(\(orientation)) a=win-or-container[\(kids[i].windowDesc)] b=[\(kids[i + 1].windowDesc)] aEnd=\(Int(aEnd.rounded())) bStart=\(Int(bStart.rounded())) overlap=\(Int((-gap).rounded()))px")
            } else if gap > 100 {
                debugLog("layout-check", "GAP workspace=\(workspace.name) parent=\(container.layout)(\(orientation)) a=[\(kids[i].windowDesc)] b=[\(kids[i + 1].windowDesc)] aEnd=\(Int(aEnd.rounded())) bStart=\(Int(bStart.rounded())) gap=\(Int(gap.rounded()))px")
            }
        }
        for child in kids {
            if let inner = child as? TilingContainer { walk(inner) }
        }
    }
    walk(workspace.rootTilingContainer)
}

private extension TreeNode {
    @MainActor
    var windowDesc: String {
        if let w = self as? Window { return "win=\(w.windowId) \(w.app.name ?? "?")" }
        if let c = self as? TilingContainer { return "\(c.layout)(\(c.orientation),\(c.children.count)c)" }
        return "?"
    }
}

/// Install a global mouse monitor so we see the actual drag stream regardless
/// of whether AX `KAXResizedNotification` fires. AX only fires when the
/// dragged window's rect actually changes - if an app refuses to shrink, AX
/// stays silent and the daemon-side `mouse-tick` log is empty even though
/// the user is dragging hard. The global monitor runs out of band and logs
/// every left-button event so we can correlate cursor motion with rect
/// changes (or the lack of them). Logged at sub-tick rate via 25 ms throttle
/// to avoid filling the log with thousands of mouseDragged events.
private nonisolated(unsafe) var lastDragLogTimestamp: TimeInterval = 0

@MainActor
func installMouseDebugMonitor() {
    NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { event in
        let loc = NSEvent.mouseLocation
        let kind = event.type == .leftMouseDown ? "lmb-down" : "lmb-up"
        debugLog("ns-mouse", "\(kind) cursor=(\(Int(loc.x.rounded())),\(Int(loc.y.rounded())))")
        lastDragLogTimestamp = 0
    }
    NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged]) { event in
        let now = Date().timeIntervalSince1970
        if now - lastDragLogTimestamp < 0.025 { return }
        lastDragLogTimestamp = now
        let loc = NSEvent.mouseLocation
        debugLog("ns-mouse", "lmb-drag cursor=(\(Int(loc.x.rounded())),\(Int(loc.y.rounded())))")
    }
}
