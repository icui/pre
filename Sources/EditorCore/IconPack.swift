import Foundation

/// Built-in monochrome vector glyphs rendered by `Pre` when an SF Symbol doesn't capture
/// a language or AI provider's silhouette (Zed-style monochrome icon set).
public enum BuiltInVectorIcon: String, CaseIterable, Hashable, Sendable {
    // Chat / agent providers
    case claude
    case codex
    case antigravity

    // File types
    case markdown
    case javascript
    case typescript
    case react
    case python
    case rust
    case go
    case cLang
    case cppLang
    case headerLang
    case csharpLang
}

/// What an `IconPack` resolves for a file, folder, or chat provider.
public enum IconGlyph: Hashable, Sendable {
    /// A system SF Symbol name (automatically adopts `.symbolVariant(.fill)` when open in a pane).
    case sfSymbol(String)
    /// A built-in monochrome vector glyph rendered with stroke/fill variants.
    case vector(BuiltInVectorIcon)
    /// Reserved for future user-provided icon packs (local SVG/PNG asset).
    case asset(URL, isTemplate: Bool)
}

/// Semantic file-type vocabulary shared by the built-in pack and future user-provided icon packs.
public enum FileIconKey: String, CaseIterable, Hashable, Sendable {
    case swift, c, cpp, header, csharp, java, kotlin, scala, groovy, go, rust, zig, dart
    case python, ruby, php, perl, lua, r, julia, elixir, haskell, clojure
    case javascript, typescript, react, html, xml, css, vue, svelte, astro
    case shell, sql, graphql, proto
    case json, yaml, toml, config, env, markdown, text, csv, diff, tex
    case docker, make, cmake, git, ignore, lock, log, license
    case image, svg, pdf, audio, video, archive
    case generic

    /// Resolves a filename (e.g. `"Lexer.swift"`, `"Dockerfile"`, `".gitignore"`) to its semantic key.
    public static func resolve(fileName: String) -> FileIconKey {
        let lower = fileName.lowercased()
        if let exact = exactFileNames[lower] { return exact }
        if lower.hasPrefix("dockerfile.") { return .docker }
        if lower.hasPrefix("makefile.") { return .make }
        if lower.hasPrefix(".env.") { return .env }
        if lower.hasPrefix("license.") { return .license }

        guard let dotIndex = lower.lastIndex(of: "."), dotIndex != lower.startIndex else {
            return .generic
        }
        let ext = String(lower[lower.index(after: dotIndex)...])
        return extensions[ext] ?? .generic
    }

    public static func resolve(url: URL) -> FileIconKey {
        resolve(fileName: url.lastPathComponent)
    }

    private static let exactFileNames: [String: FileIconKey] = [
        "dockerfile": .docker,
        "containerfile": .docker,
        "makefile": .make,
        "gnumakefile": .make,
        "cmakelists.txt": .cmake,
        "gemfile": .ruby,
        "rakefile": .ruby,
        "podfile": .ruby,
        "fastfile": .ruby,
        "brewfile": .ruby,
        "vagrantfile": .ruby,
        "package.swift": .swift,
        ".gitignore": .git,
        ".gitattributes": .git,
        ".gitmodules": .git,
        ".dockerignore": .ignore,
        ".npmignore": .ignore,
        ".preignore": .ignore,
        ".env": .env,
        ".zshrc": .shell,
        ".bashrc": .shell,
        ".zprofile": .shell,
        ".bash_profile": .shell,
        ".profile": .shell,
        "license": .license,
        "copying": .license,
    ]

    private static let extensions: [String: FileIconKey] = [
        // Compiled & systems
        "swift": .swift,
        "c": .c,
        "m": .c,
        "h": .header,
        "hpp": .header,
        "hh": .header,
        "hxx": .header,
        "cpp": .cpp,
        "cc": .cpp,
        "cxx": .cpp,
        "mm": .cpp,
        "cs": .csharp,
        "java": .java,
        "kt": .kotlin,
        "kts": .kotlin,
        "scala": .scala,
        "sc": .scala,
        "groovy": .groovy,
        "gradle": .groovy,
        "go": .go,
        "rs": .rust,
        "zig": .zig,
        "dart": .dart,

        // Scripting & functional
        "py": .python,
        "pyi": .python,
        "pyw": .python,
        "rb": .ruby,
        "rake": .ruby,
        "gemspec": .ruby,
        "php": .php,
        "pl": .perl,
        "pm": .perl,
        "lua": .lua,
        "r": .r,
        "jl": .julia,
        "ex": .elixir,
        "exs": .elixir,
        "hs": .haskell,
        "clj": .clojure,
        "cljs": .clojure,
        "cljc": .clojure,
        "edn": .clojure,

        // Web & JS/TS
        "js": .javascript,
        "mjs": .javascript,
        "cjs": .javascript,
        "ts": .typescript,
        "mts": .typescript,
        "cts": .typescript,
        "jsx": .react,
        "tsx": .react,
        "html": .html,
        "htm": .html,
        "xhtml": .html,
        "shtml": .html,
        "vue": .vue,
        "svelte": .svelte,
        "astro": .astro,
        "xml": .xml,
        "plist": .xml,
        "xib": .xml,
        "storyboard": .xml,
        "entitlements": .xml,
        "xcscheme": .xml,
        "css": .css,
        "scss": .css,
        "sass": .css,
        "less": .css,

        // Shell & query
        "sh": .shell,
        "bash": .shell,
        "zsh": .shell,
        "ksh": .shell,
        "fish": .shell,
        "ps1": .shell,
        "psm1": .shell,
        "psd1": .shell,
        "sql": .sql,
        "graphql": .graphql,
        "gql": .graphql,
        "proto": .proto,

        // Data, config & docs
        "json": .json,
        "jsonc": .json,
        "jsonl": .json,
        "ndjson": .json,
        "geojson": .json,
        "yaml": .yaml,
        "yml": .yaml,
        "toml": .toml,
        "ini": .config,
        "cfg": .config,
        "conf": .config,
        "properties": .config,
        "xcconfig": .config,
        "env": .env,
        "md": .markdown,
        "markdown": .markdown,
        "mdown": .markdown,
        "mkd": .markdown,
        "mkdn": .markdown,
        "mdx": .markdown,
        "txt": .text,
        "text": .text,
        "rtf": .text,
        "csv": .csv,
        "tsv": .csv,
        "diff": .diff,
        "patch": .diff,
        "tex": .tex,
        "sty": .tex,
        "cls": .tex,
        "bib": .tex,
        "cmake": .cmake,
        "tf": .config,
        "tfvars": .config,
        "hcl": .config,
        "log": .log,
        "lock": .lock,

        // Media & archives
        "pdf": .pdf,
        "svg": .svg,
        "png": .image,
        "jpg": .image,
        "jpeg": .image,
        "gif": .image,
        "webp": .image,
        "heic": .image,
        "tiff": .image,
        "tif": .image,
        "bmp": .image,
        "ico": .image,
        "icns": .image,
        "mp3": .audio,
        "wav": .audio,
        "m4a": .audio,
        "aac": .audio,
        "flac": .audio,
        "ogg": .audio,
        "mp4": .video,
        "mov": .video,
        "mkv": .video,
        "webm": .video,
        "avi": .video,
        "zip": .archive,
        "tar": .archive,
        "gz": .archive,
        "tgz": .archive,
        "bz2": .archive,
        "xz": .archive,
        "7z": .archive,
        "rar": .archive,
        "dmg": .archive,
    ]
}

