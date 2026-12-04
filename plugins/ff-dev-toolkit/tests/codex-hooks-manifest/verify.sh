#!/usr/bin/env bash
#
# codex-hooks-manifest: Codex CLI 向けマニフェスト（.codex-plugin/plugin.json）と
# Codex 用フック定義（hooks/hooks.codex.json）の整合・起動再現・変異検出。
#
# 背景:
#   Codex CLI 0.173.0 は hooks の onFailure: "block" を解釈し、フック本体の不在・起動失敗
#   だけでなく、プラグイン更新に伴う trusted_content_hash 失効（plugin contents changed;
#   hook approval required）でスクリプト未起動のまま Failed 扱いになったときも全シェル
#   コマンドを PreToolUse Blocked で遮断する。
#   そこで .codex-plugin/plugin.json に "hooks": "./hooks/hooks.codex.json" を宣言し、
#   Codex だけ onFailure を外した fail-open 派生を読ませることで、信頼済み状態の通常ガード
#   判定と Claude Code / Antigravity 側の fail-closed 保護を両立する。
#
# 検証内容:
#   1. 静的契約: .codex-plugin/plugin.json の構文・name/version の .claude-plugin/plugin.json
#      との一致・skills/hooks/mcpServers の参照先実在、hooks/hooks.codex.json が hooks/hooks.json
#      から onFailure を除去した構造と完全一致すること、hooks.codex.json に onFailure が 0 件、
#      hooks.json 側には guard-gate-in-flight / guard-review-in-flight の onFailure: "block" が
#      維持されていること。
#   2. Codex 起動再現: CLAUDE_PLUGIN_ROOT と PLUGIN_ROOT をプラグイン実体へ設定し、
#      hooks/hooks.codex.json から抽出した実コマンド文字列を Codex 形式の stdin JSON
#      （model あり・permission_mode: bypassPermissions・tool_name: Bash）で実行:
#      - 非 git 空ディレクトリで SessionStart / UserPromptSubmit / PreToolUse / PostToolUse / Stop
#        の全同期ハンドラが rc=0 で通ること（true を止めない）
#      - 全件ゲート走行中ロックありの隔離 git リポジトリで guard-gate-in-flight.sh が
#        permissionDecision: "deny" で作業ツリー書込コマンドを遮断すること
#      - CLAUDE_PLUGIN_ROOT 未設定 / フック本体不在時にコマンド自体は非 0 で落ちる一方、
#        hooks.codex.json 側に onFailure が無いため Codex 側で fail-open 契約が成り立つこと
#   3. 針が当たらない入力の既定（隔離コピーへの 7 独立変異）:
#      (a) .codex-plugin/plugin.json 不在、(b) version 不一致、(c) hooks パス改変、
#      (d) hooks.codex.json に onFailure: "block" 混入、(e) hooks.codex.json の timeout 改変ドリフト、
#      (f) hooks.codex.json 破損 JSON、(g) hooks.json から onFailure: "block" 削除
#      がいずれも検証関数を赤（非 0）にすることを毎回実測する。
#
# 空振り検出: 隔離コピーへの 7 独立変異（manifest 不在 / version 不一致 / hooks パス改変 / hooks.codex.json への onFailure: "block" 混入 / hooks.codex.json timeout 改変ドリフト / 不正 JSON / hooks.json から onFailure: "block" 削除）がすべて赤（rc=1）になり、無変異対照は全件緑（2026-12-04 macOS 実測）。
#
# 依存の宣言（変更ベースの部分ゲートが、この suite を選ぶ変更）:
# run-all-depends: .claude-plugin/plugin.json .codex-plugin/plugin.json .mcp.codex.json hooks/hooks.json hooks/hooks.codex.json hooks/*.sh tests/lib/git-fixture.sh tests/lib/gate-in-flight.sh
# run-all-not-depends: tests/run-all.sh 走行中ロック .meta の label 文字列（実体は実行しない）

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
PLUGIN_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"

# shellcheck source=../lib/git-fixture.sh
. "$SCRIPT_DIR/../lib/git-fixture.sh"
# shellcheck source=../lib/gate-in-flight.sh
. "$SCRIPT_DIR/../lib/gate-in-flight.sh"

