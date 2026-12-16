<script setup lang="ts">
import { graphEdgeLane, graphEdgeOnTrunk, type GraphLaneRow } from "./commit-graph";
import { computed } from "vue";

type Edge = GraphLaneRow["edges"][number];
const props = defineProps<{
  row: GraphLaneRow; above?: GraphLaneRow["edges"]; worktree?: boolean; continuation?: boolean;
  /** この行のコミットがリモートに無い。丸を中抜きにする。追跡先の有無では分けない。未コミット変更の点線の丸には効かない */
  unpushed?: boolean;
  /** 左端のレーンが幹(既定ブランチ、無ければdevelop)。幹は灰色のまま、枝にだけ色を配る */
  trunk?: boolean;
  /** 幹に載るコミット。親の丸が幹に載るマージの線を幹の色にする */
  trunkCommits?: ReadonlySet<string>;
  /** この行の下に「さらに履歴を読む」の行が挟まる。線はそこを縦にまっすぐ通る */
  splitBelow?: boolean;
  /** 履歴を絞り込み中。隣の行がつながらないので線を描かず、丸だけを元のレーンに置く */
  dotOnly?: boolean;
  /**
   * ブランチ・コミットを指している間だけ渡す、線ごとの濃く残すかの印(`row.edges` / `above` と同じ並び)。
   * 渡されていなければ何も薄くしない。`faded` はこの行の丸を薄くする
   */
  lit?: boolean[]; aboveLit?: boolean[]; faded?: boolean;
}>();
const x = (lane: number) => 13 + lane * 15;
// 枝の色は4色を順に配る。幹が無い履歴の左端は4色目にし、隣の1本目と同じ色にしない
const tint = (lane: number) => (props.trunk && lane === 0 ? "trunk" : `tint-${"abcd"[(lane + 3) % 4]}`);
// 幹の色はレーンではなく行で決める。developのレーンは幹から外れたあと別の枝が使う。
// 幹の線そのもの(`trunk`)は太く描き、遠目でも幹を見分けられるようにする
const NO_TRUNK: ReadonlySet<string> = new Set();
const litSet = (edges: readonly Edge[] | undefined, flags: boolean[] | undefined) =>
  flags && new Set(edges?.filter((_, i) => flags[i]));
