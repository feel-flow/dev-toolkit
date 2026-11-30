# shellcheck shell=bash
# pipefail-inherited: verify.sh が set -euo pipefail の下で source する
# shellcheck disable=SC2034,SC2154

echo "guard-review-in-flight: (k) Bash 経由の作業ツリー書き込み"
bash_json_at() { jq -n --arg c "$1" --arg d "$2" \
  '{tool_name: "Bash", tool_input: {command: $c}, cwd: $d, hook_event_name: "PreToolUse"}'; }
k_deny() { # <command> <label> [cwd]
  run_hook "$(bash_json_at "$1" "${3:-$REPO}")"
  assert_deny "(k) $2"
}
k_silent() { # <command> <label> [cwd]
  run_hook "$(bash_json_at "$1" "${3:-$REPO}")"
  assert_silent "(k) $2"
}

# These cases exercise the same scanner the hook calls, with the fixture root
# already resolved. Representative cases below still exercise the hook and its
# permissionDecision, reason, lock, and heredoc wiring.
# shellcheck source=../lib/review-write-scan.sh
. "$SCRIPT_DIR/../lib/review-write-scan.sh"
K_ROOT_PHYS="$(cd "$REPO" && pwd -P)"
k_scan_expect() { # <deny|silent> <command> <label>
  local actual=silent rc=0
  ff_write_scan_init "$K_ROOT_PHYS" "$K_ROOT_PHYS" .review-results "$K_ROOT_PHYS" FF_REVIEW_LOCK_ACK
  if ff_write_scan "$2" ok "$2" ''; then
    if [ "$WRITE_OVERRIDE" -eq 0 ]; then actual=deny; fi
  else
    rc=$?
  fi
  if [ "$rc" -le 1 ] && [ "$actual" = "$1" ]; then
    ok "(k scan) $3"
  else
    bad "(k scan) $3: expected=$1 actual=$actual rc=$rc reason=[$WRITE_REASON]"
  fi
}
clear_lanes
clear_lock
write_lock "$LIVE_PID"
printf 'from pathlib import Path\nPath("a").write_text("x")\n' > "$REPO/patch.py"
printf 'print(open("README.md").read())\n' > "$REPO/read.py"
printf 'require("fs").writeFileSync("a", "x")\n' > "$REPO/fix.js"
printf 'x\n' > "$TEST_OUT/fix.diff"
K_POS_1="$(printf 'python3 - <<%sPY%s\nopen("a.txt","w").write("x")\nPY\n' "'" "'")"
K_POS_2="$(printf 'python3 - <<%sPY%s\nfrom pathlib import Path\nPath("a.txt").write_text("x")\nPY\n' "'" "'")"
K_POS_SUB="$(printf 'python3 - <<%sPY%s\nimport subprocess\nsubprocess.run(["x"])\nPY\n' "'" "'")"
K_POS_NOTES="$(printf 'cat <<%sEOF%s > notes.md\ngit commit -m x\nEOF\n' "'" "'")"
K_POS_UNTERM="$(printf 'cat <<%sEOF%s > %s/x\nno terminator\n' "'" "'" "$TEST_OUT")"
K_POS_SHDOC="$(printf 'bash <<%sEOF%s\necho x > f\nEOF\n' "'" "'")"
K_NEG_READ="$(printf 'python3 - <<%sPY%s\nprint(open("f").read())\nPY\n' "'" "'")"
K_NEG_BODY="$(printf 'cat > %s/notes.md <<%sEOF%s\nsed -i s/a/b/ README.md\ntee README.md\nEOF\n' "$TEST_OUT" "'" "'")"
K_NEG_GH="$(printf 'gh pr create --body "$(cat <<%sEOF%s\nsed -i s/a/b/ README.md\nEOF\n)"\n' "'" "'")"
K_NEG_SHDOC="$(printf 'bash -e <<%sEOF%s\ncd %s && echo x > f\nEOF\n' "'" "'" "$TEST_OUT")"
# 正の対照（走行中 → deny）
k_deny "$K_POS_1" "事故形: python3 の heredoc プログラムが open(…,\"w\") を持つ"
case "$REASON" in
  *"$REPO/a.txt"*'open('*'heredoc'*) ok "(k) 理由文がマーカー（open(…）と本文の出所（heredoc）と書き込み先の実パスを出す" ;;
  *) bad "(k) 理由文にマーカー / 出所 / 書き込み先が無い: [$REASON]" ;;
esac
case "$REASON" in
  *'作業ツリーの外'*) ok "(k) 理由文が下書きの退避先（作業ツリーの外）を案内する" ;;
  *) bad "(k) 理由文に退避先の案内が無い: [$REASON]" ;;
esac
case "$REASON" in
  *"rm -- '$LOCK'"*) ok "(k) 理由文にロック削除の復旧手段が残る" ;;
  *) bad "(k) 理由文にロック削除の案内が無い: [$REASON]" ;;
esac
case "$REASON" in
  *'FF_REVIEW_LOCK_ACK=1 tee'*) ok "(k) 抜け道の案内が git 以外のコマンドにも及ぶ" ;;
  *) bad "(k) 抜け道の案内が git 限定のまま: [$REASON]" ;;
esac
k_deny "$K_POS_2" "事故形: Path.write_text を持つ heredoc プログラム"
k_deny "sed -i '' 's/a/b/' README.md" "sed -i（macOS 形）"
case "$REASON" in
  *"$REPO/README.md"*) ok "(k) sed -i の理由文が対象ファイルの実パスを出す（script 引数を対象と誤認しない）" ;;
  *) bad "(k) sed -i の理由文の対象が違う: [$REASON]" ;;
esac
k_deny "sed -i.bak 's/a/b/' README.md" "sed -i.bak（GNU 形）"
k_deny "tee README.md" "tee で作業ツリーへ"
case "$REASON" in
  *"$REPO/README.md"*) ok "(k) 理由文が書き込み先の実パスを出す" ;;
  *) bad "(k) 理由文に書き込み先が無い: [$REASON]" ;;
esac
k_deny "tee -a src/app.txt" "tee -a で作業ツリーへ"
k_deny "echo x > README.md" "リダイレクト >"
k_deny "echo x >> sub/file" "未作成ディレクトリ配下への >>（祖先を辿って解決）"
k_deny "echo x >README.md" "パス密着のリダイレクト"
k_deny "printf x 1> README.md" "fd 付きリダイレクト 1>"
k_deny "cmd &> log.txt" "&> リダイレクト"
k_deny "cp /tmp/x README.md" "cp の移動先が作業ツリー"
case "$REASON" in
  *"$REPO/README.md"*) ok "(k) cp の理由文が移動先の実パスを出す" ;;
  *) bad "(k) cp の理由文の対象が違う: [$REASON]" ;;
esac
k_deny "tee README.md 2>/dev/null" "tee + 2>/dev/null（stderr リダイレクトを対象と誤認せず README.md で止める）"
case "$REASON" in
  *"$REPO/README.md"*) ok "(k) tee 2>/dev/null の理由文が README.md を指す" ;;
  *) bad "(k) tee 2>/dev/null の理由文の対象が違う: [$REASON]" ;;
esac
k_deny "mv src/app.txt $TEST_OUT/app.txt" "mv の移動元が作業ツリー（移動先はツリー外）"
k_deny "rm README.md" "rm"
# gitignore 済みはリビジョン指紋に映らないので止めない（Issue `#1756`）。対で
# 「ignored でないディレクトリの rm -rf は従来どおり止まる」を置き、ignored の免除が
# ツリー全体へ広がっていないことを示す。
k_silent "rm -rf build/" "gitignore 済みのツリー内パスは止めない（指紋に映らない）"
k_deny "rm -rf src/" "対: ignored でないディレクトリの rm -rf は従来どおり止まる"
# ignore パターンに当たるディレクトリでも、中に tracked があれば `check-ignore` は
# 「ignored ではない」と答える（index を見るため）。`rm -rf` が tracked を巻き込む形は
# 指紋を動かすので止まる側で固定する。
k_deny "rm -rf cache/" "対: tracked を含む ignored ディレクトリの rm -rf は止まる"
k_deny "mv cache/ $TEST_OUT/cache" "対: tracked を含む ignored ディレクトリの移動も止まる"
k_deny "find . -name '*.pyc' -delete" "find -delete"
k_deny "mkdir newdir" "mkdir"
k_deny "touch new.txt" "touch"
k_deny "chmod +x s.sh" "chmod"
k_deny "python3 patch.py" "script ファイル（write_text を含む）を読んで判定"
k_deny "node fix.js" "node の script ファイル（writeFileSync）"
k_deny "python3 < patch.py" "< で流す script ファイル"
k_deny "bash -c 'echo x > f'" "bash -c のインライン本文を再帰走査"
k_deny "$K_POS_SHDOC" "bash の heredoc プログラムを再帰走査"
k_deny "cd src && echo x > f" "cd 追跡（ツリー内のサブディレクトリへ）"
k_deny 'cd "$(git rev-parse --show-toplevel)" && echo x > f' "cd 先がコマンド置換なら以後の相対パスは判定不能"
k_deny "cd $TEST_OUT && echo x > $REPO/README.md" "cd でツリー外へ出ても絶対パスの書き込み先は判定する"
k_deny 'O=src; echo x > "$O/x"' "コマンド内の代入を展開して判定する"
k_deny 'echo x > "$UNSET_VAR_FF_1710/x"' "未定義変数は判定不能"
case "$REASON" in
  *'判定できません'*) ok "(k) 判定不能の理由文がその旨を出す" ;;
  *) bad "(k) 判定不能の理由文が無い: [$REASON]" ;;
