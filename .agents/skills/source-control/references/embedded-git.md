# Embedded Git on iPad (libgit2)

Plan step 11 evaluated libgit2 for local iPad repositories in the iPad simulator (2026-12-19). Step 40 repeats the storage checks on a physical iPad and in a writable Files provider before step 12 integrates it.

**Provisional choice: libgit2 1.9.8**, linked statically, HTTPS through the system TLS stack, credentials in the Keychain. No SSH in the first version.

## Build and run

- `scripts/build-libgit2.sh [--force]` downloads the pinned tarball (sha256 checked), builds static `libgit2.a` for `arm64-apple-ios26.0-simulator` (Xcode SDK via process-scoped `DEVELOPER_DIR`) and macOS arm64 (Command Line Tools), and writes `build/libgit2/libgit2.xcframework` plus `COPYING`. About 30 s. Headers import as module `Clibgit2`; the module map autolinks `z`, `iconv`, CoreFoundation and Security.
- CMake options: `USE_HTTPS=SecureTransport`, `USE_SHA1=CollisionDetection`, `USE_SHA256=CommonCrypto`, system zlib and iconv, bundled llhttp, PCRE2 and xdiff, `USE_SSH=OFF`, `USE_NTLMCLIENT=OFF`, `USE_GSSAPI=OFF`, no CLI, tests or examples.
- `Package.swift` adds the `libgit2` binary target, `PreGitShim` (C wrappers for the variadic `git_libgit2_opts`) and `PreGit` (Swift wrapper) only when `PRE_EMBEDDED_GIT=1`. `scripts/build-ipad-sim.sh` builds libgit2 first and sets it. Don't make this a file-existence check: SwiftPM caches the manifest evaluation and re-evaluates it when the environment or manifest changes, not when a file appears or disappears, so a cached "present" breaks the Mac build after `build/` is removed.
- `scripts/verify-ipad-git.sh [--network]` prepares host-made repositories in the app container, launches the probe (`-PreiPadGitProbe YES`, `Sources/PreiPad/GitProbe.swift`), prints every check and verifies with host Git (`fsck --full --strict`, log, index/worktree vs HEAD). `-PreiPadGitProbeStress N` makes N 1 MB commits in `Documents/GitStress` for kill tests.
- Simulator Keychain access needs entitlements. Signing them into the ad-hoc signature (`codesign --entitlements`) stops the app launching. Embed them the way Xcode does for the simulator instead: link `Resources/iPad/Simulator.entitlements` into `__TEXT,__entitlements` (`-Xlinker -sectcreate …`) and sign plain ad hoc. Without them every `SecItem` call returns -34018 (`errSecMissingEntitlement`). Device builds need real signing (step 39).

## Results

