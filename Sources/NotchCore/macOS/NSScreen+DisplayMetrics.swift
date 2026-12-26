#if os(macOS)
  import AppKit
  import ColorSync

  extension NSScreen {
    /// `nil` for a screen that is being disconnected and no longer has a display ID.
    var displayMetrics: DisplayMetrics? {
      let key = NSDeviceDescriptionKey("NSScreenNumber")
      guard let id = (deviceDescription[key] as? NSNumber)?.uint32Value else { return nil }
      let stableID: String
      if let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
        let uuidString = CFUUIDCreateString(nil, uuid) as String?,
        !uuidString.isEmpty
      {
        stableID = uuidString
      } else {
        stableID = String(id)
      }
      return DisplayMetrics(
        id: id,
        frame: frame,
        safeAreaTop: safeAreaInsets.top,
        auxiliaryLeftWidth: auxiliaryTopLeftArea?.width ?? 0,
        auxiliaryRightWidth: auxiliaryTopRightArea?.width ?? 0,
        menuBarHeight: frame.maxY - visibleFrame.maxY,
        isBuiltIn: CGDisplayIsBuiltin(id) != 0,
        stableID: stableID,
        name: localizedName
      )
    }
  }
#endif
