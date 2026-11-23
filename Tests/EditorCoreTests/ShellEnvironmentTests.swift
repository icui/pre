import Foundation
import Testing
@testable import EditorCore

@Suite struct ShellEnvironmentTests {
    private func makeSpacedDirectory() throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("pre env \(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("dir with spaces", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    private func writeExecutable(_ body: String, named name: String, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try body.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    @Test func parsesNullDelimitedEnvironmentIgnoringStartupNoise() {
        var data = Data("Welcome to zsh!\nOh My Zsh update available\n".utf8)
        data.append(Data("__START__".utf8))
        data.append(Data("PATH=/opt/homebrew/bin:/usr/bin".utf8))
        data.append(0)
        data.append(Data("MULTILINE=line1\nline2=stillvalue".utf8))
        data.append(0)
        data.append(Data("EMPTY=".utf8))
        data.append(0)
        data.append(Data("__END__".utf8))
        data.append(Data("\nLogout noise".utf8))

        let parsed = ShellEnvironment.parseNullDelimitedEnvironment(
            data,
            startMarker: "__START__",
            endMarker: "__END__"
        )
        #expect(parsed?["PATH"] == "/opt/homebrew/bin:/usr/bin")
        #expect(parsed?["MULTILINE"] == "line1\nline2=stillvalue")
        #expect(parsed?["EMPTY"] == "")
        #expect(parsed?.count == 3)

        let missingMarkers = ShellEnvironment.parseNullDelimitedEnvironment(
            Data("PATH=/usr/bin\0".utf8),
            startMarker: "__START__",
            endMarker: "__END__"
        )
        #expect(missingMarkers == nil)
    }

    @Test func captureIgnoresBannerNoiseAndNeverHangsOnStdinRead() async throws {
        let dir = try makeSpacedDirectory()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }

        // Fake login shell that prints MOTD noise, attempts to read from stdin (which must be
        // `/dev/null` so it returns immediately), sets a custom PATH, and executes the `-c` command.
        let fakeShell = try writeExecutable("""
        #!/bin/sh
        echo "MOTD banner before markers"
        read -r _prompt_response || true
        export PATH="/custom/shell/bin:/opt/homebrew/bin:/usr/bin"
        export PRE_SHELL_CAPTURED="yes"
        export PWD="/Users/example"
        export OLDPWD="/tmp"
        export SHLVL="2"
        # Arguments are: -l -i -c <command>
        /bin/sh -c "$4"
        echo "Trailing shell hook noise"
        """, named: "fake shell", in: dir)

        let captured = await ShellEnvironment.capture(
            shell: fakeShell.path,
            inherited: ["HOME": dir.path, "PATH": "/usr/bin:/bin"],
            homeDirectory: dir.path,
            timeout: 3.0
        )

