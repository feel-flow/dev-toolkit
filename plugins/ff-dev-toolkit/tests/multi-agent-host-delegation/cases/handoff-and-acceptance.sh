# shellcheck shell=bash
# pipefail-inherited: verify.sh が set -euo pipefail の下で source する
# shellcheck disable=SC2034,SC2154

echo "-- (1)(2)(3) 委譲は CLI を起動せず handoff を stdout へ出す --"
# shellcheck disable=SC2086 # BASE_ARGS は語分割して渡す固定の引数列
run_ma delegate1 $BASE_ARGS --cli claude-code --delegate-to-host

if [ "$(claude_launch_count)" = "0" ]; then
  ok "委譲経路で claude を 1 回も起動していない（起動回数 0）"
else
  bad "委譲経路で claude が $(claude_launch_count) 回起動した（CLI を起動しないのが本機能の前提）"
fi

if [ "$RUN_RC" -eq 3 ]; then
  ok "委譲待ちの終了コードは 3（失敗の 1 と別の値）"
else
  bad "委譲待ちの終了コードが 3 ではない: rc=${RUN_RC}"
fi

RESULT_FILE="$REPO_PHYS/.review-results/claude-code/code-review.md"
if grep -qF '<<<FF-DELEGATED-TASKS>>>' "$RUN_OUT" \
   && grep -qF '<<<END-FF-DELEGATED-TASKS>>>' "$RUN_OUT"; then
  ok "handoff ブロックが stdout に出ている"
else
  bad "handoff ブロックが stdout に無い（ホストが読む唯一の経路）"
fi
if [ -n "${PROMPT_FILE:-}" ] && [ -n "${RESPONSE_FILE:-}" ] \
   && grep -qF "prompt-file=${PROMPT_FILE}" "$RUN_OUT" \
   && grep -qF "output-file=${RESPONSE_FILE}" "$RUN_OUT" \
   && [ "$RESPONSE_FILE" = "${PROMPT_FILE%.prompt.md}.response.md" ]; then
  ok "handoff が prompt-file と output-file を絶対パスで名指ししている"
else
  bad "handoff に prompt-file / output-file が無い（ホストは何をどこへ書けばよいか分からない）"
fi
case "${RESPONSE_FILE:-}" in
  "$REPO_PHYS/.review-results/claude-code/.delegated/generations/"*'/code-review.response.md')
    ok "ホスト応答の受け皿は世代別で、canonical 結果とは別のパス" ;;
  *) bad "世代別の応答パスが handoff に無い: ${RESPONSE_FILE:-missing}" ;;
esac
if [ -s "$PROMPT_FILE" ]; then
  ok "プロンプトがファイルとして書き出されている: ${PROMPT_FILE}"
else
  bad "プロンプトファイルが空／不在: ${PROMPT_FILE}"
fi
# (25) ホストへ渡すプロンプトは CLI 起動経路と同じ build_prompt の生成物なので、型付き
# 判定行の出力契約もそのまま載っている（委譲経路だけ契約が欠けると、ホストの応答だけが
# 不受理へ落ちる）。針は見出し 1 行（折り返しをまたがない）
if grep -qF '## Typed Verdict Lines (one per finding)' "$PROMPT_FILE" \
   && grep -qF -- '- verdict: none' "$PROMPT_FILE"; then
  ok "(25) 委譲プロンプトに型付き判定行の契約（Typed Verdict Lines / verdict: none）が載っている"
else
  bad "(25) 委譲プロンプトに型付き判定行の契約が無い（ホスト経路だけ契約が欠ける）"
fi
if [ ! -e "$RESULT_FILE" ]; then
  ok "委譲待ちのあいだ結果ファイルは作られない（空振りを結果と読ませない）"
else
  bad "委譲待ちなのに結果ファイルがある: ${RESULT_FILE}"
fi

echo "-- (4) 統合レポートは DELEGATED かつ INCOMPLETE を名乗る --"
REPORT="$REPO_PHYS/.review-results/integrated-report.md"
if [ -f "$REPORT" ] && grep -qF 'DELEGATED' "$REPORT" && grep -qF 'INCOMPLETE' "$REPORT"; then
  ok "レポートが当該観点を DELEGATED / INCOMPLETE として載せている"
else
  bad "レポートに DELEGATED / INCOMPLETE が無い（未完了のレビューが完了に見える）"
fi

echo "-- (7) レビュー本文として成立しない応答は受理しない --"
printf 'looks fine to me\n' > "$RESPONSE_FILE"
# shellcheck disable=SC2086
run_ma reject $BASE_ARGS --cli claude-code --delegate-to-host
if [ "$RUN_RC" -eq 3 ] && grep -qF 'refusing it as a review result' "$RUN_ERR"; then
  ok "重大度行を含まない応答を拒否し、handoff をやり直す"
else
  bad "重大度行を含まない応答が拒否されていない（rc=${RUN_RC}）"
fi
if ls "${PROMPT_FILE%.prompt.md}".response.rejected.*.md >/dev/null 2>&1; then
  ok "拒否した応答は捨てずに退避してある（ホストが払った実行の証跡）"
else
  bad "拒否した応答の退避物が無い"
fi

echo "-- (5a) 散文だけの応答（型付き判定行なし）は受理しない（ADR-066） --"
# CLI 起動経路と同じ共有関数（review_body_present）で拒否し、応答を退避して handoff を
# やり直す。拒否の診断は `<レーン>/<観点>` のラベルで名指しされ、退避理由は不受理の
# 正規形（adapter-common.sh の REVIEW_BODY_REFUSAL_PHRASE）を展開する
rm -f "${PROMPT_FILE%.prompt.md}".response.rejected.*.md
cat > "$RESPONSE_FILE" <<'BODY'
## Summary

- Critical: 0
- Important: 1