esac
# (k-F19) 継承した変数の値を、ファイル名の中の `$NAME` として読まない。値（合成の canary）は作業ツリー内を
# 指すので、展開すれば「ツリー内へ書き込みます: <値>」として理由文へ写る形。どの経路も拒否は保ち、値を出さない
F19_ENV="SYNTHETIC_SECRET_CANARY_F19=${REPO}/SYNTHETIC-F19-VALUE TMPDIR=${TEST_OUT}"
printf 'require("fs").writeFileSync("$SYNTHETIC_SECRET_CANARY_F19/x", "y")\n' > "$REPO/f19-write.js"
f19_case() { # <command> <label> <deny|silent>
  run_hook "$(bash_json_at "$1" "$REPO")" "$F19_ENV"
  if [ "$3" = deny ]; then assert_deny "(k-F19) $2"; else assert_silent "(k-F19) $2"; fi
  case "${REASON}${MESSAGE}${OUT}" in
    *SYNTHETIC-F19-VALUE*) bad "(k-F19) $2: 継承変数の値が出力へ写った" ;;
    *) ok "(k-F19) $2: 継承変数の値を出さない" ;;
  esac
}
f19_case "echo x > '\$SYNTHETIC_SECRET_CANARY_F19/x'" "単一引用符の operand は文字どおりのファイル名" deny
f19_case 'echo x > "$SYNTHETIC_SECRET_CANARY_F19/x"' "許可外の継承変数は展開せず判定不能" deny
f19_case 'echo x > \$SYNTHETIC_SECRET_CANARY_F19/x' "エスケープした \$ は展開しない" deny
f19_case "X='\$SYNTHETIC_SECRET_CANARY_F19'; echo y > \"\$X/x\"" "単一引用符の代入は値を文字どおりに記録する" deny
f19_case "python3 -c 'open(\"\$SYNTHETIC_SECRET_CANARY_F19/x\", \"w\")'" "Python の文字列リテラルは文字どおり" deny
f19_case 'node f19-write.js' "JavaScript ファイルの書き込み先リテラルは文字どおり" deny
f19_case 'node --check f19-write.js' "node --check は実行しない構文検査" silent
F19_ENV="SYNTHETIC_SECRET_CANARY_F19=${REPO}/SYNTHETIC-F19-VALUE TMPDIR=${TEST_OUT}"
f19_case 'echo x > "$TMPDIR/ff-f19-outside.txt"' "許可したパス系の変数（TMPDIR）は従来どおり展開する" silent
# 文字どおりに扱う経路が退行して許可変数（ツリー外を指す TMPDIR）を展開すると、ツリー外の書き込みに見えて通る形
f19_case "echo x > '\$TMPDIR/x'" "単一引用符の \$TMPDIR は文字どおり（ツリー内として拒否）" deny
f19_case "X='\$TMPDIR'; echo y > \"\$X/x\"" "単一引用符の代入の \$TMPDIR は文字どおり" deny
f19_case "python3 -c 'open(\"\$TMPDIR/x\", \"w\")'" "単一引用符の -c 本文の \$TMPDIR は文字どおり" deny
f19_case "python3 -c \"open('\$TMPDIR/ff-f19-x', 'w')\"" "二重引用符の -c 本文はシェルが展開するので展開して判定する" silent
f19_case "$(printf 'python3 - <<%sPY%s\nopen("$TMPDIR/x", "w")\nPY\n' "'" "'")" "区切りを引用した heredoc の本文は文字どおり" deny
f19_case "$(printf 'python3 - <<PY\nopen("$TMPDIR/ff-f19-y", "w")\nPY\n')" "引用しない heredoc の本文はシェルが展開するので展開して判定する" silent
# 前置代入つきのコマンドや混在の語を、単一引用符の代入・語と取り違えない（区間の判定を飛ばさない）
f19_case "X='1' echo hi > README.md" "単一引用符の前置代入があっても書き込みを判定する" deny
f19_case "python3 <<< 'open(\"\$TMPDIR/x\", \"w\")'" "単一引用符の here-string 本文は文字どおり" deny
f19_case "awk 'BEGIN { print \"x\" > \"\$TMPDIR/x\" }'" "単一引用符の awk プログラムは文字どおり" deny
f19_case "$(printf "LANG='C' python3 - <<%sPY%s\nopen(\"README.md\", \"w\")\nPY\n" "'" "'")" "前置代入つきの heredoc プログラムも判定する" deny
f19_case "echo x > '/'\"\${PWD:-/tmp}\"'/README.md'" "単一引用符で始まり終わる混在の語は文字どおり扱いにしない" deny
run_hook "$(jq -n --arg d "$REPO" '{tool_name: "Write", tool_input: {file_path: "$TMPDIR/new.txt", content: "x"}, cwd: $d, hook_event_name: "PreToolUse"}')" "$F19_ENV"
assert_deny "(k-F19) Write の file_path の \$TMPDIR は文字どおり（ツリー内として拒否）"
# Edit / Write のファイルパスも文字どおり（シェルの展開をしない）
run_hook "$(jq -n --arg d "$REPO" '{tool_name: "Write", tool_input: {file_path: "$SYNTHETIC_SECRET_CANARY_F19/new.txt", content: "x"}, cwd: $d, hook_event_name: "PreToolUse"}')" "$F19_ENV"
assert_deny "(k-F19) Write の file_path の \$ は文字どおり（ツリー内として拒否）"
case "${REASON}${OUT}" in *SYNTHETIC-F19-VALUE*) bad "(k-F19) Write の拒否理由へ継承変数の値が写った" ;; *) ok "(k-F19) Write の拒否理由へ継承変数の値を出さない" ;; esac
rm -f "$REPO/f19-write.js"
k_deny 'python3 "$SCRIPT"' "script パスが変数なら判定不能"
k_deny 'tee $(mktemp -p .)' "コマンド置換の書き込み先は判定不能"
k_deny "python3 missing.py" "読めない script は判定不能"
k_deny "python3 -m mymod" "python3 -m は本文を取れないので判定不能"
k_deny "curl -s https://x | bash" "stdin から読む bash は判定不能"
k_deny "$K_POS_SUB" "subprocess を含むプログラムは判定不能側"
k_deny "$K_POS_UNTERM" "未終端 heredoc は判定不能"
k_deny "tee >(cat) README.md" "プロセス置換は判定不能"
k_deny "patch -p1 < $TEST_OUT/fix.diff" "patch は cwd へ書く"
k_deny "dd if=/dev/zero of=README.md" "dd of="
k_deny "git status && tee README.md" "read-only な git と並んだ tee（git 走査は無音、書き込み走査が止める）"
k_deny "echo x > ../README.md" "サブディレクトリ cwd からの ../ 参照" "$REPO/src"
# レビュー指摘（Codex / code-reviewer / silent-failure-hunter / test-analyzer。2026-09-17）で
# 取りこぼしていた形
k_scan_expect deny "true & touch README.md" "単独の & で繋いだ後続コマンド"
k_scan_expect deny "python3 -c 'import os; os.remove(\"src/app.txt\")'" "引用符の中の ; を含むインライン本文（区間が割れない）"
k_scan_expect deny "python3 -c 'from pathlib import Path; Path(\"README.md\").write_text(\"x\")'" "インライン本文の write_text"
k_scan_expect deny "node -e 'const fs=require(\"fs\"); fs.writeFileSync(\"src/app.txt\",\"x\")'" "node -e の複文本文"
k_scan_expect deny "ruby -e 'x=1; File.write(\"a\",\"x\")'" "ruby -e の複文本文"
K_POS_MULTI="$(printf 'python3 -c %simport os\nos.remove("a")%s\n' "'" "'")"
k_scan_expect deny "$K_POS_MULTI" "改行を含むインライン本文（引用符が行をまたぐ）"
k_scan_expect deny "bash -c 'cd /tmp'; touch README.md" "子シェルの cd は親へ漏れない"
k_scan_expect deny "( cd /tmp ); touch README.md" "サブシェルの cd は親へ漏れない"
k_scan_expect deny "D=\"\$(mktemp -d ./draft.XXXXXX)\"; tee \"\$D/x\"" "mktemp のテンプレートが cwd 配下なら一時領域扱いにしない"
k_scan_expect deny "FF_REVIEW_LOCK_ACK=1 true; echo x > README.md" "前区間の override は次の区間へ引き継がない"
k_scan_expect deny "echo hi>src/app.txt" "語に密着したリダイレクト"
k_scan_expect deny "echo x >| src/app.txt" ">| リダイレクト"
k_scan_expect deny "RESULT=\$(python3 patch.py)" "代入値のコマンド置換の本文を走査する"
k_scan_expect deny 'for f in README.md; do rm "$f"; done' "制御語（do）の後ろのコマンド（変数は判定不能側）"
k_scan_expect deny 'if true; then rm README.md; fi' "制御語（then）の後ろのコマンド"
k_scan_expect deny 'case x in x) rm README.md ;; esac' "case のパターンの後ろのコマンド"
k_scan_expect deny 'echo "$(echo x > README.md)"' "引用文字列の中の \$(…) の本文"
k_scan_expect deny 'echo `rm README.md`' "バッククォートの本文"
k_scan_expect deny 'eval "rm README.md"' "eval は判定不能"
printf 'sed -i s/a/b/ README.md\n' > "$REPO/fix.sh"
printf '#!/usr/bin/env python3\nopen("a","w")\n' > "$REPO/patch2"
chmod +x "$REPO/patch2"
k_scan_expect deny '. ./fix.sh' ". で読む sh 本文を再帰走査"
k_scan_expect deny 'source fix.sh' "source で読む sh 本文を再帰走査"
k_scan_expect deny './patch2' "直接実行するスクリプト（shebang で言語を決める）"
k_scan_expect deny './missing.sh' "読めない直接実行は判定不能"
k_scan_expect deny "awk '{print > \"src/app.txt\"}' src/app.txt" "awk の出力リダイレクト"
k_scan_expect deny "tar -cf archive.tar src/" "tar -c のアーカイブ先"
k_scan_expect deny "tar -C src -xf $TEST_OUT/a.tar" "tar の連結フラグ（-xf）と -C"
k_scan_expect deny "gzip README.md" "gzip の in-place 圧縮"
k_scan_expect deny "zip out.zip README.md" "zip"
k_deny "git rm README.md" "git rm（git 走査の名簿外だった形）"
k_deny "git clean -fdx" "git clean"
k_silent "git clean -nd" "git clean -nd（dry-run は通す）"
k_silent "git clean --no-dry-run -nd" "git clean --no-dry-run -nd（末尾 -nd が効く）"
k_deny "git clean -n --no-dry-run" "git clean -n --no-dry-run（dry-run 取消を止める）"
k_deny "FF_REVIEW_LOCK_ACK=1 git commit -m ok && touch README.md" "override 付き git 区間の後ろの未 ACK ファイル書込は止める"
k_deny "FF_REVIEW_LOCK_ACK=1 git commit -m ok && git reset --hard" "override 付き git 区間の後ろの未 ACK git 書込は止める"
k_deny "bash -c 'git commit -m x'" "sh -c の内側の git 書き込み"
k_deny "python3 < patch.py" "< で流す script ファイル"
k_deny "perl -pi -e 's/a/b/' README.md" "perl -pi（クラスタに i）"
k_deny "curl -sSLo out.txt https://x" "curl の連結フラグ -o"
k_deny "curl -sO https://x" "curl -O（cwd へ保存）"
k_deny "sort -o README.md README.md" "sort -o"
k_deny 'echo x > $PWD/f' "\$PWD はツール側の cwd で解決"
k_deny "python3 -c 'open(p,\"w\").write(\"x\")'" "マーカー行に書き込み先リテラルが無ければ判定不能"
# Codex 2 巡目（2026-09-17）: 引用符付きの密着リダイレクト / プログラム内の複数書き込み先 /
# override 区間の後ろの書き込み / パイプ・background・条件付きの cd
k_deny 'echo x >"README.md"' "引用符付きの密着リダイレクト"
k_deny "python3 -c 'open(\"$TEST_OUT/d\",\"w\"); open(\"README.md\",\"w\")'" "最初の書き込み先がツリー外でも後続のツリー内書き込みで止める（同一行）"
K_POS_TWO="$(printf 'python3 - <<%sPY%s\nopen("%s/d","w")\nopen("README.md","w")\nPY\n' "'" "'" "$TEST_OUT")"
k_deny "$K_POS_TWO" "最初の書き込み先がツリー外でも後続のツリー内書き込みで止める（別行）"
k_deny "FF_REVIEW_LOCK_ACK=1 touch README.md; rm src/app.txt" "override 付き区間の後ろの override 無し書き込みは止める"
k_deny "FF_REVIEW_LOCK_ACK=1 tee README.md; touch src/app.txt" "override 付き区間で走査を打ち切らない"
k_deny "printf x | cd /tmp; touch README.md" "パイプ内の cd は親へ漏れない"
k_deny "cd /tmp & touch README.md" "background の cd は親へ漏れない"
k_deny "false && cd /tmp; touch README.md" "条件付き（&&）の cd は基準不明にする（deny 側）"
k_deny "true || cd /tmp; touch README.md" "条件付き（||）の cd は基準不明にする（deny 側）"
k_deny "true && cd $TEST_OUT; echo x > f" "条件付き cd の後の相対パスは判定不能（ツリー外へ動いたつもりでも止める）"
k_deny "node -e 'require(\"fs\").writeFileSync(path.join(a,b),\"x\")'" "書き込み先が式ならリテラルで許可しない（判定不能）"
K_POS_GLUED="$(printf 'cat <<EOF>README.md\nx\nEOF\n')"
k_deny "$K_POS_GLUED" "heredoc の opener に密着したリダイレクト"
k_deny "$K_POS_NOTES" "cat <<EOF > notes.md（ツリー内へのメモ書きは止める。本文の git ではなくリダイレクトが理由）"
case "$REASON" in
  *'リダイレクト'*) ok "(k) notes.md への deny の理由はリダイレクト（git commit の綴りではない）" ;;
  *) bad "(k) notes.md への deny の理由が違う: [$REASON]" ;;
