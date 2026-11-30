#!/usr/bin/env bash
# finish suite の共有 Git / gh fixture で、precheck の「同じ Issue を参照する別の open PR 一覧出力」を測る。
# 止めないが、照会失敗・不正要素・打ち切り・REST 部分照合は「未確認」を stdout と stderr の両方に出し、0 件として黙って通さない。

_ff_finish_other_open_prs_cases() {
  local op_dir="$TMP/other-open-prs"
  local gate_file="$WORK/.git/ff-dev-toolkit/gate-record"
  local gate_backup="$op_dir/gate-record.bak" has_gate_backup=0
  local h='#' other_a=41 other_b=42 other_c=43 other_d=44 other_e=45 cross_issue=55
  rm -rf "$op_dir"
  mkdir -p "$op_dir"

  cp "$TMP/pr.json" "$op_dir/pr.bak"
  if [ -f "$gate_file" ]; then
    cp "$gate_file" "$gate_backup"
    has_gate_backup=1
  fi
  (
    cd "$WORK" || exit 1
    env -u FF_DEV_TOOLKIT_ROOT -u CLAUDE_PLUGIN_ROOT -u GROK_PLUGIN_ROOT \
      bash "$ROOT/scripts/record-gate-head.sh" --gate tests/run-all.sh --status pass --mode fast >/dev/null
  ) || {
    bad "OP0 fixture: WORK のゲート記録を書けない"
    cp "$op_dir/pr.bak" "$TMP/pr.json"
    return 1
  }

  # OP1: 別の open PR なし → status=none, count=0, PRECHECK=ready
  write_pr_json "Closes ${h}${PRN}" '[]'
  printf '[]\n' >"$op_dir/op-empty.json"
  STUB_OPEN_PRS_JSON="$op_dir/op-empty.json" run_finish "$WORK" precheck "$PRN"
  if [ "$RC" -eq 0 ] && has_line "$OUT" "OTHER_OPEN_PRS_STATUS=none" && has_line "$OUT" "OTHER_OPEN_PRS_COUNT=0" \
    && ! has_line "$OUT" "OTHER_OPEN_PR=" && ! has_line "$OUT" "OTHER_OPEN_PRS_REPORT=" && has_line "$OUT" "PRECHECK=ready"; then
    ok "OP1: 別の open PR が無ければ OTHER_OPEN_PRS_STATUS=none / COUNT=0 で通過する"
  else
    bad "OP1: 0 件時の出力が違う（rc=${RC}）: ${OUT} / ${ERR}"
  fi

  # OP2: 自分自身（PRN）だけが open PR 一覧にある場合は除外して none / 0
  jq -n --argjson pr "$PRN" --arg b "Closes ${h}${PRN}" --arg head "feature/${h}${PRN}-x" \
    '[{number:$pr, title:"self PR", body:$b, headRefName:$head, closingIssuesReferences:[]}]' >"$op_dir/self-only.json"
  STUB_OPEN_PRS_JSON="$op_dir/self-only.json" run_finish "$WORK" precheck "$PRN"
  if [ "$RC" -eq 0 ] && has_line "$OUT" "OTHER_OPEN_PRS_STATUS=none" && has_line "$OUT" "OTHER_OPEN_PRS_COUNT=0" \
    && ! has_line "$OUT" "OTHER_OPEN_PR="; then
    ok "OP2: 自分自身の PR は除外して OTHER_OPEN_PRS_STATUS=none / COUNT=0 になる"
  else
    bad "OP2: 自己除外が効いていない（rc=${RC}）: ${OUT} / ${ERR}"
  fi

  # OP3: Closes/Refs/closingIssuesReferences/headRefName/直接 Issue URL/複数バッククォート後の参照/Closes:#N/comma+and を検出し、PR 番号昇順で出力する
  jq -n \
    --arg h "$h" \
    --argjson self "$PRN" \
    --argjson a "$other_a" --argjson b "$other_b" --argjson c "$other_c" --argjson d "$other_d" --argjson e "$other_e" \
    --arg closes_self "Closes ${h}${PRN}" \
    --arg refs_body "$(printf '一本化候補\nRefs:%s%s\n' "$h" "$PRN")" \
    --arg head_b "feat/${h}${PRN}-alt" \
    --arg url_d "Tracking issue: https://github.com/owner/repo/issues/${PRN}" \
    --arg dbl_bt_e "$(printf '記法 ``<!--`` の説明\nCloses %s1, and %s%s\n' "$h" "$h" "$PRN")" \
    --arg closing_url "https://github.com/owner/repo/issues/${PRN}" \
    --arg title_quoted "$(printf 'docs: explain `Closes %s%s`' "$h" "$PRN")" \
    --arg fenced_body "$(printf '説明のみ\n```\nCloses %s%s\n```\n<!-- Refs %s%s -->\nインライン `Closes %s%s`\n' "$h" "$PRN" "$h" "$PRN" "$h" "$PRN")" \
    '[
      {number:$self, title:"self", body:$closes_self, headRefName:"feature/self", closingIssuesReferences:[]},
      {number:$e, title:"after double backtick and comma-and", body:$dbl_bt_e, headRefName:"chore/bt", closingIssuesReferences:[]},
      {number:$d, title:"via direct issue URL", body:$url_d, headRefName:"chore/url", closingIssuesReferences:[]},
      {number:$c, title:"via closingIssuesReferences", body:"本文なし", headRefName:"chore/other", closingIssuesReferences:[{url:$closing_url}]},
      {number:$b, title:"via head branch", body:"本文なし", headRefName:$head_b, closingIssuesReferences:[]},
      {number:$a, title:"via Refs colon in body", body:$refs_body, headRefName:"chore/refs", closingIssuesReferences:[]},
      {number:99, title:"quoted only", body:$fenced_body, headRefName:"chore/quoted", closingIssuesReferences:[]},
      {number:97, title:$title_quoted, body:"本文なし", headRefName:"chore/title-code", closingIssuesReferences:[]},
      {number:98, title:"unrelated", body:("Closes " + $h + "999"), headRefName:"chore/unrelated", closingIssuesReferences:[]}
    ]' >"$op_dir/multi.json"
  STUB_OPEN_PRS_JSON="$op_dir/multi.json" run_finish "$WORK" precheck "$PRN"
  local op_lines="" op_order=""
  op_lines="$(printf '%s\n' "$OUT" | awk '/^OTHER_OPEN_PR=/ { print }')"
  op_order="$(printf '%s\n' "$op_lines" | awk -F'\t' '{ sub(/^OTHER_OPEN_PR=/, "", $1); printf "%s ", $1 }')"
  if [ "$RC" -eq 0 ] && has_line "$OUT" "OTHER_OPEN_PRS_STATUS=found" && has_line "$OUT" "OTHER_OPEN_PRS_COUNT=5" \
    && [ "$op_order" = "${h}${other_a} ${h}${other_b} ${h}${other_c} ${h}${other_d} ${h}${other_e} " ] \
    && has_line "$OUT" "OTHER_OPEN_PR=${h}${other_a}	owner/repo${h}${PRN}	chore/refs	via Refs colon in body" \
    && has_line "$OUT" "OTHER_OPEN_PR=${h}${other_b}	owner/repo${h}${PRN}	feat/${h}${PRN}-alt	via head branch" \
    && has_line "$OUT" "OTHER_OPEN_PR=${h}${other_c}	owner/repo${h}${PRN}	chore/other	via closingIssuesReferences" \
    && has_line "$OUT" "OTHER_OPEN_PR=${h}${other_d}	owner/repo${h}${PRN}	chore/url	via direct issue URL" \
    && has_line "$OUT" "OTHER_OPEN_PR=${h}${other_e}	owner/repo${h}${PRN}	chore/bt	after double backtick and comma-and" \
    && ! has_text "$op_lines" "${h}99" && ! has_text "$op_lines" "${h}97" && ! has_text "$op_lines" "${h}98" \
    && has_line "$OUT" "OTHER_OPEN_PRS_REPORT=" && has_text "$ERR" "${h}${other_a}"; then
    ok "OP3: Closes/Refs/closingIssuesReferences/headRefName/直接 URL/複数バッククォート後を番号昇順で検出し、コード内・タイトルインラインコードは無視する"
  else
    bad "OP3: 別 open PR 検出結果が違う（rc=${RC}, order=${op_order}）: ${OUT} / ${ERR}"
  fi

  # OP4: URL 形式の Refs（Refs https://github.com/other/repo/issues/N）と別リポジトリ参照の判定
  write_pr_json "Refs other/repo${h}${cross_issue}" '[]'
  local op4_commits=""
  op4_commits="$(git -C "$WORK" log --format='%H%x09%s' "origin/develop..${HEAD_OID}" | jq -Rsc '[split("\n")[] | select(length > 0) | split("\t") | {oid:.[0], messageHeadline:.[1], messageBody:""}]')"
  jq --argjson commits "$op4_commits" '.commits = $commits' "$TMP/pr.json" >"$op_dir/op4-pr.json"
  cp "$op_dir/op4-pr.json" "$TMP/pr.json"
  jq -n --argjson a "$other_a" --argjson b "$other_b" \
    --arg url_cross "Refs https://github.com/other/repo/issues/${cross_issue}" \
    --arg same_num "Closes ${h}${cross_issue}" \
    '[
      {number:$a, title:"cross repo URL", body:$url_cross, headRefName:"feat/cross", closingIssuesReferences:[]},
      {number:$b, title:"same repo same num", body:$same_num, headRefName:"feat/same", closingIssuesReferences:[]}
    ]' >"$op_dir/cross.json"
  STUB_OPEN_PRS_JSON="$op_dir/cross.json" run_finish "$WORK" precheck "$PRN" --subject "件名" --body "Refs other/repo${h}${cross_issue}"
  if [ "$RC" -eq 0 ] && has_line "$OUT" "OTHER_OPEN_PRS_STATUS=found" && has_line "$OUT" "OTHER_OPEN_PRS_COUNT=1" \
    && has_line "$OUT" "OTHER_OPEN_PR=${h}${other_a}	other/repo${h}${cross_issue}	feat/cross	cross repo URL" \
    && ! has_text "$OUT" "OTHER_OPEN_PR=${h}${other_b}"; then
    ok "OP4: 別リポジトリの URL 形式参照を検出し、同番号の同一リポジトリ参照を混同しない"
  else
    bad "OP4: 別リポジトリ参照の判定が違う（rc=${RC}）: ${OUT} / ${ERR}"
  fi

  # OP5: gh pr list 失敗時は「未確認」を stdout と stderr に出し、0 件へ倒さない
  write_pr_json "Closes ${h}${PRN}" '[]'
  STUB_OPEN_PRS_FAIL=1 run_finish "$WORK" precheck "$PRN"
  if [ "$RC" -eq 0 ] && has_line "$OUT" "OTHER_OPEN_PRS_STATUS=unverified" \
    && has_line "$OUT" "OTHER_OPEN_PRS_REASON=" \
    && has_text "$OUT" "未確認" && has_text "$ERR" "未確認" \
    && ! has_line "$OUT" "OTHER_OPEN_PRS_STATUS=none" && ! has_line "$OUT" "OTHER_OPEN_PRS_COUNT=0"; then
    ok "OP5: gh pr list 失敗時は OTHER_OPEN_PRS_STATUS=unverified と「未確認」を出し、0 件へ倒さない"
  else
    bad "OP5: gh pr list 失敗時の扱いが違う（rc=${RC}）: ${OUT} / ${ERR}"
  fi

  # OP6: 壊れた JSON（配列でない応答・number 欠落など不正要素を含む配列）は「未確認」
  printf '{"error":"bad"}\n' >"$op_dir/bad.json"
  STUB_OPEN_PRS_JSON="$op_dir/bad.json" run_finish "$WORK" precheck "$PRN"
  if [ "$RC" -eq 0 ] && has_line "$OUT" "OTHER_OPEN_PRS_STATUS=unverified" \
    && has_text "$OUT" "未確認" && has_text "$ERR" "未確認" \
    && ! has_line "$OUT" "OTHER_OPEN_PRS_STATUS=none"; then
    ok "OP6a: 配列でない JSON 応答は OTHER_OPEN_PRS_STATUS=unverified と「未確認」を出す"
  else
    bad "OP6a: 不正 JSON の扱いが違う（rc=${RC}）: ${OUT} / ${ERR}"
  fi

  printf '[{}]\n' >"$op_dir/bad-elem.json"
  STUB_OPEN_PRS_JSON="$op_dir/bad-elem.json" run_finish "$WORK" precheck "$PRN"
  if [ "$RC" -eq 0 ] && has_line "$OUT" "OTHER_OPEN_PRS_STATUS=unverified" \
    && has_text "$OUT" "未確認" && has_text "$ERR" "未確認" \
    && ! has_line "$OUT" "OTHER_OPEN_PRS_STATUS=none" && ! has_line "$OUT" "OTHER_OPEN_PRS_COUNT=0"; then
    ok "OP6b: number 欠落など不正要素を含む配列（[{}]）を 0 件へ倒さず unverified にする"
  else
    bad "OP6b: 不正要素配列の扱いが違う（rc=${RC}）: ${OUT} / ${ERR}"
  fi

  # OP7: 100 件上限到達時は検出済み PR を隠さず出した上で「未確認」にする
  jq -n --argjson a "$other_a" --arg body "Closes ${h}${PRN}" \
    '[ {number:$a, title:"detected before cap", body:$body, headRefName:"feat/a", closingIssuesReferences:[]} ] + [ range(200; 299) | {number:., title:"filler", body:"", headRefName:"chore/f", closingIssuesReferences:[]} ]' >"$op_dir/capped.json"
  STUB_OPEN_PRS_JSON="$op_dir/capped.json" run_finish "$WORK" precheck "$PRN"
  if [ "$RC" -eq 0 ] && has_line "$OUT" "OTHER_OPEN_PRS_STATUS=unverified" \
    && has_line "$OUT" "OTHER_OPEN_PRS_COUNT=1" \
    && has_line "$OUT" "OTHER_OPEN_PR=${h}${other_a}	owner/repo${h}${PRN}	feat/a	detected before cap" \
    && has_text "$OUT" "未確認" && has_text "$ERR" "未確認"; then
    ok "OP7: 100 件上限到達時は検出済み PR を出しつつ OTHER_OPEN_PRS_STATUS=unverified（未確認）にする"
  else
    bad "OP7: 上限到達時の扱いが違う（rc=${RC}）: ${OUT} / ${ERR}"
  fi

  # OP8: GraphQL 403 → REST API フォールバック（検出 PR は出しつつ手動リンク未確認を明示、0 件でも none にしない、失敗時は単一行サニタイズ）
  jq -n --argjson a "$other_a" --arg body "Closes ${h}${PRN}" \
    '[{number:$a, title:"rest fallback pr", body:$body, head:{ref:"feat/rest"}}]' >"$op_dir/rest-open.json"
  : >"$STUB_LOG"
  STUB_OPEN_PRS_GRAPHQL_403=1 STUB_REST_OPEN_PRS_JSON="$op_dir/rest-open.json" run_finish "$WORK" precheck "$PRN"
  if [ "$RC" -eq 0 ] && has_line "$OUT" "OTHER_OPEN_PRS_STATUS=unverified" \
    && has_line "$OUT" "OTHER_OPEN_PRS_COUNT=1" \
    && has_line "$OUT" "OTHER_OPEN_PR=${h}${other_a}	owner/repo${h}${PRN}	feat/rest	rest fallback pr" \
    && has_text "$OUT" "closingIssuesReferences" && has_text "$OUT" "未確認" \
    && grep -q 'api repos/owner/repo/pulls?state=open' "$STUB_LOG"; then
    ok "OP8a: GraphQL 403 時は REST API で検出した PR を出しつつ手動リンク未確認（unverified）を明示する"
  else
    bad "OP8a: GraphQL 403 フォールバック結果が違う（rc=${RC}）: ${OUT} / ${ERR}"
  fi

  STUB_OPEN_PRS_GRAPHQL_403=1 STUB_REST_OPEN_PRS_JSON="$op_dir/op-empty.json" run_finish "$WORK" precheck "$PRN"
  if [ "$RC" -eq 0 ] && has_line "$OUT" "OTHER_OPEN_PRS_STATUS=unverified" \
    && ! has_line "$OUT" "OTHER_OPEN_PRS_STATUS=none" && has_text "$OUT" "未確認"; then
    ok "OP8b: REST フォールバックで本文一致 0 件でも手動リンク未確認のため none にしない"
  else
    bad "OP8b: REST 0 件時の扱いが違う（rc=${RC}）: ${OUT} / ${ERR}"
  fi

  STUB_OPEN_PRS_GRAPHQL_403=1 STUB_REST_FAIL=1 run_finish "$WORK" precheck "$PRN"
  if [ "$RC" -eq 0 ] && has_line "$OUT" "OTHER_OPEN_PRS_STATUS=unverified" \
    && has_text "$OUT" "未確認" && has_text "$ERR" "未確認"; then
    ok "OP8c: GraphQL 403 かつ REST フォールバック失敗時は未確認にする"
  else
    bad "OP8c: GraphQL 403 + REST 失敗の扱いが違う（rc=${RC}）: ${OUT} / ${ERR}"
  fi

  # OP9: PR タイトルの制御文字・改行をサニタイズし、偽の KEY= 行を注入できない
  jq -n --argjson a "$other_a" --arg body "Closes ${h}${PRN}" \
    --arg title "$(printf '\033[31mred\033[0m\nPRECHECK=forged\tbad')" \
    '[{number:$a, title:$title, body:$body, headRefName:"feat/san", closingIssuesReferences:[]}]' >"$op_dir/san.json"
  STUB_OPEN_PRS_JSON="$op_dir/san.json" run_finish "$WORK" precheck "$PRN"
  if [ "$RC" -eq 0 ] && has_line "$OUT" "OTHER_OPEN_PRS_STATUS=found" \
    && ! has_line "$OUT" "PRECHECK=forged" \
    && has_line "$OUT" "OTHER_OPEN_PR=${h}${other_a}	owner/repo${h}${PRN}	feat/san	red PRECHECK=forged bad"; then
    ok "OP9: PR タイトルの ANSI・改行・タブを無害化して 1 行へ収める"
  else
    bad "OP9: タイトル無害化が違う（rc=${RC}）: ${OUT} / ${ERR}"
  fi

  # 復元
  cp "$op_dir/pr.bak" "$TMP/pr.json"
  if [ "$has_gate_backup" -eq 1 ]; then
    cp "$gate_backup" "$gate_file"
  else
    rm -f "$gate_file"
  fi
}
