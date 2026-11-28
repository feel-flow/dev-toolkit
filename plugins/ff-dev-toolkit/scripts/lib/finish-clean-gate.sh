#!/usr/bin/env bash
# finish.sh の clean-gate 構成ファイル（Issue `#3074`）。
# 未追跡の計画書（.claude/plans/*.md）等が残る作業ツリーに触れず、TMPDIR 外の永続領域へ
# HEAD の clean な detached worktree を作成し、mcp/node_modules を npm ci で整備してゲートを
# 実行、finish.sh precheck --gate-record へそのまま渡せる gate-record パスと安全な後始末
# コマンドを返す。
#
# 設計確定（AC1）:
#   - 入口配置: scripts/finish.sh clean-gate（本体は本ファイルへ分離）
#   - 公開面境界: plugins/ff-dev-toolkit/ 配下として公開リポジトリへ同期。設定は CLI 引数で受け、
#     新規 FF_* 変数は追加しない（本ファイル内部変数はすべて小文字）
#   - mcp/node_modules 整備: npm ci --prefix <wt>/<mcp> --no-audit --no-fund（symlink は
#     .gitignore 末尾スラッシュで dirty 化するため不可、Windows ジャンクションは git worktree
#     remove の参照先破壊リスクがあるため不可、コピーは元ツリー不在・lockfile 不一致に弱いため不可）
#   - worktree 作成先: 既定 ${FF_DEV_TOOLKIT_STATE_DIR:-$HOME/.config/ff-dev-toolkit}/worktrees/clean-gate。
#     TMPDIR / /tmp / /private/tmp / /var/tmp / /private/var/tmp（MSYS は TEMP / TMP も）および
#     元リポジトリ作業ツリーの同一・配下は物理パス正規化後に rc=2 で拒否
#   - gate-record 保持・後始末: 既定で worktree 外の <session_dir>/gate-record へ FF_GATE_RECORD_FILE
#     経由で書き、worktree 削除先行による消失を防ぐ。成功・失敗とも worktree と記録を保持し、
#     --force なしの安全な後始末コマンドを出力する（Windows MSYS は能力層経由で -c core.longpaths=true）
#
# finish.sh が need_bundled / assert_bundled_shebang_lf で検証してから source する。
# 読み込み完了は末尾の _finish_clean_gate_loaded=1 で確認する。bash 3.2 互換。
# here-doc / here-string を使わない（read-only 環境耐性）。
# pipefail-inherited: finish.sh が set -uo pipefail の下で source する

if [[ "${_finish_clean_gate_loading:-}" != "1" ]]; then
  echo "finish-clean-gate.sh は finish.sh clean-gate から読み込んでください" >&2
  exit 2
fi

# 制御文字（改行・CR・TAB・ESC 等）を含まなければ 0。
# コマンド置換は末尾改行を落とすため末尾にセンチネル X を添えて照合する。
cg_has_no_cntrl() { # <str>
  local s="$1" stripped=""
  stripped="$(printf '%sX' "$s" | LC_ALL=C tr -d '[:cntrl:]')" || return 1
  [[ "$stripped" == "${s}X" ]]
}

