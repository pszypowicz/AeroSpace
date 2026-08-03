@testable import AppBundle
import Common
import XCTest

@MainActor
final class FocusCacheTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }

    func testFailedFocusSyncIsRetriedAfterWindowIsRehomed() {
        updateFocusCache(nil) // Reset the cache state possibly left behind by other tests
        let workspace = Workspace.get(byName: name)
        check(workspace.focusWorkspace())
        let window1 = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let window2 = TestWindow.new(id: 2, parent: macosMinimizedWindowsContainer)

        updateFocusCache(window1)
        assertEquals(focus.windowOrNil, window1)

        // Native focus moves to a window that is still parked in macosMinimizedWindowsContainer
        // (macOS deminiaturization is observed before normalizeLayoutReason re-homes the window).
        // The sync can't take the focus yet
        updateFocusCache(window2)
        assertEquals(focus.windowOrNil, window1)

        // Once the window is re-homed, the retried sync must take the focus.
        // A failed sync attempt must not advance the cache, otherwise the retry is skipped
        // as "no change" and the internal focus is stuck on window1
        window2.bind(to: workspace.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        updateFocusCache(window2)
        assertEquals(focus.windowOrNil, window2)
    }
}
