#!/usr/bin/env bash
# 空振り検出: mutation-harness.sh（15 件、対照 62 件 pass）で一時領域拒否外し・symlink 物理解決外し・-ef 同一性外し・git worktree add 失敗握り潰し・ゲート失敗 rc 握り潰し・gate-record 未生成許可・形式外 gate-record 許可・worktree 外 symlink npm ci 許可・GIT_WORK_TREE 継承・FF_DEV_TOOLKIT_ROOT 継承外し・MSYS longpaths 外し・FF_GATE_RECORD=0 許可・既存記録上書き許可・MSYS UNC 先頭 // 潰しの 14 件が赤（detected 14）、コメント変更 1 件が緑（green-ok 1 / SURVIVED 0）を実測。
#
# tests/clean-gate: clean な detached worktree でゲートを回し gate-record を返す 1 コマンド入口
# （scripts/finish.sh clean-gate / scripts/lib/finish-clean-gate.sh、Issue `#3074`）の振る舞い契約。
#
# 実ネットワーク・課金・実 npm レジストリには出ない（npm は PATH 上の stub）。
# git / awk / sed / 一時領域不在は skip ではなく赤（fail-closed）。

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
PLUGIN_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
FINISH="$PLUGIN_ROOT/scripts/finish.sh"
CG_LIB="$PLUGIN_ROOT/scripts/lib/finish-clean-gate.sh"
RECORD_HEAD="$PLUGIN_ROOT/scripts/record-gate-head.sh"
CHECK_FRESH="$PLUGIN_ROOT/scripts/check-merge-freshness.sh"

# shellcheck source=../lib/git-fixture.sh
. "$SCRIPT_DIR/../lib/git-fixture.sh"

for f in "$FINISH" "$CG_LIB" "$RECORD_HEAD" "$CHECK_FRESH"; do
  [ -f "$f" ] || { echo "✗ 必須ファイルが見つかりません: $f" >&2; exit 1; }
done
for dep in git awk sed tr mktemp; do
  command -v "$dep" >/dev/null 2>&1 || { echo "✗ ${dep} が無いため検証できません（skip ではなく赤）" >&2; exit 1; }
done

# 正常系の作業領域は一時領域（TMPDIR / /tmp / /private/tmp / /var/tmp / /private/var/tmp）と
# 本リポジトリの外側に置く（ACE-2542-1: 境界が拒否する領域に正常系 fixture を置かない）。
REPO_TOP="$(git -C "$PLUGIN_ROOT" rev-parse --show-toplevel 2>/dev/null || true)"
[ -z "$REPO_TOP" ] || REPO_TOP="$(CDPATH='' cd -P -- "$REPO_TOP" && pwd -P)"

is_forbidden_base() {
  local p="$1" b=""
  for b in "/tmp" "/private/tmp" "/var/tmp" "/private/var/tmp" "${TMPDIR:-}" "${REPO_TOP:-}"; do
    [ -n "$b" ] || continue
    while [ "$b" != "/" ] && [ "${b%/}" != "$b" ]; do b="${b%/}"; done
    if [ -d "$b" ]; then
      b="$(CDPATH='' cd -P -- "$b" && pwd -P)"
    fi
    if [ "$p" = "$b" ]; then return 0; fi
    case "$p" in
      "${b}/"*) return 0 ;;
    esac
  done
  return 1
}

