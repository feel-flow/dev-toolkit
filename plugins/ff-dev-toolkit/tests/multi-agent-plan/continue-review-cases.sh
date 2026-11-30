#!/usr/bin/env bash
# multi-agent-plan/verify.sh の追加ケース群: --continue-review の担当 CLI 引き継ぎ（Issue `#3012`）。
# verify.sh が source して run_continue_review_cases を呼ぶ（直接実行しない）。

run_continue_review_cases() {
  echo ""
  echo "== --continue-review 担当 CLI 引き継ぎ =="

  local cr_work="$TMP/continue-review-3012"
  local cr_bin="$cr_work/bin"
  local cr_home="$cr_work/home"
  local cr_xdg="$cr_work/xdg"
  local cr_ev="$cr_work/ev"
  mkdir -p "$cr_bin" "$cr_home" "$cr_xdg" "$cr_ev"

  # precheck・モデル起動回数を数える stub CLI 群（実 CLI は一切起動しない）
  cat > "$cr_bin/codex" <<SH
#!/usr/bin/env bash
if [ "\${1:-}" = "--version" ]; then echo "codex-cli 9.9.9"; exit 0; fi
if [ "\${1:-}" = "app-server" ]; then
  echo x >> "$cr_work/codex-precheck-calls"
  mode="\$(cat "$cr_work/codex-quota")"
  while IFS= read -r l; do
    case "\$l" in
      *'"id":0'*) echo '{"id":0,"result":{"userAgent":"stub"}}' ;;
      *'"id":1'*)
        case "\$mode" in
          exhausted) echo '{"id":1,"result":{"ordinaryUsageAllowed":false,"rateLimits":{"rateLimitReachedType":"workspace_owner_credits_depleted","credits":{"hasCredits":false,"unlimited":false,"balance":"0"}}}}' ;;
          *) echo '{"id":1,"result":{"ordinaryUsageAllowed":true,"rateLimits":{"rateLimitReachedType":null,"credits":{"hasCredits":true,"unlimited":false}}}}' ;;
        esac
        ;;
    esac
  done
  exit 0
fi
echo x >> "$cr_work/codex-model-calls"
out_file=""
prev=""
for a in "\$@"; do
  if [ "\$prev" = "-o" ]; then out_file="\$a"; prev=""; continue; fi
  prev="\$a"
done
cat >/dev/null
if [ -n "\$out_file" ]; then
  printf '## Findings\n- verdict: none\n' > "\$out_file"
fi
printf '## Findings\n- verdict: none\n'
SH
  cat > "$cr_bin/claude" <<SH
#!/usr/bin/env bash
if [ "\${1:-}" = "auth" ] && [ "\${2:-}" = "status" ]; then
  echo x >> "$cr_work/claude-precheck-calls"
  case "\$(cat "$cr_work/claude-auth")" in
    out) printf '{"loggedIn":false,"authMethod":"none","apiProvider":"firstParty"}\n'; exit 1 ;;
    *) printf '{"loggedIn":true,"authMethod":"claude.ai","apiProvider":"firstParty"}\n'; exit 0 ;;
  esac
fi
echo x >> "$cr_work/claude-model-calls"
cat >/dev/null
printf '## Findings\n- verdict: none\n'
SH
  cat > "$cr_bin/copilot" <<'SH'
#!/usr/bin/env bash
cat >/dev/null
printf '## Findings\n- verdict: none\n'
SH
  cat > "$cr_bin/grok" <<'SH'
#!/usr/bin/env bash
cat >/dev/null
printf '## Findings\n- verdict: none\n'
SH
  chmod +x "$cr_bin/codex" "$cr_bin/claude" "$cr_bin/copilot" "$cr_bin/grok"

  printf 'available\n' > "$cr_work/codex-quota"
  printf 'in\n' > "$cr_work/claude-auth"

  # 証跡 JSON を作るヘルパー（1 巡目 route=full 相当や parent 連鎖を素早く生成）
  # 証跡は schema=1・id・plan の最小構造（dry-run 計画の入力。begin/finish 統合は review-evidence でも検証）
  local ev_full="$cr_ev/round1-full.json"
  cat > "$ev_full" <<'JSON'
{
  "schema": 1,
  "id": "round1-full-id",
  "main": "claude-code",
  "plan": [
    "claude-code:code-review",
    "claude-code:error-handler-hunt",
    "claude-code:test-analysis",
    "claude-code:comment-analysis",
    "codex-cli:comprehensive-review"
  ],
  "results": {
    "claude-code:code-review": "complete",
    "claude-code:error-handler-hunt": "complete",
    "claude-code:test-analysis": "complete",
    "claude-code:comment-analysis": "complete",
    "codex-cli:comprehensive-review": "complete"
  },
  "parent": null
}
JSON

  # 2 巡目で code-review だけ codex-cli が担当し、parent に 1 巡目を持つ 3 巡目用証跡
  local ev_round2="$cr_ev/round2-chained.json"
  python3 - "$ev_full" "$ev_round2" <<'PY'
