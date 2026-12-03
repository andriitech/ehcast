import Foundation

/// Where a link came from: outside Tinycast, or a quicklink whose link is Tinycast's own scheme.
enum DeepLinkSource: Sendable {
    case outside
    case quicklink

    /// How Settings says where an Always Allow applies.
    var grantLabel: String {
        switch self {
        case .outside: String(localized: "From an app or web page")
        case .quicklink: String(localized: "From a quicklink")
        }
    }
}
