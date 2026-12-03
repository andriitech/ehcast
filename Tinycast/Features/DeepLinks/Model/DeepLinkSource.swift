import Foundation

/// Where a link came from: outside Tinycast, or a quicklink whose link is Tinycast's own scheme.
enum DeepLinkSource: Sendable {
    case outside
    case quicklink
}
