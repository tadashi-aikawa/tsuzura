/*
 * parliament(`packages/web/src/footnote-side.ts`)から写した。埋め込み画像の版は
 * TSUZURAでは扱わないので、脚注が名乗る版のキーだけを残す。
 */
import type { ComputedRef, InjectionKey } from "vue";
import type { DiffSide } from "./markdown-diff";

/** 入れ子のコンテナ・表・行内の印を通って、脚注が名乗る版を保つ。 */
export const footnoteSideKey: InjectionKey<ComputedRef<DiffSide>> = Symbol("footnote-side");