esac
# 負の対照（走行中 → 無音）
k_silent "tee $TEST_OUT/draft.md" "ツリー外への tee（下書き）"
k_silent "node -e 'require(\"fs\").writeFileSync(\"$TEST_OUT/d\",\"x\")'" "マーカーの対象引数（\"fs\" ではなく書き込み先）で判定する"
k_silent "python3 -c 'open(\"$TEST_OUT/a\",\"w\"); open(\"$TEST_OUT/b\",\"w\")'" "複数の書き込み先がすべてツリー外なら通す"
k_silent "FF_REVIEW_LOCK_ACK=1 tee README.md; FF_REVIEW_LOCK_ACK=1 touch src/app.txt" "全区間に override が付いていれば通す"
k_scan_expect silent "tee $TEST_OUT/x >/dev/null" "ツリー外への tee + >/dev/null（リダイレクト語を引数と誤認しない）"
k_scan_expect silent "tee $TEST_OUT/x < README.md" "ツリー外への tee + < README.md（入力リダイレクトを対象と誤認しない）"
k_scan_expect silent "rm -rf /tmp/x 2>/dev/null" "ツリー外の rm + 2>/dev/null"
k_scan_expect silent "mkdir -p $TEST_OUT/a 2>/dev/null" "ツリー外の mkdir + 2>/dev/null"
k_scan_expect silent "cp README.md $TEST_OUT/ 2>&1" "ツリー外への cp + 2>&1"
k_scan_expect silent "FF_REVIEW_LOCK_ACK=1 echo x > README.md" "リダイレクトでも区間先頭の override が効く"
k_scan_expect silent "D=\$(mktemp -d) && echo x > \$D/a.md" "引用符なしの mktemp -d 代入"
k_scan_expect silent "D=\$(mktemp) && echo x > \$D" "引用符なしの mktemp 代入（ファイル）"
k_scan_expect silent "python3 -c 'open(\"$TEST_OUT/draft.md\",\"w\").write(\"x\")'" "マーカー行の書き込み先リテラルがツリー外"
k_scan_expect silent "echo 'sleep 1 & touch README.md; text'" "引用文字列の中の & と ; は区切らない"
k_scan_expect silent "cd /tmp; touch draft.md" "cd の後の相対パスは cd 先で解決（ツリー外）"
k_scan_expect silent "echo \"cost: \$(date)\"" "書き込みを含まないコマンド置換"
k_scan_expect silent "perl -pe 's/a/b/' README.md" "perl -pe（i を含まないクラスタ）は読み取り"
k_scan_expect silent "perl -ne 'print' README.md" "perl -ne は読み取り"
k_scan_expect silent "perl -Mstrict -e 'print 1'" "-M のモジュール名に i があっても in-place ではない"
k_scan_expect silent "python3 < read.py" "< で流す読み取り専用の script"
k_scan_expect silent "awk '{ if (\$1 > 5) print }' README.md" "awk の比較演算子 > はリダイレクトではない"
k_scan_expect silent "cd $TEST_OUT; echo x > \$PWD/f" "cd の後の \$PWD は cd 先"
k_silent "git stash list" "read-only な git（サブシェル走査側でも名簿外）"
k_silent "bash -c 'git status'" "sh -c の内側の read-only な git"
k_silent "sort README.md" "-o の無い sort"
k_silent "tar -tf $TEST_OUT/a.tar" "tar -t は読み取り"
k_silent "gzip -c README.md > $TEST_OUT/x.gz" "gzip -c は stdout（リダイレクト先はツリー外）"
K_NEG_MULTI="$(printf 'echo "a\nb"; ls\n')"
k_silent "$K_NEG_MULTI" "引用符が行をまたぐ読み取り専用コマンド"
k_silent "$K_NEG_BODY" "ツリー外へのメモ書き（本文に sed -i / tee の綴り）"
k_silent "echo x > /dev/null" "/dev/null"
k_silent "ls 2>/dev/null" "2>/dev/null"
k_silent "ls 2>&1" "2>&1 は fd 複製"
k_silent "echo x >&2" ">&2 は fd 複製"
k_silent "ls 2>&1 | tee $TEST_OUT/log" "パイプ先の tee がツリー外"
k_silent "sed -n '1,5p' README.md" "sed -n は読み取り"
k_silent "sed 's/a/b/' README.md" "-i の無い sed は読み取り"
k_silent "python3 -c 'print(1)'" "読み取り専用の python3 -c"
k_silent "python3 -c 'print(1 > 0)'" "引用文字列の中の > はリダイレクトではない"
k_silent "node -e 'console.log(1)'" "読み取り専用の node -e"
k_silent "$K_NEG_READ" "読み取りだけの heredoc プログラム（open の r モード）"
k_silent "python3 read.py" "読み取りだけの script ファイル"
k_silent "grep -r x . > $TEST_OUT/out" "検索結果をツリー外へ"
k_silent "$K_NEG_GH" "PR 本文の heredoc に sed -i の綴り（データ）"
k_silent "git status" "read-only な git"
k_silent "tee $REPO/.review-results/x.md" "レビュー出力先への tee（絶対パス）"
k_silent "echo x > .review-results/x.md" "レビュー出力先へのリダイレクト（相対パス）"
k_silent "rm -rf /tmp/x" "ツリー外の rm -rf"
k_silent "rm -rf $TEST_OUT/*" "glob の手前で切ってディレクトリ部分で判定"
k_silent "mkdir -p $TEST_OUT/a/b" "ツリー外の mkdir"
k_silent "cp README.md $TEST_OUT/c.md" "cp の移動先がツリー外（移動元は読むだけ）"
k_silent "bash -c 'echo x > /dev/null'" "bash -c の再帰走査で /dev/null"
k_silent "$K_NEG_SHDOC" "bash の heredoc プログラム内の cd 追跡（ツリー外）"
k_silent "cd $TEST_OUT && echo x > f" "cd でツリー外へ出た後の相対パス"
k_silent "O=$TEST_OUT; echo x > \"\$O/draft.md\"" "コマンド内の代入（ツリー外）を展開"
k_silent 'D="$(mktemp -d)"; tee "$D/x"' "mktemp -d の代入は一時領域（ツリー外）とみなす"
k_silent "mktemp" "引数無しの mktemp"
k_silent "mktemp -p $TEST_OUT" "ツリー外の mktemp -p"
k_silent "npm test" "ビルド・テストツールは対象外"
k_silent "curl -s https://example.com" "-o の無い curl"
k_silent "python3 --version" "バージョン表示だけのインタプリタ"
k_silent "echo 'a > b'" "引用文字列の中の >"
k_silent "echo FF_REVIEW_LOCK_ACK=1 && tee $TEST_OUT/x" "抜け道の綴りをデータとして出すだけ"
k_silent "FF_REVIEW_LOCK_ACK=1 tee README.md" "区間先頭の FF_REVIEW_LOCK_ACK=1 で通る（git 以外にも効く）"
run_hook "$(bash_json_at "tee README.md" "$REPO")" 'FF_REVIEW_LOCK_ACK=1'
assert_silent "(k) セッション環境の FF_REVIEW_LOCK_ACK=1 で通る"
# マーカー走査の grep が失敗する回（seam）は「マーカー無し」ではなく判定不能 → deny
run_hook "$(bash_json_at "$K_POS_1" "$REPO")" 'FF_WRITE_SCAN_GREP=/nonexistent/grep'
assert_deny "(k) マーカー走査の grep が失敗すると判定不能として deny（マーカー無しに畳まない）"
case "$REASON" in
  *'grep'*) ok "(k) grep 失敗の理由文がその旨を出す" ;;
  *) bad "(k) grep 失敗の理由文が違う: [$REASON]" ;;
