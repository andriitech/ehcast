import Foundation

/// The path travels as an Apple-event parameter, so no file name can ever become script source.
enum FinderInfoScript {
    static let source = """
        on showInfo(posixPath)
            set infoItem to POSIX file posixPath as alias
            tell application "Finder"
                activate
                open information window of infoItem
            end tell
        end showInfo
        """

    /// AppleScript folds identifiers to lower case, and a subroutine event must name the folded form.
    static let handlerName = "showinfo"

    /// Runs `handlerName` in `source` with `argument`; nil when compiling or running fails.
    static func call(_ source: String, with argument: String) -> NSAppleEventDescriptor? {
        guard let script = NSAppleScript(source: source) else { return nil }
        var errorInfo: NSDictionary?
        let result = script.executeAppleEvent(invocation(with: argument), error: &errorInfo)
        return errorInfo == nil ? result : nil
    }

    static func invocation(with argument: String) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(
            eventClass: appleScriptSuite, eventID: subroutineEvent, targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(NSAppleEventDescriptor(string: handlerName), forKeyword: subroutineName)
        let arguments = NSAppleEventDescriptor.list()
        arguments.insert(NSAppleEventDescriptor(string: argument), at: 1)
        event.setParam(arguments, forKeyword: keyDirectObject)
        return event
    }

    // OpenScripting's 'ascr', 'psbr' and 'snam', spelled out so Carbon stays out of this file.
    private static let appleScriptSuite: AEEventClass = 0x6173_6372
    private static let subroutineEvent: AEEventID = 0x7073_6272
    private static let subroutineName: AEKeyword = 0x736E_616D
}
