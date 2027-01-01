import AppKit
import Common
import Security

private let persistedWorldUrl = URL(filePath: "/tmp/\(aeroSpaceAppId)-\(unixUserName).world.json")

struct PersistedWorld: AeroAny, Codable, Sendable {
    static let currentVersion = 1

    let version: Int
    let loginSessionId: SecuritySessionId?
    let isDie: Bool
    let monitors: [PersistedMonitor]

    @MainActor init(isDie: Bool) {
        version = Self.currentVersion
        loginSessionId = currentLoginSessionId()
        self.isDie = isDie
        monitors = Monitor.all.map(PersistedMonitor.init)
    }
}

private func currentLoginSessionId() -> SecuritySessionId? {
    var sessionId = SecuritySessionId()
    var attrs = SessionAttributeBits()
    return unsafe SessionGetInfo(callerSecuritySession, &sessionId, &attrs) == errSecSuccess ? sessionId : nil
}

struct PersistedMonitor: Codable, Sendable {
    let visibleWorkspace: String
    let topLeftCorner: Point
    let workspaces: [PersistedWorkspace]

    @MainActor init(_ monitor: Monitor) {
        topLeftCorner = monitor.info.rect.topLeftCorner
        workspaces = monitor.getWorkspacesContainerOrCreate().children.map { PersistedWorkspace($0 as! Workspace) }
        visibleWorkspace = monitor.getWorkspacesContainerOrCreate().getVisibleWorkspaceOrCreate(parent: monitor).name
    }
}

struct PersistedWorkspace: Codable, Sendable {
    let name: String
    let rootTilingNode: PersistedContainer
    let floatingWindows: [PersistedWindow]
    let macosUnconventionalWindows: [PersistedWindow]
    let mostRecentWindowId: PersistedWindowId?

    @MainActor init(_ workspace: Workspace) {
        name = workspace.name
        mostRecentWindowId = workspace.mostRecentWindowRecursive.flatMap(PersistedWindowId.init)
        rootTilingNode = PersistedContainer(workspace.rootTilingContainer)
        let parkedWindows = (workspace.macOsNativeHiddenAppsWindowsContainer.children + workspace.macOsNativeFullscreenWindowsContainer.children)
            .map { $0 as! Window }
        // A parked window that was floating is saved as floating. macosUnconventionalWindows has the other parked windows
        let parkedFloatingWindows = parkedWindows.filter { $0.layoutReason == .macos(prevParentKind: .floatingWindowsContainer) }
        floatingWindows = (workspace.floatingWindows + parkedFloatingWindows).compactMap(PersistedWindow.init)
        macosUnconventionalWindows = (parkedWindows - parkedFloatingWindows).compactMap(PersistedWindow.init)
    }
}

enum PersistedTreeNode: Codable, Sendable {
    case container(PersistedContainer)
    case window(PersistedWindow)
}

struct PersistedContainer: Codable, Sendable {
    let children: [PersistedTreeNode]
    let childIndicesInMruOrder: [Int]
    let layout: Layout
    let orientation: Orientation
    let weight: CGFloat

    @MainActor init(_ container: TilingContainer) {
        let persistedChildren: [(node: TreeNode, persisted: PersistedTreeNode)] = container.children.compactMap { child in
            switch child.nodeCases {
                case .window(let w): PersistedWindow(w).map { (child, .window($0)) }
                case .tilingContainer(let c): (child, .container(PersistedContainer(c)))
                case .workspace,
                     .monitor,
                     .workspacesContainer,
                     .floatingWindowsContainer,
                     .macosMinimizedWindowsContainer,
                     .macosHiddenAppsWindowsContainer,
                     .macosFullscreenWindowsContainer,
                     .macosPopupWindowsContainer:
                    illegalChildParentRelation(child: child, parent: container)
            }
        }
        children = persistedChildren.map(\.persisted)
        childIndicesInMruOrder = container._mruChildren.compactMap { mru in persistedChildren.firstIndex { $0.node === mru } }
        layout = container.layout
        orientation = container.orientation
        weight = getWeightOrNil(container) ?? 1
    }
}

