extension Workspace {
    @MainActor func normalizeContainers() {
        let root = rootTilingContainer
        root.unbindEmptyAndFlattenContainersRecursive()
        // rootTilingContainer.deriveAxLifeStatusRecursive()
        if config.enableNormalizationOppositeOrientationForNestedContainers {
            root.normalizeOppositeOrientationForNestedContainersRecursive(parentOrientation: nil)
        }
        if config.enableNormalizationBspShape {
            root.normalizeBspShape()
        }
    }
}

extension TilingContainer {
    /// Fold a non-BSP `tiles` container into binary BSP shape using the focus
    /// signal already tracked in `_mruChildren`.
    ///
    /// Each iteration finds the two most-recently-bound inhabited children (top
    /// of the MRU stack) and wraps them together in a new opposite-orientation
    /// `tiles` container at the lower-index member's position. Other children
    /// stay put. Repeat until at most two inhabited children remain. Then
    /// recurse into each child.
    ///
    /// Only inhabited children count. Tombstones (closed windows, windows on
    /// invisible macOS Spaces, background native tabs, and containers that hold
    /// only such windows) take no screen space, so they neither trigger a fold
    /// nor get wrapped. They stay where they are among their siblings.
    ///
    /// Why MRU? Every `bind()` call ends with `markAsMostRecentChild()`, so
    /// after a new window is bound, it is on top of the MRU stack and the
    /// previously focused child is second. Wrapping those two together
    /// reproduces traditional BSP behavior: the new window splits the focused
    /// window's slot, and existing windows the user wasn't interacting with
    /// don't move. This is the focus context that a position-only fold
    /// (`children[0]` + `children[1...]`) loses.
    ///
    /// `accordion` containers and their descendants are skipped: accordion is
    /// an explicit user choice and remains an escape island inside BSP
    /// workspaces. Already-BSP trees (every `tiles` node has at most two
    /// inhabited children) are a fixed point.
    ///
    /// Weights inside the new wrapper are uniform (1 each) so `layoutTiles`
    /// splits them 50/50, so the new window takes half of the focused window's
    /// slot, which is what BSP / Fibonacci tiling expects. The wrapper itself
    /// inherits the previously focused child's pre-fold weight so it claims
    /// exactly the share that child had before the new window arrived; the
    /// other siblings keep their weights and the user's custom proportions
    /// survive across new-window events.
    @MainActor func normalizeBspShape() {
        guard layout == .tiles else { return }
        // A wrapper can only be bound to an alive container. The lifeStatus that
        // unbindEmptyAndFlattenContainersRecursive computes can lag one refresh
        // behind the tree, so a non-alive container is left for the next pass.
        while lifeStatus == .alive {
            let inhabited = inhabitedChildren
            if inhabited.count <= 2 { break }
            // The top two inhabited children of the MRU stack. Every bind pushes
            // its child onto the stack, and unbind dies if the child is missing,
            // so the pair must come from the stack. Without two, leave the tree.
            let mru = _mruChildren.filter { $0.tilingTreeNodeCasesOrDie().isInhabited }
            guard let mostRecent = mru.first, let secondMostRecent = mru.dropFirst().first else { break }
            guard let mruIdx = mostRecent.ownIndex(in: .all),
                  let secondIdx = secondMostRecent.ownIndex(in: .all) else { break }

            // Place the wrapper at the lower-index pivot. Bind the lower-index
            // member first so the in-tree visual order matches the array order
            // the user perceived before the fold.
            let pivotIdx = min(mruIdx, secondIdx)
            let firstChild = mruIdx < secondIdx ? mostRecent : secondMostRecent
            let secondChild = mruIdx < secondIdx ? secondMostRecent : mostRecent
            // The wrapper takes the previously focused child's slot. Its weight
            // matches that child's current weight in the parent's orientation.
            // 'layoutTiles' will redistribute via the standard delta and the
            // wrapper ends up occupying the share the focused window had,
            // splitting the new + previously focused windows 50/50 inside it
            // (their uniform weights below make the inner split equal). Other
            // siblings keep their weights, so user customizations to those
            // windows' sizes are preserved across new-window events.
            // Read this before the unbinds: getWeight requires the node to
            // still be bound to a parent and dies otherwise.
            let wrapperWeight = secondMostRecent.getWeight(orientation)
            // Every bind below raises its node in the MRU stack of each ancestor.
            // Record the stacks so that the fold changes no recency outside the
            // wrapper: the workspace's most recent window (which can be floating)
            // and the root's most recent window (which keeps fullscreen) stay put.
            let ownMru = Array(_mruChildren)
            let ancestorsMru = parents.map { ($0, Array($0._mruChildren)) }
            firstChild.unbindFromParent()
            secondChild.unbindFromParent()
            let wrapper = TilingContainer(
                parent: self,
                adaptiveWeight: wrapperWeight,
                orientation.opposite,
                .tiles,
                index: pivotIdx,
            )
            firstChild.bind(to: wrapper, adaptiveWeight: 1, index: 0)
            secondChild.bind(to: wrapper, adaptiveWeight: 1, index: 1)
            // The binds in visual order leave secondChild on top of the wrapper.
            // Restore the pair's recency, then give the wrapper the most recent
            // child's place in this container.
            wrapper._mruChildren.pushOrRaise(mostRecent)
            _mruChildren.raise(ownMru.compactMap { $0 === mostRecent ? wrapper : $0 === secondMostRecent ? nil : $0 })
            for (ancestor, mru) in ancestorsMru {
                ancestor._mruChildren.raise(mru)
            }
            // Repair the alternation invariant inside the moved subtree:
            // recursively flip any descendant that now shares its parent's
            // orientation. The wrapper itself is correct by construction
            // (its orientation is `self.opposite`), so iterate its children
            // directly rather than calling the helper on the wrapper.
            for child in wrapper.children {
                (child as? TilingContainer)?.normalizeOppositeOrientationForNestedContainersRecursive(parentOrientation: wrapper.orientation)
            }
        }
        for child in children {
            (child as? TilingContainer)?.normalizeBspShape()
        }
    }

