# shellcheck shell=bash
# pipefail-inherited: verify.sh が set -euo pipefail の下で source する
# shellcheck disable=SC2034,SC2154

echo "guard-review-in-flight: (k2501) 引用をまたぐパス・trap/eval・同じコマンドのスクリプト・TaskStop"
write_lock "$LIVE_PID"
K_SCRATCH="$TEST_OUT/scratch2501"
mkdir -p "$K_SCRATCH"
k_silent 'D="$(mktemp -d -t x.XXXXXX)"; rm -rf "$D"/*' "mktemp の直後に /* を足してもツリー外"
k_deny 'D="./draft"; rm -rf "$D"/*' "ツリー内の変数に /* を足した rm は止まる"
k_silent "D=\"$K_SCRATCH\"; rm -f \"\$D\"/out/*" "絶対パスの変数に /out/* を足してもツリー外"
k_silent 'D="$(mktemp -d -t x.XXXXXX)"; trap '"'"'rm -rf "$D"'"'"' EXIT' "trap の rm がツリー外なら通す"
k_deny 'D="./draft"; trap '"'"'rm -rf "$D"'"'"' EXIT' "trap の rm がツリー内なら止まる"
printf '%s\n' 'D="./draft"' "trap 'rm -rf \"\$D\"' EXIT" > "$TEST_OUT/trap-in.sh"
k_deny "bash $TEST_OUT/trap-in.sh" "ファイル内のツリー内 trap は止まる"
printf '%s\n' 'D="$(mktemp -d -t x.XXXXXX)"' "trap 'rm -rf \"\$D\"' EXIT" > "$TEST_OUT/trap-out.sh"
k_silent "bash $TEST_OUT/trap-out.sh" "ファイル内のツリー外 trap は通す"
k_silent 'D="$(mktemp -d -t x.XXXXXX)"; eval "rm -rf \"$D\""' "eval のツリー外 rm は通す"
k_deny 'eval "rm -rf ./draft"' "eval のツリー内 rm は止まる"
k_silent 'bash -c '"'"'D="$(mktemp -d -t x.XXXXXX)"; rm -rf "$D"/*'"'"'' "bash -c の変数パスはツリー外"
K_MAKE="$(cat <<END
S="$K_SCRATCH"
cat > "\$S/integ.sh" <<'EOS'
echo hi
EOS
bash "\$S/integ.sh"
END
)"
k_silent "$K_MAKE" "同じコマンドで作った読み取り専用スクリプトは通す"
K_MAKE_W="$(cat <<END
S="$K_SCRATCH"
cat > "\$S/integ.sh" <<'EOS'
echo x > README.md
EOS
bash "\$S/integ.sh"
END
)"
k_deny "$K_MAKE_W" "同じコマンドで作ったスクリプトのツリー内書き込みは止まる"
K_PY_REPLACE="$(cat <<'PY'
python3 - <<'EOS'
s = "abc".replace("a", "b")
print(s)
EOS
PY
)"
k_silent "$K_PY_REPLACE" "str.replace だけの python は通す"
K_PY_OPEN="$(cat <<'PY'
python3 - <<'EOS'
open("README.md", "w").write("x")
EOS
PY
)"
k_deny "$K_PY_OPEN" "open のリテラル書き込みは止まる"
K_PY_VAR_OUT="$(cat <<'PY'
python3 - <<'EOS'
p = "/tmp/ff-ws-outside"
open(p, "w").write("x")
EOS
PY
)"
k_silent "$K_PY_VAR_OUT" "代入したツリー外パスへの open は通す"
K_PY_VAR_IN="$(cat <<'PY'
python3 - <<'EOS'
p = "README.md"
open(p, "w").write("x")
EOS
PY
)"
k_deny "$K_PY_VAR_IN" "代入したツリー内パスへの open は止まる"
K_PY_LATER="$(cat <<'PY'
python3 - <<'EOS'
p = "README.md"
open(p, "w").write("x")
p = "/tmp/review-outside"
EOS
PY
)"
k_deny "$K_PY_LATER" "書き込みより後の代入では先の open を通さない"
K_PY_EARLIER="$(cat <<'PY'
python3 - <<'EOS'
p = "/tmp/ff-ws-outside"
open(p, "w").write("x")
p = "README.md"
EOS
PY
)"
k_silent "$K_PY_EARLIER" "先に代入したツリー外パスは、後の代入があっても通す"
K_PY_BOTH="$(cat <<'PY'
python3 - <<'EOS'
p = "/tmp/ff-ws-outside"
open(p, "w").write("x")
p = "README.md"
open(p, "w").write("y")
EOS
PY
)"
k_deny "$K_PY_BOTH" "後の代入を使った二度目の open は止まる"
K_PY_EXPR="$(cat <<'PY'
python3 - <<'EOS'
p = "/tmp/ff-ws-outside"
p = "README" + ".md"
open(p, "w").write("x")
EOS
PY
)"
k_deny "$K_PY_EXPR" "追跡できない再代入の後は古いパスを使わない"
K_PY_EXPR_OUT="$(cat <<'PY'
python3 - <<'EOS'
p = "README.md"
p = "a" + "b"
p = "/tmp/ff-ws-outside"
open(p, "w").write("x")
EOS
PY
)"
k_silent "$K_PY_EXPR_OUT" "再代入の後の単純なツリー外パスは通す"
K_PY_PLUS="$(cat <<'PY'
python3 - <<'EOS'
p = "/tmp/ff-ws-outside"
p += "x"
open(p, "w").write("x")
EOS
PY
)"
k_deny "$K_PY_PLUS" "+= の後は古いパスを使わない"
K_PY_EQ="$(cat <<'PY'
python3 - <<'EOS'
p = "/tmp/ff-ws-outside"
p == "README.md"
open(p, "w").write("x")
EOS
PY
)"
k_silent "$K_PY_EQ" "比較は代入としてパスを捨てない"
K_PY_ARGV="$(cat <<'PY'
python3 - <<'EOS'
p = "/tmp/ff-ws-outside"
p = sys.argv[1]
open(p, "w").write("x")
EOS
PY
)"
k_deny "$K_PY_ARGV" "リテラルでない再代入の後は古いパスを使わない"
K_PY_FOR="$(cat <<'PY'
python3 - <<'EOS'
p = "/tmp/ff-ws-outside"
for p in Path(".").glob("*.md"):
    open(p, "w").write("x")
