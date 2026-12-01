#!/usr/bin/env bash
#
# 実施したレビューの巡（Toolkit の巡回上限とは別の記録）。
# 書き手は scripts/record-conducted-review.sh。読み手は scripts/effort-report.sh。
#
# 置き場: `<git common dir>/ff-review-conducted/<ブランチの鍵>.tsv`
#   鍵は tests/lib/review-round-counter.sh の rr_sanitize（巡回上限と同じブランチ鍵）。
#   上限の記録（ff-review-rounds）は読まない・書かない。FF_REVIEW_ROUND_LIMIT=0 も見ない。
#
# 行: sha <TAB> source <TAB> epoch
#   sha は 7 桁以上の小文字 16 進。source は codex-cli / readonly / counter /
#   security-review / toolkit / other。同じ sha は出どころが違っても 1 巡。
#   ヘッダ `# ff-review-conducted v1`（2 行目に任意のメタ行 `# issue=<番号または->`）以外の
#   形は壊れている。壊れたファイルは書き換えない。
#
# bash 3.2 互換（連想配列・mapfile・=~ を使わない）。

RCD_HEADER="# ff-review-conducted v1"

case "${BASH_SOURCE[0]}" in
  */*) _rcd_here="${BASH_SOURCE[0]%/*}" ;;
  *) _rcd_here="." ;;
esac
RCD_COUNTER_LIB="${_rcd_here}/../../tests/lib/review-round-counter.sh"
RCD_BRANCH_ISSUE_LIB="${_rcd_here}/branch-issue.sh"

rcd_source_ok() { # <token>
  case "$1" in
    codex-cli | readonly | counter | security-review | toolkit | other) return 0 ;;
  esac
  return 1
}

# 巡回カウンタのライブラリ（rr_sanitize / rr_git_common_dir / rr_is_integration_branch / rr_shq）。
# 読めなければ rc 1。すでに関数がある回は source し直さない。
rcd_ensure_counter() {
  if [ "$(type -t rr_sanitize 2>/dev/null)" = "function" ] \
    && [ "$(type -t rr_git_common_dir 2>/dev/null)" = "function" ] \
    && [ "$(type -t rr_is_integration_branch 2>/dev/null)" = "function" ]; then
    return 0
  fi
  [ -r "$RCD_COUNTER_LIB" ] || return 1
  # shellcheck source=../../tests/lib/review-round-counter.sh
  . "$RCD_COUNTER_LIB" || return 1
  [ "$(type -t rr_git_common_dir 2>/dev/null)" = "function" ] || return 1
  return 0
}

# ブランチ名から Issue 番号を確定する（正本は lib/branch-issue.sh）。読めなければ rc 1。
rcd_branch_issue() { # <branch>
  if [ "$(type -t ff_branch_issue 2>/dev/null)" != "function" ]; then
    [ -r "$RCD_BRANCH_ISSUE_LIB" ] || return 1
    # shellcheck source=branch-issue.sh
    . "$RCD_BRANCH_ISSUE_LIB" || return 1
    [ "$(type -t ff_branch_issue 2>/dev/null)" = "function" ] || return 1
  fi
  ff_branch_issue "$1"
}

rcd_store_dir() { # <repo root>
  local c
  rcd_ensure_counter || return 1
  c="$(rr_git_common_dir "$1")" || return 1
  printf '%s/ff-review-conducted' "$c"
}

# 記録を読む。RCD_HEADS（改行区切りの異なる sha）/ RCD_COUNT / RCD_ISSUE（メタ行の番号・-・空）を設定。
# 書式違反・symlink・非通常ファイルは rc 1。
# ヘッダだけのファイルは 0 件として rc 0（欠測と区別する。書き手はヘッダだけを作らない）。
rcd_read() { # <file>
  local out first
  RCD_HEADS=""
  RCD_COUNT=0
  RCD_ISSUE=""
  [ -f "$1" ] && [ ! -L "$1" ] && [ -r "$1" ] || return 1
  out="$(LC_ALL=C awk -v hdr="$RCD_HEADER" '
    function hex7(s) { return s ~ /^[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]+$/ }
    function src_ok(s) {
      return s == "codex-cli" || s == "readonly" || s == "counter" || s == "security-review" || s == "toolkit" || s == "other"
    }
    NR == 1 { if ($0 != hdr) { bad = 1; exit } next }
    NR == 2 && /^# issue=/ {
      val = substr($0, 9)
      if (val ~ /^([0-9]+|-)$/) { issue = val; next }
      bad = 1; exit
    }
    /^[[:space:]]*$/ { next }
    {
      if (split($0, f, "\t") != 3 || !hex7(f[1]) || !src_ok(f[2]) || f[3] !~ /^[0-9]+$/) { bad = 1; exit }
      if (!(f[1] in seen)) { seen[f[1]] = 1; heads[++nh] = f[1] }
    }
    END {
      if (NR == 0) bad = 1
      if (bad) exit 3
      printf "__issue=%s\n", issue
      for (i = 1; i <= nh; i++) print heads[i]
    }' < "$1" 2>/dev/null)" || return 1
  first="$(printf '%s\n' "$out" | sed -n '1p')"
  case "$first" in
    __issue=*) RCD_ISSUE="${first#__issue=}" ;;
    *) return 1 ;;
  esac
  RCD_HEADS="$(printf '%s\n' "$out" | sed '1d')"
  RCD_COUNT=0
  if [ -n "$RCD_HEADS" ]; then
    RCD_COUNT="$(printf '%s\n' "$RCD_HEADS" | LC_ALL=C awk 'NF { n++ } END { print n + 0 }')" || return 1
  fi
  case "$RCD_COUNT" in
    '' | *[!0-9]*) return 1 ;;
  esac
  return 0
}
