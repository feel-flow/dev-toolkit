import { execFileSync } from "node:child_process";
import * as fs from "node:fs";
import * as os from "node:os";
import * as path from "node:path";
import { afterEach, describe, expect, it } from "vitest";
import {
  classifyPlaybookFile,
  evaluateVerbatim,
  formatVerbatimReport,
  main,
  normalizeVerbatimBlock,
  parseVerbatimArgs,
  shouldCanonicalizeStatus,
  stripTrailingEntryBoundary,
  type VerbatimSide,
} from "./check-archive-verbatim";

const tempDirs: string[] = [];

afterEach(() => {
  for (const dir of tempDirs.splice(0)) fs.rmSync(dir, { recursive: true, force: true });
});

function gitEnv(): NodeJS.ProcessEnv {
  const env: NodeJS.ProcessEnv = {};
  for (const [key, value] of Object.entries(process.env)) {
    if (value !== undefined && !key.startsWith("GIT_")) env[key] = value;
  }
  return env;
}

function git(repo: string, args: readonly string[]): string {
  return execFileSync("git", ["-C", repo, ...args], {
    encoding: "utf8",
    env: gitEnv(),
    stdio: ["ignore", "pipe", "pipe"],
    windowsHide: true,
  });
}

function commitAll(repo: string, message: string): void {
  git(repo, ["add", "-A"]);
  git(repo, ["-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null", "commit", "-q", "-m", message]);
}

function entry(
  id: string,
  body: string,
  options?: {
    readonly provenance?: string | readonly string[];
    readonly status?: string;
    readonly helpful?: number;
    readonly afterHeadingBlank?: boolean;
  },
): string {
  const status = options?.status ?? "active";
  const helpful = options?.helpful ?? 1;
  const provenanceLines =
    options?.provenance === undefined
      ? []
      : Array.isArray(options.provenance)
        ? ["", ...options.provenance]
        : ["", options.provenance];
  const afterHeading = options?.afterHeadingBlank === false ? [] : [""];
  return [
    `<a id="ace-${id.slice("ACE-".length).toLowerCase()}"></a>`,
    "",
    `### ${id}: title`,
    ...afterHeading,
    ...provenanceLines,
    "",
    "| Category | coding | Origin | local |",
    "| Date | 2026-01-01 |",
    `| Helpful | ${String(helpful)} | Harmful | 0 |`,
    `| Status | ${status} |`,
    "",
    body,
    "",
    "---",
    "",
  ].join("\n");
}

function writeLive(repo: string, body: string, categoryFile = "coding.md"): string {
  const knowledge = path.join(repo, "docs", "08-knowledge");
  fs.mkdirSync(path.join(knowledge, "playbook", "archive"), { recursive: true });
  const playbook = path.join(knowledge, "PLAYBOOK.md");
  fs.writeFileSync(playbook, "# ACE Playbook\n\n## エントリ一覧\n", "utf8");
  const target = path.join(knowledge, "playbook", categoryFile);
  fs.mkdirSync(path.dirname(target), { recursive: true });
  fs.writeFileSync(target, `# coding\n\n${body}`, "utf8");
  return playbook;
}

function initRepo(liveBody = entry("ACE-10-1", "本文の1行目。\n\n本文の2行目。")): {
  readonly repo: string;
  readonly playbook: string;
} {
  const repo = fs.mkdtempSync(path.join(os.tmpdir(), "ace-verbatim-"));
  tempDirs.push(repo);
  git(repo, ["init", "-q", "-b", "main"]);
  git(repo, ["config", "user.email", "test@example.invalid"]);
  git(repo, ["config", "user.name", "Test"]);
  const playbook = writeLive(repo, liveBody);
  commitAll(repo, "base");
  return { repo, playbook };
}

function head(repo: string): string {
  return git(repo, ["rev-parse", "HEAD"]).trim();
}

function capture(run: () => number): { readonly code: number; readonly stdout: string; readonly stderr: string } {
  const logs: string[] = [];
  const errors: string[] = [];
  const log = console.log;
  const error = console.error;
  console.log = (...args: unknown[]) => {
    logs.push(args.map(String).join(" "));
  };
  console.error = (...args: unknown[]) => {
    errors.push(args.map(String).join(" "));
  };
  try {
    return { code: run(), stdout: logs.join("\n"), stderr: errors.join("\n") };
  } finally {
    console.log = log;
    console.error = error;
  }
}

