import Common

@MainActor private var lastKnownNativeFocusedWindowId: OpaqueWindowId? = nil

/// The data should flow (from nativeFocused to focused) and
///                      (from nativeFocused to lastKnownNativeFocusedWindowId)
/// Alternative names: takeFocusFromMacOs, syncFocusFromMacOs
@MainActor func updateFocusCache(_ nativeFocused: Window?) {
    if nativeFocused?.parent is MacosPopupWindowsContainer {
        return
    }
    if nativeFocused?.windowId != lastKnownNativeFocusedWindowId {
        // focusWindow fails for windows that are not part of any workspace, e.g. windows that are
        // still parked in macosMinimizedWindowsContainer right after deminiaturization (the native
        // focus change is observed before normalizeLayoutReason re-homes the window). Don't advance
        // the cache on failure, so the sync is retried instead of silently keeping the stale focus
        if nativeFocused?.focusWindow() != false {
            lastKnownNativeFocusedWindowId = nativeFocused?.windowId
        }
    }
    (nativeFocused?.app as? MacApp)?.lastFocusedNativeWindowOpaqueId = nativeFocused?.windowId
}
