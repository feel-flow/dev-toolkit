import { afterEach, describe, expect, it, vi } from "vitest";
import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import {
  collectChangelogHelpfulDates,
  computeLastActivityDate,
  computeReuseStats,
  extractChangelogHelpfulDates,
  findArchiveCandidates,
  formatReport,
  main,
  parseGitLog,
  parseIsoDateUtc,
  parsePlaybookEntries,
  type ReuseStats,
} from "./ace-reuse-report";
import { scanChangelog } from "./changelog-layout";

const RS = "\x1e";
const FS = "\x1f";

const PLAYBOOK_FIXTURE = `
# ACE Playbook

<!-- 追記例:
### ACE-001: コメント内の偽エントリ
-->

<a id="ace-005"></a>

### ACE-005: 異なる AI モデルは異なるカテゴリの問題を検出

| フィールド | 値         |
| ---------- | ---------- |
| Category   | process    |
| Date       | 2026-03-15 |
| Helpful    | 7          |
| Status     | active     |

本文。

<a id="ace-449-1"></a>

### ACE-449-1: set -e 関数末尾の &&-list

| フィールド | 値         |
| ---------- | ---------- |
| Category   | tooling    |
| Date       | 2026-07-02 |
| Helpful    | 0          |
| Status     | active     |

[ACE-005](#ace-005) を参照する本文。

<a id="ace-i425-1"></a>

### ACE-i425-1: Issue 由来のエントリ

| フィールド | 値         |
| ---------- | ---------- |
| Category   | process    |
| Date       | 2026-02-01 |
| Helpful    | 1          |
| Status     | active     |

本文。

<a id="ace-100"></a>

### ACE-100: 廃止済みエントリ

| フィールド | 値         |
| ---------- | ---------- |
| Category   | process    |
| Date       | 2026-01-01 |
| Helpful    | 2          |
| Status     | deprecated |

本文。
`;

function gitLogFixture(): string {
  // 新しい順（git log と同じ）
  return [
    `${RS}2026-07-01${FS}fix: ACE-005 の教訓を適用${FS}本文で ACE-005 に再度言及`,
    `${RS}2026-06-20${FS}knowledge: ACE-449-1 追加（キュレーション）${FS}ACE-449-1 と ACE-005 を含むが除外されるべき`,
    `${RS}2026-04-01${FS}feat: 通常コミット${FS}ACE-005 参照と ACE-i425-1 参照`,
    `${RS}2026-03-01${FS}docs: 無関係${FS}ACE-XXX プレースホルダは数えない`,
  ].join("\n");
}

function statsFor(content: string, log: string): Map<string, ReuseStats> {
  const entries = parsePlaybookEntries(content, () => {});
  return computeReuseStats(entries, parseGitLog(log).commits, content);
}

afterEach(() => {
  vi.restoreAllMocks();
});

