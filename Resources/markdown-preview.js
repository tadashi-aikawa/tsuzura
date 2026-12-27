const markdown = markdownit({ html: true, linkify: true });
// ファイル名やメールアドレスをWebのリンクと取り違えない。
markdown.linkify.set({ fuzzyLink: false, fuzzyEmail: false });
// 原文でASCIIの範囲だけを自動判定に渡す。URLの直後の日本語をホスト名やパスに含めない。
const urlMatcher = markdownit().linkify;
for (const schema of ["http:", "https:"]) {
    markdown.linkify.add(schema, {
        validate(text, position) {
            const ascii = /^[!-~]+/.exec(text.slice(position))?.[0];
            const match = ascii && urlMatcher.matchAtStart(schema + ascii);
            return match ? match.raw.length - schema.length : 0;
        }
    });
}

const quoteMarker = /^\[!([a-z][\w-]*)\]([+-]?)(?:[ \t]+(.*))?$/i;
const mkdocsMarker = /^!!!\s+([a-z][\w-]*)(?:\s*(?:"([^"]*)"|'([^']*)'))?$/i;
const directiveMarker = /^:::(?:(note|tip|caution|danger)|\{(note|tip|caution|danger)\})(?:\[(.*)\])?$/i;

// 段落やリストの中断を許す前に、実際のブロック階層で対になった行を特定する。
markdown.core.ruler.before("block", "paired_directives", state => {
    if (state.inlineMode || !state.src.includes(":::")) return;
    const pairs = new Map();
    state.md.block.parse(state.src, state.md, { collectPairs: pairs }, []);
    state.env.directivePairs = pairs;
});

// 引用やリスト項目を抜けたら、その中で閉じ忘れた開始行は外の ::: と組にしない。
function directiveScope(state) {
    const scopes = state.directiveScopes ??= { levels: [], next: 0 };
    while (scopes.next < state.tokens.length) {
        const token = state.tokens[scopes.next++];
        if (token.nesting < 0) scopes.levels.length = Math.min(scopes.levels.length, token.level + 1);
    }
    return scopes.levels[state.level] ??= [];
}

// HTMLだけを有効にしたプリセットでは、段落を中断する規則は標準のhtml_blockだけ。
const [parseHTMLBlock] = markdownit("zero").enable("html_block").block.ruler.getRules("paragraph");
markdown.block.ruler.before("html_block", "callout_html", (state, start, end, silent) => {
    const pos = state.bMarks[start] + state.tShift[start];
    if (silent || state.src[pos] !== "<") return false;
    if (state.env.collectPairs ? !directiveScope(state).length : !state.directiveDepth) return false;
    const first = state.src.slice(pos, state.eMarks[start]);
    if (!/^<\/?[a-z]/i.test(first) || /^<(?:script|style|pre|textarea)(?=[\s>]|$)/i.test(first)) return false;
    // 先頭行だけでHTMLブロックかを判定し、後続は最初の境界まで読む。
    if (!parseHTMLBlock(state, start, start + 1, false)) return false;
    const html = state.tokens.at(-1);
    let line = start + 1;
    for (; line < end; line++) {
        const indent = state.sCount[line] - state.blkIndent;
        if (indent < 0 || state.isEmpty(line)) break;
        if (indent >= 4) continue;
        if (state.env.directivePairs && !state.env.directivePairs.has(line)) continue;
        const pos = state.bMarks[line] + state.tShift[line];
        if (!state.src.startsWith(":::", pos)) continue;
        const text = state.src.slice(pos, state.eMarks[line]).trimEnd();
        if (text === ":::" || directiveMarker.test(text)) break;
    }
    if (line > start + 1) {
        html.content = state.getLines(start, line, state.blkIndent, true);
        html.map[1] = state.line = line;
    }
    return true;
});

markdown.block.ruler.before("fence", "quote_callout", (state, start, end, silent) => {
    const pos = state.bMarks[start] + state.tShift[start];
    const previous = state.tokens.at(-1);
    if (silent || state.src[pos] !== "[" || previous?.type !== "blockquote_open" || previous.map[0] !== start) return false;
    const quote = quoteMarker.exec(state.src.slice(pos, state.eMarks[start]).trimEnd());
    if (!quote) return false;
    state.push("callout_marker", "", 0).meta = { quote: true, kind: quote[1], fold: quote[2], title: quote[3] };
    state.line = start + 1;
    return true;
});

