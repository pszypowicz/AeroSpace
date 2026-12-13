@testable import AppBundle
import Common
import Testing

/// Flattening moves nodes with `bind`, which raises them in every ancestor's MRU stack.
/// `workspace N` focuses the workspace's most recent window, so these tests check that
/// flattening keeps the recency order of every container it does not remove.
@MainActor
@Suite(.serializedGlobally)
struct FlattenContainersMruTest {
    init() { setUpWorkspacesForTests() }

    /// The root's only child is a container: its children move up into the root
    @Test func testRootFlatten_keepsFloatingWindowMostRecent() {
        config.enableNormalizationFlattenContainers = true
        let workspace = Workspace.getOrCreate(byName: name)
        var closed: TestWindow!
        workspace.rootTilingContainer.apply {
            closed = TestWindow.new(id: 1, parent: $0)
            TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1).apply {
                TestWindow.new(id: 2, parent: $0)
                TestWindow.new(id: 3, parent: $0)
            }
        }
        let floating = TestWindow.new(id: 4, parent: workspace.floatingWindowsContainer)
        closed.closeAxWindow()

        workspace.normalizeContainers()

        assertEquals(workspace.rootTilingContainer.layoutDescription, .v_tiles([.window(2), .window(3)]))
        assertTrue(workspace.mostRecentWindowRecursive === floating)
    }

    @Test func testRootFlatten_keepsTiledMruOrder() {
        config.enableNormalizationFlattenContainers = true
        let workspace = Workspace.getOrCreate(byName: name)
        var closed: TestWindow!
        var mostRecent: TestWindow!
        workspace.rootTilingContainer.apply {
            closed = TestWindow.new(id: 1, parent: $0)
            TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1).apply {
                mostRecent = TestWindow.new(id: 2, parent: $0)
                TestWindow.new(id: 3, parent: $0)
            }
        }
        mostRecent.markAsMostRecentChild()
        closed.closeAxWindow()

        workspace.normalizeContainers()

        assertTrue(workspace.rootTilingContainer.mostRecentChild === mostRecent)
    }

    /// A non-root container with one child is replaced by that child
    @Test func testInnerFlatten_keepsFloatingWindowMostRecent() {
        config.enableNormalizationFlattenContainers = true
        let workspace = Workspace.getOrCreate(byName: name)
        var closed: TestWindow!
        workspace.rootTilingContainer.apply {
            TestWindow.new(id: 1, parent: $0)
            TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1).apply {
                TestWindow.new(id: 2, parent: $0)
                TilingContainer.newHTiles(parent: $0, adaptiveWeight: 1).apply {
                    closed = TestWindow.new(id: 3, parent: $0)
                    TestWindow.new(id: 4, parent: $0)
                }
            }
        }
        let floating = TestWindow.new(id: 5, parent: workspace.floatingWindowsContainer)
        closed.closeAxWindow()

        workspace.normalizeContainers()

        assertTrue(workspace.mostRecentWindowRecursive === floating)
    }

    @Test func testInnerFlatten_childTakesFlattenedContainersMruPlace() {
        config.enableNormalizationFlattenContainers = true
        let workspace = Workspace.getOrCreate(byName: name)
        var middle: TilingContainer!
        var first: TestWindow!
        var second: TestWindow!
        var closed: TestWindow!
        var survivor: TestWindow!
        workspace.rootTilingContainer.apply {
            TestWindow.new(id: 1, parent: $0)
            middle = TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1).apply {
                first = TestWindow.new(id: 2, parent: $0)
                second = TestWindow.new(id: 3, parent: $0)
                TilingContainer.newHTiles(parent: $0, adaptiveWeight: 1).apply {
                    closed = TestWindow.new(id: 4, parent: $0)
                    survivor = TestWindow.new(id: 5, parent: $0)
                }
            }
        }
        // MRU: middle = [first, second, flattened container]
        second.markAsMostRecentChild()
        first.markAsMostRecentChild()
        closed.closeAxWindow()

        workspace.normalizeContainers()

        assertEquals(middle.children.count, 3)
        assertTrue(Array(middle._mruChildren).elementsEqual([first, second, survivor], by: ===))
    }

    /// 'layout floating' on the focused window leaves its sibling alone in a container,
    /// and flattening that container must not make the sibling the workspace's most recent
    @Test func testFloatingTheFocusedWindow_keepsItMostRecent() async {
        config.enableNormalizationFlattenContainers = true
        let workspace = Workspace.getOrCreate(byName: name)
        var focused: TestWindow!
        workspace.rootTilingContainer.apply {
            TestWindow.new(id: 1, parent: $0)
            TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1).apply {
                focused = TestWindow.new(id: 2, parent: $0)
                TestWindow.new(id: 3, parent: $0)
            }
        }
        assertTrue(focused.focusWindow())

        _ = await parseCommand("layout floating").cmdOrDie.run(.defaultEnv, .emptyStdin)
        workspace.normalizeContainers()

        assertTrue(workspace.mostRecentWindowRecursive === focused)
    }
}
