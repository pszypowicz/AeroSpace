@testable import AppBundle
import Common
import XCTest

@MainActor
final class NormalizeLayoutReasonTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }

    func testUnminimizedWindowReturnsToOriginWorkspace() async throws {
        let origin = Workspace.get(byName: name + "-origin")
        let other = Workspace.get(byName: name + "-other")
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

    func testParkNormalizationKeepsRecordedOriginWorkspace() async throws {
        // macos-native-minimize command flow: the window is bound to the container directly with
        // layoutReason still .standard, and the origin is recorded at the bind site. The follow-up
        // normalization sees nodeWorkspace == nil and must not clobber the record
        let origin = Workspace.get(byName: name + "-origin")
        check(origin.focusWorkspace())
        let window = TestWindow.new(id: 1, parent: macosMinimizedWindowsContainer)
        window.workspaceNameBeforeMinimize = origin.name

        window.isMacosMinimizedForTest = true
        try await normalizeLayoutReason()
        assertTrue(window.parent === macosMinimizedWindowsContainer)
        assertEquals(window.workspaceNameBeforeMinimize, origin.name)
    }
}
