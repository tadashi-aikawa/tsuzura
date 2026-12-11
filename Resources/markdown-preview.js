const markdown = markdownit({ html: false });

const renderImage = markdown.renderer.rules.image;
markdown.renderer.rules.image = (tokens, index, options, env, renderer) => {
    const token = tokens[index];
    const path = token.attrGet("src");
    // 画像のURLにはローカルパスだけを使い、リモート画像は代替テキストを表示する。
    if (!path || /^[a-z][a-z\d+.-]*:|^\/\/|\\/i.test(path)) {
        return markdown.utils.escapeHtml(renderer.renderInlineAsText(token.children, options, env));
    }
    const url = new URL(path, env.imageBase);
    token.attrSet("src", url.href);
    return renderImage(tokens, index, options, env, renderer);
};
// リンクの文字は残し、遷移とコンテキストメニューの「リンクを開く」を無効にする。
markdown.renderer.rules.link_open = () => '<a role="link" aria-disabled="true">';

let coloring = Promise.resolve();

function sourceLines(lines, matchLine) {
    const fragment = document.createDocumentFragment();
    for (const [index, content] of lines.entries()) {
        if (index) fragment.append("\n");
        const line = document.createElement("span");
        line.className = index === matchLine ? "line match" : "line";
        line.append(content);
        fragment.append(line);
    }
    return fragment;
}

async function colorCode(code, language, matchLine) {
    if (!code.isConnected) return;
    const lines = await previewSyntax.tokens(code.textContent, language.toLowerCase());
    if (!lines || !code.isConnected) return;
    const fragments = lines.map(tokens => {
        const line = document.createDocumentFragment();
        for (const token of tokens) {
            const span = document.createElement("span");
            span.textContent = token.content;
            span.style.setProperty("--light", token.variants.light.color);
            span.style.setProperty("--dark", token.variants.dark.color);
            for (const theme of ["light", "dark"]) {
                // TextMateのFontStyleは斜体が1、太字が2のビットマスク。
                const style = token.variants[theme].fontStyle;
                if (style > 0 && (style & 1)) span.classList.add(theme + "-italic");
                if (style > 0 && (style & 2)) span.classList.add(theme + "-bold");
            }
            line.append(span);
        }
        return line;
    });
    code.replaceChildren(sourceLines(fragments, matchLine));
}

// 本文を先に返し、ブロックの間でイベントループへ戻る。差し替え済みのDOMへは書き込まない。
function scheduleColors(blocks) {
    coloring = (async () => {
        for (const block of blocks) {
            if (!block.code.isConnected) return;
            await new Promise(resolve => setTimeout(resolve, 0));
            try { await colorCode(block.code, block.language, block.matchLine); }
            catch { /* 文法を処理できなかったブロックには色なしの本文が残る。 */ }
        }
    })();
}

function renderSource(source, language, matchPosition) {
    const code = document.createElement("code");
    const pre = document.createElement("pre");
    pre.className = "source";
    pre.append(code);
    const prefix = matchPosition == null ? null : source.slice(0, matchPosition);
    const matchLine = prefix == null ? -1 : prefix.split("\n").length - 1;
    code.append(sourceLines(source.split("\n"), matchLine));
    document.body.replaceChildren(pre);
    window.scrollTo(0, 0);
    const hit = code.querySelector(".match");
    if (hit) {
        const range = document.createRange();
        range.setStart(hit.firstChild, prefix.length - prefix.lastIndexOf("\n") - 1);
        range.collapse(true);
        const rect = range.getBoundingClientRect();
        if (rect.height && rect.bottom > innerHeight) window.scrollBy(0, rect.top - innerHeight / 2);
        else if (!rect.height) hit.scrollIntoView({ block: "nearest" });
    }
    scheduleColors(language ? [{ code, language, matchLine }] : []);
}

function renderMarkdown(source, keepsScroll, imageBase) {
    const top = keepsScroll ? window.scrollY : 0;
    const fragment = document.createDocumentFragment();
    const header = /^---[ \t]*\n(?:[\s\S]*?\n)?(?:---|\.\.\.)[ \t]*(?:\n|$)/.exec(source);
    // 区切り線で始まる通常の本文と区別するため、最初のデータ行はYAMLのキーを持つものに限る。
    const firstField = header?.[0].split("\n").slice(1).find(line => line.trim() && !line.trimStart().startsWith("#"));
    if (firstField && /^(?:[^\s:[\]{}#][^:]*:(?:\s|$)|\{.*\}$)/.test(firstField.trimStart())) {
        const pre = document.createElement("pre");
        pre.className = "front-matter";
        pre.textContent = header[0].trimEnd();
        fragment.append(pre);
        source = source.slice(header[0].length);
    }
    const template = document.createElement("template");
    template.innerHTML = markdown.render(source, { imageBase });
    for (const item of template.content.querySelectorAll("li")) {
        const paragraph = item.firstElementChild;
        const first = paragraph?.tagName === "P" ? paragraph.firstChild : item.firstChild;
        if (first?.nodeType !== Node.TEXT_NODE) continue;
        const marker = /^\[([ xX])\]\s+/.exec(first.data);
        if (!marker) continue;
        const checkbox = document.createElement("input");
        checkbox.type = "checkbox";
        checkbox.disabled = true;
        checkbox.checked = marker[1] !== " ";
        first.deleteData(0, marker[0].length);
        first.before(checkbox);
        item.classList.add("task");
    }
    fragment.append(template.content);
    document.body.replaceChildren(fragment);
    window.scrollTo(0, top);
    const blocks = [];
    let remaining = 32 * 1024;
    const encoder = new TextEncoder();
    for (const code of document.querySelectorAll("pre > code[class^='language-']")) {
        const language = code.className.slice("language-".length).toLowerCase();
        if (!previewSyntax.hasLanguage(language)) continue;
        const size = encoder.encode(code.textContent).length;
        if (size > 16 * 1024 || size > remaining) continue;
        remaining -= size;
        blocks.push({ code, language });
        if (blocks.length === 32 || !remaining) break;
    }
    scheduleColors(blocks);
}
