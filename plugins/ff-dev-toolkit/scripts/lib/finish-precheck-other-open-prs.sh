#!/usr/bin/env bash
# finish.sh の precheck 構成ファイル（同じ Issue を参照する別の open PR の一覧出力）。
# finish-precheck.sh と同じく入口が検査して source する。関数の定義だけを置き、読み込み完了は末尾の sentinel で確認する。
# bash 3.2 互換。照会失敗・打ち切り・不正要素・REST 部分照合は「未確認」と明示し、0 件として黙って通さない。
# pipefail-inherited: finish.sh が set -uo pipefail の下で source する

if [[ "${_finish_precheck_loading:-}" != "1" ]]; then
  echo "finish-precheck-other-open-prs.sh は finish.sh precheck から読み込んでください" >&2
  exit 2
fi

# 同じ Issue を参照する別の open PR を照会する上限件数。
# 上限に達した回は取りこぼしの恐れがあるため「未確認」として報告する（検出済み PR は隠さず出す）。
_FF_OTHER_OPEN_PRS_LIMIT=100

# 制御文字（ANSI / C0 / C1 / 改行 / タブ）を落とし、空白を 1 個へ畳んで前後を削る。
# max_bytes > 0 のときは UTF-8 境界を壊さず最大 max_bytes バイトで切り詰める（エラー文の要約用）。
ff_precheck_other_prs_sanitize() { # <text> [max_bytes]
  local text="${1-}" max="${2:-0}"
  printf '%s\n' "$text" | LC_ALL=C awk -v max="$max" '
    {
      s = $0
      gsub(/\r/, "", s)
      gsub(/\033\[[0-9;?]*[@-~]/, "", s)
      gsub(/\033\][^\007\033]*(\007|\033\\)/, "", s)
      gsub(/\302[\200-\237]/, " ", s)
      gsub(/[\001-\037\177]/, " ", s)
      out = (out == "" ? s : out " " s)
    }
    END {
      gsub(/[ \t]+/, " ", out)
      sub(/^ /, "", out)
      sub(/ $/, "", out)
      if (max > 0 && length(out) > max) {
        cut = max
        while (cut > 0) {
          b = substr(out, cut + 1, 1)
          if (b == "" || b !~ /[\200-\277]/) break
          cut--
        }
        out = substr(out, 1, cut) "..."
      }
      printf "%s", out
    }
  '
}

# TARGET_REPO_URL（https://<host>/<owner>/<repo>）から gh --repo 形式を取り出す。
# github.com は owner/repo、GHES 等の別ホストは host/owner/repo（ホスト情報を落とさない）。
ff_precheck_repo_arg_from_url() { # <target_repo> [target_repo_url]
  local target_repo="$1" repo_url="${2:-}" rest="" host="" host_l=""
  case "$repo_url" in
    https://*|http://*)
      rest="${repo_url#*://}"
      host="${rest%%/*}"
      host_l="$(printf '%s' "$host" | tr '[:upper:]' '[:lower:]')"
      if [[ -n "$host" && "$host_l" != "github.com" ]]; then
        printf '%s/%s' "$host" "$target_repo"
        return 0
      fi ;;
  esac
  printf '%s' "$target_repo"
}

