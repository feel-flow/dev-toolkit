# shellcheck shell=bash
# pipefail-inherited: verify.sh が source する

# ---- ケース10: パイプ入力 grep -q* の再混入ガード -----------------------------
# ファイルを直接読む grep -q* は上流プロセスが無いため対象外。`tests/**/*.sh` の非コメント行に
# 「| grep -q*」があれば、早期終了で上流を SIGPIPE にする経路として fail-closed で検出する。
# 検査自身の正規表現は `[|]` と書き、自己検出を避ける。SKILL.md の bash コードブロック側は
# tests/skill-bash-blocks/verify.sh が担当する（対象・regex を広げるときは両側の整合を確認）。
echo
echo "== case 10: パイプ入力 grep -q* の再混入ガード =="
PIPE_GREP_Q_HITS=""
pipe_scan_files="$RUN_WORK/suite-shell-files"
if ! find "$TESTS_DIR" -type f -name '*.sh' -print0 >"$pipe_scan_files" || [ ! -s "$pipe_scan_files" ]; then
  bad "Bash ファイルの走査対象を列挙できない、または 0 件"
else
while IFS= read -r -d '' shell_file; do
  file_hits="$(
    awk '
      function check_logical_line(line, start_line) {
        if (line ~ /^[[:space:]]*#/) return
        if (line ~ /[|][[:space:]]*grep[[:space:]]+-q[[:alpha:]]*/) {
          print start_line ":" line
        }
      }
      {
        if (logical_line == "") {
          logical_line = $0
          start_line = FNR
        } else {
          logical_line = logical_line " " $0
        }
        if ($0 ~ /\\[[:space:]]*$/ || $0 ~ /[|][[:space:]]*$/) {
          sub(/\\[[:space:]]*$/, " ", logical_line)
          next
        }
        check_logical_line(logical_line, start_line)
        logical_line = ""
      }
      END {
        if (logical_line != "") {
          check_logical_line(logical_line, start_line)
        }
      }
    ' "$shell_file"
  )"
  if [ -n "$file_hits" ]; then
    PIPE_GREP_Q_HITS="${PIPE_GREP_Q_HITS}${shell_file}:
${file_hits}
"
  fi
done < "$pipe_scan_files"

if [ -z "$PIPE_GREP_Q_HITS" ]; then
  ok "tests/**/*.sh の非コメント行にパイプ入力の grep -q* が無い"
else
  bad "パイプ入力を早期終了する grep -q* が再混入した"
  printf '%s' "$PIPE_GREP_Q_HITS" | sed 's/^/    | /' >&2
fi
fi

# suite-cases-end: suite-pipe-grep.sh