/// Resolves monochrome (or future user-provided) icons for files, folders, and chat providers.
/// Keeping this behind a protocol lets user-provided icon packs plug in later without changing
/// any view call sites.
public protocol IconPack: Sendable {
    var id: String { get }
    var displayName: String { get }
    func fileIcon(for key: FileIconKey, fileName: String) -> IconGlyph
    func chatProviderIcon(for provider: ChatProvider) -> IconGlyph
}

public extension IconPack {
    func fileIcon(forFileName fileName: String) -> IconGlyph {
        fileIcon(for: FileIconKey.resolve(fileName: fileName), fileName: fileName)
    }

    func fileIcon(for url: URL) -> IconGlyph {
        fileIcon(forFileName: url.lastPathComponent)
    }
}

/// Pre's default Zed-style monochrome icon pack.
public struct BuiltInIconPack: IconPack, Equatable, Sendable {
    public static let shared = BuiltInIconPack()

    public let id = "built-in.monochrome"
    public let displayName = "Pre Monochrome"

    public init() {}

    public func fileIcon(for key: FileIconKey, fileName: String) -> IconGlyph {
        switch key {
        case .swift: .sfSymbol("swift")
        case .c: .vector(.cLang)
        case .cpp: .vector(.cppLang)
        case .header: .vector(.headerLang)
        case .csharp: .vector(.csharpLang)
        case .java: .sfSymbol("cup.and.saucer")
        case .go: .vector(.go)
        case .rust: .vector(.rust)
        case .zig: .sfSymbol("bolt")
        case .python: .vector(.python)
        case .ruby: .sfSymbol("diamond")
        case .lua: .sfSymbol("moon")
        case .elixir: .sfSymbol("drop")
        case .javascript: .vector(.javascript)
        case .typescript: .vector(.typescript)
        case .react: .vector(.react)
        case .markdown: .vector(.markdown)
        case .json: .sfSymbol("curlybraces")
        case .yaml: .sfSymbol("list.bullet.indent")
        case .toml, .config: .sfSymbol("gearshape")
        case .env: .sfSymbol("key")
        case .shell: .sfSymbol("terminal")
        case .sql: .sfSymbol("cylinder")
        case .graphql, .proto: .sfSymbol("hexagon")
        case .css: .sfSymbol("paintbrush")
        case .docker: .sfSymbol("shippingbox")
        case .make, .cmake: .sfSymbol("hammer")
        case .git: .sfSymbol("arrow.triangle.branch")
        case .ignore: .sfSymbol("eye.slash")
        case .lock: .sfSymbol("lock")
        case .log: .sfSymbol("doc.plaintext")
        case .text: .sfSymbol("doc.text")
        case .csv: .sfSymbol("tablecells")
        case .diff: .sfSymbol("plusminus")
        case .tex: .sfSymbol("function")
        case .license: .sfSymbol("checkmark.seal")
        case .image, .svg: .sfSymbol("photo")
        case .pdf: .sfSymbol("doc.richtext")
        case .audio: .sfSymbol("waveform")
        case .video: .sfSymbol("film")
        case .archive: .sfSymbol("doc.zipper")
        case .html, .xml, .vue, .svelte, .astro, .kotlin, .scala, .groovy, .dart,
             .php, .perl, .r, .julia, .haskell, .clojure:
            .sfSymbol("chevron.left.forwardslash.chevron.right")
        case .generic:
            .sfSymbol("doc")
        }
    }

    public func chatProviderIcon(for provider: ChatProvider) -> IconGlyph {
        provider.descriptor.iconGlyph
    }
}
