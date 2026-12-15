import { expect, test } from "vitest";
import { frontmatterEntries, frontmatterFields } from "./frontmatter";

test("書かれた順に全キーを並べ、続く行は直前のキーへ改行で足す", () => {
  expect(
    frontmatterEntries(
      ["type: task", "sessions:", "  - aaa", "  - bbb", "done:", 'project: "[[sample]]"'].join(
        "\n",
      ),
    ),
  ).toEqual([
    { key: "type", value: "task" },
    { key: "sessions", value: "- aaa\n- bbb" },
    { key: "done", value: "" },
    { key: "project", value: '"[[sample]]"' },
  ]);
});

test("同じキーが2回あっても潰さない(書き間違いこそ確かめたい)", () => {
  expect(frontmatterEntries("status: doing\nstatus: done").map((entry) => entry.value)).toEqual([
    "doing",
    "done",
  ]);
  /* 辞書の形は従来どおり後勝ち(差分画面が引く形) */
  expect(frontmatterFields("status: doing\nstatus: done").get("status")).toBe("done");
});

test("frontmatterが無ければ空、空のブロックも空", () => {
  expect(frontmatterEntries(null)).toEqual([]);
  expect(frontmatterEntries("")).toEqual([]);
});

test("YAMLとして壊れていても字面のまま出す", () => {
  expect(frontmatterEntries("authors: [壊れた")).toEqual([{ key: "authors", value: "[壊れた" }]);
});