esac
run_hook "$(bash_json_at "tee $TEST_OUT/x" "$REPO")" 'FF_WRITE_SCAN_GREP=/nonexistent/grep'
assert_silent "(k) grep 失敗でもマーカー走査に到達しないコマンドは影響を受けない"
run_hook "$(bash_json_at "echo x > README.md" "$REPO")" 'FF_DEV_TOOLKIT_SKIP=review-in-flight'
assert_silent "(k) opt-out で無音"
# cwd がリポジトリへの symlink でも物理パスで判定する
ln -s "$REPO" "$TEST_TMP/repo-link"
k_silent "tee $TEST_OUT/x" "symlink 経由の cwd からツリー外への tee は無音" "$TEST_TMP/repo-link"
k_deny "tee README.md" "symlink 経由の cwd からツリー内への tee は deny（物理パスで判定）" "$TEST_TMP/repo-link"
# レーンだけが生きている状態でも同じ deny
clear_lock
run_hook "$(agent_json pr-review-toolkit:code-reviewer Agent k-lane-1)"
k_deny "tee README.md" "レーンだけが生きている状態でも Bash 書き込みは deny"
run_hook "$(subagent_start_json pr-review-toolkit:code-reviewer k-agent-1)"

# 実例のコマンドはホストの hook に渡し、mkdir とリダイレクトを同じ呼び出しで判定する。
K2901_CMD='ROOT="$(git rev-parse --show-toplevel)" && OUT="${TMPDIR:-/tmp}/review-out/$(basename "$ROOT")-$(printf %s "$ROOT" | shasum -a 256 | cut -c1-8)" && mkdir -p "$OUT" && (cd "$ROOT" && printf ready) > "$OUT/review-1.log" 2>&1'
K2901_PATH="$PATH"
if ! command -v shasum >/dev/null 2>&1; then
  # shasum の無い環境の fixture も、同じ SHA-256 の stdin 形式で検証する。
  mkdir -p "$TEST_OUT/sha-bin"
  printf '%s\n' '#!/usr/bin/env bash' '[ "$#" -eq 2 ] && [ "$1" = -a ] && [ "$2" = 256 ] || exit 2' \
    'exec sha256sum' > "$TEST_OUT/sha-bin/shasum"
  chmod +x "$TEST_OUT/sha-bin/shasum"
  K2901_PATH="$TEST_OUT/sha-bin:$PATH"
fi
PATH="$K2901_PATH" TMPDIR="$TEST_OUT" run_hook "$(bash_json "$K2901_CMD")"
assert_silent "(k2901) レビュー中も TMPDIR に組み立てた mkdir とログの出力は通る"
PATH="$K2901_PATH" TMPDIR="" run_hook "$(bash_json "$K2901_CMD")"
assert_silent "(k2901) TMPDIR が空なら :- は /tmp を使う"
PATH="$K2901_PATH" TMPDIR="$REPO" run_hook "$(bash_json "$K2901_CMD")"
assert_deny "(k2901) 同じパイプの組み立てでも TMPDIR が作業ツリー内なら止まる"
case "$REASON" in
  *'作業ツリー内へ書き込みます:'*'/review-out/repo-'*) ok "(k2901) 置換と既定値の候補を解決してツリー内だと判定する" ;;
  *) bad "(k2901) 解決した作業ツリー内のパスがない: [$REASON]" ;;
esac
k_deny 'ROOT="$(git rev-parse --show-toplevel)" && OUT="$ROOT/out" && mkdir -p "$OUT"' "同じ代入経路の作業ツリー内の mkdir は止まる"
k_deny 'OUT="$(cat src/app.txt)" && mkdir -p "$OUT"' "許可対象外の置換を含むパスは止まる"
case "$REASON" in
  '⚠️ ff-dev-toolkit guard（レビュー走行中・作業ツリー編集の抑止）: 書き込み先の値を前の呼び出しで求め、'*'絶対パスのリテラル'*)
    ok "(k2901) 変数の判定不能では、値を先に求めてリテラルで再実行する案内を最初に出す" ;;
  *) bad "(k2901) 判定不能の最初の案内が違う: [$REASON]" ;;