describe("parsePlaybookEntries", () => {
  it("実エントリのみ抽出し、HTMLコメント内の偽エントリを除外する（ACE-i 系 ID 含む）", () => {
    const entries = parsePlaybookEntries(PLAYBOOK_FIXTURE, () => {});
    expect(entries.map((e) => e.id)).toEqual(["ACE-005", "ACE-449-1", "ACE-i425-1", "ACE-100"]);
  });

  it("Date / Helpful / Status をテーブルから読み取る", () => {
    const entries = parsePlaybookEntries(PLAYBOOK_FIXTURE, () => {});
    const ace005 = entries.find((e) => e.id === "ACE-005");
    expect(ace005).toMatchObject({ date: "2026-03-15", helpful: 7, status: "active" });
  });

  it("Helpful が数値でない場合は警告して 0 に落とす（黙殺しない）", () => {
    const warnings: string[] = [];
    const broken = PLAYBOOK_FIXTURE.replace("| Helpful    | 7          |", "| Helpful    | 7 (要確認) |");
    const entries = parsePlaybookEntries(broken, (m) => warnings.push(m));
    expect(entries.find((e) => e.id === "ACE-005")?.helpful).toBe(0);
    expect(warnings.some((w) => w.includes("ACE-005") && w.includes("Helpful"))).toBe(true);
  });

  it("Status 欠落は警告して unknown に落とす", () => {
    const warnings: string[] = [];
    const broken = PLAYBOOK_FIXTURE.replace("| Status     | deprecated |", "");
    const entries = parsePlaybookEntries(broken, (m) => warnings.push(m));
    expect(entries.find((e) => e.id === "ACE-100")?.status).toBe("unknown");
    expect(warnings.some((w) => w.includes("ACE-100") && w.includes("Status"))).toBe(true);
  });

  it("コンパクト正準フォーマット（1.62.0）を警告なしでパースする", () => {
    // 相乗りセル `| Helpful | 3 | Harmful | 1 |` から Helpful=3 が読めること。
    // Helpful/Date/Status が行頭に無い形式（例: `H:3 | #24`）はこの互換を満たさないため、
    // /ace-refine の stale 判定・カウンター運用が silent に壊れる — 本ケースはその境界を固定する。
    const compact = `
<a id="ace-24-1"></a>

### ACE-24-1: コンパクト形式のエントリ

| Category | coding | Origin | PR #24 |
| Date | 2026-07-01 |
| Helpful | 3 | Harmful | 1 |
| Status | active |

本文 2〜4 文。

---
`;
    const warnings: string[] = [];
    const entries = parsePlaybookEntries(compact, (m) => warnings.push(m));
    expect(entries).toHaveLength(1);
    expect(entries[0]).toMatchObject({
      id: "ACE-24-1",
      date: "2026-07-01",
      helpful: 3,
      status: "active",
    });
    expect(warnings).toEqual([]);
  });

  it("旧テーブル形式とコンパクト形式の混在をどちらも読める", () => {
    const mixed = `${PLAYBOOK_FIXTURE}
<a id="ace-24-1"></a>

### ACE-24-1: コンパクト形式のエントリ

| Category | coding | Origin | PR #24 |
| Date | 2026-07-01 |
| Helpful | 3 | Harmful | 1 |
| Status | active |

本文。

---
`;
    const entries = parsePlaybookEntries(mixed, () => {});
    expect(entries.map((e) => e.id)).toEqual([
      "ACE-005",
      "ACE-449-1",
      "ACE-i425-1",
      "ACE-100",
      "ACE-24-1",
    ]);
    expect(entries.find((e) => e.id === "ACE-005")?.helpful).toBe(7);
    expect(entries.find((e) => e.id === "ACE-24-1")?.helpful).toBe(3);
  });
});

describe("parseGitLog", () => {
  it("レコード区切り・フィールド区切りで日時/件名/本文に分解する", () => {
    const result = parseGitLog(gitLogFixture());
    expect(result.commits).toHaveLength(4);
    expect(result.malformedCount).toBe(0);
    expect(result.commits[0]).toMatchObject({ date: "2026-07-01", subject: "fix: ACE-005 の教訓を適用" });
  });

  it("date を持たない壊れたレコードは除外して malformedCount で報告する", () => {
    const result = parseGitLog(`${RS}not-a-date${FS}subject${FS}body\n${gitLogFixture()}`);
    expect(result.commits).toHaveLength(4);
    expect(result.malformedCount).toBe(1);
  });
});

