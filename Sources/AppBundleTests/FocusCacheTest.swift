@testable import AppBundle
import Common
import Testing

@MainActor
@Suite(.serializedGlobally)
struct FocusCacheTest {
    init() { setUpWorkspacesForTests() }

    @Test func testFailedFocusSyncIsRetriedAfterWindowIsRehomed() {
        updateFocusCache(nil) // Reset the cache state possibly left behind by other tests
        let workspace = Workspace.getOrCreate(byName: name)
        check(workspace.focusWorkspace())
        let window1 = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let window2 = TestWindow.new(id: 2, parent: macosMinimizedWindowsContainer)

        updateFocusCache(window1)
        assertEquals(globalFocus.windowOrNil, window1)

        // Native focus moves to a window that is still parked in macosMinimizedWindowsContainer
        // (macOS deminiaturization is observed before normalizeLayoutReason re-homes the window).
        // The sync can't take the focus yet
        updateFocusCache(window2)
        assertEquals(globalFocus.windowOrNil, window1)

        // Once the window is re-homed, the retried sync must take the focus.
        // A failed sync attempt must not advance the cache, otherwise the retry is skipped
        // as "no change" and the internal focus is stuck on window1
        window2.bind(to: workspace.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        updateFocusCache(window2)
        assertEquals(globalFocus.windowOrNil, window2)
    }

    @Test func testFailedFocusSyncDoesNotSuppressReturnToPreviousWindow() {
        updateFocusCache(nil) // Reset the cache state possibly left behind by other tests
        let workspace = Workspace.getOrCreate(byName: name)
        check(workspace.focusWorkspace())
        let window1 = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let window2 = TestWindow.new(id: 2, parent: macosMinimizedWindowsContainer)
        updateFocusCache(window1)
        check(Workspace.getOrCreate(byName: name + "-empty").focusWorkspace())

        // Native focus visits the parked window2, then returns to window1 before window2 is
        // re-homed. The failed attempt must not leave window1 cached as already synced
        updateFocusCache(window2)
        updateFocusCache(window1)
        assertEquals(globalFocus.windowOrNil, window1)
    }
}
