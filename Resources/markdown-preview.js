const markdown = markdownit({ html: true });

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

// 表示するDOMにはhrefを置かず、右クリックした要素の行き先だけをAppKitへ返す。
const previewLinks = new WeakMap();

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
            const href = node.getAttribute("href");
            if (href) previewLinks.set(clean, href);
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
    const generation = renderGeneration;
    const figures = [...document.querySelectorAll("div.mermaid")].filter(figure => mermaidFigures.has(figure));
    const drawn = await Promise.all(figures.map(async figure => {
        const pre = mermaidFigures.get(figure);
        try { return await drawMermaidFigure(pre); }
        catch { return pre; }
    }));
    if (generation !== renderGeneration) return;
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
    renderGeneration++;
    markdownLines = [];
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

function scrollMarkdown(line, fraction, moved) {
    if (line === 0) { window.scrollTo(0, 0); return; }
    if (line >= markdownLines.at(-1)?.end) { window.scrollTo(0, document.body.scrollHeight); return; }
    // 同じ行から始まるリストや引用は、内側の項目を優先する。
    let low = 0, high = markdownLines.length;
    while (low < high) {
        const mid = (low + high) >>> 1;
        if (markdownLines[mid].start <= line) low = mid + 1;
        else high = mid;
    }
    const block = markdownLines[low - 1];
    if (!block) { window.scrollTo(0, 0); return; }
    const { start, end, element } = block;
    const rect = element.getBoundingClientRect();
    const bottom = block.last ? block.last.getBoundingClientRect().bottom : rect.bottom;
    let y;
    if (bottom <= rect.top) {
        const closed = element.closest("details:not([open])");
        if (!closed) return;
        y = closed.getBoundingClientRect().top;
    } else if (line < end) {
        y = rect.top + (bottom - rect.top) * (line - start) / (end - start);
    } else {
        const next = markdownLines[low];
        // 空行も段落間の余白に割り振る。
        y = next ? bottom + (next.element.getBoundingClientRect().top - bottom)
            * (line - end) / (next.start - end) : bottom;
    }
    // エディターが動かない間は、プレビューでカーソル行が外れたときだけ追う。
    if (!moved && y >= 0 && y < innerHeight) return;
    window.scrollBy(0, y - fraction * innerHeight);
}

async function renderMarkdown(source, keepsScroll, imageBase) {
    const generation = ++renderGeneration;
    const fragment = document.createDocumentFragment();
    const lines = [];
    let offset = 0;
    const header = /^---[ \t]*\n(?:[\s\S]*?\n)?(?:---|\.\.\.)[ \t]*(?:\n|$)/.exec(source);
    // 区切り線で始まる通常の本文と区別するため、最初のデータ行はYAMLのキーを持つものに限る。
    const firstField = header?.[0].split("\n").slice(1).find(line => line.trim() && !line.trimStart().startsWith("#"));
    if (firstField && /^(?:[^\s:[\]{}#][^:]*:(?:\s|$)|\{.*\}$)/.test(firstField.trimStart())) {
        const pre = document.createElement("pre");
        pre.className = "front-matter";
        pre.textContent = header[0].trimEnd();
        fragment.append(pre);
        offset = header[0].split("\n").length - 1;
        lines.push({ start: 0, end: offset, element: pre });
        source = source.slice(header[0].length);
    }
    const template = document.createElement("template");
    const mark = Math.random().toString(36).slice(2) + Date.now().toString(36);
    const context = { imageBase, mermaid: mark, mermaidBlocks: [], marker: "data-" + mark, offset, lines };
    template.innerHTML = markdown.render(source, context);
    const body = template.content.ownerDocument.createDocumentFragment();
    for (const node of template.content.childNodes) copyMarkup(node, body, context);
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
    await drawMermaidBlocks(context.mermaidBlocks);
    // 描いている間に次の描画が始まっていれば、古い本文を表示しない。
    if (generation !== renderGeneration) return;
    const top = keepsScroll ? window.scrollY : 0;
    markdownLines = lines;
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