if ! command -v jq >/dev/null 2>&1; then
  echo "✗ codex-hooks-manifest: jq が見つかりません（検証不能のため赤）" >&2
  exit 1
fi

TMP="$(mktemp -d "${TMPDIR:-/tmp}/codex-hooks-manifest.XXXXXX")"
SLEEP_PID=""
FF_REACHED_END=0
cleanup() {
  local rc=$?
  if [ -n "$SLEEP_PID" ]; then
    kill "$SLEEP_PID" 2>/dev/null || true
    wait "$SLEEP_PID" 2>/dev/null || true
  fi
  rm -rf "$TMP"
  if [ "$rc" -eq 0 ] && [ "$FF_REACHED_END" -ne 1 ]; then
    echo "✗ codex-hooks-manifest: 最後まで到達しませんでした（途中で中断）" >&2
    exit 1
  fi
  exit "$rc"
}
trap cleanup EXIT

PASS=0
FAIL=0
ok()  { printf '  ✓ %s\n' "$1"; PASS=$((PASS + 1)); }
bad() { printf '  ✗ %s\n' "$1" >&2; FAIL=$((FAIL + 1)); }

# 静的契約の検証本体（実体と変異コピーの両方から同じ関数を呼ぶ）
validate_manifest_and_hooks() { # $1: plugin_root
  local root="$1"
  local claude_manifest="$root/.claude-plugin/plugin.json"
  local codex_manifest="$root/.codex-plugin/plugin.json"
  local base_hooks="$root/hooks/hooks.json"
  local codex_hooks="$root/hooks/hooks.codex.json"
  local c_name="" x_name="" c_ver="" x_ver="" hooks_rel="" skills_rel="" mcp_rel=""
  local on_fail_cnt="" gate_on_fail_cnt="" review_on_fail_cnt=""

  [ -f "$claude_manifest" ] || { echo "missing .claude-plugin/plugin.json" >&2; return 1; }
  [ -f "$codex_manifest" ] || { echo "missing .codex-plugin/plugin.json" >&2; return 1; }
  [ -f "$base_hooks" ] || { echo "missing hooks/hooks.json" >&2; return 1; }
  [ -f "$codex_hooks" ] || { echo "missing hooks/hooks.codex.json" >&2; return 1; }

  jq empty "$claude_manifest" 2>/dev/null || { echo "invalid JSON: .claude-plugin/plugin.json" >&2; return 1; }
  jq empty "$codex_manifest" 2>/dev/null || { echo "invalid JSON: .codex-plugin/plugin.json" >&2; return 1; }
  jq empty "$base_hooks" 2>/dev/null || { echo "invalid JSON: hooks/hooks.json" >&2; return 1; }
  jq empty "$codex_hooks" 2>/dev/null || { echo "invalid JSON: hooks/hooks.codex.json" >&2; return 1; }

  c_name="$(jq -er '.name | strings | select(length > 0)' "$claude_manifest" 2>/dev/null)" || { echo "missing name in .claude-plugin/plugin.json" >&2; return 1; }
  x_name="$(jq -er '.name | strings | select(length > 0)' "$codex_manifest" 2>/dev/null)" || { echo "missing name in .codex-plugin/plugin.json" >&2; return 1; }
  [ "$c_name" = "$x_name" ] || { echo "name mismatch: claude=${c_name} codex=${x_name}" >&2; return 1; }

  c_ver="$(jq -er '.version | strings | select(length > 0)' "$claude_manifest" 2>/dev/null)" || { echo "missing version in .claude-plugin/plugin.json" >&2; return 1; }
  x_ver="$(jq -er '.version | strings | select(length > 0)' "$codex_manifest" 2>/dev/null)" || { echo "missing version in .codex-plugin/plugin.json" >&2; return 1; }
  [ "$c_ver" = "$x_ver" ] || { echo "version mismatch: claude=${c_ver} codex=${x_ver}" >&2; return 1; }

  hooks_rel="$(jq -er '.hooks | strings' "$codex_manifest" 2>/dev/null)" || { echo "missing hooks field in .codex-plugin/plugin.json" >&2; return 1; }
  [ "$hooks_rel" = "./hooks/hooks.codex.json" ] || { echo "unexpected hooks path: ${hooks_rel}" >&2; return 1; }

  skills_rel="$(jq -er '.skills | strings' "$codex_manifest" 2>/dev/null)" || { echo "missing skills field in .codex-plugin/plugin.json" >&2; return 1; }
  [ -d "$root/${skills_rel#./}" ] || { echo "skills path not found: ${skills_rel}" >&2; return 1; }

  mcp_rel="$(jq -er '.mcpServers | strings' "$codex_manifest" 2>/dev/null)" || { echo "missing mcpServers field in .codex-plugin/plugin.json" >&2; return 1; }
  [ -f "$root/${mcp_rel#./}" ] || { echo "mcpServers path not found: ${mcp_rel}" >&2; return 1; }

  on_fail_cnt="$(jq '[.. | objects | select(has("onFailure"))] | length' "$codex_hooks")"
  [ "$on_fail_cnt" = "0" ] || { echo "hooks.codex.json still has onFailure entries: ${on_fail_cnt}" >&2; return 1; }

  gate_on_fail_cnt="$(jq '[.hooks.PreToolUse[]?.hooks[]? | select(.onFailure == "block" and (.command | contains("guard-gate-in-flight.sh")))] | length' "$base_hooks")"
  [ "$gate_on_fail_cnt" = "1" ] || { echo "hooks.json lost guard-gate-in-flight onFailure:block (count=${gate_on_fail_cnt})" >&2; return 1; }
  review_on_fail_cnt="$(jq '[.hooks.PreToolUse[]?.hooks[]? | select(.onFailure == "block" and (.command | contains("guard-review-in-flight.sh")))] | length' "$base_hooks")"
  [ "$review_on_fail_cnt" = "1" ] || { echo "hooks.json lost guard-review-in-flight onFailure:block (count=${review_on_fail_cnt})" >&2; return 1; }

  if ! jq -e -n --slurpfile base "$base_hooks" --slurpfile codex "$codex_hooks" \
    '($base[0] | del(.hooks[][].hooks[].onFailure)) == $codex[0]' >/dev/null 2>&1; then
    echo "hooks.codex.json drifted from hooks.json (without onFailure)" >&2
    return 1
  fi

  return 0
}

