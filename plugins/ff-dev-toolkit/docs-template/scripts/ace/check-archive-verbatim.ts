/**
 * ACE archive の本文を、移動前の原文と照合する。
 *
 * 一意性（見出しが 1 件）では、本文が欠けた・書き換わったことを検知できない。
 * 適用後に、base の live から消えた ID、archive へ新しく追加された ID、
 * および base の archive から本文が変わったか消えた ID を比べる。
 * 通常統合の残す側（live に残したままのカウンター合算・1 文追記）や
 * 別エントリ内のリンク張り替えは対象外とし、作業ツリーが base と同じなら照合 0 件。
 *
 * 比べる塊は見出し行からブロック終端まで（splitEntryBlocks の末尾から次エントリの
 * アンカー行 `<a id="ace-..."></a>` と末尾空行を除いた境界）。見出しより前の
 * アンカー行は含まない。許す差は見出し直後の provenance 行（保全済み ID は既存履歴を
 * 保持した追記のみ。R3-a 手順 5 の Merged into の archive 張り替えは許容）、
 * 統合元の先頭メタ表の Status: merged、ブロック境界の空行だけ。本文途中の空行や
 * コードフェンス内の類似行の欠落・改変は不一致。
 *
 * 読み取りは PLAYBOOK があるリポジトリに対して行い、GIT_* は外す。
 * 作業ツリーは読取り境界、base の blob も同じ容量上限を超えたら止まる。
 * 実行例: npx --yes tsx docs-template/scripts/ace/check-archive-verbatim.ts docs/08-knowledge/PLAYBOOK.md --base origin/develop
 */
import { execFileSync } from "node:child_process";
import * as fs from "node:fs";
import * as path from "node:path";
import { discoverArchiveFiles } from "./check-archive-links";
import {
  ENTRY_ANCHOR_LINE_PATTERN,
  PLAYBOOK_ARCHIVE_DIR_NAMES,
  discoverPlaybookSubfiles,
  isDirectExecution,
} from "./check-category-size";
import { extractMetaFields, isLiveMergedIntoHref, splitEntryBlocks } from "./check-refine-invariants";
import {
  KNOWLEDGE_READ_MAX_BYTES,
  knowledgeInputExists,
  knowledgeReaderForSelection,
  type KnowledgeReadBoundary,
} from "./knowledge-read-boundary";

const EXIT_OK = 0;
const EXIT_RUNTIME_ERROR = 1;
const EXIT_USAGE_ERROR = 2;

/** `git rev-parse` / `symbolic-ref` 等の単一行出力用バッファ上限（16 KiB） */
const GIT_SMALL_MAX_BUFFER_BYTES = 16 * 1024;
/** `git ls-tree -r -z` の出力用バッファ上限（8 MiB） */
const GIT_TREE_LIST_MAX_BUFFER_BYTES = 8 * 1024 * 1024;

const USAGE =
  "Usage: npx --yes tsx docs-template/scripts/ace/check-archive-verbatim.ts <path/to/PLAYBOOK.md> [--base <ref>]";

const PROVENANCE_LINE = /^>\s*(?:Archived|Merged into|Compacted):/u;
const MERGED_INTO_LINE = /^>\s*Merged into:/u;
const MERGED_INTO_LINK = /^(>\s*Merged into:\s*\[)([^\]]+)(\]\()([^)]+)(\).*)$/u;
const STATUS_CELL = /(\|\s*(?:\*\*)?(?:Status|ステータス|status|状態)(?:\*\*)?\s*\|)\s*[^|\n]+?\s*(\|)/u;
const META_TABLE_LINE = /^\s*\|/u;
const DIRECT_ARCHIVE = /^playbook\/(?:archive|_archive)\/[^/]+\.md$/u;

export type VerbatimArgs =
  | { readonly kind: "check"; readonly playbookPath: string; readonly base: string | null }
  | { readonly kind: "usage" };

export type VerbatimMismatch = Readonly<{
  readonly id: string;
  readonly reason: string;
  readonly diff: string | null;
}>;

export type VerbatimSide = Readonly<{
  readonly live: ReadonlyMap<string, readonly string[]>;
  readonly archive: ReadonlyMap<string, readonly string[]>;
  /** 各 archive ID のファイルパス（basename 比較による R3-a 手順 5 リンク張り替え照合用。省略時はファイル名一致を省略） */
  readonly archiveFiles?: ReadonlyMap<string, readonly string[]>;
}>;