EOS
PY
)"
k_deny "$K_PY_FOR" "for で束縛し直した名前は古いパスを使わない"
K_PY_WITH="$(cat <<'PY'
python3 - <<'EOS'
p = "/tmp/ff-ws-outside"
with open("README.md") as p:
    pass
open(p, "w").write("x")
EOS
PY
)"
k_deny "$K_PY_WITH" "with で束縛し直した名前は古いパスを使わない"
K_PY_PATH_SRC="$(cat <<'PY'
python3 - <<'EOS'
from pathlib import Path
Path("README.md").replace("/tmp/ff-ws-outside")
EOS
PY
)"
k_deny "$K_PY_PATH_SRC" "Path リテラルの replace は移動元がツリー内なら止まる"
K_PY_PATH_DST="$(cat <<'PY'
python3 - <<'EOS'
from pathlib import Path
Path("/tmp/ff-ws-outside").replace("README.md")
EOS
PY
)"
k_deny "$K_PY_PATH_DST" "Path リテラルの replace は移動先がツリー内なら止まる"
K_PY_PATH_OUT="$(cat <<'PY'
python3 - <<'EOS'
from pathlib import Path
Path("/tmp/ff-ws-outside").replace("/tmp/ff-ws-outside2")
EOS
PY
)"
k_silent "$K_PY_PATH_OUT" "Path リテラルの replace は両方ツリー外なら通す"
k_deny 'CMD="rm -f README.md"; eval "$CMD"' "変数に入れた eval のツリー内 rm は止まる"
k_silent 'CMD="rm -rf /tmp/ff-ws-outside-eval"; eval "$CMD"' "変数に入れた eval のツリー外 rm は通す"
k_deny 'eval "$UNSET_REVIEW_VAR"' "展開できない eval は止まる"
k_deny 'C="rm -f README.md"; trap "$C" EXIT' "変数に入れた trap のツリー内 rm は止まる"
k_silent 'C="rm -rf /tmp/ff-ws-outside-trap"; trap "$C" EXIT' "変数に入れた trap のツリー外 rm は通す"
k_deny 'trap "$UNSET_REVIEW_VAR" EXIT' "展開できない trap は止まる"
K_PRINTF="$(cat <<END
printf 'rm -f README.md\n' > "$K_SCRATCH/not-created.sh" <<'EOS'
echo hi
EOS
bash "$K_SCRATCH/not-created.sh"
END
)"
k_deny "$K_PRINTF" "printf は heredoc をスクリプト本文にしない"
K_CAT_ARG="$(cat <<END
cat "$K_SCRATCH/missing-src" > "$K_SCRATCH/via-cat-arg.sh" <<'EOS'
echo hi
EOS
bash "$K_SCRATCH/via-cat-arg.sh"
END
)"
k_deny "$K_CAT_ARG" "ファイル引数のある cat は heredoc をスクリプト本文にしない"
K_STDIN_AFTER="$(cat <<END
cat > "$K_SCRATCH/overridden.sh" <<'EOS' < <(printf '%s\n' 'rm -f README.md')
echo hi
EOS
bash "$K_SCRATCH/overridden.sh"
END
)"
k_deny "$K_STDIN_AFTER" "heredoc より後ろの stdin は本文にしない"
K_STDIN_BEFORE="$(cat <<END
cat < /dev/null > "$K_SCRATCH/stdin-before.sh" <<'EOS'
echo hi
EOS
bash "$K_SCRATCH/stdin-before.sh"
END
)"
k_silent "$K_STDIN_BEFORE" "heredoc より前の stdin は本文を置き換えない"
K_LEX="$(cat <<'PY'
bash <<'EOS'
X="$(grep '^KEY=' file | cut -d= -f2- | tr -d '"\r ')"
printf '%s\n' "$X"
EOS
PY
)"
k_silent "$K_LEX" "二重引用符の中のコマンド置換は字句解析を壊さない"
k_deny 'bash -c "echo unterminated' "閉じない引用符は止める"
printf 'echo hi\n' > "$TEST_OUT/ro-root.sh"
run_hook "$(bash_json_at 'bash "$FF_DEV_TOOLKIT_ROOT/ro-root.sh"' "$REPO")" "FF_DEV_TOOLKIT_ROOT=$TEST_OUT"
assert_silent "(k2501) プラグインルートの読み取り専用スクリプトは通す"
printf 'echo x > README.md\n' > "$TEST_OUT/wr-root.sh"
run_hook "$(bash_json_at 'bash "$FF_DEV_TOOLKIT_ROOT/wr-root.sh"' "$REPO")" "FF_DEV_TOOLKIT_ROOT=$TEST_OUT"
assert_deny "(k2501) プラグインルートのスクリプトでもツリー内書き込みは止まる"
k_deny "bash $TEST_OUT/missing-integ.sh" "まだ無いスクリプトは止まる"
case "$REASON" in
  *'ファイルは Write ツールで作り'*) ok "(k2501) 判定不能の案内が Write ツールでの作成を先に出す" ;;
  *) bad "(k2501) 判定不能の案内が違う: [$REASON]" ;;