const lit = computed(() => litSet(props.row.edges, props.lit));
const aboveLitSet = computed(() => litSet(props.above, props.aboveLit));
const edgeTint = (edge: Edge, shown = lit.value) => [
  graphEdgeOnTrunk(edge, props.trunkCommits ?? NO_TRUNK) ? "trunk" : tint(graphEdgeLane(edge)),
  { thick: edge.trunk, dim: shown && !shown.has(edge) },
];
const rowTint = computed(() => (props.row.trunk ? "trunk" : tint(props.row.lane)));
// 段階を「点線の中抜き(未コミット) → 実線の中抜き(未push) → 塗り(リモートにある)」と、確かになるほど詰める。
// 未pushと判じた行だけを中抜きにし、判じない行は塗りのままにする。証拠の無い行を未pushの見た目にしない。
// 未コミット変更の点線の丸は塗らない。塗ると点線の隙間が埋まって点線が読めない
const filled = computed(() => !props.worktree && !props.unpushed);
// 右端の印は未pushの行だけ中抜きの三角にし、列から丸が切れても未pushと分かるようにする
const pending = computed(() => !props.worktree && props.unpushed);
const middle = (edge: GraphLaneRow["edges"][number]) => x((edge.from + edge.to) / 2);
// 行の境目を通る位置。マージの取り込みの線は行き先のレーンを縦に通る
const seamX = (edge: Edge) => (edge.mergeIn ? x(edge.to) : middle(edge));
// マージの取り込みの線は、丸の横から水平に入れ、角を曲がって行き先のレーンを下る。
// 分岐の線はS字で下から着地するので、形の違いで取り込みと分岐を見分ける
const CORNER = 4;
// 丸の縁(半径4と線幅の半分)。矢じりの先をここに当てる
const RIM = 4.8;
const side = (edge: Edge) => Math.sign(edge.to - edge.from);
const mergeInPath = (edge: Edge) => {
  const a = x(edge.from), b = x(edge.to), s = side(edge);
  return `M${a + s * RIM} 14H${b - s * CORNER}Q${b} 14 ${b} ${14 + CORNER}V42`;
};
// 横線が別のレーンを横切る所で、縦の線に背景色の切れ目を入れる。交点を接続と見誤らせない
const gapPath = (edge: Edge) => {
  const a = x(edge.from), b = x(edge.to), s = side(edge);
  return `M${a + s * (RIM + 2)} 14H${b - s * (CORNER + 2)}`;
};
// 丸を指す矢じり。取り込んだ側がどの丸かを、線の形を読む前に示す
const headPath = (edge: Edge) => {
  const a = x(edge.from), s = side(edge), base = a + s * (RIM + 5);
  return `M${a + s * RIM} 14L${base} 10.8L${base} 17.2Z`;
};
// 行の中央から次の行の中央への線は、縦の接線で出て縦の接線で入るS字の3次ベジエ曲線にする。
// 上下の行はどちらも曲線全体を描き、SVGの外へ出た分を切る。境目で向きと点線の位相がそろう
const outPath = (edge: Edge) => {
  const a = x(edge.from), b = x(edge.to);
  if (edge.mergeIn && a !== b) return mergeInPath(edge);
  if (!props.splitBelow) return `M${a} 14C${a} 28 ${b} 28 ${b} 42`;
  // 下に縦の線が挟まるときは、行の下端で縦に戻す
  const m = middle(edge);
  return `M${a} 14C${a} 21 ${m} 21 ${m} 28`;
};
const inPath = (edge: Edge) => {
  const a = x(edge.from), b = x(edge.to);
  if (edge.mergeIn) return `M${b} -14V14`;
  return `M${a} -14C${a} 0 ${b} 0 ${b} 14`;
};
const plainEdges = computed(() => props.row.edges.filter((e) => !e.mergeIn || e.from === e.to));
// octopusマージで同じ向きの横線が重なっても角が見えるよう、遠い線から描く
const mergeEdges = computed(() =>
  props.row.edges
    .filter((e) => e.mergeIn && e.from !== e.to)
    .sort((p, q) => Math.abs(q.to - q.from) - Math.abs(p.to - p.from)),
);
const DASH = "2 2";
// 縦の線が挟まるときの点線の位相。上の半行は行の中央から位相0で始め、
// 挟まる行は、上の半行の曲線の長さの分だけ進めた位相で始める。線と隙間の長さは変えない
const splitPhase = (edge: Edge) => {
  const a = x(edge.from), m = middle(edge);
  let length = 0;
  let px = a, py = 14;
  for (let i = 1; i <= 16; i++) {
    const t = i / 16, u = 1 - t;
    // outPath の制御点 (a,14) (a,21) (m,21) (m,28) と同じ曲線
    const qx = u * u * u * a + 3 * u * u * t * a + 3 * u * t * t * m + t * t * t * m;
    const qy = u * u * u * 14 + 3 * u * u * t * 21 + 3 * u * t * t * 21 + t * t * t * 28;
    length += Math.hypot(qx - px, qy - py);
    px = qx; py = qy;
  }
  return length % 4;
};
// 図形の右端に、その図形の線幅1.6pxの半分を足す
const HALF = 0.8;
// 行の境目で切った線の右端。曲線は境目を斜めに横切るので、線幅を水平に切った長さの半分だけ張り出す。
// マージの取り込みの線は、境目を縦に通る
const seam = (e: Edge, vertical: boolean | undefined) =>
  seamX(e) + HALF * (vertical || e.mergeIn ? 1 : Math.hypot(1, (x(e.to) - x(e.from)) / 14));
const rightEdge = computed(() => {
  let end = props.continuation ? 0 : x(props.row.lane) + (props.worktree ? 5 : 4) + HALF;
  if (props.dotOnly) return end;
  for (const e of props.above ?? []) end = Math.max(end, seam(e, false), x(e.to) + HALF);
  for (const e of props.row.edges) {
    end = Math.max(end, seam(e, props.continuation || props.splitBelow),
      props.continuation ? 0 : x(e.from) + HALF);
  }
  return end;
});
</script>

