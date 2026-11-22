import Foundation

/// The built-in languages. Earlier entries win when two claim the same extension.
enum SyntaxCatalog {
    static let languages: [SyntaxLanguage] = [
        swift, objectiveCpp, objectiveC, c, cpp, csharp, java, kotlin, scala, groovy, go, rust, zig, dart,
        python, ruby, php, perl, lua, r, julia, elixir, haskell, clojure,
        javascript, typescript, shell, fish, powershell, sql,
        html, xml, css, scss, json, yaml, toml, ini, dotenv, markdown,
        dockerfile, makefile, cmake, diff, graphql, protobuf, terraform, latex, ignore,
    ]

    // MARK: Building blocks

    private struct Str {
        let quote: LanguageDefinition.Quote
        /// `escape: nil` means none.
        init(_ open: String, _ close: String? = nil, escape: Character? = "\\", multiline: Bool = false,
             charLiteral: Bool = false, notAfterValue: Bool = false) {
            quote = LanguageDefinition.Quote(open: open, close: close,
                                             escape: escape == "\\" ? nil : escape.map(String.init) ?? "",
                                             multiline: multiline ? true : nil, charLiteral: charLiteral ? true : nil,
                                             notAfterValue: notAfterValue ? true : nil)
        }
    }

    private static let dq = Str("\""), sq = Str("'")
    private static let cBlock = LanguageDefinition.Block(open: "/*", close: "*/")
    private static let nestedBlock = LanguageDefinition.Block(open: "/*", close: "*/", nests: true)

    /// The switches a built-in sets, in the shape the entries below use.
    private struct Config {
        var caseInsensitive = false, capitalizedTypes = false, commentAfterSpace = false
        var keys = false, sections = false, bangMacros = false
        /// Prefix characters; kinds come from `prefixKind(_:)` unless listed in `prefixKinds`.
        var prefixes = ""
        var prefixKinds: [String: SyntaxKind] = [:]
        var wordChars = ""
        var wordStarts = ""
    }

    private static func prefixKind(_ character: Character) -> SyntaxKind {
        switch character {
        case "$", "%", "&", "*": .variable
        case ":": .symbol
        default: .attribute
        }
    }

    /// Keyword-list words that are values rather than keywords.
    private static let constants: Set<String> = [
        "true", "false", "nil", "Nil", "null", "NULL", "nullptr", "None", "True", "False", "TRUE", "FALSE", "YES", "NO",
        "undefined", "NaN", "Infinity", "iota", "Inf", "NA", "NA_integer_", "NA_real_", "NA_character_", "nothing",
        "missing", "yes", "no", "Yes", "No", "Null", "inf", "nan",
    ]

