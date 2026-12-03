// Adapted from Rooms (MIT): https://github.com/saragordic/rooms/blob/main/LICENSE
import AppKit
// `@preconcurrency` downgrades AX diagnostics: `kAX…` are mutable C globals, but constant.
@preconcurrency import ApplicationServices

/// Reads every window a room can hold, once: minimized ones and hidden apps' windows included.
/// The walk is nonisolated: entering a room sweeps off main; quitting sweeps on main to finish.
enum RoomWindowSweep {
    /// A sweep walks every app, so one hung process must not cost the full messaging timeout.
    private static let sweepTimeout: Float = 0.2
    /// Anything smaller is a palette or a strip, never a room's window.
    private static let smallest = CGSize(width: 100, height: 60)
    /// Layer 0 is the normal window band; above it sit the menu bar, the Dock and overlays.
    private static let normalLayer = 0

    /// Not `Sendable`: an off-main sweep hands its live handles over once, `sending`.
    struct Snapshot {
        var screens: [WindowLayoutScreen]
        /// `handle` is the index into this array, and the key into `elements`.
        var windows: [RoomLiveWindow]
        var elements: [Int: WindowInventory.Element]

        func window(_ handle: Int) -> RoomLiveWindow? {
            windows.indices.contains(handle) ? windows[handle] : nil
        }

        /// The display a room lands on; the first one when that display is gone.
        func screen(uuid: String?) -> WindowLayoutScreen? {
            let uuid = uuid?.lowercased()
            return screens.first { $0.display.uuid == uuid } ?? screens.first
        }
    }

    /// Synchronous on main, for a caller that must finish before it returns, such as quitting.
    @MainActor
    static func snapshot() -> Snapshot {
        walk(WindowInventory.candidates(), screens: layoutScreens())
    }

    /// The same read with the walk off main: every AX read blocks on another app's IPC.
    @MainActor
    static func snapshotOffMain() async -> Snapshot {
        await walkOffMain(WindowInventory.candidates(), screens: layoutScreens())
    }

    @MainActor
    private static func layoutScreens() -> [WindowLayoutScreen] {
        AXScreens.layoutScreens(geometry: AXGeometry(screens: NSScreen.screens))
    }

    @concurrent
    private static func walkOffMain(
        _ apps: [NSRunningApplication], screens: [WindowLayoutScreen]
    ) async -> sending Snapshot {
        walk(apps, screens: screens)
    }

    /// Never stops early on cancellation: a partial desk would plan, park and hide the wrong set.
    static func walk(_ apps: [NSRunningApplication], screens: [WindowLayoutScreen]) -> Snapshot {
        Signposts.interval("RoomWindowSweep.walk") {
            let ranks = frontRanks()
            var windows: [RoomLiveWindow] = []
            var elements: [Int: WindowInventory.Element] = [:]
            for app in apps {
                guard let bundleID = app.bundleIdentifier else { continue }
                let application = AXUIElementCreateApplication(app.processIdentifier)
                AXUIElementSetMessagingTimeout(application, sweepTimeout)
                for window in reportedWindows(of: application, app: app) {
                    AXUIElementSetMessagingTimeout(window, sweepTimeout)
                    let minimized = bool(window, kAXMinimizedAttribute) == true
                    guard isRoomWindow(window, of: app, minimized: minimized),
                        let frame = Self.frame(of: window),
                        frame.width >= smallest.width, frame.height >= smallest.height
                    else { continue }
                    let handle = windows.count
                    let windowID = Self.windowID(of: window)
                    windows.append(
                        RoomLiveWindow(
                            handle: handle, bundleID: bundleID,
                            appName: app.localizedName ?? bundleID,
                            title: string(window, kAXTitleAttribute) ?? "",
                            windowID: windowID, frame: frame, isMinimized: minimized,
                            isAppHidden: app.isHidden,
                            frontRank: windowID.flatMap { ranks[$0] } ?? .max,
                            appURL: app.bundleURL))
                    elements[handle] = WindowInventory.Element(
                        bundleID: bundleID, app: app, application: application, window: window)
                }
            }
            return Snapshot(screens: screens, windows: windows, elements: elements)
        }
    }