echo "== 1. 静的契約（.codex-plugin/plugin.json と hooks/hooks.codex.json の整合） =="
if err_msg="$(validate_manifest_and_hooks "$PLUGIN_ROOT" 2>&1)"; then
  ok "マニフェスト整合・hooks.codex.json の厳密派生・onFailure 除去・hooks.json fail-closed 非回帰"
else
  bad "静的契約違反: ${err_msg}"
fi

# hooks.codex.json が参照する全スクリプトファイルが実在すること
missing_scripts=0
script_count=0
while IFS= read -r rel_script; do
  [ -n "$rel_script" ] || continue
  script_count=$((script_count + 1))
  if [ ! -f "$PLUGIN_ROOT/$rel_script" ]; then
    bad "hooks.codex.json の参照先スクリプトが不在: $rel_script"
    missing_scripts=$((missing_scripts + 1))
  fi
done < <(jq -r '.hooks[][].hooks[].command' "$PLUGIN_ROOT/hooks/hooks.codex.json" \
  | grep -oE '\$\{CLAUDE_PLUGIN_ROOT\}/hooks/[A-Za-z0-9._-]+\.sh' \
  | sed 's|^\${CLAUDE_PLUGIN_ROOT}/||' \
  | sort -u)

if [ "$script_count" -ge 10 ] && [ "$missing_scripts" -eq 0 ]; then
  ok "hooks.codex.json の参照先スクリプト ${script_count} 件がすべて実在する"
else
  bad "hooks.codex.json の参照先スクリプト検証に失敗（count=${script_count} missing=${missing_scripts}）"
fi

echo "== 2. Codex フック起動再現（実コマンド抽出 + Codex 形式 stdin JSON） =="
EMPTY_CWD="$TMP/empty-cwd"
ISO_STATE="$TMP/state"
ISO_HOME="$TMP/home"
mkdir -p "$EMPTY_CWD" "$ISO_STATE" "$ISO_HOME"

