import { createHighlighterCoreSync } from "shiki/core";
import { createJavaScriptRegexEngine } from "shiki/engine/javascript";
import { gunzipSync, strFromU8 } from "fflate";
import light from "@shikijs/themes/github-light";
import dark from "@shikijs/themes/github-dark";

let highlighter;
export function hasLanguage(lang) {
    return Object.hasOwn(LANGUAGE_DEPENDENCIES, lang);
}

function loadLanguage(lang) {
    const shiki = highlighter ??= createHighlighterCoreSync({
        langs: [], themes: [light, dark], engine: createJavaScriptRegexEngine({ forgiving: true }),
    });
    const loaded = shiki.getLoadedLanguages();
    const required = LANGUAGE_DEPENDENCIES[lang];
    if (!loaded.includes(required.at(-1))) {
        shiki.loadLanguageSync(...required.filter(name => !loaded.includes(name)).map(name => {
            const bytes = Uint8Array.fromBase64(GRAMMARS_GZIP[name]);
            return JSON.parse(strFromU8(gunzipSync(bytes)));
        }));
    }
    return required.at(-1);
}

export async function tokens(source, lang, tokenizeTimeLimit = 50) {
    if (!hasLanguage(lang)) return null;
    const name = loadLanguage(lang);
    return highlighter.codeToTokensWithThemes(source, {
        lang: name, themes: { light: light.name, dark: dark.name },
        tokenizeMaxLineLength: 16 * 1024 + 1, tokenizeTimeLimit,
    });
}

// Swift側は色の配列、JS側は行末のTextMateスタックを持つ。変更の波及が止まった行で再利用する。
const prepared = new WeakSet();
export function editorSession(lang, theme, samples = [], tokenizeTimeLimit = 500) {
    const options = { lang: loadLanguage(lang), theme, tokenizeMaxLineLength: 16 * 1024 + 1, tokenizeTimeLimit };
    let grammar;
    let lines = [], states = [];
    // 2回とも時間を超えた行を、次のパスであと一度だけ解析する。
    let unsettled = new Set();
    return (source, cancelled, progress) => {
        // 別のペインで埋め込み言語が読み込まれると、Shikiが文法を登録し直す場合がある。
        const current = highlighter.getLanguage(options.lang);
        if (grammar !== current) {
            // 再登録後も、固定サンプルの初回コンパイルと本文の行タイムアウトを分ける。
            if (!prepared.has(current)) {
                for (const sample of samples) highlighter.codeToTokensBase(sample, { ...options, tokenizeTimeLimit: 0 });
                prepared.add(current);
            }
            grammar = current;
            lines = [];
            states = [];
            unsettled.clear();
        }
        const next = source.split("\n");
        const commonLength = Math.min(next.length, lines.length);
        let prefix = 0;
        while (prefix < commonLength && next[prefix] === lines[prefix]) prefix++;
        // 未確定の行をまたいで色を再利用しない。本文の一致範囲は新旧の行番号の対応にも使う。
        let first = prefix, maxReusableTail = lines.length;
        for (const row of unsettled) {
            first = Math.min(first, row);
            maxReusableTail = Math.min(maxReusableTail, lines.length - row - 1);
        }
        let tail = 0;
        while (tail < commonLength - first &&
               next[next.length - 1 - tail] === lines[lines.length - 1 - tail]) tail++;
        const reusableTail = Math.min(tail, maxReusableTail);
        const nextUnsettled = new Set();
        const changedStates = [];
        let rows = [];
        let batchSize = 64;
        let state = states[first - 1];
        for (let i = first; i < next.length; i++) {
            if (cancelled?.()) return null;
            // 最初の表示分は早めに渡す。未確定の行から先は再試行を待つ。
            if (progress && !nextUnsettled.size && rows.length === batchSize) {
                progress(i - rows.length, rows);
                rows = [];
                batchSize = 512;
            }
            const old = i + lines.length - next.length;
            if (i >= next.length - reusableTail) {
                const previous = states[old - 1];
                if (state === previous || (state && previous && state.getInternalStack().equals(previous.getInternalStack()))) break;
            }
            if (next[i].length >= options.tokenizeMaxLineLength) {
                changedStates.push(state);
                rows.push([]);
                continue;
            }
            const lineOptions = { ...options, grammarState: state };
            let started = Date.now();
            let tokens = highlighter.codeToTokensBase(next[i], lineOptions);
            // Shikiは打ち切りフラグを返さない。初回コンパイルを含む行は同じ行頭状態で一度だけやり直す。
            if (tokenizeTimeLimit > 0 && Date.now() - started >= tokenizeTimeLimit) {
                if (cancelled?.()) return null;
                started = Date.now();
                tokens = highlighter.codeToTokensBase(next[i], lineOptions);
                if (Date.now() - started >= tokenizeTimeLimit) {
                    const previousRow = i < prefix ? i : i >= next.length - tail ? old : -1;
                    if (!unsettled.has(previousRow)) nextUnsettled.add(i);
                }
            }
            state = highlighter.getLastGrammarState(tokens);
            changedStates.push(state);
            const runs = [];
            for (const token of tokens[0]) {
                const end = token.offset + token.content.length;
                const rgb = token.color ? parseInt(token.color.slice(1), 16) : -1;
                if (runs.length && runs.at(-1) === rgb) runs[runs.length - 2] = end;
                else runs.push(end, rgb);
            }
            rows.push(runs);
        }
        const kept = next.length - first - changedStates.length;
        states = states.slice(0, first).concat(changedStates, states.slice(states.length - kept));
        lines = next;
        unsettled = nextUnsettled;
        return { first, kept, rows, unsettled: unsettled.size > 0 };
    };
}