### Important
- [app.txt:2] change is untested
BODY
# shellcheck disable=SC2086
run_ma proseonly $BASE_ARGS --cli claude-code --delegate-to-host
if [ "$RUN_RC" -eq 3 ] && grep -qF -- 'the delegated response contains no valid typed verdict line (neither a `- verdict: severity=... failure_scenario=... confidence=...` line nor `- verdict: none`) — refusing it as a review result.' "$RUN_ERR"; then
  ok "(5a) 散文だけの委譲応答を正規形の理由で拒否し、handoff をやり直す（rc=3）"
else
  bad "(5a) 散文だけの委譲応答が正規形の理由で拒否されていない（rc=${RUN_RC}）"
fi
if grep -qxF 'typed-verdict: claude-code/code-review: prose-only review refused (no valid verdict line)' "$RUN_ERR"; then
  ok "(5a) 拒否の診断が <レーン>/<観点> を名指しする"
else
  bad "(5a) 散文だけの委譲応答を拒否したのに名指しの診断が無い"
fi
if ls "${PROMPT_FILE%.prompt.md}".response.rejected.*.md >/dev/null 2>&1; then
  ok "(5a) 拒否した散文の応答は捨てずに退避してある"
else
  bad "(5a) 拒否した散文の応答の退避物が無い"
fi

echo "-- (5b) 受理判定の awk が落ちた応答は解析不能の理由で退避する（型付き判定行なしと言わない） --"
AWK5B="$TMP/awk5b"
mkdir -p "$AWK5B"
REAL_AWK5B="$(command -v awk)"
cat > "$AWK5B/awk" <<SH
#!/usr/bin/env bash
for a in "\$@"; do
  case "\$a" in ff_mode=accept) exit 2 ;; esac
done
exec "$REAL_AWK5B" "\$@"
SH
chmod +x "$AWK5B/awk"
printf -- '- Critical: 0\n- verdict: none\n' > "$RESPONSE_FILE"
REAL_STUB_PATH_5B="$STUB_PATH"
STUB_PATH="$AWK5B:$STUB_PATH"
# shellcheck disable=SC2086
run_ma unparsed5b $BASE_ARGS --cli claude-code --delegate-to-host
STUB_PATH="$REAL_STUB_PATH_5B"
if [ "$RUN_RC" -eq 3 ] && grep -qF 'the delegated response could not be parsed as a review body (the parser exited with status 2' "$RUN_ERR" \
   && ! grep -qF 'the delegated response contains no valid typed verdict line' "$RUN_ERR"; then
  ok "(5b) 解析できない委譲応答を解析不能の理由で退避する（rc=3）"
else
  bad "(5b) 解析できない委譲応答の理由が違う（rc=${RUN_RC}）"
fi

echo "-- (5) ホストの書き戻しを受理し、CLI 起動経路と同じヘッダーで保存する --"
cat > "$RESPONSE_FILE" <<'BODY'
## Summary

- Critical: 0
- Important: 1

### Important
- [app.txt:2] change is untested
  - verdict: severity=warning failure_scenario=yes confidence=85 file=app.txt line=2
BODY
# shellcheck disable=SC2086
run_ma adopt $BASE_ARGS --cli claude-code --delegate-to-host
if [ "$RUN_RC" -eq 0 ]; then
  ok "受理できた実行は rc=0（委譲待ちが解消している）"
else
  bad "受理後の rc が 0 ではない: rc=${RUN_RC}"
fi
if [ "$(claude_launch_count)" = "0" ]; then
  ok "受理の実行でも claude を起動していない"
else
  bad "受理の実行で claude が起動した（回数=$(claude_launch_count)）"
fi
# ヘッダーはファイルを awk 自身に開かせて見る。`head | grep -q` の形にすると grep の
# 早期終了が head を SIGPIPE で殺し、pipefail 下では一致が非一致へ反転する（ACE-149。
# run-all の再混入ガードが同型を赤にする）。
result_header_ok() { # <file>
  awk '
    /^$/ { exit }
    NR == 1 && /^<!-- Multi-CLI Review Result -->$/ { a = 1 }
    /^<!-- CLI: Claude Code -->$/ { b = 1 }
    /^<!-- Status: complete -->$/ { c = 1 }
    END { exit (a && b && c) ? 0 : 1 }
  ' "$1"
}
if result_header_ok "$RESULT_FILE"; then
  ok "受理した結果は write_output と同じヘッダーを持つ（レポートから CLI 起動経路と区別できない）"
else
  bad "受理した結果のヘッダーが CLI 起動経路と一致しない"
  sed -n '1,8p' "$RESULT_FILE" | sed 's/^/    /'
fi
if grep -qF 'change is untested' "$RESULT_FILE"; then
  ok "ホストが書いた本文が保存されている"
else
  bad "ホストが書いた本文が失われている"
fi
if [ -e "$PROMPT_FILE" ]; then
  bad "受理後もプロンプトが残っている（次回の滞留物になる）"
else
  ok "受理した時点で受け渡しファイルを消費している"
fi

# (5) の応答は型付き判定行を持つので、受理で typed-verdict 診断は出ない
if grep -qF 'typed-verdict:' "$RUN_ERR"; then
  bad "(5) 型付きの委譲応答の受理で typed-verdict 診断が出た: $(grep -F 'typed-verdict:' "$RUN_ERR")"
else
  ok "(5) 型付きの委譲応答の受理では typed-verdict 診断を出さない"
fi

echo "-- (25) 型付き判定行だけの応答を委譲経路でも受理する --"
# 散文の重大度行を 1 行も持たず、型付き判定行だけで成立する応答。CLI 起動経路と同じ
# 共有関数で受理されること（委譲経路だけ型付き行を知らない、の退行を赤にする）
# shellcheck disable=SC2086
run_ma handoffT $BASE_ARGS --cli claude-code --delegate-to-host
cat > "$RESPONSE_FILE" <<'BODY'
## Code Review Results