WORK_PARENT=""
for cand in "${HOME:-}/.config/ff-dev-toolkit/tmp" "${HOME:-}/.cache" "${HOME:-}"; do
  [ -n "$cand" ] || continue
  case "$cand" in /*) ;; *) continue ;; esac
  if mkdir -p -- "$cand" 2>/dev/null; then
    cand_p="$(CDPATH='' cd -P -- "$cand" 2>/dev/null && pwd -P)" || continue
    if ! is_forbidden_base "$cand_p" && [ -w "$cand_p" ]; then
      WORK_PARENT="$cand_p"
      break
    fi
  fi
done
if [ -z "$WORK_PARENT" ]; then
  echo "✗ 一時領域・リポジトリ外の書き込み可能なテスト作業親を確保できません（skip ではなく赤）" >&2
  exit 1
fi

if _work_tmp="$(mktemp -d "${WORK_PARENT}/ff-clean-gate-test.XXXXXX" 2>&1)" && [ -d "$_work_tmp" ]; then
  WORK="$(CDPATH='' cd -P -- "$_work_tmp" && pwd -P)"
else
  echo "✗ テスト作業ディレクトリを作成できません: ${_work_tmp}" >&2
  exit 1
fi

REACHED_END=0
cleanup() {
  local rc=$?
  local r wt
  for r in "$WORK/repo" "$WORK/repo-nomcp" "$WORK/repo-unborn" "$WORK/repo-standalone" "$WORK/repo-nolock" "$WORK/repo-detached"; do
    if [ -d "$r/.git" ]; then
      while IFS= read -r wt; do
        [ -n "$wt" ] || continue
        [ "$wt" = "$r" ] && continue
        git -C "$r" worktree remove --force "$wt" >/dev/null 2>&1 || true
      done < <(git -C "$r" worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p')
    fi
  done
  rm -rf "$WORK"
  # 変異注入で一時領域拒否が外された回に万一作られた専用テスト名だけを掃除する
  rm -rf "/tmp/ff-cg-bad-state-$$" "/tmp/ff-cg-reject-tmp-$$" "/var/tmp/ff-cg-reject-vartmp-$$" \
    "/tmp/ff-cg-sub-wt-$$" "/tmp/ff-cg-nested-wt-$$" "/tmp/ff-cg-case-$$" 2>/dev/null || true
  if [ "$rc" -eq 0 ] && [ "$REACHED_END" -ne 1 ]; then
    echo "✗ clean-gate: 最後まで到達しませんでした（途中で中断）" >&2
    rc=1
  fi
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' HUP INT TERM

PASS=0
FAIL=0
ok() { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1" >&2; FAIL=$((FAIL + 1)); }

has_line() { # <text> <行頭一致の針>
  awk -v n="$2" 'index($0, n) == 1 { f = 1 } END { exit f ? 0 : 1 }' <<<"$1"
}
has_text() { # <text> <部分一致の針>
  awk -v n="$2" 'index($0, n) { f = 1 } END { exit f ? 0 : 1 }' <<<"$1"
}
get_kv() { # <text> <KEY>
  awk -v k="${2}=" 'index($0, k) == 1 { print substr($0, length(k) + 1); exit }' <<<"$1"
}

echo "== C0. 静的契約 =="
if bash -n "$FINISH" && bash -n "$CG_LIB"; then
  ok "C0a: finish.sh と finish-clean-gate.sh が bash -n を通る"
else
  bad "C0a: bash -n に失敗しました"
fi

rc=0
direct_out="$(bash "$CG_LIB" 2>&1)" || rc=$?
if [ "$rc" -eq 2 ] && has_text "$direct_out" "finish.sh clean-gate から読み込んでください"; then
  ok "C0b: finish-clean-gate.sh の直接実行は rc=2 で拒否される"
else
  bad "C0b: 直接実行の拒否が成立しない (rc=${rc}): ${direct_out}"
fi

rc=0
help_out="$(env -u FF_DEV_TOOLKIT_ROOT -u CLAUDE_PLUGIN_ROOT -u GROK_PLUGIN_ROOT bash "$FINISH" clean-gate --help 2>&1)" || rc=$?
if [ "$rc" -eq 2 ] && has_text "$help_out" "finish.sh clean-gate"; then
  ok "C0c: clean-gate --help が Usage に finish.sh clean-gate を出力する"
else
  bad "C0c: Usage に clean-gate が無い (rc=${rc}): ${help_out}"
fi

if awk '!/^[[:space:]]*#/ && /<</ { f = 1 } END { exit f ? 1 : 0 }' "$CG_LIB"; then
  ok "C0d: finish-clean-gate.sh の非コメント行に here-doc / here-string が無い"
else
  bad "C0d: finish-clean-gate.sh に << が含まれている（read-only 制約違反）"
fi

# ── 共通 stub と隔離 fixture リポジトリ構築 ─────────────────────────────────
STUB_BIN="$WORK/stub-bin"
mkdir -p "$STUB_BIN"
NPM_LOG="$WORK/npm-calls.log"
cat > "$STUB_BIN/npm" <<'NPMSTUB'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "${CG_STUB_NPM_LOG:?}"
if [ "${CG_STUB_NPM_FAIL:-0}" = "1" ]; then
  echo "stub npm ci failure" >&2
  exit 1
fi
prefix=""
while [ $# -gt 0 ]; do
  case "$1" in
    --prefix) prefix="$2"; shift 2 ;;
    *) shift ;;
  esac
done
[ -n "$prefix" ] || { echo "missing --prefix" >&2; exit 1; }
mkdir -p "${prefix}/node_modules/.bin"
printf 'installed\n' > "${prefix}/node_modules/.installed"
exit 0
NPMSTUB
chmod +x "$STUB_BIN/npm"

REPO="$WORK/repo"
ff_git_fixture_init "$REPO"
git -C "$REPO" checkout -q -b "feature/#3074-test"
mkdir -p "$REPO/plugins/ff-dev-toolkit/mcp" "$REPO/plugins/ff-dev-toolkit/tests" "$REPO/plugins/ff-dev-toolkit/scripts"
printf 'node_modules/\nnode_modules\n' > "$REPO/.gitignore"
printf '{"name":"stub-mcp","version":"1.0.0"}\n' > "$REPO/plugins/ff-dev-toolkit/mcp/package.json"
printf '{"name":"stub-mcp","lockfileVersion":3}\n' > "$REPO/plugins/ff-dev-toolkit/mcp/package-lock.json"
cp "$RECORD_HEAD" "$REPO/plugins/ff-dev-toolkit/scripts/record-gate-head.sh"
chmod +x "$REPO/plugins/ff-dev-toolkit/scripts/record-gate-head.sh"

cat > "$REPO/plugins/ff-dev-toolkit/tests/run-all.sh" <<'RUNSTUB'
#!/usr/bin/env bash
set -euo pipefail
script_dir="$(cd "$(dirname "$0")" && pwd -P)"
wt_root="$(cd "$script_dir/../../.." && pwd -P)"

# 本番 run-all.sh と同じ不変条件を検証する
if [ -n "${FF_DEV_TOOLKIT_ROOT:-}" ]; then
  echo "✗ root-handoff-preflight: FF_DEV_TOOLKIT_ROOT が継承されている" >&2
  exit 3
fi
if [ -n "${FF_RUN_ALL_ALLOW_DIRTY:-}" ]; then
  echo "✗ FF_RUN_ALL_ALLOW_DIRTY が残っている" >&2
  exit 1
fi
if [ -n "${GIT_DIR:-}" ] || [ -n "${GIT_WORK_TREE:-}" ]; then
  echo "✗ GIT_DIR / GIT_WORK_TREE が継承されている" >&2
  exit 1
fi
if [ -e "${wt_root}/.claude/plans/other-session-plan.md" ]; then
  echo "✗ 未追跡計画書が detached worktree に混入している" >&2
  exit 1
fi
dirty="$(git -C "$wt_root" status --porcelain --untracked-files=normal)"
if [ -n "$dirty" ]; then
  echo "✗ detached worktree が dirty: $dirty" >&2
  exit 1
fi
if [ ! -f "${wt_root}/plugins/ff-dev-toolkit/mcp/node_modules/.installed" ]; then
  echo "✗ mcp/node_modules が整備されていない" >&2
  exit 3
fi
if [ -n "${CG_STUB_GATE_ENV_OUT:-}" ]; then
  printf 'CWD=%s\nARGS=%s\nRECORD_ENV=%s\n' "$(pwd -P)" "$*" "${FF_GATE_RECORD_FILE:-}" > "$CG_STUB_GATE_ENV_OUT"
fi

gate_rc="${CG_STUB_GATE_RC:-0}"
gate_status="pass"
if [ "$gate_rc" -ne 0 ]; then
  gate_status="fail"
fi
if [ "${CG_STUB_SKIP_RECORD:-0}" != "1" ]; then
  bash "${script_dir}/../scripts/record-gate-head.sh" \
    --gate "tests/run-all.sh" \
    --status "$gate_status" \
    --mode "fast" \
    --result "passed=1 failed=0 skipped=0 not-run=0 excluded=0"
fi
exit "$gate_rc"
RUNSTUB
chmod +x "$REPO/plugins/ff-dev-toolkit/tests/run-all.sh"
git -C "$REPO" add -A
git -C "$REPO" commit -q -m "feat: fixture initial commit"
HEAD_SHA="$(git -C "$REPO" rev-parse HEAD)"

# 元作業ツリーへ未追跡 .claude/plans/*.md を残す（AC2 の Given）
mkdir -p "$REPO/.claude/plans"
printf '# 別セッションの未追跡計画書\n' > "$REPO/.claude/plans/other-session-plan.md"

run_cg() { # <cwd> <env args...> :: <clean-gate args...>
  local cwd="$1"
  shift
  local env_args=() cmd_args=() sep=0
  while [ $# -gt 0 ]; do
    if [ "$sep" -eq 0 ] && [ "$1" = "::" ]; then
      sep=1; shift; continue
    fi
    if [ "$sep" -eq 0 ]; then env_args+=("$1"); else cmd_args+=("$1"); fi
    shift
  done
  CG_RC=0
  (
    cd "$cwd"
    # 開発者の実環境 gate.tsv 汚染と FF_DEV_TOOLKIT_SKIP* による偽赤を防ぐため常に既定隔離する
    for _skip_var in $(compgen -e FF_DEV_TOOLKIT_SKIP 2>/dev/null || true); do
      unset "$_skip_var"
    done
    env -u FF_RUN_ALL_NESTED -u FF_GATE_RECORD -u FF_GATE_RECORD_FILE \
      -u FF_DEV_TOOLKIT_ROOT -u CLAUDE_PLUGIN_ROOT -u GROK_PLUGIN_ROOT -u FF_DEV_TOOLKIT_SKILL_FILE \
      -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR \
      -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES -u GIT_PREFIX \
      FF_DEV_TOOLKIT_STATE_DIR="$WORK/state-default" \
      PATH="${STUB_BIN}:${PATH}" \
      CG_STUB_NPM_LOG="$NPM_LOG" \
      ${env_args[@]+"${env_args[@]}"} \
      bash "$FINISH" clean-gate ${cmd_args[@]+"${cmd_args[@]}"}
  ) >"$WORK/last.out" 2>"$WORK/last.err" || CG_RC=$?
  CG_OUT="$(cat "$WORK/last.out" 2>/dev/null || true)"
  CG_ERR="$(cat "$WORK/last.err" 2>/dev/null || true)"
}

echo ""
echo "== C1. AC2 正常系: 未追跡計画書を残したまま clean detached worktree でゲート実行 → precheck 照合 → 後始末 =="
STATE_C1="$WORK/state-c1"
WT_ROOT_C1="$WORK/wt root with space"
ENV_OUT_C1="$WORK/c1-env.txt"
: > "$NPM_LOG"

# FF_DEV_TOOLKIT_ROOT・FF_RUN_ALL_ALLOW_DIRTY=1・GIT_DIR/GIT_WORK_TREE をあえて渡した状態で起動
run_cg "$REPO" \
  "FF_DEV_TOOLKIT_ROOT=$PLUGIN_ROOT" \
  "FF_RUN_ALL_ALLOW_DIRTY=1" \
  "GIT_DIR=$REPO/.git" \
  "GIT_WORK_TREE=$REPO" \
  "FF_DEV_TOOLKIT_STATE_DIR=$STATE_C1" \
  "CG_STUB_GATE_ENV_OUT=$ENV_OUT_C1" \
  :: --worktree-root "$WT_ROOT_C1" --pr 3074

if [ "$CG_RC" -eq 0 ]; then
  ok "C1a: 未追跡 .claude/plans/*.md あり + FF_DEV_TOOLKIT_ROOT 継承下でも clean-gate が rc=0 で完走する"
else
  bad "C1a: clean-gate が失敗 (rc=${CG_RC}): ${CG_ERR}"
fi

C1_HEAD="$(get_kv "$CG_OUT" CLEAN_GATE_HEAD)"
C1_BRANCH="$(get_kv "$CG_OUT" CLEAN_GATE_BRANCH)"
C1_WT="$(get_kv "$CG_OUT" CLEAN_GATE_WORKTREE)"
C1_SDIR="$(get_kv "$CG_OUT" CLEAN_GATE_SESSION_DIR)"
C1_REC="$(get_kv "$CG_OUT" CLEAN_GATE_RECORD)"
C1_REC_EXISTS="$(get_kv "$CG_OUT" CLEAN_GATE_RECORD_EXISTS)"
C1_GRC="$(get_kv "$CG_OUT" CLEAN_GATE_GATE_RC)"
C1_PRECHECK="$(get_kv "$CG_OUT" CLEAN_GATE_PRECHECK_CMD)"
C1_CLEANUP="$(get_kv "$CG_OUT" CLEAN_GATE_CLEANUP_CMD)"

if [ "$C1_HEAD" = "$HEAD_SHA" ] && [ "$C1_BRANCH" = "feature/#3074-test" ] \
  && [ "$C1_GRC" = "0" ] && [ "$C1_REC_EXISTS" = "yes" ] \
  && [ -n "$C1_CLEANUP" ] && has_text "$C1_CLEANUP" "worktree remove" && ! has_text "$C1_CLEANUP" "--force"; then
  ok "C1b: CLEAN_GATE_HEAD / BRANCH / GATE_RC / RECORD_EXISTS / CLEANUP_CMD が期待値どおり"
else
  bad "C1b: 機械可読出力が不正 (head=${C1_HEAD} branch=${C1_BRANCH} grc=${C1_GRC} rec_exists=${C1_REC_EXISTS} cleanup=${C1_CLEANUP})"
fi

if [ -f "$REPO/.claude/plans/other-session-plan.md" ]; then
  ok "C1c: 元作業ツリーの未追跡 .claude/plans/*.md は無傷のまま保持される"
else
  bad "C1c: 元作業ツリーの未追跡計画書が失われた"
fi

if [ -n "$C1_WT" ] && [ -d "$C1_WT" ] && [ "$(git -C "$C1_WT" rev-parse HEAD)" = "$HEAD_SHA" ] \
  && [ -z "$(git -C "$C1_WT" symbolic-ref --short -q HEAD 2>/dev/null || true)" ] \
  && ! is_forbidden_base "$C1_WT"; then
  ok "C1d: TMPDIR 外に HEAD の clean な detached worktree が作成・保持されている"
else
  bad "C1d: worktree の検証に失敗 (wt=${C1_WT})"
fi

npm_call_line="$(cat "$NPM_LOG" 2>/dev/null || true)"
if has_text "$npm_call_line" "ci --prefix ${C1_WT}/plugins/ff-dev-toolkit/mcp --no-audit --no-fund"; then
  ok "C1e: mcp/node_modules 整備に npm ci --prefix <wt>/plugins/ff-dev-toolkit/mcp --no-audit --no-fund が呼ばれた"
else
  bad "C1e: npm ci 呼び出しが不一致: ${npm_call_line}"
fi

if [ -n "$C1_REC" ] && [ -f "$C1_REC" ] \
  && [ "${C1_REC#"${C1_WT}/"}" = "$C1_REC" ] \
  && has_line "$(cat "$C1_REC")" "STATUS=pass" \
  && has_line "$(cat "$C1_REC")" "COMMIT=${HEAD_SHA}" \
  && has_line "$(cat "$C1_REC")" "DIRTY=no"; then
  ok "C1f: gate-record は worktree の外に作成され STATUS=pass / COMMIT=HEAD / DIRTY=no である"
else
  bad "C1f: gate-record の配置または内容が不正 (rec=${C1_REC})"
fi

# 本物の check-merge-freshness.sh へ --record-from-other-checkout で渡して rc=0 を実測
fresh_rc=0
fresh_out="$(cd "$REPO" && env -u FF_DEV_TOOLKIT_ROOT -u CLAUDE_PLUGIN_ROOT -u GROK_PLUGIN_ROOT \
  bash "$CHECK_FRESH" --remote-head "$HEAD_SHA" --record "$C1_REC" --record-from-other-checkout 2>&1)" || fresh_rc=$?
if [ "$fresh_rc" -eq 0 ] && [ -z "$fresh_out" ]; then
  ok "C1g: 出力された gate-record パスは元作業ツリー上の check-merge-freshness.sh --record-from-other-checkout で rc=0（一致）になる"
else
  bad "C1g: check-merge-freshness.sh の照合に失敗 (rc=${fresh_rc}): ${fresh_out}"
fi

if has_text "$C1_PRECHECK" "precheck 3074 --gate-record" && has_text "$C1_PRECHECK" "$C1_REC"; then
  ok "C1h: CLEAN_GATE_PRECHECK_CMD に --pr 3074 と gate-record パスが含まれる"
else
  bad "C1h: CLEAN_GATE_PRECHECK_CMD が不正: ${C1_PRECHECK}"
fi

# effort_gate_minutes 帰属（元ブランチ feature/#3074-test -> Issue 3074）
if [ -f "$STATE_C1/metrics/gate.tsv" ] && awk -F'\t' '$1 == "3074" && $2 == "gate" && $7 == "pass" && $8 == "feature/#3074-test" { f = 1 } END { exit f ? 0 : 1 }' "$STATE_C1/metrics/gate.tsv"; then
  ok "C1i: detached 実行の所要秒が元ブランチの Issue 3074 として gate.tsv へ帰属した"
else
  bad "C1i: gate.tsv への所要秒帰属が記録されていない: $(cat "$STATE_C1/metrics/gate.tsv" 2>/dev/null || echo なし)"
fi

# OBS-645 / OBS-608 防止: worktree だけを先に削除しても gate-record が生き残り照合できる
git -C "$REPO" worktree remove "$C1_WT" >/dev/null 2>&1
fresh2_rc=0
fresh2_out="$(cd "$REPO" && env -u FF_DEV_TOOLKIT_ROOT -u CLAUDE_PLUGIN_ROOT -u GROK_PLUGIN_ROOT \
  bash "$CHECK_FRESH" --remote-head "$HEAD_SHA" --record "$C1_REC" --record-from-other-checkout 2>&1)" || fresh2_rc=$?
if [ ! -e "$C1_WT" ] && [ -f "$C1_REC" ] && [ "$fresh2_rc" -eq 0 ] && [ -z "$fresh2_out" ]; then
  ok "C1j: worktree 削除後も worktree 外の gate-record は消失せず照合が通る（OBS-645 防止）"
else
  bad "C1j: worktree 削除後に gate-record が消えたか照合失敗 (fresh2_rc=${fresh2_rc})"
fi
rm -f -- "$C1_REC"
rmdir -- "$C1_SDIR"

# 空白入りパスを含む後始末コマンドの実実行検証
run_cg "$REPO" "FF_DEV_TOOLKIT_STATE_DIR=$STATE_C1" :: --worktree-root "$WT_ROOT_C1"
C1K_WT="$(get_kv "$CG_OUT" CLEAN_GATE_WORKTREE)"
C1K_SDIR="$(get_kv "$CG_OUT" CLEAN_GATE_SESSION_DIR)"
C1K_REC="$(get_kv "$CG_OUT" CLEAN_GATE_RECORD)"
C1K_CLEANUP="$(get_kv "$CG_OUT" CLEAN_GATE_CLEANUP_CMD)"
cl_rc=0
bash -c "$C1K_CLEANUP" >/dev/null 2>&1 || cl_rc=$?
if [ "$CG_RC" -eq 0 ] && [ "$cl_rc" -eq 0 ] && [ ! -e "$C1K_WT" ] && [ ! -e "$C1K_REC" ] && [ ! -e "$C1K_SDIR" ]; then
  ok "C1k: 空白を含むパスでも CLEAN_GATE_CLEANUP_CMD の実実行で worktree・record・session_dir が全消去される"
else
  bad "C1k: 後始末コマンドの実実行に失敗 (cg_rc=${CG_RC} cl_rc=${cl_rc} cmd=${C1K_CLEANUP})"
fi

echo ""
echo "== C2. 既定作成先（FF_DEV_TOOLKIT_STATE_DIR）と未設定時の fail-closed =="
STATE_C2="$WORK/state-c2"
run_cg "$REPO" "FF_DEV_TOOLKIT_STATE_DIR=$STATE_C2" ::
C2_WT="$(get_kv "$CG_OUT" CLEAN_GATE_WORKTREE)"
C2_CLEANUP="$(get_kv "$CG_OUT" CLEAN_GATE_CLEANUP_CMD)"
if [ "$CG_RC" -eq 0 ] && has_text "$C2_WT" "${STATE_C2}/worktrees/clean-gate/"; then
  ok "C2a: --worktree-root 省略時は FF_DEV_TOOLKIT_STATE_DIR/worktrees/clean-gate 配下に作成される"
  bash -c "$C2_CLEANUP" >/dev/null 2>&1 || true
else
  bad "C2a: 既定作成先が期待と異なる (rc=${CG_RC} wt=${C2_WT}): ${CG_ERR}"
fi

run_cg "$REPO" "FF_DEV_TOOLKIT_STATE_DIR=/tmp/ff-cg-bad-state-$$" ::
if [ "$CG_RC" -eq 2 ] && has_text "$CG_ERR" "一時領域"; then
  ok "C2b: FF_DEV_TOOLKIT_STATE_DIR が /tmp 配下を指す場合は既定経路でも rc=2 で拒否する"
else
  bad "C2b: /tmp 配下の FF_DEV_TOOLKIT_STATE_DIR を拒否していない (rc=${CG_RC}): ${CG_ERR}"
fi

run_cg "$REPO" "FF_DEV_TOOLKIT_STATE_DIR=" "HOME=" ::
if [ "$CG_RC" -eq 2 ] && has_text "$CG_ERR" "一時領域にはフォールバックしません"; then
  ok "C2c: FF_DEV_TOOLKIT_STATE_DIR と HOME が共に未設定のときは TMPDIR へ逃がさず rc=2 で停止する"
else
  bad "C2c: HOME/STATE_DIR 未設定時の fail-closed が効いていない (rc=${CG_RC}): ${CG_ERR}"
fi

echo ""
echo "== C3. AC3 異常系: TMPDIR・/tmp・symlink・リポジトリ内の指定拒否 =="
BEFORE_WT_COUNT="$(git -C "$REPO" worktree list --porcelain | grep -c '^worktree ')"

CUSTOM_TMPDIR="$WORK/custom-tmpdir"
mkdir -p "$CUSTOM_TMPDIR"
TMP_TARGET="${CUSTOM_TMPDIR}/ff-cg-reject-tmpdir"
run_cg "$REPO" "TMPDIR=$CUSTOM_TMPDIR" :: --worktree-root "$TMP_TARGET"
if [ "$CG_RC" -eq 2 ] && has_text "$CG_ERR" "一時領域" && [ ! -e "$TMP_TARGET" ]; then
  ok "C3a: \$TMPDIR 配下の --worktree-root を rc=2 で拒否しディレクトリも作らない"
else
  bad "C3a: \$TMPDIR 配下を拒否していない (rc=${CG_RC}): ${CG_ERR}"
fi

run_cg "$REPO" :: --worktree-root "/tmp/ff-cg-reject-tmp-$$"
if [ "$CG_RC" -eq 2 ] && has_text "$CG_ERR" "一時領域"; then
  ok "C3b: /tmp 配下の --worktree-root を rc=2 で拒否する"
else
  bad "C3b: /tmp 配下を拒否していない (rc=${CG_RC}): ${CG_ERR}"
fi

run_cg "$REPO" :: --worktree-root "/var/tmp/ff-cg-reject-vartmp-$$"
if [ "$CG_RC" -eq 2 ] && has_text "$CG_ERR" "一時領域"; then
  ok "C3c: /var/tmp 配下の --worktree-root を rc=2 で拒否する"
else
  bad "C3c: /var/tmp 配下を拒否していない (rc=${CG_RC}): ${CG_ERR}"
fi

ln -s "/tmp" "$WORK/sym-to-tmp"
run_cg "$REPO" :: --worktree-root "$WORK/sym-to-tmp/ff-cg-sub-wt-$$"
if [ "$CG_RC" -eq 2 ] && has_text "$CG_ERR" "一時領域" && [ ! -e "/tmp/ff-cg-sub-wt-$$" ]; then
  ok "C3d: /tmp を指す symlink 経由の --worktree-root を物理パス解決で rc=2 拒否しディレクトリも作らない"
else
  bad "C3d: symlink 経由の /tmp を事前拒否していない (rc=${CG_RC}): ${CG_ERR}"
fi

run_cg "$REPO" :: --worktree-root "$WORK/sym-to-tmp/../tmp/ff-cg-nested-wt-$$"
if [ "$CG_RC" -eq 2 ] && has_text "$CG_ERR" "一時領域" && [ ! -e "/tmp/ff-cg-nested-wt-$$" ]; then
  ok "C3e: symlink + .. 経由で一時領域へ入るパスを rc=2 で拒否しディレクトリも作らない"
else
  bad "C3e: symlink + .. 経由の一時領域を事前拒否していない (rc=${CG_RC}): ${CG_ERR}"
fi

# 大文字小文字非区別 FS（macOS APFS）の /PRIVATE/TMP および -ef 同一性の検出検証
if [ -e "/private/tmp" ] && [ -e "/PRIVATE/TMP" ] && [ "/PRIVATE/TMP" -ef "/private/tmp" ]; then
  run_cg "$REPO" :: --worktree-root "/PRIVATE/TMP/ff-cg-case-$$"
  if [ "$CG_RC" -eq 2 ] && has_text "$CG_ERR" "一時領域" && [ ! -e "/tmp/ff-cg-case-$$" ]; then
    ok "C3k: 大文字小文字非区別 FS で /PRIVATE/TMP 配下を -ef 同一性で rc=2 拒否しディレクトリも作らない"
  else
    bad "C3k: /PRIVATE/TMP 配下を拒否していない (rc=${CG_RC}): ${CG_ERR}"
  fi
else
  c3k_ef_rc=0
  bash -c '
    . "$1"
    _finish_clean_gate_loading=1
    . "$2"
    cg_is_same_or_under "$3/sub/leaf" "$4"
  ' _ "$PLUGIN_ROOT/scripts/lib/wsl-notice.sh" "$CG_LIB" "$WORK/sym-to-tmp" "/tmp" || c3k_ef_rc=$?
  if [ "$c3k_ef_rc" -eq 0 ]; then
    ok "C3k: device/inode 同一性（-ef）で別表記の既存一時領域配下を検出する"
  else
    bad "C3k: -ef 同一性判定が成立しない (rc=${c3k_ef_rc})"
  fi
fi

mkdir -p "$WORK/real-parent"
ln -s "$WORK/real-parent" "$WORK/sym-to-real"
c3l_norm="$(bash -c '
  . "$1"
  . "$2"
  _finish_clean_gate_loading=1
  . "$3"
  cg_normalize_path "$4/not-yet-created" dir && printf "%s" "$_cg_norm_out"
' _ "$PLUGIN_ROOT/scripts/lib/abs-path.sh" "$PLUGIN_ROOT/scripts/lib/wsl-notice.sh" "$CG_LIB" "$WORK/sym-to-real")"
if [ "$c3l_norm" = "$WORK/real-parent/not-yet-created" ]; then
  ok "C3l: 未作成子要素を持つ symlink 親パスも物理パスへ正規化する"
else
  bad "C3l: symlink 親パスの物理正規化が効いていない (got=${c3l_norm})"
fi

run_cg "$REPO" :: --worktree-root "$REPO/inside-wt"
if [ "$CG_RC" -eq 2 ] && has_text "$CG_ERR" "対象リポジトリ作業ツリーの配下"; then
  ok "C3f: 対象リポジトリ作業ツリー配下の --worktree-root を rc=2 で拒否する"
else
  bad "C3f: リポジトリ内 --worktree-root を拒否していない (rc=${CG_RC}): ${CG_ERR}"
fi

ln -s "/nonexistent/ff-cg-dangling" "$WORK/dangling-link"
run_cg "$REPO" :: --worktree-root "$WORK/dangling-link/sub"
if [ "$CG_RC" -eq 2 ] && has_text "$CG_ERR" "壊れた symlink"; then
  ok "C3g: 壊れた symlink を含む --worktree-root を rc=2 で拒否する"
else
  bad "C3g: 壊れた symlink を拒否していない (rc=${CG_RC}): ${CG_ERR}"
fi

run_cg "$REPO" :: --worktree-root "$(printf '%s\n%s' "$WORK/a" "b")"
if [ "$CG_RC" -eq 2 ] && has_text "$CG_ERR" "制御文字"; then
  ok "C3h: 制御文字（改行）を含む --worktree-root を rc=2 で拒否する"
else
  bad "C3h: 制御文字を含むパスを拒否していない (rc=${CG_RC}): ${CG_ERR}"
fi

run_cg "$REPO" :: --worktree-root "/"
if [ "$CG_RC" -eq 2 ] && has_text "$CG_ERR" "ルートディレクトリ"; then
  ok "C3j: ルートディレクトリ（/）の --worktree-root を rc=2 で拒否する"
else
  bad "C3j: ルートディレクトリ（/）を拒否していない (rc=${CG_RC}): ${CG_ERR}"
fi

AFTER_WT_COUNT="$(git -C "$REPO" worktree list --porcelain | grep -c '^worktree ')"
if [ "$AFTER_WT_COUNT" -eq "$BEFORE_WT_COUNT" ]; then
  ok "C3i: 拒否ケースすべてで余分な worktree は 1 件も作られていない"
else
  bad "C3i: 拒否ケース後に worktree 数が増えている (${BEFORE_WT_COUNT} -> ${AFTER_WT_COUNT})"
fi

echo ""
echo "== C4. AC3 異常系: worktree 作成失敗・unborn HEAD・git リポジトリ外 =="
REAL_GIT="$(command -v git)"
FAIL_GIT_BIN="$WORK/fail-git-bin"
mkdir -p "$FAIL_GIT_BIN"
cat > "$FAIL_GIT_BIN/git" <<GITSTUB
#!/usr/bin/env bash
for arg in "\$@"; do
  if [ "\$arg" = "worktree" ]; then
    echo "fatal: simulated worktree add failure" >&2
    exit 128
  fi
done
exec "$REAL_GIT" "\$@"
GITSTUB
chmod +x "$FAIL_GIT_BIN/git"

WT_ROOT_C4="$WORK/wt-c4-fail"
run_cg "$REPO" "PATH=${FAIL_GIT_BIN}:${STUB_BIN}:${PATH}" :: --worktree-root "$WT_ROOT_C4"
c4_leftovers="$(find "$WT_ROOT_C4" -mindepth 1 2>/dev/null || true)"
if [ "$CG_RC" -eq 2 ] && has_text "$CG_ERR" "detached worktree の作成に失敗" && [ -z "$c4_leftovers" ]; then
  ok "C4a: git worktree add 失敗時は rc=2 で理由を出し、空の session_dir を残さず掃除する"
else
  bad "C4a: worktree add 失敗時の扱いが不正 (rc=${CG_RC} leftovers=${c4_leftovers}): ${CG_ERR}"
fi

REPO_UNBORN="$WORK/repo-unborn"
ff_git_fixture_init "$REPO_UNBORN"
run_cg "$REPO_UNBORN" :: --worktree-root "$WORK/wt-c4b"
if [ "$CG_RC" -eq 2 ] && has_text "$CG_ERR" "HEAD コミットを解決できません"; then
  ok "C4b: コミットの無いリポジトリ（unborn HEAD）は rc=2 で停止する"
else
  bad "C4b: unborn HEAD を拒否していない (rc=${CG_RC}): ${CG_ERR}"
fi

NOGIT_DIR="$WORK/not-a-git-repo"
mkdir -p "$NOGIT_DIR"
run_cg "$NOGIT_DIR" :: --worktree-root "$WORK/wt-c4c"
if [ "$CG_RC" -eq 2 ] && has_text "$CG_ERR" "git リポジトリの外"; then
  ok "C4c: git リポジトリ外からの実行は rc=2 で停止する"
else
  bad "C4c: git リポジトリ外を拒否していない (rc=${CG_RC}): ${CG_ERR}"
fi

echo ""
echo "== C5. AC3 異常系: mcp/node_modules 整備失敗と mcp なしリポジトリ =="
WT_ROOT_C5="$WORK/wt-c5"
C5_ENV_OUT="$WORK/c5-env.txt"
rm -f "$C5_ENV_OUT"
run_cg "$REPO" "CG_STUB_NPM_FAIL=1" "CG_STUB_GATE_ENV_OUT=$C5_ENV_OUT" :: --worktree-root "$WT_ROOT_C5"
C5_WT="$(get_kv "$CG_OUT" CLEAN_GATE_WORKTREE)"
C5_CLEANUP="$(get_kv "$CG_OUT" CLEAN_GATE_CLEANUP_CMD)"
if [ "$CG_RC" -eq 2 ] && [ ! -e "$C5_ENV_OUT" ] && has_text "$CG_ERR" "mcp/node_modules の整備に失敗" \
  && [ -n "$C5_WT" ] && [ -n "$C5_CLEANUP" ]; then
  ok "C5a: npm ci 失敗時はゲートを起動せず rc=2 で停止し、後始末コマンドを出力する"
  c5_cl_rc=0
  bash -c "$C5_CLEANUP" >/dev/null 2>&1 || c5_cl_rc=$?
  if [ "$c5_cl_rc" -eq 0 ] && [ ! -e "$C5_WT" ]; then
    ok "C5a-cleanup: npm ci 失敗時の後始末コマンドで worktree が綺麗に消える"
  else
    bad "C5a-cleanup: 後始末コマンド失敗 (rc=${c5_cl_rc}): ${C5_CLEANUP}"
  fi
else
  bad "C5a: npm ci 失敗時の挙動が不正 (rc=${CG_RC} env_exists=$([ -e "$C5_ENV_OUT" ] && echo yes || echo no)): ${CG_ERR}"
fi

REPO_NOMCP="$WORK/repo-nomcp"
ff_git_fixture_init "$REPO_NOMCP"
printf 'hello\n' > "$REPO_NOMCP/README.md"
cat > "$REPO_NOMCP/custom-gate.sh" <<'CGATE'
#!/usr/bin/env bash
set -euo pipefail
printf 'RECORD_VERSION=1\nSTATUS=pass\nCOMMIT=%s\nBRANCH=HEAD\nDIRTY=no\nGATE=custom\nMODE=custom\nSUITES=\nSTALE_ONLY_FAILED=\nCOVERS_DIFF=\nUNVERIFIED_STEPS=\nRESULT=ok\nRECORDED_AT=2026-11-27T00:00:00Z\n' "$(git rev-parse HEAD)" > "${FF_GATE_RECORD_FILE:?}"
printf 'CUSTOM_ARGS=%s\n' "$*"
exit 0
CGATE
chmod +x "$REPO_NOMCP/custom-gate.sh"
git -C "$REPO_NOMCP" add -A
git -C "$REPO_NOMCP" commit -q -m "chore: custom gate repo"
: > "$NPM_LOG"
run_cg "$REPO_NOMCP" :: --worktree-root "$WORK/wt-c5b" --gate-cmd bash -- ./custom-gate.sh --flag value
C5B_REC="$(get_kv "$CG_OUT" CLEAN_GATE_RECORD)"
C5B_CLEANUP="$(get_kv "$CG_OUT" CLEAN_GATE_CLEANUP_CMD)"
if [ "$CG_RC" -eq 0 ] && [ ! -s "$NPM_LOG" ] && has_text "$CG_OUT" "CUSTOM_ARGS=--flag value" && [ -f "$C5B_REC" ]; then
  ok "C5b: mcp/package.json が無いリポジトリでは npm ci を呼ばず --gate-cmd -- <args> で実行できる"
  bash -c "$C5B_CLEANUP" >/dev/null 2>&1 || true
else
  bad "C5b: --gate-cmd 経路が失敗 (rc=${CG_RC}): ${CG_ERR}"
fi

run_cg "$REPO_NOMCP" :: --worktree-root "$WORK/wt-c5c"
C5C_WT="$(get_kv "$CG_OUT" CLEAN_GATE_WORKTREE)"
C5C_CLEANUP="$(get_kv "$CG_OUT" CLEAN_GATE_CLEANUP_CMD)"
if [ "$CG_RC" -eq 2 ] && has_text "$CG_ERR" "既定ゲート" && [ -n "$C5C_WT" ] && [ -n "$C5C_CLEANUP" ]; then
  ok "C5c: 既定ゲート不在のリポジトリで --gate-cmd 未指定時は rc=2 と後始末コマンドを出す"
  bash -c "$C5C_CLEANUP" >/dev/null 2>&1 || true
else
  bad "C5c: 既定ゲート不在時の挙動が不正 (rc=${CG_RC}): ${CG_ERR}"
fi

# C5d: 同梱 MCP 以外のトップレベルプラグイン（plugins/*/package.json）は元作業ツリーに node_modules が
#      導入済みのときだけ npm ci で整備する（Codex-W4）
mkdir -p "$REPO/plugins/sample-extra"
printf '{"name":"sample-extra","version":"1.0.0"}\n' > "$REPO/plugins/sample-extra/package.json"
printf '{"name":"sample-extra","lockfileVersion":3}\n' > "$REPO/plugins/sample-extra/package-lock.json"
git -C "$REPO" add plugins/sample-extra/package.json plugins/sample-extra/package-lock.json
git -C "$REPO" commit -q -m "chore: add sibling plugin package"
HEAD_SHA="$(git -C "$REPO" rev-parse HEAD)"

