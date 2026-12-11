const markdown = markdownit({
    html: false,
    // 色付けしないコードはmarkdown-itがエスケープする。
    highlight: () => ""
});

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
}