esac
k_deny "OUT=\"$TEST_OUT\"; OUT=\"\$(cat src/app.txt)\"; mkdir -p \"\$OUT\"" "未解決の再代入で古いツリー外パスは使わない"
run_hook "$(bash_json 'OUT="${TMPDIR-/tmp}"; printf ready > "$OUT/review-2901.log"')" '-u TMPDIR'
assert_silent "(k2901) TMPDIR が未設定なら - は /tmp を使う"
run_hook "$(bash_json 'OUT="${TMPDIR-/tmp}"; printf ready > "$OUT"')" 'TMPDIR='
assert_deny "(k2901) TMPDIR が空なら - は空のままで、空の書き込み先を拒否する"
case "$REASON" in
  *'空のパス'*) ok "(k2901) - は空文字を既定値に置き換えない" ;;
  *) bad "(k2901) 空の値の理由が違う: [$REASON]" ;;
esac
run_hook "$(bash_json 'OUT="${TMPDIR:-/tmp}/review"; mkdir -p "$OUT"')" 'TMPDIR=~'
assert_deny "(k2901) 変数の値に現れたチルダは展開せず、ツリー内の相対パスとして止める"
k_deny 'OUT="${TMPDIR:-/tmp}/review"; mkdir -p $OUT' "動的に解決した値を非引用で書き込み先に使う形は判定しない"
k_deny 'OUT="${TMPDIR:-/tmp}/review"; mkdir -p "$OUT"/logs' "出力先の語全体を引用していない場合は動的な値を使わない"
k_deny 'printf ready && OUT="${TMPDIR:-/tmp}/review"; mkdir -p "$OUT"' "単純代入列を離れた後の動的な値は判定しない"
k_deny 'OUT="${TMPDIR:-/tmp}/review"; printf ready; mkdir -p "$OUT"' "状態を追わないコマンドの後は以前に解決した動的な値を使わない"
k_deny 'OUT="${TMPDIR:-/tmp}/review"; printf %s "$(printf ready)" > "$OUT/log"' "同じ区間の別の引数に未評価の置換があればリダイレクト先を確定しない"
k_deny $'OUT="${TMPDIR:-/tmp}/review"; cat <<EOF > "$OUT/log"\nready\nEOF' "未評価の heredoc 本文がある区間では動的な値を使わない"
k_silent 'OUT="${TMPDIR:-/tmp}/review"; printf %s "$review_fixture_argument" > "$OUT/log"' "値を変えない単純参照が別の引数にあっても、確定した出力先は使える"
k_deny 'true || OUT="${TMPDIR:-/tmp}/review"; mkdir -p "$OUT"' "条件付きで実行される代入を確定値として使わない"
k_deny 'OUT="${review_fixture_private_var:-/tmp}/review"; mkdir -p "$OUT"' "対象外の環境変数はリテラルの既定値付きでも判定しない"
# (k3056) レーン走行中の python heredoc: pathlib.Path("...") / '...' の単純代入と p.write_text / p.write_bytes、
# およびインタプリタ判定不能時の案内（絶対パスのリテラル・Write ツールでツリー外へ書く）
K3056_OUT_DQ="$(printf 'python3 -I - <<%sEOF%s\nimport pathlib\np = pathlib.Path("%s/body.md")\ns = p.read_text(encoding="utf-8")\np.write_text(s.replace("a", "b"), encoding="utf-8")\nEOF\n' "'" "'" "$TEST_OUT")"
k_silent "$K3056_OUT_DQ" "(k3056) レーン走行中でも pathlib.Path 二重引用符のツリー外絶対パス + p.write_text は通る"
K3056_OUT_SQ="$(printf "python3 - <<'EOF'\nimport pathlib\np = pathlib.Path('%s/body-sq.md')\np.write_text('x', encoding='utf-8')\nEOF\n" "$TEST_OUT")"
k_silent "$K3056_OUT_SQ" "(k3056) pathlib.Path 単一引用符のツリー外絶対パス + p.write_text は通る"
K3056_OUT_PATH="$(printf 'python3 - <<%sEOF%s\nfrom pathlib import Path\np = Path("%s/body-p.md")\np.write_text("x")\nEOF\n' "'" "'" "$TEST_OUT")"
k_silent "$K3056_OUT_PATH" "(k3056) Path 二重引用符のツリー外絶対パス + p.write_text は通る"
K3056_OUT_BYTES="$(printf 'python3 - <<%sEOF%s\nimport pathlib\np = pathlib.Path("%s/body.bin")\np.write_bytes(b"x")\nEOF\n' "'" "'" "$TEST_OUT")"
k_silent "$K3056_OUT_BYTES" "(k3056) pathlib.Path のツリー外絶対パス + p.write_bytes は通る"
K3056_IN_DQ="$(printf 'python3 - <<%sEOF%s\nimport pathlib\np = pathlib.Path("README.md")\np.write_text("x", encoding="utf-8")\nEOF\n' "'" "'")"
k_deny "$K3056_IN_DQ" "(k3056) pathlib.Path のツリー内相対パス + p.write_text は deny される"
case "$REASON" in
  *'作業ツリー内へ書き込みます:'*'README.md'*) ok "(k3056) pathlib.Path のツリー内相対パスをリテラル解決してツリー内と判定する" ;;
  *) bad "(k3056) ツリー内判定の理由が違う: [$REASON]" ;;
esac
K3056_IN_SQ="$(printf "python3 - <<'EOF'\nimport pathlib\np = pathlib.Path('README.md')\np.write_bytes(b'x')\nEOF\n")"
k_deny "$K3056_IN_SQ" "(k3056) pathlib.Path 単一引用符のツリー内相対パス + p.write_bytes は deny される"
case "$REASON" in
  *'作業ツリー内へ書き込みます:'*'README.md'*) ok "(k3056) 単一引用符でもツリー内相対パスをリテラル解決して止める" ;;
  *) bad "(k3056) 単一引用符のツリー内判定理由が違う: [$REASON]" ;;
esac
K3056_JOIN="$(printf 'python3 - <<%sEOF%s\nimport pathlib\np = pathlib.Path("%s") / "body.md"\np.write_text("x")\nEOF\n' "'" "'" "$TEST_OUT")"
k_deny "$K3056_JOIN" "(k3056) pathlib.Path の / 連結式は判定不能として止まる"
K3056_MULTI_ARG="$(printf 'python3 - <<%sEOF%s\nimport pathlib\np = pathlib.Path("%s", "body.md")\np.write_text("x")\nEOF\n' "'" "'" "$TEST_OUT")"
k_deny "$K3056_MULTI_ARG" "(k3056) pathlib.Path の複数引数は判定不能として止まる"
K3056_ATTR="$(printf 'python3 - <<%sEOF%s\nimport pathlib\np = pathlib.Path("%s/body.md").parent\np.write_text("x")\nEOF\n' "'" "'" "$TEST_OUT")"
k_deny "$K3056_ATTR" "(k3056) pathlib.Path の属性連鎖は判定不能として止まる"
K3056_OBJ_RECV="$(printf 'python3 - <<%sEOF%s\nimport pathlib\np = pathlib.Path("%s/body.md")\nobj.p.write_text("x")\nEOF\n' "'" "'" "$TEST_OUT")"
k_deny "$K3056_OBJ_RECV" "(k3056) obj.p.write_text はローカル変数 p として解決せず止める"
K3056_RECV_PARENT="$(printf 'python3 - <<%sEOF%s\nimport pathlib\np = pathlib.Path("%s/body.md")\np.parent.write_text("x")\nEOF\n' "'" "'" "$TEST_OUT")"
k_deny "$K3056_RECV_PARENT" "(k3056) p.parent.write_text は派生先の書き込みとして止める"
K3056_SAME_LINE_STR="$(printf 'python3 - <<%sEOF%s\nimport pathlib\np = pathlib.Path("README.md")\ns = "%s/other.md"; p.write_text(s)\nEOF\n' "'" "'" "$TEST_OUT")"
k_deny "$K3056_SAME_LINE_STR" "(k3056) 同一行の別文字列リテラルでツリー内変数 p の write_text を素通しにしない"
case "$REASON" in
  *'作業ツリー内へ書き込みます:'*'README.md'*) ok "(k3056) 同一行の先行文字列に惑わされず p のツリー内パスで止める" ;;
  *) bad "(k3056) 同一行先行文字列の理由が違う: [$REASON]" ;;
esac
K3056_REBIND="$(printf 'python3 - <<%sEOF%s\nimport pathlib\np = pathlib.Path("%s/body.md")\np = target\np.write_text("x")\nEOF\n' "'" "'" "$TEST_OUT")"
k_deny "$K3056_REBIND" "(k3056) 非リテラルへの再代入後は古い pathlib.Path を使わない"
K3056_UNDET="$(printf 'python3 - <<%sEOF%s\nimport pathlib\np = pathlib.Path(target)\np.write_text("x")\nEOF\n' "'" "'")"
k_deny "$K3056_UNDET" "(k3056) python の書き込み先が判定できない形は deny される"
case "$REASON" in
  '⚠️ ff-dev-toolkit guard（レビュー走行中・作業ツリー編集の抑止）: ツリー外への書き込みなら、書き込み先を絶対パスのリテラルで置いて再実行するか、Write ツールでツリー外へ書いてください。'*)
    ok "(k3056) python 判定不能の案内に絶対パスのリテラルで置く・Write ツールでツリー外へ書くが含まれる" ;;
  *) bad "(k3056) python 判定不能の案内が違う: [$REASON]" ;;
