/**
 * ACE Playbook の長期無活動 Helpful >= 1 休眠在庫候補の算出とレポート整形（ADR-098）。
 *
 * 既存の `Helpful === 0` stale 枠（ACE_REUSE_STALE_DAYS、既定 30 日）とは別枠で、
 * `Status === "active"`・`1 <= Helpful < ACE_PROMOTE_HELPFUL_MIN`（既定 1〜4）・有効な `Date` を持ち、
 * 最終活動日（Date・非キュレーション git 参照・Changelog の Helpful +1 の最新）から
 * `ACE_HELPFUL_STALE_DAYS`（既定 90 日）以上経過したエントリを列挙する。
 *
 * 判定不能な入力（Date 欠損/不正・Helpful パース不能・stats 欠落・git 参照日の解釈不能）と
 * 未反映 domain エントリは安全側（候補にしない）へ倒す。統合先と live 参照ありの除外は
 * ace-refine-report.ts 側で Helpful === 0 枠と同一の分割器を適用し、別枠で理由表示する。
 */
import { isDomainAutoArchiveSafe } from "./ace-domain";
import { type LiveReferenceSource } from "./ace-live-references";
import {
  computeLastActivityDate,
  parseIsoDateUtc,
  STATUS_ACTIVE,
  strictDaysBetween,
  type PlaybookEntry,
  type ReuseStats,
} from "./ace-reuse-report";

export type DormantStockCandidate = Readonly<{
  readonly entry: PlaybookEntry;
  /** Date・非キュレーション git 参照・Changelog Helpful +1 のうち最新の日付（YYYY-MM-DD） */
  readonly lastActivityDate: string;
}>;

export type DormantMergeExclusion = Readonly<{
  readonly entry: PlaybookEntry;
  readonly mergeSources: readonly string[];
  readonly lastActivityDate: string;
}>;

export type DormantLiveExclusion = Readonly<{
  readonly entry: PlaybookEntry;
  readonly sources: readonly LiveReferenceSource[];
  readonly lastActivityDate: string;
}>;

/**
 * 休眠在庫候補（統合先・live 参照の除外前）を算出する。
 * - `Status === "active"` のみ対象
 * - `helpfulParsed === true` かつ `1 <= helpful < promoteMin`（Helpful === 0 は既存 stale 枠、promoteMin 以上は昇格枠）
 * - `Date` が実在する YYYY-MM-DD であること（欠損・不正は安全側で除外）
 * - 未反映 domain エントリは既存 stale 枠と同じ規則で保全（除外）
 * - 最終活動日（Date / 非キュレーション git 参照日 / Changelog Helpful +1 日の最新）から helpfulStaleDays 以上経過
 */
export function findDormantStockCandidates(
  entries: readonly PlaybookEntry[],
  stats: ReadonlyMap<string, ReuseStats>,
  changelogHelpfulDates: ReadonlyMap<string, string>,
  now: Date,
  helpfulStaleDays: number,
  promoteMin: number,
  rawEntries: ReadonlyMap<string, string> = new Map(),
): DormantStockCandidate[] {
  const results: DormantStockCandidate[] = [];
  for (const entry of entries) {
    if (entry.status !== STATUS_ACTIVE) {
      continue;
    }
    if (!entry.helpfulParsed || entry.helpful < 1 || entry.helpful >= promoteMin) {
      continue;
    }
    if (parseIsoDateUtc(entry.date) === null) {
      continue;
    }
    const stat = stats.get(entry.id);
    if (!stat) {
      continue;
    }
    if (stat.gitRefCount > 0 && parseIsoDateUtc(stat.lastGitRefDate) === null) {
      continue;
    }
    if (!isDomainAutoArchiveSafe(rawEntries.get(entry.id) ?? "", entry.category)) {
      continue;
    }
    const rawChangelogDate = changelogHelpfulDates.get(entry.id) ?? null;
    if (rawChangelogDate !== null && parseIsoDateUtc(rawChangelogDate) === null) {
      continue;
    }
    const lastActivityDate = computeLastActivityDate(
      entry.date,
      stat.lastGitRefDate,
      rawChangelogDate,
    );
    if (lastActivityDate === null) {
      continue;
    }
    const inactiveDays = strictDaysBetween(lastActivityDate, now);
    if (inactiveDays === null || inactiveDays < helpfulStaleDays) {
      continue;
    }
    results.push({ entry, lastActivityDate });
  }
  return results;
}

