#!/usr/bin/env bash
# run-tests.sh のテスト（オフライン）。stdout、stderr、終了コード、ログの中身を確かめる。
# 実行: bash plugins/core-dev/tests/test-run-tests.sh（bash 3.2 以降。このテストを動かした bash で run-tests.sh も動かす）
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="${here}/../skills/test-run-discipline/scripts/run-tests.sh"
work="$(mktemp -d)"
trap 'rm -rf "${work:?}"' EXIT
# 呼び出し元（このテスト自体を run-tests.sh で動かすときを含む）の設定を使わない。
unset RUN_TESTS_LOG_DIR RUN_TESTS_FAIL_LINES
passed=0
failed=0

# new_case <name>: ケースごとの作業ディレクトリと、空のログの置き場を用意する。
new_case() {
  CASE="$1"
  CASE_FAILED=0
  D="${work}/${CASE}"
  LOGS="${D}/logs"
  mkdir -p "${LOGS}"
}

# run_env <NAME=VALUE...> -- <args...>: 環境変数を足して run-tests.sh を実行し、RC、${D}/out、${D}/err を設定する。
run_env() {
  local vars=()
  while [ "$1" != -- ]; do vars+=("$1"); shift; done
  shift
  RC=0
  env "${vars[@]}" "${BASH}" "${script}" "$@" > "${D}/out" 2> "${D}/err" < /dev/null || RC=$?
}
# run <args...>: ログの置き場を LOGS にして実行する。
run() { run_env RUN_TESTS_LOG_DIR="${LOGS}" -- "$@"; }

fail() {
  echo "FAIL ${CASE}: $1"
  echo "  out: $(head -c 2000 "${D}/out")"
  echo "  err: $(head -c 2000 "${D}/err")"
  echo "  rc: ${RC:-}"
  CASE_FAILED=1
}
expect_rc() { [ "${RC}" = "$1" ] || fail "exit code ${RC}, expected $1"; }
# expect_out <text> / expect_err <text>: 末尾の改行 1 つを含めて全体が一致する。
expect_out() { printf '%s\n' "$1" | cmp -s - "${D}/out" || fail "stdout mismatch, expected: $1"; }
# expect_pass <最後の行>: run-tests.sh と同じく 200 文字で切って、PASS の行を比べる（ログのパスが長い環境でも通る）。
expect_pass() { expect_out "$(printf '%s\n' "PASS | $1 | log: ${LOG}" | cut -c1-200)"; }
expect_err() { printf '%s\n' "$1" | cmp -s - "${D}/err" || fail "stderr mismatch, expected: $1"; }
expect_no_out() { [ ! -s "${D}/out" ] || fail "stdout is not empty"; }
expect_no_err() { [ ! -s "${D}/err" ] || fail "stderr is not empty"; }
# find_log [dir]: dir（既定は LOGS）にちょうど 1 つあるログのパスを LOG に入れる。名前の形も確かめる。
find_log() {
  local dir="${1:-${LOGS}}" files
  files=("${dir}"/*)
  LOG="${files[0]}"
  [ "${#files[@]}" -eq 1 ] || fail "${#files[@]} files in ${dir}, expected 1"
  [[ "${LOG##*/}" =~ ^run-tests\.[0-9]{14}\.[0-9]+\.log$ ]] || fail "unexpected log name: ${LOG##*/}"
}
expect_log() { printf '%s\n' "$1" | cmp -s - "${LOG}" || fail "log mismatch, expected: $1"; }
done_case() {
  if [ "${CASE_FAILED}" -eq 0 ]; then
    echo "PASS ${CASE}"
    passed=$((passed + 1))
  else
    failed=$((failed + 1))
  fi
}
# numbers <from> <to>: 1 行に 1 つずつ数を出す（seq は POSIX にない）。
numbers() { awk -v a="$1" -v b="$2" 'BEGIN { for (i = a; i <= b; i++) print i }'; }

# ---------------------------------------------------------------- 引数

new_case no-arguments
run; expect_rc 2; expect_no_out
expect_err $'usage: run-tests.sh <test command...>\n       run-tests.sh --selftest'
done_case

new_case arguments-are-passed-unchanged
run sh -c 'printf "[%s]" "$@"' _ 'a b' '' '*' '$HOME' '--selftest'; expect_rc 0; find_log
expect_pass "[a b][][*][\$HOME][--selftest]"
done_case

# ---------------------------------------------------------------- 成功

new_case pass
run sh -c 'echo one; echo err >&2; echo two'; expect_rc 0; expect_no_err; find_log
expect_pass "two"
expect_log $'one\nerr\ntwo'
done_case

new_case pass-without-output
run true; expect_rc 0; expect_no_err; find_log
expect_pass ""
[ ! -s "${LOG}" ] || fail "log is not empty"
done_case

# 空白だけの行を飛ばし、CR を消す。% とバックスラッシュは書式として扱わない。
new_case pass-last-nonblank-line
run sh -c 'printf "%s\r\n" "100% ok \\n"; printf "\n  \t\n\r\n"'; expect_rc 0; find_log
expect_pass "100% ok \\n"
done_case

new_case pass-last-line-without-newline
run printf 'a\nb'; expect_rc 0; find_log
expect_pass "b"
done_case

# 最後の行が長いと、200 文字での切り詰めでログのパスも消える。これは既知の問題なので、パスの有無は確かめない。
new_case pass-long-last-line
run sh -c 'printf "%0300d\n" 0'; expect_rc 0; find_log
[ "$(wc -l < "${D}/out")" -eq 1 ] || fail "stdout is not one line"
case "$(cat "${D}/out")" in "PASS | 0000000000"*) ;; *) fail "unexpected summary" ;; esac
done_case