# REST API の open PR 一覧（1 ページ最大 100 件）を gh pr list と同形の配列へ正規化する。
# 注意: REST pulls API はサイドバーの手動リンク（closingIssuesReferences）を返さないため、
# 呼び出し側は検出結果を出しつつ OTHER_OPEN_PRS_STATUS=unverified とする。
ff_precheck_rest_open_prs() { # <repo_spec> <cwd> <err_file>
  local repo_spec="$1" cwd="$2" err_file="$3" raw="" endpoint=""
  if ! ff_gh_resolve_repo "$repo_spec" "$cwd"; then
    printf '%s\n' "リポジトリ（owner/repo）を解決できないため REST API で open PR 一覧を取得できません" >"$err_file"
    return 1
  fi
  endpoint="repos/${_ff_gh_resolved_repo}/pulls?state=open&sort=created&direction=desc&per_page=${_FF_OTHER_OPEN_PRS_LIMIT}&page=1"
  if ! raw="$(_ff_gh_api "$endpoint" "$err_file")"; then
    return 1
  fi
  if ! printf '%s' "$raw" | jq -e 'type == "array"' >/dev/null 2>&1; then
    printf '%s\n' "REST API の open PR 一覧応答が配列ではありません" >"$err_file"
    return 1
  fi
  printf '%s' "$raw" | jq -c '
    [ .[] |
      if type == "object" and (.number | type) == "number" then
        {
          number: .number,
          title: (if has("title") then .title else "" end),
          body: (if has("body") then .body else "" end),
          headRefName: (.head.ref // ""),
          closingIssuesReferences: []
        }
      else error("invalid rest pr element") end
    ]
  ' 2>"$err_file" || return 1
}

# open PR 一覧 JSON の要素スキーマを検証し、配列長を stdout へ返す。
# 配列でない・number 欠落・title/body/headRefName の型不正・closingIssuesReferences 配列不正は失敗（rc 1）。
ff_precheck_validate_open_prs_json() { # <open_prs_json_file>
  jq -ej '
    if type != "array" then error("not-array")
    elif all(.[];
      (type == "object")
      and ((.number | type) == "number" and (.number | floor) == .number and .number > 0)
      and ((.title == null) or ((.title | type) == "string"))
      and ((.body == null) or ((.body | type) == "string"))
      and ((.headRefName == null) or ((.headRefName | type) == "string"))
      and ((.closingIssuesReferences == null) or (
        ((.closingIssuesReferences | type) == "array")
        and all(.closingIssuesReferences[]; type == "object")
      ))
    ) then length
    else error("invalid-element") end
  ' "$1" 2>/dev/null
}

# open PR 配列の JSON ファイルと対象 Issue 一覧ファイル（lowercase owner/repo#N、1 行 1 件）から、
# 自分（self_pr）を除く一致 PR を `<pr_num>\t<issues_csv>\t<head>\t<title>` で stdout へ出力する。
ff_precheck_match_other_open_prs() { # <open_prs_json_file> <self_pr> <repo_lower> <targets_file>
  local json_file="$1" self_pr="$2" repo_l="$3" targets_file="$4"
  local stream_file=""
  stream_file="$(mktemp)" || return 1
  if ! jq -r --arg self "$self_pr" --arg repo "$repo_l" '
    def scrub($max):
      if type == "string" then
        gsub("\u001b\\[[0-9;?]*[@-~]|\u001b\\][^\u0007\u001b]*(\u0007|\u001b\\\\)"; "")
        | gsub("[\u0000-\u001f\u007f-\u009f]"; " ")
        | gsub("[ \t]+"; " ")
        | sub("^ "; "") | sub(" $"; "")
        | if ($max > 0 and length > $max) then .[0:$max] + "…" else . end
      else "" end;
    select(type == "array")
    | .[]
    | select((.number | tostring) != $self)
    | (.number | tostring) as $num
    | (
        ("META\t" + $num + "\t" + ((.headRefName // "") | scrub(0)) + "\t" + ((.title // "") | scrub(80))),
        ((.closingIssuesReferences // [])[]?
          | if (.url | type) == "string" and (.url | test("/issues/[0-9]+$")) then
              "CLOSING\t" + $num + "\t" + (.url | sub("^https?://[^/]+/"; "") | sub("/issues/"; "#") | ascii_downcase)
            elif (.number | type) == "number" then
              "CLOSING\t" + $num + "\t" + $repo + "#" + (.number | tostring)
            else empty end),
        ("TITLE\t" + $num + "\t" + ((.title // "") | gsub("[\r\n\t]+"; " "))),
        ("BODY_BEGIN\t" + $num),
        (((.body // "") | gsub("\r"; "") | split("\n"))[] | "BODY\t" + $num + "\t" + .),
        ("BODY_END\t" + $num)
      )
  ' "$json_file" >"$stream_file" 2>/dev/null; then
    rm -f "$stream_file"
    return 1
  fi

  local matched_raw=""
  matched_raw="$(LC_ALL=C awk -v repo="$repo_l" -v tfile="$targets_file" '
    BEGIN {
      FS = "\t"
      n_targets = 0
      while ((getline line < tfile) > 0) {
        sub(/\r$/, "", line)
        if (line != "" && !(line in is_target)) {
          is_target[line] = 1
          n_targets++
          target_ord[n_targets] = line
        }
      }
      close(tfile)
      in_fence = 0; fence_ch = ""; fence_len = 0; in_comment = 0
    }
    function isw(c) { return (c ~ /[a-z0-9_]/) }
    function isrepo(c) { return (c ~ /[a-z0-9._-]/) }
    function add_hit(num, tok) {
      if (!(tok in is_target)) return
      if (!((num SUBSEP tok) in hit_seen)) {
        hit_seen[num, tok] = 1
        pr_hit[num] = 1
      }
    }
    function branch_issue(br,    pos, rest, digits, i, c) {
      pos = index(br, "/#")
      if (pos == 0) return ""
      rest = substr(br, pos + 2)
      digits = ""
      for (i = 1; i <= length(rest); i++) {
        c = substr(rest, i, 1)
        if (c ~ /[0-9]/) digits = digits c
        else if (c == "-") return (digits != "" ? repo "#" digits : "")
        else return ""
      }
      return ""
    }
    # 開始バッククォート列と同じ長さの閉じバッククォート列までをインラインコードとして位置を返す（未閉鎖は 0）。
    function find_code_span_end(raw, start, n,    bt, j, u) {
      bt = 0
      while (start + bt <= n && substr(raw, start + bt, 1) == "`") bt++
      j = start + bt
      while (j <= n) {
        if (substr(raw, j, 1) == "`") {
          u = 0
          while (j + u <= n && substr(raw, j + u, 1) == "`") u++
          if (u == bt) return j + u - 1
          j += u
          continue
        }
        j++
      }
      return 0
    }
    # HTML コメントだけを除き、インラインコードのバッククォートはそのまま保つ（フェンス判定を壊さないため）。
    function take_visible(raw,    i, n, out, rest, c, endp, bt) {
      out = ""
      i = 1
      n = length(raw)
      while (i <= n) {
        if (in_comment) {
          rest = substr(raw, i)
          if (substr(rest, 1, 3) == "-->") { in_comment = 0; i += 3; continue }
          i++
          continue
        }
        c = substr(raw, i, 1)
        if (c == "`") {
          endp = find_code_span_end(raw, i, n)
          if (endp > 0) {
            out = out substr(raw, i, endp - i + 1)
            i = endp + 1
            continue
          }
          bt = 0
          while (i + bt <= n && substr(raw, i + bt, 1) == "`") bt++
          out = out substr(raw, i, bt)
          i += bt
          continue
        }
        rest = substr(raw, i)
        if (substr(rest, 1, 4) == "<!--") { in_comment = 1; i += 4; continue }
        out = out c
        i++
      }
      return out
    }
    function strip_inline_code(raw,    i, n, out, c, endp, bt) {
      out = ""
      i = 1
      n = length(raw)
      while (i <= n) {
        c = substr(raw, i, 1)
        if (c == "`") {
          endp = find_code_span_end(raw, i, n)
          if (endp > 0) {
            out = out " "
            i = endp + 1
            continue
          }
          bt = 0
          while (i + bt <= n && substr(raw, i + bt, 1) == "`") bt++
          out = out substr(raw, i, bt)
          i += bt
          continue
        }
        out = out c
        i++
      }
      return out
    }
    function parse_issue_url_at(num, s, j,    n, p, start, own, rep, digits) {
      n = length(s)
      if (substr(s, j, 8) != "https://" && substr(s, j, 7) != "http://") return 0
      p = j + (substr(s, j, 8) == "https://" ? 8 : 7)
      while (p <= n && substr(s, p, 1) != "/" && substr(s, p, 1) !~ /[ \t]/) p++
      if (p > n || substr(s, p, 1) != "/") return 0
      p++
      start = p
      while (p <= n && isrepo(substr(s, p, 1))) p++
      if (p == start || p > n || substr(s, p, 1) != "/") return 0
      own = substr(s, start, p - start)
      p++
      start = p
      while (p <= n && isrepo(substr(s, p, 1))) p++
      if (p == start || p > n || substr(s, p, 1) != "/") return 0
      rep = substr(s, start, p - start)
      if (substr(s, p, 8) != "/issues/") return 0
      p += 8
      digits = ""
      while (p <= n && substr(s, p, 1) ~ /[0-9]/) { digits = digits substr(s, p, 1); p++ }
      if (digits == "") return 0
      if (p <= n && (isw(substr(s, p, 1)) || substr(s, p, 1) == "/")) return 0
      add_hit(num, own "/" rep "#" digits)
      return p
    }
    function parse_ref_at(num, s, j,    n, start, p, own, rep, digits, up) {
      n = length(s)
      if (j > n) return 0
      if (substr(s, j, 1) == "#") {
        j++
        digits = ""
        while (j <= n && substr(s, j, 1) ~ /[0-9]/) { digits = digits substr(s, j, 1); j++ }
        if (digits == "") return 0
        if (j <= n && isw(substr(s, j, 1))) return 0
        add_hit(num, repo "#" digits)
        return j
      }
      up = parse_issue_url_at(num, s, j)
      if (up > 0) return up
      start = j
      p = j
      while (p <= n && isrepo(substr(s, p, 1))) p++
      if (p == start || p > n || substr(s, p, 1) != "/") return 0
      own = substr(s, start, p - start)
      p++
      start = p
      while (p <= n && isrepo(substr(s, p, 1))) p++
      if (p == start || p > n || substr(s, p, 1) != "#") return 0
      rep = substr(s, start, p - start)
      p++
      digits = ""
      while (p <= n && substr(s, p, 1) ~ /[0-9]/) { digits = digits substr(s, p, 1); p++ }
      if (digits == "") return 0
      if (p <= n && isw(substr(s, p, 1))) return 0
      add_hit(num, own "/" rep "#" digits)
      return p
    }
    function scan_refs(num, text,    s, n, i, prev, c, kws, k, L, j, had_colon, nx, np, up, has_sep) {
      kws[1] = "resolved"; kws[2] = "resolves"; kws[3] = "resolve"
      kws[4] = "closes"; kws[5] = "closed"; kws[6] = "close"
      kws[7] = "fixes"; kws[8] = "fixed"; kws[9] = "fix"
      kws[10] = "refs"; kws[11] = "ref"
      s = tolower(text)
      n = length(s)
      i = 1
      while (i <= n) {
        prev = (i == 1) ? "" : substr(s, i - 1, 1)
        c = substr(s, i, 1)
        if ((i == 1 || !isw(prev)) && c == "h") {
          up = parse_issue_url_at(num, s, i)
          if (up > 0) { i = up; continue }
        }
        if ((i == 1 || !isw(prev)) && isw(c)) {
          nx = 0
          for (k = 1; k <= 11; k++) {
            L = length(kws[k])
            if (i + L - 1 > n) continue
            if (substr(s, i, L) != kws[k]) continue
            if (i + L <= n && isw(substr(s, i + L, 1))) continue
            j = i + L
            had_colon = 0
            if (j <= n && substr(s, j, 1) == ":") { had_colon = 1; j++ }
            if (!had_colon && (j > n || substr(s, j, 1) !~ /[ \t]/)) continue
            while (j <= n && substr(s, j, 1) ~ /[ \t]/) j++
            np = parse_ref_at(num, s, j)
            if (np == 0) continue
            j = np
            while (1) {
              np = j
              has_sep = 0
              while (np <= n && substr(s, np, 1) ~ /[ \t]/) np++
              if (np <= n && substr(s, np, 1) == ",") {
                has_sep = 1
                np++
                while (np <= n && substr(s, np, 1) ~ /[ \t]/) np++
              }
              if (np + 2 <= n && substr(s, np, 3) == "and" && (np + 3 > n || !isw(substr(s, np + 3, 1)))) {
                has_sep = 1
                np += 3
                while (np <= n && substr(s, np, 1) ~ /[ \t]/) np++
              }
              if (!has_sep) break
              np = parse_ref_at(num, s, np)
              if (np == 0) break
              j = np
            }
            nx = j
            break
          }
          if (nx > 0) { i = nx; continue }
        }
        i++
      }
    }
    { sub(/\r$/, "") }
    $1 == "META" {
      num = $2
      pr_head[num] = $3
      pr_title[num] = $4
      if (!(num in pr_seen)) {
        pr_seen[num] = 1
        pr_order[++n_prs] = num
      }
      btok = branch_issue(pr_head[num])
      if (btok != "") add_hit(num, btok)
      next
    }
    $1 == "CLOSING" {
      add_hit($2, $3)
      next
    }
    $1 == "TITLE" {
      scan_refs($2, strip_inline_code($3))
      next
    }
    $1 == "BODY_BEGIN" {
      in_fence = 0; fence_ch = ""; fence_len = 0; in_comment = 0
      next
    }
    $1 == "BODY_END" {
      in_fence = 0; fence_ch = ""; fence_len = 0; in_comment = 0
      next
    }
    $1 == "BODY" {
      num = $2
      t1 = index($0, "\t")
      rest0 = substr($0, t1 + 1)
      t2 = index(rest0, "\t")
      raw = substr(rest0, t2 + 1)
      if (in_fence) {
        r = raw
        sub(/^[[:space:]]+/, "", r)
        fc = 0
        while (fc < length(r) && substr(r, fc + 1, 1) == fence_ch) fc++
        tail = substr(r, fc + 1)
        if (fc >= fence_len && tail ~ /^[[:space:]]*$/) in_fence = 0
        next
      }
      vis = take_visible(raw)
      r = vis
      sub(/^[[:space:]]+/, "", r)
      if (match(r, /^[`~]/)) {
        fc_ch = substr(r, 1, 1)
        fc_len = 0
        while (fc_len < length(r) && substr(r, fc_len + 1, 1) == fc_ch) fc_len++
        if (fc_len >= 3 && !(fc_ch == "`" && index(substr(r, fc_len + 1), "`"))) {
          in_fence = 1; fence_ch = fc_ch; fence_len = fc_len
          next
        }
      }
      if (vis ~ /[^[:space:]]/) scan_refs(num, strip_inline_code(vis))
      next
    }
    END {
      for (i = 1; i <= n_prs; i++) {
        num = pr_order[i]
        if (!pr_hit[num]) continue
        issues = ""
        for (j = 1; j <= n_targets; j++) {
          tok = target_ord[j]
          if ((num SUBSEP tok) in hit_seen) {
            issues = (issues == "" ? tok : issues "," tok)
          }
        }
        if (issues != "") {
          printf "%s\t%s\t%s\t%s\n", num, issues, pr_head[num], pr_title[num]
        }
      }
    }
  ' "$stream_file")" || { rm -f "$stream_file"; return 1; }
  rm -f "$stream_file"
  if [[ -n "$matched_raw" ]]; then
    printf '%s\n' "$matched_raw" | LC_ALL=C sort -t$'\t' -k1,1n || return 1
  fi
  return 0
}

# 同じ Issue を参照する別の open PR の一覧を出力する。
# 止めない（既存の Closes / Refs 多重 PR 運用を壊さない）が、照会失敗・不正要素・打ち切り・
# REST 部分照合（手動リンク未取得）時は必ず「未確認」を stdout と stderr の両方に出し、0 件として黙って通さない。
ff_precheck_other_open_prs() { # <PR番号> <TARGET_REPO> <CLOSES_UNION> <REFS_ONLY> [TARGET_REPO_URL]
  local self_pr="$1" target_repo="$2" closes_union="$3" refs_only="$4" target_repo_url="${5:-}"
  local repo_l="" repo_arg="" targets_file="" open_json_file="" err_file="" rest_err=""
  local unverified=0 reason="" truncated=0 rest_partial=0 list_len="" matched="" count=0
  local line="" m_num="" m_rest="" m_issues="" m_head="" m_title="" summary=""

  repo_l="$(printf '%s' "$target_repo" | tr '[:upper:]' '[:lower:]')"
  repo_arg="$(ff_precheck_repo_arg_from_url "$target_repo" "$target_repo_url")"
  targets_file="$(mktemp)" || {
    reason="一時ファイルを作れません"
    echo "OTHER_OPEN_PRS_STATUS=unverified"
    echo "OTHER_OPEN_PRS_REASON=${reason}"
    echo "OTHER_OPEN_PRS_REPORT=⚠️ 未確認 — 同じ Issue を参照する別の open PR を確認できませんでした（${reason}）"
    echo "⚠️  未確認: 同じ Issue を参照する別の open PR を確認できませんでした（${reason}）" >&2
    return 0
  }
  {
    printf '%s\n' "$closes_union"
    printf '%s\n' "$refs_only"
  } | LC_ALL=C awk 'NF && !seen[$0]++ { print }' >"$targets_file"
  if [[ ! -s "$targets_file" ]]; then
    rm -f "$targets_file"
    echo "OTHER_OPEN_PRS_STATUS=none"
    echo "OTHER_OPEN_PRS_COUNT=0"
    return 0
  fi

  open_json_file="$(mktemp)" || {
    rm -f "$targets_file"
    reason="一時ファイルを作れません"
    echo "OTHER_OPEN_PRS_STATUS=unverified"
    echo "OTHER_OPEN_PRS_REASON=${reason}"
    echo "OTHER_OPEN_PRS_REPORT=⚠️ 未確認 — 同じ Issue を参照する別の open PR を確認できませんでした（${reason}）"
    echo "⚠️  未確認: 同じ Issue を参照する別の open PR を確認できませんでした（${reason}）" >&2
    return 0
  }
  err_file="$(mktemp)" || {
    rm -f "$targets_file" "$open_json_file"
    reason="一時ファイルを作れません"
    echo "OTHER_OPEN_PRS_STATUS=unverified"
    echo "OTHER_OPEN_PRS_REASON=${reason}"
    echo "OTHER_OPEN_PRS_REPORT=⚠️ 未確認 — 同じ Issue を参照する別の open PR を確認できませんでした（${reason}）"
    echo "⚠️  未確認: 同じ Issue を参照する別の open PR を確認できませんでした（${reason}）" >&2
    return 0
  }

  if [[ -n "${github_input:-}" ]]; then
    if ! jq -n --arg repository "$github_repository" '{repository:$repository, state:"open"}' >"$github_tmp/open-prs-scope.json" 2>"$err_file"; then
      unverified=1
      reason="finish.precheck.open-prs の scope を組み立てられません"
    elif ! github_file_read "$github_input" finish.precheck.open-prs "$github_tmp/open-prs-scope.json" initial "$github_tmp/position.json" >"$open_json_file" 2>"$err_file"; then
      unverified=1
      reason="--github-input に finish.precheck.open-prs が無いか読めません"
    else
      if [[ -n "${GITHUB_INPUT_HTTP_STATUS:-}" && "$GITHUB_INPUT_HTTP_STATUS" != "200" ]]; then
        unverified=1
        reason="finish.precheck.open-prs の http_status が 200 ではありません（${GITHUB_INPUT_HTTP_STATUS}）"
      elif [[ "${GITHUB_INPUT_LAST:-}" == "false" ]]; then
        truncated=1
        reason="finish.precheck.open-prs が最終ページではない（last=false）ため全件を確認できません"
      fi
    fi
  else
    if ! gh pr list --repo "$repo_arg" --state open --limit "$_FF_OTHER_OPEN_PRS_LIMIT" \
      --json number,title,body,headRefName,closingIssuesReferences >"$open_json_file" 2>"$err_file"; then
      local gh_err=""
      gh_err="$(cat "$err_file" 2>/dev/null || true)"
      if ff_gh_is_graphql_unavailable "$gh_err"; then
        rest_err="$(mktemp)" || rest_err="/dev/null"
        if ! ff_precheck_rest_open_prs "$repo_arg" "$repo_root" "$rest_err" >"$open_json_file"; then
          local rest_text=""
          [[ "$rest_err" != "/dev/null" ]] && rest_text="$(cat "$rest_err" 2>/dev/null || true)"
          rest_text="$(ff_precheck_other_prs_sanitize "$rest_text" 120)"
          unverified=1
          reason="open PR 一覧の取得で GraphQL が利用できず、REST API フォールバックも失敗しました（${rest_text:-不明}）"
        else
          # REST pulls API にはサイドバー手動リンク（closingIssuesReferences）が含まれないため、
          # 本文・タイトル・ブランチから検出できた PR を出しつつ手動リンク未確認を明示する。
          rest_partial=1
          reason="GraphQL 利用不可のため REST API で照合しました（手動リンク closingIssuesReferences は未確認）"
        fi
        [[ "$rest_err" == "/dev/null" ]] || rm -f "$rest_err"
      else
        unverified=1
        reason="gh pr list に失敗しました（$(ff_precheck_other_prs_sanitize "$gh_err" 120)）"
      fi
    fi
  fi

  if [[ "$unverified" -eq 0 ]]; then
    if ! list_len="$(ff_precheck_validate_open_prs_json "$open_json_file")"; then
      unverified=1
      reason="open PR 一覧の JSON 応答を解釈できません（配列または必須フィールドの不正）"
    else
      list_len="${list_len%$'\r'}"
      case "$list_len" in
        ''|*[!0-9]*)
          unverified=1
          reason="open PR 一覧の件数を解釈できません" ;;
        *)
          if [[ "$list_len" -ge "$_FF_OTHER_OPEN_PRS_LIMIT" ]]; then
            truncated=1
            reason="open PR 一覧が上限 ${_FF_OTHER_OPEN_PRS_LIMIT} 件に達したため全件を確認できません"
          fi ;;
      esac
    fi
  fi

  if [[ "$unverified" -eq 0 && "$list_len" -gt 0 ]]; then
    if ! matched="$(ff_precheck_match_other_open_prs "$open_json_file" "$self_pr" "$repo_l" "$targets_file")"; then
      unverified=1
      reason="open PR 一覧の照合に失敗しました"
      matched=""
    fi
  fi

  rm -f "$targets_file" "$open_json_file" "$err_file"

  if [[ -n "$matched" ]]; then
    while IFS= read -r line; do
      [[ -n "$line" ]] || continue
      m_num="${line%%$'\t'*}"
      m_rest="${line#*$'\t'}"
      m_issues="${m_rest%%$'\t'*}"
      m_rest="${m_rest#*$'\t'}"
      m_head="${m_rest%%$'\t'*}"
      m_title="${m_rest#*$'\t'}"
      printf 'OTHER_OPEN_PR=#%s\t%s\t%s\t%s\n' "$m_num" "$m_issues" "$m_head" "$m_title"
      count=$((count + 1))
      if [[ -z "$summary" ]]; then
        summary="#${m_num}（${m_issues}）"
      else
        summary="${summary}, #${m_num}（${m_issues}）"
      fi
    done <<<"$matched"
  fi

  if [[ "$unverified" -eq 1 || "$truncated" -eq 1 || "$rest_partial" -eq 1 ]]; then
    if [[ "$count" -gt 0 ]]; then
      echo "OTHER_OPEN_PRS_COUNT=${count}"
    fi
    echo "OTHER_OPEN_PRS_STATUS=unverified"
    echo "OTHER_OPEN_PRS_REASON=${reason}"
    if [[ "$count" -gt 0 ]]; then
      echo "OTHER_OPEN_PRS_REPORT=⚠️ 未確認（一部検出: ${summary}）— ${reason}"
      echo "⚠️  未確認: 同じ Issue を参照する別の open PR を ${count} 件検出しましたが全件は未確認です（${summary} / ${reason}）" >&2
    else
      echo "OTHER_OPEN_PRS_REPORT=⚠️ 未確認 — 同じ Issue を参照する別の open PR を確認できませんでした（${reason}）"
      echo "⚠️  未確認: 同じ Issue を参照する別の open PR を確認できませんでした（${reason}）" >&2
    fi
    return 0
  fi

  echo "OTHER_OPEN_PRS_COUNT=${count}"
  if [[ "$count" -gt 0 ]]; then
    echo "OTHER_OPEN_PRS_STATUS=found"
    echo "OTHER_OPEN_PRS_REPORT=⚠️ 同じ Issue を参照する別の open PR が ${count} 件あります（${summary}）"
    echo "⚠️  同じ Issue を参照する別の open PR が ${count} 件あります: ${summary}" >&2
  else
    echo "OTHER_OPEN_PRS_STATUS=none"
  fi
  return 0
}

_finish_precheck_other_open_prs_loaded=1