esac
k_deny "$TEST_OUT/missing-integ.sh" "まだ無いスクリプトの直接実行は止まる"
case "$REASON" in
  *'ファイルは Write ツールで作り'*) ok "(k2501) 直接実行でも先にファイルを作るよう案内する" ;;
  *) bad "(k2501) 直接実行の案内が違う: [$REASON]" ;;
esac
# shellcheck disable=SC1091
. "$PLUGIN_ROOT/tests/lib/review-round-counter.sh"
if rr_bash_is_launch 'kill $(pgrep -f "multi-agent.sh --task review")'; then
  bad "(k2501) kill の文字列をレビュー起動と数えた"
else
  ok "(k2501) コマンド位置に無い multi-agent.sh はレビュー起動ではない"
fi
clear_lock
clear_lanes
taskstop_json() { jq -n --arg d "$REPO" --arg id "$1" \
  '{tool_name: "TaskStop", tool_input: {task_id: $id}, cwd: $d, hook_event_name: "PreToolUse"}'; }
run_hook "$(agent_json 'pr-review-toolkit:code-reviewer' Agent tu-stop-1)"
run_hook "$(subagent_start_json 'pr-review-toolkit:code-reviewer' agent-stop-1)"
run_hook "$(agent_json 'pr-review-toolkit:code-reviewer' Agent tu-stop-2)"
run_hook "$(subagent_start_json 'pr-review-toolkit:code-reviewer' agent-stop-2)"
run_hook "$(taskstop_json 'agent-stop-1')"
run_hook "$(edit_json)"
assert_deny "(k2501) 片方の TaskStop ではもう一方のレーンが残る"
run_hook "$(taskstop_json 'no-such-agent')"
assert_silent "(k2501) 一致しない TaskStop 自体は deny しない"
run_hook "$(edit_json)"
assert_deny "(k2501) 一致しない TaskStop のあともレーンは残る"
case "$REASON" in
  *'TaskStop'*) ok "(k2501) 残ったレーンの deny 文が TaskStop の一致条件を説明する" ;;
  *) bad "(k2501) deny 文に TaskStop が無い: [$REASON]" ;;