<template>
  <span class="lane-cell" :class="[rowTint, { pending: !continuation && pending }]" :style="{ '--row-end': rightEdge + 'px' }" aria-hidden="true">
    <svg v-if="continuation" height="24" class="lanes">
      <line v-for="edge in row.edges" :key="edge.from+'-'+edge.to" :stroke-dasharray="edge.dashed ? DASH : undefined"
        :stroke-dashoffset="edge.dashed ? splitPhase(edge) : undefined"
        :class="edgeTint(edge)" :x1="seamX(edge)" y1="0" :x2="seamX(edge)" y2="24" />
    </svg>
    <svg v-else height="28" class="lanes">
      <template v-if="!dotOnly">
      <path v-for="edge in above" :key="'in'+edge.from+'-'+edge.to" :stroke-dasharray="edge.dashed ? DASH : undefined"
        :class="edgeTint(edge, aboveLitSet)" :d="inPath(edge)" />
      <path v-for="edge in plainEdges" :key="'out'+edge.from+'-'+edge.to" :stroke-dasharray="edge.dashed ? DASH : undefined"
        :class="edgeTint(edge)" :d="outPath(edge)" />
      <!-- 切れ目はほかの線の上、取り込みの線の下に敷く -->
      <path v-for="edge in mergeEdges" :key="'gap'+edge.from+'-'+edge.to" class="gap" :d="gapPath(edge)" />
      <template v-for="edge in mergeEdges" :key="'merge'+edge.from+'-'+edge.to">
        <path :class="edgeTint(edge)" :d="outPath(edge)" />
        <path class="head" :class="edgeTint(edge)" :d="headPath(edge)" />
      </template>
      </template>
      <circle :class="{ filled, dim: faded, thick: row.trunk && pending }" :cx="x(row.lane)" cy="14" :r="worktree ? 5 : 4" :stroke-dasharray="worktree ? '2 2' : undefined" />
      <!-- 丸を押すとそこから上へ辿れる行を残す。半径4の丸は押しにくいので、見えない広い当たりを重ねる -->
      <circle v-if="!worktree" class="hit" :cx="x(row.lane)" cy="14" r="9" />
    </svg>
  </span>
</template>

<style scoped>
.lane-cell {
  --lane-overflow: clamp(0px, round(up, var(--row-end) - var(--visible-lanes), 9px), 9px);
  --lane-clip-edge: calc(100% - var(--lane-overflow));
  position: relative; grid-column: 5;
}
/* 色は線を追うための枝の識別。リモートにあるかは色ではなく丸の塗りで言う */
.trunk { --tint: var(--lane-stroke, var(--fg-mid)); }
.tint-a { --tint: var(--lane-a); }
.tint-b { --tint: var(--lane-b); }
.tint-c { --tint: var(--lane-c); }
.tint-d { --tint: var(--lane-d); }
.lanes { display: block; width: 100%; overflow: hidden; stroke-width: 1.6; }
.lanes :is(path, line, circle) { stroke: var(--tint); }
/* 幹の線。色は灰色のまま、太さで遠目にも幹と分かるようにする。
   幹の上の未pushの中抜きの丸は縁を線とそろえ、輪が線より細く見えないようにする */
.lanes :is(path, line, circle).thick { stroke-width: 2.2; }
/* 指したブランチ・コミットに関わらない線と丸。切れ目(gap)は背景なので薄くしない */
.lanes .dim { opacity: .2; }
.lanes circle.hit { fill: transparent; stroke: none; pointer-events: all; }
path { fill: none; }
/* 切れ目は行の背景と同じ色。ホバー・選択中の行では --lane-background が変わる */
.lanes path.gap { stroke: var(--lane-background, var(--bg)); stroke-width: 4.4; }
.lanes path.head { fill: var(--tint); stroke: none; }
circle { fill: var(--lane-background, var(--bg)); }
/* リモートにあるコミット(と未pushと判じない行)の丸は、枝の色で塗る。未pushと未コミット変更は中抜きのまま */
circle.filled { fill: var(--tint); }
/* 列幅はドラッグ中もCSSで変わる。線か丸が列からはみ出す行だけ右端に印を出す。 */
.lanes {
  clip-path: polygon(
    0 0, 100% 0, 100% calc(50% - 7px), var(--lane-clip-edge) calc(50% - 7px),
    var(--lane-clip-edge) calc(50% + 7px), 100% calc(50% + 7px), 100% 100%, 0 100%
  );
}
.lane-cell::after {
  content: "›"; position: absolute; right: 0; top: calc(50% - 7px); height: 14px; overflow: hidden;
  width: var(--lane-overflow);
  text-align: center; font: 600 15px/14px system-ui;
}
/* 丸が列の右端で切れてもリモートに無いと分かるよう、未pushの行は印を中抜きの三角にし、枝の色にする */
.lane-cell.pending::after { content: "▹"; color: var(--tint); }
</style>