# 非 git 空ディレクトリで各イベントの同期コマンドが exit 0 かつ deny なしで完走する
run_codex_hook() { # $1: event $2: cmd $3: cwd $4: stdin_json
  local ev="$1" cmd="$2" cwd="$3" payload="$4" rc=0
  printf '%s' "$payload" > "$TMP/stdin.json"
  (
    cd "$cwd"
    env -u GIT_DIR -u GIT_WORK_TREE -u CLAUDECODE -u CLAUDE_PROJECT_DIR -u GROK_PLUGIN_ROOT -u XDG_CACHE_HOME \
      HOME="$ISO_HOME" \
      FF_DEV_TOOLKIT_STATE_DIR="$ISO_STATE" \
      FF_DEV_TOOLKIT_SKIP="auto-update,update-check" \
      FF_DEV_TOOLKIT_UPDATE_CACHE_DIR="$TMP/update-cache" \
      CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" \
      PLUGIN_ROOT="$PLUGIN_ROOT" \
      GIT_CEILING_DIRECTORIES="$TMP" \
      sh -c "$cmd" < "$TMP/stdin.json"
  ) >"$TMP/stdout.log" 2>"$TMP/stderr.log" || rc=$?
  return "$rc"
}

CODEX_COMMON_TAIL='"session_id":"codex-3150-test","turn_id":"turn-1","transcript_path":"'"$TMP"'/rollout.jsonl","cwd":"'"$EMPTY_CWD"'","model":"gpt-6.2-sol","permission_mode":"bypassPermissions"'
: > "$TMP/rollout.jsonl"

checked_cmds=0
for ev in SessionStart UserPromptSubmit PreToolUse PostToolUse Stop; do
  case "$ev" in
    SessionStart)
      payload='{"hook_event_name":"SessionStart",'"$CODEX_COMMON_TAIL"'}'
      jq_filter='.hooks.SessionStart[]?.hooks[]? | select((.async // false) == false) | .command'
      ;;
    UserPromptSubmit)
      payload='{"hook_event_name":"UserPromptSubmit","prompt":"Run true",'"$CODEX_COMMON_TAIL"'}'
      jq_filter='.hooks.UserPromptSubmit[]?.hooks[]? | .command'
      ;;
    PreToolUse)
      payload='{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"true"},"tool_use_id":"exec-1",'"$CODEX_COMMON_TAIL"'}'
      jq_filter='.hooks.PreToolUse[]? | (.matcher // "") as $m | select($m != "" and ("Bash" | test($m))) | .hooks[]? | .command'
      ;;
    PostToolUse)
      payload='{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"true"},"tool_response":{"exit_code":0},'"$CODEX_COMMON_TAIL"'}'
      jq_filter='.hooks.PostToolUse[]? | (.matcher // "") as $m | select($m != "" and ("Bash" | test($m))) | .hooks[]? | .command'
      ;;
    Stop)
      payload='{"hook_event_name":"Stop","stop_hook_active":false,'"$CODEX_COMMON_TAIL"'}'
      jq_filter='.hooks.Stop[]?.hooks[]? | .command'
      ;;
  esac
  ev_count=0
  while IFS= read -r cmd; do
    [ -n "$cmd" ] || continue
    ev_count=$((ev_count + 1))
    checked_cmds=$((checked_cmds + 1))
    rc=0
    run_codex_hook "$ev" "$cmd" "$EMPTY_CWD" "$payload" || rc=$?
    if [ "$rc" -ne 0 ]; then
      bad "${ev}#${ev_count}: rc=${rc} で失敗（stderr: $(head -c 200 "$TMP/stderr.log")）"
    elif [ "$ev" = "PreToolUse" ] && grep -q '"permissionDecision"[[:space:]]*:[[:space:]]*"deny"' "$TMP/stdout.log"; then
      bad "${ev}#${ev_count}: true コマンドを誤って deny した"
    elif [ "$ev" = "Stop" ] && [ -s "$TMP/stdout.log" ]; then
      bad "${ev}#${ev_count}: Codex の Stop で stdout が無音でない: $(head -c 200 "$TMP/stdout.log")"
    else
      ok "${ev}#${ev_count}: Codex 起動環境で exit 0（true 通過・非ブロック）"
    fi
  done < <(jq -r "$jq_filter" "$PLUGIN_ROOT/hooks/hooks.codex.json")
  if [ "$ev_count" -eq 0 ]; then
    bad "${ev}: hooks.codex.json から対象コマンドが 0 件しか抽出されなかった"
  fi