export type VerbatimEvaluation = Readonly<{
  readonly checked: number;
  readonly mismatches: readonly VerbatimMismatch[];
}>;

type VerbatimParts = Readonly<{
  readonly heading: string;
  readonly leadingProvenance: readonly string[];
  readonly metaTable: readonly string[];
  readonly body: readonly string[];
  readonly hasTrailingHr: boolean;
}>;

type GitResult = Readonly<{ status: number; stdout: string; stderr: string }>;

export function parseVerbatimArgs(argv: readonly string[]): VerbatimArgs {
  const positionals: string[] = [];
  let base: string | null = null;
  for (let index = 0; index < argv.length; index += 1) {
    const arg = argv[index];
    if (arg === undefined) return { kind: "usage" };
    if (arg === "--base") {
      const value = argv[index + 1];
      if (value === undefined || !isSafeRef(value) || base !== null) return { kind: "usage" };
      base = value;
      index += 1;
      continue;
    }
    if (arg.startsWith("-")) return { kind: "usage" };
    positionals.push(arg);
  }
  if (positionals.length !== 1) return { kind: "usage" };
  const playbookPath = positionals[0];
  if (playbookPath === undefined) return { kind: "usage" };
  return { kind: "check", playbookPath, base };
}

function isSafeRef(ref: string): boolean {
  return ref !== "" && !ref.startsWith("-") && !/[\s:]/u.test(ref);
}

/**
 * `splitEntryBlocks` は次の見出しの直前までを返すため、次エントリに属する
 * アンカー行（`<a id="ace-..."></a>`）と末尾空行が直前ブロックの末尾に混ざる。
 * 変更検出と原文照合の両方で同じ境界を使うため、切り出し直後に取り除く。
 */
export function stripTrailingEntryBoundary(block: string): string {
  const lines = block.replace(/\r\n/gu, "\n").split("\n");
  while (lines.length > 0 && lines[lines.length - 1]?.trim() === "") lines.pop();
  while (lines.length > 0 && ENTRY_ANCHOR_LINE_PATTERN.test(lines[lines.length - 1] ?? "")) {
    lines.pop();
    while (lines.length > 0 && lines[lines.length - 1]?.trim() === "") lines.pop();
  }
  return lines.join("\n");
}

function parseVerbatimParts(block: string): VerbatimParts {
  const lines = stripTrailingEntryBoundary(block).split("\n");
  while (lines.length > 0 && lines[0]?.trim() === "") lines.shift();
  if (lines.length === 0) {
    return { heading: "", leadingProvenance: [], metaTable: [], body: [], hasTrailingHr: false };
  }
  let cursor = 0;
  let heading = "";
  if (/^### /u.test(lines[0] ?? "")) {
    heading = lines[0] ?? "";
    cursor = 1;
  }
  const leadingProvenance: string[] = [];
  while (cursor < lines.length) {
    const line = lines[cursor] ?? "";
    if (line.trim() === "") {
      cursor += 1;
      continue;
    }
    if (PROVENANCE_LINE.test(line)) {
      leadingProvenance.push(line.trimEnd());
      cursor += 1;
      continue;
    }
    break;
  }
  const metaTable: string[] = [];
  while (cursor < lines.length && META_TABLE_LINE.test(lines[cursor] ?? "")) {
    metaTable.push(lines[cursor] ?? "");
    cursor += 1;
  }
  const body = lines.slice(cursor);
  while (body.length > 0 && body[body.length - 1]?.trim() === "") body.pop();
  let hasTrailingHr = false;
  if (body.length > 0 && body[body.length - 1]?.trim() === "---") {
    hasTrailingHr = true;
    body.pop();
    while (body.length > 0 && body[body.length - 1]?.trim() === "") body.pop();
  }
  return { heading, leadingProvenance, metaTable, body, hasTrailingHr };
}

export function shouldCanonicalizeStatus(block: string): boolean {
  const parts = parseVerbatimParts(block);
  const hasPointer = parts.leadingProvenance.some((line) => MERGED_INTO_LINE.test(line));
  if (!hasPointer) return false;
  return extractMetaFields(parts.metaTable.join("\n")).Status === "merged";
}

