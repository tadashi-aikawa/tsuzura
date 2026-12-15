import { describe, expect, test } from "vitest";
import { MARKDOWN_DIFF_WORK, withDiffBudget } from "./diff-budget";
import { changedTokens } from "./markdown-diff";
import {
  type InlineToken,
  inlineTokens,
  matchBullet,
  matchFootnoteDefinition,
  matchHeading,
  matchObsidianCallout,
  matchTaskCheckbox,
  rawTextSpans,
  tableCellTexts,
} from "./message-tokens";
import { renderMarkdownDiff } from "./render-diff";

/*
 * 二乗の走査の回帰テスト。時間でなく、**走査の回数と予算の消費量**で確かめる(機械の混み具合で揺れない)。
 * 時間の比で走査を探す網は `scaling-time.spec.ts`(`npm run test:time`)にある。
 */

const UNLIMITED = { work: Infinity, cells: Infinity, elements: Infinity };

/**
 * `run` の間に `trim`・`trimStart`・`trimEnd` が読んだ字の数。どれも対象の文字列を最大で1回なめる。
 * 本文の長さに比例する範囲を何度も `trim` すると、この数が本文の長さの二乗で増える。
 */
const trimmedChars = (run: () => unknown): number => {
  const names = ["trim", "trimStart", "trimEnd"] as const;
  const prototype = String.prototype as unknown as Record<string, (this: string) => string>;
  const originals = names.map((name) => prototype[name]);
  let chars = 0;
  names.forEach((name, index) => {
    prototype[name] = function (this: string) {
      chars += this.length;
      return originals[index].call(this);
    };
  });
  try {
    run();
  } finally {
    names.forEach((name, index) => {
      prototype[name] = originals[index];
    });
  }
  return chars;
};

describe("複数行のHTMLリストの `<br>`", () => {
  /* 5周目のレビューの入力。31行の `<br>` の並びを1項目につなぎ、後ろに空白を置く */
  const text = (breaks: number) =>
    `<ul>\n<li>\n${`${"<br>".repeat(breaks)}\n`.repeat(31)}x</li>\n</ul>${" ".repeat(16000)}`;

  test("`<br>` を2倍にしても、trim で読む字の数は本文の長さに比例する", () => {
    const chars = (breaks: number) =>
      trimmedChars(() => {
        const before = text(breaks);
        expect(renderMarkdownDiff(before, before.replace("x", "y"), UNLIMITED).limit).toBeUndefined();
      });
    const half = chars(2000);
    const full = chars(4000);
    /* `<br>` のたびに残りを読むと、`<br>` が2倍・残りが2倍で4倍になる */
    expect(full / half).toBeLessThan(2.2);
    /* 本文(旧と新で約102万字)を数回なめる程度に収まる */
    expect(full).toBeLessThan(10 * 2 * text(4000).length);
  });

  test("行末の `<br>` だけを落とし、後ろに字がある `<br>` は改行にする", () => {
    const kinds = (line: string) => inlineTokens(line).map((token) => token.kind);
    expect(kinds("a<br>b<br>  \t")).toEqual(["text", "break", "text"]);
    expect(kinds("a<br> <br>b")).toEqual(["text", "break", "text", "break", "text"]);
    expect(kinds("a<br>　")).toEqual(["text"]);
  });
});

