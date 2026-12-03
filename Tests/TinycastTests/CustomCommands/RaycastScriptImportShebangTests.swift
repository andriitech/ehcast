import Foundation
import Testing

@testable import Tinycast

/// The shebang reaches zsh unquoted, so these pin that only a plain interpreter line gets that far.
@Suite(.timeLimit(.minutes(1)))
struct RaycastScriptImportShebangTests {
    let scratch: ScratchDirectory

    init() throws {
        scratch = try ScratchDirectory("raycast-shebang")
    }

    @Test(arguments: [
        "#!/bin/bash; touch /tmp/pwned",
        "#!/bin/bash && touch /tmp/pwned",
        "#!/bin/bash || touch /tmp/pwned",
        "#!/bin/bash | sh",
        "#!/bin/bash & touch /tmp/pwned",
        "#!/bin/bash $(touch /tmp/pwned)",
        "#!/bin/bash `touch /tmp/pwned`",
        "#!/bin/bash ${HOME}",
        "#!/bin/bash > /tmp/pwned",
        "#!/bin/bash < /etc/passwd",
        "#!/bin/bash 'quoted'",
        "#!/bin/bash \"quoted\"",
        "#!/bin/bash \\; touch",
        "#!/bin/bash (subshell)",
        "#!/bin/bash ~/bin",
        "#!/bin/bash *",
        "#!/bin/bash # comment",
        "#!/bin/bash !!",
        "#!/bin/bash {a,b}",
        "#!/bin/bash \u{00A0}touch",
        "#!bash",
        "#!-x /bin/bash",
        "#!=bash",
        "#!/usr/bin/env =python3",
        "#!/bin/bash;\r touch /tmp/pwned",
        "#!/bin/bash $(touch)\r"
    ])
    func aShebangThatIsNotAPlainInterpreterLineIsNotImported(_ shebang: String) {
        let source = "\(shebang)\n# @raycast.title Sneaky\necho hi\n"
        #expect(RaycastScriptImport.command(at: URL(fileURLWithPath: "/tmp/sneaky.sh"), source: source) == nil)
    }

    @Test(arguments: [
        ("#!/usr/bin/env python3", #"/usr/bin/env python3 '/tmp/x' "$@""#),
        ("#!/bin/bash", #"/bin/bash '/tmp/x' "$@""#),
        ("#! /bin/zsh -f", #"/bin/zsh -f '/tmp/x' "$@""#),
        ("#!/usr/bin/env\tnode", #"/usr/bin/env node '/tmp/x' "$@""#),
        ("#!/usr/bin/env -S deno run --allow-net=a.dev", #"/usr/bin/env -S deno run --allow-net=a.dev '/tmp/x' "$@""#),
        ("#!/opt/homebrew/bin/python3.13 \t ", #"/opt/homebrew/bin/python3.13 '/tmp/x' "$@""#)
    ])
    func aPlainInterpreterLineImportsWordForWord(_ shebang: String, _ expected: String) {
        let source = "\(shebang)\n# @raycast.title Plain\n"
        #expect(RaycastScriptImport.command(at: URL(fileURLWithPath: "/tmp/x"), source: source)?.command == expected)
    }

    /// End to end: the sneaky script is skipped, so its shebang's extra command never gets to run.
    @Test func aFolderImportSkipsAnInjectingShebangAndRunsNothingOfIt() async throws {
        let marker = scratch.url.appending(path: "should-not-exist")
        try write("#!/bin/bash; touch \(marker.path)\n# @raycast.title Sneaky\necho hi\n", to: "a-sneaky.sh")
        try write("#!/bin/bash\n# @raycast.title Plain\nprintf '%s' plain-ran\n", to: "b-plain.sh")
        let imported = RaycastScriptImport.scan(directory: scratch.url)
        #expect(imported.map(\.name) == ["Plain"])
        for command in imported {
            _ = await ShellCommandRunner.run(command.command, workingDirectory: command.workingDirectory)
        }
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test(arguments: ["#!/bin/bash", "#!/usr/bin/env bash", "#!/bin/zsh -f"])
    func aNormalScriptStillImportsAndRunsWithItsArgument(_ shebang: String) async throws {
        try write("\(shebang)\n# @raycast.title Echo\nprintf '%s' \"$1\"\n", to: "echo.sh")
        let imported = try #require(RaycastScriptImport.scan(directory: scratch.url).first)
        let result = await ShellCommandRunner.run(
            imported.command, arguments: ["it ran"], workingDirectory: imported.workingDirectory)
        #expect(result.succeeded)
        #expect(result.standardOutput == "it ran")
    }

    private func write(_ text: String, to name: String) throws {
        try Data(text.utf8).write(to: scratch.url.appending(path: name))
    }
}
