/**
 * ACE Playbook の重複統合で「残す側」を確定する純粋ロジック。
 *
 * 規則（/ace-refine R3-c 手順 1）:
 * - 総参照数（git 参照 + 相互参照。集計は ace-reuse-report.ts の computeReuseStats）が多い側を残す
 * - 同数なら古い ID（ACE- の各段を左から整数比較、先頭段の i は外し、段不足を古いとみなす）
 * - 数値段まで同値（例: ACE-425-1 と ACE-i425-1）のときは ASCII / コードポイント順で一意に決め、
 *   引数の並び順で結果が変わらないようにする
 * - live に無い ID（存在しない・archive 済み）は残す側を出さず非 0 で止める
 */
import * as fs from "node:fs";
import * as path from "node:path";
import {
  blankCodeRegions,
  blankHtmlBlockComments,
  entryHeadingSource,
} from "./check-category-size";
import { discoverArchiveFiles } from "./check-archive-links";
import { knowledgeInputExists, type KnowledgeReadBoundary } from "./knowledge-read-boundary";
import type { ReuseStats } from "./ace-reuse-report";

const EXIT_OK = 0;
const EXIT_RUNTIME_ERROR = 1;

export type MergeSideCounts = Readonly<{
  readonly id: string;
  readonly gitRefCount: number;
  readonly crossRefCount: number;
}>;

export type MergeKeepDecision = Readonly<{
  readonly keepId: string;
  readonly dropId: string;
  readonly tied: boolean;
  readonly left: MergeSideCounts;
  readonly right: MergeSideCounts;
}>;

/**
 * 古い ID ほど小さい。`ACE-` の各段を整数として左から比べる。
 * 先頭段の `i` は Issue 由来の印なので外す。段が足りない側を古いとみなす。
 * 数値でない段は最も新しい側へ倒す（同数のときに新しい ID を残さない）。
 * 異なる ID で数値段まで同値（例: `ACE-425-1` と `ACE-i425-1`）の場合は、
 * 引数順に依存しないようコードポイント順で決定的に順序づける。
 */
export function compareAceIdAge(leftId: string, rightId: string): number {
  const key = (id: string): number[] => {
    const body = id.startsWith("ACE-") ? id.slice("ACE-".length) : id;
    return body.split("-").map((part, index) => {
      const digits = index === 0 ? part.replace(/^i/u, "") : part;
      if (!/^\d+$/u.test(digits)) return Number.MAX_SAFE_INTEGER;
      return Number.parseInt(digits, 10);
    });
  };
  const left = key(leftId);
  const right = key(rightId);
  const length = Math.max(left.length, right.length);
  for (let index = 0; index < length; index += 1) {
    const leftPart = left[index] ?? -1;
    const rightPart = right[index] ?? -1;
    if (leftPart !== rightPart) return leftPart - rightPart;
  }
  if (leftId === rightId) return 0;
  return leftId < rightId ? -1 : 1;
}

/** 総参照（git + 相互）の多い側を残す。同数なら古い ID（可換・順序非依存）。 */
export function decideMergeKeepSide(left: MergeSideCounts, right: MergeSideCounts): MergeKeepDecision {
  const leftTotal = left.gitRefCount + left.crossRefCount;
  const rightTotal = right.gitRefCount + right.crossRefCount;
  const tied = leftTotal === rightTotal;
  const keepRight = rightTotal > leftTotal || (tied && compareAceIdAge(right.id, left.id) < 0);
  return {
    keepId: keepRight ? right.id : left.id,
    dropId: keepRight ? left.id : right.id,
    tied,
    left,
    right,
  };
}

export function formatMergePairReport(decision: MergeKeepDecision): string {
  const tie = decision.tied
    ? "- 同数: はい（総参照数が同数のため古い ID を残す）"
    : "- 同数: いいえ";
  const rows = [decision.left, decision.right].map((side) => {
    const total = side.gitRefCount + side.crossRefCount;
    return `| ${side.id} | ${side.gitRefCount} | ${side.crossRefCount} | ${total} |`;
  });
  return [
    "# 統合で残す側",
    `- 残す側: ${decision.keepId}`,
    `- 統合される側: ${decision.dropId}`,
    tie,
    "",
    "| ID | git参照 | 相互参照 | 総参照 |",
    "| --- | --- | --- | --- |",
    ...rows,
    "",
  ].join("\n");
}

/**
 * `playbook/archive/` に加え、旧来の退避先 `playbook/_archive/` の Markdown も集める
 * （--merge-pair の「archive 済み / 存在しない」の理由判定用）。
 */
export function discoverAllArchiveFiles(playbookPath: string, reader: KnowledgeReadBoundary): string[] {
  const files = [...discoverArchiveFiles(playbookPath, reader)];
  const legacyDir = path.join(path.dirname(playbookPath), "playbook", "_archive");
  if (!knowledgeInputExists(legacyDir)) return files;
  reader.directory(legacyDir);
  for (const entry of fs.readdirSync(legacyDir)) {
    if (!entry.endsWith(".md")) continue;
    const file = path.join(legacyDir, entry);
    reader.authorize(file);
    files.push(file);
  }
  return files.sort();
}

/**
 * archive 見出しの ID。フェンスと HTML コメントは空白化してから見る。
 * グローバル正規表現は使わない（lastIndex を持ち越さない）。
 */
export function collectArchiveHeadingIds(contents: readonly string[]): Set<string> {
  const ids = new Set<string>();
  const heading = new RegExp(entryHeadingSource("capture-id"), "u");
  for (const content of contents) {
    const blanked = blankHtmlBlockComments(blankCodeRegions(content).text);
    for (const line of blanked.split("\n")) {
      const match = heading.exec(line);
      const id = match?.[1];
      if (id !== undefined) ids.add(id);
    }
  }
  return ids;
}

export function explainMergePairNotLive(
  leftId: string,
  rightId: string,
  liveIds: ReadonlySet<string>,
  archiveIds: ReadonlySet<string>,
): string | null {
  const lines: string[] = [];
  for (const id of [leftId, rightId]) {
    if (liveIds.has(id)) continue;
    const where = archiveIds.has(id) ? "archive 済み" : "存在しない";
    lines.push(`${id} は live に無い（${where}）。残す側は出さない`);
  }
  return lines.length === 0 ? null : lines.join("\n");
}

export function buildMergePairReport(input: {
  readonly leftId: string;
  readonly rightId: string;
  readonly stats: ReadonlyMap<string, ReuseStats>;
}): { readonly code: number; readonly stdout: string; readonly stderr: string } {
  const left = input.stats.get(input.leftId);
  const right = input.stats.get(input.rightId);
  if (left === undefined || right === undefined) {
    const missing = [input.leftId, input.rightId].filter((id) => !input.stats.has(id));
    return {
      code: EXIT_RUNTIME_ERROR,
      stdout: "",
      stderr: missing.map((id) => `${id} の参照数を確定できません。残す側は出さない`).join("\n"),
    };
  }
  const decision = decideMergeKeepSide(
    { id: input.leftId, gitRefCount: left.gitRefCount, crossRefCount: left.crossRefCount },
    { id: input.rightId, gitRefCount: right.gitRefCount, crossRefCount: right.crossRefCount },
  );
  return { code: EXIT_OK, stdout: formatMergePairReport(decision), stderr: "" };
}
