import AppKit
import Common

protocol AbstractApp: AnyObject, Hashable, AeroAny {
    var pid: Int32 { get }
    var rawAppBundleId: String? { get }

    @MainActor func getFocusedWindow() async throws -> Window?
    var name: String? { get }
    var execPath: String? { get }
    var bundlePath: String? { get }

    /// Smallest size we have empirically seen the app's windows refuse to
    /// shrink below, observed by comparing the layout-pass requested rect to
    /// the actual on-screen rect. `nil` means no refusal observed; the clamp
    /// falls back to `MIN_TILING_WEIGHT`. Process-lifetime only - not
    /// persisted across restarts. Updated by `reconcileWeightsFromAxRects`.
    @MainActor var observedContentMinSize: CGSize? { get set }
}

extension AbstractApp {
    static func == (lhs: Self, rhs: Self) -> Bool {
        if lhs.pid == rhs.pid {
            check(lhs === rhs)
            return true
        } else {
            check(lhs !== rhs)
            return false
        }
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(pid)
    }
}

extension Window {
    var macAppUnsafe: MacApp { app as! MacApp }
}
