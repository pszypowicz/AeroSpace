@testable import AppBundle
import Common
import XCTest

@MainActor
final class EnableNormalizationCommandTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }

    func testOverride_on_takesPrecedenceOverGlobalOff() {
        config.enableNormalizationBspShape = false
        let workspace = Workspace.get(byName: name)
        workspace.normalizationOverride[.bspShape] = true

        XCTAssertTrue(workspace.isNormalizationEnabled(.bspShape))
    }

    func testOverride_off_takesPrecedenceOverGlobalOn() {
        config.enableNormalizationBspShape = true
        let workspace = Workspace.get(byName: name)
        workspace.normalizationOverride[.bspShape] = false

        XCTAssertFalse(workspace.isNormalizationEnabled(.bspShape))
    }

    func testOverride_isPerWorkspace() {
        config.enableNormalizationBspShape = false
        let a = Workspace.get(byName: "ws-A-\(name)")
        let b = Workspace.get(byName: "ws-B-\(name)")
        a.normalizationOverride[.bspShape] = true

        XCTAssertTrue(a.isNormalizationEnabled(.bspShape))
        XCTAssertFalse(b.isNormalizationEnabled(.bspShape))
    }

    func testOverride_appliedAtRefreshTime() {
        config.enableNormalizationBspShape = false
        let workspace = Workspace.get(byName: name)
        workspace.normalizationOverride[.bspShape] = true
        for id: UInt32 in 1 ... 3 {
            TestWindow.new(id: id, parent: workspace.rootTilingContainer)
        }

        workspace.normalizeContainers()

        // bsp-shape ran on this workspace despite the global flag being off.
        assertEquals(
            workspace.rootTilingContainer.layoutDescription,
            .h_tiles([
                .window(1),
                .v_tiles([.window(2), .window(3)]),
            ]),
        )
    }

    func testCommand_on_setsOverride() async throws {
        let workspace = focusedTestWorkspace()
        let args = EnableNormalizationCmdArgs(rawArgs: [], kind: .bspShape, targetState: .on)
        _ = try await EnableNormalizationCommand(args: args)
            .run(.defaultEnv.copy(\.workspaceName, workspace.name), .emptyStdin)

        XCTAssertEqual(workspace.normalizationOverride[.bspShape], true)
    }

    func testCommand_off_setsOverride() async throws {
        let workspace = focusedTestWorkspace()
        let args = EnableNormalizationCmdArgs(rawArgs: [], kind: .bspShape, targetState: .off)
        _ = try await EnableNormalizationCommand(args: args)
            .run(.defaultEnv.copy(\.workspaceName, workspace.name), .emptyStdin)

        XCTAssertEqual(workspace.normalizationOverride[.bspShape], false)
    }

    func testCommand_toggle_flipsEffectiveValue() async throws {
        config.enableNormalizationBspShape = false
        let workspace = focusedTestWorkspace()
        let args = EnableNormalizationCmdArgs(rawArgs: [], kind: .bspShape, targetState: .toggle)

        _ = try await EnableNormalizationCommand(args: args)
            .run(.defaultEnv.copy(\.workspaceName, workspace.name), .emptyStdin)
        XCTAssertEqual(workspace.normalizationOverride[.bspShape], true)

        _ = try await EnableNormalizationCommand(args: args)
            .run(.defaultEnv.copy(\.workspaceName, workspace.name), .emptyStdin)
        XCTAssertEqual(workspace.normalizationOverride[.bspShape], false)
    }

    func testCommand_reset_clearsOverride() async throws {
        let workspace = focusedTestWorkspace()
        workspace.normalizationOverride[.bspShape] = true
        let args = EnableNormalizationCmdArgs(rawArgs: [], kind: .bspShape, targetState: .reset)

        _ = try await EnableNormalizationCommand(args: args)
            .run(.defaultEnv.copy(\.workspaceName, workspace.name), .emptyStdin)

        XCTAssertNil(workspace.normalizationOverride[.bspShape])
    }

    /// Returns the workspace already focused by `setUpWorkspacesForTests()` so it
    /// is not removed by `garbageCollectUnusedWorkspaces()` between command runs.
    @MainActor
    private func focusedTestWorkspace() -> Workspace {
        focus.workspace
    }
}
