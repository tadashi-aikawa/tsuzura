import AppKit
import Testing
import WebKit
@testable import Tsuzura
@testable import TsuzuraCore

@MainActor
private func mouse(_ type: NSEvent.EventType, at point: NSPoint, in view: NSView, clicks: Int = 1) throws -> NSEvent {
    let window = try #require(view.window)
    return try #require(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                           context: nil, eventNumber: 1, clickCount: clicks, pressure: 1))
}

/// 上段とコミットグラフの間の帯をクリックする。帯の上ではGitView自身がクリックを受けることを確かめてから渡す。
/// テストの非表示ウィンドウはドラッグを配送しないので、ビューへ直接渡す。
@MainActor
private func click(_ view: GitView, _ type: NSEvent.EventType, at point: NSPoint, clicks: Int = 1) throws {
    let window = try #require(view.window)
    let event = try mouse(type, at: point, in: view, clicks: clicks)
    switch type {
    case .leftMouseDown:
        try #require(window.contentView?.superview?.hitTest(event.locationInWindow) === view)
        view.mouseDown(with: event)
    case .leftMouseDragged: view.mouseDragged(with: event)
    default: view.mouseUp(with: event)
    }
}

/// 帯をドラッグする。グラフは下にあるので、上へ動かすと高くなる。
@MainActor
private func dragGraphGap(_ view: GitView, by offset: CGFloat, steps: Int = 3) throws {
    let start = NSPoint(x: view.bounds.midX, y: view.web.frame.maxY + 3)
    try click(view, .leftMouseDown, at: start)
    for step in 1...steps {
        try click(view, .leftMouseDragged, at: NSPoint(x: start.x, y: start.y + offset * CGFloat(step) / CGFloat(steps)))
    }
    try click(view, .leftMouseUp, at: NSPoint(x: start.x, y: start.y + offset))
}

@MainActor
private func diffScript(_ view: GitView, _ script: String) async throws -> Any? {
    try await view.diff.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .defaultClient)
}

/// ファイルツリーの幅と、境目の左端の位置。
@MainActor
private func treeLayout(_ view: GitView) async throws -> (tree: Double, diff: Double, grip: Double) {
    let value = try await diffScript(view, """
        const side = document.querySelector(".side").getBoundingClientRect();
        const pane = document.querySelector(".pane").getBoundingClientRect();
        return [side.width, pane.width, document.querySelector(".grip").getBoundingClientRect().left];
        """)
    let numbers = try #require(value as? [Double])
    return (numbers[0], numbers[1], numbers[2])
}

/// ツリーと差分の境目をページの中のポインターのイベントでドラッグする。
/// 合成したイベントでは setPointerCapture が使えないので、ページと同じコンテンツワールドで捕まえたことにする。
@MainActor
private func dragTreeGrip(_ view: GitView, by offsets: [Double], release: Bool = true) async throws {
    let x = try await treeLayout(view).grip + 3
    _ = try await view.diff.callAsyncJavaScript("""
        let captured = null;
        Element.prototype.setPointerCapture = id => { captured = id; };
        Element.prototype.hasPointerCapture = id => captured === id;
        Element.prototype.releasePointerCapture = () => { captured = null; };
        const grip = document.querySelector(".grip");
        const event = (type, x, buttons) => grip.dispatchEvent(new PointerEvent(type, {
          bubbles: true, cancelable: true, pointerId: 7, isPrimary: true, button: 0, buttons, clientX: x, clientY: 10 }));
        event("pointerdown", x, 1);
        for (const offset of offsets) event("pointermove", x + offset, 1);
        if (release) event("pointerup", x + offsets.at(-1), 0);
        """, arguments: ["x": x, "offsets": offsets, "release": release], in: nil, contentWorld: .defaultClient)
}

