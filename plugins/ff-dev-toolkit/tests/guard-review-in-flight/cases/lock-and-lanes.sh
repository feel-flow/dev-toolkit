# shellcheck shell=bash
# pipefail-inherited: verify.sh が set -euo pipefail の下で source する
# shellcheck disable=SC2034,SC2154

echo "guard-review-in-flight: (a) ロックあり + PID 生存で編集を止める"
write_lock "$LIVE_PID"
run_hook "$(edit_json)"
assert_deny "(a) Edit が deny される"
case "$REASON" in
  *abcdef1234567890*) ok "(a) 拒否理由が開始 SHA を名指しする" ;;
  *) bad "(a) 拒否理由に開始 SHA が無い: [$REASON]" ;;
esac
case "$REASON" in
  *"経過"*) ok "(a) 拒否理由が経過時間を出す" ;;
  *) bad "(a) 拒否理由に経過時間が無い: [$REASON]" ;;
esac
case "$REASON" in
  *FF_REVIEW_LOCK_ACK*) ok "(a) 拒否理由が解除手段を案内する" ;;
  *) bad "(a) 拒否理由に解除手段が無い: [$REASON]" ;;
esac

echo "guard-review-in-flight: (a2) 1 MiB を超える入力も読み切って判定する（Issue \`#2020\`）"
# bash 4 以降は stdin を read -N で 1 MiB ずつ EOF まで読む（-d '' はパイプから 1 バイトずつ読み、Windows では
# 300KB の Write で 1 秒以上かかっていた）。最初の塊しか残さない退行だと JSON が途中で切れて jq が読めず、
# 素通し（exit 0・無出力）になる。本文の後ろに cwd と hook_event_name が来る形にして、切れたら読めないようにする。
# fixture は --rawfile でファイルから組み立てる（--arg に載せると fixture の側が引数の上限で落ちる）
head -c 2500000 /dev/zero | tr '\0' 'x' > "$TEST_TMP/big-content.txt"
jq -n --arg d "$REPO" --rawfile c "$TEST_TMP/big-content.txt" \
  '{tool_name: "Write", tool_input: {file_path: "src/big.txt", content: $c}, cwd: $d, hook_event_name: "PreToolUse"}' \
  > "$TEST_TMP/big-write.json"
big_write_bytes="$(wc -c < "$TEST_TMP/big-write.json" | tr -d ' ')"
if [ "${big_write_bytes:-0}" -gt 2097152 ]; then
  run_hook "$(cat "$TEST_TMP/big-write.json")"
  assert_deny "(a2) 2 MiB を超える Write（${big_write_bytes} バイト）も読み切って deny する"
else
  bad "(a2) 大きな Write の fixture を作れていない（${big_write_bytes:-0} バイト。この検査は何も測っていない）"
fi
rm -f "$TEST_TMP/big-content.txt" "$TEST_TMP/big-write.json"
# 編集系ツール（Edit / Write）は hook のセッション環境を継承するだけで、環境変数を
# その場で足せない。tool 非依存の復旧手順（ロックの実体を rm する）が先に来ること。
# パスに空白や glob が入りうるので、案内はそのまま貼って実行できる引用形で出す。
case "$REASON" in
  *"rm -- '${LOCK}'"*) ok "(a) 拒否理由が tool 非依存の復旧手順（rm -- '<ロック>'）をクォート付きで出す" ;;
  *) bad "(a) 拒否理由に引用付きの rm <ロック> が無い: [$REASON]" ;;
esac
case "$REASON" in
  *code-review*) ok "(a) 拒否理由が観点一覧を出す" ;;
  *) bad "(a) 拒否理由に観点一覧が無い: [$REASON]" ;;
esac
run_hook "$(bash_json 'git commit -m "wip"')"
assert_deny "(a) Bash の git commit も deny される"
run_hook "$(bash_json 'git switch develop')"
assert_deny "(a) Bash の git switch も deny される"

echo "guard-review-in-flight: 書き込み系でない Bash は素通しする（誤爆させない）"
run_hook "$(bash_json 'git status --porcelain')"
assert_silent "git status は無音"
run_hook "$(bash_json 'npm test')"
assert_silent "git を含まないコマンドは無音"
run_hook "$(bash_json 'echo git commit -m x')"
assert_silent "コマンド位置に無い git（echo git commit）は無音"

echo "guard-review-in-flight: (b) FF_REVIEW_LOCK_ACK=1 で通る"
run_hook "$(edit_json)" 'FF_REVIEW_LOCK_ACK=1'
assert_silent "(b) FF_REVIEW_LOCK_ACK=1 なら deny しない"
run_hook "$(edit_json)" 'FF_DEV_TOOLKIT_SKIP=review-in-flight'
assert_silent "hook 全体の opt-out でも deny しない"
run_hook "$(edit_json)" 'FF_DEV_TOOLKIT_SKIP=review-inflight'
assert_deny "FF_DEV_TOOLKIT_SKIP の鍵の打ち間違い（review-inflight）では deny のまま"
run_hook "$(edit_json)" 'FF_REVIEW_LOCK_ACK=0'
assert_deny "FF_REVIEW_LOCK_ACK=0 は解除にならない（値 1 だけが効く）"
# 撤去した旧名（`#2735`。新しい名前の _ACK を _OVERRIDE に替えた形。旧名は字句で書かない）では解除にならない
retired_lock="FF_REVIEW_LOCK_ACK"
retired_lock="${retired_lock%_ACK}_OVERRIDE"
run_hook "$(edit_json)" "${retired_lock}=1"
assert_deny "撤去した旧名（_ACK を _OVERRIDE に替えた形）=1 を hook の環境に置いても解除にならない"

echo "guard-review-in-flight: (c) ロック無しで通る"
clear_lock
run_hook "$(edit_json)"
assert_silent "(c) ロックが無ければ無音"
run_hook "$(bash_json 'git commit -m "wip"')"
assert_silent "(c) ロックが無ければ git commit も無音"

echo "guard-review-in-flight: (d) stale PID は警告のみ"
write_lock "$DEAD_PID"
run_hook "$(edit_json)"
assert_warn_only "(d) PID が死んでいれば deny せず警告だけを出す"
case "$MESSAGE" in
  *"rm -- '${LOCK}'"*) ok "(d) 警告がロックの実体パスを引用付きで名指しする" ;;
  *) bad "(d) 警告に引用付きのロックのパスが無い: [$MESSAGE]" ;;
esac
clear_lock

echo "guard-review-in-flight: (d2) 上限を超えて古いロックは PID 生存でも警告のみ"
# PID 再利用（走行終了後に同じ PID が別プロセスへ割り当てられる）を、ロックが元から
# 持っている started_epoch で緩和する。既定の上限は 14400 秒。
write_lock "$LIVE_PID" 20000
run_hook "$(edit_json)"
assert_warn_only "(d2) 既定上限（14400 秒）より古いロックは deny せず警告だけを出す"
case "$MESSAGE" in
  *20*) ok "(d2) 警告が経過秒を出す" ;;
  *) bad "(d2) 警告に経過秒が無い: [$MESSAGE]" ;;
esac
run_hook "$(edit_json)" 'FF_REVIEW_LOCK_MAX_AGE_SECONDS=30000'
assert_deny "(d2) 上限を伸ばせば同じロックで deny に戻る（判定材料が経過時間であることの裏取り）"
run_hook "$(edit_json)" 'FF_REVIEW_LOCK_MAX_AGE_SECONDS=not-a-number'
assert_warn_only "(d2) 上限が数値でなければ既定 14400 秒へ倒す"
clear_lock

