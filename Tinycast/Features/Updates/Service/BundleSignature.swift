import Foundation
import Security

enum BundleSignature {
    /// Listed in a release the current team signs, one release before signing with the new team.
    static let successorTeams: [String] = []

    /// Developer ID from a pinned team only, so a leaked release key plus any paid account fails.
    static func developerID(teams: [String]) -> String? {
        let pinned = Set(teams.filter(isTeamIdentifier)).sorted()
        guard !pinned.isEmpty else { return nil }
        let team = pinned.map { "certificate leaf[subject.OU] = \"\($0)\"" }
            .joined(separator: " or ")
        return """
            anchor apple generic \
            and certificate 1[field.1.2.840.113635.100.6.2.6] exists \
            and certificate leaf[field.1.2.840.113635.100.6.1.13] exists \
            and (\(team))
            """
    }

    static func isTeamIdentifier(_ text: String) -> Bool {
        text.wholeMatch(of: /[A-Z0-9]{10}/) != nil
    }

    /// Returned so the swap at quit can pin the exact bytes that were verified.
    static func trustedHash(of bundleURL: URL, releaseSigned: Bool) -> Data? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &staticCode) == errSecSuccess,
            let staticCode,
            let requirement = releaseSigned ? releaseRequirement : runningRequirement,
            SecStaticCodeCheckValidity(staticCode, flags, requirement) == errSecSuccess
        else { return nil }
        return signingInformation(of: staticCode)?[kSecCodeInfoUnique as String] as? Data
    }

    /// An unsealed bundle can claim any identity, and a nested helper is where one hides.
    private static let flags = SecCSFlags(
        rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)

    private static func compiled(_ text: String) -> SecRequirement? {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess
        else { return nil }
        return requirement
    }

    /// The running copy's own team, so a release key alone never moves a build to a new team.
    private static var releaseRequirement: SecRequirement? {
        let information = runningCode.flatMap(signingInformation)
        let running = information?[kSecCodeInfoTeamIdentifier as String] as? String
        return developerID(teams: successorTeams + [running].compactMap(\.self)).flatMap(compiled)
    }

    /// The running copy's own requirement, never a pinned one, so a renewed certificate matches.
    private static var runningRequirement: SecRequirement? {
        var requirement: SecRequirement?
        guard let staticCode = runningCode,
            SecCodeCopyDesignatedRequirement(staticCode, [], &requirement) == errSecSuccess
        else { return nil }
        return requirement
    }

    private static var runningCode: SecStaticCode? {
        var code: SecCode?
        var staticCode: SecStaticCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
            SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess
        else { return nil }
        return staticCode
    }

    private static func signingInformation(of staticCode: SecStaticCode) -> [String: Any]? {
        var information: CFDictionary?
        let options = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, options, &information) == errSecSuccess
        else { return nil }
        return information as? [String: Any]
    }
}
