import AppKit
// `@preconcurrency` downgrades AX diagnostics: `kAX…` are mutable C globals, but constant.
@preconcurrency import ApplicationServices

/// Reads every switchable window over AX, once, off main: each read blocks on another app's IPC.
enum WindowSwitchSweep {
    /// A sweep walks every app, so one hung process must not cost the full messaging timeout.
    private static let sweepTimeout: Float = 0.2

    /// Live AX handles for one window. Not `Sendable`: the sweep hands them over once, `sending`.
    struct Element {
        let app: NSRunningApplication
        let application: AXUIElement
        let window: AXUIElement
    }

    struct Snapshot {
        var entries: [WindowSwitchEntry]
        var elements: [Int: Element]
    }

    /// `apps` and `ranks` are cheap reads the caller makes on main; only the AX walk runs here.
    @concurrent
    static func snapshot(
        of apps: [NSRunningApplication], ranks: [pid_t: Int]
    ) async -> sending Snapshot {
        Signposts.interval("WindowSwitchSweep.snapshot") { sweep(apps, ranks: ranks) }
    }

    private static func sweep(_ apps: [NSRunningApplication], ranks: [pid_t: Int]) -> Snapshot {
        var entries: [WindowSwitchEntry] = []
        var elements: [Int: Element] = [:]

        for app in apps {
            // A palette hidden mid-sweep wants no rows, so the apps not yet visited are skipped.
            guard !Task.isCancelled else { break }
            guard let bundleID = app.bundleIdentifier else { continue }
            let pid = app.processIdentifier
            let application = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(application, sweepTimeout)
            let iconURL = app.bundleURL
            let iconStamp = iconURL.map(FileIconStamp.value(for:)) ?? 0
            for window in windows(in: application) {
                AXUIElementSetMessagingTimeout(window, sweepTimeout)
                let minimized = bool(window, kAXMinimizedAttribute) == true
                guard isSwitchable(window, minimized: minimized) else { continue }
                let handle = entries.count
                entries.append(
                    WindowSwitchEntry(
                        handle: handle, appName: app.localizedName ?? bundleID,
                        bundleID: bundleID, iconURL: iconURL, iconStamp: iconStamp,
                        title: string(window, kAXTitleAttribute) ?? "",
                        isMinimized: minimized, appRank: ranks[pid] ?? .max))
                elements[handle] = Element(app: app, application: application, window: window)
            }
        }
        return Snapshot(entries: entries, elements: elements)
    }

    /// Looser than the layout inventory's rule: a minimized window is exactly what a switcher is
    /// for, and a window on another Space reports no frame until it is raised.
    private static func isSwitchable(_ window: AXUIElement, minimized: Bool) -> Bool {
        WindowSwitchPolicy.isSwitchable(
            isStandardWindow: string(window, kAXSubroleAttribute)
                == (kAXStandardWindowSubrole as String),
            isMinimized: minimized,
            canMinimize: hasElement(window, kAXMinimizeButtonAttribute))
    }

    // MARK: - Reads (`AXWindowAccess` is main-actor; every write still goes through it)

    private static func windows(in application: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &value)
                == .success,
            let windows = value as? [AXUIElement]
        else { return [] }
        return windows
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
}