describe("stripTrailingEntryBoundary", () => {
  it("ブロック末尾に混入した次エントリのアンカー行と空行だけを取り除く", () => {
    const withNextAnchor = [
      "### ACE-10-1: title",
      "",
      "本文。",
      "",
      "---",
      "",
      '<a id="ace-20-1"></a>',
      "",
    ].join("\n");
    expect(stripTrailingEntryBoundary(withNextAnchor)).toBe(
      ["### ACE-10-1: title", "", "本文。", "", "---"].join("\n"),
    );
  });
});

describe("normalizeVerbatimBlock", () => {
  const base = [
    "### ACE-10-1: title",
    "",
    "| Category | coding | Origin | local |",
    "| Date | 2026-01-01 |",
    "| Helpful | 1 | Harmful | 0 |",
    "| Status | active |",
    "",
    "本文の1行目。",
    "",
    "本文の2行目。",
    "",
    "---",
  ].join("\n");

  it("見出し直後の provenance と境界の空行だけを落とし、本文途中の空行は残す", () => {
    const archived = [
      "### ACE-10-1: title",
      "",
      "> Archived: 2026-02-01 / 理由",
      "",
      "| Category | coding | Origin | local |",
      "| Date | 2026-01-01 |",
      "| Helpful | 1 | Harmful | 0 |",
      "| Status | active |",
      "",
      "本文の1行目。",
      "",
      "本文の2行目。",
      "",
      "---",
      "",
    ].join("\n");
    expect(normalizeVerbatimBlock(archived, false)).toBe(normalizeVerbatimBlock(base, false));
    const removedInternal = archived.replace("本文の1行目。\n\n本文の2行目。", "本文の1行目。\n本文の2行目。");
    expect(normalizeVerbatimBlock(removedInternal, false)).not.toBe(normalizeVerbatimBlock(base, false));
  });

  it("本文やコードフェンス内の provenance 風行・Status 表例は除外も正規化もしない", () => {
    const fence = "```markdown";
    const closeFence = "```";
    const withCodeExample = [
      "### ACE-10-1: title",
      "",
      "| Category | coding | Origin | local |",
      "| Date | 2026-01-01 |",
      "| Helpful | 1 | Harmful | 0 |",
      "| Status | active |",
      "",
      "手順の例:",
      "",
      fence,
      "> Archived: 2026-01-01 / example",
      "> Merged into: [ACE-99-1](../coding.md#ace-99-1)",
      "| Status | draft |",
      closeFence,
      "",
      "---",
    ].join("\n");
    // 本文の > Merged into: 例示で shouldCanonicalizeStatus は発火しない
    expect(shouldCanonicalizeStatus(withCodeExample)).toBe(false);

    const droppedCodeLine = withCodeExample.replace("> Archived: 2026-01-01 / example\n", "");
    expect(normalizeVerbatimBlock(droppedCodeLine, false)).not.toBe(normalizeVerbatimBlock(withCodeExample, false));

    const alteredCodeStatus = withCodeExample.replace("| Status | draft |", "| Status | changed |");
    expect(normalizeVerbatimBlock(alteredCodeStatus, true)).not.toBe(normalizeVerbatimBlock(withCodeExample, true));
  });

  it("見出し直後に Merged into があり先頭メタ表の Status が merged のときだけ Status セルを正規化する", () => {
    const merged = [
      "### ACE-10-1: title",
      "> Merged into: [ACE-20-1](../coding.md#ace-20-1)",
      "| Category | coding | Origin | local |",
      "| Date | 2026-01-01 |",
      "| Helpful | 1 | Harmful | 0 |",
      "| Status | merged |",
      "",
      "本文の1行目。",
      "",
      "本文の2行目。",
      "---",
    ].join("\n");
    expect(shouldCanonicalizeStatus(merged)).toBe(true);
    expect(normalizeVerbatimBlock(merged, true)).toBe(normalizeVerbatimBlock(base, true));
    const withoutPointer = merged.replace("> Merged into: [ACE-20-1](../coding.md#ace-20-1)\n", "");
    expect(shouldCanonicalizeStatus(withoutPointer)).toBe(false);
    expect(normalizeVerbatimBlock(withoutPointer, false)).not.toBe(normalizeVerbatimBlock(base, false));
  });
});

function headingBlock(text: string): string {
  const index = text.indexOf("### ");
  return index < 0 ? text : text.slice(index);
}

