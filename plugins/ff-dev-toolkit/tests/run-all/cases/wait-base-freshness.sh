# shellcheck shell=bash
# RUN_OUT / RUN_RC / RUN_STDOUT / RUN_ERR は verify.sh の expect_* が読む
# shellcheck disable=SC2034
# pipefail-inherited: verify.sh が set -euo pipefail の下で source する
# case 59: 待機明け（GATE_DID_WAIT=1）に base が先行していれば suite 開始前に鮮度停止する（Issue `#3041` / OBS-635）。
#
# verify.sh から source される（ok / bad / expect_* / RUNNER / TESTS_DIR / RUN_WORK を共有）。
# here-doc / here-string 不使用（ACE-86-2）。非同期ブロッカー解除は固定 sleep に頼らず待機ログ同期待機を使う（ACE-2985-2）。

echo ""
echo '== case 59: 待機明けで base が先行していれば suite 開始前に鮮度停止する（Issue `#3041`）=='

if ! command -v git >/dev/null 2>&1; then
  bad "case 59: git が無いため待機明け base 鮮度停止を実測できない"
else
  # 59-0: 実体の FRESHNESS_SUITES が stale-base.sh を参照する suite 集合と一致し、SCRIPTS に登録済みであることを固定する
  _wbf_declared="$(awk '
    /^FRESHNESS_SUITES=\($/ { in_arr = 1; next }
    in_arr && /^\)$/ { in_arr = 0; next }
    in_arr {
      gsub(/^[[:space:]]*"/, ""); gsub(/"[[:space:]]*$/, "")
      if ($0 != "") print
    }
  ' "$RUNNER" | LC_ALL=C sort)"
  _wbf_actual=""
  for _wbf_v in "$TESTS_DIR"/*/verify.sh; do
    [ -f "$_wbf_v" ] || continue
    _wbf_n="${_wbf_v%/*}"; _wbf_n="${_wbf_n##*/}"
    [ "$_wbf_n" = "run-all" ] && continue
    if grep -qF 'stale-base.sh' "$_wbf_v"; then
      _wbf_actual="${_wbf_actual:+${_wbf_actual}
}${_wbf_n}"
    fi
  done
  _wbf_actual="$(printf '%s\n' "$_wbf_actual" | sed '/^$/d' | LC_ALL=C sort)"
  if [ -n "$_wbf_declared" ] && [ "$_wbf_declared" = "$_wbf_actual" ]; then
    ok "59-0: run-all.sh の FRESHNESS_SUITES が stale-base.sh を読む suite 実体集合と一致する（$(printf '%s' "$_wbf_declared" | tr '\n' ' ')）"
  else
    bad "59-0: FRESHNESS_SUITES が実体集合と不一致（declared=[${_wbf_declared}] actual=[${_wbf_actual}]）"
  fi
  _wbf_reg_ok=1
  while IFS= read -r _wbf_fn; do
    [ -n "$_wbf_fn" ] || continue
    if ! grep -qF "\"\$SCRIPT_DIR/${_wbf_fn}/verify.sh\"" "$RUNNER"; then
      _wbf_reg_ok=0
    fi
  done < <(printf '%s\n' "$_wbf_declared")
  if [ -n "$_wbf_declared" ] && [ "$_wbf_reg_ok" -eq 1 ]; then
    ok "59-0: FRESHNESS_SUITES の全要素が SCRIPTS へ登録されている"
  else
    bad "59-0: FRESHNESS_SUITES に SCRIPTS 未登録の要素がある"
  fi

  _wbf_git() {
    env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR \
      -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES -u GIT_PREFIX \
      git -c commit.gpgsign=false -c user.email=t@example.invalid -c user.name=T -c init.defaultBranch=develop "$@"
  }

  _wbf_fx="$RUN_WORK/ff-wait-base-freshness"
  rm -rf "$_wbf_fx"
  mkdir -p "$_wbf_fx/bin" "$_wbf_fx/wait-state"
  _wbf_wdir="$_wbf_fx/wait-state"
  _wbf_fake_ps="$_wbf_fx/fake-ps.txt"
  _wbf_rec="$_wbf_fx/gate-record"
  _wbf_real_ps="$(command -v ps)"
  _wbf_real_git="$(command -v git)"
  : > "$_wbf_fake_ps"

  # 待機ブロッカーを注入するための ps stub（case 55 と同じ形式）
  printf '%s\n' \
    '#!/usr/bin/env bash' \
    'real_ps="${WBF_REAL_PS:?}"' \
    'fake_ps="${WBF_FAKE_PS_FILE:-}"' \
    'if [ "${1:-}" = "-o" ]; then exec "$real_ps" "$@"; fi' \
    'if [ "${1:-}" = "-ww" ] && [ "${2:-}" = "-eo" ]; then' \
    '  pid="$PPID"; i=0' \
    '  while [ "$i" -lt 10 ] && [ -n "$pid" ] && [ "$pid" != 0 ] && [ "$pid" != 1 ]; do' \
    '    ppid="$("$real_ps" -o ppid= -p "$pid" 2>/dev/null | tr -d "[:space:]")" || exit 1' \
    '    printf "%s %s bash verify.sh\n" "$pid" "${ppid:-1}"' \
    '    pid="$ppid"; i=$((i + 1))' \
    '  done' \
    '  if [ -n "$fake_ps" ] && [ -f "$fake_ps" ]; then' \
    '    while IFS="|" read -r fp fpp fa || [ -n "${fp:-}" ]; do' \
    '      [ -n "${fp:-}" ] || continue' \
    '      printf "%s %s %s\n" "$fp" "${fpp:-1}" "$fa"' \
    '    done < "$fake_ps"' \
    '  fi' \
    '  exit 0' \
    'fi' \
    'if [ "${1:-}" = "-ww" ] && [ "${2:-}" = "-o" ] && [ "${3:-}" = "args=" ] && [ "${4:-}" = "-p" ]; then' \
    '  target="${5:-}"' \
    '  if [ -n "$fake_ps" ] && [ -f "$fake_ps" ]; then' \
    '    while IFS="|" read -r fp _fpp fa || [ -n "${fp:-}" ]; do' \
    '      if [ "$fp" = "$target" ]; then printf "%s\n" "$fa"; exit 0; fi' \
    '    done < "$fake_ps"' \
    '  fi' \
    '  exec "$real_ps" "$@"' \
    'fi' \
    'exec "$real_ps" "$@"' > "$_wbf_fx/bin/ps"
  chmod +x "$_wbf_fx/bin/ps"

  # オフライン fetch 失敗（userinfo 含むエラー）を模擬する専用 git stub（59-F のみ PATH へ載せる）
  mkdir -p "$_wbf_fx/offline-bin"
  printf '%s\n' \
    '#!/usr/bin/env bash' \
    'real_git="${WBF_REAL_GIT:?}"' \
    'for _a in "$@"; do' \
    '  if [ "$_a" = "fetch" ]; then' \
    '    echo "fatal: unable to access '\''https://testuser:SYNTHETIC-SECRET-TOKEN-3041@example.invalid/repo.git/'\'': Could not resolve host: example.invalid" >&2' \
    '    exit 128' \
    '  fi' \
    'done' \
    'exec "$real_git" "$@"' > "$_wbf_fx/offline-bin/git"
  chmod +x "$_wbf_fx/offline-bin/git"

  _wbf_seq=0
  _wbf_out_log="$_wbf_fx/run-0.out"
  _wbf_err_log="$_wbf_fx/run-0.err"
  _wbf_bg_pids=""
  _wbf_kill_bg() {
    local p
    for p in $_wbf_bg_pids; do
      kill "$p" 2>/dev/null || true
      wait "$p" 2>/dev/null || true
    done
    _wbf_bg_pids=""
  }
  _wbf_prepare_logs() {
    _wbf_seq=$((_wbf_seq + 1))
    _wbf_out_log="$_wbf_fx/run-${_wbf_seq}.out"
    _wbf_err_log="$_wbf_fx/run-${_wbf_seq}.err"
    : > "$_wbf_out_log"
    : > "$_wbf_err_log"
  }
  _wbf_wait_for_err() { # <fixed-needle> [max-ticks] [err-file]
    local needle="$1" max_ticks="${2:-160}" logf="${3:-$_wbf_err_log}" i=0
    while [ "$i" -lt "$max_ticks" ]; do
      if [ -f "$logf" ] && grep -qF -- "$needle" "$logf" 2>/dev/null; then
        return 0
      fi
      sleep 0.05
      i=$((i + 1))
    done
    return 1
  }

  # 隔離 bare origin + work clone + writer clone を $1 配下へ構築する。
  # 第 2 引数 "with-freshness" で changelog-fragments / shared-version-convergence を SCRIPTS へ含める。
  _wbf_make_env() { # <dir> <mode: changed-only|with-freshness>
    local dir="$1" mode="$2"
    local seed="${dir}/seed" bare="${dir}/origin.git" repo="${dir}/repo" writer="${dir}/writer"
    rm -rf "$dir"
    mkdir -p "$seed/tests/ok-probe" "$seed/tests/req-probe" "$seed/tests/lib" "$seed/tests/changed-select" "$seed/scripts" "$seed/app" || return 1
    printf '%s\n' '#!/usr/bin/env bash' '# run-all-depends: app/' 'echo "FIXTURE-WBF-OK-EXECUTED"' 'exit 0' \
      > "$seed/tests/ok-probe/verify.sh"
    printf '%s\n' \
      '#!/usr/bin/env bash' \
      '# run-all-depends: never-touched-req/' \
      'if false; then' \
      '  echo "○ skip: 名簿掲載の材料（この分岐は実行されない）"' \
      '  exit 0' \
      'fi' \
      'echo "FIXTURE-WBF-REQ-EXECUTED"' \
      'exit 0' \
      > "$seed/tests/req-probe/verify.sh"
    chmod +x "$seed/tests/ok-probe/verify.sh" "$seed/tests/req-probe/verify.sh"
    if [ "$mode" = "with-freshness" ]; then
      mkdir -p "$seed/tests/changelog-fragments" "$seed/tests/shared-version-convergence"
      printf '%s\n' '#!/usr/bin/env bash' '# run-all-depends: never-touched-cf/' 'echo "FIXTURE-WBF-FRESHNESS-EXECUTED"' 'exit 0' \
        > "$seed/tests/changelog-fragments/verify.sh"
      printf '%s\n' '#!/usr/bin/env bash' '# run-all-depends: never-touched-svc/' 'echo "FIXTURE-WBF-SVC-EXECUTED"' 'exit 0' \
        > "$seed/tests/shared-version-convergence/verify.sh"
      chmod +x "$seed/tests/changelog-fragments/verify.sh" "$seed/tests/shared-version-convergence/verify.sh"
    fi
    cp "$TESTS_DIR/lib/gate-in-flight.sh" "$seed/tests/lib/gate-in-flight.sh"
    cp "$TESTS_DIR/changed-select/select.sh" "$seed/tests/changed-select/select.sh"
    cp "$TESTS_DIR/../scripts/record-gate-head.sh" "$seed/scripts/record-gate-head.sh"
    printf 'baseline\n' > "$seed/app/target.txt"
    awk -v mode="$mode" '
      /^  SCRIPTS=\($/ {
        print
        print "    \"$SCRIPT_DIR/ok-probe/verify.sh\""
        print "    \"$SCRIPT_DIR/req-probe/verify.sh\""
        if (mode == "with-freshness") {
          print "    \"$SCRIPT_DIR/changelog-fragments/verify.sh\""
          print "    \"$SCRIPT_DIR/shared-version-convergence/verify.sh\""
        }
        in_scripts = 1
        next
      }
      in_scripts && /^  \)$/ { in_scripts = 0; print; next }
      in_scripts { next }
      /^REQUIRED_SUITES=\($/ {
        print
        print "  req-probe"
        in_required = 1
        next
      }
      in_required && /^\)$/ { in_required = 0; print; next }
      in_required { next }
      /^MISS_PROBE_BASELINE=\($/ {
        print
        print "  ok-probe"
        print "  req-probe"
        if (mode == "with-freshness") {
          print "  changelog-fragments"
          print "  shared-version-convergence"
        }
        in_baseline = 1
        next
      }
      in_baseline && /^\)$/ { in_baseline = 0; print; next }
      in_baseline { next }
      { print }
    ' "$RUNNER" > "$seed/tests/run-all.sh"
    chmod +x "$seed/tests/run-all.sh"
    [ "$(grep -c '^  ok-probe$' "$seed/tests/run-all.sh")" -eq 1 ] || return 1

    _wbf_git -C "$seed" init -q . >/dev/null 2>&1 || return 1
    _wbf_git -C "$seed" add -A >/dev/null 2>&1 || return 1
    _wbf_git -C "$seed" commit -qm "wbf-base" >/dev/null 2>&1 || return 1
    _wbf_git -C "$seed" branch -M develop >/dev/null 2>&1 || return 1
    _wbf_git clone -q --bare "$seed" "$bare" >/dev/null 2>&1 || return 1
    _wbf_git -C "$bare" symbolic-ref HEAD refs/heads/develop >/dev/null 2>&1 || return 1
    _wbf_git clone -q "$bare" "$repo" >/dev/null 2>&1 || return 1
    _wbf_git clone -q "$bare" "$writer" >/dev/null 2>&1 || return 1
    _wbf_git -C "$repo" checkout -q -b feature/wbf-test >/dev/null 2>&1 || return 1
    printf 'feature change\n' >> "$repo/app/target.txt"
    _wbf_git -C "$repo" add app/target.txt >/dev/null 2>&1 || return 1
    _wbf_git -C "$repo" commit -qm "feature commit" >/dev/null 2>&1 || return 1
  }

  _wbf_advance_origin() { # <writer_dir> [branch=develop] [msg]
    local writer="$1" branch="${2:-develop}" msg="${3:-origin advance}"
    _wbf_git -C "$writer" checkout -q "$branch" >/dev/null 2>&1 || return 1
    printf '%s\n' "$msg" >> "$writer/origin-advance.txt"
    _wbf_git -C "$writer" add origin-advance.txt >/dev/null 2>&1 || return 1
    _wbf_git -C "$writer" commit -qm "$msg" >/dev/null 2>&1 || return 1
    _wbf_git -C "$writer" push -q origin "$branch" >/dev/null 2>&1 || return 1
  }

  _wbf_run_split() { # <runner_path> <rec_path> <env_args...> -- <runner_args...>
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
    if env -u FF_RUN_ALL_NESTED -u FF_RUN_ALL_FAST -u FF_RUN_ALL_FULL -u FF_RUN_ALL_CHANGED \
      -u FF_RUN_ALL_SELECT_ONLY -u FF_RUN_ALL_CHANGED_FILES_FROM \
      -u FF_RUN_ALL_ALLOW_SKIP -u FF_RUN_ALL_ALLOW_DIRTY -u FF_RUN_ALL_ALLOW_MISSING_MCP_DEPS \
      -u FF_RUN_ALL_ALLOW_TMPDIR_ROOT -u FF_RUN_ALL_CHECK_REGISTRATION -u FF_RUN_ALL_DUMP_DECLARATIONS \
      -u FF_RUN_ALL_WAIT -u FF_RUN_ALL_WAIT_MAX_SECONDS -u FF_RUN_ALL_WAIT_DIR -u FF_RUN_ALL_WAIT_POLL_INTERVAL \
      -u FF_GATE_RECORD -u FF_RELEASE_GATE_HEAD -u GITHUB_ACTIONS \
      FF_RUN_ALL_ALLOW_TMPDIR_ROOT=1 FF_RUN_ALL_JOBS=1 FF_GATE_RECORD_FILE="$rec" \
      FF_RUN_ALL_WAIT_DIR="$_wbf_wdir" FF_RUN_ALL_WAIT_POLL_INTERVAL=0.1 \
      WBF_FAKE_PS_FILE="$_wbf_fake_ps" WBF_REAL_PS="$_wbf_real_ps" WBF_REAL_GIT="$_wbf_real_git" \
      PATH="$_wbf_fx/bin:$PATH" \
      ${envs[@]+"${envs[@]}"} \
      bash "$rpath" ${rargs[@]+"${rargs[@]}"} \
      >"$_wbf_out_log" 2>"$_wbf_err_log"; then
      RUN_RC=0
    else
      RUN_RC=$?
    fi
    RUN_STDOUT="$(cat "$_wbf_out_log" 2>/dev/null || true)"
    RUN_ERR="$(cat "$_wbf_err_log" 2>/dev/null || true)"
    RUN_OUT="${RUN_STDOUT}
${RUN_ERR}"
  }

  # 59-A: AC1 — FF_RUN_ALL_CHANGED=1（鮮度 suite を含まない部分選択）の待機中に origin/develop が進むと開始前に鮮度停止
  if ! _wbf_make_env "$_wbf_fx/case-a" changed-only; then
    bad "59-A: fixture リポジトリの構築に失敗"
  else
    _wbf_a_sync="$_wbf_fx/case-a.synced"
    rm -f "$_wbf_a_sync" "$_wbf_rec"
    printf 'SENTINEL-FETCH-HEAD-59A\n' > "$_wbf_fx/case-a/repo/.git/FETCH_HEAD"
    printf '4194321|1|bash /x/run-all.sh\n' > "$_wbf_fake_ps"
    _wbf_prepare_logs
    (
      if _wbf_wait_for_err "4194321:/x/run-all.sh" 160 "$_wbf_err_log"; then
        _wbf_advance_origin "$_wbf_fx/case-a/writer" develop "advance-during-wait-59a"
        : > "$_wbf_a_sync"
        : > "$_wbf_fake_ps"
      fi
    ) &
    _wbf_bg_pids="$!"
    _wbf_run_split "$_wbf_fx/case-a/repo/tests/run-all.sh" "$_wbf_rec" \
      FF_RUN_ALL_WAIT=1 FF_RUN_ALL_WAIT_MAX_SECONDS=15 FF_RUN_ALL_CHANGED=1 --
    _wbf_kill_bg
    : > "$_wbf_fake_ps"
    [ -e "$_wbf_a_sync" ] && ok "59-A: 待機ログ確認後に origin/develop 前進・ブロッカー解除が同期実行された" || bad "59-A: 同期が成立しなかった"
    expect_rc 1 "59-A: FF_RUN_ALL_CHANGED=1 待機明けで base 先行を検知して rc=1 停止（AC1）"
    expect_err_has '^✗ 鮮度: 待機中に base（origin/develop）が HEAD より先行したため停止しました' "59-A: 鮮度停止理由を stderr へ出力する（AC1）"
    expect_err_has 'git merge origin/develop' "59-A: git merge による取り込みを案内する（AC1）"
    expect_err_has 'git rebase origin/develop' "59-A: git rebase による取り込みを案内する（AC1）"
    expect_err_has 'FF_RUN_ALL_ALLOW_TMPDIR_ROOT=1 .*FF_RUN_ALL_WAIT=1 FF_RUN_ALL_CHANGED=1 bash ' "59-A: 元のオプトアウトとモードを維持した再実行コマンドを案内する"
    expect_stdout_lacks 'FIXTURE-WBF-OK-EXECUTED' "59-A: suite を 1 本も実行しない（AC1）"
    expect_stdout_lacks '^suites: total=' "59-A: サマリー行を出さない"
    expect_stdout_lacks '^🎯 変更ベースの選択:' "59-A: 選択開始ヘッダを出さない"
    if [ -e "$_wbf_rec" ]; then
      bad "59-A: 鮮度停止した実行が gate-record を作成している"
    else
      ok "59-A: 鮮度停止した実行は gate-record を作成しない"
    fi
    if [ -z "$(find "$_wbf_wdir/waiting" "$_wbf_wdir/active" -mindepth 1 2>/dev/null)" ]; then
      ok "59-A: 鮮度停止後に waiting / active マーカーを残さない"
    else
      bad "59-A: 鮮度停止後に待機マーカーが残存している"
    fi
    if [ "$(_wbf_git -C "$_wbf_fx/case-a/repo" rev-parse origin/develop)" = "$(_wbf_git -C "$_wbf_fx/case-a/writer" rev-parse HEAD)" ]; then
      ok "59-A: 明示 refspec の fetch でローカルの origin/develop が最新へ更新されている"
    else
      bad "59-A: ローカルの origin/develop が最新へ更新されていない"
    fi
    if [ "$(cat "$_wbf_fx/case-a/repo/.git/FETCH_HEAD" 2>/dev/null || true)" = "SENTINEL-FETCH-HEAD-59A" ]; then
      ok "59-A: fetch 時に利用者の FETCH_HEAD を上書きしない（--no-write-fetch-head）"
    else
      bad "59-A: fetch 時に利用者の FETCH_HEAD が上書きされた"
    fi
  fi

  # 59-B: AC1 — 鮮度検査 suite を含む既定一覧（FF_RUN_ALL_CHANGED なし）の待機中に origin/develop が進むと鮮度停止・既存記録不変
  if ! _wbf_make_env "$_wbf_fx/case-b" with-freshness; then
    bad "59-B: fixture リポジトリの構築に失敗"
  else
    _wbf_b_sync="$_wbf_fx/case-b.synced"
    rm -f "$_wbf_b_sync"
    printf 'SENTINEL_RECORD_59B\n' > "$_wbf_rec"
    printf '4194322|1|bash /x/run-all.sh\n' > "$_wbf_fake_ps"
    _wbf_prepare_logs
    (
      if _wbf_wait_for_err "4194322:/x/run-all.sh" 160 "$_wbf_err_log"; then
        _wbf_advance_origin "$_wbf_fx/case-b/writer" develop "advance-during-wait-59b"
        : > "$_wbf_b_sync"
        : > "$_wbf_fake_ps"
      fi
    ) &
    _wbf_bg_pids="$!"
    _wbf_run_split "$_wbf_fx/case-b/repo/tests/run-all.sh" "$_wbf_rec" \
      FF_RUN_ALL_WAIT=1 FF_RUN_ALL_WAIT_MAX_SECONDS=15 --
    _wbf_kill_bg
    : > "$_wbf_fake_ps"
    [ -e "$_wbf_b_sync" ] && ok "59-B: 待機ログ確認後に origin/develop 前進・ブロッカー解除が同期実行された" || bad "59-B: 同期が成立しなかった"
    expect_rc 1 "59-B: 鮮度 suite を含む既定一覧の待機明けで base 先行を検知して rc=1 停止（AC1）"
    expect_err_has '^✗ 鮮度: 待機中に base（origin/develop）が HEAD より先行したため停止しました' "59-B: 鮮度停止理由を stderr へ出力する（AC1）"
    expect_err_has 'git merge origin/develop' "59-B: git merge を案内する"
    expect_err_has 'git rebase origin/develop' "59-B: git rebase を案内する"
    expect_stdout_lacks 'FIXTURE-WBF-OK-EXECUTED' "59-B: 一般 suite を実行しない"
    expect_stdout_lacks 'FIXTURE-WBF-FRESHNESS-EXECUTED' "59-B: 鮮度 suite も実行しない"
    if [ "$(cat "$_wbf_rec" 2>/dev/null || true)" = "SENTINEL_RECORD_59B" ]; then
      ok "59-B: 鮮度停止時に既存の gate-record を汚さない"
    else
      bad "59-B: 既存の gate-record が上書き・改変された: $(cat "$_wbf_rec" 2>/dev/null || echo MISSING)"
    fi

    # 59-B2: 独立 fixture で明示引数の鮮度検査 suite（shared-version-convergence）を指定した場合も待機中先行を fetch で検知し鮮度停止する
    if ! _wbf_make_env "$_wbf_fx/case-b2" with-freshness; then
      bad "59-B2: fixture リポジトリの構築に失敗"
    else
      _wbf_b2_sync="$_wbf_fx/case-b2.synced"
      rm -f "$_wbf_b2_sync" "$_wbf_rec"
      printf '4194323|1|bash /x/run-all.sh\n' > "$_wbf_fake_ps"
      _wbf_prepare_logs
      (
        if _wbf_wait_for_err "4194323:/x/run-all.sh" 160 "$_wbf_err_log"; then
          _wbf_advance_origin "$_wbf_fx/case-b2/writer" develop "advance-during-wait-59b2"
          : > "$_wbf_b2_sync"
          : > "$_wbf_fake_ps"
        fi
      ) &
      _wbf_bg_pids="$!"
      _wbf_run_split "$_wbf_fx/case-b2/repo/tests/run-all.sh" "$_wbf_rec" \
        FF_RUN_ALL_WAIT=1 FF_RUN_ALL_WAIT_MAX_SECONDS=15 -- \
        "$_wbf_fx/case-b2/repo/tests/shared-version-convergence/verify.sh"
      _wbf_kill_bg
      : > "$_wbf_fake_ps"
      [ -e "$_wbf_b2_sync" ] && ok "59-B2: 待機ログ確認後に origin 前進・ブロッカー解除が同期実行された" || bad "59-B2: 同期が成立しなかった"
      expect_rc 1 "59-B2: 明示引数の shared-version-convergence 待機明けでも base 先行で rc=1 停止"
      expect_err_has '^✗ 鮮度: 待機中に base（origin/develop）が HEAD より先行したため停止しました' "59-B2: 鮮度停止理由を出力"
      expect_err_has 'shared-version-convergence/verify\.sh' "59-B2: 明示引数を保持した再実行コマンドを案内"
      expect_stdout_lacks 'FIXTURE-WBF-SVC-EXECUTED' "59-B2: 明示 suite を実行しない"
    fi
  fi

  # 59-C: AC2 — 待機中に origin/develop が進んでいないときは従来どおり選択 suite を実行して通過
  if ! _wbf_make_env "$_wbf_fx/case-c" with-freshness; then
    bad "59-C: fixture リポジトリの構築に失敗"
  else
    _wbf_c_sync="$_wbf_fx/case-c.synced"
    rm -f "$_wbf_c_sync" "$_wbf_rec"
    printf '4194324|1|bash /x/run-all.sh\n' > "$_wbf_fake_ps"
    _wbf_prepare_logs
    (
      if _wbf_wait_for_err "4194324:/x/run-all.sh" 160 "$_wbf_err_log"; then
        : > "$_wbf_c_sync"
        : > "$_wbf_fake_ps"
      fi
    ) &
    _wbf_bg_pids="$!"
    _wbf_run_split "$_wbf_fx/case-c/repo/tests/run-all.sh" "$_wbf_rec" \
      FF_RUN_ALL_WAIT=1 FF_RUN_ALL_WAIT_MAX_SECONDS=15 FF_RUN_ALL_CHANGED=1 --
    _wbf_kill_bg
    : > "$_wbf_fake_ps"
    [ -e "$_wbf_c_sync" ] && ok "59-C: 待機ログ確認後にブロッカー解除が同期実行された" || bad "59-C: 同期が成立しなかった"
    expect_rc 0 "59-C: 待機中に origin/develop が進んでいない FF_RUN_ALL_CHANGED=1 は rc=0 で通過（AC2）"
    expect_stdout_has '^FIXTURE-WBF-OK-EXECUTED$' "59-C: 選択された suite が従来どおり実行される（AC2）"
    expect_err_lacks '^✗ 鮮度:' "59-C: 非先行時に鮮度停止メッセージを出さない"
    if [ -f "$_wbf_rec" ] && grep -qF 'STATUS=partial' "$_wbf_rec" && grep -qF 'MODE=changed' "$_wbf_rec"; then
      ok "59-C: 非先行通過時は gate-record が正常に書かれる"
    else
      bad "59-C: 非先行通過時の gate-record が不正: $(cat "$_wbf_rec" 2>/dev/null || echo MISSING)"
    fi

    # 59-C2: 鮮度 suite を含む既定一覧も、非先行なら全 suite 実行して STATUS=pass
    _wbf_c2_sync="$_wbf_fx/case-c2.synced"
    rm -f "$_wbf_c2_sync" "$_wbf_rec"
    printf '4194325|1|bash /x/run-all.sh\n' > "$_wbf_fake_ps"
    _wbf_prepare_logs
    (
      if _wbf_wait_for_err "4194325:/x/run-all.sh" 160 "$_wbf_err_log"; then
        : > "$_wbf_c2_sync"
        : > "$_wbf_fake_ps"
      fi
    ) &
    _wbf_bg_pids="$!"
    _wbf_run_split "$_wbf_fx/case-c/repo/tests/run-all.sh" "$_wbf_rec" \
      FF_RUN_ALL_WAIT=1 FF_RUN_ALL_WAIT_MAX_SECONDS=15 --
    _wbf_kill_bg
    : > "$_wbf_fake_ps"
    [ -e "$_wbf_c2_sync" ] && ok "59-C2: 待機ログ確認後にブロッカー解除が同期実行された" || bad "59-C2: 同期が成立しなかった"
    expect_rc 0 "59-C2: 待機中に非先行の既定一覧は rc=0 で完走（AC2）"
    expect_stdout_has '^FIXTURE-WBF-OK-EXECUTED$' "59-C2: 一般 suite が実行される"
    expect_stdout_has '^FIXTURE-WBF-FRESHNESS-EXECUTED$' "59-C2: 鮮度 suite が実行される"
    if [ -f "$_wbf_rec" ] && grep -qF 'STATUS=pass' "$_wbf_rec"; then
      ok "59-C2: 既定一覧の非先行通過で STATUS=pass の gate-record が書かれる"
    else
      bad "59-C2: 既定一覧の gate-record が不正: $(cat "$_wbf_rec" 2>/dev/null || echo MISSING)"
    fi
  fi

  # 59-D: AC3 — 待機が発生しなかった（GATE_DID_WAIT=0）ときは fetch も鮮度停止も行わず既存契約を維持
  if ! _wbf_make_env "$_wbf_fx/case-d" with-freshness; then
    bad "59-D: fixture リポジトリの構築に失敗"
  else
    _wbf_d_before="$(_wbf_git -C "$_wbf_fx/case-d/repo" rev-parse origin/develop)"
    _wbf_advance_origin "$_wbf_fx/case-d/writer" develop "advance-no-wait-59d"
    : > "$_wbf_fake_ps"
    rm -f "$_wbf_rec"
    _wbf_prepare_logs
    _wbf_run_split "$_wbf_fx/case-d/repo/tests/run-all.sh" "$_wbf_rec" FF_RUN_ALL_CHANGED=1 --
    expect_rc 0 "59-D1: 通常起動（FF_RUN_ALL_WAIT 未指定・GATE_DID_WAIT=0）は従来どおり rc=0（AC3）"
    expect_stdout_has '^FIXTURE-WBF-OK-EXECUTED$' "59-D1: 通常起動では従来どおり suite を実行する（AC3）"
    expect_err_lacks '待機明けの base 鮮度確認' "59-D1: 待機なし起動で待機明け鮮度確認を実行しない"
    if [ "$(_wbf_git -C "$_wbf_fx/case-d/repo" rev-parse origin/develop)" = "$_wbf_d_before" ]; then
      ok "59-D1: 通常起動では不要な git fetch を実行しない（AC3）"
    else
      bad "59-D1: 通常起動（GATE_DID_WAIT=0）で origin/develop が fetch されてしまった"
    fi

    rm -f "$_wbf_rec"
    _wbf_prepare_logs
    _wbf_run_split "$_wbf_fx/case-d/repo/tests/run-all.sh" "$_wbf_rec" \
      FF_RUN_ALL_WAIT=1 FF_RUN_ALL_WAIT_MAX_SECONDS=15 FF_RUN_ALL_CHANGED=1 --
    expect_rc 0 "59-D2: FF_RUN_ALL_WAIT=1 でも先行処理なし（GATE_DID_WAIT=0）なら従来どおり rc=0（AC3）"
    expect_stdout_has '^FIXTURE-WBF-OK-EXECUTED$' "59-D2: GATE_DID_WAIT=0 では従来どおり suite を実行する"
    if [ "$(_wbf_git -C "$_wbf_fx/case-d/repo" rev-parse origin/develop)" = "$_wbf_d_before" ]; then
      ok "59-D2: 待機が発生しなかった FF_RUN_ALL_WAIT=1 でも不要な git fetch を実行しない（AC3）"
    else
      bad "59-D2: GATE_DID_WAIT=0 で origin/develop が fetch されてしまった"
    fi
  fi

  # 59-E: CI 条件（GITHUB_ACTIONS=true）は fetch せず job 開始時点の remote-tracking ref のみで照合
  if ! _wbf_make_env "$_wbf_fx/case-e" changed-only; then
    bad "59-E: fixture リポジトリの構築に失敗"
  else
    _wbf_e_before="$(_wbf_git -C "$_wbf_fx/case-e/repo" rev-parse origin/develop)"
    _wbf_e1_sync="$_wbf_fx/case-e1.synced"
    rm -f "$_wbf_e1_sync" "$_wbf_rec"
    printf '4194326|1|bash /x/run-all.sh\n' > "$_wbf_fake_ps"
    _wbf_prepare_logs
    (
      if _wbf_wait_for_err "4194326:/x/run-all.sh" 160 "$_wbf_err_log"; then
        _wbf_advance_origin "$_wbf_fx/case-e/writer" develop "advance-ci-59e1"
        : > "$_wbf_e1_sync"
        : > "$_wbf_fake_ps"
      fi
    ) &
    _wbf_bg_pids="$!"
    _wbf_run_split "$_wbf_fx/case-e/repo/tests/run-all.sh" "$_wbf_rec" \
      GITHUB_ACTIONS=true FF_RUN_ALL_WAIT=1 FF_RUN_ALL_WAIT_MAX_SECONDS=15 FF_RUN_ALL_CHANGED=1 --
    _wbf_kill_bg
    : > "$_wbf_fake_ps"
    [ -e "$_wbf_e1_sync" ] && ok "59-E1: CI 待機ログ確認後に origin 前進・解除が同期実行された" || bad "59-E1: 同期が成立しなかった"
    expect_rc 0 "59-E1: CI（GITHUB_ACTIONS=true）は待機中に進んだ remote を fetch せず job 開始時点の ref で rc=0"
    expect_stdout_has '^FIXTURE-WBF-OK-EXECUTED$' "59-E1: CI 条件で suite を完走する"
    if [ "$(_wbf_git -C "$_wbf_fx/case-e/repo" rev-parse origin/develop)" = "$_wbf_e_before" ]; then
      ok "59-E1: CI 条件で origin/develop が fetch により動いていない"
    else
      bad "59-E1: CI 条件なのに origin/develop が fetch で更新された"
    fi

    # 59-E2: CI でも job 開始時点の remote-tracking ref 自体が HEAD より先行していれば鮮度停止する
    _wbf_git -C "$_wbf_fx/case-e/repo" fetch -q origin "+refs/heads/develop:refs/remotes/origin/develop"
    _wbf_e2_sync="$_wbf_fx/case-e2.synced"
    rm -f "$_wbf_e2_sync" "$_wbf_rec"
    printf '4194327|1|bash /x/run-all.sh\n' > "$_wbf_fake_ps"
    _wbf_prepare_logs
    (
      if _wbf_wait_for_err "4194327:/x/run-all.sh" 160 "$_wbf_err_log"; then
        : > "$_wbf_e2_sync"
        : > "$_wbf_fake_ps"
      fi
    ) &
    _wbf_bg_pids="$!"
    _wbf_run_split "$_wbf_fx/case-e/repo/tests/run-all.sh" "$_wbf_rec" \
      GITHUB_ACTIONS=true FF_RUN_ALL_WAIT=1 FF_RUN_ALL_WAIT_MAX_SECONDS=15 FF_RUN_ALL_CHANGED=1 --
    _wbf_kill_bg
    : > "$_wbf_fake_ps"
    [ -e "$_wbf_e2_sync" ] && ok "59-E2: CI 先行 ref の同期が成立した" || bad "59-E2: 同期が成立しなかった"
    expect_rc 1 "59-E2: CI 条件でも job 開始時点の ref が HEAD より先行していれば rc=1 で鮮度停止"
    expect_err_has '^✗ 鮮度: 待機中に base（origin/develop）が HEAD より先行したため停止しました' "59-E2: CI 先行 ref でも鮮度停止理由を出す"
    expect_stdout_lacks 'FIXTURE-WBF-OK-EXECUTED' "59-E2: suite を 1 本も実行しない"
  fi

  # 59-F: オフライン / fetch 失敗 — userinfo 秘匿警告＋ローカル参照照合（非先行は続行・既知の先行は停止）
  if ! _wbf_make_env "$_wbf_fx/case-f" changed-only; then
    bad "59-F: fixture リポジトリの構築に失敗"
  else
    _wbf_f1_sync="$_wbf_fx/case-f1.synced"
    rm -f "$_wbf_f1_sync" "$_wbf_rec"
    printf '4194328|1|bash /x/run-all.sh\n' > "$_wbf_fake_ps"
    _wbf_prepare_logs
    (
      if _wbf_wait_for_err "4194328:/x/run-all.sh" 160 "$_wbf_err_log"; then
        : > "$_wbf_f1_sync"
        : > "$_wbf_fake_ps"
      fi
    ) &
    _wbf_bg_pids="$!"
    _wbf_run_split "$_wbf_fx/case-f/repo/tests/run-all.sh" "$_wbf_rec" \
      PATH="$_wbf_fx/offline-bin:$_wbf_fx/bin:$PATH" \
      FF_RUN_ALL_WAIT=1 FF_RUN_ALL_WAIT_MAX_SECONDS=15 FF_RUN_ALL_CHANGED=1 --
    _wbf_kill_bg
    : > "$_wbf_fake_ps"
    [ -e "$_wbf_f1_sync" ] && ok "59-F1: オフライン模擬の同期が成立した" || bad "59-F1: 同期が成立しなかった"
    expect_rc 0 "59-F1: オフライン fetch 失敗時はローカル参照が非先行なら無用に壊さず rc=0 で続行"
    expect_err_has '⚠️  待機明けの base 鮮度確認: origin/develop を fetch できませんでした' "59-F1: fetch 失敗を stderr へ警告する"
    expect_err_has 'https://\*\*\*@example\.invalid' "59-F1: fetch エラーの URL userinfo を伏せて表示する"
    expect_err_lacks 'SYNTHETIC-SECRET-TOKEN-3041' "59-F1: 認証トークンを生で出力しない"
    expect_stdout_has '^FIXTURE-WBF-OK-EXECUTED$' "59-F1: 後段の suite 実行へ進む"

    # 59-F2: fetch に失敗しても、手元のローカル参照が既に HEAD より先行していれば鮮度停止する
    _wbf_advance_origin "$_wbf_fx/case-f/writer" develop "advance-offline-local-59f2"
    _wbf_git -C "$_wbf_fx/case-f/repo" fetch -q origin "+refs/heads/develop:refs/remotes/origin/develop"
    _wbf_f2_sync="$_wbf_fx/case-f2.synced"
    rm -f "$_wbf_f2_sync" "$_wbf_rec"
    printf '4194329|1|bash /x/run-all.sh\n' > "$_wbf_fake_ps"
    _wbf_prepare_logs
    (
      if _wbf_wait_for_err "4194329:/x/run-all.sh" 160 "$_wbf_err_log"; then
        : > "$_wbf_f2_sync"
        : > "$_wbf_fake_ps"
      fi
    ) &
    _wbf_bg_pids="$!"
    _wbf_run_split "$_wbf_fx/case-f/repo/tests/run-all.sh" "$_wbf_rec" \
      PATH="$_wbf_fx/offline-bin:$_wbf_fx/bin:$PATH" \
      FF_RUN_ALL_WAIT=1 FF_RUN_ALL_WAIT_MAX_SECONDS=15 FF_RUN_ALL_CHANGED=1 --
    _wbf_kill_bg
    : > "$_wbf_fake_ps"
    [ -e "$_wbf_f2_sync" ] && ok "59-F2: オフライン既知先行の同期が成立した" || bad "59-F2: 同期が成立しなかった"
    expect_rc 1 "59-F2: fetch 失敗でもローカル参照が既に先行していれば rc=1 で鮮度停止する"
    expect_err_has '^✗ 鮮度: 待機中に base（origin/develop）が HEAD より先行したため停止しました' "59-F2: 鮮度停止理由を出力する"
    expect_stdout_lacks 'FIXTURE-WBF-OK-EXECUTED' "59-F2: suite を 1 本も実行しない"
  fi

  # 59-G: 対象外・境界ケース（非鮮度明示引数 / FF_RELEASE_GATE_HEAD / base 前進かつ祖先 / 非既定 base ref）
  if ! _wbf_make_env "$_wbf_fx/case-g" with-freshness; then
    bad "59-G: fixture リポジトリの構築に失敗"
  else
    _wbf_g_before="$(_wbf_git -C "$_wbf_fx/case-g/repo" rev-parse origin/develop)"
    _wbf_advance_origin "$_wbf_fx/case-g/writer" develop "advance-59g"

    # 59-G1: 明示引数で非鮮度 suite（ok-probe）のみ・FF_RUN_ALL_CHANGED なし -> 待機明けでも fetch / 停止しない
    _wbf_g1_sync="$_wbf_fx/case-g1.synced"
    rm -f "$_wbf_g1_sync" "$_wbf_rec"
    printf '4194330|1|bash /x/run-all.sh\n' > "$_wbf_fake_ps"
    _wbf_prepare_logs
    (
      if _wbf_wait_for_err "4194330:/x/run-all.sh" 160 "$_wbf_err_log"; then
        : > "$_wbf_g1_sync"
        : > "$_wbf_fake_ps"
      fi
    ) &
    _wbf_bg_pids="$!"
    _wbf_run_split "$_wbf_fx/case-g/repo/tests/run-all.sh" "$_wbf_rec" \
      FF_RUN_ALL_WAIT=1 FF_RUN_ALL_WAIT_MAX_SECONDS=15 -- \
      "$_wbf_fx/case-g/repo/tests/ok-probe/verify.sh"
    _wbf_kill_bg
    : > "$_wbf_fake_ps"
    [ -e "$_wbf_g1_sync" ] && ok "59-G1: 同期が成立した" || bad "59-G1: 同期が成立しなかった"
    expect_rc 0 "59-G1: 非鮮度 suite の明示実行（FF_RUN_ALL_CHANGED なし）は待機明けでも rc=0"
    expect_stdout_has '^FIXTURE-WBF-OK-EXECUTED$' "59-G1: 明示 suite が実行される"
    if [ "$(_wbf_git -C "$_wbf_fx/case-g/repo" rev-parse origin/develop)" = "$_wbf_g_before" ]; then
      ok "59-G1: 非鮮度明示実行では不要な fetch を行わない"
    else
      bad "59-G1: 非鮮度明示実行で origin/develop が fetch された"
    fi

    # 59-G2: FF_RELEASE_GATE_HEAD 指定時は固定 HEAD 基準のため待機明けの live origin 鮮度停止を行わない
    _wbf_g_head="$(_wbf_git -C "$_wbf_fx/case-g/repo" rev-parse HEAD)"
    _wbf_g2_sync="$_wbf_fx/case-g2.synced"
    rm -f "$_wbf_g2_sync" "$_wbf_rec"
    printf '4194331|1|bash /x/run-all.sh\n' > "$_wbf_fake_ps"
    _wbf_prepare_logs
    (
      if _wbf_wait_for_err "4194331:/x/run-all.sh" 160 "$_wbf_err_log"; then
        : > "$_wbf_g2_sync"
        : > "$_wbf_fake_ps"
      fi
    ) &
    _wbf_bg_pids="$!"
    _wbf_run_split "$_wbf_fx/case-g/repo/tests/run-all.sh" "$_wbf_rec" \
      FF_RELEASE_GATE_HEAD="$_wbf_g_head" FF_RUN_ALL_WAIT=1 FF_RUN_ALL_WAIT_MAX_SECONDS=15 --
    _wbf_kill_bg
    : > "$_wbf_fake_ps"
    [ -e "$_wbf_g2_sync" ] && ok "59-G2: 同期が成立した" || bad "59-G2: 同期が成立しなかった"
    expect_rc 0 "59-G2: FF_RELEASE_GATE_HEAD 指定時は待機明けでも live origin 先行で停止せず rc=0"
    expect_stdout_has '^FIXTURE-WBF-FRESHNESS-EXECUTED$' "59-G2: FF_RELEASE_GATE_HEAD 指定時は suite が実行される"
    if [ "$(_wbf_git -C "$_wbf_fx/case-g/repo" rev-parse origin/develop)" = "$_wbf_g_before" ]; then
      ok "59-G2: FF_RELEASE_GATE_HEAD 指定時は live origin を fetch しない"
    else
      bad "59-G2: FF_RELEASE_GATE_HEAD 指定時に origin/develop が fetch された"
    fi
  fi

  # 59-G3: 待機中に比較対象 base（origin/develop）が進んだが HEAD の祖先である場合（積み上げ PR 等）は停止せず最新 base で再評価する
  if ! _wbf_make_env "$_wbf_fx/case-g3" changed-only; then
    bad "59-G3: fixture リポジトリの構築に失敗"
  else
    # feature/wbf-test をもう 1 コミット進め、中間コミットを待機中に origin/develop へ push する
    _wbf_g3_mid="$(_wbf_git -C "$_wbf_fx/case-g3/repo" rev-parse HEAD)"
    printf 'second feature change\n' >> "$_wbf_fx/case-g3/repo/app/target.txt"
    _wbf_git -C "$_wbf_fx/case-g3/repo" add app/target.txt
    _wbf_git -C "$_wbf_fx/case-g3/repo" commit -qm "second feature commit"
    _wbf_g3_sync="$_wbf_fx/case-g3.synced"
    rm -f "$_wbf_g3_sync" "$_wbf_rec"
    printf '4194332|1|bash /x/run-all.sh\n' > "$_wbf_fake_ps"
    _wbf_prepare_logs
    (
      if _wbf_wait_for_err "4194332:/x/run-all.sh" 160 "$_wbf_err_log"; then
        # repo 自身から push すると refs/remotes/origin/develop が push で自動更新されてしまうため、
        # writer 経由で origin.git のみを進め、待機明け fetch による更新まで含めて検証する
        _wbf_git -C "$_wbf_fx/case-g3/writer" fetch -q "$_wbf_fx/case-g3/repo" feature/wbf-test
        _wbf_git -C "$_wbf_fx/case-g3/writer" push -q origin "${_wbf_g3_mid}:refs/heads/develop"
        : > "$_wbf_g3_sync"
        : > "$_wbf_fake_ps"
      fi
    ) &
    _wbf_bg_pids="$!"
    _wbf_run_split "$_wbf_fx/case-g3/repo/tests/run-all.sh" "$_wbf_rec" \
      FF_RUN_ALL_WAIT=1 FF_RUN_ALL_WAIT_MAX_SECONDS=15 FF_RUN_ALL_CHANGED=1 --
    _wbf_kill_bg
    : > "$_wbf_fake_ps"
    [ -e "$_wbf_g3_sync" ] && ok "59-G3: 同期が成立した" || bad "59-G3: 同期が成立しなかった"
    expect_rc 0 "59-G3: base が HEAD の祖先のまま前進した場合は停止せず最新 base で再評価して rc=0"
    expect_err_has '待機中に比較対象 base が更新されたため、最新 base で再評価して開始します' "59-G3: 最新 base での再評価を通知する"
    expect_stdout_has '^FIXTURE-WBF-OK-EXECUTED$' "59-G3: 再評価後に選択 suite が実行される"
    if [ -f "$_wbf_rec" ] && grep -qF "COVERS_DIFF=${_wbf_g3_mid}" "$_wbf_rec"; then
      ok "59-G3: gate-record の COVERS_DIFF が待機明けの最新 base SHA へ更新された"
    else
      bad "59-G3: COVERS_DIFF が最新 base SHA（${_wbf_g3_mid}）でない: $(cat "$_wbf_rec" 2>/dev/null || echo MISSING)"
    fi
  fi

  # 59-G4: 明示指定の非既定 base（FF_RUN_ALL_CHANGED=origin/release-base）が進んだ場合も明示 refspec で fetch して鮮度停止
  if ! _wbf_make_env "$_wbf_fx/case-g4" changed-only; then
    bad "59-G4: fixture リポジトリの構築に失敗"
  else
    _wbf_git -C "$_wbf_fx/case-g4/writer" checkout -q -b release-base
    _wbf_git -C "$_wbf_fx/case-g4/writer" push -q origin release-base
    _wbf_git -C "$_wbf_fx/case-g4/repo" fetch -q origin "+refs/heads/release-base:refs/remotes/origin/release-base"
    _wbf_g4_sync="$_wbf_fx/case-g4.synced"
    rm -f "$_wbf_g4_sync" "$_wbf_rec"
    printf '4194333|1|bash /x/run-all.sh\n' > "$_wbf_fake_ps"
    _wbf_prepare_logs
    (
      if _wbf_wait_for_err "4194333:/x/run-all.sh" 160 "$_wbf_err_log"; then
        _wbf_advance_origin "$_wbf_fx/case-g4/writer" release-base "advance-release-base-59g4"
        : > "$_wbf_g4_sync"
        : > "$_wbf_fake_ps"
      fi
    ) &
    _wbf_bg_pids="$!"
    _wbf_run_split "$_wbf_fx/case-g4/repo/tests/run-all.sh" "$_wbf_rec" \
      FF_RUN_ALL_WAIT=1 FF_RUN_ALL_WAIT_MAX_SECONDS=15 FF_RUN_ALL_CHANGED=origin/release-base --
    _wbf_kill_bg
    : > "$_wbf_fake_ps"
    [ -e "$_wbf_g4_sync" ] && ok "59-G4: 同期が成立した" || bad "59-G4: 同期が成立しなかった"
    expect_rc 1 "59-G4: 非既定 base（origin/release-base）の先行も rc=1 で鮮度停止"
    expect_err_has '^✗ 鮮度: 待機中に base（origin/release-base）が HEAD より先行したため停止しました' "59-G4: 指定した base 名を停止文へ出す"
    expect_err_has 'git merge origin/release-base' "59-G4: 指定した base 名で git merge を案内する"
    expect_err_has 'FF_RUN_ALL_WAIT=1 FF_RUN_ALL_CHANGED=origin/release-base bash ' "59-G4: 元の非既定 base を保持した再実行コマンドを案内する"
    expect_stdout_lacks 'FIXTURE-WBF-OK-EXECUTED' "59-G4: suite を 1 本も実行しない"
  fi

  # 59-H1: 親ディレクトリ名だけが一致する別パスの明示スクリプト（custom/changelog-fragments/check.sh 等）は鮮度 suite と誤判定しない
  if ! _wbf_make_env "$_wbf_fx/case-h1" with-freshness; then
    bad "59-H1: fixture リポジトリの構築に失敗"
  else
    mkdir -p "$_wbf_fx/case-h1/custom/changelog-fragments"
    printf '%s\n' '#!/usr/bin/env bash' 'echo "FIXTURE-WBF-CUSTOM-CHECK-EXECUTED"' 'exit 0' \
      > "$_wbf_fx/case-h1/custom/changelog-fragments/check.sh"
    printf '%s\n' '#!/usr/bin/env bash' 'echo "FIXTURE-WBF-CUSTOM-VERIFY-EXECUTED"' 'exit 0' \
      > "$_wbf_fx/case-h1/custom/changelog-fragments/verify.sh"
    chmod +x "$_wbf_fx/case-h1/custom/changelog-fragments/check.sh" "$_wbf_fx/case-h1/custom/changelog-fragments/verify.sh"
    _wbf_h1_sync="$_wbf_fx/case-h1.synced"
    rm -f "$_wbf_h1_sync" "$_wbf_rec"
    printf '4194340|1|bash /x/run-all.sh\n' > "$_wbf_fake_ps"
    _wbf_prepare_logs
    (
      if _wbf_wait_for_err "4194340:/x/run-all.sh" 160 "$_wbf_err_log"; then
        _wbf_advance_origin "$_wbf_fx/case-h1/writer" develop "advance-h1"
        : > "$_wbf_h1_sync"
        : > "$_wbf_fake_ps"
      fi
    ) &
    _wbf_bg_pids="$!"
    _wbf_run_split "$_wbf_fx/case-h1/repo/tests/run-all.sh" "$_wbf_rec" \
      FF_RUN_ALL_WAIT=1 FF_RUN_ALL_WAIT_MAX_SECONDS=15 -- \
      "$_wbf_fx/case-h1/custom/changelog-fragments/check.sh" \
      "$_wbf_fx/case-h1/custom/changelog-fragments/verify.sh"
    _wbf_kill_bg
    : > "$_wbf_fake_ps"
    [ -e "$_wbf_h1_sync" ] && ok "59-H1: 同期が成立した" || bad "59-H1: 同期が成立しなかった"
    expect_rc 0 "59-H1: 親ディレクトリ名だけ同じ別パス明示スクリプトは鮮度 suite と誤判定せず rc=0"
    expect_stdout_has '^FIXTURE-WBF-CUSTOM-CHECK-EXECUTED$' "59-H1: カスタム check.sh が実行される"
    expect_stdout_has '^FIXTURE-WBF-CUSTOM-VERIFY-EXECUTED$' "59-H1: 別ディレクトリ配下の verify.sh も実行される"
    expect_err_lacks '^✗ 鮮度:' "59-H1: 鮮度停止を発火しない"
  fi

  # 59-H2: 解決後 PW_VERIFY_REF ベースの重複排除
  #   59-H2a: ローカル同名ブランチ refs/heads/origin/develop があっても鮮度 suite の refs/remotes/origin/develop 先行を落とさない
  #   59-H2b: FF_RUN_ALL_CHANGED=remotes/origin/develop + 鮮度 suite で重複 fetch / 重複表示しない
  if ! _wbf_make_env "$_wbf_fx/case-h2" with-freshness; then
    bad "59-H2: fixture リポジトリの構築に失敗"
  else
    _wbf_h2_old="$(_wbf_git -C "$_wbf_fx/case-h2/repo" rev-parse refs/remotes/origin/develop)"
    _wbf_git -C "$_wbf_fx/case-h2/repo" branch "origin/develop" "$_wbf_h2_old" >/dev/null 2>&1
    mkdir -p "$_wbf_fx/case-h2/repo/never-touched-cf"
    printf 'cf-trigger\n' > "$_wbf_fx/case-h2/repo/never-touched-cf/x.txt"
    _wbf_git -C "$_wbf_fx/case-h2/repo" add never-touched-cf/x.txt
    _wbf_git -C "$_wbf_fx/case-h2/repo" commit -qm "touch changelog-fragments dependency"
    _wbf_h2a_sync="$_wbf_fx/case-h2a.synced"
    rm -f "$_wbf_h2a_sync" "$_wbf_rec"
    printf '4194341|1|bash /x/run-all.sh\n' > "$_wbf_fake_ps"
    _wbf_prepare_logs
    (
      if _wbf_wait_for_err "4194341:/x/run-all.sh" 160 "$_wbf_err_log"; then
        _wbf_advance_origin "$_wbf_fx/case-h2/writer" develop "advance-h2a"
        : > "$_wbf_h2a_sync"
        : > "$_wbf_fake_ps"
      fi
    ) &
    _wbf_bg_pids="$!"
    _wbf_run_split "$_wbf_fx/case-h2/repo/tests/run-all.sh" "$_wbf_rec" \
      FF_RUN_ALL_WAIT=1 FF_RUN_ALL_WAIT_MAX_SECONDS=15 FF_RUN_ALL_CHANGED=origin/develop --
    _wbf_kill_bg
    : > "$_wbf_fake_ps"
    [ -e "$_wbf_h2a_sync" ] && ok "59-H2a: 同期が成立した" || bad "59-H2a: 同期が成立しなかった"
    expect_rc 1 "59-H2a: ローカルブランチ refs/heads/origin/develop があっても refs/remotes/origin/develop 先行を検知して rc=1"
    expect_err_has '^✗ 鮮度: 待機中に base（origin/develop）が HEAD より先行したため停止しました' "59-H2a: リモート追跡側の鮮度停止理由を出力する"
    expect_err_has 'git merge refs/remotes/origin/develop' "59-H2a: 同名ローカル衝突時は完全修飾の refs/remotes/origin/develop を merge 案内する"
    expect_err_has 'git rebase refs/remotes/origin/develop' "59-H2a: 同名ローカル衝突時は完全修飾の refs/remotes/origin/develop を rebase 案内する"
    expect_stdout_lacks 'FIXTURE-WBF-FRESHNESS-EXECUTED' "59-H2a: suite を実行しない"

    # 59-H2b: 別名表現 remotes/origin/develop + 鮮度 suite で 1 回だけ出力される（重複しない）
    _wbf_git -C "$_wbf_fx/case-h2/repo" branch -D "origin/develop" >/dev/null 2>&1
    _wbf_h2b_sync="$_wbf_fx/case-h2b.synced"
    rm -f "$_wbf_h2b_sync" "$_wbf_rec"
    printf '4194342|1|bash /x/run-all.sh\n' > "$_wbf_fake_ps"
    _wbf_prepare_logs
    (
      if _wbf_wait_for_err "4194342:/x/run-all.sh" 160 "$_wbf_err_log"; then
        : > "$_wbf_h2b_sync"
        : > "$_wbf_fake_ps"
      fi
    ) &
    _wbf_bg_pids="$!"
    _wbf_run_split "$_wbf_fx/case-h2/repo/tests/run-all.sh" "$_wbf_rec" \
      FF_RUN_ALL_WAIT=1 FF_RUN_ALL_WAIT_MAX_SECONDS=15 FF_RUN_ALL_CHANGED=remotes/origin/develop --
    _wbf_kill_bg
    : > "$_wbf_fake_ps"
    [ -e "$_wbf_h2b_sync" ] && ok "59-H2b: 同期が成立した" || bad "59-H2b: 同期が成立しなかった"
    expect_rc 1 "59-H2b: remotes/origin/develop 指定でも鮮度停止する（rc=1）"
    expect_err_lacks 'origin/develop origin/develop' "59-H2b: 解決後 PW_VERIFY_REF で重複排除され二重表記しない"
    expect_err_lacks '併せて先行している base:' "59-H2b: 同一参照に対して重複案内を出さない"
  fi

  # 59-H3: カスタム refspec（+refs/heads/release:refs/remotes/origin/integration）の逆引き fetch
  #   origin 上に同名 integration ブランチがあっても release 側だけを取得し、別ブランチで上書きしない
  if ! _wbf_make_env "$_wbf_fx/case-h3" changed-only; then
    bad "59-H3: fixture リポジトリの構築に失敗"
  else
    _wbf_git -C "$_wbf_fx/case-h3/writer" checkout -q -b release
    _wbf_git -C "$_wbf_fx/case-h3/writer" push -q origin release
    _wbf_git -C "$_wbf_fx/case-h3/writer" checkout -q -b integration
    printf 'unrelated integration commit\n' >> "$_wbf_fx/case-h3/writer/unrelated-int.txt"
    _wbf_git -C "$_wbf_fx/case-h3/writer" add unrelated-int.txt
    _wbf_git -C "$_wbf_fx/case-h3/writer" commit -qm "unrelated integration"
    _wbf_git -C "$_wbf_fx/case-h3/writer" push -q origin integration
    _wbf_git -C "$_wbf_fx/case-h3/repo" config --replace-all remote.origin.fetch '+refs/heads/release:refs/remotes/origin/integration'
    _wbf_git -C "$_wbf_fx/case-h3/repo" fetch -q origin
    _wbf_h3_rel_sha="$(_wbf_git -C "$_wbf_fx/case-h3/writer" rev-parse refs/heads/release)"

    # 59-H3a: release は未前進・integration だけ別コミットがある状態では上書きせず rc=0 通過
    _wbf_h3a_sync="$_wbf_fx/case-h3a.synced"
    rm -f "$_wbf_h3a_sync" "$_wbf_rec"
    printf '4194343|1|bash /x/run-all.sh\n' > "$_wbf_fake_ps"
    _wbf_prepare_logs
    (
      if _wbf_wait_for_err "4194343:/x/run-all.sh" 160 "$_wbf_err_log"; then
        : > "$_wbf_h3a_sync"
        : > "$_wbf_fake_ps"
      fi
    ) &
    _wbf_bg_pids="$!"
    _wbf_run_split "$_wbf_fx/case-h3/repo/tests/run-all.sh" "$_wbf_rec" \
      FF_RUN_ALL_WAIT=1 FF_RUN_ALL_WAIT_MAX_SECONDS=15 FF_RUN_ALL_CHANGED=origin/integration --
    _wbf_kill_bg
    : > "$_wbf_fake_ps"
    [ -e "$_wbf_h3a_sync" ] && ok "59-H3a: 同期が成立した" || bad "59-H3a: 同期が成立しなかった"
    expect_rc 0 "59-H3a: カスタム refspec 先の release が未前進なら同名 integration ブランチで上書きせず rc=0"
    if [ "$(_wbf_git -C "$_wbf_fx/case-h3/repo" rev-parse refs/remotes/origin/integration)" = "$_wbf_h3_rel_sha" ]; then
      ok "59-H3a: refs/remotes/origin/integration が release の SHA のまま保持されている"
    else
      bad "59-H3a: refs/remotes/origin/integration が別ブランチの SHA で上書きされた"
    fi

    # 59-H3b: 待機中に release が前進したら逆引き fetch で検知して rc=1 停止
    _wbf_h3b_sync="$_wbf_fx/case-h3b.synced"
    rm -f "$_wbf_h3b_sync" "$_wbf_rec"
    printf '4194344|1|bash /x/run-all.sh\n' > "$_wbf_fake_ps"
    _wbf_prepare_logs
    (
      if _wbf_wait_for_err "4194344:/x/run-all.sh" 160 "$_wbf_err_log"; then
        _wbf_advance_origin "$_wbf_fx/case-h3/writer" release "advance-release-h3b"
        : > "$_wbf_h3b_sync"
        : > "$_wbf_fake_ps"
      fi
    ) &
    _wbf_bg_pids="$!"
    _wbf_run_split "$_wbf_fx/case-h3/repo/tests/run-all.sh" "$_wbf_rec" \
      FF_RUN_ALL_WAIT=1 FF_RUN_ALL_WAIT_MAX_SECONDS=15 FF_RUN_ALL_CHANGED=origin/integration --
    _wbf_kill_bg
    : > "$_wbf_fake_ps"
    [ -e "$_wbf_h3b_sync" ] && ok "59-H3b: 同期が成立した" || bad "59-H3b: 同期が成立しなかった"
    expect_rc 1 "59-H3b: カスタム refspec 元の release が先行すると逆引き fetch で検知して rc=1 停止"
    expect_err_has '^✗ 鮮度: 待機中に base（origin/integration）が HEAD より先行したため停止しました' "59-H3b: 停止理由を出力する"
  fi

  # 59-H4: シェルメタ文字を含むブランチ名のクォート案内（59-H4a）と revspec（origin/develop~0）の非 fetch（59-H4b）
  if ! _wbf_make_env "$_wbf_fx/case-h4" changed-only; then
    bad "59-H4: fixture リポジトリの構築に失敗"
  else
    _wbf_git -C "$_wbf_fx/case-h4/writer" checkout -q -b 'release&qa'
    _wbf_git -C "$_wbf_fx/case-h4/writer" push -q origin 'release&qa'
    _wbf_git -C "$_wbf_fx/case-h4/repo" fetch -q origin
    _wbf_h4a_sync="$_wbf_fx/case-h4a.synced"
    rm -f "$_wbf_h4a_sync" "$_wbf_rec"
    printf '4194345|1|bash /x/run-all.sh\n' > "$_wbf_fake_ps"
    _wbf_prepare_logs
    (
      if _wbf_wait_for_err "4194345:/x/run-all.sh" 160 "$_wbf_err_log"; then
        _wbf_advance_origin "$_wbf_fx/case-h4/writer" 'release&qa' "advance-meta-h4a"
        : > "$_wbf_h4a_sync"
        : > "$_wbf_fake_ps"
      fi
    ) &
    _wbf_bg_pids="$!"
    _wbf_run_split "$_wbf_fx/case-h4/repo/tests/run-all.sh" "$_wbf_rec" \
      FF_RUN_ALL_WAIT=1 FF_RUN_ALL_WAIT_MAX_SECONDS=15 'FF_RUN_ALL_CHANGED=origin/release&qa' --
    _wbf_kill_bg
    : > "$_wbf_fake_ps"
    [ -e "$_wbf_h4a_sync" ] && ok "59-H4a: 同期が成立した" || bad "59-H4a: 同期が成立しなかった"
    expect_rc 1 "59-H4a: シェルメタ文字を含むブランチ名（origin/release&qa）先行で rc=1 停止"
    expect_err_has 'git merge origin/release\\&qa' "59-H4a: git merge 案内のブランチ名がシェル向けにクォートされている"
    expect_err_has 'git rebase origin/release\\&qa' "59-H4a: git rebase 案内のブランチ名がシェル向けにクォートされている"

    # 59-H4b: revspec（origin/develop~0）指定時に不正 refspec で git fetch 警告を出さない
    _wbf_h4b_sync="$_wbf_fx/case-h4b.synced"
    rm -f "$_wbf_h4b_sync" "$_wbf_rec"
    printf '4194346|1|bash /x/run-all.sh\n' > "$_wbf_fake_ps"
    _wbf_prepare_logs
    (
      if _wbf_wait_for_err "4194346:/x/run-all.sh" 160 "$_wbf_err_log"; then
        : > "$_wbf_h4b_sync"
        : > "$_wbf_fake_ps"
      fi
    ) &
    _wbf_bg_pids="$!"
    _wbf_run_split "$_wbf_fx/case-h4/repo/tests/run-all.sh" "$_wbf_rec" \
      FF_RUN_ALL_WAIT=1 FF_RUN_ALL_WAIT_MAX_SECONDS=15 'FF_RUN_ALL_CHANGED=origin/develop~0' --
    _wbf_kill_bg
    : > "$_wbf_fake_ps"
    [ -e "$_wbf_h4b_sync" ] && ok "59-H4b: 同期が成立した" || bad "59-H4b: 同期が成立しなかった"
    expect_rc 0 "59-H4b: revspec（origin/develop~0）指定時はローカル参照扱いで rc=0 通過"
    expect_err_lacks 'を fetch できませんでした' "59-H4b: revspec をリモートブランチと誤認した fetch 警告を出さない"
  fi

  # 59-H5: 複数 base 同時先行（非既定 base + 鮮度 suite の origin/develop）の併記と FF_RUN_ALL_ALLOW_MISSING_MCP_DEPS=1 引継ぎ
  if ! _wbf_make_env "$_wbf_fx/case-h5" with-freshness; then
    bad "59-H5: fixture リポジトリの構築に失敗"
  else
    _wbf_git -C "$_wbf_fx/case-h5/writer" checkout -q -b release-base
    _wbf_git -C "$_wbf_fx/case-h5/writer" push -q origin release-base
    _wbf_git -C "$_wbf_fx/case-h5/repo" fetch -q origin
    mkdir -p "$_wbf_fx/case-h5/repo/never-touched-cf"
    printf 'cf-trigger-h5\n' > "$_wbf_fx/case-h5/repo/never-touched-cf/x.txt"
    _wbf_git -C "$_wbf_fx/case-h5/repo" add never-touched-cf/x.txt
    _wbf_git -C "$_wbf_fx/case-h5/repo" commit -qm "touch changelog-fragments dependency for h5"
    _wbf_h5_sync="$_wbf_fx/case-h5.synced"
    rm -f "$_wbf_h5_sync" "$_wbf_rec"
    printf '4194347|1|bash /x/run-all.sh\n' > "$_wbf_fake_ps"
    _wbf_prepare_logs
    (
      if _wbf_wait_for_err "4194347:/x/run-all.sh" 160 "$_wbf_err_log"; then
        _wbf_advance_origin "$_wbf_fx/case-h5/writer" release-base "advance-rb-h5"
        _wbf_advance_origin "$_wbf_fx/case-h5/writer" develop "advance-dev-h5"
        : > "$_wbf_h5_sync"
        : > "$_wbf_fake_ps"
      fi
    ) &
    _wbf_bg_pids="$!"
    _wbf_run_split "$_wbf_fx/case-h5/repo/tests/run-all.sh" "$_wbf_rec" \
      FF_RUN_ALL_WAIT=1 FF_RUN_ALL_WAIT_MAX_SECONDS=15 FF_RUN_ALL_CHANGED=origin/release-base FF_RUN_ALL_ALLOW_MISSING_MCP_DEPS=1 --
    _wbf_kill_bg
    : > "$_wbf_fake_ps"
    [ -e "$_wbf_h5_sync" ] && ok "59-H5: 同期が成立した" || bad "59-H5: 同期が成立しなかった"
    expect_rc 1 "59-H5: 非既定 base と鮮度 suite 側 origin/develop が同時先行で rc=1 停止"
    expect_err_has 'origin/release-base origin/develop' "59-H5: 先行した両 base 名をヘッダへ併記する"
    expect_err_has 'git merge origin/release-base' "59-H5: 先頭 base の取り込みを案内する"
    expect_err_has '併せて先行している base: git merge origin/develop' "59-H5: 2 件目 base の取り込みも併記する"
    expect_err_has 'FF_RUN_ALL_ALLOW_MISSING_MCP_DEPS=1 ' "59-H5: 再実行コマンドへ FF_RUN_ALL_ALLOW_MISSING_MCP_DEPS=1 を引き継ぐ"
  fi

  # 59-H6: 固定コミット SHA 指定（別ブランチの非祖先 SHA）は移動し得ないため単独で鮮度停止せず、
  #        鮮度 suite 側の origin/develop 先行で停止したときは元の SHA を再実行コマンドへ保持する
  if ! _wbf_make_env "$_wbf_fx/case-h6" with-freshness; then
    bad "59-H6: fixture リポジトリの構築に失敗"
  else
    _wbf_git -C "$_wbf_fx/case-h6/repo" checkout -q -b side-branch origin/develop
    printf 'side change\n' > "$_wbf_fx/case-h6/repo/side.txt"
    _wbf_git -C "$_wbf_fx/case-h6/repo" add side.txt
    _wbf_git -C "$_wbf_fx/case-h6/repo" commit -qm "side branch commit"
    _wbf_h6_sha="$(_wbf_git -C "$_wbf_fx/case-h6/repo" rev-parse HEAD)"
    _wbf_git -C "$_wbf_fx/case-h6/repo" checkout -q feature/wbf-test
    _wbf_h6a_sync="$_wbf_fx/case-h6a.synced"
    rm -f "$_wbf_h6a_sync" "$_wbf_rec"
    printf '4194348|1|bash /x/run-all.sh\n' > "$_wbf_fake_ps"
    _wbf_prepare_logs
    (
      if _wbf_wait_for_err "4194348:/x/run-all.sh" 160 "$_wbf_err_log"; then
        : > "$_wbf_h6a_sync"
        : > "$_wbf_fake_ps"
      fi
    ) &
    _wbf_bg_pids="$!"
    _wbf_run_split "$_wbf_fx/case-h6/repo/tests/run-all.sh" "$_wbf_rec" \
      FF_RUN_ALL_WAIT=1 FF_RUN_ALL_WAIT_MAX_SECONDS=15 "FF_RUN_ALL_CHANGED=${_wbf_h6_sha}" --
    _wbf_kill_bg
    : > "$_wbf_fake_ps"
    [ -e "$_wbf_h6a_sync" ] && ok "59-H6a: 同期が成立した" || bad "59-H6a: 同期が成立しなかった"
    expect_rc 0 "59-H6a: 別ブランチの固定 SHA 指定は待機明けでも鮮度停止せず rc=0 で実行される"
    expect_stdout_has '^FIXTURE-WBF-OK-EXECUTED$' "59-H6a: 選択 suite が実行される"

    # 59-H6b: 鮮度 suite を含む状態で origin/develop が進んだ場合は rc=1 停止し、元の固定 SHA 指定を保持する
    mkdir -p "$_wbf_fx/case-h6/repo/never-touched-cf"
    printf 'cf-trigger-h6\n' > "$_wbf_fx/case-h6/repo/never-touched-cf/x.txt"
    _wbf_git -C "$_wbf_fx/case-h6/repo" add never-touched-cf/x.txt
    _wbf_git -C "$_wbf_fx/case-h6/repo" commit -qm "touch cf dep for h6b"
    _wbf_h6b_sync="$_wbf_fx/case-h6b.synced"
    rm -f "$_wbf_h6b_sync" "$_wbf_rec"
    printf '4194349|1|bash /x/run-all.sh\n' > "$_wbf_fake_ps"
    _wbf_prepare_logs
    (
      if _wbf_wait_for_err "4194349:/x/run-all.sh" 160 "$_wbf_err_log"; then
        _wbf_advance_origin "$_wbf_fx/case-h6/writer" develop "advance-dev-h6b"
        : > "$_wbf_h6b_sync"
        : > "$_wbf_fake_ps"
      fi
    ) &
    _wbf_bg_pids="$!"
    _wbf_run_split "$_wbf_fx/case-h6/repo/tests/run-all.sh" "$_wbf_rec" \
      FF_RUN_ALL_WAIT=1 FF_RUN_ALL_WAIT_MAX_SECONDS=15 "FF_RUN_ALL_CHANGED=${_wbf_h6_sha}" --
    _wbf_kill_bg
    : > "$_wbf_fake_ps"
    [ -e "$_wbf_h6b_sync" ] && ok "59-H6b: 同期が成立した" || bad "59-H6b: 同期が成立しなかった"
    expect_rc 1 "59-H6b: 固定 SHA 指定でも鮮度 suite 側の origin/develop が進めば rc=1 停止"
    expect_err_has "FF_RUN_ALL_CHANGED=${_wbf_h6_sha} bash " "59-H6b: 再実行コマンドが元の固定 SHA を 1 へ潰さず保持する"
  fi

  # 59-H7: 待機中に比較対象 base（origin/release-base）が HEAD の祖先まで進んで鮮度 suite を誘発した変更を吸収し、
  #        同時に origin/develop が先行した場合でも、新 base で再選択した SCRIPTS に鮮度 suite が無ければ誤停止せず rc=0
  if ! _wbf_make_env "$_wbf_fx/case-h7" with-freshness; then
    bad "59-H7: fixture リポジトリの構築に失敗"
  else
    _wbf_git -C "$_wbf_fx/case-h7/writer" checkout -q -b release-base
    _wbf_git -C "$_wbf_fx/case-h7/writer" push -q origin release-base
    _wbf_git -C "$_wbf_fx/case-h7/repo" fetch -q origin
    # コミット 1（親 PR 相当）: changelog-fragments 依存パスを変更
    mkdir -p "$_wbf_fx/case-h7/repo/never-touched-cf"
    printf 'parent-pr-cf\n' > "$_wbf_fx/case-h7/repo/never-touched-cf/x.txt"
    _wbf_git -C "$_wbf_fx/case-h7/repo" add never-touched-cf/x.txt
    _wbf_git -C "$_wbf_fx/case-h7/repo" commit -qm "parent pr touching cf"
    _wbf_h7_parent="$(_wbf_git -C "$_wbf_fx/case-h7/repo" rev-parse HEAD)"
    # コミット 2（子 PR 相当）: 一般 suite（app/target.txt）のみ変更
    printf 'child-pr-app\n' >> "$_wbf_fx/case-h7/repo/app/target.txt"
    _wbf_git -C "$_wbf_fx/case-h7/repo" add app/target.txt
    _wbf_git -C "$_wbf_fx/case-h7/repo" commit -qm "child pr touching app only"
    _wbf_h7_sync="$_wbf_fx/case-h7.synced"
    rm -f "$_wbf_h7_sync" "$_wbf_rec"
    printf '4194350|1|bash /x/run-all.sh\n' > "$_wbf_fake_ps"
    _wbf_prepare_logs
    (
      if _wbf_wait_for_err "4194350:/x/run-all.sh" 160 "$_wbf_err_log"; then
        # 親 PR が release-base へ取り込まれ、同時に origin/develop が別途前進した状況を作る
        _wbf_git -C "$_wbf_fx/case-h7/writer" fetch -q "$_wbf_fx/case-h7/repo" feature/wbf-test
        _wbf_git -C "$_wbf_fx/case-h7/writer" push -q origin "${_wbf_h7_parent}:refs/heads/release-base"
        _wbf_advance_origin "$_wbf_fx/case-h7/writer" develop "advance-dev-h7"
        : > "$_wbf_h7_sync"
        : > "$_wbf_fake_ps"
      fi
    ) &
    _wbf_bg_pids="$!"
    _wbf_run_split "$_wbf_fx/case-h7/repo/tests/run-all.sh" "$_wbf_rec" \
      FF_RUN_ALL_WAIT=1 FF_RUN_ALL_WAIT_MAX_SECONDS=15 FF_RUN_ALL_CHANGED=origin/release-base --
    _wbf_kill_bg
    : > "$_wbf_fake_ps"
    [ -e "$_wbf_h7_sync" ] && ok "59-H7: 同期が成立した" || bad "59-H7: 同期が成立しなかった"
    expect_rc 0 "59-H7: 祖先 base 前進後の再選択で鮮度 suite が外れれば origin/develop 先行で誤停止せず rc=0"
    expect_stdout_has '^FIXTURE-WBF-OK-EXECUTED$' "59-H7: 子 PR の対象 suite が実行される"
    expect_stdout_lacks '^FIXTURE-WBF-FRESHNESS-EXECUTED$' "59-H7: 新 base で不要になった鮮度 suite は実行されない"
    if [ -f "$_wbf_rec" ] && grep -qF "COVERS_DIFF=${_wbf_h7_parent}" "$_wbf_rec"; then
      ok "59-H7: gate-record の COVERS_DIFF が前進後の release-base SHA へ更新された"
    else
      bad "59-H7: COVERS_DIFF が前進後の SHA（${_wbf_h7_parent}）でない: $(cat "$_wbf_rec" 2>/dev/null || echo MISSING)"
    fi
  fi

  # 59-M: 変異対照（空振り防止を本 suite 内で常時実測）
  # 59-M1: ff_post_wait_check_base_freshness を常時 return 0 へ無効化 -> 59-A 条件が rc=0 素通りする
  if ! _wbf_make_env "$_wbf_fx/mut1" changed-only; then
    bad "59-M1: 変異 1 用 fixture 構築に失敗"
  else
    awk '
      /^ff_post_wait_check_base_freshness\(\) \{/ { print; print "  return 0"; next }
      { print }
    ' "$_wbf_fx/mut1/repo/tests/run-all.sh" > "$_wbf_fx/mut1/repo/tests/run-all.mut.sh"
    if cmp -s "$_wbf_fx/mut1/repo/tests/run-all.sh" "$_wbf_fx/mut1/repo/tests/run-all.mut.sh"; then
      bad "59-M1: ff_post_wait_check_base_freshness の変異注入が空振りした"
    else
      mv "$_wbf_fx/mut1/repo/tests/run-all.mut.sh" "$_wbf_fx/mut1/repo/tests/run-all.sh"
      chmod +x "$_wbf_fx/mut1/repo/tests/run-all.sh"
      _wbf_git -C "$_wbf_fx/mut1/repo" add tests/run-all.sh
      _wbf_git -C "$_wbf_fx/mut1/repo" commit -qm "mut1"
      _wbf_m1_sync="$_wbf_fx/mut1.synced"
      rm -f "$_wbf_m1_sync" "$_wbf_rec"
      printf '4194334|1|bash /x/run-all.sh\n' > "$_wbf_fake_ps"
      _wbf_prepare_logs
      (
        if _wbf_wait_for_err "4194334:/x/run-all.sh" 160 "$_wbf_err_log"; then
          _wbf_advance_origin "$_wbf_fx/mut1/writer" develop "advance-mut1"
          : > "$_wbf_m1_sync"
          : > "$_wbf_fake_ps"
        fi
      ) &
      _wbf_bg_pids="$!"
      _wbf_run_split "$_wbf_fx/mut1/repo/tests/run-all.sh" "$_wbf_rec" \
        FF_RUN_ALL_WAIT=1 FF_RUN_ALL_WAIT_MAX_SECONDS=15 FF_RUN_ALL_CHANGED=1 --
      _wbf_kill_bg
      : > "$_wbf_fake_ps"
      [ -e "$_wbf_m1_sync" ] && ok "59-M1: 同期が成立した" || bad "59-M1: 同期が成立しなかった"
      expect_rc 0 "59-M1: 鮮度停止判定を無効化した変異写しは base 先行を素通りして rc=0（59-A の検出力対照）"
      expect_stdout_has '^FIXTURE-WBF-OK-EXECUTED$' "59-M1: 変異写しでは suite が実行されてしまう"
    fi
  fi

  # 59-M2: ローカル経路の git fetch を省く変異 -> 待機中に進んだ remote を見落とし rc=0 素通りする
  if ! _wbf_make_env "$_wbf_fx/mut2" changed-only; then
    bad "59-M2: 変異 2 用 fixture 構築に失敗"
  else
    awk '
      /fetch --no-tags --no-write-fetch-head "\$PW_REMOTE"/ {
        print "        if false; then"
        next
      }
      { print }
    ' "$_wbf_fx/mut2/repo/tests/run-all.sh" > "$_wbf_fx/mut2/repo/tests/run-all.mut.sh"
    if cmp -s "$_wbf_fx/mut2/repo/tests/run-all.sh" "$_wbf_fx/mut2/repo/tests/run-all.mut.sh"; then
      bad "59-M2: git fetch 除去の変異注入が空振りした"
    else
      mv "$_wbf_fx/mut2/repo/tests/run-all.mut.sh" "$_wbf_fx/mut2/repo/tests/run-all.sh"
      chmod +x "$_wbf_fx/mut2/repo/tests/run-all.sh"
      _wbf_git -C "$_wbf_fx/mut2/repo" add tests/run-all.sh
      _wbf_git -C "$_wbf_fx/mut2/repo" commit -qm "mut2"
      _wbf_m2_sync="$_wbf_fx/mut2.synced"
      rm -f "$_wbf_m2_sync" "$_wbf_rec"
      printf '4194335|1|bash /x/run-all.sh\n' > "$_wbf_fake_ps"
      _wbf_prepare_logs
      (
        if _wbf_wait_for_err "4194335:/x/run-all.sh" 160 "$_wbf_err_log"; then
          _wbf_advance_origin "$_wbf_fx/mut2/writer" develop "advance-mut2"
          : > "$_wbf_m2_sync"
          : > "$_wbf_fake_ps"
        fi
      ) &
      _wbf_bg_pids="$!"
      _wbf_run_split "$_wbf_fx/mut2/repo/tests/run-all.sh" "$_wbf_rec" \
        FF_RUN_ALL_WAIT=1 FF_RUN_ALL_WAIT_MAX_SECONDS=15 FF_RUN_ALL_CHANGED=1 --
      _wbf_kill_bg
      : > "$_wbf_fake_ps"
      [ -e "$_wbf_m2_sync" ] && ok "59-M2: 同期が成立した" || bad "59-M2: 同期が成立しなかった"
      expect_rc 0 "59-M2: fetch を外した変異写しは remote 先行を見落とし rc=0 素通りする（59-A の検出力対照）"
      expect_stdout_has '^FIXTURE-WBF-OK-EXECUTED$' "59-M2: fetch 除去変異では suite が実行されてしまう"
    fi
  fi

  # 59-M3: ff_scripts_include_freshness_suite を常時 return 1 にする変異 -> 59-B（既定一覧・FF_RUN_ALL_CHANGED なし）が素通りする
  if ! _wbf_make_env "$_wbf_fx/mut3" with-freshness; then
    bad "59-M3: 変異 3 用 fixture 構築に失敗"
  else
    awk '
      /^ff_scripts_include_freshness_suite\(\) \{/ { print; print "  return 1"; next }
      { print }
    ' "$_wbf_fx/mut3/repo/tests/run-all.sh" > "$_wbf_fx/mut3/repo/tests/run-all.mut.sh"
    if cmp -s "$_wbf_fx/mut3/repo/tests/run-all.sh" "$_wbf_fx/mut3/repo/tests/run-all.mut.sh"; then
      bad "59-M3: ff_scripts_include_freshness_suite の変異注入が空振りした"
    else
      mv "$_wbf_fx/mut3/repo/tests/run-all.mut.sh" "$_wbf_fx/mut3/repo/tests/run-all.sh"
      chmod +x "$_wbf_fx/mut3/repo/tests/run-all.sh"
      _wbf_git -C "$_wbf_fx/mut3/repo" add tests/run-all.sh
      _wbf_git -C "$_wbf_fx/mut3/repo" commit -qm "mut3"
      _wbf_m3_sync="$_wbf_fx/mut3.synced"
      rm -f "$_wbf_m3_sync" "$_wbf_rec"
      printf '4194336|1|bash /x/run-all.sh\n' > "$_wbf_fake_ps"
      _wbf_prepare_logs
      (
        if _wbf_wait_for_err "4194336:/x/run-all.sh" 160 "$_wbf_err_log"; then
          _wbf_advance_origin "$_wbf_fx/mut3/writer" develop "advance-mut3"
          : > "$_wbf_m3_sync"
          : > "$_wbf_fake_ps"
        fi
      ) &
      _wbf_bg_pids="$!"
      _wbf_run_split "$_wbf_fx/mut3/repo/tests/run-all.sh" "$_wbf_rec" \
        FF_RUN_ALL_WAIT=1 FF_RUN_ALL_WAIT_MAX_SECONDS=15 --
      _wbf_kill_bg
      : > "$_wbf_fake_ps"
      [ -e "$_wbf_m3_sync" ] && ok "59-M3: 同期が成立した" || bad "59-M3: 同期が成立しなかった"
      expect_rc 0 "59-M3: 鮮度 suite 判定を無効化した変異写しは既定一覧待機明けで rc=0 素通りする（59-B の検出力対照）"
      expect_stdout_has '^FIXTURE-WBF-FRESHNESS-EXECUTED$' "59-M3: 変異写しでは鮮度 suite まで実行されてしまう"
    fi
  fi

  rm -rf "$_wbf_fx"
fi

# suite-cases-end: wait-base-freshness.sh
