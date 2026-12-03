#!/usr/bin/env bash
# git-path-isolation: 固定 PATH は実 CLI / yq / 更新 CLI の混入と不在検査の偽緑を防ぐ。
# git の親ディレクトリ全体は追加しない（同居する CLI も露出するため）。Xcode 障害時は
# DEVELOPER_DIR=/Library/Developer/CommandLineTools bash plugins/ff-dev-toolkit/tests/auto-update-hook/verify.sh
# を使う。正本: docs/04-quality/TESTING.md「ホスト git 障害時の切り分け」。
#
# auto-update-marketplace.sh（マーケットプレイスおよび同一マーケットプレイスの自動更新）の回帰検査。
#
# 固定する契約:
#   - 引数なしの marketplace update（登録名に依存しない）と、plugin list --json
#     から解決した ff-dev-toolkit@<marketplace> に現れる marketplace 集合に属する
#     導入済みプラグイン全体の本体 update（各 scope と非 TTY 必須の -y 付き）を発行する。
#     別マーケットプレイスのプラグイン・claude.ai 同期（scope=synced / @synced）・
#     ビルトイン（@builtin）・不正 ID は更新しない
#   - jq 不在時は plain の plugin list 出力から ff-dev-toolkit と同じマーケットプレイスの
#     登録 ID をすべて拾い、`claude plugin update -y <ID>` を呼ぶ（別マーケットプレイス・
#     Synced from claude.ai / Built-in plugins セクション・@synced / @builtin は対象外）
#   - 同日 2 回目の実行は日付ゲートで間引かれ、claude を一切呼ばない
#     （ゲートは noclobber の atomic create — 並行セッションの二重実行も防ぐ）
#   - 日付が変われば再実行し、古いゲートファイルを掃除する
#   - ゲートを書けない環境では実行せず無出力で exit 0（毎セッション再試行しない）
#   - claude CLI が無い環境では何も書かず exit 0（fail-silent。起動を妨げない）
#   - FF_DEV_TOOLKIT_SKIP=auto-update（単体・カンマ一覧の両方）で無効化でき、鍵の打ち間違いでは止まらない
#     （撤去した旧名のケースは tests/l4-declarations が持つ）
#   - 途中の 1 件の plugin update が失敗しても残りの更新を続け、claude の失敗でも無出力で exit 0（fail-silent）
#   - hooks.json に async: true + timeout 付きで登録されている（SessionStart の
#     体感遅延を作らない — AC）
#
# bash 3.2 互換。ネットワークには触らない（claude は記録 stub）。
#
# 空振り検出: TARGET が不在なら冒頭で即 exit 1（赤）、plugin update を ff-dev-toolkit だけに絞る・別マーケットプレイスを含める・途中失敗で打ち切る・jq 経路の synced 除外を外す・plain 経路の Built-in plugins 除外を外す変異を与えるとそれぞれケース 1 / 2b / 7 / 7b が赤になる。
# run-all-required: no — jq 不在での skip を許容する（一時領域依存 suite の必須判断で名簿へ載せなかった側）

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
PLUGIN_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
TARGET="$PLUGIN_ROOT/hooks/auto-update-marketplace.sh"
HOOKS_JSON="$PLUGIN_ROOT/hooks/hooks.json"
# shellcheck source=../lib/crlf-jq-shim.sh
. "$SCRIPT_DIR/../lib/crlf-jq-shim.sh"

