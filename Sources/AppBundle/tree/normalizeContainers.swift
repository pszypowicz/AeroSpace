import Common

extension Workspace {
    /// Defaults to the global config flag. A future per-workspace override layer
    /// will inspect a per-workspace map first; for now this is a thin wrapper so
    /// every normalizer dispatch goes through a single point.
    @MainActor func isNormalizationEnabled(_ kind: NormalizationKind) -> Bool {
        config.isNormalizationEnabled(kind)
    }

    @MainActor func normalizeContainers() {
        // Always called: the function also removes effectively-empty containers
        // regardless of the flatten flag.
        rootTilingContainer.unbindEmptyAndAutoFlatten(allowFlatten: isNormalizationEnabled(.flattenContainers))
        if isNormalizationEnabled(.oppositeOrientationForNestedContainers) {
            rootTilingContainer.normalizeOppositeOrientationForNestedContainers()
        }
        if isNormalizationEnabled(.bspShape) {
            rootTilingContainer.normalizeBspShape()
        }
    }
}

extension TilingContainer {
    /// Right-deep fold of any non-BSP `tiles` container into binary BSP shape.
    ///
    /// For a `tiles` container with more than two children, keep `children[0]` in
    /// place and move `children[1...]` into a new opposite-orientation `tiles`
    /// wrapper at index 1, then recurse into the wrapper (which itself may need
    /// folding). An already-BSP tree is a fixed point of this transform.
    ///
    /// `accordion` containers and their descendants are skipped: accordion is an
    /// explicit user choice and remains an escape island inside BSP workspaces.
    ///
    /// Weights are reset to a uniform value (1) at every level of the fold rather
    /// than carrying over the pre-fold weights. The pre-fold weights reflect a
    /// flat layout (`layoutTiles` equalises N siblings to `parent_dim / N`), so
    /// preserving them through the fold leaks the flat-layout proportions into
    /// the BSP tree (a 3-window flat tree would yield a 1/3 + 2/3 horizontal
    /// split instead of the 50/50 BSP expects). With uniform weights every BSP
    /// level lays out 50/50 after the next `layoutTiles` pass, and a subsequent
    /// close + flatten leaves the surviving sibling at the same uniform share, so
    /// the parent re-equalises cleanly.
    @MainActor func normalizeBspShape() {
        if layout == .tiles && children.count > 2 {
            let tail = Array(children.dropFirst())
            for child in tail {
                child.unbindFromParent()
            }
            children[0].setWeight(orientation, 1)
            let wrapper = TilingContainer(
                parent: self,
                adaptiveWeight: 1,
                orientation.opposite,
                .tiles,
                index: 1,
            )
            for (i, child) in tail.enumerated() {
                child.bind(to: wrapper, adaptiveWeight: 1, index: i)
            }
        }
        for child in children {
            (child as? TilingContainer)?.normalizeBspShape()
        }
    }

    @MainActor fileprivate func unbindEmptyAndAutoFlatten(allowFlatten: Bool) {
        if let child = children.singleOrNil(), allowFlatten && (child is TilingContainer || !isRootContainer) {
            child.unbindFromParent()
            let mru = parent?.mostRecentChild
            let previousBinding = unbindFromParent()
            child.bind(to: previousBinding.parent, adaptiveWeight: previousBinding.adaptiveWeight, index: previousBinding.index)
            (child as? TilingContainer)?.unbindEmptyAndAutoFlatten(allowFlatten: allowFlatten)
            if mru != self {
                mru?.markAsMostRecentChild()
            } else {
                child.markAsMostRecentChild()
            }
        } else {
            for child in children {
                (child as? TilingContainer)?.unbindEmptyAndAutoFlatten(allowFlatten: allowFlatten)
            }
            if children.isEmpty && !isRootContainer {
                unbindFromParent()
            }
        }
    }
}
