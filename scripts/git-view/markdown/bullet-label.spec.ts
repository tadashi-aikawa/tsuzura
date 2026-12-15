import { describe, expect, test } from "vitest";
import { bulletLabel, bulletRunsLabel } from "./bullet-label";
import { inlineRuns } from "./markdown-diff";
import { type InlineToken, type MessageBlock, messageBlocks } from "./message-tokens";

/** 1行の箇条書きを本文と同じパーサに通して、行のトークンを返す */
const bulletTokens = (line: string): InlineToken[] => {
  const block = messageBlocks(line)[0] as Extract<MessageBlock, { kind: "bullet" }>;
  expect(block.kind).toBe("bullet");
  return block.tokens;
};

/** トークンを字へ戻す(コピーで写る字と同じ並び) */
const textOf = (tokens: InlineToken[]): string => tokens.map((token) => token.text).join("");

describe("bulletLabel", () => {
  test("行頭の「ラベル: 」を切り出し、残りは空白から始まる", () => {
    const split = bulletLabel(bulletTokens("- 原因: 5秒で演出を止めるタイマー"));
    expect(split?.label).toBe("原因");
    expect(textOf(split!.tokens)).toBe(" 5秒で演出を止めるタイマー");
  });

  test("ラベルの直後がインラインコードでも切り出す", () => {
    const split = bulletLabel(bulletTokens("- 検証: `swift test` 全件通過"));
    expect(split?.label).toBe("検証");
    expect(split!.tokens[0]).toEqual({ kind: "text", text: " " });
    expect(split!.tokens[1]?.kind).not.toBe("text");
  });

  test("ラベルだけの行(子項目の見出し)も切り出す", () => {
    const split = bulletLabel(bulletTokens("- 選択肢:"));
    expect(split).toEqual({ label: "選択肢", long: false, tokens: [] });
  });

  test("英字・記号まじりのラベルも切り出す", () => {
    expect(bulletLabel(bulletTokens("- Chrome: 実機で確認"))?.label).toBe("Chrome");
    expect(bulletLabel(bulletTokens("- homebrew-tap: 更新"))?.label).toBe("homebrew-tap");
    expect(bulletLabel(bulletTokens("- 未対応で受け入れるリスク: 小さい"))?.label).toBe(
      "未対応で受け入れるリスク",
    );
  });

  test("字数と空白は問わない", () => {
    expect(bulletLabel(bulletTokens("- GitHub Release: https://example.com"))?.label).toBe(
      "GitHub Release",
    );
    expect(bulletLabel(bulletTokens("- issueテンプレート: 判定欄を削除"))?.label).toBe(
      "issueテンプレート",
    );
    expect(bulletLabel(bulletTokens("- 決定事項として明記した内容: 自動判定しない"))?.label).toBe(
      "決定事項として明記した内容",
    );
  });

  test("12字までは折り返さないラベル、13字からは長いラベル", () => {
    expect(bulletLabel(bulletTokens("- 未対応で受け入れるリスク: 小さい"))?.long).toBe(false);
    expect(bulletLabel(bulletTokens("- 未対応のまま受け入れるリスク量: 小さい"))?.long).toBe(true);
  });

  test("太字のラベルも字数と空白は問わない(実例)", () => {
    expect(bulletLabel(bulletTokens("- **docs/development.md**: 手順はそのまま"))).toEqual({
      label: "docs/development.md",
      long: true,
      tokens: [{ kind: "text", text: " 手順はそのまま" }],
    });
    expect(bulletLabel(bulletTokens("- **docs/credits.md を新設**: 素材の細目を移す"))?.label).toBe(
      "docs/credits.md を新設",
    );
  });

  test("太字のラベルの外にコロンがある形も切り出す", () => {
    const split = bulletLabel(bulletTokens("- **検証**: 全件通過"));
    expect(split).toEqual({
      label: "検証",
      long: false,
      tokens: [{ kind: "text", text: " 全件通過" }],
    });
  });

  test("太字の中にコロンまで入れた形も切り出す", () => {
    const split = bulletLabel(bulletTokens("- **理由:** 遅い"));
    expect(split).toEqual({
      label: "理由",
      long: false,
      tokens: [{ kind: "text", text: " 遅い" }],
    });
  });

  test("太字のラベルだけの行も切り出す", () => {
    expect(bulletLabel(bulletTokens("- **装飾しない形**:"))).toEqual({
      label: "装飾しない形",
      long: false,
      tokens: [],
    });
    expect(bulletLabel(bulletTokens("- **選択肢:**"))).toEqual({
      label: "選択肢",
      long: false,
      tokens: [],
    });
  });

  test("太字のラベルの後ろもインラインコードなどをそのまま残す", () => {
    const split = bulletLabel(bulletTokens("- **検証**: `swift test` 全件通過"));
    expect(split?.label).toBe("検証");
    expect(split!.tokens[0]).toEqual({ kind: "text", text: " " });
    expect(split!.tokens[1]?.kind).not.toBe("text");
  });

  test("太字がラベルでない行は拾わない", () => {
    expect(bulletLabel(bulletTokens("- **太字の文** と続く"))).toBeNull();
    expect(bulletLabel(bulletTokens("- **中身の違うもの、同じ**: 本文"))).toBeNull();
    expect(bulletLabel(bulletTokens("- **理**由: 遅い"))).toBeNull();
    expect(bulletLabel(bulletTokens("- **理由:遅い**"))).toBeNull();
  });

  test("太字のラベルでも、コロンの直後に空白なしで続く行は拾わない", () => {
    expect(bulletLabel(bulletTokens("- **検証**:`swift test`"))).toBeNull();
    expect(bulletLabel(bulletTokens("- **理由:**遅い"))).toBeNull();
  });

  test("コロンの後ろに空白が無い時刻・URLは拾わない", () => {
    expect(bulletLabel(bulletTokens("- 18:43 に再実行した"))).toBeNull();
    expect(bulletLabel(bulletTokens("- https://example.com を開く"))).toBeNull();
  });

  test("空白で始まる・終わるラベルは拾わない", () => {
    expect(bulletLabel(bulletTokens("- 理由 : 遅い"))).toBeNull();
    expect(bulletLabel(bulletTokens("- 次の 2点 : 速さと幅"))).toBeNull();
  });

  test("インラインコードで始まる行は拾わない(コマンドはコードで書かれる)", () => {
    expect(bulletLabel(bulletTokens("- `bun run dev`: 起動する"))).toBeNull();
  });

  test("コロンの直後に空白なしで別のトークンが続く行は拾わない", () => {
    expect(bulletLabel(bulletTokens("- 理由:**遅い**"))).toBeNull();
    expect(bulletLabel(bulletTokens("- 検証:`swift test`"))).toBeNull();
  });

  test("句点を含む文の途中のコロンは拾わない", () => {
    expect(bulletLabel(bulletTokens("- 推奨はA。理由: 既に読み込んでいる記録"))).toBeNull();
    expect(
      bulletLabel(bulletTokens("- 無料プランの上限。出典: `https://example.com/limits/`")),
    ).toBeNull();
    expect(bulletLabel(bulletTokens("- 速さ、幅: 両方"))).toBeNull();
  });

  test("数字だけのラベルも切り出す(問いの番号への回答)", () => {
    const split = bulletLabel(
      bulletTokens("- 0: 1から描き直す案と、立ち絵をそのまま使う案の両方を用意する"),
    );
    expect(split?.label).toBe("0");
    expect(textOf(split!.tokens)).toBe(
      " 1から描き直す案と、立ち絵をそのまま使う案の両方を用意する",
    );
    expect(bulletLabel(bulletTokens("- 4〜9: このまま"))?.label).toBe("4〜9");
  });

  test("時刻や比率の数字のコロンは拾わない", () => {
    expect(bulletLabel(bulletTokens("- 18:43 起票"))).toBeNull();
    expect(bulletLabel(bulletTokens("- 2026-11-04T02:17 起票"))).toBeNull();
    expect(bulletLabel(bulletTokens("- 16:9 の画像"))).toBeNull();
  });

  test("全角コロンは拾わない", () => {
    expect(bulletLabel(bulletTokens("- 理由：遅い"))).toBeNull();
  });

  test("コロンの無い行はそのまま", () => {
    expect(bulletLabel(bulletTokens("- 停止の確認は apply の後から読む"))).toBeNull();
  });

  test("ラベルと残りをつなぐと元の字に戻る", () => {
    for (const line of [
      "- 理由: RunLoopは `RunLoop.main` で呼ぶ",
      "- **検証**: `swift test` 全件通過",
      "- **理由:** 遅い",
      "- **選択肢**:",
      "- GitHub Release: https://example.com",
    ]) {
      const tokens = bulletTokens(line);
      const split = bulletLabel(tokens)!;
      expect(`${split.label}:${textOf(split.tokens)}`).toBe(textOf(tokens));
    }
  });
});