# ---------------------------------------------------------------- 失敗

new_case fail
run sh -c 'echo boom; echo err >&2; exit 3'; expect_rc 3; expect_no_err; find_log
expect_out "FAIL (exit 3) | log: ${LOG}
boom
err
... full log at ${LOG} (grep it for more)"
expect_log $'boom\nerr'
done_case

new_case fail-without-output
run false; expect_rc 1; expect_no_err; find_log
expect_out "FAIL (exit 1) | log: ${LOG}
... full log at ${LOG} (grep it for more)"
done_case

# fail_lines_case <name> <RUN_TESTS_FAIL_LINES> <最初に出る行>: 150 行を出して失敗し、末尾だけが出る。
# <最初に出る行> が 151 のときは、ログの行を 1 行も出さない。
fail_lines_case() {
  new_case "$1"
  numbers 1 150 > "${D}/input"
  run_env RUN_TESTS_LOG_DIR="${LOGS}" RUN_TESTS_FAIL_LINES="$2" -- sh -c 'cat "$1"; exit 1' _ "${D}/input"
  expect_rc 1; expect_no_err; find_log
  {
    echo "FAIL (exit 1) | log: ${LOG}"
    numbers "$3" 150
    echo "... full log at ${LOG} (grep it for more)"
  } | cmp -s - "${D}/out" || fail "stdout mismatch, expected the log from line $3"
  cmp -s "${D}/input" "${LOG}" || fail "log is not the full output"
  done_case
}
fail_lines_case fail-lines-5 5 146
fail_lines_case fail-lines-0 0 151
fail_lines_case fail-lines-more-than-log 1000 1
fail_lines_case fail-lines-empty '' 51
fail_lines_case fail-lines-not-a-number abc 51
fail_lines_case fail-lines-negative -5 51
fail_lines_case fail-lines-suffix 5x 51

new_case fail-lines-default
numbers 1 150 > "${D}/input"
run sh -c 'cat "$1"; exit 1' _ "${D}/input"; expect_rc 1; find_log
[ "$(sed -n 2p "${D}/out")" = 51 ] || fail "the first log line is not line 51"
[ "$(wc -l < "${D}/out")" -eq 102 ] || fail "stdout is not 102 lines"
done_case

new_case command-not-found
run run-tests-no-such-command; expect_rc 127; expect_no_err; find_log
[ "$(sed -n 1p "${D}/out")" = "FAIL (exit 127) | log: ${LOG}" ] || fail "unexpected first line"
grep -q 'run-tests-no-such-command' "${LOG}" || fail "the shell's message is not in the log"
done_case