describe("computeReuseStats", () => {
  const stats = statsFor(PLAYBOOK_FIXTURE, gitLogFixture());

  it("knowledge: コミットを除外して git 参照を数える（コミット単位で1カウント）", () => {
    expect(stats.get("ACE-005")).toMatchObject({ gitRefCount: 2, lastGitRefDate: "2026-07-01" });
  });

  it("ACE-i 系 ID の参照も数える", () => {
    expect(stats.get("ACE-i425-1")).toMatchObject({ gitRefCount: 1, lastGitRefDate: "2026-04-01" });
  });

  it("キュレーションコミットしかないエントリの git 参照は 0（lastGitRefDate は null）", () => {
    expect(stats.get("ACE-449-1")).toMatchObject({ gitRefCount: 0, lastGitRefDate: null });
  });

  it.each(["ACE-449-2", "ACE-i425-1"])("commit type を chore 等へ置換した %s キュレーションも Categories: body 行で除外する", (id) => {
    // commitlint の type 許容リストに knowledge が無いプロジェクトでは手順5に従い
    // commit type を chore 等へ置換するが、body の Categories: 行は type に関わらず
    // 必ず書く契約になっている。subject prefix ではなくこの行を目印に除外できることを確認する。
    const log = [
      `${RS}2026-08-01${FS}chore: ${id} 追加（キュレーション）${FS}ACE-005 と ACE-449-1 と ACE-i425-1 を含むが除外されるべき\nCategories: process`,
    ].join("\n");
    const localStats = statsFor(PLAYBOOK_FIXTURE, log);
    expect(localStats.get("ACE-005")).toMatchObject({ gitRefCount: 0, lastGitRefDate: null });
    expect(localStats.get("ACE-449-1")).toMatchObject({ gitRefCount: 0, lastGitRefDate: null });
    expect(localStats.get("ACE-i425-1")).toMatchObject({ gitRefCount: 0, lastGitRefDate: null });
  });

  it.each([
    ["chore: ACE-pending-PR-900-1 保留", "Categories: testing", 0],
    [`docs(ace): #${42} ACE-pending-ISSUE-900-1 棄却`, "Categories: process", 0],
    ["chore: ACE-pending-PR-900-1 を運用で参照", "通常の実装", 1],
    ["chore: ACE-pending-PR-x-1 という文字列を修正", "Categories: testing", 1],
  ])("保留記録の識別とCategoriesが両方揃った場合だけ除外: %s", (subject, marker, expected) => {
    const log = `${RS}2026-10-23${FS}${subject}${FS}ACE-005 と重複\n${marker}`;
    expect(statsFor(PLAYBOOK_FIXTURE, log).get("ACE-005")).toMatchObject({ gitRefCount: expected });
  });

  it("Issue-scoped references without the curation marker still count as reuse", () => {
    const log = `${RS}2026-08-02${FS}chore: ACE-i425-1 の知見を運用へ適用${FS}通常の作業`;
    expect(statsFor(PLAYBOOK_FIXTURE, log).get("ACE-i425-1")).toMatchObject({ gitRefCount: 1, lastGitRefDate: "2026-08-02" });
  });

  it("ほか N 件へ畳んだ件名と Issue 番号付きの件名も Categories 行で除外する", () => {
    const issueNo = 2516;
    const folded = `${RS}2026-11-05${FS}knowledge: ACE-449-2 ほか 6 件${FS}- ACE-449-2 要約\n- ACE-005 要約\nCategories: process`;
    const prefixed = `${RS}2026-11-05${FS}chore: #${issueNo} ACE-449-2 ほか 6 件${FS}- ACE-005 要約\nCategories: process`;
    expect(statsFor(PLAYBOOK_FIXTURE, folded).get("ACE-005")).toMatchObject({ gitRefCount: 0, lastGitRefDate: null });
    expect(statsFor(PLAYBOOK_FIXTURE, prefixed).get("ACE-005")).toMatchObject({ gitRefCount: 0, lastGitRefDate: null });
  });

  it("1 件を ID だけへ短縮した件名（要約は本文の折り返した行）も除外する", () => {
    const issueNo = 2812;
    const idOnly = `${RS}2026-11-24${FS}knowledge: ACE-449-2${FS}- ACE-449-2 ACE-005 を参照した長い要約\n  の続きの行\nCategories: process`;
    const prefixed = `${RS}2026-11-24${FS}chore: #${issueNo} ACE-449-2 ほか 2 件${FS}- ACE-449-2 / ACE-449-1 / ACE-i425-1 ACE-005 を参照した要約\nCategories: process`;
    expect(statsFor(PLAYBOOK_FIXTURE, idOnly).get("ACE-005")).toMatchObject({ gitRefCount: 0, lastGitRefDate: null });
    expect(statsFor(PLAYBOOK_FIXTURE, prefixed).get("ACE-005")).toMatchObject({ gitRefCount: 0, lastGitRefDate: null });
  });

  it.each([
    `chore: #${2812} ACE-449-2`,
    `chore: ACE-449-2 (#${2812})`,
    `chore: ACE-449-2 (Refs #${2812})`,
  ])("knowledge 以外の type で ID だけに短縮した件名 %s も Categories 行で除外する", (subject) => {
    const log = `${RS}2026-11-24${FS}${subject}${FS}- ACE-449-2 ACE-005 を参照した長い要約\nCategories: process`;
    expect(statsFor(PLAYBOOK_FIXTURE, log).get("ACE-005")).toMatchObject({ gitRefCount: 0, lastGitRefDate: null });
  });

  it("Issue 番号付きの通常修正は Categories 行があっても除外しない", () => {
    const issueNo = 2516;
    const log = `${RS}2026-11-05${FS}fix: #${issueNo} 認証を直す${FS}ACE-005 の教訓を適用\nCategories: process`;
    expect(statsFor(PLAYBOOK_FIXTURE, log).get("ACE-005")).toMatchObject({ gitRefCount: 1, lastGitRefDate: "2026-11-05" });
  });

  it("Categories: 行を持つ通常コミットは subject が ACE ID 形でなければ除外しない（Issue #1147 レビュー対応）", () => {
    // Categories: という語だけを目印にすると、たまたま同名の行を含む無関係な開発コミット
    // まで再利用計測から除外してしまう。subject が `type: ACE-<番号>...`（このスキルが
    // 生成する commit だけが持つ形）でない限り、body に Categories: 行があっても
    // キュレーションコミット扱いしない。
    const log = [
      `${RS}2026-08-02${FS}fix: 認証まわりの調整${FS}ACE-005 の教訓を適用\nCategories: 無関係な行`,
    ].join("\n");
    const localStats = statsFor(PLAYBOOK_FIXTURE, log);
    expect(localStats.get("ACE-005")).toMatchObject({ gitRefCount: 1, lastGitRefDate: "2026-08-02" });
  });

  it("PLAYBOOK 内の相互参照を数える（自己参照は除外）", () => {
    expect(stats.get("ACE-005")?.crossRefCount).toBe(1);
    expect(stats.get("ACE-449-1")?.crossRefCount).toBe(0);
  });
});