esac
run_hook "$(taskstop_json 'agent-stop-2')"
run_hook "$(edit_json)"
assert_silent "(k2501) 残りのレーンも agent_id の TaskStop で閉じる"
clear_lanes
run_hook "$(agent_json 'pr-review-toolkit:code-reviewer' Agent tu-stop-key)"
run_hook "$(taskstop_json 'tu-stop-key')"
run_hook "$(edit_json)"
assert_silent "(k2501) tool_use_id が一致する TaskStop で未対応づけレーンが閉じる"
clear_lanes

# Windows では後段（(m) の壊れた symlink の作成）で suite が中断するため、ここへ置く。
# ---- Windows（Git Bash）: ドライブ付きのパス表記（Issue `#2018`）----
# Windows の Claude Code は file_path / cwd を `C:\repo\x.md` の形で渡す。修正前の hook は
# これを相対パスと読んで CWD の後ろへ繋ぎ、ツリー外や出力先への Write まで deny していた
# （2026-10-04 に Windows 実機で測定）。ドライブ付きのパスは Linux / macOS には存在しないので、
# この区間は Git Bash でだけ走る。
echo "guard-review-in-flight: Windows のドライブ付きパス表記"
# shellcheck source=../../scripts/lib/wsl-notice.sh
. "$PLUGIN_ROOT/scripts/lib/wsl-notice.sh"
if ff_host_is_msys "${OSTYPE:-}"; then
    clear_lanes
    write_lock "$LIVE_PID"
    mkdir -p "$OUTSIDE"
    WIN_REPO="$(cygpath -w "$REPO")"
    WIN_OUTSIDE="$(cygpath -w "$OUTSIDE")"
    win_write_json() { jq -n --arg p "$1" --arg d "$WIN_REPO" \
      '{tool_name: "Write", tool_input: {file_path: $p, content: "x"}, cwd: $d, hook_event_name: "PreToolUse"}'; }
    run_hook "$(win_write_json "${WIN_REPO}\\.review-results\\note.md")"
    assert_silent "(w1) C:\\…\\.review-results\\ への Write は通す（出力先の免除が効く）"
    run_hook "$(win_write_json "${WIN_OUTSIDE}\\draft.md")"
    assert_silent "(w2) ツリー外（C:\\…）への Write は通す"
    run_hook "$(win_write_json "${WIN_REPO}\\src\\app.txt")"
    assert_deny "(w3) ツリー内（C:\\…\\src\\app.txt）への Write は deny のまま"
    # (w4) 引用符なしの `C:\x` は bash がバックスラッシュを落として `C:x`（cwd からの相対）として
    # 実行する。ツリー外の絶対パスと読むと凍結をすり抜ける（レビューで実測された後退）
    win_bash_json() { jq -n --arg c "$1" --arg d "$WIN_REPO" \
      '{tool_name: "Bash", tool_input: {command: $c}, cwd: $d, hook_event_name: "PreToolUse"}'; }
    run_hook "$(win_bash_json "printf x > ${WIN_OUTSIDE}\\a.txt")"
    assert_deny "(w4) 引用符なしの C:\\… へのリダイレクトは deny（bash は C:… の相対パスへ書く）"
    run_hook "$(win_bash_json "cd ${WIN_OUTSIDE}; printf x > notes.md")"
    assert_deny "(w4) 引用符なしの cd C:\\… の後の書き込みは deny（cd は失敗し、書き込みはツリー内で起きる）"
    run_hook "$(win_bash_json "printf x > '${WIN_OUTSIDE}\\b.txt'")"
    assert_silent "(w4) 引用符付きの 'C:\\…' はツリー外の絶対パスとして通す"
    # (w5) NTFS は大文字小文字を区別しない。綴りの大小だけが違うツリー内のパスをツリー外と読まない
    WIN_REPO_LC="$(printf '%s' "$WIN_REPO" | tr '[:upper:]' '[:lower:]')"
    run_hook "$(win_write_json "${WIN_REPO_LC}\\src\\app.txt")"
    assert_deny "(w5) 大文字小文字だけが違うツリー内のパスへの Write も deny"
    clear_lock
