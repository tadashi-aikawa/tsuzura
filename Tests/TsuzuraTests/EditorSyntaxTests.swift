import AppKit
import Darwin
import JavaScriptCore
import Testing
import TsuzuraCore
@testable import Tsuzura

@Test @SyntaxActor func editorSyntaxRetriesTimedOutLinesFromTheirIncomingState() throws {
    let context = try #require(JSContext())
    context.evaluateScript(try WebPreview.resource("shiki.min.js"))
    context.evaluateScript(#"""
        const source = "/* note */ let x = 12; ".repeat(50) + "/*\nlet inside = 1\n*/ let outside = 2";
        const session = () => previewSyntax.editorSession("swift", "github-light", [], 1);
        let tick = 0;
        Date.now = () => tick;
        const expected = session()(source).rows;
        // 最初の行で時計を進め、再試行直前のキャンセル確認で止める。
        const once = session();
        let checks = 0;
        Date.now = () => ++tick;
        const retried = once(source, () => {
            if (++checks === 2) Date.now = () => tick;
            return false;
        });
        const cached = once(source);
        // 次は両方の試行で期限を超える。同じ本文をもう一度渡すまで暫定色を使う。
        const twice = session();
        Date.now = () => ++tick;
        const partial = twice(source);
        Date.now = () => tick;
        const repaired = twice(source);
        const settled = twice(source);
        """#)
    try #require(context.exception == nil)
    #expect(context.evaluateScript("JSON.stringify(retried.rows) === JSON.stringify(expected)")?.toBool() == true)
    #expect(context.evaluateScript("cached.rows.length")?.toInt32() == 0)
    #expect(context.evaluateScript("JSON.stringify(partial.rows[0]) !== JSON.stringify(expected[0])")?.toBool() == true)
    #expect(context.evaluateScript("repaired.first === 0 && JSON.stringify(repaired.rows) === JSON.stringify(expected)")?.toBool() == true)
    #expect(context.evaluateScript("settled.rows.length")?.toInt32() == 0)
}

@Test func editorSyntaxLimitsLineLengthInUTF16() async throws {
    let syntax = EditorSyntax()
    let url = URL(filePath: "/test.swift")
    let line = "//" + String(repeating: "🦉", count: 8191)
    #expect(line.utf16.count == 16384)
    let boundary = await syntax.colors(for: line + "\n\nlet x = 1", url: url, dark: false)
    try #require(boundary.count == 3)
    #expect(boundary[0].first == 16384 && boundary[1].isEmpty && !boundary[2].isEmpty)
    let longer = await syntax.colors(for: line + "x\n\nlet x = 1", url: url, dark: false)
    #expect(longer == [[], [], boundary[2]])
}

@Test(arguments: ["js", "json"])
func editorSyntaxSkipsMinifiedSingleLineAtOneMiB(_ ext: String) async {
    let source = "[" + String(repeating: "0,", count: 524_286) + "10]"
    let url = URL(filePath: "/min.\(ext)")
    #expect(source.utf8.count == 1024 * 1024)
    #expect(await EditorSyntax().colors(for: source, url: url, dark: false) == [[]])
}

@Test func editorSyntaxKeepsTheUnchangedTailAfterStreamingMultipleBatches() async throws {
    let syntax = EditorSyntax(tokenizeTimeLimit: 0)
    let url = URL(filePath: "/test.swift")
    let header = "import Foundation\n"
    let tail = "let end = 2"
    let original = await syntax.colors(for: header + tail, url: url, dark: false)
    try #require(original.count == 2)
    // 変更範囲を途中経過の2回分にそろえ、最終結果で補わずに描画用の配列を組み立てる。
    let count = 64 + 512
    let line = "let value = 1\n"
    let body = String(repeating: line, count: count)
    let commented = "/*\n" + String(repeating: line, count: count - 2) + "*/\n"
    for middle in [body, commented, body] {
        let text = header + middle + tail
        let (batches, continuation) = AsyncStream<(Int, [[Int]])>.makeStream()
        let streamed = await syntax.colors(for: text, url: url, dark: false) { first, batch in
            continuation.yield((first, batch))
        }
        continuation.finish()
        var displayed = [original[0]] + Array(repeating: [Int](), count: count) + [original[1]]
        var starts = [Int]()
        for await (first, batch) in batches {
            starts.append(first)
            let end = first + batch.count
            try #require(first >= 1 && end <= count + 1)
            displayed.replaceSubrange(first..<end, with: batch)
        }
        try #require(starts == [1, 65])
        #expect(displayed == streamed)
        let fresh = await EditorSyntax(tokenizeTimeLimit: 0).colors(for: text, url: url, dark: false)
        #expect(!streamed.isEmpty && streamed == fresh)
    }
}

@Test @SyntaxActor func editorSyntaxReparsesMarkdownAfterLoadingAnEmbeddedGrammar() throws {
    // 文法の登録順を独立させ、同じMarkdownのセッションにCSSを後から読み込む。
    let context = try #require(JSContext())
    context.evaluateScript(try WebPreview.resource("shiki.min.js"))
    context.setObject("# Title\n\n```css\na { color: red }\n```", forKeyedSubscript: "source" as NSString)
    context.evaluateScript("""
        Date.now = () => 0;
        const markdown = previewSyntax.editorSession("markdown", "github-light", ["```css\\ndiv { margin: 2px; }\\n```"]);
        const before = markdown(source);
        const unchanged = markdown(source);
        previewSyntax.editorSession("css", "github-light");
        const after = markdown(source);
        const fresh = previewSyntax.editorSession("markdown", "github-light")(source);
        """)
    try #require(context.exception == nil)
    #expect(context.evaluateScript("unchanged.rows.length")?.toInt32() == 0)
    #expect(context.evaluateScript("after.first === 0 && after.kept === 0 && after.rows.length === 5")?.toBool() == true)
    #expect(context.evaluateScript("JSON.stringify(after.rows[3]) !== JSON.stringify(before.rows[3])")?.toBool() == true)
    #expect(context.evaluateScript("JSON.stringify(after.rows) === JSON.stringify(fresh.rows)")?.toBool() == true)
}

@Test @SyntaxActor func editorSyntaxColorsJSXTagsOnFirstUse() throws {
    let context = try #require(JSContext())
    context.evaluateScript(try WebPreview.resource("shiki.min.js"))
    let factory = try #require(context.evaluateScript("""
        let passes = [], tick = 0;
        (lang, theme, samples) => {
            const session = previewSyntax.editorSession(lang, theme, samples);
            return (text, cancelled) => {
                Date.now = passes.length === 0 ? () => tick += 501 : () => tick;
                const patch = session(text, cancelled);
                passes.push(patch);
                return patch;
            };
        }
        """))
    let source = #"const view = <h1 title="渦">{name}</h1>;"#
    let rows = EditorSyntax(factory: { factory }).colors(for: source, url: URL(filePath: "/test.tsx"), dark: false)
    try #require(context.exception == nil)
    #expect(context.evaluateScript("passes.length === 2 && passes[0].unsettled && !passes[1].unsettled")?.toBool() == true)
    #expect(context.evaluateScript("JSON.stringify(passes[0].rows) !== JSON.stringify(passes[1].rows)")?.toBool() == true)
    let row = try #require(rows.first)
    let endOfTagName = (source as NSString).range(of: "h1").upperBound
    let run = try #require(stride(from: 0, to: row.count, by: 2).first { row[$0] >= endOfTagName })
    #expect(row[run + 1] == 0x22863a)
}

@Test @SyntaxActor func editorSyntaxChecksCancellationBeforeEachLineAndAt500Milliseconds() throws {
    let context = try #require(JSContext())
    context.evaluateScript(try WebPreview.resource("shiki.min.js"))
    context.evaluateScript(#"""
        function cancelAtSecondCheck(elapsed, source) {
            const session = previewSyntax.editorSession("javascript", "github-light");
            let checks = 0;
            const patch = session(source, () => {
                if (++checks === 2) return true;
                let first = true;
                Date.now = () => {
                    if (!first) return elapsed;
                    first = false;
                    return 0;
                };
                return false;
            });
            return patch === null;
        }
        """#)
    #expect(context.evaluateScript("cancelAtSecondCheck(499, 'let x')")?.toBool() == false)
    #expect(context.evaluateScript("cancelAtSecondCheck(500, 'let x')")?.toBool() == true)
    #expect(context.evaluateScript(#"cancelAtSecondCheck(499, 'let x\nlet y')"#)?.toBool() == true)
    try #require(context.exception == nil)
}

@Test(arguments: [1, 3, 5, 6])
@SyntaxActor func editorSyntaxRetriesWhileUnsettledUpToFourTimes(settledOnPass: Int) throws {
    let context = try #require(JSContext())
    context.setObject(settledOnPass, forKeyedSubscript: "settledOnPass" as NSString)
    let factory = try #require(context.evaluateScript("""
        let calls = 0;
        () => () => {
            calls++;
            return { first: 0, kept: 0, rows: [[1, calls]], unsettled: calls < settledOnPass };
        }
        """))
    let rows = EditorSyntax(factory: { factory }).colors(for: "x", url: URL(filePath: "/test.js"), dark: false)
    let expectedCalls = min(settledOnPass, 5)
    #expect(context.evaluateScript("calls")?.toInt32() == Int32(expectedCalls))
    #expect(rows == [[1, expectedCalls]])
}

@Test @SyntaxActor func editorSyntaxCachesRepeatedTimeoutsUntilTheLineChanges() throws {
    let context = try #require(JSContext())
    context.evaluateScript(try WebPreview.resource("shiki.min.js"))
    context.evaluateScript(#"""
        let tick = 0;
        Date.now = () => ++tick;
        const session = previewSyntax.editorSession("javascript", "github-light", [], 1);
        const long = "const x = 12; ".repeat(100);
        const source = long + "\n" + long;
        const initial = session(source);
        // 未確定の2行を下へ移す。挿入行は初回、既存の2行は上限に達する。
        const moved = session("1\n" + source);
        const retried = session("1\n" + source);
        const cached = session("1\n" + source);
        const edit = session("1\n" + long + "\n" + long + "0");
        const lastRetry = session("1\n" + long + "\n" + long + "0");
        """#)
    try #require(context.exception == nil)
    #expect(context.evaluateScript("initial.unsettled && moved.unsettled")?.toBool() == true)
    #expect(context.evaluateScript("!retried.unsettled && retried.rows.length === 1 && retried.kept === 2")?.toBool() == true)
    #expect(context.evaluateScript("!cached.unsettled && cached.rows.length === 0")?.toBool() == true)
    #expect(context.evaluateScript("edit.unsettled && edit.first === 2 && !lastRetry.unsettled && lastRetry.first === 2")?.toBool() == true)
}

@Test func editorSyntaxReusesGrammarStateAcrossLineEdits() async throws {
    // 差分と全文の等価性は実時間に依存させない。期限を超えた場合は上の再試行テストで照合する。
    let syntax = EditorSyntax(tokenizeTimeLimit: 0)
    let file = URL(filePath: "/sample")
    let prefix = "#!/usr/bin/env swift\n"
    for body in ["/* 🦉\nlet x = 1\n*/\nlet y = 2", "/* 🦉\n*/\nlet y = 2", "let y = 2", "\nlet y = 2", ""] {
        let source = prefix + body
        let increment = await syntax.colors(for: source, url: file, dark: false)
        #expect(!increment.isEmpty)
        let fresh = await EditorSyntax(tokenizeTimeLimit: 0).colors(for: source, url: file, dark: false)
        #expect(increment == fresh)
    }
    let large = prefix + String(repeating: "日", count: EditorSyntax.byteLimit / 3)
    #expect(await syntax.colors(for: large, url: file, dark: false).isEmpty)
    #expect(await syntax.colors(for: "plain", url: file, dark: false).isEmpty)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["TSUZURA_EDITOR_BENCHMARK"] == "1"))
@MainActor func editorSyntaxMeasuresOpenAndInsert() async throws {
    func footprint() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let capacity = Int(count)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : nil
    }
    let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let swift = try String(contentsOf: root.appending(path: "Sources/Tsuzura/PaneController.swift"), encoding: .utf8)
    let typescript = "export interface Page { title: string; id: number }\n" +
        (try String(contentsOf: root.appending(path: "scripts/shiki/bundle.mjs"), encoding: .utf8))
    for size in [64, 256, 1024] {
        for (ext, source) in [("swift", swift), ("ts", typescript)] {
            try await withBrowser(fixtureExtension: ext) { browser, window in
                let url = try #require(browser.activePane.previewEntry?.url)
                // 末尾のキーワードで再解析の波及を確認する。先頭の空白3つは入力前に削る。
                let last = "\nlet end = 1"
                var bytes = Data("   let start = 1\n".utf8)
                let limit = size * 1024 - last.utf8.count
                while bytes.count < limit { bytes.append(contentsOf: source.utf8) }
                bytes = bytes.prefix(limit)
                while bytes.last != 10 { bytes.removeLast() }
                bytes.append(Data(repeating: 32, count: limit - bytes.count))
                bytes.append(contentsOf: last.utf8)
                try bytes.write(to: url)
                let before = try #require(footprint())
                let opened = ContinuousClock.now
                _ = browser.activePane.handle(key: KeyStroke("\r"))
                try await waitFor { browser.activePane.fileEditor != nil }
                let editor = try #require(browser.activePane.fileEditor)
                let drawing = editor.syntaxDrawing
                window.contentView?.layoutSubtreeIfNeeded()
                @MainActor func draw() throws {
                    let rect = editor.textView.visibleRect
                    let bitmap = try #require(editor.textView.bitmapImageRepForCachingDisplay(in: rect))
                    editor.textView.cacheDisplay(in: rect, to: bitmap)
                }
                while drawing.rows.first?.isEmpty != false && drawing.pending != nil {
                    try await Task.sleep(for: .milliseconds(1))
                }
                try draw()
                let initial = opened.duration(to: .now)
                await drawing.pending?.value
                let complete = opened.duration(to: .now)
                let after = try #require(footprint())
                let endBefore = try #require(drawing.rows.last)
                let storage = drawing.rows.capacity * MemoryLayout<[Int]>.stride +
                    drawing.rows.reduce(0) { $0 + $1.capacity * MemoryLayout<Int>.stride }
                _ = editor.key("3")
                _ = editor.key("x")
                await drawing.pending?.value
                _ = editor.key("i")
                let startBefore = try #require(drawing.rows.first)
                let input = ContinuousClock.now
                editor.textView.insertText("a", replacementRange: editor.textView.selectedRange())
                let returned = input.duration(to: .now)
                await drawing.pending?.value
                try draw()
                let recolor = input.duration(to: .now)
                #expect(editor.model.text.hasPrefix("alet"))
                #expect(drawing.rows.first != startBefore)
                let first = drawing.rows.first
                let edit = ContinuousClock.now
                editor.textView.insertText("/*", replacementRange: NSRange(location: 0, length: 0))
                let commentInput = edit.duration(to: .now)
                while drawing.rows.first == first && drawing.pending != nil {
                    try await Task.sleep(for: .milliseconds(1))
                }
                let comment = edit.duration(to: .now)
                let move = ContinuousClock.now
                _ = editor.key("\u{1b}")
                _ = editor.key("j")
                _ = editor.key("\u{04}")
                let moved = move.duration(to: .now)
                #expect(editor.model.row > 1 && editor.scrollView.contentView.bounds.minY > 0)
                #expect(editor.model.text.hasPrefix("/*alet"))
                if size == 1024 { #expect(drawing.pending != nil && drawing.rows.last == endBefore) }
                await drawing.pending?.value
                let reparse = edit.duration(to: .now)
                let endAfter = try #require(drawing.rows.last)
                #expect(endAfter != endBefore && endAfter.count == 2)
                // コメントを外して全文の解析を始め、先頭に色が付いたところで再度入力する。
                _ = editor.key("g")
                _ = editor.key("g")
                _ = editor.key("i")
                let enter = ContinuousClock.now
                editor.textView.insertText("\n", replacementRange: NSRange(location: 0, length: 1))
                let newline = enter.duration(to: .now)
                try await waitFor { drawing.rows[1].count > 2 }
                let superseded = try #require(drawing.pending)
                let interrupt = ContinuousClock.now
                editor.textView.insertText("/", replacementRange: NSRange(location: 0, length: 1))
                let interrupted = interrupt.duration(to: .now)
                #expect(superseded.isCancelled && editor.model.text.hasPrefix("/*alet"))
                await drawing.pending?.value
                #expect(drawing.rows.last == endAfter && drawing.rows.first?.count == 2)
                print("editor \(bytes.count) B .\(ext) open+draw=\(initial) complete=\(complete) input=\(returned) recolor+draw=\(recolor) commentInput=\(commentInput) move=\(moved) comment=\(comment) reparse=\(reparse) newline=\(newline) interrupt=\(interrupted) rows=\(storage) B footprint=\(before)->\(after) B")
            }
        }
    }
}
