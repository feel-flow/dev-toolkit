# shellcheck shell=bash
# shellcheck disable=SC2034,SC2154
# pipefail-inherited: verify.sh が set -euo pipefail の下で source する

echo
echo "== case 56: 大量出力の標準出力書き込みエラー（EINTR 等）でも集計と鮮度記録を完走する =="

if ! command -v git >/dev/null 2>&1; then
  bad "case 56: git が無いため標準出力書き込み耐性の検証を実行できない"
else
_c56_fx="$RUN_WORK/ff-stdout-write"
rm -rf "$_c56_fx"
mkdir -p "$_c56_fx/repo/tests/s1" "$_c56_fx/repo/tests/s2" "$_c56_fx/repo/tests/f1" \
  "$_c56_fx/repo/tests/lib" "$_c56_fx/repo/scripts"

# 56-A: ff-stdout-write-block 単体 — 一過性 EINTR は再試行で回復し、恒久失敗は 1 回だけ警告して rc=0
_c56_blk="$_c56_fx/stdout-block.sh"
awk '/^# >>> ff-stdout-write-block/{f=1} f{print} /^# <<< ff-stdout-write-block/{exit}' "$RUNNER" > "$_c56_blk"
if [ ! -s "$_c56_blk" ] || ! grep -qF 'ff_stdout_write()' "$_c56_blk" || ! grep -qF 'ff_stdout_note_error()' "$_c56_blk"; then
  bad "56-A: run-all.sh から ff-stdout-write-block を抽出できなかった"
