@testable import AppBundle
import AppKit
import Common
import Testing

@MainActor
@Suite(.serializedGlobally)
struct FloatingFullscreenTest {
    init() { setUpWorkspacesForTests() }

    private let floatingFrame = Rect(topLeftX: 100, topLeftY: 100, width: 400, height: 300)

    @Test func testFloatingFullscreen_staysFullscreenWhileFocused() async throws {
        let workspace = Workspace.getOrCreate(byName: name)
        let window = TestWindow.new(id: 1, parent: workspace.floatingWindowsContainer, rect: floatingFrame)
        assertTrue(window.focusWindow())

        _ = await parseCommand("fullscreen").cmdOrDie.run(.defaultEnv, .emptyStdin)
        try await workspace.layoutWorkspace()
        try await workspace.layoutWorkspace()

        assertTrue(window.isFullscreen)
        assertEquals(frame(try await window.getAxRect(.nonCancellable)), frame(workspace.workspaceMonitorInfo.visibleRectPaddedByOuterGaps))
    }

    @Test func testFloatingFullscreen_toggleOffRestoresFrame() async throws {
        let workspace = Workspace.getOrCreate(byName: name)
        let window = TestWindow.new(id: 1, parent: workspace.floatingWindowsContainer, rect: floatingFrame)
        assertTrue(window.focusWindow())
        _ = await parseCommand("fullscreen").cmdOrDie.run(.defaultEnv, .emptyStdin)
        try await workspace.layoutWorkspace()
        assertEquals(frame(try await window.getAxRect(.nonCancellable)), frame(workspace.workspaceMonitorInfo.visibleRectPaddedByOuterGaps))

        _ = await parseCommand("fullscreen").cmdOrDie.run(.defaultEnv, .emptyStdin)
        try await workspace.layoutWorkspace()

        assertFalse(window.isFullscreen)
        assertEquals(frame(try await window.getAxRect(.nonCancellable)), frame(floatingFrame))
        assertEquals(window.lastFloatingSize, floatingFrame.size)
    }

    /// Like tiled fullscreen, floating fullscreen ends when another window becomes the most recent
    @Test func testFloatingFullscreen_endsWhenAnotherWindowTakesFocus() async throws {
        let workspace = Workspace.getOrCreate(byName: name)
        let tiled = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let window = TestWindow.new(id: 2, parent: workspace.floatingWindowsContainer, rect: floatingFrame)
        assertTrue(window.focusWindow())
        _ = await parseCommand("fullscreen").cmdOrDie.run(.defaultEnv, .emptyStdin)
        try await workspace.layoutWorkspace()
        assertEquals(frame(try await window.getAxRect(.nonCancellable)), frame(workspace.workspaceMonitorInfo.visibleRectPaddedByOuterGaps))

        assertTrue(tiled.focusWindow())
        try await workspace.layoutWorkspace()

        assertFalse(window.isFullscreen)
        assertEquals(frame(try await window.getAxRect(.nonCancellable)), frame(floatingFrame))
    }

    /// A floating window stays fullscreen when a window of a hidden app is bound into its workspace
    @Test func testFloatingFullscreen_staysFullscreenWhenOtherAppsAreHidden() async throws {
        let workspace = Workspace.getOrCreate(byName: name)
        let window = TestWindow.new(id: 1, parent: workspace.floatingWindowsContainer, rect: floatingFrame)
        assertTrue(window.focusWindow())
        _ = await parseCommand("fullscreen").cmdOrDie.run(.defaultEnv, .emptyStdin)
        try await workspace.layoutWorkspace()

        TestWindow.new(id: 2, parent: workspace.macOsNativeHiddenAppsWindowsContainer, adaptiveWeight: WEIGHT_DOESNT_MATTER)
        try await workspace.layoutWorkspace()

        assertTrue(window.isFullscreen)
        assertEquals(frame(try await window.getAxRect(.nonCancellable)), frame(workspace.workspaceMonitorInfo.visibleRectPaddedByOuterGaps))
    }