- [app.txt:2] change is untested (TYPEDONLY)
  - verdict: severity=warning failure_scenario=yes confidence=85 file=app.txt line=2
BODY
# shellcheck disable=SC2086
run_ma adoptT $BASE_ARGS --cli claude-code --delegate-to-host
if [ "$RUN_RC" -eq 0 ] && result_header_ok "$RESULT_FILE" && grep -qF 'TYPEDONLY' "$RESULT_FILE"; then
  ok "(25) 型付き判定行だけの委譲応答を受理し、同じヘッダーで保存する"
else
  bad "(25) 型付き判定行だけの委譲応答が受理されない（rc=${RUN_RC}）"
fi
if grep -qF 'typed-verdict:' "$RUN_ERR"; then
  bad "(25) 型付き経路で受理したのに typed-verdict 診断が出た: $(grep -F 'typed-verdict:' "$RUN_ERR")"
else
  ok "(25) 型付き経路の受理では拒否の診断も不採用の診断も出ない"
fi

echo "-- (6) 別 HEAD の応答は新しい世代に採らない --"
# shellcheck disable=SC2086
run_ma handoff2 $BASE_ARGS --cli claude-code --delegate-to-host
OLD_RESPONSE="$RESPONSE_FILE"
printf -- '- Critical: 0\n- verdict: none\n- OLDHEAD_ONLY\n' > "$OLD_RESPONSE"
OLD_RESPONSE_HASH="$(git hash-object "$OLD_RESPONSE")"
printf 'base\nchange\nmore\n' > app.txt
git add app.txt
git commit -qm "more"
# shellcheck disable=SC2086
run_ma stale $BASE_ARGS --cli claude-code --delegate-to-host
if [ "$RUN_RC" -eq 3 ] && [ "$RESPONSE_FILE" != "$OLD_RESPONSE" ] \
   && ! grep -qF OLDHEAD_ONLY "$REPORT"; then
  ok "入力が変わった後は別世代を handoff し、旧応答をレポートへ採らない"
else
  bad "別入力への応答が新世代へ混ざる（rc=${RUN_RC}）"
fi
if [ -f "$OLD_RESPONSE" ] && [ "$(git hash-object "$OLD_RESPONSE")" = "$OLD_RESPONSE_HASH" ]; then
  ok "受理しなかった旧世代の応答は元のパスとバイトを保つ"
else
  bad "受理しなかった旧世代の応答が改変・削除された"
fi

echo "-- (8) claude 未導入でも委譲経路は成立する（fallback 再配分が起きない）--"
# --cli claude-code で lineup を 1 本に固定すると、そもそも振替先が存在しないので
# 「振り替えられていない」の検査が構造的に必ず通る（空振り）。分散プランのまま
# `claude` 不在で走らせ、claude-code が**プランに残って自分の観点を持つ**ことを見る。
NO_CLAUDE="$TMP/bin-noclaude"
mkdir -p "$NO_CLAUDE"
cp "$STUB/codex" "$NO_CLAUDE/codex"
FRESH_OUT="$TMP/repo2-results"
run_isolated PATH="$NO_CLAUDE:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$TMP/home" \
  bash "$MULTI_AGENT" --task review --mode distributed \
  --base develop --delegate-to-host --output-dir "$FRESH_OUT" \
  > "$TMP/out.noclaude" 2> "$TMP/err.noclaude" || true
if grep -qF 'claude-code — delegated to the host' "$TMP/err.noclaude"; then
  ok "claude 未導入でも claude-code は「委譲先」として可用と報告される"
else
  bad "claude 未導入だと claude-code が未導入扱いになる（委譲の指定がその状況で無効になる）"
  tail -5 "$TMP/err.noclaude" | sed 's/^/    /'
fi
# 分散プランでの claude-code の持ち観点（registry 由来）は 3 件。fallback 再配分が
# 起きていれば、この 3 件は codex-cli の結果として現れる。
NOCLAUDE_PROMPTS=0
for f in "$FRESH_OUT"/claude-code/.delegated/generations/*/*.prompt.md; do
  [ -f "$f" ] && NOCLAUDE_PROMPTS=$((NOCLAUDE_PROMPTS + 1))
done
if [ "$NOCLAUDE_PROMPTS" -ge 2 ]; then
  ok "claude 未導入でも claude-code の担当観点ぶん（${NOCLAUDE_PROMPTS} 件）のプロンプトが作られる"
else
  bad "claude 未導入で claude-code の観点が消えた（プロンプト ${NOCLAUDE_PROMPTS} 件）"
fi
NOCLAUDE_REASSIGNED=0
for f in "$FRESH_OUT"/claude-code/.delegated/generations/*/*.prompt.md; do
  [ -f "$f" ] || continue
  b="${f##*/}"; b="${b%.prompt.md}"
  [ -e "$FRESH_OUT/codex-cli/${b}.md" ] && NOCLAUDE_REASSIGNED=$((NOCLAUDE_REASSIGNED + 1))
done
if [ "$NOCLAUDE_REASSIGNED" -eq 0 ]; then
  ok "委譲レーンの観点が codex-cli へ振り替えられていない"
else
  bad "委譲レーンの観点 ${NOCLAUDE_REASSIGNED} 件が別 CLI へ振り替えられた"
fi

echo "-- (9) 既定（フラグ無し）は従来どおり CLI を起動する --"
: > "$CLAUDE_COUNT"
DEFAULT_OUT="$TMP/repo3-results"
# shellcheck disable=SC2086
run_ma default $BASE_ARGS --cli claude-code --output-dir "$DEFAULT_OUT"
if [ "$(claude_launch_count)" -ge 1 ]; then
  ok "フラグ無しでは claude を起動する（既定の挙動は変えていない）"
else
  bad "フラグ無しでも claude が起動しない（既定の挙動が変わっている）"
  tail -5 "$RUN_ERR" | sed 's/^/    /'
