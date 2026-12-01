# shellcheck shell=bash
# pipefail-inherited: verify.sh が set -euo pipefail の下で source する
# case 60: 親環境から継承された MallocSpaceEfficient を起動時に解除する（Issue `#3107` / OBS-658）
#
# verify.sh から source される（ok / bad / RUNNER / TESTS_DIR を共有）。
#
# Google Antigravity など Electron / Chromium 由来ホストの子シェルには MallocSpaceEfficient=1 が
# 継承され、macOS の /usr/bin/awk の sys CPU 時間が数倍へ肥大化する。run-all.sh の起動時に
# MallocSpaceEfficient を解除し、子 suite（逐次・並列）と budget.sh judge（時間予算判定・較正の入口）の
# プロセス境界のいずれにも継承されないことを固定する。
#   60-0   本物の run-all.sh に unset MallocSpaceEfficient があり、レプリカ差し替え（SCRIPTS /
#          REQUIRED_SUITES / MISS_PROBE_BASELINE）が当たっている
#   60-A   実ランナーへ MallocSpaceEfficient=1 を与えて明示引数プローブ 2 本を起動し、逐次・並列とも
#          子 suite に継承されない
#   60-B   レプリカランナーへ MallocSpaceEfficient=1 を与えて既定一覧を起動し、逐次・並列とも
#          子 suite とスタブ budget.sh judge の入口プロセスのどちらにも継承されない
#   60-M1  unset MallocSpaceEfficient 行を削除した変異版レプリカでは、逐次・並列とも子 suite と
#          スタブ budget.sh judge の入口プロセスの両方に MallocSpaceEfficient=1 が継承される（空振りしない）

echo ""
echo '== case 60: 親環境から継承された MallocSpaceEfficient を起動時に解除する（Issue `#3107`）=='

_me_dir="$(mktemp -d "${RUN_WORK:-${TMPDIR:-/tmp}}/ff-malloc-env-isolation.XXXXXX" 2>&1)" || _me_dir=""
if [ -z "$_me_dir" ] || [ ! -d "$_me_dir" ]; then
  bad "case 60: 一時領域を作れず MallocSpaceEfficient 解除を実測できません"