done

if [ "$checked_cmds" -ge 12 ]; then
  ok "全 5 イベント計 ${checked_cmds} 本の同期コマンドを Codex 形式で実走確認した"
else
  bad "実走確認したコマンド数が少なすぎる（${checked_cmds} < 12）"
fi

# 全件ゲート走行中ロックありで guard-gate-in-flight.sh が作業ツリー書込コマンドを遮断する
LOCK_REPO="$TMP/lock-repo"
GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 HOME="$ISO_HOME" ff_git_fixture_init "$LOCK_REPO"
GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 HOME="$ISO_HOME" \
  git -C "$LOCK_REPO" -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q --no-verify --allow-empty -m init
sleep 60 &
SLEEP_PID=$!
LSTART="$(ff_gate_ps_lstart "$SLEEP_PID" || true)"
if [ -z "$LSTART" ]; then
  bad "ps -o lstart= で走行中ロック用プロセスの起動時刻を取得できない（環境非対応または取得失敗）"
else
  LOCK_DIR="$LOCK_REPO/.git/ff-dev-toolkit/run-all-in-flight"
  mkdir -p "$LOCK_DIR"
  printf '%s\n' "$LSTART" > "$LOCK_DIR/$SLEEP_PID"
  printf 'label=tests/run-all.sh\ntree=%s\n' "$LOCK_REPO" > "$LOCK_DIR/$SLEEP_PID.meta"

  GATE_CMD="$(jq -r '[.hooks.PreToolUse[]? | (.matcher // "") as $m | select($m != "" and ("Bash" | test($m))) | .hooks[]? | select(.command | contains("guard-gate-in-flight.sh")) | .command][0] // ""' "$PLUGIN_ROOT/hooks/hooks.codex.json")"
  if [ -z "$GATE_CMD" ]; then
    bad "hooks.codex.json から Bash 向け guard-gate-in-flight.sh コマンドを抽出できない"
  else
    LOCK_PAYLOAD='{"hook_event_name":"PreToolUse","session_id":"codex-3150-lock","cwd":"'"$LOCK_REPO"'","model":"gpt-6.2-sol","permission_mode":"bypassPermissions","tool_name":"Bash","tool_input":{"command":"echo changed > a.txt"},"tool_use_id":"exec-lock"}'
    rc=0
    run_codex_hook "PreToolUse" "$GATE_CMD" "$LOCK_REPO" "$LOCK_PAYLOAD" || rc=$?
    if [ "$rc" -eq 0 ] && jq -e '.hookSpecificOutput.permissionDecision == "deny"' "$TMP/stdout.log" >/dev/null 2>&1; then
      ok "全件ゲート走行中ロックありで hooks.codex.json の guard-gate-in-flight.sh が書込を deny で遮断する"
    else
      bad "走行中ロックありの書込が deny されない（rc=${rc} stdout=$(head -c 200 "$TMP/stdout.log")）"
    fi

    # フック本体不在時: コマンドは非 0 終了するが、hooks.codex.json 側に onFailure が無いため Codex では fail-open
    rc=0
    (
      cd "$EMPTY_CWD"
      env -u CLAUDE_PLUGIN_ROOT -u PLUGIN_ROOT sh -c "$GATE_CMD" < /dev/null
    ) >"$TMP/missing.out" 2>"$TMP/missing.err" || rc=$?
    if [ "$rc" -ne 0 ]; then
      ok "CLAUDE_PLUGIN_ROOT 未設定時は起動失敗（rc=${rc}）を再現し、hooks.codex.json 側の onFailure 非設定で fail-open 契約と整合する"
    else
      bad "CLAUDE_PLUGIN_ROOT 未設定なのに起動失敗を再現できなかった（rc=0）"
    fi
  fi
fi

