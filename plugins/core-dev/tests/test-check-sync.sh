#!/usr/bin/env bash
# check-sync.sh のテスト（オフライン）。対応表と 4 つの拠点を一時ディレクトリに作り、stdout 全体と終了コードを確かめる。
# 対応表の場所はスクリプトからの相対で決まるため、スクリプトを一時のスキルのディレクトリへ写して実行する。
# 実行: bash plugins/core-dev/tests/test-check-sync.sh（bash 3.2 以降と git が必要。このテストを動かした bash で check-sync.sh も動かす）
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="${here}/../skills/config-sync/scripts/check-sync.sh"
work="$(mktemp -d)"
trap 'rm -rf "${work:?}"' EXIT
# 利用者の git の設定を使わない。
: > "${work}/gitconfig"
export GIT_CONFIG_GLOBAL="${work}/gitconfig" GIT_CONFIG_NOSYSTEM=1
passed=0
failed=0

# new_case <name>: スキルのディレクトリと、空の git リポジトリの 4 つの拠点を用意する。
new_case() {
  CASE="$1"
  CASE_FAILED=0
  D="${work}/${CASE}"
  mkdir -p "${D}/skill/scripts" "${D}/skill/references"
  cp "${script}" "${D}/skill/scripts/check-sync.sh"
  MAP="${D}/skill/references/sync-map.tsv"
  printf 'home\ttps\tccp\tclass_tps\tclass_ccp\tcdt\tclass_cdt\tnotes\n' > "${MAP}"
  local root
  for root in home tps ccp cdt; do git init -q "${D}/${root}"; done
  # 対応表の行によらず、最後に必ず比べる組。
  put ccp/templates/CLAUDE.md common
  put cdt/CLAUDE.md common
}
# row <home> <tps> <ccp> <class_tps> <class_ccp> <cdt> <class_cdt>: 対応表に 1 行を足す。
row() { printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\tnote\n' "$@" >> "${MAP}"; }
# put <root/path> <line...>: ファイルを 1 行ずつの内容で作る。
put() {
  local f="${D}/$1"
  shift
  mkdir -p "$(dirname "${f}")"
  printf '%s\n' "$@" > "${f}"
}
# commit_all: 4 つの拠点の今の内容をコミットする（git status に出る変更をなくす）。
commit_all() {
  local root
  for root in home tps ccp cdt; do
    git -C "${D}/${root}" add -A
    git -C "${D}/${root}" -c user.name=tester -c user.email=tester@example.invalid -c commit.gpgsign=false \
      commit -q --allow-empty -m initial
  done
}
# run: check-sync.sh を実行し、RC、${D}/out、${D}/err を設定する。
run() {
  RC=0
  CONFIG_SYNC_HOME="${D}/home" CONFIG_SYNC_TPS="${D}/tps" CONFIG_SYNC_CCP="${D}/ccp" CONFIG_SYNC_CDT="${D}/cdt" \
    "${BASH}" "${D}/skill/scripts/check-sync.sh" > "${D}/out" 2> "${D}/err" || RC=$?
}

fail() {
  echo "FAIL ${CASE}: $1"
  echo "  out: $(cat "${D}/out")"
  echo "  err: $(cat "${D}/err")"
  echo "  rc: ${RC:-}"
  CASE_FAILED=1
}
expect_rc() { [ "${RC}" = "$1" ] || fail "exit code ${RC}, expected $1"; }
expect_no_err() { [ ! -s "${D}/err" ] || fail "stderr is not empty"; }
# line <label> <path> <status>: 比較の結果の 1 行の形。
line() { printf '%-4s %-58s %s\n' "$1" "$2" "$3"; }
LAST_PAIR="CLAUDE.md (CCP templates -> CDT)"
# expect_checks <lines> [status of the last pair]: git status より前の行の全体が一致する。
# macOS の wc が数の前に付ける空白は無視する。
expect_checks() {
  { [ -z "$1" ] || printf '%s\n' "$1"; line CDT "${LAST_PAIR}" "${2:-VARIANT (0 diff lines)}"; } > "${D}/expected"
  sed -e '/^$/,$d' -e 's/(  */(/' "${D}/out" | cmp -s "${D}/expected" - || fail "checks mismatch, expected: $(cat "${D}/expected")"
}
# expect_git_status <home> <tps> <ccp> <cdt>: git status の部分の全体が一致する。各引数は status の行（なければ空）。
expect_git_status() {
  local root label
  for root in home tps ccp cdt; do
    label="$(printf '%s' "${root}" | tr '[:lower:]' '[:upper:]')"
    printf '\n--- git status (%s: %s) ---\n' "${label}" "${D}/${root}"
    [ -z "$1" ] || printf '%s\n' "$1"
    shift
  done > "${D}/expected"
  sed -n '/^$/,$p' "${D}/out" | cmp -s "${D}/expected" - || fail "git status mismatch, expected: $(cat "${D}/expected")"
}
expect_git_status_headers() {
  [ "$(grep -c '^--- git status (' "${D}/out")" -eq 4 ] || fail "expected 4 git status headers"
}
done_case() {
  if [ "${CASE_FAILED}" -eq 0 ]; then
    echo "PASS ${CASE}"
    passed=$((passed + 1))
  else
    failed=$((failed + 1))
  fi
}

# ---------------------------------------------------------------- 対応表

new_case map-missing
rm "${MAP}"
run; expect_rc 2
[ ! -s "${D}/out" ] || fail "stdout is not empty"
[ "$(cat "${D}/err")" = "sync map not found: ${D}/skill/scripts/../references/sync-map.tsv" ] || fail "unexpected stderr"
done_case

new_case map-with-header-only
commit_all
run; expect_rc 0; expect_no_err
expect_checks ""
expect_git_status "" "" "" ""
done_case

# 注記、空行、パスかクラスが - の列は比べない。CRLF の行は LF の行と同じに読む。
new_case map-skipped-rows-and-columns
printf '# exclude: skills/x\n\n' >> "${MAP}"
printf 'a.md\tt/a.md\t-\tmirror\t-\td/a.md\t-\r\n' >> "${MAP}"
row b.md - c/b.md - mirror - -
row c.md t/c.md c/c.md - - d/c.md -
row d.md - - mirror mirror - mirror
put home/a.md x; put tps/t/a.md x
put home/b.md x; put ccp/c/b.md x
commit_all
run; expect_rc 0; expect_no_err
expect_checks "$(line TPS a.md IDENTICAL; line CCP b.md IDENTICAL)"
done_case

# ---------------------------------------------------------------- 状態と終了コード

# 1 行の中では TPS、CCP、CDT の順に比べる。
new_case identical-in-all-roots
row a.md t/a.md c/a.md mirror mirror d/a.md mirror
row dir/ t/dir/ c/dir/ mirror mirror d/dir/ mirror
for f in home/a.md tps/t/a.md ccp/c/a.md cdt/d/a.md home/dir/s/x tps/t/dir/s/x ccp/c/dir/s/x cdt/d/dir/s/x; do
  put "${f}" same
done
commit_all
run; expect_rc 0; expect_no_err
expect_checks "$(for p in a.md dir/; do line TPS "${p}" IDENTICAL; line CCP "${p}" IDENTICAL; line CDT "${p}" IDENTICAL; done)"
expect_git_status "" "" "" ""
done_case

# mirror_drift <name> <root> <TPS の状態> <CCP の状態> <CDT の状態>: 1 つの拠点だけが違うときも終了コード 1 になる。
mirror_drift() {
  local root
  new_case "$1"
  row a.md a.md a.md mirror mirror a.md mirror
  for root in home tps ccp cdt; do put "${root}/a.md" same; done
  put "$2/a.md" changed
  commit_all
  run; expect_rc 1; expect_no_err
  expect_checks "$(line TPS a.md "$3"; line CCP a.md "$4"; line CDT a.md "$5")"
  done_case
}
mirror_drift mirror-differs-in-tps tps 'DIFFERS (1 files)' IDENTICAL IDENTICAL
mirror_drift mirror-differs-in-ccp ccp IDENTICAL 'DIFFERS (1 files)' IDENTICAL
mirror_drift mirror-differs-in-cdt cdt IDENTICAL IDENTICAL 'DIFFERS (1 files)'

# mirror のディレクトリでは、内容が違うファイルと、片方だけにあるファイルの両方を数える。
new_case mirror-directory-differs
row dir/ dir/ - mirror - - -
put home/dir/same x; put tps/dir/same x
put home/dir/sub/changed x; put tps/dir/sub/changed y
put home/dir/only-home x; put tps/dir/only-tps x
commit_all
run; expect_rc 1; expect_no_err
expect_checks "$(line TPS dir/ 'DIFFERS (3 files)')"
done_case

new_case mirror-missing
row a.md a.md a.md mirror mirror a.md mirror
row b.md b.md - mirror - - -
put home/a.md x; put ccp/a.md x
put tps/b.md x
commit_all
run; expect_rc 1; expect_no_err
expect_checks "$(line TPS a.md MISSING; line CCP a.md IDENTICAL; line CDT a.md MISSING; line TPS b.md MISSING)"
done_case

# variant は、差分があっても、片方がなくても終了コードを変えない。
# ディレクトリの中で片方だけにあるファイルが差分の行数に入らないことは既知の問題なので、そのときの表示は確かめない。
new_case variant
row same.md same.md - variant - - -
row a.md a.md a.md variant variant - -
row dir/ dir/ - variant - - -
row gone.md gone.md gone.md variant variant gone.md variant
put home/same.md x; put tps/same.md x
put home/a.md one two three; put tps/a.md one 2 three four; put ccp/a.md one two
put home/dir/x 1 2; put tps/dir/x 1
put home/dir/y 1; put tps/dir/y 2
commit_all
run; expect_rc 0; expect_no_err
expect_checks "$(
  line TPS same.md 'VARIANT (0 diff lines)'
  line TPS a.md 'VARIANT (3 diff lines)'
  line CCP a.md 'VARIANT (1 diff lines)'
  line TPS dir/ 'VARIANT (3 diff lines)'
  line TPS gone.md MISSING
  line CCP gone.md MISSING
  line CDT gone.md MISSING
)"
done_case