: > "$NPM_LOG"
run_cg "$REPO" :: --worktree-root "$WORK/wt-c5d"
C5D1_CLEANUP="$(get_kv "$CG_OUT" CLEAN_GATE_CLEANUP_CMD)"
c5d1_npm="$(cat "$NPM_LOG" 2>/dev/null || true)"
if [ "$CG_RC" -eq 0 ] && ! has_text "$c5d1_npm" "plugins/sample-extra"; then
  ok "C5d-1: 元作業ツリーに他プラグインの node_modules が無ければ追加 npm ci を実行しない"
  bash -c "$C5D1_CLEANUP" >/dev/null 2>&1 || true
else
  bad "C5d-1: 他プラグイン未導入時の挙動が不正 (rc=${CG_RC}): ${c5d1_npm}"
fi

mkdir -p "$REPO/plugins/sample-extra/node_modules"
: > "$NPM_LOG"
run_cg "$REPO" :: --worktree-root "$WORK/wt-c5d"
C5D2_WT="$(get_kv "$CG_OUT" CLEAN_GATE_WORKTREE)"
C5D2_CLEANUP="$(get_kv "$CG_OUT" CLEAN_GATE_CLEANUP_CMD)"
c5d2_npm="$(cat "$NPM_LOG" 2>/dev/null || true)"
if [ "$CG_RC" -eq 0 ] && has_text "$c5d2_npm" "ci --prefix ${C5D2_WT}/plugins/sample-extra --no-audit --no-fund" \
  && [ -f "${C5D2_WT}/plugins/sample-extra/node_modules/.installed" ]; then
  ok "C5d-2: 元作業ツリーに他プラグインの node_modules がある場合は新 worktree でも npm ci を実行する"
  bash -c "$C5D2_CLEANUP" >/dev/null 2>&1 || true