/**
 * 見出し直後の provenance 領域と境界の空行だけを落とす。
 * 本文（コードフェンス含む）の途中の空行や `> Archived:` / `| Status |` 例示は残す。
 * Status セルの正規化は、呼び出し側が許すときに先頭メタ表に対してだけ行う。
 */
export function normalizeVerbatimBlock(block: string, canonicalizeStatus: boolean): string {
  const parts = parseVerbatimParts(block);
  const metaTable = canonicalizeStatus
    ? parts.metaTable.map((line) => line.replace(STATUS_CELL, "$1 STATUS $2"))
    : parts.metaTable;
  const out: string[] = [];
  if (parts.heading !== "") out.push(parts.heading);
  out.push(...metaTable);
  out.push(...parts.body);
  if (parts.hasTrailingHr) out.push("---");
  return out.join("\n");
}

function escapeRegExp(value: string): string {
  return value.replace(/[.*+?^${}()|[\]\\]/gu, "\\$&");
}

type MergedRelinkContext = Readonly<{
  readonly sourceId: string;
  readonly current: VerbatimSide;
}>;

/**
 * R3-a 手順 5: 過去の統合先をアーカイブするとき、既存 archive の統合元にある
 * `> Merged into: [ACE-YYY](../<cat>.md#ace-yyy)` を `<cat>.md#ace-yyy` または `#ace-yyy`
 * へ付け替える正当な操作だけを許容する（`./` 付き・別 ID・注記改変・live 残存・
 * 実在しない archive ファイルへの張り替えは不許可）。
 */
function isAllowedMergedIntoRelink(
  baseLine: string,
  currentLine: string,
  context: MergedRelinkContext,
): boolean {
  const baseMatch = baseLine.match(MERGED_INTO_LINK);
  const currentMatch = currentLine.match(MERGED_INTO_LINK);
  if (!baseMatch || !currentMatch) return false;
  const [, basePrefix, baseTarget, baseMid, baseHref, baseSuffix] = baseMatch;
  const [, currentPrefix, currentTarget, currentMid, currentHref, currentSuffix] = currentMatch;
  if (
    baseTarget === undefined ||
    baseHref === undefined ||
    currentHref === undefined ||
    basePrefix !== currentPrefix ||
    baseTarget !== currentTarget ||
    baseMid !== currentMid ||
    baseSuffix !== currentSuffix
  ) {
    return false;
  }
  if (!isLiveMergedIntoHref(baseHref, baseTarget)) return false;
  // 統合先が実際に live から離れて archive へちょうど 1 件移っていることを要求する
  const targetLive = context.current.live.get(baseTarget) ?? [];
  const targetArchive = context.current.archive.get(baseTarget) ?? [];
  if (targetLive.length > 0 || targetArchive.length !== 1) return false;

  const anchor = `ace-${baseTarget.slice("ACE-".length).toLowerCase()}`;
  const parsed = currentHref.match(new RegExp(String.raw`^([\w-]+\.md)?#${escapeRegExp(anchor)}$`, "u"));
  if (!parsed) return false;
  const targetFileName = parsed[1];
  const archiveFiles = context.current.archiveFiles;
  if (archiveFiles !== undefined) {
    const sourcePaths = archiveFiles.get(context.sourceId) ?? [];
    const targetPaths = archiveFiles.get(baseTarget) ?? [];
    if (sourcePaths.length !== 1 || targetPaths.length !== 1) return false;
    const sourceFile = sourcePaths[0];
    const targetFile = targetPaths[0];
    if (sourceFile === undefined || targetFile === undefined) return false;
    if (targetFileName === undefined) {
      return path.posix.basename(sourceFile) === path.posix.basename(targetFile);
    }
    return targetFileName === path.posix.basename(targetFile);
  }
  return true;
}

function provenanceLinesPreserved(
  baseProvenance: readonly string[],
  currentProvenance: readonly string[],
  context: MergedRelinkContext,
): boolean {
  let cursor = 0;
  for (const baseLine of baseProvenance) {
    let matched = false;
    while (cursor < currentProvenance.length) {
      const candidate = currentProvenance[cursor];
      cursor += 1;
      if (
        candidate === baseLine ||
        (candidate !== undefined && isAllowedMergedIntoRelink(baseLine, candidate, context))
      ) {
        matched = true;
        break;
      }
    }
    if (!matched) return false;
  }
  return true;
}