struct PersistedWindow: Codable, Sendable {
    let id: PersistedWindowId
    let weight: CGFloat

    @MainActor init?(_ window: Window) {
        guard let id = PersistedWindowId(window) else { return nil }
        self.id = id
        weight = getWeightOrNil(window) ?? 1
    }
}

struct PersistedWindowId: Codable, Hashable, Sendable {
    let pid: pid_t
    let nativeId: UInt32

    @MainActor init?(_ window: Window) {
        let nativeId = isUnitTest
            ? UInt32(exactly: window.windowId.rawId)
            : window.macAppUnsafe.nativeWindowId(of: window.windowId)
        guard let nativeId else { return nil }
        self.pid = window.app.pid
        self.nativeId = nativeId
    }

    @MainActor var window: Window? {
        isUnitTest
            ? Window.get(byId: OpaqueWindowId(UInt64(nativeId)))?.takeIf { $0.app.pid == pid }
            : Window.get(byNativeId: nativeId, pid: pid)
    }
}

@MainActor private func getWeightOrNil(_ node: TreeNode) -> CGFloat? {
    ((node.parent as? TilingContainer)?.orientation).map { node.getWeight($0) }
}

@MainActor func savePersistedWorld(isDie: Bool) {
    guard let data = try? JSONEncoder().encode(PersistedWorld(isDie: isDie)) else { return }
    try? data.write(to: persistedWorldUrl, options: .atomic)
}

@MainActor func loadPersistedWorld() -> PersistedWorld? {
    guard let data = try? Data(contentsOf: persistedWorldUrl) else { return nil }
    try? FileManager.default.removeItem(at: persistedWorldUrl)
    guard let world = (try? JSONDecoder().decode(PersistedWorld.self, from: data))?.takeIf({ $0.version == PersistedWorld.currentVersion && $0.loginSessionId == currentLoginSessionId() })
    else { return nil }
    if world.isDie && !askToRestorePersistedWorldAfterDie() { return nil }
    return world
}

@MainActor private func askToRestorePersistedWorldAfterDie() -> Bool {
    let alert = NSAlert()
    alert.messageText = "\(aeroSpaceAppName) crashed. Restore the window layout from before the crash?"
    alert.informativeText = "If the crash was caused by the layout, restoring it may cause the crash again."
    alert.addButton(withTitle: "Restore")
    alert.addButton(withTitle: "Don't Restore")
    if #available(macOS 14, *) {
        NSApp.activate()
    } else {
        // Deprecated since #macos14
        NSApp.activate(ignoringOtherApps: true)
    }
    return alert.runModal() == .alertFirstButtonReturn
}