fi
if [ ! -d "$DEFAULT_OUT/claude-code/.delegated" ]; then
  ok "フラグ無しでは受け渡しディレクトリを作らない"
else
  bad "フラグ無しでも .delegated/ が作られている"
fi

echo "-- (10) 委譲に対応しないアダプタは --delegate-dir を拒否する --"
DENY_RC=0
run_isolated PATH="$STUB_PATH" HOME="$TMP/home" \
  bash "$PLUGIN_ROOT/scripts/adapters/copilot-cli-adapter.sh" "$PLUGIN_ROOT/perspectives/review/code-review.md" \
  "$TMP/deny.md" --base develop --delegate-dir "$TMP/deny-dir" \
  > "$TMP/out.deny" 2> "$TMP/err.deny" || DENY_RC=$?
if [ "$DENY_RC" -ne 0 ] && grep -qF 'not supported by' "$TMP/err.deny"; then
  ok "copilot-cli アダプタ（非ホストレーン）は --delegate-dir を拒否する（黙って無視しない）"
else
  bad "copilot-cli アダプタが --delegate-dir を受理した（効かないつまみ / モデル独立性の黙った喪失）"
fi

echo "-- (11) 適用範囲の外は拒否する --"
run_ma explore --task explore --description x --delegate-to-host
if [ "$RUN_RC" -ne 0 ] && grep -qF 'only valid for review tasks' "$RUN_ERR"; then
  ok "review 以外の task では拒否する"
else
  bad "explore で --delegate-to-host が通った（rc=${RUN_RC}）"
fi
# shellcheck disable=SC2086
run_ma notinplan $BASE_ARGS --cli codex-cli --delegate-to-host
if [ "$RUN_RC" -ne 0 ] && grep -qF 'is not in this plan' "$RUN_ERR"; then
  ok "対象レーンがプランに無い実行は拒否する（意図が黙って落ちない）"
else
  bad "claude-code がプランに無いのに --delegate-to-host が通った（rc=${RUN_RC}）"
fi

echo "-- (12) --sequential 経路でも同じ（並列経路とは別実装） --"
# 直前のケース (9) が意図的に claude を起動しているので、起動回数の起点を戻す。
: > "$CLAUDE_COUNT"
SEQ_OUT="$TMP/seq-results"
run_ma seq --task review --mode cross-model --perspective code-review --base develop \
  --cli claude-code --delegate-to-host --sequential --output-dir "$SEQ_OUT"
if [ "$RUN_RC" -eq 3 ] && grep -qF '<<<FF-DELEGATED-TASKS>>>' "$RUN_OUT"; then
  ok "--sequential でも委譲待ち rc=3 と handoff が成立する"
else
  bad "--sequential で委譲が成立しない（rc=${RUN_RC}）— 逐次経路は別実装なので片方だけの修正で退行が隠れる"
  tail -5 "$RUN_ERR" | sed 's/^/    /'
fi
if [ "$(claude_launch_count)" = "0" ]; then
  ok "--sequential でも claude を起動していない"
else
  bad "--sequential で claude が起動した（回数=$(claude_launch_count)）"
fi

echo "-- (13) 失敗レーンがあるときは rc=1 が rc=3 より優先され、handoff は出続ける --"
FAILSTUB="$TMP/bin-failcodex"
mkdir -p "$FAILSTUB"
cp "$STUB/claude" "$FAILSTUB/claude"
cat > "$FAILSTUB/codex" <<'SH'
#!/usr/bin/env bash
cat >/dev/null
echo "boom" >&2
exit 7
SH
chmod +x "$FAILSTUB/codex"
MIX_OUT="$TMP/mix-results"
MIX_RC=0
run_isolated PATH="$FAILSTUB:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$TMP/home" \
  bash "$MULTI_AGENT" --task review --mode cross-model --perspective code-review \
  --base develop --cli claude-code --cli codex-cli --delegate-to-host \
  --output-dir "$MIX_OUT" > "$TMP/out.mix" 2> "$TMP/err.mix" || MIX_RC=$?
if [ "$MIX_RC" -eq 1 ]; then
  ok "失敗レーンがあるときの終了コードは 1（「ホストを待てばよい」と読ませない）"
else
  bad "失敗レーンがあるのに rc=${MIX_RC}（3 を返すと、失敗したレーンの再実行が落ちる）"
fi
if grep -qF '<<<FF-DELEGATED-TASKS>>>' "$TMP/out.mix"; then
  ok "失敗があっても handoff は stdout に出る（ホストは委譲分を進められる）"
else
  bad "失敗があると handoff が出ない（委譲したレーンが進めなくなる）"
fi

echo "-- (14) 前回の未解消 Critical は委譲待ちの観点について保持される --"
CRIT_OUT="$TMP/crit-results"
CRITSTUB="$TMP/bin-crit"
mkdir -p "$CRITSTUB"
cat > "$CRITSTUB/claude" <<'SH'
#!/usr/bin/env bash
cat >/dev/null
echo "### Critical Issues"
echo "- [app.txt:2] boom"
echo "  - verdict: severity=critical failure_scenario=yes confidence=90 file=app.txt line=2"
echo "- Critical: 1"
SH
chmod +x "$CRITSTUB/claude"
run_isolated PATH="$CRITSTUB:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$TMP/home" \
  bash "$MULTI_AGENT" --task review --mode cross-model --perspective code-review \
  --base develop --cli claude-code --output-dir "$CRIT_OUT" \
  > "$TMP/out.crit1" 2> "$TMP/err.crit1" || true