function textsKey(texts: readonly string[]): string {
  return texts.map(stripTrailingEntryBoundary).sort().join("\n\u0000");
}

function sameTexts(left: readonly string[], right: readonly string[]): boolean {
  return textsKey(left) === textsKey(right);
}

function lineDiff(base: string, archive: string): string {
  const left = base.split("\n");
  const right = archive.split("\n");
  const lines = ["--- base", "+++ archive"];
  const length = Math.max(left.length, right.length);
  for (let index = 0; index < length; index += 1) {
    const before = left[index];
    const after = right[index];
    if (before === after) {
      if (before !== undefined) lines.push(` ${before}`);
      continue;
    }
    if (before !== undefined) lines.push(`-${before}`);
    if (after !== undefined) lines.push(`+${after}`);
  }
  return lines.join("\n");
}

/**
 * 対象は「base の live から消えた ID」「archive へ新しく追加された ID」
 * 「base の archive から変わったか消えた ID」。
 * live に増えただけの ID や、live に残ったままの更新（通常統合の残す側の
 * カウンター合算・1 文追記、R3-a/R3-c 手順 5 のリンク張り替え）は対象にしない。
 * base の archive に ID があるときはそちらを原文にする（保全済みの再アーカイブ）。
 */
export function evaluateVerbatim(base: VerbatimSide, current: VerbatimSide): VerbatimEvaluation {
  const ids = new Set<string>([
    ...base.live.keys(),
    ...base.archive.keys(),
    ...current.live.keys(),
    ...current.archive.keys(),
  ]);
  const mismatches: VerbatimMismatch[] = [];
  let checked = 0;
  for (const id of [...ids].sort()) {
    const baseLive = base.live.get(id) ?? [];
    const baseArchive = base.archive.get(id) ?? [];
    const currentLive = current.live.get(id) ?? [];
    const currentArchive = current.archive.get(id) ?? [];
    const liveRemoved = baseLive.length > 0 && currentLive.length === 0;
    const archiveChanged = baseArchive.length > 0 && !sameTexts(baseArchive, currentArchive);
    const newArchive = baseArchive.length === 0 && currentArchive.length > 0;
    if (!liveRemoved && !archiveChanged && !newArchive) continue;
    checked += 1;
    const mismatch = compareTarget(id, baseLive, baseArchive, currentArchive, current);
    if (mismatch !== null) mismatches.push(mismatch);
  }
  return { checked, mismatches };
}

function compareTarget(
  id: string,
  baseLive: readonly string[],
  baseArchive: readonly string[],
  currentArchive: readonly string[],
  currentSide: VerbatimSide,
): VerbatimMismatch | null {
  if (baseArchive.length > 1) {
    return { id, reason: `base の archive 見出しが ${baseArchive.length} 件（一意でない）`, diff: null };
  }
  if (currentArchive.length > 1) {
    return { id, reason: `archive の見出しが ${currentArchive.length} 件（一意でない）`, diff: null };
  }
  if (currentArchive.length === 0) {
    return { id, reason: "archive に見出しが無い", diff: null };
  }
  const current = currentArchive[0];
  if (current === undefined) return { id, reason: "archive に見出しが無い", diff: null };
  let original: string | null = null;
  if (baseArchive.length === 1) {
    original = baseArchive[0] ?? null;
  } else if (baseLive.length === 1) {
    original = baseLive[0] ?? null;
  } else if (baseLive.length > 1) {
    return { id, reason: `base の live 見出しが ${baseLive.length} 件（一意でない）`, diff: null };
  }
  if (original === null) return { id, reason: "base の live に原文が無い", diff: null };
  const canonicalize = shouldCanonicalizeStatus(current);
  const normalizedBase = normalizeVerbatimBlock(original, canonicalize);
  const normalizedArchive = normalizeVerbatimBlock(current, canonicalize);
  if (normalizedBase !== normalizedArchive) {
    return {
      id,
      reason: "許容差以外の不一致",
      diff: lineDiff(normalizedBase, normalizedArchive),
    };
  }
  const baseParts = parseVerbatimParts(original);
  const currentParts = parseVerbatimParts(current);
  if (!provenanceLinesPreserved(baseParts.leadingProvenance, currentParts.leadingProvenance, { sourceId: id, current: currentSide })) {
    return {
      id,
      reason: "既存 provenance 行が削除または変更されている",
      diff: lineDiff(
        baseParts.leadingProvenance.join("\n"),
        currentParts.leadingProvenance.join("\n"),
      ),
    };
  }
  return null;
}