export type DormantStockSectionInput = Readonly<{
  readonly candidates: readonly DormantStockCandidate[];
  readonly mergeTargetExclusions: readonly DormantMergeExclusion[];
  readonly liveReferenceExclusions: readonly DormantLiveExclusion[];
  readonly helpfulStaleDays: number;
  readonly promoteMin: number;
  readonly formatLiveSources: (sources: readonly LiveReferenceSource[]) => string;
}>;

/** dry-run レポートの休眠在庫候補セクション（統合先・live 参照の除外枠を含む）を整形する。 */
export function formatDormantStockSection(input: DormantStockSectionInput): string[] {
  const lines: string[] = [];
  lines.push(
    `## 休眠在庫アーカイブ候補（1 <= Helpful < ${input.promoteMin} かつ ${input.helpfulStaleDays} 日以上無活動、${input.candidates.length} 件）`,
  );
  lines.push("");
  lines.push(
    `> 最終活動日（Date・非キュレーション git 参照・Changelog の Helpful +1 の最新）から ${input.helpfulStaleDays} 日以上無活動のエントリです（Helpful >= ${input.promoteMin} の昇格枠・統合先・live 参照あり・未反映 domain は除外済み）。dry-run 審査で上位原則＋推論で導出可能になった細部（区分 A）や手続き（区分 D）の卒業基準と併せて確認し、承認分だけ \`playbook/archive/\` へ verbatim 保全してください。`,
  );
  lines.push("");
  if (input.candidates.length === 0) {
    lines.push("なし");
  } else {
    for (const { entry, lastActivityDate } of input.candidates) {
      lines.push(
        `- ${entry.id}: ${entry.title}（Category: ${entry.category ?? "不明"} / Date: ${entry.date ?? "不明"} / 最終活動日: ${lastActivityDate} / Helpful: ${entry.helpful}）`,
      );
    }
  }
  lines.push("");

  lines.push(
    `### 休眠在庫候補から除外（他エントリの統合先、${input.mergeTargetExclusions.length} 件）`,
  );
  lines.push("");
  if (input.mergeTargetExclusions.length === 0) {
    lines.push("なし");
  } else {
    for (const { entry, mergeSources, lastActivityDate } of input.mergeTargetExclusions) {
      const sources = mergeSources.length > 0 ? mergeSources.join(", ") : "不明";
      lines.push(
        `- ${entry.id}: ${entry.title}（Category: ${entry.category ?? "不明"} / Date: ${entry.date ?? "不明"} / 最終活動日: ${lastActivityDate} / Helpful: ${entry.helpful} / 統合元: ${sources}）`,
      );
    }
  }
  lines.push("");

  lines.push(
    `### 休眠在庫候補から除外（live から参照あり、${input.liveReferenceExclusions.length} 件）`,
  );
  lines.push("");
  if (input.liveReferenceExclusions.length === 0) {
    lines.push("なし");
  } else {
    for (const { entry, sources, lastActivityDate } of input.liveReferenceExclusions) {
      lines.push(
        `- ${entry.id}: ${entry.title}（Category: ${entry.category ?? "不明"} / Date: ${entry.date ?? "不明"} / 最終活動日: ${lastActivityDate} / Helpful: ${entry.helpful} / 参照元: ${input.formatLiveSources(sources)}）`,
      );
    }
  }
  lines.push("");

  return lines;
}