new_case command-not-executable
: > "${D}/plain"
run "${D}/plain"; expect_rc 126; find_log
[ "$(sed -n 1p "${D}/out")" = "FAIL (exit 126) | log: ${LOG}" ] || fail "unexpected first line"
done_case

new_case command-killed-by-signal
run sh -c 'echo before; kill -TERM $$'; expect_rc 143; find_log
[ "$(sed -n 1p "${D}/out")" = "FAIL (exit 143) | log: ${LOG}" ] || fail "unexpected first line"
expect_log before
done_case

# ---------------------------------------------------------------- ログの置き場

new_case log-dir-is-created
run_env RUN_TESTS_LOG_DIR="${D}/new/dir" -- echo ok; expect_rc 0; expect_no_err; find_log "${D}/new/dir"
expect_pass "ok"
done_case

new_case log-dir-defaults-to-tmpdir
run_env TMPDIR="${LOGS}" -- echo ok; expect_rc 0; expect_no_err; find_log
expect_pass "ok"
done_case

new_case log-dir-wins-over-tmpdir
mkdir "${D}/tmpdir"
run_env RUN_TESTS_LOG_DIR="${LOGS}" TMPDIR="${D}/tmpdir" -- echo ok; expect_rc 0; find_log
[ -z "$(ls "${D}/tmpdir")" ] || fail "TMPDIR is not empty"
done_case

# ファイルの下のパスには、root でもディレクトリを作れない。ログは /tmp に書かれる。
new_case log-dir-unwritable-falls-back-to-tmp
: > "${D}/file"
run_env RUN_TESTS_LOG_DIR="${D}/file/sub" -- echo ok; expect_rc 0; expect_no_err
LOG="$(sed -n 's/^PASS | ok | log: //p' "${D}/out")"
if [[ "${LOG}" =~ ^/tmp/run-tests\.[0-9]{14}\.[0-9]+\.log$ ]]; then
  expect_log ok
  rm -f "${LOG}"
else
  fail "the log is not in /tmp"
fi
done_case

# /tmp にも書けない状態は、date の偽物で作る。ログの名前に存在しないディレクトリが入り、どこにも作れない。
no_log_case() {
  new_case "$1"
  mkdir "${D}/bin"
  printf '#!/bin/sh\necho no-such-dir/x\n' > "${D}/bin/date"
  chmod +x "${D}/bin/date"
  shift
  run_env PATH="${D}/bin:${PATH}" RUN_TESTS_LOG_DIR="${LOGS}" -- "$@"
  [ -z "$(ls "${LOGS}")" ] || fail "a log was written"
}
NO_LOG_WARNING="run-tests.sh: warning: no writable log dir (tried 'LOGS' and /tmp), running without a log"

no_log_case no-log-pass sh -c 'echo one; echo err >&2; echo two'
expect_rc 0
expect_out $'one\ntwo\nPASS | (no log captured, log dir unwritable) | log: none'
expect_err "${NO_LOG_WARNING/LOGS/${LOGS}}"$'\nerr'
done_case

no_log_case no-log-fail sh -c 'echo boom; exit 3'
expect_rc 3
expect_out $'boom\nFAIL (exit 3) | log: none (output was not captured, log dir unwritable)'
expect_err "${NO_LOG_WARNING/LOGS/${LOGS}}"
done_case

# ---------------------------------------------------------------- --selftest

new_case selftest
run --selftest; expect_rc 0; expect_no_err; expect_out "selftest OK"
[ -z "$(ls "${LOGS}")" ] || fail "a log was left"
done_case

# HOME と TPS の写しは shebang が #!/bin/sh なので、sh でも動くことを確かめる。
new_case selftest-with-sh
RC=0
RUN_TESTS_LOG_DIR="${LOGS}" sh "${script}" --selftest > "${D}/out" 2> "${D}/err" || RC=$?
expect_rc 0; expect_no_err; expect_out "selftest OK"
done_case

echo "passed: ${passed}, failed: ${failed}"
[ "${failed}" -eq 0 ]