describe("行内差分の変更区間とトークンの突き合わせ", () => {
  /** 添字の読み出しを数える配列 */
  const counted = <T>(items: T[]) => {
    let reads = 0;
    const proxy = new Proxy(items, {
      get(target, key, receiver) {
        if (typeof key === "string" && /^\d+$/.test(key)) reads += 1;
        return Reflect.get(target, key, receiver);
      },
    });
    return { proxy, reads: () => reads };
  };

  /** 決まった並びの乱数 */
  const random = (seed: number) => {
    let state = seed;
    return (below: number) => {
      state = (state * 1103515245 + 12345) & 0x7fffffff;
      return state % below;
    };
  };

  /** 長さ0〜3のトークンと、位置の順に並び重ならない変更区間(長さ0も混ぜる) */
  const input = (seed: number, tokenCount: number, rangeCount: number) => {
    const next = random(seed);
    const tokens: InlineToken[] = Array.from({ length: tokenCount }, () => ({
      kind: "text",
      text: "a".repeat(next(4)),
    }));
    const total = tokens.reduce((sum, token) => sum + token.text.length, 0);
    const ranges: [number, number][] = [];
    let at = 0;
    for (let i = 0; i < rangeCount && at <= total; i += 1) {
      const from = Math.min(total, at + next(Math.max(1, Math.floor((2 * total) / rangeCount))));
      const to = Math.min(total, from + next(4));
      ranges.push([from, to]);
      at = to;
    }
    return { tokens, ranges };
  };

  /* 写した元の形。トークンごとに区間を先頭から見る */
  const reference = (tokens: readonly InlineToken[], ranges: readonly [number, number][]) => {
    const changed = new Set<number>();
    let at = 0;
    tokens.forEach((token, index) => {
      const end = at + token.text.length;
      if (ranges.some(([from, to]) => from < end && at < to)) changed.add(index);
      at = end;
    });
    return changed;
  };

  test("写した元と同じトークンを返す", () => {
    for (let seed = 1; seed <= 2000; seed += 1) {
      const { tokens, ranges } = input(seed, seed % 40, seed % 12);
      expect([...changedTokens(tokens, ranges)], `${seed}`).toEqual([...reference(tokens, ranges)]);
    }
  });

  test("変更区間を読む回数は、トークン数×区間数でなくトークン数+区間数に比例する", () => {
    const { tokens, ranges } = input(7, 256_000, 1_900);
    const { proxy, reads } = counted(ranges);
    const { value, spent } = withDiffBudget(UNLIMITED, () => changedTokens(tokens, proxy));
    expect(value.size).toBeGreaterThan(0);
    expect(reads()).toBeLessThan(4 * (tokens.length + ranges.length));
    /* 歩みは予算に入る */
    expect(spent).toBe(tokens.length + ranges.length);
  });

  test("5周目のレビューの入力は、計算の予算に収まり、描く要素の数の上限で止まる", () => {
    const large = (tail: string) =>
      `<ul>\n<li>\n${`${"*a*b".repeat(4000)}\n`.repeat(32)}${tail}\n</li>\n</ul>`;
    const before = large(". ".repeat(1900));
    const after = large(".x ".repeat(1900));
    const unlimited = renderMarkdownDiff(before, after, UNLIMITED);
    if (unlimited.limit !== undefined) throw new Error(unlimited.limit);
    /* 新しい側の25万6千トークンと1,900の変更区間の突き合わせも、予算の内側 */
    expect(unlimited.spent).toBeLessThan(MARKDOWN_DIFF_WORK);
    expect(renderMarkdownDiff(before, after)).toMatchObject({ limit: "elements" });
  });
});

describe("表のセルの `\\|`", () => {
  /* 写した元の形。`|` のたびにセルの末尾から `\` を数え直す */
  const reference = (line: string): string[] => {
    const cells: string[] = [];
    let cell = "";
    const trimmed = line.trim();
    let trailingSlashes = 0;
    for (let at = trimmed.length - 2; at >= 0 && trimmed[at] === "\\"; at -= 1) trailingSlashes += 1;
    const inner = trimmed.slice(1, trailingSlashes % 2 === 0 ? -1 : undefined);
    for (const char of inner) {
      if (char !== "|") {
        cell += char;
        continue;
      }
      let slashes = 0;
      for (let at = cell.length - 1; at >= 0 && cell[at] === "\\"; at -= 1) slashes += 1;
      if (slashes % 2 === 1) {
        cell = `${cell.slice(0, -1)}|`;
        continue;
      }
      cells.push(cell);
      cell = "";
    }
    cells.push(cell);
    return cells;
  };

  test("写した元と同じセルに割る", () => {
    const parts = ["\\", "|", "a", " ", "あ", "😀", "\\|", "\\\\|"];
    for (let seed = 1; seed <= 20_000; seed += 1) {
      let state = seed;
      let line = "|";
      for (let i = 0; i < seed % 14; i += 1) {
        state = (state * 1103515245 + 12345) & 0x7fffffff;
        line += parts[state % parts.length];
      }
      expect(tableCellTexts(line), JSON.stringify(line)).toEqual(reference(line));
    }
  });

  test("`\\|` が並ぶ行も、セルを切り出し直さずに割る", () => {
    const line = `|${"\\|".repeat(8000)}|`;
    expect(tableCellTexts(line)).toEqual(["|".repeat(8000)]);
  });
});