| Area | Result |
|---|---|
| Create and read a commit | Probe created `Documents/GitProbe`, staged, committed and read the commit back (message, parents, tree, blob bytes equal to disk, status clean). Host Git 2.54: `fsck --full --strict` clean, same log and tree, index and worktree match HEAD. Round trip: the probe read a commit host Git added on top and committed after it. Commits made with a `nil` encoding have no `encoding` header, like Git's. |
| Linking | `PreiPad` contains libgit2 statically (859 `git_` symbols, about 2.5 MB per slice). Dynamic dependencies are system only: `libz`, `libiconv`, Security, CoreFoundation. Objects carry platform 7 (iOS simulator), minOS 26.0. |
| Licensing | libgit2 is GPLv2 with a linking exception: static linking into Pre is allowed, and modifying libgit2 itself brings GPL obligations for those files. The bundled code that is linked in is PCRE2 (BSD, binary notice required), llhttp (MIT) and SHA-1 collision detection (MIT). **xdiff is LGPL-2.1+** (`deps/xdiff`) and is compiled in. libgit2 can't be built without xdiff. See [Linking decision](#linking-decision). |
| TLS | SecureTransport with the system trust store. github.com validated (`certificate_check` `valid: true`), `ls-remote` and a clone over HTTPS worked. A self-signed certificate is rejected, but SecureTransport reports a generic `-1` "untrusted connection error", not `GIT_ECERTIFICATE`: detect the cause from the certificate callback's `valid` flag. SecureTransport (`SSLCreateContext`, `SecTrustEvaluate`) is deprecated but still links and works on the iOS 27.3 SDK. If Apple removes it, the replacement is mbedTLS or OpenSSL with the Security trust store through the certificate callback. |
| Authentication | HTTPS user/password (token) through the credentials callback. GitHub's 401 called it, a bad token caused a second call, and returning an error stopped it with `GIT_EAUTH`. A declining callback leaves libgit2's "no error" text, so `GitError` supplies "Authentication failed". No credential helpers: Pre supplies credentials itself. SSH needs libssh2 plus mbedTLS or OpenSSL (not built). `USE_SSH=exec` spawns `ssh` and can't work on iOS. |
| Credential storage | Keychain generic password (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`): add, read and delete succeed with simulated entitlements. |
| Locking | Same lockfile convention as Git. A foreign `index.lock` makes staging fail at once with `GIT_ELOCKED` (-14), and libgit2 leaves the foreign lock alone. A foreign `refs/heads/main.lock` makes the commit fail with -14, HEAD unchanged, the staged change kept. The commit object is still written, so a dangling commit remains (harmless). libgit2 never waits or retries; Pre decides. |
| Atomic updates | Index and refs are written to `*.lock` and renamed; objects are written to a temporary file and renamed. `PreGit` turns on `GIT_OPT_ENABLE_FSYNC_GITDIR`. In 6 `kill -9`s during a commit loop, no object, index or ref was ever damaged (`fsck --full` clean every time). One kill left a stale `refs/heads/main.lock`, which blocked libgit2 and host Git alike ("Unable to create … main.lock: File exists") until it was removed, after which commits continued. Pre needs stale-lock detection with an explicit, confirmed removal. libgit2's fsync is plain `fsync()`, not the `F_FULLFSYNC` Git uses when it syncs on Apple platforms, so it doesn't flush the drive cache: process kills are safe, but a power loss or panic right after a commit could lose it. Step 40 should judge this on hardware; a one-line patch in `src/util/unix/posix.h` would fix it. |
| Unsupported repositories | Refused before any write: `extensions.refstorage=reftable` (at open), SHA-256 object format (at open), unknown extensions (at open), split index (opens and reads, write refused: "unsupported mandatory extension: 'link'"). Index v4 and `worktreeconfig` work. Reftable matters: Git 3.0 plans to make it the default. |

## Required and optional behaviors

The contract and its current results against both backends are in [git-contract.md](git-contract.md). PreGit now wraps status, history, diffs, patch text, staging and unstaging, hunk application to the index (both directions), commits (message cleanup, merge parents), branch create and switch, discard, conflicts, limitations and snapshots under `refs/pre/snapshots/`.

Required for step 12, all available in the libgit2 API: init and open (`git_repository_init_ext`, `open_ext` with `NO_SEARCH`), status (`git_status_list`), history (`git_revwalk`), diffs and patches (`git_diff_*`, `git_patch`), whole-file staging and unstaging (`git_index_add_bypath`, `git_reset_default`), hunk staging by applying a built patch to the index (`git_apply` with `GIT_APPLY_LOCATION_INDEX`, the counterpart of `git apply --cached`), worktree discard (`git_checkout_head` with paths), commits, branch create and switch (`git_branch_create`, safe `git_checkout_tree` + `git_repository_set_head`), merge, conflict inspection (`git_index_conflict_*`) and markers with base (`git_merge_file`, diff3/zdiff3 styles), rebase, cherry-pick, revert and stash.

## Remotes (step 13)

`Sources/PreGit/EmbeddedGitRemotes.swift` and `GitCredentialStore.swift`. Matches host Git in the contract's remote cases; `scripts/verify-ipad-git-remotes.sh [--network]` checks the network parts in the simulator against `scripts/git-http-remote.py` (smart HTTP through `git http-backend`, Basic auth, 127.0.0.1, `drop-after-push` control file).

- **Transports**: `https://` (SecureTransport, system trust store), SSH (below), local paths and `file://`. `GitRemoteURL.problem` refuses `git://` and plain `http://` except to loopback (test servers) before connecting.
- **Pull** is composed: fetch the upstream's remote, `git_annotated_commit_from_fetchhead(full merge ref, URL without trailing / or .git)` so `MERGE_MSG` reads `Merge branch 'main' of <url>` like Git, `git_merge_analysis`, then a SAFE `git_checkout_tree` + ref update for fast-forwards, or `git_merge` with `their_label` set to the incoming commit ID (Git's marker label) and a commit from `MERGE_MSG`. libgit2 writes `#Conflicts:` where Git writes `# Conflicts:`; both are comment lines Pre strips. `git_merge` refuses over staged or worktree changes it would overwrite. `pull.rebase` is refused; `pull.ff=only` is honored.
- **Push**: libgit2 checks fast-forward client side and fails with `GIT_ENONFASTFORWARD` (both "not present locally" and "non-fastforwardable"); server refusals arrive in `push_update_reference` with a status. `--force-with-lease` is a `+` refspec plus a `push_negotiation` callback comparing each update's `src` (the remote's current object) with the tracking ref, which aborts before the pack is sent. `git_remote_push` updates tracking refs itself; publishing sets the upstream with `git_branch_set_upstream`.
- **Lost replies**: when the push transport fails (not a rejection, auth or certificate), `ls-remote` the destination ref and, if it is HEAD, write the tracking ref and upstream. Reset the credential attempt counter first, or the second connection offers no credentials (`resetAttempts`).
- **Credentials**: `GitTransportCallbacks.credentials` gets the attempt count per URL; the service answers only attempt 1, so a refused token fails at once with `GIT_EAUTH` → `GitRemoteError.authentication(key:url:)`. Keychain generic passwords, service `dev.ccui.pre.git`, account `scheme://host[:port]`, data JSON `{user, secret}`, user also in `kSecAttrGeneric` so listing never reads secrets. The iPad saves typed credentials only after an operation using them succeeds.
- **Timeouts**: `GIT_OPT_SET_SERVER_CONNECT_TIMEOUT` 15 s and `GIT_OPT_SET_SERVER_TIMEOUT` 60 s (`pre_git_set_server_timeouts`). A stopped server fails with "failed to connect to 127.0.0.1: Connection refused".
- **SSH**: `EmbeddedGitSSH.swift` registers a libgit2 smart subtransport for `ssh` (scp-style `user@host:path` reaches it too) that runs `git-upload-pack`/`git-receive-pack` on `SSHCommandStream` (`PreSSH`), so libgit2 stays built without libssh2. `EmbeddedGitService` takes an `ssh` closure (a fresh `GitSSHAccess` per operation). Key problems come back as `GitRemoteError.unknownServerKey`, `.changedServerKey` or `.keyRefused` with the address that failed; the iPad turns them into a `GitServerRequest` alert. Trusted keys share the hosts' file (`KnownHostsFile.trusted`). Reads pause at 4 MB buffered, and SwiftNIO SSH stops the host after its 8 MiB window; what's left is still delivered when the host closes. `git2.h` leaves out `git2/sys/{transport,remote,errors}.h`, so `PreGitShim.h` includes them. Against `nuc` (2026-12-24, release build) it cloned git/git (316 MB) in 42 s against 47 s for `git clone`, and pushed 100 MB in 11 s against 13 s. Check speed and interruptions with `scripts/verify-git-ssh.sh` (Mac), the app with `scripts/verify-ipad-git-ssh.sh` (simulator).
- **Clone** goes to a temporary folder and is moved into Documents when complete.