else
  bad "C5d-2: 他プラグイン導入済み時の整備に失敗 (rc=${CG_RC}): ${c5d2_npm}"
fi
rm -rf "$REPO/plugins/sample-extra/node_modules"

# C5d-3: worktree 外を指す追跡済み symlink プラグインでは npm ci を実行せず外部 node_modules を保護する（R2-W2）
OUTSIDE_PKG="$WORK/outside-shared-pkg"
mkdir -p "$OUTSIDE_PKG/node_modules"
printf '{"name":"outside-shared","version":"1.0.0"}\n' > "$OUTSIDE_PKG/package.json"
printf '{"name":"outside-shared","lockfileVersion":3}\n' > "$OUTSIDE_PKG/package-lock.json"
printf 'keep-outside\n' > "$OUTSIDE_PKG/node_modules/.keep"
ln -s "$OUTSIDE_PKG" "$REPO/plugins/sym-outside"
git -C "$REPO" add plugins/sym-outside
git -C "$REPO" commit -q -m "chore: add symlinked sibling plugin"
HEAD_SHA="$(git -C "$REPO" rev-parse HEAD)"
: > "$NPM_LOG"
run_cg "$REPO" :: --worktree-root "$WORK/wt-c5d"
C5D3_CLEANUP="$(get_kv "$CG_OUT" CLEAN_GATE_CLEANUP_CMD)"
c5d3_npm="$(cat "$NPM_LOG" 2>/dev/null || true)"
if [ "$CG_RC" -eq 0 ] && ! has_text "$c5d3_npm" "sym-outside" \
  && [ -f "$OUTSIDE_PKG/node_modules/.keep" ] && has_text "$CG_ERR" "symlink または worktree 外"; then
  ok "C5d-3: worktree 外を指す symlink プラグインは npm ci をスキップし外部 node_modules を保護する"
  bash -c "$C5D3_CLEANUP" >/dev/null 2>&1 || true