# ---------------------------------------------------------------- CCP の templates/CLAUDE.md と CDT の CLAUDE.md

new_case templates-default-class-is-variant
put cdt/CLAUDE.md common template-only
commit_all
run; expect_rc 0; expect_no_err
expect_checks "" "VARIANT (1 diff lines)"
done_case

# templates_class <name> <class_cdt> <ccp> <cdt> <終了コード> <状態>:
# 最後の組のクラスは、対応表の templates/CLAUDE.md と CLAUDE.md の行の class_cdt で決まる。
# その行が HOME と CDT の比較も表示することは既知の問題なので、最後の組の行だけを確かめる。
templates_class() {
  new_case "$1"
  row CLAUDE.md - "$3" - variant "$4" "$2"
  put ccp/templates/CLAUDE.md ccp-only
  put home/CLAUDE.md common; put ccp/other.md common; put cdt/other.md common
  commit_all
  run; expect_rc "$5"; expect_no_err
  [ "$(grep -F "${LAST_PAIR}" "${D}/out")" = "$(line CDT "${LAST_PAIR}" "$6")" ] || fail "unexpected status of the last pair"
  done_case
}
templates_class templates-class-mirror mirror templates/CLAUDE.md CLAUDE.md 1 'DIFFERS (1 files)'
templates_class templates-class-variant variant templates/CLAUDE.md CLAUDE.md 0 'VARIANT (2 diff lines)'
templates_class templates-class-none - templates/CLAUDE.md CLAUDE.md 0 'VARIANT (2 diff lines)'
templates_class templates-class-of-other-ccp-path mirror other.md CLAUDE.md 0 'VARIANT (2 diff lines)'
templates_class templates-class-of-other-cdt-path mirror templates/CLAUDE.md other.md 0 'VARIANT (2 diff lines)'

