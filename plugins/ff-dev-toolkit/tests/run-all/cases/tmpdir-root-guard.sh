# shellcheck shell=bash
# RUN_OUT / RUN_RC / RUN_STDOUT / RUN_ERR は verify.sh の expect_* が読む
# shellcheck disable=SC2034
# pipefail-inherited: verify.sh が set -euo pipefail の下で source する
# case 58: リポジトリルートが一時領域配下のときは既定一覧（FF_RUN_ALL_CHANGED 含む）を
# 起動直後に rc=3 で停止し、一時領域外への worktree 作成手順を案内する（Issue `#3070` / OBS-507）。
#
# verify.sh（startup-guards.sh 末尾）から source される（ok / bad / expect_* / RUNNER / TESTS_DIR / RUN_WORK を共有）。
# here-doc / here-string 不使用（ACE-86-2）。

echo ""
echo '== case 58: 一時領域配下のリポジトリルートでは起動直後に rc=3 で停止する（Issue `#3070`）=='

if ! command -v git >/dev/null 2>&1; then
  bad "case 58: git が無いため一時領域ルート起動ガードを実測できない"
else
  _tg_git() {
    env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR \
      -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES -u GIT_PREFIX \
      git -c commit.gpgsign=false -c user.email=t@example.invalid -c user.name=T -c init.defaultBranch=main "$@"
  }

  # 複製ランナー＋最小 suite 2 本を持つ clean git リポジトリを $1 へ構築する。
  # 第 2 引数が "changed" のときは changed-select/select.sh も配置して FF_RUN_ALL_CHANGED 経路を実測する。
  _tg_make_repo() { # <dir> [changed]
    local dir="$1" with_changed="${2:-}"
    mkdir -p "$dir/tests/tg-probe" "$dir/tests/tg-required-probe" "$dir/scripts" || return 1
    printf '%s\n' \
      '#!/usr/bin/env bash' \
      'echo "FIXTURE-TMPDIR-GUARD-EXECUTED"' \
      'if [ -n "${TG_ENV_PROBE_FILE:-}" ]; then' \
      '  printf "ALLOW=%s\n" "${FF_RUN_ALL_ALLOW_TMPDIR_ROOT-UNSET}" > "$TG_ENV_PROBE_FILE"' \
      'fi' \
      'exit 0' > "$dir/tests/tg-probe/verify.sh"
    printf '%s\n' \
      '#!/usr/bin/env bash' \
      'if false; then' \
      '  echo "○ skip: 名簿掲載の材料（この分岐は実行されない）"' \
      '  exit 0' \
      'fi' \
      'exit 0' > "$dir/tests/tg-required-probe/verify.sh"
    chmod +x "$dir/tests/tg-probe/verify.sh" "$dir/tests/tg-required-probe/verify.sh"
    awk '
      /^  SCRIPTS=\($/ {
        print
        print "    \"$SCRIPT_DIR/tg-probe/verify.sh\""
        print "    \"$SCRIPT_DIR/tg-required-probe/verify.sh\""
        in_scripts = 1
        next
      }
      in_scripts && /^  \)$/ { in_scripts = 0; print; next }
      in_scripts { next }
      /^REQUIRED_SUITES=\($/ {
        print
        print "  tg-required-probe"
        in_required = 1
        next
      }
      in_required && /^\)$/ { in_required = 0; print; next }
      in_required { next }
      /^MISS_PROBE_BASELINE=\($/ {
        print
        print "  tg-probe"
        print "  tg-required-probe"
        in_baseline = 1
        next
      }
      in_baseline && /^\)$/ { in_baseline = 0; print; next }
      in_baseline { next }
      { print }
    ' "$RUNNER" > "$dir/tests/run-all.sh"
    chmod +x "$dir/tests/run-all.sh"
    [ "$(grep -c '^  tg-probe$' "$dir/tests/run-all.sh")" -eq 1 ] || return 1
    cp "$TESTS_DIR/../scripts/record-gate-head.sh" "$dir/scripts/record-gate-head.sh"
    if [ "$with_changed" = "changed" ] && [ -f "$TESTS_DIR/changed-select/select.sh" ]; then
      mkdir -p "$dir/tests/changed-select"
      cp "$TESTS_DIR/changed-select/select.sh" "$dir/tests/changed-select/select.sh"
    fi
    _tg_git -C "$dir" init -q . >/dev/null 2>&1 || return 1
    _tg_git -C "$dir" add -A >/dev/null 2>&1 || return 1
    _tg_git -C "$dir" commit -qm "tg-fixture" >/dev/null 2>&1 || return 1
  }

  _tg_run_split() { # <runner_path> <rec_path> <env_args...> -- <runner_args...>
    local rpath="$1" rec="$2"
    shift 2
    local -a envs=() rargs=()
    local sep=0
    while [ $# -gt 0 ]; do
      if [ "$sep" -eq 0 ] && [ "$1" = "--" ]; then
        sep=1; shift; continue
      fi
      if [ "$sep" -eq 0 ]; then envs+=("$1"); else rargs+=("$1"); fi
      shift
    done
    rm -f "$rec" "$_tg_fx/run.out" "$_tg_fx/run.err"
    if env -u FF_RUN_ALL_NESTED -u FF_RUN_ALL_FAST -u FF_RUN_ALL_FULL -u FF_RUN_ALL_CHANGED \
      -u FF_RUN_ALL_SELECT_ONLY -u FF_RUN_ALL_CHANGED_FILES_FROM \
      -u FF_RUN_ALL_ALLOW_SKIP -u FF_RUN_ALL_ALLOW_DIRTY -u FF_RUN_ALL_ALLOW_MISSING_MCP_DEPS \
      -u FF_RUN_ALL_ALLOW_TMPDIR_ROOT -u FF_RUN_ALL_CHECK_REGISTRATION -u FF_RUN_ALL_DUMP_DECLARATIONS \
      -u FF_GATE_RECORD -u FF_RELEASE_GATE_HEAD \
      ${envs[@]+"${envs[@]}"} \
      FF_RUN_ALL_JOBS=1 FF_GATE_RECORD_FILE="$rec" \
      bash "$rpath" ${rargs[@]+"${rargs[@]}"} \
      >"$_tg_fx/run.out" 2>"$_tg_fx/run.err"; then
      RUN_RC=0
    else
      RUN_RC=$?
    fi
    RUN_STDOUT="$(cat "$_tg_fx/run.out" 2>/dev/null || true)"
    RUN_ERR="$(cat "$_tg_fx/run.err" 2>/dev/null || true)"
    RUN_OUT="${RUN_STDOUT}
${RUN_ERR}"
  }

  _tg_fx="$RUN_WORK/ff-run-all-tmpdir-guard"
  rm -rf "$_tg_fx"
  mkdir -p "$_tg_fx"
  _tg_rec="$_tg_fx/gate-record"

  # 58-A: $TMPDIR 配下（$RUN_WORK 配下）の clean worktree で通常起動すると rc=3 で即停止
  if ! _tg_make_repo "$_tg_fx/in-tmpdir" changed; then
    bad "58-A: 一時領域内 fixture リポジトリの作成に失敗"
  else
    _tg_t0="$(date +%s 2>/dev/null || echo 0)"
    _tg_run_split "$_tg_fx/in-tmpdir/tests/run-all.sh" "$_tg_rec" --
    _tg_t1="$(date +%s 2>/dev/null || echo 0)"
    expect_rc 3 "58-A: TMPDIR 配下の worktree 通常起動は環境不備の rc=3 で停止する"
    expect_err_has '^✗ 環境が未整備です: リポジトリルートが一時領域（' "58-A: 一時領域配下での停止理由を stderr へ出力する"
    expect_err_has 'サンドボックスの書き込み禁止境界を測れず' "58-A: サンドボックス書き込み境界を測れない理由を明示する"
    expect_err_has 'bash scripts/finish\.sh clean-gate' "58-A: 公開単体配置ではルート直下の finish.sh clean-gate を案内する"
    expect_err_has 'npm ci --prefix <worktree>/mcp$' "58-A: 公開単体配置ではルート直下の mcp パスを案内する"
    expect_err_has 'bash <worktree>/tests/run-all\.sh$' "58-A: 公開単体配置ではルート直下の tests/run-all.sh を案内する"
    expect_err_lacks 'plugins/ff-dev-toolkit/' "58-A: 公開単体配置では存在しない plugins/ff-dev-toolkit/ を案内しない"
    expect_err_has 'git worktree add --detach' "58-A: 一時領域外への手動 worktree 作成例を案内する"
    expect_err_has 'finish\.sh precheck.*--gate-record.*保持' "58-A: precheck --gate-record とマージ完了まで worktree と記録を保持する旨を案内する"
    expect_err_has 'FF_RUN_ALL_ALLOW_TMPDIR_ROOT=1' "58-A: オプトアウト変数を案内する"
    expect_stdout_lacks 'FIXTURE-TMPDIR-GUARD-EXECUTED' "58-A: suite を 1 本も実行しない"
    expect_stdout_lacks '^suites: total=' "58-A: サマリー行を出さない"
    if [ -e "$_tg_rec" ]; then
      bad "58-A: 停止した実行が gate-record を作成している"
    else
      ok "58-A: 停止した実行は gate-record を作成しない"
    fi
    if [ $((_tg_t1 - _tg_t0)) -le 10 ]; then
      ok "58-A: fail-fast で短時間に停止した（経過 $((_tg_t1 - _tg_t0)) 秒）"
    else
      bad "58-A: 停止に時間がかかりすぎている（経過 $((_tg_t1 - _tg_t0)) 秒）"
    fi

    # 58-B: FF_RUN_ALL_CHANGED 指定での通常起動も同様に rc=3 で即停止し、元の変更ベースを復旧手順へ引き継ぐ（AC1）
    _tg_run_split "$_tg_fx/in-tmpdir/tests/run-all.sh" "$_tg_rec" FF_RUN_ALL_CHANGED=origin/develop --
    expect_rc 3 "58-B: FF_RUN_ALL_CHANGED 指定でも一時領域配下は rc=3 で停止する"
    expect_err_has '^✗ 環境が未整備です: リポジトリルートが一時領域（' "58-B: 停止理由を stderr へ出力する"
    expect_err_has 'FF_RUN_ALL_CHANGED=origin/develop bash scripts/finish\.sh clean-gate' "58-B: 推奨入口へ元の変更ベース（origin/develop）を引き継ぐ"
    expect_err_has 'FF_RUN_ALL_CHANGED=origin/develop bash <worktree>/tests/run-all\.sh' "58-B: 手動例へ元の変更ベース（origin/develop）を引き継ぐ"
    expect_err_lacks 'FF_RUN_ALL_CHANGED=1 ' "58-B: 元の変更ベースを FF_RUN_ALL_CHANGED=1 へ上書きしない"
    expect_stdout_lacks 'FIXTURE-TMPDIR-GUARD-EXECUTED' "58-B: FF_RUN_ALL_CHANGED 指定でも suite を 1 本も実行しない"
    expect_stdout_lacks '^suites: total=' "58-B: サマリー行を出さない"

    # 58-B2: モノレポ配置（plugins/ff-dev-toolkit/ 配下）と FF_RUN_ALL_FULL=1 の案内パス・モード引き継ぎ
    _tg_mono="$_tg_fx/in-tmpdir-monorepo"
    mkdir -p "$_tg_mono/plugins/ff-dev-toolkit"
    cp -R "$_tg_fx/in-tmpdir/tests" "$_tg_mono/plugins/ff-dev-toolkit/tests"
    cp -R "$_tg_fx/in-tmpdir/scripts" "$_tg_mono/plugins/ff-dev-toolkit/scripts"
    _tg_git -C "$_tg_mono" init -q . >/dev/null 2>&1 \
      && _tg_git -C "$_tg_mono" add -A >/dev/null 2>&1 \
      && _tg_git -C "$_tg_mono" commit -qm "tg-mono" >/dev/null 2>&1
    _tg_run_split "$_tg_mono/plugins/ff-dev-toolkit/tests/run-all.sh" "$_tg_rec" FF_RUN_ALL_FULL=1 --
    expect_rc 3 "58-B2: モノレポ配置の一時領域 worktree でも rc=3 で停止する"
    expect_err_has 'FF_RUN_ALL_FULL=1 bash plugins/ff-dev-toolkit/scripts/finish\.sh clean-gate' "58-B2: モノレポ配置では plugins/ff-dev-toolkit/scripts/finish.sh と FF_RUN_ALL_FULL=1 を案内する"
    expect_err_has 'npm ci --prefix <worktree>/plugins/ff-dev-toolkit/mcp$' "58-B2: モノレポ配置では plugins/ff-dev-toolkit/mcp を案内する"
    expect_err_has 'FF_RUN_ALL_FULL=1 bash <worktree>/plugins/ff-dev-toolkit/tests/run-all\.sh$' "58-B2: モノレポ配置では plugins/ff-dev-toolkit/tests/run-all.sh と FF_RUN_ALL_FULL=1 を案内する"

    # 58-G: 明示引数・検査専用モード・試算モード・オプトアウト・解釈不能値・0 値
    _tg_run_split "$_tg_fx/in-tmpdir/tests/run-all.sh" "$_tg_rec" -- "$_tg_fx/in-tmpdir/tests/tg-probe/verify.sh"
    expect_rc 0 "58-G1: 明示引数での suite 実行は一時領域配下でも対象外（rc=0）"
    expect_stdout_has '^FIXTURE-TMPDIR-GUARD-EXECUTED$' "58-G1: 明示引数では対象 suite が実行される"
    expect_err_lacks 'リポジトリルートが一時領域' "58-G1: 明示引数では一時領域ガードが発火しない"

    _tg_run_split "$_tg_fx/in-tmpdir/tests/run-all.sh" "$_tg_rec" FF_RUN_ALL_CHECK_REGISTRATION=1 --
    expect_rc 0 "58-G2: 検査専用モード（CHECK_REGISTRATION=1）は一時領域配下でも対象外（rc=0）"
    expect_err_lacks 'リポジトリルートが一時領域' "58-G2: 検査専用モードでは一時領域ガードが発火しない"

    _tg_run_split "$_tg_fx/in-tmpdir/tests/run-all.sh" "$_tg_rec" FF_RUN_ALL_DUMP_DECLARATIONS=1 --
    expect_rc 0 "58-G3: 検査専用モード（DUMP_DECLARATIONS=1）は一時領域配下でも対象外（rc=0）"

    _tg_run_split "$_tg_fx/in-tmpdir/tests/run-all.sh" "$_tg_rec" FF_RUN_ALL_CHANGED=HEAD FF_RUN_ALL_SELECT_ONLY=1 --
    expect_rc 0 "58-G3b: 試算モード（FF_RUN_ALL_SELECT_ONLY=1）は一時領域配下でも対象外（rc=0）"
    expect_stdout_has '^select-only: ' "58-G3b: 試算モードは select-only 出力を返す"
    expect_stdout_lacks 'FIXTURE-TMPDIR-GUARD-EXECUTED' "58-G3b: 試算モードは suite を実行しない"
    expect_err_lacks 'リポジトリルートが一時領域' "58-G3b: 試算モードでは一時領域ガードが発火しない"

    _tg_probe_file="$_tg_fx/child-env.txt"
    rm -f "$_tg_probe_file"
    _tg_run_split "$_tg_fx/in-tmpdir/tests/run-all.sh" "$_tg_rec" \
      FF_RUN_ALL_ALLOW_TMPDIR_ROOT=1 TG_ENV_PROBE_FILE="$_tg_probe_file" --
    expect_rc 0 "58-G4: FF_RUN_ALL_ALLOW_TMPDIR_ROOT=1 で一時領域配下でも通常どおり実行できる（AC2）"
    expect_stdout_has '^FIXTURE-TMPDIR-GUARD-EXECUTED$' "58-G4: オプトアウト時は suite が実行される"
    expect_err_lacks 'リポジトリルートが一時領域' "58-G4: オプトアウト時はガード停止しない"
    if [ -f "$_tg_rec" ] && grep -qF 'STATUS=pass' "$_tg_rec"; then
      ok "58-G4: オプトアウト通過時は gate-record が正常に書かれる（58-A 負の主張の対照）"
    else
      bad "58-G4: オプトアウト通過時に gate-record が書かれていない"
    fi
    if [ -f "$_tg_probe_file" ] && grep -qxF 'ALLOW=UNSET' "$_tg_probe_file"; then
      ok "58-H2: 親の FF_RUN_ALL_ALLOW_TMPDIR_ROOT=1 は子 suite へ継承されない（ff_suite_env_isolate）"
    else
      bad "58-H2: FF_RUN_ALL_ALLOW_TMPDIR_ROOT が子 suite へ漏れている: $(cat "$_tg_probe_file" 2>/dev/null || echo MISSING)"
    fi

    _tg_run_split "$_tg_fx/in-tmpdir/tests/run-all.sh" "$_tg_rec" FF_RUN_ALL_ALLOW_TMPDIR_ROOT=0 --
    expect_rc 3 "58-G5: FF_RUN_ALL_ALLOW_TMPDIR_ROOT=0 はガード有効のまま rc=3"
    expect_err_lacks '解釈できない値です' "58-G5: 値 0 は quiet で警告を出さない"

    _tg_run_split "$_tg_fx/in-tmpdir/tests/run-all.sh" "$_tg_rec" FF_RUN_ALL_ALLOW_TMPDIR_ROOT=yes --
    expect_rc 3 "58-G6: 解釈できない値（yes）は fail-closed でガード有効のまま rc=3"
    expect_err_has 'FF_RUN_ALL_ALLOW_TMPDIR_ROOT="yes" は解釈できない値です' "58-G6: 解釈できない値を 1 行警告する"

    # 58-H1: 一時領域配下かつ dirty な木では、dirty ガードより先に一時領域ガードが rc=3 で止める
    : > "$_tg_fx/in-tmpdir/dirty-file.txt"
    _tg_run_split "$_tg_fx/in-tmpdir/tests/run-all.sh" "$_tg_rec" --
    expect_rc 3 "58-H1: 一時領域配下かつ dirty な木は一時領域ガードが先に rc=3 で止める"
    expect_err_has 'リポジトリルートが一時領域' "58-H1: 一時領域ガードの理由を出す"
    expect_err_lacks '未コミットの変更がある作業ツリー' "58-H1: dirty ガードより先に停止する"
    _tg_run_split "$_tg_fx/in-tmpdir/tests/run-all.sh" "$_tg_rec" FF_RUN_ALL_ALLOW_DIRTY=1 --
    expect_rc 3 "58-H1b: FF_RUN_ALL_ALLOW_DIRTY=1 を付けても一時領域ガードは効く"
    rm -f "$_tg_fx/in-tmpdir/dirty-file.txt"
  fi

  # 58-C2: 固定リスト /tmp（macOS では実体 /private/tmp）の検出（TMPDIR を差し替えても止まる）
  if _tg_tmp_dir="$(mktemp -d "/tmp/ff-run-all-tg-tmp.XXXXXX" 2>&1)" && [ -d "$_tg_tmp_dir" ]; then
    _TG_TMP_CLEANUP="$_tg_tmp_dir"
    if _tg_make_repo "$_tg_tmp_dir/repo"; then
      _tg_run_split "$_tg_tmp_dir/repo/tests/run-all.sh" "$_tg_rec" TMPDIR="/nonexistent-outside-tmpdir" --
      expect_rc 3 "58-C2: TMPDIR を外へ差し替えても /tmp（/private/tmp）配下なら rc=3 で停止する"
      expect_err_has 'リポジトリルートが一時領域（/tmp' "58-C2: /tmp 固定リストでの一致を名指しする"
      expect_stdout_lacks 'FIXTURE-TMPDIR-GUARD-EXECUTED' "58-C2: suite を 1 本も実行しない"
    else
      bad "58-C2: /tmp 配下 fixture リポジトリの作成に失敗"
    fi
    rm -rf "$_tg_tmp_dir"
    _TG_TMP_CLEANUP=""
  else
    bad "58-C2: /tmp 配下に一時ディレクトリを作成できない: ${_tg_tmp_dir}"
  fi

  # 58-F / 58-C1 / 58-E: 一時領域外の隔離領域で陰性対照・symlink 経由陽性・兄弟接頭辞境界・APFS 大文字小文字を実測（ACE-2542-1）
  _tg_repo_top="$(_tg_git -C "$TESTS_DIR" rev-parse --show-toplevel 2>/dev/null || true)"
  [ -z "$_tg_repo_top" ] || _tg_repo_top="$(CDPATH='' cd -P -- "$_tg_repo_top" && pwd -P)"
  _tg_is_forbidden() {
    local p="$1" b=""
    for b in "/tmp" "/private/tmp" "/var/tmp" "/private/var/tmp" "${TMPDIR:-}" "${_tg_repo_top:-}"; do
      [ -n "$b" ] || continue
      while [ "$b" != "/" ] && [ "${b%/}" != "$b" ]; do b="${b%/}"; done
      if [ -d "$b" ]; then
        b="$(CDPATH='' cd -P -- "$b" && pwd -P)"
      fi
      [ "$p" = "$b" ] && return 0
      case "$p" in "${b}/"*) return 0 ;; esac
    done
    return 1
  }
  _tg_out_parent=""
  _tg_home="${HOME:-}"
  while [ -n "$_tg_home" ] && [ "$_tg_home" != "/" ] && [ "${_tg_home%/}" != "$_tg_home" ]; do
    _tg_home="${_tg_home%/}"
  done
  if [ -n "$_tg_home" ] && [ "$_tg_home" != "/" ]; then
    for _tg_cand in "${_tg_home}/.config/ff-dev-toolkit/tmp" "${_tg_home}/.cache" "$_tg_home"; do
      case "$_tg_cand" in /*) ;; *) continue ;; esac
      if mkdir -p -- "$_tg_cand" 2>/dev/null; then
        _tg_cand_p="$(CDPATH='' cd -P -- "$_tg_cand" 2>/dev/null && pwd -P)" || continue
        if ! _tg_is_forbidden "$_tg_cand_p" && [ -w "$_tg_cand_p" ]; then
          _tg_out_parent="$_tg_cand_p"
          break
        fi
      fi
    done
  fi

  if [ -z "$_tg_out_parent" ]; then
    bad "58-F: 一時領域外かつリポジトリ外の書き込み可能な作業親を確保できず陰性対照を実測できない"
  elif ! _tg_outside="$(mktemp -d "${_tg_out_parent}/ff-run-all-tg-out.XXXXXX" 2>&1)" || [ ! -d "$_tg_outside" ]; then
    bad "58-F: 一時領域外の一時ディレクトリを作成できない: ${_tg_outside:-空}"
  else
    _TG_OUTSIDE_CLEANUP="$_tg_outside"
    _tg_outside="$(CDPATH='' cd -P -- "$_tg_outside" && pwd -P)"
    _TG_OUTSIDE_CLEANUP="$_tg_outside"

    # 58-F: 一時領域外の通常リポジトリはオプトアウト無しで正常実行（既定一覧＋FF_RUN_ALL_CHANGED）
    if ! _tg_make_repo "$_tg_outside/normal-repo" changed; then
      bad "58-F: 一時領域外 fixture リポジトリの作成に失敗"
    else
      _tg_run_split "$_tg_outside/normal-repo/tests/run-all.sh" "$_tg_rec" --
      expect_rc 0 "58-F1: 一時領域外のリポジトリではオプトアウト無しで rc=0（AC2）"
      expect_stdout_has '^FIXTURE-TMPDIR-GUARD-EXECUTED$' "58-F1: 一時領域外では全 suite が通常どおり実行される"
      expect_stdout_has '^suites: total=2 run=2 passed=2 failed=0 skipped=0 not-run=0$' "58-F1: 一時領域外では従来どおりサマリーが出る"
      expect_err_lacks 'リポジトリルートが一時領域' "58-F1: 一時領域外では警告も停止も出さない"
      if [ -f "$_tg_rec" ] && grep -qF 'STATUS=pass' "$_tg_rec"; then
        ok "58-F1: 一時領域外の正常実行では gate-record が書かれる"
      else
        bad "58-F1: 一時領域外の正常実行で gate-record が書かれていない"
      fi

      _tg_run_split "$_tg_outside/normal-repo/tests/run-all.sh" "$_tg_rec" FF_RUN_ALL_CHANGED=HEAD --
      expect_rc 0 "58-F2: 一時領域外のリポジトリで FF_RUN_ALL_CHANGED 指定も rc=0（AC2）"
      expect_err_lacks 'リポジトリルートが一時領域' "58-F2: 一時領域外の FF_RUN_ALL_CHANGED で誤停止しない"

      # 58-F3: GIT_DIR 汚染で一時領域外へ偽装しても、ランナー所在（一時領域内）で止まる
      _tg_run_split "$_tg_fx/in-tmpdir/tests/run-all.sh" "$_tg_rec" \
        GIT_DIR="$_tg_outside/normal-repo/.git" GIT_WORK_TREE="$_tg_outside/normal-repo" --
      expect_rc 3 "58-F3: 継承した GIT_DIR/GIT_WORK_TREE が一時領域外を指しても一時領域内ランナーは rc=3 で止まる"
    fi

    # 58-C1: 一時領域外の symlink 経由で一時領域内の worktree を起動 → 物理パス判定で rc=3（AC1）
    ln -s "$_tg_fx/in-tmpdir" "$_tg_outside/sym-to-tmpdir-repo"
    _tg_run_split "$_tg_outside/sym-to-tmpdir-repo/tests/run-all.sh" "$_tg_rec" --
    expect_rc 3 "58-C1: 一時領域外の symlink 経由でも実体が一時領域配下なら物理パス判定で rc=3 停止する（AC1）"
    expect_err_has 'リポジトリルートが一時領域（' "58-C1: symlink 経由でも一時領域停止理由を出す"
    expect_stdout_lacks 'FIXTURE-TMPDIR-GUARD-EXECUTED' "58-C1: symlink 経由の停止でも suite を 1 本も実行しない"

    # 58-E: カスタム TMPDIR（末尾 / 付き）での一致と、接頭辞だけ似ている兄弟ディレクトリでの非一致
    mkdir -p "$_tg_outside/custom-tmp" "$_tg_outside/custom-tmp-sibling"
    if _tg_make_repo "$_tg_outside/custom-tmp/repo" && _tg_make_repo "$_tg_outside/custom-tmp-sibling/repo"; then
      _tg_run_split "$_tg_outside/custom-tmp/repo/tests/run-all.sh" "$_tg_rec" \
        TMPDIR="$_tg_outside/custom-tmp/" --
      expect_rc 3 "58-E1: 末尾スラッシュ付き TMPDIR 配下のリポジトリを rc=3 で止める（ACE-2814-4）"
      expect_stdout_lacks 'FIXTURE-TMPDIR-GUARD-EXECUTED' "58-E1: suite を 1 本も実行しない"

      _tg_run_split "$_tg_outside/custom-tmp-sibling/repo/tests/run-all.sh" "$_tg_rec" \
        TMPDIR="$_tg_outside/custom-tmp" --
      expect_rc 0 "58-E2: 末尾スラッシュ無しの TMPDIR と接頭辞だけ一致する兄弟ディレクトリ（custom-tmp-sibling）は誤停止しない"
      expect_stdout_has '^FIXTURE-TMPDIR-GUARD-EXECUTED$' "58-E2: 兄弟ディレクトリでは suite が正常実行される"

      # 大文字小文字非区別 FS（macOS APFS 等）での -ef 祖先同一性チェック
      if [ -e "$_tg_outside/CUSTOM-TMP" ] && [ "$_tg_outside/CUSTOM-TMP" -ef "$_tg_outside/custom-tmp" ]; then
        _tg_run_split "$_tg_outside/custom-tmp/repo/tests/run-all.sh" "$_tg_rec" \
          TMPDIR="$_tg_outside/CUSTOM-TMP" --
        expect_rc 3 "58-E3: 大文字小文字違いの TMPDIR（CUSTOM-TMP）でも -ef 同一性で rc=3 停止する"
        expect_stdout_lacks 'FIXTURE-TMPDIR-GUARD-EXECUTED' "58-E3: suite を 1 本も実行しない"
      fi
    else
      bad "58-E: カスタム TMPDIR / 兄弟ディレクトリ fixture の作成に失敗"
    fi

    # 58-I: 変異検出（空振り防止を本 suite 内で常時実測）
    # 変異 1: ff_tmpdir_root_check を常時 1（一時領域外扱い）へ倒す → 58-A が素通り（rc=0）することを確認
    _tg_mut1="$_tg_fx/mut-disable"
    if _tg_make_repo "$_tg_mut1"; then
      awk '
        /^ff_tmpdir_root_check\(\) \{/ { print; print "  return 1"; next }
        { print }
      ' "$_tg_mut1/tests/run-all.sh" > "$_tg_mut1/tests/run-all.mut.sh"
      if cmp -s "$_tg_mut1/tests/run-all.sh" "$_tg_mut1/tests/run-all.mut.sh"; then
        bad "58-I1: ff_tmpdir_root_check の変異注入が空振りした"
      else
        mv "$_tg_mut1/tests/run-all.mut.sh" "$_tg_mut1/tests/run-all.sh"
        chmod +x "$_tg_mut1/tests/run-all.sh"
        _tg_git -C "$_tg_mut1" add -A >/dev/null 2>&1
        _tg_git -C "$_tg_mut1" commit -qm "mut1" >/dev/null 2>&1
        _tg_run_split "$_tg_mut1/tests/run-all.sh" "$_tg_rec" --
        expect_rc 0 "58-I1: ガード判定を無効化した変異写しは一時領域内で rc=0 素通りする（58-A の検出力対照）"
        expect_stdout_has '^FIXTURE-TMPDIR-GUARD-EXECUTED$' "58-I1: 変異写しでは suite が実行されてしまう"
      fi
    else
      bad "58-I1: 変異 1 用 fixture の作成に失敗"
    fi

    # 変異 2: 物理パス解決（cd -P / pwd -P）を論理パス（cd -L / pwd -L）へ退行 → symlink 経由 58-C1 が素通りすることを確認
    _tg_mut2="$_tg_fx/mut-logical"
    if _tg_make_repo "$_tg_mut2"; then
      # 物理パス解決だけを外し、かつ git rev-parse が物理パスを返すので $sdir 基準の論理パスに落とした退行を再現
      awk '
        /^  if ! phys_root="\$\(CDPATH='\'''\'' cd -P -- "\$target" 2>\/dev\/null && pwd -P\)" \|\| \[\[ -z "\$phys_root" \]\]; then$/ {
          print "  phys_root=\"$sdir\""
          print "  if false; then"
          next
        }
        { print }
      ' "$_tg_mut2/tests/run-all.sh" > "$_tg_mut2/tests/run-all.mut.sh"
      if cmp -s "$_tg_mut2/tests/run-all.sh" "$_tg_mut2/tests/run-all.mut.sh"; then
        bad "58-I2: 物理パス解決の変異注入が空振りした"
      else
        mv "$_tg_mut2/tests/run-all.mut.sh" "$_tg_mut2/tests/run-all.sh"
        chmod +x "$_tg_mut2/tests/run-all.sh"
        _tg_git -C "$_tg_mut2" add -A >/dev/null 2>&1
        _tg_git -C "$_tg_mut2" commit -qm "mut2" >/dev/null 2>&1
        # 一時領域外 symlink 経由で起動すると、論理パスは一時領域外だが -ef 同一性が効かないよう存在しない仮想 TMPDIR ではなく
        # -ef 祖先照合も外した状態で、論理パスだけの退行を対照確認する
        awk '
          /^  if \[\[ -e "\$b" \]\]; then$/ { print "  if false; then"; next }
          { print }
        ' "$_tg_mut2/tests/run-all.sh" > "$_tg_mut2/tests/run-all.mut2.sh"
        if cmp -s "$_tg_mut2/tests/run-all.sh" "$_tg_mut2/tests/run-all.mut2.sh"; then
          bad "58-I2: -ef 祖先照合の変異注入が空振りした"
        else
          mv "$_tg_mut2/tests/run-all.mut2.sh" "$_tg_mut2/tests/run-all.sh"
          chmod +x "$_tg_mut2/tests/run-all.sh"
          _tg_git -C "$_tg_mut2" add -A >/dev/null 2>&1
          _tg_git -C "$_tg_mut2" commit -qm "mut2b" >/dev/null 2>&1
          ln -s "$_tg_mut2" "$_tg_outside/sym-to-mut2"
          _tg_run_split "$_tg_outside/sym-to-mut2/tests/run-all.sh" "$_tg_rec" --
          expect_rc 0 "58-I2: 物理パス解決と -ef 照合を外した変異写しは symlink 経由で rc=0 素通りする（58-C1 の検出力対照）"
          expect_stdout_has '^FIXTURE-TMPDIR-GUARD-EXECUTED$' "58-I2: 変異写しでは symlink 経由で suite が実行されてしまう"
        fi
      fi
    else
      bad "58-I2: 変異 2 用 fixture の作成に失敗"
    fi

    # 変異 3: ff_suite_env_isolate から FF_RUN_ALL_ALLOW_TMPDIR_ROOT の unset を外す → 子 suite へ継承される対照
    _tg_mut3="$_tg_fx/mut-inherit"
    if _tg_make_repo "$_tg_mut3"; then
      awk '
        /^  unset FF_GATE_RECORD_FILE .*FF_RUN_ALL_ALLOW_TMPDIR_ROOT$/ {
          sub(/ FF_RUN_ALL_ALLOW_TMPDIR_ROOT$/, "")
          print
          next
        }
        { print }
      ' "$_tg_mut3/tests/run-all.sh" > "$_tg_mut3/tests/run-all.mut.sh"
      if cmp -s "$_tg_mut3/tests/run-all.sh" "$_tg_mut3/tests/run-all.mut.sh"; then
        bad "58-I3: ff_suite_env_isolate の変異注入が空振りした"
      else
        mv "$_tg_mut3/tests/run-all.mut.sh" "$_tg_mut3/tests/run-all.sh"
        chmod +x "$_tg_mut3/tests/run-all.sh"
        _tg_git -C "$_tg_mut3" add -A >/dev/null 2>&1
        _tg_git -C "$_tg_mut3" commit -qm "mut3" >/dev/null 2>&1
        _tg_probe_mut3="$_tg_fx/child-env-mut3.txt"
        rm -f "$_tg_probe_mut3"
        _tg_run_split "$_tg_mut3/tests/run-all.sh" "$_tg_rec" \
          FF_RUN_ALL_ALLOW_TMPDIR_ROOT=1 TG_ENV_PROBE_FILE="$_tg_probe_mut3" --
        if [ "$RUN_RC" -eq 0 ] && [ -f "$_tg_probe_mut3" ] && grep -qxF 'ALLOW=1' "$_tg_probe_mut3"; then
          ok "58-I3: unset を外した変異写しでは FF_RUN_ALL_ALLOW_TMPDIR_ROOT=1 が子 suite へ漏れる（58-H2 の検出力対照）"
        else
          bad "58-I3: 変異 3 の対照が期待と異なる (rc=${RUN_RC} probe=$(cat "$_tg_probe_mut3" 2>/dev/null || echo MISSING))"
        fi
      fi
    else
      bad "58-I3: 変異 3 用 fixture の作成に失敗"
    fi

    rm -rf "$_tg_outside"
    _TG_OUTSIDE_CLEANUP=""
  fi

  rm -rf "$_tg_fx"
fi

# suite-cases-end: tmpdir-root-guard.sh
