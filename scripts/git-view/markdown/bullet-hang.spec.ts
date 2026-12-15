import { describe, expect, test } from "vitest";
import { bulletHang } from "./bullet-hang";

describe("bulletHang", () => {
  test("中黒は1字ぶんと空き1つ", () => {
    expect(bulletHang({ marker: "•" })).toEqual({ showMarker: true, width: "calc(1ch + 0.35em)" });
  });

  test("番号は数字を1字、後ろの記号を半字で数える", () => {
    expect(bulletHang({ marker: "10.", ordered: true }).width).toBe("calc(2.5ch + 0.35em)");
    expect(bulletHang({ marker: "3)", ordered: true }).width).toBe("calc(1.5ch + 0.35em)");
  });

  test("タスクリストは丸だけ", () => {
    expect(bulletHang({ marker: "•", checked: false })).toEqual({
      showMarker: false,
      width: "calc(0.95em + 0.35em)",
    });
  });

  test("番号付きのタスクリストは番号と丸の両方で、空きは2つ", () => {
    expect(bulletHang({ marker: "1.", ordered: true, checked: true })).toEqual({
      showMarker: true,
      width: "calc(1.5ch + 0.95em + 0.7em)",
    });
  });
});
