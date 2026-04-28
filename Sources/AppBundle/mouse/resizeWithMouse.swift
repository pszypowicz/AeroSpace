import AppKit
import Common

@MainActor
private var resizeWithMouseTask: Task<(), any Error>? = nil

/// Lifecycle of the resize-with-mouse interaction. Transitions:
///   .idle        -> .dragging      first tick of a user drag (set by `resizeWithMouse`)
///   .dragging    -> .postRelease   `resetManipulatedWithMouseIfPossible` runs on lmb-up
///   .postRelease -> .idle          implicit, once `until` passes; or explicit on next .dragging
///
/// The `.postRelease` window covers the period after lmb-up where the
/// daemon's own `setAxFrame` calls (from the post-release refresh) fire
/// `KAXResizedNotification` events back at us. Without the
/// `shouldSuppressAxResize` query, a single user gesture would produce two
/// passes of weight reshape: once for the real drag, once for the phantom
/// AX events the daemon's own refresh stirred up.
enum ResizeMouseState {
    case idle
    case dragging(windowId: UInt32)
    case postRelease(until: Date)

    /// True while AX `KAXResizedNotification` events should be treated as
    /// layout traffic (refresh-only) rather than user input. Returns false
    /// once a `.postRelease` deadline has passed even if the state hasn't
    /// transitioned back to `.idle` - the next `.dragging` write will flip
    /// the state explicitly, no eager cleanup needed.
    var shouldSuppressAxResize: Bool {
        if case let .postRelease(until) = self, Date() < until { return true }
        return false
    }
}

@MainActor
private var resizeMouseState: ResizeMouseState = .idle

func resizedObs(_: AXObserver, ax: AXUIElement, notif: CFString, _: UnsafeMutableRawPointer?) {
    let notif = notif as String
    let windowId = ax.containingWindowId()
    Task { @MainActor in
        guard let token: RunSessionGuard = .isServerEnabled else { return }
        // Pre-await suppression: `.postRelease` from a recent lmb-up.
        if resizeMouseState.shouldSuppressAxResize {
            debugLog("quiet-period-hit", "wid=\(windowId.map { String($0) } ?? "?") pre-await")
            scheduleCancellableCompleteRefreshSession(.ax(notif))
            return
        }
        guard let windowId, let window = Window.get(byId: windowId), try await isManipulatedWithMouse(window) else {
            scheduleCancellableCompleteRefreshSession(.ax(notif))
            return
        }
        // Re-check synchronously AFTER the await. lmb-up's Task may have
        // transitioned the state to `.postRelease` (and released the
        // button) while we were suspended. The button-down check stays
        // separate because button state is an external input, not part of
        // the state machine.
        if resizeMouseState.shouldSuppressAxResize {
            debugLog("quiet-period-hit", "wid=\(windowId) post-await")
            scheduleCancellableCompleteRefreshSession(.ax(notif))
            return
        }
        if NSEvent.pressedMouseButtons != 1 {
            debugLog("quiet-period-hit", "wid=\(windowId) post-await reason=button-released")
            scheduleCancellableCompleteRefreshSession(.ax(notif))
            return
        }
        debugLog("ax-resize-passed-gate", "wid=\(windowId)")
        resizeWithMouseTask?.cancel()
        resizeWithMouseTask = Task {
            try checkCancellation()
            try await runLightSession(.ax(notif), token) {
                try await resizeWithMouse(window)
            }
        }
    }
}

