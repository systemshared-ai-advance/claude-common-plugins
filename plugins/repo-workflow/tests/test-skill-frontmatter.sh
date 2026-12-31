#!/usr/bin/env bash
# 全プラグインのスキル、エージェント、コマンドの frontmatter に、YAML で値が途中で切れる書き方や、
# 読めなくなる書き方がないことを確かめる。
# 実行: bash plugins/repo-workflow/tests/test-skill-frontmatter.sh（bash 3.2 以降だけで動く）
#
# 対象: plugins/*/skills/*/SKILL.md、plugins/*/agents/*.md、plugins/*/commands/*.md の、最初の 2 つの --- の行の間。
# 引用符で囲んでいない最上位のキーの値（次の行へ続く部分を含む）に、次のどちらかがあれば失敗にする。
#   - 空白かタブの直後の #。YAML ではコメントの始まりになり、値の残りが失われる（意図したコメントも書かない）。
#   - 直後が空白、タブ、行末のどれかである : 。YAML ではキーと値の区切りになり、パーサーが誤りにする。
# 引用符で始まる値、ブロックの値（| と >）、フローの値（[ と {）、入れ子の値（一覧と、キーと値の組）は調べない。
# YAML の書き誤りの全部を見つけるものではない。
set -uo pipefail
# 判定する文字は ASCII だけなので、バイト単位で扱う（空白の扱いをロケールで変えない）。
export LC_ALL=C

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
RE_KEY=$'^([A-Za-z0-9_-]+):([ \t].*)?$'
RE_NESTED=$'^[ \t]+(-|[A-Za-z0-9_-]+:)([ \t]|$)'
PASS=0
FAIL=0

pass() { PASS=$((PASS + 1)); echo "PASS $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }

# find_problems: 標準入力のファイルの frontmatter を調べ、問題を 1 行に 1 件ずつ出力する。
# 問題がなければ何も出力しない。
find_problems() {
  local line text rest key="" plain=0 empty=0 n=0
  while IFS= read -r line || [ -n "${line}" ]; do
    n=$((n + 1))
    line="${line%$'\r'}"
    if [ "${n}" -eq 1 ]; then
      if [ "${line}" != "---" ]; then echo "1 行目が --- でない"; return 0; fi
      continue
    fi
    if [ "${line}" = "---" ]; then return 0; fi
    if [[ "${line}" =~ ${RE_KEY} ]]; then
      # text は : の直後の空白を含む（値が # で始まるときも見つけるため）。
      key="${BASH_REMATCH[1]}" text="${BASH_REMATCH[2]}"
      rest="${text#"${text%%[!$' \t']*}"}"
      # empty は、値がまだ始まっていない（次の行から始まりうる）ことを表す。
      empty=0
      case "${rest}" in
        '') plain=0 empty=1 ;;
        \"* | \'* | '|'* | '>'* | '['* | '{'*) plain=0 ;;
        *) plain=1 ;;
      esac
    else
      if [ "${empty}" -eq 1 ] && [ -n "${line}" ]; then
        empty=0
        case "${line#"${line%%[!$' \t']*}"}" in
          '#'*) empty=1 ;; # コメントだけの行。値はまだ始まっていない。
          \"* | \'* | '['* | '{'*) ;;
          *) [[ "${line}" =~ ${RE_NESTED} ]] || plain=1 ;;
        esac
      fi
      case "${line}" in
        '') continue ;;
        $' '* | $'\t'*) text="${line}" ;;
        *) plain=0 ;;
      esac
    fi
    [ "${plain}" -eq 1 ] || continue
    case "${text}" in
      *[$' \t']'#'*) echo "${n} 行目: ${key} の引用符のない値に、空白かタブの後の # がある" ;;
    esac
    case "${text}" in
      *:[$' \t']* | *:) echo "${n} 行目: ${key} の引用符のない値に、後が空白か行末の : がある" ;;
    esac
  done
  echo "frontmatter を閉じる --- がない"
}

# sample ok|ng <説明> <ファイルの内容>: find_problems の判定そのものを確かめる。
sample() {
  local expect="$1" label="$2" out actual=ok
  out="$(find_problems <<< "$3")"
  [ -z "${out}" ] || actual=ng
  if [ "${actual}" = "${expect}" ]; then
    pass "[自己確認 ${expect}] ${label}"
  else
    fail "[自己確認 ${expect} のはずが ${actual}] ${label}: ${out}"
  fi
}

sample ok '一重引用符の中の " #N"' $'---\ndescription: \'Issue #N を実装: する\'\n---'
sample ok '二重引用符の中の " #N"' $'---\ndescription: "Issue #N を実装: する"\n---'
sample ng '引用符のない " #N"' $'---\nname: a\ndescription: Issue #N を実装\n---'
sample ng '引用符のない、タブの後の #' $'---\ndescription: Issue\t#N を実装\n---'
sample ng '# で始まる値' $'---\ndescription: #N を実装\n---'
sample ng '次の行へ続く値の " #N"' $'---\ndescription: Issue\n  を #N から実装\n---'
sample ok '空白のない a#b' $'---\ndescription: a#b と「#N」\n---'
sample ng '引用符のない ": "' $'---\ndescription: 例: 実装\n---'
sample ng '行末の :' $'---\ndescription: 例:\n---'
sample ok '空白のない a:b' $'---\ndescription: repo-workflow:issue-to-pr と https://example.com/\n---'
sample ok 'ブロックの値' $'---\ndescription: |\n  Issue #N を実装: する\nname: a\n---'
sample ok '入れ子の値' $'---\nmetadata:\n  version: 1\nname: a\n---'
sample ok '入れ子の一覧' $'---\nskills:\n  - a: b #c\nname: a\n---'
sample ok '入れ子の値の前のコメント' $'---\nmetadata:\n  # note: a\n  version: 1\nname: a\n---'
sample ok '入れ子の一覧の前のコメント' $'---\nskills:\n  # list\n  - a\nname: a\n---'
sample ng 'コメントの行の後から始まる値の " #N"' $'---\ndescription:\n  # note\n  Issue #N を実装\n---'
sample ng '次の行から始まる値の " #N"' $'---\ndescription:\n  Issue #N を実装\n---'
sample ok '次の行から始まる、引用符で囲んだ値' $'---\ndescription:\n  "Issue #N を実装"\n---'
sample ok '本文の " #N"' $'---\nname: a\n---\ndescription: Issue #N を実装: する'
sample ng 'CRLF の改行の " #N"' $'---\r\ndescription: Issue #N\r\n---\r'
sample ng 'frontmatter がない' $'# 見出し'
sample ng 'frontmatter が閉じていない' $'---\nname: a'

skills=0
for f in "${ROOT}"/plugins/*/skills/*/SKILL.md "${ROOT}"/plugins/*/agents/*.md "${ROOT}"/plugins/*/commands/*.md; do
  # 一致するファイルがないパターンは、そのままの文字列で残る。
  [ -f "${f}" ] || continue
  case "${f}" in
    */SKILL.md) skills=$((skills + 1)) ;;
  esac
  out="$(find_problems < "${f}")"
  if [ -z "${out}" ]; then
    pass "${f#"${ROOT}"/}"
  else
    fail "${f#"${ROOT}"/}: ${out}"
  fi
done
if [ "${skills}" -gt 0 ]; then
  pass "SKILL.md を ${skills} 件調べた"
else
  fail "SKILL.md が 1 件も見つからない（${ROOT}/plugins/*/skills/*/SKILL.md）"
fi

echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