describe("evaluateVerbatim", () => {
  const live = headingBlock(entry("ACE-10-1", "本文の1行目。\n\n本文の2行目。"));

  function side(liveTexts: readonly string[], archiveTexts: readonly string[]): VerbatimSide {
    return {
      live: new Map(liveTexts.length === 0 ? [] : [["ACE-10-1", liveTexts]]),
      archive: new Map(archiveTexts.length === 0 ? [] : [["ACE-10-1", archiveTexts]]),
    };
  }

  it("承認前（両側が同じ）は照合 0 件", () => {
    const evaluation = evaluateVerbatim(side([live], []), side([live], []));
    expect(evaluation.checked).toBe(0);
    expect(formatVerbatimReport(evaluation)).toBe("verbatim: 不一致 0（照合 0 件）");
  });

  it("live に増えただけの ID は対象にしない", () => {
    const added = headingBlock(entry("ACE-20-1", "新しい本文。"));
    const evaluation = evaluateVerbatim(
      { live: new Map([["ACE-10-1", [live]]]), archive: new Map() },
      { live: new Map([["ACE-10-1", [live]], ["ACE-20-1", [added]]]), archive: new Map() },
    );
    expect(evaluation.checked).toBe(0);
  });

  it("通常統合の残す側（live で Helpful 合算・1 文追記）やリンク張り替えは誤失敗しない", () => {
    const survivorBefore = headingBlock(entry("ACE-20-1", "統合先本文。", { helpful: 0 }));
    const survivorAfter = headingBlock(entry("ACE-20-1", "統合先本文。補足 1 文。", { helpful: 1 }));
    const sourceBefore = headingBlock(entry("ACE-10-1", "統合元本文。", { helpful: 1 }));
    const sourceArchived = headingBlock(
      entry("ACE-10-1", "統合元本文。", {
        helpful: 1,
        provenance: "> Merged into: [ACE-20-1](../coding.md#ace-20-1)（2026-11-28 /ace-refine）",
        status: "merged",
      }),
    );
    const linkedBefore = headingBlock(entry("ACE-30-1", "参照: [ACE-10-1](./coding.md#ace-10-1)"));
    const linkedAfter = headingBlock(entry("ACE-30-1", "参照: [ACE-20-1](./coding.md#ace-20-1)"));

    const evaluation = evaluateVerbatim(
      {
        live: new Map([
          ["ACE-10-1", [sourceBefore]],
          ["ACE-20-1", [survivorBefore]],
          ["ACE-30-1", [linkedBefore]],
        ]),
        archive: new Map(),
      },
      {
        live: new Map([
          ["ACE-20-1", [survivorAfter]],
          ["ACE-30-1", [linkedAfter]],
        ]),
        archive: new Map([["ACE-10-1", [sourceArchived]]]),
      },
    );
    expect(evaluation.checked).toBe(1);
    expect(evaluation.mismatches).toEqual([]);
  });

  it("R3-b 圧縮（live 書き換え + archive 新規保全）の正常と 1 行欠落を検証する", () => {
    const compactedLive = headingBlock(entry("ACE-10-1", "要約済み。"));
    const archivedOk = headingBlock(
      entry("ACE-10-1", "本文の1行目。\n\n本文の2行目。", {
        provenance: "> Compacted: 2026-11-28（live 側を要約済み。本文の原文は本エントリが正）",
      }),
    );
    const okEval = evaluateVerbatim(side([live], []), side([compactedLive], [archivedOk]));
    expect(okEval.checked).toBe(1);
    expect(okEval.mismatches).toEqual([]);

    const archivedBroken = headingBlock(
      entry("ACE-10-1", "本文の1行目。", {
        provenance: "> Compacted: 2026-11-28（live 側を要約済み。本文の原文は本エントリが正）",
      }),
    );
    const brokenEval = evaluateVerbatim(side([live], []), side([compactedLive], [archivedBroken]));
    expect(brokenEval.mismatches).toHaveLength(1);
    expect(brokenEval.mismatches[0]?.reason).toBe("許容差以外の不一致");
  });

  it("本文が 1 行欠けた archive は ID と差分を出す", () => {
    const archived = headingBlock(entry("ACE-10-1", "本文の1行目。", { provenance: "> Archived: 2026-02-01 / 理由" }));
    const evaluation = evaluateVerbatim(side([live], []), side([], [archived]));
    expect(evaluation.checked).toBe(1);
    expect(evaluation.mismatches).toHaveLength(1);
    expect(evaluation.mismatches[0]?.id).toBe("ACE-10-1");
    expect(evaluation.mismatches[0]?.reason).toBe("許容差以外の不一致");
    expect(evaluation.mismatches[0]?.diff).toContain("--- base");
    expect(evaluation.mismatches[0]?.diff).toContain("本文の2行目。");
  });

  it("保全済み ID は既存 archive の provenance 履歴を保った追記だけを通し、既存 provenance の削除・置換を拒否する", () => {
    const existingArchive = headingBlock(
      entry("ACE-10-1", "本文の1行目。\n\n本文の2行目。", {
        provenance: "> Compacted: 2026-08-01（live 側を要約済み。本文の原文は本エントリが正）",
      }),
    );
    const appended = headingBlock(
      entry("ACE-10-1", "本文の1行目。\n\n本文の2行目。", {
        provenance: [
          "> Compacted: 2026-08-01（live 側を要約済み。本文の原文は本エントリが正）",
          "> Archived: 2026-03-01 / 原文は 2026-08-01 の圧縮で保全済み",
        ],
      }),
    );
    const okEval = evaluateVerbatim(side([live], [existingArchive]), side([], [appended]));
    expect(okEval.checked).toBe(1);
    expect(okEval.mismatches).toEqual([]);

    // 既存の > Compacted: を消して > Archived: だけに差し替えた場合は不一致
    const replaced = headingBlock(
      entry("ACE-10-1", "本文の1行目。\n\n本文の2行目。", {
        provenance: "> Archived: 2026-03-01 / 再掲",
      }),
    );
    const badEval = evaluateVerbatim(side([live], [existingArchive]), side([], [replaced]));
    expect(badEval.mismatches).toHaveLength(1);
    expect(badEval.mismatches[0]?.reason).toBe("既存 provenance 行が削除または変更されている");
    expect(badEval.mismatches[0]?.diff).toContain("> Compacted: 2026-08-01");
  });

  it("R3-a 手順 5 による既存 archive の Merged into リンク張り替えは統合先アーカイブ済みかつ実ファイル一致のときだけ許容し、live 残存や壊れたリンクは拒否する", () => {
    const targetLive = headingBlock(entry("ACE-20-1", "統合先本文。"));
    const targetArchived = headingBlock(
      entry("ACE-20-1", "統合先本文。", { provenance: "> Archived: 2026-11-28 / 理由" }),
    );
    const existingMerged = headingBlock(
      entry("ACE-10-1", "統合元本文。", {
        provenance: "> Merged into: [ACE-20-1](../coding.md#ace-20-1)（2026-08-01 /ace-refine）",
        status: "merged",
      }),
    );
    const relinkedSameFile = headingBlock(
      entry("ACE-10-1", "統合元本文。", {
        provenance: "> Merged into: [ACE-20-1](#ace-20-1)（2026-08-01 /ace-refine）",
        status: "merged",
      }),
    );
    const relinkedOtherFile = headingBlock(
      entry("ACE-10-1", "統合元本文。", {
        provenance: "> Merged into: [ACE-20-1](testing.md#ace-20-1)（2026-08-01 /ace-refine）",
        status: "merged",
      }),
    );

    const baseSide: VerbatimSide = {
      live: new Map([["ACE-20-1", [targetLive]]]),
      archive: new Map([["ACE-10-1", [existingMerged]]]),
      archiveFiles: new Map([["ACE-10-1", ["docs/08-knowledge/playbook/archive/coding.md"]]]),
    };

    // 正常 1: 統合先を同一 archive ファイルへ移動し #ace-20-1 へ張り替え
    const sameFileCurrent: VerbatimSide = {
      live: new Map(),
      archive: new Map([
        ["ACE-10-1", [relinkedSameFile]],
        ["ACE-20-1", [targetArchived]],
      ]),
      archiveFiles: new Map([
        ["ACE-10-1", ["docs/08-knowledge/playbook/archive/coding.md"]],
        ["ACE-20-1", ["docs/08-knowledge/playbook/archive/coding.md"]],
      ]),
    };
    expect(evaluateVerbatim(baseSide, sameFileCurrent).mismatches).toEqual([]);

    // 正常 2: 統合先を別 archive ファイル testing.md へ移動し testing.md#ace-20-1 へ張り替え
    const otherFileCurrent: VerbatimSide = {
      live: new Map(),
      archive: new Map([
        ["ACE-10-1", [relinkedOtherFile]],
        ["ACE-20-1", [targetArchived]],
      ]),
      archiveFiles: new Map([
        ["ACE-10-1", ["docs/08-knowledge/playbook/archive/coding.md"]],
        ["ACE-20-1", ["docs/08-knowledge/playbook/archive/testing.md"]],
      ]),
    };
    expect(evaluateVerbatim(baseSide, otherFileCurrent).mismatches).toEqual([]);

    // 拒否 1: 統合先が live に残ったまま archive リンクへ書き換えた
    const stillLiveCurrent: VerbatimSide = {
      live: new Map([["ACE-20-1", [targetLive]]]),
      archive: new Map([["ACE-10-1", [relinkedSameFile]]]),
      archiveFiles: new Map([["ACE-10-1", ["docs/08-knowledge/playbook/archive/coding.md"]]]),
    };
    expect(evaluateVerbatim(baseSide, stillLiveCurrent).mismatches).toHaveLength(1);

    // 拒否 2: 統合先はアーカイブ済みだが実在しない nonexistent.md へ張り替えた
    const brokenLink = headingBlock(
      entry("ACE-10-1", "統合元本文。", {
        provenance: "> Merged into: [ACE-20-1](nonexistent.md#ace-20-1)（2026-08-01 /ace-refine）",
        status: "merged",
      }),
    );
    const brokenFileCurrent: VerbatimSide = {
      live: new Map(),
      archive: new Map([
        ["ACE-10-1", [brokenLink]],
        ["ACE-20-1", [targetArchived]],
      ]),
      archiveFiles: new Map([
        ["ACE-10-1", ["docs/08-knowledge/playbook/archive/coding.md"]],
        ["ACE-20-1", ["docs/08-knowledge/playbook/archive/coding.md"]],
      ]),
    };
    expect(evaluateVerbatim(baseSide, brokenFileCurrent).mismatches).toHaveLength(1);

    // 拒否 3: 別ファイルへ移った統合先に対してファイル名省略の #ace-20-1 を使った
    const crossFileBareAnchor: VerbatimSide = {
      live: new Map(),
      archive: new Map([
        ["ACE-10-1", [relinkedSameFile]],
        ["ACE-20-1", [targetArchived]],
      ]),
      archiveFiles: new Map([
        ["ACE-10-1", ["docs/08-knowledge/playbook/archive/coding.md"]],
        ["ACE-20-1", ["docs/08-knowledge/playbook/archive/testing.md"]],
      ]),
    };
    expect(evaluateVerbatim(baseSide, crossFileBareAnchor).mismatches).toHaveLength(1);

    // 拒否 4: ./ 付きへの張り替え
    const badDotSlash = headingBlock(
      entry("ACE-10-1", "統合元本文。", {
        provenance: "> Merged into: [ACE-20-1](./coding.md#ace-20-1)（2026-08-01 /ace-refine）",
        status: "merged",
      }),
    );
    const dotSlashCurrent: VerbatimSide = {
      live: new Map(),
      archive: new Map([
        ["ACE-10-1", [badDotSlash]],
        ["ACE-20-1", [targetArchived]],
      ]),
      archiveFiles: new Map([
        ["ACE-10-1", ["docs/08-knowledge/playbook/archive/coding.md"]],
        ["ACE-20-1", ["docs/08-knowledge/playbook/archive/coding.md"]],
      ]),
    };
    expect(evaluateVerbatim(baseSide, dotSlashCurrent).mismatches).toHaveLength(1);
  });

  it("保全済み ID の本文が変わったら不一致", () => {
    const changed = headingBlock(
      entry("ACE-10-1", "書き換えた本文。", {
        provenance: "> Merged into: [ACE-20-1](../coding.md#ace-20-1)",
        status: "merged",
      }),
    );
    const evaluation = evaluateVerbatim(side([live], [live]), side([], [changed]));
    expect(evaluation.mismatches[0]?.reason).toBe("許容差以外の不一致");
  });

  it("変わっていない過去の archive は対象にしない", () => {
    const evaluation = evaluateVerbatim(side([live], [live]), side([live], [live]));
    expect(evaluation.checked).toBe(0);
  });
});