esac
K3056_REPLACE_UNDET="$(printf 'python3 - <<%sEOF%s\nfrom pathlib import Path\nPath("%s/body.md").replace(dst)\nEOF\n' "'" "'" "$TEST_OUT")"
k_deny "$K3056_REPLACE_UNDET" "(k3056) Path.replace の移動先が判定できない形は deny される"
case "$REASON" in
  *'絶対パスのリテラルで置いて'*'Write ツールでツリー外へ書いて'*)
    ok "(k3056) Path.replace 判定不能でも通る形の案内が出る" ;;
  *) bad "(k3056) Path.replace 判定不能の案内が違う: [$REASON]" ;;
esac
k_deny "node -e 'fs.writeFileSync(target, \"x\")'" "(k3056) node の書き込み先が判定できない形も deny される"
case "$REASON" in
  *'絶対パスのリテラルで置いて'*'Write ツールでツリー外へ書いて'*)
    ok "(k3056) node 判定不能でも通る形の案内が出る" ;;
  *) bad "(k3056) node 判定不能の案内が違う: [$REASON]" ;;
esac
K3056_SUBPROC="$(printf 'python3 - <<%sEOF%s\nimport subprocess\nsubprocess.run(["echo", "hi"])\nEOF\n' "'" "'")"
k_deny "$K3056_SUBPROC" "(k3056) subprocess を使う python は deny される"
case "$REASON" in
  *'書き込み先を絶対パスのリテラルで置いて'*)
    bad "(k3056) リテラル指定では通らない subprocess に誤った案内を出した: [$REASON]" ;;
  *) ok "(k3056) subprocess の判定不能にはリテラル指定の案内を出さない" ;;
esac
# Round 1 レビュー指摘の回帰固定（空白付き属性参照・括弧内空白・複合代入 /=・型注釈代入・同一行再代入・直接/変数引数レシーバ・glob 文字・perl/ruby 案内）
K3056_OBJ_SP1="$(printf 'python3 - <<%sEOF%s\nimport pathlib\np = pathlib.Path("%s/body.md")\nobj. p.write_text("x")\nEOF\n' "'" "'" "$TEST_OUT")"
k_deny "$K3056_OBJ_SP1" "(k3056) obj. p.write_text（ドット直後の空白）はローカル変数 p と解決せず止める"
K3056_OBJ_SP2="$(printf 'python3 - <<%sEOF%s\nimport pathlib\np = pathlib.Path("%s/body.md")\nobj . p.write_text("x")\nEOF\n' "'" "'" "$TEST_OUT")"
k_deny "$K3056_OBJ_SP2" "(k3056) obj . p.write_text（ドット両側の空白）はローカル変数 p と解決せず止める"
K3056_ATTR_PATH="$(printf 'python3 - <<%sEOF%s\nother. Path("%s/body.md").write_text("x")\nEOF\n' "'" "'" "$TEST_OUT")"
k_deny "$K3056_ATTR_PATH" "(k3056) other. Path(...) の属性参照は直接リテラルとして通さない"
K3056_ATTR_PATHLIB="$(printf 'python3 - <<%sEOF%s\nother . pathlib.Path("%s/body.md").write_text("x")\nEOF\n' "'" "'" "$TEST_OUT")"
k_deny "$K3056_ATTR_PATHLIB" "(k3056) other . pathlib.Path(...) の属性参照は直接リテラルとして通さない"
K3056_ATTR_PATH_VAR="$(printf 'python3 - <<%sEOF%s\np = "%s/body.md"\nother. Path(p).write_text("x")\nEOF\n' "'" "'" "$TEST_OUT")"
k_deny "$K3056_ATTR_PATH_VAR" "(k3056) other. Path(p) の属性参照は変数引数として通さない"
K3056_PAREN_SP_DIRECT="$(printf 'python3 - <<%sEOF%s\nfrom pathlib import Path\nPath( "%s/body-sp.md" ).write_text("x")\nEOF\n' "'" "'" "$TEST_OUT")"
k_silent "$K3056_PAREN_SP_DIRECT" "(k3056) 括弧内に空白がある Path( \"...\" ).write_text はツリー外なら通る"
K3056_PAREN_SP_PATHLIB="$(printf 'python3 - <<%sEOF%s\nimport pathlib\npathlib.Path( "%s/body-sp-pl.md" ).write_text("x")\nEOF\n' "'" "'" "$TEST_OUT")"
k_silent "$K3056_PAREN_SP_PATHLIB" "(k3056) 括弧内に空白がある pathlib.Path( \"...\" ).write_text はツリー外なら通る"
K3056_PAREN_SP_ASSIGN="$(printf 'python3 - <<%sEOF%s\nimport pathlib\np = pathlib.Path( "%s/body-sp2.md" )\np.write_text("x")\nEOF\n' "'" "'" "$TEST_OUT")"
k_silent "$K3056_PAREN_SP_ASSIGN" "(k3056) 括弧内に空白がある代入 p = pathlib.Path( \"...\" ) もツリー外なら通る"
K3056_DIRECT_OUT="$(printf 'python3 - <<%sEOF%s\nimport pathlib\npathlib.Path("%s/direct.md").write_text("x")\nEOF\n' "'" "'" "$TEST_OUT")"
k_silent "$K3056_DIRECT_OUT" "(k3056) 直接レシーバ pathlib.Path(ツリー外).write_text は通る"
K3056_DIRECT_IN="$(printf 'python3 - <<%sEOF%s\nimport pathlib\npathlib.Path("README.md").write_text("x")\nEOF\n' "'" "'")"
k_deny "$K3056_DIRECT_IN" "(k3056) 直接レシーバ pathlib.Path(ツリー内).write_text は deny される"
case "$REASON" in
  *'作業ツリー内へ書き込みます:'*'README.md'*) ok "(k3056) 直接レシーバ pathlib.Path(README.md) をツリー内として判定する" ;;
  *) bad "(k3056) 直接レシーバ pathlib.Path の理由が違う: [$REASON]" ;;
esac
K3056_VARARG_OUT="$(printf 'python3 - <<%sEOF%s\nimport pathlib\np = "%s/vararg.md"\npathlib.Path(p).write_text("x")\nEOF\n' "'" "'" "$TEST_OUT")"
k_silent "$K3056_VARARG_OUT" "(k3056) 変数引数レシーバ pathlib.Path(p).write_text はツリー外なら通る"
K3056_VARARG_IN="$(printf 'python3 - <<%sEOF%s\nimport pathlib\np = "README.md"\npathlib.Path(p).write_text("x")\nEOF\n' "'" "'")"
k_deny "$K3056_VARARG_IN" "(k3056) 変数引数レシーバ pathlib.Path(p).write_text はツリー内なら deny される"
case "$REASON" in
  *'作業ツリー内へ書き込みます:'*'README.md'*) ok "(k3056) 変数引数レシーバ pathlib.Path(p) をツリー内として判定する" ;;
  *) bad "(k3056) 変数引数レシーバ pathlib.Path(p) の理由が違う: [$REASON]" ;;