else
  bad "C5d-3: symlink プラグインの保護に失敗 (rc=${CG_RC}): ${c5d3_npm} / ${CG_ERR}"
fi

# C5e: 公開単体配置（ルート直下の mcp/package.json + tests/run-all.sh）
REPO_STANDALONE="$WORK/repo-standalone"
ff_git_fixture_init "$REPO_STANDALONE"
mkdir -p "$REPO_STANDALONE/mcp" "$REPO_STANDALONE/tests" "$REPO_STANDALONE/scripts"
printf 'node_modules/\n' > "$REPO_STANDALONE/.gitignore"
printf '{"name":"standalone-mcp","version":"1.0.0"}\n' > "$REPO_STANDALONE/mcp/package.json"
printf '{"name":"standalone-mcp","lockfileVersion":3}\n' > "$REPO_STANDALONE/mcp/package-lock.json"
cp "$RECORD_HEAD" "$REPO_STANDALONE/scripts/record-gate-head.sh"
chmod +x "$REPO_STANDALONE/scripts/record-gate-head.sh"
cat > "$REPO_STANDALONE/tests/run-all.sh" <<'SASTUB'
#!/usr/bin/env bash
set -euo pipefail
root_dir="$(cd "$(dirname "$0")/.." && pwd -P)"
[ -f "${root_dir}/mcp/node_modules/.installed" ] || exit 3
bash "${root_dir}/scripts/record-gate-head.sh" --gate "tests/run-all.sh" --status pass --mode fast --result "passed=1"
SASTUB
chmod +x "$REPO_STANDALONE/tests/run-all.sh"
git -C "$REPO_STANDALONE" add -A
git -C "$REPO_STANDALONE" commit -q -m "chore: standalone layout"
: > "$NPM_LOG"
run_cg "$REPO_STANDALONE" :: --worktree-root "$WORK/wt-c5e"
C5E_WT="$(get_kv "$CG_OUT" CLEAN_GATE_WORKTREE)"
C5E_CLEANUP="$(get_kv "$CG_OUT" CLEAN_GATE_CLEANUP_CMD)"
if [ "$CG_RC" -eq 0 ] && has_text "$(cat "$NPM_LOG" 2>/dev/null || true)" "ci --prefix ${C5E_WT}/mcp --no-audit --no-fund"; then
  ok "C5e: 公開単体配置（mcp/package.json + tests/run-all.sh）で npm ci と既定ゲートが完走する"
  bash -c "$C5E_CLEANUP" >/dev/null 2>&1 || true