else
  _c56_a1_cnt="$_c56_fx/a1.cnt"
  _c56_a1_out="$_c56_fx/a1.out"
  _c56_a1_err="$_c56_fx/a1.err"
  printf '0\n' > "$_c56_a1_cnt"
  if bash -euo pipefail -c '
    . "$1"
    CNT_FILE="$2"
    printf() {
      case "${1:-}" in
        "\\n") builtin printf "$@"; return $? ;;
      esac
      local c
      c="$(cat "$CNT_FILE")"
      c=$((c + 1))
      builtin printf "%s\n" "$c" > "$CNT_FILE"
      if [ "$c" -eq 1 ]; then
        builtin printf "PARTIAL-"
        builtin printf "printf: write error: Interrupted system call\n" >&2
        return 1
      fi
      builtin printf "$@"
    }
    ff_stdout_write "PAYLOAD-RECOVERED-LINE"
    builtin printf "ERR=%s WARN=%s\n" "$STDOUT_WRITE_ERRORS" "$STDOUT_WRITE_WARNED" >&2
  ' _ "$_c56_blk" "$_c56_a1_cnt" > "$_c56_a1_out" 2> "$_c56_a1_err"; then
    _c56_a1_rc=0
  else
    _c56_a1_rc=$?
  fi
  if [ "$_c56_a1_rc" -eq 0 ] \
      && grep -qxF 'PAYLOAD-RECOVERED-LINE' "$_c56_a1_out" \
      && [ "$(cat "$_c56_a1_cnt")" = "2" ] \
      && grep -qF 'ERR=0 WARN=0' "$_c56_a1_err"; then
    ok "56-A: 一過性 EINTR（部分書き込み後）は新しい行頭から再試行して全量出力・回復する（警告なし・rc=0）"
  else
    bad "56-A: 一過性 EINTR の再試行回復が不正（rc=${_c56_a1_rc} cnt=$(cat "$_c56_a1_cnt" 2>/dev/null) out=$(cat "$_c56_a1_out" 2>/dev/null) err=$(cat "$_c56_a1_err" 2>/dev/null)）"
  fi

  _c56_a2_cnt="$_c56_fx/a2.cnt"
  _c56_a2_err="$_c56_fx/a2.err"
  printf '0\n' > "$_c56_a2_cnt"
  if bash -euo pipefail -c '
    . "$1"
    CNT_FILE="$2"
    printf() {
      case "${1:-}:${2:-}" in
        *:⚠️*) builtin printf "$@" ;;
        *)
          local c
          c="$(cat "$CNT_FILE")"
          c=$((c + 1))
          builtin printf "%s\n" "$c" > "$CNT_FILE"
          return 1
          ;;
      esac
    }
    ff_stdout_write "PERSISTENT-FAIL-1"
    ff_stdout_write "PERSISTENT-FAIL-2"
    builtin printf "ERR=%s WARN=%s\n" "$STDOUT_WRITE_ERRORS" "$STDOUT_WRITE_WARNED" >&2
  ' _ "$_c56_blk" "$_c56_a2_cnt" >/dev/null 2> "$_c56_a2_err"; then
    _c56_a2_rc=0
  else
    _c56_a2_rc=$?
  fi
  _c56_a2_wcnt="$(grep -cF '標準出力への書き込みに失敗しました（rc=1）' "$_c56_a2_err" || true)"
  if [ "$_c56_a2_rc" -eq 0 ] \
      && [ "$(cat "$_c56_a2_cnt")" = "6" ] \
      && [ "$_c56_a2_wcnt" -eq 1 ] \
      && grep -qF 'ERR=2 WARN=1' "$_c56_a2_err"; then
    ok "56-A: 恒久書き込み失敗は最大 3 回試行（初回 1 回＋再試行 2 回）後に stderr へ 1 回だけ rc=1 を警告して継続する"
  else
    bad "56-A: 恒久失敗の挙動が不正（rc=${_c56_a2_rc} cnt=$(cat "$_c56_a2_cnt" 2>/dev/null) wcnt=${_c56_a2_wcnt} err=$(cat "$_c56_a2_err" 2>/dev/null)）"
  fi

  # 56-A3: ff_emit_summary_head の途中行（suites:）が部分書き込み後に 1 回 EINTR 失敗しても新しい行頭から再試行し機械判定行を保つ
  _c56_sum_blk="$_c56_fx/summary-block.sh"
  awk '/^# >>> ff-summary-head-block/{f=1} f{print} /^# <<< ff-summary-head-block/{exit}' "$RUNNER" > "$_c56_sum_blk"
  _c56_a3_cnt="$_c56_fx/a3.cnt"
  _c56_a3_out="$_c56_fx/a3.out"
  _c56_a3_err="$_c56_fx/a3.err"
  printf '0\n' > "$_c56_a3_cnt"
  if bash -euo pipefail -c '
    . "$1"
    . "$2"
    CNT_FILE="$3"
    FF_SELF_FINGERPRINT_START=""
    SCRIPTS=(a b) PASSED=(a b) FAILED=() SKIPPED=() NOT_RUN=()
    CHECKS_SKIPPED_TOTAL=0 CHECKS_SKIPPED=()
    echo() {
      case "${1:-}" in
        "suites: "*)
          local c
          c="$(cat "$CNT_FILE")"
          c=$((c + 1))
          builtin printf "%s\n" "$c" > "$CNT_FILE"
          if [ "$c" -eq 1 ]; then
            builtin printf "sui"
            return 1
          fi
          ;;
      esac
      builtin echo "$@"
    }
    ff_emit_summary_head
    builtin printf "ERR=%s WARN=%s\n" "$STDOUT_WRITE_ERRORS" "$STDOUT_WRITE_WARNED" >&2
  ' _ "$_c56_blk" "$_c56_sum_blk" "$_c56_a3_cnt" > "$_c56_a3_out" 2> "$_c56_a3_err"; then
    _c56_a3_rc=0
  else
    _c56_a3_rc=$?
  fi
  if [ "$_c56_a3_rc" -eq 0 ] \
      && [ "$(cat "$_c56_a3_cnt")" = "2" ] \
      && grep -qxF 'suites: total=2 run=2 passed=2 failed=0 skipped=0 not-run=0' "$_c56_a3_out" \
      && grep -qF 'ERR=0 WARN=0' "$_c56_a3_err"; then
    ok "56-A3: ff_emit_summary_head の途中行（suites:）が部分書き込み後に失敗しても行頭から再試行し ^suites: 行を保つ"
  else
    bad "56-A3: ff_emit_summary_head の途中行再試行に失敗（rc=${_c56_a3_rc} cnt=$(cat "$_c56_a3_cnt" 2>/dev/null) out=$(cat "$_c56_a3_out" 2>/dev/null) err=$(cat "$_c56_a3_err" 2>/dev/null)）"
  fi
fi