@MainActor
func resetManipulatedWithMouseIfPossible() async throws {
    guard case let .dragging(manipulatedId) = resizeMouseState else { return }
    // Transition .dragging -> .postRelease atomically before any await
    // below. The reconcile that follows has many `await window.getAxRect()`
    // calls; while we're suspended on those, AX KAXResizedNotification
    // events arrive at resizedObs and were being misinterpreted as a new
    // user drag. With the state in `.postRelease`, the next call into
    // resizedObs sees `shouldSuppressAxResize` and bails into a refresh
    // instead of running resize math against post-mouseup rects.
    // 500 ms covers reconcile + post-reconcile refresh; legitimate user
    // re-drags within that window get debounced (acceptable).
    resizeMouseState = .postRelease(until: Date().addingTimeInterval(0.5))
    currentlyManipulatedWithMouseWindowId = nil
    // Cancel any in-flight resize-with-mouse task too. The state-machine
    // suppression catches NEW Tasks dispatched into resizedObs, but a
    // previously-dispatched inner Task that's currently suspended on an
    // await (getAxRect, dumpWorkspaceState) would otherwise resume and run
    // mouse-tick math against post-release rects. Cancellation forces the
    // next `try await` inside resizeWithMouse to throw CancellationError.
    resizeWithMouseTask?.cancel()
    resizeWithMouseTask = nil
    debugLog("quiet-period", "until=+500ms (state .postRelease, in-flight task cancelled)")
    for workspace in Workspace.all {
        workspace.resetResizeWeightBeforeResizeRecursive()
    }

    // Reconcile weights from actual AX rects before the heavy refresh.
    // Each mouse-resize tick reshapes weights from a diff against the
    // dragged window's 'lastAppliedLayoutPhysicalRect'. macOS doesn't
    // always honour our 'setAxFrame' calls (apps refuse to shrink below
    // their content minimum, sub-pixel rounding, etc.), so over multiple
    // drags the weight state drifts away from what's actually on screen.
    // Reading every tile's real AX rect on mouseUp and writing those
    // dimensions back into 'adaptiveWeight' makes reality the source of
    // truth at the moment of release. The subsequent layoutWorkspaces
    // pass then snaps any stale rect-from-AX-quirks to a clean tiled
    // state. Without this, alternating-direction drags compound their
    // errors and 'click another window to fix it' was the only recovery.
    if let window = Window.get(byId: manipulatedId), let workspace = window.nodeWorkspace {
        // [DEBUG] Mouse-up: cursor at release + workspace state BEFORE reconcile
        // (so we can see what reality looked like when the user let go),
        // then run the reconcile, then a second snapshot to confirm what
        // weights got written.
        let cursor = NSEvent.mouseLocation
        debugLog("mouse-up", "win=\(window.windowId) app=\(window.app.name ?? "?") cursor=(\(Int(cursor.x.rounded())),\(Int(cursor.y.rounded())))")
        await dumpWorkspaceState(workspace, tag: "mouse-up-pre-reconcile")
        // Pass the manipulated window's id so the reconcile knows to trust
        // its actual rect even if it differs from lastApplied. For other
        // windows, a divergence indicates app refusal and we skip - but for
        // the dragged window the user's gesture is the source of truth, and
        // lastApplied is stale (the layout pass skips setAxFrame for the
        // currently-manipulated window).
        try await reconcileWeightsFromAxRects(workspace, draggedWindowId: manipulatedId)
        await dumpWorkspaceState(workspace, tag: "mouse-up-post-reconcile")
    }

    scheduleCancellableCompleteRefreshSession(
        .resetManipulatedWithMouse,
        optimisticallyPreLayoutWorkspaces: true,
    )
}