markdown.block.ruler.before("fence", "mkdocs_callout", (state, start, end, silent) => {
    const pos = state.bMarks[start] + state.tShift[start];
    if (!state.src.startsWith("!!!", pos) || state.sCount[start] - state.blkIndent >= 4) return false;
    const marker = mkdocsMarker.exec(state.src.slice(pos, state.eMarks[start]).trimEnd());
    if (!marker || state.level + (state.directiveDepth || 0) + 1 >= state.md.options.maxNesting) return false;
    if (silent) return true;

    // 描画差分と同じく、本文の途中にある空行だけを含める。タブはmarkdown-itが桁数に直す。
    const indent = state.blkIndent;
    let stop = start + 1;
    for (let line = stop; line < end; line++) {
        if (state.isEmpty(line)) continue;
        if (state.sCount[line] < indent + 4) break;
        stop = line + 1;
    }
    // 末尾の段落が字下げの浅い行を取り込まないよう、本文の範囲に限って解析する。
    const previousEnd = state.lineMax;
    state.push("callout_marker", "aside", 1).meta = { kind: marker[1], title: marker[2] ?? marker[3] };
    state.blkIndent = indent + 4;
    state.lineMax = stop;
    state.md.block.tokenize(state, start + 1, stop);
    state.lineMax = previousEnd;
    state.blkIndent = indent;
    state.push("callout_marker", "aside", -1).meta = { close: true };
    state.line = stop;
    return true;
}, { alt: ["paragraph", "reference", "blockquote", "list"] });

markdown.block.ruler.before("fence", "directive_callout", (state, start, end, silent) => {
    const pos = state.bMarks[start] + state.tShift[start];
    if (!state.src.startsWith(":::", pos)) return false;
    const line = state.src.slice(pos, state.eMarks[start]).trimEnd();
    const directive = directiveMarker.exec(line);
    if (!directive && line !== ":::") return false;
    if (state.env.collectPairs) {
        if (silent) return true;
        const scope = directiveScope(state);
        if (directive) {
            scope.push(start);
        } else {
            const opening = scope.pop();
            if (opening !== undefined && state.level + scope.length < state.md.options.maxNesting) {
                state.env.collectPairs.set(opening, { close: start, pos, level: state.level });
            }
        }
        state.line = start + 1;
        return true;
    }
    const pair = state.env.directivePairs?.get(start);
    if (!directive || !pair || pair.close >= end || pair.pos !== state.bMarks[pair.close] + state.tShift[pair.close]
        || state.sCount[pair.close] < Math.min(state.sCount[start], state.blkIndent)) return false;
    // 組にならない行を本文に戻すと、後ろの開始行がリスト項目の続きになる場合がある。
    // その項目の外まで読まない。リストより浅い開始行は、外側の解析に返す。
    if (pair.level !== state.level && state.sCount[start] >= state.blkIndent) {
        for (let line = start + 1; line < pair.close; line++) {
            if (!state.isEmpty(line) && state.sCount[line] < state.blkIndent) return false;
        }
    }
    const depth = state.directiveDepth || 0;
    if (state.level + depth >= state.md.options.maxNesting) return false;
    if (silent) return true;
    // 閉じ行までを本文として解析する。単独の ::: が段落を終了することはない。
    state.push("callout_marker", "", 0).meta = { directive: true, kind: directive[1] || directive[2], title: directive[3] };
    const previousEnd = state.lineMax;
    state.lineMax = pair.close;
    state.directiveDepth = depth + 1;
    state.md.block.tokenize(state, start + 1, pair.close);
    state.directiveDepth = depth;
    state.lineMax = previousEnd;
    state.push("callout_marker", "", 0).meta = { close: true };
    state.line = pair.close + 1;
    return true;
}, { alt: ["paragraph", "reference", "blockquote", "list"] });

// 閉じたmermaidのフェンスだけを図にする。閉じないまま本文が尽きたフェンスは、描画差分と同じくコードブロック。
const fenceRule = markdown.block.ruler.__rules__.find(rule => rule.name === "fence").fn;
markdown.block.ruler.at("fence", (state, start, end, silent) => {
    if (!fenceRule(state, start, end, silent)) return false;
    if (silent) return true;
    const token = state.tokens.at(-1);
    const language = markdown.utils.unescapeAll(token.info).trim().split(/\s+/)[0];
    if (!/^mermaid$/i.test(language)) return true;
    // 閉じ行があれば、それがフェンスの最後の行になる。閉じ行の判定はmarkdown-itのfenceと同じ。
    const last = state.line - 1;
    if (last <= start || state.sCount[last] - state.blkIndent >= 4) return true;
    const text = state.src.slice(state.bMarks[last] + state.tShift[last], state.eMarks[last]);
    const marker = token.markup[0];
    let length = 0;
    while (text[length] === marker) length++;
    if (length >= token.markup.length && /^[ \t]*$/.test(text.slice(length))) token.meta = { mermaid: true };
    return true;
}, { alt: ["paragraph", "reference", "blockquote", "list"] });

// 生のHTMLで書いた同じ形のコードブロックと区別するため、描画ごとの乱数を印にする。
const renderFence = markdown.renderer.rules.fence;
markdown.renderer.rules.fence = (tokens, index, options, env, self) => {
    const html = renderFence(tokens, index, options, env, self);
    if (!tokens[index].meta?.mermaid || !env.mermaid) return html;
    return html.replace(/^<pre/, '<pre data-mermaid="' + env.mermaid + '"');
};