else
    # 理由文はリリースの gate 段の許容表（OS 限定）と同じ文言にそろえる。変えると Linux / macOS のリリースが止まる
    echo "  ○ skip: (w1)〜(w5) はドライブ付きのパスを扱う、Windows の Git Bash でだけ成立する検査のため未実行"
fi

# (w6) 出力先の免除の早抜けは、`..` / `.` を含む未正規化のパスに使わない（どの OS でも）。
# `.review-results/../src/app.txt` はツリー内の tracked ファイルで、早抜けすると凍結をすり抜ける
clear_lanes
write_lock "$LIVE_PID"
run_hook "$(jq -n --arg p "$REPO/.review-results/../src/app.txt" --arg d "$REPO" \
  '{tool_name: "Write", tool_input: {file_path: $p, content: "x"}, cwd: $d, hook_event_name: "PreToolUse"}')"
assert_deny "(w6) .review-results/../ を経由するツリー内のパスへの Write は deny"
clear_lock

echo "guard-review-in-flight: (m) 指紋に映らない書き込み先は止めない（Issue \`#1756\`）"
# 走行中に止める根拠は「レビュー対象の指紋が動くこと」。指紋（adapter-common.sh の
# capture_repo_snapshot）は status / diff HEAD / diff --cached / ls-files --exclude-standard の
# 4 つで、**ignored とツリー外はそのどれにも現れない**。ツール経路ではなく書き込み先で
# 判定する面を、編集系ツールと Bash の両方で固定する。
write_json() { # <file_path> [cwd]
  jq -n --arg f "$1" --arg d "${2:-$REPO}" \
    '{tool_name: "Write", tool_input: {file_path: $f, content: "x"}, cwd: $d, hook_event_name: "PreToolUse"}'
}
m_silent() { # <json> <label>
  run_hook "$1"
  assert_silent "(m) $2"
}
m_deny() { # <json> <label>
  run_hook "$1"
  assert_deny "(m) $2"
}
clear_lanes
clear_lock
write_lock "$LIVE_PID"