if grep -qF -- '<!-- CRITICAL_BLOCK -->' "$CRIT_OUT/integrated-report.md" 2>/dev/null; then
  ok "前提: CLI 起動経路で CRITICAL_BLOCK が立つ"
  run_ma crit2 --task review --mode cross-model --perspective code-review --base develop \
    --cli claude-code --delegate-to-host --output-dir "$CRIT_OUT"
  if grep -qF -- '<!-- CRITICAL_BLOCK -->' "$CRIT_OUT/integrated-report.md" 2>/dev/null; then
    ok "委譲待ちの再実行でも前回の CRITICAL_BLOCK が保持される（pre-push ゲートが素通りしない）"
  else
    bad "委譲待ちの再実行で CRITICAL_BLOCK が消えた（未解消 Critical のまま push が通る fail-open）"
  fi
else
  bad "前提が崩れた: CLI 起動経路で CRITICAL_BLOCK が立たない"
fi

echo "-- (15) 自分で incomplete / discarded を名乗る応答は受理しない --"
INC_OUT="$TMP/inc-results"
run_ma inc1 --task review --mode cross-model --perspective code-review --base develop \
  --cli claude-code --delegate-to-host --output-dir "$INC_OUT"
# revision guard が破棄した成果物と同じ形（バナー前置 → 空行 → ヘッダー）。
# 先頭 1 段落しか見ない判定はここを素通りする。
cat > "$RESPONSE_FILE" <<'BODY'
> DISCARDED — the repository changed while this run was in flight.

<!-- Multi-CLI Review Result -->
<!-- CLI: Claude Code -->
<!-- Perspective: code-review -->
<!-- Task Type: review -->
<!-- Status: discarded -->

- Critical: 0
- Important: 0
BODY
run_ma inc2 --task review --mode cross-model --perspective code-review --base develop \
  --cli claude-code --delegate-to-host --output-dir "$INC_OUT"
if [ "$RUN_RC" -eq 3 ] && grep -qF 'declares itself incomplete/discarded' "$RUN_ERR"; then
  ok "破棄済み成果物を「完成した結果」へ格上げしない（本文全体を走査している）"
else
  bad "破棄済み成果物が受理された（rc=${RUN_RC}）— 失敗した実行のサルベージが complete として載る"
fi

echo "-- (16) 正規ヘッダー付きの応答はヘッダーを二重にせず受理する --"
HDR_OUT="$TMP/hdr-results"
HDR_RESULT="$HDR_OUT/claude-code/code-review.md"
run_ma hdr1 --task review --mode cross-model --perspective code-review --base develop \
  --cli claude-code --delegate-to-host --output-dir "$HDR_OUT"
cat > "$RESPONSE_FILE" <<'BODY'
<!-- Multi-CLI Review Result -->
<!-- CLI: Claude Code -->
<!-- Perspective: code-review -->
<!-- Task Type: review -->
<!-- Status: complete -->
<!-- Generated: 2026-09-12T00:00:00Z -->

- Critical: 0
- Important: 1
- verdict: none
- 本文の目印 HDRBODY
BODY
run_ma hdr2 --task review --mode cross-model --perspective code-review --base develop \
  --cli claude-code --delegate-to-host --output-dir "$HDR_OUT"
HDR_COUNT="$(grep -c '^<!-- Multi-CLI Review Result -->$' "$HDR_RESULT" 2>/dev/null || true)"
if [ "$RUN_RC" -eq 0 ] && [ "$HDR_COUNT" = "1" ] && grep -qF 'HDRBODY' "$HDR_RESULT"; then
  ok "ヘッダー付き応答を受理し、ヘッダーは 1 つ・本文は保持される"
else
  bad "ヘッダー付き応答の正規化が壊れている（rc=${RUN_RC} / ヘッダー ${HDR_COUNT} 個）"
fi

echo "-- (17) 受理結果を書けない実行は fail-loud でホスト応答を残す --"
LOCK_OUT="$TMP/lock-results"
run_ma lock1 --task review --mode cross-model --perspective code-review --base develop \
  --cli claude-code --delegate-to-host --output-dir "$LOCK_OUT"
LOCK_RESPONSE="$RESPONSE_FILE"
printf -- '- Critical: 0\n- verdict: none\n' > "$LOCK_RESPONSE"
chmod 555 "$LOCK_OUT/claude-code"
run_ma lock2 --task review --mode cross-model --perspective code-review --base develop \
  --cli claude-code --delegate-to-host --output-dir "$LOCK_OUT"
chmod 755 "$LOCK_OUT/claude-code"
if [ "$RUN_RC" -ne 0 ] && grep -qE 'could not be written|cannot write|Permission denied' "$RUN_ERR"; then
  ok "受理結果の書込失敗は fail-loud で止まる"
else
  bad "受理結果の書込失敗が握り潰された（rc=${RUN_RC}）"
fi
if [ -f "$LOCK_RESPONSE" ] && grep -qF -- '- verdict: none' "$LOCK_RESPONSE"; then
  ok "止まった実行はホスト応答を世代別の受け皿に残す"
else
  bad "ホストの成果物が消えた（作り直させることになる）"
fi

echo "-- (18) 応答パスの symlink は採らない --"
LINK_OUT="$TMP/link-results"
OUTSIDE="$TMP/outside-secret.md"
printf -- '- Critical: 0\n- verdict: none\n- 外部ファイルの本文\n' > "$OUTSIDE"
OUTSIDE_HASH="$(git hash-object "$OUTSIDE")"
run_ma link1 --task review --mode cross-model --perspective code-review --base develop \
  --cli claude-code --delegate-to-host --output-dir "$LINK_OUT"
ln -s "$OUTSIDE" "$RESPONSE_FILE"
run_ma link2 --task review --mode cross-model --perspective code-review --base develop \
  --cli claude-code --delegate-to-host --output-dir "$LINK_OUT"
if [ "$RUN_RC" -ne 0 ] && grep -qiE 'symlink|unsafe delegation file' "$RUN_ERR" \
   && ! grep -qF '外部ファイルの本文' "$LINK_OUT/integrated-report.md"; then
  ok "応答パスの symlink を名指しして拒否し、外部本文を受理しない"
else
  bad "応答パスの symlink が採用された（rc=${RUN_RC}）"