new_case templates-missing
rm "${D}/ccp/templates/CLAUDE.md"
commit_all
run; expect_rc 0; expect_no_err
expect_checks "" MISSING
done_case

# ---------------------------------------------------------------- git status

# 対応表にあるパスの未コミットの変更だけを、拠点ごとに出す。比べない列のパスは、HOME だけが対象になる。
new_case git-status-lists-mapped-paths
row a.md t/a.md c/a.md mirror mirror d/a.md mirror
row b.md t/b.md - mirror - - -
row h.md t/h.md c/h.md - - d/h.md -
files="home/a.md tps/t/a.md ccp/c/a.md cdt/d/a.md home/b.md tps/t/b.md home/h.md tps/t/h.md ccp/c/h.md cdt/d/h.md"
for f in ${files}; do put "${f}" old; done
commit_all
for f in ${files} home/unmapped.md tps/unmapped.md ccp/unmapped.md cdt/unmapped.md; do put "${f}" new; done
run; expect_rc 0; expect_no_err
expect_git_status $' M a.md\n M b.md\n M h.md' $' M t/a.md\n M t/b.md' ' M c/a.md' ' M d/a.md'
done_case

# 拠点が git のリポジトリでなくても、ディレクトリがなくても、比較を終えて 4 つの拠点の見出しを出す。
# 見出しの後に git の fatal の行が出ることは既知の問題なので、その行は確かめない。
new_case roots-without-git
row a.md a.md - mirror - - -
put home/a.md x; put tps/a.md x
rm -rf "${D:?}/home/.git" "${D:?}/tps/.git" "${D:?}/ccp/.git" "${D:?}/cdt/.git"
run; expect_rc 0; expect_no_err
expect_checks "$(line TPS a.md IDENTICAL)"
expect_git_status_headers
done_case

new_case roots-missing
row a.md a.md a.md mirror variant a.md variant
rm -rf "${D:?}/home" "${D:?}/tps" "${D:?}/ccp" "${D:?}/cdt"
run; expect_rc 1; expect_no_err
expect_checks "$(line TPS a.md MISSING; line CCP a.md MISSING; line CDT a.md MISSING)" MISSING
expect_git_status_headers
done_case

echo "passed: ${passed}, failed: ${failed}"
[ "${failed}" -eq 0 ]
