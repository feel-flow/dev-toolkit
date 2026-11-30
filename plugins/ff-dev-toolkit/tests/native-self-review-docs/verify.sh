#!/usr/bin/env bash
# 空振り検出: nativeセルフレビュー文書契約は3経路・4host mapping・固定prompt・完了条件・OS/CLI/機械ガードの境界・3入口参照に加え、self-review.mdのネイティブ対応ホスト表（外側パイプ省略行含む）から動的抽出したホスト一覧とmulti-review/SKILL.md（frontmatter descriptionのYAMLスカラー・コメント除去・極性/1本追加、手順0のフェンス外本文・HTMLコメント除去・否定語拒否・省略条件付き追加クロスレビュー1本誘導）および配布文書4箇所の列挙整合を照合。99変異（各ホスト欠落名指し・5番目未知ホスト追加/外側パイプ省略・YAMLコメント隠し・HTMLコメント隠し・除外否定語・コードフェンス包囲・未閉フェンス・節外移動・1本→2本改変・空表/区切り欠落/重複/frontmatter欠落・本文水平線誤認/見出し欠落・既存52変異）と不在/不可読/空/非fileの4入力を全て赤で拒否し、正対照3件（空行後パイプ含み散文・YAML >- スカラー・Markdownソフト改行折り返し）が緑維持（2026-11-27実測、Issue `#2988`）。実ホストの完走は別途PRで実測する。
# run-all-depends: skills/multi-review/SKILL.md docs-template/05-operations/deployment/self-review.md
# run-all-depends: docs-template/05-operations/deployment/git-workflow.md docs-template/05-operations/deployment/multi-cli-review-orchestration.md
# run-all-not-depends: scripts/review-route.sh 文書に要求する文言の中の名前
# run-all-required: yes — ネイティブセルフレビューの文書契約と列挙整合を検査する

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd -P)"
PLUGIN_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
NATIVE_CONTRACT="$SCRIPT_DIR/native-self-review-contract.py"
ORCHESTRATION="$PLUGIN_ROOT/docs-template/05-operations/deployment/multi-cli-review-orchestration.md"

if [[ -L "$NATIVE_CONTRACT" || ! -f "$NATIVE_CONTRACT" || ! -r "$NATIVE_CONTRACT" || ! -s "$NATIVE_CONTRACT" ]]; then
  echo '✗ native self-review contract missing/unreadable/empty' >&2
  exit 1
fi
if ! command -v python3 >/dev/null 2>&1; then
  echo '✗ python3 is required for native self-review contract' >&2
  exit 1
fi
python3 "$NATIVE_CONTRACT" --plugin-root "$PLUGIN_ROOT" --self-test

for required in '<task-notification>' '--extract-subagent-response' '--allow-html-entities'; do
  if ! grep -qF -- "$required" "$ORCHESTRATION"; then
    printf '✗ native self-review docs: orchestration guidance missing %s\n' "$required" >&2
    exit 1
  fi
done
echo '✓ native self-review docs: orchestration guidance and flags present'