# パスを物理パスへ正規化する（実在する祖先を cd -P && pwd -P で解決し、未作成セグメントの
# . / ..・連続 /・末尾 / を処理する）。dangling symlink・非ディレクトリの中間要素・制御文字は
# 非 0 を返し、理由を _cg_norm_err へ入れる。
# $1: 入力パス  $2: dir | file（file は最終セグメントが未存在または通常ファイルであることを許す）
cg_normalize_path() {
  local raw="$1" mode="${2:-dir}" p="" cur="" rest="" seg="" next=""
  local segs=() total=0 idx=0 is_last=0 old_ifs=""
  _cg_norm_out=""
  _cg_norm_err=""

  if [[ -z "$raw" ]]; then
    _cg_norm_err="パスが空です"
    return 1
  fi
  if ! cg_has_no_cntrl "$raw"; then
    _cg_norm_err="パスに制御文字が含まれています"
    return 1
  fi
  if [[ "$mode" == "file" ]]; then
    case "$raw" in
      */|*\\)
        _cg_norm_err="記録先に末尾スラッシュは指定できません: ${raw}"
        return 1
        ;;
    esac
  fi

  p="$raw"
  # MSYS / Cygwin でバックスラッシュやドライブ文字のパスが来た場合は POSIX へ寄せる
  if ff_host_is_msys "${OSTYPE:-}"; then
    case "$p" in
      *\\*|[A-Za-z]:/*)
        if command -v cygpath >/dev/null 2>&1; then
          p="$(cygpath -u -- "$p" 2>/dev/null)" || {
            _cg_norm_err="MSYS パスを POSIX 形式へ変換できません: ${raw}"
            return 1
          }
        else
          p="${p//\\//}"
        fi
        ;;
    esac
  fi

  if ! ff_path_is_absolute "$p"; then
    p="${PWD%/}/${p}"
  fi

  case "$p" in
    //[!/?]*)
      if ff_host_is_msys "${OSTYPE:-}"; then
        cur="//"
        rest="${p#//}"
      else
        cur="/"
        rest="${p#/}"
      fi
      ;;
    /*)
      cur="/"
      rest="${p#/}"
      ;;
    [A-Za-z]:/*)
      cur="${p%%/*}"
      rest="${p#*/}"
      ;;
    *)
      _cg_norm_err="絶対パスへ解決できません: ${raw}"
      return 1
      ;;
  esac

  old_ifs="$IFS"
  IFS='/'
  set -f
  # shellcheck disable=SC2206
  segs=( $rest )
  set +f
  IFS="$old_ifs"

  total="${#segs[@]}"
  idx=0
  while [[ "$idx" -lt "$total" ]]; do
    seg="${segs[$idx]}"
    idx=$((idx + 1))
    is_last=0
    [[ "$idx" -eq "$total" ]] && is_last=1

    if [[ -z "$seg" || "$seg" == "." ]]; then
      if [[ "$mode" == "file" && "$is_last" -eq 1 && "$seg" == "." ]]; then
        _cg_norm_err="ファイル名に . は指定できません: ${raw}"
        return 1
      fi
      continue
    fi

    if [[ "$seg" == ".." ]]; then
      if [[ "$mode" == "file" && "$is_last" -eq 1 ]]; then
        _cg_norm_err="ファイル名に .. は指定できません: ${raw}"
        return 1
      fi
      if [[ -d "$cur" ]]; then
        cur="$(CDPATH='' cd -P -- "$cur" 2>/dev/null && pwd -P)" || {
          _cg_norm_err="ディレクトリを物理パスへ解決できません: ${cur}"
          return 1
        }
      fi
      case "$cur" in
        /|//|?:) ;;
        //*)
          case "${cur#//}" in
            */*) cur="${cur%/*}" ;;
            *) cur="//" ;;
          esac
          ;;
        */*)
          cur="${cur%/*}"
          [[ -n "$cur" ]] || cur="/"
          ;;
      esac
      continue
    fi

    if [[ "$cur" == "/" ]]; then
      next="/${seg}"
    elif [[ "$cur" == "//" ]]; then
      next="//${seg}"
    else
      next="${cur}/${seg}"
    fi

    if [[ "$mode" == "file" && "$is_last" -eq 1 ]]; then
      if [[ -d "$cur" ]]; then
        cur="$(CDPATH='' cd -P -- "$cur" 2>/dev/null && pwd -P)" || {
          _cg_norm_err="親ディレクトリを物理パスへ解決できません: ${cur}"
          return 1
        }
        if [[ "$cur" == "/" ]]; then
          next="/${seg}"
        elif [[ "$cur" == "//" ]]; then
          next="//${seg}"
        else
          next="${cur}/${seg}"
        fi
      fi
      if [[ -L "$next" ]]; then
        _cg_norm_err="記録先に symlink は指定できません: ${raw}"
        return 1
      fi
      if [[ -d "$next" ]]; then
        _cg_norm_err="記録先にディレクトリは指定できません: ${raw}"
        return 1
      fi
      if [[ -e "$next" ]]; then
        _cg_norm_err="記録先に既存のファイルがあります（上書きしません）: ${raw}"
        return 1
      fi
      cur="$next"
      continue
    fi

    if [[ -L "$next" && ! -e "$next" ]]; then
      _cg_norm_err="パスに壊れた symlink が含まれています: ${next}"
      return 1
    fi
    if [[ -d "$next" ]]; then
      cur="$(CDPATH='' cd -P -- "$next" 2>/dev/null && pwd -P)" || {
        _cg_norm_err="ディレクトリを物理パスへ解決できません: ${next}"
        return 1
      }
    elif [[ -e "$next" ]]; then
      _cg_norm_err="ディレクトリではない既存ファイルがパスに含まれています: ${next}"
      return 1
    else
      cur="$next"
    fi
  done

  if [[ "$mode" == "file" ]]; then
    case "$cur" in
      /|//|?:)
        _cg_norm_err="記録先のファイル名がありません: ${raw}"
        return 1
        ;;
      //*)
        case "${cur#//}" in
          */*/*) ;;
          *)
            _cg_norm_err="UNC パスの記録先には //server/share/<ファイル> が必要です: ${raw}"
            return 1
            ;;
        esac
        ;;
    esac
  fi

  _cg_norm_out="$cur"
  return 0
}

# $1 が $2 と同一または配下なら 0（MSYS の大文字小文字非区別および macOS APFS 等の -ef 同一性を含む）。
cg_is_same_or_under() { # <path> <base>
  local p="$1" b="$2" p_cmp="" b_cmp="" probe=""
  [[ -n "$p" && -n "$b" ]] || return 1
  while [[ "$b" != "/" && "${b%/}" != "$b" ]]; do
    b="${b%/}"
  done
  p_cmp="$p"
  b_cmp="$b"
  if ff_host_is_msys "${OSTYPE:-}"; then
    p_cmp="$(printf '%s' "$p_cmp" | tr '[:upper:]' '[:lower:]')"
    b_cmp="$(printf '%s' "$b_cmp" | tr '[:upper:]' '[:lower:]')"
  fi
  if [[ "$b_cmp" == "/" ]]; then
    case "$p_cmp" in /*) return 0 ;; esac
    return 1
  fi
  [[ "$p_cmp" == "$b_cmp" ]] && return 0
  case "$p_cmp" in
    "${b_cmp}/"*) return 0 ;;
  esac
  # 大文字小文字非区別 FS（macOS APFS の /PRIVATE/TMP 等）や bind mount を device/inode 同一性で検出する
  if [[ -e "$b" ]]; then
    probe="$p"
    while [[ -n "$probe" ]]; do
      if [[ -e "$probe" && "$probe" -ef "$b" ]]; then
        return 0
      fi
      case "$probe" in
        /|//|?:|?:/) break ;;
        */*)
          probe="${probe%/*}"
          [[ -n "$probe" ]] || probe="/"
          ;;
        *) break ;;
      esac
    done
  fi
  return 1
}

