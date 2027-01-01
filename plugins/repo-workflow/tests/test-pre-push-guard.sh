#!/bin/bash
# pre-push-guard.sh のテスト。deny は JSON の permissionDecision で判定する。
# すべてのケースで exit 0 を確認し、allow は stdout が空であることも確認する。
# 1 ケースの失敗で中断せず、最後に集計する。
set -uo pipefail

GUARD="$(cd "$(dirname "$0")/.." && pwd)/scripts/pre-push-guard.sh"
BASH_BIN="$(command -v bash)"
PASS=0
FAIL=0

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

mkrepo() {
  local dir="$1" branch="$2"
  git init -q "$dir" >/dev/null 2>&1
  git -C "$dir" checkout -q -b "$branch" >/dev/null 2>&1
  git -C "$dir" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false \
    commit --allow-empty -q -m init >/dev/null 2>&1
}
REPO_DEV="$TMP/dev";   mkrepo "$REPO_DEV" develop
REPO_MAIN="$TMP/main"; mkrepo "$REPO_MAIN" main
REPO_FEAT="$TMP/feat"; mkrepo "$REPO_FEAT" claude/x
REPO_LOCK="$TMP/lock"; mkrepo "$REPO_LOCK" claude/active-work
REPO_W45="$TMP/w45";   mkrepo "$REPO_W45" claude/45-x

record() {
  local ok="$1" label="$2"
  if [ "$ok" = 1 ]; then
    PASS=$((PASS + 1)); echo "PASS $label"
  else
    FAIL=$((FAIL + 1)); echo "FAIL $label"
  fi
}

# judge expect rc out label
judge() {
  local expect="$1" rc="$2" out="$3" label="$4" actual
  if printf '%s' "$out" | jq -e '.hookSpecificOutput.permissionDecision == "deny" and .hookSpecificOutput.hookEventName == "PreToolUse"' >/dev/null 2>&1; then
    actual=deny
  else
    actual=allow
  fi
  if [ "$rc" != 0 ]; then
    record 0 "[exit $rc, expected 0] $label"
  elif [ "$actual" != "$expect" ]; then
    record 0 "[expected $expect, got $actual] $label"
  elif [ "$expect" = allow ] && [ -n "$out" ]; then
    record 0 "[allow with non-empty stdout] $label"
  else
    record 1 "[$expect] $label"
  fi
}

# run_case expect cmd [cwd] [run-from-dir]
run_case() {
  local expect="$1" cmd="$2" cwd="${3:-}" from="${4:-.}" out rc
  if [ -n "$cwd" ]; then
    out=$(MSYS2_ARG_CONV_EXCL="*" jq -n --arg c "$cmd" --arg d "$cwd" '{tool_name:"Bash",cwd:$d,tool_input:{command:$c}}' | (cd "$from" && "$BASH_BIN" "$GUARD"))
  else
    out=$(MSYS2_ARG_CONV_EXCL="*" jq -n --arg c "$cmd" '{tool_name:"Bash",tool_input:{command:$c}}' | (cd "$from" && "$BASH_BIN" "$GUARD"))
  fi
  rc=$?
  judge "$expect" "$rc" "$out" "$cmd${cwd:+  (cwd=$cwd)}"
}

# run_raw expect raw-input label [PATH]
run_raw() {
  local expect="$1" raw="$2" label="$3" path="${4:-$PATH}" out rc
  # jq が無いとき、ガードは標準入力を読まずに終わる。パイプで渡すと、printf が SIGPIPE で終わって pipefail により
  # 終了コードが 141 になることがあるため、プロセス置換で渡す(終了コードはガードのものだけになる)。
  out=$(env PATH="$path" "$BASH_BIN" "$GUARD" 2>/dev/null < <(printf '%s' "$raw"))
  rc=$?
  judge "$expect" "$rc" "$out" "$label"
}

# run_reason expect-reason cmd [cwd]
# 標準出力の JSON 全体が、理由を expect-reason とする拒否の JSON に一致することを確認する。
run_reason() {
  local want="$1" cmd="$2" cwd="${3:-$REPO_FEAT}" out rc
  out=$(MSYS2_ARG_CONV_EXCL="*" jq -n --arg c "$cmd" --arg d "$cwd" '{tool_name:"Bash",cwd:$d,tool_input:{command:$c}}' | "$BASH_BIN" "$GUARD")
  rc=$?
  if [ "$rc" != 0 ]; then
    record 0 "[exit $rc, expected 0] $cmd"
  elif printf '%s' "$out" | MSYS2_ARG_CONV_EXCL="*" jq -e --arg r "$want" \
    '. == {hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}' >/dev/null 2>&1; then
    record 1 "[reason] $cmd"
  else
    record 0 "[unexpected reason: $out] $cmd"
  fi
}

# --- 既存ケース ---
run_case deny  'git push origin main'
run_case deny  'git push origin develop'
run_case deny  'git push origin HEAD:develop'
run_case deny  'git push origin HEAD:main'
run_case deny  'git push origin x:refs/heads/main'
run_case deny  'git push origin refs/heads/develop'
run_case deny  'git push origin --delete main'
run_case deny  'git push origin :develop'
run_case deny  'git push --force origin claude/1-x'
run_case deny  'git push -f origin claude/1-x'
run_case deny  'git push --force-with-lease origin claude/1-x'
run_case deny  'git push --force-if-includes origin claude/1-x'
run_case deny  'git push origin +claude/1-x'
run_case deny  'git status && git push origin main'
run_case deny  'git fetch; git push origin develop'
run_case deny  'echo a | git push origin main'
run_case deny  'jj git push -b main'
run_case deny  'jj git push --bookmark develop'
run_case deny  'jj git push --all'
run_case deny  'jj git push --allow-new -b main'
run_case deny  'git push -f origin claude/active-work'
run_case allow 'git push -u origin claude/1-x'
run_case allow 'git push origin claude/1-x'
run_case deny  'git push origin abc123:refs/heads/claude/active-work'
run_case deny  'git push origin HEAD:claude/active-work'
run_case deny  'git push origin abc:heads/claude/active-work'
run_case deny  'git push origin {HEAD:claude/active-work,x}'
run_case deny  'jj git push -b claude/active-work'
run_case deny  'jj git push --bookmark=claude/active-work'
run_case allow 'bash .claude/routines/pickup.sh acquire --issue 1 --slug x --session https://example.invalid/s --writers a'
run_case allow 'bash /tmp/pickup.sh release R-1 abc123'
run_case allow 'jj git push -b claude/1-x'
run_case allow 'git status'
run_case allow 'ls -la && echo done'

