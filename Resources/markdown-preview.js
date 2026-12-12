const markdown = markdownit({ html: true });

const wikiPattern = /(!?)\[\[([^\[\]\n|]+?)(?:\\?\|([^\[\]\n]*))?\]\]/y;
markdown.inline.ruler.before("link", "wikilink", (state, silent) => {
    // リンクラベルの終端を探す段階では、markdown-itに角括弧の対応を数えさせる。
    if (silent) return false;
    wikiPattern.lastIndex = state.pos;
    const match = wikiPattern.exec(state.src);
    if (!match || wikiPattern.lastIndex > state.posMax) return false;
    const target = match[2].trim();
    if (!target) return false;
    state.pos = wikiPattern.lastIndex;
    const alias = match[3]?.trim();
    const [path, ...sections] = target.split("#");
    const filename = path.split("/").pop();
    const heading = sections.join(" > ");
    const label = [filename, heading.startsWith("^") ? "" : heading].filter(Boolean).join(" > ");
    const token = state.push("wikilink", state.linkLevel ? "span" : "a", 0);
    token.content = alias || label || (heading.startsWith("^") ? heading.slice(1) : target);
    if (match[1] && /\.(?:avif|bmp|gif|heic|ico|jpe?g|png|svg|tiff?|webp)$/i.test(path)
        && !/^[a-z][a-z\d+.-]*:|^\/\/|\\/i.test(path)) {
        const size = /^(\d+)(?:x(\d+))?$/.exec(alias || "");
        token.content = size ? filename : alias || filename;
        token.meta = { path, size };
    }
    return true;
});
markdown.renderer.rules.wikilink = (tokens, index) => {
    const { content, meta, tag } = tokens[index];
    let body = markdown.utils.escapeHtml(content);
    if (meta) {
        const path = meta.path.split("/").map(encodeURIComponent).join("/");
        const width = meta.size ? ' width="' + meta.size[1] + '"' : "";
        const height = meta.size?.[2] ? ' height="' + meta.size[2] + '"' : "";
        body = '<img data-wiki src="' + markdown.utils.escapeHtml(path) + '" alt="' + body + '"' + width + height + '>';
    }
    return tag === "span" ? "<span>" + body + "</span>" : '<a role="link" aria-disabled="true">' + body + '</a>';
};

const htmlNamespace = "http://www.w3.org/1999/xhtml";
const svgNamespace = "http://www.w3.org/2000/svg";
const htmlTags = new Set(("a abbr article aside b blockquote br caption code dd del details div dl dt em figcaption figure " +
    "h1 h2 h3 h4 h5 h6 hr i img ins kbd li mark ol p pre rp rt ruby s samp section small span strong sub summary sup " +
    "table tbody td tfoot th thead tr u ul var wbr").split(" "));
const svgTags = new Set("svg g title path rect circle ellipse line polyline polygon text tspan".split(" "));
const omitContents = new Set(("script style template textarea title xmp noscript noembed noframes iframe object " +
    "embed select math plaintext").split(" "));
// HTMLパーサーが後続の本文を要素の中へ取り込む前に、該当する開始・終了タグを文字に戻す。
const filteredTagStart = new RegExp("<(?=/?(?:" + [...omitContents, "foreignobject", "desc"].join("|") + ")(?=[\\t\\n\\f\\r />]))", "gi");
const svgAttributes = new Set(("viewBox preserveAspectRatio width height x y dx dy x1 x2 y1 y2 cx cy r rx ry d points " +
    "transform fill-rule stroke-width stroke-linecap stroke-linejoin stroke-dasharray opacity fill-opacity " +
    "stroke-opacity text-anchor font-size").split(" "));