    private static func list(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private static func code(
        _ id: String, _ name: String, ext: String = "", files: String = "", aliases: String = "", interpreters: String = "",
        line: [String] = ["//"], blocks: [LanguageDefinition.Block] = [cBlock], strings: [Str] = [dq, sq],
        keywords: String = "", constants extraConstants: String = "", types: String = "",
        configure: (inout Config) -> Void = { _ in }
    ) -> SyntaxLanguage {
        var config = Config()
        configure(&config)
        var words: [String: [String]] = [:]
        for word in list(keywords) {
            let isConstant = Self.constants.contains(word) || config.caseInsensitive && Self.constants.contains(word.lowercased())
            words[isConstant ? SyntaxKind.constant.rawValue : SyntaxKind.keyword.rawValue, default: []].append(word)
        }
        if !extraConstants.isEmpty {
            words[SyntaxKind.constant.rawValue, default: []].append(contentsOf: list(extraConstants))
        }
        if !types.isEmpty { words[SyntaxKind.builtin.rawValue] = list(types) }
        var prefixes: [String: String] = [:]
        for character in config.prefixes {
            prefixes[String(character)] = (config.prefixKinds[String(character)] ?? prefixKind(character)).rawValue
        }
        let options = LanguageDefinition.Options(
            caseInsensitive: config.caseInsensitive ? true : nil, capitalizedTypes: config.capitalizedTypes ? true : nil,
            commentAfterSpace: config.commentAfterSpace ? true : nil, keys: config.keys ? true : nil,
            sections: config.sections ? true : nil, bangMacros: config.bangMacros ? true : nil)
        let definition = LanguageDefinition(
            id: id, name: name, extensions: list(ext), fileNames: list(files), aliases: list(aliases),
            interpreters: list(interpreters), lineComments: line, blockComments: blocks, strings: strings.map(\.quote),
            words: words, prefixes: prefixes, wordCharacters: config.wordChars.isEmpty ? nil : config.wordChars,
            wordStartCharacters: config.wordStarts.isEmpty ? nil : config.wordStarts,
            options: options == LanguageDefinition.Options() ? nil : options)
        do {
            return SyntaxLanguage(definition, grammar: .code(try definition.compile()))
        } catch {
            fatalError("Built-in language \(error)") // covered by SyntaxLanguageTests
        }
    }

    private static func special(_ id: String, _ name: String, ext: String, aliases: String = "", _ grammar: Grammar) -> SyntaxLanguage {
        SyntaxLanguage(LanguageDefinition(id: id, name: name, extensions: list(ext), aliases: list(aliases)), grammar: grammar)
    }

    // MARK: C family

    private static let cKeywords = """
        auto break case char const continue default do double else enum extern float for goto if inline int long
        register restrict return short signed sizeof static struct switch typedef union unsigned void volatile while
        _Alignas _Alignof _Atomic _Bool _Complex _Generic _Imaginary _Noreturn _Static_assert _Thread_local
        bool true false NULL nullptr alignas alignof constexpr static_assert thread_local typeof
        """
    private static let cTypes = """
        size_t ssize_t ptrdiff_t intptr_t uintptr_t int8_t int16_t int32_t int64_t uint8_t uint16_t uint32_t uint64_t
        FILE wchar_t va_list
        """
    private static let cppKeywords = cKeywords + """
         and and_eq asm bitand bitor catch class compl concept consteval constinit const_cast co_await co_return
        co_yield decltype delete dynamic_cast explicit export friend mutable namespace new noexcept not not_eq operator
        or or_eq private protected public reinterpret_cast requires static_cast template this throw try typeid
        typename using virtual xor xor_eq override final import module char8_t char16_t char32_t
        """
    private static let objcKeywords = """
         self super nil Nil YES NO id instancetype SEL BOOL IMP Class nonatomic atomic strong weak copy assign
        readonly readwrite nullable nonnull __block __weak __strong __kindof
        """
    private static let cppStrings = [Str("R\"(", ")\"", escape: nil, multiline: true), dq, sq]

    static let c = code("c", "C", ext: "c", keywords: cKeywords, types: cTypes) {
        $0.prefixes = "#"
    }
    static let cpp = code("cpp", "C++", ext: "cpp cc cxx c++ hpp hh hxx h++ ipp inl tpp ixx cppm", aliases: "c++",
                          strings: cppStrings, keywords: cppKeywords, types: cTypes + " string vector map unique_ptr shared_ptr") {
        $0.prefixes = "#"
    }
    static let objectiveC = code("objective-c", "Objective-C", ext: "m", aliases: "objc objectivec",
                                 keywords: cKeywords + objcKeywords, types: cTypes) {
        $0.prefixes = "#@"
        $0.capitalizedTypes = true
    }
    /// Also used for `.h`, which may hold C, C++ or Objective-C.
    static let objectiveCpp = code("objective-cpp", "Objective-C++", ext: "mm h", aliases: "objc++ objective-c++",
                                   strings: cppStrings, keywords: cppKeywords + objcKeywords, types: cTypes) {
        $0.prefixes = "#@"
        $0.capitalizedTypes = true
    }
    static let csharp = code("csharp", "C#", ext: "cs csx", aliases: "c# cs",
                             strings: [Str("\"\"\"", escape: nil, multiline: true), Str("@\"", "\"", escape: nil, multiline: true), dq, sq],
                             keywords: """
        abstract as base bool break byte case catch char checked class const continue decimal default delegate do double
        else enum event explicit extern false finally fixed float for foreach goto if implicit in int interface internal is
        lock long namespace new null object operator out override params private protected public readonly ref return sbyte
        sealed short sizeof stackalloc static string struct switch this throw true try typeof uint ulong unchecked unsafe
        ushort using virtual void volatile while add alias and ascending async await by descending dynamic equals from get
        global group init into join let managed nameof nint not notnull nuint on or orderby partial record remove required
        select set unmanaged value var when where with yield file scoped
        """) {
        $0.prefixes = "#"
        $0.capitalizedTypes = true
    }

    // MARK: JVM

    private static let javaKeywords = """
        abstract assert boolean break byte case catch char class const continue default do double else enum extends final
        finally float for goto if implements import instanceof int interface long native new package private protected
        public return short static strictfp super switch synchronized this throw throws transient try void volatile while
        true false null var record sealed permits yield
        """
    static let java = code("java", "Java", ext: "java",
                           strings: [Str("\"\"\"", multiline: true), dq, sq], keywords: javaKeywords) {
        $0.prefixes = "@"
        $0.capitalizedTypes = true
    }
    static let kotlin = code("kotlin", "Kotlin", ext: "kt kts", aliases: "kt", blocks: [nestedBlock],
                             strings: [Str("\"\"\"", escape: nil, multiline: true), dq, sq], keywords: """
        as break class continue do else false for fun if in interface is null object package return super this throw true
        try typealias typeof val var when while by catch constructor delegate dynamic field file finally get import init
        param property receiver set setparam where actual abstract annotation companion const crossinline data enum expect
        external final infix inline inner internal lateinit noinline open operator out override private protected public
        reified sealed suspend tailrec vararg value
        """) {
        $0.prefixes = "@"
        $0.capitalizedTypes = true
    }
    static let scala = code("scala", "Scala", ext: "scala sc sbt", blocks: [nestedBlock],
                            strings: [Str("\"\"\"", escape: nil, multiline: true), dq, Str("'", charLiteral: true)], keywords: """
        abstract case catch class def do else extends false final finally for forSome if implicit import lazy match new
        null object override package private protected return sealed super this throw trait try true type val var while
        with yield given using enum export then end derives extension inline opaque transparent
        """) {
        $0.prefixes = "@"
        $0.capitalizedTypes = true
    }
    static let groovy = code("groovy", "Groovy", ext: "groovy gradle gvy", files: "jenkinsfile",
                             strings: [Str("\"\"\"", multiline: true), Str("'''", multiline: true), dq, sq],
                             keywords: javaKeywords + " def as in trait it") {
        $0.prefixes = "@"
        $0.capitalizedTypes = true
    }

    // MARK: Systems

    static let go = code("go", "Go", ext: "go", aliases: "golang",
                         strings: [Str("`", escape: nil, multiline: true), dq, sq], keywords: """
        break case chan const continue default defer else fallthrough for func go goto if import interface map package
        range return select struct switch type var true false nil iota
        """, types: """
        bool byte complex64 complex128 error float32 float64 int int8 int16 int32 int64 rune string uint uint8 uint16
        uint32 uint64 uintptr any comparable append cap clear close complex copy delete imag len make max min new panic
        print println real recover
        """)
    static let rust = code("rust", "Rust", ext: "rs", aliases: "rs", blocks: [nestedBlock],
                           strings: [Str("r#\"", "\"#", escape: nil, multiline: true), Str("r\"", "\"", escape: nil, multiline: true),
                                     Str("\"", multiline: true), Str("'", charLiteral: true)], keywords: """
        as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut
        pub ref return self Self static struct super trait true type union unsafe use where while abstract become box do
        final macro override priv try typeof unsized virtual yield
        """, types: "i8 i16 i32 i64 i128 isize u8 u16 u32 u64 u128 usize f32 f64 bool char str") {
        $0.capitalizedTypes = true
        $0.bangMacros = true
    }
    static let zig = code("zig", "Zig", ext: "zig zon", line: ["//"], blocks: [],
                          strings: [Str("\\\\", "", escape: nil), dq, sq], keywords: """
        addrspace align allowzero and anyframe anytype asm async await break callconv catch comptime const continue defer
        else enum errdefer error export extern fn for if inline linksection noalias noinline nosuspend opaque or orelse
        packed pub resume return struct suspend switch test threadlocal try union unreachable usingnamespace var volatile
        while true false null undefined
        """, types: """
        i8 i16 i32 i64 i128 isize u8 u16 u32 u64 u128 usize f16 f32 f64 f80 f128 bool void noreturn type anyerror
        anyopaque comptime_int comptime_float c_int c_uint c_long c_char
        """) {
        $0.prefixes = "@"
        $0.capitalizedTypes = true
    }
    static let swift = code("swift", "Swift", ext: "swift", blocks: [nestedBlock],
                            strings: [Str("#\"\"\"", "\"\"\"#", escape: nil, multiline: true), Str("#\"", "\"#", escape: nil),
                                      Str("\"\"\"", multiline: true), dq], keywords: """
        actor any as associatedtype async await borrowing break case catch class consume consuming continue convenience
        default defer deinit didSet do dynamic each else enum extension fallthrough false fileprivate final for func get
        guard if import in indirect infix init inout internal is isolated lazy let macro mutating nil nonisolated
        nonmutating open operator optional override package postfix precedencegroup prefix private protocol public repeat
        required rethrows return self Self sending set some static struct subscript super switch throw throws true try
        typealias unowned var weak where while willSet
        """) {
        $0.prefixes = "@#"
        $0.capitalizedTypes = true
    }
    static let dart = code("dart", "Dart", ext: "dart", blocks: [nestedBlock],
                           strings: [Str("\"\"\"", multiline: true), Str("'''", multiline: true), dq, sq], keywords: """
        abstract as assert async await base break case catch class const continue covariant default deferred do dynamic
        else enum export extends extension external factory false final finally for Function get hide if implements import
        in interface is late library mixin new null of on operator part required rethrow return sealed set show static
        super switch sync this throw true try type typedef var void when while with yield
        """) {
        $0.prefixes = "@"
        $0.capitalizedTypes = true
    }

    // MARK: Scripting

    static let python = code("python", "Python", ext: "py pyi pyw", files: "sconstruct sconscript", aliases: "py python3",
                             interpreters: "python", line: ["#"], blocks: [],
                             strings: [Str("\"\"\"", multiline: true), Str("'''", multiline: true), dq, sq], keywords: """
        and as assert async await break class continue def del elif else except False finally for from global if import in
        is lambda None nonlocal not or pass raise return True try while with yield match case self
        """, types: """
        int float complex str bytes bytearray bool list dict set frozenset tuple object type range slice memoryview print
        len open isinstance issubclass super property staticmethod classmethod enumerate zip map filter sorted reversed min
        max sum abs any all iter next repr hash id input format getattr setattr hasattr delattr vars dir callable round
        divmod pow chr ord bin hex oct
        """) {
        $0.prefixes = "@"
        $0.capitalizedTypes = true
    }
    static let ruby = code("ruby", "Ruby", ext: "rb rake gemspec ru podspec",
                           files: "gemfile rakefile podfile fastfile appfile brewfile vagrantfile guardfile dangerfile",
                           aliases: "rb", interpreters: "ruby", line: ["#"],
                           blocks: [LanguageDefinition.Block(open: "=begin", close: "=end", lineStart: true)],
                           strings: [Str("\"", multiline: true), Str("'", multiline: true), Str("`", multiline: true)], keywords: """
        BEGIN END alias and begin break case class def defined? do else elsif end ensure false for if in module next nil
        not or redo rescue retry return self super then true undef unless until when while yield require require_relative
        include extend attr_reader attr_writer attr_accessor private protected public raise lambda proc loop puts
        """) {
        $0.prefixes = "@:$"
        $0.prefixKinds = ["@": .variable]
        $0.wordChars = "?!"
        $0.capitalizedTypes = true
    }
    static let php = code("php", "PHP", ext: "php phtml php3 php4 php5 phps", interpreters: "php", line: ["//", "#"],
                          strings: [Str("\"", multiline: true), Str("'", multiline: true)], keywords: """
        abstract and array as break callable case catch class clone const continue declare default do echo else elseif
        empty enddeclare endfor endforeach endif endswitch endwhile enum eval exit extends final finally fn for foreach
        function global goto if implements include include_once instanceof insteadof interface isset list match namespace
        new or print private protected public readonly require require_once return static switch throw trait try unset use
        var while xor yield false true null self parent php $this
        """) {
        $0.caseInsensitive = true
        $0.wordChars = "$"
        $0.wordStarts = "$"
        $0.capitalizedTypes = true
    }
    static let perl = code("perl", "Perl", ext: "pl pm pod t psgi", interpreters: "perl", line: ["#"],
                           blocks: ["=pod", "=head1", "=head2", "=head3", "=begin", "=over"].map {
                               LanguageDefinition.Block(open: $0, close: "=cut", lineStart: true)
                           },
                           strings: [Str("\"", multiline: true), Str("'", multiline: true)], keywords: """
        my our local sub package use require no if elsif else unless while until for foreach do last next redo return and
        or not xor eq ne lt gt le ge cmp print printf say die warn eval defined undef wantarray BEGIN END qw q qq
        """) {
        $0.prefixes = "$@%"
        $0.prefixKinds = ["@": .variable]
    }
    static let lua = code("lua", "Lua", ext: "lua luau rockspec", interpreters: "lua luajit", line: ["--"],
                          blocks: [LanguageDefinition.Block(open: "--[[", close: "]]")],
                          strings: [Str("[[", "]]", escape: nil, multiline: true), dq, sq], keywords: """
        and break do else elseif end false for function goto if in local nil not or repeat return then true until while self
        """, types: """
        print pairs ipairs require type tostring tonumber setmetatable getmetatable pcall xpcall error assert select next
        rawget rawset unpack table string math os io coroutine
        """)
    static let r = code("r", "R", ext: "r", interpreters: "rscript", line: ["#"], blocks: [],
                        strings: [Str("\"", multiline: true), Str("'", multiline: true)], keywords: """
        if else repeat while function for in next break TRUE FALSE NULL Inf NaN NA NA_integer_ NA_real_ NA_character_
        return library require
        """, types: "c list vector matrix data.frame factor length print paste paste0 cat sum mean") {
        $0.wordChars = "."
    }
    static let julia = code("julia", "Julia", ext: "jl", aliases: "jl", interpreters: "julia", line: ["#"],
                            blocks: [LanguageDefinition.Block(open: "#=", close: "=#", nests: true)],
                            strings: [Str("\"\"\"", multiline: true), Str("\"", multiline: true), Str("'", charLiteral: true, notAfterValue: true)],
                            keywords: """
        baremodule begin break catch const continue do else elseif end export false finally for function global if import
        in isa let local macro module quote return struct true try using while where mutable abstract primitive type
        nothing missing
        """) {
        $0.prefixes = "@"
        $0.wordChars = "!"
        $0.capitalizedTypes = true
    }
    static let elixir = code("elixir", "Elixir", ext: "ex exs heex", aliases: "ex", interpreters: "elixir", line: ["#"], blocks: [],
                             strings: [Str("\"\"\"", multiline: true), Str("'''", multiline: true),
                                       Str("\"", multiline: true), Str("'", multiline: true)], keywords: """
        after alias and case catch cond def defp defmacro defmacrop defmodule defprotocol defimpl defstruct defdelegate
        defexception defguard do else end false fn for if import in nil not or quote raise receive require rescue true try
        unless unquote use when with
        """) {
        $0.prefixes = ":@"
        $0.wordChars = "?!"
        $0.capitalizedTypes = true
    }
    static let haskell = code("haskell", "Haskell", ext: "hs lhs", aliases: "hs", line: ["--"],
                              blocks: [LanguageDefinition.Block(open: "{-", close: "-}", nests: true)],
                              strings: [dq, Str("'", charLiteral: true, notAfterValue: true)], keywords: """
        case class data default deriving do else family forall foreign hiding if import in infix infixl infixr instance let
        mdo module newtype of proc qualified rec then type where
        """) {
        $0.wordChars = "'"
        $0.capitalizedTypes = true
    }
    static let clojure = code("clojure", "Clojure", ext: "clj cljs cljc edn", aliases: "clj", line: [";"], blocks: [],
                              strings: [Str("\"", multiline: true)], keywords: """
        def defn defn- defmacro defmulti defmethod defprotocol defrecord deftype fn let letfn loop recur if if-not when
        when-not cond condp case do doseq dotimes for while try catch finally throw ns require import use quote var new set!
        nil true false and or not
        """) {
        $0.prefixes = ":"
        $0.wordChars = "-?!*+<>=/."
    }

    // MARK: Web

    private static let jsKeywords = """
        async await break case catch class const continue debugger default delete do else export extends false finally for
        from function get if import in instanceof let new null of return set static super switch this throw true try typeof
        undefined var void while with yield as
        """
    private static let jsTypes = "console window document globalThis NaN Infinity require module exports"
    private static let jsStrings = [Str("`", multiline: true), dq, sq]
    static let javascript = code("javascript", "JavaScript", ext: "js mjs cjs jsx", aliases: "js node",
                                 interpreters: "node nodejs", strings: jsStrings, keywords: jsKeywords, types: jsTypes) {
        $0.prefixes = "@#"
        $0.wordChars = "$"
        $0.wordStarts = "$"
        $0.capitalizedTypes = true
    }
    static let typescript = code("typescript", "TypeScript", ext: "ts mts cts tsx", aliases: "ts",
                                 interpreters: "deno bun ts-node tsx", strings: jsStrings, keywords: jsKeywords + """
         abstract any asserts bigint boolean declare enum implements infer interface is keyof module namespace never number
        object override private protected public readonly satisfies string symbol type unique unknown accessor
        """, types: "console window document globalThis NaN Infinity require exports") {
        $0.prefixes = "@#"
        $0.wordChars = "$"
        $0.wordStarts = "$"
        $0.capitalizedTypes = true
    }
    static let css = code("css", "CSS", ext: "css", line: [], keywords: "important inherit initial unset revert auto none") {
        $0.prefixes = "@#"
        $0.wordChars = "-"
    }
    static let scss = code("scss", "SCSS", ext: "scss sass less", aliases: "sass less",
                           keywords: "important inherit initial unset revert auto none") {
        $0.prefixes = "@#$"
        $0.wordChars = "-"
    }
    static let html = special("html", "HTML", ext: "html htm xhtml vue svelte astro shtml", aliases: "vue svelte", .markup)
    static let xml = special("xml", "XML", ext: """
        xml plist svg xib storyboard entitlements xcscheme xcworkspacedata xsd xsl xslt rss atom csproj fsproj vbproj props \
        targets nuspec resx xaml wsdl opml
        """, aliases: "plist svg", .markup)

    // MARK: Shells

    static let shell = code("shell", "Shell", ext: "sh bash zsh ksh command bats",
                            files: ".bashrc .bash_profile .bash_login .bash_logout .zshrc .zprofile .zshenv .zlogin .zlogout .profile .kshrc .envrc pkgbuild",
                            aliases: "sh bash zsh console shellscript", interpreters: "sh bash zsh ksh dash ash",
                            line: ["#"], blocks: [],
                            strings: [Str("\"", multiline: true), Str("'", escape: nil, multiline: true), Str("`", multiline: true)],
                            keywords: """
        if then else elif fi case esac for select while until do done in function time coproc return exit break continue
        local export readonly declare typeset unset shift source alias eval exec set trap true false echo printf read cd test
        """) {
        $0.commentAfterSpace = true
        $0.prefixes = "$"
    }
    static let fish = code("fish", "Fish", ext: "fish", interpreters: "fish", line: ["#"], blocks: [],
                           strings: [Str("\"", multiline: true), Str("'", multiline: true)], keywords: """
        and begin break builtin case command continue else end for function if in not or return set switch while argparse
        status test true false echo string math
        """) {
        $0.commentAfterSpace = true
        $0.prefixes = "$"
    }
    static let powershell = code("powershell", "PowerShell", ext: "ps1 psm1 psd1", aliases: "ps1 pwsh", interpreters: "pwsh",
                                 line: ["#"], blocks: [LanguageDefinition.Block(open: "<#", close: "#>")],
                                 strings: [Str("@\"", "\"@", escape: nil, multiline: true), Str("@'", "'@", escape: nil, multiline: true),
                                           Str("\"", escape: "`", multiline: true), Str("'", escape: nil, multiline: true)],
                                 keywords: """
        begin break catch class continue data define do dynamicparam else elseif end enum exit filter finally for foreach
        from function hidden if in param process return static switch throw trap try until using var while workflow
        """) {
        $0.caseInsensitive = true
        $0.prefixes = "$"
        $0.wordChars = "-"
        $0.capitalizedTypes = true
    }

    // MARK: Data and configuration

    static let sql = code("sql", "SQL", ext: "sql psql mysql pgsql", line: ["--"],
                          strings: [Str("'", escape: nil, multiline: true), Str("\"", escape: nil), Str("`", escape: nil)], keywords: """
        add all alter and any as asc autoincrement auto_increment begin between by cascade case check column commit
        constraint create cross database default delete desc distinct drop else end exists explain foreign from full grant
        group having if in index inner insert intersect into is join key left like limit not null offset on or order outer
        primary procedure references replace returning revoke right rollback select set table then to transaction trigger
        truncate union unique update using values view when where with recursive over partition window true false
        """, types: """
        int integer smallint bigint tinyint decimal numeric float real double precision char varchar text blob boolean bool
        date time timestamp datetime interval json jsonb uuid serial bytea count sum avg min max coalesce nullif cast
        """) {
        $0.caseInsensitive = true
    }
    static let json = code("json", "JSON", ext: "json jsonc json5 geojson webmanifest har jsonl ndjson resolved",
                           files: ".babelrc .eslintrc .prettierrc .swcrc .jshintrc", aliases: "jsonc json5",
                           strings: [dq], keywords: "true false null")
    static let yaml = code("yaml", "YAML", ext: "yml yaml", files: ".clang-format .clang-tidy", aliases: "yml",
                           line: ["#"], blocks: [], strings: [dq, Str("'", escape: nil)],
                           constants: "true false null yes no on off True False Null TRUE FALSE NULL Yes No") {
        $0.commentAfterSpace = true
        $0.keys = true
        $0.prefixes = "&*"
        $0.wordChars = "-."
    }
    static let toml = code("toml", "TOML", ext: "toml", files: "cargo.lock pipfile poetry.lock uv.lock", line: ["#"], blocks: [],
                           strings: [Str("\"\"\"", multiline: true), Str("'''", escape: nil, multiline: true), dq, Str("'", escape: nil)],
                           keywords: "true false inf nan") {
        $0.keys = true
        $0.sections = true
        $0.wordChars = "-"
    }
    static let ini = code("ini", "INI", ext: "ini cfg conf properties desktop service",
                          files: ".editorconfig .gitconfig .gitmodules .npmrc .pylintrc .flake8 setup.cfg tox.ini",
                          aliases: "properties", line: [";", "#"], blocks: [], strings: [dq],
                          constants: "true false yes no on off") {
        $0.commentAfterSpace = true
        $0.keys = true
        $0.sections = true
        $0.wordChars = "-."
    }
    static let dotenv = code("dotenv", "Environment", ext: "env", files: ".env", line: ["#"], blocks: [],
                             strings: [Str("\"", multiline: true), Str("'", escape: nil, multiline: true)], keywords: "export") {
        $0.commentAfterSpace = true
        $0.keys = true
        $0.prefixes = "$"
        $0.wordChars = "-."
    }
    static let markdown = special("markdown", "Markdown", ext: "md markdown mdown mkd mkdn mdx", aliases: "md", .markdown)

    // MARK: Build files

    static let dockerfile = code("dockerfile", "Dockerfile", ext: "dockerfile containerfile", files: "dockerfile containerfile",
                                 aliases: "docker", line: ["#"], blocks: [], strings: [dq, sq], keywords: """
        from as run cmd label maintainer expose env add copy entrypoint volume user workdir arg onbuild stopsignal
        healthcheck shell
        """) {
        $0.caseInsensitive = true
        $0.commentAfterSpace = true
        $0.prefixes = "$"
    }
    static let makefile = code("makefile", "Makefile", ext: "mk mak make", files: "makefile gnumakefile bsdmakefile",
                               aliases: "make", interpreters: "make", line: ["#"], blocks: [], strings: [dq, sq], keywords: """
        ifeq ifneq ifdef ifndef else endif include sinclude define endef export unexport override vpath private
        """) {
        $0.keys = true
        $0.wordChars = "-./%"
    }
    static let cmake = code("cmake", "CMake", ext: "cmake", files: "cmakelists.txt", line: ["#"],
                            blocks: [LanguageDefinition.Block(open: "#[[", close: "]]")], strings: [Str("\"", multiline: true)],
                            keywords: """
        if elseif else endif foreach endforeach while endwhile function endfunction macro endmacro return break continue set
        unset option project cmake_minimum_required add_executable add_library add_subdirectory target_link_libraries
        target_include_directories target_compile_options target_compile_definitions find_package include install message
        list string file
        """) {
        $0.caseInsensitive = true
        $0.prefixes = "$"
    }
    static let diff = special("diff", "Diff", ext: "diff patch", aliases: "patch udiff", .diff)

    // MARK: Interface definitions and others

    static let graphql = code("graphql", "GraphQL", ext: "graphql gql graphqls", aliases: "gql", line: ["#"], blocks: [],
                              strings: [Str("\"\"\"", multiline: true), dq], keywords: """
        query mutation subscription fragment on type interface union enum scalar input schema extend directive implements
        repeatable true false null
        """) {
        $0.prefixes = "@$"
        $0.capitalizedTypes = true
    }
    static let protobuf = code("protobuf", "Protocol Buffers", ext: "proto", aliases: "proto", strings: [dq, sq], keywords: """
        syntax edition package import public weak option message enum service rpc returns repeated optional required map
        oneof reserved extensions extend stream to max true false
        """, types: """
        double float int32 int64 uint32 uint64 sint32 sint64 fixed32 fixed64 sfixed32 sfixed64 bool string bytes
        """) {
        $0.capitalizedTypes = true
    }
    static let terraform = code("terraform", "Terraform", ext: "tf tfvars hcl", aliases: "hcl tf", line: ["#", "//"],
                                strings: [dq], keywords: """
        resource variable output module provider data locals terraform moved import check true false null for in if each
        count depends_on lifecycle dynamic content
        """) {
        $0.keys = true
        $0.wordChars = "-"
    }
    static let latex = code("latex", "LaTeX", ext: "tex sty cls ltx dtx bib", aliases: "tex", line: ["%"], blocks: [],
                            strings: [Str("$$", multiline: true), Str("$", multiline: true)]) {
        $0.prefixes = "\\"
    }
    static let ignore = code("ignore", "Ignore List", ext: "gitignore dockerignore npmignore",
                             files: ".gitignore .dockerignore .npmignore .gitattributes .prettierignore .eslintignore .hgignore",
                             line: ["#"], blocks: [], strings: []) {
        $0.commentAfterSpace = true
        $0.prefixes = "!"
    }
}