# --- 1. --all / --mirror / --prune ---
run_case deny  'git push --all'
run_case deny  'git push --all origin'
run_case deny  'git push origin --all'
run_case deny  'git -C . push --all'
run_case deny  'git push --mirror'
run_case deny  'git push --mirror origin'
run_case deny  'git push --branches'
run_case deny  'git push --branches origin'
run_case deny  'git push origin --branches'
run_case deny  'git push --branch origin'
run_case deny  'git push --prune origin '\''refs/heads/claude/*:refs/heads/claude/*'\'''

# --- 2. 先頭コマンド判定 ---
run_case allow 'git commit -m "fix git push origin main docs"'
run_case allow 'git stash push -m main'
run_case allow 'git stash push main'
run_case allow 'git log --grep push origin main'
run_case allow 'echo git push origin main'
run_case allow 'gh pr create --body "run git push origin main"'
run_case allow 'echo "a; git push origin main"'
run_case deny  'bash -c "git push origin main"'
run_case deny  "sh -c 'git push origin develop'"
run_case deny  "sh -lc 'git push --force origin x'"
run_case deny  "bash -c 'git status && git push --all'"
run_case deny  'eval "git push origin main"'
run_case allow 'bash -c "echo hi"'
run_case allow "bash -c 'git push origin claude/1-x'"
run_case deny  'FOO=bar git push origin main'
run_case deny  'env FOO=1 git push origin main'
run_case deny  'env -i git push origin main'
run_case deny  'sudo git push origin main'
run_case deny  'sudo -u root git push origin main'
run_case deny  'command git push origin main'
run_case deny  'exec git push origin main'
run_case deny  'time git push origin main'
run_case deny  'git -C /tmp push origin main'
run_case deny  'git -c core.x=1 push origin main'
run_case deny  'git --git-dir=.git push origin main'
run_case deny  'git --git-dir .git push origin main'
run_case deny  'git --work-tree=. push origin main'
run_case deny  'git --work-tree . push origin main'
run_case deny  'git --no-pager push origin main'
run_case deny  'git -P push origin main'
run_case deny  'git --namespace=x push origin main'
run_case allow 'git -C /tmp status'
run_case allow 'git -c core.x=1 push origin claude/1-x'

# --- 6. basename ---
run_case deny  '/usr/bin/git push origin main'
run_case deny  '/usr/bin/git push --force origin claude/1-x'
run_case allow '/usr/bin/git push origin claude/1-x'

# --- 3. refspec なし / HEAD / @ は現在ブランチを解決 ---
run_case deny  'git push'                  "$REPO_DEV"
run_case deny  'git push origin'           "$REPO_DEV"
run_case deny  'git push origin HEAD'      "$REPO_DEV"
run_case deny  'git push origin @'         "$REPO_DEV"
run_case deny  'git push HEAD'             "$REPO_DEV"
run_case deny  'git push -u origin HEAD'   "$REPO_DEV"
run_case deny  'git push'                  "$REPO_MAIN"
run_case deny  'git push origin HEAD'      "$REPO_MAIN"
run_case deny  "git -C $REPO_DEV push"     "$REPO_FEAT"
run_case deny  'git push'                  ""  "$REPO_DEV"
run_case deny  'git push'                  "$REPO_LOCK"
run_case deny  'git push origin HEAD'      "$REPO_LOCK"
run_case deny  'git push -u origin HEAD'   "$REPO_LOCK"
run_case deny  'git push origin @'         "$REPO_LOCK"
run_case allow 'git push -u origin HEAD'   "$REPO_W45"
run_case allow 'git push origin HEAD'      "$REPO_W45"
run_case deny  'git push origin "refs/heads/claude/*:refs/heads/claude/*"'
run_case deny  'git push origin HEAD:refs/heads/claude/*'
run_case deny  'git push origin HEAD:refs/heads/*'
run_case deny  'git push origin "*:*"'
run_case deny  'git push origin claude/*'
run_case allow 'git push origin HEAD:refs/heads/claude/45-*'
run_case deny  'jj git push --named claude/active-work=@'
run_case deny  'jj git push --named=claude/active-work=@'
run_case allow 'jj git push --named claude/45-x=@'
run_case deny  'jj git push -r claude/active-work'
run_case deny  'jj git push -rclaude/active-work'
run_case deny  'jj git push -bclaude/active-work'
run_case deny  'jj git push --revisions="claude/active-work..@"'
run_case allow 'git push'                  "$REPO_FEAT"
run_case allow 'git push origin'           "$REPO_FEAT"
run_case allow 'git push origin HEAD'      "$REPO_FEAT"
run_case allow 'git push origin @'         "$REPO_FEAT"
run_case allow "git -C $REPO_FEAT push"    "$REPO_DEV"
run_case allow 'git push origin HEAD >/dev/null 2>&1' "$REPO_FEAT"
run_case deny  'git push'                  "$TMP/does-not-exist"
run_case deny  'git push'                  "$TMP"
run_case allow 'git push origin claude/1-x' "$REPO_DEV"
run_case deny  'git push origin HEAD >/dev/null' "$REPO_DEV"

# --- 4. fail-open ---
NOJQ_BIN="$TMP/nojq-bin"
mkdir -p "$NOJQ_BIN"
ln -s "$BASH_BIN" "$NOJQ_BIN/bash"
run_raw allow '{"tool_name":"Bash","tool_input":{"command":"git push origin main"}}' \
  'jq missing (PATH without jq): fail-open' "$NOJQ_BIN"
run_raw allow 'this is not json' 'non-JSON input'
run_raw allow '' 'empty input'
run_raw allow '{"tool_name":"Bash"}' 'JSON without command'
run_raw allow 'git push origin main' 'raw command string (not JSON)'

# --- 5. 行継続 ---
run_case deny  $'git push \\\n origin main'
run_case deny  $'git pu\\\nsh origin main'
run_case deny  $'git push origin \\\n  --all'
run_case deny  $'git status\ngit push origin main'
run_case allow $'git status\ngit log'

# --- 5b. jq が CRLF を出力する環境(Windows の jq.exe)を、LF を CRLF に変えるラッパーで再現する ---
CR_BIN="$TMP/crjq-bin"
mkdir -p "$CR_BIN"
REAL_JQ="$(command -v jq)"
{
  echo '#!/bin/bash'
  echo "\"$REAL_JQ\" \"\$@\" | sed 's/\$/\r/'"
} > "$CR_BIN/jq"
chmod +x "$CR_BIN/jq"

# run_crlf expect cmd [cwd]
run_crlf() {
  local expect="$1" cmd="$2" cwd="${3:-.}" out rc
  out=$(MSYS2_ARG_CONV_EXCL="*" jq -n --arg c "$cmd" --arg d "$cwd" '{tool_name:"Bash",cwd:$d,tool_input:{command:$c}}' | PATH="$CR_BIN:$PATH" "$BASH_BIN" "$GUARD")
  rc=$?
  judge "$expect" "$rc" "$out" "[CRLF jq] $cmd${cwd:+  (cwd=$cwd)}"
}
run_crlf deny  $'git push \\\n origin main'
run_crlf deny  $'git pu\\\nsh origin main'
run_crlf deny  $'git push origin \\\n  --all'
run_crlf deny  $'git status\ngit push origin main'
run_crlf deny  'git push origin main'
run_crlf deny  'git push' "$REPO_DEV"
run_crlf allow 'git push' "$REPO_FEAT"
run_crlf allow $'git status\ngit log'

# --- 7. 引用符・ブレース ---
run_case deny  'git push origin ma""in'
run_case deny  "git push origin 'main'"
run_case deny  'git push origin "develop"'
run_case deny  'git push origin ma\in'
run_case deny  'git push origin {main,x}'
run_case deny  'git push origin {x,develop}'
run_case deny  'git push origin {a,main,b}'
run_case deny  'git push origin HEAD:{x,main}'
run_case deny  'git push origin HEAD:refs/heads/{x,develop}'
run_case deny  'git push origin HEAD:claude/{x,active-work}'
run_case allow 'git push origin {x,y}'
run_case allow 'git push origin claude/{a,b}'

# --- 8. jj ---
run_case deny  'jj --no-pager git push -b main'
run_case deny  'jj -R . git push --all'
run_case deny  'jj --repository /x git push -b develop'
run_case deny  'jj --repository=/x git push -b develop'
run_case deny  'jj --config x=y git push -b main'
run_case deny  'jj --ignore-working-copy git push --all'
run_case deny  'jj --at-op @ git push --all'
run_case deny  'jj git push --tracked'
run_case deny  'jj git push -bmain'
run_case deny  'jj git push -b=main'
run_case deny  'jj git push --bookmark=develop'
run_case deny  'jj git push --bookmark main'
run_case deny  'jj git push -r main'
run_case deny  'jj git push --revisions develop'
run_case deny  'jj git push --revisions=develop'
run_case deny  'jj git push -rmain'
run_case deny  'jj git push -r "main..@"'
run_case deny  'jj git push --allow-new --tracked'
run_case deny  'jj git push --allow-new --bookmark main'
run_case deny  '/usr/bin/jj git push -b main'
run_case deny  'jj git push -b claude/x -b main'
run_case allow 'jj git push --allow-new -b claude/1-x'
run_case allow 'jj --ignore-working-copy git push -b claude/1-x'
run_case allow 'jj --repository /x git push -b claude/y'
run_case allow 'jj git push -r claude/x'
run_case allow 'jj git push --bookmark main-fix'
run_case allow 'jj log -r main'
run_case allow 'jj git fetch'
run_case allow 'echo jj git push --all'

# --- 9. 値を取るオプション ---
run_case allow 'git push -o main origin x'
run_case allow 'git push --push-option main origin x'
run_case allow 'git push --push-option=main origin x'
run_case allow 'git push --receive-pack main origin x'
run_case allow 'git push --exec main origin x'
run_case allow 'git push -ofoo origin x'
run_case deny  'git push -o x origin main'

# --- 11. リモート ref の削除はすべて拒否する。claude/active-work への push は拒否する ---
run_case deny  'git push origin --delete claude/5-foo'
run_case deny  'git push origin :claude/5-foo'
run_case deny  'git push origin -d feature/x'
run_case deny  'git push origin --delete claude/active-work'
run_case deny  'git push origin --delete refs/heads/claude/active-work'
run_case deny  'git push origin -d claude/active-work'
run_case deny  'git push origin :claude/active-work'
run_case deny  'git push origin :refs/heads/claude/active-work'
run_case deny  'git push origin +abc123:refs/heads/claude/active-work'
run_case deny  'git push --force-with-lease origin abc123:refs/heads/claude/active-work'
run_case deny  'git push origin HEAD:claude/active-work'
run_case deny  'git push origin HEAD:refs/heads/claude/active-work'

# --- 12. 短いオプションの結合、--repo、長いオプションの省略形 ---
run_case deny  'git push -vd origin claude/active-work'
run_case deny  'git push -ud origin claude/active-work'
run_case deny  'git push -dv origin claude/active-work'
run_case deny  'git push -uf origin claude/1-x'
run_case deny  'git push --repo origin --delete claude/active-work'
run_case deny  'git push --repo=origin :claude/active-work'
run_case deny  'git push --repo=origin --delete claude/active-work'
run_case deny  'git push origin --del claude/active-work'
run_case deny  'git push origin --dele claude/active-work'
run_case deny  'git push --mir origin'
run_case deny  'git push --pru origin'
run_case deny  'git push --for origin claude/1-x'
run_case deny  'git push --force-w origin claude/1-x'
run_case deny  'git push --force-w=claude/1-x origin claude/1-x'
run_case deny  'git push --force-i origin claude/1-x'
run_case allow 'git push -uv origin claude/1-x'
run_case allow 'git push -v origin claude/1-x'
run_case allow 'git push --dry-run origin claude/1-x'
run_case allow 'git push --follow-tags origin claude/1-x'
run_case allow 'git push --set-upstream origin claude/1-x'
run_case allow 'git push --no-verify origin claude/1-x'
run_case deny  'git push --repo=origin abc123:refs/heads/claude/active-work'
run_case allow 'git push -uo ci.skip origin claude/1-x'

# --- 10. heads/ ---
run_case deny  'git push origin heads/main'
run_case deny  'git push origin HEAD:heads/develop'

# --- 13. ヒアドキュメント(claude-dev-template#36) ---
# claude-dev-template#36 AC-001: 本文の行はファイルへ書く文字列であり、コマンドとして判定しない。
run_case allow $'cat > ./f.md <<\'EOF\'\ngit push origin main\nEOF'
run_case allow $'cat > ./f.md <<EOF\ngit push origin main\nEOF'
run_case allow $'cat > ./f.md <<"EOF"\ngit push origin main\nEOF'
run_case allow $'cat > ./f.md <<-EOF\n\tgit push origin main\n\tEOF'
run_case allow $'cat > ./f.md <<EOF\n  git push origin main\nEOF'
run_case allow $'cat > ./f.md << EOF\ngit push --force origin x\nEOF'
run_case allow $'cat > ./f.md <<\\EOF\ngit push origin develop\nEOF'
run_case allow $'cat <<A <<\'B\'\ngit push origin main\nA\ngit push origin develop\nB'
run_case allow $'cat > ./f.md <<EOF\ngit push origin main'
run_case allow $'bash -c "cat <<EOF\ngit push origin main\nEOF"'
# claude-dev-template#36 AC-002: 終端行の後の行はコマンドとして判定する。
run_case deny  $'cat > ./f.md <<\'EOF\'\ngit push origin main\nEOF\ngit push origin main'
run_case deny  $'cat > ./f.md <<EOF\nx\nEOF\ngit push origin develop'
run_case deny  $'cat > ./f.md <<-EOF\n\tx\n\tEOF\ngit push origin main'
run_case deny  $'cat <<A <<\'B\'\nx\nA\ny\nB\ngit push origin main'
# 終端と同じ文字列でも、前後に空白がある行や <<- でない行頭のタブは終端ではない。
run_case deny  $'cat <<EOF\n\tEOF\nEOF\ngit push origin main'
# ヒアドキュメントの開始行にある後続のコマンドは判定する。
run_case deny  $'cat <<EOF && git push origin main\nx\nEOF'
run_case deny  $'cat <<EOF; git push origin develop\nx\nEOF'
# 引用符の中の <<、ヒアストリング <<<、算術式の << はヒアドキュメントではない。
run_case deny  $'echo "<<EOF"\ngit push origin main\nEOF'
run_case deny  $'cat <<<EOF\ngit push origin main\nEOF'
run_case deny  $'echo $((1<<2))\ngit push origin main\n2'
# 語の先頭の # から行末まではコメントであり、その中の << はヒアドキュメントではない。
run_case deny  $'echo hi # <<X\ngit push origin main\nX'
run_case deny  $'# <<X\ngit push origin main\nX'
run_case deny  $'echo hi;# <<X\ngit push origin develop\nX'
run_case deny  $'cat <<EOF # <<X\nbody\nEOF\ngit push origin main\nX'
# 語の途中の # はコメントではない。
run_case allow 'git push origin feature#1'
run_case deny  'git push origin x#y main'
run_case deny  'echo $#; git push origin main'
run_case deny  'echo ${#x}; git push origin main'
run_case allow $'echo a#<<X\ngit push origin main\nX'
# 区切り語を引用した(一部でも引用符・バックスラッシュを含む)ヒアドキュメントでは、bash は本文の
# 行末のバックスラッシュ + 改行をそのまま残す。foo\ の次の EOF は終端であり、その後の行は実行される。
run_case deny  $'cat > f <<\'EOF\'\nfoo\\\nEOF\ngit push origin main'
run_case deny  $'cat > f <<"EOF"\nfoo\\\nEOF\ngit push origin main'
run_case deny  $'cat > f <<\\EOF\nfoo\\\nEOF\ngit push origin main'
run_case deny  $'cat > f <<E"O"F\nfoo\\\nEOF\ngit push origin main'
run_case deny  $'cat > f <<-\'EOF\'\n\tfoo\\\n\tEOF\ngit push origin main'
# 区切り語を引用しないヒアドキュメントでは、bash は本文の行末の奇数個のバックスラッシュ + 改行を
# 連結してから終端と比べる。foo\ + EOF は fooEOF になり終端ではないため、次の行も本文である
# (bash -c で確認: 2 行目の git push は cat の出力になり、実行されない)。
run_case allow $'cat > f <<EOF\nfoo\\\nEOF\ngit push origin main\nEOF'
# EO\ + F は EOF になり終端である。その後の行は実行される。
run_case deny  $'cat > f <<EOF\nfoo\nEO\\\nF\ngit push origin main'
# 行末の \\ (偶数個)はバックスラッシュの文字であり、連結しない。次の EOF は終端である。
run_case deny  $'cat > f <<EOF\nfoo\\\\\nEOF\ngit push origin main'
# <<- では連結した行の先頭のタブは取り除かない。EO\ + タブ F は EO<タブ>F になり終端ではない。
run_case allow $'cat > f <<-EOF\n\tEO\\\n\tF\ngit push origin main\nEOF'
# コメントは行末のバックスラッシュで次の行へ続かない。
run_case deny  $'echo a # c \\\ngit push origin main'
# 単一引用符の中のバックスラッシュ + 改行は、従来どおり連結して判定する(拒否側に倒す)。
run_case deny  $'git push origin \'ma\\\nin\''
# シェルへ渡すヒアドキュメント(開始行のどれかのセグメントのコマンドがシェル)は、bash が本文を実行するため判定する。
run_case deny  $'bash <<\'EOF\'\ngit push origin main\nEOF'
run_case deny  $'sh <<EOF\ngit push --force origin feat\nEOF'
run_case deny  $'cat <<\'EOF\' | bash\ngit push origin main\nEOF'
run_case deny  $'bash -s <<EOF\ngit push origin develop\nEOF'
run_case deny  $'/bin/bash <<EOF\ngit push origin main\nEOF'
run_case deny  $'env FOO=1 bash <<EOF\ngit push origin main\nEOF'
run_case deny  $'sudo sh <<EOF\ngit push origin main\nEOF'
run_case deny  $'command bash <<EOF\ngit push origin main\nEOF'
run_case allow $'bash <<\'EOF\'\ngit push origin claude/1-x\nEOF'
# 区切り語を引用しないヒアドキュメントの本文では、bash がコマンド置換 $( ) と ` ` を実行するため判定する。
run_case deny  $'cat <<EOF\n$(git push origin main)\nEOF'
run_case deny  $'cat <<EOF\n`git push origin main`\nEOF'
run_case deny  $'echo a<<EOF\n$(git push origin main)\nEOF'
run_case deny  $'cat <<EOF\ntext $(git push origin develop) text\nEOF'
run_case deny  $'cat <<EOF\ndon\'t $(git push origin main)\nEOF'
run_case deny  $'cat <<EOF\n$(echo x\ngit push origin main)\nEOF'
# 区切り語を引用したヒアドキュメントの本文は展開されないため判定しない。エスケープした \$( も展開されない。
run_case allow $'cat <<\'EOF\'\n$(git push origin main)\nEOF'
run_case allow $'cat <<"EOF"\n`git push origin main`\nEOF'
run_case allow $'cat <<EOF\n\\$(git push origin main)\nEOF'
# ) や閉じた ` の直後の # は語の途中であり、コメントではない。
run_case deny  'echo $(true)#x; git push origin main'
run_case deny  'echo `true`#x; git push origin main'
run_case deny  'echo $((1))#x; git push origin main'
run_case deny  $'echo $(true) #x <<X\ngit push origin main'
# 算術式の中の括弧を数え、対応する )) までの << をヒアドキュメントとして扱わない。
run_case deny  $'echo $(( ( (1)) <<2 ))\ngit push origin main'
run_case deny  $'(( (1) <<2 ))\ngit push origin main'
# source / . / eval も本文を実行しうるシェルとして扱う(引数によらず拒否側に倒す)。busybox は env と同じく読み飛ばす。
run_case deny  $'source /dev/stdin <<EOF\ngit push origin main\nEOF'
run_case deny  $'. /dev/stdin <<EOF\ngit push origin main\nEOF'
run_case deny  $'cat <<EOF | source /dev/stdin\ngit push origin main\nEOF'
run_case deny  $'busybox sh <<EOF\ngit push origin main\nEOF'
run_case deny  'busybox sh -c "git push origin main"'
# eval や bash -c の引数のコマンド置換の中のヒアドキュメントは、出力がコマンドとして実行されるため本文を判定する。
run_case deny  $'eval "$(cat <<EOF\ngit push origin main\nEOF\n)"'
run_case deny  $'bash -c "$(cat <<\'EOF\'\ngit push origin main\nEOF\n)"'
# そう判定するのは引数の中だけで、後の行のヒアドキュメントの本文は読み飛ばす。
run_case allow $'eval true\ncat <<EOF\ngit push origin main\nEOF'
run_case allow $'bash -c "$(true)"\ncat <<EOF\ngit push origin main\nEOF'
# git commit -m "$(cat <<'EOF' ...)" の本文はコミットメッセージであり、判定しない。
run_case allow $'git commit -m "$(cat <<\'EOF\'\nfix: git push origin main を直す\nEOF\n)"'
# 本文のコマンド置換の中の引用符の ) は括弧として数えない。
run_case deny  $'cat <<EOF\n$(echo ")" ; git push origin main)\nEOF'
run_case deny  $'cat <<EOF\n$(echo \')\' ; git push origin main)\nEOF'
# 区切り語の中のバックスラッシュ + 改行は取り除く。<<E\ + 改行 + OF の区切り語は EOF(引用なし)である。
run_case deny  $'cat <<E\\\nOF\nx\nEOF\ngit push origin main'
run_case allow $'cat <<E\\\nOF\ngit push origin main\nEOF'

# --- 14. --repo と現在ブランチ(claude-dev-template#55) ---
# git は --repo を指定しても、1 番目の位置引数があればそれをリポジトリとして使う(git push --help:
# "If both are specified, the command-line argument takes precedence")。git push --repo main x は
# リモート x へ現在ブランチを push するため、現在ブランチが main / develop なら拒否する。
# 現在ブランチを解決するケースは、テストを実行するチェックアウトのブランチに依存しないよう cwd を指定する。
for repo_case in "$REPO_DEV deny" "$REPO_MAIN deny" "$REPO_FEAT allow"; do
  d="${repo_case% *}"; e="${repo_case##* }"
  run_case "$e"  'git push --repo main x'            "$d"
  run_case "$e"  'git push --repo=main x'            "$d"
  run_case "$e"  'git push --repo origin claude/1-x' "$d"
  run_case "$e"  'git push --repo origin'            "$d"
  run_case "$e"  'git push --repo=origin'            "$d"
  run_case "$e"  'git push --repo origin HEAD'       "$d"
  run_case "$e"  'git push origin'                   "$d"
  run_case "$e"  'git push'                          "$d"
  run_case "$e"  'git push origin HEAD'              "$d"
  run_case "$e"  'git push origin @'                 "$d"
  # 位置引数でリポジトリを指定し、refspec が保護ブランチでなければ現在ブランチによらず許可する。
  run_case allow 'git push --repo origin origin claude/1-x' "$d"
  run_case allow 'git push --repo=main origin x'     "$d"
  run_case allow 'git push origin claude/1-x'        "$d"
done

# --- 15. PR のマージ（gh pr merge、REST の merge と merges、GraphQL の mergePullRequest） ---
# develop へのマージは plugin_sha から写した merge-pr.sh だけで行う（.claude/rules/repository-workflow.md 3.1）。
# hook はコマンド行だけを調べるため、bash <写したファイル> merge ... は許可される。
run_case deny  'gh pr merge 7'
run_case deny  'gh pr merge 7 --merge'
run_case deny  'gh pr merge 7 --auto --merge'
run_case deny  'gh pr merge --admin 7'
run_case deny  'gh pr merge'
run_case deny  'gh pr -R owner/repo merge 7'
run_case deny  'gh -R owner/repo pr merge 7'
run_case deny  'gh --repo owner/repo pr merge 7'
run_case deny  '/usr/bin/gh pr merge 7'
run_case deny  'cd x && gh pr merge 7 --squash'
run_case deny  'bash -c "gh pr merge 7"'
run_case deny  'GH_REPO=o/r gh pr merge 7'
run_case deny  'gh api -X PUT repos/o/r/pulls/7/merge -f merge_method=merge'
run_case deny  'gh api -XPUT repos/o/r/pulls/7/merge'
run_case deny  'gh api --method PUT repos/o/r/pulls/7/merge'
run_case deny  'gh api --method=put repos/o/r/pulls/7/merge'
run_case deny  'gh api repos/o/r/pulls/7/merge -X PUT -f sha=abc'
run_case deny  'gh api -X POST "repos/{owner}/{repo}/pulls/7/merge"'
run_case deny  'gh api /repos/o/r/pulls/7/merge -X PUT'
run_case deny  'gh api https://api.github.com/repos/o/r/pulls/7/merge -X PUT'
run_case deny  'gh api -X PUT repos/o/r/pulls/7/merge/'
# フィールドを渡すと gh api の既定のメソッドは POST になる。
run_case deny  'gh api repos/o/r/pulls/7/merge -f merge_method=merge'
run_case deny  'gh api repos/o/r/pulls/7/merge -F merge_method=merge'
run_case deny  'gh api repos/o/r/pulls/7/merge --raw-field merge_method=merge'
run_case deny  'gh api repos/o/r/pulls/7/merge --input body.json'
# ブランチを直接マージする API（POST repos/{owner}/{repo}/merges）は、メソッドによらず拒否する。
run_case deny  'gh api -X POST repos/o/r/merges -f base=develop -f head=claude/1-x'
run_case deny  'gh api repos/o/r/merges -f base=main -f head=develop'
run_case deny  'gh api repos/o/r/merges'
run_case deny  $'gh api graphql -f query=\'mutation { mergePullRequest(input: {pullRequestId: "x"}) { clientMutationId } }\''
run_case deny  $'gh api graphql -f query=\'mutation { enablePullRequestAutoMerge(input: {pullRequestId: "x"}) { clientMutationId } }\''
run_case deny  $'gh api graphql -f query=\'mutation { mergeBranch(input: {repositoryId: "x", base: "main", head: "develop"}) { clientMutationId } }\''
# クラウドのセッションのプロキシが持つ auto-merge の経路。有効にするもの（GET と DELETE のほか）を拒否する。
run_case deny  'gh api repos/o/r/pulls/7/ccr/auto_merge -X PUT -f merge_method=squash'
run_case deny  'gh api -X PUT "repos/{owner}/{repo}/pulls/7/ccr/auto_merge"'
run_case deny  'gh api repos/o/r/pulls/7/ccr/auto_merge -f merge_method=merge'
run_case deny  'gh api --method=post https://api.github.com/repos/o/r/pulls/7/ccr/auto_merge/'
run_case deny  'gh api -X PUT "$R/pulls/$N/ccr/auto_merge?x=1"'
run_case deny  'bash -c "gh api -X PUT repos/o/r/pulls/7/ccr/auto_merge"'
run_case deny  'gh api -iXPUT repos/o/r/pulls/7/ccr/auto_merge'
run_case deny  'gh api -iX PUT repos/o/r/pulls/7/ccr/auto_merge'
run_case deny  'gh api -iXPUT repos/o/r/pulls/7/merge'
run_case deny  'gh api -if merge_method=merge repos/o/r/pulls/7/merge'
run_case deny  'gh api -X PUT repos/o/r/pulls/7/ccr/auto_merge//'
run_case allow 'gh api -i repos/o/r/pulls/7/merge'
run_case allow 'gh api -iXGET repos/o/r/pulls/7/merge'
run_case allow 'gh api repos/o/r/pulls/7/ccr/auto_merge'
run_case allow 'gh api -X DELETE repos/o/r/pulls/7/ccr/auto_merge'
run_case allow 'gh api repos/o/r/pulls/7/ccr/review_threads'
run_case allow 'gh api -X PUT repos/o/r/pulls/7/ccr/comments/5/resolve'
run_case allow 'gh api -X PUT repos/o/r/pulls/7/ccr/ready_for_review'
run_case allow 'gh api -X PUT repos/o/r/pulls/7/ccr/convert_to_draft'
run_case allow 'gh pr view 7'
run_case allow 'gh pr list --state open'
run_case allow 'gh pr ready 7'
run_case allow 'gh pr edit 7 --body-file /tmp/body.md'
run_case allow 'gh pr create --base develop --draft --title merge --body x'
run_case allow 'gh api repos/o/r/pulls/7'
run_case allow 'gh api repos/o/r/pulls/7/reviews'
run_case allow 'gh api repos/o/r/pulls/7/merge'
run_case allow 'gh api -X GET repos/o/r/pulls/7/merge'
run_case allow 'gh api repos/o/r/pulls?state=closed&base=develop'
run_case allow $'gh api graphql -f query=\'query { repository(owner: "o", name: "r") { name } }\''
run_case allow 'bash /tmp/x/merge-pr.sh merge --pr 7 --head a --develop b'
run_case allow 'bash .claude/routines/merge-pr.sh check --pr 7 --head a --develop b'
run_case allow 'echo gh pr merge 7'
run_case allow 'git commit -m "gh pr merge を拒否する"'
run_case allow 'gh issue edit 7 --add-label gate:needs-human'

# --- 16. gh api による main / develop への書き込みと、PR のブランチの更新 ---
# Contents API の PUT / DELETE は、branch の指定がない(デフォルトブランチ main に書く)か、main / develop を指すとき拒否する。
run_case deny  'gh api -X PUT repos/o/r/contents/README.md -f message=x -f content=eA=='
run_case deny  'gh api -X PUT repos/o/r/contents/README.md -f message=x -f content=eA== -f branch=main'
run_case deny  'gh api -X PUT repos/o/r/contents/a/b.md -F branch=develop -f message=x'
run_case deny  'gh api --method PUT repos/o/r/contents/a.md -fbranch=refs/heads/develop'
run_case deny  'gh api -X PUT repos/o/r/contents/a.md --field=branch=heads/main'
run_case deny  'gh api -X DELETE repos/o/r/contents/a.md -f message=x -f sha=abc'
run_case deny  'gh api repos/o/r/contents/a.md -f message=x -f content=eA== -f branch=main'
run_case deny  'gh api -X PUT repos/o/r/contents/a.md --input body.json'
run_case deny  'gh api -X PUT repos/o/r/contents/a.md -f branch=claude/active-work'
run_case deny  'gh api -X PUT repos/o/r/contents/a.md --raw-field=branch=develop'
run_case deny  'gh api -X PUT repos/o/r/contents/a.md -f branch='
# --input は、-f などで作業ブランチを指していても、本文の branch を読めないため拒否する。
run_case deny  'gh api -X PUT repos/o/r/contents/a.md --input=body.json -f branch=claude/7-x'
run_case deny  'gh api repos/o/r/pulls/7/merge --input=body.json'
# branch を複数回渡したときは、最後の値で判定する。
run_case deny  'gh api -X PUT repos/o/r/contents/a.md -f branch=claude/7-x -Fbranch=main'
run_case allow 'gh api -X PUT repos/o/r/contents/a.md -f branch=main --field branch=claude/7-x'
# フィールドでないオプションの値の branch=... は、branch の指定ではない。
run_case deny  'gh api -X PUT repos/o/r/contents/a.md -H branch=claude/7-x -f message=x'
run_case allow 'gh api -X PUT repos/o/r/contents/a.md -H branch=main -f branch=claude/7-x'
run_case allow 'gh api -X PUT repos/o/r/contents/a.md -f message=x -f content=eA== -f branch=claude/7-x'
run_case allow 'gh api repos/o/r/contents/README.md'
run_case allow 'gh api "repos/o/r/contents/README.md?ref=main"'
run_case allow 'gh api -X GET repos/o/r/contents/a.md -f ref=develop'
# Git refs API は、GET 以外をすべて拒否する(ref の作成、更新、削除)。
run_case deny  'gh api -X PATCH repos/o/r/git/refs/heads/main -f sha=abc -F force=true'
run_case deny  'gh api -X PATCH repos/o/r/git/refs/heads/develop -f sha=abc'
run_case deny  'gh api -X DELETE repos/o/r/git/refs/heads/develop'
run_case deny  'gh api -X POST repos/o/r/git/refs/heads/main'
run_case deny  'gh api repos/o/r/git/refs -f ref=refs/heads/main -f sha=abc'
run_case deny  'gh api -X POST repos/o/r/git/refs -f ref=refs/heads/x -f sha=abc'
run_case deny  'gh api -X PATCH repos/o/r/git/refs/heads/claude/active-work -f sha=abc'
run_case allow 'gh api repos/o/r/git/ref/heads/develop'
run_case allow 'gh api repos/o/r/git/refs/heads/main'
run_case allow 'gh api -X GET repos/o/r/git/refs/heads'
run_case allow 'gh api repos/o/r/git/matching-refs/heads/claude'
# PR のブランチの更新(update-branch)は、REST と gh pr update-branch の両方を拒否する。追随は git merge で行う。
run_case deny  'gh api -X PUT repos/o/r/pulls/7/update-branch'
run_case deny  'gh api repos/o/r/pulls/7/update-branch -f expected_head_sha=abc'
run_case deny  'gh pr update-branch 7'
run_case deny  'gh pr update-branch 7 --rebase'
run_case deny  'gh -R o/r pr update-branch'
run_case allow 'gh api -X GET repos/o/r/pulls/7/update-branch'
# 自動着手と 3.1 の手順で使う読み取りとラベル、コメントの操作は許可する。
run_case allow 'gh api --paginate "repos/o/r/issues/7/events?per_page=100"'
run_case allow 'gh api "repos/o/r/actions/workflows/ci.yml/runs?branch=develop&head_sha=abc&per_page=1"'
run_case allow 'gh api repos/o/r/issues/7/dependencies/blocked_by'
run_case allow 'gh api -X POST repos/o/r/issues/7/labels -f "labels[]=gate:needs-human"'
run_case allow 'gh api -X DELETE repos/o/r/issues/7/labels/work:in-progress'
run_case allow 'gh api -X POST repos/o/r/issues/7/comments -f body=x'
run_case allow 'gh api -X PATCH repos/o/r/pulls/7 -F draft=false'

# --- 17. 拒否の理由と警告の文面 ---
# 理由は Claude がそのまま読んで次の操作を決めるため、種類ごとに文面の全体を確認する。
PUSH_ADVICE='。main / develop への直接 push と force push は行いません。作業ブランチ(claude/<issue-number>-<slug>)を push し、develop 宛の PR を作成してください。'
LOCK_TEXT='claude/active-work への push は禁止です。ロックは repo-workflow の `pickup.sh`(plugin_sha から一時ディレクトリに写したもの)だけで操作する。'
MERGE_TEXT='PR のマージは plugin_sha から一時ディレクトリに写した repo-workflow の `merge-pr.sh` だけで行います(.claude/rules/repository-workflow.md 3.1)。gh pr merge、gh api によるマージ、auto-merge の有効化は行いません。'
UPDATE_BRANCH_TEXT='PR のブランチの更新(gh pr update-branch、pulls/<n>/update-branch)は行いません。develop への追随は作業ブランチで git merge refs/remotes/origin/develop を実行して push します(.claude/rules/repository-workflow.md 3.1 の手順 3)'"$PUSH_ADVICE"
API_WRITE_TEXT='gh api による main / develop / claude/active-work への書き込み(Contents API の PUT / DELETE、Git refs API の GET 以外)は禁止です。作業ブランチに git push し、develop 宛の PR を作成してください'"$PUSH_ADVICE"
UNKNOWN_TEXT='現在のブランチを決められないため、ブランチの名前を書かない git push(refspec がないもの、HEAD や @ で書いたもの)は禁止です。git push origin <ブランチの名前> の形で書いてください'"$PUSH_ADVICE"
DELETE_TEXT='リモート ref の削除は禁止です。ref の削除は人間が GitHub の UI から行ってください'"$PUSH_ADVICE"
run_reason "main / develop への push は禁止です$PUSH_ADVICE"        'git push origin main'
run_reason "force push は禁止です$PUSH_ADVICE"                      'git push --force-with-lease origin claude/1-x'
run_reason "force push は禁止です$PUSH_ADVICE"                      'git push -uf origin claude/1-x'
run_reason "force push(+refspec)は禁止です$PUSH_ADVICE"             'git push origin +claude/1-x'
run_reason "git push --mir は全ブランチを対象とするため禁止です$PUSH_ADVICE" 'git push --mir origin'
run_reason "$DELETE_TEXT"                                           'git push origin --delete claude/5-foo'
run_reason "$DELETE_TEXT"                                           'git push origin :claude/5-foo'
run_reason "現在のブランチ(main)への push は禁止です$PUSH_ADVICE"    'git push' "$REPO_MAIN"
run_reason "現在のブランチ(develop)への push は禁止です$PUSH_ADVICE" 'git push origin HEAD' "$REPO_DEV"
run_reason "$UNKNOWN_TEXT"                                          'git push' "$TMP/does-not-exist"
run_reason "$UNKNOWN_TEXT"                                          'cd "$X" && git push origin HEAD' "$REPO_MAIN"
run_reason "git push --branches は全ブランチを対象とするため禁止です$PUSH_ADVICE" 'git push --branches origin'
run_reason "$LOCK_TEXT"                                             'git push origin HEAD:claude/active-work'
run_reason "$LOCK_TEXT"                                             'git push origin "refs/heads/*:refs/heads/*"'
run_reason "$LOCK_TEXT"                                             'git push' "$REPO_LOCK"
run_reason "$LOCK_TEXT"                                             'jj git push --named claude/active-work=@'
run_reason "jj git push --tracked は禁止です$PUSH_ADVICE"           'jj git push --tracked'
run_reason "main / develop への push は禁止です$PUSH_ADVICE"        'jj git push -bmain'
run_reason "main / develop への push は禁止です$PUSH_ADVICE"        'jj git push -r main'
run_reason "main / develop を含む push は禁止です$PUSH_ADVICE"      'jj git push --revisions=main'
run_reason "$MERGE_TEXT"                                            'gh pr merge 7'
run_reason "$MERGE_TEXT"                                            'gh api -X PUT repos/o/r/pulls/7/merge'
run_reason "$UPDATE_BRANCH_TEXT"                                    'gh pr update-branch 7'
run_reason "$UPDATE_BRANCH_TEXT"                                    'gh api -X PUT repos/o/r/pulls/7/update-branch'
run_reason "$API_WRITE_TEXT"                                        'gh api -X PATCH repos/o/r/git/refs/heads/x -f sha=abc'
run_reason "$API_WRITE_TEXT"                                        'gh api -X PUT repos/o/r/contents/a.md -f branch=main'
# 複数の理由に当たるコマンドでは、先に現れたものを理由にする。
run_reason "$MERGE_TEXT"                                            'gh pr merge 7; git push origin main'
run_reason "main / develop への push は禁止です$PUSH_ADVICE"        $'cat <<EOF\n$(git push origin main)\nEOF\ngh pr merge 7'
warning=$(env PATH="$NOJQ_BIN" "$BASH_BIN" "$GUARD" 2>&1 >/dev/null </dev/null)
if [ "$warning" = 'pre-push-guard: jq が見つからないため判定をスキップします(fail-open)' ]; then
  record 1 '[stderr] jq missing: 警告の文面'
else
  record 0 "[unexpected stderr: $warning] jq missing: 警告の文面"
fi

# --- 18. 現在ブランチを調べるディレクトリ(claude-common-plugins#25) ---
# main のチェックアウトと、ブランチ claude/50-x のリンクされた worktree。どちらも sub/ を持つ。
REPO_CO="$TMP/co-main"; mkrepo "$REPO_CO" main
WT="$TMP/wt-50"
git -C "$REPO_CO" worktree add -q -b claude/50-x "$WT" >/dev/null 2>&1
mkdir -p "$REPO_CO/sub" "$WT/sub" "$TMP/no-repo"
# claude-common-plugins#25 AC-001: ドライブ文字のパスを絶対パスとして解決する。
# Linux と macOS では、C: で始まる名前のディレクトリを作り、その親でガードを実行して、C:/... が cwd からの相対パスと
# して扱われないことを確かめる。Windows では実際のドライブ文字のパスを使う。
if command -v cygpath >/dev/null 2>&1; then
  DRIVE_FROM="$TMP"
  DRIVE_MAIN=$(cygpath -m "$REPO_CO"); DRIVE_FEAT=$(cygpath -m "$WT")
  DRIVE_MAIN_BS=$(cygpath -w "$REPO_CO"); DRIVE_FEAT_BS=$(cygpath -w "$WT")
else
  DRIVE_FROM="$TMP/drive"; mkdir -p "$DRIVE_FROM/C:"
  DRIVE_MAIN='C:/main'; DRIVE_FEAT='C:/feat'; DRIVE_MAIN_BS='C:\main'; DRIVE_FEAT_BS='C:\feat'
  mkrepo "$DRIVE_FROM/$DRIVE_MAIN" main;    mkrepo "$DRIVE_FROM/$DRIVE_FEAT" claude/x
  mkrepo "$DRIVE_FROM/$DRIVE_MAIN_BS" main; mkrepo "$DRIVE_FROM/$DRIVE_FEAT_BS" claude/x
fi
run_case deny  "git -C $DRIVE_MAIN push"            "$WT"      "$DRIVE_FROM"
run_case allow "git -C $DRIVE_FEAT push"            "$REPO_CO" "$DRIVE_FROM"
run_case deny  "git -C '$DRIVE_MAIN_BS' push"       "$WT"      "$DRIVE_FROM"
run_case allow "git -C '$DRIVE_FEAT_BS' push"       "$REPO_CO" "$DRIVE_FROM"
run_case deny  "cd $DRIVE_MAIN && git push"         "$WT"      "$DRIVE_FROM"
run_case allow "cd \"$DRIVE_FEAT_BS\" && git push"  "$REPO_CO" "$DRIVE_FROM"
# main、develop、claude/x を持ち、claude/x にいるリポジトリ。notes.txt と sub/ を持つ。
REPO_SW="$TMP/sw"; mkrepo "$REPO_SW" main
git -C "$REPO_SW" branch develop; git -C "$REPO_SW" checkout -q -b claude/x
mkdir -p "$REPO_SW/sub"; echo x > "$REPO_SW/notes.txt"
# ~ と $HOME は、フックの環境の HOME に置き換える。
HOME="$TMP" run_case deny  'git -C ~/co-main push'              "$WT"
HOME="$TMP" run_case allow 'git -C ~/wt-50 push'                "$REPO_CO"
HOME="$TMP" run_case deny  'git -C "$HOME/co-main" push'        "$WT"
HOME="$TMP" run_case allow 'cd "${HOME}/wt-50" && git push'     "$REPO_CO"
HOME="$REPO_CO" run_case deny  'cd && git push'                 "$WT"
HOME="$WT"      run_case allow 'cd ~ && git push'               "$REPO_CO"
# claude-common-plugins#25 AC-002: ブランチを決められないときは拒否する。
run_case deny  "git -C $TMP/none push"                          "$WT"
run_case deny  "cd $TMP/none && git push"                       "$WT"
run_case deny  'cd "$SOME_DIR" && git push'                     "$WT"
run_case deny  'cd "$(dirname "$PWD")" && git push -u origin HEAD' "$WT"
run_case deny  'cd $(cat dir.txt) && git push'                  "$WT"
run_case deny  'git -C "$SOME_DIR" push origin @'               "$WT"
run_case allow "cd $TMP/none && git push origin claude/1-x"     "$WT"
run_case allow 'cd "$SOME_DIR" && git push -u origin claude/1-x' "$WT"
REPO_DET="$TMP/detached"; mkrepo "$REPO_DET" claude/x; git -C "$REPO_DET" checkout -q --detach
run_case deny  'git push origin HEAD'                           "$REPO_DET"
# 最初のコミットの前でも、HEAD が指すブランチの名前は分かる。
git init -q "$TMP/unborn-main"; git -C "$TMP/unborn-main" symbolic-ref HEAD refs/heads/main
git init -q "$TMP/unborn-feat"; git -C "$TMP/unborn-feat" symbolic-ref HEAD refs/heads/claude/x
run_case deny  'git commit -m x && git push -u origin HEAD'     "$TMP/unborn-main"
run_case allow 'git commit -m x && git push -u origin HEAD'     "$TMP/unborn-feat"
# ブランチと同じ名前のタグがあっても、ブランチの名前を取り違えない。
REPO_TAG="$TMP/tagged"; mkrepo "$REPO_TAG" main; git -C "$REPO_TAG" tag main
run_case deny  'git push'                                       "$REPO_TAG"
# claude-common-plugins#25 AC-003、AC-004: cd の先のディレクトリのブランチで判定する。
run_case allow 'git push'                                       "$WT"
run_case deny  'git push'                                       "$REPO_CO"
run_case allow "cd $WT && git push"                             "$REPO_CO"
run_case deny  "cd $REPO_CO && git push"                        "$WT"
run_case allow 'cd ../wt-50 && git push'                        "$REPO_CO"
run_case deny  'cd ../co-main && git push'                      "$WT"
run_case allow "cd $WT; git push -u origin HEAD"                "$REPO_CO"
run_case deny  $'cd ../co-main\ngit push'                       "$WT"
run_case allow "cd \"$WT\" && git status && git push 2>&1 | tail -3" "$REPO_CO"
run_case deny  "cd $REPO_CO/sub && cd .. && git push"           "$WT"
run_case allow "cd -P -- $WT && git push"                       "$REPO_CO"
run_case deny  "cd $REPO_CO 2>/dev/null && git push"            "$WT"
run_case deny  "if cd $REPO_CO; then git push; fi"              "$WT"
run_case deny  "command cd $REPO_CO && git push"                "$WT"
run_case deny  "cd $WT && git -C ../co-main push"               "$WT"
run_case allow "cd $REPO_CO && git -C ../wt-50 push"            "$REPO_CO"
run_case deny  "git -C $TMP -C co-main push"                    "$WT"
run_case deny  "pushd $REPO_CO >/dev/null && git push"          "$WT"
run_case allow "pushd $WT && git push"                          "$REPO_CO"
run_case deny  "pushd $WT && popd && git push"                  "$REPO_CO"
# popd は、pushd の前のディレクトリに戻る。
run_case allow "pushd $REPO_CO && popd && git push"             "$WT"
run_case allow 'pushd sub && npm ci && popd && git add -A && git push' "$REPO_SW"
run_case allow 'for d in a b; do pushd $d; npm test; popd; done; git push -u origin HEAD' "$WT"
run_case deny  "pushd $WT && pushd $REPO_CO && popd && popd && git push" "$REPO_CO"
run_case allow "pushd $WT && pushd $REPO_CO && popd && git push" "$REPO_CO"
run_case deny  "pushd $WT && pushd && git push"                 "$REPO_CO"
run_case allow "(pushd $REPO_CO && ls); pushd $REPO_CO && popd && git push" "$WT"
run_case deny  'popd; git push'                                 "$WT"
run_case deny  "pushd $WT && pushd +1 && popd && git push"      "$WT"
run_case allow "pushd $WT && pushd && pushd && git push"        "$REPO_CO"
run_case deny  "pushd $WT && pushd && pushd && pushd && git push" "$REPO_CO"
run_case allow "pushd $WT; (popd; pushd $REPO_CO); popd; pushd $WT; git push" "$REPO_CO"
run_case deny  "pushd $WT; (popd; pushd $WT; pushd $WT); popd; git push" "$REPO_CO"
run_case deny  "pushd $WT; bash -c 'pushd $WT'; popd; git push" "$REPO_CO"
run_case deny  "pushd $WT; pushd $WT | cat; popd; git push"     "$REPO_CO"
run_case deny  'cd "$(git rev-parse --show-toplevel)" && git push' "$REPO_CO/sub"
run_case allow 'cd "$(git rev-parse --show-toplevel)" && git push' "$WT"
run_case allow 'cd $(git rev-parse --show-toplevel 2>/dev/null)/sub && git push' "$REPO_SW"
run_case deny  'cd `git rev-parse --show-toplevel` && git push' "$REPO_CO"
run_case deny  "git -C $REPO_CO -C \"\$(git rev-parse --show-toplevel)\" push" "$REPO_CO"
run_case allow 'git -C "$(git rev-parse --show-toplevel)" push' "$WT"
run_case deny  'cd "$(git rev-parse --show-toplevel)" && git push' "$TMP/no-repo"
run_case allow "cd $REPO_CO && cd - && git push"                "$WT"
run_case deny  "cd $WT && cd - && git push"                     "$REPO_CO"
run_case deny  'cd - && git push'                               "$WT"
# サブシェル、パイプ、バックグラウンド、子のシェルの中の cd は、その外に及ばない。eval の中の cd は及ぶ。
run_case allow "(cd $WT && git push)"                           "$REPO_CO"
run_case deny  "(cd $REPO_CO && git push)"                      "$WT"
run_case deny  "(cd $WT && git status); git push"               "$REPO_CO"
run_case allow "(cd $REPO_CO && git status); git push"          "$WT"
run_case deny  "((cd $WT; git status) && ls); git push"         "$REPO_CO"
run_case deny  "x=\$(cd $WT && git status); git push"           "$REPO_CO"
run_case allow "x=\"\$(cd $REPO_CO && git status)\"; git push"  "$WT"
run_case deny  "x=\`cd $WT && git status\`; git push"           "$REPO_CO"
run_case deny  "cd $WT | cat; git push"                         "$REPO_CO"
run_case deny  "ls | cd $WT; git push"                          "$REPO_CO"
run_case deny  "ls | (cd $REPO_CO && git push)"                 "$WT"
run_case deny  "cd $WT & git push"                              "$REPO_CO"
# { } の中の & は、{ } の前の cd に及ばない。
run_case deny  "cd $REPO_CO && { sleep 0 & }; git push"         "$WT"
run_case deny  "cd $REPO_CO && { sleep 0 & wait; } && git push" "$WT"
run_case allow "cd $WT && { sleep 0 & }; git push"              "$REPO_CO"
run_case deny  "cd $REPO_CO && if sleep 0 & then git push; fi"  "$WT"
run_case deny  "cd $REPO_CO && while sleep 0 & do git push; done" "$WT"
run_case deny  "cd $REPO_CO && case x in x) sleep 0 & ;; esac; git push" "$WT"
# 複合コマンドを & か | でつないだときは、その前と中の cd が外に及ばない。
run_case deny  "cd $WT && { echo; } & git push"                 "$REPO_CO"
run_case deny  "cd $WT && if true; then echo; fi & git push"    "$REPO_CO"
run_case deny  "cd $WT && for i in 1; do echo; done & git push" "$REPO_CO"
run_case deny  "{ cd $WT; } & git push"                         "$REPO_CO"
run_case deny  "{ cd $WT; } | cat; git push"                    "$REPO_CO"
run_case deny  "ls | while read -r f; do cd $WT; done; git push" "$REPO_CO"
run_case deny  "ls | { cd $REPO_CO; git push; }"                "$WT"
run_case allow "ls | { cd $WT; git push; }"                     "$REPO_CO"
run_case allow "{ cd $REPO_CO; } | cat; git push"               "$WT"
run_case allow "{ cd $WT; }; git push"                          "$REPO_CO"
run_case allow "sudo cd $REPO_CO; git push"                     "$WT"
run_case allow "bash -c 'cd $WT && git push'"                   "$REPO_CO"
run_case deny  "bash -c 'cd $REPO_CO && git push'"              "$WT"
run_case deny  "bash -c 'cd $WT'; git push"                     "$REPO_CO"
run_case allow "eval 'cd $WT'; git push"                        "$REPO_CO"
run_case deny  "bash <<'EOF'"$'\n'"cd $REPO_CO"$'\ngit push\nEOF' "$WT"
run_case deny  "bash <<'EOF'"$'\n'"cd $WT"$'\nEOF\ngit push'    "$REPO_CO"
run_case allow "bash <<'EOF'"$'\n'"cd $REPO_CO"$'\nEOF\ngit push' "$WT"
run_case deny  "(cd $REPO_CO && bash <<'EOF')"$'\ngit push\nEOF' "$WT"
# || の後の cd は実行されるとは限らないため、実行されたときと、されなかったときの両方で判定する。
run_case allow "cd $WT || cd $TMP/w45; git push"                "$REPO_CO"
run_case deny  "cd $TMP/none || cd $TMP/w45; git push"          "$REPO_CO"
run_case deny  "test -d x || cd $WT; git push"                  "$REPO_CO"
run_case allow "cd $WT || exit 1; git push"                     "$REPO_CO"

# --- 19. 同じコマンドの中の git switch / git checkout ---
run_case deny  'git checkout main && git push'                  "$REPO_SW"
run_case deny  'git switch develop && git push origin HEAD'     "$REPO_SW"
run_case deny  'git checkout -q main; git pull; git push'       "$REPO_SW"
run_case deny  $'git checkout main\ngit merge claude/x\ngit push' "$REPO_SW"
run_case deny  'git checkout main -- && git push'               "$REPO_SW"
run_case deny  'git checkout main && cd sub && git push'        "$REPO_SW"
run_case deny  "git -C $REPO_SW checkout main && git -C $REPO_SW push" "$WT"
run_case allow "git -C $REPO_SW checkout main && git push"      "$WT"
run_case deny  'git checkout -b main && git push'               "$REPO_FEAT"
run_case deny  'git switch -C develop && git push'              "$REPO_FEAT"
run_case deny  'git switch --create=develop && git push'        "$REPO_FEAT"
run_case deny  'git checkout --track origin/develop && git push' "$REPO_FEAT"
run_case deny  '(git checkout main); git push'                  "$REPO_SW"
run_case deny  'bash -c "git checkout main"; git push'          "$REPO_SW"
run_case allow 'git checkout main && git pull && git checkout claude/x && git push' "$REPO_SW"
run_case allow 'git switch -c claude/9-y && git push -u origin HEAD' "$REPO_DEV"
run_case allow 'git checkout -b claude/9-y origin/develop && git push -u origin HEAD' "$REPO_DEV"
run_case allow 'git checkout -qb claude/9-y && git push -u origin HEAD' "$REPO_DEV"
run_case allow 'git switch claude/9-y && git push'              "$REPO_DEV"
run_case allow 'git checkout claude/9-y || git checkout -b claude/9-y; git push -u origin HEAD' "$REPO_DEV"
# ファイルを取り出す git checkout はブランチを変えない。
run_case allow 'git checkout main -- notes.txt && git push'     "$REPO_SW"
run_case allow 'git checkout main notes.txt && git push'        "$REPO_SW"
run_case allow 'git checkout -- main && git push'               "$REPO_SW"
run_case allow 'git checkout notes.txt && git push'             "$REPO_SW"
run_case allow 'git checkout . && git push'                     "$REPO_SW"
run_case deny  'git checkout . && git push'                     "$REPO_MAIN"
run_case allow 'git checkout HEAD && git push'                  "$REPO_SW"
run_case deny  'git switch -cmain && git push'                  "$REPO_FEAT"
run_case deny  'git switch --force-create=develop && git push'  "$REPO_FEAT"
run_case deny  'git switch --cr develop origin/develop && git push' "$REPO_FEAT"
run_case deny  'git switch --force-c develop && git push'       "$REPO_FEAT"
run_case deny  'git checkout -t origin/develop && git push'     "$REPO_FEAT"
run_case deny  'git checkout --conflict diff3 main && git push' "$REPO_SW"
run_case deny  'git switch --conflict=merge main && git push'   "$REPO_SW"
run_case deny  'git checkout --force main && git push'          "$REPO_SW"
run_case allow 'git checkout --force -- main && git push'       "$REPO_SW"
# - と @{-1} は、直前のブランチに戻る。
git -C "$REPO_SW" checkout -q main; git -C "$REPO_SW" checkout -q claude/x
run_case deny  'git checkout - && git push'                     "$REPO_SW"
run_case allow 'git checkout main && git pull && git checkout - && git merge main && git push' "$REPO_SW"
run_case allow 'git switch main && git pull && git switch - && git push' "$REPO_SW"
run_case allow 'git checkout main && git checkout @{-1} && git push' "$REPO_SW"
run_case deny  'git checkout - && git checkout claude/x && git checkout - && git push' "$REPO_SW"
run_case allow 'git checkout --detach && git checkout - && git push' "$REPO_SW"
run_case deny  'git checkout @{-2} && git push'                 "$REPO_SW"
run_case deny  'git switch -d main && git push origin HEAD'     "$REPO_SW"
run_case deny  'git checkout main; git checkout main; git checkout -; git push' "$REPO_SW"
run_case deny  'git checkout main; git checkout main; git checkout claude/x; git push' "$REPO_SW"
run_case allow 'git checkout main; git checkout main; git checkout claude/x && git push' "$REPO_SW"
run_case deny  'git switch -- main && git push'                 "$REPO_SW"
run_case deny  'B=main; git checkout -B "$B" && git push'       "$REPO_SW"
run_case deny  'git switch -C "$B" && git push'                 "$REPO_SW"
run_case allow 'git switch -c "$B" && git push -u origin HEAD'  "$REPO_SW"
run_case allow 'git checkout -B "feat-$B" && git push -u origin HEAD' "$REPO_SW"
run_case allow 'git switch -C "claude/$N-slug" origin/develop && git push -u origin HEAD' "$REPO_SW"
run_case allow 'git switch --force-create="claude/${N}" && git push' "$REPO_SW"
run_case deny  'git checkout -B "ma$B" && git push -u origin HEAD' "$REPO_SW"
run_case deny  'git switch -C "dev$(cat x)" && git push'        "$REPO_SW"
# 1 つのセグメントの先頭に複合コマンドの始まりが 2 つあるとき、| と || の後にあるのは外側だけである。
run_case deny  "echo x | { while read l; do cd $REPO_CO; done; git push; }" "$WT"
run_case deny  "echo x | { if true; then cd $REPO_CO; fi; git push; }"      "$WT"
run_case deny  "echo x | { for f in a; do cd $REPO_CO; done; git push; }"   "$WT"
run_case deny  "echo x | { case x in x) cd $REPO_CO;; esac; git push; }"    "$WT"
run_case deny  "echo x | { if true; then cd $WT; fi; git push; }"           "$REPO_CO"
run_case allow "echo x | { { cd $WT; }; git push; }"                       "$REPO_CO"
run_case deny  "echo x | { if true; then cd $WT; fi; git push; }; git push" "$REPO_CO"
run_case deny  "false || { if true; then cd $WT; fi; git push; }"           "$REPO_CO"
run_case allow "false || { { cd $WT; }; git push; }"                       "$REPO_CO"
run_case deny  "false || { if true; then cd $WT; fi; echo; }; git push"     "$REPO_CO"
# & で終わる並びは、途中に括弧や改行があっても、全体が子のシェルで実行される。
run_case deny  "cd $WT && (sleep 0) &
git push"                                                       "$REPO_CO"
run_case deny  "cd $WT && (git fetch) && git status &
wait; git push"                                                 "$REPO_CO"
run_case allow "cd $REPO_CO && (sleep 0) & wait; git push"      "$WT"
run_case deny  "cd $WT && ((n++)) && sleep 1 & git push"        "$REPO_CO"
run_case deny  "cd $WT && ((1)) & wait; git push"               "$REPO_CO"
run_case deny  "cd $WT && [[ \$x =~ (a|b) ]] && sleep 1 & git push" "$REPO_CO"
run_case deny  "cd $WT && a=(1 2) && echo & wait; git push"     "$REPO_CO"
run_case deny  "cd $WT &&
sleep 1 &
git push"                                                       "$REPO_CO"
run_case allow "cd $WT; (sleep 0) & git push"                   "$REPO_CO"
run_case allow "cd $WT && (sleep 0); sleep 1 & git push"        "$REPO_CO"
run_case allow "cd $WT && ((1))
sleep 1 & git push"                                             "$REPO_CO"
run_case allow "(cd $WT && (sleep 0); sleep 1 & git push)"      "$REPO_CO"
# 予約語と同じ綴りの case のパターンは、複合コマンドの始まりや終わりではない。
run_case deny  "case x in y) ;; done) ;; x) cd $WT;; esac | cat; git push" "$REPO_CO"
run_case deny  "case x in if) ;; x) cd $WT;; esac | cat; git push"         "$REPO_CO"
run_case allow "case x in y) ;; esac; cd $WT; git push"         "$REPO_CO"
run_case allow 'case $c in cd) echo;; popd) echo;; esac; git push' "$WT"
run_case deny  'case $c in cd) echo;; popd) echo;; esac; git push' "$REPO_CO"
run_case deny  "case x in x) case y in y) cd $REPO_CO;; esac;; esac; git push" "$WT"
run_case deny  'x=$(case x in x) echo;; esac); git push origin main'
run_case deny  '(case x in x) echo;; esac); git push origin main'
# 置換は、git -C の値によらず、シェルのディレクトリで展開される。
run_case deny  "git -C $WT -C \"\$(git rev-parse --show-toplevel)\" push" "$REPO_CO"
run_case deny  'git switch --force-create="$B" && git push'     "$REPO_SW"
git -C "$REPO_SW" checkout -q claude/x2 2>/dev/null || git -C "$REPO_SW" checkout -q -b claude/x2
git -C "$REPO_SW" checkout -q claude/x
run_case allow 'git checkout - && git push'                     "$REPO_SW"
run_case allow 'git checkout -f claude/x2 && git push'          "$REPO_SW"
run_case allow 'git checkout --force claude/x2 && git push'     "$REPO_SW"
run_case deny  'git checkout main || git checkout claude/x; git checkout -; git push' "$REPO_SW"
git -C "$REPO_SW" checkout -q main; git -C "$REPO_SW" checkout -q claude/x
# 切り替えた先を決められないときは拒否する。
run_case deny  'git checkout - && git push'                     "$REPO_FEAT"
run_case deny  'git switch --detach && git push origin HEAD'    "$REPO_SW"
run_case deny  'git checkout HEAD~0 && git push origin HEAD'    "$REPO_SW"
run_case deny  'git checkout "$B" && git push -u origin HEAD'   "$REPO_SW"
run_case deny  'git checkout claude/x || git checkout main; git push' "$REPO_SW"
run_case deny  'git checkout main || git checkout claude/x; git push' "$REPO_SW"
run_case deny  $'git checkout main ||\ngit checkout claude/x; git push' "$REPO_SW"
run_case deny  'git checkout main || git checkout claude/x; git checkout -; git push' "$REPO_SW"
run_case deny  'git checkout main || (git checkout claude/x); git push' "$REPO_SW"
run_case deny  'git checkout main || { git checkout claude/x; }; git push' "$REPO_SW"
run_case deny  'git checkout main || bash -c "git checkout claude/x"; git push' "$REPO_SW"
run_case deny  'git show-ref -q claude/y || { git checkout -b claude/y; }; git push -u origin HEAD' "$REPO_MAIN"
run_case allow 'git checkout claude/y || { git checkout -b claude/y && git push -u origin HEAD; }' "$REPO_MAIN"
run_case allow 'git checkout claude/y || (git checkout -b claude/y && git push -u origin HEAD)' "$REPO_MAIN"
run_case allow 'git checkout claude/x || { git checkout -b claude/x; }; git push' "$REPO_SW"
run_case deny  "true || { cd $WT; }; git push"                  "$REPO_CO"
run_case allow "true || { cd $WT && git push; }"                "$REPO_CO"
run_case deny  "true || if true; then cd $WT; fi; git push"     "$REPO_CO"
run_case deny  'true || for i in 1; do git checkout claude/x; done; git push' "$REPO_MAIN"
run_case allow "true || { echo; exit 1; }; cd $WT; if true; then { echo; }; fi; git push" "$REPO_CO"
run_case allow "true || { echo; exit 1; }; function f { echo; }; cd $WT; git push" "$REPO_CO"
run_case allow 'echo } fi; git push'                             "$REPO_SW"
run_case allow '}; fi; done; esac; git push'                    "$REPO_SW"
# 新しいブランチを作るときは、名前が変数でも main / develop にはならない(既にあるため失敗する)。
run_case allow 'git checkout -b "$B" && git push -u origin HEAD' "$REPO_DEV"
run_case allow 'git checkout main && git push origin claude/x'  "$REPO_SW"

# --- 20. ほかのコマンドを介した git push ---
run_case deny  'timeout 60 git push origin main'
run_case deny  'timeout -k 5 60 git push origin main'
run_case deny  'timeout --signal KILL 60s git push origin main'
run_case deny  'timeout --signal=KILL --foreground 60 git push origin main'
run_case deny  'timeout 60 bash -c "git push origin main"'
run_case deny  'timeout 60 gh pr merge 7'
run_case deny  '/usr/bin/timeout 60 git push --force origin claude/1-x'
run_case deny  'gtimeout 60 git push origin main'
run_case deny  'winpty git push origin main'
run_case deny  'git.exe push origin main'
run_case deny  '"/c/Program Files/Git/cmd/git.EXE" push origin main'
run_case deny  '"C:\Program Files\Git\cmd\git.exe" push origin main'
run_case deny  'gh.exe pr merge 7'
run_case deny  'bash.exe -c "git push origin main"'
run_case deny  'GIT_TRACE+=1 git push origin main'
run_case deny  'git --attr-source HEAD push origin main'
run_case deny  'nice git push origin main'
run_case deny  'nice -n 5 git push origin main'
run_case deny  'ionice -c 3 nice -n 5 git push origin main'
run_case deny  'stdbuf -oL git push origin main'
run_case deny  'stdbuf -o L git push origin main'
run_case deny  'setsid git push origin main'
run_case deny  'xargs git push origin main'
run_case deny  'echo x | xargs -n 1 -I {} git push origin main'
run_case deny  'echo x | xargs -I{} git push origin {}:main'
run_case deny  'coproc git push origin main'
run_case deny  'coproc P { git push origin main; }'
run_case deny  'exec -a x git push origin main'
run_case deny  'time -f %e git push origin main'
run_case deny  'time -p git push origin main'
run_case deny  'sudo --user root git push origin main'
run_case deny  'sudo -nu root git push origin main'
run_case deny  'sudo -uroot git push origin main'
run_case deny  'env -u FOO git push origin main'
run_case deny  'env --unset FOO git push origin main'
run_case deny  'env -S "git push origin main"'
run_case deny  'env -S"git push" origin main'
run_case deny  'env --split-string="FOO=1 git push origin main"'
run_case deny  'function f { git push origin main; }; f'
run_case deny  'function f() { git push origin main; }; f'
run_case deny  'f() { git push origin main; }; f'
run_case allow 'timeout 60 git push origin claude/1-x'
run_case allow 'timeout 60 echo git push origin main'
run_case allow 'timeout 600 npm test'
run_case allow 'nice -n 5 git status'
run_case allow 'xargs -n 1 echo git push origin main'
run_case allow 'env -S "git status" main'
run_case allow 'sudo -u git push origin main'
run_case deny  "timeout 60 git push"                            "$REPO_MAIN"
run_case allow "timeout 60 git push"                            "$REPO_FEAT"

# --- 21. シェルの -c の前のオプション ---
run_case deny  'bash -o pipefail -c "git push origin main"'
run_case deny  'bash -euo pipefail -c "git push origin main"'
run_case deny  'bash -oc pipefail "git push origin main"'
run_case deny  'bash -c -e "git push origin main"'
run_case deny  'bash -c -- "git push origin main"'
run_case deny  'bash -ceu "git push origin main"'
run_case deny  'bash --rcfile x -c "git push origin main"'
run_case deny  'bash --norc --noprofile -c "git push origin main"'
run_case deny  'bash +x -c "git push origin main"'
run_case deny  'bash +o posix -O extglob -c "git push origin main"'
run_case deny  'zsh -o errexit -c "git push origin main"'
run_case deny  'timeout 60 bash -eo pipefail -c "git status && git push origin main"'
run_case allow 'bash -o pipefail -c "git push origin claude/1-x"'
run_case allow 'bash -c "echo hi" git push origin main'
run_case allow 'bash -o pipefail x.sh -c "git push origin main"'
run_case allow 'bash x.sh -c "git push origin main"'

# --- 22. 二重引用符の中のコマンド置換 ---
run_case deny  'out="$(git push origin main 2>&1)"; echo "$out"'
run_case deny  'echo "`git push origin main`"'
run_case deny  'echo "a $(echo "b $(git push origin main)")"'
run_case deny  'echo "$(echo ")"; git push origin main)"'
run_case allow 'echo "$(echo \")\"; git push origin main)"'
run_case deny  'echo "$( (cd x; git push origin main) )"'
run_case deny  "echo \"\$(cd $REPO_CO && git push)\""           "$WT"
run_case deny  'git commit -m "$(gh pr merge 7)"'
run_case deny  'echo "${x:-$(git push origin main)}"'
# 置換の後のコマンドも判定する。
run_case deny  'echo "$(echo ")")"; git push origin main'
run_case deny  'echo "$(echo "x y")" && git push origin main'
run_case deny  $'echo "$((1<<2))"\ngit push origin main\n2'
run_case deny  'echo "`echo \"x\"`"; git push origin main'
run_case deny  'echo "$(echo"; git push origin main'
run_case deny  $'x="$(bash <<\'EOF\'\necho don\'t\nEOF\n)"; git push origin main'
# 本文に対にならない引用符と括弧があるヒアドキュメントでも、置換の終わりを取り違えない。
run_case allow $'git commit -m "$(cat <<\'EOF\'\nfix: don\'t (see "x"\ngit push origin main\nEOF\n)" && git push -u origin claude/1-x'
run_case deny  $'git commit -m "$(cat <<\'EOF\'\nfix: don\'t (see "x"\nEOF\n)" && git push origin main'
# 展開されない文字列は判定しない。
run_case allow "echo '\$(git push origin main)'"
run_case allow 'echo "\$(git push origin main)"'
run_case allow 'echo "\`git push origin main\`"'
run_case allow 'echo "$(echo git push origin main)"'
run_case allow 'echo "$(git log -1)" "$((1 + 2))"'
# 現在ブランチの名前を出力する置換は、HEAD と同じに扱う。
run_case deny  'git push -u origin "$(git branch --show-current)"'     "$REPO_MAIN"
run_case deny  'git push origin $(git rev-parse --abbrev-ref HEAD)'    "$REPO_DEV"
run_case deny  'git push origin `git symbolic-ref --short HEAD`'       "$REPO_MAIN"
run_case deny  'git push origin "HEAD:refs/heads/$(git branch --show-current)"' "$REPO_MAIN"
run_case deny  "git -C $WT push origin \"\$(git branch --show-current)\"" "$REPO_CO"
run_case deny  'cd "$X" && git push origin "$(git branch --show-current)"' "$REPO_FEAT"
run_case allow 'git push -u origin "$(git branch --show-current)"'     "$REPO_FEAT"
run_case allow 'git push origin $(git rev-parse --abbrev-ref HEAD) 2>&1 | tail -2' "$REPO_FEAT"
# 語の途中と、語の後ろにコマンド置換があっても、同じコマンドの引数として判定する。
run_case deny  'git -C $(git rev-parse --show-toplevel) push origin main'
LONG="$(printf '%5000s' '' | tr ' ' x)"
run_case deny  "cat > f <<'EOF'
$LONG
a
$LONG
EOF
git push origin main"
run_case allow "cat > f <<'EOF'
$LONG
git push origin main
$LONG
EOF
git push origin claude/1-x"
run_case deny  "cat > f <<EOF
$LONG \\
EOF
x \\\\\\
\\
EOF
git push origin main
EOF
git push origin main"
run_case allow "cat > f <<EOF
$LONG \\
EOF
git push origin main
EOF"
run_case deny  'git push $(git remote) main'
run_case deny  'git push `git remote` main'
run_case deny  'timeout $(echo 60) git push origin main'
run_case deny  'git push origin HEAD v1.0'                      "$REPO_MAIN"
run_case allow 'git push origin HEAD v1.0'                      "$REPO_FEAT"
# case のパターンの ) は、置換の終わりではない。
run_case deny  'echo "$(case x in a) echo 1;; x) git push origin main;; esac)"'
run_case deny  'x=$(case x in (a) echo 1;; x) echo ")";; esac); git push origin main'
run_case allow 'x="$(case x in a) echo 1;; esac)"; echo "git push origin main"'
# シェルが標準入力から読むヒアストリングとプロセス置換を判定する。
run_case deny  'bash <<< "git push origin main"'
run_case deny  'bash <(echo x; git push origin main)'
run_case deny  $'bash < <(cat <<\'EOF\'\ngit push origin main\nEOF\n)'
run_case deny  $'source <(cat <<\'EOF\'\ngit push origin main\nEOF\n)'
run_case deny  $'bash <(cat <<\'EOF\'\ngit push origin main\nEOF\n)'
run_case allow 'cat <<< "git push origin main"'
# 引用しない区切り語の本文は、\$ と \` のエスケープが外れてからシェルへ渡る。
run_case deny  $'bash <<EOF\necho "\\$(git push origin main)"\nEOF'
run_case deny  $'bash <<EOF\necho \'$(git push origin main)\'\nEOF'
run_case allow $'bash <<\'EOF\'\necho "\\$(git push origin main)"\nEOF'
# 置換の中では、終端の語の直後の ) もヒアドキュメントを終える。
run_case deny  $'x="$(cat <<EOF\nabc\nEOF)"\ngit push origin main'
run_case allow $'x="$(cat <<EOF\ngit push origin main\nEOF)"\necho x'
# シェルへ渡すヒアドキュメントの本文の引用符は、終端行の後に及ばない。
run_case deny  $'bash <<\'EOF\'\necho don\'t\nEOF\ngit push origin main'

# --- 23. リダイレクト ---
run_case deny  '2>/dev/null git push origin main'
run_case deny  '>/tmp/log git push origin main'
run_case deny  '> /tmp/log 2>&1 git push origin main'
run_case deny  '</dev/null git push origin main'
run_case deny  'git push 2>&1 origin main'
run_case deny  'git push >&2 origin main'
run_case deny  'git push &>/tmp/log origin main'
run_case deny  'git push &>> /tmp/log origin main'
run_case deny  'git push >| /tmp/log origin main'
run_case deny  'git push {fd}>/tmp/log origin main'
run_case deny  'git 2>/dev/null push origin main'
run_case deny  'git push origin main>/dev/null'
run_case deny  'git push origin main 2>&1 | tail -3'
run_case deny  'git push origin main 2>&-'
run_case deny  'echo x >&2; git push origin main'
run_case deny  'echo x >&2 && git push origin main &'
run_case deny  'sleep 1 & git push origin main'
run_case deny  'diff <(git push origin main) x'
run_case deny  '(( 2 > 1 )) && git push origin main'
run_case deny  'git push --force 2>&1 origin claude/1-x'
run_case allow 'git push origin claude/1-x > main'
run_case allow 'git push origin claude/1-x >main 2>&1'
run_case allow 'git push origin claude/1-x 2>&1 | tee main'
run_case allow 'git push 2>&1 origin claude/1-x'                "$REPO_MAIN"
run_case deny  'git push 2>&1 origin'                           "$REPO_MAIN"
run_case allow 'git push 2>&1 | tail -3'                        "$REPO_FEAT"
run_case allow 'echo "git > push" origin main'

# --- 24. $'...' と ${...} ---
run_case deny  $'git commit -m $\'fix: don\\\'t crash\' && git push' "$REPO_MAIN"
run_case deny  $'git commit -m $\'it\\\'s\' && git push origin HEAD:main'
run_case deny  $'gh pr create -t $\'don\\\'t\' -b x && gh pr merge 5'
run_case deny  $'bash -c $\'git push origin HEAD:main\''
run_case deny  $'bash -c $\'git status\\ngit push origin main\''
run_case deny  $'git push origin HEAD:$\'main\''
run_case deny  'git push origin $"main"'
run_case deny  $'echo $\'a\\\\\'; git push origin main'
run_case allow $'git commit -m $\'a\\\'; git push origin main\''
run_case deny  $'bash -c $\'git status;\\tgit push origin main\''
run_case allow $'git push origin $\'ma\\in\''
run_case deny  $'echo `echo it\\\'s; git push origin main`'
run_case deny  $'echo `echo \\"; git push origin main #\\"`'
run_case deny  $'echo `echo \\# x; git push origin main`'
run_case allow $'echo `echo a\\; git push origin main`'
run_case allow $'echo `echo a\\| git push origin main`'
run_case deny  $'echo `echo \\`git push origin main\\``'
run_case allow $'echo `echo \\\\`git push origin main\\\\``'
run_case deny  $'cat <<EOF\n`echo \\"; git push origin main #\\"`\nEOF'
run_case allow $'cat <<EOF\n`echo a\\; git push origin main`\nEOF'
run_case deny  $'cat <<EOF\ncost $5 $\n$(git push origin main)\nEOF'
run_case deny  $'cat <<$\'E\'\nx\nE\ngit push origin main'
run_case deny  $'cat <<$"E"\nx\nE\ngit push origin main'
run_case deny  'echo $${a; git push origin main; echo }'
run_case allow 'echo "$$(git push origin main)"'
run_case deny  'echo "$$"; git push origin main'
run_case deny  $'echo "${v:-${w:-it\'s}}"; git push origin main'
run_case deny  $'echo "${v#${w:-it\'s}}"; git push origin main'
run_case allow $'git commit -m $\'fix: don\\\'t\' && git push -u origin claude/1-x'
run_case deny  $'echo "$\'"; git push origin main; echo "\'"'
run_case deny  'v=${v%% #*}; git push origin main'
run_case deny  'echo ${v/ #/} && git push origin main'
run_case deny  "(cd $REPO_CO && n=\${v%)} && git push)"         "$WT"
run_case deny  'echo ${v//(/[}; git push origin main'
run_case deny  $'echo "${v//\'"\'/}"; git push origin main'
run_case deny  $'echo "${v:-it\'s}"; git push origin main'
run_case deny  'echo "${v:-"a b"}"; git push origin main'
run_case deny  'echo ${v:-${w:-"}"}}; git push origin main'
run_case deny  'echo ${v:-`git push origin main`}'
run_case deny  $'echo "${v%\'}\'*}"; git push origin main'
run_case deny  'echo ${#v} $# ${v#x}; git push origin main'
run_case deny  $'awk \'{print "${"}\'; git push origin main'
run_case deny  'git push origin ${x:-a b}:main'
run_case allow 'echo ${v:-; git push origin main}'
run_case allow $'echo "${v//\'"\'/}"; echo "git push origin main"'
run_case allow $'x="${v//\'"\'/\\\\\\"}"; git commit -m "git push origin main"; git push -u origin claude/1-x'

# --- 25. 宛先の * と入れ子のブレース展開 ---
run_case deny  "git push origin 'refs/heads/m*:refs/heads/m*'"
run_case deny  "git push origin 'refs/heads/dev*'"
run_case deny  'git push origin HEAD:{a,{main,b}}'
run_case deny  'git push origin HEAD:{m,x}ai{n,y}'
run_case allow "git push origin 'refs/heads/claude/1-*:refs/heads/claude/1-*'"
run_case allow "git push origin 'refs/heads/main*:refs/heads/claude/1-*'"
run_case allow 'git push origin claude/{1,2}-{x,y}'
run_case deny  'git push origin HEAD:{x,m}{b,a}{y,in}'

# --- 26. 長いコマンド ---
# 行数と文字数に比例する時間で終わる(遅い実行環境でも、実際の時間の数倍の余裕がある)。
long=$(for ((k = 0; k < 4000; k++)); do echo "line $k: push"; done)
SECONDS=0
run_case deny  "cat > /tmp/x <<'EOF'"$'\n'"$long"$'\nEOF\ngit push origin main'
run_case deny  "python3 -c '${long:0:20000}'; git push origin main"
run_case deny  "${long:0:20000}"$'\ngit push origin main'
wide=$(printf '%3000s' '' | tr ' ' x)
run_case deny  "cat > /tmp/x <<EOF"$'\n'"$wide"$'\n'"$long"$'\nEOF\ngit push origin main'
[ "$SECONDS" -lt 30 ] && record 1 "長いコマンド 4 件が 30 秒未満" || record 0 "長いコマンド 4 件に ${SECONDS} 秒"
# 行の終わりと終端行が、分けて読む長さ(2048)の境目の前後にあるとき。
for k in 2045 2046 2047 2048 2049; do
  pad=$(printf "%${k}s" '' | tr ' ' x)
  run_case deny  "cat <<'EOF'"$'\n'"$pad"$'\nEOF\ngit push origin main'
  run_case allow "cat <<'EOF'"$'\n'"$pad"$'\ngit push origin main\nEOF'
done

# --- 23. 空の文字列になりうる置換と変数で始まるコマンド ---
# 置換や変数が空なら、後の語がコマンドとして実行される。
run_case deny  '$(true) git push origin main'
run_case deny  '`true` git push origin main'
run_case deny  '"$(true)" git push origin main'
run_case deny  '$(true)$(true) git push origin main'
run_case deny  '$(true) $(true) git push origin main'
run_case deny  '$(true)git push origin main'
run_case deny  'g$(true)it push origin main'
run_case deny  'env $(echo) git push origin main'
run_case deny  '$(true) env git push origin main'
run_case deny  'sudo $OPTS git push origin main'
run_case deny  'timeout $(echo 5) git push origin main'
run_case deny  'timeout $OPTS 5 git push origin main'
run_case deny  '$EMPTY git push origin main'
run_case deny  '${EMPTY} git push origin main'
run_case deny  '${EMPTY:-$(true)} git push origin main'
run_case deny  '"$@" git push origin main'
run_case deny  '"${PRE[@]}" git push origin main'
run_case deny  'FOO=1 $(true) git push origin main'
run_case deny  'if $(true) git push origin main; then echo; fi'
run_case deny  '$(true) git push --force origin claude/x'
run_case deny  '$(true) git push origin --delete claude/x'
run_case deny  '$(true) git push --mirror'
run_case deny  '$(true) git push'                               "$REPO_MAIN"
run_case deny  '$(true) gh pr merge 1'
run_case deny  '$(true) gh api -X PUT repos/o/r/pulls/1/merge'
run_case deny  '$(true) gh api -X DELETE repos/o/r/git/refs/heads/main'
run_case deny  '$(true) jj git push --all'
run_case deny  '$(true) bash -c "git push origin main"'
run_case deny  $'$(true) bash <<EOF\ngit push origin main\nEOF'
run_case deny  '$(true) eval "git push origin main"'
run_case deny  'echo "$($(true) git push origin main)"'
run_case allow '$(true) git push origin claude/1-x'
run_case allow '$(true) git push'                               "$REPO_FEAT"
run_case allow '$(true) echo git push origin main'
run_case allow '$RUNNER echo git push origin main'
run_case allow 'echo $(true) git push origin main'
run_case allow '$$ git push origin main'
run_case allow "'\$(true)' git push origin main"
run_case allow '\$EMPTY git push origin main'
# 空でなければ、後の cd と git switch は引数で、実行されない。
run_case deny  "\$RUNNER cd $WT && git push"                    "$REPO_CO"
run_case deny  "\$RUNNER cd $REPO_CO && git push"               "$WT"
run_case deny  '$(true) git switch claude/x && git push'        "$REPO_MAIN"
run_case deny  '$(true) git checkout main && git push'          "$REPO_SW"
run_case allow '$X case; (git push)'                            "$REPO_FEAT"

# --- 24. 失敗した、または実行されなかった cd と切り替え ---
git -C "$REPO_SW" checkout -q main
# 既にあるブランチの作成と、ないブランチへの切り替えは失敗し、main に残る。
for SEP in '; ' $'\n' ' || true; ' ' & wait; ' ' | cat; ' ' && git status; '; do
  run_case deny  "git checkout -b claude/x${SEP}git push"       "$REPO_SW"
  run_case deny  "git switch -c claude/x${SEP}git push"         "$REPO_SW"
  run_case deny  "git switch claude/none${SEP}git push"         "$REPO_SW"
  run_case deny  "git checkout claude/x${SEP}git push -u origin HEAD" "$REPO_SW"
done
run_case allow 'git checkout -b claude/x && git push'           "$REPO_SW"
run_case allow 'git checkout claude/x && git push'              "$REPO_SW"
run_case allow 'git checkout claude/x && git add . && git commit -m x && git push -u origin HEAD' "$REPO_SW"
run_case deny  'git checkout claude/x && git add . && git commit -m x; git push -u origin HEAD' "$REPO_SW"
run_case allow 'git checkout claude/x; git push origin claude/x' "$REPO_SW"
run_case deny  'git checkout claude/x || git push'              "$REPO_SW"
run_case deny  '! git checkout claude/x && git push'            "$REPO_SW"
run_case allow '! git checkout claude/x || git push'            "$REPO_SW"
# 失敗したときに終わるもの。
run_case allow 'git checkout claude/x || exit 1; git push'      "$REPO_SW"
run_case allow $'git checkout claude/x || exit 1\ngit push'     "$REPO_SW"
run_case allow 'git checkout claude/x || { echo; exit 1; }; git push' "$REPO_SW"
run_case allow 'if ! git checkout claude/x; then exit 1; fi; git push' "$REPO_SW"
run_case deny  '(git checkout claude/x || exit 1); git push'    "$REPO_SW"
run_case deny  '{ git checkout claude/x || exit 1; } | cat; git push' "$REPO_SW"
run_case deny  '{ git checkout claude/x || exit 1; } & wait; git push' "$REPO_SW"
run_case deny  'bash -c "git checkout claude/x || exit 1"; git push' "$REPO_SW"
run_case deny  'x=$(git checkout claude/x || exit 1); git push' "$REPO_SW"
run_case deny  'f() { exit 1; }; git push'                      "$REPO_SW"
run_case deny  $'exit_if() { exit 1; }\ngit push'               "$REPO_SW"
run_case deny  'coproc { exit; }; git push'                     "$REPO_SW"
run_case deny  'git checkout claude/x || $RUN exit; git push'   "$REPO_SW"
run_case deny  $'bash <<EOF; exit\ngit push\nEOF'               "$REPO_SW"
# まだないブランチを作るだけのものは、失敗するとは考えにくい。
run_case allow 'git checkout -b claude/new; git push -u origin HEAD' "$REPO_SW"
run_case allow $'git switch -q -c claude/new\ngit push -u origin HEAD' "$REPO_SW"
run_case deny  'git checkout -b claude/new origin/none; git push' "$REPO_SW"
run_case deny  'git checkout -b claude/new; git checkout main; git checkout -b claude/new; git push' "$REPO_SW"
run_case deny  'git checkout -b claude/x/y; git push'           "$REPO_SW"
run_case deny  'git checkout -b claude; git push'               "$REPO_SW"
run_case deny  'git checkout -b claude/a..b; git push'          "$REPO_SW"
run_case deny  'git checkout -b "$B"; git push'                 "$REPO_SW"
run_case deny  'git checkout -b claude/new || git push'         "$REPO_SW"
# 条件とループの中、&& の後のものは、実行されないことがある。
for CHANGE in 'git checkout claude/x' "cd $WT"; do
  run_case deny  "false && $CHANGE; git push"                   "$REPO_SW"
  run_case deny  "if false; then $CHANGE; fi; git push"         "$REPO_SW"
  run_case deny  "if false; then $CHANGE; else git push; fi"    "$REPO_SW"
  run_case deny  "if false; then echo; elif false; then $CHANGE; fi; git push" "$REPO_SW"
  run_case deny  "for f in; do $CHANGE; done; git push"         "$REPO_SW"
  run_case deny  "while false; do $CHANGE; done; git push"      "$REPO_SW"
  run_case deny  "until true; do $CHANGE; done; git push"       "$REPO_SW"
  run_case deny  "case x in y) $CHANGE;; esac; git push"        "$REPO_SW"
  run_case deny  "case x in y) $CHANGE;; x) git push;; esac"    "$REPO_SW"
  run_case deny  "case x in (y) $CHANGE;; (x) git push;; esac"  "$REPO_SW"
  run_case deny  "f() { $CHANGE; }; git push"                   "$REPO_SW"
  run_case deny  "f()"$'\n'"{ $CHANGE; }; git push"             "$REPO_SW"
  run_case deny  "function f { $CHANGE; }; git push"            "$REPO_SW"
  run_case allow "if true; then $CHANGE && git push; fi"        "$REPO_SW"
  run_case allow "if $CHANGE; then git push; fi"                "$REPO_SW"
  run_case allow "if false; then $CHANGE; else $CHANGE; fi && git push" "$WT"
  run_case allow "{ $CHANGE; } && git push"                     "$REPO_SW"
  run_case allow "false && $CHANGE; git push"                   "$WT"
done
run_case deny  'if git checkout claude/x; then echo; else git push; fi' "$REPO_SW"
run_case deny  'until git checkout claude/x; do git push; done' "$REPO_SW"
run_case allow 'while git checkout claude/x; do git push; done' "$REPO_SW"
run_case allow "if true; then cd $WT; else cd $TMP/w45; fi; git push" "$REPO_SW"
# 状態の数が多すぎるときは、決められないものとして拒否する。
MANY=""
for N in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17; do MANY+="git switch claude/m$N; "; done
run_case deny  "${MANY}git push"                                "$REPO_FEAT"
run_case allow "${MANY}git push origin claude/x"                "$REPO_FEAT"

# --- 25. ブランチを変えない git checkout -p と --pathspec-from-file ---
run_case deny  'git checkout -p claude/x && git push'           "$REPO_SW"
run_case deny  'git checkout --patch claude/x && git push'      "$REPO_SW"
run_case deny  'git checkout --pat claude/x && git push'        "$REPO_SW"
run_case deny  'git checkout -qp claude/x && git push'          "$REPO_SW"
run_case deny  'git checkout claude/x --pathspec-from-file=list && git push' "$REPO_SW"
run_case deny  'git checkout --pathspec-from-file list claude/x && git push' "$REPO_SW"
run_case allow 'git checkout -p main && git push'               "$REPO_FEAT"

# --- 26. bash 5.3 のコマンドの置換 ${ コマンド; } と ${| コマンド; } ---
run_case deny  'echo ${ git push origin main; }'
run_case deny  'echo ${ :; git push origin main; }'
run_case deny  'echo "${ :; git push origin main; }"'
run_case deny  'echo ${| git push origin main; }'
run_case deny  $'echo ${\ngit push origin main\n}'
run_case deny  $'echo ${\tgit push origin main; }'
run_case deny  'echo "${x:-${ git push origin main; }}"'
run_case deny  'echo ${ { echo; }; if true; then git push origin main; fi; }'
run_case deny  'echo ${ echo a; }b; git push origin main'
run_case deny  '${ true; } git push origin main'
run_case deny  $'cat <<EOF\n${ git push origin main; }\nEOF'
run_case deny  "echo \${ cd $REPO_CO; }; git push"              "$WT"
run_case deny  'echo ${ git push origin main'
run_case allow 'echo ${ git push origin claude/1-x; } main'
run_case allow 'echo "${ echo "}"; }" git push origin main'
run_case allow $'cat <<\'EOF\'\n${ git push origin main; }\nEOF'
run_case allow "echo '\${ git push origin main; }'"

# --- 27. 算術式の判定と、かかる時間 ---
run_case deny  'echo $(( (1) + $((2)) )); git push origin main'
run_case deny  'echo $((echo a); git push origin main)'
run_case deny  '((echo a); git push origin main)'
run_case allow 'echo $(( (1) + $((2)) )); git push origin claude/x'
# 閉じていない $(( が多くても、時間が長さの 2 乗に比例しない(以前は 1,000 個で 20 秒を超えた)。
UNCLOSED="$(printf '%2000s' '' | sed 's/ /$(( /g')"
START=$SECONDS
run_case deny  "git push origin main; echo $UNCLOSED"
run_case deny  "echo $UNCLOSED git push origin main"
if [ $((SECONDS - START)) -le 20 ]; then record 1 "[time] 閉じていない \$(( が 2,000 個"; else record 0 "[time] 閉じていない \$(( が 2,000 個: $((SECONDS - START)) 秒"; fi

# --- 28. exit の及ぶ範囲と、複合コマンドの読み方 ---
# 実行されないか、シェルを終えない exit の後の push を、実行されないものとして扱わない。
run_case deny  $'case "$1" in\n  r)\n    git fetch;\n    [ -n "$V" ] || { echo; exit 1; }\n    git push\n    ;;\nesac' "$REPO_CO"
run_case deny  $'case "$1" in\n  r)\n    git fetch;\n    if [ -n "$V" ]; then exit 1; fi\n    git push\n    ;;\nesac' "$REPO_CO"
run_case deny  $'case x in x) for ((i=0;;i++)); do { exit; }; done ;; esac\ngit push' "$REPO_CO"
run_case deny  $'case x in\nx) { }\n{ false && exit; }\ngit push ;;\nesac' "$REPO_CO"
run_case deny  $'function die\n{\n  echo; exit 1\n}\ntest -f x || die\ngit push' "$REPO_CO"
run_case deny  $'for i in 1; do function die\n{\n  exit 1\n}; done; git push' "$REPO_CO"
run_case deny  $'die()\n{\n  exit 1\n}\ntest -f x || die\ngit push'  "$REPO_CO"
run_case deny  'command -v exit >/dev/null; git push'           "$REPO_CO"
run_case deny  'command -V exit; git push'                      "$REPO_CO"
run_case deny  'exit --help; git push'                          "$REPO_CO"
run_case deny  '(( exit = 1 )); git push'                       "$REPO_CO"
run_case deny  'n=$(( exit + 1 )); git push'                    "$REPO_CO"
run_case deny  '{ (( done )); git switch claude/x; }; git push' "$REPO_SW"
run_case deny  'x=({ }); git push origin main'                  "$REPO_CO"
run_case deny  "bash -c '{ }'; git push origin main"            "$REPO_CO"
run_case deny  '( test -f x && exit 0; ls | wc -l; git switch claude/x ) && git push' "$REPO_SW"
run_case deny  '( test -f x && exit 0; sleep 1 & git switch claude/x ) && git push' "$REPO_SW"
run_case deny  '{ test -f x && exit 0; git switch claude/x; } | cat; git push' "$REPO_SW"
# 失敗した cd の後の切り替えは、移らなかったディレクトリのブランチを変える。
run_case deny  'cd nodir || git switch develop & git push'      "$REPO_SW"
run_case deny  '(cd nodir || git switch main); git push'        "$REPO_FEAT"
run_case deny  '(cd "$NODIR" || git switch main); git push'     "$REPO_FEAT"
run_case deny  'pushd "$D" && ls; popd; git push'                "$REPO_CO"
run_case deny  'pushd "$D"; git push'                           "$REPO_FEAT"
run_case deny  "pushd nodir; cd $REPO_CO; popd; git push"       "$REPO_FEAT"
run_case deny  "pushd nodir; cd $REPO_CO; pushd; git push"      "$REPO_FEAT"
# ( ) と (( )) の直後に区切りなしで続く then、do、} でも、サブシェルの中の cd と exit は外に及ばない。
run_case deny  "if (cd $WT && git diff --quiet) then git push; fi" "$REPO_CO"
run_case deny  "if (cd $WT) then :; else git push; fi"          "$REPO_CO"
run_case deny  "while (cd $WT) do git push; break; done"        "$REPO_CO"
run_case deny  "{ echo; (cd $WT && make) } && git push"         "$REPO_CO"
run_case deny  "{ (cd $WT) }; git push"                         "$REPO_CO"
run_case deny  "echo \${ (cd $WT) }; git push"                  "$REPO_CO"
run_case deny  'git switch claude/x || { (exit 1) }; git push'  "$REPO_SW"
run_case deny  'if git switch claude/x && (( 1 )) then :; else git push; fi' "$REPO_SW"
run_case allow "if (cd $REPO_CO) then git push; fi"             "$WT"
# ループと関数を break、continue、return で終えたときの状態を、後の exit で失わない。
run_case deny  $'for i in 1 2; do\n  if git switch main; then break; fi\n  echo; exit 1\ndone\ngit push' "$REPO_FEAT"
run_case deny  'while true; do git switch main && break; exit 1; done; git push' "$REPO_FEAT"
run_case deny  'for x in 1; do git switch main; continue; exit 1; done; git push' "$REPO_FEAT"
run_case deny  'for x in 1; do for y in 1; do git switch main && break 2; done; exit 1; done; git push' "$REPO_FEAT"
run_case deny  'f() { git switch main && return; exit 1; }; f; git push' "$REPO_FEAT"
run_case allow 'for i in 1 2; do git switch claude/x && break; exit 1; done && git push' "$WT"
run_case allow 'git switch claude/x || exit "$(( 1 ))"; git push' "$REPO_SW"
run_case deny  'git checkout -b claude/n HEAD HEAD; git push'   "$REPO_SW"
# シェルが実行するヒアドキュメントの中の切り替えは、複合コマンドなどの最後にあっても、後の push に及ぶ。
H=$'bash <<EOF\ngit switch main\nEOF\n'
run_case deny  "( $H); git push"                                "$REPO_FEAT"
run_case deny  "{ $H}; git push"                                "$REPO_FEAT"
run_case deny  "if ${H}then git push; fi"                       "$REPO_FEAT"
run_case deny  "while ${H}do git push; break; done"             "$REPO_FEAT"
run_case deny  "bash -c '$H'; git push"                         "$REPO_FEAT"
run_case deny  "x=\$($H); git push"                             "$REPO_FEAT"
run_case deny  $'( cat <<EOF\n$(git switch main)\nEOF\n); git push' "$REPO_FEAT"
run_case deny  $'bash <<EOF && git push\ngit switch main\nEOF'  "$REPO_FEAT"
run_case deny  $'true && bash <<EOF &&\ngit switch main\nEOF\ngit push' "$REPO_FEAT"
run_case deny  $'false && bash <<EOF\ngit switch -c claude/n\nEOF\ngit push' "$REPO_SW"
run_case deny  $'bash <<EOF && bash -c "git push"\ngit switch main\nEOF' "$REPO_FEAT"
run_case deny  $'bash <<EOF; echo $(git push)\ngit switch main\nEOF' "$REPO_FEAT"
run_case deny  $'bash <<A && git push && bash <<B\ngit switch main\nA\necho\nB' "$REPO_FEAT"
run_case allow $'git push && bash <<EOF\ngit switch main\nEOF'  "$REPO_FEAT"
run_case allow $'git push -u origin HEAD && gh pr create --body-file - <<EOF\nRun `git switch main` first\nEOF' "$REPO_FEAT"
run_case allow $'bash <<EOF && git push\necho; cd /\nEOF'       "$REPO_FEAT"
run_case allow $'git commit -F - <<EOF && git push\ngit switch main\nEOF' "$REPO_FEAT"
# 呼び出していない関数の本体の exit と、* の分岐がある case。
run_case deny  'f() if ! git switch claude/x; then exit 1; fi; git push' "$REPO_SW"
run_case deny  'f() while true; do exit 1; done; git push'      "$REPO_CO"
run_case allow 'case "$1" in a|b) git switch claude/x || exit 1;; *) git switch claude/x || exit 1;; esac; git push' "$REPO_SW"
run_case allow $'case "$1" in\na) git switch claude/x || exit 1\n;;\n*)\n  echo usage; exit 2\nesac\ngit push' "$REPO_SW"
run_case deny  'case "$1" in a) git switch claude/x || exit 1;; "*") exit 1;; esac; git push' "$REPO_SW"
run_case deny  'case "$1" in a) git switch claude/x || exit 1;; \*) exit 1;; esac; git push' "$REPO_SW"
run_case deny  'case "$1" in a) git switch claude/x || exit 1;; b*) exit 1;; esac; git push' "$REPO_SW"
run_case deny  'case "$1" in a) git switch claude/x;; *) ;; esac; git push' "$REPO_SW"
# ファイルの取り出しは失敗しうる。失敗した側の push は、現在ブランチで判定する。
run_case allow 'if git checkout -q main -- f.txt; then echo; else git push; fi' "$REPO_FEAT"
run_case deny  'if git checkout -q main -- f.txt; then echo; else git push; fi' "$REPO_SW"
# 空の配列の代入は関数の定義ではないため、次の複合コマンドは実行される。
run_case allow $'args=()\nif true; then git switch -c claude/q1; else git switch -c claude/q2; fi\ngit push -u origin HEAD' "$REPO_SW"
run_case deny  $'args ()\nif true; then git switch -c claude/q1; else git switch -c claude/q2; fi\ngit push -u origin HEAD' "$REPO_SW"
# 実行されないと読んだ push も、読み違えに備えて拒否する。
run_case deny  'exit 1; git push'                               "$REPO_CO"
# || exit は、後にパイプ、サブシェル、& があっても働く。
for AFTER in 'git log | head -3' '(echo a)' 'sleep 1 &' '{ echo | cat; }' 'echo $(ls | wc -l)' 'if true; then ls | cat; fi' '(exit 1)' 'f() { ls | cat; }'; do
  SEP='; '; [[ "$AFTER" != *'&' ]] || SEP=' '
  run_case allow "git switch claude/x || exit 1; $AFTER${SEP}git push" "$REPO_SW"
  run_case allow "git switch claude/x || exit 1"$'\n'"$AFTER"$'\n'"git push -u origin HEAD" "$REPO_SW"
  run_case deny  "git switch claude/x; $AFTER${SEP}git push"    "$REPO_SW"
done
run_case allow "{ git switch claude/x || exit 1; }; ls | cat; git push" "$REPO_SW"
run_case allow "cd $WT || exit 1; ls | wc -l; git push"         "$REPO_CO"
# 複合コマンドの終わりの直後には、区切りなしで次の語を書ける。
run_case deny  'until { git switch claude/x; } do git push; break; done' "$REPO_SW"
run_case allow 'while { git switch claude/x; } do git push; done' "$REPO_SW"
run_case deny  '{ { git switch claude/x; } } ; git push'        "$REPO_SW"
run_case deny  'if { false; } then git switch claude/x; fi; git push' "$REPO_SW"
run_case deny  'echo ${ { git push origin main; } }'            "$REPO_CO"
# ブランチを作るだけのものは成功するものとして扱う。そのコマンドにないオプションでは扱わない。
for NEW in 'checkout -qb claude/n' 'checkout -b claude/n HEAD' 'checkout -bclaude/n' 'switch -qc claude/n' 'switch --create=claude/n' 'switch -cclaude/n' 'switch --create claude/n @'; do
  run_case allow "git $NEW; git push -u origin HEAD"            "$REPO_SW"
done
for NEW in 'switch -b claude/n' 'checkout -c claude/n' 'checkout --create claude/n' 'checkout -b claude/n origin/develop' 'checkout -qb claude/x'; do
  run_case deny  "git $NEW; git push"                           "$REPO_SW"
done
run_case deny  'git switch --p main; git push'                  "$REPO_FEAT"

echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
