import Foundation

package struct PreviewLanguage: Equatable, Sendable {
    package let kind: String
    package let grammar: String?

    private static let extensions: [String: Self] = {
        let groups: [(String, String?, String)] = [
            ("Markdown", "markdown", "md markdown"), ("MDX", "mdx", "mdx"),
            ("Swift", "swift", "swift"), ("JavaScript", "javascript", "js cjs mjs"),
            ("JavaScript JSX", "jsx", "jsx"), ("TypeScript", "typescript", "ts mts cts"),
            ("TypeScript JSX", "tsx", "tsx"), ("JSON", "json", "json"), ("JSONC", "jsonc", "jsonc"),
            ("NDJSON", "jsonl", "ndjson jsonl"), ("YAML", "yaml", "yaml yml"), ("TOML", "toml", "toml"),
            ("シェルスクリプト", "shellscript", "sh bash zsh ksh"), ("Python", "python", "py pyi pyw"),
            ("Ruby", "ruby", "rb"), ("Rust", "rust", "rs"), ("Go", "go", "go"), ("Lua", "lua", "lua"),
            ("Perl", "perl", "pl pm t"), ("Just", "just", "just"),
            ("Kotlin", "kotlin", "kt kts"), ("Java", "java", "java"), ("C", "c", "c h"),
            ("C++", "cpp", "cpp cxx cc c++ hpp hh hxx"), ("Objective-C", "objective-c", "m"),
            ("Objective-C++", "objective-cpp", "mm"), ("SQL", "sql", "sql"), ("HTML", "html", "html htm"),
            ("XML", "xml", "xml xsd xsl"), ("SVG", "xml", "svg"), ("CSS", "css", "css"), ("SCSS", "scss", "scss"),
            ("Vue", "vue", "vue"), ("Svelte", "svelte", "svelte"), ("diff", "diff", "diff patch"),
            ("INI", "ini", "ini"), ("GraphQL", "graphql", "graphql gql"),
            ("Protocol Buffers", "proto", "proto"), ("Dart", "dart", "dart"),
            ("HCL", "hcl", "hcl"), ("Terraform", "terraform", "tf tfvars"), ("Makefile", "make", "mk"),
            ("文字列カタログ", "json", "xcstrings"), ("エンタイトルメント", "xml", "entitlements"),
            ("プロパティファイル", "properties", "properties"), ("PLSプレイリスト", "ini", "pls"),
            ("設定ファイル", nil, "conf cfg"), ("ロックファイル", nil, "lock"),
            ("SubRip字幕", nil, "srt"), ("WebVTT字幕", nil, "vtt"), ("Scenarist字幕", nil, "scc"),
            ("vCalendar", nil, "vcal vcs"), ("テキスト", nil, "txt"),
        ]
        return Dictionary(uniqueKeysWithValues: groups.flatMap { kind, grammar, names in
            names.split(separator: " ").map { (String($0), Self(kind: kind, grammar: grammar)) }
        })
    }()

    package static func file(_ url: URL) -> Self? {
        let name = url.lastPathComponent.lowercased()
        switch name {
        case "dockerfile", "containerfile": return Self(kind: "Dockerfile", grammar: "docker")
        case "makefile", "gnumakefile": return Self(kind: "Makefile", grammar: "make")
        case ".gitignore": return Self(kind: "Gitの無視設定", grammar: "gitignore")
        case ".ignore", ".rgignore": return Self(kind: "検索の無視設定", grammar: "gitignore")
        case ".gitattributes": return Self(kind: "Git属性", grammar: "gitattributes")
        case ".gitconfig", ".gitmodules": return Self(kind: "Git設定", grammar: "ini")
        case "justfile", ".justfile": return extensions["just"]
        case ".bashrc", ".bash_profile", ".bash_login", ".bash_logout", ".profile",
             ".zshrc", ".zprofile", ".zshenv", ".zlogin", ".zlogout": return extensions["sh"]
        case "gemfile", "rakefile", "brewfile", "podfile", "fastfile", "appfile", "vagrantfile",
             "guardfile", "capfile": return extensions["rb"]
        case ".editorconfig": return Self(kind: "EditorConfig", grammar: "ini")
        case "cargo.lock", "uv.lock", "poetry.lock": return Self(kind: "ロックファイル", grammar: "toml")
        default:
            if name == ".env" || name.hasPrefix(".env.") { return Self(kind: "環境変数の設定", grammar: "dotenv") }
            return extensions[url.pathExtension.lowercased()]
        }
    }

    package static func shebang(in text: String) -> Self? {
        guard text.hasPrefix("#!") else { return nil }
        let words = text.dropFirst(2).prefix { !$0.isNewline }.split(whereSeparator: \.isWhitespace)
        guard let command = words.first else { return nil }
        let executable = command.split(separator: "/").last
        let program = executable == "env" ? words.dropFirst().first { !$0.hasPrefix("-") && !$0.contains("=") } : executable
        guard let basename = program?.split(separator: "/").last else { return nil }
        // python3.12・perl5.38など、末尾の数値の版だけを外す。
        let name = basename.replacing(/-?[0-9]+(?:\.[0-9]+)*$/, with: "")
        switch name {
        case "sh", "bash", "zsh", "ksh": return extensions["sh"]
        case "python": return extensions["py"]
        case "perl": return extensions["pl"]
        case "ruby": return extensions["rb"]
        case "node", "nodejs": return extensions["js"]
        case "deno", "bun": return extensions["ts"]
        case "swift": return extensions["swift"]
        default: return nil
        }
    }
}