describe("フェンス内の例示の除外（Issue #342）", () => {
  const FENCE = "```";

  it("フェンス内の見出しを除外し、例示のメタデータを実エントリへ流入させない", () => {
    // 実エントリ ACE-1-1 は Helpful を意図的に持たない。フェンス内の例示は Helpful 7 /
    // deprecated を持つ — フィールド抽出を空白化前のセグメントから行うと、欠けた
    // フィールドが例示の値で埋まる（レビューで実測した流入の形）。
    const content = [
      "# ACE Playbook",
      "",
      "### ACE-1-1: 例示を含む実エントリ",
      "",
      "| Category | coding | Origin | PR #1 |",
      "| Date | 2026-01-01 |",
      "| Status | active |",
      "",
      "追記例の引用:",
      "",
      `${FENCE}markdown`,
      "### ACE-9-9: 悪い例",
      "",
      "| Date | 2025-01-02 |",
      "| Helpful | 7 | Harmful | 0 |",
      "| Status | deprecated |",
      "| Category | testing |",
      FENCE,
      "",
      "---",
    ].join("\n");
    const warnings: string[] = [];
    const entries = parsePlaybookEntries(content, (m) => warnings.push(m));
    expect(entries.map((e) => e.id)).toEqual(["ACE-1-1"]);
    expect(entries[0]).toMatchObject({
      helpful: 0,
      status: "active",
      date: "2026-01-01",
      category: "coding",
    });
    expect(warnings.some((w) => w.includes("ACE-9-9") && w.includes("数えません"))).toBe(true);
    expect(warnings.some((w) => w.includes("ACE-1-1") && w.includes("Helpful"))).toBe(true);
  });

  it("警告の行番号は複数行 HTML コメントがあっても実ファイルの行を指す", () => {
    // HTML コメントの前処理を「除去」にすると、コメント内の改行ごと消えて行番号が
    // コメントの行数ぶん小さくなる（blankHtmlBlockComments の空白化で原文と一致する）。
    const lines = [
      "# ACE Playbook",
      "<!--",
      "テンプレート説明 1",
      "テンプレート説明 2",
      "-->",
      "",
      "### ACE-1-1: 実エントリ",
      "",
      "| Category | coding | Origin | PR #1 |",
      "| Date | 2026-01-01 |",
      "| Helpful | 0 | Harmful | 0 |",
      "| Status | active |",
      "",
      FENCE,
      "### ACE-9-9: 悪い例",
      FENCE,
      "",
      "---",
    ];
    const headingLineOneOrigin = lines.indexOf("### ACE-9-9: 悪い例") + 1;
    const warnings: string[] = [];
    parsePlaybookEntries(lines.join("\n"), (m) => warnings.push(m));
    expect(
      warnings.some((w) => w.includes(`ACE-9-9: ${String(headingLineOneOrigin)} 行目`)),
    ).toBe(true);
  });

  it("未閉フェンスは警告して空白化前の境界へ退化する（実在エントリを吸収しない）", () => {
    const content = [
      "# ACE Playbook",
      "",
      "### ACE-1-1: 実エントリ",
      "",
      "| Category | coding | Origin | PR #1 |",
      "| Date | 2026-01-01 |",
      "| Helpful | 0 | Harmful | 0 |",
      "| Status | active |",
      "",
      FENCE,
      "",
      "### ACE-2-2: 未閉フェンスの後ろの実エントリ",
      "",
      "| Category | coding | Origin | PR #2 |",
      "| Date | 2026-01-02 |",
      "| Helpful | 0 | Harmful | 0 |",
      "| Status | active |",
    ].join("\n");
    const warnings: string[] = [];
    const entries = parsePlaybookEntries(content, (m) => warnings.push(m));
    expect(entries.map((e) => e.id)).toEqual(["ACE-1-1", "ACE-2-2"]);
    expect(
      warnings.some(
        (w) => w.includes("コードフェンスが閉じていません") && w.includes("10 行目"),
      ),
    ).toBe(true);
  });

  it("computeReuseStats はフェンス内の見出し・ID 参照を境界にも集計にも使わない", () => {
    // 旧実装はここだけ空白化前のテキストで再分割していたため、(a) フェンス内の
    // ACE-9-9 が owner 境界として復活し、実エントリ本文の自己言及が「他エントリからの
    // 参照」として過大計上され、(b) フェンス内の ID 出現も参照として数えていた。
    const content = [
      "# ACE Playbook",
      "",
      "### ACE-1-1: 例示を含む実エントリ",
      "",
      "| Category | coding | Origin | PR #1 |",
      "| Date | 2026-01-01 |",
      "| Helpful | 0 | Harmful | 0 |",
      "| Status | active |",
      "",
      FENCE,
      "### ACE-9-9: 悪い例",
      "ACE-2-2 をフェンス内で参照（数えない）",
      FENCE,
      "",
      "ACE-1-1 自身への言及（幻の owner のセグメントへ割れると過大計上される）",
      "",
      "---",
      "",
      "### ACE-2-2: 参照される実エントリ",
      "",
      "| Category | coding | Origin | PR #2 |",
      "| Date | 2026-01-02 |",
      "| Helpful | 0 | Harmful | 0 |",
      "| Status | active |",
      "",
      "---",
    ].join("\n");
    const entries = parsePlaybookEntries(content, () => {});
    const stats = computeReuseStats(entries, [], content);
    expect(stats.get("ACE-2-2")?.crossRefCount).toBe(0);
    expect(stats.get("ACE-1-1")?.crossRefCount).toBe(0);
  });
});