describe("classifyPlaybookFile", () => {
  it("カスタム Playbook 名を live とし、ネストした archive / _archive / dot ディレクトリを除外する", () => {
    expect(classifyPlaybookFile("docs/08-knowledge", "TEAM-PLAYBOOK.md", "docs/08-knowledge/TEAM-PLAYBOOK.md")).toBe(
      "live",
    );
    expect(classifyPlaybookFile("docs/08-knowledge", "PLAYBOOK.md", "docs/08-knowledge/playbook/coding.md")).toBe(
      "live",
    );
    expect(
      classifyPlaybookFile("docs/08-knowledge", "PLAYBOOK.md", "docs/08-knowledge/playbook/backend/api.md"),
    ).toBe("live");
    expect(
      classifyPlaybookFile("docs/08-knowledge", "PLAYBOOK.md", "docs/08-knowledge/playbook/archive/coding.md"),
    ).toBe("archive");
    expect(
      classifyPlaybookFile("docs/08-knowledge", "PLAYBOOK.md", "docs/08-knowledge/playbook/_archive/coding.md"),
    ).toBe("archive");
    expect(
      classifyPlaybookFile("docs/08-knowledge", "PLAYBOOK.md", "docs/08-knowledge/playbook/backend/archive/old.md"),
    ).toBe("ignore");
    expect(
      classifyPlaybookFile("docs/08-knowledge", "PLAYBOOK.md", "docs/08-knowledge/playbook/.hidden/draft.md"),
    ).toBe("ignore");
  });
});