/// Walk the tiling tree of `workspace` and overwrite each tile's
/// `adaptiveWeight` with the actual on-screen dimension along its parent's
/// orientation. Reads `getAxRect()` for every leaf window; containers
/// borrow the dimension from any descendant leaf (all descendants of a
/// container share its extent in the parent's orientation by construction).
@MainActor
private func reconcileWeightsFromAxRects(_ workspace: Workspace, draggedWindowId: UInt32? = nil) async throws {
    func leafRectDimension(_ node: TreeNode, _ orientation: Orientation) async throws -> CGFloat? {
        if let window = node as? Window {
            return try await window.getAxRect()?.getDimension(orientation)
        }
        for leaf in node.allLeafWindowsRecursive {
            if let dim = try await leaf.getAxRect()?.getDimension(orientation) {
                return dim
            }
        }
        return nil
    }
    /// Returns the layout-pass-requested dimension for `node` along the
    /// parent orientation, or nil if there's no last-applied rect to compare
    /// against. Used to detect refusals: if `actualDim - lastAppliedDim` is
    /// significantly positive, the app refused to shrink and the actual
    /// dimension does NOT represent what the daemon wants - it represents
    /// what the app insisted on. Writing that into the weight would launder
    /// the refusal into permanent state and the next layout pass would
    /// propagate the bigger size everywhere.
    func lastAppliedDim(_ node: TreeNode, _ orientation: Orientation) -> CGFloat? {
        if let window = node as? Window {
            return window.lastAppliedLayoutPhysicalRect?.getDimension(orientation)
        }
        for leaf in node.allLeafWindowsRecursive {
            if let d = leaf.lastAppliedLayoutPhysicalRect?.getDimension(orientation) {
                return d
            }
        }
        return nil
    }
    /// True if the subtree rooted at `node` contains the window the user
    /// just finished dragging. The user's gesture is authoritative for that
    /// subtree, so we always reconcile its weight to the actual rect even
    /// if it differs from `lastApplied` (which is stale because the layout
    /// pass skips setAxFrame for the currently-manipulated window).
    func subtreeContainsDraggedWindow(_ node: TreeNode) -> Bool {
        guard let id = draggedWindowId else { return false }
        if let window = node as? Window { return window.windowId == id }
        return node.allLeafWindowsRecursive.contains { $0.windowId == id }
    }
    func recurse(_ container: TilingContainer) async throws {
        let orientation = container.orientation
        for child in container.children {
            if let dim = try await leafRectDimension(child, orientation) {
                let lastApplied = lastAppliedDim(child, orientation)
                let drift = lastApplied.map { abs(dim - $0) } ?? 0
                let isDragged = subtreeContainsDraggedWindow(child)
                let isRefusal = drift > 5 && !isDragged
                if isRefusal {
                    let nodeDesc = (child as? Window).map { "win=\($0.windowId)" }
                        ?? "container(\((child as? TilingContainer)?.layout.rawValue ?? "?"))"
                    debugLog("reconcile-skip", "node=\(nodeDesc) reason=refusal actualDim=\(Int(dim.rounded())) lastApplied=\(Int((lastApplied ?? 0).rounded()))")
                } else {
                    if isDragged && drift > 5 {
                        let nodeDesc = (child as? Window).map { "win=\($0.windowId)" }
                            ?? "container(\((child as? TilingContainer)?.layout.rawValue ?? "?"))"
                        debugLog("reconcile-accept", "node=\(nodeDesc) reason=user-drag actualDim=\(Int(dim.rounded())) lastApplied=\(Int((lastApplied ?? 0).rounded()))")
                    }
                    child.setWeight(orientation, dim)
                }
            }
            if let inner = child as? TilingContainer {
                try await recurse(inner)
            }
        }
    }
    try await recurse(workspace.rootTilingContainer)
    // [DEBUG] Detect per-window refusals - apps whose actual rect exceeds
    // what the layout pass last requested. These are the smoking-gun
    // candidates for "Safari refuses to shrink past 480 px".
    for window in workspace.allLeafWindowsRecursive {
        guard let actual = try await window.getAxRect() else { continue }
        guard let requested = window.lastAppliedLayoutPhysicalRect else { continue }
        let widthDelta = actual.width - requested.width
        let heightDelta = actual.height - requested.height
        if abs(widthDelta) > 1 || abs(heightDelta) > 1 {
            debugLog("refusal", "win=\(window.windowId) app=\(window.app.name ?? "?") requested=\(formatRect(requested)) actual=\(formatRect(actual)) delta=(w=\(Int(widthDelta.rounded())),h=\(Int(heightDelta.rounded())))")
        }
    }
}

private let adaptiveWeightBeforeResizeWithMouseKey = TreeNodeUserDataKey<CGFloat>(key: "adaptiveWeightBeforeResizeWithMouseKey")