echo "guard-review-in-flight: (d3) heredoc 本文の git は deny しない"
# メモ書きの出力先はツリー外（(k) がツリー内へのリダイレクトを止めるようになったため）
TEST_OUT="$TEST_TMP/out"
mkdir -p "$TEST_OUT"
write_lock "$LIVE_PID"
run_hook "$(bash_json "$(printf 'cat <<%sEOF%s > %s/notes.md\ngit commit -m x\nEOF\n' "'" "'" "$TEST_OUT")")"
assert_silent "(d3) heredoc 本文の git commit は無音（メモ書きを止めない）"
run_hook "$(bash_json "$(printf 'cat <<-EOF > %s/notes.md\n\tgit commit -m x\nEOF\n' "$TEST_OUT")")"
assert_silent "(d3) <<- 形式の heredoc 本文も無音"
run_hook "$(bash_json "$(printf 'cat <<%sEOF%s > %s/notes.md\ngit commit -m x\nEOF\ngit switch develop\n' "'" "'" "$TEST_OUT")")"
assert_deny "(d3) 終端行のあとに戻ったコマンド位置の git は deny される（本文の読み飛ばしが終端で止まる）"
run_hook "$(bash_json 'git commit -m "$(cat <<<hello)"')"
assert_deny "(d3) here-string（<<<）は heredoc として扱わない"

echo "guard-review-in-flight: (d4) 別リポジトリを指す git -C は対象外"
OTHER_REPO="$TEST_TMP/other"
if ff_git_fixture_init "$OTHER_REPO" "guard-review-in-flight-other" "test@example.com"; then
  git -C "$OTHER_REPO" config commit.gpgsign false
  printf 'x\n' > "$OTHER_REPO/f.txt"
  git -C "$OTHER_REPO" add -A
  git -C "$OTHER_REPO" commit -qm init
  run_hook "$(bash_json "git -C $OTHER_REPO commit -m x")"
  assert_silent "(d4) ロックを持つリポジトリ以外を指す git -C は無音"
  run_hook "$(bash_json "git -C $REPO commit -m x")"
  assert_deny "(d4) 同じリポジトリを指す git -C は従来どおり deny"
  run_hook "$(bash_json 'git -C . commit -m x')"
  assert_deny "(d4) 相対の -C は cwd 基準で解決する"
else
  echo "  ○ skip: 2 つ目の git fixture を作れません（(d4) は未検査）"
fi

echo "guard-review-in-flight: (d5) read-only な git は deny しない"
run_hook "$(bash_json 'git stash list')"
assert_silent "(d5) git stash list は無音"
run_hook "$(bash_json 'git stash show -p')"
assert_silent "(d5) git stash show は無音"
run_hook "$(bash_json 'git stash')"
assert_deny "(d5) 引数無しの git stash（= push）は deny"
run_hook "$(bash_json 'git stash push -- src/app.txt')"
assert_deny "(d5) git stash push は deny"
run_hook "$(bash_json 'git restore --staged src/app.txt')"
assert_silent "(d5) git restore --staged（--worktree なし）は index だけなので無音"
run_hook "$(bash_json 'git restore --staged --worktree src/app.txt')"
assert_deny "(d5) --worktree 併用の restore は deny"
run_hook "$(bash_json 'git restore src/app.txt')"
assert_deny "(d5) 素の git restore は deny"

echo "guard-review-in-flight: (d6) Bash はコマンド先頭の環境代入でも解除できる"
run_hook "$(bash_json 'FF_REVIEW_LOCK_ACK=1 git commit -m x')"
assert_silent "(d6) 対象 git コマンド先頭の FF_REVIEW_LOCK_ACK=1 で通る"
run_hook "$(bash_json 'echo FF_REVIEW_LOCK_ACK=1 && git commit -m x')"
assert_deny "(d6) 別セグメントに現れるだけの解除指定は効かない"
run_hook "$(bash_json "${retired_lock}=1 git commit -m x")"
assert_deny "(d6) 撤去した旧名（_ACK を _OVERRIDE に替えた形）の前置では解除にならない"
clear_lock

echo "guard-review-in-flight: (e) Agent + pr-review-toolkit + dirty で確認を出す"
printf 'dirty\n' >> "$REPO/src/app.txt"
run_hook "$(agent_json 'pr-review-toolkit:code-reviewer')"
assert_ask "(e) dirty なら permissionDecision ask"
case "$REASON" in
  *'git diff <base>...HEAD'*) ok "(e) 理由文に「エージェントは git diff <base>...HEAD を見る」が入る" ;;
  *) bad "(e) 理由文に diff の理由が無い: [$REASON]" ;;
esac
case "$REASON" in
  *"レビュー待ち時間の使い方"*) ok "(e) 理由文が待ち時間の使い方の節を参照する" ;;
  *) bad "(e) 理由文に待ち時間の参照が無い: [$REASON]" ;;
esac
run_hook "$(agent_json 'pr-review-toolkit:code-reviewer' 'Task')"
assert_ask "(e) 旧名 Task でも同じ判定になる"
run_hook "$(agent_json 'general-purpose')"
assert_silent "(e) pr-review-toolkit 以外の subagent_type は無音"

echo "guard-review-in-flight: (e2) 走行中なら確認理由の先頭でそれを伝える"
write_lock "$LIVE_PID"
run_hook "$(agent_json 'pr-review-toolkit:code-reviewer')"
assert_ask "(e2) 走行中 + dirty でも確認（ask）のまま"
case "$REASON" in
  "⏳ レビュー走行中です"*) ok "(e2) 理由文の先頭行が走行中であることを言う" ;;
  *) bad "(e2) 理由文の先頭が走行中の告知でない: [$REASON]" ;;
esac
case "$REASON" in
  *abcdef1234567890*) ok "(e2) 走行中の告知が開始 SHA を含む" ;;
  *) bad "(e2) 走行中の告知に開始 SHA が無い: [$REASON]" ;;
esac
case "$REASON" in
  *"経過 4"*) ok "(e2) 走行中の告知が経過秒を含む" ;;
  *) bad "(e2) 走行中の告知に経過秒が無い: [$REASON]" ;;
esac
clear_lock
clear_lanes
run_hook "$(agent_json 'pr-review-toolkit:code-reviewer')"
case "$REASON" in
  "⏳"*) bad "(e2) ロックもレーンも無いのに走行中の告知が出た: [$REASON]" ;;
  *) ok "(e2) ロックもレーンも無ければ走行中の告知は出ない" ;;
esac

echo "guard-review-in-flight: (f) clean なら無警告"
clear_lanes
git -C "$REPO" checkout -- src/app.txt
run_hook "$(agent_json 'pr-review-toolkit:code-reviewer')"
assert_silent "(f) clean な作業ツリーでは無音"

echo "guard-review-in-flight: (g) gitignore 済み成果物だけなら発火しない"
clear_lanes
mkdir -p "$REPO/build"
printf 'artifact\n' > "$REPO/build/out.txt"
printf 'leftover\n' > "$LOCK_DIR/stale-report.md"
run_hook "$(agent_json 'pr-review-toolkit:code-reviewer')"
assert_silent "(g) gitignore 済みの成果物だけでは無音（判定は git status --porcelain の出力有無）"
rm -f "$LOCK_DIR/stale-report.md"