# 指定された worktree 親ディレクトリ（物理正規化済み）が禁止領域（一時領域またはリポジトリ内）
# に含まれる場合は die_env（rc=2）で停止する。
cg_assert_safe_worktree_dir() { # <phys_path> <repo_root_phys>
  local target="$1" rroot="$2" cand="" ban="" phys_cand=""
  local candidates=("/tmp" "/private/tmp" "/var/tmp" "/private/var/tmp")

  case "$target" in
    /|//|?:|?:/)
      die_env "worktree 作成先にルートディレクトリは指定できません: ${target}" \
        "--worktree-root に一時領域とリポジトリ外の専用ディレクトリを指定する（例: \$HOME/.config/ff-dev-toolkit/worktrees/clean-gate）"
      ;;
    //*)
      case "${target#//}" in
        */*) ;;
        *)
          die_env "worktree 作成先に UNC サーバー直下は指定できません: ${target}" \
            "--worktree-root に共有名配下の専用ディレクトリを指定する"
          ;;
      esac
      ;;
  esac
  if ff_host_is_msys "${OSTYPE:-}"; then
    case "$target" in
      /[A-Za-z])
        die_env "worktree 作成先にドライブ直下は指定できません: ${target}" \
          "--worktree-root にドライブ直下ではない専用ディレクトリを指定する"
        ;;
    esac
  fi

  if cg_is_same_or_under "$target" "$rroot"; then
    die_env "worktree 作成先が対象リポジトリ作業ツリーの配下です: ${target}" \
      "--worktree-root に対象リポジトリと一時領域の外のディレクトリを指定する（例: \$HOME/.config/ff-dev-toolkit/worktrees/clean-gate）"
  fi

  if [[ -n "${TMPDIR:-}" ]]; then
    candidates+=("${TMPDIR}")
  fi
  if ff_host_is_msys "${OSTYPE:-}"; then
    [[ -n "${TEMP:-}" ]] && candidates+=("${TEMP}")
    [[ -n "${TMP:-}" ]] && candidates+=("${TMP}")
  fi

  for cand in "${candidates[@]}"; do
    [[ -n "$cand" ]] || continue
    ban="$cand"
    while [[ "$ban" != "/" && "${ban%/}" != "$ban" ]]; do
      ban="${ban%/}"
    done
    if cg_is_same_or_under "$target" "$ban"; then
      die_env "worktree 作成先が一時領域（${cand}）の配下です: ${target}（一時領域配下ではサンドボックスの書き込み境界を測れません）" \
        "--worktree-root または FF_DEV_TOOLKIT_STATE_DIR に TMPDIR / /tmp の外の永続ディレクトリを指定する（例: \$HOME/.config/ff-dev-toolkit/worktrees/clean-gate）"
    fi
    if cg_normalize_path "$cand" dir; then
      phys_cand="$_cg_norm_out"
      if cg_is_same_or_under "$target" "$phys_cand"; then
        die_env "worktree 作成先が一時領域（${cand} -> ${phys_cand}）の配下です: ${target}（一時領域配下ではサンドボックスの書き込み境界を測れません）" \
          "--worktree-root または FF_DEV_TOOLKIT_STATE_DIR に TMPDIR / /tmp の外の永続ディレクトリを指定する（例: \$HOME/.config/ff-dev-toolkit/worktrees/clean-gate）"
      fi
    fi
  done
}

# 後始末コマンド文字列を組み立てる（ff_shell_quote で全引数を安全に引用する）。
cg_build_cleanup_cmd() { # <repo_root> <wt_path> <session_dir> <record_file> <record_in_session:0|1>
  local rroot="$1" wt="$2" sdir="$3" rfile="$4" in_sdir="$5"
  local q_repo="" q_wt="" q_sdir="" q_rec="" git_extra=""
  q_repo="$(ff_shell_quote "$rroot")"
  q_wt="$(ff_shell_quote "$wt")"
  q_sdir="$(ff_shell_quote "$sdir")"
  if ff_host_is_msys "${OSTYPE:-}"; then
    git_extra=" -c core.longpaths=true"
  fi
  if [[ "$in_sdir" -eq 1 ]]; then
    q_rec="$(ff_shell_quote "$rfile")"
    printf 'git -C %s%s worktree remove %s && rm -f -- %s && rmdir -- %s' \
      "$q_repo" "$git_extra" "$q_wt" "$q_rec" "$q_sdir"
  else
    printf 'git -C %s%s worktree remove %s && rmdir -- %s' \
      "$q_repo" "$git_extra" "$q_wt" "$q_sdir"
  fi
}

# precheck 案内コマンド文字列を組み立てる。
cg_build_precheck_cmd() { # <finish_sh> <pr_or_empty> <record_file>
  local fin="$1" pr="$2" rfile="$3"
  local q_fin="" q_rec="" pr_tok="<PR番号>"
  q_fin="$(ff_shell_quote "$fin")"
  q_rec="$(ff_shell_quote "$rfile")"
  [[ -n "$pr" ]] && pr_tok="$pr"
  printf 'bash %s precheck %s --gate-record %s' "$q_fin" "$pr_tok" "$q_rec"
}

# detached worktree で既定の run-all.sh を実行した所要秒を元ブランチの Issue へ帰属させる（fail-soft）。
cg_record_gate_minutes_if_applicable() { # <is_default> <source_branch> <repo_root> <start_epoch> <gate_rc> <record_file> <has_extra_args>
  local is_default="$1" sbranch="$2" rroot="$3" t0="$4" grc="$5" rfile="$6" has_args="$7"
  local minutes_script="${plugin_root}/scripts/record-gate-minutes.sh"
  local t1="" sec=0 m_status="" m_mode=""
  [[ "$is_default" -eq 1 ]] || return 0
  [[ -n "$sbranch" ]] || return 0
  [[ "${FF_RUN_ALL_NESTED:-0}" == "0" ]] || return 0
  # gate-record が未生成・空の回（起動ガード早期停止・試算モード等）は gate.tsv へ計上しない
  [[ -f "$rfile" && -s "$rfile" && -r "$rfile" ]] || return 0
  [[ -n "$t0" && -f "$minutes_script" && ! -L "$minutes_script" && -r "$minutes_script" ]] || return 0
  t1="$(date +%s 2>/dev/null)" || return 0
  case "$t0$t1" in *[!0-9]*) return 0 ;; esac
  [[ "$t1" -ge "$t0" ]] || return 0
  sec=$((t1 - t0))

  m_status="$(sed -n 's/^STATUS=//p' "$rfile" 2>/dev/null | head -n 1)"
  m_mode="$(sed -n 's/^MODE=//p' "$rfile" 2>/dev/null | head -n 1)"
  case "$m_status" in
    pass|fail|partial) ;;
    *)
      if [[ "$grc" -eq 0 ]]; then m_status="pass"; else m_status="fail"; fi
      ;;
  esac
  if [[ -z "$m_mode" ]]; then
    if [[ "$has_args" -eq 1 ]]; then
      m_mode="explicit"
    elif [[ -n "${FF_RUN_ALL_CHANGED:-}" && "${FF_RUN_ALL_CHANGED}" != "0" ]]; then
      m_mode="changed"
    elif [[ "${FF_RUN_ALL_FULL:-}" == "1" ]]; then
      m_mode="full"
    else
      m_mode="fast"
    fi
  fi
  if [[ "$m_status" == "pass" && "$m_mode" != "fast" && "$m_mode" != "full" ]]; then
    m_status="partial"
  fi
  # fail-soft: assert_bundled_shebang_lf の exit 2 を含め親シェルへ影響させない
  (
    assert_bundled_shebang_lf "$minutes_script" && env \
      -u GIT_DIR \
      -u GIT_WORK_TREE \
      -u GIT_INDEX_FILE \
      -u GIT_COMMON_DIR \
      -u GIT_OBJECT_DIRECTORY \
      -u GIT_ALTERNATE_OBJECT_DIRECTORIES \
      -u GIT_PREFIX \
      bash "$minutes_script" \
        --seconds "$sec" \
        --status "$m_status" \
        --mode "$m_mode" \
        --branch "$sbranch" \
        --repo-dir "$rroot"
  ) >/dev/null 2>&1 || true
}

cmd_clean_gate() {
  local wt_root_arg="" record_arg="" pr_arg="" gate_cmd_arg=""
  local gate_args=()
  DIE_ENV_RC=2

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --worktree-root)
        [[ $# -ge 2 && -n "$2" ]] || die_env "--worktree-root に値がありません" "finish.sh clean-gate --worktree-root <TMPDIR 外のディレクトリ> の形で指定する"
        wt_root_arg="$2"
        shift 2
        ;;
      --gate-record)
        [[ $# -ge 2 && -n "$2" ]] || die_env "--gate-record に値がありません" "finish.sh clean-gate --gate-record <絶対パス> の形で指定する"
        record_arg="$2"
        shift 2
        ;;
      --pr)
        [[ $# -ge 2 && -n "$2" ]] || die_env "--pr に値がありません" "finish.sh clean-gate --pr <PR番号> の形で指定する"
        pr_arg="$2"
        shift 2
        ;;
      --gate-cmd)
        [[ $# -ge 2 && -n "$2" ]] || die_env "--gate-cmd に値がありません" "finish.sh clean-gate --gate-cmd <コマンド> の形で指定する"
        gate_cmd_arg="$2"
        shift 2
        ;;
      --)
        shift
        while [[ $# -gt 0 ]]; do
          gate_args+=("$1")
          shift
        done
        break
        ;;
      -h|--help)
        usage
        ;;
      *)
        die_env "不明な引数です: $1" "finish.sh clean-gate [--worktree-root <DIR>] [--gate-record <絶対パス>] [--pr <PR番号>] [--gate-cmd <コマンド>] [-- <ゲート引数...>]"
        ;;
    esac
  done

  if [[ -n "$pr_arg" ]] && ! is_pr_number "$pr_arg"; then
    die_env "--pr は数字の PR 番号で指定してください: ${pr_arg}" "finish.sh clean-gate --pr <PR番号> の形で再実行する"
  fi
  if [[ -n "$gate_cmd_arg" ]] && ! cg_has_no_cntrl "$gate_cmd_arg"; then
    die_env "--gate-cmd に制御文字が含まれています" "制御文字を含まないコマンドを指定する"
  fi
  if [[ "${FF_GATE_RECORD:-1}" == "0" ]]; then
    die_env "FF_GATE_RECORD=0 が設定されているため gate-record を生成できません" "FF_GATE_RECORD を解除して再実行する"
  fi

  need_cmd git "git をインストールしてから再実行する"
  # 継承した GIT_DIR / GIT_WORK_TREE で別リポジトリを誤認しないよう隔離してルートを解決する
  repo_root="$(env \
    -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR \
    -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES -u GIT_PREFIX \
    git rev-parse --show-toplevel 2>/dev/null || true)"
  [[ -n "$repo_root" ]] || die_env "git リポジトリの外で実行されています" "対象リポジトリ内で実行する"
  repo_root="$(CDPATH='' cd -P -- "$repo_root" 2>/dev/null && pwd -P)" \
    || die_env "対象リポジトリの物理パスを解決できません: ${repo_root}" "対象リポジトリ内で実行する"

  local head_sha="" short_sha="" source_branch=""
  head_sha="$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES -u GIT_PREFIX \
    git -C "$repo_root" rev-parse --verify "HEAD^{commit}" 2>/dev/null)" \
    || die_env "対象リポジトリの HEAD コミットを解決できません: ${repo_root}" "最低 1 コミットを作成してから再実行する"
  case "$head_sha" in
    *[!0-9a-f]*|'')
      die_env "HEAD SHA の形式が不正です: ${head_sha}" "git rev-parse HEAD を確認する"
      ;;
    ????????????????????????????????????????) ;;
    *)
      die_env "HEAD SHA が 40 桁ではありません: ${head_sha}" "git rev-parse HEAD を確認する"
      ;;
  esac
  short_sha="$(printf '%s' "$head_sha" | cut -c1-8)"
  source_branch="$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES -u GIT_PREFIX \
    git -C "$repo_root" symbolic-ref --short -q HEAD 2>/dev/null || true)"

  # worktree 作成先の親ディレクトリを決定し、TMPDIR・/tmp・リポジトリ内を拒否する。
  local wt_root_raw=""
  if [[ -n "$wt_root_arg" ]]; then
    wt_root_raw="$wt_root_arg"
  elif [[ -n "${FF_DEV_TOOLKIT_STATE_DIR:-}" ]]; then
    wt_root_raw="${FF_DEV_TOOLKIT_STATE_DIR}/worktrees/clean-gate"
  elif [[ -n "${HOME:-}" ]]; then
    wt_root_raw="${HOME}/.config/ff-dev-toolkit/worktrees/clean-gate"
  else
    die_env "worktree 作成先の既定ディレクトリを決められません（FF_DEV_TOOLKIT_STATE_DIR と HOME が未設定です。一時領域にはフォールバックしません）" \
      "--worktree-root <TMPDIR 外のディレクトリ> または FF_DEV_TOOLKIT_STATE_DIR を指定して再実行する"
  fi

  local wt_root_phys=""
  if ! cg_normalize_path "$wt_root_raw" dir; then
    die_env "worktree 作成先が不正です（${_cg_norm_err}）: ${wt_root_raw}" \
      "--worktree-root に TMPDIR / /tmp 外の実在または作成可能なディレクトリを指定する"
  fi
  wt_root_phys="$_cg_norm_out"
  cg_assert_safe_worktree_dir "$wt_root_phys" "$repo_root"

  # --gate-record の事前検証（worktree 作成前に fail-closed で止める）。
  local custom_record_phys=""
  if [[ -n "$record_arg" ]]; then
    if ! ff_path_is_absolute "$record_arg"; then
      die_env "--gate-record は絶対パスで指定してください: ${record_arg}" "作業ツリーと一時 worktree の外にある絶対パスを指定する"
    fi
    if ! cg_normalize_path "$record_arg" file; then
      die_env "--gate-record のパスが不正です（${_cg_norm_err}）: ${record_arg}" "作業ツリーの外にあるファイルパスを指定する"
    fi
    custom_record_phys="$_cg_norm_out"
    if cg_is_same_or_under "$custom_record_phys" "$repo_root"; then
      die_env "--gate-record が対象リポジトリ作業ツリーの配下です: ${custom_record_phys}" "リポジトリ作業ツリーの外の絶対パスを指定する"
    fi
  fi

  # 作業ツリーの状態を 1 行案内（元作業ツリーには一切触れない）。
  local src_status=""
  src_status="$(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES -u GIT_PREFIX \
    git -C "$repo_root" status --porcelain --untracked-files=normal 2>/dev/null || true)"
  if [[ -n "$src_status" ]]; then
    echo "ℹ️  元作業ツリーには触れず、HEAD（${short_sha}）の clean な detached worktree でゲートを実行します（元作業ツリーの未コミット変更・未追跡ファイルは含めません）" >&2
  fi

  # 永続領域の親ディレクトリを作成し、作成直後の物理パスでも禁止領域を再検査する。
  if ! mkdir -p -- "$wt_root_phys"; then
    die_env "worktree 作成先の親ディレクトリを作成できません: ${wt_root_phys}" "--worktree-root に書き込み可能なディレクトリを指定する"
  fi
  wt_root_phys="$(CDPATH='' cd -P -- "$wt_root_phys" 2>/dev/null && pwd -P)" \
    || die_env "worktree 作成先の親ディレクトリを解決できません: ${wt_root_phys}" "実在するディレクトリを指定する"
  cg_assert_safe_worktree_dir "$wt_root_phys" "$repo_root"

  local session_dir=""
  session_dir="$(mktemp -d "${wt_root_phys}/clean-gate-${short_sha}.XXXXXX" 2>/dev/null)" \
    || die_env "worktree 用セッションディレクトリを作成できません: ${wt_root_phys}" "--worktree-root の書き込み権限と空き容量を確認する"
  session_dir="$(CDPATH='' cd -P -- "$session_dir" 2>/dev/null && pwd -P)" \
    || { rmdir -- "$session_dir" 2>/dev/null || true; die_env "セッションディレクトリを解決できません: ${session_dir}" "再実行する"; }
  cg_assert_safe_worktree_dir "$session_dir" "$repo_root"

  local wt_dir="${session_dir}/wt"
  local record_file="" record_in_session=0 reserved_custom_record=0 record_dir=""
  if [[ -n "$custom_record_phys" ]]; then
    if cg_is_same_or_under "$custom_record_phys" "$wt_dir"; then
      rmdir -- "$session_dir" 2>/dev/null || true
      die_env "--gate-record が作成予定の worktree 配下です（worktree 削除で記録が消えます）: ${custom_record_phys}" "worktree 外の絶対パスを指定する"
    fi
    record_file="$custom_record_phys"
    if cg_is_same_or_under "$record_file" "$session_dir"; then
      record_in_session=1
    fi
    # 並行実行の TOCTOU 上書きを防ぐため、worktree 作成前に noclobber（O_CREAT|O_EXCL）で原子確保する
    record_dir="$(dirname -- "$record_file")"
    if ! mkdir -p -- "$record_dir"; then
      rmdir -- "$session_dir" 2>/dev/null || true
      die_env "gate-record の出力先ディレクトリを作成できません: ${record_dir}" "書き込み可能なパスを指定して再実行する"
    fi
    if ! ( set -C; : > "$record_file" ) 2>/dev/null; then
      rmdir -- "$session_dir" 2>/dev/null || true
      die_env "--gate-record の出力先が既に存在するか別の実行が確保中です（上書きしません）: ${record_file}" "未使用の絶対パスを指定して再実行する"
    fi
    reserved_custom_record=1
  else
    record_file="${session_dir}/gate-record"
    record_in_session=1
  fi

  cg_release_reserved_record() {
    if [[ "$reserved_custom_record" -eq 1 && -f "$record_file" && ! -s "$record_file" ]]; then
      rm -f -- "$record_file" 2>/dev/null || true
    fi
  }

  local _cg_gate_pid="" wt_phys="" cleanup_cmd="" precheck_cmd=""
  _cg_on_signal() {
    local sig_rc="$1"
    trap - HUP INT TERM
    if [[ -n "${_cg_gate_pid:-}" ]]; then
      kill -TERM "$_cg_gate_pid" 2>/dev/null || true
      wait "$_cg_gate_pid" 2>/dev/null || true
      _cg_gate_pid=""
    fi
    cg_release_reserved_record
    if [[ -n "${wt_phys:-}" && -n "${cleanup_cmd:-}" ]]; then
      echo ""
      echo "CLEAN_GATE_WORKTREE=${wt_phys}"
      echo "CLEAN_GATE_CLEANUP_CMD=${cleanup_cmd}"
      {
        echo "✗ clean-gate がシグナルで中断されました（rc=${sig_rc}）。作成済み worktree の後始末:"
        echo "  ${cleanup_cmd}"
      } >&2
    elif [[ -n "${session_dir:-}" && -d "${session_dir:-}" && ! -e "${wt_dir:-}" ]]; then
      rmdir -- "$session_dir" 2>/dev/null || true
    fi
    exit "$sig_rc"
  }
  trap '_cg_on_signal 129' HUP
  trap '_cg_on_signal 130' INT
  trap '_cg_on_signal 143' TERM

  # detached worktree の作成。失敗時は空の session_dir と予約記録を片付けて rc=2 で停止する。
  local wt_err="" wt_add_rc=0
  local wt_git_args=(-C "$repo_root")
  if ff_host_is_msys "${OSTYPE:-}"; then
    wt_git_args+=(-c core.longpaths=true)
  fi
  wt_err="$(env \
    -u GIT_DIR \
    -u GIT_WORK_TREE \
    -u GIT_INDEX_FILE \
    -u GIT_COMMON_DIR \
    -u GIT_OBJECT_DIRECTORY \
    -u GIT_ALTERNATE_OBJECT_DIRECTORIES \
    -u GIT_PREFIX \
    GIT_TERMINAL_PROMPT=0 \
    git "${wt_git_args[@]}" worktree add --detach "$wt_dir" "$head_sha" </dev/null 2>&1)" || wt_add_rc=$?
  if [[ "$wt_add_rc" -ne 0 ]]; then
    trap - HUP INT TERM
    cg_release_reserved_record
    local partial_note=""
    if [[ -e "$wt_dir" ]]; then
      partial_note="（一部作成されたディレクトリが残っています: ${wt_dir}）"
    else
      rmdir -- "$session_dir" 2>/dev/null || true
    fi
    die_env "clean な detached worktree の作成に失敗しました（git worktree add rc=${wt_add_rc}）${partial_note}: ${wt_err}" \
      "git worktree list と作成先の権限・空き容量を確認してから再実行する"
  fi

  local wt_head=""
  wt_phys="$(CDPATH='' cd -P -- "$wt_dir" 2>/dev/null && pwd -P)" \
    || { trap - HUP INT TERM; cg_release_reserved_record; die_env "作成した worktree の物理パスを解決できません: ${wt_dir}" "git worktree list を確認する"; }
  cg_assert_safe_worktree_dir "$wt_phys" "$repo_root"
  cleanup_cmd="$(cg_build_cleanup_cmd "$repo_root" "$wt_phys" "$session_dir" "$record_file" "$record_in_session")"
  precheck_cmd="$(cg_build_precheck_cmd "${plugin_root}/scripts/finish.sh" "$pr_arg" "$record_file")"
  wt_head="$(env \
    -u GIT_DIR \
    -u GIT_WORK_TREE \
    -u GIT_INDEX_FILE \
    -u GIT_COMMON_DIR \
    -u GIT_OBJECT_DIRECTORY \
    -u GIT_ALTERNATE_OBJECT_DIRECTORIES \
    -u GIT_PREFIX \
    git -C "$wt_phys" rev-parse --verify HEAD 2>/dev/null || true)"
  if [[ "$wt_head" != "$head_sha" ]]; then
    trap - HUP INT TERM
    cg_release_reserved_record
    echo "CLEAN_GATE_WORKTREE=${wt_phys}"
    echo "CLEAN_GATE_CLEANUP_CMD=${cleanup_cmd}"
    die_env "作成した worktree の HEAD が一致しません（期待: ${head_sha} / 実測: ${wt_head:-なし}）" "後始末: ${cleanup_cmd}"
  fi

  # worktree 作成後の前処理エラーは、作成した worktree のパスと後始末コマンドを必ず出して rc=2 で停止する。
  cg_fail_after_wt() { # <名指し> <復帰手段>
    trap - HUP INT TERM
    cg_release_reserved_record
    echo "CLEAN_GATE_HEAD=${head_sha}"
    echo "CLEAN_GATE_BRANCH=${source_branch:-(detached)}"
    echo "CLEAN_GATE_WORKTREE=${wt_phys}"
    echo "CLEAN_GATE_SESSION_DIR=${session_dir}"
    echo "CLEAN_GATE_RECORD=${record_file}"
    echo "CLEAN_GATE_RECORD_EXISTS=no"
    echo "CLEAN_GATE_CLEANUP_CMD=${cleanup_cmd}"
    die_env "$1" "$2（後始末: ${cleanup_cmd}）"
  }

  # npm ci 対象ディレクトリの実体が detached worktree 内に閉じており symlink 経由で元ツリーを破壊しないことを確認する。
  cg_pkg_dir_inside_wt() { # <pkg_dir> <wt_phys>
    local pd="$1" wt="$2" pd_phys=""
    [[ -d "$pd" && ! -L "$pd" ]] || return 1
    [[ ! -L "${pd}/package.json" && ! -L "${pd}/package-lock.json" && ! -L "${pd}/node_modules" ]] || return 1
    pd_phys="$(CDPATH='' cd -P -- "$pd" 2>/dev/null && pwd -P)" || return 1
    cg_is_same_or_under "$pd_phys" "$wt"
  }

  # mcp/node_modules の整備（worktree 内に同梱 MCP の package.json がある場合のみ npm ci を実行）。
  local mcp_dir=""
  if [[ -f "${wt_phys}/plugins/ff-dev-toolkit/mcp/package.json" ]]; then
    mcp_dir="${wt_phys}/plugins/ff-dev-toolkit/mcp"
  elif [[ -f "${wt_phys}/mcp/package.json" && -f "${wt_phys}/tests/run-all.sh" ]]; then
    mcp_dir="${wt_phys}/mcp"
  fi
  if [[ -n "$mcp_dir" ]]; then
    if ! cg_pkg_dir_inside_wt "$mcp_dir" "$wt_phys"; then
      cg_fail_after_wt "mcp ディレクトリが symlink または worktree 外を指すため npm ci を実行できません: ${mcp_dir}" "実体ディレクトリを worktree 内に配置してから再実行する"
    fi
    if ! command -v npm >/dev/null 2>&1; then
      cg_fail_after_wt "mcp/node_modules を整備するための npm が見つかりません（PATH: ${PATH}）" "Node.js / npm を PATH に通してから再実行する"
    fi
    if [[ ! -r "${mcp_dir}/package-lock.json" ]]; then
      cg_fail_after_wt "package-lock.json が無いか読めないため npm ci を実行できません: ${mcp_dir}/package-lock.json" "package-lock.json をコミットしてから再実行する"
    fi
    echo "ℹ️  mcp/node_modules を整備します: npm ci --prefix ${mcp_dir} --no-audit --no-fund" >&2
    local npm_rc=0
    env \
      -u GIT_DIR \
      -u GIT_WORK_TREE \
      -u GIT_INDEX_FILE \
      -u GIT_COMMON_DIR \
      -u GIT_OBJECT_DIRECTORY \
      -u GIT_ALTERNATE_OBJECT_DIRECTORIES \
      -u GIT_PREFIX \
      npm ci --prefix "$mcp_dir" --no-audit --no-fund </dev/null >&2 || npm_rc=$?
    if [[ "$npm_rc" -ne 0 ]]; then
      cg_fail_after_wt "mcp/node_modules の整備に失敗しました（npm ci rc=${npm_rc}: ${mcp_dir}）" "npm のエラー原因を解消して再実行する"
    fi
  fi

  # 同梱 MCP 以外のトップレベルプラグイン（plugins/*/package.json）で元作業ツリーに node_modules が
  # 導入済みのものは、新 worktree でも npm ci で整合させる（個別プラグイン名は固定せず、worktree 外 symlink は実行しない）。
  local extra_pkg="" extra_wt_dir="" extra_rel="" extra_npm_rc=0
  for extra_pkg in "${wt_phys}"/plugins/*/package.json; do
    [[ -f "$extra_pkg" ]] || continue
    extra_wt_dir="${extra_pkg%/package.json}"
    [[ "$extra_wt_dir" == "$mcp_dir" ]] && continue
    extra_rel="${extra_wt_dir#"${wt_phys}/"}"
    [[ -d "${repo_root}/${extra_rel}/node_modules" ]] || continue
    if ! cg_pkg_dir_inside_wt "$extra_wt_dir" "$wt_phys"; then
      echo "⚠️  ${extra_rel} は symlink または worktree 外の実体を指すため npm ci をスキップします" >&2
      continue
    fi
    if ! command -v npm >/dev/null 2>&1; then
      cg_fail_after_wt "依存（${extra_rel}/node_modules）を整備するための npm が見つかりません（PATH: ${PATH}）" "Node.js / npm を PATH に通してから再実行する"
    fi
    if [[ ! -r "${extra_wt_dir}/package-lock.json" ]]; then
      cg_fail_after_wt "package-lock.json が無いか読めないため npm ci を実行できません: ${extra_wt_dir}/package-lock.json" "package-lock.json をコミットしてから再実行する"
    fi
    echo "ℹ️  元作業ツリーで導入済みの依存を整備します: npm ci --prefix ${extra_wt_dir} --no-audit --no-fund" >&2
    extra_npm_rc=0
    env \
      -u GIT_DIR \
      -u GIT_WORK_TREE \
      -u GIT_INDEX_FILE \
      -u GIT_COMMON_DIR \
      -u GIT_OBJECT_DIRECTORY \
      -u GIT_ALTERNATE_OBJECT_DIRECTORIES \
      -u GIT_PREFIX \
      npm ci --prefix "$extra_wt_dir" --no-audit --no-fund </dev/null >&2 || extra_npm_rc=$?
    if [[ "$extra_npm_rc" -ne 0 ]]; then
      cg_fail_after_wt "依存（${extra_rel}/node_modules）の整備に失敗しました（npm ci rc=${extra_npm_rc}: ${extra_wt_dir}）" "npm のエラー原因を解消して再実行する"
    fi
  done

  # ゲート実行コマンドの確定。
  local gate_argv=() is_default_run_all=0
  if [[ -n "$gate_cmd_arg" ]]; then
    gate_argv=("$gate_cmd_arg")
    if [[ "${#gate_args[@]}" -gt 0 ]]; then
      gate_argv+=("${gate_args[@]}")
    fi
  elif [[ -f "${wt_phys}/plugins/ff-dev-toolkit/tests/run-all.sh" ]]; then
    is_default_run_all=1
    gate_argv=(bash "${wt_phys}/plugins/ff-dev-toolkit/tests/run-all.sh")
    if [[ "${#gate_args[@]}" -gt 0 ]]; then
      gate_argv+=("${gate_args[@]}")
    fi
  elif [[ -f "${wt_phys}/tests/run-all.sh" ]]; then
    is_default_run_all=1
    gate_argv=(bash "${wt_phys}/tests/run-all.sh")
    if [[ "${#gate_args[@]}" -gt 0 ]]; then
      gate_argv+=("${gate_args[@]}")
    fi
  else
    cg_fail_after_wt "worktree 内に既定ゲート（plugins/ff-dev-toolkit/tests/run-all.sh または tests/run-all.sh）が見つかりません" \
      "--gate-cmd <コマンド> [-- <引数...>] で実行するゲートを指定する"
  fi

  # ゲート実行。run-all.sh の root-handoff-preflight（rc=3）や親 GIT_DIR 継承・ALLOW_DIRTY を外す。
  # シグナル時に trap が即座に発火し空予約と後始末案内を出せるよう非同期起動 + wait で待つ。
  local gate_start_epoch="" gate_rc=0
  gate_start_epoch="$(date +%s 2>/dev/null || true)"
  echo "ℹ️  clean な detached worktree でゲートを実行します: ${wt_phys} (HEAD ${short_sha})" >&2
  (
    CDPATH='' cd -- "$wt_phys" || exit 2
    exec env \
      -u FF_DEV_TOOLKIT_ROOT \
      -u CLAUDE_PLUGIN_ROOT \
      -u GROK_PLUGIN_ROOT \
      -u FF_DEV_TOOLKIT_SKILL_FILE \
      -u FF_RUN_ALL_ALLOW_DIRTY \
      -u GIT_DIR \
      -u GIT_WORK_TREE \
      -u GIT_INDEX_FILE \
      -u GIT_COMMON_DIR \
      -u GIT_OBJECT_DIRECTORY \
      -u GIT_ALTERNATE_OBJECT_DIRECTORIES \
      -u GIT_PREFIX \
      FF_GATE_RECORD_FILE="$record_file" \
      "${gate_argv[@]}"
  ) &
  _cg_gate_pid=$!
  wait "$_cg_gate_pid" || gate_rc=$?
  _cg_gate_pid=""
  trap - HUP INT TERM

  local has_extra_args=0
  [[ "${#gate_args[@]}" -gt 0 ]] && has_extra_args=1
  cg_record_gate_minutes_if_applicable \
    "$is_default_run_all" "$source_branch" "$repo_root" "$gate_start_epoch" \
    "$gate_rc" "$record_file" "$has_extra_args"

  local rec_exists="no" rec_valid="no" rec_err=""
  if [[ -f "$record_file" && -s "$record_file" && -r "$record_file" ]]; then
    rec_exists="yes"
    local r_ver="" r_commit="" r_dirty="" r_status="" fresh_script=""
    r_ver="$(sed -n 's/^RECORD_VERSION=//p' "$record_file" 2>/dev/null | head -n 1)"
    r_commit="$(sed -n 's/^COMMIT=//p' "$record_file" 2>/dev/null | head -n 1)"
    r_dirty="$(sed -n 's/^DIRTY=//p' "$record_file" 2>/dev/null | head -n 1)"
    r_status="$(sed -n 's/^STATUS=//p' "$record_file" 2>/dev/null | head -n 1)"
    fresh_script="${plugin_root}/scripts/check-merge-freshness.sh"
    if [[ "$r_ver" != "1" ]]; then
      rec_err="RECORD_VERSION=${r_ver:-なし}（期待: 1）"
    elif [[ "$r_commit" != "$head_sha" ]]; then
      rec_err="COMMIT=${r_commit:-なし}（期待: ${head_sha}）"
    elif [[ "$r_dirty" != "no" ]]; then
      rec_err="DIRTY=${r_dirty:-なし}（期待: no）"
    elif [[ "$r_status" != "pass" && "$r_status" != "partial" ]]; then
      rec_err="STATUS=${r_status:-なし}（期待: pass または partial）"
    elif [[ -f "$fresh_script" && ! -L "$fresh_script" && -r "$fresh_script" ]] \
      && ! (
        assert_bundled_shebang_lf "$fresh_script" && env \
          -u FF_DEV_TOOLKIT_ROOT -u CLAUDE_PLUGIN_ROOT -u GROK_PLUGIN_ROOT -u FF_DEV_TOOLKIT_SKILL_FILE \
          -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR \
          -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES -u GIT_PREFIX \
          bash "$fresh_script" --print-record --record "$record_file" >/dev/null 2>&1
      ); then
      rec_err="check-merge-freshness.sh --print-record が記録を受理しません"
    else
      rec_valid="yes"
    fi
  else
    cg_release_reserved_record
  fi

  echo ""
  echo "CLEAN_GATE_HEAD=${head_sha}"
  echo "CLEAN_GATE_BRANCH=${source_branch:-(detached)}"
  echo "CLEAN_GATE_WORKTREE=${wt_phys}"
  echo "CLEAN_GATE_SESSION_DIR=${session_dir}"
  echo "CLEAN_GATE_RECORD=${record_file}"
  echo "CLEAN_GATE_RECORD_EXISTS=${rec_exists}"
  echo "CLEAN_GATE_GATE_RC=${gate_rc}"
  echo "CLEAN_GATE_PRECHECK_CMD=${precheck_cmd}"
  echo "CLEAN_GATE_CLEANUP_CMD=${cleanup_cmd}"

  if [[ "$gate_rc" -ne 0 ]]; then
    {
      echo "✗ ゲートが失敗しました（rc=${gate_rc}）。調査・再実行のため worktree と記録は保持しています。"
      echo "  worktree: ${wt_phys}"
      echo "  後始末（不要になったら実行）: ${cleanup_cmd}"
    } >&2
    return "$gate_rc"
  fi

  if [[ "$rec_exists" != "yes" ]]; then
    {
      echo "✗ ゲートは rc=0 で終了しましたが gate-record が生成されていません（試算モード・登録検査のみの実行、またはゲートが FF_GATE_RECORD_FILE へ書き込んでいません）: ${record_file}"
      echo "  worktree: ${wt_phys}"
      echo "  後始末（不要になったら実行）: ${cleanup_cmd}"
    } >&2
    return 2
  fi
  if [[ "$rec_valid" != "yes" ]]; then
    {
      echo "✗ ゲートは rc=0 で終了しましたが gate-record が照合可能な形式ではありません（${rec_err}）: ${record_file}"
      echo "  worktree: ${wt_phys}"
      echo "  後始末（不要になったら実行）: ${cleanup_cmd}"
    } >&2
    return 2
  fi
  {
    echo "✓ clean-gate 完了（HEAD ${short_sha}）。precheck / マージ完了まで worktree と gate-record は保持されます。"
    echo "  照合: ${precheck_cmd}"
    echo "  後始末（マージ完了後に実行）: ${cleanup_cmd}"
  } >&2
  return 0
}

_finish_clean_gate_loaded=1