export function formatVerbatimReport(evaluation: VerbatimEvaluation): string {
  const lines = [`verbatim: 不一致 ${evaluation.mismatches.length}（照合 ${evaluation.checked} 件）`];
  for (const mismatch of evaluation.mismatches) {
    lines.push(`- ${mismatch.id}: ${mismatch.reason}`);
    if (mismatch.diff !== null) lines.push(mismatch.diff);
  }
  return lines.join("\n");
}

function gitEnv(): NodeJS.ProcessEnv {
  const env: NodeJS.ProcessEnv = {};
  for (const [key, value] of Object.entries(process.env)) {
    if (value !== undefined && !key.startsWith("GIT_")) env[key] = value;
  }
  return env;
}

function runGit(repo: string, args: readonly string[], maxBuffer: number): GitResult {
  try {
    const stdout = execFileSync("git", ["-C", repo, ...args], {
      encoding: "utf8",
      env: gitEnv(),
      maxBuffer,
      stdio: ["ignore", "pipe", "pipe"],
      windowsHide: true,
    });
    return { status: 0, stdout, stderr: "" };
  } catch (error: unknown) {
    const err = error as NodeJS.ErrnoException & { status?: number; stdout?: string | Buffer; stderr?: string | Buffer };
    if (err.code === "ENOENT") {
      throw new Error("git コマンドが見つかりません（git をインストールしてください）");
    }
    const message = err.message ?? "";
    if (err.code === "ERR_CHILD_PROCESS_STDIO_MAXBUFFER" || /maxBuffer/u.test(message)) {
      throw new Error("input-too-large");
    }
    const stdout = typeof err.stdout === "string" ? err.stdout : "";
    const stderr = typeof err.stderr === "string" ? err.stderr : message;
    return { status: typeof err.status === "number" ? err.status : 1, stdout, stderr };
  }
}

function realPathOrFail(target: string): string {
  try {
    return fs.realpathSync.native(target);
  } catch (error: unknown) {
    const message = error instanceof Error ? error.message : String(error);
    throw new Error(`パスを解決できません: ${target}: ${message}`);
  }
}

function repoRootOf(playbookPath: string): string {
  const result = runGit(
    path.dirname(path.resolve(playbookPath)),
    ["rev-parse", "--show-toplevel"],
    GIT_SMALL_MAX_BUFFER_BYTES,
  );
  if (result.status !== 0 || result.stdout.trim() === "") {
    throw new Error("PLAYBOOK が git リポジトリ内にありません");
  }
  return realPathOrFail(result.stdout.trim());
}

function resolveDefaultBase(repo: string): string {
  const result = runGit(
    repo,
    ["symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD"],
    GIT_SMALL_MAX_BUFFER_BYTES,
  );
  const ref = result.stdout.trim();
  if (result.status !== 0 || !ref.startsWith("origin/")) {
    throw new Error("origin/HEAD を解決できません（--base を指定してください）");
  }
  return ref;
}

function toPosix(value: string): string {
  return value.split(path.sep).join("/");
}

/**
 * リポジトリ直下からの POSIX 相対パス。
 * `git rev-parse --show-toplevel` は物理パスを返す（macOS の `/private/var` 等）ため、
 * 対象ファイルの親ディレクトリも `realpathSync.native` で揃えてから比較する。
 */
function repoRelative(repoReal: string, file: string): string {
  const resolved = path.resolve(file);
  const physicalFile = path.join(realPathOrFail(path.dirname(resolved)), path.basename(resolved));
  const rel = path.relative(repoReal, physicalFile);
  if (rel === ".." || rel.startsWith(`..${path.sep}`) || path.isAbsolute(rel)) {
    throw new Error(`PLAYBOOK がリポジトリの外です: ${file}`);
  }
  return toPosix(rel);
}