else
  bad "C5e: 単体配置経路が失敗 (rc=${CG_RC}): ${CG_ERR}"
fi

# C5f: package-lock.json 不在時は rc=2 と後始末コマンドで停止する
REPO_NOLOCK="$WORK/repo-nolock"
ff_git_fixture_init "$REPO_NOLOCK"
mkdir -p "$REPO_NOLOCK/plugins/ff-dev-toolkit/mcp"
printf '{"name":"nolock-mcp","version":"1.0.0"}\n' > "$REPO_NOLOCK/plugins/ff-dev-toolkit/mcp/package.json"
git -C "$REPO_NOLOCK" add -A
git -C "$REPO_NOLOCK" commit -q -m "chore: missing lockfile"
run_cg "$REPO_NOLOCK" :: --worktree-root "$WORK/wt-c5f"
C5F_CLEANUP="$(get_kv "$CG_OUT" CLEAN_GATE_CLEANUP_CMD)"
if [ "$CG_RC" -eq 2 ] && has_text "$CG_ERR" "package-lock.json" && [ -n "$C5F_CLEANUP" ]; then
  ok "C5f: package-lock.json 不在時は rc=2 と後始末コマンドで停止する"
  bash -c "$C5F_CLEANUP" >/dev/null 2>&1 || true
else
  bad "C5f: package-lock.json 不在時の挙動が不正 (rc=${CG_RC}): ${CG_ERR}"
fi

echo ""
echo "== C6. AC3 異常系: ゲート失敗時の終了コード伝搬と後始末案内 =="
WT_ROOT_C6="$WORK/wt-c6"
run_cg "$REPO" "CG_STUB_GATE_RC=1" :: --worktree-root "$WT_ROOT_C6" --pr 3074
C6A_WT="$(get_kv "$CG_OUT" CLEAN_GATE_WORKTREE)"
C6A_REC="$(get_kv "$CG_OUT" CLEAN_GATE_RECORD)"
C6A_GRC="$(get_kv "$CG_OUT" CLEAN_GATE_GATE_RC)"
C6A_CLEANUP="$(get_kv "$CG_OUT" CLEAN_GATE_CLEANUP_CMD)"
if [ "$CG_RC" -eq 1 ] && [ "$C6A_GRC" = "1" ] && [ -d "$C6A_WT" ] && [ -f "$C6A_REC" ] \
  && has_line "$(cat "$C6A_REC")" "STATUS=fail" && has_text "$CG_ERR" "後始末" && [ -n "$C6A_CLEANUP" ]; then
  ok "C6a: ゲート rc=1 失敗時に rc=1 を伝搬し worktree / fail 記録を保持して後始末案内を出す"
  c6_cl_rc=0
  bash -c "$C6A_CLEANUP" >/dev/null 2>&1 || c6_cl_rc=$?
  if [ "$c6_cl_rc" -eq 0 ] && [ ! -e "$C6A_WT" ] && [ ! -e "$C6A_REC" ]; then
    ok "C6a-cleanup: ゲート失敗時の後始末コマンドで worktree と記録が消える"
  else
    bad "C6a-cleanup: 後始末コマンド失敗 (rc=${c6_cl_rc})"
  fi
else
  bad "C6a: ゲート rc=1 失敗時の伝搬・保持・案内が不正 (rc=${CG_RC} grc=${C6A_GRC}): ${CG_ERR}"
fi

run_cg "$REPO" "CG_STUB_GATE_RC=3" :: --worktree-root "$WT_ROOT_C6"
C6B_CLEANUP="$(get_kv "$CG_OUT" CLEAN_GATE_CLEANUP_CMD)"
if [ "$CG_RC" -eq 3 ] && [ "$(get_kv "$CG_OUT" CLEAN_GATE_GATE_RC)" = "3" ] && has_text "$CG_ERR" "rc=3"; then
  ok "C6b: ゲート rc=3 失敗時に rc=3 を潰さずそのまま伝搬する"
  bash -c "$C6B_CLEANUP" >/dev/null 2>&1 || true
else
  bad "C6b: ゲート rc=3 がそのまま伝搬していない (rc=${CG_RC}): ${CG_ERR}"
fi

STATE_C6C="$WORK/state-c6c"
run_cg "$REPO" "CG_STUB_SKIP_RECORD=1" "FF_DEV_TOOLKIT_STATE_DIR=$STATE_C6C" :: --worktree-root "$WT_ROOT_C6"
C6C_CLEANUP="$(get_kv "$CG_OUT" CLEAN_GATE_CLEANUP_CMD)"
if [ "$CG_RC" -eq 2 ] && [ "$(get_kv "$CG_OUT" CLEAN_GATE_GATE_RC)" = "0" ] \
  && [ "$(get_kv "$CG_OUT" CLEAN_GATE_RECORD_EXISTS)" = "no" ] \
  && has_text "$CG_ERR" "gate-record が生成されていません" \
  && [ ! -e "$STATE_C6C/metrics/gate.tsv" ]; then
  ok "C6c: ゲートが rc=0 でも gate-record 未生成（試算モード等）なら rc=2 で失敗し gate.tsv を汚さない"
  bash -c "$C6C_CLEANUP" >/dev/null 2>&1 || true
else
  bad "C6c: gate-record 未生成時の fail-closed が不正 (rc=${CG_RC} rec_exists=$(get_kv "$CG_OUT" CLEAN_GATE_RECORD_EXISTS)): ${CG_ERR}"
fi

