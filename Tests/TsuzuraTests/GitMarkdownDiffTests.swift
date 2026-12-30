import AppKit
import Testing
import WebKit
@testable import Tsuzura
@testable import TsuzuraCore

// 差分のWebViewはページのJavaScriptを無効にしているので、読み出しは描画を待ってから行う。
@MainActor
private func readMarkdown(_ view: GitView, _ script: String) async throws -> String {
    await view.diffLoading?.value
    try #require(!view.diff.isHidden, "\(view.statusMessage)")
    let value = try await view.diff.evaluateJavaScript(script)
    return try #require(value as? String)
}

// ファイルツリーの行をクリックして選ぶ。キーの回数で数えると、ツリーの並びが変わったときに別のファイルを指す。
@MainActor
private func choose(_ path: String, in view: GitView) async throws {
    await view.diffLoading?.value
    let index = try #require(view.state.files.firstIndex { $0.path == path }, "\(path)")
    if view.state.fileIndex != index {
        _ = try await view.diff.evaluateJavaScript("document.querySelector('[data-index=\"\(index)\"]').click()")
        try await waitFor { view.state.fileIndex == index }
    }
    await view.diffLoading?.value
}

private let kVKT: UInt16 = 17

@Suite(.enabled(if: GitWorktree.executable() != nil))
@MainActor struct GitMarkdownDiffTests {
    @Test func renderedDiffKeepsFormattingOnEachSide() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let file = root.appending(path: "format.md")
            try Data("追加と**解除**と斜体と~~取消~~とコード\n".utf8).write(to: file)
            try git(root, "add", "format.md")
            try git(root, "commit", "-qm", "format")
            try Data("**追加**と解除と*斜体*と取消と`コード`\n".utf8).write(to: file)
            let view = try await openGraph(browser, window)
            try await choose("format.md", in: view)
            let formatting = """
                [...document.querySelectorAll('.mdd-row.is-changed .msg-line-body')].map(line => {
                    const bold = line.querySelector('strong');
                    const heavier = Number(getComputedStyle(bold).fontWeight) > Number(getComputedStyle(line).fontWeight);
                    return [line.textContent, heavier, ...[...line.querySelectorAll('strong, em, del:not(.mark-del), code')]
                        .map(token => token.localName + '=' + token.textContent)].join(',');
                }).join('|')
                """
            let before = "追加と解除と斜体と取消とコード,true,strong=解除,del=取消"
            let after = "追加と解除と斜体と取消とコード,true,strong=追加,em=斜体,code=コード"
            #expect(try await readMarkdown(view, formatting) == "\(before)|\(after)")
            let highlights = """
                [...document.querySelectorAll('.mdd-row.is-changed .mdd-body')].map(body => {
                    const marks = [...body.querySelectorAll('.mark-ins, .mark-del')];
                    const background = getComputedStyle(body).backgroundColor;
                    const visible = color => color !== 'rgba(0, 0, 0, 0)' && color !== 'transparent';
                    const wordsOnly = !visible(background) && marks.every(mark => visible(getComputedStyle(mark).backgroundColor));
                    return [wordsOnly, marks[0]?.className, ...marks.map(mark => mark.textContent)].join(',');
                }).join('|')
                """
            let removed = "true,mark-del,追加,解除,斜体,取消,コード"
            let added = "true,mark-ins,追加,解除,斜体,取消,コード"
            #expect(try await readMarkdown(view, highlights) == "\(removed)|\(added)")