# 56-B〜56-D 用 fixture リポジトリ構築
cp "$RUNNER" "$_c56_fx/repo/tests/run-all.sh"
cp "$TESTS_DIR/lib/gate-in-flight.sh" "$_c56_fx/repo/tests/lib/gate-in-flight.sh"
if [ -f "$TESTS_DIR/lib/utf8-locale.sh" ]; then
  cp "$TESTS_DIR/lib/utf8-locale.sh" "$_c56_fx/repo/tests/lib/utf8-locale.sh"
fi
cp "$TESTS_DIR/../scripts/record-gate-head.sh" "$_c56_fx/repo/scripts/record-gate-head.sh"

printf '%s\n' \
  '#!/usr/bin/env bash' \
  ': > "${C56_SENTINEL_DIR:?}/s1.ran"' \
  'awk '\''BEGIN { for (i = 0; i < 400; i++) printf "S1-LINE-%04d-0123456789abcdef0123456789abcdef0123456789abcdef\n", i }'\''' \
  'exit 0' > "$_c56_fx/repo/tests/s1/verify.sh"
printf '%s\n' \
  '#!/usr/bin/env bash' \
  ': > "${C56_SENTINEL_DIR:?}/s2.ran"' \
  'awk '\''BEGIN { for (i = 0; i < 400; i++) printf "S2-LINE-%04d-0123456789abcdef0123456789abcdef0123456789abcdef\n", i }'\''' \
  'exit 0' > "$_c56_fx/repo/tests/s2/verify.sh"
printf '%s\n' \
  '#!/usr/bin/env bash' \
  ': > "${C56_SENTINEL_DIR:?}/f1.ran"' \
  'echo "F1-INTENTIONAL-FAIL"' \
  'exit 1' > "$_c56_fx/repo/tests/f1/verify.sh"
chmod +x "$_c56_fx/repo/tests/s1/verify.sh" "$_c56_fx/repo/tests/s2/verify.sh" "$_c56_fx/repo/tests/f1/verify.sh"

_dg_git -C "$_c56_fx/repo" init -q . >/dev/null 2>&1 || true
_dg_git -C "$_c56_fx/repo" add -A >/dev/null 2>&1 || true
_dg_git -C "$_c56_fx/repo" commit -qm "c56-init" >/dev/null 2>&1 || true
_c56_head="$(git -C "$_c56_fx/repo" rev-parse HEAD)"

# 56-B: fd 1 を読み取り専用に開き、ランナー起動後の書き込みをカーネルに拒否させる。
# fd 1 を閉じて渡すと、起動時に再利用されて書き込みが成功する環境がある。
for _c56_jobs in 1 2; do
  _c56_rec="$_c56_fx/rec-j${_c56_jobs}.env"
  _c56_err="$_c56_fx/err-j${_c56_jobs}.log"
  rm -f "$_c56_fx/s1.ran" "$_c56_fx/s2.ran" "$_c56_rec" "$_c56_err"
  if env -u FF_RUN_ALL_NESTED -u FF_RUN_ALL_FAST -u FF_RUN_ALL_FULL -u FF_RUN_ALL_ALLOW_SKIP -u FF_RUN_ALL_CHANGED -u FF_RUN_ALL_ALLOW_DIRTY \
    -u FF_RUN_ALL_WAIT -u FF_RUN_ALL_WAIT_MAX_SECONDS \
    FF_RUN_ALL_ALLOW_DIRTY=1 FF_RUN_ALL_JOBS="$_c56_jobs" \
    FF_GATE_RECORD=1 FF_GATE_RECORD_FILE="$_c56_rec" \
    C56_SENTINEL_DIR="$_c56_fx" \
    bash "$_c56_fx/repo/tests/run-all.sh" \
      "$_c56_fx/repo/tests/s1/verify.sh" \
      "$_c56_fx/repo/tests/s2/verify.sh" 1</dev/null 2>"$_c56_err"; then
    _c56_rc=0
  else
    _c56_rc=$?
  fi
  _c56_wcnt="$(grep -cF '標準出力への書き込みに失敗しました' "$_c56_err" || true)"
  if [ "$_c56_rc" -eq 0 ] \
      && [ -e "$_c56_fx/s1.ran" ] && [ -e "$_c56_fx/s2.ran" ] \
      && [ "$_c56_wcnt" -eq 1 ] \
      && [ -s "$_c56_rec" ] \
      && grep -qF "COMMIT=${_c56_head}" "$_c56_rec" \
      && grep -qF 'STATUS=partial' "$_c56_rec" \
      && grep -qxF 'SUITES=s1 s2' "$_c56_rec" \
      && grep -qF 'RESULT=passed=2 failed=0 skipped=0 not-run=0' "$_c56_rec"; then
    ok "56-B(jobs=${_c56_jobs}): 読み取り専用 stdout 下でも全 suite 完走し rc=0・警告 1 回・gate-record 書込み完了"
  else
    bad "56-B(jobs=${_c56_jobs}): 読み取り専用 stdout 下の完走に失敗（rc=${_c56_rc} s1=$([ -e "$_c56_fx/s1.ran" ] && echo y || echo n) s2=$([ -e "$_c56_fx/s2.ran" ] && echo y || echo n) wcnt=${_c56_wcnt} rec=$(cat "$_c56_rec" 2>/dev/null || echo MISSING)）"
  fi
