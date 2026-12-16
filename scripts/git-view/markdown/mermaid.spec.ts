import { parse, render } from "pele";
import { beforeEach, describe, expect, test } from "vitest";
import {
  drawMermaid,
  forgetDrawings,
  ganttTasksMissing,
  PELE_TOKENS,
  svgBoxOf,
  withPelePalette,
  withXlinkNamespace,
} from "./mermaid";

const LIGHT = { "--pele-bg": "rgb(255, 255, 255)", "--pele-fg": "rgb(0, 0, 0)" };
const DARK = { "--pele-bg": "rgb(30, 30, 30)", "--pele-fg": "rgb(230, 230, 230)" };

beforeEach(forgetDrawings);

describe("drawMermaid", () => {
  test("同じ図を同時に描いても1回だけ描き、同じ描画結果を返す", async () => {
    const results = await Promise.all(
      Array.from({ length: 5 }, () => drawMermaid("flowchart TD\n  同時A --> 同時B", LIGHT)),
    );
    expect(results.every((result) => result === results[0])).toBe(true);
  });

  test("配色が違えば描き直し、配色を根に焼き込む", async () => {
    const text = "flowchart TD\n  A --> B";
    const light = await drawMermaid(text, LIGHT);
    const dark = await drawMermaid(text, DARK);
    expect(dark).not.toBe(light);
    expect(decodeURIComponent(dark.url)).toContain("--pele-bg:rgb(30, 30, 30);");
    /* 同じ配色はキーの順が違っても同じ描画結果 */
    expect(await drawMermaid(text, { "--pele-fg": "rgb(0, 0, 0)", "--pele-bg": "rgb(255, 255, 255)" })).toBe(
      light,
    );
  });

  test("データURLのSVGを出し、`viewBox` から寸法を読む。日本語のラベルも壊れない", async () => {
    const drawing = await drawMermaid("flowchart LR\n  始まり --> 終わり", LIGHT);
    expect(drawing.url).toMatch(/^data:image\/svg\+xml;charset=utf-8,/);
    expect(decodeURIComponent(drawing.url)).toContain("始まり");
    expect(drawing.width).toBeGreaterThan(0);
    expect(drawing.height).toBeGreaterThan(0);
  });

  test("描けない原文は投げる(呼ぶ側がコードブロックへ戻す)", async () => {
    await expect(drawMermaid("これは図ではない", LIGHT)).rejects.toThrow();
    await expect(drawMermaid("flowchart TD\n  A --> ", LIGHT)).rejects.toThrow();
  });

  test("Pele 1.9.0がタイトルだけにするganttは投げる", async () => {
    await expect(
      drawMermaid(
        "gantt\n  dateFormat X\n  section S\n  A : milestone, m1, 1700000000, 0\n  B : milestone, m2, 1700000100, 0",
        LIGHT,
      ),
    ).rejects.toThrow();
  });
});

test("xlinkを使うSVGのルートに名前空間を足す", () => {
  const svg = '<svg xmlns="http://www.w3.org/2000/svg"><a xlink:href="a.html"/></svg>';
  expect(withXlinkNamespace(svg)).toBe(
    '<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink"><a xlink:href="a.html"/></svg>',
  );
});

test("ルートでxlinkが宣言済みなら変えない", () => {
  const svg = '<svg xmlns:xlink="http://www.w3.org/1999/xlink"><a xlink:href="a.html"/></svg>';
  expect(withXlinkNamespace(svg)).toBe(svg);
});

test("xlinkを使わないSVGは変えない", () => {
  const svg = '<svg xmlns="http://www.w3.org/2000/svg"><text>図</text></svg>';
  expect(withXlinkNamespace(svg)).toBe(svg);
});

test("配色はPeleの変数ごとにページの変数を1つ読む", () => {
  expect(Object.keys(PELE_TOKENS).every((name) => name.startsWith("--pele-"))).toBe(true);
  expect(Object.values(PELE_TOKENS).every((token) => token.startsWith("--"))).toBe(true);
});

