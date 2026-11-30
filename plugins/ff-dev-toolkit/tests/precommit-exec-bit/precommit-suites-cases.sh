#!/usr/bin/env bash
# Sourced by verify.sh; isolated git fixtures exercise precommit-suites.sh (precommit_suites_scan).
# 判定器（種別 F・H・SKILL 容量）と固定表の suite は制御ファイルで振る舞いを変える stub に差し替え、
# 判定器の組み立て（種別の振り分け・判定器の結果の取り込み・--run の集計・種別 I の一時 commit）だけを測る。
run_precommit_suites_cases() {
  local rel='plugins/ff-dev-toolkit/tests' ctl r r2 k n saved_xdg had_xdg=0 refs_before refs_after wt_count
  # shellcheck source=../lib/precommit-suites.sh
  . "$TESTS_DIR/lib/precommit-suites.sh"
  ctl="$TMP/ps-ctl"
  mkdir -p "$ctl" "$TMP/ps-xdg"
  if [ -n "${XDG_CACHE_HOME+x}" ]; then had_xdg=1; saved_xdg="$XDG_CACHE_HOME"; fi
  export XDG_CACHE_HOME="$TMP/ps-xdg"

  ps_reset() { rm -f "$ctl"/*; }

  ps_run() {
    RC=0
    OUT="$(precommit_suites_scan "$@" 2>"$TMP/ps-err")" || RC=$?
    ERR="$(cat "$TMP/ps-err")"
  }

  ps_check() { # label cond...
    local label="$1"; shift
    if "$@"; then ok "PS ${label}"; else bad "PS ${label}"; printf '    rc=%s\n    out=[%s]\n    err=[%s]\n' "$RC" "$OUT" "$ERR" >&2; fi
  }

  ps_stub_suite() { # repo name
    mkdir -p "$1/$rel/$2"
    cat >"$1/$rel/$2/verify.sh" <<EOF
#!/usr/bin/env bash
mode="\$(cat '$ctl/suite-$2' 2>/dev/null || echo pass)"
echo "$2" >>'$ctl/ran'
case "\$mode" in
  pass) echo "  ok stub $2"; exit 0 ;;
  fail) echo "  ng stub $2 violation at x.sh:1"; exit 1 ;;
  skip) printf '\342\227\213 skip: stub $2 skipped\n'; exit 0 ;;
  partial) printf '  \342\227\213 skip: stub partial\n'; echo "  ok rest"; exit 0 ;;
  rc2) echo "stub $2 rc2"; exit 2 ;;
  stage) echo probe >stage-probe.txt; git add stage-probe.txt; echo "  ok stub $2 staged"; exit 0 ;;
esac
EOF
    chmod +x "$1/$rel/$2/verify.sh"
  }

  ps_stub_public_layout() { # repo
    mkdir -p "$1/$rel/public-layout"
    cat >"$1/$rel/public-layout/verify.sh" <<EOF
#!/usr/bin/env bash
here="\$(cd "\$(dirname "\$0")/../.." && pwd -P)"
echo "public-layout" >>'$ctl/ran'
{
  echo "suites=\${FF_PUBLIC_LAYOUT_SUITES:-}"
  echo "root=\$here"
  [ -f "\$here/mcp/node_modules/probe" ] && echo "node_modules=yes"
  for s in \${FF_PUBLIC_LAYOUT_SUITES:-}; do
    if awk '/STAGED-MARK/ { f = 1 } END { exit f ? 0 : 1 }' "\$here/tests/\$s/verify.sh"; then echo "snapshot=\$s"; fi
  done
  if awk '/UNSTAGED-MARK/ { f = 1 } END { exit f ? 0 : 1 }' "\$here/tests/alpha/data.tsv" 2>/dev/null; then echo "leak=yes"; fi
} >>'$ctl/pl'
mode="\$(cat '$ctl/suite-public-layout' 2>/dev/null || echo pass)"
ok_line='✓ public-layout: 合成した公開配置で緑'
red_line='✗ public-layout: 合成した公開配置で suite が赤です'
case "\$mode" in
  pass) echo "\$ok_line"; exit 0 ;;
  fail) echo "\$red_line" >&2; exit 1 ;;
  broken) echo "✗ public-layout: mcp/node_modules がありません（検査不成立）" >&2; exit 1 ;;
  inner-broken) echo "  ✗ inner: 名簿が読めません（検査不成立）"; echo "\$red_line" >&2; exit 1 ;;
  skipped) echo "suites: total=1 run=1 passed=0 failed=0 skipped=1 not-run=0"; echo "\$ok_line"; exit 0 ;;
  noline) echo "public-layout: 何も回さなかった"; exit 0 ;;
  rc2) echo "✗ 判定不能: public-layout: 並走" >&2; exit 2 ;;
esac
EOF
    chmod +x "$1/$rel/public-layout/verify.sh"
  }

  ps_stub_judges() { # repo
    cat >"$1/$rel/lib/skill-byte-guard.sh" <<EOF
skill_byte_scan() {
  echo S >>'$ctl/judge-calls'
  case "\$(cat '$ctl/judge-S' 2>/dev/null || echo none)" in
    none) echo 'skill-byte: none' ;;
    over) echo 'plugins/ff-dev-toolkit/skills/x/SKILL.md: 20001 B > 20000 B' >&2; return 1 ;;
    *) echo 'SKILL容量未検査: stub' >&2; return 2 ;;
  esac
}
EOF
    cat >"$1/$rel/lib/precommit-git-fixture.sh" <<EOF
git_fixture_consumer_scan() {
  echo F >>'$ctl/judge-calls'
  case "\$(cat '$ctl/judge-F' 2>/dev/null || echo none)" in
    none) echo 'git-fixture-isolation: none' ;;
    run) echo 'git-fixture consumer: plugins/ff-dev-toolkit/tests/old/verify.sh'; echo 'git-fixture-isolation: run 1' ;;
    bogus) echo 'unexpected output' ;;
    stage) echo probe >"\$1/judge-probe.txt"; git -C "\$1" add judge-probe.txt; echo 'git-fixture-isolation: none' ;;
    *) echo 'git-fixture 未検査: stub' >&2; return 2 ;;
  esac
}
EOF
    cat >"$1/$rel/lib/precommit-skip-line.sh" <<EOF
skip_line_precommit_scan() {
  echo H >>'$ctl/judge-calls'
  case "\$(cat '$ctl/judge-H' 2>/dev/null || echo none)" in
    none) echo 'skip-line-contract: none' ;;
    run) echo 'skip-line target: plugins/ff-dev-toolkit/tests/old/verify.sh'; echo 'skip-line-contract: run 1' ;;
    *) echo 'skip-line 未検査: stub' >&2; return 2 ;;
  esac
}
EOF
  }

  ps_workflow() { # repo body-of-list
    mkdir -p "$1/oss/ff-dev-toolkit/.github/workflows"
    printf 'jobs:\n  run:\n    steps:\n      - run: |\n          EXCLUDED_SSOT_SUITES="%s"\n          for e in $EXCLUDED_SSOT_SUITES; do :; done\n' "$2" \
      >"$1/oss/ff-dev-toolkit/.github/workflows/weekly-public-run-all.yml"
  }

  # ps_new NAME [ssot|public|broken]: 固定表の suite・判定器・公開配置の部品を持つ fixture
  ps_new() {
    local repo layout="${2:-ssot}" n
    repo="$(new_repo "ps-$1")"
    mkdir -p "$repo/$rel/lib" "$repo/plugins/ff-dev-toolkit/scripts/lib" "$repo/plugins/ff-dev-toolkit/mcp/node_modules" \
      "$repo/plugins/ff-dev-toolkit/hooks" "$repo/plugins/ff-dev-toolkit/skills/x" "$repo/changelog.d"
    cp "$TESTS_DIR/../scripts/lib/wsl-notice.sh" "$repo/plugins/ff-dev-toolkit/scripts/lib/"
    ps_stub_judges "$repo"
    while read -r k n; do
      if [ "$n" = public-layout ]; then ps_stub_public_layout "$repo"; else ps_stub_suite "$repo" "$n"; fi
    done <<EOF
$(precommit_suites_table)
EOF
    ps_stub_suite "$repo" alpha
    ps_stub_suite "$repo" beta
    printf '1\n' >"$repo/$rel/alpha/data.tsv"
    printf '# helper: comment only\n' >"$repo/$rel/alpha/helper.sh"
    printf '{}\n' >"$repo/plugins/ff-dev-toolkit/mcp/package.json"
    printf 'node_modules/\n' >"$repo/plugins/ff-dev-toolkit/mcp/.gitignore"
    : >"$repo/plugins/ff-dev-toolkit/mcp/node_modules/probe"
    printf '# x\n' >"$repo/plugins/ff-dev-toolkit/skills/x/SKILL.md"
    printf '# readme\n' >"$repo/changelog.d/README.md"
    case "$layout" in
      ssot)
        mkdir -p "$repo/scripts" "$repo/docs"
        printf '#!/usr/bin/env bash\n' >"$repo/scripts/sync-dev-toolkit-to-public.sh"
        printf '# docs\n' >"$repo/docs/README.md"
        ps_workflow "$repo" 'public-layout beta' ;;
      broken)
        mkdir -p "$repo/docs"; printf '# docs\n' >"$repo/docs/README.md" ;;
    esac
    git -C "$repo" add -A
    git -C "$repo" commit -qm baseline
    printf '%s' "$repo"
  }

  ps_suite_line() { # kinds suite
    printf 'precommit-suite: %s %s/%s/verify.sh' "$1" "$rel" "$2"
  }

  # ---- PS1（AC1）: hooks/*.sh と既存 tests/<名>/verify.sh → B と C の 5 suite を含める ----
  ps_reset
  r="$(ps_new ac1)"
  printf '#!/usr/bin/env bash\necho hook\n' >"$r/plugins/ff-dev-toolkit/hooks/new.sh"
  printf 'echo changed\n' >>"$r/$rel/alpha/verify.sh"
  git -C "$r" add -A
  ps_run "$r"
  ps_check '1. hooks/*.sh と tests/<名>/verify.sh → B・C の 5 suite を一覧に含める' eval \
    '[ "$RC" -eq 0 ] && has_line "$OUT" "$(ps_suite_line B sync-forbidden-patterns)" && has_line "$OUT" "$(ps_suite_line B skill-count-consistency)" && has_line "$OUT" "$(ps_suite_line C run-all)" && has_line "$OUT" "$(ps_suite_line C repository-test-contracts)" && has_line "$OUT" "$(ps_suite_line C shellcheck)"'
  ps_check '1b. 既存 suite の修正（M）だけでは G を足さない' eval '! has_text "$OUT" "precommit-suite: G "'
  ps_check '1c. 公開除外名簿に無い suite のコメント以外の変更は I（public-layout）を足し suite 名を渡す' eval \
    'has_line "$OUT" "$(ps_suite_line I public-layout)" && has_text "$OUT" "public-layout suites: alpha（"'
  ps_check '1d. 一覧は回した数ではなく当たった suite 数を出す（run 6）' has_line "$OUT" 'precommit-suites: run 6'

  ps_reset
  r="$(ps_new shell-outside-plugin)"
  printf '#!/usr/bin/env bash\necho outside\n' >"$r/outside.sh"
  git -C "$r" add outside.sh
  echo fail >"$ctl/suite-repository-test-contracts"
  ps_run "$r" --run
  ps_check '1e. プラグイン外の shell だけでも横断検査が回り、赤を名指す' eval \
    '[ "$RC" -eq 1 ] && has_line "$OUT" "$(ps_suite_line C repository-test-contracts)" && has_line "$OUT" "precommit-suite result: FAIL rc=1 $rel/repository-test-contracts/verify.sh"'

  # ---- PS2（AC2）: staged が空 → 対象なし、削除だけの回に回す判定器は評価する ----
  ps_reset
  r="$(ps_new ac2)"
  ps_run "$r"
  ps_check '2. staged が空なら「対象なし」' eval '[ "$RC" -eq 0 ] && has_line "$OUT" "precommit-suites: none（対象なし）"'
  ps_check '2b. staged が空でも SKILL 容量・fixture consumer・skip 理由行の判定器を呼ぶ' eval \
    '[ "$(tr "\n" " " <"$ctl/judge-calls")" = "S F H " ] && has_line "$OUT" "skill-byte: none" && has_line "$OUT" "git-fixture-isolation: none" && has_line "$OUT" "skip-line-contract: none"'
  ps_reset; echo run >"$ctl/judge-F"
  ps_run "$r"
  ps_check '2c. staged が空でも判定器 F が run なら git-fixture-isolation を一覧に入れる' eval \
    '[ "$RC" -eq 0 ] && has_line "$OUT" "$(ps_suite_line F git-fixture-isolation)" && has_line "$OUT" "precommit-suites: run 1"'
  ps_reset; echo run >"$ctl/judge-H"
  ps_run "$r"
  ps_check '2d. staged が空でも判定器 H が run なら skip-line-contract を一覧に入れる' eval \
    '[ "$RC" -eq 0 ] && has_line "$OUT" "$(ps_suite_line H skip-line-contract)"'
  ps_reset; echo over >"$ctl/judge-S"
  ps_run "$r"
  ps_check '2e. SKILL 本線の容量超過は rc=1（違反）' eval '[ "$RC" -eq 1 ] && has_text "$ERR" "20001 B > 20000 B"'
  ps_reset; echo err >"$ctl/judge-S"
  ps_run "$r"
  ps_check '2f. SKILL 容量を測れない回は rc=2（未検査）' eval '[ "$RC" -eq 2 ] && has_text "$ERR" "SKILL 本線の容量を測れません"'
  ps_reset; echo err >"$ctl/judge-F"
  ps_run "$r"
  ps_check '2g. 判定器 F が rc=2 なら「対象なし」へ倒さず rc=2' eval \
    '[ "$RC" -eq 2 ] && has_text "$ERR" "種別 F を判定できません" && ! has_text "$OUT" "precommit-suites: none" && has_text "$OUT" "precommit-suites: undetermined run 0"'
  ps_reset; echo bogus >"$ctl/judge-F"
  ps_run "$r"
  ps_check '2h. 判定器 F が rc=0 でも run / none の行が無ければ rc=2' eval '[ "$RC" -eq 2 ] && has_text "$ERR" "種別 F を判定できません"'
  ps_reset; echo err >"$ctl/judge-H"
  ps_run "$r"
  ps_check '2i. 判定器 H が rc=2 なら rc=2' eval '[ "$RC" -eq 2 ] && has_text "$ERR" "種別 H を判定できません"'
  rm -f "$r/$rel/lib/precommit-git-fixture.sh"
  ps_reset
  ps_run "$r"
  ps_check '2j. 判定器の lib が無ければ rc=2（対象なしへ倒さない）' eval \
    '[ "$RC" -eq 2 ] && has_text "$ERR" "判定器 plugins/ff-dev-toolkit/tests/lib/precommit-git-fixture.sh がありません"'

  # ---- PS3（AC3）: --run で 1 本でも非 0 / suite 全体の skip → 非 0 で suite を名指す ----
  ps_reset
  r="$(ps_new ac3)"
  printf '#!/usr/bin/env bash\necho hook\n' >"$r/plugins/ff-dev-toolkit/hooks/new.sh"
  git -C "$r" add -A
  echo fail >"$ctl/suite-shellcheck"
  ps_run "$r" --run
  ps_check '3. --run で 1 本が非 0 なら rc=1 でその suite を名指す' eval \
    '[ "$RC" -eq 1 ] && has_line "$OUT" "precommit-suite result: FAIL rc=1 $rel/shellcheck/verify.sh" && has_text "$OUT" "ng stub shellcheck violation at x.sh:1" && has_line "$OUT" "precommit-suite result: PASS $rel/run-all/verify.sh"'
  ps_check '3b. 赤があっても残りの suite も回す（5 本すべて実行）' eval '[ "$(wc -l <"$ctl/ran" | tr -d " ")" = 5 ]'
  ps_reset; echo skip >"$ctl/suite-run-all"
  ps_run "$r" --run
  ps_check '3c. suite 全体の skip（行頭の ○ skip）は rc=2 で「実行できなかった」として名指す' eval \
    '[ "$RC" -eq 2 ] && has_line "$OUT" "precommit-suite result: NOT-RUN suite 全体の skip $rel/run-all/verify.sh" && has_text "$OUT" "precommit-suites: failed 0 not-run 1"'
  ps_reset; echo partial >"$ctl/suite-run-all"
  ps_run "$r" --run
  ps_check '3d. 字下げした部分 skip は終了コードで判定する（PASS）' eval '[ "$RC" -eq 0 ] && has_line "$OUT" "precommit-suites: ok 5"'
  ps_reset; echo partial >"$ctl/suite-run-all"
  OSTYPE=msys ps_run "$r" --run
  ps_check '3d2. MSYS（Git Bash）では字下げした部分 skip も「実行できなかった」（rc=2）' eval \
    '[ "$RC" -eq 2 ] && has_line "$OUT" "precommit-suite result: NOT-RUN suite 全体の skip $rel/run-all/verify.sh"'
  ps_reset; echo rc2 >"$ctl/suite-run-all"
  ps_run "$r" --run
  ps_check '3e. run-all suite の rc=2 は赤ではなく「実行できなかった」' eval \
    '[ "$RC" -eq 2 ] && has_text "$OUT" "precommit-suite result: NOT-RUN 観測を隔離できない" && ! has_text "$OUT" "FAIL"'
  ps_reset; echo rc2 >"$ctl/suite-shellcheck"
  ps_run "$r" --run
  ps_check '3f. run-all 以外の rc=2 は赤（FAIL rc=2）' eval '[ "$RC" -eq 1 ] && has_line "$OUT" "precommit-suite result: FAIL rc=2 $rel/shellcheck/verify.sh"'
  ps_reset; echo fail >"$ctl/suite-shellcheck"; echo skip >"$ctl/suite-run-all"
  ps_run "$r" --run
  ps_check '3g. 赤と skip が混在したら rc=1（両方を名指す）' eval \
    '[ "$RC" -eq 1 ] && has_text "$OUT" "FAIL rc=1 $rel/shellcheck/verify.sh" && has_text "$OUT" "NOT-RUN suite 全体の skip $rel/run-all/verify.sh"'
  ps_reset
  ps_run "$r" --run
  ps_check '3h. 全件 PASS なら rc=0（ok N）' eval '[ "$RC" -eq 0 ] && has_line "$OUT" "precommit-suites: ok 5"'
  ps_reset; echo stage >"$ctl/suite-shellcheck"
  ps_run "$r" --run
  ps_check '3j. 実行中に index が変わったら全件 PASS でも rc=2（未検査）' eval \
    '[ "$RC" -eq 2 ] && has_text "$ERR" "実行中に index が変わった" && ! has_line "$OUT" "precommit-suites: ok 5"'
  git -C "$r" rm -q --cached stage-probe.txt; rm -f "$r/stage-probe.txt"
  ps_reset; echo stage >"$ctl/judge-F"
  ps_run "$r" --run
  ps_check '3k. 一覧の収集後（判定器の実行中）の stage も「index が変わった」で拾う（rc=2）' eval \
    '[ "$RC" -eq 2 ] && has_text "$ERR" "実行中に index が変わった"'
  git -C "$r" rm -q --cached judge-probe.txt; rm -f "$r/judge-probe.txt"
  rm -f "$r/$rel/shellcheck/verify.sh"
  git -C "$r" add -A
  ps_reset
  ps_run "$r" --run
  ps_check '3i. 名指した suite が無ければ「実行できなかった」（rc=2）' eval \
    '[ "$RC" -eq 2 ] && has_line "$OUT" "precommit-suite result: NOT-RUN suite がありません $rel/shellcheck/verify.sh"'

  # ---- PS4: 手順 6 の一致確認 ----
  ps_reset
  r="$(ps_new wt)"
  printf '#!/usr/bin/env bash\necho hook\n' >"$r/plugins/ff-dev-toolkit/hooks/new.sh"
  git -C "$r" add -A
  printf 'echo unstaged\n' >>"$r/plugins/ff-dev-toolkit/hooks/new.sh"
  ps_run "$r"
  ps_check '4. index と作業ツリーが食い違う staged パスを名指しして rc=2' eval \
    '[ "$RC" -eq 2 ] && has_text "$ERR" "不一致のため判定不能: plugins/ff-dev-toolkit/hooks/new.sh"'
  ps_run "$r" --run
  ps_check '4b. 食い違いがあれば --run は suite を回さない' eval '[ "$RC" -eq 2 ] && [ ! -e "$ctl/ran" ]'

  # ---- PS5: 種別 A / D / E / G の振り分け ----
  ps_reset
  r="$(ps_new kinds)"
  printf '# changed\n' >>"$r/plugins/ff-dev-toolkit/skills/x/SKILL.md"
  git -C "$r" add -A
  ps_run "$r"
  ps_check '5. skills/**/*.md は A と B' eval \
    'has_line "$OUT" "$(ps_suite_line A docs-gates)" && has_line "$OUT" "$(ps_suite_line A plugin-root-contract)" && has_line "$OUT" "$(ps_suite_line A skill-references-existence)" && has_line "$OUT" "$(ps_suite_line B sync-forbidden-patterns)" && ! has_text "$OUT" "precommit-suite: C "'
  git -C "$r" reset -q --hard
  git -C "$r" rm -q docs/README.md
  ps_run "$r"
  ps_check '5b. docs/ の削除だけでも D（ACDMR）' eval \
    'has_line "$OUT" "$(ps_suite_line D docs-version-changelog)" && has_line "$OUT" "$(ps_suite_line D docs-frontmatter-repo)"'
  git -C "$r" reset -q --hard
  mkdir -p "$r/.version-claims"; printf 'x\n' >"$r/.version-claims/a.claim"
  git -C "$r" add -A
  ps_run "$r"
  ps_check '5c. .version-claims/** は D' has_line "$OUT" "$(ps_suite_line D docs-version-changelog)"
  git -C "$r" reset -q --hard; git -C "$r" clean -qfd
  printf -- '- x\n' >"$r/changelog.d/1.added.x.md"
  git -C "$r" add -A
  ps_run "$r"
  ps_check '5d. changelog.d の断片は B と E' eval \
    'has_line "$OUT" "$(ps_suite_line B sync-forbidden-patterns)" && has_line "$OUT" "$(ps_suite_line E changelog-fragments)"'
  git -C "$r" reset -q --hard; git -C "$r" clean -qfd
  printf '# more\n' >>"$r/changelog.d/README.md"
  git -C "$r" add -A
  ps_run "$r"
  ps_check '5e. changelog.d/README.md は B だけで E を足さない' eval \
    'has_line "$OUT" "$(ps_suite_line B sync-forbidden-patterns)" && ! has_text "$OUT" "precommit-suite: E "'
  git -C "$r" reset -q --hard
  ps_stub_suite "$r" gamma
  git -C "$r" add -A
  ps_run "$r"
  ps_check '5f. 新規 tests/<名>/verify.sh（A）は G' eval \
    'has_line "$OUT" "$(ps_suite_line G docs-fact-drift)" && has_line "$OUT" "$(ps_suite_line G adapter-env-isolation-selftest)"'

  # ---- PS6: 種別 I の判定 ----
  ps_reset
  r="$(ps_new kind-i)"
  printf '\n# comment only\n' >>"$r/$rel/alpha/verify.sh"
  git -C "$r" add -A
  ps_run "$r"
  ps_check '6. コメント・空行だけの変更は public-layout を回さない' eval \
    '[ "$RC" -eq 0 ] && ! has_text "$OUT" "precommit-suite: I " && has_text "$OUT" "public-layout comment-only: 1 suite"'
  git -C "$r" reset -q --hard
  printf 'echo changed\n' >>"$r/$rel/beta/verify.sh"
  git -C "$r" add -A
  ps_run "$r"
  ps_check '6b. 除外名簿に載った suite だけの変更は public-layout を回さない' eval \
    '[ "$RC" -eq 0 ] && ! has_text "$OUT" "precommit-suite: I " && has_text "$OUT" "public-layout excluded: beta"'
  git -C "$r" reset -q --hard
  printf '2\n' >>"$r/$rel/alpha/data.tsv"
  git -C "$r" add -A
  ps_run "$r"
  ps_check '6c. shell 以外（data/*.tsv など）の変更は対象にする' has_text "$OUT" 'public-layout suites: alpha（'
  git -C "$r" reset -q --hard
  printf '\n# heading only\n' >>"$r/$rel/alpha/data.tsv"
  git -C "$r" add -A
  ps_run "$r"
  ps_check '6c2. shell 以外は # 行・空行だけの変更でもコメント扱いにしない' has_text "$OUT" 'public-layout suites: alpha（'
  git -C "$r" reset -q --hard
  git -C "$r" rm -q "$rel/alpha/data.tsv"
  ps_run "$r"
  ps_check '6c3. suite 内の shell 以外のファイルの削除だけでも対象にする' has_text "$OUT" 'public-layout suites: alpha（'
  git -C "$r" reset -q --hard
  git -C "$r" rm -q "$rel/alpha/helper.sh"
  ps_run "$r"
  ps_check '6c4. コメントだけの helper（.sh）の削除はコメントだけの変更として扱う' eval \
    '! has_text "$OUT" "precommit-suite: I " && has_text "$OUT" "public-layout comment-only: 1 suite"'
  git -C "$r" reset -q --hard
  printf 'echo lib\n' >"$r/$rel/lib/extra.sh"
  git -C "$r" add -A
  ps_run "$r"
  ps_check '6d. tests/lib/ の変更は種別 I の対象にしない' eval '! has_text "$OUT" "precommit-suite: I "'
  git -C "$r" reset -q --hard; git -C "$r" clean -qfd
  git -C "$r" rm -rq "$rel/alpha"
  ps_run "$r"
  ps_check '6e. index に verify.sh が無い（削除した）suite は渡さない' eval \
    '! has_text "$OUT" "precommit-suite: I " && has_text "$OUT" "public-layout skipped: alpha"'
  git -C "$r" reset -q --hard
  sed 's|^#!/usr/bin/env bash$|#!/bin/bash|' "$r/$rel/alpha/verify.sh" >"$TMP/ps-shebang" && cat "$TMP/ps-shebang" >"$r/$rel/alpha/verify.sh"
  git -C "$r" add -A
  ps_run "$r"
  ps_check '6f. 1 行目の #! の変更はコメント扱いにしない' has_text "$OUT" 'public-layout suites: alpha（'
  git -C "$r" reset -q --hard
  printf 'echo changed\n' >>"$r/$rel/alpha/verify.sh"
  git -C "$r" add "$rel/alpha/verify.sh"
  git -C "$r" rm -q oss/ff-dev-toolkit/.github/workflows/weekly-public-run-all.yml
  ps_run "$r"
  ps_check '6g. 除外名簿を index から読めなければ rc=2' eval '[ "$RC" -eq 2 ] && has_text "$ERR" "除外名簿（EXCLUDED_SSOT_SUITES）を index から読めません"'
  git -C "$r" reset -q --hard
  printf 'echo changed\n' >>"$r/$rel/alpha/verify.sh"
  printf 'steps:\n  - run: |\n      EXCLUDED_SSOT_SUITES="beta\n' >"$r/oss/ff-dev-toolkit/.github/workflows/weekly-public-run-all.yml"
  git -C "$r" add -A
  ps_run "$r"
  ps_check '6h. 除外名簿の引用符が閉じていなければ rc=2' eval '[ "$RC" -eq 2 ] && has_text "$ERR" "除外名簿（EXCLUDED_SSOT_SUITES）を読めません"'
  git -C "$r" reset -q --hard
  printf 'echo changed\n' >>"$r/$rel/alpha/verify.sh"
  ps_workflow "$r" ''
  git -C "$r" add -A
  ps_run "$r"
  ps_check '6i. 除外名簿が 0 件なら rc=2' eval '[ "$RC" -eq 2 ] && has_text "$ERR" "除外名簿（EXCLUDED_SSOT_SUITES）を読めません"'
  git -C "$r" reset -q --hard
  printf 'echo changed\n' >>"$r/$rel/alpha/verify.sh"
  git -C "$r" add -A
  ps_workflow "$r" 'public-layout alpha beta'
  ps_run "$r"
  ps_check '6j. 除外名簿は作業ツリーではなく index から読む' has_text "$OUT" 'public-layout suites: alpha（'
  git -C "$r" reset -q --hard
  cat >"$r/$rel/alpha/fixture-gen.sh" <<'EOF'
#!/usr/bin/env bash
# real comment
cat >out.md <<'MD'
# docs/README.md

body
MD
echo done
EOF
  cat >"$r/$rel/alpha/fixture-gen2.sh" <<'EOF'
#!/usr/bin/env bash
cat >paths.txt <<'123'
# path=docs/example.md
123
EOF
  git -C "$r" add -A
  git -C "$r" commit -qm 'add heredoc helper'
  sed 's|^# docs/README.md$|# oss/ff-dev-toolkit/README.md|' "$r/$rel/alpha/fixture-gen.sh" >"$TMP/ps-heredoc" \
    && cat "$TMP/ps-heredoc" >"$r/$rel/alpha/fixture-gen.sh"
  git -C "$r" add -A
  ps_run "$r"
  ps_check '6m. heredoc 本文の # 行（fixture のデータ）の変更はコメント扱いにしない' has_text "$OUT" 'public-layout suites: alpha（'
  git -C "$r" reset -q --hard
  sed 's|^# real comment$|# changed comment|' "$r/$rel/alpha/fixture-gen.sh" >"$TMP/ps-heredoc" \
    && cat "$TMP/ps-heredoc" >"$r/$rel/alpha/fixture-gen.sh"
  git -C "$r" add -A
  ps_run "$r"
  ps_check '6n. heredoc の外のコメント行だけの変更はコメントだけの変更として扱う' eval \
    '! has_text "$OUT" "precommit-suite: I " && has_text "$OUT" "public-layout comment-only: 1 suite"'
  git -C "$r" reset -q --hard
  sed 's|^# path=docs/example.md$|# path=oss/example.md|' "$r/$rel/alpha/fixture-gen2.sh" >"$TMP/ps-heredoc" \
    && cat "$TMP/ps-heredoc" >"$r/$rel/alpha/fixture-gen2.sh"
  git -C "$r" add -A
  ps_run "$r"
  ps_check '6m2. 数字で始まる区切り語の heredoc 本文の # 行もコメント扱いにしない' has_text "$OUT" 'public-layout suites: alpha（'
  git -C "$r" reset -q --hard
  printf 'echo changed\n' >>"$r/$rel/alpha/verify.sh"
  git -C "$r" add -A
  rm -rf "$r/scripts" "$r/docs"
  ps_run "$r"
  ps_check '6o. 同期スクリプトと docs/ が index にあれば作業ツリーに無くても（sparse checkout）種別 I を判定する' \
    has_text "$OUT" 'public-layout suites: alpha（'
  git -C "$r" reset -q --hard

  ps_reset
  r="$(ps_new pub public)"
  printf 'echo changed\n' >>"$r/$rel/alpha/verify.sh"
  git -C "$r" add -A
  ps_run "$r"
  ps_check '6k. 公開 checkout（同期スクリプトも docs/ も無い）では種別 I は適用外' eval \
    '[ "$RC" -eq 0 ] && has_line "$OUT" "public-layout: none（公開 checkout では適用外）" && ! has_text "$OUT" "precommit-suite: I "'
  ps_reset
  r="$(ps_new broken broken)"
  printf 'echo changed\n' >>"$r/$rel/alpha/verify.sh"
  git -C "$r" add -A
  ps_run "$r"
  ps_check '6l. docs/ があるのに同期スクリプトが無い配置は rc=2' eval '[ "$RC" -eq 2 ] && has_text "$ERR" "種別 I を判定できません"'

  # ---- PS7: --run の種別 I は staged を固めた一時 commit の worktree で回す ----
  ps_reset
  r="$(ps_new run-i)"
  refs_before="$(git -C "$r" for-each-ref | wc -l | tr -d ' ')"
  printf 'echo STAGED-MARK\n' >>"$r/$rel/alpha/verify.sh"
  git -C "$r" add -A
  # stage しない作業ツリーの内容（一致確認の対象外のパス）が一時 commit へ漏れないことも見る
  printf 'UNSTAGED-MARK\n' >>"$r/$rel/alpha/data.tsv"
  ps_run "$r" --run
  ps_check '7. --run の public-layout は staged の内容を持つ一時 worktree で suite 名を渡して回す' eval \
    '[ "$RC" -eq 0 ] && has_line "$OUT" "precommit-suite result: PASS $rel/public-layout/verify.sh" && has_line "$(cat "$ctl/pl")" "suites=alpha" && has_line "$(cat "$ctl/pl")" "snapshot=alpha" && has_line "$(cat "$ctl/pl")" "node_modules=yes"'
  ps_check '7b. 一時 worktree は作業ツリーとは別の場所（staged の commit 前の検査）' eval \
    '! has_line "$(cat "$ctl/pl")" "root=$(cd "$r/plugins/ff-dev-toolkit" && pwd -P)" && has_text "$(cat "$ctl/pl")" "root=$(cd "$TMP/ps-xdg" && pwd -P)/ff-dev-toolkit/precommit-snapshot."'
  wt_count="$(git -C "$r" worktree list --porcelain | awk '/^worktree / { n++ } END { print n + 0 }')"
  refs_after="$(git -C "$r" for-each-ref | wc -l | tr -d ' ')"
  ps_check '7c. 回した後に一時 worktree を外し、ref も HEAD も動かさない' eval \
    '[ "$wt_count" = 1 ] && [ "$refs_before" = "$refs_after" ] && [ -n "$(git -C "$r" diff --cached --name-only)" ]'
  ps_reset; echo broken >"$ctl/suite-public-layout"
  ps_run "$r" --run
  ps_check '7d. public-layout の検査不成立は赤ではなく「実行できなかった」（rc=2）' eval \
    '[ "$RC" -eq 2 ] && has_text "$OUT" "precommit-suite result: NOT-RUN public-layout の検査不成立"'
  ps_reset; echo fail >"$ctl/suite-public-layout"
  ps_run "$r" --run
  ps_check '7e. public-layout の赤は FAIL（rc=1）' eval '[ "$RC" -eq 1 ] && has_line "$OUT" "precommit-suite result: FAIL rc=1 $rel/public-layout/verify.sh"'
  ps_check '7g. stage していない作業ツリーの内容は一時 commit に入らない（index だけを検査する）' eval '! has_line "$(cat "$ctl/pl")" "leak=yes"'
  ps_reset
  git -C "$r" config commit.gpgSign true
  git -C "$r" config gpg.program false
  ps_run "$r" --run
  git -C "$r" config --unset commit.gpgSign
  git -C "$r" config --unset gpg.program
  ps_check '7m. commit.gpgSign が有効で署名できない環境でも一時 commit を作って回す' eval \
    '[ "$RC" -eq 0 ] && has_line "$OUT" "precommit-suite result: PASS $rel/public-layout/verify.sh"'
  ps_reset; echo inner-broken >"$ctl/suite-public-layout"
  ps_run "$r" --run
  ps_check '7h. 対象 suite が「検査不成立」を出して赤でも、public-layout の赤なら FAIL（rc=1）' eval \
    '[ "$RC" -eq 1 ] && has_line "$OUT" "precommit-suite result: FAIL rc=1 $rel/public-layout/verify.sh"'
  ps_reset; echo skipped >"$ctl/suite-public-layout"
  ps_run "$r" --run
  ps_check '7i. 合成配置で suite 全体が skip した回は「実行できなかった」（rc=2）' eval \
    '[ "$RC" -eq 2 ] && has_text "$OUT" "NOT-RUN 合成配置で suite 全体が skip した（skipped=1）"'
  ps_reset; echo noline >"$ctl/suite-public-layout"
  ps_run "$r" --run
  ps_check '7j. public-layout の完了行が無い回は「実行できなかった」（rc=2）' eval \
    '[ "$RC" -eq 2 ] && has_text "$OUT" "NOT-RUN public-layout の完了行が無い"'
  ps_reset; echo rc2 >"$ctl/suite-public-layout"
  ps_run "$r" --run
  ps_check '7k. public-layout の rc=2 は「実行できなかった」（rc=2）' eval \
    '[ "$RC" -eq 2 ] && has_text "$OUT" "NOT-RUN 並走中の全件ゲートなどで合成配置の run-all.sh が止まった"'
  ps_reset
  r2="$(ps_new run-i2)"
  printf 'echo STAGED-MARK\n' >>"$r2/$rel/alpha/verify.sh"
  ps_stub_suite "$r2" gamma
  printf 'echo STAGED-MARK\n' >>"$r2/$rel/gamma/verify.sh"
  git -C "$r2" add -A
  ps_run "$r2" --run
  ps_check '7l. 対象が 2 suite なら空白区切りで両方を渡し、両方とも一時 commit の内容で回す' eval \
    '[ "$RC" -eq 0 ] && has_line "$(cat "$ctl/pl")" "suites=alpha gamma" && has_line "$(cat "$ctl/pl")" "snapshot=alpha" && has_line "$(cat "$ctl/pl")" "snapshot=gamma"'
  rm -rf "$r/plugins/ff-dev-toolkit/mcp/node_modules"
  ps_reset
  ps_run "$r" --run
  ps_check '7f. mcp/node_modules が無ければ public-layout は「実行できなかった」（npm ci を案内）' eval \
    '[ "$RC" -eq 2 ] && has_text "$OUT" "NOT-RUN mcp/node_modules がありません（npm ci --prefix"'

  # ---- PS8: 入口の境界 ----
  ps_run "$r" --bogus
  ps_check '8. 不明な引数は rc=2' eval '[ "$RC" -eq 2 ] && has_text "$ERR" "不明な引数: --bogus"'
  mkdir -p "$TMP/ps-not-repo"
  ps_run "$TMP/ps-not-repo"
  ps_check '8b. リポジトリ外は rc=2' eval '[ "$RC" -eq 2 ] && has_text "$ERR" "リポジトリルートを取得できません"'
  r="$(new_repo ps-consumer)"
  ps_run "$r"
  ps_check '8c. plugins/ff-dev-toolkit/tests を持たないリポジトリは対象なし' eval '[ "$RC" -eq 0 ] && has_text "$OUT" "precommit-suites: none（"'
  r="$(ps_new table-gap)"
  printf 'echo changed\n' >>"$r/$rel/alpha/verify.sh"
  git -C "$r" add -A
  RC=0
  OUT="$( precommit_suites_table() { printf '%s\n' 'A docs-gates' 'J new-suite'; }; precommit_suites_scan "$r" 2>"$TMP/ps-err" )" || RC=$?
  ERR="$(cat "$TMP/ps-err")"
  ps_check '8d. 固定表の写しに判定の無い種別があれば rc=2 で名指す' eval '[ "$RC" -eq 2 ] && has_text "$ERR" "種別 J の判定がありません"'
  ps_reset
  r="$(ps_new conflict)"
  git -C "$r" checkout -q -b side
  # 衝突させるファイルは追跡ファイルが残るディレクトリへ置く（master へ戻ると空になった dir を git が消す）
  printf 'side\n' >"$r/plugins/ff-dev-toolkit/skills/x/c.md"; git -C "$r" add -A; git -C "$r" commit -qm side
  git -C "$r" checkout -q master
  printf 'main\n' >"$r/plugins/ff-dev-toolkit/skills/x/c.md"; git -C "$r" add -A; git -C "$r" commit -qm main
  git -C "$r" merge -q side >/dev/null 2>&1 || true
  ps_run "$r"
  ps_check '8e. 未解決の衝突は rc=2' eval '[ "$RC" -eq 2 ] && has_text "$ERR" "未解決の衝突があります: plugins/ff-dev-toolkit/skills/x/c.md"'

  if [ "$had_xdg" -eq 1 ]; then export XDG_CACHE_HOME="$saved_xdg"; else unset XDG_CACHE_HOME; fi
  PRECOMMIT_SUITES_CASES_REACHED=1
}