describe("findArchiveCandidates", () => {
  const entries = parsePlaybookEntries(PLAYBOOK_FIXTURE, () => {});
  const stats = statsFor(PLAYBOOK_FIXTURE, gitLogFixture());
  const STALE_DAYS = 90;

  it("作成から閾値経過 + git 参照なしのアクティブエントリを候補にする", () => {
    // ACE-449-1: 2026-07-02 作成・git 参照 0 → 2026-10-01 時点（91日後）で候補
    const candidates = findArchiveCandidates(entries, stats, new Date("2026-10-01T00:00:00Z"), STALE_DAYS);
    expect(candidates.map((e) => e.id)).toContain("ACE-449-1");
  });

  it("境界値: 作成からちょうど staleDays 経過は候補になる（>= 判定）", () => {
    // ACE-449-1 は 2026-07-02 作成 → 2026-09-30 でちょうど 90 日
    const candidates = findArchiveCandidates(entries, stats, new Date("2026-09-30T00:00:00Z"), STALE_DAYS);
    expect(candidates.map((e) => e.id)).toContain("ACE-449-1");
  });

  it("境界値: 最終参照からちょうど staleDays 経過は候補になる（>= 判定）", () => {
    // ACE-005 の最終参照 2026-07-01 → 2026-09-29 でちょうど 90 日
    const candidates = findArchiveCandidates(entries, stats, new Date("2026-09-29T00:00:00Z"), STALE_DAYS);
    expect(candidates.map((e) => e.id)).toContain("ACE-005");
  });

  it("最終参照が閾値以内のエントリは候補にしない", () => {
    const recent = findArchiveCandidates(entries, stats, new Date("2026-08-01T00:00:00Z"), STALE_DAYS);
    expect(recent.map((e) => e.id)).not.toContain("ACE-005");
  });

  it("deprecated エントリは候補にしない", () => {
    const candidates = findArchiveCandidates(entries, stats, new Date("2026-10-01T00:00:00Z"), STALE_DAYS);
    expect(candidates.map((e) => e.id)).not.toContain("ACE-100");
  });

  it("作成から閾値未満の若いエントリは参照ゼロでも候補にしない", () => {
    const young = findArchiveCandidates(entries, stats, new Date("2026-07-10T00:00:00Z"), STALE_DAYS);
    expect(young.map((e) => e.id)).not.toContain("ACE-449-1");
  });

  it("参照実績があるのに日付が解釈不能なエントリは候補にしない（安全側）", () => {
    const brokenStats = new Map<string, ReuseStats>([
      ["ACE-005", { gitRefCount: 3, lastGitRefDate: "invalid-date", crossRefCount: 0 }],
    ]);
    const candidates = findArchiveCandidates(entries, brokenStats, new Date("2026-10-01T00:00:00Z"), STALE_DAYS);
    expect(candidates.map((e) => e.id)).not.toContain("ACE-005");
  });
});