function calloutColor(kind) {
    if (["tip", "hint", "success", "check", "done"].includes(kind)) return "tip";
    if (["important", "example"].includes(kind)) return "important";
    if (["warning", "attention", "question", "help", "faq"].includes(kind)) return "warning";
    if (["caution", "danger", "error", "failure", "fail", "missing", "bug"].includes(kind)) return "danger";
    return "note";
}

markdown.core.ruler.before("inline", "callouts", state => {
    const tokens = state.tokens, result = [], quotes = [];
    for (const token of tokens) {
        if (token.type === "blockquote_open") quotes.push(token);
        if (token.type === "blockquote_close") token.tag = quotes.pop().tag;
        if (token.type !== "callout_marker") { result.push(token); continue; }
        const marker = token.meta;
        if (marker.close) {
            result.push(new state.Token("callout_close", "aside", -1));
            continue;
        }
        const kind = marker.kind.toLowerCase();
        const opening = marker.quote ? quotes.at(-1) : new state.Token("callout_open", "aside", 1);
        opening.tag = marker.fold ? "details" : "aside";
        opening.attrSet("data-callout", marker.directive && kind === "caution" ? "warning" : calloutColor(kind));
        if (marker.fold === "+") opening.attrSet("open", "");
        if (!marker.quote) result.push(opening);
        const heading = marker.fold ? "summary" : "p";
        const title = new state.Token("inline", "", 0);
        title.content = marker.title?.trim() || kind[0].toUpperCase() + kind.slice(1);
        title.children = [];
        result.push(new state.Token("callout_title_open", heading, 1), title,
                    new state.Token("callout_title_close", heading, -1));
    }
    state.tokens = result;
});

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
    token.markup = target;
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
    const { content, meta, tag, markup } = tokens[index];
    let body = markdown.utils.escapeHtml(content);
    if (meta) {
        const path = meta.path.split("/").map(encodeURIComponent).join("/");
        const width = meta.size ? ' width="' + meta.size[1] + '"' : "";
        const height = meta.size?.[2] ? ' height="' + meta.size[2] + '"' : "";
        body = '<img data-wiki src="' + markdown.utils.escapeHtml(path) + '" alt="' + body + '"' + width + height + '>';
    }
    const target = meta ? "" : ' data-wiki-target="' + markdown.utils.escapeHtml(markup) + '"';
    return tag === "span" ? "<span>" + body + "</span>" : "<a" + target + ">" + body + "</a>";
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
const calloutIcons = new Map([
    ["note", "M8 1.5a6.5 6.5 0 1 0 0 13 6.5 6.5 0 1 0 0-13Z M8 7.4v3.7 M8 4.8v.1"],
    ["tip", "M6 11c0-2-2.5-2.7-2.5-5.2a4.5 4.5 0 0 1 9 0c0 2.5-2.5 3.2-2.5 5.2Z M6.5 13.3h3 M7.5 15h1"],
    ["important", "M4 2h8a2 2 0 0 1 2 2v6a2 2 0 0 1-2 2H7l-3 2.5V12a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2Z M8 4.6v2.7 M8 9.4v.1"],
    ["warning", "M8 1.8 14.8 13.6H1.2Z M8 6.4v2.65 M8 11.3v.1"],
    ["danger", "M5.3 1.5h5.4l3.8 3.8v5.4l-3.8 3.8H5.3l-3.8-3.8V5.3Z M8 4.6v4.2 M8 11.2v.1"],
]);

function decorateCallout(callout, color) {
    const drawing = calloutIcons.get(color);
    if (!drawing) return;
    callout.className = "callout " + color;
    const heading = callout.firstElementChild;
    if (heading?.localName !== (callout.localName === "details" ? "summary" : "p")) return;

    // 本文のSVGと区別し、許可済みの種類に対応する図形だけを見出しに足す。
    const doc = callout.ownerDocument;
    const icon = doc.createElementNS(svgNamespace, "svg");
    icon.setAttribute("class", "callout-icon");
    icon.setAttribute("aria-hidden", "true");
    icon.setAttribute("viewBox", "0 0 16 16");
    const path = doc.createElementNS(svgNamespace, "path");
    path.setAttribute("d", drawing);
    icon.append(path);
    heading.prepend(icon);
}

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
markdown.renderer.rules.html_block = (tokens, index, options, env) => {
    const html = renderRawToken(tokens, index);
    const map = tokens[index].map;
    if (!env.marker || !map) return html;
    // 生のHTMLは1ブロックに複数の要素を含む。表示用のDOMには印を残さない。
    return "<!--" + env.marker + ":" + sourceRange(map, env) + "-->" + html + "<!--" + env.marker + "-->";
};