describe("parseVerbatimArgs", () => {
  it("PLAYBOOK と任意の --base だけを受ける", () => {
    expect(parseVerbatimArgs(["playbook.md"])).toEqual({ kind: "check", playbookPath: "playbook.md", base: null });
    expect(parseVerbatimArgs(["--base", "origin/develop", "playbook.md"])).toEqual({
      kind: "check",
      playbookPath: "playbook.md",
      base: "origin/develop",
    });
    expect(parseVerbatimArgs([])).toEqual({ kind: "usage" });
    expect(parseVerbatimArgs(["playbook.md", "--base", "origin/develop:bad"])).toEqual({ kind: "usage" });
  });
});

describe("main（git fixture）", () => {
  it("適用前は照合 0 件で終了する（ネストした archive 配下があっても誤爆しない）", () => {
    const { repo, playbook } = initRepo();
    const nestedArchive = path.join(repo, "docs", "08-knowledge", "playbook", "backend", "archive");
    fs.mkdirSync(nestedArchive, { recursive: true });
    fs.writeFileSync(path.join(nestedArchive, "old.md"), `# old\n\n${entry("ACE-99-1", "隔離。")}`, "utf8");
    commitAll(repo, "nested archive");

    const result = capture(() => main([playbook, "--base", head(repo)]));
    expect(result.stderr).toBe("");
    expect(result.code).toBe(0);
    expect(result.stdout).toBe("verbatim: 不一致 0（照合 0 件）");
  });

  it("複数エントリが並ぶファイルで先頭移動・末尾移動・既存 archive 末尾追記のすべてが通る", () => {
    const twoEntries = `${entry("ACE-10-1", "1件目。")}\n${entry("ACE-20-1", "2件目。")}`;
    const { repo, playbook } = initRepo(twoEntries);
    const knowledge = path.join(repo, "docs", "08-knowledge");
    const existingArchive = entry("ACE-05-1", "既存アーカイブ。", { provenance: "> Archived: 2026-01-15 / 既存" });
    fs.writeFileSync(path.join(knowledge, "playbook", "archive", "coding.md"), `# archive\n\n${existingArchive}`, "utf8");
    commitAll(repo, "with existing archive");
    const base = head(repo);

    // ケース 1: 先頭エントリ ACE-10-1 を既存 archive 末尾へ追記（隣接アンカーと既存 archive 末尾追記を同時検証）
    const movedFirst = entry("ACE-10-1", "1件目。", { provenance: "> Archived: 2026-02-01 / 理由" });
    fs.writeFileSync(
      path.join(knowledge, "playbook", "archive", "coding.md"),
      `# archive\n\n${existingArchive}\n${movedFirst}`,
      "utf8",
    );
    fs.writeFileSync(path.join(knowledge, "playbook", "coding.md"), `# coding\n\n${entry("ACE-20-1", "2件目。")}`, "utf8");
    const res1 = capture(() => main([playbook, "--base", base]));
    expect(res1.stderr).toBe("");
    expect(res1.code).toBe(0);
    expect(res1.stdout).toBe("verbatim: 不一致 0（照合 1 件）");

    // ケース 2: 末尾エントリ ACE-20-1 だけを移す（直前の無変更 ACE-10-1 が誤爆しない）
    const movedSecond = entry("ACE-20-1", "2件目。", { provenance: "> Archived: 2026-02-01 / 理由" });
    fs.writeFileSync(
      path.join(knowledge, "playbook", "archive", "coding.md"),
      `# archive\n\n${existingArchive}\n${movedSecond}`,
      "utf8",
    );
    fs.writeFileSync(path.join(knowledge, "playbook", "coding.md"), `# coding\n\n${entry("ACE-10-1", "1件目。")}`, "utf8");
    const res2 = capture(() => main([playbook, "--base", base]));
    expect(res2.stderr).toBe("");
    expect(res2.code).toBe(0);
    expect(res2.stdout).toBe("verbatim: 不一致 0（照合 1 件）");
  });

  it("live から archive へ移した原文が一致すれば照合 1 件で通る", () => {
    const { repo, playbook } = initRepo();
    const base = head(repo);
    const knowledge = path.join(repo, "docs", "08-knowledge");
    const body = entry("ACE-10-1", "本文の1行目。\n\n本文の2行目。", { provenance: "> Archived: 2026-02-01 / 理由" });
    fs.writeFileSync(path.join(knowledge, "playbook", "archive", "coding.md"), `# archive\n\n${body}`, "utf8");
    fs.writeFileSync(path.join(knowledge, "playbook", "coding.md"), "# coding\n", "utf8");
    const result = capture(() => main([playbook, "--base", base]));
    expect(result.stderr).toBe("");
    expect(result.code).toBe(0);
    expect(result.stdout).toBe("verbatim: 不一致 0（照合 1 件）");
  });

  it("本文が 1 行欠けると ID と差分を出して非 0", () => {
    const { repo, playbook } = initRepo();
    const base = head(repo);
    const knowledge = path.join(repo, "docs", "08-knowledge");
    const body = entry("ACE-10-1", "本文の1行目。", { provenance: "> Archived: 2026-02-01 / 理由" });
    fs.writeFileSync(path.join(knowledge, "playbook", "archive", "coding.md"), `# archive\n\n${body}`, "utf8");
    fs.writeFileSync(path.join(knowledge, "playbook", "coding.md"), "# coding\n", "utf8");
    const result = capture(() => main([playbook, "--base", base]));
    expect(result.code).toBe(1);
    expect(result.stdout).toContain("ACE-10-1");
    expect(result.stdout).toContain("--- base");
    expect(result.stdout).toContain("本文の2行目。");
  });

  it("保全済み ID は既存 archive と比べ、既存 provenance を保った追記だけなら通り、削除すれば非 0", () => {
    const { repo, playbook } = initRepo();
    const knowledge = path.join(repo, "docs", "08-knowledge");
    const original = entry("ACE-10-1", "本文の1行目。\n\n本文の2行目。", {
      provenance: "> Compacted: 2026-02-01（live 側を要約済み。本文の原文は本エントリが正）",
    });
    fs.writeFileSync(path.join(knowledge, "playbook", "archive", "coding.md"), `# archive\n\n${original}`, "utf8");
    commitAll(repo, "archived");
    const base = head(repo);

    const again = entry("ACE-10-1", "本文の1行目。\n\n本文の2行目。", {
      provenance: [
        "> Compacted: 2026-02-01（live 側を要約済み。本文の原文は本エントリが正）",
        "> Archived: 2026-03-01 / 再掲",
      ],
    });
    fs.writeFileSync(path.join(knowledge, "playbook", "archive", "coding.md"), `# archive\n\n${again}`, "utf8");
    fs.writeFileSync(path.join(knowledge, "playbook", "coding.md"), "# coding\n", "utf8");
    const result = capture(() => main([playbook, "--base", base]));
    expect(result.stderr).toBe("");
    expect(result.code).toBe(0);
    expect(result.stdout).toContain("照合 1 件");

    const droppedPrevProv = entry("ACE-10-1", "本文の1行目。\n\n本文の2行目。", {
      provenance: "> Archived: 2026-03-01 / 再掲",
    });
    fs.writeFileSync(path.join(knowledge, "playbook", "archive", "coding.md"), `# archive\n\n${droppedPrevProv}`, "utf8");
    const badResult = capture(() => main([playbook, "--base", base]));
    expect(badResult.code).toBe(1);
    expect(badResult.stdout).toContain("既存 provenance 行が削除または変更されている");
  });

  it("明示指定した Playbook 名（TEAM-PLAYBOOK.md）や非 ASCII パスでも原文照合が働く", () => {
    const repo = fs.mkdtempSync(path.join(os.tmpdir(), "ace-verbatim-custom-"));
    tempDirs.push(repo);
    git(repo, ["init", "-q", "-b", "main"]);
    git(repo, ["config", "user.email", "test@example.invalid"]);
    git(repo, ["config", "user.name", "Test"]);
    const knowledge = path.join(repo, "docs", "08-knowledge");
    fs.mkdirSync(path.join(knowledge, "playbook", "archive"), { recursive: true });
    const customPlaybook = path.join(knowledge, "TEAM-PLAYBOOK.md");
    fs.writeFileSync(customPlaybook, `# Team Playbook\n\n${entry("ACE-10-1", "本体直書き。")}`, "utf8");
    fs.writeFileSync(path.join(knowledge, "playbook", "日本語.md"), `# 日本語\n\n${entry("ACE-20-1", "日本語パス。")}`, "utf8");
    commitAll(repo, "custom base");
    const base = head(repo);

    // 本体直書きを archive へ移さず消すと確実に止まる
    fs.writeFileSync(customPlaybook, "# Team Playbook\n", "utf8");
    const missing = capture(() => main([customPlaybook, "--base", base]));
    expect(missing.code).toBe(1);
    expect(missing.stdout).toContain("ACE-10-1: archive に見出しが無い");

    // 両方を正しく archive へ移すと照合 2 件で通る
    fs.writeFileSync(
      path.join(knowledge, "playbook", "archive", "team.md"),
      `# archive\n\n${entry("ACE-10-1", "本体直書き。", { provenance: "> Archived: 2026-03-01 / 理由" })}\n${entry("ACE-20-1", "日本語パス。", { provenance: "> Archived: 2026-03-01 / 理由" })}`,
      "utf8",
    );
    fs.writeFileSync(path.join(knowledge, "playbook", "日本語.md"), "# 日本語\n", "utf8");
    const ok = capture(() => main([customPlaybook, "--base", base]));
    expect(ok.stderr).toBe("");
    expect(ok.code).toBe(0);
    expect(ok.stdout).toBe("verbatim: 不一致 0（照合 2 件）");
  });

  it("origin/HEAD が無ければ推測せず止まる", () => {
    const { playbook } = initRepo();
    const result = capture(() => main([playbook]));
    expect(result.code).toBe(1);
    expect(result.stderr).toContain("origin/HEAD");
    expect(result.stdout).toBe("");
  });

  it("引数なしは使用方法エラー", () => {
    const result = capture(() => main([]));
    expect(result.code).toBe(2);
    expect(result.stderr).toContain("Usage:");
  });
});