describe("formatReport", () => {
  it("参照合計の降順で表を出力し、乖離 =（git参照 + 相互参照）− Helpful を含む", () => {
    const entries = parsePlaybookEntries(PLAYBOOK_FIXTURE, () => {});
    const stats = statsFor(PLAYBOOK_FIXTURE, gitLogFixture());
    const report = formatReport(entries, stats, [], new Date("2026-10-01T00:00:00Z"), 90);

    expect(report).toContain("# ACE 再利用計測レポート");
    const ace005Pos = report.indexOf("| ACE-005 |");
    const ace449Pos = report.indexOf("| ACE-449-1 |");
    expect(ace005Pos).toBeGreaterThan(-1);
    expect(ace449Pos).toBeGreaterThan(-1);
    expect(ace005Pos).toBeLessThan(ace449Pos);
    // ACE-005: git 2 + cross 1 - Helpful 7 = -4
    expect(report).toContain("| ACE-005 | 2 | 2026-07-01 | 1 | 7 | -4 | active |");
  });

  it("候補ゼロのときは「なし」と出力する", () => {
    const report = formatReport([], new Map<string, ReuseStats>(), [], new Date("2026-10-01T00:00:00Z"), 90);
    expect(report).toContain("## Archive 候補（0 件）");
    expect(report).toContain("なし");
  });
});

describe("main（CLI エントリポイント）", () => {
  it("引数なしは usage を出して exit 2", () => {
    const errSpy = vi.spyOn(console, "error").mockImplementation(() => {});
    expect(main([])).toBe(2);
    expect(errSpy.mock.calls.flat().join("\n")).toContain("Usage:");
  });

  it("存在しないファイルは exit 2", () => {
    const errSpy = vi.spyOn(console, "error").mockImplementation(() => {});
    expect(main(["/no/such/playbook.md"])).toBe(2);
    expect(errSpy.mock.calls.flat().join("\n")).toContain("見つかりません");
  });

  it("正常系: 注入した git log でレポートを stdout に出力して exit 0", () => {
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "ace-reuse-main-"));
    const playbook = path.join(tmp, "PLAYBOOK.md");
    fs.writeFileSync(playbook, PLAYBOOK_FIXTURE);
    const logSpy = vi.spyOn(console, "log").mockImplementation(() => {});
    try {
      const code = main([playbook], {
        readLog: () => parseGitLog(gitLogFixture()),
        now: () => new Date("2026-10-01T00:00:00Z"),
      });
      expect(code).toBe(0);
      const out = logSpy.mock.calls.flat().join("\n");
      expect(out).toContain("# ACE 再利用計測レポート");
      expect(out).toContain("| ACE-005 |");
    } finally {
      fs.rmSync(tmp, { recursive: true, force: true });
    }
  });

  it("readLog が失敗したら整形エラーで exit 1（生 stack trace にしない）", () => {
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "ace-reuse-err-"));
    const playbook = path.join(tmp, "PLAYBOOK.md");
    fs.writeFileSync(playbook, PLAYBOOK_FIXTURE);
    const errSpy = vi.spyOn(console, "error").mockImplementation(() => {});
    try {
      const code = main([playbook], {
        readLog: () => {
          throw new Error("fatal: not a git repository (or any of the parent directories)");
        },
        now: () => new Date("2026-10-01T00:00:00Z"),
      });
      expect(code).toBe(1);
      expect(errSpy.mock.calls.flat().join("\n")).toContain("git リポジトリ内にありません");
    } finally {
      fs.rmSync(tmp, { recursive: true, force: true });
    }
  });

  describe("分割レイアウト（playbook/ サブディレクトリ検出）", () => {
    function writeSplitPlaybook(indexBody: string, subfiles: Record<string, string>): { tmp: string; indexPath: string } {
      const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "ace-reuse-split-"));
      const indexPath = path.join(tmp, "PLAYBOOK.md");
      fs.writeFileSync(indexPath, indexBody);
      const subDir = path.join(tmp, "playbook");
      fs.mkdirSync(subDir);
      for (const [name, content] of Object.entries(subfiles)) {
        fs.writeFileSync(path.join(subDir, name), content);
      }
      return { tmp, indexPath };
    }

    it("索引(0件) + サブファイルのエントリを結合して集計する", () => {
      const { tmp, indexPath } = writeSplitPlaybook("# 索引のみ\n", {
        "process.md": PLAYBOOK_FIXTURE,
      });
      const logSpy = vi.spyOn(console, "log").mockImplementation(() => {});
      try {
        const code = main([indexPath], {
          readLog: () => parseGitLog(gitLogFixture()),
          now: () => new Date("2026-10-01T00:00:00Z"),
        });
        expect(code).toBe(0);
        const out = logSpy.mock.calls.flat().join("\n");
        expect(out).toContain("エントリ数: 4");
        expect(out).toContain("| ACE-005 |");
      } finally {
        fs.rmSync(tmp, { recursive: true, force: true });
      }
    });

    it("サブファイルが読み込み不能な場合、git エラーと誤分類せず専用メッセージで exit 1", () => {
      // 読み込み不能の再現に chmod 0o000 は使わない（root は 0o000 でも読めてしまい
      // テストが skip になるため）。代わりに playbook/ サブファイルの位置を「ディレクトリ」
      // にして読取前の種別検査で失敗させる。root/非root いずれでも実行される。
      const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "ace-reuse-eisdir-"));
      const indexPath = path.join(tmp, "PLAYBOOK.md");
      fs.writeFileSync(indexPath, "# 索引\n");
      const subDir = path.join(tmp, "playbook");
      fs.mkdirSync(subDir);
      const unreadable = path.join(subDir, "process.md");
      fs.mkdirSync(unreadable); // ファイルではなくディレクトリ → 読み込み時に EISDIR
      try {
        const errSpy = vi.spyOn(console, "error").mockImplementation(() => {});
        const code = main([indexPath], {
          readLog: () => parseGitLog(gitLogFixture()),
          now: () => new Date("2026-10-01T00:00:00Z"),
        });
        expect(code).toBe(1);
        const errOut = errSpy.mock.calls.flat().join("\n");
        expect(errOut).toContain("knowledge-read: nonregular-input");
        expect(errOut).not.toContain("git コマンドの実行に失敗");
        expect(errOut).not.toContain("git コマンドが見つかりません");
      } finally {
        fs.rmSync(tmp, { recursive: true, force: true });
      }
    });

    it("索引・サブファイルの全エントリが0件なら警告を出す（exit code は不変）", () => {
      const { tmp, indexPath } = writeSplitPlaybook("# 索引\n", {
        "process.md": "# まだ空\n",
      });
      const warnSpy = vi.spyOn(console, "warn").mockImplementation(() => {});
      vi.spyOn(console, "log").mockImplementation(() => {});
      try {
        const code = main([indexPath], {
          readLog: () => parseGitLog(gitLogFixture()),
          now: () => new Date("2026-10-01T00:00:00Z"),
        });
        expect(code).toBe(0);
        expect(warnSpy.mock.calls.flat().join("\n")).toContain("ACE エントリが 0 件でした");
      } finally {
        fs.rmSync(tmp, { recursive: true, force: true });
      }
    });
  });
});