describe("withPelePalette", () => {
  test("根のstyleの先頭へ配色を足し、Peleの既定の宣言は残す", () => {
    const svg = '<svg class="pele" style="--_bg:var(--pele-bg,#fff)"><g style="x:1"/></svg>';
    const painted = withPelePalette(svg, DARK);
    expect(painted.startsWith('<svg class="pele" style="--pele-bg:rgb(30, 30, 30);')).toBe(true);
    expect(painted).toContain(';--_bg:var(--pele-bg,#fff)">');
    expect(painted.endsWith('<g style="x:1"/></svg>')).toBe(true);
  });

  test("書体の引用符は属性の中で壊れないよう実体参照にする", () => {
    const painted = withPelePalette('<svg style="">', LIGHT);
    expect(painted).toContain(
      "--pele-font:-apple-system, BlinkMacSystemFont, &quot;Hiragino Sans&quot;",
    );
    expect(painted).not.toMatch(/style="[^"]*"Hiragino/);
  });

  test("根にstyleが無ければ足す", () => {
    expect(withPelePalette("<svg>", LIGHT).startsWith('<svg style="--pele-bg:rgb(255, 255, 255);')).toBe(
      true,
    );
  });

  test("Peleが実際に出すSVGで、配色が根に効く", () => {
    const { svg } = render("flowchart TD\n  A --> B", { idPrefix: "pm" });
    const root = withPelePalette(svg, LIGHT).match(/<svg\b[^>]*>/)?.[0] ?? "";
    expect(root).toContain('style="--pele-bg:rgb(255, 255, 255);');
    expect(root).toContain("--_bg:var(--pele-bg,");
  });
});

describe("svgBoxOf", () => {
  test("viewBoxが第一で、無ければwidthとheightを読む", () => {
    expect(svgBoxOf('<svg viewBox="0 0 40 20" width="10" height="10">')).toEqual({ width: 40, height: 20 });
    expect(svgBoxOf('<svg width="30px" height="15">')).toEqual({ width: 30, height: 15 });
  });

  test("相対指定と、子の要素の寸法は読まない", () => {
    expect(svgBoxOf('<svg width="100%" height="10"><rect width="5" height="5"/></svg>')).toBeNull();
    expect(svgBoxOf('<svg stroke-width="3" line-height="2">')).toBeNull();
  });
});

describe("ganttTasksMissing", () => {
  test("vert以外のタスクがすべてpele-taskとして出ていれば欠けていない", () => {
    const svg =
      '<g class="pele-tasks"><g class="pele-task" data-id="a1"></g><g class="pele-task pele-milestone" data-id="b&amp;1"></g></g><path class="pele-vert" data-id="v1"/>';
    expect(
      ganttTasksMissing(
        [
          { id: "a1", vert: false },
          { id: "b&1", vert: false },
          { id: "v1", vert: true },
        ],
        svg,
      ),
    ).toBe(false);
  });

  test("タイトルや軸に名前が出ていても、pele-taskが無ければ欠けている", () => {
    const svg = '<text class="pele-title">a1</text><g class="pele-tasks"></g>';
    expect(ganttTasksMissing([{ id: "a1", vert: false }], svg)).toBe(true);
  });

  test("pele-tasksのコンテナや別クラスのdata-idは数えない", () => {
    const svg = '<g class="pele-tasks" data-id="a1"><g class="pele-task-label" data-id="a1"/></g>';
    expect(ganttTasksMissing([{ id: "a1", vert: false }], svg)).toBe(true);
  });

  test("Peleが実際に描いたvert入りのganttを欠け扱いしない", () => {
    const text =
      "gantt\n  dateFormat YYYY-MM-DD\n  section S\n  A : a1, 2026-01-01, 3d\n  B : 2026-01-05, 2d\n  V : vert, v1, 2026-01-03, 0d";
    const model = parse(text);
    if (model.type !== "gantt") throw new Error("ganttとして読めていない");
    expect(ganttTasksMissing(model.tasks, render(text, { idPrefix: "pm" }).svg)).toBe(false);
  });

  test("Pele 1.9.0がタイトルだけにする `dateFormat X` で期間0のganttを欠けと見る", () => {
    const text =
      "gantt\n  dateFormat X\n  section S\n  A : milestone, m1, 1700000000, 0\n  B : milestone, m2, 1700000100, 0";
    const model = parse(text);
    if (model.type !== "gantt") throw new Error("ganttとして読めていない");
    expect(ganttTasksMissing(model.tasks, render(text, { idPrefix: "pm" }).svg)).toBe(true);
  });
});