describe("A/D 卒業・休眠在庫アーカイブの verbatim 正規化（ADR-098）", () => {
  it("> Archived: YYYY-MM-DD (graduated: ...) と休眠在庫 provenance を行差として許容する", () => {
    const live = [
      "### ACE-90-1: 上位原則へ吸収された細部指示",
      "",
      "| Category | process | Origin | test |",
      "| Date | 2025-10-01 |",
      "| Helpful | 2 | Harmful | 0 |",
      "| Status | active |",
      "",
      "原則から推論で導出可能になった細部。",
      "",
      "---",
    ].join("\n");
    const graduated = live.replace(
      "### ACE-90-1: 上位原則へ吸収された細部指示\n",
      "### ACE-90-1: 上位原則へ吸収された細部指示\n\n> Archived: 2026-04-01 (graduated: A — 上位原則＋推論で再導出可能)\n",
    );
    const dormant = live.replace(
      "### ACE-90-1: 上位原則へ吸収された細部指示\n",
      "### ACE-90-1: 上位原則へ吸収された細部指示\n\n> Archived: 2026-04-01 / 理由: 休眠在庫・最終活動日から90日以上無活動（/ace-refine）\n",
    );
    expect(normalizeVerbatimBlock(graduated, false)).toBe(normalizeVerbatimBlock(live, false));
    expect(normalizeVerbatimBlock(dormant, false)).toBe(normalizeVerbatimBlock(live, false));
  });
});
