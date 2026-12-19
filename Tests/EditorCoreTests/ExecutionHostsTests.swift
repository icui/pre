import EditorCore
import Foundation
import Testing

@Suite("Execution hosts")
struct ExecutionHostsTests {
    @Test func aliasArgumentsForceSafetyAndEndOptions() throws {
        let destination = SSHDestination(address: .alias("nuc"), knownHosts: .system(trusted: "/tmp/Pre Dev/known_hosts"))
        let arguments = destination.arguments(running: "cmd")
        #expect(!arguments.contains("-F"))
        #expect(Array(arguments.suffix(3)) == ["--", "nuc", "cmd"])
        for option in ["BatchMode=yes", "StrictHostKeyChecking=yes", "ClearAllForwardings=yes", "ControlMaster=no", "ControlPath=none", "RemoteCommand=none"] {
            #expect(arguments.contains(option))
        }
        #expect(arguments.contains("-a") && arguments.contains("-x"))
        #expect(arguments.contains(#"GlobalKnownHostsFile="/etc/ssh/ssh_known_hosts" "/etc/ssh/ssh_known_hosts2" "/tmp/Pre Dev/known_hosts""#))
        // Overrides come first, so they win.
        let fetch = destination.arguments(running: "true", overrides: ["-o", "StrictHostKeyChecking=accept-new"])
        #expect(fetch.firstIndex(of: "StrictHostKeyChecking=accept-new")! < fetch.firstIndex(of: "StrictHostKeyChecking=yes")!)
    }

    @Test func namesThatSSHWouldReadAsOptionsAreRefused() {
        #expect(HostAddress.isSafeName("nuc") && HostAddress.isSafeName("build-1.example.com") && HostAddress.isSafeName("[::1]"))
        for bad in ["-oProxyCommand=x", "a b", "a;b", "$(x)", "", "a\"b"] {
            #expect(!HostAddress.isSafeName(bad), "\(bad)")
            #expect(throws: ServerConnectError.self) { try SSHDestination(address: .alias(bad), knownHosts: .only("/dev/null")).validate() }
        }
    }

    @Test func sshGOutputResolves() throws {
        let identity = try SSHHostIdentity.parse("""
            user widget
            hostname 10.0.0.174
            port 2222
            proxyjump tg
            userknownhostsfile /Users/me/.ssh/known_hosts /Users/me/.ssh/known_hosts2
            """)
        #expect(identity.summary == "widget@10.0.0.174:2222 via tg")
        #expect(identity.keyName == "[10.0.0.174]:2222")
        #expect(identity.userKnownHostsFiles.count == 2)
        let aliased = try SSHHostIdentity.parse("user u\nhostname h\nport 22\nhostkeyalias box\nproxyjump none\n")
        #expect(aliased.keyName == "box" && aliased.jump == nil && aliased.summary == "u@h")
    }

    @Test func configAliasesSkipPatternsAndFollowIncludes() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "pre-sshconfig-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appending(path: "conf.d"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("""
            # comment
            Include conf.d/*
            Host della della-rse
              HostName della.example.edu
            Host *.example.com !skip
            Host=tg
            Match host x
            Host della
            """.utf8).write(to: folder.appending(path: "config"))
        try Data("Host nuc\n  HostName 10.0.0.174\n".utf8).write(to: folder.appending(path: "conf.d/home"))
        #expect(SSHConfigAliases.list(config: folder.appending(path: "config")) == ["nuc", "della", "della-rse", "tg"])
    }

    @Test func hostListRoundTrips() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "pre-hosts-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        var list = ExecutionHostList()
        list.hosts = [ExecutionHostProfile(name: "nuc", address: .alias("nuc")),
                      ExecutionHostProfile(name: "local", address: .manual(user: "me", host: "localhost", port: 22, identityFile: "/k"))]
        list.selected = list.hosts[1].id
        try list.save(to: url)
        let loaded = ExecutionHostList.load(from: url)
        #expect(loaded == list && loaded.selectedHost?.name == "local")
    }

    /// Pre's own known-hosts file as the iPad reads it: exact names only, hashed names, markers and
    /// wildcards never verify a host, and fingerprints match `ssh-keygen -l`.
    @Test func knownHostsFileMatchesOnlyPlainNames() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "pre-known-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        let key = "AAAAC3NzaC1lZDI1NTE5AAAAIF362UkIUtAkOL2oGqeUNKZyUnaij617S0ULWpJSD0K8"
        try Data("""
        # comment
        |1|abc=|def= ssh-ed25519 \(key)
        @cert-authority box ssh-ed25519 \(key)
        *.example.com ssh-ed25519 \(key)
        box,[box]:2222 ssh-ed25519 \(key)
        other ssh-ed25519 not-base64!
        """.utf8).write(to: url)
        let file = KnownHostsFile(url: url)
        #expect(file.entries(for: "box").count == 1 && file.entries(for: "[box]:2222").count == 1)
        #expect(file.entries(for: "x.example.com").isEmpty && file.entries(for: "other").isEmpty)
        // ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub on the Mac that recorded this key.
        #expect(file.entries(for: "box").first?.fingerprint == "ED25519 SHA256:VgVgBMXOqVedL1IPn3Xl0JKh1l1RWsEZaKAEQnTYSiI")
        try file.forget("box")
        #expect(file.entries(for: "box").isEmpty)
        try file.trust(HostKeyOffer(lines: "box ssh-ed25519 \(key)", fingerprints: []))
        #expect(file.entries(for: "box").count == 1)
        #expect(HostAddress.keyName("box", port: 22) == "box" && HostAddress.keyName("box", port: 2222) == "[box]:2222")
    }
}