echo "guard-review-in-flight: fail-open"
clear_lanes
RC=0
OUT="$(printf 'not-json' | bash "$TARGET" 2>/dev/null)" || RC=$?
if [ "$RC" -eq 0 ] && [ -z "$OUT" ]; then ok "壊れた stdin JSON は無出力 exit 0"; else bad "壊れた stdin: exit=$RC out=[$OUT]"; fi
RC=0
OUT="$(printf '' | bash "$TARGET" 2>/dev/null)" || RC=$?
if [ "$RC" -eq 0 ] && [ -z "$OUT" ]; then ok "空の stdin も無出力 exit 0"; else bad "空の stdin: exit=$RC out=[$OUT]"; fi
write_lock "$LIVE_PID"
run_hook "$(jq -n --arg d "$TEST_TMP" '{tool_name: "Edit", tool_input: {file_path: "x"}, cwd: $d, hook_event_name: "PreToolUse"}')"
assert_silent "git リポジトリ外は無音（fail-open）"
printf 'pid=not-a-number\n' > "$LOCK"
run_hook "$(edit_json)"
assert_silent "PID を読めないロックは無音（fail-open）"
# PATH が空・壊れた環境で stdin を drain しないと書き手が EPIPE / SIGPIPE を受ける。
# payload をパイプバッファ（64 KiB）より大きくして、どの OS でも決定的に赤にする。
BIG_PAYLOAD="$(edit_json)$(printf '%*s' 200000 '')"
RC=0
OUT="$(printf '%s' "$BIG_PAYLOAD" | PATH="/nonexistent" /bin/bash "$TARGET" 2>/dev/null)" || RC=$?
if [ "$RC" -eq 0 ] && [ -z "$OUT" ]; then
  ok "jq が PATH に無い環境は stdin を読み切ったうえで無出力 exit 0（書き手に EPIPE を返さない）"
else
  bad "jq 不在: exit=$RC out=[$OUT]（rc=141 なら hook が stdin を drain せずに exit している）"
fi
clear_lock

echo "guard-review-in-flight: (h) ホストのサブエージェント経路でもレーンで止まる"
# A のロックは multi-agent.sh が走っている間しか置かれないので、ホストのサブエージェントで
# レビューする経路では 1 度も発火しなかった（実測での再発元）。ここはその経路の固定。
clear_lock
clear_lanes
run_hook "$(agent_json 'pr-review-toolkit:code-reviewer' Agent tu-1)"
assert_silent "(h) clean な作業ツリーでのレビュー起動は無音のまま（レーン取得は出力契約を変えない）"
run_hook "$(agent_json 'pr-review-toolkit:silent-failure-hunter' Agent tu-2)"
assert_silent "(h) 2 本目の起動も無音"
LANES="$(lane_count)"
if [ "$LANES" = "2" ]; then
  ok "(h) 起動 2 本ぶんのレーンが開く"
else
  bad "(h) レーン数が 2 でない: [$LANES]"
fi
run_hook "$(edit_json)"
assert_deny "(h) レーンが生きている間は Edit が deny される（orchestrator のロックが無い経路でも止まる）"
case "$REASON" in
  *"一部のレビュアーが返ってきただけでは凍結は解けません"*) ok "(h) 拒否理由が「部分完了は解除ではない」を言う" ;;
  *) bad "(h) 拒否理由に部分完了の説明が無い: [$REASON]" ;;
esac
case "$REASON" in
  *pr-review-toolkit:silent-failure-hunter*) ok "(h) 拒否理由が未終端のレビュアー名を挙げる" ;;
  *) bad "(h) 拒否理由に未終端のレビュアー名が無い: [$REASON]" ;;
esac
case "$REASON" in
  *"rm -rf -- '${LANE_DIR}'"*) ok "(h) 拒否理由がレーンの回収手順（実パス）をクォート付きで出す" ;;
  *) bad "(h) 拒否理由にレーンの回収手順が無い: [$REASON]" ;;
esac
run_hook "$(bash_json 'git commit -m "wip"')"
assert_deny "(h) Bash の git commit もレーンで deny される"
run_hook "$(bash_json 'git status --porcelain')"
assert_silent "(h) read-only な git はレーンがあっても無音（既存の線引きを変えない）"
run_hook "$(edit_json)" 'FF_REVIEW_LOCK_ACK=1'
assert_silent "(h) FF_REVIEW_LOCK_ACK=1 はレーンにも効く（抜け道が 1 組で済む）"
run_hook "$(edit_json)" 'FF_DEV_TOOLKIT_SKIP=review-in-flight'
assert_silent "(h) hook 全体の opt-out もレーンに効く"

echo "guard-review-in-flight: (h2) 一部のレビュアーの終端では凍結が解けない"
run_hook "$(subagent_stop_json 'pr-review-toolkit:code-reviewer' agent-h2a)"
assert_silent "(h2) SubagentStop は permissionDecision を出さない（解放専用の入口）"
LANES="$(lane_count)"
if [ "$LANES" = "1" ]; then
  ok "(h2) 終端した 1 本ぶんだけレーンが閉じる"
else
  bad "(h2) 1 本終端後のレーン数が 1 でない: [$LANES]"
fi
run_hook "$(edit_json)"
assert_deny "(h2) レーンが 1 本でも残っていれば Edit は deny のまま（機械的判定で守る本体）"
case "$REASON" in
  *'作業ツリー外の scratchpad へ差分やメモとして保存'*'レビューがすべて完了したら、対象ファイルを読み直して変更を適用'*'レビューが 1 本走行中'*)
    ok "(h2) 部分完了後の拒否理由に、残りの本数と退避・再適用の手順がある" ;;
  *) bad "(h2) 部分完了後の拒否理由に必要な案内がない: [$REASON]" ;;
esac
run_hook "$(subagent_stop_json 'pr-review-toolkit:silent-failure-hunter' agent-h2b)"
LANES="$(lane_count)"
if [ "$LANES" = "0" ]; then
  ok "(h2) 全レーンが終端するとレーンが空になる"
else
  bad "(h2) 全終端後のレーン数が 0 でない: [$LANES]"
fi
run_hook "$(edit_json)"
assert_silent "(h2) 全レーン終端後の Edit は通る"
run_hook "$(subagent_stop_json 'general-purpose' agent-h2c)"
assert_silent "(h2) 名簿外の SubagentStop は無音（レーンを持たないので閉じるものが無い）"

# 同型が 2 本走っている形は、観点名でしか照合できない SubagentStop の解放が
# 「同型を全部閉じる」に退化していないかを測る唯一のケース（観点が全部違うと退化が見えない）。
clear_lanes
run_hook "$(agent_json 'pr-review-toolkit:code-reviewer' Agent tu-2a)"
run_hook "$(agent_json 'pr-review-toolkit:code-reviewer' Agent tu-2b)"
run_hook "$(subagent_stop_json 'pr-review-toolkit:code-reviewer' agent-h2d)"
LANES="$(lane_count)"
if [ "$LANES" = "1" ]; then
  ok "(h2) 同型が 2 本のときも 1 終端で閉じるのは 1 本だけ（解放は必ずレーン単位）"
else
  bad "(h2) 同型 2 本で 1 終端した後のレーン数が 1 でない: [$LANES]"
fi
run_hook "$(edit_json)"
assert_deny "(h2) 同型の残り 1 本でも Edit は deny のまま"
run_hook "$(subagent_stop_json 'pr-review-toolkit:code-reviewer' agent-h2e)"
LANES="$(lane_count)"
if [ "$LANES" = "0" ]; then
  ok "(h2) 同型 2 本目の終端でレーンが空になる"
else
  bad "(h2) 同型 2 本を終端した後のレーン数が 0 でない: [$LANES]"
fi
run_hook "$(edit_json)"
assert_silent "(h2) 同型 2 本がすべて終端したら Edit は通る"

echo "guard-review-in-flight: (h3) レーンを取らない起動"
clear_lanes
run_hook "$(agent_json 'pr-review-toolkit:code-reviewer' Agent tu-3 worktree)"
if [ "$(lane_count)" = "0" ]; then
  ok "(h3) isolation=worktree の隔離起動はレーンを取らない（親と作業ツリーを共有しないため凍結の対象外）"
else
  bad "(h3) 隔離起動でレーンが開いた: [$(lane_count)]"
fi
run_hook "$(agent_json 'general-purpose' Agent tu-4)"
if [ "$(lane_count)" = "0" ]; then
  ok "(h3) レビュー以外の subagent はレーンを取らない"
else
  bad "(h3) 非レビュー subagent でレーンが開いた: [$(lane_count)]"
