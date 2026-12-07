import AppKit
// `@preconcurrency` downgrades AX diagnostics: the attribute keys are constant C globals.
@preconcurrency import ApplicationServices

/// The text caret on screen, as a zero-width line box in AppKit global coordinates.
enum CaretLocator {
    /// Asked on a keystroke, so a slow app costs a missing list, never a visible stall.
    private static let timeout: Float = 0.1

    /// What to ask a text element for: the character before the caret, or the caret itself.
    struct Probe: Equatable {
        let range: NSRange
        let afterCharacter: Bool
    }

    /// Our own editors answer in process: their storage is authoritative and needs no grant.
    @MainActor
    static func caretRect(in editor: NSTextView) -> CGRect? {
        guard editor.window != nil else { return nil }
        let insertion = NSMaxRange(editor.selectedRange())
        let rect = editor.firstRect(
            forCharacterRange: NSRange(location: insertion, length: 0), actualRange: nil)
        return caret(from: rect, afterCharacter: false)
    }

    /// Another app's caret; the caller drops the answer if its trigger moved while this ran.
    @concurrent
    static func caretRect(pid: pid_t) async -> CGRect? {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, timeout)
        let rect = measured { axCaret(in: application) } enablingRendererTree: {
            AXUIElementSetAttributeValue(
                application, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
        guard let rect else { return nil }
        return appKitRect(fromAX: rect, primaryHeight: CGDisplayBounds(CGMainDisplayID()).height)
    }

    /// Chromium builds its tree only once asked and keeps it, so ask only when no caret comes back.
    static func measured<Caret>(
        _ measure: () -> Caret?, enablingRendererTree enable: () -> Void
    ) -> Caret? {
        if let caret = measure() { return caret }
        enable()
        return measure()
    }

    /// Accessibility measures from the primary display's top-left, AppKit from its bottom-left.
    static func appKitRect(fromAX rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// An empty range often answers a zero rect, so the character before the caret is measured.
    static func probe(forSelection selection: CFRange) -> Probe? {
        guard selection.location >= 0, selection.length >= 0 else { return nil }
        let insertion = selection.location + selection.length
        guard insertion > 0 else {
            return Probe(range: NSRange(location: 0, length: 0), afterCharacter: false)
        }
        return Probe(range: NSRange(location: insertion - 1, length: 1), afterCharacter: true)
    }

    /// A surface that cannot measure answers a zero rect or the origin; either would be a guess.
    static func caret(from rect: CGRect, afterCharacter: Bool) -> CGRect? {
        guard !rect.isNull, !rect.isInfinite,
            [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite)
        else { return nil }
        let rect = rect.standardized
        guard rect.height > 0, rect.origin != .zero else { return nil }
        return CGRect(
            x: afterCharacter ? rect.maxX : rect.minX, y: rect.minY, width: 0, height: rect.height)
    }

    private static func axCaret(in application: AXUIElement) -> CGRect? {
        guard let focused = copy(kAXFocusedUIElementAttribute, of: application),
            CFGetTypeID(focused) == AXUIElementGetTypeID()
        else { return nil }
        let element = unsafeDowncast(focused, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(element, timeout)
        guard !isSecure(element) else { return nil }
        if let selection = selectedMarkerRange(of: element) {
            return rendererCaret(in: element, selection: selection)
        }
        return nativeCaret(in: element)
    }

    private static func isSecure(_ element: AXUIElement) -> Bool {
        copy(kAXSubroleAttribute, of: element) as? String == kAXSecureTextFieldSubrole
    }

    private static func selectedMarkerRange(of element: AXUIElement) -> AXTextMarkerRange? {
        guard let range = copy(kAXSelectedTextMarkerRangeAttribute, of: element),
            CFGetTypeID(range) == AXTextMarkerRangeGetTypeID()
        else { return nil }
        return unsafeDowncast(range, to: AXTextMarkerRange.self)
    }

    private static func nativeCaret(in element: AXUIElement) -> CGRect? {
        guard let value = copy(kAXSelectedTextRangeAttribute, of: element),
            CFGetTypeID(value) == AXValueGetTypeID()
        else { return nil }
        var selection = CFRange()
        guard AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cfRange, &selection),
            let probe = probe(forSelection: selection)
        else { return nil }
        var range = CFRange(location: probe.range.location, length: probe.range.length)
        guard let parameter = AXValueCreate(.cfRange, &range),
            let rect = bounds(kAXBoundsForRangeParameterizedAttribute, of: element, for: parameter)
        else { return nil }
        return caret(from: rect, afterCharacter: probe.afterCharacter)
    }

    /// Rule 1 of snippet delivery: a renderer is read through its markers, never its `AXValue`.
    private static func rendererCaret(
        in element: AXUIElement, selection: AXTextMarkerRange
    ) -> CGRect? {
        let end = AXTextMarkerRangeCopyEndMarker(selection)
        if let previous = marker(before: end, in: element),
            let rect = markerBounds(from: previous, to: end, in: element),
            let caret = caret(from: rect, afterCharacter: true)
        {
            return caret
        }
        return markerBounds(from: end, to: end, in: element)
            .flatMap { caret(from: $0, afterCharacter: false) }
    }

    private static func marker(before marker: AXTextMarker, in element: AXUIElement) -> AXTextMarker? {
        guard
            let previous = parameterized(
                kAXPreviousTextMarkerForTextMarkerParameterizedAttribute, of: element, for: marker),
            CFGetTypeID(previous) == AXTextMarkerGetTypeID()
        else { return nil }
        return unsafeDowncast(previous, to: AXTextMarker.self)
    }

    private static func markerBounds(
        from start: AXTextMarker, to end: AXTextMarker, in element: AXUIElement
    ) -> CGRect? {
        bounds(
            kAXBoundsForTextMarkerRangeParameterizedAttribute, of: element,
            for: AXTextMarkerRangeCreate(nil, start, end))
    }

    private static func bounds(
        _ attribute: String, of element: AXUIElement, for parameter: CFTypeRef
    ) -> CGRect? {
        guard let value = parameterized(attribute, of: element, for: parameter),
            CFGetTypeID(value) == AXValueGetTypeID()
        else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(unsafeDowncast(value, to: AXValue.self), .cgRect, &rect) else { return nil }
        return rect
    }

    private static func copy(_ attribute: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success
        else { return nil }
        return value
    }

    private static func parameterized(
        _ attribute: String, of element: AXUIElement, for parameter: CFTypeRef
    ) -> CFTypeRef? {
        var value: CFTypeRef?
        guard
            AXUIElementCopyParameterizedAttributeValue(
                element, attribute as CFString, parameter, &value) == .success
        else { return nil }
        return value
    }
}