// コメント、CDATA、属性値の中に書かれた終了タグを数えない。
const rawMarkup = /(<!--[\s\S]*?(?:-->|$)|<!\[CDATA\[[\s\S]*?(?:\]\]>|$)|<\/?[a-z](?:[^<>"']|"[^"]*"|'[^']*')*>)/gi;
const svgOpening = /^<svg(?=[\t\n\f\r />])/i;

function escapeUnclosedSVG(tokens) {
    const openings = [];
    const fragments = new Map();
    for (const token of tokens) {
        if (token.type !== "html_inline" && token.type !== "html_block") continue;
        if (!openings.length && !/<svg(?=[\t\n\f\r />])/i.test(token.content)) continue;
        const parts = token.content.split(rawMarkup);
        for (let i = 1; i < parts.length; i += 2) {
            const tag = parts[i];
            if (svgOpening.test(tag) && !tag.endsWith("/>")) {
                openings.push({ parts, i });
                fragments.set(token, parts);
            } else if (/^<\/svg[\t\n\f\r ]*>$/i.test(tag)) {
                openings.pop();
            } else if (openings.length && tag.startsWith("<![CDATA[") && !tag.endsWith("]]>")) {
                parts[i] = "&lt;" + tag.slice(1);
                fragments.set(token, parts);
            }
        }
    }
    for (const { parts, i } of openings) parts[i] = "&lt;" + parts[i].slice(1);
    for (const [token, parts] of fragments) token.content = parts.join("");
}

markdown.core.ruler.after("inline", "unclosed_svg", state => {
    const tokens = state.tokens;
    for (let i = 0; i < tokens.length; i++) {
        const token = tokens[i];
        if (token.type === "inline") escapeUnclosedSVG(token.children);
        if (token.type === "html_block") {
            const start = i;
            while (tokens[i + 1]?.type === "html_block") i++;
            escapeUnclosedSVG(tokens.slice(start, i + 1));
        }
    }
});

// 単独のプレースホルダーや型引数は、元の大文字小文字と閉じタグも含めて文字として残す。
function renderRawToken(tokens, index) {
    const raw = tokens[index].content;
    const name = /^\s*<\/?([a-z][a-z0-9]*)\s*\/?>\s*$/i.exec(raw)?.[1];
    if (name) {
        const tag = name.toLowerCase();
        if (tag === "command" || (!omitContents.has(tag) && !htmlTags.has(tag) && !svgTags.has(tag)
            && document.createElement(tag) instanceof HTMLUnknownElement
            && document.createElementNS(svgNamespace, name).constructor === SVGElement)) {
            return markdown.utils.escapeHtml(raw);
        }
    }
    return raw.replace(filteredTagStart, "&lt;");
}
markdown.renderer.rules.html_inline = renderRawToken;
markdown.renderer.rules.html_block = renderRawToken;

function localImageURL(path, base, wiki) {
    path = path?.trim();
    if (!path || /^[a-z][a-z\d+.-]*:|^\/\/|[\\\x00-\x1f]/i.test(path)) return null;
    const url = URL.parse(path, base);
    if (url?.protocol !== "tsuzura-image:" || url.host !== "local") return null;
    // 同じサイトパスでも、文書ごとに探索ルートと最寄りの画像が異なる。
    if (wiki) url.search = "?wiki";
    else if (path.startsWith("/")) url.search = new URLSearchParams({ site: base, query: url.search });
    else if (url.search.startsWith("?site=")) url.searchParams.delete("site");
    return url.href;
}

function copyMarkup(node, parent, imageBase) {
    if (node.nodeType === Node.TEXT_NODE) {
        parent.append(node.data);
        return;
    }
    if (node.nodeType !== Node.ELEMENT_NODE) return;
    const tag = node.localName;
    const svg = node.namespaceURI === svgNamespace;
    if (svg ? !svgTags.has(tag) : node.namespaceURI !== htmlNamespace || omitContents.has(tag)) return;
    if (!svg && !htmlTags.has(tag)) {
        for (const child of node.childNodes) copyMarkup(child, parent, imageBase);
        return;
    }

    // templateと同じ不活性な文書内で組み立てる。元の要素や属性を表示用の文書へ移さない。
    const clean = parent.ownerDocument.createElementNS(node.namespaceURI, tag);
    if (svg) {
        for (const { name, value } of node.attributes) {
            if (svgAttributes.has(name)) clean.setAttribute(name, value);
            if ((name === "fill" || name === "stroke") && /^(?:#[a-f\d]{3,8}|[a-z]+|rgba?\([\d.,%\s]+\))$/i.test(value)) {
                clean.setAttribute(name, value);
            }
        }
    } else {
        if (tag === "img") {
            const url = localImageURL(node.getAttribute("src"), imageBase, node.hasAttribute("data-wiki"));
            if (!url) {
                parent.append(node.alt);
                return;
            }
            clean.setAttribute("src", url);
            clean.setAttribute("alt", node.alt);
        }
        if (tag === "a") {
            clean.setAttribute("role", "link");
            clean.setAttribute("aria-disabled", "true");
        }
        if (tag === "details" && node.hasAttribute("open")) clean.setAttribute("open", "");
        if (tag === "code" && /^language-[\w.+#-]+$/.test(node.className)) clean.className = node.className;
        if (node.hasAttribute("title")) clean.setAttribute("title", node.getAttribute("title"));
        const copyAttribute = (name, pattern) => {
            const value = node.getAttribute(name);
            if (value !== null && pattern.test(value)) clean.setAttribute(name, value);
        };
        if (tag === "img") {
            copyAttribute("width", /^\d+%?$/);
            copyAttribute("height", /^\d+%?$/);
        }
        if (tag === "td" || tag === "th") {
            copyAttribute("colspan", /^\d+$/);
            copyAttribute("rowspan", /^\d+$/);
        }
        if (tag === "ol") copyAttribute("start", /^-?\d+$/);
        if (["div", "p", "th", "td"].includes(tag)) {
            // markdown-itは表の列揃えをstyleで返す。方向だけを読み、style自体は引き継がない。
            const align = node.getAttribute("align") || node.style.textAlign;
            if (/^(left|right|center)$/i.test(align)) clean.setAttribute("align", align);
        }
    }
    parent.append(clean);
    for (const child of node.childNodes) copyMarkup(child, clean, imageBase);
}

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
    template.innerHTML = markdown.render(source);
    const body = template.content.ownerDocument.createDocumentFragment();
    for (const node of template.content.childNodes) copyMarkup(node, body, imageBase);
    for (const image of body.querySelectorAll("img")) {
        image.addEventListener("error", () => image.replaceWith(image.alt), { once: true });
    }
    for (const item of body.querySelectorAll("li")) {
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
    fragment.append(body);
    for (const image of fragment.querySelectorAll("img[width][height]")) {
        const width = image.getAttribute("width"), height = image.getAttribute("height");
        if (/^\d+$/.test(width) && /^\d+$/.test(height) && Number(width) > 0 && Number(height) > 0) {
            image.style.aspectRatio = width + " / " + height;
            image.style.height = "auto";
        }
    }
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