fi
run_hook "$(agent_json 'pr-review-toolkit:code-simplifier' Agent tu-5)"
if [ "$(lane_count)" = "0" ]; then
  ok "(h3) 共有ツリーを編集する code-simplifier は名簿外（自分のロックで自分の編集を止めない）"
else
  bad "(h3) code-simplifier でレーンが開いた: [$(lane_count)]"
fi
run_hook "$(agent_json 'pr-review-toolkit:code-reviewer' Agent tu-6)" 'FF_REVIEW_SUBAGENT_LOCK_TYPES=not-a-reviewer:*'
if [ "$(lane_count)" = "0" ]; then
  ok "(h3) 名簿（FF_REVIEW_SUBAGENT_LOCK_TYPES）を差し替えれば対象から外れる"
else
  bad "(h3) 名簿を差し替えてもレーンが開いた: [$(lane_count)]"
fi

echo "guard-review-in-flight: (h4) 取りこぼしたレーンは寿命で自動回収され、回収は必ず通知される"
clear_lanes
run_hook "$(agent_json 'pr-review-toolkit:code-reviewer' Agent tu-7)"
age_lanes 99999
run_hook "$(edit_json)"
# **無出力で通してはいけない**: 回収は「誰にも知らせずに凍結が解ける」ことなので、
# A の stale ロック（警告のみで通す）と同じ形へ揃える。
assert_warn_only "(h4) 上限より古いレーンは deny しないが、回収したことを systemMessage で出す"
case "$MESSAGE" in
  *"回収しました"*) ok "(h4) 通知が回収した事実を言う" ;;
  *) bad "(h4) 通知に回収の記述が無い: [$MESSAGE]" ;;
esac
case "$MESSAGE" in
  *"$LANE_DIR"*) ok "(h4) 通知がレーン置き場の実パスを名指しする" ;;
  *) bad "(h4) 通知にレーン置き場が無い: [$MESSAGE]" ;;
esac
if [ "$(lane_count)" = "0" ]; then
  ok "(h4) 走査のたびに古いレーンが削除される（解放イベントを取りこぼしても自力で開く）"
else
  bad "(h4) 古いレーンが回収されない: [$(lane_count)]"
fi
clear_lanes
run_hook "$(agent_json 'pr-review-toolkit:code-reviewer' Agent tu-8)"
age_lanes 5000
run_hook "$(edit_json)" 'FF_REVIEW_SUBAGENT_LOCK_MAX_AGE_SECONDS=100000 FF_REVIEW_SUBAGENT_LOCK_PENDING_SECONDS=100000'
assert_deny "(h4) 上限を伸ばせば同じ古さのレーンで deny に戻る（判定材料が経過時間であることの裏取り）"
clear_lanes

echo "guard-review-in-flight: (h5) 起動しなかったレーンは PermissionDenied で閉じる"
run_hook "$(agent_json 'pr-review-toolkit:code-reviewer' Agent tu-9)"
run_hook "$(permission_denied_json 'pr-review-toolkit:code-reviewer' tu-9)"
assert_silent "(h5) PermissionDenied は permissionDecision を出さない"
if [ "$(lane_count)" = "0" ]; then
  ok "(h5) 確認を断った起動のレーンはその場で閉じる（ask を断った直後の commit を止めない）"
else
  bad "(h5) PermissionDenied でレーンが閉じない: [$(lane_count)]"
fi
clear_lanes

echo "guard-review-in-flight: (h6) レーンの記帳が dirty ガードを誤爆させない"
# 利用者のリポジトリがレビュー出力先を gitignore しているとは限らない。除外しないと
# hook 自身が置いたレーンで `git status --porcelain` が dirty になり、以後のレビュー起動が
# 毎回 ask になる（自分の記帳で自分のガードを誤爆させる形）。
NOIGN_REPO="$TEST_TMP/noignore"
if ff_git_fixture_init "$NOIGN_REPO" "guard-review-in-flight-noignore" "test@example.com"; then
  git -C "$NOIGN_REPO" config commit.gpgsign false
  printf 'base\n' > "$NOIGN_REPO/app.txt"
  git -C "$NOIGN_REPO" add -A
  git -C "$NOIGN_REPO" commit -qm init
  NOIGN_JSON="$(jq -n --arg d "$NOIGN_REPO" \
    '{tool_name: "Agent", tool_use_id: "tu-n1", tool_input: {subagent_type: "pr-review-toolkit:code-reviewer", description: "review", prompt: "review the diff"}, cwd: $d, hook_event_name: "PreToolUse"}')"
  run_hook "$NOIGN_JSON"
  assert_silent "(h6) 1 本目の起動は無音（出力先は未作成）"
  NOIGN_JSON2="$(jq -n --arg d "$NOIGN_REPO" \
    '{tool_name: "Agent", tool_use_id: "tu-n2", tool_input: {subagent_type: "pr-review-toolkit:silent-failure-hunter", description: "review", prompt: "review the diff"}, cwd: $d, hook_event_name: "PreToolUse"}')"
  run_hook "$NOIGN_JSON2"
  assert_silent "(h6) 出力先を gitignore していないリポジトリでも、レーンの記帳では ask にならない"
else
  echo "  ○ skip: gitignore 無しの git fixture を作れません（(h6) は未検査）"
fi

echo "guard-review-in-flight: (h7) 解放は agent_id で対応づける"
# SubagentStop はサブエージェントが 1 回応答を終えるたびに発火する（SendMessage で継続
# されたレビュアーは 1 本で複数回出す）。解放が「同型の最も古い 1 本」だと、多ターンの
# レビュアー 1 本が、まだ走っている別のレビュアーのレーンまで削る。
clear_lanes
run_hook "$(agent_json 'pr-review-toolkit:code-reviewer' Agent tu-a1)"
run_hook "$(agent_json 'pr-review-toolkit:code-reviewer' Agent tu-a2)"
run_hook "$(subagent_start_json 'pr-review-toolkit:code-reviewer' agent-A)"
assert_silent "(h7) SubagentStart は permissionDecision を出さない（対応づけ専用の入口）"
run_hook "$(subagent_start_json 'pr-review-toolkit:code-reviewer' agent-B)"
if [ "$(lane_count)" = "2" ]; then
  ok "(h7) 対応づけはレーンを消さない（本数は変わらない）"
else
  bad "(h7) 対応づけ後のレーン数が 2 でない: [$(lane_count)]"
fi
run_hook "$(subagent_stop_json 'pr-review-toolkit:code-reviewer' agent-ZZ)"
if [ "$(lane_count)" = "2" ]; then
  ok "(h7) 対応づいていない agent_id の終端は、対応づけ済みのレーンを奪わない"
else
  bad "(h7) 見知らぬ agent_id の終端でレーンが減った: [$(lane_count)]"
fi
run_hook "$(subagent_stop_json 'pr-review-toolkit:code-reviewer' agent-A)"
if [ "$(lane_count)" = "1" ]; then
  ok "(h7) agent_id が一致するレーンだけが閉じる"
else
  bad "(h7) agent-A の終端後のレーン数が 1 でない: [$(lane_count)]"
fi
run_hook "$(subagent_stop_json 'pr-review-toolkit:code-reviewer' agent-A)"
if [ "$(lane_count)" = "1" ]; then
  ok "(h7) 同じ agent_id の 2 回目の終端は no-op（多ターンのレビュアーが他人のレーンを削らない）"
else
  bad "(h7) 2 回目の SubagentStop でレーンが減った: [$(lane_count)]"
fi
run_hook "$(edit_json)"
assert_deny "(h7) 残っている agent-B のレーンで Edit は deny のまま"
run_hook "$(subagent_stop_json 'pr-review-toolkit:code-reviewer' agent-B)"
if [ "$(lane_count)" = "0" ]; then
  ok "(h7) 対応づいた全レーンが終端するとレーンが空になる"