            try sendEditorKeys("s", in: window)
            try await waitFor { try await readMarkdown(view, "String(!!document.querySelector('.mdd.is-unified'))") == "true" }
            #expect(try await readMarkdown(view, formatting) == after)
            #expect(try await readMarkdown(view, highlights) == added)
        }
    }

    @Test func renderedDiffHighlightsOnlyAffectedWordsAndCells() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let file = root.appending(path: "format.md")
            try Data("""
                > 引用の駅
                > 同じ行

                > [!note] 題の駅
                > 本文

                | 場所 | 時刻 |
                | --- | --- |
                | 駅 | 正午 |

                集合は**駅**の北口
                """.utf8).write(to: file)
            try git(root, "add", "format.md")
            try git(root, "commit", "-qm", "format")
            try Data("""
                > 引用の**駅**
                > 同じ行

                > [!note] 題の**駅**
                > 本文

                | 場所 | 時刻 |
                | --- | --- |
                | **駅** | 正午 |

                集合は駅の南口
                """.utf8).write(to: file)
            let view = try await openGraph(browser, window)
            try await choose("format.md", in: view)
            let affected = """
                (() => {
                    const painted = el => !['transparent', 'rgba(0, 0, 0, 0)'].includes(getComputedStyle(el).backgroundColor);
                    const lines = document.querySelectorAll('.mdd-body.is-modified, .msg-quote .msg-line, .msg-callout-title');
                    if ([...lines].some(painted)) return 'unexpected line background';
                    const words = [...document.querySelectorAll('.msg-quote .msg-line, .msg-callout-title')]
                        .flatMap(line => [...line.querySelectorAll('.mark-ins, .mark-del')])
                        .filter(painted).map(el => (el.matches('.mark-ins') ? '+' : '-') + el.textContent);
                    const cells = [...document.querySelectorAll('.mdd-cell:not(.is-head)')]
                        .filter(painted).map(el => (el.matches('.is-cell-ins') ? '+' : '-') + el.textContent.trim());
                    return words.concat(cells).join(',');
                })()
                """
            #expect(try await readMarkdown(view, affected) == "-駅,+駅,-駅,+駅,-駅,+駅")
            try sendEditorKeys("s", in: window)
            try await waitFor { try await readMarkdown(view, "String(!!document.querySelector('.mdd.is-unified'))") == "true" }
            #expect(try await readMarkdown(view, affected) == "+駅,+駅,+駅")
            let mixed = try await readMarkdown(view, """
                (() => {
                    const body = [...document.querySelectorAll('.mdd-body')].find(el => el.textContent.includes('集合'));
                    return [!!body.querySelector('.mark-del'), body.querySelector('.mark-ins')?.textContent].join(',');
                })()
                """)
            #expect(mixed == "true,駅")
        }
    }

    @Test func renderedDiffKeepsParenthesesInLinkDestinations() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let file = root.appending(path: "links.md")
            try Data("[hoge](huga(ふが)) と [外](https://example.org/a(b))。\n".utf8).write(to: file)
            let view = try await openGraph(browser, window)
            try await choose("links.md", in: view)
            let links = try await readMarkdown(view, """
                [...document.querySelectorAll('.mdd .tok-link')].map(link => link.textContent).join(',')
                """)
            #expect(links == "hoge,外")
            #expect(try await readMarkdown(view, "document.querySelector('.mdd').textContent").contains("hoge と 外。"))
        }
    }

    @Test func renderedDiffTogglesWithTAndCoversFileKinds() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            func write(_ path: String, _ text: String) throws {
                try Data(text.utf8).write(to: root.appending(path: path))
            }
            try write("doc.md", "# 見出し\n\n- りんご\n- みかん\n")
            try write("gone.md", "# 消える\n")
            try write("old.md", "# 改名\n")
            try write("front.md", "---\ntitle: 前\ntags: a\n---\n# 本文\n")
            try write("style.md", "- a\n- b\n")
            try write("bin.md", "# bin\n")
            try write("x.swift", "let a = 1\n")
            try git(root, "add", ".")
            try git(root, "commit", "-qm", "markdown")
            try write("doc.md", "# 見出し\n\n- りんご\n- ぶどう\n")
            try write("added.md", "# 追加\n\n本文\n")
            try FileManager.default.removeItem(at: root.appending(path: "gone.md"))
            try git(root, "mv", "old.md", "moved.md")
            try write("front.md", "---\ntitle: 後\ntags: a\n---\n# 本文\n")
            try write("style.md", "* a\n* b\n")
            try write("image.md", "![代わりの字](https://example.com/x.png)\n\n![[pic.png]]\n")
            try Data([0x23, 0, 0x0a]).write(to: root.appending(path: "bin.md"))
            try Data(repeating: 0x61, count: 600_000).write(to: root.appending(path: "huge.md"))
            try write("x.swift", "let a = 2\n")
            try write("empty.md", "")
            try FileManager.default.createSymbolicLink(atPath: root.appending(path: "link.md").path,
                                                       withDestinationPath: "doc.md")
            let view = try await openGraph(browser, window)
            let mode = "document.querySelector('.view-mode .on').textContent"

            try await choose("doc.md", in: view)
            #expect(try await readMarkdown(view, "String(!!document.querySelector('.mdd') && !document.querySelector('.src'))") == "true")
            #expect(try await readMarkdown(view, "document.querySelector('.mdd ins').textContent") == "ぶどう")
            #expect(try await readMarkdown(view, "document.querySelector('.mdd del').textContent") == "みかん")
            #expect(try await readMarkdown(view, "document.querySelector('.mdd h1, .mdd .msg-h1').textContent").contains("見出し"))
            #expect(try await readMarkdown(view, mode) == "描画")

            // t は本文を取り直さずにソース差分と描画差分を行き来する。長押しでは切り替えない。
            let revision = view.state.revision
            try sendEditorKeys("t", in: window)
            try await waitFor { try await readMarkdown(view, "String(!!document.querySelector('.src'))") == "true" }
            #expect(try await readMarkdown(view, mode) == "ソース")
            #expect(view.state.revision == revision && !view.state.prefersRendered)
            try send("t", code: kVKT, isARepeat: true, to: window)
            #expect(!view.state.prefersRendered)

            // ソース差分で見ている間は、別のMarkdownへ移ってもソース差分のまま。
            try await choose("added.md", in: view)
            #expect(try await readMarkdown(view, "String(!!document.querySelector('.src') && !document.querySelector('.mdd'))") == "true")
            try sendEditorKeys("t", in: window)
            try await waitFor { try await readMarkdown(view, "String(!!document.querySelector('.mdd'))") == "true" }
            // 追加されたファイルは左に本文が無い。存在しない1行目の番号も出さない。
            #expect(try await readMarkdown(view, "String(document.querySelectorAll('.mdd-body.is-absent').length > 0)") == "true")
            #expect(try await readMarkdown(view, "document.querySelector('.mdd-row .mdd-num').textContent") == "")
            #expect(try await readMarkdown(view, "document.querySelector('.mdd').textContent").contains("追加"))

            try await choose("gone.md", in: view)
            #expect(try await readMarkdown(view, "String(!!document.querySelector('.mdd-gutter.is-removed'))") == "true")
            #expect(try await readMarkdown(view, "document.querySelector('.mdd').textContent").contains("消える"))

            // Markdownでないファイルでは t を受けず、表示も描画差分の状態も変えない。
            try await choose("x.swift", in: view)
            try sendEditorKeys("t", in: window)
            #expect(view.state.prefersRendered)
            #expect(try await readMarkdown(view, "String(!!document.querySelector('.src') && !document.querySelector('.view-mode'))") == "true")

            try await choose("front.md", in: view)
            #expect(try await readMarkdown(view, "document.querySelector('.mdd-meta .meta-new').textContent").contains("後"))
            #expect(try await readMarkdown(view, "document.querySelector('.mdd-meta .meta-old').textContent").contains("前"))
            #expect(try await readMarkdown(view, "String(!document.querySelector('.mdd-quiet, .mdd .is-changed'))") == "true")

            // 同じ見た目になる書き方の違いは差分にせず、ソースで確かめられることを言う。
            try await choose("style.md", in: view)
            #expect(try await readMarkdown(view, "document.querySelector('.mdd-quiet').textContent").contains("描画の上では変わっていません"))

            // リモートの画像と、その版に無い画像は代わりの字を出す。
            try await choose("image.md", in: view)
            try await waitFor {
                let image = try await readMarkdown(view, "document.querySelector('.mdd').textContent")
                return image.contains("代わりの字") && image.contains("pic.png")
            }
            #expect(try await readMarkdown(view, "String(document.querySelectorAll('img').length)") == "0")

            // 中身が同じMarkdownは、描画差分では一言に続けて本文を描き、ソース差分では一言だけを出す。
            let reason = "document.querySelector('.state').textContent"
            let quiet = "document.querySelector('.mdd-quiet').textContent"
            try await choose("moved.md", in: view)
            #expect(try await readMarkdown(view, quiet).contains("名前だけ"))
            #expect(try await readMarkdown(view, "document.querySelector('.mdd-body:not(.is-absent)').textContent").contains("改名"))
            try sendEditorKeys("t", in: window)
            try await waitFor { try await readMarkdown(view, "String(!document.querySelector('.mdd'))") == "true" }
            #expect(try await readMarkdown(view, reason).contains("名前だけ"))
            #expect(try await readMarkdown(view, "String(!document.querySelector('.src'))") == "true")
            try sendEditorKeys("t", in: window)
            try await waitFor { try await readMarkdown(view, "String(!!document.querySelector('.mdd'))") == "true" }
            try await choose("empty.md", in: view)
            #expect(try await readMarkdown(view, quiet).contains("中身は変わっていません"))
            #expect(try await readMarkdown(view, "String(document.querySelectorAll('.mdd-body.is-absent').length > 0)") == "true")

            // 読み取れないMarkdownでも t は Core の状態を替える。表示は理由のまま。
            try await choose("link.md", in: view)
            #expect(try await readMarkdown(view, reason).contains("読み取れません"))
            try sendEditorKeys("t", in: window)
            #expect(!view.state.prefersRendered)
            #expect(try await readMarkdown(view, reason).contains("読み取れません"))
            try sendEditorKeys("t", in: window)
            #expect(view.state.prefersRendered)

            try await choose("bin.md", in: view)
            #expect(try await readMarkdown(view, reason).contains("バイナリ"))
            try await choose("huge.md", in: view)
            #expect(try await readMarkdown(view, reason).contains("大きすぎる"))
        }
    }

    @Test func renderedDiffScrollsAndDropsStaleReplies() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let body = (1...200).map { "段落 \($0)\n" }.joined(separator: "\n")
            try Data(body.utf8).write(to: root.appending(path: "long.md"))
            try git(root, "add", ".")
            try git(root, "commit", "-qm", "long")
            // 変わらない区間は畳むので、変更を全体へ散らして、畳んだあとも画面より長くする。
            let edited = (1...200).map { $0 == 150 ? "段落 百五十\n" : $0 % 10 == 0 ? "段落 \($0) 改\n" : "段落 \($0)\n" }
                .joined(separator: "\n")
            try Data(edited.utf8).write(to: root.appending(path: "long.md"))
            let view = try await openGraph(browser, window)
            try await choose("long.md", in: view)
            let offset = "String(document.querySelector('.body').scrollTop)"
            let hundredFifty = "String([...document.querySelectorAll('.mdd ins')].some(ins => ins.textContent === '百五十'))"
            #expect(try await readMarkdown(view, "String(!!document.querySelector('.mdd'))") == "true")
            #expect(try await readMarkdown(view, offset) == "0")
            window.sendEvent(try editorKeyEvent("d", .control, "\u{4}", in: window))
            let half = try await readMarkdown(view, offset)
            #expect(half != "0")
            try sendEditorKeys("G", in: window)
            #expect(try await readMarkdown(view, offset) == half)
            try sendEditorKeys("gg", in: window)
            #expect(try await readMarkdown(view, offset) == half)
            window.sendEvent(try editorKeyEvent("u", .command, "u", in: window))
            #expect(try await readMarkdown(view, offset) == "0")

            // 古い要求への応答は描かない。描画差分のまま残る。
            let current = view.state.revision
            try await view.diff.runScript("await gitDiff.show(old, { message: 'obsolete' }, false)",
                                          arguments: ["old": current - 1])
            #expect(try await readMarkdown(view, "String(!!document.querySelector('.mdd') && !document.querySelector('.state'))") == "true")
            #expect(try await readMarkdown(view, hundredFifty) == "true")
            try await view.diff.runScript("await gitDiff.select('[]', old, -1, old, { message: 'obsolete' }, false)",
                                          arguments: ["old": current - 1])
            #expect(try await readMarkdown(view, "String(!!document.querySelector('.mdd') && !!document.querySelector('.file.on'))") == "true")

            // スクロールした後の t は本文を取り直さない。続けて押しても最後の向きにそろう。
            window.sendEvent(try editorKeyEvent("d", .control, "\u{4}", in: window))
            #expect(try await readMarkdown(view, offset) != "0")
            try sendEditorKeys("t", in: window)
            try await waitFor { try await readMarkdown(view, "String(!!document.querySelector('.src'))") == "true" }
            #expect(view.state.revision == current)
            try sendEditorKeys("ttt", in: window)
            try await waitFor { try await readMarkdown(view, "String(!!document.querySelector('.mdd'))") == "true" }
            #expect(view.state.prefersRendered && view.state.revision == current)
            #expect(try await readMarkdown(view, "document.querySelector('.view-mode .on').textContent") == "描画")
            #expect(try await readMarkdown(view, hundredFifty) == "true")
        }
    }

    // 行とファイルの移動に t を混ぜても、最後に描く向きは Core の状態にそろう。
    @Test func renderedToggleFollowsCoreAcrossMovesAndDimmedTree() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            func write(_ path: String, _ text: String) throws {
                try Data(text.utf8).write(to: root.appending(path: path))
            }
            for round in 1...3 {
                try write("a.md", "# A\n\n変更 \(round)\n")
                try write("b.md", "# B\n\n変更 \(round)\n")
                try git(root, "add", ".")
                try git(root, "commit", "-qm", "round \(round)")
            }
            try write("a.md", "# A\n\n作業中\n")
            try write("b.md", "# B\n\n作業中\n")
            let view = try await openGraph(browser, window)
            try await choose("a.md", in: view)
            let mode = "document.querySelector('.view-mode .on').textContent"
            @MainActor func settled() async throws {
                try await waitFor {
                    guard let index = view.state.fileIndex, view.state.content != nil else { return false }
                    let expected = view.state.prefersRendered ? "描画" : "ソース"
                    let shown = try await readMarkdown(view, """
                        [document.body.inert, \(mode), document.querySelector('.file.on')?.dataset.index].join(' ')
                        """)
                    return shown == "false \(expected) \(index)"
                }
                let kind = view.state.prefersRendered ? ".mdd" : ".src"
                #expect(try await readMarkdown(view, "String(!!document.querySelector('\(kind)'))") == "true")
            }
            for keys in ["tJ", "Jt", "tjt", "Kt", "tkJ", "jtK", "ttJj"] {
                try sendEditorKeys(keys, in: window)
                try await settled()
            }

            // 薄い表示の間の t は Core の状態だけを替え、表示は次の選択で差し替える。
            let before = view.state.prefersRendered
            let shown = try await readMarkdown(view, mode)
            try await view.diff.runScript("gitDiff.pending(revision)", arguments: ["revision": view.state.revision + 1])
            try sendEditorKeys("t", in: window)
            #expect(view.state.prefersRendered != before)
            #expect(try await readMarkdown(view, mode) == shown)
            try sendEditorKeys("R", in: window)
            try await settled()
        }
    }

    // 5,000行を超えるMarkdownは「表示する」まで計算しない。前後の t は Core の状態として運ぶ。
    @Test func deferredMarkdownKeepsToggleAcrossExplicitOpen() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let body = (1...5_001).map { "- 項目 \($0)\n" }.joined()
            try Data(body.utf8).write(to: root.appending(path: "many.md"))
            let view = try await openGraph(browser, window)
            try await choose("many.md", in: view)
            #expect(try await readMarkdown(view, "String(!!document.querySelector('.body-open'))") == "true")
            try sendEditorKeys("t", in: window)
            #expect(!view.state.prefersRendered)
            #expect(try await readMarkdown(view, "String(!!document.querySelector('.body-open'))") == "true")
            let previous = view.state.revision
            _ = try await view.diff.evaluateJavaScript("document.querySelector('.body-open').click()")
            try await waitFor { view.state.revision > previous }
            try await waitFor { try await readMarkdown(view, "String(!!document.querySelector('.src'))") == "true" }
            #expect(try await readMarkdown(view, "document.querySelector('.view-mode .on').textContent") == "ソース")
            try sendEditorKeys("t", in: window)
            // 5,001行の箇条書きを左右に並べると描く要素の数の上限を超えるので、理由とソース差分の案内を出す。
            try await waitFor {
                try await readMarkdown(view, "document.querySelector('.mdd-limit')?.textContent ?? ''").contains("本文が長いため")
            }
            #expect(try await readMarkdown(view, "document.querySelector('.view-mode .on').textContent") == "描画")
            try sendEditorKeys("t", in: window)
            try await waitFor { try await readMarkdown(view, "String(!!document.querySelector('.src') && !document.querySelector('.mdd-view'))") == "true" }
        }
    }

    // 描画差分の計算量の上限。超えたら理由を出してソース差分を案内し、上限の内側は描く。
    @Test func renderedDiffStopsAtBudgetAndShowsSlowWait() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            func write(_ path: String, _ text: String) throws {
                try Data(text.utf8).write(to: root.appending(path: path))
            }
            // 決まった並びの別物の文字列(種ごとに違う)
            func noise(_ length: Int, _ seed: UInt32) -> String {
                let chars = Array("あいうえおかきくけこabcdefghij 、。")
                var state = seed
                return String((0..<length).map { _ in
                    state = state &* 1_103_515_245 &+ 12_345
                    return chars[Int((state >> 8) % UInt32(chars.count))]
                })
            }
            func table(_ rows: Int) -> String {
                (["|見出し|", "|-|"] + (0..<rows).map { _ in "||" }).joined(separator: "\n") + "\n"
            }
            try write("paragraph.md", noise(9_000, 1) + "\n")
            try write("small.md", noise(1_000, 3) + "\n\n" + table(3))
            try write("cells.md", "# 表\n")
            try write("slow.md", (1...1_001).map { "- 行 \($0)\n" }.joined())
            try write("wide.md", "前\n")
            try write("edge.md", "前\n")
            try write("long.md", String(repeating: "あ", count: 16_385) + "\n")
            try git(root, "add", ".")
            try git(root, "commit", "-qm", "base")
            try git(root, "mv", "long.md", "long-moved.md")
            try write("paragraph.md", noise(9_000, 2) + "\n")
            try write("small.md", noise(1_000, 4) + "\n\n" + table(4))
            // 列の最も多い行に合わせると、短い本文でも数千のセルになる。
            try write("cells.md", "# 表\n\n|" + String(repeating: "a|", count: 100) + "\n|"
                      + String(repeating: "-|", count: 100) + "\n" + (0..<100).map { _ in "||" }.joined(separator: "\n") + "\n")
            try write("slow.md", (1...1_001).map { "- 書き換えた行 \($0)\n" }.joined())
            // 16,384字を超える行はCoreが断る。ちょうどの長さは描く。
            try write("wide.md", "前\n" + String(repeating: "あ", count: 16_385) + "\n")
            try write("edge.md", "前\n" + String(repeating: "あ", count: 16_384) + "\n")
            let view = try await openGraph(browser, window)
            let limit = "document.querySelector('.mdd-limit')?.textContent ?? ''"

            try await choose("paragraph.md", in: view)
            let work = try await readMarkdown(view, limit)
            #expect(work.contains("上限を超える") && work.contains("t でソース差分"))
            try sendEditorKeys("t", in: window)
            try await waitFor { try await readMarkdown(view, "String(!!document.querySelector('.src'))") == "true" }
            try sendEditorKeys("t", in: window)
            try await waitFor { try await readMarkdown(view, limit).contains("上限を超える") }

            try await choose("cells.md", in: view)
            #expect(try await readMarkdown(view, limit).contains("表のセル"))

            try await choose("small.md", in: view)
            #expect(try await readMarkdown(view, "String(!!document.querySelector('.mdd-table') && !document.querySelector('.mdd-limit'))") == "true")

            try await choose("wide.md", in: view)
            let wide = try await readMarkdown(view, limit)
            // 判定はUTF-16の数なので、利用者が数える字数と食い違わないよう数を出さない。
            #expect(wide.contains("長い行があるため") && !wide.contains("16,384") && wide.contains("t でソース差分"))
            try sendEditorKeys("t", in: window)
            try await waitFor { try await readMarkdown(view, "String(!!document.querySelector('.src'))") == "true" }
            try sendEditorKeys("t", in: window)
            try await waitFor { try await readMarkdown(view, limit).contains("長い行") }
            try await choose("edge.md", in: view)
            #expect(try await readMarkdown(view, "String(!!document.querySelector('.mdd-gutter.is-added') && !document.querySelector('.mdd-limit'))") == "true")

            // 改名だけなら、ソース差分も一言だけなので t を案内せず、一言を残す。
            try await choose("long-moved.md", in: view)
            #expect(try await readMarkdown(view, "document.querySelector('.mdd-quiet')?.textContent ?? ''").contains("名前だけが変わりました"))
            let moved = try await readMarkdown(view, limit)
            #expect(moved.contains("長い行があるため") && !moved.contains("t でソース差分"))
            // 「描画」「ソース」のツールチップも本文と同じ条件で t を案内しない。
            #expect(try await readMarkdown(view, "document.querySelector('.view-mode')?.title ?? 'none'") == "")

            // 1,000行を超える本文は、待ちの表示を塗ってから描く。
            try await view.diff.runScript("""
                globalThis.sawWait = false;
                new MutationObserver(() => {
                    if (document.querySelector('.body > .state')?.textContent === '表示しています…') globalThis.sawWait = true;
                }).observe(document.body, { childList: true, subtree: true, characterData: true });
                """, arguments: [:])
            try await choose("slow.md", in: view)
            try await waitFor { try await readMarkdown(view, "String(!!document.querySelector('.mdd'))") == "true" }
            // 監視は描画と同じコンテンツワールドに置いたので、同じワールドで読む。
            let saw = try await view.diff.callAsyncJavaScript("return globalThis.sawWait", arguments: [:], in: nil,
                                                               contentWorld: .defaultClient)
            #expect(saw as? Bool == true)
            #expect(try await readMarkdown(view, "String(!document.querySelector('.mdd-limit'))") == "true")

            // 待ちの表示の間に t が続いても、最初の t の前のスクロール位置へ戻す。
            // キーの間隔は揃わないので、待ちの表示が出たのを確かめてから2回目を呼ぶ。
            window.sendEvent(try editorKeyEvent("d", .control, "\u{4}", in: window))
            let top = try await readMarkdown(view, "String(document.querySelector('.body').scrollTop)")
            #expect(top != "0")
            let toggled = try await view.diff.callAsyncJavaScript("""
                const first = gitDiff.view(false, revision);
                await new Promise(resolve => setTimeout(resolve, 0));
                const waited = document.querySelector('.body > .state')?.textContent ?? '';
                await Promise.all([first, gitDiff.view(true, revision)]);
                return [waited, !!document.querySelector('.mdd'), document.querySelector('.body').scrollTop].join(' ');
                """, arguments: ["revision": view.state.revision], in: nil, contentWorld: .defaultClient)
            #expect(toggled as? String == "表示しています… true \(top)")

            // 待ちの表示の間に行を移ったら、待ちが明けても古い本文を描かない。
            let dropped = try await view.diff.callAsyncJavaScript("""
                const first = gitDiff.view(false, revision);
                await new Promise(resolve => setTimeout(resolve, 0));
                gitDiff.pending(revision + 1);
                await first;
                return [!!document.querySelector('.src'), !!document.querySelector('.mdd'),
                        document.querySelector('.body > .state')?.textContent ?? ''].join(' ');
                """, arguments: ["revision": view.state.revision], in: nil, contentWorld: .defaultClient)
            #expect(dropped as? String == "false false 表示しています…")
            try sendEditorKeys("R", in: window)
            try await waitFor {
                try await readMarkdown(view, "String(!document.body.inert && !!document.querySelector('.mdd'))") == "true"
            }
        }
    }

    // 描く要素の数は描く前に見積もり、上限を超えたら描かずに理由を出す。改名だけなら t を案内しない。
    @Test func renderedDiffStopsAtElementLimitAndEstimatesDrawnElements() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            func write(_ path: String, _ text: String) throws {
                try Data(text.utf8).write(to: root.appending(path: path))
            }
            // 変わらない行は畳むので、3,760行の末尾の1行の変更は描く。
            let flat = String(repeating: "a\n", count: 3_760)
            // 表は1つのブロックなので畳めない。末尾に1行を足すと、表を丸ごと描く。
            let table = "| a | b | c | d | e |\n|---|---|---|---|---|\n"
                + (0..<900).map { "| \($0) | 2 | 3 | 4 | 5 |\n" }.joined()
            // frontmatterのバーは畳まない。改名だけでも全キーを描く。
            let keys = "---\n" + (0..<20_000).map { "key\($0): 値\($0)\n" }.joined() + "---\n本文\n"
            let mixed = """
                ---
                title: 前
                tags:
                  - a
                ---
                # 見出し

                - [ ] ラベル: **太字** と [リンク](https://example.com/) と `code`
                  - 入れ子 ![画像](https://example.com/a.png) と [[ノート|別名]]
                1. 番号付き[^n]

                > [!note] 題
                > 中身 *斜体*
                >
                > | a | b |
                > |---|---|
                > | 1 | 2 |

                > 引用
                > > 入れ子の引用

                | 列1 | 列2 | 列3 |
                |---|---|---|
                | 1 | 2 | 3 |
                | 4 | 5 | 6 |

                ```js
                const a = 1;
                const b = 2;
                ```

                <ul>
                <li>項目<br>続き</li>
                <li>二つ目</li>
                </ul>

                [^n]: 脚注の定義

                """
            try write("flat.md", flat)
            try write("table.md", table)
            try write("mixed.md", mixed)
            try write("moved.md", keys)
            try git(root, "add", ".")
            try git(root, "commit", "-qm", "base")
            try git(root, "mv", "moved.md", "moved-renamed.md")
            try write("flat.md", flat + "b\n")
            try write("table.md", table + "| 900 | 2 | 3 | 4 | 5 |\n")
            try write("mixed.md", mixed
                .replacingOccurrences(of: "title: 前", with: "title: 後")
                .replacingOccurrences(of: "- [ ] ラベル", with: "- [x] ラベル")
                .replacingOccurrences(of: "| 4 | 5 | 6 |", with: "| 4 | 5 | 6 |\n| 7 | 8 | 9 |")
                .replacingOccurrences(of: "const b = 2;", with: "const b = 3;")
                .replacingOccurrences(of: "中身 *斜体*", with: "中身 *斜体* を足す"))
            let view = try await openGraph(browser, window)
            let limit = "document.querySelector('.mdd-limit')?.textContent ?? ''"
            let tooltip = "document.querySelector('.view-mode')?.title ?? 'none'"

            try await choose("flat.md", in: view)
            #expect(try await readMarkdown(view, "String(!!document.querySelector('.mdd-gap') && !document.querySelector('.mdd-limit'))") == "true")

            try await choose("table.md", in: view)
            let flatLimit = try await readMarkdown(view, limit)
            #expect(flatLimit.contains("本文が長いため") && flatLimit.contains("t でソース差分"))
            #expect(try await readMarkdown(view, "String(!document.querySelector('.mdd'))") == "true")
            #expect(try await readMarkdown(view, tooltip).contains("t で描画差分"))

            // 見積もりは実際に描いた要素より少なくならない。
            try await choose("mixed.md", in: view)
            let counts = try await readMarkdown(view, """
                (() => {
                    const view = document.querySelector('.mdd-view');
                    return [Number(view.dataset.elements), view.querySelectorAll('*').length].join(' ');
                })()
                """).split(separator: " ").compactMap { Int($0) }
            try #require(counts.count == 2)
            #expect(counts[0] >= counts[1] && counts[1] > 100, "\(counts)")
            #expect(try await readMarkdown(view, "String(!document.querySelector('.mdd-limit'))") == "true")

            // 改名だけで上限に当たったら、本文もツールチップも t を案内しない。
            let mode = "document.querySelector('.view-mode .on')?.textContent ?? ''"
            try await choose("moved-renamed.md", in: view)
            let moved = try await readMarkdown(view, limit)
            #expect(moved.contains("本文が長いため") && !moved.contains("t でソース差分"))
            #expect(try await readMarkdown(view, tooltip) == "")
            // ソース差分へ切り替えても、同じ本文の間は案内しない。
            try sendEditorKeys("t", in: window)
            try await waitFor { try await readMarkdown(view, mode) == "ソース" }
            #expect(try await readMarkdown(view, tooltip) == "")
            // ソース差分を選んだまま開き直しても、描画差分を描く前から案内しない(6周目のレビュー)。
            try await choose("mixed.md", in: view)
            #expect(try await readMarkdown(view, tooltip).contains("t で描画差分"))
            try await choose("moved-renamed.md", in: view)
            #expect(try await readMarkdown(view, mode) == "ソース")
            #expect(try await readMarkdown(view, tooltip) == "")
            try sendEditorKeys("t", in: window)
            try await waitFor { try await readMarkdown(view, limit).contains("本文が長いため") }
        }
    }

    // 記法・置き場所・変え方の組ごとに、見積もりが実際にWebKitで描いた要素の数を下回らない。
    @Test func renderedDiffEstimateCoversDrawnElementsForEachNotation() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            try Data("a\n".utf8).write(to: root.appending(path: "a.md"))
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            let json = String(decoding: try JSONEncoder().encode(view.state.files), as: UTF8.self)
            let result = try await view.diff.callAsyncJavaScript(
                markdownEstimateScript, arguments: ["json": json, "revision": view.state.revision],
                in: nil, contentWorld: .defaultClient)
            let lines = try #require(result as? [String])
            let checked = lines.filter { $0.hasPrefix("ok ") }.count
            let under = lines.filter { $0.hasPrefix("under ") }
            #expect(under.isEmpty, "\(under.joined(separator: "\n"))")
            // 組の大半は描いて突き合わせる。上限で止まるのはレビューの入力だけ。
            #expect(checked >= 300, "\(checked)")
            #expect(lines.filter { $0.hasPrefix("limit ") } == ["limit 6周目のレビューのHTMLリスト"])
        }
    }

    // 変更の無い区間を畳み、クリックで開く。開いた区間はCoreが持ち、開くと上限を超える区間は開かない。
    @Test func renderedDiffFoldsUnchangedRangesAndOpensThemThroughCore() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            func write(_ path: String, _ text: String) throws {
                try Data(text.utf8).write(to: root.appending(path: path))
            }
            let sections = (0..<20).map { "## 節 \($0)\n\n本文 \($0)\n" }.joined(separator: "\n")
            // 片側512 KiBの内側に収める短い行で、3万行のコードブロックを作る。
            let code = "```\n" + (0..<30_000).map { "v\($0)\n" }.joined() + "```\n"
            try write("sections.md", sections)
            try write("code.md", code)
            try git(root, "add", ".")
            try git(root, "commit", "-qm", "base")
            try write("sections.md", sections.replacingOccurrences(of: "本文 10\n", with: "本文 10 を直す\n"))
            try write("code.md", code.replacingOccurrences(of: "v15000\n", with: "v15000 changed\n"))
            let view = try await openGraph(browser, window)
            let gaps = "String(document.querySelectorAll('.mdd-gap').length)"

            try await choose("sections.md", in: view)
            #expect(try await readMarkdown(view, gaps) == "2")
            #expect(try await readMarkdown(view, "document.querySelector('.mdd-gap').textContent.trim()").contains("変更のない 10 節"))
            // 続けて2本をクリックすると、2本目は1本目が開く前の開き方で数えた要求なのでCoreが断る。開いても文書は替わらない。
            // 断っても本文は消さず、今の開いた区間で描き直す(2段目のレビューの6)。
            let document = view.state.document
            _ = try await view.diff.evaluateJavaScript("""
                (() => { const bars = [...document.querySelectorAll('.mdd-gap')]; bars[0].click(); bars[1].click(); })()
                """)
            try await waitFor { view.state.expandedFolds.count == 1 }
            try await waitFor { try await readMarkdown(view, gaps) == "1" }
            #expect(view.state.document == document)
            #expect(try await readMarkdown(view, "String(!document.querySelector('.mdd-limit') && !!document.querySelector('.mdd'))") == "true")
            #expect(try await readMarkdown(view, "String(document.body.textContent.includes('本文 0'))") == "true")
            // t でソース差分にして戻っても、開いた区間は開いたまま。
            try sendEditorKeys("t", in: window)
            try await waitFor { try await readMarkdown(view, "String(!!document.querySelector('.src'))") == "true" }
            try sendEditorKeys("t", in: window)
            try await waitFor { try await readMarkdown(view, gaps) == "1" }

            // 3万行のコードブロックの1行変更は、中を畳んで描く。開くと上限を超える区間は開かずに理由を出す。
            try await choose("code.md", in: view)
            #expect(view.state.expandedFolds.isEmpty)
            try await waitFor { try await readMarkdown(view, "String(document.querySelectorAll('.mdd-code-fold').length)") == "2" }
            #expect(try await readMarkdown(view, "String(!document.querySelector('.mdd-limit'))") == "true")
            // 畳んだ形でも、見積もりは実際に描いた要素より少なくならない。
            #expect(try await readMarkdown(view, """
                (() => {
                    const view = document.querySelector('.mdd-view');
                    return String(Number(view.dataset.elements) >= view.querySelectorAll('*').length);
                })()
                """) == "true")
            _ = try await view.diff.evaluateJavaScript("document.querySelector('.mdd-code-fold').click()")
            try await waitFor { view.statusMessage.contains("開きません") }
            #expect(view.statusMessage.contains("t でソース差分"))
            #expect(view.state.expandedFolds.isEmpty)
            #expect(try await readMarkdown(view, "String(document.querySelectorAll('.mdd-code-fold').length)") == "2")

            // ファイルを移ると開いた区間を捨てる。
            try await choose("sections.md", in: view)
            #expect(view.state.expandedFolds.isEmpty)
            #expect(try await readMarkdown(view, gaps) == "2")

            // j の連打で2つの区間をまたぐ。先の展開で行数が変わっても最後の移動先を開く。
            try await waitFor { view.state.outline == .hidden }
            try sendEditorKeys("\t", in: window)
            try await waitFor { try await readMarkdown(view, "document.querySelector('.side-tabs [aria-selected=true]').textContent") == "見出し" }
            try await view.diff.runScript("for (let i = 0; i < 12; i++) gitDiff.heading('next', doc)", arguments: ["doc": view.state.document])
            try await waitFor { view.state.expandedFolds.count == 2 }
            try await waitFor { try await readMarkdown(view, "document.querySelector('.outline [aria-current]')?.textContent.trim() ?? ''") == "節 11" }

            // 改名だけの本文では、開けない理由に t の案内を付けない(2段目のレビューの9)。
            try git(root, "add", ".")
            try git(root, "commit", "-qm", "next")
            try git(root, "mv", "code.md", "moved.md")
            view.reload(automatically: true)
            try await waitFor { view.state.files.map(\.path) == ["moved.md"] }
            try await choose("moved.md", in: view)
            try await waitFor { try await readMarkdown(view, "String(document.querySelectorAll('.mdd-code-fold').length)") == "1" }
            _ = try await view.diff.evaluateJavaScript("document.querySelector('.mdd-code-fold').click()")
            try await waitFor { view.statusMessage == "開くと本文が長すぎるため、この区間は開きません" }
        }
    }

    // 重い本文の待ちの間に t を入力しても、ファイルツリーの選択行は表示範囲へ移る。
    @Test func selectedTreeRowScrollsIntoViewWhenToggledDuringWait() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            for index in 0..<100 {
                try Data("# \(index)\n".utf8).write(to: root.appending(path: String(format: "f%02d.md", index)))
            }
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            #expect(view.state.files.count == 100)
            let json = String(decoding: try JSONEncoder().encode(view.state.files), as: UTF8.self)
            // 96番目を重い本文として選び、待ちの表示が出たのを確かめてから t を呼ぶ。
            let result = try await view.diff.callAsyncJavaScript("""
                const scroller = document.querySelector('.side-scroll');
                scroller.scrollTop = 0;
                const data = { oldText: '# 前\\n', newText: '# 後\\n', markdown: true,
                               oldMissing: false, newMissing: false, slow: true };
                const first = gitDiff.select(json, revision, 95, revision, data, true);
                await new Promise(resolve => setTimeout(resolve, 0));
                const waited = document.querySelector('.body > .state')?.textContent ?? '';
                await Promise.all([first, gitDiff.view(false, revision)]);
                const row = document.querySelector('.file.on').getBoundingClientRect();
                const box = scroller.getBoundingClientRect();
                return [waited, document.querySelector('.file.on').dataset.index, scroller.scrollTop > 0,
                        row.top >= box.top && row.bottom <= box.bottom, !!document.querySelector('.src')].join(' ');
                """, arguments: ["json": json, "revision": view.state.revision], in: nil, contentWorld: .defaultClient)
            #expect(result as? String == "表示しています… 95 true true true")
        }
    }

    @Test(arguments: [false, true])
    func sidebarEndsOpenFoldedHeadingsUnlessOverTheDrawingLimit(overLimit: Bool) async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let file = root.appending(path: "edges.md")
            let lines = (1...(overLimit ? 5000 : 10)).map { "line \($0)\n\n" }.joined()
            func write(_ word: String) throws {
                try Data("## A\n\n\(lines)## B\n\n\(word)\n\n## C\n\n\(word)\n\n## D\n\n\(lines)".utf8).write(to: file)
            }
            try write("old")
            try git(root, "add", ".")
            try git(root, "commit", "-qm", "edges")
            try write("new")
            let view = try await openGraph(browser, window)
            try await waitFor { view.state.outline == .hidden }
            let here = "document.querySelector('.outline [aria-current]')?.textContent.trim() ?? ''"
            try sendEditorKeys("\tG", in: window)
            try await waitFor { try await readMarkdown(view, here) == (overLimit ? "C" : "D") }
            #expect(view.state.expandedFolds.count == (overLimit ? 0 : 1))
            try sendEditorKeys("gg", in: window)
            try await waitFor { try await readMarkdown(view, here) == (overLimit ? "B" : "A") }
            #expect(view.state.expandedFolds.count == (overLimit ? 0 : 2))
        }
    }

    @Test func imageFilesAreShownSideBySide() async throws {
        func png(_ size: Int) throws -> Data {
            let image = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            return try #require(image.representation(using: .png, properties: [:]))
        }
        func svg(_ size: Int) -> Data {
            Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(size)\" height=\"\(size)\"><rect width=\"\(size)\" height=\"\(size)\"/></svg>\n".utf8)
        }
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            try png(2).write(to: root.appending(component: "pic.png"))
            try png(3).write(to: root.appending(component: "gone.png"))
            try svg(5).write(to: root.appending(component: "draw.svg"))
            try git(root, "add", ".")
            try git(root, "commit", "-qm", "images")
            try png(4).write(to: root.appending(component: "pic.png"))
            try FileManager.default.removeItem(at: root.appending(component: "gone.png"))
            try svg(6).write(to: root.appending(component: "draw.svg"))
            try Data(repeating: 0, count: 4 * 1024 * 1024 + 1).write(to: root.appending(component: "huge.png"))
            try Data("not an image".utf8).write(to: root.appending(component: "broken.png"))
            let view = try await openGraph(browser, window)
            @MainActor func widths() async throws -> String? {
                try await view.diff.callAsyncJavaScript("""
                    const images = [...document.querySelectorAll('.pair img')];
                    await Promise.all(images.map(image => image.decode().catch(() => {})));
                    return images.map(image => image.naturalWidth).join(' ');
                    """, arguments: [:], in: nil, contentWorld: .defaultClient) as? String
            }
            let text = "document.querySelector('.pair').textContent"

            // 左は変更前(HEAD)、右は作業ツリーの画像。寸法と容量を添え、変更のかたまりの件数は出さない。
            try await choose("pic.png", in: view)
            try await waitFor { try await widths() == "2 4" }
            let shown = try await readMarkdown(view, text)
            #expect(shown.contains("2×2") && shown.contains("4×4") && shown.contains(" B"))
            #expect(try await readMarkdown(view, "String(!document.querySelector('.hunk-count') && !!document.querySelector('.layout-mode'))") == "true")
            // 1列にすると縦に積む。
            try sendEditorKeys("s", in: window)
            try await waitFor { try await readMarkdown(view, "String(!!document.querySelector('.pair.unified'))") == "true" }
            try sendEditorKeys("s", in: window)

            try await choose("gone.png", in: view)
            try await waitFor { try await widths() == "3" }
            #expect(try await readMarkdown(view, text).contains("この版にはありません"))

            // 上限を超える画像は読まずに理由を出し、画像として描けないファイルは描けなかったと言う。
            try await choose("huge.png", in: view)
            #expect(try await readMarkdown(view, text).contains("4 MB を超えるため表示しません"))
            #expect(try await widths() == "")
            try await choose("broken.png", in: view)
            try await waitFor { try await readMarkdown(view, text).contains("画像として読めませんでした") }

            // SVGは t で画像とソース差分を切り替える。
            let mode = "document.querySelector('.view-mode .on').textContent"
            try await choose("draw.svg", in: view)
            try await waitFor { try await widths() == "5 6" }
            #expect(try await readMarkdown(view, mode) == "画像")
            try sendEditorKeys("t", in: window)
            try await waitFor { try await readMarkdown(view, "String(!!document.querySelector('.src') && !document.querySelector('.pair'))") == "true" }
            #expect(try await readMarkdown(view, mode) == "ソース")
            // ソース差分へ切り替えている間も、SVG以外の画像は並べる。
            try await choose("pic.png", in: view)
            try await waitFor { try await widths() == "2 4" }
            try await choose("draw.svg", in: view)
            _ = try await view.diff.evaluateJavaScript("document.querySelector('.view-mode button:not(.on)').click()")
            try await waitFor { try await widths() == "5 6" }

            // 自動更新で作業ツリーの画像が替われば読み直す。
            try await choose("pic.png", in: view)
            try png(7).write(to: root.appending(component: "pic.png"))
            view.reload(automatically: true)
            try await waitFor { try await widths() == "2 7" }

            // ソース差分を出せない大きなSVGは並べるだけで、t と「画像・ソース」を出さない。
            // 本文が同じ「大きすぎる」のままでも、上限の内へ縮めば自動更新で並べ直す(Astraのレビューの1)。
            let small = svg(9)
            let padded = { (bytes: Int) in small + Data(repeating: 0x20, count: bytes - small.count) }
            try padded(5 * 1024 * 1024).write(to: root.appending(component: "big.svg"))
            view.reload(automatically: true)
            try await waitFor { view.state.files.contains { $0.path == "big.svg" } }
            // ソース差分へ切り替えている間も並べる。
            try await choose("draw.svg", in: view)
            try sendEditorKeys("t", in: window)
            #expect(!view.state.prefersRendered)
            try await choose("big.svg", in: view)
            try await waitFor { try await readMarkdown(view, text).contains("4 MB を超えるため表示しません") }
            #expect(try await readMarkdown(view, "String(!document.querySelector('.view-mode'))") == "true")
            try sendEditorKeys("t", in: window)
            #expect(!view.state.prefersRendered)
            try padded(600_000).write(to: root.appending(component: "big.svg"))
            view.reload(automatically: true)
            try await waitFor { try await widths() == "9" }

            // コミットを選ぶと、そのコミットと第1親の版を並べる。最初のコミットの旧側は無い。
            try sendEditorKeys("J", in: window)
            try await waitFor { if case .commit = view.state.selection { true } else { false } }
            try await choose("pic.png", in: view)
            try await waitFor { try await widths() == "2" }
        }
    }

    // i で並べる・差分・切り替えを巡る。差分は変わった画素を数え、切り替えは Space で新旧を入れ替える。
    @Test func imageModesHighlightChangedPixelsAndFlip() async throws {
        func png(red: Bool) throws -> Data {
            let image = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            for x in 0..<4 { for y in 0..<4 { image.setColor(.white, atX: x, y: y) } }
            if red { image.setColor(NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1), atX: 1, y: 1) }
            return try #require(image.representation(using: .png, properties: [:]))
        }
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            try png(red: false).write(to: root.appending(component: "pic.png"))
            try git(root, "add", ".")
            try git(root, "commit", "-qm", "image")
            try png(red: true).write(to: root.appending(component: "pic.png"))
            try png(red: true).write(to: root.appending(component: "added.png"))
            let view = try await openGraph(browser, window)
            let mode = "document.querySelector('.image-mode .on')?.textContent ?? ''"
            let label = "document.querySelector('.pair .label').textContent"

            try await choose("pic.png", in: view)
            try await waitFor { try await readMarkdown(view, "String(document.querySelectorAll('.pair img').length)") == "2" }
            #expect(try await readMarkdown(view, mode) == "並べる")

            // 差分の強調。1枚にまとめ、並べ方のボタンは出さない。キャンバスで画素を読めることも確かめる。
            try sendEditorKeys("i", in: window)
            #expect(browser.gitImageMode == .highlight)
            try await waitFor {
                try await readMarkdown(view, "document.querySelector('.pair.single .meta').textContent") == "変わった画素 1(6.3%)"
            }
            #expect(try await readMarkdown(view, "String(!document.querySelector('.layout-mode'))") == "true")
            // 1枚で見せている間は s の並べ方が効かないので、共有の値も変えない(Astraのレビューの1)。
            let layout = browser.gitDiffLayout
            try sendEditorKeys("s", in: window)
            #expect(browser.gitDiffLayout == layout)

            // 交互に切り替え。変更後から見せ、x とクリックで入れ替える。
            try sendEditorKeys("i", in: window)
            try await waitFor { try await readMarkdown(view, label) == "変更後" }
            try sendEditorKeys("x", in: window)
            try await waitFor { try await readMarkdown(view, label) == "変更前" }
            _ = try await view.diff.evaluateJavaScript("document.querySelector('.stage.flip').click()")
            try await waitFor { try await readMarkdown(view, label) == "変更後" }

            // バーのクリックも i と同じ経路で変える。
            _ = try await view.diff.evaluateJavaScript("[...document.querySelectorAll('.image-mode button')].find(b => b.textContent === '差分').click()")
            try await waitFor { browser.gitImageMode == .highlight }

            // 片側しか無い画像では並べるだけで、見せ方を選ばせない。i は受けず、共有の値も変えない。
            try await choose("added.png", in: view)
            try await waitFor { try await readMarkdown(view, "String(document.querySelectorAll('.pair img').length)") == "1" }
            #expect(try await readMarkdown(view, "String(!document.querySelector('.image-mode'))") == "true")
            try sendEditorKeys("i", in: window)
            #expect(browser.gitImageMode == .highlight)
        }
    }

    @Test func renderedDiffShowsEachVersionsLocalImages() async throws {
        func png(_ size: Int) throws -> Data {
            let image = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            return try #require(image.representation(using: .png, properties: [:]))
        }
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let docs = root.appending(component: "docs")
            try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
            let markdown = "# 画像\n\n![説明](logo.png)\n\n![[face.png]]\n\n![遠く](https://example.invalid/r.png)\n\n本文\n"
            try Data(markdown.utf8).write(to: docs.appending(component: "doc.md"))
            try png(2).write(to: docs.appending(component: "logo.png"))
            try png(3).write(to: root.appending(component: "face.png"))
            try git(root, "add", ".")
            try git(root, "commit", "-qm", "base")
            try Data(markdown.replacingOccurrences(of: "本文", with: "本文を直す").utf8)
                .write(to: docs.appending(component: "doc.md"))
            try png(4).write(to: docs.appending(component: "logo.png"))
            let view = try await openGraph(browser, window)
            try await choose("docs/doc.md", in: view)
            #expect(try await readMarkdown(view, "String(!!document.querySelector('.mdd'))") == "true")
            // 左は変更前(HEAD)、右は作業ツリーの画像。Wikiリンクの埋め込みはルートから探す。リモートは字のまま。
            let widths = try await view.diff.callAsyncJavaScript("""
                const images = [...document.querySelectorAll('.mdd img')];
                await Promise.all(images.map(image => image.decode().catch(() => {})));
                return [images.map(image => image.naturalWidth).join(' '),
                        String(document.querySelector('.mdd').textContent.includes('遠く'))];
                """, arguments: [:], in: nil, contentWorld: .defaultClient)
            #expect(widths as? [String] == ["2 4 3 3", "true"])
            @MainActor func shown() async throws -> String? {
                try await view.diff.callAsyncJavaScript("""
                    const images = [...document.querySelectorAll('.mdd img')];
                    await Promise.all(images.map(image => image.decode().catch(() => {})));
                    return images.map(image => image.naturalWidth).join(' ');
                    """, arguments: [:], in: nil, contentWorld: .defaultClient) as? String
            }
            // 自動更新で一覧と本文が同じでも、作業ツリーの画像が替われば画像だけを読み直す(2段目のレビューの7)。
            try png(6).write(to: docs.appending(component: "logo.png"))
            view.reload(automatically: true)
            try await waitFor { try await shown() == "2 6 3 3" }
            // 画像の知らせをWebが受け取れなかった(古い要求として断った)場合も、次の自動更新で追いつく(2周目の6)。
            try png(8).write(to: docs.appending(component: "logo.png"))
            _ = try await view.diff.callAsyncJavaScript("document.body.inert = true", arguments: [:], in: nil,
                                                        contentWorld: .defaultClient)
            view.reload(automatically: true)
            await view.loading?.value
            await view.diffLoading?.value
            _ = try await view.diff.callAsyncJavaScript("document.body.inert = false", arguments: [:], in: nil,
                                                        contentWorld: .defaultClient)
            #expect(try await shown() == "2 6 3 3")
            view.reload(automatically: true)
            try await waitFor { try await shown() == "2 8 3 3" }
            try png(6).write(to: docs.appending(component: "logo.png"))
            view.reload(automatically: true)
            try await waitFor { try await shown() == "2 6 3 3" }
            // 一覧のあとに HEAD が動いたら、旧側も新しい比較元から読む。一覧は同じ(doc.md と logo.png の変更)。
            try png(7).write(to: docs.appending(component: "logo.png"))
            try git(root, "add", "docs/logo.png")
            try git(root, "commit", "-qm", "image")
            try png(6).write(to: docs.appending(component: "logo.png"))
            view.reload(automatically: true)
            try await waitFor { try await shown() == "7 6 3 3" }
            #expect(view.state.selection == .uncommitted)

            // 読めない画像は、その画像だけを代替テキストにする(2段目のレビューの2)。
            try Data(markdown.replacingOccurrences(of: "本文", with: "本文を直す\n\n![無い](none.png)").utf8)
                .write(to: docs.appending(component: "doc.md"))
            view.reload(automatically: true)
            try await waitFor { try await readMarkdown(view, "String(document.body.textContent.includes('無い'))") == "true" }
            try await waitFor { try await shown() == "7 6 3 3" }

            // コミットを選ぶと、そのコミットと第1親の版を読む。
            let rows = view.state.rows.count
            try git(root, "add", ".")
            try git(root, "commit", "-qm", "next")
            try png(5).write(to: docs.appending(component: "logo.png"))
            try sendEditorKeys("R", in: window)
            try await waitFor { view.state.rows.count == rows + 1 }
            try sendEditorKeys("J", in: window)
            try await waitFor { if case .commit = view.state.selection { true } else { false } }
            try await choose("docs/doc.md", in: view)
            try await waitFor { try await shown() == "7 6 3 3" }
        }
    }

    // 実機確認の不具合: Wikiリンクの短縮形の画像が、Markdownのフォルダにもルートにも変更ファイル一覧にも無いと
    // 代替テキストになった。その版のツリーから名前で引く。形は owlery の agents/obsidia/オブシディア.md。
    @Test func renderedDiffFindsWikiImagesByNameAnywhereInTheVersion() async throws {
        func png(_ size: Int) throws -> Data {
            let image = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            return try #require(image.representation(using: .png, properties: [:]))
        }
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let note = root.appending(path: "agents/obsidia")
            let images = root.appending(path: "shared/images/members")
            for folder in [note, images] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            try png(2).write(to: images.appending(component: "stand.png"))
            try png(3).write(to: images.appending(component: "bust.png"))
            try png(4).write(to: images.appending(component: "face.png"))
            try Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="5" height="5"><rect width="5" height="5"/></svg>"#.utf8)
                .write(to: images.appending(component: "radar.svg"))
            let table = "| 立ち絵 | バストアップ | 顔絵 |\n| --- | --- | --- |\n| ![[stand.png]] | ![[bust.png]] | ![[face.png]] |\n"
            let before = "# オブシディア\n\n\(table)\n## 能力チャート\n\n![[radar.svg]]\n"
            try Data(before.utf8).write(to: note.appending(component: "note.md"))
            try git(root, "add", ".")
            try git(root, "commit", "-qm", "base")
            // 表のあとに短縮形の1行を足す。画像はどれも変更ファイル一覧に無い。
            // 見出しも直し、SVGの前の変わらない区間をバーに畳ませない。
            let after = before.replacingOccurrences(of: "\n## 能力チャート", with: "\n![[bust.png]]\n\n## 能力チャートの説明")
            try Data(after.utf8).write(to: note.appending(component: "note.md"))
            let view = try await openGraph(browser, window)
            try await choose("agents/obsidia/note.md", in: view)
            @MainActor func shown() async throws -> String? {
                try await view.diff.callAsyncJavaScript("""
                    const images = [...document.querySelectorAll('.mdd img')];
                    await Promise.all(images.map(image => image.decode().catch(() => {})));
                    return images.map(image => image.naturalWidth).sort((a, b) => a - b).join(' ');
                    """, arguments: [:], in: nil, contentWorld: .defaultClient) as? String
            }
            // 変わらない区間のバーを開いてから数える。
            @MainActor func openGaps() async throws {
                try await waitFor {
                    try await readMarkdown(view, """
                        String((() => { const bars = [...document.querySelectorAll('.mdd-gap')]; bars.forEach(bar => bar.click()); return bars.length; })())
                        """) == "0"
                }
            }
            try await openGaps()
            // 旧側の表の3つとSVG、新側の表の3つと足した1行とSVG。SVGも画像として出る。
            try await waitFor { try await shown() == "2 2 3 3 3 4 4 5 5" }
            // 作業ツリーで同じ名前のより近いファイルが増えたら、自動更新で新しい側をそのファイルで描き直す。
            // 未追跡のファイルは一覧に出るので、一覧が替わって文書が進む。同じ名前の変更が2件あると変更ファイル一覧には
            // 結ばれない(写した元の `markEmbedChanges`)ので、旧側はHEADのツリー、新しい側は作業ツリーから名前で引く。
            let document = view.state.document
            let other = root.appending(path: "agents/other")
            let far = root.appending(path: "zzz/far")
            for folder in [other, far] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            try png(6).write(to: other.appending(component: "face.png"))
            try png(7).write(to: far.appending(component: "face.png"))
            view.reload(automatically: true)
            try await waitFor { view.state.document != document }
            try await choose("agents/obsidia/note.md", in: view)
            try await openGaps()
            try await waitFor { try await shown() == "2 2 3 3 3 4 5 5 6" }

            // コミットの行では、そのコミットのツリーから引く。作業ツリーだけにある近いファイルは使わない。
            try git(root, "add", "agents/obsidia/note.md")
            try git(root, "commit", "-qm", "next")
            let rows = view.state.rows.count
            try sendEditorKeys("R", in: window)
            try await waitFor { view.state.rows.count == rows + 1 }
            #expect(view.state.selection == .uncommitted)
            try sendEditorKeys("J", in: window)
            try await waitFor { if case .commit = view.state.selection { true } else { false } }
            try await choose("agents/obsidia/note.md", in: view)
            try await openGaps()
            try await waitFor { try await shown() == "2 2 3 3 3 4 4 5 5" }
        }
    }

    // 2段目のレビュー(2周目)の2: 一覧が同じまま本文だけが替わる自動更新では、前の文書の画像の数を引き継がない。
    @Test func renderedDiffCountsImagesAgainWhenOnlyTheBodyChanges() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let docs = root.appending(component: "docs")
            try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
            let image = try #require(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            let png = try #require(image.representation(using: .png, properties: [:]))
            for name in (0..<40).flatMap({ ["a\($0).png", "b\($0).png"] }) {
                try png.write(to: docs.appending(component: name))
            }
            // 画像の行はどれも説明を変え、畳まずに新旧を並べる。
            func markdown(_ prefix: String, _ note: String) -> String {
                (0..<40).map { "![\(prefix)\($0) \(note)](\(prefix)\($0).png)" }.joined(separator: "\n\n") + "\n"
            }
            try Data(markdown("a", "本文").utf8).write(to: docs.appending(component: "doc.md"))
            try git(root, "add", ".")
            try git(root, "commit", "-qm", "base")
            try Data(markdown("a", "本文を直す").utf8).write(to: docs.appending(component: "doc.md"))
            let view = try await openGraph(browser, window)
            try await choose("docs/doc.md", in: view)
            @MainActor func decoded() async throws -> Int? {
                try await view.diff.callAsyncJavaScript("""
                    const images = [...document.querySelectorAll('.mdd img')];
                    await Promise.all(images.map(image => image.decode().catch(() => {})));
                    return images.filter(image => image.naturalWidth > 0).length;
                    """, arguments: [:], in: nil, contentWorld: .defaultClient) as? Int
            }
            // 新旧80件のうち、本文の順で数えた64件を読む。
            try await waitFor { try await decoded() == GitImageLoader.documentImages }
            let document = view.state.document
            // 一覧(doc.md の変更)は同じまま、新しい側の本文だけが別の画像を指す。
            try Data(markdown("b", "本文を直す").utf8).write(to: docs.appending(component: "doc.md"))
            view.reload(automatically: true)
            try await waitFor { view.state.document != document }
            try await waitFor { try await readMarkdown(view, "String(!!document.querySelector('.mdd img[alt^=\"b0 \"]'))") == "true" }
            try await waitFor { try await decoded() == GitImageLoader.documentImages }
        }
    }

    // 2段目のレビュー(2周目)の3: 畳んだ区間を開く要求が自動更新をまたいで届いても、替わる前の本文で数えた要求は受けない。
    @Test func renderedDiffRefusesExpandCountedOnTheBodyBeforeAnAutomaticRefresh() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            func plain(_ changed: Int) -> String {
                (0..<5_000).map { $0 == changed ? "x\($0) changed" : "x\($0)" }.joined(separator: "\n\n") + "\n"
            }
            try Data(plain(-1).utf8).write(to: root.appending(path: "plain.md"))
            try git(root, "add", ".")
            try git(root, "commit", "-qm", "base")
            try Data(plain(50).utf8).write(to: root.appending(path: "plain.md"))
            let view = try await openGraph(browser, window)
            try await choose("plain.md", in: view)
            try await waitFor { try await readMarkdown(view, "String(document.querySelectorAll('.mdd-gap').length)") == "2" }
            // 1本目のバーのクリックを、Coreへ届く前に止めておく。
            let held = try await view.diff.callAsyncJavaScript("""
                const handler = window.webkit.messageHandlers.diffAction;
                const held = [];
                handler.postMessage = message => held.push(message);
                document.querySelector('.mdd-gap').click();
                delete handler.postMessage;
                return JSON.stringify(held);
                """, arguments: [:], in: nil, contentWorld: .defaultClient) as? String
            let message = try #require(held)
            #expect(message.contains("\"expand\""))
            // 変わった行を後ろへ移す。一覧と開いた区間(空)は同じまま、本文だけが替わる。
            let document = view.state.document
            try Data(plain(4_500).utf8).write(to: root.appending(path: "plain.md"))
            view.reload(automatically: true)
            try await waitFor { view.state.document != document }
            try await waitFor { try await readMarkdown(view, "String(document.body.textContent.includes('x4500 changed'))") == "true" }
            _ = try await view.diff.callAsyncJavaScript(
                "window.webkit.messageHandlers.diffAction.postMessage(JSON.parse(held)[0])",
                arguments: ["held": message], in: nil, contentWorld: .defaultClient)
            // 止めておいた要求が届いて処理されるのを待つ。
            try await Task.sleep(for: .milliseconds(200))
            #expect(view.state.expandedFolds.isEmpty)
            #expect(try await readMarkdown(view, "String(!document.querySelector('.mdd-limit') && !!document.querySelector('.mdd'))") == "true")
            #expect(try await readMarkdown(view, "String(document.querySelectorAll('.mdd-gap').length)") == "2")
        }
    }

    // 表のセルが折り返したら行が伸び、どのセルの文字も次の行へはみ出さない。左右の同じ行は同じ高さにそろう。
    // WebKitでは、行が自分で行トラックを持つと、折り返したセルの高さが表の行トラックに届かず、次の行と重なっていた。
    @Test func renderedDiffTableRowsGrowWithWrappedCells() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let long = String(repeating: "brunella の cli/ で deno task build を流し、できた brunella を PATHに通す。", count: 3)
            func table(_ version: String, added: String = "") -> String {
                """
                | 道具 | 版 | 入れ方 |
                | --- | --- | --- |
                | Node.js | 24.22.3 | mise で mise install。版は mise.toml |
                | Bruno CLI | \(version) | task e2e:install。e2e/package.json のとおりに入る |
                | Brunella CLI | 0.10.0 以上 | \(long) |
                \(added)| Bruno Report Viewer | - | bruno-report-viewer をcloneし、bun ci と bun run build を流す |

                """
            }
            try Data(table("4.3.0").utf8).write(to: root.appending(path: "tools.md"))
            try git(root, "add", ".")
            try git(root, "commit", "-qm", "tools")
            // 片側にしか無い行は、反対側の空の行も同じ高さで並ぶ。
            try Data(table("4.4.0", added: "| pg | 8.23.1 | \(long) |\n").utf8).write(to: root.appending(path: "tools.md"))
            let view = try await openGraph(browser, window)
            try await choose("tools.md", in: view)
            // セルの中身の下端が、セルの下端と次の行の上端を越えない。越えたセルを「側:行:列:越えた量」で返す。
            let overlaps = """
                (() => {
                  const sides = [...document.querySelectorAll('.mdd-table .mdd-side')];
                  if (!sides.length) return 'no table';
                  const wrapped = sides.some(side => [...side.querySelectorAll('.mdd-cell-body')]
                    .some(body => body.getClientRects().length > 1));
                  if (!wrapped) return 'no wrap';
                  const found = [];
                  sides.forEach((side, s) => {
                    const rows = [...side.querySelectorAll('.mdd-tr')];
                    rows.forEach((row, r) => {
                      const next = Math.min(...[...(rows[r + 1]?.querySelectorAll('.mdd-cell') ?? [])]
                        .map(cell => cell.getBoundingClientRect().top));
                      [...row.querySelectorAll('.mdd-cell')].forEach((cell, c) => {
                        if (cell.classList.contains('is-absent')) return;
                        const box = cell.getBoundingClientRect();
                        const body = cell.querySelector('.mdd-cell-body').getBoundingClientRect();
                        const over = Math.max(body.bottom - box.bottom, body.bottom - next);
                        if (over > 0.5) found.push(`${s}:${r}:${c}:${over.toFixed(1)}`);
                      });
                    });
                  });
                  return found.join(' ');
                })()
                """
            let aligned = """
                (() => {
                  const [old, now] = [...document.querySelectorAll('.mdd-table .mdd-side')]
                    .map(side => [...side.querySelectorAll('.mdd-tr')].map(row => {
                      const box = row.getBoundingClientRect();
                      return `${box.top},${box.height}`;
                    }));
                  return String(old.length === 6 && old.join(' ') === now.join(' '));
                })()
                """
            for width in [1100.0, 760.0] {
                window.setContentSize(NSSize(width: width, height: 600))
                window.contentView?.layoutSubtreeIfNeeded()
                // 前の幅のまま測らないよう、ページの幅が新しい幅に届き、表が折り返すまで待つ。
                let expected = String(Int(view.diff.bounds.width))
                try await waitFor {
                    let page = try await readMarkdown(view, "String(window.innerWidth)")
                    let found = try await readMarkdown(view, overlaps)
                    return page == expected && !["no table", "no wrap"].contains(found)
                }
                #expect(try await readMarkdown(view, overlaps) == "", "\(width)")
                #expect(try await readMarkdown(view, aligned) == "true", "\(width)")            }
        }
    }

    // mermaidのフェンスはPeleの図をデータURLの `<img>` で描く。左は変更前、右は変更後の図で、
    // 描けない図はコードブロックに戻す。図の中のリンクと画像は読みに行かず、外観を変えると描き直す。
    @Test func renderedDiffDrawsMermaidFencesAsEachVersionsFigure() async throws {
        let server = try PreviewHTTPProbe()
        defer { server.stop() }
        let probe = try await server.url()
        _ = try await URLSession.shared.data(from: probe)
        try await withBrowser { browser, window in
            window.appearance = NSAppearance(named: .aqua)
            let root = try repository(browser.activePane)
            let remote = probe.absoluteString
            func markdown(_ to: String) -> String {
                """
                # 図

                \(String(repeating: "段落 \(to)\n\n", count: 40))
                ```mermaid
                flowchart LR
                  始まり --> \(to)
                  click 始まり "\(remote)/click"
                  絵@{ img: "\(remote)/node.png", label: "絵", w: 40, h: 40 }
                ```

                ```mermaid
                flowchart TD
                  壊れた -->
                ```

                ![データ](data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==)

                末尾の段落
                """
            }
            try Data(markdown("前の終わり").utf8).write(to: root.appending(path: "doc.md"))
            try git(root, "add", ".")
            try git(root, "commit", "-qm", "base")
            try Data(markdown("後の終わり").utf8).write(to: root.appending(path: "doc.md"))
            let view = try await openGraph(browser, window)
            try await choose("doc.md", in: view)
            #expect(try await readMarkdown(view, "String(!!document.querySelector('.mdd'))") == "true")
            // 図が後から伸びて、末尾までスクロールした本文の最後の段落を押し出さない。
            try await view.diff.runScript("const panel = document.querySelector('.body'); panel.scrollTop = panel.scrollHeight;", arguments: [:])
            try await Task.sleep(for: .milliseconds(300))
            let bottom = try await view.diff.callAsyncJavaScript("""
                const panel = document.querySelector('.body');
                const last = [...document.querySelectorAll('.mdd-body')].findLast(face => face.textContent.includes('末尾の段落'));
                return [panel.scrollTop > 0,
                        last.getBoundingClientRect().bottom <= panel.getBoundingClientRect().bottom + 1,
                        panel.scrollTop + panel.clientHeight >= panel.scrollHeight - 1];
                """, arguments: [:], in: nil, contentWorld: .defaultClient)
            #expect(bottom as? [Bool] == [true, true, true])
            @MainActor func figures() async throws -> [String] {
                let result = try await view.diff.callAsyncJavaScript("""
                    const images = [...document.querySelectorAll('.mdd .msg-mermaid img')];
                    await Promise.all(images.map(image => image.decode().catch(() => {})));
                    return images.map(image => [
                        image.naturalWidth > 0 ? 'drawn' : 'blank',
                        decodeURIComponent(image.getAttribute('src')),
                    ].join(' '));
                    """, arguments: [:], in: nil, contentWorld: .defaultClient)
                return try #require(result as? [String])
            }
            try await waitFor { try await figures().count == 2 }
            let drawn = try await figures()
            #expect(drawn.allSatisfy { $0.hasPrefix("drawn data:image/svg+xml;charset=utf-8,<svg") }, "\(drawn)")
            #expect(drawn[0].contains("前の終わり") && !drawn[0].contains("後の終わり"))
            #expect(drawn[1].contains("後の終わり") && !drawn[1].contains("前の終わり"))
            #expect(drawn.allSatisfy { $0.contains("--pele-bg:rgb(") && $0.contains("--pele-accent:rgb(") })
            // 図の中の画像のノードはURLを持つが、`<img>` の中のSVGなので読まない。文書に書いたデータURLの画像も出さない。
            #expect(drawn.allSatisfy { $0.contains("\(remote)/node.png") })
            let checks = try await view.diff.callAsyncJavaScript("""
                const img = new Image();
                img.src = url;
                await img.decode().catch(() => {});
                const codes = [...document.querySelectorAll('.mdd pre.msg-code')].map(pre => pre.textContent);
                return [
                    codes.filter(code => code.includes('壊れた -->')).length === 2,
                    !document.querySelector('.msg-mermaid.is-pending'),
                    !document.querySelector('.mdd svg, .mdd a, .mdd [href]'),
                    document.querySelectorAll('.mdd img').length === 2,
                    document.querySelector('.mdd').textContent.includes('データ'),
                    // 図は描いた大きさのまま出し、幅が足りないときだけ縮める(拡大しない)
                    [...document.querySelectorAll('.mdd .msg-mermaid img')].every(image => Math.abs(
                        image.getBoundingClientRect().width
                        - Math.min(Number(image.getAttribute('width')), image.parentElement.clientWidth)) <= 1),
                ];
                """, arguments: ["url": "\(remote)/probe.png"], in: nil, contentWorld: .defaultClient)
            #expect(checks as? [Bool] == [true, true, true, true, true, true])
            #expect(server.requests == 1)

            // 重い本文で、末尾へ移ってから t を続けて入力すると(ソース差分の待ちの間に描画差分へ戻す)、
            // 末尾の位置へ戻る。再利用の上限を超える数の図と描けない図は、描き終えるのが位置を戻す処理より遅い
            // (2周目のレビューの指摘1)。
            let json = String(decoding: try JSONEncoder().encode(view.state.files), as: UTF8.self)
            let restored = try await view.diff.callAsyncJavaScript("""
                const nextTask = () => new Promise(resolve => {
                    const channel = new MessageChannel();
                    channel.port1.onmessage = resolve;
                    channel.port2.postMessage(0);
                });
                /*
                 * 図は縦長、描けない図は長いコードにして、待ちの丈(56px)との差を広げる。
                 * 図は版ごとに変える(同じなら変更の無い区間として畳まれ、描かれない)。
                 * 縦長の図は高さ420pxを超え、横長の図は本文の列より広い(大きさの検査に使う)。
                 */
                const figures = version => Array.from({ length: 70 }, (_, at) =>
                    '```mermaid\\nflowchart TD\\n  ' + version + at + ' --> 次' + at + ' --> 三' + at + ' --> 四' + at
                    + ' --> 五' + at + ' --> 六' + at + '\\n```').join('\\n\\n');
                const wide = version => '```mermaid\\nflowchart LR\\n  '
                    + Array.from({ length: 14 }, (_, at) => version + '横長のノード' + at).join(' --> ') + '\\n```';
                const broken = '```mermaid\\nflowchart TD\\n' + '  壊れた -->\\n'.repeat(60) + '```';
                const text = version => Array.from({ length: 200 }, (_, at) => version + at).join('\\n\\n')
                    + '\\n\\n' + figures(version) + '\\n\\n' + wide(version) + '\\n\\n' + broken + '\\n\\n末尾';
                const data = { oldText: text('前'), newText: text('後'), markdown: true,
                               oldMissing: false, newMissing: false, slow: true };
                await gitDiff.select(json, revision, index, revision, data, true);
                await nextTask();
                const panel = document.querySelector('.body');
                panel.scrollTop = panel.scrollHeight;
                const bottom = panel.scrollTop;
                const toSource = gitDiff.view(false, revision);
                await nextTask();
                const waitedSource = !!document.querySelector('.body > .state');
                await Promise.all([toSource, gitDiff.view(true, revision)]);
                /*
                 * 図は描いた大きさのまま出し、本文の列より広い図だけを縦横比を保って縮める。
                 * 高さに上限は無い(420pxを超える図もそのまま)
                 */
                const images = [...document.querySelectorAll('.msg-mermaid img')];
                const box = image => image.getBoundingClientRect();
                const attr = (image, name) => Number(image.getAttribute(name));
                const sized = images.every(image =>
                    Math.abs(box(image).width - Math.min(attr(image, 'width'), image.parentElement.clientWidth)) <= 1
                    && Math.abs(box(image).height
                        - box(image).width * attr(image, 'height') / attr(image, 'width')) <= 1);
                const tall = images.some(image => attr(image, 'height') > 420 && box(image).height > 420);
                const shrunk = images.some(image => attr(image, 'width') > image.parentElement.clientWidth + 1);
                return [bottom > 0, Math.abs(panel.scrollTop - bottom) <= 1, bottom, panel.scrollTop,
                        waitedSource, images.length,
                        document.querySelectorAll('.msg-mermaid.is-pending').length, sized, tall, shrunk].join(' ');
                """, arguments: ["json": json, "revision": view.state.revision, "index": view.state.fileIndex],
                in: nil, contentWorld: .defaultClient)
            let parts = try #require(restored as? String).split(separator: " ")
            // 位置が戻り、ソース差分の待ちを経て、新旧142個の図を待ちなしで、描いた大きさで描いている。
            #expect(parts.count == 10 && parts[0] == "true" && parts[1] == "true"
                    && parts[4...] == ["true", "142", "0", "true", "true", "true"], "\(parts)")

            // 外観を変えると、同じ図をページの色で描き直す。原文は同じで、配色だけが替わる。
            let light = try await figures()
            #expect(light.count == 142)
            window.appearance = NSAppearance(named: .darkAqua)
            try await waitFor { try await figures().last.map { $0 != light.last } ?? false }
            let dark = try await figures()
            #expect(dark.count == light.count && dark.allSatisfy { $0.hasPrefix("drawn ") })
            func withoutPalette(_ figure: String) -> String {
                figure.replacing(/--pele-[a-z-]+:rgb\([^)]*\);/, with: "")
            }
            #expect(zip(light, dark).allSatisfy { $0 != $1 && withoutPalette($0) == withoutPalette($1) })
        }
    }

    @Test func renderedDiffKeepsBothFiguresAndTextAfterLargeSVGChanges() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let doc = root.appending(path: "figure.md")
            func write(_ points: String, _ color: String) throws {
                let text = """
                    <svg viewBox="0 0 999 999"><polyline stroke="black" points="\(String(repeating: points, count: 250))"/></svg>

                    色は \(color) です
                    """
                try Data(text.utf8).write(to: doc)
            }
            try write("111,222 333,444 ", "red")
            try git(root, "add", ".")
            try git(root, "commit", "-qm", "figure")
            try write("555,666 777,888 ", "blue")
            let view = try await openGraph(browser, window)
            try await choose("figure.md", in: view)
            for layout in ["split", "unified"] {
                if layout == "unified" { try sendEditorKeys("s", in: window) }
                try await waitFor {
                    try await readMarkdown(view, """
                        String(!!document.querySelector('.mdd.is-\(layout)') &&
                            document.querySelectorAll('.mdd img.msg-svg').length === 2 &&
                            [...document.querySelectorAll('.mdd img.msg-svg')].every(img => img.naturalWidth > 0))
                        """) == "true"
                }
                let result = try await readMarkdown(view, """
                    [decodeURIComponent(document.querySelector('.mdd-body.is-removed img').src).includes('111,222'),
                     decodeURIComponent(document.querySelector('.mdd-body.is-added img').src).includes('555,666'),
                     document.querySelector('.mdd del').textContent,
                     document.querySelector('.mdd ins').textContent].join(' ')
                    """)
                #expect(result == "true true red blue")
            }
        }
    }

    @Test func renderedDiffDrawsInlineSVGForEachVersion() async throws {
        try await withBrowser { browser, window in
            window.appearance = NSAppearance(named: .aqua)
            let root = try repository(browser.activePane)
            let doc = root.appending(path: "figure.md")
            func write(_ label: String, _ namespace: String) throws {
                let text = """
                    <svg
                      \(namespace)viewBox="0 0 960 100">
                      <rect width="960" height="100" fill="white"/>

                      <text x="10" y="30" fill="currentColor">\(label)</text>
                    </svg>

                    <svg><g></svg>

                    ```html
                    <svg><title>例</title></svg>
                    ```
                    """
                try Data(text.utf8).write(to: doc)
            }
            try write("変更前", "xmlns=\"http://www.w3.org/2000/svg\" width='192' ")
            try git(root, "add", ".")
            try git(root, "commit", "-qm", "diagram")
            try write("変更後", "")
            let view = try await openGraph(browser, window)
            try await choose("figure.md", in: view)
            let drawn = try await view.diff.callAsyncJavaScript("""
                const images = [...document.querySelectorAll('.mdd img')];
                const decoded = await Promise.all(images.map(image => image.decode().then(() => true, () => false)));
                return images.filter((image, i) => decoded[i] && image.clientHeight > 0 && image.clientWidth <= image.parentElement.clientWidth)
                    .map(image => decodeURIComponent(image.src));
                """, arguments: [:], in: nil, contentWorld: .defaultClient)
            let figures = try #require(drawn as? [String])
            try #require(figures.count == 2)
            #expect(figures[0].contains(">変更前</text>"))
            #expect(figures[1].contains(">変更後</text>"))
            // 変更前は幅だけ指定したので高さを補い、変更後はviewBoxの寸法を使う。
            #expect(figures.allSatisfy { $0.contains("font-size=\"13px\"") })
            let sizes = try await readMarkdown(view, """
                [...document.querySelectorAll('.mdd img')].map(img =>
                    img.getAttribute('width') + 'x' + img.getAttribute('height')).join(' ')
                """)
            #expect(sizes == "192x20 960x100")
            // 画像はページのスタイルを継承しない。外観を変えた後も本文の色が図に渡る。
            window.appearance = NSAppearance(named: .darkAqua)
            try await waitFor {
                let source = try await readMarkdown(view, "decodeURIComponent(document.querySelector('.mdd img').src)")
                let color = try await readMarkdown(view, "getComputedStyle(document.querySelector('.mdd')).color")
                return source != figures[0] && source.contains("color=\"\(color)\"")
            }
            let text = try await readMarkdown(view, "document.querySelector('.mdd').textContent")
            #expect(text.contains("<svg><g></svg>") && text.contains("<svg><title>例</title></svg>"))
            try sendEditorKeys("t", in: window)
            try await waitFor { try await readMarkdown(view, "document.querySelector('.src')?.textContent ?? ''").contains("<svg") }
        }
    }

    @Test func renderedDiffKeepsScriptsLinksAndRemoteImagesInert() async throws {
        let server = try PreviewHTTPProbe()
        defer { server.stop() }
        let probe = try await server.url()
        _ = try await URLSession.shared.data(from: probe)
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let remote = probe.absoluteString
            let markdown = """
                # 守り

                <script>document.title = 'ran'</script>
                <img src="\(remote)/raw.png" onerror="document.title = 'ran'">
                <iframe src="\(remote)/frame"></iframe>
                [押す](javascript:document.title='ran')
                [外](\(remote)/link)
                ![遠く](\(remote)/remote.png)
                <a href="\(remote)/anchor">生のリンク</a>
                <svg width="80" height="40" onload="document.title='ran'">
                  <script>document.title = 'ran'</script>
                  <image href="\(remote)/svg.png"/>
                </svg>

                """
            try Data(markdown.utf8).write(to: root.appending(path: "guard.md"))
            let view = try await openGraph(browser, window)
            try await choose("guard.md", in: view)
            #expect(try await readMarkdown(view, "String(!!document.querySelector('.mdd'))") == "true")
            // 時間で待たず、CSPで止まる読み込みを同じWebViewで1つ終えてから数える(GitDiffTestsと同じ)。
            let checks = try await view.diff.callAsyncJavaScript("""
                const img = new Image();
                img.src = url;
                await img.decode().catch(() => {});
                const mdd = document.querySelector('.mdd');
                const figure = mdd.querySelector('img.msg-svg');
                await figure.decode();
                return [
                    !document.querySelector('script, iframe, a, image, [href], [onerror], [onload], .mdd svg'),
                    document.querySelectorAll('img, [src]').length === 1 &&
                        figure.src.startsWith('data:image/svg+xml;charset=utf-8,') && figure.naturalWidth === 80,
                    document.title !== 'ran',
                    mdd.textContent.includes("document.title = 'ran'"),
                    mdd.textContent.includes('押す'),
                    mdd.textContent.includes('遠く'),
                ];
                """, arguments: ["url": "\(remote)/probe.png"], in: nil, contentWorld: .defaultClient)
            #expect(checks as? [Bool] == Array(repeating: true, count: 6))
            #expect(server.requests == 1)
        }
    }

    @Test func hunkKeysMoveTheBookmarkAndSStacksBothViewsInOneColumn() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            func doc(_ changed: Set<Int>) -> String {
                (1...80).map { changed.contains($0) ? "段落\($0)を直した" : "段落\($0)" }.joined(separator: "\n\n") + "\n"
            }
            try Data(doc([]).utf8).write(to: root.appending(path: "doc.md"))
            try git(root, "add", ".")
            try git(root, "commit", "-qm", "doc")
            try Data(doc([10, 40, 70]).utf8).write(to: root.appending(path: "doc.md"))
            let view = try await openGraph(browser, window)
            try await choose("doc.md", in: view)
            let count = "document.querySelector('.hunk-count')?.textContent ?? ''"
            let badge = "document.querySelector('.is-hunk-start[data-bm-label]')?.dataset.bmLabel ?? ''"
            @MainActor func expectCount(_ text: String, _ keys: String) async throws {
                try sendEditorKeys(keys, in: window)
                try await waitFor(comment: "\(keys) → \(text)") { try await readMarkdown(view, count) == "変更 \(text)" }
            }
            // 開いた直後は現在地なし。] で1つ目へ移り、栞とバッジを出して本文を寄せる。端では止まる。
            #expect(try await readMarkdown(view, count) == "変更 –/3")
            #expect(try await readMarkdown(view, badge) == "")
            try await expectCount("1/3", "]")
            #expect(try await readMarkdown(view, badge) == "1/3")
            #expect(try await readMarkdown(view, "document.querySelector('.is-current-hunk').textContent").contains("段落10を直した"))
            #expect(try await readMarkdown(view, "String(document.querySelector('.body').scrollTop > 0)") == "true")
            try await expectCount("3/3", "]]")
            try await expectCount("3/3", "]")
            try await expectCount("2/3", "[")
            try await expectCount("3/3", "]")
            // 同じファイルを選び直しても、変更の現在地はそのまま。
            try await expectCount("3/3", "gg")
            try await expectCount("2/3", "[")
            try await expectCount("2/3", "G")
            try await expectCount("3/3", "]")

            // ソース差分も @@ のかたまりで移り、栞は表の行に付ける。t で現在地を捨てる。
            try await expectCount("–/3", "t")
            try await waitFor { try await readMarkdown(view, "String(!!document.querySelector('.src tr.diff-line'))") == "true" }
            try await expectCount("2/3", "]]")
            #expect(try await readMarkdown(view, "document.querySelector('.src td[data-bm-label]')?.dataset.bmLabel ?? ''") == "2/3")
            // ソースのかたまりは @@ の塊で、前後の文脈の行も含む。
            let marked = try await readMarkdown(view, "[...document.querySelectorAll('.src tr.is-current-hunk')].map(row => row.textContent).join('|')")
            #expect(marked.contains("段落40を直した") && !marked.contains("段落10を直した"))

            // s は1列と左右を切り替え、ウィンドウで共有する。現在地は捨てる。
            let mode = "document.querySelector('.layout-mode .on')?.textContent ?? ''"
            #expect(try await readMarkdown(view, mode) == "左右")
            try await expectCount("–/3", "s")
            try await waitFor { try await readMarkdown(view, mode) == "1列" }
            #expect(browser.gitDiffLayout == .unified)
            try await expectCount("1/3", "]")
            try sendEditorKeys("t", in: window)
            try await waitFor { try await readMarkdown(view, "String(!!document.querySelector('.mdd.is-unified'))") == "true" }
            // 1列は新しい側のコンテナに削除と追加を重ねる。
            let row = "document.querySelector('.mdd-row.is-changed')"
            #expect(try await readMarkdown(view, "\(row).querySelector('del')?.textContent ?? ''") == "")
            #expect(try await readMarkdown(view, "\(row).querySelector('ins')?.textContent ?? ''").contains("を直した"))
            #expect(try await readMarkdown(view, "String(\(row).querySelectorAll('.mdd-divide').length)") == "0")
            try await expectCount("1/3", "]")
            #expect(try await readMarkdown(view, badge) == "1/3")
            try sendEditorKeys("s", in: window)
            try await waitFor { try await readMarkdown(view, "String(!!document.querySelector('.mdd.is-split'))") == "true" }
            #expect(browser.gitDiffLayout == .split)
        }
    }

    @Test func outlineJumpsToHeadingsOpensFoldedSectionsAndFollowsTheBookmark() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            func doc(_ changed: String) -> String {
                let quiet = (1...10).map { "静かな段落\($0)" }.joined(separator: "\n\n")
                return "# 始め\n\n本文\n\n## 静か\n\n\(quiet)\n\n## 変わる\n\n\(changed)\n\n## 終わり\n\n末尾\n"
            }
            try Data(doc("段落").utf8).write(to: root.appending(path: "doc.md"))
            try git(root, "add", ".")
            try git(root, "commit", "-qm", "doc")
            try Data(doc("段落を直した").utf8).write(to: root.appending(path: "doc.md"))
            let view = try await openGraph(browser, window)
            try await choose("doc.md", in: view)
            try await waitFor { view.state.outline == .hidden }
            try sendEditorKeys("\t", in: window)
            try await waitFor { try await readMarkdown(view, "String(!document.querySelector('.outline').hidden)") == "true" }
            let items = "[...document.querySelectorAll('.outline-list li')].map(li => li.className + ':' + li.textContent.trim()).join('|')"
            let here = "document.querySelector('.outline-list li.is-here')?.textContent.trim() ?? ''"
            #expect(try await readMarkdown(view, items) == "is-d0:始め|is-d1:静か|is-d1 is-both:変わる|is-d1:終わり")
            #expect(try await readMarkdown(view, here) == "")

            // 畳んだ節の見出しへ飛ぶと、区間をCoreで開いてから寄せる。栞は動かさない。
            let quiet = try await readMarkdown(view, "String(document.querySelectorAll('.outline-list button')[1].dataset.outline)")
            #expect(try await readMarkdown(view, "String(!!document.querySelector('[data-row=\"\(quiet)\"]'))") == "false")
            _ = try await view.diff.evaluateJavaScript("document.querySelectorAll('.outline-list button')[1].click()")
            try await waitFor { try await readMarkdown(view, "String(!!document.querySelector('[data-row=\"\(quiet)\"]'))") == "true" }
            #expect(!view.state.expandedFolds.isEmpty)
            #expect(try await readMarkdown(view, here) == "静か")
            #expect(try await readMarkdown(view, "document.querySelector('.hunk-count').textContent") == "変更 –/1")

            // 変更へ移ると目次は栞の居る節を光らせる。見出しへ移っても栞は残る。
            try sendEditorKeys("]", in: window)
            try await waitFor { try await readMarkdown(view, here) == "変わる" }
            try sendEditorKeys("gg", in: window)
            try await waitFor { try await readMarkdown(view, here) == "始め" }
            try sendEditorKeys("G", in: window)
            try await waitFor { try await readMarkdown(view, here) == "終わり" }
            #expect(try await readMarkdown(view, "document.querySelector('.hunk-count').textContent") == "変更 1/1")

            // ソース差分には出さない。
            try sendEditorKeys("t", in: window)
            try await waitFor { try await readMarkdown(view, "String(!!document.querySelector('.src'))") == "true" }
            #expect(try await readMarkdown(view, "String(!!document.querySelector('.outline'))") == "false")
            #expect(view.state.outline == .unavailable)
            #expect(try await readMarkdown(view, "[...document.querySelectorAll('.side-tabs [role=tab]')].map(t => t.textContent).join('')") == "ファイル")
            try sendEditorKeys("t", in: window)
            try await waitFor { view.state.outline == .hidden }
            try sendEditorKeys("\tjj", in: window)
            try await waitFor { try await readMarkdown(view, here) == "静か" }
        }
    }

    @Test func sidebarTabsRouteMovementAndKeepEachSelection() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            try Data("本文\n".utf8).write(to: root.appending(path: "a.txt"))
            let headings = (1...40).map { "## 節\($0)\n\n本文\n" }.joined(separator: "\n")
            try Data(headings.utf8).write(to: root.appending(path: "b.md"))
            try Data("見出しなし\n".utf8).write(to: root.appending(path: "c.md"))
            let view = try await openGraph(browser, window)
            try await choose("a.txt", in: view)
            let height = "String(document.querySelector('.side-scroll').clientHeight)"
            let tabs = "[...document.querySelectorAll('.side-tabs [role=tab]')].map(t => t.textContent).join('')"
            #expect(try await readMarkdown(view, "document.querySelector('.stage-count').textContent") == "ステージ済み 0 / 3件")
            let active = "document.querySelector('.side-tabs [aria-selected=true]').textContent"
            let here = "document.querySelector('.outline [aria-current]')?.textContent.trim() ?? ''"
            let initial = try await readMarkdown(view, height)
            #expect(try await readMarkdown(view, tabs) == "ファイル")
            try sendEditorKeys("\tj", in: window)
            try await waitFor { view.state.file?.path == "b.md" && view.state.outline == .hidden }
            #expect(try await readMarkdown(view, height) == initial)
            #expect(try await readMarkdown(view, active) == "ファイル")
            #expect(try await readMarkdown(view, tabs) == "ファイル見出し")

            // Tabの描画を待たずに入力しても、次のファイルには移らない。
            try sendEditorKeys("\tjjk", in: window)
            try await waitFor { try await readMarkdown(view, here) == "節1" }
            #expect(try await readMarkdown(view, active) == "見出し")
            #expect(try await readMarkdown(view, "String(!!document.querySelector('.toggleAll, .stage-actions'))") == "false")
            #expect(try await readMarkdown(view, height) == "0")
            #expect(view.state.file?.path == "b.md")
            try sendEditorKeys("kj", in: window)
            try await waitFor { try await readMarkdown(view, here) == "節2" }
            try sendEditorKeys("sj", in: window)
            try await waitFor { try await readMarkdown(view, here) == "節3" }
            try sendEditorKeys("ggk", in: window)
            #expect(try await readMarkdown(view, here) == "節1")
            try sendEditorKeys("Gj", in: window)
            #expect(try await readMarkdown(view, here) == "節40")
            #expect(try await readMarkdown(view, "String(document.querySelector('.body').scrollTop > 0)") == "true")
            try sendEditorKeys("sj", in: window)
            #expect(try await readMarkdown(view, here) == "節40")
            try sendEditorKeys("k", in: window)
            try await waitFor { try await readMarkdown(view, here) == "節39" }
            try sendEditorKeys("gg", in: window)
            try await waitFor { try await readMarkdown(view, here) == "節1" }
            _ = try await view.diff.evaluateJavaScript("document.querySelector('.outline li:last-child button').click()")
            try await waitFor { try await readMarkdown(view, here) == "節40" }
            try sendEditorKeys("j", in: window)
            #expect(try await readMarkdown(view, here) == "節40")
            #expect(try await readMarkdown(view, "String(document.querySelector('.body').scrollTop > 0)") == "true")

            _ = try await view.diff.evaluateJavaScript("document.querySelector('#tab-files').click()")
            try await waitFor { try await readMarkdown(view, active) == "ファイル" }
            #expect(try await readMarkdown(view, "document.querySelector('.file.on').title") == "b.md")
            _ = try await view.diff.evaluateJavaScript("document.querySelector('#tab-outline').click()")
            try await waitFor { try await readMarkdown(view, active) == "見出し" }
            #expect(try await readMarkdown(view, here) == "節40")
            try sendEditorKeys("k", in: window)
            try await waitFor { try await readMarkdown(view, here) == "節39" }
            try sendEditorKeys("\tj", in: window)
            try await waitFor { view.state.file?.path == "c.md" }
            #expect(try await readMarkdown(view, tabs) == "ファイル")
            #expect(try await readMarkdown(view, height) == initial)
            #expect(view.state.outline == .unavailable)
        }
    }

    @Test func headingKeysSkipAnEntireFoldWhenItWouldExceedTheDrawingLimit() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let file = root.appending(path: "large.md")
            let rows = (1...5000).map { "line \($0)\n\n" }.joined()
            func write(_ word: String) throws {
                try Data("## A\n\n\(word)\n\n## B target\n\n\(rows)## C\n\nquiet\n\n## D\n\n\(word)\n\n## E target\n\n\(word)\n".utf8).write(to: file)
            }
            try write("old")
            try git(root, "add", ".")
            try git(root, "commit", "-qm", "large")
            try write("new")
            let view = try await openGraph(browser, window)
            try await waitFor { view.state.outline == .hidden }
            let here = "document.querySelector('.outline [aria-current]')?.textContent.trim() ?? ''"
            // 見出しの通知から初回の select が戻るまでの間も、Tab に続く j を落とさない。
            view.diff.isHidden = true
            try sendEditorKeys("\tjj", in: window)
            view.diff.isHidden = false
            try await waitFor { try await readMarkdown(view, here) == "D" }
            try sendEditorKeys("k", in: window)
            try await waitFor { try await readMarkdown(view, here) == "A" }
            #expect(view.state.expandedFolds.isEmpty)
            // D から上へ探すと、開けない B を越えて先頭で折り返し、末尾の E に着く。
            try sendEditorKeys("j?target\r", in: window)
            try await waitFor { try await readMarkdown(view, here) == "E target" }
            #expect(view.state.expandedFolds.isEmpty)
        }
    }

    @Test func headingSearchStaysInTheActiveTabAndKeepsSeparateHistory() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            try Data("# Start\n\n## Blue\n\n## Other\n\n## Black\n".utf8).write(to: root.appending(path: "a.md"))
            try Data("# End\n".utf8).write(to: root.appending(path: "blue.md"))
            let view = try await openGraph(browser, window)
            try await waitFor { view.state.outline == .hidden }
            try sendEditorKeys("/md\rn", in: window)
            try await waitFor { view.state.selectedPath == "a.md" && view.state.outline == .hidden }
            let firstDocument = view.state.document
            let active = "document.querySelector('.side-tabs [aria-selected=true]').textContent"
            let here = "document.querySelector('.outline [aria-current]')?.textContent.trim() ?? ''"
            let marks = "[...document.querySelectorAll('.outline mark')].map(m => m.textContent).join('|')"
            try sendEditorKeys("\tnj/bL", in: window)
            try await waitFor { try await readMarkdown(view, here) == "Blue" }
            #expect(try await readMarkdown(view, marks) == "Bl|Bl")
            try sendEditorKeys("a", in: window)
            try await waitFor { try await readMarkdown(view, here) == "Black" }
            try send("\u{1b}", code: 53, to: window)
            try await waitFor { try await readMarkdown(view, here) == "Start" }
            #expect(try await readMarkdown(view, marks) == "")
            try sendEditorKeys("?bl\r", in: window)
            try await waitFor { try await readMarkdown(view, here) == "Black" }
            try sendEditorKeys("n", in: window)
            try await waitFor { try await readMarkdown(view, here) == "Blue" }
            try sendEditorKeys("N", in: window)
            try await waitFor { try await readMarkdown(view, here) == "Black" }
            try sendEditorKeys("/bl", in: window)
            try await waitFor { try await readMarkdown(view, here) == "Blue" }
            _ = try await view.diff.evaluateJavaScript("document.querySelectorAll('.outline button')[2].click()")
            try await waitFor { window.firstResponder === view }
            #expect(try await readMarkdown(view, here) == "Other")
            try sendEditorKeys("j", in: window)
            try await waitFor { try await readMarkdown(view, here) == "Black" }
            try send("\u{1b}", code: 53, to: window)
            #expect(try await readMarkdown(view, marks) == "")
            try sendEditorKeys("\t\tn", in: window)
            try await waitFor { try await readMarkdown(view, here) == "Blue" }
            #expect(try await readMarkdown(view, marks) == "Bl|Bl")
            try sendEditorKeys("/md\r", in: window)
            #expect(try status(browser.activePane) == "一致する見出しがありません")
            #expect(try await readMarkdown(view, here) == "Blue")
            #expect(try await readMarkdown(view, active) == "見出し")
            #expect(view.state.document == firstDocument && view.state.selectedPath == "a.md")
            try sendEditorKeys("/start\r\tn", in: window)
            try await waitFor { view.state.selectedPath == "blue.md" && view.state.outline == .hidden }
            #expect(try await readMarkdown(view, active) == "ファイル")
            try sendEditorKeys("\tj", in: window)
            try await waitFor { try await readMarkdown(view, here) == "End" }
            try sendEditorKeys("J", in: window)
            #expect(view.index == 1 && view.state.outline == .unavailable)
            try sendEditorKeys("K", in: window)
            try await waitFor { view.index == 0 && view.state.outline == .hidden }
            #expect(try await readMarkdown(view, active) == "ファイル")
        }
    }

    @Test func incrementalHeadingSearchExpandsFoldsWithoutClosingTheField() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let file = root.appending(path: "fold.md")
            let start = String(repeating: "line\n\n", count: 30)
            func write(_ word: String) throws {
                try Data("# First\n\n\(word)\n\n\(start)## Quiet\n\nsame\n\n## Last\n\n\(word)\n".utf8).write(to: file)
            }
            try write("old")
            try git(root, "add", ".")
            try git(root, "commit", "-qm", "base")
            try write("new")
            let view = try await openGraph(browser, window)
            try await waitFor { view.state.outline == .hidden }
            let here = "document.querySelector('.outline [aria-current]')?.textContent.trim() ?? ''"
            let top = "String(document.querySelector('.body').scrollTop)"
            try sendEditorKeys("\t/q", in: window)
            try await waitFor { try await readMarkdown(view, here) == "Quiet" }
            #expect(!view.state.expandedFolds.isEmpty)
            #expect(try await readMarkdown(view, top) != "0")
            try sendEditorKeys("ui", in: window)
            try await waitFor { try await readMarkdown(view, "document.querySelector('.outline mark')?.textContent ?? ''") == "Qui" }
            try send("\u{1b}", code: 53, to: window)
            try await waitFor { try await readMarkdown(view, here) == "" }
            #expect(try await readMarkdown(view, top) == "0")
            #expect(view.state.outline == .shown)
            try sendEditorKeys("/la", in: window)
            try await waitFor { try await readMarkdown(view, here) == "Last" }
            try write("updated")
            view.reload(automatically: true)
            await view.loading?.value
            await view.diffLoading?.value
            #expect(view.state.outline == .hidden)
            #expect(window.firstResponder === view)
        }
    }

    @Test(arguments: [false, true])
    func headingSearchRestoresTheVisibleRowAfterExpandingAboveIt(cancelBeforeExpansion: Bool) async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            let file = root.appending(path: "scroll.md")
            let lines = (1...35).map { "line \($0)\n\n" }.joined()
            func write(_ word: String) throws {
                try Data("# First\n\n\(word)\n\n\(lines)## Quiet\n\n\(lines)## Work\n\n\(word)\n\n\(lines)".utf8).write(to: file)
            }
            try write("old")
            try git(root, "add", ".")
            try git(root, "commit", "-qm", "base")
            try write("new")
            let view = try await openGraph(browser, window)
            try await waitFor { view.state.outline == .hidden }
            let here = "document.querySelector('.outline [aria-current]')?.textContent.trim() ?? ''"
            let position = """
                (() => {
                  const row = document.querySelector('.outline li:last-child button').dataset.outline;
                  return String(document.querySelector('[data-row="' + row + '"]').getBoundingClientRect().top);
                })()
                """
            await view.diffLoading?.value
            try sendEditorKeys("\tG", in: window)
            try await waitFor { try await readMarkdown(view, here) == "Work" }
            let before = try #require(Double(try await readMarkdown(view, position)))
            #expect(view.state.expandedFolds.isEmpty)
            if cancelBeforeExpansion {
                // 同じスクリプト内で取り消しまで進め、展開の応答が必ず後から届くようにする。
                try await view.diff.runScript("""
                    gitDiff.beginHeadingSearch(doc);
                    gitDiff.searchHeadings(doc, {1: [0, 1]}, -1, false);
                    gitDiff.searchHeadings(doc, {}, -1, true);
                    """, arguments: ["doc": view.state.document])
                let quietDrawn = """
                    (() => {
                      const row = document.querySelectorAll('.outline button')[1].dataset.outline;
                      return String(!!document.querySelector('[data-row="' + row + '"]:not(.mdd-gap)'));
                    })()
                    """
                try await waitFor { try await readMarkdown(view, quietDrawn) == "true" }
            } else {
                try sendEditorKeys("?q", in: window)
                try await waitFor { try await readMarkdown(view, here) == "Quiet" }
                try send("\u{1b}", code: 53, to: window)
            }
            #expect(!view.state.expandedFolds.isEmpty)
            try await waitFor { try await readMarkdown(view, here) == "Work" }
            let after = try #require(Double(try await readMarkdown(view, position)))
            // 行の高さは小数を含むが、WebKit がスクロール位置をピクセルに丸める。
            #expect(abs(after - before) <= 1)
        }
    }

    // バーの「左右・1列」と「描画・ソース」はクリックでも切り替わる。今の側のクリックでは何も変わらない。
    @Test func barModesSwitchOnClick() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            try Data("段落\n".utf8).write(to: root.appending(path: "doc.md"))
            try git(root, "add", ".")
            try git(root, "commit", "-qm", "doc")
            try Data("段落を直した\n".utf8).write(to: root.appending(path: "doc.md"))
            let view = try await openGraph(browser, window)
            try await choose("doc.md", in: view)
            @MainActor func click(_ selector: String, _ label: String) async throws {
                _ = try await view.diff.evaluateJavaScript(
                    "[...document.querySelectorAll('\(selector) button')].find(b => b.textContent === '\(label)').click()")
            }
            let modes = "[...document.querySelectorAll('.bar button.on')].map(b => b.textContent).join(' ')"
            #expect(try await readMarkdown(view, modes) == "左右 描画")
            try await click(".layout-mode", "左右")
            try await click(".layout-mode", "1列")
            try await waitFor { try await readMarkdown(view, modes) == "1列 描画" }
            #expect(browser.gitDiffLayout == .unified)
            try await click(".view-mode", "ソース")
            try await waitFor { try await readMarkdown(view, "String(!!document.querySelector('.src'))") == "true" }
            #expect(try await readMarkdown(view, modes) == "1列 ソース")
            #expect(!view.state.prefersRendered)
            try await click(".view-mode", "描画")
            try await click(".layout-mode", "左右")
            try await waitFor { try await readMarkdown(view, modes) == "左右 描画" }
            #expect(browser.gitDiffLayout == .split && view.state.prefersRendered)
        }
    }

    @Test func selectedFileStaysVisibleAfterSwitchingSidebarTabs() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            for i in 0..<60 { try Data("a\n".utf8).write(to: root.appending(path: String(format: "f%02d.txt", i))) }
            try Data("# 始め\n\n本文\n".utf8).write(to: root.appending(path: "zz.md"))
            try git(root, "add", ".")
            try git(root, "commit", "-qm", "files")
            for i in 0..<60 { try Data("b\n".utf8).write(to: root.appending(path: String(format: "f%02d.txt", i))) }
            try Data("# 始め\n\n本文を直した\n".utf8).write(to: root.appending(path: "zz.md"))
            let view = try await openGraph(browser, window)
            try await choose("zz.md", in: view)
            try await waitFor { try await readMarkdown(view, "String(!!document.querySelector('.outline'))") == "true" }
            let visible = """
                (() => { const row = document.querySelector('.file.on').getBoundingClientRect();
                const box = document.querySelector('.side-scroll').getBoundingClientRect();
                return String(row.top >= box.top && row.bottom <= box.bottom + 1); })()
                """
            try await waitFor { try await readMarkdown(view, visible) == "true" }
            let top = "String(document.querySelector('.side-scroll').scrollTop)"
            let before = try await readMarkdown(view, top)
            try await waitFor { view.state.outline == .hidden }
            try sendEditorKeys("\tj\t", in: window)
            try await waitFor { try await readMarkdown(view, visible) == "true" }
            #expect(try await readMarkdown(view, top) == before)
            #expect(view.state.file?.path == "zz.md")
            // 「見出し」で Shift+D を入力しても Tab で戻れる。続く Enter でファイルは開かない。
            try sendEditorKeys("\tD", in: window)
            try #require(view.state.outline == .shown && browser.activePane.discardPanel == nil)
            try sendEditorKeys("\t\r", in: window)
            #expect(view.state.outline == .hidden && browser.activePane.discardPanel == nil)
            #expect(browser.activePane.fileRead == nil && browser.activePane.fileEditor == nil)
        }
    }

    // 1列のソース差分の表はライブラリの箱が縦にはみ出しを切る。先頭の行のかたまりでも、行の上のバッジが箱の内側に収まる。
    @Test func firstLineHunkBadgeFitsInTheUnifiedSourceTable() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            try Data("a\nb\nc\n".utf8).write(to: root.appending(path: "a.txt"))
            try git(root, "add", ".")
            try git(root, "commit", "-qm", "a")
            try Data("A\nb\nc\n".utf8).write(to: root.appending(path: "a.txt"))
            let view = try await openGraph(browser, window)
            try await choose("a.txt", in: view)
            try sendEditorKeys("s", in: window)
            try await waitFor { try await readMarkdown(view, "String(!!document.querySelector('.unified-diff-table-wrapper'))") == "true" }
            try sendEditorKeys("]", in: window)
            try await waitFor { try await readMarkdown(view, "String(!!document.querySelector('[data-bm-label]'))") == "true" }
            let room = """
                (() => { const cell = document.querySelector('[data-bm-label]').getBoundingClientRect();
                const box = document.querySelector('.unified-diff-table-wrapper').getBoundingClientRect();
                const badge = parseFloat(getComputedStyle(document.querySelector('[data-bm-label]'), '::after').height);
                return String(badge > 0 && cell.top - badge >= box.top); })()
                """
            #expect(try await readMarkdown(view, room) == "true")
        }
    }
}

// 記法ごとに新旧の組を描き、見積もり(`data-elements`)と実際の要素の数を比べる(ページと同じコンテンツワールド)。
// 結果は1組1行で、`ok`・`under`(見積もりが下回った)・`limit`(上限で描かなかった)のどれかで始まる。
private let markdownEstimateScript = """
    const notations = {
        段落: '段落 **太字** と [リンク](https://example.com/) と `code` と ~~消し~~ の本文',
        見出し: '## 見出し **強調** {#id}',
        箇条書き: '- [ ] ラベル: 項目の本文 *斜体*\\n  - 入れ子の本文',
        番号付き: '1. 番号付きの本文\\n2. 二つ目の本文',
        引用: '> 引用の本文 [[ノート|別名]]\\n> > 入れ子の本文',
        コールアウト: '> [!note] 題\\n> 本文 **強調**',
        MkDocs: '!!! tip "題"\\n    本文の行',
        ディレクティブ: ':::note[題]\\n本文の行\\n:::',
        表: '| a | b |\\n|---|---|\\n| 1 | 本文 |\\n| 3 | 4 |',
        コード: '```js\\nconst a = 1; // 本文\\nconst b = 2;\\n```',
        HTMLリスト: '<ul><li>本文 x</li><li>y <b>z</b><ol><li>入れ子の本文</li></ol></li></ul>',
        複数行のHTMLリスト: '<ul>\\n<li>本文 x</li>\\n<li>y<br>続き</li>\\n</ul>',
        脚注: '参照[^n] の本文\\n\\n[^n]: 定義 **太字** の本文',
        画像: '![画像](https://example.com/a.png) と ![[face.webp|24]] と ![説明](logo.png) の本文',
        frontmatter: '---\\ntitle: 前\\ntags:\\n  - a\\n---\\n本文',
        ルビ: '<ruby>漢字<rt>かんじ</rt></ruby> と <kbd>K</kbd> の本文',
        SVG: '<svg viewBox="0 0 10 10"><rect width="5" height="5"/></svg>\\n\\n本文',
        mermaid: '```mermaid\\nflowchart TD\\n  本文 --> x\\n```',
        描けないmermaid: '```mermaid\\nflowchart TD\\n  本文 -->\\n```',
    };
    const places = {
        そのまま: text => text,
        引用の中: text => text.split('\\n').map(line => '> ' + line).join('\\n'),
        コールアウトの中: text => '> [!tip] 囲み\\n' + text.split('\\n').map(line => '> ' + line).join('\\n'),
    };
    const changed = text => text.replaceAll('本文', '本文を直す').replaceAll(' x', ' xy');
    const edits = {
        追加: text => [null, text],
        削除: text => [text, null],
        変更: text => [text, changed(text)],
        段落の追加: text => [text, text + '\\n\\n追加の段落'],
        繰り返しの変更: text => {
            const many = (text + '\\n\\n').repeat(12);
            return [many, changed(many)];
        },
        印の入れ替え: text => [text.replaceAll('本文', '本文 旧'), text.replaceAll('本文', '新 本文')],
    };
    const cases = [];
    for (const [notation, text] of Object.entries(notations))
        for (const [place, wrap] of Object.entries(places))
            for (const [edit, make] of Object.entries(edits))
                cases.push([`${notation}・${place}・${edit}`, ...make(wrap(text))]);
    /* 6周目のレビューの入力。項目への分割で増える ins の包みを数えないと、見積もりが実際を下回った */
    const items = count => Array(12).fill('<ul>' + '<li>x</li>'.repeat(count) + '</ul>').join('\\n');
    cases.push(['6周目のレビューのHTMLリスト', null, items(1600)]);
    cases.push(['6周目のレビューのHTMLリストの縮小', null, items(300)]);
    cases.push(['6周目のレビューのHTMLリストの変更', items(300), items(300).replaceAll('x', 'xy')]);
    const results = [];
    for (const [name, oldText, newText] of cases) {
        const data = { oldText: oldText ?? '', newText: newText ?? '', markdown: true,
                       oldMissing: oldText === null, newMissing: newText === null };
        await gitDiff.select(json, revision, 0, revision, data, true);
        /*
         * mermaidの図は描画を遅らせず、マウントと同じタスクの中で描き終える。次のタスクで待ちが残っていれば数えない。
         * 次のタスクはメッセージで待つ。非表示のページでは `setTimeout` が約1秒へ絞られる(実測)
         */
        await new Promise(resolve => {
            const channel = new MessageChannel();
            channel.port1.onmessage = resolve;
            channel.port2.postMessage(0);
        });
        if (document.querySelector('.msg-mermaid.is-pending')) {
            results.push(`under ${name} 図が待ちのまま`);
            continue;
        }
        const view = document.querySelector('.mdd-view');
        if (!view?.dataset.elements) {
            results.push(`limit ${name}`);
            continue;
        }
        const estimate = Number(view.dataset.elements);
        const actual = view.querySelectorAll('*').length;
        results.push(`${estimate >= actual ? 'ok' : 'under'} ${name} ${estimate} ${actual}`);
    }
    return results;
    """

// 描画差分の本文を作り、select からレイアウトの完了までの時間と要素の数を測る(ページと同じコンテンツワールド)。
// 末尾に1行を足した組を描くので、変わらない行もすべて左右に並ぶ。
private let markdownDrawScript = """
    const kinds = {
        flat: n => 'a\\n'.repeat(n),
        prose: n => 'これは **太字** と [リンク](https://example.com/) と `code` と ~~消し~~ の文です。\\n\\n'.repeat(n / 2),
        bullets: n => '- [ ] ラベル: 項目の本文 **強調**\\n'.repeat(n),
        code: n => '```js\\n' + 'const a = 1;\\n'.repeat(n) + '```\\n',
        quote: n => '> 引用の行 *a*\\n'.repeat(n),
        table: n => '|a|b|c|d|e|\\n|-|-|-|-|-|\\n' + '|1|2|3|4|5|\\n'.repeat(n),
        callout: n => '> [!note] 題\\n> 本文 **強調**\\n\\n'.repeat(n / 3),
    };
    const small = { oldText: 'a\\n', newText: 'b\\n', markdown: true, oldMissing: false, newMissing: false };
    const results = [];
    for (const [kind, lines] of cases) {
        const oldText = kinds[kind](lines);
        const data = { oldText, newText: oldText + '末尾\\n', markdown: true, oldMissing: false, newMissing: false };
        let best = Infinity;
        for (let round = 0; round < rounds; round += 1) {
            // 前の大きな本文を外す時間を含めないよう、小さな本文に替えてから測る。
            await gitDiff.select(json, revision, 0, revision, small, true);
            void document.querySelector('.body').scrollHeight;
            await new Promise(resolve => setTimeout(resolve, 50));
            const start = performance.now();
            await gitDiff.select(json, revision, 0, revision, data, true);
            void document.querySelector('.body').scrollHeight;
            best = Math.min(best, performance.now() - start);
        }
        const view = document.querySelector('.mdd-view');
        results.push([kind, lines, Math.round(best), view.dataset.elements ?? 'limit',
                      view.querySelectorAll('*').length].join(' '));
    }
    return results.join('\\n');
    """

@Suite(.enabled(if: GitWorktree.executable() != nil
                && ProcessInfo.processInfo.environment["TSUZURA_MARKDOWN_DIFF_BENCHMARK"] == "1"))
@MainActor struct GitMarkdownDiffBenchmark {
    @Test func renderedDiffDrawTime() async throws {
        try await withBrowser { browser, window in
            let root = try repository(browser.activePane)
            try Data("a\n".utf8).write(to: root.appending(path: "a.md"))
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            let json = String(decoding: try JSONEncoder().encode(view.state.files), as: UTF8.self)
            let spec = ProcessInfo.processInfo.environment["TSUZURA_MARKDOWN_DIFF_CASES"]
                ?? "flat:3740,bullets:1990,prose:2480,callout:3300,quote:7480,code:3320,table:800"
            for item in spec.split(separator: ",") {
                let parts = item.split(separator: ":")
                let result = try await view.diff.callAsyncJavaScript(
                    markdownDrawScript,
                    arguments: ["json": json, "revision": view.state.revision,
                                "cases": [[String(parts[0]), Int(parts[1])!]], "rounds": 3],
                    in: nil, contentWorld: .defaultClient)
                print("計測 種類 行 ミリ秒 見積もり 実際の要素: " + (result as? String ?? ""))
            }
        }
    }
}