        #expect(captured.source == .loginShell(shell: fakeShell.path))
        #expect(captured.values["PATH"] == "/custom/shell/bin:/opt/homebrew/bin:/usr/bin")
        #expect(captured.values["PRE_SHELL_CAPTURED"] == "yes")
        #expect(captured.values["PWD"] == nil)
        #expect(captured.values["OLDPWD"] == nil)
        #expect(captured.values["SHLVL"] == nil)
        #expect(captured.values["_"] == nil)
    }

    @Test func captureFallsBackWithCommonBinDirsOnTimeout() async throws {
        let dir = try makeSpacedDirectory()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }

        let hangingShell = try writeExecutable("""
        #!/bin/sh
        sleep 10
        """, named: "slow shell", in: dir)

        let captured = await ShellEnvironment.capture(
            shell: hangingShell.path,
            inherited: [
                "HOME": "/Users/example", "PATH": "/usr/bin:/bin",
                "PWD": "/old", "OLDPWD": "/older", "SHLVL": "3", "_": "/bin/sh"
            ],
            homeDirectory: "/Users/example",
            timeout: 0.25
        )

        let isFallback: Bool
        if case .fallback(let shell, let reason) = captured.source {
            isFallback = shell == hangingShell.path && reason.localizedCaseInsensitiveContains("timed out")
        } else {
            isFallback = false
        }
        #expect(isFallback)
        for key in ["PWD", "OLDPWD", "SHLVL", "_"] {
            #expect(captured.values[key] == nil)
        }
        #expect(captured.values["HOME"] == "/Users/example")
        let pathEntries = (captured.values["PATH"] ?? "").split(separator: ":").map(String.init)
        #expect(pathEntries.contains("/Users/example/.local/bin"))
        #expect(pathEntries.contains("/opt/homebrew/bin"))
        #expect(pathEntries.contains("/usr/bin"))
    }

    @Test func pathOverridePrependsExpandsTildeAndSupportsExplicitBaseToken() {
        let base = ShellEnvironment(
            values: ["PATH": "/opt/homebrew/bin:/usr/bin:/bin"],
            source: .loginShell(shell: "/bin/zsh")
        )

        let unchanged = base.applyingPathOverride("   ", homeDirectory: "/Users/test")
        #expect(unchanged["PATH"] == "/opt/homebrew/bin:/usr/bin:/bin")

        let prepended = base.applyingPathOverride("~/custom/bin:/opt/homebrew/bin", homeDirectory: "/Users/test")
        #expect(prepended["PATH"] == "/Users/test/custom/bin:/opt/homebrew/bin:/usr/bin:/bin")

        let appended = base.applyingPathOverride("$PATH:~/late/bin", homeDirectory: "/Users/test")
        #expect(appended["PATH"] == "/opt/homebrew/bin:/usr/bin:/bin:/Users/test/late/bin")
    }

    @Test func resolveExecutableRespectsPathOrderSkipsDirectoriesAndNonExecutables() throws {
        let dir = try makeSpacedDirectory()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }

        let firstBin = dir.appendingPathComponent("first bin", isDirectory: true)
        let secondBin = dir.appendingPathComponent("second bin", isDirectory: true)
        try FileManager.default.createDirectory(at: firstBin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondBin, withIntermediateDirectories: true)

        // Put a directory named `mytool` and a non-executable file `other` in firstBin.
        try FileManager.default.createDirectory(at: firstBin.appendingPathComponent("mytool"), withIntermediateDirectories: true)
        let nonExec = firstBin.appendingPathComponent("other")
        try "not executable".write(to: nonExec, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: nonExec.path)

        let realTool = try writeExecutable("#!/bin/sh\necho ok\n", named: "mytool", in: secondBin)
        let realOther = try writeExecutable("#!/bin/sh\necho ok\n", named: "other", in: secondBin)

        let env = ["PATH": "\(firstBin.path):\(secondBin.path)"]
        #expect(ShellEnvironment.resolveExecutable(named: "mytool", in: env)?.path == realTool.path)
        #expect(ShellEnvironment.resolveExecutable(named: "other", in: env)?.path == realOther.path)
        #expect(ShellEnvironment.resolveExecutable(named: "missing", in: env) == nil)
        #expect(ShellEnvironment.resolveExecutable(named: realTool.path, in: [:])?.path == realTool.path)
    }

    @Test func toolResolverReportsFoundUnavailableAndNotFound() async throws {
        let dir = try makeSpacedDirectory()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }

        let goodTool = try writeExecutable("""
        #!/bin/sh
        echo "good-cli 1.2.3"
        echo "https://example.invalid/release"
        """, named: "good-cli", in: dir)

        let brokenTool = try writeExecutable("""
        #!/bin/sh
        echo "bad flag" >&2
        exit 2
        """, named: "broken-cli", in: dir)

        let specs = [
            ToolSpec(name: "good-cli"),
            ToolSpec(name: "broken-cli"),
            ToolSpec(name: "absent-cli")
        ]
        let results = await ToolResolver.resolveAll(specs, in: ["PATH": dir.path])

        #expect(results.count == 3)
        #expect(results[0] == ResolvedTool(name: "good-cli", status: .found(path: goodTool.path, version: "good-cli 1.2.3")))
        #expect(results[1] == ResolvedTool(name: "broken-cli", status: .versionUnavailable(path: brokenTool.path, detail: "bad flag")))
        #expect(results[2] == ResolvedTool(name: "absent-cli", status: .notFound))
    }
}
