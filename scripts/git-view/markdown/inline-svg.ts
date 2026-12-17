import { sizeOf } from "./mermaid";

// TSUZURA: 読み込み前に高さを確保し、Gや目次で移った位置がずれるのを防ぐ。
// 本文の属性を直接CSSに入れず、パーセントの幅だけを数値から組み立てる。
type ImageSize = { width?: number; height?: number; style?: { width: string; height?: string } };

function lengthInPixels(value: string | undefined, em: number): number | undefined {
  const match = value?.trim().match(/^(\d*\.?\d+)(px|em)?$/i);
  if (!match) return;
  const pixels = Number(match[1]) * (match[2]?.toLowerCase() === "em" ? em : 1);
  return Number.isFinite(pixels) ? pixels : undefined;
}

export function inlineSvgSize(attributes: ReadonlyMap<string, string>, fontSize: number): ImageSize {
  const em = lengthInPixels(attributes.get("font-size"), fontSize) ?? fontSize;
  const width = lengthInPixels(attributes.get("width"), em);
  const height = lengthInPixels(attributes.get("height"), em);
  if (width !== undefined && height !== undefined) return { width, height };

  const values = attributes.get("viewBox")?.trim().split(/[\s,]+/);
  const box = sizeOf(values?.[2], values?.[3]);
  const percent = attributes.get("width")?.trim().match(/^(\d*\.?\d+)%$/);
  if (percent) {
    // 幅が列に従っても、高さが指定された図はその高さを保つ。
    if (height !== undefined) return { style: { width: percent[0], height: `${height}px` } };
    return { ...box, style: { width: percent[0] } };
  }
  if (!box) return { width, height };
  if (width !== undefined) return { width, height: width * box.height / box.width };
  if (height !== undefined) return { width: height * box.width / box.height, height };
  return box;
}
