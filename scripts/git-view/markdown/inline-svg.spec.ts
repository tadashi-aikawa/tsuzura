import { expect, test } from "vitest";
import { inlineSvgSize } from "./inline-svg";

const size = (attributes: Record<string, string>) =>
  inlineSvgSize(new Map(Object.entries({ viewBox: "0 0 400 200", ...attributes })), 13);

test("表示寸法を優先し、片方だけならviewBoxの比率で補う", () => {
  expect(size({})).toEqual({ width: 400, height: 200 });
  expect(size({ width: "100", height: "70px" })).toEqual({ width: 100, height: 70 });
  expect(size({ width: "100" })).toEqual({ width: 100, height: 50 });
  expect(size({ height: "50" })).toEqual({ width: 100, height: 50 });
  expect(size({ width: "100%", viewBox: "0,0,100,50" })).toEqual({ width: 100, height: 50, style: { width: "100%" } });
  expect(size({ width: "100%", height: "60" })).toEqual({ style: { width: "100%", height: "60px" } });
  expect(size({ width: "100%", height: "60", viewBox: "" })).toEqual({ style: { width: "100%", height: "60px" } });
  expect(size({ width: "100%;color:red" }).style).toBeUndefined();
});

test("emは図の文字サイズで換算し、省略されたら本文の文字サイズを使う", () => {
  expect(size({ width: "10em", height: "5em" })).toEqual({ width: 130, height: 65 });
  expect(size({ "font-size": "16px", width: "10em" })).toEqual({ width: 160, height: 80 });
});