describe("Changelog Helpful +1 最終活動日ヘルパ（ADR-098）", () => {
  it("parseIsoDateUtc は実在する暦日のみ受理し、2026-02-30 等の不正暦日を null にする", () => {
    expect(parseIsoDateUtc("2026-02-28")).not.toBeNull();
    expect(parseIsoDateUtc("2024-02-29")).not.toBeNull();
    expect(parseIsoDateUtc("2026-02-29")).toBeNull();
    expect(parseIsoDateUtc("2026-02-30")).toBeNull();
    expect(parseIsoDateUtc(null)).toBeNull();
  });

  it("extractChangelogHelpfulDates は正準・旧形式・複数列挙・昇順並びから操作対象 ID だけを抽出し、理由文中の別 ID・追加節・後続 Unreleased・フェンス・コメント・非 Helpful 行を除外する", () => {
    const raw = [
      "# ACE Playbook",
      "",
      "## Changelog",
      "",
      "### [1.2.0] - 2026-01-05",
      "",
      "#### カウンター更新",
      "",
      "- ACE-10-1: Helpful +1（古い更新 — 後ろの新しい日付が勝つこと）",
      "",
      "### [1.3.0] - 2026-03-10",
      "",
      "#### 追加",
      "",
      "- ACE-10-10: 新規知見（本文説明に Helpful +1 を含むがカウンター更新ではない）",
      "",
      "#### カウンター更新",
      "",
      "- ACE-10-1: Helpful +1（関連知見 ACE-10-9 に言及しても ACE-10-9 は更新対象にしない）",
      "- ACE-10-2 / ACE-10-3: Helpful +1（複数列挙）",
      "- ACE-10-11: Harmful +1（Helpful 更新ではない）",
      "```markdown",
      "- ACE-10-4: Helpful +1（コードフェンス内の例示は無視）",
      "```",
      "<!-- - ACE-10-5: Helpful +1（HTML コメント内は無視） -->",
      "",
      "### [Unreleased]",
      "",
      "- ACE-10-8: Helpful +1（日付付き版の後ろの Unreleased は直前の日付を引き継がない）",
      "",
      "### [1.1.0] - 2026-02-30",
      "",
      "- ACE-10-6: Helpful +1（不正暦日配下は採用しない）",
      "",
    ].join("\n");
    const dates = extractChangelogHelpfulDates(scanChangelog(raw));
    expect(dates.get("ACE-10-1")).toBe("2026-03-10");
    expect(dates.get("ACE-10-2")).toBe("2026-03-10");
    expect(dates.get("ACE-10-3")).toBe("2026-03-10");
    expect(dates.has("ACE-10-4")).toBe(false);
    expect(dates.has("ACE-10-5")).toBe(false);
    expect(dates.has("ACE-10-6")).toBe(false);
    expect(dates.has("ACE-10-8")).toBe(false);
    expect(dates.has("ACE-10-9")).toBe(false);
    expect(dates.has("ACE-10-10")).toBe(false);
    expect(dates.has("ACE-10-11")).toBe(false);

    // knownIds フィルタで未知 ID を除外する
    const filtered = extractChangelogHelpfulDates(scanChangelog(raw), new Set(["ACE-10-1"]));
    expect([...filtered.keys()]).toEqual(["ACE-10-1"]);

    // 旧形式（## vX.Y.Z (YYYY-MM-DD) と - 更新: ACE-... Helpful +1）
    const legacyRaw = [
      "# ACE Playbook",
      "",
      "## v1.0.0 (2026-01-10)",
      "",
      "- 更新: ACE-10-7 Helpful +1（関連 ACE-10-12 への言及は対象外）",
      "",
    ].join("\n");
    const legacyDates = extractChangelogHelpfulDates(scanChangelog(legacyRaw));
    expect(legacyDates.get("ACE-10-7")).toBe("2026-01-10");
    expect(legacyDates.has("ACE-10-12")).toBe(false);
  });

  it("collectChangelogHelpfulDates は分割 CHANGELOG.md・Changelog 不在を扱い、壊れた見出し＋Helpful +1 行は fail-closed で例外にする", () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), "ace-reuse-changelog-"));
    try {
      const pbNoLog = path.join(dir, "PLAYBOOK.md");
      fs.writeFileSync(pbNoLog, "# ACE Playbook\n\n### ACE-1-1: test\n", "utf8");
      expect(collectChangelogHelpfulDates(pbNoLog).size).toBe(0);

      fs.writeFileSync(
        path.join(dir, "CHANGELOG.md"),
        "### [1.0.0] - 2026-03-20\n\n#### カウンター更新\n\n- ACE-1-1: Helpful +1（分割側）\n",
        "utf8",
      );
      expect(collectChangelogHelpfulDates(pbNoLog).get("ACE-1-1")).toBe("2026-03-20");

      // 本体 Changelog の版見出しが壊れていて Helpful +1 行がある場合は黙って空にせず fail-closed
      const brokenDir = fs.mkdtempSync(path.join(os.tmpdir(), "ace-reuse-broken-"));
      try {
        const pbBroken = path.join(brokenDir, "PLAYBOOK.md");
        fs.writeFileSync(
          pbBroken,
          "# ACE Playbook\n\n## Changelog\n\n### 1.1.0 - 2026-03-25\n\n- ACE-1-1: Helpful +1（括弧漏れ見出し）\n",
          "utf8",
        );
        expect(() => collectChangelogHelpfulDates(pbBroken)).toThrow(/Changelog の版見出しを読めません/u);
      } finally {
        fs.rmSync(brokenDir, { recursive: true, force: true });
      }
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });

  it("既存 Helpful === 0 の findArchiveCandidates は従来の Date パース挙動（2026-02-30 の繰り越し）を維持する", () => {
    const entries = [
      {
        id: "ACE-99-1",
        title: "従来挙動確認",
        date: "2026-02-30",
        helpful: 0,
        helpfulParsed: true,
        status: "active",
        category: "testing",
      },
    ];
    const stats = new Map<string, ReuseStats>([
      ["ACE-99-1", { gitRefCount: 0, lastGitRefDate: null, crossRefCount: 0 }],
    ]);
    // 2026-02-30 → 2026-03-02 繰り越しで 2026-04-01 まで 30 日経過（従来挙動維持）
    expect(findArchiveCandidates(entries, stats, new Date("2026-04-01T00:00:00Z"), 30).map((e) => e.id)).toEqual([
      "ACE-99-1",
    ]);
  });

  it("computeLastActivityDate は Date・git 参照日・Changelog Helpful +1 日のうち最新の有効日付を返す", () => {
    expect(computeLastActivityDate("2025-10-01", "2025-12-15", "2026-02-01")).toBe("2026-02-01");
    expect(computeLastActivityDate("2026-03-01", "2025-12-15", null)).toBe("2026-03-01");
    expect(computeLastActivityDate("2025-10-01", "2026-02-30", "2025-11-01")).toBe("2025-11-01");
    expect(computeLastActivityDate(null, null, null)).toBeNull();
  });
});
