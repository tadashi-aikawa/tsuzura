import Foundation
import Testing
@testable import TsuzuraCore

@Test func fileURLsRevealThePath() {
    let url = URL(filePath: "/Users/me/a b/メモ.md")
    #expect(ExternalOpenRequest(url: url) == .reveal("/Users/me/a b/メモ.md"))
}

@Test func editURLsOpenTheDecodedAbsolutePath() throws {
    let encoded = try #require(URL(string: "tsuzura://edit?path=%2FUsers%2Fme%2Fa%20b%2B%25%2F%E3%83%A1%E3%83%A2.md"))
    #expect(ExternalOpenRequest(url: encoded) == .edit("/Users/me/a b+%/メモ.md"))
    // 点で始まる名前は `.` `..` そのものではないので受ける。
    let dotted = try #require(URL(string: "tsuzura://edit?path=%2Ftmp%2F.config%2F..x%2F...md"))
    #expect(ExternalOpenRequest(url: dotted) == .edit("/tmp/.config/..x/...md"))
    // 根の直下の名前が結合文字で始まっても、先頭の `/` はバイトで見るので絶対パスとして受ける。
    let combining = try #require(URL(string: "tsuzura://edit?path=%2F%CC%81x.txt"))
    #expect(ExternalOpenRequest(url: combining) == .edit("/\u{301}x.txt"))
    let raw = try #require(URL(string: "TSUZURA://edit?path=/tmp/x.txt"))
    #expect(ExternalOpenRequest(url: raw) == .edit("/tmp/x.txt"))
}

@Test(arguments: [
    ("tsuzura://edit?path=/tmp/x.txt&line=1", 1),
    ("tsuzura://edit?line=12&path=/tmp/x.txt", 12),
    ("tsuzura://edit?path=%2Ftmp%2Fx.txt&line=999999999", 999_999_999),
]) func editURLsAcceptALineNumber(_ text: String, _ line: Int) throws {
    #expect(ExternalOpenRequest(url: try #require(URL(string: text))) == .edit("/tmp/x.txt", line: line))
}

@Test(arguments: [
    "line=0", "line=-1", "line=+1", "line=01", "line=1.5", "line=1e3", "line=1:2", "line=%201", "line=1%0A", "line=",
    "line", "line=abc", "line=%EF%BC%91", "line=1000000000", "line=1&line=2", "line=1&column=2", "column=2", "Line=1",
]) func malformedLineNumbersDiscardTheWholeURL(_ query: String) throws {
    let url = try #require(URL(string: "tsuzura://edit?path=/tmp/x.txt&" + query))
    #expect(ExternalOpenRequest(url: url) == nil)
}

@Test func viewURLsOpenTheDecodedAbsolutePath() throws {
    let encoded = try #require(URL(string: "tsuzura://view?path=%2FUsers%2Fme%2Fa%20b%2B%25%2F%E5%8B%95%E7%94%BB.mp4"))
    #expect(ExternalOpenRequest(url: encoded) == .view("/Users/me/a b+%/動画.mp4"))
}

@Test func malformedEditURLsAreIgnored() throws {
    for text in [
        "tsuzura://view?path=/tmp/x.png&line=3",
        "tsuzura://view?path=x.png",
        "tsuzura://view?path=/tmp/../x.png",
        "tsuzura://view/extra?path=/tmp/x.png",
        "tsuzura://user@view?path=/tmp/x.png",
        "tsuzura://view",
        "tsuzura://reveal?path=/tmp/x.txt",
        "tsuzura://edit/extra?path=/tmp/x.txt",
        "tsuzura://edit?path=tmp/x.txt",
        "tsuzura://edit?path=~/x.txt",
        "tsuzura://edit?path=",
        "tsuzura://edit",
        "tsuzura://edit?path=/tmp/a&path=/tmp/b",
        "tsuzura://edit?line=3",
        "tsuzura://edit?path=tmp/a&line=3",
        "tsuzura://edit?path=/tmp/link/../x.txt&line=3",
        "tsuzura://edit?path=/tmp/a%00b",
        "tsuzura://edit?path=/tmp/a#frag",
        "tsuzura://edit?path=/tmp/link/../x.txt",
        "tsuzura://edit?path=/tmp/./x.txt",
        "tsuzura://edit?path=/tmp/x/..",
        // `..` の次の名前が結合文字で始まっても、バイトの区切りで `..` を見つける。
        "tsuzura://edit?path=/tmp/link/..%2F%CC%81x.txt",
        "https://edit?path=/tmp/x.txt",
        "tsuzura://user@edit?path=/tmp/x.txt",
        "tsuzura://user:password@edit?path=/tmp/x.txt",
        "tsuzura://:password@edit?path=/tmp/x.txt",
        "tsuzura://@edit?path=/tmp/x.txt",
        "tsuzura://edit:123?path=/tmp/x.txt",
        "tsuzura://edit:123?path=/tmp/x.txt&line=2",
    ] {
        let url = try #require(URL(string: text))
        #expect(ExternalOpenRequest(url: url) == nil, "\(text)")
    }
}