# C6d: 非空でも照合器が読めない形式外 gate-record（ok だけ等）なら rc=2 で fail-closed にする（R2-W3）
run_cg "$REPO_NOMCP" :: --worktree-root "$WT_ROOT_C6" --gate-cmd bash -- -c 'printf "ok\n" > "$FF_GATE_RECORD_FILE"'
C6D_CLEANUP="$(get_kv "$CG_OUT" CLEAN_GATE_CLEANUP_CMD)"
if [ "$CG_RC" -eq 2 ] && [ "$(get_kv "$CG_OUT" CLEAN_GATE_RECORD_EXISTS)" = "yes" ] \
  && has_text "$CG_ERR" "照合可能な形式ではありません" && [ -n "$C6D_CLEANUP" ]; then
  ok "C6d: 照合器が解釈できない形式外 gate-record でも rc=2 で失敗し後始末コマンドを出す"
  bash -c "$C6D_CLEANUP" >/dev/null 2>&1 || true
else
  bad "C6d: 形式外 gate-record の fail-closed が不正 (rc=${CG_RC}): ${CG_ERR}"
fi

echo ""
echo "== C7. --gate-record 境界・FF_GATE_RECORD=0・引数異常・MSYS longpaths =="
EXT_REC="$WORK/ext-record/custom-gate-record"
run_cg "$REPO" :: --worktree-root "$WORK/wt-c7" --gate-record "$EXT_REC"
C7A_CLEANUP="$(get_kv "$CG_OUT" CLEAN_GATE_CLEANUP_CMD)"
if [ "$CG_RC" -eq 0 ] && [ "$(get_kv "$CG_OUT" CLEAN_GATE_RECORD)" = "$EXT_REC" ] && [ -f "$EXT_REC" ] \
  && ! has_text "$C7A_CLEANUP" "$EXT_REC"; then
  ok "C7a: 外部 --gate-record 明示時はそのパスへ書き、後始末コマンドへ外部記録の rm -f を含めない"
  bash -c "$C7A_CLEANUP" >/dev/null 2>&1 || true
else
  bad "C7a: 外部 --gate-record の扱いが不正 (rc=${CG_RC} cleanup=${C7A_CLEANUP}): ${CG_ERR}"
fi

run_cg "$REPO" :: --worktree-root "$WORK/wt-c7" --gate-record "relative/record"
if [ "$CG_RC" -eq 2 ] && has_text "$CG_ERR" "絶対パス"; then
  ok "C7b: 相対パスの --gate-record を rc=2 で拒否する"
else
  bad "C7b: 相対パスの --gate-record を拒否していない (rc=${CG_RC}): ${CG_ERR}"
fi

run_cg "$REPO" :: --worktree-root "$WORK/wt-c7" --gate-record "$WORK/trailing-slash/"
if [ "$CG_RC" -eq 2 ] && has_text "$CG_ERR" "末尾スラッシュ"; then
  ok "C7c: 末尾スラッシュ付きの --gate-record を rc=2 で拒否する"
else
  bad "C7c: 末尾スラッシュ付きの --gate-record を拒否していない (rc=${CG_RC}): ${CG_ERR}"
fi

run_cg "$REPO" :: --worktree-root "$WORK/wt-c7" --gate-record "$REPO/inside-record"
if [ "$CG_RC" -eq 2 ] && has_text "$CG_ERR" "対象リポジトリ作業ツリーの配下"; then
  ok "C7d: リポジトリ作業ツリー配下の --gate-record を rc=2 で拒否する"
else
  bad "C7d: リポジトリ内 --gate-record を拒否していない (rc=${CG_RC}): ${CG_ERR}"
fi

run_cg "$REPO" "FF_GATE_RECORD=0" :: --worktree-root "$WORK/wt-c7"
if [ "$CG_RC" -eq 2 ] && has_text "$CG_ERR" "FF_GATE_RECORD=0"; then
  ok "C7e: FF_GATE_RECORD=0 設定時は rc=2 で拒否する"
else
  bad "C7e: FF_GATE_RECORD=0 を拒否していない (rc=${CG_RC}): ${CG_ERR}"
fi

run_cg "$REPO" :: --worktree-root "$WORK/wt-c7" --pr "not-a-number"
if [ "$CG_RC" -eq 2 ] && has_text "$CG_ERR" "数字の PR 番号"; then
  ok "C7f: 非数値の --pr を rc=2 で拒否する"
else
  bad "C7f: 非数値の --pr を拒否していない (rc=${CG_RC}): ${CG_ERR}"
fi

# MSYS 分岐（能力層 ff_host_is_msys 経由で -c core.longpaths=true が付くこと）を BASH_ENV で検証
MSYS_ENV="$WORK/msys-bash-env.sh"
printf 'OSTYPE=msys\n' > "$MSYS_ENV"
msys_cleanup="$(BASH_ENV="$MSYS_ENV" bash -c '
  . "$1"
  . "$2"
  _finish_clean_gate_loading=1
  . "$3"
  cg_build_cleanup_cmd "/repo" "/s/wt" "/s" "/s/gate-record" 1
' _ "$PLUGIN_ROOT/scripts/lib/shell-quote.sh" "$PLUGIN_ROOT/scripts/lib/wsl-notice.sh" "$CG_LIB")"
if has_text "$msys_cleanup" "-c core.longpaths=true worktree remove"; then
  ok "C7g: MSYS ホストでは後始末コマンドに -c core.longpaths=true が付く"
else
  bad "C7g: MSYS ホストで -c core.longpaths=true が付かない: ${msys_cleanup}"
fi

PREEXIST_REC="$WORK/preexist-record"
printf 'STATUS=pass\nCOMMIT=0000000000000000000000000000000000000000\n' > "$PREEXIST_REC"
run_cg "$REPO" :: --worktree-root "$WORK/wt-c7" --gate-record "$PREEXIST_REC"
if [ "$CG_RC" -eq 2 ] && has_text "$CG_ERR" "既存のファイル" \
  && has_line "$(cat "$PREEXIST_REC")" "COMMIT=0000000000000000000000000000000000000000"; then
  ok "C7h: 既存ファイルを指す --gate-record は上書きせず rc=2 で拒否する"
else
  bad "C7h: 既存ファイル --gate-record の拒否が不正 (rc=${CG_RC}): ${CG_ERR}"
fi

msys_case_rc=0
BASH_ENV="$MSYS_ENV" bash -c '
  . "$1"
  _finish_clean_gate_loading=1
  . "$2"
  cg_is_same_or_under "/C/Profiles/Dev/AppData/Local/Temp/sub" "/c/profiles/dev/appdata/local/temp"
' _ "$PLUGIN_ROOT/scripts/lib/wsl-notice.sh" "$CG_LIB" || msys_case_rc=$?
if [ "$msys_case_rc" -eq 0 ]; then
  ok "C7i: MSYS ホストでは大文字小文字が異なる一時領域パスも同一配下として検出する"
else
  bad "C7i: MSYS ホストで大文字小文字差のあるパスを検出できなかった (rc=${msys_case_rc})"
fi

# C7j: --gate-record の symlink / 既存ディレクトリ / . / .. 拒否
ln -s "$WORK/nonexistent-rec-target" "$WORK/rec-symlink"
mkdir -p "$WORK/rec-dir"
c7j_ok=1
run_cg "$REPO" :: --worktree-root "$WORK/wt-c7" --gate-record "$WORK/rec-symlink"
[ "$CG_RC" -eq 2 ] && has_text "$CG_ERR" "symlink" || c7j_ok=0
run_cg "$REPO" :: --worktree-root "$WORK/wt-c7" --gate-record "$WORK/rec-dir"
[ "$CG_RC" -eq 2 ] && has_text "$CG_ERR" "ディレクトリ" || c7j_ok=0
run_cg "$REPO" :: --worktree-root "$WORK/wt-c7" --gate-record "$WORK/."
[ "$CG_RC" -eq 2 ] && has_text "$CG_ERR" "ファイル名に ." || c7j_ok=0
run_cg "$REPO" :: --worktree-root "$WORK/wt-c7" --gate-record "$WORK/.."
[ "$CG_RC" -eq 2 ] && has_text "$CG_ERR" "ファイル名に .." || c7j_ok=0
if [ "$c7j_ok" -eq 1 ]; then
  ok "C7j: --gate-record の symlink / ディレクトリ / . / .. をすべて rc=2 で拒否する"
else
  bad "C7j: --gate-record の異常パス拒否が不足 (last rc=${CG_RC}): ${CG_ERR}"
fi

# C7k: 外部 --gate-record の set -C 原子予約は前処理（npm ci）失敗時に空プレースホルダを残さず回収する
RESERVE_REC="$WORK/ext-record/reserved-fail-record"
run_cg "$REPO" "CG_STUB_NPM_FAIL=1" :: --worktree-root "$WORK/wt-c7" --gate-record "$RESERVE_REC"
C7K_CLEANUP="$(get_kv "$CG_OUT" CLEAN_GATE_CLEANUP_CMD)"
if [ "$CG_RC" -eq 2 ] && [ ! -e "$RESERVE_REC" ]; then
  ok "C7k: 外部 --gate-record 予約後に前処理が失敗した場合、0 バイトの予約ファイルを残さない"
  bash -c "$C7K_CLEANUP" >/dev/null 2>&1 || true
else
  bad "C7k: 予約ファイルが残ったか終了コードが不正 (rc=${CG_RC} exists=$([ -e "$RESERVE_REC" ] && echo yes || echo no))"