extension PersistedWorld {
    @MainActor func restore() async throws {
        let focusedWindow = globalFocus.windowOrNil
        let focusedMonitor = globalFocus.workspace.workspaceMonitorInfo
        let topLeftCornerToMonitorInfo = globalUnsortedMonitorInfos.grouped { $0.rect.topLeftCorner }

        var potentialOrphans: [(workspace: Workspace, windows: [Window])] = []
        var windowsToTile: [(workspace: Workspace, window: Window)] = []
        var prevRoots: [TilingContainer] = [] // TreeNode.parent is weak. The roots must outlive the relayout of their windows
        for monitor in monitors {
            let monitorInfo = topLeftCornerToMonitorInfo[monitor.topLeftCorner]?.singleOrNil()
            for persistedWorkspace in monitor.workspaces {
                let workspace = Workspace.getOrCreate(byName: persistedWorkspace.name)
                _ = monitorInfo?.bindWorkspace(workspace)
                for persistedWindow in persistedWorkspace.floatingWindows {
                    guard let window = persistedWindow.id.window, !restoreParkedWindow(window, to: workspace, .floatingWindowsContainer) else { continue }
                    window.bindAsFloatingWindow(to: workspace)
                }
                for persistedWindow in persistedWorkspace.macosUnconventionalWindows {
                    guard let window = persistedWindow.id.window, !restoreParkedWindow(window, to: workspace, .tilingContainer) else { continue }
                    windowsToTile.append((workspace, window)) // The window isn't fullscreen or hidden anymore
                }
                let prevRoot = workspace.rootTilingContainer
                prevRoots.append(prevRoot)
                potentialOrphans.append((workspace, prevRoot.allLeafWindowsRecursive))
                let prevRootIndex = prevRoot.unbindFromParent().index
                restoreTreeRecursive(persistedWorkspace.rootTilingNode, workspace, parent: workspace, index: prevRootIndex)
            }
        }
        for (workspace, window) in windowsToTile {
            _ = try await window.relayoutWindow(on: workspace, .cancellable, forceTile: true)
        }
        for (workspace, windows) in potentialOrphans {
            for window in windows where window.nodeWorkspace == nil {
                _ = try await window.relayoutWindow(on: workspace, .cancellable, forceTile: true)
            }
        }
        withExtendedLifetime(prevRoots) {}
        for monitor in monitors {
            for persistedWorkspace in monitor.workspaces {
                let workspace = Workspace.getOrCreate(byName: persistedWorkspace.name)
                if let mostRecentWindow = persistedWorkspace.mostRecentWindowId?.window, mostRecentWindow.nodeWorkspace == workspace {
                    mostRecentWindow.markAsMostRecentChild()
                }
            }
            _ = topLeftCornerToMonitorInfo[monitor.topLeftCorner]?
                .singleOrNil()?
                .setVisibleWorkspace(Workspace.getOrCreate(byName: monitor.visibleWorkspace))
        }
        if focusedWindow?.focusWindow() != true {
            _ = focusedMonitor.visibleWorkspace.focusWorkspace()
        }
    }
}

/// Restores the workspace of a window that normalizeLayoutReason has parked because the window is in macOS native
/// fullscreen, minimized or hidden. The window stays parked until that state ends, and then it goes to prevParentKind.
/// The kind that startup detected is unreliable, because minimized windows and windows of hidden apps look like dialogs.
/// Returns false if the window isn't parked
@MainActor
private func restoreParkedWindow(_ window: Window, to workspace: Workspace, _ prevParentKind: WindowParentCases.Kind) -> Bool {
    switch window.windowParentCases {
        case .macosFullscreenWindowsContainer:
            window.bind(to: workspace.macOsNativeFullscreenWindowsContainer, adaptiveWeight: WEIGHT_DOESNT_MATTER, index: INDEX_BIND_LAST)
        case .macosHiddenAppsWindowsContainer:
            window.bind(to: workspace.macOsNativeHiddenAppsWindowsContainer, adaptiveWeight: WEIGHT_DOESNT_MATTER, index: INDEX_BIND_LAST)
        case .macosMinimizedWindowsContainer: // The container is global
            window.workspaceNameBeforeMinimize = workspace.name
        case .tilingContainer, .floatingWindowsContainer, .macosPopupWindowsContainer, nil:
            return false
    }
    window.layoutReason = .macos(prevParentKind: prevParentKind)
    return true
}

@discardableResult
@MainActor
private func restoreTreeRecursive(_ persistedContainer: PersistedContainer, _ workspace: Workspace, parent: NonLeafTreeNodeObject, index: Int) -> TilingContainer {
    let container = TilingContainer(
        parent: parent,
        adaptiveWeight: persistedContainer.weight,
        persistedContainer.orientation,
        persistedContainer.layout,
        index: index,
    )
    var restoredChildren: [Int: TreeNode] = [:]
    for (persistedIndex, child) in persistedContainer.children.enumerated() {
        switch child {
            case .window(let w):
                if let window = w.id.window, !restoreParkedWindow(window, to: workspace, .tilingContainer) {
                    window.bind(to: container, adaptiveWeight: w.weight, index: INDEX_BIND_LAST)
                    restoredChildren[persistedIndex] = window
                }
            case .container(let c):
                restoredChildren[persistedIndex] = restoreTreeRecursive(c, workspace, parent: container, index: INDEX_BIND_LAST)
        }
    }
    for persistedIndex in persistedContainer.childIndicesInMruOrder.reversed() {
        restoredChildren[persistedIndex]?.markAsMostRecentChild()
    }
    return container
}