[[ -f "$TARGET" ]] || { echo "✗ hooks/auto-update-marketplace.sh がありません" >&2; exit 1; }
# L4 宣言（ADR-087）をホストから引き継がない: 素の FF_DEV_TOOLKIT_SKIP と、FF_DEV_TOOLKIT_SKIP_ で始まる
# 撤去した旧名（残っていると自動更新は止まる。`#2735`）を全部落とす（旧名のケースは tests/l4-declarations が持つ）
unset FF_DEV_TOOLKIT_SKIP
for _l4_v in "${!FF_DEV_TOOLKIT_SKIP_@}"; do unset "$_l4_v"; done
command -v jq >/dev/null 2>&1 || { echo "○ skip: jq が無いため auto-update-hook を検証できません（検査は1件も実行されていません）"; exit 0; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/auto-update-hook.XXXXXX")"
REACHED_END=0
cleanup() {
  local rc=$?
  rm -rf "$TMP"
  if [[ "$REACHED_END" -ne 1 && "$rc" -eq 0 ]]; then
    rc=1
  fi
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' HUP INT TERM

PASS=0
FAIL=0
ok()  { echo "  ✓ $1"; PASS=$((PASS + 1)); }
bad() { echo "  ✗ $1" >&2; FAIL=$((FAIL + 1)); }

STUB_BIN="$TMP/bin"
mkdir -p "$STUB_BIN"
CALLS="$TMP/claude-calls"
# `plugin list --json` は 2 つのマーケットプレイス（先頭に別プラグイン・scope 混在・重複・
# scope 欠落/改行混入・非オブジェクト要素）と別マーケットプレイス（前方一致・接尾辞一致・
# 無関係）および不正 ID（先頭 -・改行混入）を返す。
# plain の `plugin list` は実機形式・CRLF・ブラケット囲み・空白入り Path/Note 行・
# Synced セクション・ドット入り名を混ぜて返す。
cat > "$STUB_BIN/claude" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$CALLS"
if [ "\$1" = "plugin" ] && [ "\$2" = "list" ]; then
  if [ "\${3:-}" = "--json" ]; then
    if [ "\${STUB_BAD_JSON:-0}" = "1" ]; then
      printf '%s\n' "not-json"
    elif [ "\${STUB_SYNCED_ONLY:-0}" = "1" ]; then
      printf '%s\n' '[{"id":"ff-dev-toolkit@synced","scope":"synced","version":"unknown"},{"id":"org-only@synced","scope":"synced","version":"0.2.0"},{"id":"ff-dev-toolkit@builtin","scope":"user","version":"unknown"},{"id":"cc-plugin-agents-md@builtin","scope":"user","version":"unknown"}]'
    else
      printf '%s\n' '[null,{"id":"early-plugin@marketplace-a","scope":"user"},{"id":"ff-dev-toolkit@marketplace-a","scope":"user"},{"id":"other-plugin@marketplace-a","scope":"user"},{"id":"shared-plugin@marketplace-a","scope":"project"},{"id":"shared-plugin@marketplace-a","scope":"project"},{"id":"noscp-plugin@marketplace-a"},{"id":"badscp-plugin@marketplace-a","scope":"user\n--evil"},{"id":"ok\n--evil@marketplace-a","scope":"user"},{"id":"synced-scope@marketplace-a","scope":"synced"},{"id":"builtin-scope@marketplace-a","scope":"builtin"},{"id":"ff-dev-toolkit@marketplace-b","scope":"project"},{"id":"second-plugin@marketplace-b","scope":"local"},{"id":"third-party@marketplace-x","scope":"user"},{"id":"other-extra@marketplace-a-extra","scope":"user"},{"id":"my-ff-dev-toolkit@marketplace-y","scope":"user"},{"id":"sibling-y@marketplace-y","scope":"user"},{"id":"--evil@marketplace-a","scope":"user"},{"id":"ff-dev-toolkit@synced","scope":"synced","version":"unknown"},{"id":"org-only@synced","scope":"synced","version":"0.2.0"},{"id":"ff-dev-toolkit@builtin","scope":"user","version":"unknown"},{"id":"cc-plugin-agents-md@builtin","scope":"user","version":"unknown"}]'
    fi
  else
    if [ "\${STUB_SYNCED_ONLY:-0}" = "1" ]; then
      printf '%s\r\n' \
        "Installed plugins:" \
        "" \
        "Synced from claude.ai:" \
        "" \
        "  • ff-dev-toolkit@synced" \
        "  • org-only@synced" \
        "" \
        "Built-in plugins:" \
        "" \
        "  • ff-dev-toolkit@builtin" \
        "  • cc-plugin-agents-md@builtin"
    elif [ "\${STUB_PLAIN_BUILTIN_ONLY:-0}" = "1" ]; then
      printf '%s\r\n' \
        "Installed plugins:" \
        "" \
        "  • ff-dev-toolkit@marketplace-a" \
        "  • other-plugin@marketplace-a" \
        "  • stray-sync@synced" \
        "  • ff-dev-toolkit@synced" \
        "  • stray-builtin@builtin" \
        "  • ff-dev-toolkit@builtin" \
        "" \
        "Built-in plugins:" \
        "" \
        "  • ff-dev-toolkit@builtin" \
        "  • cc-plugin-agents-md@builtin" \
        "  • hidden-after-builtin@marketplace-a"
    else
      printf '%s\r\n' \
        "Installed plugins:" \
        "" \
        "  ❯ early-plugin@marketplace-a (v0.9.0)" \
        "  ❯ ff-dev-toolkit@marketplace-a (v0.1.0)" \
        "  ❯ other-plugin@marketplace-a (v1.0.0)" \
        "  ❯ other-plugin@marketplace-a (v1.0.0)" \
        "simple-plugin@marketplace-a (v0.2.0)" \
        "  ❯ [bracket@marketplace-a]:" \
        "  ❯ --evil@marketplace-a" \
        "  ❯ ff-dev-toolkit@my.org" \
        "  ❯ dot-sibling@my.org" \
        "  ❯ dot-miss@myXorg" \
        "  ❯ other-extra@marketplace-a-extra" \
        "  ❯ my-ff-dev-toolkit@marketplace-y" \
        "  ❯ sibling-y@marketplace-y" \
        "  ❯ third-party@marketplace-x (v2.0.0)" \
        "  ❯ third-party@marketplace-z (v2.0.0)" \
        '  ⚠ "ff-dev-toolkit@marketplace-x" could not be loaded' \
        "    Path: /opt/my dir/ ff-dev-toolkit@marketplace-x /plugin" \
        "    Note: mentions ff-dev-toolkit@marketplace-z" \
        "" \
        "Synced from claude.ai:" \
        "" \
        '  ⚠ "ff-dev-toolkit@synced" from claude.ai not loaded' \
        "  ❯ org-only@synced" \
        "" \
        "Built-in plugins:" \
        "" \
        "  • ff-dev-toolkit@builtin" \
        "  • cc-plugin-agents-md@builtin"
    fi
  fi
fi
if [ "\$1" = "plugin" ] && [ "\$2" = "update" ] && [ -n "\${STUB_FAIL_TARGET:-}" ]; then
  for _arg in "\$@"; do
    if [ "\$_arg" = "\$STUB_FAIL_TARGET" ]; then
      printf 'simulated update error for %s\n' "\$STUB_FAIL_TARGET" >&2
      exit 1
    fi
  done
fi
exit "\${FF_STUB_CLAUDE_RC:-0}"
EOF
chmod +x "$STUB_BIN/claude"

STAMP="$TMP/stamps/stamp"
mkdir -p "$TMP/stamps"

run_hook() { # 追加 env は呼び出し側で前置する
  set +e
  OUT="$(FF_DEV_TOOLKIT_AUTO_UPDATE_STAMP="$STAMP" PATH="$STUB_BIN:$PATH" bash "$TARGET" 2>&1)"
  RC=$?
  set -e
}

gate_count() { ls "$TMP/stamps" 2>/dev/null | wc -l | tr -d ' '; }
update_count() { awk '/^plugin update / { n++ } END { print n + 0 }' "$CALLS"; }
call_line_of() { awk -v pat="$1" '$0 == pat { print NR; exit }' "$CALLS"; }

echo "== auto-update-marketplace =="

# ---- 1. 初回実行: 同じマーケットプレイスの導入済みプラグイン全体を各 scope で更新（AC1/2/3） ----
# マーケットプレイス名を引数に取らないこと自体が契約（登録名の変動を吸収し、
# 配布物へ開発元の識別子を埋め込まない — 公開同期の禁止パターン）
: > "$CALLS"
rm -f "$TMP/stamps"/*
run_hook
line_self_a="$(call_line_of "plugin update -y --scope user ff-dev-toolkit@marketplace-a")"
line_early_a="$(call_line_of "plugin update -y --scope user early-plugin@marketplace-a")"
if [[ "$RC" -eq 0 && -z "$OUT" ]] \
  && grep -qx "plugin marketplace update" "$CALLS" \
  && grep -qx -- "plugin update -y --scope user ff-dev-toolkit@marketplace-a" "$CALLS" \
  && grep -qx -- "plugin update -y --scope user early-plugin@marketplace-a" "$CALLS" \
  && grep -qx -- "plugin update -y --scope user other-plugin@marketplace-a" "$CALLS" \
  && grep -qx -- "plugin update -y --scope project shared-plugin@marketplace-a" "$CALLS" \
  && grep -qx -- "plugin update -y --scope user noscp-plugin@marketplace-a" "$CALLS" \
  && grep -qx -- "plugin update -y --scope user badscp-plugin@marketplace-a" "$CALLS" \
  && grep -qx -- "plugin update -y --scope project ff-dev-toolkit@marketplace-b" "$CALLS" \
  && grep -qx -- "plugin update -y --scope local second-plugin@marketplace-b" "$CALLS" \
  && [[ -n "$line_self_a" && -n "$line_early_a" && "$line_self_a" -lt "$line_early_a" ]] \
  && [[ "$(update_count)" -eq 8 ]] \
  && ! grep -q "plugin update.*third-party@marketplace-x" "$CALLS" \
  && ! grep -q "plugin update.*other-extra@marketplace-a-extra" "$CALLS" \
  && ! grep -q "plugin update.*marketplace-y" "$CALLS" \
  && ! grep -q "plugin update.*--evil" "$CALLS" \
  && ! grep -q "plugin update.*@synced" "$CALLS" \
  && ! grep -q "plugin update.*@builtin" "$CALLS" \
  && ! grep -q "plugin update.*synced-scope@marketplace-a" "$CALLS" \
  && ! grep -q "plugin update.*builtin-scope@marketplace-a" "$CALLS"; then
  ok "初回実行: ff-dev-toolkit を優先しつつ同じマーケットプレイスの導入済みプラグイン全体を各 scope で重複なく更新し、別 marketplace・@synced/scope=synced・@builtin/scope=builtin・改行/不正 ID は除外（無出力 / exit 0）"
else
  bad "初回実行の発行内容が不正（rc=${RC} / updates=$(update_count) / self_line=${line_self_a:-none} / early_line=${line_early_a:-none} / calls: $(tr '\n' ';' < "$CALLS")）"
fi

# ---- 2. 同日 2 回目は日付ゲートで間引かれる ------------------------------------
: > "$CALLS"
run_hook
if [[ "$RC" -eq 0 && ! -s "$CALLS" ]]; then
  ok "同日 2 回目は日付ゲートで間引かれ claude を呼ばない（atomic create の take-or-skip）"
else
  bad "間引きが効いていない（rc=${RC} / calls: $(tr '\n' ';' < "$CALLS")）"
fi

# ---- 2b. @synced / @builtin のみの環境では plugin update を 1 件も呼ばない --------
: > "$CALLS"
rm -f "$TMP/stamps"/*
set +e
OUT="$(STUB_SYNCED_ONLY=1 FF_DEV_TOOLKIT_AUTO_UPDATE_STAMP="$STAMP" PATH="$STUB_BIN:$PATH" bash "$TARGET" 2>&1)"
RC=$?
set -e
if [[ "$RC" -eq 0 && -z "$OUT" ]] \
  && grep -qx "plugin marketplace update" "$CALLS" \
  && [[ "$(update_count)" -eq 0 ]]; then
  ok "@synced / @builtin のみの環境では jq・plain 経路とも plugin update を 1 件も呼ばず exit 0"
else
  bad "@synced / @builtin のみの環境で不要な update が発行された（rc=${RC} / out=${OUT} / updates=$(update_count) / calls: $(tr '\n' ';' < "$CALLS")）"
fi

# ---- 3. 日付が変われば再実行し、古いゲートを掃除する ---------------------------
rm -f "$TMP/stamps"/*
: > "${STAMP}.2000-01-01"
: > "$CALLS"
run_hook
TODAY="$(date +%Y-%m-%d)"
if [[ "$RC" -eq 0 && -s "$CALLS" && -e "${STAMP}.${TODAY}" && ! -e "${STAMP}.2000-01-01" ]]; then
  ok "日付が変われば再実行し、今日のゲートを作って古いゲートを掃除する"
else
  bad "日またぎの再実行 / ゲート更新が不正（rc=${RC} / gates: $(ls "$TMP/stamps" | tr '\n' ';')）"
fi

# ---- 4. ゲートを書けない環境では実行しない（毎セッション再試行しない） ---------
NOTADIR="$TMP/notadir"
: > "$NOTADIR"
: > "$CALLS"
set +e
OUT="$(FF_DEV_TOOLKIT_AUTO_UPDATE_STAMP="$NOTADIR/sub/stamp" PATH="$STUB_BIN:$PATH" bash "$TARGET" 2>&1)"
RC=$?
set -e
if [[ "$RC" -eq 0 && -z "$OUT" && ! -s "$CALLS" ]]; then
  ok "ゲートを書けない環境では無出力 + claude を呼ばず exit 0（間引き契約を保つ）"
else
  bad "書き込み不能時の挙動が不正（rc=${RC} / out=${OUT} / calls: $(tr '\n' ';' < "$CALLS")）"
fi

# ---- 5. claude 不在は fail-silent（ゲートも書かない） --------------------------
rm -f "$TMP/stamps"/*
set +e
OUT="$(FF_DEV_TOOLKIT_AUTO_UPDATE_STAMP="$STAMP" PATH="/usr/bin:/bin" bash "$TARGET" 2>&1)"
RC=$?
set -e
if [[ "$RC" -eq 0 && -z "$OUT" && "$(gate_count)" == "0" ]]; then
  ok "claude CLI 不在なら何も書かず無出力で exit 0（起動を妨げない）"
else
  bad "claude 不在時の挙動が不正（rc=${RC} / out=${OUT} / gates=$(gate_count)）"
fi

# ---- 6. オプトアウト（AC5） -----------------------------------------------------
: > "$CALLS"
rm -f "$TMP/stamps"/*
set +e
OUT="$(FF_DEV_TOOLKIT_SKIP=auto-update FF_DEV_TOOLKIT_AUTO_UPDATE_STAMP="$STAMP" PATH="$STUB_BIN:$PATH" bash "$TARGET" 2>&1)"
RC=$?
set -e
if [[ "$RC" -eq 0 && -z "$OUT" && ! -s "$CALLS" && "$(gate_count)" == "0" ]]; then
  ok "FF_DEV_TOOLKIT_SKIP=auto-update（単体指定）で plugin update を 1 件も呼ばない"
else
  bad "単体オプトアウトが効かない（rc=${RC} / out=${OUT} / calls: $(tr '\n' ';' < "$CALLS")）"
fi
: > "$CALLS"
rm -f "$TMP/stamps"/*
set +e
OUT="$(FF_DEV_TOOLKIT_SKIP=update-check,auto-update FF_DEV_TOOLKIT_AUTO_UPDATE_STAMP="$STAMP" PATH="$STUB_BIN:$PATH" bash "$TARGET" 2>&1)"
RC=$?
set -e
if [[ "$RC" -eq 0 && -z "$OUT" && ! -s "$CALLS" && "$(gate_count)" == "0" ]]; then
  ok "FF_DEV_TOOLKIT_SKIP=update-check,auto-update（鍵 auto-update）で何もしない"
else
  bad "オプトアウトが効かない（rc=${RC} / out=${OUT}）"
fi
# 鍵の打ち間違い（auto-updates）は止めない（宣言の外は効いたまま）
: > "$CALLS"
rm -f "$TMP/stamps"/*
set +e
OUT="$(FF_DEV_TOOLKIT_SKIP=auto-updates FF_DEV_TOOLKIT_AUTO_UPDATE_STAMP="$STAMP" PATH="$STUB_BIN:$PATH" bash "$TARGET" 2>&1)"
RC=$?
set -e
if [[ "$RC" -eq 0 && -s "$CALLS" ]]; then
  ok "FF_DEV_TOOLKIT_SKIP=auto-updates（打ち間違い）では止めず、更新を呼ぶ"
else
  bad "打ち間違いの鍵で止まった（rc=${RC} / calls=$(cat "$CALLS" 2>/dev/null)）"
fi

# ---- 7. 途中失敗でも継続・オフライン耐性（AC6） ----------------------------------
: > "$CALLS"
rm -f "$TMP/stamps"/*
set +e
OUT="$(STUB_FAIL_TARGET="ff-dev-toolkit@marketplace-a" FF_DEV_TOOLKIT_AUTO_UPDATE_STAMP="$STAMP" PATH="$STUB_BIN:$PATH" bash "$TARGET" 2>&1)"
RC=$?
set -e
if [[ "$RC" -eq 0 && -z "$OUT" ]] \
  && grep -qx -- "plugin update -y --scope user ff-dev-toolkit@marketplace-a" "$CALLS" \
  && grep -qx -- "plugin update -y --scope user other-plugin@marketplace-a" "$CALLS" \
  && grep -qx -- "plugin update -y --scope local second-plugin@marketplace-b" "$CALLS" \
  && [[ "$(update_count)" -eq 8 ]]; then
  ok "途中の 1 件の plugin update が失敗しても残りのプラグインの更新を続け、stderr も抑止して exit 0（jq 経路）"
else
  bad "途中失敗時の継続更新が不正（rc=${RC} / out=${OUT} / updates=$(update_count) / calls: $(tr '\n' ';' < "$CALLS")）"
fi
rm -f "$TMP/stamps"/*
set +e
OUT="$(FF_STUB_CLAUDE_RC=1 FF_DEV_TOOLKIT_AUTO_UPDATE_STAMP="$STAMP" PATH="$STUB_BIN:$PATH" bash "$TARGET" 2>&1)"
RC=$?
set -e
if [[ "$RC" -eq 0 && -z "$OUT" ]]; then
  ok "claude の失敗（オフライン等）でも無出力で exit 0"
else
  bad "claude 失敗時の挙動が不正（rc=${RC} / out=${OUT}）"
fi

# ---- 7b. jq 不在時 / JSON 解決不能時の plain フォールバック（AC4 + AC6） ----------
# jq だけを確実に除いた隔離 PATH を組み立て、plain の `claude plugin list` 出力から
# ff-dev-toolkit と同じマーケットプレイスの ID だけをすべて拾うことを実測する。
NO_JQ_BIN="$TMP/no-jq-bin"
mkdir -p "$NO_JQ_BIN"
ln -s "$STUB_BIN/claude" "$NO_JQ_BIN/claude"
for _cmd in bash awk date dirname mkdir rm; do
  _resolved="$(command -v "$_cmd" 2>/dev/null || true)"
  if [[ -n "$_resolved" ]]; then
    ln -s "$_resolved" "$NO_JQ_BIN/$_cmd"
  fi
done
if PATH="$NO_JQ_BIN" command -v jq >/dev/null 2>&1; then
  bad "NO_JQ_BIN 隔離 PATH に jq が混入した"
else
  : > "$CALLS"
  rm -f "$TMP/stamps"/*
  set +e
  OUT="$(FF_DEV_TOOLKIT_AUTO_UPDATE_STAMP="$STAMP" PATH="$NO_JQ_BIN" bash "$TARGET" 2>&1)"
  RC=$?
  set -e
  line_plain_self="$(call_line_of "plugin update -y ff-dev-toolkit@marketplace-a")"
  line_plain_early="$(call_line_of "plugin update -y early-plugin@marketplace-a")"
  if [[ "$RC" -eq 0 && -z "$OUT" ]] \
    && grep -qx "plugin marketplace update" "$CALLS" \
    && grep -qx -- "plugin update -y ff-dev-toolkit@marketplace-a" "$CALLS" \
    && grep -qx -- "plugin update -y early-plugin@marketplace-a" "$CALLS" \
    && grep -qx -- "plugin update -y other-plugin@marketplace-a" "$CALLS" \
    && grep -qx -- "plugin update -y simple-plugin@marketplace-a" "$CALLS" \
    && grep -qx -- "plugin update -y bracket@marketplace-a" "$CALLS" \
    && grep -qx -- "plugin update -y ff-dev-toolkit@my.org" "$CALLS" \
    && grep -qx -- "plugin update -y dot-sibling@my.org" "$CALLS" \
    && [[ -n "$line_plain_self" && -n "$line_plain_early" && "$line_plain_self" -lt "$line_plain_early" ]] \
    && [[ "$(update_count)" -eq 7 ]] \
    && ! grep -q "plugin update.*third-party@marketplace-x" "$CALLS" \
    && ! grep -q "plugin update.*third-party@marketplace-z" "$CALLS" \
    && ! grep -q "plugin update.*dot-miss@myXorg" "$CALLS" \
    && ! grep -q "plugin update.*marketplace-a-extra" "$CALLS" \
    && ! grep -q "plugin update.*marketplace-y" "$CALLS" \
    && ! grep -q "plugin update.*--evil" "$CALLS" \
    && ! grep -q "plugin update.*@synced" "$CALLS" \
    && ! grep -q "plugin update.*@builtin" "$CALLS"; then
    ok "jq 不在時: plain の plugin list 出力から ff-dev-toolkit 優先で同じマーケットプレイスの全 ID を重複なく拾い、別マーケットプレイス・メタデータ行・Synced/Built-in・不正 ID は除外する"
  else
    bad "jq 不在時の plain フォールバックが不正（rc=${RC} / out=${OUT} / updates=$(update_count) / self_line=${line_plain_self:-none} / early_line=${line_plain_early:-none} / calls: $(tr '\n' ';' < "$CALLS")）"
  fi

  : > "$CALLS"
  rm -f "$TMP/stamps"/*
  set +e
  OUT="$(STUB_PLAIN_BUILTIN_ONLY=1 FF_DEV_TOOLKIT_AUTO_UPDATE_STAMP="$STAMP" PATH="$NO_JQ_BIN" bash "$TARGET" 2>&1)"
  RC=$?
  set -e
  if [[ "$RC" -eq 0 && -z "$OUT" ]] \
    && grep -qx -- "plugin update -y ff-dev-toolkit@marketplace-a" "$CALLS" \
    && grep -qx -- "plugin update -y other-plugin@marketplace-a" "$CALLS" \
    && [[ "$(update_count)" -eq 2 ]] \
    && ! grep -q "plugin update.*@synced" "$CALLS" \
    && ! grep -q "plugin update.*@builtin" "$CALLS" \
    && ! grep -q "plugin update.*hidden-after-builtin" "$CALLS"; then
    ok "jq 不在時: Synced セクションが無い Built-in plugins 併存出力でも @synced・@builtin・Built-in 以降の行を除外する"
  else
    bad "jq 不在時の Built-in 除外が不正（rc=${RC} / out=${OUT} / updates=$(update_count) / calls: $(tr '\n' ';' < "$CALLS")）"
  fi

  : > "$CALLS"
  rm -f "$TMP/stamps"/*
  set +e
  OUT="$(STUB_SYNCED_ONLY=1 FF_DEV_TOOLKIT_AUTO_UPDATE_STAMP="$STAMP" PATH="$NO_JQ_BIN" bash "$TARGET" 2>&1)"
  RC=$?
  set -e
  if [[ "$RC" -eq 0 && -z "$OUT" ]] \
    && grep -qx "plugin marketplace update" "$CALLS" \
    && [[ "$(update_count)" -eq 0 ]]; then
    ok "jq 不在時: @synced / @builtin のみの環境では plugin update を 1 件も呼ばず exit 0"
  else
    bad "jq 不在時の @synced / @builtin のみ環境で不要な update が発行された（rc=${RC} / out=${OUT} / updates=$(update_count) / calls: $(tr '\n' ';' < "$CALLS")）"
  fi

  : > "$CALLS"
  rm -f "$TMP/stamps"/*
  set +e
  OUT="$(STUB_FAIL_TARGET="ff-dev-toolkit@marketplace-a" FF_DEV_TOOLKIT_AUTO_UPDATE_STAMP="$STAMP" PATH="$NO_JQ_BIN" bash "$TARGET" 2>&1)"
  RC=$?
  set -e
  if [[ "$RC" -eq 0 && -z "$OUT" ]] \
    && grep -qx -- "plugin update -y ff-dev-toolkit@marketplace-a" "$CALLS" \
    && grep -qx -- "plugin update -y early-plugin@marketplace-a" "$CALLS" \
    && grep -qx -- "plugin update -y other-plugin@marketplace-a" "$CALLS" \
    && grep -qx -- "plugin update -y dot-sibling@my.org" "$CALLS" \
    && [[ "$(update_count)" -eq 7 ]]; then
    ok "jq 不在時: 途中の 1 件の plugin update が失敗しても残りのプラグインの更新を続け、stderr も抑止して exit 0"
  else
    bad "jq 不在時の途中失敗継続が不正（rc=${RC} / out=${OUT} / updates=$(update_count) / calls: $(tr '\n' ';' < "$CALLS")）"
  fi
fi

# jq あり + JSON 解決不能（非 JSON 出力）でも plain へフォールバックする
: > "$CALLS"
rm -f "$TMP/stamps"/*
set +e
OUT="$(STUB_BAD_JSON=1 FF_DEV_TOOLKIT_AUTO_UPDATE_STAMP="$STAMP" PATH="$STUB_BIN:$PATH" bash "$TARGET" 2>&1)"
RC=$?
set -e
if [[ "$RC" -eq 0 && -z "$OUT" ]] \
  && grep -qx -- "plugin update -y ff-dev-toolkit@marketplace-a" "$CALLS" \
  && grep -qx -- "plugin update -y other-plugin@marketplace-a" "$CALLS" \
  && grep -qx -- "plugin update -y simple-plugin@marketplace-a" "$CALLS" \
  && grep -qx -- "plugin update -y dot-sibling@my.org" "$CALLS" \
  && [[ "$(update_count)" -eq 7 ]] \
  && ! grep -q "plugin update.*third-party@marketplace-x" "$CALLS"; then
  ok "jq あり・JSON 解決不能時でも plain フォールバックへ落ちて同じマーケットプレイスの全 ID を更新する"
else
  bad "JSON 解決不能時の plain フォールバックが不正（rc=${RC} / out=${OUT} / updates=$(update_count) / calls: $(tr '\n' ';' < "$CALLS")）"
fi

# ---- 8. hooks.json の登録（async + timeout） -----------------------------------
HOOK_ENTRY="$(jq -r '.hooks.SessionStart[0].hooks[] | select(.command | contains("auto-update-marketplace.sh"))' "$HOOKS_JSON" 2>/dev/null)"
if [[ -n "$HOOK_ENTRY" ]] \
  && [[ "$(printf '%s' "$HOOK_ENTRY" | jq -r '.async')" == "true" ]] \
  && [[ "$(printf '%s' "$HOOK_ENTRY" | jq -r '.timeout')" =~ ^[0-9]+$ ]] \
  && grep -Fq '${CLAUDE_PLUGIN_ROOT}/hooks/auto-update-marketplace.sh' <<<"$(jq -r '.command' <<<"$HOOK_ENTRY")"; then
  ok "hooks.json: SessionStart に async: true + timeout 付きで CLAUDE_PLUGIN_ROOT 経由登録されている"
else
  bad "hooks.json: auto-update-marketplace.sh の登録が不正（async/timeout/経路）"
fi
if [[ -x "$TARGET" ]]; then
  ok "auto-update-marketplace.sh: 実行権限がある"
else
  bad "auto-update-marketplace.sh: 実行権限が無い"
fi

echo
# ---- Windows の jq.exe（改行を \r\n で出す）でも scope を正しく渡す（Issue `#2017`）----
# hook は「ID scope」の行を jq の複数行出力から 1 行ずつ読む。修正前は最後の行以外の scope が
# `user\r` になり、`--scope "user\r"` を渡していた（どのインストールでも更新が失敗する）。
CRLF_BIN="$TMP/crlf-jq-bin"
crlf_rc=0
ff_crlf_jq_shim "$CRLF_BIN" "$(command -v jq)" || crlf_rc=$?
if [[ "$crlf_rc" -eq 2 ]]; then
  echo "  ○ skip: perl が無いため CRLF の jq を再現できません（この 1 検査は未実行）"
elif [[ "$crlf_rc" -ne 0 ]]; then
  bad "CRLF の jq シムを作れませんでした（rc=${crlf_rc}）"
else
  : > "$CALLS"
  rm -f "$TMP/stamps"/*
  SAVED_PATH="$PATH"
  PATH="$CRLF_BIN:$PATH"
  run_hook
  PATH="$SAVED_PATH"
  if [[ "$RC" -eq 0 ]] \
    && grep -qx -- "plugin update -y --scope user ff-dev-toolkit@marketplace-a" "$CALLS" \
    && grep -qx -- "plugin update -y --scope user early-plugin@marketplace-a" "$CALLS" \
    && grep -qx -- "plugin update -y --scope user other-plugin@marketplace-a" "$CALLS" \
    && grep -qx -- "plugin update -y --scope project shared-plugin@marketplace-a" "$CALLS" \
    && grep -qx -- "plugin update -y --scope user noscp-plugin@marketplace-a" "$CALLS" \
    && grep -qx -- "plugin update -y --scope user badscp-plugin@marketplace-a" "$CALLS" \
    && grep -qx -- "plugin update -y --scope project ff-dev-toolkit@marketplace-b" "$CALLS" \
    && grep -qx -- "plugin update -y --scope local second-plugin@marketplace-b" "$CALLS" \
    && [[ "$(update_count)" -eq 8 ]] \
    && ! grep -q "plugin update.*third-party@marketplace-x" "$CALLS"; then
    ok "CRLF の jq でも、同じマーケットプレイスの全 ID に正しい scope で本体 update を発行し、別マーケットプレイスは除外する"
  else
    bad "CRLF の jq で scope が崩れた（rc=${RC} / updates=$(update_count) / calls: $(tr '\n' ';' < "$CALLS")）"
  fi
fi

if [[ "$FAIL" -gt 0 ]]; then
  echo "✗ auto-update-hook verify: ${FAIL} 件失敗 / ${PASS} 件成功" >&2
  REACHED_END=1
  exit 1
fi
echo "✓ auto-update-hook verify: 全 ${PASS} 件 pass"
REACHED_END=1
exit 0