# --- 編集系ツール（報告された過剰 deny の本体）---
m_silent "$(write_json "$REPO/build/note.md")" "Write: gitignore 済みのツリー内パスは止めない"
m_silent "$(write_json "build/note.md")" "Write: 相対パスの gitignore 済みも止めない（cwd 基準で解決する）"
m_silent "$(write_json "$TEST_OUT/note.md")" "Write: 作業ツリーの外（scratchpad 相当）は止めない"
m_deny "$(write_json "$REPO/src/app.txt")" "対: tracked なファイルへの Write は従来どおり止まる"
m_deny "$(write_json "$REPO/src/new.txt")" "対: ignored でない未作成パスへの Write も止まる（指紋の untracked 出現に映る）"
# `.git/` は check-ignore が「ignored ではない」と答える（rc=1）。HEAD / ブランチは指紋の
# 一部なので、ここが免除側へ倒れると指紋そのものを書き換えられる。
m_deny "$(write_json "$REPO/.git/HEAD")" "対: .git 配下は ignored ではないので止まる（指紋の HEAD / ブランチを守る）"
# ignore パターンに当たっても **tracked** なら指紋に出る（status / diff HEAD が見る）。
# `git check-ignore` は既定で index を見るのでここは rc 1 になる。判定へ `--no-index` を
# 足すと純粋なパターン照合へ倒れ、この行が緑のまま fail-open になる。
m_deny "$(write_json "$REPO/cache/keep.txt")" "対: ignore パターンに当たる tracked ファイルは止まる（check-ignore が index を見ることに依存）"
# 編集系ツールの他の名前でも同じ面を通ること（免除が Write 限定にならない）
run_hook "$(jq -n --arg f "$REPO/build/note.md" --arg d "$REPO" \
  '{tool_name: "MultiEdit", tool_input: {file_path: $f, edits: []}, cwd: $d, hook_event_name: "PreToolUse"}')"
assert_silent "(m) MultiEdit でも同じ判定面を通る"
# **`NotebookEdit` は `file_path` を持たない** — パラメータは `notebook_path`（ツール
# schema）。`file_path` を組み立てた payload はハーネスが出さない形で、hook のどの分岐にも
# 当たらないまま緑になる（針が当たらない入力）。実在する形で測る。
notebook_json() { # <notebook_path>
  jq -n --arg f "$1" --arg d "$REPO" \
    '{tool_name: "NotebookEdit", tool_input: {notebook_path: $f, new_source: "x"}, cwd: $d, hook_event_name: "PreToolUse"}'
}
run_hook "$(notebook_json "$REPO/build/nb.ipynb")"
assert_silent "(m) NotebookEdit（notebook_path）でも同じ判定面を通る"
run_hook "$(notebook_json "$REPO/src/app.txt")"
assert_deny "(m) 対: NotebookEdit の notebook_path がツリー内なら止まる（空の file_path で素通ししていない）"
run_hook "$(notebook_json "$REPO/.review-results/claude-code/out.ipynb")"
assert_silent "(m) NotebookEdit も出力先へは書ける（委譲レビューの自己デッドロック回避）"

# --- 末端 symlink: 免除はリンク名ではなくリンク先で決まる ---
# ignored な名前の symlink が tracked を指すと、書き込みは tracked へ届いて指紋が動く
# （実測: ignored な symlink 経由の追記で `git diff HEAD` に tracked が出た）。
ln -sf "$REPO/src/app.txt" "$REPO/build/escape.txt"
printf 'plain\n' > "$REPO/build/plain.txt"
ln -sf "$REPO/build/plain.txt" "$REPO/build/toignored.txt"
ln -sf "$REPO/nowhere/missing.txt" "$REPO/build/broken.txt"
ln -sf "$REPO/src/app.txt" "$TEST_OUT/outside-escape.txt"
m_deny "$(write_json "$REPO/build/escape.txt")" "symlink: ignored な名前でもリンク先が tracked なら止まる"
m_silent "$(write_json "$REPO/build/toignored.txt")" "symlink: リンク先も ignored なら止めない"
m_deny "$(write_json "$REPO/build/broken.txt")" "symlink: 解決できない（壊れた）リンクは止まる"
m_deny "$(write_json "$TEST_OUT/outside-escape.txt")" "symlink: ツリー外の名前でもリンク先が tracked なら止まる"
k_deny "tee $REPO/build/escape.txt" "symlink: Bash 経路でも ignored な名前のリンク先で判定する"

