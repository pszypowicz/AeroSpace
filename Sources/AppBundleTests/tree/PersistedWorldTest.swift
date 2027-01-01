@testable import AppBundle
import Common
import Foundation
import Testing

@MainActor
@Suite(.serializedGlobally)
struct PersistedWorldTest {
    init() { setUpWorkspacesForTests() }

    @Test func testEncodeDecodeRoundTrip() throws {
        Workspace.getOrCreate(byName: name).apply {
            $0.rootTilingContainer.apply {
                TestWindow.new(id: 1, parent: $0)
                TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1).apply {
                    TestWindow.new(id: 2, parent: $0)
                    TestWindow.new(id: 3, parent: $0)
                }
            }
            TestWindow.new(id: 4, parent: $0.floatingWindowsContainer)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let encoded = try encoder.encode(PersistedWorld(isDie: false))
        let decoded = try JSONDecoder().decode(PersistedWorld.self, from: encoded)
        assertEquals(try encoder.encode(decoded), encoded)
    }

    @Test func testRestore() async throws {
        let a = Workspace.getOrCreate(byName: "a").apply {
            $0.rootTilingContainer.apply {
                TestWindow.new(id: 1, parent: $0)
                TilingContainer(parent: $0, adaptiveWeight: 1, .v, .accordion, index: INDEX_BIND_LAST).apply {
                    TestWindow.new(id: 2, parent: $0)
                    TestWindow.new(id: 3, parent: $0)
                }
            }
            TestWindow.new(id: 4, parent: $0.floatingWindowsContainer)
        }
        let b = Workspace.getOrCreate(byName: "b").apply {
            TestWindow.new(id: 5, parent: $0.rootTilingContainer)
        }
        let world = PersistedWorld(isDie: false)
        let expectedA = a.layoutDescription
        let expectedB = b.layoutDescription

        let startup = Workspace.getOrCreate(byName: "startup")
        for window in (a.allLeafWindowsRecursive + b.allLeafWindowsRecursive).sortedBy(\.windowId.rawId) {
            window.bind(to: startup.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        }
        assertEquals(startup.focusWorkspace(), true)

        try await world.restore()
        assertEquals(a.layoutDescription, expectedA)
        assertEquals(b.layoutDescription, expectedB)
    }

    @Test func testRestoreSkipsMissingWindowsAndKeepsUnknownWindows() async throws {
        let a = Workspace.getOrCreate(byName: "a").apply {
            $0.rootTilingContainer.apply {
                TestWindow.new(id: 1, parent: $0)
                TestWindow.new(id: 2, parent: $0)
                TestWindow.new(id: 3, parent: $0)
            }
        }
        let world = PersistedWorld(isDie: false)

        let startup = Workspace.getOrCreate(byName: "startup")
        Window.get(byId: 1).orDie().bind(to: startup.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        Window.get(byId: 2).orDie().unbindFromParent()
        Window.get(byId: 3).orDie().bind(to: startup.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        TestWindow.new(id: 4, parent: startup.rootTilingContainer)
        assertEquals(startup.focusWorkspace(), true)

        try await world.restore()
        assertEquals(a.rootTilingContainer.layoutDescription, .h_tiles([.window(1), .window(3)]))
        assertEquals(startup.rootTilingContainer.layoutDescription, .h_tiles([.window(4)]))
    }

    @Test func testRestoreTilesUnknownWindowOfSavedWorkspace() async throws {
        let a = Workspace.getOrCreate(byName: "a")
        assertEquals(a.focusWorkspace(), true)
        let world = PersistedWorld(isDie: false)
        TestWindow.new(id: 1, parent: a.rootTilingContainer)

        try await world.restore()
        assertEquals(a.rootTilingContainer.layoutDescription, .h_tiles([.window(1)]))
    }

    @Test func testRestoreTilesUnknownWindowOfNestedContainer() async throws {
        let a = Workspace.getOrCreate(byName: "a")
        let b = Workspace.getOrCreate(byName: "b")
        let window = TestWindow.new(id: 1, parent: b.rootTilingContainer)
        let world = PersistedWorld(isDie: false)
        // Window.get(byId:) in tests doesn't see windows under a replaced root, so b has to take window 1 before a is restored
        assertEquals(world.monitors.flatMap(\.workspaces).map(\.name).filter { $0 == "a" || $0 == "b" }, ["b", "a"])

        TilingContainer.newVTiles(parent: a.rootTilingContainer, adaptiveWeight: 1).apply {
            window.bind(to: $0, adaptiveWeight: 1, index: INDEX_BIND_LAST)
            TestWindow.new(id: 2, parent: $0)
        }
        assertEquals(a.focusWorkspace(), true)

        try await world.restore()
        assertEquals(a.rootTilingContainer.layoutDescription, .h_tiles([.window(2)]))
        assertEquals(b.rootTilingContainer.layoutDescription, .h_tiles([.window(1)]))
    }

    @Test func testRestoreKeepsNativeFullscreenWindowParked() async throws {
        let a = Workspace.getOrCreate(byName: "a")
        let tiled = TestWindow.new(id: 1, parent: a.rootTilingContainer)
        let window = TestWindow.new(id: 2, parent: a.rootTilingContainer)
        window.isMacosFullscreenForTest = true
        try await normalizeLayoutReason()
        let world = PersistedWorld(isDie: false)

        try await detectAtStartup(asTiling: [tiled, window])
        try await world.restore()
        try await normalizeLayoutReason()
        assertTrue(window.parent === a.macOsNativeFullscreenWindowsContainer)
        assertEquals(a.rootTilingContainer.layoutDescription, .h_tiles([.window(1)]))
        assertEquals(a.mostRecentWindowRecursive, window)

        window.isMacosFullscreenForTest = false
        try await normalizeLayoutReason()
        assertEquals(a.rootTilingContainer.layoutDescription, .h_tiles([.window(1), .window(2)]))
    }

    @Test func testRestoreKeepsHiddenAppWindowParked() async throws {
        let a = Workspace.getOrCreate(byName: "a")
        let tiled = TestWindow.new(id: 1, parent: a.rootTilingContainer)
        let window = TestWindow.new(id: 2, parent: a.rootTilingContainer)
        parkAsHidden(window)
        let world = PersistedWorld(isDie: false)

        try await detectAtStartup(asTiling: [tiled], asFloating: [window])
        parkAsHidden(window)
        try await world.restore()
        assertTrue(window.parent === a.macOsNativeHiddenAppsWindowsContainer)
        assertEquals(a.rootTilingContainer.layoutDescription, .h_tiles([.window(1)]))

        try await normalizeLayoutReason()
        assertEquals(a.rootTilingContainer.layoutDescription, .h_tiles([.window(1), .window(2)]))
        assertEquals(a.floatingWindows, [])
    }

    @Test func testRestoreKeepsMinimizedWindowParked() async throws {
        let a = Workspace.getOrCreate(byName: "a")
        let tiled = TestWindow.new(id: 1, parent: a.rootTilingContainer)
        let window = TestWindow.new(id: 2, parent: a.rootTilingContainer)
        let world = PersistedWorld(isDie: false)

        window.isMacosMinimizedForTest = true
        try await detectAtStartup(asTiling: [tiled], asFloating: [window])
        try await world.restore()
        try await normalizeLayoutReason()
        assertTrue(window.parent === macosMinimizedWindowsContainer)
        assertEquals(a.rootTilingContainer.layoutDescription, .h_tiles([.window(1)]))

        window.isMacosMinimizedForTest = false
        try await normalizeLayoutReason()
        assertEquals(a.rootTilingContainer.layoutDescription, .h_tiles([.window(1), .window(2)]))
        assertEquals(a.floatingWindows, [])
    }

    @Test func testRestoreKeepsParkedWindowsThatAreSavedAsTilingOrFloating() async throws {
        let a = Workspace.getOrCreate(byName: "a")
        let tiled = TestWindow.new(id: 1, parent: a.rootTilingContainer)
        let savedAsTiling = TestWindow.new(id: 2, parent: a.rootTilingContainer)
        let savedAsFloating = TestWindow.new(id: 3, parent: a.floatingWindowsContainer)
        assertEquals(tiled.focusWindow(), true)
        let world = PersistedWorld(isDie: false)

        savedAsFloating.isMacosFullscreenForTest = true
        try await detectAtStartup(asTiling: [tiled, savedAsFloating], asFloating: [savedAsTiling])
        parkAsHidden(savedAsTiling)
        try await world.restore()
        assertTrue(savedAsTiling.parent === a.macOsNativeHiddenAppsWindowsContainer)
        assertTrue(savedAsFloating.parent === a.macOsNativeFullscreenWindowsContainer)
        assertEquals(a.rootTilingContainer.layoutDescription, .h_tiles([.window(1)]))
        assertEquals(a.floatingWindows, [])
        assertEquals(a.mostRecentWindowRecursive, tiled)

        savedAsFloating.isMacosFullscreenForTest = false
        try await normalizeLayoutReason()
        assertEquals(a.rootTilingContainer.layoutDescription, .h_tiles([.window(1), .window(2)]))
        assertEquals(a.floatingWindows, [savedAsFloating])
    }

    @Test func testRestoreKeepsParkedWindowsThatWereFloating() async throws {
        let a = Workspace.getOrCreate(byName: "a")
        let fullscreen = TestWindow.new(id: 1, parent: a.floatingWindowsContainer)
        let hidden = TestWindow.new(id: 2, parent: a.floatingWindowsContainer)
        fullscreen.isMacosFullscreenForTest = true
        try await normalizeLayoutReason()
        parkAsHidden(hidden)
        let world = PersistedWorld(isDie: false)

        try await detectAtStartup(asTiling: [fullscreen, hidden])
        parkAsHidden(hidden)
        try await world.restore()
        assertTrue(fullscreen.parent === a.macOsNativeFullscreenWindowsContainer)
        assertTrue(hidden.parent === a.macOsNativeHiddenAppsWindowsContainer)

        fullscreen.isMacosFullscreenForTest = false
        try await normalizeLayoutReason()
        assertEquals(a.floatingWindows.toSet(), [fullscreen, hidden])
    }

    @Test func testRestoreTilesWindowWhoseNativeFullscreenEnded() async throws {
        let a = Workspace.getOrCreate(byName: "a")
        let tiled = TestWindow.new(id: 1, parent: a.rootTilingContainer)
        let window = TestWindow.new(id: 2, parent: a.rootTilingContainer)
        window.isMacosFullscreenForTest = true
        try await normalizeLayoutReason()
        assertEquals(tiled.focusWindow(), true)
        let world = PersistedWorld(isDie: false)

        window.isMacosFullscreenForTest = false
        try await detectAtStartup(asTiling: [tiled, window])
        try await world.restore()
        try await normalizeLayoutReason()
        assertEquals(a.rootTilingContainer.layoutDescription, .h_tiles([.window(1), .window(2)]))
        assertEquals(a.floatingWindows, [])
        assertEquals(a.mostRecentWindowRecursive, tiled)
    }

    @Test func testRestoreTilesWindowWhoseAppIsNoLongerHidden() async throws {
        let a = Workspace.getOrCreate(byName: "a")
        let tiled = TestWindow.new(id: 1, parent: a.rootTilingContainer)
        let window = TestWindow.new(id: 2, parent: a.rootTilingContainer)
        parkAsHidden(window)
        assertEquals(window.focusWindow(), true)
        let world = PersistedWorld(isDie: false)

        // The saved kind wins over the detected one
        try await detectAtStartup(asTiling: [tiled], asFloating: [window])
        try await world.restore()
        try await normalizeLayoutReason()
        assertEquals(a.rootTilingContainer.layoutDescription, .h_tiles([.window(1), .window(2)]))
        assertEquals(a.floatingWindows, [])
        assertEquals(a.mostRecentWindowRecursive, window)
    }

    @Test func testRestoreFloatsWindowsThatWereFloatingBeforeTheStateEnded() async throws {
        let a = Workspace.getOrCreate(byName: "a")
        let tiled = TestWindow.new(id: 1, parent: a.rootTilingContainer)
        let fullscreen = TestWindow.new(id: 2, parent: a.floatingWindowsContainer)
        let hidden = TestWindow.new(id: 3, parent: a.floatingWindowsContainer)
        fullscreen.isMacosFullscreenForTest = true
        try await normalizeLayoutReason()
        parkAsHidden(hidden)
        let world = PersistedWorld(isDie: false)

        fullscreen.isMacosFullscreenForTest = false
        try await detectAtStartup(asTiling: [tiled, fullscreen, hidden])
        try await world.restore()
        try await normalizeLayoutReason()
        assertEquals(a.rootTilingContainer.layoutDescription, .h_tiles([.window(1)]))
        assertEquals(a.floatingWindows.toSet(), [fullscreen, hidden])
    }

    @Test func testRestoreTilesWindowWhoseNativeFullscreenEndedIfStartupWorkspaceIsSaved() async throws {
        let startup = Workspace.getOrCreate(byName: "startup")
        let a = Workspace.getOrCreate(byName: "a")
        let tiled = TestWindow.new(id: 1, parent: a.rootTilingContainer)
        let window = TestWindow.new(id: 2, parent: a.macOsNativeFullscreenWindowsContainer)
        let world = PersistedWorld(isDie: false)
        // Window.get(byId:) in tests doesn't see windows under a replaced root, so a has to be restored before startup
        assertEquals(world.monitors.flatMap(\.workspaces).map(\.name).filter { $0 == "a" || $0 == "startup" }, ["a", "startup"])

        let unknown = TestWindow.new(id: 3, parent: startup.rootTilingContainer)
        try await detectAtStartup(asTiling: [tiled, window, unknown])
        try await world.restore()
        try await normalizeLayoutReason()
        assertEquals(a.rootTilingContainer.layoutDescription, .h_tiles([.window(1), .window(2)]))
        assertEquals(startup.rootTilingContainer.layoutDescription, .h_tiles([.window(3)]))
    }

    /// Detects the windows in a single workspace and parks them according to their macOS native state, as the startup session does.
    /// Startup detects windows that are minimized or belong to a hidden app as floating
    private func detectAtStartup(asTiling: [Window], asFloating: [Window] = []) async throws {
        let startup = Workspace.getOrCreate(byName: "startup")
        for window in asTiling + asFloating {
            window.layoutReason = .standard
            let parent: NonLeafTreeNodeObject = asFloating.contains(window) ? startup.floatingWindowsContainer : startup.rootTilingContainer
            window.bind(to: parent, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
        }
        try await normalizeLayoutReason()
        // restore() raises the focused window. Without one, the most recent window comes from the saved world
        assertEquals(Workspace.getOrCreate(byName: "empty").focusWorkspace(), true)
    }

    /// Parks the window as normalizeLayoutReason does. The test app can't be hidden, so the next normalizeLayoutReason ends the state
    private func parkAsHidden(_ window: Window) {
        let workspace = window.nodeWorkspace.orDie()
        window.layoutReason = .macos(prevParentKind: window.windowParentCases.orDie().kind)
        window.bind(to: workspace.macOsNativeHiddenAppsWindowsContainer, adaptiveWeight: WEIGHT_DOESNT_MATTER, index: INDEX_BIND_LAST)
    }
}