Gaps compared with host Git:

- **Hooks** never run. Report this before committing when `.git/hooks` holds executable non-sample hooks or `core.hooksPath` is set.
- **Git LFS** and other clean/smudge filter processes aren't supported (only built-in CRLF and ident). Detect `filter=` in attributes and warn before checkout or commit.
- **SSH remotes** aren't supported in this build (refused by URL before connecting).
- **Commit signing** isn't built in. `git_commit_create_with_signature` lets Pre sign itself later if wanted.
- **Packing and gc**: there is no `git gc`. Every commit adds loose objects. `git_packbuilder` can write packs, but pruning is Pre's job. This is needed for long-lived iPad repositories.
- Not supported: sparse checkout, partial clone filters, reftable, SHA-256, split index (all refused safely). Shallow fetch, submodules and linked worktrees exist in the API and stay optional.

## Estimate

- Step 12 (offline Git on iPad): about 2–3 weeks. The Mac Git layer (`EditorCore/Git*.swift`, about 3,100 lines) builds CLI arguments and parses porcelain output, so the largest part is a backend seam that the shared Git UI talks to, with a libgit2 implementation of status, diffs, hunk staging, commit, branches and conflicts, plus a preflight for hooks, filters, extensions and stale locks, and packing.
- Step 13 (HTTPS remotes with Keychain tokens): about 1 week.
- SSH (optional): about 1 more week for libssh2 + mbedTLS, known-hosts verification in the certificate callback and key storage.
- Open for the human: whether to patch fsync to `F_FULLFSYNC` (decide in step 40 after timing it on hardware).

## Linking decision

**Static linking for now** (human, 2026-12-19). It's the simplest build: one xcframework linked into `PreiPad`, no embedded framework to sign. Pre's own license is unaffected. Before any public release, get a legal read on shipping statically linked LGPL code (xdiff) through the App Store, and meet LGPL-2.1 §6 for that release:

- Acknowledgements naming libgit2 (with `build/libgit2/COPYING`), xdiff with the LGPL-2.1 text, and the PCRE2, llhttp and SHA-1 collision detection notices.
- The exact libgit2 source used, or a pointer to the pinned tarball while it's unmodified (a patch such as `F_FULLFSYNC` must be published with it).
- Pre's object files for that release plus the link command, or a written offer valid for three years, so someone can relink with a modified xdiff.

Fallbacks if the legal answer is no:

- Ship libgit2 as an embedded dynamic framework (about half a day, same Swift code).
- Build libgit2 without xdiff, with Pre's own diff and 3-way merge (about 1–2 weeks).

gitoxide and go-git were compared on 2026-12-19 and lack push, hunk staging, branch switching or 3-way merge, so neither replaces libgit2 yet.