    /// This function has probably way too many responsibilities:
    /// 1. It unbinds empty containers
    /// 2. It flattens containers that contain only a single child (excluding the root container)
    /// 3. It sets correct lifeStatus values
    ///
    /// todo: It's not clear what happens with mru in this function (does mru get rewritten by the recursive calls?).
    ///       Is it O(n^2) complexity?
    @MainActor fileprivate func unbindEmptyAndFlattenContainersRecursive() {
        if isRootContainer { // Special logic for root node to keep it always bound
            if let child = children.singleOrNil() as? TilingContainer, config.enableNormalizationFlattenContainers {
                // bind raises each moved node in every ancestor's MRU stack. Keep the
                // child's order here and leave the ancestors' order (for example, a
                // focused floating window in the workspace) as it was.
                let childMru = Array(child._mruChildren)
                let ancestorsMru = parents.map { ($0, Array($0._mruChildren)) }
                child.unbindFromParent()
                for grandChild in child.children {
                    let data = grandChild.unbindFromParent()
                    grandChild.bind(to: self, adaptiveWeight: data.adaptiveWeight, index: INDEX_BIND_LAST)
                }
                self.copyFrom(child)
                _mruChildren.raise(childMru)
                for (ancestor, mru) in ancestorsMru {
                    ancestor._mruChildren.raise(mru)
                }
            }
            for child in children {
                (child as? TilingContainer)?.unbindEmptyAndFlattenContainersRecursive()
            }
            self.lifeStatus = .alive
        } else if let child = children.singleOrNil(), config.enableNormalizationFlattenContainers {
            // The child takes this node's place in the parent's MRU stack. bind would
            // also raise it in every ancestor's stack, so restore their order.
            let ancestorsMru = parents.map { ($0, Array($0._mruChildren)) }
            child.unbindFromParent()
            let previousBinding = unbindFromParent() // Kill the current node
            child.bind(to: previousBinding.parent, adaptiveWeight: previousBinding.adaptiveWeight, index: previousBinding.index)
            for (ancestor, mru) in ancestorsMru {
                ancestor._mruChildren.raise(mru.map { $0 === self ? child : $0 })
            }
            (child as? TilingContainer)?.unbindEmptyAndFlattenContainersRecursive()
        } else {
            var inhabitedChildrenCount = 0
            for child in children {
                (child as? TilingContainer)?.unbindEmptyAndFlattenContainersRecursive()
                inhabitedChildrenCount += child.tilingTreeNodeCasesOrDie().isInhabited ? 1 : 0
            }
            if children.isEmpty {
                unbindFromParent()
            }
            if inhabitedChildrenCount == 1 && config.enableNormalizationFlattenContainers {
                lifeStatus = .mustBeFlattened
            } else {
                lifeStatus = inhabitedChildrenCount > 0 ? .alive : .deadOrInvisible
            }
        }
    }
}

extension MruStack {
    /// Puts `mostRecentFirst` on top of the stack in that order, without touching any other stack.
    fileprivate func raise(_ mostRecentFirst: [T]) {
        for element in mostRecentFirst.reversed() {
            pushOrRaise(element)
        }
    }
}