/**
 * base / current 共通のファイル分類。
 * `discoverPlaybookSubfiles` と同じ規則で、明示指定した Playbook 名（`PLAYBOOK.md` 以外も含む）を live とし、
 * 深さを問わず `.` 始まりディレクトリと `PLAYBOOK_ARCHIVE_DIR_NAMES`（`archive` / `_archive`）配下を live から外す。
 */
export function classifyPlaybookFile(
  knowledgeRel: string,
  playbookFileName: string,
  rel: string,
): "live" | "archive" | "ignore" {
  const knowledge = knowledgeRel === "." ? "" : knowledgeRel.replace(/\/$/u, "");
  let rest: string | null;
  if (knowledge === "") rest = rel;
  else if (rel === knowledge) rest = "";
  else if (rel.startsWith(`${knowledge}/`)) rest = rel.slice(knowledge.length + 1);
  else rest = null;
  if (rest === null) return "ignore";
  if (DIRECT_ARCHIVE.test(rest)) return "archive";
  if (rest === playbookFileName) return "live";
  if (rest.startsWith("playbook/") && rest.endsWith(".md")) {
    const dirSegments = rest.slice("playbook/".length).split("/").slice(0, -1);
    if (
      dirSegments.some(
        (segment) => segment.startsWith(".") || PLAYBOOK_ARCHIVE_DIR_NAMES.includes(segment),
      )
    ) {
      return "ignore";
    }
    return "live";
  }
  return "ignore";
}

function blocksAndFilesById(files: ReadonlyMap<string, string>): {
  readonly blocks: Map<string, string[]>;
  readonly filesById: Map<string, string[]>;
} {
  const blocks = new Map<string, string[]>();
  const filesById = new Map<string, string[]>();
  for (const [file, content] of [...files.entries()].sort(([left], [right]) => left.localeCompare(right))) {
    for (const block of splitEntryBlocks(content, file)) {
      const list = blocks.get(block.id) ?? [];
      list.push(stripTrailingEntryBoundary(block.text));
      blocks.set(block.id, list);
      const fileList = filesById.get(block.id) ?? [];
      fileList.push(file);
      filesById.set(block.id, fileList);
    }
  }
  return { blocks, filesById };
}

function blocksById(files: ReadonlyMap<string, string>): Map<string, string[]> {
  return blocksAndFilesById(files).blocks;
}

function readCurrent(file: string, reader: KnowledgeReadBoundary): string {
  return reader.read(file).replace(/\r\n/gu, "\n");
}

function showBlob(repo: string, ref: string, rel: string): string {
  const result = runGit(repo, ["show", `${ref}:${rel}`], KNOWLEDGE_READ_MAX_BYTES + 1);
  if (result.status !== 0) {
    throw new Error(`base の原文を読めません: ${rel}: ${result.stderr.trim()}`);
  }
  if (Buffer.byteLength(result.stdout, "utf8") > KNOWLEDGE_READ_MAX_BYTES) {
    throw new Error(`input-too-large: ${rel}`);
  }
  return result.stdout.replace(/\r\n/gu, "\n");
}

function collectSide(
  files: ReadonlyMap<string, string>,
  knowledgeRel: string,
  playbookFileName: string,
  kind: "live" | "archive",
): Map<string, string> {
  const selected = new Map<string, string>();
  for (const [rel, text] of files) {
    if (classifyPlaybookFile(knowledgeRel, playbookFileName, rel) === kind) selected.set(rel, text);
  }
  return selected;
}

function currentArchiveFiles(playbookPath: string, reader: KnowledgeReadBoundary): string[] {
  const files = [...discoverArchiveFiles(playbookPath, reader)];
  const legacy = path.join(path.dirname(playbookPath), "playbook", "_archive");
  if (!knowledgeInputExists(legacy)) return files;
  reader.directory(legacy);
  for (const entry of fs.readdirSync(legacy)) {
    if (!entry.endsWith(".md")) continue;
    const file = path.join(legacy, entry);
    reader.authorize(file);
    files.push(file);
  }
  return files.sort();
}

export function resolveBaseCommit(repoReal: string, base: string): string {
  const verified = runGit(
    repoReal,
    ["rev-parse", "--verify", "--quiet", `${base}^{commit}`],
    GIT_SMALL_MAX_BUFFER_BYTES,
  );
  const sha = verified.stdout.trim();
  if (verified.status !== 0 || sha === "") {
    throw new Error(`base を解決できません: ${base}`);
  }
  return sha;
}