esac
K3056_GLOB_LIT="$(printf 'python3 - <<%sEOF%s\nimport pathlib\np = pathlib.Path("%s/dir[1]/body.md")\np.write_text("x")\nEOF\n' "'" "'" "$TEST_OUT")"
k_silent "$K3056_GLOB_LIT" "(k3056) glob メタ文字 [ を含むツリー外パスでも pathlib.Path 単純代入は通る"
K3056_BAD_QUOTE="$(printf 'python3 - <<%sEOF%s\nimport pathlib\np = pathlib.Path("%s/body.md%s) # "\np.write_text("x")\nEOF\n' "'" "'" "$TEST_OUT" "'")"
k_deny "$K3056_BAD_QUOTE" "(k3056) 引用符不一致の pathlib.Path は判定不能として止まる"
K3056_TRUEDIV_ASSIGN="$(printf 'python3 - <<%sEOF%s\nimport pathlib\np = pathlib.Path("%s")\np /= "%s/README.md"\np.write_text("x")\nEOF\n' "'" "'" "$TEST_OUT" "$REPO")"
k_deny "$K3056_TRUEDIV_ASSIGN" "(k3056) 複合代入 p /= ... の後は古いツリー外パスを使わず止める"
K3056_ANNOT_ASSIGN="$(printf 'python3 - <<%sEOF%s\nimport pathlib\np = pathlib.Path("%s/body.md")\np: pathlib.Path = pathlib.Path("README.md")\np.write_text("x")\nEOF\n' "'" "'" "$TEST_OUT")"
k_deny "$K3056_ANNOT_ASSIGN" "(k3056) 型注釈付き再代入の後は古いツリー外パスを使わず止める"
K3056_SAME_LINE_REASSIGN="$(printf 'python3 - <<%sEOF%s\nimport pathlib\np = pathlib.Path("%s/body.md")\np = pathlib.Path("README.md"); p.write_text("x")\nEOF\n' "'" "'" "$TEST_OUT")"
k_deny "$K3056_SAME_LINE_REASSIGN" "(k3056) 同一行での同名変数 p の再代入＋write_text は古いツリー外パスを使わず止める"
K3056_SAME_LINE_MID_REASSIGN="$(printf 'python3 - <<%sEOF%s\nimport pathlib\np = pathlib.Path("%s/body.md")\nx = 1; p = pathlib.Path("README.md"); p.write_text("x")\nEOF\n' "'" "'" "$TEST_OUT")"
k_deny "$K3056_SAME_LINE_MID_REASSIGN" "(k3056) 同一行中盤での同名変数 p の再代入＋write_text も古いツリー外パスを使わず止める"
k_deny "ruby -e 'File.write(target, \"x\")'" "(k3056) ruby の書き込み先が判定できない形は deny される"
case "$REASON" in
  *'書き込み先を絶対パスのリテラルで置いて'*)
    bad "(k3056) リテラル指定では通らない ruby に誤った案内を出した: [$REASON]" ;;
  *'Write ツールでツリー外へ書いて'*)
    ok "(k3056) ruby 判定不能では Write ツールのみ案内しリテラル指定は案内しない" ;;
  *) bad "(k3056) ruby 判定不能の案内が違う: [$REASON]" ;;
esac
k_deny "perl -e 'open(my \$fh, \">\", \$target)'" "(k3056) perl の書き込み先が判定できない形は deny される"
case "$REASON" in
  *'書き込み先を絶対パスのリテラルで置いて'*)
    bad "(k3056) リテラル指定では通らない perl に誤った案内を出した: [$REASON]" ;;
  *'Write ツールでツリー外へ書いて'*)
    ok "(k3056) perl 判定不能では Write ツールのみ案内しリテラル指定は案内しない" ;;
  *) bad "(k3056) perl 判定不能の案内が違う: [$REASON]" ;;
esac
# Round 2 codex-cli 指摘の回帰固定（非 ASCII 識別子末尾・コンストラクタ直後空白・先行文字列内の p=old）
K3056_UNICODE_IDENT="$(printf 'python3 - <<%sEOF%s\nimport pathlib\np = pathlib.Path("%s/body.md")\nあp = pathlib.Path("README.md")\nあp.write_text("x")\nEOF\n' "'" "'" "$TEST_OUT")"
k_deny "$K3056_UNICODE_IDENT" "(k3056) 非 ASCII を含む識別子 あp は末尾の p に解決せず止める"
K3056_CTOR_SP_DIRECT="$(printf 'python3 - <<%sEOF%s\nfrom pathlib import Path\nPath ("%s/body-ctor-sp.md").write_text("x")\nEOF\n' "'" "'" "$TEST_OUT")"
k_silent "$K3056_CTOR_SP_DIRECT" "(k3056) コンストラクタ名直後に空白がある Path (\"...\").write_text はツリー外なら通る"
K3056_CTOR_SP_PATHLIB="$(printf 'python3 - <<%sEOF%s\nimport pathlib\npathlib.Path ("%s/body-ctor-sp2.md").write_text("x")\nEOF\n' "'" "'" "$TEST_OUT")"
k_silent "$K3056_CTOR_SP_PATHLIB" "(k3056) コンストラクタ名直後に空白がある pathlib.Path (\"...\").write_text はツリー外なら通る"
K3056_CTOR_SP_ASSIGN="$(printf 'python3 - <<%sEOF%s\nimport pathlib\np = pathlib.Path ("%s/body-ctor-sp3.md")\np.write_text("x")\nEOF\n' "'" "'" "$TEST_OUT")"
k_silent "$K3056_CTOR_SP_ASSIGN" "(k3056) コンストラクタ名直後に空白がある代入 p = pathlib.Path (\"...\") もツリー外なら通る"
K3056_CTOR_SP_VARARG="$(printf 'python3 - <<%sEOF%s\nimport pathlib\np = "%s/body-ctor-sp4.md"\npathlib.Path (p).write_text("x")\nEOF\n' "'" "'" "$TEST_OUT")"
k_silent "$K3056_CTOR_SP_VARARG" "(k3056) コンストラクタ名直後に空白がある変数引数 pathlib.Path (p).write_text もツリー外なら通る"
K3056_STR_EQ_OPEN="$(printf 'python3 - <<%sEOF%s\np = "%s/body-str-open.md"\nlabel = "draft: p=old"; open(p, "w").write(label)\nEOF\n' "'" "'" "$TEST_OUT")"
k_silent "$K3056_STR_EQ_OPEN" "(k3056) 先行文字列内の p=old を再代入と誤認せず open(p, \"w\") を通す"
K3056_STR_EQ_WRITE="$(printf 'python3 - <<%sEOF%s\nimport pathlib\np = pathlib.Path("%s/body-str-write.md")\nlabel = "draft: p=old"; p.write_text(label)\nEOF\n' "'" "'" "$TEST_OUT")"
k_silent "$K3056_STR_EQ_WRITE" "(k3056) 先行文字列内の p=old を再代入と誤認せず p.write_text を通す"
run_hook "$(subagent_stop_json pr-review-toolkit:code-reviewer k-agent-1)"
clear_lanes
# stale ロックは警告のみ
write_lock "$DEAD_PID"
run_hook "$(bash_json_at "echo x > README.md" "$REPO")"
assert_warn_only "(k) stale なロックでは Bash 書き込みも警告のみ（deny しない）"
clear_lock
# ロック無しでは正例が全件無音（走査はロックがあるときだけ払うコスト）
k_nolock_bad=0
for k_cmd in "$K_POS_1" "sed -i '' 's/a/b/' README.md" "tee README.md" "echo x > README.md" "rm README.md" \
  "python3 patch.py" "python3 missing.py" 'echo x > "$UNSET_VAR_FF_1710/x"' "$K_POS_UNTERM" "bash -c 'echo x > f'" \
  "true & touch README.md" 'eval "rm README.md"'; do
  run_hook "$(bash_json_at "$k_cmd" "$REPO")"
  if [ "$RC" -eq 0 ] && [ -z "$OUT" ]; then :; else k_nolock_bad=$((k_nolock_bad + 1)); bad "(k) ロック無しなのに出力あり: cmd=[$(printf '%s' "$k_cmd" | head -1)] out=[$OUT]"; fi
done
[ "$k_nolock_bad" -eq 0 ] && ok "(k) ロック無しでは Bash 書き込みの正例 12 件がすべて無音（判定不能形を含む）"
# 共有ライブラリが無いコピー: 走行中 + Bash コマンドは判定不能として deny、ロック無しは無音
# （heredoc 除去ヘルパ不在 / 書き込み走査ライブラリ不在の 2 通り）
K_COPY="$TEST_TMP/k-nohelper"
mkdir -p "$K_COPY/hooks" "$K_COPY/tests/lib"
cp "$TARGET" "$K_COPY/hooks/guard-review-in-flight.sh"
cp "$PLUGIN_ROOT/hooks/asdd-hook-gate.sh" "$K_COPY/hooks/"
cp "$PLUGIN_ROOT/hooks/asdd-feature.mjs" "$K_COPY/hooks/" 2>/dev/null || true
cp "$PLUGIN_ROOT/tests/lib/review-write-scan.sh" "$K_COPY/tests/lib/"
cp "$PLUGIN_ROOT/tests/lib/review-in-flight-judge.sh" "$K_COPY/tests/lib/"
K_COPY2="$TEST_TMP/k-noscanlib"
mkdir -p "$K_COPY2/hooks" "$K_COPY2/tests/lib"
cp "$TARGET" "$K_COPY2/hooks/guard-review-in-flight.sh"
cp "$PLUGIN_ROOT/hooks/asdd-hook-gate.sh" "$K_COPY2/hooks/"
cp "$PLUGIN_ROOT/hooks/asdd-feature.mjs" "$K_COPY2/hooks/" 2>/dev/null || true
cp "$PLUGIN_ROOT/tests/lib/heredoc-strip.sh" "$K_COPY2/tests/lib/"
cp "$PLUGIN_ROOT/tests/lib/review-in-flight-judge.sh" "$K_COPY2/tests/lib/"
for K_REQUIRED_COPY in "$K_COPY" "$K_COPY2"; do
  mkdir -p "$K_REQUIRED_COPY/scripts/lib"
  cp "$PLUGIN_ROOT/tests/lib/review-lane-scope.sh" "$K_REQUIRED_COPY/tests/lib/"
  cp "$PLUGIN_ROOT/scripts/lib/multi-agent-boundary.sh" "$K_REQUIRED_COPY/scripts/lib/"