function sourceRange([start, end], env) {
    return (start + env.offset) + ":" + (end + env.offset);
}

// 描画ごとに属性名を変え、本文のHTMLが指定した属性を行番号として使わない。
markdown.core.ruler.after("inline", "source_lines", state => {
    const { marker } = state.env;
    if (!marker) return;
    for (const token of state.tokens) {
        if (!token.map || !token.tag || token.hidden || token.nesting < 0) continue;
        token.attrSet(marker, sourceRange(token.map, state.env));
    }
});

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

// 表示するDOMにはhrefを置かない。リンク先は描画用のワールドだけで扱う。
const previewLinks = new WeakMap();
let linkRevision, pressedLink;

function canFollowLink(href) {
    if (!href || /^[\s]|[\s]$|^\/\/|[\\\x00-\x1f]/.test(href)) return false;
    if (!/^[a-z][a-z\d+.-]*:/i.test(href)) return true;
    if (!/^https?:\/\/[^/\s?#@]+(?:[/?#]|$)/i.test(href) || /\s/.test(href)) return false;
    const url = URL.parse(href);
    return !!url?.hostname && !url.username && !url.password;
}

document.addEventListener("mousedown", event => {
    pressedLink = event.isTrusted && event.button === 0 ? event.target.closest("a") : null;
});
document.addEventListener("click", event => {
    const link = pressedLink;
    pressedLink = null;
    if (!link || !event.isTrusted || event.button !== 0 || event.detail !== 1 || event.ctrlKey ||
        event.shiftKey || event.altKey || link !== event.target.closest("a") ||
        !window.getSelection().isCollapsed || !previewLinks.has(link)) return;
    event.preventDefault();
    const target = previewLinks.get(link);
    if (event.metaKey && /^(?:https?:|#|\[\[#)/i.test(target)) return;
    // 同じ文書の見出しへはプレビューだけをスクロールする。
    if (target.startsWith("#") || target.startsWith("[[#")) {
        const wiki = target.startsWith("[[");
        let name = wiki ? target.slice(3, -2) : target.slice(1);
        if (!wiki) {
            try { name = decodeURIComponent(name); } catch { return; }
        }
        if (!name) { window.scrollTo(0, 0); return; }
        const normalize = wiki
            ? text => text.toLowerCase().replace(/[\s!"#$%&()*+,.:;<=>?@^`{|}~\/\[\]\\]+/g, " ").trim()
            : text => text.trim().toLowerCase().replace(/[^\p{L}\p{M}\p{N}\s_-]/gu, "").replace(/\s/g, "-");
        const wanted = (wiki ? name.split("#") : [name]).map(normalize);
        const heading = [...document.querySelectorAll("h1,h2,h3,h4,h5,h6")].find(node => {
            if (normalize(node.textContent) !== wanted[0]) return false;
            wanted.shift();
            return !wanted.length;
        });
        if (heading) {
            for (let el = heading.parentElement; el; el = el.parentElement) {
                if (el.tagName === "DETAILS") el.open = true;
            }
            heading.scrollIntoView();
        }
        return;
    }
    window.webkit.messageHandlers.previewLink.postMessage({ revision: linkRevision, target, newTab: event.metaKey });
});

function previewSelection() {
    const selection = window.getSelection();
    if (!selection || selection.isCollapsed) return "";
    // ソースの行はブロック要素なので、表示文字列では連続する空行が消える。
    return document.querySelector("body > pre.source")
        ? selection.getRangeAt(0).toString() : selection.toString();
}

function previewContext(x, y) {
    const hit = document.elementFromPoint(x, y);
    if (!hit) return null;
    const link = previewLinks.get(hit.closest("a"));
    return { selected: !!previewSelection(), link: link ?? null };
}

function copyMarkup(node, parent, context) {
    if (node.nodeType === Node.COMMENT_NODE) {
        if (node.data === context.marker) context.raw = null;
        else if (node.data.startsWith(context.marker + ":")) {
            const [, start, end] = node.data.split(":");
            context.raw = { start: Number(start), end: Number(end) };
        }
        return;
    }
    if (node.nodeType === Node.TEXT_NODE) {
        parent.append(node.data);
        return;
    }
    if (node.nodeType !== Node.ELEMENT_NODE) return;
    const tag = node.localName;
    const svg = node.namespaceURI === svgNamespace;
    if (svg ? !svgTags.has(tag) : node.namespaceURI !== htmlNamespace || omitContents.has(tag)) return;
    if (!svg && !htmlTags.has(tag)) {
        for (const child of node.childNodes) copyMarkup(child, parent, context);
        return;
    }
    const imageBase = context.imageBase;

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
            const wiki = node.getAttribute("data-wiki-target");
            const href = wiki ? "[[" + wiki + "]]" : node.getAttribute("href");
            clean.setAttribute("role", "link");
            if (canFollowLink(href)) previewLinks.set(clean, href);
            else clean.setAttribute("aria-disabled", "true");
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
    if (context.raw) {
        if (!context.raw.element) {
            context.raw.element = clean;
            context.lines.push(context.raw);
        }
        if (context.raw.element.parentNode === parent) context.raw.last = clean;
    }
    const source = node.getAttribute(context.marker);
    if (source) {
        const [start, end] = source.split(":").map(Number);
        // fenceはcodeに属性が付く。図への置換と高さの取得はpreを基準にする。
        const element = tag === "code" && parent.localName === "pre" ? parent : clean;
        const block = { start, end, element };
        context.lines.push(block);
        if (element.localName === "pre") codeLines.set(element, block);
    }
    for (const child of node.childNodes) copyMarkup(child, clean, context);
    if (tag === "aside" || tag === "details") decorateCallout(clean, node.getAttribute("data-callout"));
    if (tag === "pre" && node.getAttribute("data-mermaid") === context.mermaid) context.mermaidBlocks.push(clean);
}

// 図の原文と、描けなかったときに戻すコードブロック。外観が変わったら同じ原文から描き直す。
const mermaidFigures = new WeakMap();
const codeLines = new WeakMap();
let renderGeneration = 0;

function mermaidSource(pre) {
    return pre.textContent.replace(/\n$/, "");
}

async function drawMermaidFigure(pre) {
    const drawing = await previewMermaid.draw(mermaidSource(pre));
    const figure = document.createElement("div");
    figure.className = "mermaid";
    const image = document.createElement("img");
    image.alt = "";
    // 中のSVGの寸法を属性で渡し、画像の読み込みを待たずに図の大きさで配置する。
    if (drawing.width > 0 && drawing.height > 0) {
        image.setAttribute("width", String(drawing.width));
        image.setAttribute("height", String(drawing.height));
    }
    image.addEventListener("error", () => {
        if (figure.parentNode) replaceDiagram(figure, pre, pre);
    }, { once: true });
    image.src = drawing.url;
    figure.append(image);
    mermaidFigures.set(figure, pre);
    return figure;
}

function replaceDiagram(old, replacement, pre) {
    old.replaceWith(replacement);
    if (codeLines.has(pre)) codeLines.get(pre).element = replacement;
}

// 本文へ入れる前に描き終える。入れてから描くと、図の丈だけ後から伸びてスクロール位置がずれる。
async function drawMermaidBlocks(blocks) {
    if (typeof previewMermaid === "undefined") return;
    await Promise.all(blocks.map(async pre => {
        try { replaceDiagram(pre, await drawMermaidFigure(pre), pre); }
        catch { /* Peleが描けない図は、コードブロックのまま残す。 */ }
    }));
}

matchMedia("(prefers-color-scheme: dark)").addEventListener("change", async () => {
    const figures = [...document.querySelectorAll("div.mermaid")].filter(figure => mermaidFigures.has(figure));
    const drawn = await Promise.all(figures.map(async figure => {
        const pre = mermaidFigures.get(figure);
        try { return await drawMermaidFigure(pre); }
        catch { return pre; }
    }));
    // 本文の描き直しをまたいで残る図もあるので、描画の世代ではなく図ごとに確かめる。
    figures.forEach((figure, index) => {
        if (figure.isConnected) replaceDiagram(figure, drawn[index], mermaidFigures.get(figure));
    });
});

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

const coloredCode = new WeakSet();

async function colorCode(code, language, matchLine, isCurrent = () => code.isConnected) {
    if (coloredCode.has(code) || !isCurrent()) return;
    const lines = await previewSyntax.tokens(code.textContent, language.toLowerCase());
    if (!lines || coloredCode.has(code) || !isCurrent()) return;
    coloredCode.add(code);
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
// 使い回したブロックが次の描画で上限から外れることがあるので、前の描画の分は続けない。
let coloringRun = 0;
function scheduleColors(blocks) {
    const run = ++coloringRun;
    coloring = (async () => {
        for (const block of blocks) {
            const isCurrent = () => run === coloringRun && block.code.isConnected;
            if (!isCurrent() || coloredCode.has(block.code)) continue;
            await new Promise(resolve => setTimeout(resolve, 0));
            try { await colorCode(block.code, block.language, block.matchLine, isCurrent); }
            catch { /* 文法を処理できなかったブロックには色なしの本文が残る。 */ }
        }
    })();
}

function renderSource(source, language, matchPosition) {
    renderGeneration++;
    markdownLines = [];
    markdownBlocks = [];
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

let markdownLines = [];

// エディターから最後に届いた行と、描き直す直前にその行が見えていたか。
let cursorLine = null;
let cursorWasVisible = true;

function isInView(y) { return y >= 0 && y < innerHeight; }

// 行の表示位置。対応する要素が無いか、配置されていなければ undefined。
function markdownY(line) {
    // 同じ行から始まるリストや引用は、内側の項目を優先する。
    let low = 0, high = markdownLines.length;
    while (low < high) {
        const mid = (low + high) >>> 1;
        if (markdownLines[mid].start <= line) low = mid + 1;
        else high = mid;
    }
    const block = markdownLines[low - 1];
    if (!block) return -window.scrollY;
    const { start, end, element } = block;
    const rect = element.getBoundingClientRect();
    const bottom = block.last ? block.last.getBoundingClientRect().bottom : rect.bottom;
    if (bottom <= rect.top) return element.closest("details:not([open])")?.getBoundingClientRect().top;
    if (line < end) return rect.top + (bottom - rect.top) * (line - start) / (end - start);
    const next = markdownLines[low];
    // 空行も段落間の余白に割り振る。
    return next ? bottom + (next.element.getBoundingClientRect().top - bottom)
        * (line - end) / (next.start - end) : bottom;
}

function scrollMarkdown(line, fraction, moved, redrawn) {
    cursorLine = line;
    // 読み手がプレビューだけをほかの場所へ動かしていたら、描き直してもその位置に残す。
    if (redrawn && !moved && !cursorWasVisible) return;
    if (line === 0) { window.scrollTo(0, 0); return; }
    if (line >= markdownLines.at(-1)?.end) { window.scrollTo(0, document.body.scrollHeight); return; }
    const y = markdownY(line);
    // エディターが動かない間は、プレビューでカーソル行が外れたときだけ追う。
    if (y === undefined || (!moved && isInView(y))) return;
    window.scrollBy(0, y - fraction * innerHeight);
}

// 表示中のMarkdownの最上位のノードごとの記録。document.body.childNodes と同じ順に並ぶ。
// 図や画像の差し替えはノードを1対1で置き換えるので、順番は変わらない。
let markdownBlocks = [];
// 編集中の描き直しでは、読めなかった画像を読み直さない。
const failedImages = new Set();
const defaultOpen = new WeakMap();

function describeBlocks(nodes, lines, mermaidBlocks) {
    const indexes = new Map(nodes.map((node, index) => [node, index]));
    const blocks = nodes.map(() => ({ key: "", lines: [] }));
    const mermaidCounts = nodes.map(() => 0);
    const indexOf = node => {
        while (!indexes.has(node)) node = node.parentNode;
        return indexes.get(node);
    };
    for (const line of lines) {
        blocks[indexOf(line.element)].lines.push(line);
        if (indexes.has(line.last)) line.lastIndex = indexes.get(line.last);
    }
    for (const pre of mermaidBlocks) mermaidCounts[indexOf(pre)]++;
    for (const [index, node] of nodes.entries()) {
        const { lines } = blocks[index];
        blocks[index].images = elementsMatching([node], "img[src]").map(image => image.src);
        const first = lines[0]?.start;
        // 同じHTMLでも、行の割り当て・図にするかどうか・DOMに置かないリンク先が違えば使い回さない。
        blocks[index].key = node.nodeType === Node.ELEMENT_NODE
            ? [node.outerHTML, mermaidCounts[index], ...lines.map(({ start, end }) => (start - first) + ":" + (end - first)),
               ...elementsMatching([node], "a").map(link => previewLinks.get(link) ?? "")].join("\0")
            : node.data;
    }
    return blocks;
}

// 使い回せるノードの、新しい順番から表示中の順番への対応。前後の一致を先に取り、残りは同じ姿のものを探す。
function retainedBlocks(blocks) {
    const kept = new Map();
    const old = markdownBlocks;
    if (document.body.childNodes.length !== old.length) return kept;
    let start = 0;
    while (start < Math.min(blocks.length, old.length) && blocks[start].key === old[start].key) {
        kept.set(start, start);
        start++;
    }
    let end = blocks.length, oldEnd = old.length;
    while (end > start && oldEnd > start && blocks[end - 1].key === old[oldEnd - 1].key) kept.set(--end, --oldEnd);
    const candidates = new Map();
    for (let index = oldEnd - 1; index >= start; index--) {
        const { key } = old[index];
        if (candidates.has(key)) candidates.get(key).push(index);
        else candidates.set(key, [index]);
    }
    for (let index = start; index < end; index++) {
        const match = candidates.get(blocks[index].key)?.pop();
        if (match !== undefined) kept.set(index, match);
    }
    return kept;
}

function elementsMatching(nodes, selector) {
    return nodes.flatMap(node => node.nodeType !== Node.ELEMENT_NODE ? []
        : [...(node.matches(selector) ? [node] : []), ...node.querySelectorAll(selector)]);
}

const languageCode = "pre > code[class^='language-']";

function codeToColor(codes) {
    const blocks = [];
    let remaining = 32 * 1024;
    const encoder = new TextEncoder();
    for (const code of codes) {
        const language = code.className.slice("language-".length).toLowerCase();
        if (!previewSyntax.hasLanguage(language)) continue;
        const size = encoder.encode(code.textContent).length;
        if (size > 16 * 1024 || size > remaining) continue;
        remaining -= size;
        blocks.push({ code, language });
        if (blocks.length === 32 || !remaining) break;
    }
    return blocks;
}

// 前にコードブロックが増えると、使い回したブロックが色付けの上限から外れる。全体を描いたときと同じ色なしへ戻す。
function clearColorsExcept(blocks) {
    const kept = new Set(blocks.map(block => block.code));
    for (const code of document.querySelectorAll(languageCode)) {
        if (kept.has(code) || !coloredCode.delete(code)) continue;
        code.textContent = code.textContent;
    }
}

// 変わったノードだけを差し替える。残すノードは外さず、画像の読み込みと色と選択を保つ。
function patchBody(fragment, blocks, kept, media) {
    const old = [...document.body.childNodes];
    const keptOld = new Set(kept.values());
    const removed = old.filter((_, index) => !keptOld.has(index));
    // 表示範囲より上だけが伸び縮みしたときは、いま見えている本文を同じ高さに残す。
    const top = window.scrollY;
    const visible = top > 0 ? old.findIndex(node =>
        node.nodeType === Node.ELEMENT_NODE && node.getBoundingClientRect().bottom > 0) : -1;
    const anchor = keptOld.has(visible) ? old[visible] : null;
    const anchorTop = anchor?.getBoundingClientRect().top;
    if (cursorLine !== null) cursorWasVisible = isInView(markdownY(cursorLine) ?? 0);

    for (const { image, loaded } of media.images) image.replaceWith(loaded.isConnected ? loaded : image.alt);
    for (const { pre, figure } of media.figures) {
        if (!figure.isConnected) continue;
        replaceDiagram(pre, figure, pre);
        if (codeLines.has(pre)) codeLines.set(mermaidFigures.get(figure), codeLines.get(pre));
    }
    const closing = elementsMatching(removed, "details"), opening = [...fragment.querySelectorAll("details")];
    if (closing.length === opening.length) {
        opening.forEach((details, index) => {
            // 読み手が開閉したものだけを引き継ぎ、本文で変えた初期状態は反映する。
            if (closing[index].open !== defaultOpen.get(closing[index])) details.open = closing[index].open;
        });
    }

    // 使い回す図と画像は、もう新しい本文へ移してある。
    for (const node of removed) {
        if (node.parentNode === document.body) node.remove();
    }
    let next = document.body.firstChild;
    for (const index of blocks.keys()) {
        const node = kept.has(index) ? old[kept.get(index)] : fragment.firstChild;
        if (node === next) next = next.nextSibling;
        else document.body.insertBefore(node, next);
    }
    if (anchor) window.scrollBy(0, anchor.getBoundingClientRect().top - anchorTop);
    else if (window.scrollY !== top) window.scrollTo(0, top);
}

// 残すノードには、前の記録の要素と新しい行番号を組み合わせる。
function rememberBlocks(blocks, kept) {
    const old = markdownBlocks;
    markdownBlocks = blocks.map((block, index) => {
        if (!kept.has(index)) return block;
        const previous = old[kept.get(index)];
        previous.lines.forEach((line, i) => {
            const { start, end, lastIndex } = block.lines[i];
            Object.assign(line, { start, end, lastIndex });
        });
        return previous;
    });
    markdownLines = markdownBlocks.flatMap(block => block.lines);
    const nodes = document.body.childNodes;
    for (const line of markdownLines) {
        if (line.lastIndex !== undefined) line.last = nodes[line.lastIndex];
    }
}

// 描き直すノードの中にも、表示中と同じ画像と図があれば移す。新しい要素で読み直すと、読み終えるまで欠ける。
function reusableMedia(body, kept, mermaidBlocks) {
    const keptOld = new Set(kept.values());
    const removed = [...document.body.childNodes].filter((_, index) => !keptOld.has(index));
    const take = (pool, key) => pool.get(key)?.pop();
    const collect = (elements, keyOf) => {
        const pool = new Map();
        for (const element of elements.reverse()) {
            const key = keyOf(element);
            if (pool.has(key)) pool.get(key).push(element);
            else pool.set(key, [element]);
        }
        return pool;
    };
    const imageKey = image => ["src", "width", "height", "alt", "title"].map(name => image.getAttribute(name)).join("\0");
    const loadedImages = collect(elementsMatching(removed, "img").filter(image => !image.closest("div.mermaid")), imageKey);
    const drawnFigures = collect(elementsMatching(removed, "div.mermaid").filter(figure => mermaidFigures.has(figure)),
                                 figure => mermaidSource(mermaidFigures.get(figure)));
    const media = { images: [], figures: [], undrawn: [] };
    for (const image of body.querySelectorAll("img")) {
        const loaded = take(loadedImages, imageKey(image));
        if (!loaded) continue;
        // 表示用の文書へ移した時点で読み込みが始まるので、先に読み込み先を外す。
        image.removeAttribute("src");
        media.images.push({ image, loaded });
    }
    for (const pre of mermaidBlocks) {
        const figure = take(drawnFigures, mermaidSource(pre));
        if (figure) media.figures.push({ pre, figure });
        else media.undrawn.push(pre);
    }
    return media;
}

// patches は、編集しているファイルを描き直すとき。変わったところだけを差し替える。
// retriesImages は、読めなかった画像をもう一度読むとき。patches が偽なら、いつも読み直す。
async function renderMarkdown(source, keepsScroll, imageBase, patches, retriesImages, revision) {
    const generation = ++renderGeneration;
    const fragment = document.createDocumentFragment();
    const lines = [];
    let offset = 0, frontMatter;
    const header = /^---[ \t]*\n(?:[\s\S]*?\n)?(?:---|\.\.\.)[ \t]*(?:\n|$)/.exec(source);
    // 区切り線で始まる通常の本文と区別するため、最初のデータ行はYAMLのキーを持つものに限る。
    const firstField = header?.[0].split("\n").slice(1).find(line => line.trim() && !line.trimStart().startsWith("#"));
    if (firstField && /^(?:[^\s:[\]{}#][^:]*:(?:\s|$)|\{.*\}$)/.test(firstField.trimStart())) {
        const pre = document.createElement("pre");
        pre.className = "front-matter";
        pre.textContent = header[0].trimEnd();
        frontMatter = pre;
        offset = header[0].split("\n").length - 1;
        lines.push({ start: 0, end: offset, element: pre });
        source = source.slice(header[0].length);
    }
    const template = document.createElement("template");
    const mark = Math.random().toString(36).slice(2) + Date.now().toString(36);
    const context = { imageBase, mermaid: mark, mermaidBlocks: [], marker: "data-" + mark, offset, lines };
    template.innerHTML = markdown.render(source, context);
    const body = template.content.ownerDocument.createDocumentFragment();
    if (frontMatter) body.append(frontMatter);
    for (const node of template.content.childNodes) copyMarkup(node, body, context);
    // 図・画像・チェックボックスへ差し替える前の姿で、次の描画と比べる。
    const nodes = [...body.childNodes];
    const blocks = describeBlocks(nodes, lines, context.mermaidBlocks);
    let kept = new Map(), media, mermaidBlocks = context.mermaidBlocks;
    if (retriesImages && failedImages.size) {
        // 読めなかった画像を代替テキストで表示しているブロックは、使い回さずに作り直す。
        for (const block of markdownBlocks) {
            if (block.images.some(src => failedImages.has(src))) block.key = null;
        }
        failedImages.clear();
    }
    if (patches) {
        kept = retainedBlocks(blocks);
        for (const index of kept.keys()) nodes[index].remove();
        media = reusableMedia(body, kept, mermaidBlocks.filter(pre => body.contains(pre)));
        mermaidBlocks = media.undrawn;
    } else { failedImages.clear(); }
    for (const image of body.querySelectorAll("img[src]")) {
        if (failedImages.has(image.src)) {
            image.replaceWith(image.alt);
            continue;
        }
        image.addEventListener("error", () => {
            failedImages.add(image.src);
            image.replaceWith(image.alt);
        }, { once: true });
    }
    for (const details of body.querySelectorAll("details")) defaultOpen.set(details, details.open);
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
    await drawMermaidBlocks(mermaidBlocks);
    const isCurrent = () => generation === renderGeneration;
    if (patches && isCurrent() && fragment.querySelector(languageCode)) {
        // 差し替えたあとに色を付けると、編集中のコードブロックが描き直すたびに色なしへ戻って見える。
        const old = [...document.body.childNodes], added = [...fragment.childNodes].values();
        const next = blocks.map((_, index) => kept.has(index) ? old[kept.get(index)] : added.next().value);
        for (const { code, language } of codeToColor(elementsMatching(next, languageCode))) {
            if (!fragment.contains(code)) continue;
            try { await colorCode(code, language, undefined, isCurrent); }
            catch { /* 文法を処理できなかったブロックには色なしの本文が残る。 */ }
        }
    }
    // 描いている間に次の描画が始まっていれば、古い本文を表示しない。
    if (!isCurrent()) return;
    if (patches) patchBody(fragment, blocks, kept, media);
    else {
        const top = keepsScroll ? window.scrollY : 0;
        if (!keepsScroll) {
            cursorLine = null;
            cursorWasVisible = true;
        }
        document.body.replaceChildren(fragment);
        window.scrollTo(0, top);
    }
    pressedLink = null;
    linkRevision = revision;
    rememberBlocks(blocks, kept);
    const colored = codeToColor(document.querySelectorAll(languageCode));
    clearColorsExcept(colored);
    scheduleColors(colored);
}
