import Foundation

/// Which links from outside ask first, and what Always Allow remembers of them.
enum DeepLinkConsentPolicy {
    /// Input always asks: text a page chose is one Return from running wherever it lands.
    static func requiresConsent(_ action: HotKeyAction, input: DeepLinkInput) -> Bool {
        !input.isEmpty || requiresConsent(action)
    }

    /// No source skips the question: a quicklink may have come from a page or by iCloud sync.
    static func asks(_ request: DeepLinkConsentRequest, source: DeepLinkSource, allowed: [String]) -> Bool {
        request.asks && !allowed.contains(grantKey(request.key, from: source))
    }

    /// `|` is never in an encoded row, so no link from outside can spell a quicklink's grant.
    private static let quicklinkGrantPrefix = "quicklink|"

    /// What Always Allow stores: a grant chosen for one source never silences the other.
    static func grantKey(_ key: String, from source: DeepLinkSource) -> String {
        switch source {
        case .outside: key
        case .quicklink: quicklinkGrantPrefix + key
        }
    }

    /// The source a stored grant was chosen for, and the key it covers.
    static func grant(_ stored: String) -> (source: DeepLinkSource, key: String) {
        guard stored.hasPrefix(quicklinkGrantPrefix) else { return (.outside, stored) }
        return (.quicklink, String(stored.dropFirst(quicklinkGrantPrefix.count)))
    }

    /// A quicklink reaching a quicklink could reach itself, and once allowed that never unwinds.
    static func mayRun(_ action: HotKeyAction, from source: DeepLinkSource) -> Bool {
        switch (source, action) {
        case (.quicklink, .quicklink): false
        case (.outside, _), (.quicklink, _): true
        }
    }

    /// The row alone, or the row with the exact input, so a grant never covers other input.
    static func key(entryID: String, input: DeepLinkInput) -> String {
        key(entryID: entryID, percentEncodedQueryItems: input.percentEncodedQueryItems)
    }

    /// The same shape for an extension command, whose input a `DeepLinkInput` can't hold.
    static func key(entryID: String, percentEncodedQueryItems items: [URLQueryItem]) -> String {
        // A snippet's ID is a path and may hold a `?`; encoded, the first `?` is always the split.
        let row = entryID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? entryID
        let query = items.map { "\($0.name)=\($0.value ?? "")" }
        return query.isEmpty ? row : row + "?" + query.joined(separator: "&")
    }

    /// The row and input a remembered key stands for; nil for one this build can't read.
    static func parts(ofKey key: String) -> (entryID: String, input: DeepLinkInput)? {
        let split = key.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        guard let entryID = split.first.flatMap({ String($0).removingPercentEncoding }) else {
            return nil
        }
        var components = URLComponents()
        components.percentEncodedQuery = split.count == 2 ? String(split[1]) : nil
        guard let input = DeepLinkInput(queryItems: components.queryItems ?? []) else { return nil }
        return (entryID, input)
    }

    /// An extension grant as Settings lists it; nil for a built-in row, which `parts(ofKey:)` reads.
    static func extensionGrant(ofKey key: String) -> (entryID: String, details: [String])? {
        let split = key.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        guard let entryID = split.first.flatMap({ String($0).removingPercentEncoding }),
            entryID != DeepLink.searchHost, entryID != DeepLink.windowSizeHost,
            HotKeyAction(entryID: entryID) == nil
        else { return nil }
        var components = URLComponents()
        components.percentEncodedQuery = split.count == 2 ? String(split[1]) : nil
        let items = components.queryItems ?? []
        // The context stays as spelled: it may nest, which `DeepLinkInput` can't hold.
        let labels: [(String, DeepLinkConsentRequest.Part.Label)] = [
            ("arguments", .arguments), ("fallbackText", .text), ("context", .context)
        ]
        let parts = labels.compactMap { name, label in
            items.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 }
                .map { DeepLinkConsentRequest.Part(label: label, value: $0) }
        }
        let runsInBackground = items.contains { $0.name == "launchType" && $0.value == "background" }
        let launch =
            runsInBackground
            ? String(localized: "Runs in the background") : String(localized: "Runs in the foreground")
        // First, since the row is one line and a long input would cut off whatever follows it.
        return (entryID, [launch] + parts.map(\.excerptLine))
    }

    /// Opening a Tinycast screen is harmless; acting outside Tinycast is not.
    static func requiresConsent(_ action: HotKeyAction) -> Bool {
        switch action {
        case .command(let id):
            requiresConsent(id)
        case .togglePalette, .settingsPane:
            false
        case .dictation, .app, .customCommand, .systemAction, .windowCommand, .windowLayout,
            .windowRoom, .customWindowSize, .quicklink, .quickAction, .appleShortcut, .snippet,
            .extensionCommand:
            true
        }
    }

    /// No `default`, so a new command has to be classed before it builds.
    private static func requiresConsent(_ id: CommandID) -> Bool {
        switch id {
        case .fixGrammar, .rewrite, .translate, .summarize, .pasteSequentially, .openCamera,
            .joinNextMeeting, .copyMeetingLink, .openInCalendar, .captureWindowLayout, .openInBrowser,
            .runShellCommand, .switchToPreviousRoom, .tidyCurrentRoom, .quit:
            true
        case .quickAI, .aiChat, .calculatorHistory, .clipboardHistory, .searchEmoji, .searchFiles,
            .searchMenuItems, .switchWindows, .switchWindowsBackwards, .createCustomCommand,
            .searchCustomCommands, .define, .mySchedule, .createEvent, .showNotes, .createNote,
            .searchNotes, .createWindowLayout, .switchRoom, .createRoom, .createQuicklink,
            .searchQuicklinks, .importQuicklinks, .exportQuicklinks, .searchSnippets, .createSnippet,
            .exportSettings, .importSettings, .importFromRaycast, .checkForUpdates, .settings, .about,
            .support:
            false
        }
    }
}
