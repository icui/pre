import Foundation

/// Built-in monochrome vector glyphs rendered by `Pre` when an SF Symbol doesn't capture
/// a language or AI provider's silhouette.
public enum BuiltInVectorIcon: String, CaseIterable, Hashable, Sendable {
    // Chat / agent providers
    case claude
    case codex
    case antigravity

    // File types
    case react
}

/// A compact bottom-right corner badge composited over a base entry symbol (`doc` or `bubble.left`).
public enum IconBadge: Hashable, Sendable {
    case sfSymbol(String)
    case vector(BuiltInVectorIcon)
    /// Short 1–3 char monochrome monogram (e.g. `"JS"`, `"TS"`, `"MD"`, `"PY"`), with no outer box.
    case monogram(String)
}

/// What an `IconPack` resolves for a file, folder, or chat provider.
/// Supports both corner-badged base symbols (Pre's default, keeping entry kinds unmistakable in
/// the mixed sidebar) and full-replacement glyphs/assets for future user-provided icon packs.
public enum IconGlyph: Hashable, Sendable {
    /// A full-replacement SF Symbol (adopts `.symbolVariant(.fill)` when open in a pane).
    case sfSymbol(String)
    /// A full-replacement built-in monochrome vector.
    case vector(BuiltInVectorIcon)
    /// Base SF Symbol (`doc` or `bubble.left`) with a knocked-out bottom-right corner badge.
    case badged(base: String, badge: IconBadge)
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

/// Pre's default monochrome icon pack: keeps `doc` / `bubble.left` as the recognizable base entry
/// icon and places the file-type or provider glyph in the bottom-right corner (matching macOS
/// `.badge.*` SF Symbols).
public struct BuiltInIconPack: IconPack, Equatable, Sendable {
    public static let shared = BuiltInIconPack()

    public let id = "built-in.monochrome"
    public let displayName = "Pre Monochrome"

    public init() {}

    public func fileIcon(for key: FileIconKey, fileName: String) -> IconGlyph {
        guard let badge = fileBadge(for: key) else {
            return .sfSymbol("doc")
        }
        return .badged(base: "doc", badge: badge)
    }

    public func chatProviderIcon(for provider: ChatProvider) -> IconGlyph {
        provider.descriptor.iconGlyph
    }

    private func fileBadge(for key: FileIconKey) -> IconBadge? {
        switch key {
        case .swift: .sfSymbol("swift")
        case .c: .monogram("C")
        case .cpp: .monogram("C+")
        case .header: .monogram("H")
        case .csharp: .monogram("C#")
        case .java: .sfSymbol("cup.and.saucer.fill")
        case .kotlin: .monogram("KT")
        case .scala: .monogram("SC")
        case .groovy: .monogram("GV")
        case .go: .monogram("GO")
        case .rust: .monogram("RS")
        case .zig: .sfSymbol("bolt.fill")
        case .dart: .monogram("DT")
        case .python: .monogram("PY")
        case .ruby: .sfSymbol("diamond.fill")
        case .php: .monogram("PHP")
        case .perl: .monogram("PL")
        case .lua: .sfSymbol("moon.fill")
        case .r: .monogram("R")
        case .julia: .monogram("JL")
        case .elixir: .sfSymbol("drop.fill")
        case .haskell: .monogram("HS")
        case .clojure: .monogram("CLJ")
        case .javascript: .monogram("JS")
        case .typescript: .monogram("TS")
        case .react: .vector(.react)
        case .html, .xml, .vue, .svelte, .astro: .sfSymbol("chevron.left.forwardslash.chevron.right")
        case .css: .sfSymbol("paintbrush.fill")
        case .shell: .sfSymbol("terminal.fill")
        case .sql: .sfSymbol("cylinder.fill")
        case .graphql, .proto: .sfSymbol("hexagon.fill")
        case .json: .sfSymbol("curlybraces")
        case .yaml: .sfSymbol("list.bullet.indent")
        case .toml, .config: .sfSymbol("gearshape.fill")
        case .env: .sfSymbol("key.fill")
        case .markdown: .monogram("MD")
        case .text: nil
        case .csv: .sfSymbol("tablecells.fill")
        case .diff: .sfSymbol("plusminus")
        case .tex: .sfSymbol("function")
        case .docker: .sfSymbol("shippingbox.fill")
        case .make, .cmake: .sfSymbol("hammer.fill")
        case .git: .sfSymbol("arrow.triangle.branch")
        case .ignore: .sfSymbol("eye.slash.fill")
        case .lock: .sfSymbol("lock.fill")
        case .log: .sfSymbol("text.alignleft")
        case .license: .sfSymbol("checkmark.seal.fill")
        case .image, .svg: .sfSymbol("photo.fill")
        case .pdf: .monogram("PDF")
        case .audio: .sfSymbol("waveform")
        case .video: .sfSymbol("film.fill")
        case .archive: .sfSymbol("archivebox.fill")
        case .generic: nil
        }
    }
}