done
write_lock "$LIVE_PID"
K_OUT="$(printf '%s' "$(bash_json_at "tee $TEST_OUT/x" "$REPO")" | bash "$K_COPY/hooks/guard-review-in-flight.sh" 2>/dev/null)"
case "$(printf '%s' "$K_OUT" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null)" in
  deny) ok "(k) heredoc 除去ヘルパが無いと走行中の Bash コマンドは判定不能として deny（ツリー外でも）" ;;
  *) bad "(k) ヘルパ不在で素通し: out=[$K_OUT]" ;;
esac
K_OUT="$(printf '%s' "$(bash_json_at "tee $TEST_OUT/x" "$REPO")" | bash "$K_COPY2/hooks/guard-review-in-flight.sh" 2>/dev/null)"
case "$(printf '%s' "$K_OUT" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' 2>/dev/null)" in
  *'走査ライブラリ'*) ok "(k) 書き込み走査ライブラリが無いと走行中の Bash コマンドは判定不能として deny（理由にライブラリの不在を出す）" ;;
  *) bad "(k) 走査ライブラリ不在で素通し / 理由が違う: out=[$K_OUT]" ;;
esac
K_OUT="$(printf '%s' "$(bash_json_at "git status" "$REPO")" | bash "$K_COPY2/hooks/guard-review-in-flight.sh" 2>/dev/null)"
case "$(printf '%s' "$K_OUT" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null)" in
  deny) ok "(k) 走査ライブラリ不在では走行中の read-only な git も判定不能として止まる（fail-closed の面は走行中の全 Bash）" ;;
  *) bad "(k) 走査ライブラリ不在で git status が素通し: out=[$K_OUT]" ;;
esac
clear_lock
K_OUT="$(printf '%s' "$(bash_json_at "tee $TEST_OUT/x" "$REPO")" | bash "$K_COPY/hooks/guard-review-in-flight.sh" 2>/dev/null)"
[ -z "$K_OUT" ] && ok "(k) ヘルパ不在でもロック無しは無音（fail-open 経路は変えない）" || bad "(k) ヘルパ不在 + ロック無しで出力: [$K_OUT]"
K_OUT="$(printf '%s' "$(bash_json_at "tee README.md" "$REPO")" | bash "$K_COPY2/hooks/guard-review-in-flight.sh" 2>/dev/null)"
[ -z "$K_OUT" ] && ok "(k) 走査ライブラリ不在でもロック無しは無音" || bad "(k) 走査ライブラリ不在 + ロック無しで出力: [$K_OUT]"
# 判定ライブラリが読めない回は、ロックが無くても許可側へ倒さない（判定できないまま通さない）。
J_COPY="$TEST_TMP/j-nojudge"
mkdir -p "$J_COPY/hooks" "$J_COPY/tests/lib"
cp "$TARGET" "$J_COPY/hooks/guard-review-in-flight.sh"
cp "$PLUGIN_ROOT/hooks/asdd-hook-gate.sh" "$J_COPY/hooks/"
cp "$PLUGIN_ROOT/hooks/asdd-feature.mjs" "$J_COPY/hooks/" 2>/dev/null || true
J_OUT="$(printf '%s' "$(bash_json_at "tee $TEST_OUT/x" "$REPO")" | bash "$J_COPY/hooks/guard-review-in-flight.sh" 2>/dev/null)"
case "$(printf '%s' "$J_OUT" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null)" in
  deny)
    case "$(printf '%s' "$J_OUT" | jq -r '.hookSpecificOutput.permissionDecisionReason // empty' 2>/dev/null)" in
      *'ファイルがありません'*) ok "(k) 判定ライブラリが無いとロック無しの書き込みも deny（許可側へ倒さない）" ;;
      *) bad "(k) 判定ライブラリ不在の理由が違う: [$J_OUT]" ;;
    esac
    ;;
  *) bad "(k) 判定ライブラリ不在で素通し: out=[$J_OUT]" ;;
esac
rm -f "$REPO/patch.py" "$REPO/read.py" "$REPO/fix.js" "$REPO/fix.sh" "$REPO/patch2"

# --- (k-arith) 算術展開 $(( ... )) の比較・シフト演算子はリダイレクトと誤読しない ---
_ka_sub_rc=0
(
  # shellcheck source=../../lib/review-write-scan.sh
  . "$PLUGIN_ROOT/tests/lib/review-write-scan.sh"
  _ka_fail=0
  _ka_check() { # <label> <want_rc: 1=allow, 0=deny> <cmd>
    local lbl="$1" want="$2" cmd="$3" rc
    ff_write_scan_init "$REPO" "$REPO" ".review-results .review-results-precheck" "$REPO" FF_REVIEW_LOCK_ACK
    if ff_write_scan "$cmd" ok "$cmd" ""; then rc=0; else rc=$?; fi
    if [ "$rc" -eq "$want" ]; then
      printf 'OK\t%s\n' "$lbl"
    else
      printf 'BAD\t%s (got rc=%s want=%s reason=%s)\n' "$lbl" "$rc" "$want" "$WRITE_REASON"
      _ka_fail=1
    fi
  }
  _ka_check "(k-arith) exit \$(( r1 > r2 ? r1 : r2 )) はツリー内書き込みと判定しない" 1 'exit $(( r1 > r2 ? r1 : r2 ))'
  _ka_check "(k-arith) echo \$(( a >= b )) はツリー内書き込みと判定しない" 1 'echo $(( a >= b ))'
  _ka_check "(k-arith) echo \$(( a >> 1 )) はツリー内書き込みと判定しない" 1 'echo $(( a >> 1 ))'
  _ka_check "(k-arith) 二重引用符内かつ括弧ネストの算術展開も誤判定しない" 1 'echo "$(( (a > b) ? (a >> 1) : (b >= 0) ))"'
  _ka_check "(k-arith) 同じ呼び出しにツリー内リダイレクトがあれば従来どおり deny" 0 'exit $(( a > b ? a : b )); echo x > README.md'
  _ka_check "(k-arith) \$( (cmd) > tracked ) はサブシェル内リダイレクトとして deny" 0 'echo $( (echo x) > README.md )'
  _ka_check "(k-arith) \$((cmd) > tracked)（空白なしサブシェル）もコマンド置換として deny" 0 'echo $((echo x) > README.md)'
  _ka_check "(k-arith) 算術展開内の \$(... > tracked) は入れ子走査で deny" 0 'exit $(( $(echo x > README.md) > 0 ))'
  _ka_check "(k-arith) 算術展開内のバッククォート書き込みも入れ子走査で deny" 0 'exit $(( `echo x > README.md` > 0 ))'
  _ka_check "(k-arith) 算術展開内の二重引用符付き置換が \")) \" を含んでも早期終端せず deny" 0 'echo $(( 1 + "$(echo "))" ; echo x > README.md; echo "((")" ))'
  _ka_check "(k-arith) 算術展開内の \${x:-\"'\"} の後の \$(... > tracked) も単一引用符誤認せず deny" 0 'x=1; echo $(( ${x:-"'\''"} + $(echo x > README.md; echo 1) ))'
  exit "$_ka_fail"
) > "$TEST_TMP/ka-arith.out" || _ka_sub_rc=$?
_ka_count=0
while IFS=$'\t' read -r _ka_st _ka_msg; do
  case "$_ka_st" in
    OK) ok "$_ka_msg"; _ka_count=$((_ka_count + 1)) ;;
    BAD) bad "$_ka_msg"; _ka_count=$((_ka_count + 1)) ;;
  esac
done < "$TEST_TMP/ka-arith.out"
rm -f "$TEST_TMP/ka-arith.out"
if [ "$_ka_sub_rc" -eq 0 ] && [ "$_ka_count" -eq 11 ]; then
  ok "(k-arith) サブシェル直接検査 11 件すべてが空振りせず完了した"
else
  bad "(k-arith) サブシェル直接検査が異常終了または件数不一致: rc=${_ka_sub_rc} count=${_ka_count} (expected 11)"
fi
write_lock "$LIVE_PID"
run_hook "$(bash_json_at 'exit $(( r1 > r2 ? r1 : r2 ))' "$REPO")"
assert_silent "(k-arith) hook 経由でも exit \$(( r1 > r2 ? r1 : r2 )) は走行中に無音で通過する"
run_hook "$(bash_json_at 'echo $( (echo x) > README.md )' "$REPO")"
[ "$DECISION" = "deny" ] && ok "(k-arith) hook 経由で \$( (echo x) > README.md ) は従来どおり deny" \
  || bad "(k-arith) hook 経由で \$( (echo x) > README.md ) が通過した: decision=[$DECISION]"
clear_lock

# suite-cases-end: bash-write-scan.sh
