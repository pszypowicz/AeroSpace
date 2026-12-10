@testable import AppBundle
import Common
import Testing

@MainActor
@Suite(.serializedGlobally)
struct WorkspaceTest {
    init() { setUpWorkspacesForTests() }

    @Test func testGarbageCollectedWorkspaceIsUnbound() {
        let garbage = Workspace.get(byName: "a")
        Workspace.garbageCollectUnusedWorkspaces()
        #expect(garbage.parent == nil)
        #expect(Workspace.get(byName: "a") !== garbage)
    }

    @Test func testGarbageCollectAndForceAssignDontDuplicateWorkspaces() {
        config.workspaceToMonitorForceAssignment = ["a": [.main]]
        for _ in 1 ... 3 {
            Workspace.garbageCollectUnusedWorkspaces()
            Workspace.forceAssignWorkspaces()
        }
        let container = mainMonitorInfo.toMonitorOrRearrangeMonitors().getWorkspacesContainerOrCreate()
        #expect(container.children.filterIsInstance(of: Workspace.self).count { $0.name == "a" } == 1)
    }

    @Test func testHideInvisibleWorkspacesSkipsWorkspaceCollectedDuringHide() async throws {
        let a = Workspace.get(byName: "a")
        let b = Workspace.get(byName: "b")
        let c = Workspace.get(byName: "c")
        let aWindow = TestWindow.new(id: 1, parent: a.rootTilingContainer)
        let bWindow = TestWindow.new(id: 2, parent: b.rootTilingContainer)
        let cWindow = TestWindow.new(id: 3, parent: c.rootTilingContainer)
        var hidden: [OpaqueWindowId] = []

        try await hideInvisibleWorkspaces(monitorToOptimalHideCorner: [:]) { window, _ in
            hidden.append(window.windowId)
            if window === aWindow {
                // Another session runs while this hide is suspended and collects 'b'
                bWindow.closeAxWindow()
                Workspace.garbageCollectUnusedWorkspaces()
                #expect(b.parent == nil)
            }
        }

        assertEquals(hidden, [aWindow.windowId, cWindow.windowId])
    }

    @Test func testUpdateTrayTextAfterGarbageCollection() {
        _ = Workspace.get(byName: "a")
        Workspace.garbageCollectUnusedWorkspaces()
        #expect(Workspace.get(byName: "a").focusWorkspace())
        updateTrayText()
        #expect(mainMonitorInfo.visibleWorkspace === globalFocus.workspace)
    }
}
