import { execFileSync } from "node:child_process";
import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import { afterEach, describe, expect, it, vi } from "vitest";
import {
  DEFAULT_HELPFUL_STALE_DAYS,
  type PlaybookEntry,
  type ReuseStats,
} from "./ace-reuse-report";
import {
  findDormantStockCandidates,
  main,
} from "./ace-refine-report";

const tempDirs: string[] = [];

afterEach(() => {
  vi.restoreAllMocks();
  vi.unstubAllEnvs();
  for (const dir of tempDirs.splice(0)) {
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

function gitEnv(): NodeJS.ProcessEnv {
  const env: NodeJS.ProcessEnv = {};
  for (const [key, value] of Object.entries(process.env)) {
    if (value !== undefined && !key.startsWith("GIT_")) env[key] = value;
  }
  return env;
}

function makeEntry(overrides: Partial<PlaybookEntry> & { id: string }): PlaybookEntry {
  return {
    title: `${overrides.id} の知見`,
    date: "2026-01-01",
    helpful: 1,
    helpfulParsed: true,
    status: "active",
    category: "testing",
    ...overrides,
  };
}

function statsOf(entries: readonly PlaybookEntry[], overrides: Record<string, Partial<ReuseStats>> = {}): Map<string, ReuseStats> {
  const map = new Map<string, ReuseStats>();
  for (const entry of entries) {
    const patch = overrides[entry.id] ?? {};
    map.set(entry.id, {
      gitRefCount: patch.gitRefCount ?? 0,
      lastGitRefDate: patch.lastGitRefDate ?? null,
      crossRefCount: patch.crossRefCount ?? 0,
    });
  }
  return map;
}

function sectionOf(report: string, headingPrefix: string): string {
  const start = report.indexOf(headingPrefix);
  expect(start, headingPrefix).toBeGreaterThanOrEqual(0);
  return report.slice(start).split("\n## ")[0];
}

describe("findDormantStockCandidates", () => {
  // 2026-04-01 から 90 日前は 2026-01-01、89 日前は 2026-01-02
  const NOW = new Date("2026-04-01T00:00:00Z");

  it("境界日数（89 日は除外・90 日は候補）と Helpful 範囲（1 <= Helpful < promoteMin）を厳密に判定する", () => {
    const entries: PlaybookEntry[] = [
      makeEntry({ id: "ACE-100-1", date: "2026-01-01", helpful: 1 }), // ちょうど 90 日・Helpful=1 → 候補
      makeEntry({ id: "ACE-100-2", date: "2026-01-02", helpful: 1 }), // 89 日 → 対象外
      makeEntry({ id: "ACE-100-3", date: "2025-12-01", helpful: 4 }), // 90 日超・Helpful=4 → 候補
      makeEntry({ id: "ACE-100-4", date: "2025-12-01", helpful: 5 }), // Helpful >= 5（昇格枠）→ 除外
      makeEntry({ id: "ACE-100-5", date: "2025-12-01", helpful: 0 }), // Helpful === 0（既存 stale 枠）→ 除外
    ];
    const candidates = findDormantStockCandidates(
      entries,
      statsOf(entries),
      new Map(),
      NOW,
      DEFAULT_HELPFUL_STALE_DAYS,
      5,
    );
    expect(candidates.map((c) => c.entry.id)).toEqual(["ACE-100-1", "ACE-100-3"]);
    expect(candidates[0].lastActivityDate).toBe("2026-01-01");
  });

  it("非 active・Date 欠損/不正・未来日付・Helpful パース不能・stats 欠落・git 参照日不正・Changelog 日不正は安全側で除外する", () => {
    const entries: PlaybookEntry[] = [
      makeEntry({ id: "ACE-101-1", status: "deprecated", date: "2025-10-01", helpful: 2 }),
      makeEntry({ id: "ACE-101-2", date: null, helpful: 2 }),
      makeEntry({ id: "ACE-101-3", date: "2026-02-30", helpful: 2 }), // 実在しない暦日
      makeEntry({ id: "ACE-101-4", helpful: 1, helpfulParsed: false }),
      makeEntry({ id: "ACE-101-5", date: "2025-10-01", helpful: 2 }), // stats 欠落
      makeEntry({ id: "ACE-101-6", date: "2025-10-01", helpful: 2 }), // git 参照ありだが日付不正
      makeEntry({ id: "ACE-101-7", date: "2026-05-01", helpful: 2 }), // 未来日付（負の経過日数）
      makeEntry({ id: "ACE-101-8", date: "2025-10-01", helpful: 2 }), // Changelog に不正日付
    ];
    const stats = statsOf(entries.filter((e) => e.id !== "ACE-101-5"), {
      "ACE-101-6": { gitRefCount: 1, lastGitRefDate: "2026-02-30" },
    });
    const changelogHelpful = new Map<string, string>([["ACE-101-8", "2026-02-30"]]);
    const candidates = findDormantStockCandidates(entries, stats, changelogHelpful, NOW, 90, 5);
    expect(candidates).toEqual([]);
  });

  it("直近 90 日未満の Changelog Helpful +1 または非キュレーション git 参照があれば休眠在庫から救済される", () => {
    const entries: PlaybookEntry[] = [
      makeEntry({ id: "ACE-102-1", date: "2025-10-01", helpful: 2 }), // Changelog で 89 日前に更新 → 救済
      makeEntry({ id: "ACE-102-2", date: "2025-10-01", helpful: 2 }), // Changelog が 90 日前 → 候補（最終活動日は Changelog 日）
      makeEntry({ id: "ACE-102-3", date: "2025-10-01", helpful: 2 }), // git 参照が 89 日前 → 救済
      makeEntry({ id: "ACE-102-4", date: "2025-10-01", helpful: 2 }), // git 参照が 90 日前 → 候補（最終活動日は git 日）
    ];
    const stats = statsOf(entries, {
      "ACE-102-3": { gitRefCount: 1, lastGitRefDate: "2026-01-02" },
      "ACE-102-4": { gitRefCount: 1, lastGitRefDate: "2026-01-01" },
    });
    const changelogHelpful = new Map<string, string>([
      ["ACE-102-1", "2026-01-02"],
      ["ACE-102-2", "2026-01-01"],
    ]);
    const candidates = findDormantStockCandidates(entries, stats, changelogHelpful, NOW, 90, 5);
    expect(candidates).toEqual([
      { entry: entries[1], lastActivityDate: "2026-01-01" },
      { entry: entries[3], lastActivityDate: "2026-01-01" },
    ]);
  });

  it("未反映 domain エントリは保全（除外）し、反映済み domain エントリは休眠在庫候補に載る", () => {
    const entries: PlaybookEntry[] = [
      makeEntry({ id: "ACE-103-1", category: "domain", date: "2025-10-01", helpful: 1 }),
      makeEntry({ id: "ACE-103-2", category: "domain", date: "2025-10-01", helpful: 1 }),
    ];
    const rawEntries = new Map<string, string>([
      [
        "ACE-103-1",
        [
          "### ACE-103-1: 未反映ドメイン知識",
          "| Category | domain | Origin | PR 10 | Evidence | docs/source.md#rule 確認済み |",
          "| Date | 2025-10-01 | Verification | confirmed |",
          "| Helpful | 1 | Harmful | 0 |",
          "| Status | active | Distill-To | docs/spec.md#rule |",
        ].join("\n"),
      ],
      [
        "ACE-103-2",
        [
          "### ACE-103-2: 反映済みドメイン知識",
          "| Category | domain | Origin | PR 11 | Evidence | docs/source.md#rule 確認済み |",
          "| Date | 2025-10-01 | Verification | confirmed |",
          "| Helpful | 1 | Harmful | 0 |",
          "| Status | active | Distill-To | docs/spec.md#rule | Distilled-To | docs/spec.md#rule |",
        ].join("\n"),
      ],
    ]);
    const candidates = findDormantStockCandidates(entries, statsOf(entries), new Map(), NOW, 90, 5, rawEntries);
    expect(candidates.map((c) => c.entry.id)).toEqual(["ACE-103-2"]);
  });
});

describe("ace-refine-report main() の休眠在庫候補（E2E）", () => {
  const NOW = new Date("2026-04-01T00:00:00Z");

  function entryBlock(id: string, title: string, opts: { date?: string; helpful?: number; category?: string; body?: string; extraMeta?: string } = {}): string {
    return [
      `<a id="${id.toLowerCase()}"></a>`,
      "",
      `### ${id}: ${title}`,
      "",
      `| Category | ${opts.category ?? "coding"} | Origin | test |`,
      `| Date | ${opts.date ?? "2025-10-01"} |`,
      `| Helpful | ${opts.helpful ?? 1} | Harmful | 0 |`,
      "| Status | active |",
      ...(opts.extraMeta ? [opts.extraMeta] : []),
      "",
      opts.body ?? "本文。",
      "",
      "---",
      "",
    ].join("\n");
  }

  function setupRepo(options: { splitChangelog?: boolean } = {}): string {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), "ace-dormant-e2e-"));
    tempDirs.push(root);
    const knowledge = path.join(root, "docs", "08-knowledge");
    fs.mkdirSync(path.join(knowledge, "playbook", "archive"), { recursive: true });
    fs.mkdirSync(path.join(root, "docs", "06-reference"), { recursive: true });

    const changelogBody = [
      "### [1.2.0] - 2026-02-15",
      "",
      "#### カウンター更新",
      "",
      "- ACE-200-2: Helpful +1（直近の再利用で救済される。関連として ACE-200-1 に言及しても ACE-200-1 は救済しない）",
      "",
      "### [1.1.0] - 2025-12-01",
      "",
      "#### カウンター更新",
      "",
      "- ACE-200-1: Helpful +1（90 日超前なので救済されない）",
      "",
    ].join("\n");

    const playbookLines = [
      "# ACE Playbook",
      "",
      "## Changelog",
      "",
      ...(options.splitChangelog ? ["[変更履歴](./playbook/CHANGELOG.md)", ""] : [changelogBody]),
    ];
    fs.writeFileSync(path.join(knowledge, "PLAYBOOK.md"), playbookLines.join("\n"), "utf8");
    if (options.splitChangelog) {
      fs.writeFileSync(path.join(knowledge, "playbook", "CHANGELOG.md"), changelogBody, "utf8");
    }

    fs.writeFileSync(
      path.join(knowledge, "playbook", "coding.md"),
      [
        "# PLAYBOOK — コーディング (coding)",
        "",
        entryBlock("ACE-200-1", "休眠在庫の純粋候補", { helpful: 2 }),
        entryBlock("ACE-200-2", "Changelog 更新で救済されるエントリ", { helpful: 2 }),
        entryBlock("ACE-200-3", "Helpful 5 の昇格枠エントリ", { helpful: 5 }),
        entryBlock("ACE-200-4", "archive の統合先（除外枠へ）", { helpful: 1 }),
        entryBlock("ACE-200-5", "live 文書から参照あり（除外枠へ）", { helpful: 1 }),
        entryBlock("ACE-200-6", "Helpful 0 の従来 stale 候補", { helpful: 0 }),
      ].join("\n"),
      "utf8",
    );

    fs.writeFileSync(
      path.join(knowledge, "playbook", "domain.md"),
      [
        "# PLAYBOOK — ドメイン (domain)",
        "",
        '<a id="ace-200-7"></a>',
        "",
        "### ACE-200-7: 未反映 domain（正当な candidate 状態で休眠でも保全）",
        "",
        "| Category | domain | Origin | test | Evidence | docs/source.md#rule 確認済み |",
        "| Date | 2025-10-01 | Verification | confirmed |",
        "| Helpful | 1 | Harmful | 0 |",
        "| Status | active | Distill-To | docs/spec.md#rule |",
        "",
        "本文。",
        "",
        "---",
        "",
      ].join("\n"),
      "utf8",
    );

    fs.writeFileSync(
      path.join(knowledge, "playbook", "archive", "coding.md"),
      [
        "# PLAYBOOK archive — コーディング (coding)",
        "",
        "### ACE-200-99: 統合元",
        "",
        "| Status | merged |",
        "",
        "> Merged into: [ACE-200-4](../coding.md#ace-200-4)",
        "",
      ].join("\n"),
      "utf8",
    );

    fs.writeFileSync(
      path.join(root, "docs", "06-reference", "DECISIONS.md"),
      "# 決定\n\n根拠: ACE-200-5 を参照。\n",
      "utf8",
    );

    const env = gitEnv();
    execFileSync("git", ["init", "-q", root], { env, stdio: "pipe" });
    execFileSync("git", ["-C", root, "add", "-A"], { env, stdio: "pipe" });
    vi.spyOn(process, "cwd").mockReturnValue(root);
    return path.join(knowledge, "PLAYBOOK.md");
  }

  it("本体 PLAYBOOK.md の Changelog と安全除外（統合先・live 参照・未反映 domain・Helpful>=5）が休眠在庫枠へ反映される", () => {
    const playbookPath = setupRepo({ splitChangelog: false });
    const logSpy = vi.spyOn(console, "log").mockImplementation(() => {});
    vi.spyOn(console, "warn").mockImplementation(() => {});
    expect(
      main([playbookPath], {
        readLog: () => ({ commits: [], malformedCount: 0 }),
        now: () => NOW,
      }),
    ).toBe(0);

    const report = logSpy.mock.calls.flat().join("\n");
    const stale = sectionOf(report, "## Archive 候補（helpful=0 かつ stale、");
    expect(stale).toContain("1 件");
    expect(stale).toContain("- ACE-200-6:");
    expect(stale).not.toContain("ACE-200-1:");

    const dormant = sectionOf(report, "## 休眠在庫アーカイブ候補（");
    expect(dormant).toContain("1 <= Helpful < 5 かつ 90 日以上無活動、1 件");
    expect(dormant).toContain("- ACE-200-1: 休眠在庫の純粋候補（Category: coding / Date: 2025-10-01 / 最終活動日: 2025-12-01 / Helpful: 2）");
    expect(dormant).not.toContain("ACE-200-2:");
    expect(dormant).not.toContain("ACE-200-3:");
    expect(dormant).not.toContain("ACE-200-6:");
    expect(dormant).not.toContain("ACE-200-7:");
    expect(dormant).toContain("### 休眠在庫候補から除外（他エントリの統合先、1 件）");
    expect(dormant).toContain("- ACE-200-4:");
    expect(dormant).toContain("統合元: ACE-200-99");
    expect(dormant).toContain("### 休眠在庫候補から除外（live から参照あり、1 件）");
    expect(dormant).toContain("- ACE-200-5:");
    expect(dormant).toContain("参照元: docs/06-reference/DECISIONS.md:3");
  });

  it("分割 playbook/CHANGELOG.md（見出し無し形式）でも Helpful +1 更新による救済が効く", () => {
    const playbookPath = setupRepo({ splitChangelog: true });
    const logSpy = vi.spyOn(console, "log").mockImplementation(() => {});
    vi.spyOn(console, "warn").mockImplementation(() => {});
    expect(
      main([playbookPath], {
        readLog: () => ({ commits: [], malformedCount: 0 }),
        now: () => NOW,
      }),
    ).toBe(0);

    const report = logSpy.mock.calls.flat().join("\n");
    const dormant = sectionOf(report, "## 休眠在庫アーカイブ候補（");
    expect(dormant).toContain("1 <= Helpful < 5 かつ 90 日以上無活動、1 件");
    expect(dormant).toContain("- ACE-200-1:");
    expect(dormant).not.toContain("ACE-200-2:");
  });

  it("ACE_HELPFUL_STALE_DAYS の上書きと非数値フォールバック（既定 90 日 + 警告）が機能する", () => {
    const playbookPath = setupRepo({ splitChangelog: false });

    // 非数値 → 既定 90 日へフォールバック + stderr 警告
    vi.stubEnv("ACE_HELPFUL_STALE_DAYS", "not-a-number");
    const logSpy1 = vi.spyOn(console, "log").mockImplementation(() => {});
    const warnSpy1 = vi.spyOn(console, "warn").mockImplementation(() => {});
    expect(
      main([playbookPath], {
        readLog: () => ({ commits: [], malformedCount: 0 }),
        now: () => NOW,
      }),
    ).toBe(0);
    expect(warnSpy1.mock.calls.flat().join("\n")).toContain("ACE_HELPFUL_STALE_DAYS");
    expect(logSpy1.mock.calls.flat().join("\n")).toContain("休眠在庫=90 日（ACE_HELPFUL_STALE_DAYS）");

    // 短い上書き（30 日）→ 2026-02-15 更新の ACE-200-2（45 日経過）も休眠在庫候補になる
    logSpy1.mockClear();
    vi.stubEnv("ACE_HELPFUL_STALE_DAYS", "30");
    expect(
      main([playbookPath], {
        readLog: () => ({ commits: [], malformedCount: 0 }),
        now: () => NOW,
      }),
    ).toBe(0);
    const dormant2 = sectionOf(logSpy1.mock.calls.flat().join("\n"), "## 休眠在庫アーカイブ候補（");
    expect(dormant2).toContain("1 <= Helpful < 5 かつ 30 日以上無活動、2 件");
    expect(dormant2).toContain("- ACE-200-1:");
    expect(dormant2).toContain("- ACE-200-2:");

    // ACE_PROMOTE_HELPFUL_MIN=2 で Helpful=2 の ACE-200-1 / ACE-200-2 を昇格枠扱い（休眠在庫から除外）
    logSpy1.mockClear();
    vi.stubEnv("ACE_PROMOTE_HELPFUL_MIN", "2");
    expect(
      main([playbookPath], {
        readLog: () => ({ commits: [], malformedCount: 0 }),
        now: () => NOW,
      }),
    ).toBe(0);
    const dormant3 = sectionOf(logSpy1.mock.calls.flat().join("\n"), "## 休眠在庫アーカイブ候補（");
    expect(dormant3).toContain("1 <= Helpful < 2 かつ 30 日以上無活動、0 件");
    expect(dormant3).not.toContain("ACE-200-1:");
    expect(dormant3).not.toContain("ACE-200-2:");
  });

  it("本体 PLAYBOOK.md の Changelog 見出しが壊れていて Helpful +1 行を含むときは fail-closed（exit 1）で止める", () => {
    const playbookPath = setupRepo({ splitChangelog: false });
    fs.writeFileSync(
      playbookPath,
      "# ACE Playbook\n\n## Changelog\n\n### 1.2.0 - 2026-02-15\n\n- ACE-200-2: Helpful +1（角括弧漏れ）\n",
      "utf8",
    );
    const logSpy = vi.spyOn(console, "log").mockImplementation(() => {});
    const errorSpy = vi.spyOn(console, "error").mockImplementation(() => {});
    vi.spyOn(console, "warn").mockImplementation(() => {});
    expect(
      main([playbookPath], {
        readLog: () => ({ commits: [], malformedCount: 0 }),
        now: () => NOW,
      }),
    ).toBe(1);
    expect(logSpy).not.toHaveBeenCalled();
    expect(errorSpy.mock.calls.flat().join("\n")).toContain("Changelog の版見出しを読めません");
  });
});
