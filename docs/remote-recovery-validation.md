# Remote recovery validation

On 2026-12-22, an arm64 Mac running macOS 27.3 used OpenSSH over localhost with a warm Pre Server (protocol 8). Each trial sent a disposable one-commit repository with an eight-byte file, then dropped SSH after the server prepared the worktree but before the client received the reply. Each lookup recovered the original path. Each project had one worktree and the expected contents.

| Interval in milliseconds | Trial 1 | Trial 2 | Trial 3 |
| --- | ---: | ---: | ---: |
| Lost preparation reply to confirmed path | 176 | 108 | 157 |
| Reconnect to authoritative run state | 153 | 116 | 125 |

The second interval starts after the client observes disconnection. It includes opening SSH, greeting the owner and resuming a completed `/bin/echo` run after its final cursor. No output repeated. Connection setup is included in both measurements. Loopback excludes network recovery and LAN latency. Repeat with the terminal, task and fixture agent integrations before evaluating the provisional two-second target.

A fourth trial checks recovery across repeated disconnects. After losing the preparation reply, the fixture simulates five connection failures and ten pending replies. It closes the replacement SSH connection during a lookup after the fifth pending reply. The client must finish in one recovery session, with one verified worktree. This trial uses shortened delays and is excluded from the timings.

To repeat with the authorized localhost key and Remote Login, package the server with `scripts/package-server.sh`, then run `PRE_LIVE_SSH=1 timeout 180 scripts/test.sh --filter lostPreparationReply`.

In a signed debug Pre Dev bundle, disconnecting during the 12-second localhost fixture and reattaching showed each line once. The result was available for review. Rejecting it preserved the local edit.

## Warm network checks on 2026-12-22

The same Mac and workload used the trusted `nuc` SSH alias to reach an x86_64 Linux 7.3.6-3-cachyos host on the local network through the router’s public address. Direct private-address SSH returned “No route to host”. Both aliases have the same trusted Ed25519 host key.

| Interval in milliseconds | Trial 1 | Trial 2 | Trial 3 |
| --- | ---: | ---: | ---: |
| Linux preparation reply lost to confirmed path | 320 | 213 | 211 |
| Mac preparation through relay | 300 | 487 | 322 |
| Mac reconnect through relay to authoritative run state | 797 | 305 | 291 |

Linux accepts transfers but advertises no task execution. For run timing, each direction of a fresh SSH connection to the Mac traveled out and back through `cat` over a warm SSH connection to Linux. The extra channel setup and network round trips increased reconnect time from about 105 ms on loopback. All samples were below two seconds. These measurements exclude outage detection and do not establish direct Linux run latency.

After packaging, run `PRE_LIVE_HOSTS=1 timeout 180 scripts/test.sh --filter lanPreparationReply` for Linux transfers. It accepts `PRE_LIVE_ALIAS` for a trusted test host. The relay script was removed once direct Linux runs could be measured (below). The transfer check needs Python 3 on that host. Both passed the fourth repeated-disconnect trial. No disposable projects remained.

`timeout 180 scripts/test.sh --filter 'PreServerTests|ExecutionServiceTests'` passed 12 tests covering independent cursors and results in one worktree, expired output with retained results, rejected foreign identities, duplicate operation IDs and owner restart. Repeat direct run timings with the terminal, task and fixture agent integrations in their steps and real workloads in step 32.

## Direct remote builds and Linux recovery (step 32) on 2026-12-22

With protocol 10 (`HostTask` on both macOS and Linux, reusable incremental build worktrees), direct remote builds and direct Linux run recovery were measured on the same arm64 Mac (macOS 27.3) against localhost (`Darwin/arm64`) and `nuc` (`Linux/x86_64`, CachyOS).

**Workload:** two-file C project (`main.c`, `helper.c`, `helper.h`, `Makefile`, `.gitignore` ignoring `build/`) built with `make` + `cc`, plus `./build/app` warm-start dispatch trials.

| Measurement (milliseconds) | Trial 1 | Trial 2 | Trial 3 | Target |
| --- | ---: | ---: | ---: | ---: |
| macOS (`localhost`) warm start ack (prepared run dispatch → host process start) | 1.9 | 1.9 | 2.1 | < 500 ms |
| Linux (`nuc`) warm start ack (prepared run dispatch → host process start) | 8.5 | 7.8 | 10.6 | < 500 ms |
| Linux (`nuc`) lost prepare reply to confirmed path | 208 | 199 | 213 | < 2,000 ms |
| Linux (`nuc`) direct SSH reconnect to authoritative run state | 199 | 189 | 205 | < 2,000 ms |

**Incremental cache reuse (confirmed via compiler output on both `localhost` and `nuc`):**
- First build: compiled both `main.c` and `helper.c`.
- Unchanged rebuild: reused the idle clean build worktree (`reused == true`), preserved `build/`, compiled 0 files.
- One-file rebuild (`helper.c` edited): reused the same build worktree, preserved `build/` and `main.c` mtime, compiled only `helper.c`.

**Bottlenecks noted:** Initial one-time upload of the static Linux `pre-server` binary (~55 MB) takes ~8–10 s over LAN on a new release; subsequent connections reuse the installed release in one SSH round trip.

Repeat with `PRE_LIVE_HOSTS=1 PRE_LIVE_ALIAS=localhost|nuc timeout 180 scripts/test.sh --filter liveRemoteBuildMatrix` and `PRE_LIVE_HOSTS=1 PRE_LIVE_ALIAS=nuc timeout 180 scripts/test.sh --filter lanPreparationReply`.
