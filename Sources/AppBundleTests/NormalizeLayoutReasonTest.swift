@testable import AppBundle
import Common
import Testing

@MainActor
@Suite(.serializedGlobally)
struct NormalizeLayoutReasonTest {
    init() { setUpWorkspacesForTests() }

    @Test func testUnminimizedWindowReturnsToOriginWorkspace() async throws {
        let origin = Workspace.getOrCreate(byName: name + "-origin")
        let other = Workspace.getOrCreate(byName: name + "-other")
        check(origin.focusWorkspace())
        let window = TestWindow.new(id: 1, parent: origin.rootTilingContainer)

        window.isMacosMinimizedForTest = true
        try await normalizeLayoutReason()
        assertTrue(window.parent === macosMinimizedWindowsContainer)
        assertEquals(window.workspaceNameBeforeMinimize, origin.name)

        // Unminimize while a different workspace is focused: the window must return to the
        // workspace it was minimized from, not to the currently focused workspace
        check(other.focusWorkspace())
        window.isMacosMinimizedForTest = false
        try await normalizeLayoutReason()
        assertEquals(window.nodeWorkspace?.name, origin.name)
        assertNil(window.workspaceNameBeforeMinimize)
    }

    @Test func testWindowMinimizedBeforeStartupReturnsToFocusedWorkspace() async throws {
        let startup = Workspace.getOrCreate(byName: name + "-startup")
        let other = Workspace.getOrCreate(byName: name + "-other")
        check(startup.focusWorkspace())
        let window = TestWindow.new(id: 1, parent: startup.rootTilingContainer)

        window.isMacosMinimizedForTest = true
        try await $refreshSessionEvent.withValue(.startup) { try await normalizeLayoutReason() }
        assertTrue(window.parent === macosMinimizedWindowsContainer)

        check(other.focusWorkspace())
        window.isMacosMinimizedForTest = false
        try await normalizeLayoutReason()
        assertEquals(window.nodeWorkspace?.name, other.name)
    }

    @Test func testParkNormalizationKeepsRecordedOriginWorkspace() async throws {
        // macos-native-minimize command flow: the window is bound to the container directly with
        // layoutReason still .standard, and the origin is recorded at the bind site. The follow-up
        // normalization sees nodeWorkspace == nil and must not clobber the record
        let origin = Workspace.getOrCreate(byName: name + "-origin")
        check(origin.focusWorkspace())
        let window = TestWindow.new(id: 1, parent: macosMinimizedWindowsContainer)
        window.workspaceNameBeforeMinimize = origin.name

        window.isMacosMinimizedForTest = true
        try await normalizeLayoutReason()
        assertTrue(window.parent === macosMinimizedWindowsContainer)
        assertEquals(window.workspaceNameBeforeMinimize, origin.name)
    }

    @Test func testSecondMinimizeCommandParkKeepsRecordedOriginWorkspace() {
        // Two macos-native-minimize runs for the same window both read "not minimized" before
        // either one parks the window, so the second park finds the window already parked
        let origin = Workspace.getOrCreate(byName: name + "-origin")
        check(origin.focusWorkspace())
        let window = TestWindow.new(id: 1, parent: origin.rootTilingContainer)

        parkMinimizedWindow(window)
        parkMinimizedWindow(window)
        assertTrue(window.parent === macosMinimizedWindowsContainer)
        assertEquals(window.workspaceNameBeforeMinimize, origin.name)
    }

    @Test func testNewWindowBindingDataUsesLiveWorkspaceAfterGarbageCollection() {
        let origin = Workspace.getOrCreate(byName: name + "-origin")
        let window = TestWindow.new(id: 1, parent: macosMinimizedWindowsContainer)
        // Another session collects the empty, invisible workspace while the caller awaits Accessibility
        Workspace.garbageCollectUnusedWorkspaces()
        #expect(origin.parent == nil)

        let data = unbindAndGetBindingDataForNewWindow(.window, origin, window: window)

        #expect(data.parent.nodeWorkspace?.name == origin.name)
        #expect(data.parent.nodeMonitorInfo != nil, "bound into a detached workspace")
    }
}