else
  bad "(h7) agent-B の終端後のレーン数が 0 でない: [$(lane_count)]"
fi

echo "guard-review-in-flight: (h8) 取得は tool_use_id に対して冪等"
# ハーネスには同じ tool_use_id で PreToolUse をもう一度流す再試行経路がある
# （auto mode の拒否に対して hook が retry: true を返す形）。冪等でないと 1 回の起動で
# 2 本開き、解放イベント 1 回では 1 本しか閉じない。
clear_lanes
run_hook "$(agent_json 'pr-review-toolkit:code-reviewer' Agent tu-dup)"
run_hook "$(agent_json 'pr-review-toolkit:code-reviewer' Agent tu-dup)"
if [ "$(lane_count)" = "1" ]; then
  ok "(h8) 同じ tool_use_id の PreToolUse が 2 回来てもレーンは 1 本"
else
  bad "(h8) 同じ tool_use_id で複数のレーンが開いた: [$(lane_count)]"
fi
run_hook "$(subagent_start_json 'pr-review-toolkit:code-reviewer' agent-dup)"
run_hook "$(subagent_stop_json 'pr-review-toolkit:code-reviewer' agent-dup)"
if [ "$(lane_count)" = "0" ]; then
  ok "(h8) 1 回の終端で閉じ切る（再試行ぶんが凍結として残らない）"
else
  bad "(h8) 再試行ぶんのレーンが残った: [$(lane_count)]"
fi
clear_lanes

echo "guard-review-in-flight: (h9) レーン置き場が symlink なら何も触らない"
# 走査は上限を超えたレーンを削除するので、置き場が外部を指す symlink だとリポジトリ外の
# ファイルを消しうる。symlink・ROOT 外の物理パスでは取得・走査・解放をすべて行わない。
LINK_REPO="$TEST_TMP/linkrepo"
OUTSIDE="$TEST_TMP/outside"
if ff_git_fixture_init "$LINK_REPO" "guard-review-in-flight-link" "test@example.com"; then
  git -C "$LINK_REPO" config commit.gpgsign false
  printf 'base
' > "$LINK_REPO/app.txt"
  git -C "$LINK_REPO" add -A
  git -C "$LINK_REPO" commit -qm init
  mkdir -p "$OUTSIDE/.review-in-flight.d"
  printf 'writer_pid=1
task=subagent-review
head=x
started=x
started_epoch=1
perspectives=pr-review-toolkit:code-reviewer
agent_id=
'     > "$OUTSIDE/.review-in-flight.d/foreign.lane"
  ln -s "$OUTSIDE" "$LINK_REPO/.review-results"
  LINK_EDIT="$(jq -n --arg d "$LINK_REPO"     '{tool_name: "Edit", tool_input: {file_path: "app.txt", old_string: "a", new_string: "b"}, cwd: $d, hook_event_name: "PreToolUse"}')"
  run_hook "$LINK_EDIT"
  assert_silent "(h9) symlink 越しのレーン置き場では deny も警告も出さない（素通し）"
  if [ -f "$OUTSIDE/.review-in-flight.d/foreign.lane" ]; then
    ok "(h9) リポジトリ外の *.lane を削除しない（走査対象にしない）"
  else
    bad "(h9) リポジトリ外の *.lane が削除された"
  fi
  LINK_AGENT="$(jq -n --arg d "$LINK_REPO"     '{tool_name: "Agent", tool_use_id: "tu-link", tool_input: {subagent_type: "pr-review-toolkit:code-reviewer", description: "review", prompt: "review"}, cwd: $d, hook_event_name: "PreToolUse"}')"
  run_hook "$LINK_AGENT"
  LINK_NEW=0
  for f in "$OUTSIDE/.review-in-flight.d"/tu-link.*.lane; do
    [ -f "$f" ] && LINK_NEW=$((LINK_NEW + 1))
  done
  if [ "$LINK_NEW" -eq 0 ]; then
    ok "(h9) symlink 越しの置き場へレーンを書き込まない"
  else
    bad "(h9) symlink 越しの置き場へレーンが書かれた"
  fi
else
  echo "  ○ skip: symlink 検査用の git fixture を作れません（(h9) は未検査）"
fi

echo "guard-review-in-flight: (h10) 同時実行（取得と走査 / 同型の同時終端）"
# 逐次実行だけでは、書込み途中のレーンが走査に消される形も、同型 2 本の同時終端で
# 1 本しか閉じない形も現れない。同期点（バリアファイル）で本当に競合させる。
BARRIER="$TEST_TMP/barrier"
spawn_hook() { # <json>
  (
    while [ ! -f "$BARRIER" ]; do sleep 0.02; done
    printf '%s' "$1" | bash "$TARGET" >/dev/null 2>&1
  ) &
}
# 走査側は**書き手が全員終わるまで回し続ける**。回数で打ち切ると、負荷次第で走査が
# 先に終わり「書込み途中のレーンを消す」退化（最終パスへ直接書く形）が現れない回が出る
# （回数版で実測。3 回中 2 回すり抜けた）。終了合図はファイルで渡す。
CONC_DONE="$TEST_TMP/conc-done"
spawn_scan_loop() {
  (
    while [ ! -f "$BARRIER" ]; do sleep 0.02; done
    k=1
    while [ ! -f "$CONC_DONE" ] && [ "$k" -le 500 ]; do
      printf '%s' "$CONC_EDIT" | bash "$TARGET" >/dev/null 2>&1
      k=$((k + 1))
    done
  ) &
}
spawn_hook_delayed() { # <json>
  (
    while [ ! -f "$BARRIER" ]; do sleep 0.02; done
    sleep 0.1
    printf '%s' "$1" | bash "$TARGET" >/dev/null 2>&1
  ) &
}
clear_lanes
rm -f "$BARRIER" "$CONC_DONE"
CONC_EDIT="$(edit_json)"
WRITER_PIDS=""
i=1
while [ "$i" -le 6 ]; do
  spawn_hook_delayed "$(agent_json 'pr-review-toolkit:code-reviewer' Agent "tu-p$i")"
  WRITER_PIDS="$WRITER_PIDS $!"
  i=$((i + 1))
done
i=1
while [ "$i" -le 3 ]; do
  spawn_scan_loop
  i=$((i + 1))
done
: > "$BARRIER"
for wpid in $WRITER_PIDS; do
  wait "$wpid" || true
done
: > "$CONC_DONE"
wait || true
rm -f "$CONC_DONE"
if [ "$(lane_count)" = "6" ]; then
  ok "(h10) 同時取得 6 本が、並行する走査に消されずに 6 本残る（書込み途中を公開しない）"
else
  bad "(h10) 同時取得後のレーン数が 6 でない: [$(lane_count)]"
