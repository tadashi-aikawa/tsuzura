import { createHighlighterCore } from "shiki/core";
import { createJavaScriptRegexEngine } from "shiki/engine/javascript";
import { gunzipSync } from "fflate";
import light from "@shikijs/themes/github-light";
import dark from "@shikijs/themes/github-dark";

let highlighter;
export function hasLanguage(lang) {
    return Object.hasOwn(LANGUAGE_DEPENDENCIES, lang);
}

export async function tokens(source, lang, tokenizeTimeLimit = 50) {
    if (!hasLanguage(lang)) return null;
    const shiki = await (highlighter ??= createHighlighterCore({
        langs: [], themes: [light, dark], engine: createJavaScriptRegexEngine({ forgiving: true }),
    }));
    const loaded = shiki.getLoadedLanguages();
    const required = LANGUAGE_DEPENDENCIES[lang];
    if (!loaded.includes(required.at(-1))) {
        shiki.loadLanguageSync(...required.filter(name => !loaded.includes(name)).map(name => {
            const bytes = Uint8Array.from(atob(GRAMMARS_GZIP[name]), char => char.charCodeAt(0));
            return JSON.parse(new TextDecoder().decode(gunzipSync(bytes)));
        }));
    }
    return shiki.codeToTokensWithThemes(source, {
        lang: required.at(-1), themes: { light: light.name, dark: dark.name },
        tokenizeMaxLineLength: 16 * 1024 + 1, tokenizeTimeLimit,
    });
}