export function checkArchiveVerbatim(input: {
  readonly repo: string;
  readonly playbookPath: string;
  readonly base: string;
  readonly reader: KnowledgeReadBoundary;
}): VerbatimEvaluation {
  const repoReal = realPathOrFail(input.repo);
  // ref 名のまま ls-tree と git show を分けると、途中の fetch で ref が進んだときに
  // パス一覧と blob が別のコミットを参照する。単一の解決済みコミット SHA へ固定する。
  const baseCommit = resolveBaseCommit(repoReal, input.base);
  const playbookAbs = path.resolve(input.playbookPath);
  const playbookRel = repoRelative(repoReal, playbookAbs);
  const knowledgeRel = path.posix.dirname(playbookRel);
  const playbookFileName = path.posix.basename(playbookRel);
  const lsArgs =
    knowledgeRel === "."
      ? ["ls-tree", "-r", "-z", "--name-only", baseCommit]
      : ["ls-tree", "-r", "-z", "--name-only", baseCommit, "--", knowledgeRel];
  const listed = runGit(repoReal, lsArgs, GIT_TREE_LIST_MAX_BUFFER_BYTES);
  if (listed.status !== 0) {
    throw new Error(`base の一覧を読めません: ${baseCommit}: ${listed.stderr.trim()}`);
  }
  const baseFiles = new Map<string, string>();
  for (const rel of listed.stdout.split("\0")) {
    if (rel === "" || classifyPlaybookFile(knowledgeRel, playbookFileName, rel) === "ignore") continue;
    baseFiles.set(rel, showBlob(repoReal, baseCommit, rel));
  }
  const currentFiles = new Map<string, string>();
  const currentPaths = [
    playbookAbs,
    ...discoverPlaybookSubfiles(playbookAbs, input.reader),
    ...currentArchiveFiles(playbookAbs, input.reader),
  ];
  for (const file of currentPaths) {
    currentFiles.set(repoRelative(repoReal, file), readCurrent(file, input.reader));
  }
  const baseArchiveData = blocksAndFilesById(collectSide(baseFiles, knowledgeRel, playbookFileName, "archive"));
  const currentArchiveData = blocksAndFilesById(collectSide(currentFiles, knowledgeRel, playbookFileName, "archive"));
  const baseSide: VerbatimSide = {
    live: blocksById(collectSide(baseFiles, knowledgeRel, playbookFileName, "live")),
    archive: baseArchiveData.blocks,
    archiveFiles: baseArchiveData.filesById,
  };
  const currentSide: VerbatimSide = {
    live: blocksById(collectSide(currentFiles, knowledgeRel, playbookFileName, "live")),
    archive: currentArchiveData.blocks,
    archiveFiles: currentArchiveData.filesById,
  };
  return evaluateVerbatim(baseSide, currentSide);
}

export function main(argv: readonly string[] = process.argv.slice(2)): number {
  const parsed = parseVerbatimArgs(argv);
  if (parsed.kind === "usage") {
    console.error(USAGE);
    return EXIT_USAGE_ERROR;
  }
  if (!fs.existsSync(parsed.playbookPath) || !fs.statSync(parsed.playbookPath).isFile()) {
    console.error(`ERROR: PLAYBOOK ファイルが見つかりません: ${parsed.playbookPath}`);
    return EXIT_USAGE_ERROR;
  }
  try {
    const repo = repoRootOf(parsed.playbookPath);
    const base = parsed.base ?? resolveDefaultBase(repo);
    const baseCommit = resolveBaseCommit(repo, base);
    const reader = knowledgeReaderForSelection(parsed.playbookPath);
    const evaluation = checkArchiveVerbatim({
      repo,
      playbookPath: parsed.playbookPath,
      base: baseCommit,
      reader,
    });
    console.log(formatVerbatimReport(evaluation));
    return evaluation.mismatches.length === 0 ? EXIT_OK : EXIT_RUNTIME_ERROR;
  } catch (error: unknown) {
    const message = error instanceof Error ? error.message : String(error);
    console.error(`ERROR: ${message}`);
    return EXIT_RUNTIME_ERROR;
  }
}

if (isDirectExecution(import.meta.url, process.argv[1])) {
  process.exitCode = main();
}