describe("bulletRunsLabel", () => {
  test("変わっていない印の先頭からラベルを切り出す", () => {
    const split = bulletRunsLabel(
      [
        { mark: "equal", tokens: [{ kind: "text", text: "理由: 遅い" }] },
        { mark: "ins", tokens: [{ kind: "text", text: "ので直す" }] },
      ],
      "modified",
    );
    expect(split).toEqual({
      label: "理由",
      long: false,
      runs: [
        { mark: "equal", tokens: [{ kind: "text", text: " 遅い" }] },
        { mark: "ins", tokens: [{ kind: "text", text: "ので直す" }] },
      ],
    });
  });

  test("変わっていない印がコロンで切れ、空白なしで印が続く行は塗らない", () => {
    expect(
      bulletRunsLabel(
        [
          { mark: "equal", tokens: [{ kind: "text", text: "理由:" }] },
          { mark: "del", tokens: [{ kind: "text", text: "遅い" }] },
          { mark: "ins", tokens: [{ kind: "text", text: "重い" }] },
        ],
        "modified",
      ),
    ).toBeNull();
  });

  test("太字のラベルも差分で塗る", () => {
    expect(
      bulletRunsLabel(
        [
          {
            mark: "equal",
            tokens: [
              { kind: "strong", text: "検証" },
              { kind: "text", text: ": " },
            ],
          },
          { mark: "ins", tokens: [{ kind: "text", text: "全件通過" }] },
        ],
        "modified",
      ),
    ).toEqual({
      label: "検証",
      long: false,
      runs: [
        { mark: "equal", tokens: [{ kind: "text", text: " " }] },
        { mark: "ins", tokens: [{ kind: "text", text: "全件通過" }] },
      ],
    });
  });

  test("差分の行内runsを通しても、太字のラベルは本文の変更だけを印に残す", () => {
    const runs = inlineRuns(
      bulletTokens("- **検証**: 全件通過"),
      bulletTokens("- **検証**: 1件失敗"),
    );
    const split = bulletRunsLabel(runs, "modified");
    expect(split?.label).toBe("検証");
    expect(split!.runs.some((run) => run.mark !== "equal")).toBe(true);
  });

  test("差分の行内runsで太字のラベル自体が変わった行は塗らない", () => {
    const runs = inlineRuns(
      bulletTokens("- **検証**: 全件通過"),
      bulletTokens("- **確認**: 全件通過"),
    );
    expect(bulletRunsLabel(runs, "modified")).toBeNull();
  });

  test("ラベルだけの行は差分でも塗る", () => {
    expect(
      bulletRunsLabel([{ mark: "equal", tokens: [{ kind: "text", text: "選択肢:" }] }], "equal"),
    ).toEqual({ label: "選択肢", long: false, runs: [] });
  });

  test("一部だけ変わった行で、ラベルに差分の印が付いたものは塗らない", () => {
    expect(
      bulletRunsLabel(
        [
          { mark: "del", tokens: [{ kind: "text", text: "遅い" }] },
          { mark: "ins", tokens: [{ kind: "text", text: "根拠: 遅い" }] },
        ],
        "modified",
      ),
    ).toBeNull();
    expect(
      bulletRunsLabel(
        [
          { mark: "equal", tokens: [{ kind: "text", text: "理" }] },
          { mark: "del", tokens: [{ kind: "text", text: "由: 遅い" }] },
        ],
        "modified",
      ),
    ).toBeNull();
  });

  test("左右の右のペインで印が追加だけになっても、一部だけ変わった行は塗らない", () => {
    expect(
      bulletRunsLabel(
        [{ mark: "ins", tokens: [{ kind: "text", text: "根拠: 遅い" }] }],
        "modified",
      ),
    ).toBeNull();
  });

  test("まるごと追加された行は、残りを追加の印のまま返して塗る", () => {
    expect(
      bulletRunsLabel([{ mark: "ins", tokens: [{ kind: "text", text: "理由: 遅い" }] }], "added"),
    ).toEqual({
      label: "理由",
      long: false,
      runs: [{ mark: "ins", tokens: [{ kind: "text", text: " 遅い" }] }],
    });
  });

  test("まるごと削除された行は、残りを削除の印のまま返して塗る", () => {
    expect(
      bulletRunsLabel(
        [
          {
            mark: "del",
            tokens: [
              { kind: "strong", text: "検証" },
              { kind: "text", text: ": 全件通過" },
            ],
          },
        ],
        "removed",
      ),
    ).toEqual({
      label: "検証",
      long: false,
      runs: [{ mark: "del", tokens: [{ kind: "text", text: " 全件通過" }] }],
    });
  });

  test("まるごと追加されたラベルだけの行も塗る", () => {
    expect(
      bulletRunsLabel([{ mark: "ins", tokens: [{ kind: "text", text: "選択肢:" }] }], "added"),
    ).toEqual({ label: "選択肢", long: false, runs: [] });
  });

  test("まるごと追加された行でも、ラベルの形でなければ塗らない", () => {
    expect(
      bulletRunsLabel(
        [{ mark: "ins", tokens: [{ kind: "text", text: "18:43 に再実行" }] }],
        "added",
      ),
    ).toBeNull();
  });
});