done

# 56-C1: 失敗 suite は stdout への書き込みに失敗しても rc=1 と STATUS=fail で fail-closed（後続 suite も実行）
_c56_rec="$_c56_fx/rec-fail.env"
_c56_err="$_c56_fx/err-fail.log"
rm -f "$_c56_fx/f1.ran" "$_c56_fx/s2.ran" "$_c56_rec" "$_c56_err"
if env -u FF_RUN_ALL_NESTED -u FF_RUN_ALL_FAST -u FF_RUN_ALL_FULL -u FF_RUN_ALL_ALLOW_SKIP -u FF_RUN_ALL_CHANGED -u FF_RUN_ALL_ALLOW_DIRTY \
  -u FF_RUN_ALL_WAIT -u FF_RUN_ALL_WAIT_MAX_SECONDS \
  FF_RUN_ALL_ALLOW_DIRTY=1 FF_RUN_ALL_JOBS=2 \
  FF_GATE_RECORD=1 FF_GATE_RECORD_FILE="$_c56_rec" \
  C56_SENTINEL_DIR="$_c56_fx" \
  bash "$_c56_fx/repo/tests/run-all.sh" \
    "$_c56_fx/repo/tests/f1/verify.sh" \
    "$_c56_fx/repo/tests/s2/verify.sh" 1</dev/null 2>"$_c56_err"; then
  _c56_rc=0
else
  _c56_rc=$?
fi
if [ "$_c56_rc" -eq 1 ] \
    && [ -e "$_c56_fx/f1.ran" ] && [ -e "$_c56_fx/s2.ran" ] \
    && [ -s "$_c56_rec" ] \
    && grep -qF 'STATUS=fail' "$_c56_rec" \
    && grep -qF 'RESULT=passed=1 failed=1 skipped=0 not-run=0' "$_c56_rec"; then
  ok "56-C1: 読み取り専用 stdout 下で失敗 suite を含むと後続も完走しつつ rc=1・STATUS=fail で fail-closed"
else
  bad "56-C1: 失敗 suite の fail-closed が崩れた（rc=${_c56_rc} f1=$([ -e "$_c56_fx/f1.ran" ] && echo y || echo n) s2=$([ -e "$_c56_fx/s2.ran" ] && echo y || echo n) rec=$(cat "$_c56_rec" 2>/dev/null || echo MISSING)）"
fi

# 56-C2: 不在 suite（not-run）は stdout への書き込みに失敗しても rc=1 と STATUS=fail で fail-closed
_c56_rec="$_c56_fx/rec-notrun.env"
_c56_err="$_c56_fx/err-notrun.log"
rm -f "$_c56_fx/s1.ran" "$_c56_rec" "$_c56_err"
if env -u FF_RUN_ALL_NESTED -u FF_RUN_ALL_FAST -u FF_RUN_ALL_FULL -u FF_RUN_ALL_ALLOW_SKIP -u FF_RUN_ALL_CHANGED -u FF_RUN_ALL_ALLOW_DIRTY \
  -u FF_RUN_ALL_WAIT -u FF_RUN_ALL_WAIT_MAX_SECONDS \
  FF_RUN_ALL_ALLOW_DIRTY=1 FF_RUN_ALL_JOBS=1 \
  FF_GATE_RECORD=1 FF_GATE_RECORD_FILE="$_c56_rec" \
  C56_SENTINEL_DIR="$_c56_fx" \
  bash "$_c56_fx/repo/tests/run-all.sh" \
    "$_c56_fx/repo/tests/s1/verify.sh" \
    "$_c56_fx/repo/tests/missing/verify.sh" 1</dev/null 2>"$_c56_err"; then
  _c56_rc=0