fi
if [ -f "$OUTSIDE" ] && [ "$(git hash-object "$OUTSIDE")" = "$OUTSIDE_HASH" ]; then
  ok "symlink の指し先は触られていない"
else
  bad "symlink の指し先が改変・削除された"
fi

echo "-- (19) 委譲を残したままフラグを落とした実行は中断する --"
DROP_OUT="$TMP/drop-results"
DROP_RESULT="$DROP_OUT/claude-code/code-review.md"
run_ma drop1 --task review --mode cross-model --perspective code-review --base develop \
  --cli claude-code --delegate-to-host --output-dir "$DROP_OUT"
DROP_RESULT="$RESPONSE_FILE"
printf -- '- Critical: 0\n- verdict: none\n- 目印 DROPBODY\n' > "$DROP_RESULT"
: > "$CLAUDE_COUNT"
run_ma drop2 --task review --mode cross-model --perspective code-review --base develop \
  --cli claude-code --output-dir "$DROP_OUT"
if [ "$RUN_RC" -ne 0 ] && grep -qF 'an unfinished host delegation exists for' "$RUN_ERR"; then
  ok "フラグを落とした再実行は、結果を消す前に中断する"
else
  bad "フラグを落とした再実行が素通りした（rc=${RUN_RC}）— ホストの成果物が無言で消える"
fi
if [ -f "$DROP_RESULT" ] && grep -qF 'DROPBODY' "$DROP_RESULT"; then
  ok "中断した実行はホストの成果物を残す"
else
  bad "ホストの成果物が消えた"
fi
if [ "$(claude_launch_count)" = "0" ]; then
  ok "中断した実行は CLI を起動しない（枯渇している CLI を呼びに行かない）"
else
  bad "中断したはずの実行が claude を起動した（回数=$(claude_launch_count)）"
fi

echo "-- (20) --fresh との併用は拒否する --"
run_ma freshcombo --task review --mode cross-model --perspective code-review --base develop \
  --cli claude-code --delegate-to-host --fresh --output-dir "$TMP/fresh-results"
if [ "$RUN_RC" -ne 0 ] && grep -qF 'cannot be combined with --delegate-to-host' "$RUN_ERR"; then
  ok "--fresh との併用を拒否する（回収より前に退避され収束しないため）"
else
  bad "--fresh と併用できてしまう（rc=${RUN_RC}）— 完了済みレビューが読まれないまま退避され、handoff が繰り返される"
fi

run_ma freshgrok --task review --cli grok-cli --perspective code-review --base develop \
  --delegate-to-host=grok-cli --fresh --output-dir "$TMP/fresh-grok"
if [ "$RUN_RC" -eq 2 ] && grep -qF 're-run with --delegate-to-host=grok-cli and no --fresh' "$RUN_ERR"; then
  ok "=grok-cli と --fresh の拒否案内は渡したレーンを保つ（素のフラグ = claude-code へ戻さない）"
else
  bad "=grok-cli と --fresh の拒否案内がレーンを落とした: rc=${RUN_RC}"
fi

echo "-- (21) 複数観点の部分受理と --resume での収束 --"
# 分散プランの claude-code は registry 上 3 観点を持つ。1 観点ずつ答える通常の進み方で
# handoff 件数が減り、受理済みが再委譲されないことを見る（--resume なしだと
# clear_planned_outputs が受理済みを消して再委譲するため収束しない）。
# cross-model モードは複数 --perspective を受けても 1 観点しか残さないので distributed を使う。
MP_OUT="$TMP/multi-persp-results"
: > "$CLAUDE_COUNT"
mp_run() { # <label> <追加引数...>
  local label="$1"; shift
  MP_RC=0
  run_isolated PATH="$STUB_PATH" HOME="$TMP/home" \
    bash "$MULTI_AGENT" --task review --mode distributed --base develop \
    --cli claude-code --delegate-to-host --output-dir "$MP_OUT" "$@" \
    > "$TMP/out.${label}" 2> "$TMP/err.${label}" || MP_RC=$?
  MP_OUT_FILE="$TMP/out.${label}"
  MP_ERR_FILE="$TMP/err.${label}"
}
mp_pending_count() { grep -c -- '--- task ---' "$MP_OUT_FILE" 2>/dev/null || true; }
# 委譲待ちの観点名を 1 つ取り出す（registry の並びに依存しない）
mp_first_pending() {
  sed -n 's/^perspective=//p' "$MP_OUT_FILE" | sed -n '1p'
}

mp_run mp1
MP_TOTAL="$(mp_pending_count)"
if [ "$MP_RC" -eq 3 ] && [ "$MP_TOTAL" -ge 2 ]; then
  ok "分散プランの複数観点がまとめて handoff される（${MP_TOTAL} 件）"
else
  bad "複数観点の handoff が成立しない（rc=${MP_RC} / ${MP_TOTAL} 件）"
  tail -5 "$MP_ERR_FILE" | sed 's/^/    /'
fi
if grep -qF "count=${MP_TOTAL}" "$MP_OUT_FILE"; then
  ok "handoff が件数を名乗り、タスクブロック数と一致する"
else
  bad "handoff の count がタスクブロック数と一致しない"
  grep -E '^count=' "$MP_OUT_FILE" | sed 's/^/    /'
fi

# 1 観点だけ答える
MP_FIRST="$(mp_first_pending)"
printf -- '- Critical: 0\n- verdict: none\n- 目印 MPBODY\n' > "$(handoff_field "$MP_OUT_FILE" output-file "$MP_FIRST")"
mp_run mp2 --resume
MP_LEFT="$(mp_pending_count)"
if [ "$MP_RC" -eq 3 ] && [ "$MP_LEFT" -eq $((MP_TOTAL - 1)) ]; then
  ok "1 観点を受理し、残りだけを出し直す（${MP_TOTAL} → ${MP_LEFT}）"