fi

# C7l: MSYS UNC パス保持（//wsl.localhost/...）と裸 UNC サーバー / ドライブ直下 /c 拒否
msys_unc_out="$(BASH_ENV="$MSYS_ENV" bash -c '
  . "$1"
  . "$2"
  _finish_clean_gate_loading=1
  . "$3"
  die_env() { echo "DIE:$1"; exit 2; }
  cg_normalize_path "//wsl.localhost/Ubuntu/work/dev/gate-record" file && echo "NORM:$_cg_norm_out"
  ( cg_assert_safe_worktree_dir "//wsl.localhost" "/c/repo" ) || true
  ( cg_assert_safe_worktree_dir "/c" "/c/repo" ) || true
' _ "$PLUGIN_ROOT/scripts/lib/abs-path.sh" "$PLUGIN_ROOT/scripts/lib/wsl-notice.sh" "$CG_LIB")"
if has_line "$msys_unc_out" "NORM://wsl.localhost/Ubuntu/work/dev/gate-record" \
  && has_text "$msys_unc_out" "UNC サーバー直下" \
  && has_text "$msys_unc_out" "ドライブ直下"; then
  ok "C7l: MSYS ホストで UNC パスの先頭 // を保持し、UNC サーバー直下とドライブ直下 /c を拒否する"
else
  bad "C7l: MSYS UNC / ドライブ直下境界が不正: ${msys_unc_out}"
fi

# C7m: detached HEAD リポジトリ + 単引用符付きパス後始末 + 末尾改行なしカスタムゲート出力
REPO_DETACHED="$WORK/repo-detached"
ff_git_fixture_init "$REPO_DETACHED"
cat > "$REPO_DETACHED/no-nl-gate.sh" <<'NONL'
#!/usr/bin/env bash
set -euo pipefail
printf 'RECORD_VERSION=1\nSTATUS=pass\nCOMMIT=%s\nBRANCH=HEAD\nDIRTY=no\nGATE=custom\nMODE=custom\nSUITES=\nSTALE_ONLY_FAILED=\nCOVERS_DIFF=\nUNVERIFIED_STEPS=\nRESULT=ok\nRECORDED_AT=2026-11-27T00:00:00Z\n' "$(git rev-parse HEAD)" > "${FF_GATE_RECORD_FILE:?}"
printf 'NO_TRAILING_NEWLINE'
NONL
chmod +x "$REPO_DETACHED/no-nl-gate.sh"
git -C "$REPO_DETACHED" add -A
git -C "$REPO_DETACHED" commit -q -m "chore: detached fixture"
git -C "$REPO_DETACHED" checkout -q --detach HEAD
QUOTE_WT_ROOT="$WORK/wt's dir"
run_cg "$REPO_DETACHED" :: --worktree-root "$QUOTE_WT_ROOT" --gate-cmd bash -- ./no-nl-gate.sh
C7M_BRANCH="$(get_kv "$CG_OUT" CLEAN_GATE_BRANCH)"
C7M_HEAD="$(get_kv "$CG_OUT" CLEAN_GATE_HEAD)"
C7M_WT="$(get_kv "$CG_OUT" CLEAN_GATE_WORKTREE)"
C7M_SDIR="$(get_kv "$CG_OUT" CLEAN_GATE_SESSION_DIR)"
C7M_CLEANUP="$(get_kv "$CG_OUT" CLEAN_GATE_CLEANUP_CMD)"
c7m_cl_rc=0
bash -c "$C7M_CLEANUP" >/dev/null 2>&1 || c7m_cl_rc=$?
if [ "$CG_RC" -eq 0 ] && [ "$C7M_BRANCH" = "(detached)" ] \
  && [ "$C7M_HEAD" = "$(git -C "$REPO_DETACHED" rev-parse HEAD)" ] \
  && [ "$c7m_cl_rc" -eq 0 ] && [ ! -e "$C7M_WT" ] && [ ! -e "$C7M_SDIR" ]; then
  ok "C7m: detached HEAD・単引用符含むパス・末尾改行なしカスタムゲート出力でも抽出と後始末が成立する"
else
  bad "C7m: detached / 単引用符 / 末尾改行なし境界が不正 (rc=${CG_RC} branch=${C7M_BRANCH} head=${C7M_HEAD} cl_rc=${c7m_cl_rc}): ${CG_ERR}"
fi

# C7n: 別ディレクトリを指す GIT_WORK_TREE 継承下でも cwd のリポジトリを対象に完走する（R2-W1）
run_cg "$REPO" "GIT_WORK_TREE=$WORK" :: --worktree-root "$WORK/wt-c7n"
C7N_CLEANUP="$(get_kv "$CG_OUT" CLEAN_GATE_CLEANUP_CMD)"
if [ "$CG_RC" -eq 0 ] && [ "$(get_kv "$CG_OUT" CLEAN_GATE_HEAD)" = "$HEAD_SHA" ]; then
  ok "C7n: 誤った GIT_WORK_TREE 継承下でも cwd のリポジトリを正しく解決して完走する"
  bash -c "$C7N_CLEANUP" >/dev/null 2>&1 || true
else
  bad "C7n: 誤った GIT_WORK_TREE 継承でリポジトリ特定に失敗 (rc=${CG_RC}): ${CG_ERR}"
fi

# C7o: SIGTERM 中断時に外部 --gate-record の 0 バイト予約を回収し後始末コマンドを出す（R2-W4）
TERM_REC="$WORK/ext-record/term-reserved-record"
TERM_OUT="$WORK/c7o.out"
TERM_ERR="$WORK/c7o.err"
TERM_STARTED="$WORK/c7o.started"
rm -f "$TERM_REC" "$TERM_OUT" "$TERM_ERR" "$TERM_STARTED"
(
  cd "$REPO_NOMCP"
  for _skip_var in $(compgen -e FF_DEV_TOOLKIT_SKIP 2>/dev/null || true); do unset "$_skip_var"; done
  exec env -u FF_RUN_ALL_NESTED -u FF_GATE_RECORD -u FF_GATE_RECORD_FILE \
    -u FF_DEV_TOOLKIT_ROOT -u CLAUDE_PLUGIN_ROOT -u GROK_PLUGIN_ROOT -u FF_DEV_TOOLKIT_SKILL_FILE \
    -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR \
    -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES -u GIT_PREFIX \
    FF_DEV_TOOLKIT_STATE_DIR="$WORK/state-default" \
    PATH="${STUB_BIN}:${PATH}" \
    bash "$FINISH" clean-gate --worktree-root "$WORK/wt-c7o" --gate-record "$TERM_REC" \
      --gate-cmd bash -- -c "touch '${TERM_STARTED}'; sleep 30"
) >"$TERM_OUT" 2>"$TERM_ERR" &
c7o_pid=$!
c7o_wait=0
while [ ! -f "$TERM_STARTED" ] && [ "$c7o_wait" -lt 100 ]; do
  sleep 0.1
  c7o_wait=$((c7o_wait + 1))
done
c7o_rc=0
if [ -f "$TERM_STARTED" ]; then
  kill -TERM "$c7o_pid" 2>/dev/null || true
  wait "$c7o_pid" || c7o_rc=$?
else
  kill -KILL "$c7o_pid" 2>/dev/null || true
  wait "$c7o_pid" 2>/dev/null || true
fi
C7O_OUT_TXT="$(cat "$TERM_OUT" 2>/dev/null || true)"
C7O_ERR_TXT="$(cat "$TERM_ERR" 2>/dev/null || true)"
C7O_WT="$(get_kv "$C7O_OUT_TXT" CLEAN_GATE_WORKTREE)"
C7O_CLEANUP="$(get_kv "$C7O_OUT_TXT" CLEAN_GATE_CLEANUP_CMD)"
c7o_cl_rc=1
if [ -n "$C7O_CLEANUP" ]; then
  c7o_cl_rc=0
  bash -c "$C7O_CLEANUP" >/dev/null 2>&1 || c7o_cl_rc=$?
fi
if [ "$c7o_rc" -eq 143 ] && [ ! -e "$TERM_REC" ] && [ -n "$C7O_CLEANUP" ] \
  && [ "$c7o_cl_rc" -eq 0 ] && [ ! -e "$C7O_WT" ] && has_text "$C7O_ERR_TXT" "シグナルで中断"; then
  ok "C7o: SIGTERM 中断時に外部 --gate-record の空予約を回収し後始末コマンドで worktree を片付けられる"
else
  bad "C7o: SIGTERM 中断時の回収・後始末が不正 (rc=${c7o_rc} rec_exists=$([ -e "$TERM_REC" ] && echo yes || echo no) cl_rc=${c7o_cl_rc} err=${C7O_ERR_TXT})"
fi

REACHED_END=1
echo ""
if [ "$FAIL" -gt 0 ]; then
  echo "✗ clean-gate: ${FAIL} 件失敗（pass ${PASS}）" >&2
  exit 1
fi
echo "✓ clean-gate: 全 ${PASS} 件 pass"