else
  _c56_rc=$?
fi
if [ "$_c56_rc" -eq 1 ] \
    && [ -e "$_c56_fx/s1.ran" ] \
    && [ -s "$_c56_rec" ] \
    && grep -qF 'STATUS=fail' "$_c56_rec" \
    && grep -qF 'not-run=1' "$_c56_rec"; then
  ok "56-C2: 読み取り専用 stdout 下で不在 suite を含むと rc=1・STATUS=fail・not-run=1 で fail-closed"
else
  bad "56-C2: 不在 suite の fail-closed が崩れた（rc=${_c56_rc} rec=$(cat "$_c56_rec" 2>/dev/null || echo MISSING)）"
fi

# 56-D: ff_stdout_write "$FF_SUITE_OUTPUT" を素の printf へ戻すと書き込み失敗で途中終了し gate-record が失われる
_c56_mut="$_c56_fx/repo/tests/run-all.mut.sh"
awk '
  /^  ff_stdout_write "\$FF_SUITE_OUTPUT"$/ {
    print "  printf '\''%s\\n'\'' \"$FF_SUITE_OUTPUT\""
    next
  }
  { print }
' "$_c56_fx/repo/tests/run-all.sh" > "$_c56_mut"
if cmp -s "$_c56_fx/repo/tests/run-all.sh" "$_c56_mut"; then
  bad "56-D: 素の printf への戻し変異がアンカーに一致しなかった"
else
  _c56_rec="$_c56_fx/rec-mut.env"
  _c56_err="$_c56_fx/err-mut.log"
  rm -f "$_c56_fx/s1.ran" "$_c56_fx/s2.ran" "$_c56_rec" "$_c56_err"
  if env -u FF_RUN_ALL_NESTED -u FF_RUN_ALL_FAST -u FF_RUN_ALL_FULL -u FF_RUN_ALL_ALLOW_SKIP -u FF_RUN_ALL_CHANGED -u FF_RUN_ALL_ALLOW_DIRTY \
    -u FF_RUN_ALL_WAIT -u FF_RUN_ALL_WAIT_MAX_SECONDS \
    FF_RUN_ALL_ALLOW_DIRTY=1 FF_RUN_ALL_JOBS=1 \
    FF_GATE_RECORD=1 FF_GATE_RECORD_FILE="$_c56_rec" \
    C56_SENTINEL_DIR="$_c56_fx" \
    bash "$_c56_mut" \
      "$_c56_fx/repo/tests/s1/verify.sh" \
      "$_c56_fx/repo/tests/s2/verify.sh" 1</dev/null 2>"$_c56_err"; then
    _c56_rc=0
  else
    _c56_rc=$?
  fi
  if [ "$_c56_rc" -ne 0 ] && [ -e "$_c56_fx/s1.ran" ] && [ ! -e "$_c56_fx/s2.ran" ] && [ ! -e "$_c56_rec" ]; then
    ok "56-D: 素の printf へ戻した変異は s1 実行後の書き込み失敗で rc=${_c56_rc} 途中終了し後続 suite と gate-record が欠落（56-B の対照）"
  else
    bad "56-D: 変異対照が障害を再現しなかった（rc=${_c56_rc} s1=$([ -e "$_c56_fx/s1.ran" ] && echo y || echo n) s2=$([ -e "$_c56_fx/s2.ran" ] && echo y || echo n) rec=$([ -e "$_c56_rec" ] && echo y || echo n)）"
  fi
fi

rm -rf "$_c56_fx"
fi

# case 58: 一時領域配下リポジトリルートの起動ガード（Issue `#3070` / OBS-507）
suite_cases_source "$SCRIPT_DIR/cases" tmpdir-root-guard.sh

# suite-cases-end: startup-output-and-root.sh
