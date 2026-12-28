# SwiftTerm (vendored)

SwiftTerm 1.18.0 by Miguel de Icaza (MIT, see LICENSE), from https://github.com/migueldeicaza/SwiftTerm.

Vendored because the upstream package does not build with the Command Line Tools: 1.19+ runs a
SwiftPM build-tool plugin, its `swift-argument-parser` dependency ships plugins (the CLT's
`PackagePlugin` module does not load), and `Shaders.metal` needs the `metal` compiler, which only
Xcode has. Only `Sources/SwiftTerm` is kept, without `Documentation.docc` and
`Apple/Metal/Shaders.metal` (the optional Metal renderer is unused; the default view draws with
Core Graphics). `Package.swift` here is ours. To update, copy `Sources/SwiftTerm` from a newer tag,
remove the same files, and check `swift build`.

Local changes (search for `Pre:`): `LocalProcess.processTerminated` waits for the child's status
with a blocking `waitpid`, because the exit event can arrive before the child is reapable and
`WNOHANG` then reported status 0. `LocalProcessTerminalView`'s `sizeChanged`, `clipboardCopy` and
`clipboardRead` are `open`, for terminals whose shell runs on a host. `PreLinks.swift` gives the
wrapped line under a point, and the iOS view's `tapHandler` offers taps nothing else used, for file links.