describe("明示の走査に書き換えた行の形は、写した元の正規表現と同じに読む", () => {
  /* 写した元の正規表現 */
  const reference = {
    heading: /^\s*(#{1,6})\s+(.*)$/,
    callout: /^\[!([^\]\s]+)\]([+-])?(?:\s+(.*))?$/,
    bullet: /^([ \t]*)([-*+]|\d{1,9}[.)])[ \t]+(.*)$/,
    task: /^\[([ xX])\](?:[ \t]+(.*))?$/,
    /* TSUZURA: 名前に `[` を含めない(参照の規則とそろえた。`matchFootnoteDefinition` のコメント) */
    footnote: /^ {0,3}\[\^([^[\]\s]+)\]:[ \t]*(.*)$/,
  };
  const scanners = {
    heading: matchHeading,
    callout: matchObsidianCallout,
    bullet: matchBullet,
    task: matchTaskCheckbox,
    footnote: matchFootnoteDefinition,
  };
  /* 行の形を作る字。行の終わりの字(`\r`・U+2028・U+2029・`\n`)と、`\s` に入る全角の空白も混ぜる */
  const chars = [" ", "\t", "\r", " ", " ", "\n", "　", "#", "-", "*", "+", "1", "0", ".", ")", "[", "]", "!", "^", ":", "x", "X", "a", "あ"];
  const random = (seed: number, length: number) => {
    let state = seed;
    let out = "";
    for (let i = 0; i < length; i += 1) {
      state = (state * 1103515245 + 12345) & 0x7fffffff;
      out += chars[state % chars.length];
    }
    return out;
  };
  const heads = ["", " ", "# ", "###### ", "####### ", "- ", "12. ", "1234567890. ", "[!note]", "[!note]-", "[ ]", "[x]", "[^t]:", "   [^t]: ", "    [^t]:"];

  test.each(Object.keys(reference) as (keyof typeof reference)[])("%s", (kind) => {
    for (let seed = 1; seed <= 20_000; seed += 1) {
      const line = (heads[seed % heads.length] ?? "") + random(seed, seed % 9);
      const expected = reference[kind].exec(line);
      const actual = scanners[kind](line);
      expect(actual && [...actual], JSON.stringify(line)).toEqual(expected && [...expected]);
    }
  });

  test("script・styleの中身の範囲", () => {
    const pattern = /<(script|style)\b[^>]*>[\s\S]*?(?:<\/\1\s*>|$)/gi;
    const parts = ["<script", "<SCRIPT", "<style", "<scripts", "</script", "</Script", "</style", ">", " ", "\n", "a", "<", "/"];
    for (let seed = 1; seed <= 20_000; seed += 1) {
      let state = seed;
      let text = "";
      for (let i = 0; i < seed % 10; i += 1) {
        state = (state * 1103515245 + 12345) & 0x7fffffff;
        text += parts[state % parts.length];
      }
      const expected = [...text.matchAll(pattern)].map((match) => [match.index, match.index + match[0].length]);
      expect(rawTextSpans(text), JSON.stringify(text)).toEqual(expected);
    }
  });
});
