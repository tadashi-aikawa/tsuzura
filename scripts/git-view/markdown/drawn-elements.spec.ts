import { describe, expect, test } from "vitest";
import type { MarkdownDiffRow } from "./diff-view";
import { drawnElements, MARKDOWN_DIFF_ELEMENTS, rowElements } from "./drawn-elements";
import { renderMarkdownDiff } from "./render-diff";

const UNLIMITED = { work: Infinity, cells: Infinity, elements: Infinity };

/** 畳まずに全部の行を描く形(見積もりの数え方そのものを確かめる) */
const UNFOLDED = { fold: false };

const rendered = (before: string | null, after: string | null) => {
  const result = renderMarkdownDiff(before, after, UNLIMITED, UNFOLDED);
  if (result.limit !== undefined) throw new Error(result.limit);
  return result;
};

const DEFAULT_LIMITS = { work: 10_000_000, cells: 10_000 };

describe("描く要素の数の見積もり", () => {
  test("装飾を外した側と付けた側の要素をそれぞれ数える", () => {
    const plain = "前と中と後";
    const bold = "前と**中**と後";
    for (const line of [(s: string) => s, (s: string) => `| 列 |\n|---|\n| ${s} |`]) {
      const base = rendered(line(plain), line(plain)).elements;
      const added = rendered(line(plain), line(bold)).elements;
      const removed = rendered(line(bold), line(plain)).elements;
      expect(removed).toBe(added);
      // 変更語と前後の本文に分かれて左右に2要素ずつ増え、さらに強調の包みが1つずつ付く。
      expect(removed).toBe(base + 6);
    }
  });

  test("5周目のレビューの3万行は、Vueのマウントの前に止まる", () => {
    const common = "a\n".repeat(29_999);
    /*
     * レビューが実際のVueで数えた要素は480,012個。見積もりはそれを下回らない
     * (1行は左右の行番号・ガター・本文の3段と、行の箱・境で16)
     */
    const { elements } = rendered(`${common}a`, `${common}b`);
    expect(elements).toBeGreaterThanOrEqual(480_012);
    expect(elements).toBeLessThan(480_012 * 1.01);
    expect(renderMarkdownDiff(`${common}a`, `${common}b`, DEFAULT_LIMITS, UNFOLDED)).toMatchObject({
      limit: "elements",
    });
  });

  test("変更の無い区間を畳むと、開いている行だけを数えて3万行の1行変更も描く", () => {
    const common = "a\n".repeat(29_999);
    const result = renderMarkdownDiff(`${common}a`, `${common}b`);
    if (result.limit !== undefined) throw new Error(result.limit);
    expect(result.rows.filter((row) => row.kind === "gap")).toHaveLength(1);
    expect(result.elements).toBeLessThan(1_000);
  });

  test("上限ちょうどは描き、1つでも超えたら描かない", () => {
    const before = "# 見出し\n\n- [ ] 項目 [リンク](https://example.com/)\n\n| a | b |\n|---|---|\n| 1 | 2 |\n";
    const after = before.replace("項目", "項目を直す").replace("| 1 | 2 |", "| 1 | 3 |");
    const { elements } = rendered(before, after);
    const limits = (count: number) => ({ work: Infinity, cells: Infinity, elements: count });
    expect(renderMarkdownDiff(before, after, limits(elements)).limit).toBeUndefined();
    expect(renderMarkdownDiff(before, after, limits(elements - 1))).toMatchObject({ limit: "elements" });
  });

  test("上限を超えたら残りの行を歩かない", () => {
    const row = rendered(null, "a").rows[0];
    let walked = 0;
    function* rows(): Generator<MarkdownDiffRow> {
      for (;;) {
        walked += 1;
        yield row;
      }
    }
    const count = drawnElements(rows(), [], 1_000);
    expect(count).toBeGreaterThan(1_000);
    expect(walked).toBe(Math.ceil((1_000 - 4) / rowElements(row)) + 1);
  });

  test("畳んだ区間は開いている行と別に、バーだけを数える", () => {
    const row = rendered(null, "a\nb\nc").rows[0];
    const gap: MarkdownDiffRow = { kind: "gap", at: 1, count: 10_000, sections: 3, lines: 10_000 };
    expect(drawnElements([row, gap, row], [])).toBe(drawnElements([row, row], []) + rowElements(gap));
    expect(rowElements(gap)).toBeLessThan(rowElements(row));
  });

  test("frontmatterの値の行も数える", () => {
    const note = (count: number) =>
      `---\n${Array.from({ length: count }, (_, i) => `key${i}: 値${i}`).join("\n")}\n---\n本文`;
    const small = rendered(note(10), note(10).replace("値3", "値x")).elements;
    const large = rendered(note(1_000), note(1_000).replace("値3", "値x")).elements;
    expect(large - small).toBeGreaterThanOrEqual(990 * 4);
    expect(renderMarkdownDiff(note(20_000), note(20_000).replace("値3", "値x")).limit).toBe("elements");
  });

  test("HTMLのリストは、印のまとまりが項目ごとに割れる包みも数える", () => {
    /*
     * 6周目のレビューの入力。WKWebViewで描いた要素は76,933個で、項目ごとの `ins` を数えない見積もりは
     * 57,748個だった(記法ごとに実際の要素の数と比べるのはAppKitのテスト)
     */
    const text = Array(12).fill(`<ul>${"<li>x</li>".repeat(1600)}</ul>`).join("\n");
    const { elements } = rendered(null, text);
    expect(elements).toBeGreaterThanOrEqual(76_933);
    expect(renderMarkdownDiff(null, text)).toMatchObject({ limit: "elements" });
  });

  test("1つの格子に全行を置くコードブロックと表は、行を重く数える", () => {
    const lines = (count: number) => Array.from({ length: count }, (_, i) => `line ${i}`).join("\n");
    const plain = rendered(null, lines(100)).elements;
    const code = rendered(null, `\`\`\`\n${lines(100)}\n\`\`\``).elements;
    expect(code).toBeGreaterThan(plain);
    /* 変わらないコードブロックの後ろに1行を足す。WKWebViewで500ミリ秒の内側だった3,320行は描く */
    const appended = (count: number) => {
      const block = `\`\`\`\n${lines(count)}\n\`\`\`\n`;
      return renderMarkdownDiff(block, `${block}末尾\n`, DEFAULT_LIMITS, UNFOLDED).limit;
    };
    expect(appended(3_320)).toBeUndefined();
    expect(appended(3_340)).toBe("elements");
    expect(MARKDOWN_DIFF_ELEMENTS).toBe(60_000);
  });
});