else
  _me_setup_rc=0
  _me_rx="$_me_dir/replica/tests"
  mkdir -p "$_me_rx/malloc-probe-a" "$_me_rx/malloc-probe-b" "$_me_rx/time-budget" "$_me_dir/state" || _me_setup_rc=1

  # プローブ suite（a / b）: 子プロセス環境の MallocSpaceEfficient の有無と値を出す
  # 必須名簿の掲載には「suite 全体の skip 経路」が要るので、a に実行されない分岐として材料だけ置く（bash 3.2 は空の REQUIRED_SUITES=() が unbound）
  printf '%s\n' \
    '#!/usr/bin/env bash' \
    'set -euo pipefail' \
    'printf "PROBE_A_MALLOC=%s:%s\n" "${MallocSpaceEfficient+SET}" "${MallocSpaceEfficient-UNSET}"' \
    >"$_me_rx/malloc-probe-a/verify.sh" || _me_setup_rc=1
  printf 'if false; then\n  echo "%s skip: 名簿掲載の材料（この分岐は実行されない）"\nfi\n' "○" \
    >>"$_me_rx/malloc-probe-a/verify.sh" || _me_setup_rc=1
  printf '%s\n' \
    '#!/usr/bin/env bash' \
    'set -euo pipefail' \
    'printf "PROBE_B_MALLOC=%s:%s\n" "${MallocSpaceEfficient+SET}" "${MallocSpaceEfficient-UNSET}"' \
    >"$_me_rx/malloc-probe-b/verify.sh" || _me_setup_rc=1

  # スタブ budget.sh: judge 呼び出し時の MallocSpaceEfficient の有無と値を出す
  printf '%s\n' \
    '#!/usr/bin/env bash' \
    'set -euo pipefail' \
    'cat >/dev/null' \
    'printf "BUDGET_CMD=%s BUDGET_MALLOC=%s:%s\n" "${1:-none}" "${MallocSpaceEfficient+SET}" "${MallocSpaceEfficient-UNSET}"' \
    >"$_me_rx/time-budget/budget.sh" || _me_setup_rc=1
  printf '@calibration-ms\t150\n@default-limit\t180\nmalloc-probe-a\t60\n' \
    >"$_me_rx/time-budget/baseline.tsv" || _me_setup_rc=1

  chmod +x "$_me_rx/malloc-probe-a/verify.sh" "$_me_rx/malloc-probe-b/verify.sh" "$_me_rx/time-budget/budget.sh" || _me_setup_rc=1

  # 既定一覧・必須名簿・空振り検出免除名簿をプローブ 2 本へ差し替えたレプリカ run-all.sh を作る
  awk '
    /^  SCRIPTS=\($/ {
      print
      print "    \"$SCRIPT_DIR/malloc-probe-a/verify.sh\""
      print "    \"$SCRIPT_DIR/malloc-probe-b/verify.sh\""
      in_scripts = 1
      next
    }
    in_scripts && /^  \)$/ { in_scripts = 0; print; next }
    in_scripts { next }
    /^REQUIRED_SUITES=\($/ { print; print "  malloc-probe-a"; in_required = 1; next }
    in_required && /^\)$/ { in_required = 0; print; next }
    in_required { next }
    /^MISS_PROBE_BASELINE=\($/ { print; print "  malloc-probe-a"; print "  malloc-probe-b"; in_baseline = 1; next }
    in_baseline && /^\)$/ { in_baseline = 0; print; next }
    in_baseline { next }
    { print }
  ' "$RUNNER" >"$_me_rx/run-all.sh" || _me_setup_rc=1

  _me_has_unset="$(grep -c '^unset MallocSpaceEfficient$' "$RUNNER" || true)"
  _me_rx_scripts="$(grep -c '^    "\$SCRIPT_DIR/malloc-probe-a/verify.sh"$' "$_me_rx/run-all.sh" || true)"
  _me_rx_req="$(grep -c '^  malloc-probe-a$' "$_me_rx/run-all.sh" || true)"
  _me_rx_base="$(grep -c '^  malloc-probe-b$' "$_me_rx/run-all.sh" || true)"

  if [ "$_me_setup_rc" -ne 0 ] || [ "$_me_has_unset" -ne 1 ] || [ "$_me_rx_scripts" -ne 1 ] || [ "$_me_rx_req" -ne 2 ] || [ "$_me_rx_base" -ne 1 ]; then
    bad "60-0: 前提不成立（setup_rc=${_me_setup_rc}, unset=${_me_has_unset}, scripts=${_me_rx_scripts}, req=${_me_rx_req}, base=${_me_rx_base}）"
  else
    ok "60-0: run-all.sh に unset MallocSpaceEfficient が 1 箇所あり、レプリカの差し替えも成立している"

    _me_run_explicit() { # <jobs>
      _me_rc=0
      _me_out="$(env -u FF_RUN_ALL_FAST -u FF_RUN_ALL_FULL -u FF_RUN_ALL_CHANGED -u FF_RUN_ALL_TIME_BUDGET \
        FF_RUN_ALL_JOBS="$1" FF_GATE_RECORD=0 FF_DEV_TOOLKIT_STATE_DIR="$_me_dir/state" \
        MallocSpaceEfficient=1 \
        bash "$RUNNER" "$_me_rx/malloc-probe-a/verify.sh" "$_me_rx/malloc-probe-b/verify.sh" 2>&1)" || _me_rc=$?
    }

    _me_run_replica() { # <runner> <jobs>
      _me_rc=0
      _me_out="$(env -u FF_RUN_ALL_NESTED -u FF_RUN_ALL_FAST -u FF_RUN_ALL_FULL -u FF_RUN_ALL_CHANGED \
        -u FF_RUN_ALL_ALLOW_SKIP -u FF_RUN_ALL_ELAPSED_RECORD -u FF_TIME_BUDGET_CALIBRATION_MS -u FF_RUN_ALL_TIME_BUDGET \
        FF_RUN_ALL_ALLOW_DIRTY=1 FF_RUN_ALL_ALLOW_TMPDIR_ROOT=1 FF_GATE_RECORD=0 \
        FF_DEV_TOOLKIT_STATE_DIR="$_me_dir/state" FF_RUN_ALL_JOBS="$2" \
        MallocSpaceEfficient=1 \
        bash "$1" 2>&1)" || _me_rc=$?
    }

    for _me_jobs in 1 2; do
      if [ "$_me_jobs" = 1 ]; then _me_path="逐次"; else _me_path="並列"; fi

      # 60-A: 実ランナーへの明示引数実行（逐次・並列）で子 suite に継承されない
      _me_run_explicit "$_me_jobs"
      _me_par_ok=1
      if [ "$_me_jobs" = 2 ] && [[ "$_me_out" != *"🧵 並列実行"* ]]; then _me_par_ok=0; fi
      if [ "$_me_rc" -eq 0 ] && [ "$_me_par_ok" -eq 1 ] \
        && [[ "$_me_out" == *"PROBE_A_MALLOC=:UNSET"* ]] \
        && [[ "$_me_out" == *"PROBE_B_MALLOC=:UNSET"* ]]; then
        ok "60-A (${_me_path}): 実 run-all.sh へ MallocSpaceEfficient=1 を渡しても子 suite へ継承されない"
      else
        bad "60-A (${_me_path}): 実 run-all.sh の子 suite で MallocSpaceEfficient が解除されていない（rc=${_me_rc}, par_ok=${_me_par_ok}）"
        printf '%s\n' "$_me_out" | tail -n 20 | sed 's/^/    | /' >&2
      fi

      # 60-B: 既定一覧レプリカ実行（逐次・並列）で子 suite と budget.sh judge のどちらにも継承されない
      _me_run_replica "$_me_rx/run-all.sh" "$_me_jobs"
      _me_par_ok=1
      if [ "$_me_jobs" = 2 ] && [[ "$_me_out" != *"🧵 並列実行"* ]]; then _me_par_ok=0; fi
      if [ "$_me_rc" -eq 0 ] && [ "$_me_par_ok" -eq 1 ] \
        && [[ "$_me_out" == *"PROBE_A_MALLOC=:UNSET"* ]] \
        && [[ "$_me_out" == *"PROBE_B_MALLOC=:UNSET"* ]] \
        && [[ "$_me_out" == *"BUDGET_CMD=judge BUDGET_MALLOC=:UNSET"* ]]; then
        ok "60-B (${_me_path}): 既定一覧で MallocSpaceEfficient=1 を渡しても子 suite と budget.sh judge のどちらにも継承されない"
      else
        bad "60-B (${_me_path}): 既定一覧の子 suite または budget.sh judge で MallocSpaceEfficient が解除されていない（rc=${_me_rc}, par_ok=${_me_par_ok}）"
        printf '%s\n' "$_me_out" | tail -n 20 | sed 's/^/    | /' >&2
      fi
    done

    # 60-M1: 解除行を削除した変異版レプリカでは子 suite と budget.sh judge の両方に継承される（空振りしない）
    if ! awk '!/^unset MallocSpaceEfficient$/ { print }' "$_me_rx/run-all.sh" >"$_me_rx/run-all-mut.sh" \
      || cmp -s "$_me_rx/run-all.sh" "$_me_rx/run-all-mut.sh"; then
      bad "60-M1: 解除行除去の変異が適用されていない（空振り）"
    else
      for _me_jobs in 1 2; do
        if [ "$_me_jobs" = 1 ]; then _me_path="逐次"; else _me_path="並列"; fi
        _me_run_replica "$_me_rx/run-all-mut.sh" "$_me_jobs"
        _me_par_ok=1
        if [ "$_me_jobs" = 2 ] && [[ "$_me_out" != *"🧵 並列実行"* ]]; then _me_par_ok=0; fi
        if [ "$_me_rc" -eq 0 ] && [ "$_me_par_ok" -eq 1 ] \
          && [[ "$_me_out" == *"PROBE_A_MALLOC=SET:1"* ]] \
          && [[ "$_me_out" == *"PROBE_B_MALLOC=SET:1"* ]] \
          && [[ "$_me_out" == *"BUDGET_CMD=judge BUDGET_MALLOC=SET:1"* ]]; then
          ok "60-M1 (${_me_path}): 解除行を外した変異版では子 suite と budget.sh judge の両方に MallocSpaceEfficient=1 が継承される（60-A / 60-B が検出する）"
        else
          bad "60-M1 (${_me_path}): 解除行除去の変異で MallocSpaceEfficient=1 の継承を観測できない（rc=${_me_rc}, par_ok=${_me_par_ok}）"
          printf '%s\n' "$_me_out" | tail -n 20 | sed 's/^/    | /' >&2
        fi
      done
    fi
  fi
  rm -rf "$_me_dir"
fi
# suite-cases-end: malloc-env-isolation.sh
