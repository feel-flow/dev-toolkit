# shellcheck shell=bash
#
# /ace-curate の「共有値の確定前ガード（4-b〜4-d の直前）」フェンスを
# references/curate.md から抽出して隔離 git fixture で実際に実行し、
# 未追跡の計画書（.claude/plans/*.md）だけ／計画書以外を含む／境界ケース／
# git status 失敗の分岐を固定する（Issue `#3034`）。
#
# 呼び出し元（verify.sh）の ok / bad / PASS / FAIL / TMP / ACE_CURATE を使う。単体では実行しない。

echo "== ace-curate 共有値の確定前ガード（未追跡の計画書 .claude/plans/*.md 分岐） =="

_cpg_guard="$TMP/curate-pre-guard.sh"
LC_ALL=C awk '
  $0 == "## 共有値の確定前ガード（4-b〜4-d の直前）" { in_sec = 1; next }
  in_sec && /^## / { in_sec = 0 }
  in_sec && /^```bash$/ { in_fence = 1; next }
  in_fence && /^```$/ { in_fence = 0; exit }
  in_fence { print }
' "$ACE_CURATE" > "$_cpg_guard"

if ! grep -Fq 'git status --porcelain --untracked-files=all' "$_cpg_guard" \
  || ! grep -Fq 'merge-base --is-ancestor' "$_cpg_guard"; then
  bad "curate.md から共有値の確定前ガードの bash フェンスを抽出できない（この検査は空振りします）"