# --- Bash 経路（2026-09-18 の実測形: gh の出力を ignored なパスへ受ける）---
k_silent "gh pr view 3019 --json body --jq .body > build/body.md" "gh の出力を gitignore 済みパスへリダイレクトできる"
k_silent "tee build/body.md" "tee で gitignore 済みパスへ書ける"
k_deny "tee src/app.txt" "対: ignored でないツリー内への tee は従来どおり止まる"

# --- 緩めていない側（判定不能は deny のまま）---
m_deny "$(write_json "")" "判定不能: file_path が空の編集系ツールは従来どおり止まる"
k_deny 'echo x > "$UNSET_VAR_FF_1756/note.md"' "判定不能: 変数展開の書き込み先は ignored かどうか以前に止まる"
k_deny 'echo x > "$(printf build)/note.md"' "判定不能: コマンド置換の書き込み先は止まる（ignored へ解決しうる形でも）"
case "$REASON" in
  *'コマンド置換'*) ok "(k2501) コマンド置換の拒否理由が変数展開に潰れない" ;;
  *) bad "(k2501) コマンド置換の拒否理由が違う: [$REASON]" ;;
esac

# --- ignored 判定そのものが失敗する回は deny 側（fail-closed の実測）---
# 差し替え口 FF_WRITE_SCAN_GIT で `git check-ignore` を起動不能にする。rc 0 以外をすべて
# 「ignored ではない」へ倒しているので、判定できない回は緩まない。
run_hook "$(write_json "$REPO/build/note.md")" 'FF_WRITE_SCAN_GIT=/nonexistent/git'
assert_deny "(m) check-ignore を起動できない回は ignored と読まずに deny（判定不能を許可側へ倒さない）"
run_hook "$(bash_json_at "tee build/body.md" "$REPO")" 'FF_WRITE_SCAN_GIT=/nonexistent/git'
assert_deny "(m) Bash 経路でも check-ignore 不能なら deny"
run_hook "$(write_json "$TEST_OUT/note.md")" 'FF_WRITE_SCAN_GIT=/nonexistent/git'
assert_silent "(m) check-ignore 不能でも、ツリー外の判定はそれ以前に決まるので影響を受けない"

# --- 走査ライブラリを読めない編集系ツールは deny（Bash 経路と同じ fail-closed）---
M_OUT="$(printf '%s' "$(write_json "$REPO/build/note.md")" | bash "$K_COPY2/hooks/guard-review-in-flight.sh" 2>/dev/null)"
case "$(printf '%s' "$M_OUT" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' 2>/dev/null)" in
  *'走査ライブラリ'*) ok "(m) 走査ライブラリが無いと ignored なパスへの Write も判定不能として deny（理由にライブラリの不在を出す）" ;;
  *) bad "(m) 走査ライブラリ不在で素通し / 理由が違う: out=[$M_OUT]" ;;
esac

# --- ロック無しでは (m) の deny 例も全件無音（fail-open 経路を変えない）---
clear_lock
run_hook "$(write_json "$REPO/src/app.txt")"
assert_silent "(m) ロック無しでは tracked への Write も無音"
run_hook "$(write_json "$REPO/build/note.md")" 'FF_WRITE_SCAN_GIT=/nonexistent/git'
assert_silent "(m) ロック無しでは check-ignore 不能でも無音"
rm -rf "$REPO/build/note.md" "$REPO/build/nb.ipynb"

# ---------------------------------------------------------------------------
# suite-cases-end: bash-and-edit-boundaries.sh