else
  bad "部分受理で handoff 件数が減らない（rc=${MP_RC} / 残り ${MP_LEFT} 件）"
fi
if grep -qF 'MPBODY' "$MP_OUT/claude-code/${MP_FIRST}.md" 2>/dev/null; then
  ok "受理済み観点の成果物が残っている（再委譲されていない）"
else
  bad "受理済み観点が消えた（毎巡やり直しになり収束しない）"
fi

# 残りを全部答えて締める
for mp_persp in $(sed -n 's/^perspective=//p' "$MP_OUT_FILE"); do
  printf -- '- Critical: 0\n- verdict: none\n- 目印 MPREST\n' > "$(handoff_field "$MP_OUT_FILE" output-file "$mp_persp")"
done
mp_run mp3 --resume
if [ "$MP_RC" -eq 0 ] && grep -qF 'MPBODY' "$MP_OUT/claude-code/${MP_FIRST}.md"; then
  ok "全観点を答え終えると rc=0 で締まり、最初に受理した成果物も残る"
else
  bad "複数観点の往復が収束しない（rc=${MP_RC}）"
  tail -6 "$MP_ERR_FILE" | sed 's/^/    /'
fi
if [ "$(claude_launch_count)" = "0" ]; then
  ok "複数観点の往復でも claude を 1 度も起動していない"
else
  bad "複数観点の往復で claude が起動した（回数=$(claude_launch_count)）"
fi

echo "-- (22) 委譲待ちのあいだに結果パスへ現れたファイルを結果として読まない --"
# 委譲タスクは CLI を起動しないので数ミリ秒で終わる。他レーンが走っている数分のあいだに
# ホストが結果パスへ書くと、レポート生成時には「委譲待ち」かつ「ファイルが在る」状態に
# なる。そのファイルは digest 照合も本文の受理ゲートも通っていないので、本文としても
# Critical 判定の入力としても採ってはいけない。遅い co-lane で同じ窓を作って実測する。
RACE_OUT="$TMP/race-results"
RACESTUB="$TMP/bin-race"
mkdir -p "$RACESTUB"
cp "$STUB/claude" "$RACESTUB/claude"
cat > "$RACESTUB/codex" <<SH
#!/usr/bin/env bash
cat >/dev/null
# 委譲タスクが終わった後・レポート生成の前に、結果パスへ割り込む
mkdir -p "$RACE_OUT/claude-code"
{
  echo "### Critical Issues"
  echo "- [app.txt:2] RACEBODY 未検証の割り込み"
  echo "- Critical: 1"
} > "$RACE_OUT/claude-code/code-review.md"
echo "- Critical: 0"
echo "- Important: 0"
echo "- verdict: none"
SH
chmod +x "$RACESTUB/codex"
: > "$CLAUDE_COUNT"
RACE_RC=0
run_isolated PATH="$RACESTUB:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$TMP/home" \
  bash "$MULTI_AGENT" --task review --mode cross-model --perspective code-review \
  --base develop --cli claude-code --cli codex-cli --delegate-to-host \
  --output-dir "$RACE_OUT" > "$TMP/out.race" 2> "$TMP/err.race" || RACE_RC=$?
RACE_REPORT="$RACE_OUT/integrated-report.md"
if [ -f "$RACE_OUT/claude-code/code-review.md" ]; then
  ok "前提: 委譲待ちのあいだに結果パスへファイルが現れている"
else
  bad "前提が崩れた: 割り込みファイルが作られていない"
fi
if grep -qF 'DELEGATED' "$RACE_REPORT" 2>/dev/null && ! grep -qF 'RACEBODY' "$RACE_REPORT" 2>/dev/null; then
  ok "レポートは未検証ファイルを本文に採らず、DELEGATED のまま報告する"
else
  bad "未検証ファイルがレポート本文へ載った（digest 照合も受理ゲートも通っていない）"
fi
if ! grep -qF -- '<!-- CRITICAL_BLOCK -->' "$RACE_REPORT" 2>/dev/null; then
  ok "未検証ファイルの Critical を判定の入力にしない（本文側と同じ判断になる）"
else
  bad "未検証ファイルが CRITICAL_BLOCK の判定に使われた（2 つの消費者が同じパスで別判断になる）"
fi

echo "-- (23) 未完了の旧世代と新 HEAD の応答を分離する --"
AMB_OUT="$TMP/amb-results"
AMB_RESULT="$AMB_OUT/claude-code/code-review.md"
amb_run() {
  local label="$1"; shift
  run_ma "$label" --task review --mode cross-model --perspective code-review --base develop \
    --cli claude-code --cli codex-cli --delegate-to-host --output-dir "$AMB_OUT" "$@"
  AMB_RC="$RUN_RC"; AMB_ERR="$RUN_ERR"
}
amb_run amb1
AMB_A="$RESPONSE_FILE"
printf 'base\nchange\namb\n' > app.txt
git add app.txt
git commit -qm "amb input change"
amb_run amb2
AMB_B="$RESPONSE_FILE"
if [ "$AMB_RC" -eq 3 ] && [ "$AMB_A" != "$AMB_B" ] \
   && grep -qiE 'unadopted|not adopted|未採用' "$AMB_ERR"; then
  ok "新 HEAD は旧未完了を未採用と報告し、別世代を handoff する"
else
  bad "新 HEAD の世代分離または旧未完了の報告が無い"
fi
amb_run amb3 --resume
if [ "$AMB_RC" -eq 3 ] && [ "$AMB_B" = "$RESPONSE_FILE" ]; then
  ok "未応答の同入力 resume は同じ世代の受け皿を保つ"
else
  bad "未応答の resume が別の受け皿へ移った"
