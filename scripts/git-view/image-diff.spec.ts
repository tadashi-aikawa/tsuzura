import { describe, expect, test } from "vitest";
import { changedRatio, diffPixels, type Pixels } from "./image-diff";

const pixels = (width: number, height: number, rgba: number[][]): Pixels => ({
  width, height, data: new Uint8ClampedArray(rgba.flat()),
});

describe("diffPixels", () => {
  test("変わった画素を赤で塗り、変わらない画素は変更後を薄く残す", () => {
    const before = pixels(3, 1, [[10, 20, 30, 255], [0, 0, 0, 255], [0, 0, 0, 0]]);
    const after = pixels(3, 1, [[10, 20, 30, 255], [200, 0, 0, 255], [0, 0, 0, 0]]);
    const out = pixels(3, 1, [[0, 0, 0, 0], [0, 0, 0, 0], [0, 0, 0, 0]]);
    expect(diffPixels(before, after, out)).toBe(1);
    expect([...out.data]).toEqual([10, 20, 30, 56, 229, 72, 77, 255, 0, 0, 0, 0]);
  });

  test("書き出し直しの小さな揺れは同じ画素とみなす", () => {
    const before = pixels(1, 1, [[100, 100, 100, 255]]);
    const after = pixels(1, 1, [[106, 94, 100, 251]]);
    expect(diffPixels(before, after, pixels(1, 1, [[0, 0, 0, 0]]))).toBe(0);
    expect(diffPixels(before, pixels(1, 1, [[109, 100, 100, 255]]), pixels(1, 1, [[0, 0, 0, 0]]))).toBe(1);
  });

  test("透明な画素の色は比べない。片方だけ透明なら変わった画素", () => {
    const before = pixels(2, 1, [[255, 0, 0, 0], [0, 0, 0, 0]]);
    const after = pixels(2, 1, [[0, 0, 255, 0], [0, 0, 0, 255]]);
    expect(diffPixels(before, after, pixels(2, 1, [[0, 0, 0, 0], [0, 0, 0, 0]]))).toBe(1);
  });

  test("透明に近い画素は見えた分だけ比べ、不透明度にも許容差を効かせる", () => {
    const empty = () => pixels(3, 1, [[0, 0, 0, 0], [0, 0, 0, 0], [0, 0, 0, 0]]);
    const before = pixels(3, 1, [[0, 0, 0, 0], [0, 0, 0, 0], [0, 0, 0, 0]]);
    expect(diffPixels(before, pixels(3, 1, [[0, 0, 0, 1], [0, 0, 0, 8], [255, 0, 0, 8]]), empty())).toBe(0);
    expect(diffPixels(before, pixels(3, 1, [[0, 0, 0, 9], [0, 0, 0, 0], [255, 0, 0, 9]]), empty())).toBe(2);
  });

  test("出力は変更後の配列へ上書きしてよい", () => {
    const before = pixels(2, 1, [[0, 0, 0, 255], [0, 0, 0, 255]]);
    const after = pixels(2, 1, [[0, 0, 0, 255], [200, 0, 0, 255]]);
    expect(diffPixels(before, after, after)).toBe(1);
    expect([...after.data]).toEqual([0, 0, 0, 56, 229, 72, 77, 255]);
  });

  test("大きさのそろわない配列は断る", () => {
    expect(() => diffPixels(pixels(1, 1, [[0, 0, 0, 0]]), pixels(2, 1, [[0, 0, 0, 0], [0, 0, 0, 0]]),
      pixels(1, 1, [[0, 0, 0, 0]]))).toThrow(RangeError);
  });
});

test("changedRatio", () => {
  expect(changedRatio(0, 100)).toBe("0%");
  expect(changedRatio(1, 100_000)).toBe("0.1%未満");
  expect(changedRatio(1, 3)).toBe("33.3%");
  expect(changedRatio(1, 2)).toBe("50%");
  expect(changedRatio(23, 80)).toBe("28.8%");
  expect(changedRatio(1, 1000)).toBe("0.1%");
  expect(changedRatio(1, 2000)).toBe("0.1%未満");
  expect(changedRatio(5, 0)).toBe("0%");
});