else
  ok "curate.md から共有値の確定前ガードの bash フェンスを抽出できた"

  # 抽出したフェンスが同梱 PreToolUse hook（git-write-chain-scan.sh）の字句解析を
  # rc=0 かつ検出 0 件で通過することを固定（"$((` のような SC1102 曖昧構文による毎回 deny を防ぐ）
  # shellcheck source=../../lib/git-write-chain-scan.sh
  . "$SCRIPT_DIR/../lib/git-write-chain-scan.sh"
  _cpg_gwc_rc=0
  _cpg_gwc_out="$(ff_git_write_chain_scan < "$_cpg_guard" 2>&1)" || _cpg_gwc_rc=$?
  if [[ "$_cpg_gwc_rc" -eq 0 && -z "$_cpg_gwc_out" ]]; then
    ok "ace-curate 確定前ガード: 抽出フェンスが git-write-chain-scan を rc=0・違反 0 件で通過する"
  else
    bad "ace-curate 確定前ガード: 抽出フェンスが git-write-chain-scan で拒否・検出された (rc=${_cpg_gwc_rc} / ${_cpg_gwc_out})"
  fi

  _cpg_bare="$TMP/cpg-origin.git"
  _cpg_work="$TMP/cpg-work"
  rm -rf "$_cpg_bare" "$_cpg_work"
  _cpg_setup=0
  git init -q --bare "$_cpg_bare" >/dev/null 2>&1 || _cpg_setup=1
  git -C "$_cpg_bare" symbolic-ref HEAD refs/heads/main >/dev/null 2>&1 || _cpg_setup=1
  git clone -q "$_cpg_bare" "$_cpg_work" >/dev/null 2>&1 || _cpg_setup=1
  ff_git_fixture_init "$_cpg_work" "curate-guard-test" "curate@example.com" >/dev/null 2>&1 || _cpg_setup=1
  (
    cd "$_cpg_work" || exit 1
    printf 'seed\n' > README.md
    git add README.md >/dev/null 2>&1
    git commit -qm seed >/dev/null 2>&1
    git branch -M main >/dev/null 2>&1
    git push -q origin main >/dev/null 2>&1
    git remote set-head origin main >/dev/null 2>&1
  ) || _cpg_setup=1

  if [[ "$_cpg_setup" -ne 0 ]]; then
    bad "ace-curate 確定前ガード用の git fixture を構築できない"
  else
    _cpg_rc=0
    _cpg_err=""
    _cpg_run() { # $1=shell (bash|zsh)
      local sh_bin="${1:-bash}"
      _cpg_rc=0
      _cpg_err="$( cd "$_cpg_work" && "$sh_bin" "$_cpg_guard" 2>&1 >/dev/null )" || _cpg_rc=$?
    }

    # 1. clean tree は通過する
    _cpg_run bash
    if [[ "$_cpg_rc" -eq 0 ]]; then
      ok "ace-curate 確定前ガード: clean tree は通過する"
    else
      bad "ace-curate 確定前ガード: clean tree で停止した (rc=${_cpg_rc} / ${_cpg_err})"
    fi

    # 2. 未追跡の .claude/plans/<名>.md 1 件のみ → 停止 + 版管理方針 + 2 択
    mkdir -p "$_cpg_work/.claude/plans"
    printf '# other session plan\n' > "$_cpg_work/.claude/plans/other-session.md"
    _cpg_run bash
    if [[ "$_cpg_rc" -eq 1 ]] \
      && [[ "$_cpg_err" == *"未追跡の計画書 .claude/plans/*.md のみ残存"* ]] \
      && [[ "$_cpg_err" == *".claude/plans/other-session.md"* ]] \
      && [[ "$_cpg_err" == *"計画書はリポジトリの方針で版管理の対象であり、.gitignore へは追加しません"* ]] \
      && [[ "$_cpg_err" == *"(1) この作業の計画書なら、commit に含めてから再実行する"* ]] \
      && [[ "$_cpg_err" == *"(2) 別の作業の計画書なら触れずに、最新 origin/main の clean な detached worktree で知見を追記する"* ]]; then
      ok "ace-curate 確定前ガード: 未追跡計画書 1 件のみで停止し版管理方針と 2 択（detached worktree）を名指しする"
    else
      bad "ace-curate 確定前ガード: 未追跡計画書 1 件のみの案内が不十分 (rc=${_cpg_rc} / ${_cpg_err})"
    fi

    # zsh でも同じフェンスが動くことを確認（Bash ツールの既定シェル互換）
    if command -v zsh >/dev/null 2>&1; then
      _cpg_run zsh
      if [[ "$_cpg_rc" -eq 1 ]] \
        && [[ "$_cpg_err" == *"未追跡の計画書 .claude/plans/*.md のみ残存"* ]] \
        && [[ "$_cpg_err" == *"detached worktree で知見を追記する"* ]]; then
        ok "ace-curate 確定前ガード: zsh でも未追跡計画書のみの分岐が同じ結果になる"
      else
        bad "ace-curate 確定前ガード: zsh で未追跡計画書のみの分岐が壊れている (rc=${_cpg_rc} / ${_cpg_err})"
      fi
    fi

    # 3. 複数の未追跡計画書（空白・非 ASCII ファイル名、core.quotePath=true / status.showUntrackedFiles=no 下）でも bash / zsh 両方で 2 択が出る
    git -C "$_cpg_work" config --local core.quotePath true
    git -C "$_cpg_work" config --local status.showUntrackedFiles no
    printf '# jp plan\n' > "$_cpg_work/.claude/plans/計画-別作業.md"
    printf '# spaced plan\n' > "$_cpg_work/.claude/plans/review notes.md"
    _cpg_run bash
    if [[ "$_cpg_rc" -eq 1 ]] \
      && [[ "$_cpg_err" == *"未追跡の計画書 .claude/plans/*.md のみ残存"* ]] \
      && [[ "$_cpg_err" == *".claude/plans/計画-別作業.md"* ]] \
      && [[ "$_cpg_err" == *".claude/plans/review notes.md"* ]]; then
      ok "ace-curate 確定前ガード: 日本語・空白入りファイル名を含む複数の未追跡計画書でも core.quotePath=true / status.showUntrackedFiles=no 下で 2 択を名指しする"
    else
      bad "ace-curate 確定前ガード: 複数・非 ASCII・空白入り計画書で 2 択が出ない (rc=${_cpg_rc} / ${_cpg_err})"
    fi
    if command -v zsh >/dev/null 2>&1; then
      _cpg_run zsh
      if [[ "$_cpg_rc" -eq 1 ]] \
        && [[ "$_cpg_err" == *".claude/plans/計画-別作業.md"* ]] \
        && [[ "$_cpg_err" == *".claude/plans/review notes.md"* ]] \
        && [[ "$_cpg_err" != *'$'\''\n'\'''* ]]; then
        ok "ace-curate 確定前ガード: zsh でも複数（日本語・空白入り）計画書が改行展開崩れなく 2 択になる"
      else
        bad "ace-curate 確定前ガード: zsh の複数（日本語・空白入り）計画書出力が不正 (rc=${_cpg_rc} / ${_cpg_err})"
      fi
    fi
    rm -f "$_cpg_work/.claude/plans/計画-別作業.md" "$_cpg_work/.claude/plans/review notes.md"
    git -C "$_cpg_work" config --local --unset core.quotePath >/dev/null 2>&1 || true
    git -C "$_cpg_work" config --local --unset status.showUntrackedFiles >/dev/null 2>&1 || true

    # 4. .claude/plans/ 外の未追跡ファイルが混在 → 従来どおり（bash / zsh 両方で計画書に限った 2 択を出さない）
    printf 'other\n' > "$_cpg_work/outside.txt"
    _cpg_run bash
    if [[ "$_cpg_rc" -eq 1 ]] \
      && [[ "$_cpg_err" == *"PLAYBOOK 追記前に作業ツリーを clean にしてください"* ]] \
      && [[ "$_cpg_err" != *"未追跡の計画書 .claude/plans/*.md のみ残存"* ]] \
      && [[ "$_cpg_err" != *"別の作業の計画書なら触れずに"* ]]; then
      ok "ace-curate 確定前ガード: .claude/plans/ 外の未追跡が混在するときは従来案内のみ（2 択を出さない）"
    else
      bad "ace-curate 確定前ガード: 外ファイル混在時の案内が誤っている (rc=${_cpg_rc} / ${_cpg_err})"
    fi
    if command -v zsh >/dev/null 2>&1; then
      _cpg_run zsh
      if [[ "$_cpg_rc" -eq 1 ]] \
        && [[ "$_cpg_err" == *"PLAYBOOK 追記前に作業ツリーを clean にしてください"* ]] \
        && [[ "$_cpg_err" != *"別の作業の計画書なら触れずに"* ]]; then
        ok "ace-curate 確定前ガード: zsh でも外ファイル混在時は従来案内のみ（2 択を出さない）"
      else
        bad "ace-curate 確定前ガード: zsh で外ファイル混在時に計画書 2 択が漏れた (rc=${_cpg_rc} / ${_cpg_err})"
      fi
    fi
    rm -f "$_cpg_work/outside.txt"

    # 5. .claude/plans/ 内の非 .md / サブディレクトリ / .md 単体 / staged → いずれも従来案内
    printf 'memo\n' > "$_cpg_work/.claude/plans/note.txt"
    _cpg_run bash
    if [[ "$_cpg_rc" -eq 1 ]] && [[ "$_cpg_err" != *"別の作業の計画書なら触れずに"* ]]; then
      ok "ace-curate 確定前ガード: .claude/plans/ 内の非 .md ファイル混在では計画書 2 択を出さない"
    else
      bad "ace-curate 確定前ガード: 非 .md ファイル混在で計画書 2 択が漏れた (rc=${_cpg_rc} / ${_cpg_err})"
    fi
    rm -f "$_cpg_work/.claude/plans/note.txt"

    mkdir -p "$_cpg_work/.claude/plans/sub"
    printf '# nested\n' > "$_cpg_work/.claude/plans/sub/nested.md"
    _cpg_run bash
    if [[ "$_cpg_rc" -eq 1 ]] && [[ "$_cpg_err" != *"別の作業の計画書なら触れずに"* ]]; then
      ok "ace-curate 確定前ガード: .claude/plans/ サブディレクトリ配下の混在では計画書 2 択を出さない"
    else
      bad "ace-curate 確定前ガード: サブディレクトリ混在で計画書 2 択が漏れた (rc=${_cpg_rc} / ${_cpg_err})"
    fi
    rm -rf "$_cpg_work/.claude/plans/sub"

    printf '# dotmd\n' > "$_cpg_work/.claude/plans/.md"
    _cpg_run bash
    if [[ "$_cpg_rc" -eq 1 ]] && [[ "$_cpg_err" != *"別の作業の計画書なら触れずに"* ]]; then
      ok "ace-curate 確定前ガード: .claude/plans/.md（ベース名空）では計画書 2 択を出さない"
    else
      bad "ace-curate 確定前ガード: .md 単体で計画書 2 択が漏れた (rc=${_cpg_rc} / ${_cpg_err})"
    fi
    rm -f "$_cpg_work/.claude/plans/.md"

    git -C "$_cpg_work" add .claude/plans/other-session.md
    _cpg_run bash
    if [[ "$_cpg_rc" -eq 1 ]] && [[ "$_cpg_err" != *"別の作業の計画書なら触れずに"* ]]; then
      ok "ace-curate 確定前ガード: stage 済みの計画書は未追跡ではないため従来案内のみ"
    else
      bad "ace-curate 確定前ガード: stage 済み計画書で計画書 2 択が漏れた (rc=${_cpg_rc} / ${_cpg_err})"
    fi
    git -C "$_cpg_work" reset -q -- .claude/plans/other-session.md

    _cpg_esc=$'\033'
    printf '# esc\n' > "$_cpg_work/.claude/plans/bad${_cpg_esc}[2J.md"
    _cpg_run bash
    if [[ "$_cpg_rc" -eq 1 ]] \
      && [[ "$_cpg_err" != *"別の作業の計画書なら触れずに"* ]] \
      && [[ "$_cpg_err" != *"$_cpg_esc"* ]]; then
      ok "ace-curate 確定前ガード: 端末制御文字（ESC）を含む計画書名では従来案内へ倒し生 ESC を出力しない"
    else
      bad "ace-curate 確定前ガード: 制御文字（ESC）を含む計画書名の扱いが不正 (rc=${_cpg_rc} / ${_cpg_err})"
    fi
    rm -f "$_cpg_work/.claude/plans/bad${_cpg_esc}[2J.md"
    rm -rf "$_cpg_work/.claude"

    # 6. git status 自体が失敗する状態は clean とみなさず停止（fail-closed）
    _cpg_stub_bin="$TMP/cpg-git-fail-bin"
    mkdir -p "$_cpg_stub_bin"
    cat > "$_cpg_stub_bin/git" <<STUB
#!/usr/bin/env bash
for _a in "\$@"; do
  if [[ "\$_a" == "status" ]]; then
    echo "simulated status failure" >&2
    exit 128
  fi
done
exec "$(command -v git)" "\$@"
STUB
    chmod +x "$_cpg_stub_bin/git"
    _cpg_fail_rc=0
    _cpg_fail_err="$( cd "$_cpg_work" && PATH="$_cpg_stub_bin:$PATH" bash "$_cpg_guard" 2>&1 >/dev/null )" || _cpg_fail_rc=$?
    if [[ "$_cpg_fail_rc" -eq 1 ]] && [[ "$_cpg_fail_err" == *"作業ツリーの状態を確認できません"* ]]; then
      ok "ace-curate 確定前ガード: git status 失敗時は clean へ倒さず rc=1 で停止する"
    else
      bad "ace-curate 確定前ガード: git status 失敗が fail-closed で止まらない (rc=${_cpg_fail_rc} / ${_cpg_fail_err})"
    fi

    # 6b. git status が exit 0 でも stderr に警告（走査不完全）を出した回は計画書のみと断定せず従来案内へ倒す
    _cpg_warn_bin="$TMP/cpg-git-warn-bin"
    mkdir -p "$_cpg_warn_bin"
    cat > "$_cpg_warn_bin/git" <<STUB
#!/usr/bin/env bash
for _a in "\$@"; do
  if [[ "\$_a" == "status" ]]; then
    echo "warning: could not open directory 'secret/': Permission denied" >&2
    break
  fi
done
exec "$(command -v git)" "\$@"
STUB
    chmod +x "$_cpg_warn_bin/git"
    mkdir -p "$_cpg_work/.claude/plans"
    printf '# warn plan\n' > "$_cpg_work/.claude/plans/warn-plan.md"
    _cpg_warn_rc=0
    _cpg_warn_err="$( cd "$_cpg_work" && PATH="$_cpg_warn_bin:$PATH" bash "$_cpg_guard" 2>&1 >/dev/null )" || _cpg_warn_rc=$?
    rm -rf "$_cpg_work/.claude"
    if [[ "$_cpg_warn_rc" -eq 1 ]] \
      && [[ "$_cpg_warn_err" == *"PLAYBOOK 追記前に作業ツリーを clean にしてください"* ]] \
      && [[ "$_cpg_warn_err" != *"別の作業の計画書なら触れずに"* ]]; then
      ok "ace-curate 確定前ガード: git status に stderr 警告がある回は計画書のみと断定せず従来案内へ倒す（fail-closed）"
    else
      bad "ace-curate 確定前ガード: stderr 警告があるのに計画書のみと断定した (rc=${_cpg_warn_rc} / ${_cpg_warn_err})"
    fi

    # 7. 変異対照: 計画書のみ判定を無効化した写しでは計画書 1 件でも 2 択が出ないこと（検査 2 の検出力）
    _cpg_mut="$TMP/curate-pre-guard-mut.sh"
    sed 's/_curate_plans_only=1/_curate_plans_only=0/' "$_cpg_guard" > "$_cpg_mut"
    if cmp -s "$_cpg_guard" "$_cpg_mut"; then
      bad "ace-curate 確定前ガード: 変異注入が空振りした（_curate_plans_only=1 が見つからない）"
    else
      mkdir -p "$_cpg_work/.claude/plans"
      printf '# mut plan\n' > "$_cpg_work/.claude/plans/mut-plan.md"
      _cpg_mut_rc=0
      _cpg_mut_err="$( cd "$_cpg_work" && bash "$_cpg_mut" 2>&1 >/dev/null )" || _cpg_mut_rc=$?
      rm -rf "$_cpg_work/.claude"
      if [[ "$_cpg_mut_rc" -eq 1 ]] && [[ "$_cpg_mut_err" != *"別の作業の計画書なら触れずに"* ]]; then
        ok "ace-curate 確定前ガード: 計画書判定を無効化した変異写しでは 2 択が消える（検出力確認）"
      else
        bad "ace-curate 確定前ガード: 変異写しでも 2 択が残っている (rc=${_cpg_mut_rc} / ${_cpg_mut_err})"
      fi
    fi
  fi
fi