@MainActor
private func resizeWithMouse(_ window: Window) async throws { // todo cover with tests
    resetClosedWindowsCache()
    guard let parent = window.parent else { return }
    switch parent.cases {
        case .workspace, .macosMinimizedWindowsContainer, .macosFullscreenWindowsContainer,
             .macosPopupWindowsContainer, .macosHiddenAppsWindowsContainer:
            return // Nothing to do for floating, or unconventional windows
        case .tilingContainer:
            guard let rect = try await window.getAxRect() else { return }
            guard let lastAppliedLayoutRect = window.lastAppliedLayoutPhysicalRect else { return }
            // Transition the state machine to .dragging before any further
            // work. If we deferred this to the end of the function (as the
            // original code did), `lmb-up` arriving mid-execution would see
            // the state still in .idle and `resetManipulatedWithMouseIfPossible`
            // would return early without running the reconcile, leaving the
            // daemon's view of the dragged window's weight permanently out of
            // sync with the user's drag.
            let isFirstTickOfDrag: Bool
            if case let .dragging(id) = resizeMouseState, id == window.windowId {
                isFirstTickOfDrag = false
            } else {
                isFirstTickOfDrag = true
                resizeMouseState = .dragging(windowId: window.windowId)
            }
            // Mirror the state into the legacy `currentlyManipulatedWithMouseWindowId`
            // global so `layoutRecursive.swift:30` and `moveWithMouse.swift`
            // continue to see consistent values.
            currentlyManipulatedWithMouseWindowId = window.windowId
            // [DEBUG] Mouse-down: detected when this is the first tick of a drag
            // session for this window. Snapshot cursor + initial rect + which
            // edge(s) the user grabbed, then dump the full workspace state so
            // we can diff against the post-release dump on mouse-up.
            // NSEvent.mouseLocation is in screen coordinates with origin at
            // bottom-left; AX rects use top-left origin.
            let cursor = NSEvent.mouseLocation
            if isFirstTickOfDrag {
                let edgeTolerance: CGFloat = 8
                var edges: [String] = []
                if abs(cursor.x - rect.minX) <= edgeTolerance { edges.append("left") }
                if abs(cursor.x - rect.maxX) <= edgeTolerance { edges.append("right") }
                debugLog("mouse-down", "win=\(window.windowId) app=\(window.app.name ?? "?") cursor=(\(Int(cursor.x.rounded())),\(Int(cursor.y.rounded()))) rect=\(formatRect(rect)) edges=\(edges.isEmpty ? "interior" : edges.joined(separator: "+"))")
                if let workspace = window.nodeWorkspace {
                    await dumpWorkspaceState(workspace, tag: "mouse-down")
                }
            }
            let (lParent, lOwnIndex) = window.closestParent(hasChildrenInDirection: .left, withLayout: .tiles) ?? (nil, nil)
            let (dParent, dOwnIndex) = window.closestParent(hasChildrenInDirection: .down, withLayout: .tiles) ?? (nil, nil)
            let (uParent, uOwnIndex) = window.closestParent(hasChildrenInDirection: .up, withLayout: .tiles) ?? (nil, nil)
            let (rParent, rOwnIndex) = window.closestParent(hasChildrenInDirection: .right, withLayout: .tiles) ?? (nil, nil)
            let table: [(CGFloat, TilingContainer?, Int?, Int?)] = [
                (lastAppliedLayoutRect.minX - rect.minX, lParent, 0,                        lOwnIndex),               // Horizontal, to the left of the window
                (rect.maxY - lastAppliedLayoutRect.maxY, dParent, dOwnIndex.map { $0 + 1 }, dParent?.children.count), // Vertical, to the down of the window
                (lastAppliedLayoutRect.minY - rect.minY, uParent, 0,                        uOwnIndex),               // Vertical, to the up of the window
                (rect.maxX - lastAppliedLayoutRect.maxX, rParent, rOwnIndex.map { $0 + 1 }, rParent?.children.count), // Horizontal, to the right of the window
            ]
            let directionNames = ["left", "down", "up", "right"]
            for (i, (diff, parent, startIndex, pastTheEndIndex)) in table.enumerated() {
                if let parent, let startIndex, let pastTheEndIndex, pastTheEndIndex - startIndex > 0 && abs(diff) > 5 { // 5 pixels should be enough to fight with accumulated floating precision error
                    let orientation = parent.orientation
                    let siblingCount = pastTheEndIndex - startIndex

                    // Same clamp as ResizeCommand: keep every weight >= MIN_TILING_WEIGHT
                    // after the change. Without it, dragging a border past the sibling's
                    // share drives the sibling to <= 0 and macOS apps refuse to shrink
                    // below their content minimum, leaving them visibly overlapping the
                    // dragged window. The bug is most visible when alternating drags
                    // (left, then right) because each drag accumulates on top of an
                    // already-skewed weight.
                    let ancestors = window.parentsWithSelf.lazy
                        .prefix(while: { $0 != parent })
                        .filter {
                            let p = $0.parent as? TilingContainer
                            return p?.orientation == orientation && p?.layout == .tiles
                        }
                    let minAncestorWeight = ancestors.map { $0.getWeightBeforeResize(orientation) }.min() ?? CGFloat.greatestFiniteMagnitude
                    let minSiblingWeight = parent.children[startIndex ..< pastTheEndIndex]
                        .map { $0.getWeightBeforeResize(orientation) }.min() ?? CGFloat.greatestFiniteMagnitude
                    // diff >= MIN - minAncestor (lower bound from ancestors getting +diff)
                    // diff <= (minSibling - MIN) * siblingCount (upper bound from siblings getting -diff/n)
                    let lowerBound = MIN_TILING_WEIGHT - minAncestorWeight
                    let upperBound = (minSiblingWeight - MIN_TILING_WEIGHT) * CGFloat(siblingCount)
                    if lowerBound > upperBound { continue } // impossible clamp; happens only when weights are already < MIN
                    let clampedDiff = max(lowerBound, min(upperBound, diff))
                    if abs(clampedDiff) < .ulpOfOne { continue }

                    let siblingDiff = clampedDiff.div(siblingCount).orDie()

                    let ancestorWeightsBefore = Array(ancestors).map { $0.getWeightBeforeResize(orientation) }
                    let siblingWeightsBefore = parent.children[startIndex ..< pastTheEndIndex]
                        .map { $0.getWeightBeforeResize(orientation) }

                    ancestors.forEach { $0.setWeight(orientation, $0.getWeightBeforeResize(orientation) + clampedDiff) }
                    for sibling in parent.children[startIndex ..< pastTheEndIndex] {
                        sibling.setWeight(orientation, sibling.getWeightBeforeResize(orientation) - siblingDiff)
                    }

                    // [DEBUG] Per-direction tick - one line per direction the
                    // drag actually moved the dragged window's edge along. Tells
                    // us the math (diff, clamp bounds, clampedDiff), the ancestor
                    // and sibling weights before+after, and the cursor at this
                    // tick so we can correlate cursor motion to weight reshape.
                    let ancestorWeightsAfter = Array(ancestors).map { $0.getWeight(orientation) }
                    let siblingWeightsAfter = parent.children[startIndex ..< pastTheEndIndex]
                        .map { $0.getWeight(orientation) }
                    debugLog("mouse-tick", "win=\(window.windowId) dir=\(directionNames[i]) diff=\(diff.rounded()) clampedDiff=\(clampedDiff.rounded()) lower=\(lowerBound.rounded()) upper=\(upperBound.rounded()) cursor=(\(Int(cursor.x.rounded())),\(Int(cursor.y.rounded()))) parent=\(parent.layout)(\(orientation),\(siblingCount)c) ancestors=\(ancestorWeightsBefore.map { Int($0.rounded()) })->\(ancestorWeightsAfter.map { Int($0.rounded()) }) siblings=\(siblingWeightsBefore.map { Int($0.rounded()) })->\(siblingWeightsAfter.map { Int($0.rounded()) })")
                }
            }
            // The state-machine transition + currentlyManipulatedWithMouseWindowId
            // mirror happen at the top of this case (line ~250). The trailing
            // write that used to live here is redundant with the early claim
            // and has been removed.
    }
}

extension TreeNode {
    @MainActor
    fileprivate func getWeightBeforeResize(_ orientation: Orientation) -> CGFloat {
        let currentWeight = getWeight(orientation) // Check assertions
        return getUserData(key: adaptiveWeightBeforeResizeWithMouseKey)
            ?? (lastAppliedLayoutVirtualRect?.getDimension(orientation) ?? currentWeight)
            .also { putUserData(key: adaptiveWeightBeforeResizeWithMouseKey, data: $0) }
    }

    fileprivate func resetResizeWeightBeforeResizeRecursive() {
        cleanUserData(key: adaptiveWeightBeforeResizeWithMouseKey)
        for child in children {
            child.resetResizeWeightBeforeResizeRecursive()
        }
    }
}
