#!/bin/bash
# PreToolUse hook (matcher: ^mcp__.+__(push_files|create_or_update_file|delete_file|merge_pull_request|enable_pr_auto_merge|update_pull_request_branch)$):
# GitHub MCP のうち、次のツールの呼び出しを拒否する。誤操作を防ぐガードであり、セキュリティ境界ではない。
#   1. ファイルの書き込み(Contents API などでブランチへ直接コミットする)で、main、develop、claude/active-work に書くもの。
#      main / develop への直接 push を禁じる pre-push-guard.sh と同じ規則を、git を通らない書き込みにも当てる。
#   2. PR のマージ、auto-merge の有効化、PR のブランチの更新。引数によらない。pre-push-guard.sh が gh について
#      拒否する操作と同じである。consumer の settings.json の permissions.deny と二重に拒否する。
#
# サーバーの名前: 組み込みの GitHub は mcp__github__<tool>、プラグインのサーバーは mcp__plugin_<plugin>_<server>__<tool>、
# コネクターは mcp__claude_ai_<server>__<tool> になるため、ツール名の末尾で判定する。push_files、create_or_update_file、
# delete_file はほかのサーバーにもありうる名前なので、github のほかのサーバーでは、tool_input に GitHub の API に要る
# owner と repo があるときだけ判定する。
#
# 入力: stdin の JSON。ブランチは tool_input.branch。値の前の refs/heads/ と heads/ を除いて比べる。
# branch がない、または空のときも拒否する(GitHub の Contents API はデフォルトブランチ main に書き込むため)。
# 拒否: exit 0 と {"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny",...}} の JSON。
# fail-open: jq がない、または入力が空か JSON として読めないときは許可する(exit 0、出力なし)。
# 対象外のツール名のときは何もしない(settings.json の matcher の誤りに備える)。
set -uo pipefail

if ! command -v jq >/dev/null 2>&1; then
  echo "mcp-branch-guard: jq が見つからないため判定をスキップします(fail-open)" >&2
  exit 0
fi

INPUT=$(cat 2>/dev/null || true)
[ -n "$INPUT" ] || exit 0
LINE=$(printf '%s' "$INPUT" | jq -r '
  (.tool_input | if type == "object" then . else {} end) as $i
  | "\(.tool_name // "")\t\(if $i.owner and $i.repo then 1 else 0 end)\t\($i.branch // "")"' 2>/dev/null) || exit 0
# Windows の jq.exe は改行を CRLF で出力するため、CR を取り除く。
LINE=${LINE//$'\r'/}
TOOL=${LINE%%$'\t'*}
LINE=${LINE#*$'\t'}
HAS_REPO=${LINE%%$'\t'*}
BRANCH=${LINE#*$'\t'}

deny() {
  jq -n --arg r "$1" '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}'
  exit 0
}

case "$TOOL" in
  mcp__*__merge_pull_request|mcp__*__enable_pr_auto_merge)
    deny "GitHub MCP の $TOOL による PR のマージと auto-merge の有効化は禁止です。PR のマージは plugin_sha から一時ディレクトリに写した repo-workflow の merge-pr.sh だけで行います(.claude/rules/repository-workflow.md 3.1)。" ;;
  mcp__*__update_pull_request_branch)
    deny "GitHub MCP の $TOOL による PR のブランチの更新は行いません。develop への追随は作業ブランチで git merge refs/remotes/origin/develop を実行して push します(.claude/rules/repository-workflow.md 3.1 の手順 3)。" ;;
  mcp__github__push_files|mcp__github__create_or_update_file|mcp__github__delete_file) ;;
  mcp__*__push_files|mcp__*__create_or_update_file|mcp__*__delete_file) [ "$HAS_REPO" = 1 ] || exit 0 ;;
  *) exit 0 ;;
esac

REF=${BRANCH#refs/heads/}
REF=${REF#heads/}
case "$REF" in
  ""|main|develop|claude/active-work) ;;
  *) exit 0 ;;
esac

deny "GitHub MCP の $TOOL による ${REF:-デフォルトブランチ(branch の指定なし)} への書き込みは禁止です。main / develop への直接のコミットは行いません。claude/active-work はロックであり repo-workflow の pickup.sh(plugin_sha から一時ディレクトリに写したもの)だけで操作します。作業ブランチ(claude/<issue-number>-<slug>)に書き込み、develop 宛の PR を作成してください。"
