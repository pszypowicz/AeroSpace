import AppKit
import Common

@MainActor
private var resizeWithMouseTask: Task<(), any Error>? = nil

func resizedObs(_: AXObserver, ax: AXUIElement, notif: CFString, _: UnsafeMutableRawPointer?) {
    let notif = notif as String
    let windowId = ax.containingWindowId()
    Task { @MainActor in
        guard let token: RunSessionGuard = .isServerEnabled else { return }
        guard let windowId, let window = Window.get(byId: windowId), try await isManipulatedWithMouse(window) else {
            scheduleCancellableCompleteRefreshSession(.ax(notif))
            return
        }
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
    if currentlyManipulatedWithMouseWindowId != nil {
        currentlyManipulatedWithMouseWindowId = nil
        for workspace in Workspace.all {
            workspace.resetResizeWeightBeforeResizeRecursive()
        }
        // Run the heavy refresh inline rather than scheduling it. The
        // leftMouseUp callback that calls us also issues its own
        // 'scheduleCancellableCompleteRefreshSession' a few lines later,
        // and that schedule shares 'activeRefreshTask' with whatever we
        // schedule here, so a scheduled refresh would be cancelled before
        // its optimistic pre-layout pass had a chance to reposition the
        // just-released window to its post-drag weight. Without that
        // pass, the next drag computes its diff against a stale
        // 'lastAppliedLayoutPhysicalRect' and the layout drifts further
        // each iteration.
        await runHeavyCompleteRefreshSession(
            .resetManipulatedWithMouse,
            cancellable: false,
            optimisticallyPreLayoutWorkspaces: true,
        )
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
            for (diff, parent, startIndex, pastTheEndIndex) in table {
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

                    ancestors.forEach { $0.setWeight(orientation, $0.getWeightBeforeResize(orientation) + clampedDiff) }
                    for sibling in parent.children[startIndex ..< pastTheEndIndex] {
                        sibling.setWeight(orientation, sibling.getWeightBeforeResize(orientation) - siblingDiff)
                    }
                }
            }
            currentlyManipulatedWithMouseWindowId = window.windowId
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