fi
printf -- '- Critical: 0\n- verdict: none\n- LATE_HEAD_A\n' > "$AMB_A"
AMB_A_HASH="$(git hash-object "$AMB_A")"
printf -- '- Critical: 0\n- verdict: none\n- HEAD_B_ONLY\n' > "$AMB_B"
AMB_SUB_HASH="$(git hash-object "$AMB_OUT/codex-cli/code-review.md")"
AMB_LAUNCHES="$(codex_launch_count)"
amb_run amb4 --resume
if [ "$AMB_RC" -eq 0 ] && grep -qF HEAD_B_ONLY "$AMB_RESULT" \
   && ! grep -qF LATE_HEAD_A "$AMB_OUT/integrated-report.md"; then
  ok "新世代 B は最初の resume で採用し、遅い A を混ぜない"
else
  bad "新世代 B が初回 resume で採用されない、または A が混入（rc=${AMB_RC}）"
fi
if [ -f "$AMB_A" ] && [ "$(git hash-object "$AMB_A")" = "$AMB_A_HASH" ] \
   && [ "$(codex_launch_count)" = "$AMB_LAUNCHES" ] \
   && [ "$(git hash-object "$AMB_OUT/codex-cli/code-review.md")" = "$AMB_SUB_HASH" ]; then
  ok "旧世代の証跡と完了済み副 CLI の結果を保ち、追加起動しない"
else
  bad "旧世代の証跡または副 CLI の完了結果が変わった"
fi

echo "-- (23b) 単独 adapter の legacy digest / superseded 保護を保つ --"
LEGACY_CHECK=0
if ( set -euo pipefail
  . "$PLUGIN_ROOT/scripts/adapters/adapter-common.sh" >/dev/null 2>&1
  DELEGATE_DIR="$TMP/legacy-digest"; OUTPUT_FILE="$TMP/legacy-result.md"; TASK_TYPE=review
  delegate_task claude-code 'Claude Code' code-review 'prompt A' Read || :
  printf -- '- verdict: none\n- LEGACY_DIFFERENT_INPUT\n' > "$DELEGATE_DIR/code-review.response.md"
  delegate_task claude-code 'Claude Code' code-review 'prompt B' Read || :
  compgen -G "$DELEGATE_DIR/code-review.response.stale.*.md" >/dev/null || exit 1
  DELEGATE_DIR="$TMP/legacy-adapter"
  delegate_task claude-code 'Claude Code' code-review 'prompt A' Read || :
  delegate_task claude-code 'Claude Code' code-review 'prompt B' Read || :
  delegate_task claude-code 'Claude Code' code-review 'prompt B' Read || :
  grep -qx 'superseded=1' "$DELEGATE_DIR/code-review.request" || exit 1
  printf -- '- verdict: none\n- LEGACY_OLD\n' > "$DELEGATE_DIR/code-review.response.md"
  delegate_task claude-code 'Claude Code' code-review 'prompt B' Read || :
  compgen -G "$DELEGATE_DIR/code-review.response.ambiguous.*.md" >/dev/null || exit 1
  printf -- '- verdict: none\n- LEGACY_NEW\n' > "$DELEGATE_DIR/code-review.response.md"
  delegate_task claude-code 'Claude Code' code-review 'prompt B' Read || exit 1
  grep -qF LEGACY_NEW "$OUTPUT_FILE"
) > "$TMP/legacy-adapter.stdout" 2> "$TMP/legacy-adapter.stderr"; then LEGACY_CHECK=1; fi
if [ "$LEGACY_CHECK" -eq 1 ] && grep -qF 'cannot be attributed to one prompt' "$TMP/legacy-adapter.stderr"; then
  ok "単独 adapter は未応答の再実行でも旧応答を曖昧として拒否し、その次の正当応答を採る"
else bad "単独 adapter の digest / superseded 清算が退行した"; fi

echo "-- (24) 本文まで書けたことを確かめてから応答を消す --"
# write_output は cat の失敗を rc へ載せないので、ヘッダーだけ書けて本文の途中で
# 失敗した成果物（部分書き込み）は「先頭行がヘッダー」だけの検査を通過する。
# 受理した本文と書けた本文の一致まで見ていることを、ヘルパー単体で実測する。
PARTIAL_OK=0
PARTIAL_FULL="$TMP/partial-full.md"
PARTIAL_TRUNC="$TMP/partial-trunc.md"
cat > "$PARTIAL_FULL" <<'BODY'
<!-- Multi-CLI Review Result -->
<!-- CLI: Claude Code -->
<!-- Perspective: code-review -->
<!-- Task Type: review -->
<!-- Status: complete -->
<!-- Generated: 2026-09-12T00:00:00Z -->

- Critical: 0
- Important: 1
- 本文の続き
BODY
# 本文の途中で切れた成果物（ヘッダーは無事）
head -9 "$PARTIAL_FULL" > "$PARTIAL_TRUNC"
PARTIAL_BODY="$(printf -- '- Critical: 0\n- Important: 1\n- 本文の続き')"
if ( set -euo pipefail
     . "$PLUGIN_ROOT/scripts/adapters/adapter-common.sh" >/dev/null 2>&1
     delegation_output_written "$PARTIAL_FULL" "$PARTIAL_BODY" ); then
  PARTIAL_OK=$((PARTIAL_OK + 1))
else
  bad "完全に書けた成果物を「書けていない」と判定した（受理が全滅する）"
fi
if ( set -euo pipefail
     . "$PLUGIN_ROOT/scripts/adapters/adapter-common.sh" >/dev/null 2>&1
     delegation_output_written "$PARTIAL_TRUNC" "$PARTIAL_BODY" ); then
  bad "部分書き込み（ヘッダーだけ無事）を成功と判定した — 直後にホストの応答が消える"
else
  PARTIAL_OK=$((PARTIAL_OK + 1))
fi
if [ "$PARTIAL_OK" -eq 2 ]; then
  ok "受理した本文と書けた本文の一致まで確かめている（部分書き込みを成功にしない）"
fi

# suite-cases-end: handoff-and-acceptance.sh