    /// A floating window stays fullscreen when another window of its workspace goes macOS native fullscreen
    @Test func testFloatingFullscreen_staysFullscreenWhenAnotherWindowIsMacosFullscreen() async throws {
        let workspace = Workspace.getOrCreate(byName: name)
        let window = TestWindow.new(id: 1, parent: workspace.floatingWindowsContainer, rect: floatingFrame)
        assertTrue(window.focusWindow())
        _ = await parseCommand("fullscreen").cmdOrDie.run(.defaultEnv, .emptyStdin)
        try await workspace.layoutWorkspace()

        TestWindow.new(id: 2, parent: workspace.macOsNativeFullscreenWindowsContainer, adaptiveWeight: WEIGHT_DOESNT_MATTER)
        try await workspace.layoutWorkspace()

        assertTrue(window.isFullscreen)
        assertEquals(frame(try await window.getAxRect(.nonCancellable)), frame(workspace.workspaceMonitorInfo.visibleRectPaddedByOuterGaps))
    }

    /// After endFloatingFullscreenForMouse, layout keeps the frame that the mouse gave the window
    @Test func testFloatingFullscreen_mouseEndsFullscreenAtItsFrame() async throws {
        let workspace = Workspace.getOrCreate(byName: name)
        let window = TestWindow.new(id: 1, parent: workspace.floatingWindowsContainer, rect: floatingFrame)
        assertTrue(window.focusWindow())
        _ = await parseCommand("fullscreen").cmdOrDie.run(.defaultEnv, .emptyStdin)
        try await workspace.layoutWorkspace()

        let mouseFrame = Rect(topLeftX: 200, topLeftY: 150, width: 800, height: 600)
        window.setAxFrame(mouseFrame.topLeftCorner, mouseFrame.size)
        window.endFloatingFullscreenForMouse()
        try await workspace.layoutWorkspace()

        assertFalse(window.isFullscreen)
        assertEquals(frame(try await window.getAxRect(.nonCancellable)), frame(mouseFrame))
    }

    /// A layout pass leaves alone a window that another session moves to another workspace while the pass awaits
    /// window frames
    @Test func testFloatingFullscreen_layoutSkipsWindowMovedAwayDuringIt() async throws {
        let workspace = Workspace.getOrCreate(byName: name)
        TestWindow.new(id: 1, parent: workspace.rootTilingContainer) // Keeps the workspace from being garbage collected
        let window = TestWindow.new(id: 2, parent: workspace.floatingWindowsContainer, rect: floatingFrame)
        assertTrue(window.focusWindow())
        _ = await parseCommand("fullscreen").cmdOrDie.run(.defaultEnv, .emptyStdin)
        try await workspace.layoutWorkspace()
        let fullscreenFrame = frame(workspace.workspaceMonitorInfo.visibleRectPaddedByOuterGaps)

        window.onNextGetAxRect = {
            _ = await parseCommand("move-node-to-workspace --focus-follows-window b").cmdOrDie.run(.defaultEnv, .emptyStdin)
        }
        try await workspace.layoutWorkspace()

        assertEquals(window.nodeWorkspace?.name, "b")
        assertTrue(window.isFullscreen)
        assertEquals(frame(try await window.getAxRect(.nonCancellable)), fullscreenFrame)
    }

    @Test func testProportionalTopLeft_sameMonitorKeepsPosition() {
        let monitor = Rect(topLeftX: 0, topLeftY: 0, width: 1920, height: 1080)

        let topLeft = proportionalTopLeft(Point(x: 100, y: 100), size: floatingFrame.size, from: monitor, to: monitor)

        assertEquals([topLeft.x, topLeft.y], [100, 100])
    }

    /// A window maximized on one monitor and restored on another keeps its relative position
    @Test func testProportionalTopLeft_otherMonitorKeepsRelativePosition() {
        let from = Rect(topLeftX: 0, topLeftY: 0, width: 1920, height: 1080)
        let to = Rect(topLeftX: 1920, topLeftY: 0, width: 2560, height: 1440)

        let topLeft = proportionalTopLeft(Point(x: 480, y: 270), size: floatingFrame.size, from: from, to: to)

        assertEquals([topLeft.x, topLeft.y], [2560, 360])
    }

    @Test func testProportionalTopLeft_keepsFrameInsideTargetMonitor() {
        let from = Rect(topLeftX: 0, topLeftY: 0, width: 1920, height: 1080)
        let to = Rect(topLeftX: 1920, topLeftY: 0, width: 1280, height: 720)

        let topLeft = proportionalTopLeft(Point(x: 1800, y: 1000), size: floatingFrame.size, from: from, to: to)

        assertEquals([topLeft.x, topLeft.y], [1920 + 1280 - 400, 720 - 300])
    }

    private func frame(_ rect: Rect?) -> [CGFloat]? {
        rect.map { [$0.topLeftX, $0.topLeftY, $0.width, $0.height] }
    }
}