    /// A web-based app can list no windows until asked through accessibility; ask, then stop.
    private static func reportedWindows(
        of application: AXUIElement, app: NSRunningApplication
    ) -> [AXUIElement] {
        let windows = Self.windows(in: application)
        guard windows.isEmpty, !app.isHidden else { return windows }
        setManualAccessibility(true, application: application)
        defer { setManualAccessibility(false, application: application) }
        return Self.windows(in: application)
    }

    /// A hidden or minimized app's windows read as dialogs for a while; a real one can minimize.
    private static func isRoomWindow(
        _ window: AXUIElement, of app: NSRunningApplication, minimized: Bool
    ) -> Bool {
        guard bool(window, "AXFullScreen") != true else { return false }
        let subrole = string(window, kAXSubroleAttribute)
        if subrole == (kAXStandardWindowSubrole as String) { return true }
        guard subrole == (kAXDialogSubrole as String) else { return false }
        return app.isHidden || minimized || hasElement(window, kAXMinimizeButtonAttribute)
    }

    /// Front-to-back by window number. Titles are never read, so no Screen Recording grant.
    private static func frontRanks() -> [UInt32: Int] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let listing = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]]
        else { return [:] }
        var ranks: [UInt32: Int] = [:]
        for window in listing where window[kCGWindowLayer as String] as? Int == normalLayer {
            guard let number = window[kCGWindowNumber as String] as? UInt32 else { continue }
            ranks[number] = ranks.count
        }
        return ranks
    }

    // MARK: - AX (`AXWindowAccess` is main-actor; these mirror its reads for the walk)

    private static func windows(in application: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &value)
                == .success,
            let windows = value as? [AXUIElement]
        else { return [] }
        return windows
    }

    private static func setManualAccessibility(_ enabled: Bool, application: AXUIElement) {
        AXUIElementSetAttributeValue(
            application, "AXManualAccessibility" as CFString,
            enabled ? kCFBooleanTrue : kCFBooleanFalse)
    }

    private static func frame(of window: AXUIElement) -> CGRect? {
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard let position = axValue(window, kAXPositionAttribute, type: .cgPoint),
            AXValueGetValue(position, .cgPoint, &origin),
            let extent = axValue(window, kAXSizeAttribute, type: .cgSize),
            AXValueGetValue(extent, .cgSize, &size)
        else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private static func axValue(
        _ element: AXUIElement, _ attribute: String, type: AXValueType
    ) -> AXValue? {
        var value: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
            let value, CFGetTypeID(value) == AXValueGetTypeID()
        else { return nil }
        // Type checked by CFGetTypeID above; `as?` on a CF type is a compile error.
        let axValue = unsafeDowncast(value, to: AXValue.self)
        return AXValueGetType(axValue) == type ? axValue : nil
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success
        else { return nil }
        return value as? String
    }

    private static func bool(_ element: AXUIElement, _ attribute: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success
        else { return nil }
        return value as? Bool
    }

    private static func hasElement(_ element: AXUIElement, _ attribute: String) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
            let value
        else { return false }
        return CFGetTypeID(value) == AXUIElementGetTypeID()
    }

    /// The window server's number, as `AXWindowAccess.windowID(of:)` reads it. See window-rooms.md.
    private static func windowID(of window: AXUIElement) -> UInt32? {
        guard let copyWindowID else { return nil }
        var id: CGWindowID = 0
        return copyWindowID(window, &id) == .success && id != 0 ? id : nil
    }

    private typealias CopyWindowID =
        @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError

    /// Private, so resolved at run time: a macOS without it parks nothing, never a crash.
    private static let copyWindowID: CopyWindowID? = {
        guard let symbol = dlsym(dlopen(nil, RTLD_NOW), "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(symbol, to: CopyWindowID.self)
    }()
}
