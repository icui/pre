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

After packaging, run `PRE_LIVE_HOSTS=1 timeout 180 scripts/test.sh --filter lanPreparationReply` for Linux transfers and `python3 scripts/verify-recovery-relay.py` for the relay. Both accept `PRE_LIVE_ALIAS` for a trusted test host. The transfer check needs Python 3 on that host. Both passed the fourth repeated-disconnect trial. No disposable projects remained.

`timeout 180 scripts/test.sh --filter 'PreServerTests|ExecutionServiceTests'` passed 12 tests covering independent cursors and results in one worktree, expired output with retained results, rejected foreign identities, duplicate operation IDs and owner restart. Repeat direct run timings with the terminal, task and fixture agent integrations in their steps and real workloads in step 32.