echo "== 3. 針が当たらない入力の既定（隔離コピーへの 7 独立変異） =="
make_copy() { # $1: dst
  mkdir -p "$1/.claude-plugin" "$1/.codex-plugin" "$1/hooks" "$1/skills"
  cp "$PLUGIN_ROOT/.claude-plugin/plugin.json" "$1/.claude-plugin/plugin.json"
  cp "$PLUGIN_ROOT/.codex-plugin/plugin.json" "$1/.codex-plugin/plugin.json"
  cp "$PLUGIN_ROOT/.mcp.codex.json" "$1/.mcp.codex.json"
  cp "$PLUGIN_ROOT/hooks/hooks.json" "$1/hooks/hooks.json"
  cp "$PLUGIN_ROOT/hooks/hooks.codex.json" "$1/hooks/hooks.codex.json"
}

assert_mutation_red() { # $1: label $2: dir
  if validate_manifest_and_hooks "$2" >/dev/null 2>&1; then
    bad "変異検出漏れ: $1 が緑のまま通過した"
  else
    ok "変異検出: $1 を赤で検出"
  fi
}

# 無変異対照
M0="$TMP/mut-control"
make_copy "$M0"
if validate_manifest_and_hooks "$M0" >/dev/null 2>&1; then
  ok "無変異対照コピーが緑"
else
  bad "無変異対照コピーが赤"
fi

# (a) .codex-plugin/plugin.json 不在
M1="$TMP/mut-missing-manifest"
make_copy "$M1"
rm -f "$M1/.codex-plugin/plugin.json"
assert_mutation_red "(a) .codex-plugin/plugin.json 不在" "$M1"

# (b) version 不一致
M2="$TMP/mut-version-drift"
make_copy "$M2"
jq '.version = "0.0.0"' "$M2/.codex-plugin/plugin.json" > "$M2/tmp.json" && mv "$M2/tmp.json" "$M2/.codex-plugin/plugin.json"
assert_mutation_red "(b) .codex-plugin/plugin.json の version 不一致" "$M2"

# (c) hooks パス改変
M3="$TMP/mut-hooks-path"
make_copy "$M3"
jq '.hooks = "./hooks/hooks.json"' "$M3/.codex-plugin/plugin.json" > "$M3/tmp.json" && mv "$M3/tmp.json" "$M3/.codex-plugin/plugin.json"
assert_mutation_red "(c) .codex-plugin/plugin.json の hooks パス改変" "$M3"

# (d) hooks.codex.json へ onFailure: "block" 混入
M4="$TMP/mut-codex-onfailure"
make_copy "$M4"
jq '.hooks.PreToolUse[0].hooks[0].onFailure = "block"' "$M4/hooks/hooks.codex.json" > "$M4/tmp.json" && mv "$M4/tmp.json" "$M4/hooks/hooks.codex.json"
assert_mutation_red "(d) hooks.codex.json への onFailure:block 混入" "$M4"

# (e) hooks.codex.json の timeout 改変ドリフト
M5="$TMP/mut-codex-drift"
make_copy "$M5"
jq '.hooks.Stop[0].hooks[0].timeout = 99' "$M5/hooks/hooks.codex.json" > "$M5/tmp.json" && mv "$M5/tmp.json" "$M5/hooks/hooks.codex.json"
assert_mutation_red "(e) hooks.codex.json の timeout 改変ドリフト" "$M5"

# (f) hooks.codex.json 破損 JSON
M6="$TMP/mut-broken-json"
make_copy "$M6"
printf '{ broken\n' > "$M6/hooks/hooks.codex.json"
assert_mutation_red "(f) hooks.codex.json の破損 JSON" "$M6"

# (g) hooks.json から onFailure: "block" を削除（Claude Code / Antigravity の fail-closed 退行）
M7="$TMP/mut-base-drop-onfailure"
make_copy "$M7"
jq 'del(.hooks.PreToolUse[0].hooks[0].onFailure)' "$M7/hooks/hooks.json" > "$M7/tmp.json" && mv "$M7/tmp.json" "$M7/hooks/hooks.json"
assert_mutation_red "(g) hooks.json から onFailure:block 削除" "$M7"

printf '\ncodex-hooks-manifest: passed=%d failed=%d\n' "$PASS" "$FAIL"
FF_REACHED_END=1
[ "$FAIL" -eq 0 ]