import json, sys
parent = json.loads(open(sys.argv[1], encoding='utf-8').read())
child = {
    "schema": 1,
    "id": "round2-chained-id",
    "main": "claude-code",
    "plan": ["codex-cli:code-review"],
    "results": {"codex-cli:code-review": "complete"},
    "parent": parent,
}
open(sys.argv[2], 'w', encoding='utf-8').write(json.dumps(child, indent=2) + '\n')
PY

  local ev_metered="$cr_ev/round1-metered.json"
  cat > "$ev_metered" <<'JSON'
{
  "schema": 1,
  "id": "round1-metered-id",
  "main": "",
  "plan": ["copilot-cli:code-review"],
  "results": {"copilot-cli:code-review": "complete"},
  "parent": null
}
JSON

  local ev_bad_persp="$cr_ev/bad-persp.json"
  cat > "$ev_bad_persp" <<'JSON'
{
  "schema": 1,
  "id": "bad-persp-id",
  "main": "",
  "plan": ["claude-code:no-such-perspective"],
  "results": {"claude-code:no-such-perspective": "complete"},
  "parent": null
}
JSON

  local ev_bad_cli="$cr_ev/bad-cli.json"
  cat > "$ev_bad_cli" <<'JSON'
{
  "schema": 1,
  "id": "bad-cli-id",
  "main": "",
  "plan": ["retired-cli:code-review"],
  "results": {"retired-cli:code-review": "complete"},
  "parent": null
}
JSON

  # git-path-isolation: python3 / git の親ディレクトリ全体は追加せず個別 symlink で隔離する
  local cr_tools="$cr_work/tools"
  mkdir -p "$cr_tools"
  ln -sf "$(command -v python3)" "$cr_tools/python3"
  ln -sf "$(command -v git)" "$cr_tools/git"
  local cr_path_base="${cr_tools}:/usr/bin:/bin"

  # <log> <bin_dir> <xdg_dir> [env...] -- [multi-agent args...]
  cr_run() {
    local log="$1" bdir="$2" xdir="$3"; shift 3
    local -a envs=() args=()
    while [ $# -gt 0 ] && [ "$1" != "--" ]; do envs+=("$1"); shift; done
    [ "${1:-}" = "--" ] && shift
    args=("$@")
    : > "$cr_work/codex-precheck-calls"
    : > "$cr_work/claude-precheck-calls"
    : > "$cr_work/codex-model-calls"
    : > "$cr_work/claude-model-calls"
    CR_RC=0
    (
      cd "${CR_RUN_REPO:-$REPO}"
      run_isolated \
        -u FF_DEV_TOOLKIT_ROOT -u CLAUDE_PLUGIN_ROOT -u GROK_PLUGIN_ROOT \
        -u FF_DEV_TOOLKIT_SKILL_FILE -u FF_DEV_TOOLKIT_PROJECT_ROOT \
        -u ANTHROPIC_BASE_URL -u ANTHROPIC_AUTH_TOKEN -u CLAUDE_CODE_USE_BEDROCK \
        -u CLAUDE_CODE_USE_VERTEX -u CLAUDE_CODE_USE_FOUNDRY \
        PATH="${bdir}:${cr_path_base}" HOME="$cr_home" XDG_CONFIG_HOME="$xdir" \
        FF_REVIEW_ROUND_LIMIT=0 FF_DEV_TOOLKIT_SKIP=codex-auto-update \
        MULTI_AGENT_LANE_PRECHECK=on MULTI_AGENT_LANE_PRECHECK_TIMEOUT=3 \
        ${envs[@]+"${envs[@]}"} \
        bash "$MULTI_AGENT" --task review --base develop "${args[@]}"
    ) > "$log" 2>&1 || CR_RC=$?
  }

  # プラン内の CLI:perspective の組を抽出して比較するヘルパー
  cr_plan_pairs() { # <log>
    awk '
      /^   [a-z0-9-]+ \[/ { cli = $1; next }
      /^     - / && cli != "" { print cli ":" $2 }
      /^$/ { cli = "" }
    ' "$1"
  }

  # (1) AC1: reviewers 未設定で 1 巡目 claude-code 担当の観点を --cli なしで引き継ぐ
  local log="$cr_work/ac1-unset.log"
  cr_run "$log" "$cr_bin" "$cr_xdg" -- \
    --continue-review "$ev_full" --perspective code-review,test-analysis --dry-run
  local pairs
  pairs="$(cr_plan_pairs "$log")"
  if [ "$CR_RC" -eq 0 ] \
    && [ "$pairs" = "$(printf 'claude-code:code-review\nclaude-code:test-analysis')" ] \
    && ! grep -qF "codex-cli [" "$log" \
    && ! grep -qF "Plan resolved to a single CLI" "$log"; then
    ok "AC1(未設定): --continue-review は --cli 無しでも 1 巡目の claude-code 担当を引き継ぐ"
  else
    bad "AC1(未設定): 担当引き継ぎが期待どおりでない (rc=${CR_RC}, pairs=${pairs})"
    tail -n 25 "$log" >&2 || true
  fi

  # Windows の Python と同じく、実際の owners 出力を全行 CRLF にして渡す。
  local cr_python_bin="$cr_work/crlf-python"
  local cr_owners_stdout="$cr_work/owners-crlf.stdout"
  mkdir -p "$cr_python_bin"
  cat > "$cr_python_bin/python3" <<'SH'
#!/usr/bin/env bash
set -o pipefail
if [[ "${1:-}" == "-I" && "${2:-}" == "-" && "${3:-}" == "owners" ]]; then
  "$CR_REAL_PYTHON" "$@" | awk '{ sub(/\r$/, ""); printf "%s\r\n", $0 }' | tee "$CR_OWNERS_STDOUT"
else
  exec "$CR_REAL_PYTHON" "$@"
fi
SH
  chmod +x "$cr_python_bin/python3"
  log="$cr_work/owners-crlf.log"
  cr_run "$log" "$cr_python_bin:$cr_bin" "$cr_xdg" CR_REAL_PYTHON="$cr_tools/python3" \
    CR_OWNERS_STDOUT="$cr_owners_stdout" -- \
    --continue-review "$ev_full" --perspective code-review,comprehensive-review --dry-run
  pairs="$(cr_plan_pairs "$log")"
  if [ "$CR_RC" -eq 0 ] \
    && python3 -c 'from pathlib import Path; import sys
output = Path(sys.argv[1]).read_bytes()
assert 1 < output.count(b"\r\n") == output.count(b"\n")' "$cr_owners_stdout" \
    && [ "$pairs" = "$(printf 'claude-code:code-review\ncodex-cli:comprehensive-review')" ]; then
    ok "owners CRLF: SHA256 行と担当一覧を読み、先頭と末尾の観点を引き継ぐ"
  else
    bad "owners CRLF: 担当引き継ぎが期待どおりでない (rc=${CR_RC}, pairs=${pairs})"
    tail -n 25 "$log" >&2 || true
  fi

  # (2) AC1: reviewers に別 CLI (main=codex-cli) が設定済みでも --mode 省略時は証跡を引き継ぐ
  local xdg_codex_main="$cr_work/xdg-codex-main"
  mkdir -p "$xdg_codex_main/ff-dev-toolkit"
  printf 'main=codex-cli\nsub=claude-code\n' > "$xdg_codex_main/ff-dev-toolkit/reviewers"
  log="$cr_work/ac1-reviewers-set.log"
  cr_run "$log" "$cr_bin" "$xdg_codex_main" -- \
    --continue-review "$ev_full" --perspective code-review,test-analysis --dry-run
  pairs="$(cr_plan_pairs "$log")"
  if [ "$CR_RC" -eq 0 ] \
    && [ "$pairs" = "$(printf 'claude-code:code-review\nclaude-code:test-analysis')" ]; then
    ok "AC1(reviewers 設定あり): --mode 省略時は保存済み main=codex-cli より証跡の担当 claude-code を引き継ぐ"
  else
    bad "AC1(reviewers 設定あり): 保存済み reviewers に引きずられた (rc=${CR_RC}, pairs=${pairs})"
    tail -n 25 "$log" >&2 || true
  fi

  # (3) コメント実測 (2026-11-25): route=full 混在（codex-cli:comprehensive-review + claude-code 2 観点）を 1 回で計画
  local mode_arg
  for mode_arg in "" "--mode distributed"; do
    log="$cr_work/mixed-${mode_arg// /_}.log"
    if [ -n "$mode_arg" ]; then
      cr_run "$log" "$cr_bin" "$cr_xdg" -- \
        --mode distributed --continue-review "$ev_full" \
        --perspective comprehensive-review,comment-analysis,code-review --dry-run
    else
      cr_run "$log" "$cr_bin" "$cr_xdg" -- \
        --continue-review "$ev_full" \
        --perspective comprehensive-review,comment-analysis,code-review --dry-run
    fi
    pairs="$(cr_plan_pairs "$log")"
    local codex_pre_n
    codex_pre_n="$(wc -l < "$cr_work/codex-precheck-calls" | tr -d ' ')"
    if [ "$CR_RC" -eq 0 ] \
      && [ "$pairs" = "$(printf 'codex-cli:comprehensive-review\nclaude-code:comment-analysis\nclaude-code:code-review')" ] \
      && [ "$codex_pre_n" -eq 1 ]; then
      ok "混在引き継ぎ(${mode_arg:-mode省略}): comprehensive-review(codex-cli) と claude-code 観点を 1 回で計画し precheck も 1 回"
    else
      bad "混在引き継ぎ(${mode_arg:-mode省略}): 計画または precheck 回数が期待外 (rc=${CR_RC}, precheck=${codex_pre_n}, pairs=${pairs})"
      tail -n 30 "$log" >&2 || true
    fi
  done

  # (4) AC2 (利用枠切れ): codex-cli が exhausted なら別 CLI へ振らず担当・理由を出して exit 2
  #     保存済み main=codex-cli があっても precheck を飛ばさないことも同時に確認する
  printf 'exhausted\n' > "$cr_work/codex-quota"
  log="$cr_work/ac2-exhausted.log"
  cr_run "$log" "$cr_bin" "$xdg_codex_main" -- \
    --continue-review "$ev_full" --perspective comprehensive-review,code-review --dry-run
  if [ "$CR_RC" -eq 2 ] \
    && grep -qF "codex-cli" "$log" \
    && grep -qF "comprehensive-review" "$log" \
    && grep -qF "利用枠切れ" "$log" \
    && grep -qF -- "--cli" "$log" \
    && ! grep -qF "📋 Execution Plan:" "$log"; then
    ok "AC2(利用枠切れ): codex-cli が利用枠切れなら別 CLI へ振らず担当・理由と --cli 案内を出して exit 2"
  else
    bad "AC2(利用枠切れ): exit 2 と担当・理由の表示が期待外 (rc=${CR_RC})"
    cat "$log" >&2 || true
  fi

  # 本実行でもモデル CLI を 1 回も起動せず exit 2 で止まること
  log="$cr_work/ac2-exhausted-exec.log"
  cr_run "$log" "$cr_bin" "$cr_xdg" -- \
    --continue-review "$ev_full" --perspective comprehensive-review
  local codex_run_n claude_run_n
  codex_run_n="$(wc -l < "$cr_work/codex-model-calls" | tr -d ' ')"
  claude_run_n="$(wc -l < "$cr_work/claude-model-calls" | tr -d ' ')"
  if [ "$CR_RC" -eq 2 ] && [ "$codex_run_n" -eq 0 ] && [ "$claude_run_n" -eq 0 ]; then
    ok "AC2(利用枠切れ・本実行): モデル CLI を起動せずに exit 2 で止まる"
  else
    bad "AC2(利用枠切れ・本実行): rc=${CR_RC} codex=${codex_run_n} claude=${claude_run_n}"
    cat "$log" >&2 || true
  fi

  # (5) AC3 (--cli 明示優先): 利用枠切れの 1 巡目担当を --cli claude-code で上書きできる
  log="$cr_work/ac3-override-exhausted.log"
  cr_run "$log" "$cr_bin" "$cr_xdg" -- \
    --continue-review "$ev_full" --cli claude-code --perspective comprehensive-review --dry-run
  pairs="$(cr_plan_pairs "$log")"
  if [ "$CR_RC" -eq 0 ] && [ "$pairs" = "claude-code:comprehensive-review" ]; then
    ok "AC3(--cli 優先・利用枠切れ上書き): --cli claude-code を明示すると引き継ぎより優先される"
  else
    bad "AC3(--cli 優先・利用枠切れ上書き): rc=${CR_RC} pairs=${pairs}"
    cat "$log" >&2 || true
  fi
  printf 'available\n' > "$cr_work/codex-quota"

  # AC3: 1 巡目 claude-code 担当の code-review を --cli codex-cli で上書きできる
  log="$cr_work/ac3-override-normal.log"
  cr_run "$log" "$cr_bin" "$cr_xdg" -- \
    --continue-review "$ev_full" --cli codex-cli --perspective code-review --dry-run
  pairs="$(cr_plan_pairs "$log")"
  if [ "$CR_RC" -eq 0 ] && [ "$pairs" = "codex-cli:code-review" ]; then
    ok "AC3(--cli 優先): --cli codex-cli 明示時は 1 巡目 claude-code より --cli が優先される"
  else
    bad "AC3(--cli 優先): rc=${CR_RC} pairs=${pairs}"
    cat "$log" >&2 || true
  fi

  # (6) AC2 (未導入): claude が PATH に無く codex だけ在るとき、codex-cli へ fallback せず exit 2
  local bin_no_claude="$cr_work/bin-no-claude"
  mkdir -p "$bin_no_claude"
  cp "$cr_bin/codex" "$bin_no_claude/codex"
  chmod +x "$bin_no_claude/codex"
  log="$cr_work/ac2-not-installed.log"
  cr_run "$log" "$bin_no_claude" "$cr_xdg" -- \
    --continue-review "$ev_full" --perspective code-review --dry-run
  if [ "$CR_RC" -eq 2 ] \
    && grep -qF "claude-code" "$log" \
    && grep -qF "not installed" "$log" \
    && grep -qF -- "--cli" "$log" \
    && ! grep -qF "codex-cli [" "$log"; then
    ok "AC2(未導入): 証跡担当 claude-code が未導入なら codex-cli へ振らず担当・理由で exit 2"
  else
    bad "AC2(未導入): rc=${CR_RC}"
    cat "$log" >&2 || true
  fi

  # (7) AC2 (未ログイン): claude が unauthenticated なら別 CLI へ振らず exit 2
  printf 'out\n' > "$cr_work/claude-auth"
  log="$cr_work/ac2-unauth.log"
  cr_run "$log" "$cr_bin" "$cr_xdg" -- \
    --continue-review "$ev_full" --perspective code-review --dry-run
  if [ "$CR_RC" -eq 2 ] \
    && grep -qF "claude-code" "$log" \
    && grep -qF "未ログイン" "$log" \
    && grep -qF -- "--cli" "$log"; then
    ok "AC2(未ログイン): 証跡担当 claude-code が未ログインなら別 CLI へ振らず exit 2"
  else
    bad "AC2(未ログイン): rc=${CR_RC}"
    cat "$log" >&2 || true
  fi

  # (8) --delegate-to-host=claude-code 併用時は claude 未導入・未ログインでも止めずに委譲計画
  log="$cr_work/delegate-override.log"
  cr_run "$log" "$bin_no_claude" "$cr_xdg" -- \
    --continue-review "$ev_full" --perspective code-review,comprehensive-review \
    --delegate-to-host=claude-code --dry-run
  pairs="$(cr_plan_pairs "$log")"
  if [ "$CR_RC" -eq 0 ] \
    && [ "$pairs" = "$(printf 'claude-code:code-review\ncodex-cli:comprehensive-review')" ]; then
    ok "ホスト委譲併用: 委譲された claude-code は未導入でも止めずに引き継ぎ計画へ載る"
  else
    bad "ホスト委譲併用: rc=${CR_RC} pairs=${pairs}"
    cat "$log" >&2 || true
  fi
  printf 'in\n' > "$cr_work/claude-auth"

  # (9) AC2 (config exclude_clis): 設定由来除外は黙って別 CLI へ振らず exit 2（yq あり環境で実測）
  local yq_bin=""
  if yq_bin="$(command -v yq 2>/dev/null)" && [ -x "$yq_bin" ]; then
    local bin_yq="$cr_work/bin-yq"
    mkdir -p "$bin_yq"
    cp "$cr_bin/codex" "$cr_bin/claude" "$bin_yq/"
    ln -sf "$yq_bin" "$bin_yq/yq"
    local cfg_excl="$cr_work/exclude-claude.yaml"
    printf 'version: "2.0"\nexclude_clis: "claude-code"\n' > "$cfg_excl"
    log="$cr_work/ac2-config-exclude.log"
    cr_run "$log" "$bin_yq" "$cr_xdg" -- \
      --config "$cfg_excl" --continue-review "$ev_full" --perspective code-review --dry-run
    if [ "$CR_RC" -eq 2 ] \
      && grep -qF "claude-code" "$log" \
      && grep -qF "config exclude_clis" "$log" \
      && grep -qF -- "--cli" "$log"; then
      ok "AC2(config exclude_clis): 設定で除外された証跡担当は黙って別 CLI へ振らず exit 2"
    else
      bad "AC2(config exclude_clis): rc=${CR_RC}"
      cat "$log" >&2 || true
    fi
  else
    bad "AC2(config exclude_clis): yq が無いため検査できない"
  fi

  # (10) AC2 (metered CLI): copilot-cli 担当の証跡は --cli 無しで自動課金も振替もせず exit 2、--cli で許可
  log="$cr_work/ac2-metered.log"
  cr_run "$log" "$cr_bin" "$cr_xdg" -- \
    --continue-review "$ev_metered" --perspective code-review --dry-run
  if [ "$CR_RC" -eq 2 ] \
    && grep -qF "copilot-cli" "$log" \
    && grep -qF "metered" "$log" \
    && grep -qF -- "--cli copilot-cli" "$log"; then
    ok "AC2(metered): 従量課金 CLI は --cli 無しで自動起動・振替せず exit 2"
  else
    bad "AC2(metered): rc=${CR_RC}"
    cat "$log" >&2 || true
  fi
  log="$cr_work/ac3-metered-optin.log"
  cr_run "$log" "$cr_bin" "$cr_xdg" -- \
    --continue-review "$ev_metered" --cli copilot-cli --perspective code-review --dry-run
  pairs="$(cr_plan_pairs "$log")"
  if [ "$CR_RC" -eq 0 ] && [ "$pairs" = "copilot-cli:code-review" ]; then
    ok "AC3(metered): --cli copilot-cli を明示すれば従来どおり計画される"
  else
    bad "AC3(metered): rc=${CR_RC} pairs=${pairs}"
    cat "$log" >&2 || true
  fi

  # (11) 3 巡目 (parent 連鎖): 2 巡目の上書き担当と 1 巡目の担当を同時に引き継ぐ
  log="$cr_work/round3-chain.log"
  cr_run "$log" "$cr_bin" "$cr_xdg" -- \
    --continue-review "$ev_round2" --perspective code-review,test-analysis --dry-run
  pairs="$(cr_plan_pairs "$log")"
  if [ "$CR_RC" -eq 0 ] \
    && [ "$pairs" = "$(printf 'codex-cli:code-review\nclaude-code:test-analysis')" ]; then
    ok "parent 連鎖: 2 巡目の上書き担当(codex-cli)と 1 巡目の担当(claude-code)を両方引き継ぐ"
  else
    bad "parent 連鎖: rc=${CR_RC} pairs=${pairs}"
    cat "$log" >&2 || true
  fi

  # (12) コマンドライン --exclude-cli 明示除外: 除外した CLI だけ fallback し、fallback 先が利用不可なら exit 2
  log="$cr_work/flag-exclude-fallback.log"
  cr_run "$log" "$cr_bin" "$cr_xdg" -- \
    --continue-review "$ev_full" --perspective comprehensive-review,code-review \
    --exclude-cli codex-cli --dry-run
  pairs="$(cr_plan_pairs "$log")"
  if [ "$CR_RC" -eq 0 ] \
    && [ "$pairs" = "$(printf 'claude-code:comprehensive-review\nclaude-code:code-review')" ]; then
    ok "明示 --exclude-cli: 除外した codex-cli の観点だけ fallback 先 claude-code へ移る"
  else
    bad "明示 --exclude-cli: rc=${CR_RC} pairs=${pairs}"
    cat "$log" >&2 || true
  fi
  printf 'out\n' > "$cr_work/claude-auth"
  log="$cr_work/flag-exclude-fallback-unauth.log"
  cr_run "$log" "$cr_bin" "$cr_xdg" -- \
    --continue-review "$ev_full" --perspective comprehensive-review \
    --exclude-cli codex-cli --dry-run
  if [ "$CR_RC" -eq 2 ] && grep -qF "claude-code" "$log" && grep -qF "未ログイン" "$log"; then
    ok "明示 --exclude-cli(fallback 先不可): fallback 先 claude-code が未ログインなら exit 2"
  else
    bad "明示 --exclude-cli(fallback 先不可): rc=${CR_RC}"
    cat "$log" >&2 || true
  fi
  printf 'in\n' > "$cr_work/claude-auth"

  # (13) --perspective 省略 + --exclude-perspective
  log="$cr_work/no-perspective-filter.log"
  cr_run "$log" "$cr_bin" "$cr_xdg" -- \
    --continue-review "$ev_full" --exclude-perspective error-handler-hunt --dry-run
  pairs="$(cr_plan_pairs "$log")"
  if [ "$CR_RC" -eq 0 ] \
    && [ "$pairs" = "$(printf 'claude-code:code-review\nclaude-code:test-analysis\nclaude-code:comment-analysis\ncodex-cli:comprehensive-review')" ]; then
    ok "--perspective 省略: 証跡の全観点を担当 CLI ごとに引き継ぎ --exclude-perspective も効く"
  else
    bad "--perspective 省略: rc=${CR_RC} pairs=${pairs}"
    cat "$log" >&2 || true
  fi

  # (14) 異常系（fail-closed）: 証跡外の観点 / 不在・壊れた証跡 / 証跡内の不正観点・未知 CLI
  log="$cr_work/missing-persp.log"
  cr_run "$log" "$cr_bin" "$cr_xdg" -- \
    --continue-review "$ev_full" --perspective security-analysis --dry-run
  if [ "$CR_RC" -eq 2 ] && grep -qF "not recorded in the continued review evidence" "$log" \
    && grep -qF "security-analysis" "$log" \
    && grep -qF "Drop --continue-review" "$log" \
    && ! grep -qF -- "--cli <CLI>" "$log"; then
    ok "異常系(証跡外の観点): 証跡に無い観点を所有表へ振らず --continue-review 外しを案内して exit 2"
  else
    bad "異常系(証跡外の観点): rc=${CR_RC}"
    cat "$log" >&2 || true
  fi

  log="$cr_work/missing-file.log"
  cr_run "$log" "$cr_bin" "$cr_xdg" -- \
    --continue-review "$cr_ev/does-not-exist.json" --perspective code-review --dry-run
  if [ "$CR_RC" -eq 2 ] && grep -qF "cannot read reviewer assignments" "$log" \
    && grep -qF "drop --continue-review" "$log" && ! grep -qF -- "--cli <CLI>" "$log"; then
    ok "異常系(不在の証跡): --continue-review 外しを案内して exit 2 で止まる"
  else
    bad "異常系(不在の証跡): rc=${CR_RC}"
    cat "$log" >&2 || true
  fi

  printf '{broken\n' > "$cr_ev/broken.json"
  log="$cr_work/broken-file.log"
  cr_run "$log" "$cr_bin" "$cr_xdg" -- \
    --continue-review "$cr_ev/broken.json" --perspective code-review --dry-run
  if [ "$CR_RC" -eq 2 ] && grep -qF "cannot read reviewer assignments" "$log"; then
    ok "異常系(壊れた証跡 JSON): exit 2 で止まる"
  else
    bad "異常系(壊れた証跡 JSON): rc=${CR_RC}"
    cat "$log" >&2 || true
  fi

  log="$cr_work/bad-persp-in-ev.log"
  cr_run "$log" "$cr_bin" "$cr_xdg" -- \
    --continue-review "$ev_bad_persp" --dry-run
  if [ "$CR_RC" -eq 2 ] && grep -qF "no-such-perspective" "$log"; then
    ok "異常系(証跡内の不在観点): dry-run 前に exit 2 で止まる"
  else
    bad "異常系(証跡内の不在観点): rc=${CR_RC}"
    cat "$log" >&2 || true
  fi

  log="$cr_work/bad-cli-in-ev.log"
  cr_run "$log" "$cr_bin" "$cr_xdg" -- \
    --continue-review "$ev_bad_cli" --perspective code-review --dry-run
  if [ "$CR_RC" -eq 2 ] && grep -qF "retired-cli" "$log" && grep -qF "unknown CLI" "$log"; then
    ok "異常系(証跡内の未知 CLI): exit 2 で止まる"
  else
    bad "異常系(証跡内の未知 CLI): rc=${CR_RC}"
    cat "$log" >&2 || true
  fi

  # (15) 挙動不変: --continue-review 無しの通常実行は従来どおり所有表の codex-cli へ割り当てられる
  log="$cr_work/plain-distributed.log"
  cr_run "$log" "$cr_bin" "$cr_xdg" -- \
    --perspective code-review,test-analysis --dry-run
  pairs="$(cr_plan_pairs "$log")"
  if [ "$CR_RC" -eq 0 ] \
    && [ "$pairs" = "$(printf 'codex-cli:code-review\ncodex-cli:test-analysis')" ]; then
    ok "挙動不変: --continue-review 無しは従来どおり登録表の担当(codex-cli)を使う"
  else
    bad "挙動不変: rc=${CR_RC} pairs=${pairs}"
    cat "$log" >&2 || true
  fi

  # (16) 除外 × ホスト委譲併用: config exclude_clis が --delegate-to-host より優先し exit 2
  if [ -n "${yq_bin:-}" ] && [ -x "${yq_bin:-}" ]; then
    log="$cr_work/config-exclude-with-delegate.log"
    cr_run "$log" "$bin_yq" "$cr_xdg" -- \
      --config "$cfg_excl" --continue-review "$ev_full" --perspective code-review \
      --delegate-to-host=claude-code --dry-run
    if [ "$CR_RC" -eq 2 ] && grep -qF "claude-code" "$log" && grep -qF "config exclude_clis" "$log"; then
      ok "除外×委譲(config): config exclude_clis は --delegate-to-host より優先し exit 2"
    else
      bad "除外×委譲(config): rc=${CR_RC}"
      cat "$log" >&2 || true
    fi
  else
    bad "除外×委譲(config): yq が無いため検査できない"
  fi

  # (17) 除外 × ホスト委譲併用: --exclude-cli は --delegate-to-host より優先し委譲レーン不在で停止
  log="$cr_work/flag-exclude-with-delegate.log"
  cr_run "$log" "$cr_bin" "$cr_xdg" -- \
    --continue-review "$ev_full" --perspective code-review \
    --exclude-cli claude-code --delegate-to-host=claude-code --dry-run
  if [ "$CR_RC" -ne 0 ] && grep -qF "not in this plan" "$log"; then
    ok "除外×委譲(--exclude-cli): --exclude-cli は --delegate-to-host より優先し矛盾を検出して停止"
  else
    bad "除外×委譲(--exclude-cli): rc=${CR_RC}"
    cat "$log" >&2 || true
  fi

  # (18) 単一 CLI 環境で唯一の CLI が config exclude_clis 除外: detect_available_clis の exit 1 ではなく exit 2
  if [ -n "${yq_bin:-}" ] && [ -x "${yq_bin:-}" ]; then
    local bin_only_claude="$cr_work/bin-only-claude"
    mkdir -p "$bin_only_claude"
    cp "$cr_bin/claude" "$bin_only_claude/"
    ln -sf "$yq_bin" "$bin_only_claude/yq"
    log="$cr_work/single-cli-config-exclude.log"
    cr_run "$log" "$bin_only_claude" "$cr_xdg" -- \
      --config "$cfg_excl" --continue-review "$ev_full" --perspective code-review --dry-run
    if [ "$CR_RC" -eq 2 ] && grep -qF "claude-code" "$log" && grep -qF "config exclude_clis" "$log"; then
      ok "単一 CLI 環境(config exclude_clis): detect exit 1 に逃げず担当名指しで exit 2"
    else
      bad "単一 CLI 環境(config exclude_clis): rc=${CR_RC}"
      cat "$log" >&2 || true
    fi
  else
    bad "単一 CLI 環境(config exclude_clis): yq が無いため検査できない"
  fi

  # (19) CLI 0 本環境: detect_available_clis の exit 1 ではなく引き継ぎ経路の exit 2
  local bin_empty="$cr_work/bin-empty"
  mkdir -p "$bin_empty"
  log="$cr_work/zero-cli-not-installed.log"
  cr_run "$log" "$bin_empty" "$cr_xdg" -- \
    --continue-review "$ev_full" --perspective code-review --dry-run
  if [ "$CR_RC" -eq 2 ] && grep -qF "claude-code" "$log" && grep -qF "not installed" "$log"; then
    ok "CLI 0 本環境: detect exit 1 に逃げず証跡担当の未導入を名指しして exit 2"
  else
    bad "CLI 0 本環境: rc=${CR_RC}"
    cat "$log" >&2 || true
  fi

  # (20) headless Grok 非対応観点: 委譲なしは exit 2、--delegate-to-host=grok-cli 付きは通過
  local ev_grok_eh="$cr_ev/grok-eh.json"
  cat > "$ev_grok_eh" <<'JSON'
{
  "schema": 1,
  "id": "grok-eh-id",
  "main": "grok-cli",
  "plan": ["grok-cli:error-handler-hunt", "grok-cli:code-review"],
  "results": {
    "grok-cli:error-handler-hunt": "complete",
    "grok-cli:code-review": "complete"
  },
  "parent": null
}
JSON
  log="$cr_work/grok-headless-blocked.log"
  cr_run "$log" "$cr_bin" "$cr_xdg" -- \
    --continue-review "$ev_grok_eh" --perspective error-handler-hunt --dry-run
  if [ "$CR_RC" -eq 2 ] \
    && grep -qF "grok-cli" "$log" \
    && grep -qF "error-handler-hunt" "$log" \
    && grep -qF -- "--delegate-to-host=grok-cli" "$log"; then
    ok "headless Grok 制約(委譲なし): error-handler-hunt を別 CLI へ振らず委譲/別 CLI を案内して exit 2"
  else
    bad "headless Grok 制約(委譲なし): rc=${CR_RC}"
    cat "$log" >&2 || true
  fi
  log="$cr_work/grok-headless-delegated.log"
  cr_run "$log" "$cr_bin" "$cr_xdg" -- \
    --continue-review "$ev_grok_eh" --perspective error-handler-hunt \
    --delegate-to-host=grok-cli --dry-run
  pairs="$(cr_plan_pairs "$log")"
  if [ "$CR_RC" -eq 0 ] && [ "$pairs" = "grok-cli:error-handler-hunt" ]; then
    ok "headless Grok 制約(委譲あり): --delegate-to-host=grok-cli 付きなら grok-cli で計画される"
  else
    bad "headless Grok 制約(委譲あり): rc=${CR_RC} pairs=${pairs}"
    cat "$log" >&2 || true
  fi

  # (21) 本実行（非 --dry-run）成功パスでも precheck キャッシュを再利用し 1 回だけ起動する
  #      本物の --evidence で 1 巡目証跡を生成し、--continue-review で 2 巡目を実実行する
  local real_r1_out="$cr_work/real-exec-r1-out"
  local real_r2_out="$cr_work/real-exec-r2-out"
  local real_r1_log="$cr_work/real-exec-r1.log"
  CR_RUN_REPO="$CR_CLEAN_REPO" cr_run "$real_r1_log" "$cr_bin" "$cr_xdg" -- \
    --cli codex-cli --perspective comprehensive-review --evidence --output-dir "$real_r1_out"
  local real_r1_ev="$real_r1_out/review-evidence.json"
  log="$cr_work/real-exec-cache.log"
  if [ "$CR_RC" -eq 0 ] && [ -f "$real_r1_ev" ]; then
    CR_RUN_REPO="$CR_CLEAN_REPO" cr_run "$log" "$cr_bin" "$cr_xdg" -- \
      --continue-review "$real_r1_ev" --perspective comprehensive-review --output-dir "$real_r2_out"
    codex_pre_n="$(wc -l < "$cr_work/codex-precheck-calls" | tr -d ' ')"
    codex_run_n="$(wc -l < "$cr_work/codex-model-calls" | tr -d ' ')"
    if [ "$CR_RC" -eq 0 ] && [ "$codex_pre_n" -eq 1 ] && [ "$codex_run_n" -eq 1 ]; then
      ok "本実行 precheck キャッシュ: apply_lane_precheck もキャッシュを再利用し codex precheck は 1 回"
    else
      bad "本実行 precheck キャッシュ: rc=${CR_RC} precheck=${codex_pre_n} run=${codex_run_n}"
      tail -n 30 "$log" >&2 || true
    fi
  else
    bad "本実行 precheck キャッシュ: 1 巡目証跡の生成に失敗 (rc=${CR_RC})"
    tail -n 30 "$real_r1_log" >&2 || true
  fi

  # (22) 非引き継ぎ条件: 明示 --mode pair は保存済み main=codex-cli を優先する
  log="$cr_work/explicit-pair.log"
  cr_run "$log" "$cr_bin" "$xdg_codex_main" -- \
    --mode pair --continue-review "$ev_full" --perspective code-review --dry-run
  pairs="$(cr_plan_pairs "$log")"
  if [ "$CR_RC" -eq 0 ] && [ "$pairs" = "codex-cli:code-review" ]; then
    ok "非引き継ぎ(明示 --mode pair): 保存済み main=codex-cli が証跡担当より優先される"
  else
    bad "非引き継ぎ(明示 --mode pair): rc=${CR_RC} pairs=${pairs}"
    cat "$log" >&2 || true
  fi

  # (23) 非引き継ぎ条件: 明示 --mode cross-model は利用可能な全非課金 CLI を計画する
  log="$cr_work/explicit-cross-model.log"
  cr_run "$log" "$cr_bin" "$cr_xdg" -- \
    --mode cross-model --continue-review "$ev_full" --perspective code-review --dry-run
  pairs="$(cr_plan_pairs "$log")"
  if [ "$CR_RC" -eq 0 ] \
    && grep -qF "claude-code:code-review" <<<"$pairs" \
    && grep -qF "codex-cli:code-review" <<<"$pairs" \
    && grep -qF "grok-cli:code-review" <<<"$pairs"; then
    ok "非引き継ぎ(明示 --mode cross-model): 全非課金 CLI が計画される"
  else
    bad "非引き継ぎ(明示 --mode cross-model): rc=${CR_RC} pairs=${pairs}"
    cat "$log" >&2 || true
  fi

  # (24) 複数 CLI 担当観点（cross-model 1 巡目証跡）: 正常時は両方計画、片方利用枠切れは exit 2
  local ev_multi="$cr_ev/cross-model-r1.json"
  cat > "$ev_multi" <<'JSON'
{
  "schema": 1,
  "id": "cross-model-r1-id",
  "main": "",
  "plan": ["claude-code:code-review", "codex-cli:code-review"],
  "results": {
    "claude-code:code-review": "complete",
    "codex-cli:code-review": "complete"
  },
  "parent": null
}
JSON
  log="$cr_work/multi-cli-ok.log"
  cr_run "$log" "$cr_bin" "$cr_xdg" -- \
    --continue-review "$ev_multi" --perspective code-review --dry-run
  pairs="$(cr_plan_pairs "$log")"
  if [ "$CR_RC" -eq 0 ] \
    && [ "$pairs" = "$(printf 'claude-code:code-review\ncodex-cli:code-review')" ]; then
    ok "複数 CLI 担当観点(正常): 同一観点に記録された両 CLI を引き継ぐ"
  else
    bad "複数 CLI 担当観点(正常): rc=${CR_RC} pairs=${pairs}"
    cat "$log" >&2 || true
  fi
  printf 'exhausted\n' > "$cr_work/codex-quota"
  log="$cr_work/multi-cli-exhausted.log"
  cr_run "$log" "$cr_bin" "$cr_xdg" -- \
    --continue-review "$ev_multi" --perspective code-review --dry-run
  if [ "$CR_RC" -eq 2 ] && grep -qF "codex-cli" "$log" && grep -qF "利用枠切れ" "$log"; then
    ok "複数 CLI 担当観点(片方利用枠切れ): 利用枠切れ CLI を名指しして exit 2"
  else
    bad "複数 CLI 担当観点(片方利用枠切れ): rc=${CR_RC}"
    cat "$log" >&2 || true
  fi
  printf 'available\n' > "$cr_work/codex-quota"

  # (25) 設定ファイルで tasks.review.mode: cross-model が指定されていても --mode 省略時は証跡を引き継ぐ
  if [ -n "${yq_bin:-}" ] && [ -x "${yq_bin:-}" ]; then
    local cfg_cm="$cr_work/mode-cross-model.yaml"
    printf 'version: "2.0"\ntasks:\n  review:\n    mode: cross-model\n' > "$cfg_cm"
    log="$cr_work/config-cross-model-inherit.log"
    cr_run "$log" "$bin_yq" "$cr_xdg" -- \
      --config "$cfg_cm" --continue-review "$ev_full" --perspective code-review,test-analysis --dry-run
    pairs="$(cr_plan_pairs "$log")"
    if [ "$CR_RC" -eq 0 ] \
      && [ "$pairs" = "$(printf 'claude-code:code-review\nclaude-code:test-analysis')" ]; then
      ok "設定由来 cross-model: --mode 省略時は設定より証跡の担当 CLI を引き継ぎ複数観点も計画される"
    else
      bad "設定由来 cross-model: rc=${CR_RC} pairs=${pairs}"
      cat "$log" >&2 || true
    fi
  else
    bad "設定由来 cross-model: yq が無いため検査できない"
  fi
}