@Suite(.enabled(if: GitWorktree.executable() != nil))
@MainActor struct GitSplitTests {
    @Test func graphGapDragsSharesAndRestores() async throws {
        let defaults = MemoryDefaults()
        try await withBrowser(defaults: defaults) { browser, window in
            let root = try repository(browser.activePane)
            // 未コミット変更のファイルを選び、パスの行と本文を表示させる。
            try Data((0..<200).map { "line \($0)\n" }.joined().utf8).write(to: root.appending(component: "0.rtf"))
            window.setContentSize(NSSize(width: 1000, height: 760))
            let view = try await openGraph(browser, window)
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(view.web.frame.height == 240)

            // 掴んだ位置から動かした分だけ高くなる。動かさずに離したクリックは、既定のままにする。
            try click(view, .leftMouseDown, at: NSPoint(x: 10, y: view.web.frame.maxY + 3))
            try click(view, .leftMouseUp, at: NSPoint(x: 10, y: view.web.frame.maxY + 3))
            #expect(browser.gitViewSplit.graphHeight == nil)
            try dragGraphGap(view, by: 100)
            #expect(view.web.frame.height == 340)
            #expect(view.diff.frame.minY == 347 && view.diff.frame.maxY == view.bounds.height)
            #expect(browser.gitViewSplit.graphHeight == 340)

            // 最小の大きさで止まり、範囲の外へ動かした分を溜めない。
            try dragGraphGap(view, by: -1_000)
            #expect(view.web.frame.height == GitViewSplit.minimumGraphHeight)
            try dragGraphGap(view, by: 50)
            #expect(view.web.frame.height == GitViewSplit.minimumGraphHeight + 50)
            try dragGraphGap(view, by: 2_000)
            #expect(view.bounds.height - view.diff.frame.minY == GitViewSplit.minimumUpperHeight)
            // 最小の上段でも、パスの行の下に本文の1行が見え、本文のスクロール領域がページの下へはみ出さない。
            await view.diffLoading?.value
            try await waitFor {
                try await diffScript(view, "return innerHeight") as? Double == Double(GitViewSplit.minimumUpperHeight)
            }
            let body = try #require(try await diffScript(view, """
                const body = document.querySelector(".body"), bar = document.querySelector(".bar");
                return [body.getBoundingClientRect().bottom, innerHeight, body.clientHeight, bar ? 1 : 0];
                """) as? [Double])
            #expect(body[3] == 1 && body[0] <= body[1] && body[2] >= 20)
            try dragGraphGap(view, by: -300)
            let chosen = try #require(browser.gitViewSplit.graphHeight)
            #expect(chosen == view.bounds.height - GitViewSplit.gap - GitViewSplit.minimumUpperHeight - 300)

            // ウィンドウを縮めても値は残し、最小の大きさを割らない。広げると元の高さへ戻る。
            // タブの行がある最小のウィンドウで、2つの最小がちょうど収まる。
            window.setContentSize(window.contentMinSize)
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(view.bounds.height >= GitViewSplit.minimumGraphHeight + GitViewSplit.gap + GitViewSplit.minimumUpperHeight)
            #expect(view.web.frame.height >= GitViewSplit.minimumGraphHeight)
            #expect(view.diff.frame.height >= GitViewSplit.minimumUpperHeight)
            #expect(browser.gitViewSplit.graphHeight == chosen)
            // 掴んで横にだけ動かしたときも、最小に収めて表示している高さで書き換えない。
            try dragGraphGap(view, by: 0)
            #expect(browser.gitViewSplit.graphHeight == chosen)
            window.setContentSize(NSSize(width: 1000, height: 760))
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(view.web.frame.height == chosen)

            // 掴んだままGitビューを隠したら(エディターへ移るとき)、書かずに取り消す。あとの離す知らせも効かない。
            let start = NSPoint(x: 10, y: view.web.frame.maxY + 3)
            try click(view, .leftMouseDown, at: start)
            try click(view, .leftMouseDragged, at: NSPoint(x: 10, y: start.y + 80))
            #expect(view.web.frame.height == chosen + 80)
            view.isHidden = true
            view.isHidden = false
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(view.web.frame.height == chosen)
            try click(view, .leftMouseUp, at: NSPoint(x: 10, y: start.y + 80))
            #expect(browser.gitViewSplit.graphHeight == chosen)
            // ウィンドウがキーでなくなったときも取り消す。
            try click(view, .leftMouseDown, at: start)
            try click(view, .leftMouseDragged, at: NSPoint(x: 10, y: start.y + 80))
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(view.web.frame.height == chosen)
            try click(view, .leftMouseDragged, at: NSPoint(x: 10, y: start.y + 90))
            try click(view, .leftMouseUp, at: NSPoint(x: 10, y: start.y + 90))
            #expect(view.web.frame.height == chosen && browser.gitViewSplit.graphHeight == chosen)

            // 裏のタブにいたGitビューも、ウィンドウに戻ったときに共有の高さへ合わせる。
            try sendEditorKeys("gt", in: window)
            try await waitFor { browser.activePane.gitView == nil }
            let other = try await openGraph(browser, window)
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(other.web.frame.height == chosen)
            try dragGraphGap(other, by: -40)
            // 一覧・新しいGitビュー・最初のGitビューの順に並んでいる。
            try sendEditorKeys("gt", in: window)
            try await waitFor { browser.activePane.gitView === view }
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(view.web.frame.height == chosen - 40)

            // 隠すときと終了するときに保存し、次の起動で読む。ダブルクリックで既定へ戻すと消す。
            #expect(defaults.object(forKey: BrowserWindowController.gitGraphHeightKey) == nil)
            browser.saveWindowState()
            #expect(defaults.object(forKey: BrowserWindowController.gitGraphHeightKey) as? Double == Double(chosen - 40))
            let gap = NSPoint(x: 10, y: view.web.frame.maxY + 3)
            try click(view, .leftMouseDown, at: gap)
            try click(view, .leftMouseUp, at: gap)
            try click(view, .leftMouseDown, at: gap, clicks: 2)
            try click(view, .leftMouseUp, at: gap, clicks: 2)
            window.contentView?.layoutSubtreeIfNeeded()
            #expect(view.web.frame.height == 240 && browser.gitViewSplit.graphHeight == nil)
            browser.saveWindowState()
            #expect(defaults.object(forKey: BrowserWindowController.gitGraphHeightKey) == nil)
        }
        defaults.set(321.5, forKey: BrowserWindowController.gitGraphHeightKey)
        try await withBrowser(defaults: defaults) { browser, _ in
            #expect(browser.gitViewSplit.graphHeight == 321.5)
            browser.saveWindowState()
            #expect(defaults.object(forKey: BrowserWindowController.gitGraphHeightKey) as? Double == 321.5)
        }
        for value: Any in ["300", Double.nan, Double.infinity, -1.0, 0.0] {
            defaults.set(value, forKey: BrowserWindowController.gitGraphHeightKey)
            defaults.set(value, forKey: BrowserWindowController.gitTreeWidthKey)
            try await withBrowser(defaults: defaults) { browser, _ in
                #expect(browser.gitViewSplit == GitViewSplit())
            }
        }
    }

    @Test func treeGripDragsSharesAndRestores() async throws {
        let defaults = MemoryDefaults()
        try await withBrowser(defaults: defaults) { browser, window in
            _ = try repository(browser.activePane)
            window.setContentSize(NSSize(width: 1000, height: 700))
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            #expect(try await treeLayout(view).tree == 282)

            try await dragTreeGrip(view, by: [20, 60])
            try await waitFor { browser.gitViewSplit.treeWidth != nil }
            #expect(browser.gitViewSplit.treeWidth == 342)
            #expect(try await treeLayout(view).tree == 342)
            #expect(try await diffScript(view, "return document.documentElement.classList.contains('dragging')") as? Bool == false)

            // 最小の幅で止まり、範囲の外へ動かした分を溜めない。差分の最小の幅も守る。
            try await dragTreeGrip(view, by: [-1_000])
            try await waitFor { browser.gitViewSplit.treeWidth == 120 }
            try await dragTreeGrip(view, by: [-1_000, 30])
            try await waitFor { browser.gitViewSplit.treeWidth == 150 }
            try await dragTreeGrip(view, by: [2_000])
            try await waitFor { browser.gitViewSplit.treeWidth != 150 }
            #expect(try await treeLayout(view).diff == 200)

            // ボタンを失った操作は元の幅へ戻し、知らせない。
            let chosen = try #require(browser.gitViewSplit.treeWidth)
            try await dragTreeGrip(view, by: [-100], release: false)
            #expect(try await treeLayout(view).tree == chosen - 100)
            _ = try await diffScript(view, """
                document.querySelector(".grip").dispatchEvent(new PointerEvent("pointermove", {
                  bubbles: true, pointerId: 7, isPrimary: true, buttons: 0, clientX: 10 }));
                """)
            #expect(try await treeLayout(view).tree == chosen)
            try await dragTreeGrip(view, by: [-100], release: false)
            _ = try await diffScript(view, "window.dispatchEvent(new Event('blur'))")
            #expect(try await treeLayout(view).tree == chosen)
            try await dragTreeGrip(view, by: [-300])
            try await waitFor { browser.gitViewSplit.treeWidth == chosen - 300 }

            // ウィンドウを縮めても値は残し、ツリーと差分の最小の幅を割らない。
            window.setContentSize(window.contentMinSize)
            window.contentView?.layoutSubtreeIfNeeded()
            try await waitFor { try await treeLayout(view).tree < chosen - 300 }
            let narrow = try await treeLayout(view)
            #expect(narrow.tree >= 120 && narrow.diff >= 200)
            #expect(browser.gitViewSplit.treeWidth == chosen - 300)
            // 掴んで縦にだけ動かしたときも、最小に収めて表示している幅で書き換えない。
            try await dragTreeGrip(view, by: [0, 0])
            #expect(try await diffScript(view, "return document.documentElement.style.getPropertyValue('--tree-width')") as? String
                == "\(Int(chosen - 300))px")
            window.setContentSize(NSSize(width: 1000, height: 700))
            window.contentView?.layoutSubtreeIfNeeded()
            try await waitFor { try await treeLayout(view).tree == chosen - 300 }
            #expect(browser.gitViewSplit.treeWidth == chosen - 300)

            // 掴んだままGitビューを隠したら(エディターへ移るとき)、書かずに取り消し、次のドラッグを始められる。
            try await dragTreeGrip(view, by: [-50], release: false)
            view.isHidden = true
            view.isHidden = false
            try await waitFor { try await treeLayout(view).tree == chosen - 300 }
            #expect(try await diffScript(view, "return document.documentElement.classList.contains('dragging')") as? Bool == false)
            // 終わりの知らせが無いまま残ったドラッグも、新しく掴むと捨てる。
            try await dragTreeGrip(view, by: [-50], release: false)
            try await dragTreeGrip(view, by: [10])
            try await waitFor { browser.gitViewSplit.treeWidth == chosen - 290 }
            try await dragTreeGrip(view, by: [-10])
            try await waitFor { browser.gitViewSplit.treeWidth == chosen - 300 }
            // 掴んだまま裏のタブへ移っても取り消す。
            try await dragTreeGrip(view, by: [-50], release: false)

            // ほかのGitビューも共有の幅で開き、裏のタブのGitビューは戻ったときに合わせる。
            try sendEditorKeys("gt", in: window)
            try await waitFor { browser.activePane.gitView == nil }
            let other = try await openGraph(browser, window)
            await other.diffLoading?.value
            #expect(try await treeLayout(other).tree == chosen - 300)
            try await dragTreeGrip(other, by: [40])
            try await waitFor { browser.gitViewSplit.treeWidth == chosen - 260 }
            try sendEditorKeys("gt", in: window)
            try await waitFor { browser.activePane.gitView === view }
            try await waitFor { try await treeLayout(view).tree == chosen - 260 }

            // 保存し、ダブルクリックで既定の幅へ戻すと消す。
            browser.saveWindowState()
            #expect(defaults.object(forKey: BrowserWindowController.gitTreeWidthKey) as? Double == Double(chosen - 260))
            _ = try await diffScript(view, "document.querySelector('.grip').dispatchEvent(new MouseEvent('dblclick', { bubbles: true }))")
            try await waitFor { browser.gitViewSplit.treeWidth == nil }
            #expect(try await treeLayout(view).tree == 282)
            browser.saveWindowState()
            #expect(defaults.object(forKey: BrowserWindowController.gitTreeWidthKey) == nil)
        }
        defaults.set(200.0, forKey: BrowserWindowController.gitTreeWidthKey)
        try await withBrowser(defaults: defaults) { browser, window in
            _ = try repository(browser.activePane)
            window.setContentSize(NSSize(width: 1000, height: 700))
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            #expect(try await treeLayout(view).tree == 200)
        }
    }

    @Test func diffLayoutIsSharedWithBackgroundGraphsAndRestored() async throws {
        let defaults = MemoryDefaults()
        let mode = "return document.querySelector('.layout-mode .on')?.textContent ?? ''"
        try await withBrowser(defaults: defaults) { browser, window in
            let root = try repository(browser.activePane)
            try Data("changed\n".utf8).write(to: root.appending(path: "a.txt"))
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            #expect(try await diffScript(view, mode) as? String == "左右")
            let splitTable = "return document.querySelectorAll('.src .split-diff-view').length"
            try await waitFor { (try await diffScript(view, splitTable) as? Int ?? 0) > 0 }
            // 切り替えるまでは既定の左右を保存しない。
            browser.saveWindowState()
            #expect(defaults.object(forKey: BrowserWindowController.gitDiffLayoutKey) == nil)
            try sendEditorKeys("gt", in: window)
            try await waitFor { browser.activePane.gitView == nil }
            let other = try await openGraph(browser, window)
            await other.diffLoading?.value
            try sendEditorKeys("s", in: window)
            try await waitFor { try await diffScript(other, mode) as? String == "1列" }
            // ソース差分は1列の表で描き直す。
            try await waitFor { try await diffScript(other, "return document.querySelectorAll('.src .diff-line').length") as? Int ?? 0 > 0 }
            #expect(try await diffScript(other, splitTable) as? Int == 0)
            // 裏のタブのGitビューは、ウィンドウに戻ったときに合わせる。
            try sendEditorKeys("gt", in: window)
            try await waitFor { browser.activePane.gitView === view }
            try await waitFor { try await diffScript(view, mode) as? String == "1列" }
            browser.saveWindowState()
            #expect(defaults.string(forKey: BrowserWindowController.gitDiffLayoutKey) == "unified")
        }
        try await withBrowser(defaults: defaults) { browser, window in
            #expect(browser.gitDiffLayout == .unified)
            let root = try repository(browser.activePane)
            try Data("changed\n".utf8).write(to: root.appending(path: "a.txt"))
            let view = try await openGraph(browser, window)
            await view.diffLoading?.value
            try await waitFor { try await diffScript(view, mode) as? String == "1列" }
        }
        defaults.set("diagonal", forKey: BrowserWindowController.gitDiffLayoutKey)
        try await withBrowser(defaults: defaults) { browser, _ in
            #expect(browser.gitDiffLayout == .split)
        }
    }
}