fi
BROKEN=0
for f in "$LANE_DIR"/*.lane; do
  [ -f "$f" ] || continue
  # grep -q はパイプ入力を早期終了して書き手へ SIGPIPE を投げる（run-all の再混入ガードが
  # 禁じている形）。値を変数へ取ってから case で照合する。
  LANE_E="$(sed -n 's/^started_epoch=//p' "$f" | head -n 1)"
  case "$LANE_E" in
    '' | *[!0-9]*) BROKEN=$((BROKEN + 1)) ;;
  esac
done
if [ "$BROKEN" -eq 0 ]; then
  ok "(h10) 残ったレーンはすべて started_epoch を持つ（部分書込みが公開されていない）"
else
  bad "(h10) 壊れたレーンが ${BROKEN} 本ある"
fi
CONC_FAIL=0
round=1
while [ "$round" -le 8 ]; do
  clear_lanes
  run_hook "$(agent_json 'pr-review-toolkit:code-reviewer' Agent "tu-s${round}a")"
  run_hook "$(agent_json 'pr-review-toolkit:code-reviewer' Agent "tu-s${round}b")"
  rm -f "$BARRIER"
  spawn_hook "$(subagent_stop_json 'pr-review-toolkit:code-reviewer' "agent-s${round}a")"
  spawn_hook "$(subagent_stop_json 'pr-review-toolkit:code-reviewer' "agent-s${round}b")"
  : > "$BARRIER"
  wait || true
  [ "$(lane_count)" = "0" ] || CONC_FAIL=$((CONC_FAIL + 1))
  round=$((round + 1))
done
if [ "$CONC_FAIL" -eq 0 ]; then
  ok "(h10) 同型 2 本の同時終端で、8 回とも 2 本とも閉じる（選択→削除が排他化されている）"
else
  bad "(h10) 同型の同時終端で閉じ残りが ${CONC_FAIL}/8 回出た（選択→削除が競合している）"
fi
rm -f "$BARRIER"
clear_lanes

echo 'guard-review-in-flight: (h-private) 排他的tmpと非通常laneの拒否'
# shellcheck source=lane-private-cases.sh
if [ ! -s "$SCRIPT_DIR/lane-private-cases.sh" ]; then
  bad '(h-private) 私有tmpの回帰ケースが不在・空'
else
  . "$SCRIPT_DIR/lane-private-cases.sh"
  if declare -F run_lane_private_cases >/dev/null; then
    H_PRIVATE_CHECKS="$((PASS + FAIL))"
    run_lane_private_cases
    [ "$((PASS + FAIL - H_PRIVATE_CHECKS))" -ge 44 ] || bad '(h-private) 回帰case集合が空・欠落している'
  else
    bad '(h-private) 私有tmpの回帰ケースを読み込めない'
  fi
fi

echo "guard-review-in-flight: (h11) 既定の寿命上限の境界"
# 上限を env で上書きした検査だけだと、既定値を別の値へ変異させても緑のままになる。
# ±5 秒は run_hook 1 回ぶんの実行ジッタぶんの余裕（1 秒刻みの epoch を使うため）。
clear_lanes
run_hook "$(agent_json 'pr-review-toolkit:code-reviewer' Agent tu-b1)"
run_hook "$(subagent_start_json 'pr-review-toolkit:code-reviewer' agent-b1)"
age_lanes 14395
run_hook "$(edit_json)"
assert_deny "(h11) 既定上限（14400 秒）の手前は deny のまま"
age_lanes 14405
run_hook "$(edit_json)"
assert_warn_only "(h11) 既定上限を超えたら回収して通す（通知つき）"
if [ "$(lane_count)" = "0" ]; then
  ok "(h11) 上限超過のレーンは回収される"
else
  bad "(h11) 上限超過のレーンが残った: [$(lane_count)]"
fi

echo "guard-review-in-flight: (h12) 対応づいていないレーンは短い上限で回収する"
# PermissionDenied は auto mode の拒否でしか発火しない（手で断った起動には解放イベントが
# 1 つも来ない）。対応づかないレーンを短い上限で回収することがその受け皿。
clear_lanes
run_hook "$(agent_json 'pr-review-toolkit:code-reviewer' Agent tu-p1)"
age_lanes 1795
run_hook "$(edit_json)"
assert_deny "(h12) 未対応づけレーンも既定 1800 秒の手前は deny"
age_lanes 1805
run_hook "$(edit_json)"
assert_warn_only "(h12) 起動が手で拒否されたレーン（対応づかない）は 1800 秒で回収される"
clear_lanes
run_hook "$(agent_json 'pr-review-toolkit:code-reviewer' Agent tu-p2)"
run_hook "$(subagent_start_json 'pr-review-toolkit:code-reviewer' agent-p2)"
age_lanes 1805
run_hook "$(edit_json)"
assert_deny "(h12) 対応づいたレーンは 1800 秒では回収されない（2 つの上限が別物であることの裏取り）"
clear_lanes

echo "guard-review-in-flight: (h13) レビュアー自身の編集は自分のレーンで止めない"
# 名簿の型はハーネス上「全ツール」を持ち、編集系の判定にパス条件が無い。除外が無いと
# レビュアーの一時ファイル書き出しが自分の起動で開いたレーンに deny され、しかも拒否理由が
# レーン置き場の rm を案内する（凍結の抜け道を凍結の対象者へ渡す形）。
clear_lanes
run_hook "$(agent_json 'pr-review-toolkit:code-reviewer' Agent tu-r1)"
run_hook "$(edit_json_as 'pr-review-toolkit:code-reviewer')"
assert_silent "(h13) 名簿の型で動いているレビュアー自身の Edit は deny しない"
run_hook "$(edit_json_as 'general-purpose')"
assert_deny "(h13) 名簿外の呼び出し元（ホスト本体）は従来どおり deny"
clear_lanes

echo "guard-review-in-flight: hooks.json 登録の静的照合"
if jq -e '.hooks.PreToolUse[] | select(.matcher | test("Agent")) | .hooks[]
    | select(.command | contains("guard-review-in-flight.sh"))' "$HOOKS_JSON" >/dev/null 2>&1; then
  ok "hooks.json の PreToolUse に guard-review-in-flight.sh が登録されている"
else
  bad "hooks.json の PreToolUse に guard-review-in-flight.sh が無い"
fi
for m in Edit Write MultiEdit NotebookEdit Bash Agent Task TaskStop; do
  if jq -e --arg m "$m" '.hooks.PreToolUse[] | select(.hooks[]? | .command | contains("guard-review-in-flight.sh")) | select(.matcher | test($m))' "$HOOKS_JSON" >/dev/null 2>&1; then
    ok "matcher が $m を含む"
  else
    bad "matcher に $m が無い"
  fi
done
if grep -q '^#.*review-in-flight' "$TARGET"; then
  ok "guard-review-in-flight.sh のヘッダが走行中ロックに言及する"
else
  bad "guard-review-in-flight.sh のヘッダに走行中ロックの記述が無い"
fi
# レーンを閉じる入口が登録されていないと、取得だけが効いて凍結が寿命まで解けない。
for ev in SubagentStart SubagentStop PermissionDenied; do
  if jq -e --arg ev "$ev" '.hooks[$ev][]?.hooks[]? | select(.command | contains("guard-review-in-flight.sh"))' "$HOOKS_JSON" >/dev/null 2>&1; then
    ok "hooks.json の $ev に guard-review-in-flight.sh が登録されている（レーンの解放経路）"
  else
    bad "hooks.json の $ev に guard-review-in-flight.sh が無い（レーンが閉じられない）"
  fi
done

echo "guard-review-in-flight: (p) ホスト側の打ち切りで素通りさせない（onFailure）と異常終了の正規化（Issue \`#2271\`）"
# Windows の Git Bash ではロック生存下の判定が 6〜25 秒かかり、timeout を超えた回はホストが判定を捨てて
# 呼び出しを通していた。PreToolUse の登録は onFailure: block で打ち切りを止める側へ倒し、timeout は
# Git Bash の実測の最大（24.58 秒）を上回る値にする。onFailure は PreToolUse 以外へ付けない
# （SubagentStop では効かず、レーンの開け閉めの入口を止める理由も無い）。
P_PRE="$(jq -c '[.hooks.PreToolUse[]?.hooks[]? | select(.command | contains("guard-review-in-flight.sh"))]' "$HOOKS_JSON" 2>/dev/null || true)"
if [ "$(printf '%s' "$P_PRE" | jq -r 'length' 2>/dev/null)" = "1" ] \
  && [ "$(printf '%s' "$P_PRE" | jq -r '.[0].onFailure // ""' 2>/dev/null)" = "block" ]; then
  ok "(p) PreToolUse の登録が onFailure: block を持つ（timeout 超過・起動失敗で呼び出しを通さない）"
else
  bad "(p) PreToolUse の登録に onFailure: block が無い（または登録が 1 本でない）: [$P_PRE]"
fi
for ev in PreToolUse SubagentStart SubagentStop PermissionDenied; do
  P_TO="$(jq -r --arg ev "$ev" '[.hooks[$ev][]?.hooks[]? | select(.command | contains("guard-review-in-flight.sh")) | .timeout] | if length == 1 then (.[0] // "") else "" end' "$HOOKS_JSON" 2>/dev/null || true)"
  case "$P_TO" in
    '' | *[!0-9]*) bad "(p) $ev の登録の timeout を数値で読めない: [$P_TO]" ;;
    *) if [ "$P_TO" -ge 30 ]; then ok "(p) $ev の登録の timeout が 30 秒以上（${P_TO}）"; else bad "(p) $ev の登録の timeout が 30 秒未満（${P_TO}）"; fi ;;
  esac
done
for ev in SubagentStart SubagentStop PermissionDenied; do
  if jq -e --arg ev "$ev" '[.hooks[$ev][]?.hooks[]? | select(.command | contains("guard-review-in-flight.sh")) | select(has("onFailure"))] | length == 0' "$HOOKS_JSON" >/dev/null 2>&1; then
    ok "(p) $ev の登録は onFailure を持たない"
  else
    bad "(p) $ev の登録が onFailure を持つ（PreToolUse 以外へ広げない）"
  fi
done
# 異常終了の正規化: onFailure: block の下で 0 以外の終了は「呼び出しを止める」になるので、ガード自身の
# 不具合で全呼び出しを止めないよう、EXIT trap が 0 以外を exit 0 へ寄せる。黙って通さず、判定不能を
# systemMessage で知らせる（permissionDecision は出さない）。stdin を読み切った直後へ `exit <rc>` を
# 差し込んだ写しで測る（差し込みの錨が見つからない回は赤 = 針が当たらない入力を緑へ倒さない）。
P_DIR="$TEST_TMP/p-crash"
mkdir -p "$P_DIR"
for p_rc in 2 3; do
  awk -v rc="$p_rc" '/^# ASDD ゲートはこの drain より後に置く。/ && !done { print "exit " rc " # injected-crash"; done = 1 } { print }' \
    "$TARGET" > "$P_DIR/guard.sh"
  if [ "$(grep -c 'injected-crash' "$P_DIR/guard.sh" 2>/dev/null || true)" != "1" ]; then
    bad "(p) 異常終了を差し込む錨（ASDD ゲートの注記行）が hook に見つからない"
    continue
  fi
  P_RC=0
  P_OUT="$(printf '%s' "$(edit_json)" | bash "$P_DIR/guard.sh" 2>/dev/null)" || P_RC=$?
  P_MSG="$(printf '%s' "$P_OUT" | jq -r '.systemMessage // empty' 2>/dev/null || true)"
  P_DEC="$(printf '%s' "$P_OUT" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null || true)"
  if [ "$P_RC" -eq 0 ] && [ -z "$P_DEC" ]; then
    ok "(p) 判定の途中で exit $p_rc しても hook は exit 0 で通す（onFailure: block で全呼び出しを止めない）"
  else
    bad "(p) 判定の途中の exit $p_rc が hook の終了状態か判定へ漏れる: exit=$P_RC out=[$P_OUT]"
  fi
  case "$P_MSG" in
    *"異常終了しました（rc=${p_rc}）"*'止めずに通します'*) ok "(p) exit $p_rc の回は判定不能を systemMessage で知らせる（黙って通さない）" ;;
    *) bad "(p) exit $p_rc の回に判定不能の告知が無い: out=[$P_OUT]" ;;
  esac
done
rm -rf "$P_DIR"

echo "guard-review-in-flight: orchestrator 側の契約（ロックの書き出しと必ずの削除）"
if grep -q 'write_run_in_flight' "${MA_SOURCES[@]}" && grep -q 'remove_run_in_flight' "${MA_SOURCES[@]}"; then
  ok "multi-agent.sh がロックの書き出しと削除を持つ"
else
  bad "multi-agent.sh に write_run_in_flight / remove_run_in_flight が無い"
fi
# grep -q はパイプ入力を早期終了するので書き手へ SIGPIPE が飛ぶ（run-all の
# 再混入ガードが禁じている形）。抜き出した本文を変数へ入れてから照合する。
EXIT_TRAP_BODY="$(awk '/^output_lock_exit\(\)/,/^}/' "${MA_SOURCES[@]}")"
case "$EXIT_TRAP_BODY" in
  *remove_run_in_flight*) EXIT_TRAP_CALLS_REMOVE=1 ;;
  *) EXIT_TRAP_CALLS_REMOVE=0 ;;
esac
if [ "$EXIT_TRAP_CALLS_REMOVE" -eq 1 ]; then
  ok "削除が EXIT trap（output_lock_exit）から呼ばれる（3 経路すべてを 1 箇所で締める）"
else
  bad "output_lock_exit が remove_run_in_flight を呼んでいない"
fi

echo "guard-review-in-flight: ASDD ゲートの早期終了経路でも stdin を読み切る"
# 任意 Hook を止めるゲート（hooks/asdd-hook-gate.sh）は stdin を消費しない設計なので、
# 前置きが drain より前にあると「読まずに exit 0」する経路ができ、書き手がその場で
# EPIPE / SIGPIPE を受ける。ゲートが停止する 2 経路を fixture で作って固定する。
ASDD_ON="$TEST_TMP/asdd-hooks-on"
ASDD_OFF="$TEST_TMP/asdd-hooks-off"
mkdir -p "$ASDD_ON" "$ASDD_OFF"
ff_asdd_fixture "$ASDD_ON" true
ff_asdd_fixture "$ASDD_OFF" false
ASDD_PAYLOAD="$(ff_asdd_big_payload '{"tool_name":"Bash","tool_input":{"command":"echo ok"},"cwd":"/tmp","hook_event_name":"PreToolUse"}')"
ff_asdd_drain_probe "$TARGET" "$ASDD_PAYLOAD" "$ASDD_ON" PATH=/nonexistent
if [ "$FF_ASDD_DRAIN_RC" -eq 0 ] && [ -z "$FF_ASDD_DRAIN_OUT" ]; then
  ok ".asdd 設定あり + node 不在（ゲートが停止）でも stdin を読み切ってから無出力 exit 0"
else
  bad "ASDD ゲート（node 不在）の drain: exit=$FF_ASDD_DRAIN_RC out=[$FF_ASDD_DRAIN_OUT]（非 0 なら前置きが drain より前にある）"
fi
if command -v node >/dev/null 2>&1; then
  ff_asdd_drain_probe "$TARGET" "$ASDD_PAYLOAD" "$ASDD_OFF"
  if [ "$FF_ASDD_DRAIN_RC" -eq 0 ] && [ -z "$FF_ASDD_DRAIN_OUT" ]; then
    ok "features.hooks=false（ゲートが無効と判定）でも stdin を読み切ってから無出力 exit 0"
  else
    bad "ASDD ゲート（feature 無効）の drain: exit=$FF_ASDD_DRAIN_RC out=[$FF_ASDD_DRAIN_OUT]（非 0 なら前置きが drain より前にある）"
  fi
else
  echo "  ○ skip: node が無いため features.hooks=false 経路は未検査（guard-review-in-flight の ASDD ゲート無効判定）"
fi

# --- (p-precheck) 先行段出力先 .review-results-precheck/.review-in-flight のロック・免除・symlink 検査 ---
precheck_write_json() { # <file_path>
  jq -n --arg f "$1" --arg d "$REPO" \
    '{tool_name:"Write",tool_input:{file_path:$f,content:"x"},cwd:$d,hook_event_name:"PreToolUse"}'
}
PRECHECK_DIR="$REPO/.review-results-precheck"
PRECHECK_LOCK="$PRECHECK_DIR/.review-in-flight"
rm -rf "$PRECHECK_DIR"
clear_lock
clear_lanes
mkdir -p "$PRECHECK_DIR"
printf 'pid=%s\nhead=abcdef123456\nstarted=2026-11-29T00:00:00Z\nstarted_epoch=%s\ntask=review\nperspectives=code-review\n' \
  "$LIVE_PID" "$(date -u +%s)" > "$PRECHECK_LOCK"
run_hook "$(edit_json)"
if [ "$DECISION" = "deny" ]; then
  ok "(p-precheck) .review-results-precheck/.review-in-flight の生存ロックで Edit を deny する"
else
  bad "(p-precheck) precheck ロック生存中なのに Edit が通過した: decision=[$DECISION]"
fi
case "$REASON" in
  *"rm -- '${PRECHECK_LOCK}'"*) ok "(p-precheck) deny 理由の復旧手順が precheck ロックの実パスを名指しする" ;;
  *) bad "(p-precheck) deny 理由に precheck ロックの実パスが無い: [$REASON]" ;;
esac
run_hook "$(precheck_write_json "$REPO/README.md")"
[ "$DECISION" = "deny" ] && ok "(p-precheck) precheck ロック生存中はツリー内への Write を deny する" \
  || bad "(p-precheck) precheck ロック生存中に Write が通過した: decision=[$DECISION]"
run_hook "$(bash_json "echo x > README.md")"
[ "$DECISION" = "deny" ] && ok "(p-precheck) precheck ロック生存中はツリー内への Bash 書き込みを deny する" \
  || bad "(p-precheck) precheck ロック生存中に Bash 書き込みが通過した: decision=[$DECISION]"
run_hook "$(precheck_write_json "$PRECHECK_DIR/precheck-out.md")"
assert_silent "(p-precheck) precheck ロック生存中でも .review-results-precheck/ 配下への Write は無音で通す"
run_hook "$(bash_json "echo ok > '$PRECHECK_DIR/precheck-out.md'")"
assert_silent "(p-precheck) precheck ロック生存中でも .review-results-precheck/ 配下への Bash 書き込みは無音で通す"
run_hook "$(precheck_write_json "$TEST_TMP/precheck-outside.txt")"
assert_silent "(p-precheck) precheck ロック生存中でも作業ツリー外への Write は無音で通す"
ln -s "$REPO/README.md" "$PRECHECK_DIR/escape-link.md"
run_hook "$(precheck_write_json "$PRECHECK_DIR/escape-link.md")"
[ "$DECISION" = "deny" ] && ok "(p-precheck) .review-results-precheck/ 配下の symlink 経由でツリー内を指す Write は deny する" \
  || bad "(p-precheck) .review-results-precheck/ 配下の symlink 脱出が通過した: decision=[$DECISION]"
rm -f "$PRECHECK_DIR/escape-link.md"
# stale な既定ロック + live な precheck ロック、および逆順でも active 側が優先され stale 補足が付く
write_lock 999999
run_hook "$(edit_json)"
case "${DECISION}:${REASON}" in
  deny:*'古いロックが残っています'*"rm -- '${PRECHECK_LOCK}'"*)
    ok "(p-precheck) stale 既定ロック + live precheck ロック時は precheck 側で deny し stale 補足も出す" ;;
  *)
    bad "(p-precheck) stale 既定 + live precheck の判定が違う: decision=[$DECISION] reason=[$REASON]" ;;
esac
# stale な precheck ロックは警告のみで通す（既定ロック無し）
clear_lock
printf 'pid=999999\nhead=abcdef123456\nstarted=2026-11-29T00:00:00Z\nstarted_epoch=%s\ntask=review\nperspectives=code-review\n' \
  "$(date -u +%s)" > "$PRECHECK_LOCK"
run_hook "$(edit_json)"
case "${DECISION}:${OUT}" in
  :*".review-results-precheck/.review-in-flight"*)
    ok "(p-precheck) 死んだ PID の precheck ロックは deny せず警告で実パスを名指しして通す" ;;
  *)
    bad "(p-precheck) stale precheck ロックの扱いが違う: decision=[$DECISION] out=[$OUT]" ;;
esac
# 逆順: live 既定ロック + stale precheck ロックでも既定側で deny し、かつ未 ignore の precheck への書き込みは deny
write_lock "$LIVE_PID"
run_hook "$(edit_json)"
case "${DECISION}:${REASON}" in
  deny:*'古いロックが残っています'*"rm -- '${LOCK}'"*)
    ok "(p-precheck) live 既定ロック + stale precheck ロック時は既定側で deny し stale 補足も出す" ;;
  *)
    bad "(p-precheck) live 既定 + stale precheck の判定が違う: decision=[$DECISION] reason=[$REASON]" ;;
esac
rm -f "$PRECHECK_LOCK"
run_hook "$(precheck_write_json "$PRECHECK_DIR/precheck-out.md")"
[ "$DECISION" = "deny" ] && ok "(p-precheck) 既定ロックのみ生存中（未 ignore の precheck 出力先）は .review-results-precheck/ への Write を deny する" \
  || bad "(p-precheck) 既定ロックのみ生存中に未 ignore の precheck への Write が通過した: decision=[$DECISION]"
run_hook "$(bash_json "echo ok > '$PRECHECK_DIR/precheck-out.md'")"
[ "$DECISION" = "deny" ] && ok "(p-precheck) 既定ロックのみ生存中は未 ignore の .review-results-precheck/ への Bash 書き込みも deny する" \
  || bad "(p-precheck) 既定ロックのみ生存中に未 ignore の precheck への Bash 書き込みが通過した: decision=[$DECISION]"
clear_lock
# precheck 側のみに生存レーンがある場合、Edit を deny し復旧手順が precheck のレーン置き場を名指しする
PRECHECK_LANE_DIR_T="$PRECHECK_DIR/.review-in-flight.d"
chmod 700 "$PRECHECK_DIR"
(umask 077; mkdir -p "$PRECHECK_LANE_DIR_T")
printf 'writer_pid=%s\ntask=subagent-review\nstarted_epoch=%s\nperspectives=pr-review-toolkit:code-reviewer\nagent_id=precheck-agent-1\ntree=%s\n' \
  "$LIVE_PID" "$(date -u +%s)" "$REPO" > "$PRECHECK_LANE_DIR_T/precheck-1.$(date -u +%s).1.lane"
run_hook "$(edit_json)"
case "${DECISION}:${REASON}" in
  deny:*"rm -rf -- '${PRECHECK_LANE_DIR_T}'"*)
    ok "(p-precheck) precheck レーンのみ生存時は Edit を deny し復旧手順が precheck レーン置き場を名指しする" ;;
  *)
    bad "(p-precheck) precheck レーン deny の復旧手順が違う: decision=[$DECISION] reason=[$REASON]" ;;
esac
# どちらの出力先にもロック・レーンが無ければ従来どおり無音で通す
rm -rf "$PRECHECK_DIR"
run_hook "$(edit_json)"
assert_silent "(p-precheck) どちらの出力先にもロックが無ければ無音で通す"
# .review-results-precheck 自体が外部への symlink ならロックとして読まない
PRECHECK_EXT="$TEST_TMP/precheck-ext"
mkdir -p "$PRECHECK_EXT"
printf 'pid=%s\nhead=abcdef123456\nstarted=2026-11-29T00:00:00Z\nstarted_epoch=%s\ntask=review\nperspectives=code-review\n' \
  "$LIVE_PID" "$(date -u +%s)" > "$PRECHECK_EXT/.review-in-flight"
ln -s "$PRECHECK_EXT" "$PRECHECK_DIR"
run_hook "$(edit_json)"
assert_silent "(p-precheck) .review-results-precheck が symlink のときはロックを読まず無音で通す"
rm -rf "$PRECHECK_DIR" "$PRECHECK_EXT"

# suite-cases-end: lock-and-lanes.sh
