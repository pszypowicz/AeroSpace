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
        // focus change is observed before normalizeLayoutReason re-homes the window). Forget the
        // cached id on failure, so the sync is retried, and a native focus that returns to the
        // previously synced window is not mistaken for "no change"
        lastKnownNativeFocusedWindowId = nativeFocused?.focusWindow() != false ? nativeFocused?.windowId : nil
    }
    (nativeFocused?.app as? MacApp)?.lastFocusedNativeWindowOpaqueId = nativeFocused?.windowId
}
