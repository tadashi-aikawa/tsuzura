import Foundation
import Testing
@testable import TsuzuraCore

@Test func previewLanguageUsesExtensionsAndExactFilenames() {
    for (name, grammar) in [
        ("a.SWIFT", "swift"), ("a.jsx", "jsx"), ("a.mts", "typescript"), ("a.tsx", "tsx"),
        ("a.MDX", "mdx"), ("a.ndjson", "jsonl"), ("a.xcstrings", "json"), ("a.entitlements", "xml"),
        ("a.hpp", "cpp"), ("a.mm", "objective-cpp"), ("a.tf", "terraform"), ("a.tfvars", "terraform"),
        ("a.md", "markdown"), ("Makefile", "make"), ("Dockerfile", "docker"), (".env.test", "dotenv"),
        (".editorconfig", "ini"), ("foo.properties", "properties"), ("a.pls", "ini"), ("Cargo.lock", "toml"),
        (".zshrc", "shellscript"), (".bash_profile", "shellscript"), (".zshenv", "shellscript"),
        ("Gemfile", "ruby"), ("Podfile", "ruby"), ("Fastfile", "ruby"), ("Justfile", "just"),
        (".gitconfig", "ini"), (".gitignore", "gitignore"), (".gitattributes", "gitattributes"),
    ] {
        #expect(PreviewLanguage.file(URL(filePath: name))?.grammar == grammar)
    }
    #expect(PreviewLanguage.file(URL(filePath: "a.vtt"))?.kind == "WebVTT字幕")
    #expect(PreviewLanguage.file(URL(filePath: "a.vtt"))?.grammar == nil)
    #expect(PreviewLanguage.file(URL(filePath: "a.unknown")) == nil)
    #expect(PreviewLanguage.shebang(in: "#!/usr/bin/env -S python3 -u\nprint(1)")?.grammar == "python")
    #expect(PreviewLanguage.shebang(in: "#!/bin/bash\nls")?.grammar == "shellscript")
    for (name, grammar) in [("python3.12", "python"), ("perl5.38.2", "perl"), ("ruby-3.4", "ruby"),
                            ("deno", "typescript"), ("bun", "typescript")] {
        #expect(PreviewLanguage.shebang(in: "#!/usr/bin/env -S \(name) run")?.grammar == grammar)
    }
    #expect(PreviewLanguage.shebang(in: "#!/usr/bin/python3wrapper") == nil)
    #expect(PreviewLanguage.shebang(in: "ordinary text\n#!/bin/sh") == nil)
}
