#!/usr/bin/env bash
# merge-pr.sh のテスト（オフライン）。ローカルの bare リポジトリを origin にし、gh は PATH 上の偽物（fake-gh-merge.sh）にする。
# 止める変更のパス（gated_paths）は、origin の main の .claude/repo-workflow.json に置く（main_config）。
# 実行: bash plugins/repo-workflow/tests/test-merge-pr.sh（git と jq が必要）
# SCRIPT_UNDER_TEST に別の merge-pr.sh の絶対パスを入れると、すべてのケースでそれを試験する。
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="${SCRIPT_UNDER_TEST:-${here}/../scripts/merge-pr.sh}"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

mkdir -p "${work}/bin" "${work}/crlf-bin"
cp "${here}/fake-gh-merge.sh" "${work}/bin/gh"
chmod +x "${work}/bin/gh"
# Windows の jq.exe を模す偽の jq（run_crlf だけが使う）。本物の jq を呼び、出力の改行を CRLF にする。終了コードは保つ。
REAL_JQ="$(command -v jq)"
export REAL_JQ
cat > "${work}/crlf-bin/jq" <<'EOF'
#!/usr/bin/env bash
set -o pipefail
"${REAL_JQ}" "$@" | awk '{ printf "%s\r\n", $0 }'
EOF
chmod +x "${work}/crlf-bin/jq"
export PATH="${work}/bin:${PATH}"
export GH_REPO="owner/repo"
unset GH_HOST
: > "${work}/gitconfig"
export GIT_CONFIG_GLOBAL="${work}/gitconfig" GIT_CONFIG_NOSYSTEM=1
# git がネットワークに出ないようにする（ローカルのパスだけを許す。resolve-repo の URL はすぐに失敗する）。
export GIT_ALLOW_PROTOCOL=file GIT_SSH_COMMAND=false

# 設定ファイルの例（派生テンプレートの gated_paths を模す）。
readonly PLUGIN_SHA="0123456789abcdef0123456789abcdef01234567"
config_json() { jq -cn --arg s "${PLUGIN_SHA}" --argjson g "$1" '{plugin_sha: $s, gated_paths: $g, pre_check_commands: []}'; }
readonly GATED_EXAMPLE='[".github/*", "package.json"]'
# gas の gated_paths（claude-dev-template-gas の GATED_PATHS）。
readonly GATED_GAS='["app/src/appsscript.json"]'
# kintone の gated_paths（kintone-ai-dev-template の GATED_PATHS）。
readonly GATED_KINTONE='[".mcp.json", "config/policy.json", "config/project.json", "config/schema/*", "approvals/*",
  ".github/workflows/deploy-*.yml", ".github/workflows/plan-staging.yml", ".github/workflows/e2e-staging.yml",
  ".github/workflows/security.yml", ".claude/settings.json", ".claude/routines/merge-pr.sh",
  ".claude/rules/kintone-deployment.md", ".claude/rules/kintone-security.md",
  "packages/kintone-core/src/auth.ts", "packages/kintone-core/src/write-client.ts",
  "packages/kintone-settings/src/guard.ts", "packages/kintone-settings/src/apply.ts",
  "packages/kintone-settings/src/plan.ts", "packages/kintone-settings/src/approval.ts",
  "packages/kintone-settings/src/git.ts", ".npmrc", "*/.npmrc", "npm-shrinkwrap.json", "*/npm-shrinkwrap.json",
  "package.json", "*/package.json", "package-lock.json", "*/package-lock.json"]'

# H は new_case が作る実在のコミット（develop の子）。H2 は存在しないコミット。
H=""
H2="2222222222222222222222222222222222222222"
# 偽 gh が返すマージコミットの sha。
readonly MERGE_SHA="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
passed=0
failed=0

tgit() {
  GIT_AUTHOR_NAME=tester GIT_AUTHOR_EMAIL=tester@example.invalid \
    GIT_COMMITTER_NAME=tester GIT_COMMITTER_EMAIL=tester@example.invalid git "$@"
}

# fixture <name> <json>: fixture を書く。files-7（と files-7.p2）を書いたときは、PR の changed_files を
# その件数の合計に合わせる（merge-pr.sh は一覧の件数と changed_files を比べる）。
fixture() {
  printf '%s\n' "$2" > "${FIXTURE_DIR}/$1.json"
  case "$1" in
    files-7|files-7.p2) [ ! -f "${FIXTURE_DIR}/pr-7.json" ] || sync_changed_files ;;
  esac
}
# sync_changed_files: pr-7.json の changed_files を files-7 と files-7.p2 の件数の合計にする。
sync_changed_files() {
  local n=0 f
  for f in "${FIXTURE_DIR}/files-7.json" "${FIXTURE_DIR}/files-7.p2.json"; do
    [ ! -f "${f}" ] || n=$((n + $(jq 'length' "${f}")))
  done
  pr_set ".changed_files = ${n}"
}
# pr_set <jq filter>: pr-7.json を書き換える。
pr_set() {
  jq "$1" "${FIXTURE_DIR}/pr-7.json" > "${FIXTURE_DIR}/tmp.json"
  mv "${FIXTURE_DIR}/tmp.json" "${FIXTURE_DIR}/pr-7.json"
}
evidence() { echo "develop-merge-evidence: head=${1:-${H}} develop=${2:-${DEVELOP}} review=APPROVE"; }
# set_body <body>: PR 本文を置き換える。
set_body() { pr_set ".body = $(jq -Rs . <<< "$1")"; }

# new_case <name>: origin（bare、main と develop を持つ）、clone a、条件をすべて満たす fixture を用意する。
# main と develop は、gated_paths が空の設定ファイル（.claude/repo-workflow.json）を持つ。
new_case() {
  CASE="$1"
  CASE_FAILED=0
  RUN_ENV=()
  D="${work}/${CASE}"
  # origin の URL の末尾 2 要素が GH_REPO（owner/repo）と一致するようにする。
  ORIGIN="${D}/owner/repo.git"
  export FIXTURE_DIR="${D}/fx"
  mkdir -p "${FIXTURE_DIR}"
  : > "${FIXTURE_DIR}/calls.log"
  mkdir -p "${D}/owner"
  git init -q --bare "${ORIGIN}"
  tgit init -q "${D}/seed"
  mkdir -p "${D}/seed/.claude"
  config_json '[]' > "${D}/seed/.claude/repo-workflow.json"
  tgit -C "${D}/seed" add .claude/repo-workflow.json
  tgit -C "${D}/seed" commit -q -m "initial"
  tgit -C "${D}/seed" push -q "${ORIGIN}" HEAD:refs/heads/main HEAD:refs/heads/develop
  DEVELOP="$(git --git-dir="${ORIGIN}" rev-parse refs/heads/develop)"
  # PR の先頭 H（develop と同じツリー）。seed の HEAD は動かさない。clone a が持つように test/head に置く。
  H="$(tgit -C "${D}/seed" commit-tree "HEAD^{tree}" -p HEAD -m "work")"
  tgit -C "${D}/seed" push -q "${ORIGIN}" "${H}:refs/heads/test/head"
  git clone -q "${ORIGIN}" "${D}/a" 2>/dev/null
  jq -n --arg h "${H}" --arg body "Closes #12"$'\n\n'"$(evidence)"$'\n' '{
    number: 7, state: "open", merged: false, draft: false, mergeable: true,
    user: {login: "owner1"},
    base: {ref: "develop"}, head: {ref: "claude/12-fix-x", sha: $h, repo: {full_name: "owner/repo"}},
    labels: [{name: "work:in-progress"}], requested_reviewers: [], requested_teams: [],
    changed_files: 0, body: $body}' > "${FIXTURE_DIR}/pr-7.json"
  fixture issue-12 '{"number":12,"state":"open","labels":[{"name":"ai:ready"},{"name":"work:in-progress"}]}'
  fixture compare '{"status":"ahead","ahead_by":1,"behind_by":0}'
}

# main_raw <content>: origin の main に、設定ファイルをこの内容にしたコミットを足す（develop は動かさない）。
# clone a の origin/main は古いままになる（merge-pr.sh が main の先頭を読むことを確かめる）。
main_raw() {
  printf '%s\n' "$1" > "${D}/seed/.claude/repo-workflow.json"
  tgit -C "${D}/seed" add .claude/repo-workflow.json
  tgit -C "${D}/seed" commit -q --allow-empty -m "config"
  tgit -C "${D}/seed" push -q "${ORIGIN}" HEAD:refs/heads/main
}
# main_config <gated_paths の JSON>: origin の main の gated_paths を変える。
main_config() { main_raw "$(config_json "$1")"; }

# run <args...>: merge-pr.sh を clone a（RUN_SUBDIR があればその下のディレクトリ）で実行し、OUT と RC を設定する。
# RUN_ENV は env コマンドに渡す引数（-u GH_REPO など）で、ケースごとに空に戻る。
run() {
  RC=0
  OUT="$(cd "${D}/a/${RUN_SUBDIR:-}" \
    && env ${RUN_ENV[@]+"${RUN_ENV[@]}"} bash "${script}" "$@" 2>>"${D}/stderr")" || RC=$?
}
run_crlf() {
  local saved="${PATH}"
  export PATH="${work}/crlf-bin:${PATH}"
  run "$@"
  export PATH="${saved}"
}
check() { run check --pr 7 --head "${H}" --develop "${DEVELOP}"; }
merge() { run merge --pr 7 --head "${H}" --develop "${DEVELOP}"; }

fail() {
  echo "FAIL ${CASE}: $1"
  echo "  out: ${OUT:-}"
  echo "  rc: ${RC:-}"
  CASE_FAILED=1
}
expect_rc() { [ "${RC}" = "$1" ] || fail "exit code ${RC}, expected $1"; }
expect_out() { [ "${OUT}" = "$1" ] || fail "output mismatch, expected: $1"; }
expect_out_re() { [[ "${OUT}" =~ $1 ]] || fail "output does not match: $1"; }
expect_no_put() { ! grep -q '^PUT ' "${FIXTURE_DIR}/calls.log" || fail "PUT was called"; }
expect_put_once() {
  local n
  n="$(grep -c '^PUT ' "${FIXTURE_DIR}/calls.log" || true)"
  [ "${n}" = 1 ] || fail "PUT called ${n} times, expected 1"
}
done_case() {
  if [ "${CASE_FAILED}" -eq 0 ]; then
    echo "PASS ${CASE}"
    passed=$((passed + 1))
  else
    failed=$((failed + 1))
  fi
}
# expect_stop <reason and k=v...>: check と merge の両方で同じ stop になり、PUT が呼ばれないことを確かめる。
expect_stop() {
  check; expect_rc 1; expect_out "result=stop pr=7 reason=$1"
  merge; expect_rc 1; expect_out "result=stop pr=7 reason=$1"
  expect_no_put
}
# expect_unknown <step and k=v...>: check と merge の両方で同じ unknown になり、PUT が呼ばれないことを確かめる。
expect_unknown() {
  check; expect_rc 3; expect_out "result=unknown step=$1"
  merge; expect_rc 3; expect_out "result=unknown step=$1"
  expect_no_put
}
# expect_merged: 直前の実行が PR 7 をマージしたことを確かめる。
expect_merged() { expect_rc 0; expect_out "result=merged pr=7 merge_sha=${MERGE_SHA}"; }

# ---------------------------------------------------------------- 成功

new_case check-ok
check; expect_rc 0; expect_out "result=ok"; expect_no_put
grep -q '^GET repos/owner/repo/issues/12$' "${FIXTURE_DIR}/calls.log" || fail "linked issue was not read"
done_case

new_case merge-ok
merge; expect_merged
expect_put_once
grep -qx "PUT repos/owner/repo/pulls/7/merge merge_method=merge sha=${H}" "${FIXTURE_DIR}/calls.log" \
  || fail "PUT was not called with merge_method=merge and sha=H"
done_case

# check は draft を止めない（Ready にする前に確かめるため）。
new_case check-draft-ok
pr_set '.draft = true'
check; expect_rc 0; expect_out "result=ok"; done_case

# 証跡の行は前後の空白と CR を許す。
new_case check-evidence-crlf
set_body "Closes #12"$'\r\n'"  $(evidence)  "$'\r\n'
check; expect_rc 0; expect_out "result=ok"; done_case

# 人間の COMMENTED は CHANGES_REQUESTED を上書きしない。APPROVED は上書きする。
new_case check-review-superseded
fixture reviews-7 '[
  {"user":{"login":"carol"},"state":"CHANGES_REQUESTED","submitted_at":"2026-11-10T00:00:00Z"},
  {"user":{"login":"carol"},"state":"APPROVED","submitted_at":"2026-11-11T00:00:00Z"},
  {"user":{"login":"dave"},"state":"COMMENTED","submitted_at":"2026-11-11T00:00:00Z"}]'
check; expect_rc 0; expect_out "result=ok"; done_case

# DISMISSED は、同じ人のそれより前の CHANGES_REQUESTED を上書きする。
new_case check-review-dismissed
fixture reviews-7 '[
  {"user":{"login":"carol"},"state":"CHANGES_REQUESTED","submitted_at":"2026-11-10T00:00:00Z"},
  {"user":{"login":"carol"},"state":"DISMISSED","submitted_at":"2026-11-11T00:00:00Z"}]'
check; expect_rc 0; expect_out "result=ok"; done_case

# head のリポジトリの名前は大文字と小文字を区別しない（GitHub と同じ）。
new_case check-head-repo-case
pr_set '.head.repo.full_name = "Owner/Repo"'
check; expect_rc 0; expect_out "result=ok"; done_case

# GH_REPO は、origin から求めた名前と一致すれば使える（ホスト名付きと大文字を含む）。
new_case check-gh-repo-host
GH_REPO="github.com/Owner/repo" check; expect_rc 0; expect_out "result=ok"; done_case

# PR の作成者自身のレビュー（COMMENTED など）は数えない。
new_case check-author-review-ignored
fixture reviews-7 '[{"user":{"login":"owner1"},"state":"CHANGES_REQUESTED","submitted_at":"2026-11-10T00:00:00Z"}]'
check; expect_rc 0; expect_out "result=ok"; done_case

new_case check-checks-pass
fixture check-runs '{"total_count":3,"check_runs":[
  {"name":"ci","status":"completed","conclusion":"success"},
  {"name":"lint","status":"completed","conclusion":"neutral"},
  {"name":"opt","status":"completed","conclusion":"skipped"}]}'
fixture status '{"state":"success","statuses":[{"context":"ext","state":"success"}]}'
check; expect_rc 0; expect_out "result=ok"; done_case

# mergeable が null（GitHub が計算中）のときは止めない。PUT の側で GitHub が判定する。
new_case check-mergeable-null
pr_set '.mergeable = null'
check; expect_rc 0; expect_out "result=ok"; done_case

# gated_paths に当てはまらない変更は止めない。
new_case check-gated-other-path
main_config "${GATED_EXAMPLE}"
fixture files-7 '[{"filename":"src/a.sh"},{"filename":"docs/package.json"}]'
check; expect_rc 0; expect_out "result=ok"; done_case

# gated_paths が空（ベース）のときは、ファイルの一覧を読まない。
new_case check-gated-empty
fixture files-7 '[{"filename":".github/workflows/ci.yml"}]'
check; expect_rc 0; expect_out "result=ok"
! grep -q '/files' "${FIXTURE_DIR}/calls.log" || fail "files were read with empty GATED_PATHS"
done_case

new_case check-ok-crlf
fixture reviews-7 '[{"user":{"login":"carol"},"state":"APPROVED","submitted_at":"2026-11-11T00:00:00Z"}]'
run_crlf check --pr 7 --head "${H}" --develop "${DEVELOP}"; expect_rc 0; expect_out "result=ok"; done_case

new_case merge-ok-crlf
run_crlf merge --pr 7 --head "${H}" --develop "${DEVELOP}"
expect_merged; done_case

# ---------------------------------------------------------------- stop（計画の順）

new_case stop-not-open
pr_set '.state = "closed"'
expect_stop "not-open"; done_case

new_case stop-merged
pr_set '.state = "closed" | .merged = true'
expect_stop "merged"; done_case

new_case stop-base-not-develop
pr_set '.base.ref = "main"'
expect_stop "base-not-develop base=main"; done_case

new_case stop-head-is-lock
pr_set '.head.ref = "claude/active-work"'
expect_stop "head-is-lock"; done_case

# fork からの PR はマージしない（head のリポジトリが origin と違う、または削除された fork）。
new_case stop-head-from-fork
pr_set '.head.repo.full_name = "someone/repo"'
expect_stop "head-from-fork"; done_case

new_case stop-head-from-deleted-fork
pr_set '.head.repo = null'
expect_stop "head-from-fork"; done_case

new_case stop-head-moved
pr_set ".head.sha = \"${H2}\""
expect_stop "head-moved actual=${H2}"; done_case

new_case stop-develop-moved
tgit -C "${D}/seed" commit -q --allow-empty -m "next"
tgit -C "${D}/seed" push -q "${ORIGIN}" HEAD:refs/heads/develop
expect_stop "develop-moved actual=$(git --git-dir="${ORIGIN}" rev-parse refs/heads/develop)"; done_case

# 名前の末尾が refs/heads/develop のブランチを develop として読まない（develop-moved にしない）。
new_case check-develop-decoy-branch
tgit -C "${D}/seed" commit -q --allow-empty -m "decoy"
tgit -C "${D}/seed" push -q "${ORIGIN}" HEAD:refs/heads/claude/1-x/refs/heads/develop
[ "$(git -C "${D}/a" ls-remote origin refs/heads/develop | head -n 1 | cut -f 2)" = "refs/heads/claude/1-x/refs/heads/develop" ] \
  || fail "setup: the decoy branch is not listed first"
check; expect_rc 0; expect_out "result=ok"; done_case

new_case stop-develop-missing
git --git-dir="${ORIGIN}" update-ref -d refs/heads/develop
expect_stop "develop-moved actual=none"; done_case

new_case stop-not-up-to-date
fixture compare '{"status":"diverged","ahead_by":1,"behind_by":2}'
expect_stop "not-up-to-date behind_by=2"; done_case

new_case stop-draft
pr_set '.draft = true'
merge; expect_rc 1; expect_out "result=stop pr=7 reason=draft"; expect_no_put; done_case

new_case stop-label-gate-blocked-pr
pr_set '.labels += [{name: "gate:blocked"}]'
expect_stop "label-gate-blocked on=pr"; done_case

new_case stop-label-gate-blocked-issue
fixture issue-12 '{"number":12,"labels":[{"name":"gate:blocked"}]}'
expect_stop "label-gate-blocked on=issue-12"; done_case

new_case stop-label-ai-blocked-pr
pr_set '.labels += [{name: "ai:blocked"}]'
expect_stop "label-ai-blocked on=pr"; done_case

new_case stop-label-ai-blocked-issue
fixture issue-12 '{"number":12,"labels":[{"name":"ai:blocked"}]}'
expect_stop "label-ai-blocked on=issue-12"; done_case

new_case stop-label-needs-human-pr
pr_set '.labels += [{name: "gate:needs-human"}]'
expect_stop "label-needs-human on=pr"; done_case

new_case stop-label-needs-human-issue
fixture issue-12 '{"number":12,"labels":[{"name":"gate:needs-human"}]}'
expect_stop "label-needs-human on=issue-12"; done_case

# gate:blocked は ai:blocked と gate:needs-human より先に判定する（PR と Issue をまたいでも）。
new_case stop-label-order
pr_set '.labels += [{name: "gate:needs-human"}, {name: "ai:blocked"}]'
fixture issue-12 '{"number":12,"labels":[{"name":"gate:blocked"}]}'
expect_stop "label-gate-blocked on=issue-12"; done_case

# 本文のクローズキーワードで紐付く Issue（head ブランチ名と別の番号）も見る。#16 は #160 に一致しない。
new_case stop-label-issue-from-body
pr_set '.head.ref = "feature/x"'
set_body "fixes #16"$'\n'"see #160"$'\n'"$(evidence)"
fixture issue-16 '{"number":16,"labels":[{"name":"ai:blocked"}]}'
fixture issue-160 '{"number":160,"labels":[{"name":"gate:blocked"}]}'
expect_stop "label-ai-blocked on=issue-16"
! grep -q 'issues/160' "${FIXTURE_DIR}/calls.log" || fail "issue 160 was read"
done_case

new_case stop-label-issue-from-branch
set_body "$(evidence)"
fixture issue-12 '{"number":12,"labels":[{"name":"gate:needs-human"}]}'
expect_stop "label-needs-human on=issue-12"; done_case

# リポジトリ名付きと URL のクローズキーワード。同じリポジトリなら紐付く Issue とし、別のリポジトリは読まない。
for ref in "Closes owner/repo#13" "FIXED: Owner/Repo#13" "resolves https://github.com/owner/repo/issues/13" \
  "Close https://github.com/Owner/Repo/issues/13#issuecomment-1"; do
  link_no=$((${link_no:-0} + 1))
  new_case "stop-label-issue-qualified-${link_no}"
  fixture issue-13 '{"number":13,"labels":[{"name":"gate:blocked"}]}'
  set_body "${ref}"$'\n'"$(evidence)"
  expect_stop "label-gate-blocked on=issue-13"; done_case
done
new_case check-issue-other-repo-ignored
set_body "Closes other/repo#13"$'\n'"Fixes https://github.com/owner/repo2/issues/14"$'\n'"$(evidence)"
check; expect_rc 0; expect_out "result=ok"
! grep -q 'issues/1[34]' "${FIXTURE_DIR}/calls.log" || fail "an issue of another repository was read"
merge; expect_rc 0; done_case

new_case stop-review-requested
pr_set '.requested_reviewers = [{login: "carol"}]'
expect_stop "review-requested"; done_case

new_case stop-review-requested-team
pr_set '.requested_teams = [{slug: "core"}]'
expect_stop "review-requested"; done_case

new_case stop-changes-requested
fixture reviews-7 '[
  {"user":{"login":"carol"},"state":"APPROVED","submitted_at":"2026-11-10T00:00:00Z"},
  {"user":{"login":"carol"},"state":"COMMENTED","submitted_at":"2026-11-12T00:00:00Z"},
  {"user":{"login":"carol"},"state":"CHANGES_REQUESTED","submitted_at":"2026-11-11T00:00:00Z"}]'
expect_stop "changes-requested reviewer=carol"; done_case

new_case stop-changes-requested-page2
fixture reviews-7 '[{"user":{"login":"carol"},"state":"APPROVED","submitted_at":"2026-11-10T00:00:00Z"}]'
fixture reviews-7.p2 '[{"user":{"login":"dave"},"state":"CHANGES_REQUESTED","submitted_at":"2026-11-11T00:00:00Z"}]'
expect_stop "changes-requested reviewer=dave"; done_case

# 変更を要求した人が 2 人以上のときは、login の順で最初の人を出す（一覧の順と日時によらない）。
new_case stop-changes-requested-several-reviewers
fixture reviews-7 '[
  {"user":{"login":"zed"},"state":"CHANGES_REQUESTED","submitted_at":"2026-11-10T00:00:00Z"},
  {"user":{"login":"bob"},"state":"APPROVED","submitted_at":"2026-11-10T00:00:00Z"},
  {"user":{"login":"carol"},"state":"CHANGES_REQUESTED","submitted_at":"2026-11-11T00:00:00Z"},
  {"user":{"login":"dave"},"state":"CHANGES_REQUESTED","submitted_at":"2026-11-12T00:00:00Z"}]'
expect_stop "changes-requested reviewer=carol"; done_case

new_case stop-check-failed
fixture check-runs '{"total_count":2,"check_runs":[
  {"name":"ok","status":"completed","conclusion":"success"},
  {"name":"CI windows","status":"completed","conclusion":"failure"}]}'
expect_stop "check-failed name=CI windows"; done_case

new_case stop-check-cancelled
fixture check-runs '{"total_count":1,"check_runs":[{"name":"ci","status":"completed","conclusion":"cancelled"}]}'
expect_stop "check-failed name=ci"; done_case

new_case stop-check-failed-page2
fixture check-runs '{"total_count":2,"check_runs":[{"name":"a","status":"completed","conclusion":"success"}]}'
fixture check-runs.p2 '{"total_count":2,"check_runs":[{"name":"b","status":"completed","conclusion":"timed_out"}]}'
expect_stop "check-failed name=b"; done_case

# status も 2 ページ目まで読む。読めた件数が total_count より少なければ判定しない。
new_case stop-status-failed-page2
fixture status '{"state":"failure","total_count":2,"statuses":[{"context":"a","state":"success"}]}'
fixture status.p2 '{"state":"failure","total_count":2,"statuses":[{"context":"b","state":"failure"}]}'
expect_stop "check-failed name=b"; done_case

# 大きな一覧（引数の長さの上限 128 KiB を超える）も判定する。status は 2 ページで 200 件、すべて成功。
new_case check-status-large
for p in 1 2; do
  jq -cn --argjson p "${p}" '{state: "success", total_count: 200, statuses: [range(100) as $i
    | {context: "ctx-\($p)-\($i)", state: "success", description: ("x" * 1000)}]}' \
    > "${FIXTURE_DIR}/status$([ "${p}" = 1 ] || echo .p2).json"
done
check; expect_rc 0; expect_out "result=ok"; done_case

new_case unknown-checks-incomplete
fixture status '{"state":"failure","total_count":2,"statuses":[{"context":"a","state":"success"}]}'
check; expect_rc 3; expect_out "result=unknown step=status"
fixture status '{"state":"pending"}'
check; expect_rc 3; expect_out "result=unknown step=status"
rm "${FIXTURE_DIR}/status.json"
fixture check-runs '{"total_count":2,"check_runs":[{"name":"a","status":"completed","conclusion":"success"}]}'
merge; expect_rc 3; expect_out "result=unknown step=check-runs"; expect_no_put; done_case

new_case stop-status-failed
fixture status '{"state":"failure","statuses":[{"context":"ext/ci","state":"error"}]}'
expect_stop "check-failed name=ext/ci"; done_case

# 失敗は実行中より先に判定する。
new_case stop-check-pending
fixture check-runs '{"total_count":1,"check_runs":[{"name":"ci","status":"in_progress","conclusion":null}]}'
expect_stop "check-pending name=ci"; done_case

new_case stop-status-pending
fixture status '{"state":"pending","statuses":[{"context":"ext","state":"pending"}]}'
expect_stop "check-pending name=ext"; done_case

new_case stop-check-failed-before-pending
fixture check-runs '{"total_count":1,"check_runs":[{"name":"ci","status":"queued","conclusion":null}]}'
fixture status '{"state":"failure","statuses":[{"context":"ext","state":"failure"}]}'
expect_stop "check-failed name=ext"; done_case

new_case stop-mergeable-false
pr_set '.mergeable = false'
expect_stop "mergeable-false"; done_case

# develop 用では、止めるラベルを mergeable より先に判定する（main 用は main-stop-mergeable-false-before-label）。
new_case stop-label-before-mergeable-false
pr_set '.mergeable = false | .labels += [{name: "gate:blocked"}]'
expect_stop "label-gate-blocked on=pr"; done_case

new_case stop-evidence-missing
set_body "Closes #12"
expect_stop "evidence-missing"; done_case

new_case stop-evidence-other-head
set_body "Closes #12"$'\n'"$(evidence "${H2}")"
expect_stop "evidence-missing"; done_case

new_case stop-evidence-other-develop
set_body "Closes #12"$'\n'"$(evidence "${H}" "${H2}")"
expect_stop "evidence-missing"; done_case

# 検査の結果の項目を含む古い形の行は証跡としない。
new_case stop-evidence-old-form
set_body "Closes #12"$'\n'"develop-merge-evidence: head=${H} develop=${DEVELOP} run-checks=PASS review=APPROVE"
expect_stop "evidence-missing"; done_case

# 行の一部に含まれるだけでは証跡としない。
new_case stop-evidence-inline
set_body "Closes #12"$'\n'"note: $(evidence)"
expect_stop "evidence-missing"; done_case

# 除くのは前後の空白だけで、後ろに文字が続く行は証跡としない。
new_case stop-evidence-suffix
set_body "Closes #12"$'\n'"$(evidence) ok"
expect_stop "evidence-missing"; done_case

new_case stop-gated-path
main_config "${GATED_EXAMPLE}"
fixture files-7 '[{"filename":"src/a.sh"},{"filename":".github/workflows/ci.yml"}]'
expect_stop "gated-path path=.github/workflows/ci.yml"; done_case

# 名前を変えたファイルは、元の名前も確かめる。
new_case stop-gated-path-renamed
main_config "${GATED_EXAMPLE}"
fixture files-7 '[{"filename":"pkg.json","previous_filename":"package.json","status":"renamed"}]'
expect_stop "gated-path path=package.json"; done_case

# 名前の制御文字は ? に置き換えて出力する。
new_case stop-gated-path-control-char
main_config '["private*"]'
fixture files-7 '[{"filename":"private\nreport"}]'
expect_stop "gated-path path=private?report"; done_case

# develop 用では、PR の本文を読めなければ、閉じた PR でも unknown とする（main 用は main-stop-not-open-before-body）。
new_case unknown-pr-body-before-not-open
pr_set '.state = "closed" | .body = 5'
expect_unknown "pr"; done_case

# 順序: 先の理由が出る（ラベルとレビューと証跡がすべて欠けていても base-not-develop）。
new_case stop-order-first-wins
pr_set '.base.ref = "main" | .labels += [{name: "gate:blocked"}] | .mergeable = false | .body = ""'
expect_stop "base-not-develop base=main"; done_case

# ---------------------------------------------------------------- 設定ファイル（gated_paths）

# gated_paths が空の設定（ベース）は、ほかの止める変更のパスを持たない（.github/ と package.json も止めない）。
new_case check-config-empty-gated
fixture files-7 '[{"filename":".github/workflows/ci.yml"},{"filename":"package.json"},{"filename":".claude/repo-workflow.json"}]'
check; expect_rc 0; expect_out "result=ok"
merge; expect_merged; done_case

# gas の gated_paths（Apps Script のマニフェスト。gas の .claude/rules/repository-workflow.md 8.1）。
new_case stop-gas-appsscript
main_config "${GATED_GAS}"
fixture files-7 '[{"filename":"app/src/core/a.js"},{"filename":"app/src/appsscript.json"}]'
expect_stop "gated-path path=app/src/appsscript.json"; done_case

# マニフェストから名前を変えたファイルも止める。
new_case stop-gas-appsscript-renamed
main_config "${GATED_GAS}"
fixture files-7 '[{"filename":"app/src/appsscript.old.json","previous_filename":"app/src/appsscript.json","status":"renamed"}]'
expect_stop "gated-path path=app/src/appsscript.json"; done_case

# マニフェストに当たらない変更は止めない（似た名前を含む）。
new_case check-gas-other-paths
main_config "${GATED_GAS}"
fixture files-7 '[{"filename":"app/src/web.js"},{"filename":"app/src/core/appsscript.json"},
  {"filename":"appsscript.json"},{"filename":"docs/app/src/appsscript.json"},{"filename":"app/src/appsscript.json.bak"},
  {"filename":".github/workflows/ci.yml"},{"filename":"package.json"}]'
check; expect_rc 0; expect_out "result=ok"
grep -q '/files' "${FIXTURE_DIR}/calls.log" || fail "files were not read with the gas gated_paths"
done_case

# kintone の gated_paths（kintone の人間ゲート。kintone の .claude/rules/repository-workflow.md 8.1）。
for p in .mcp.json config/policy.json config/project.json config/schema/policy.schema.json \
  config/schema/settings/fields.schema.json approvals/staging/abc.json .github/workflows/deploy-staging.yml \
  .github/workflows/deploy-production.yml .github/workflows/plan-staging.yml .github/workflows/e2e-staging.yml \
  .github/workflows/security.yml .claude/settings.json .claude/routines/merge-pr.sh .claude/rules/kintone-deployment.md \
  .claude/rules/kintone-security.md package.json package-lock.json packages/kintone-core/package.json \
  packages/kintone-settings/package-lock.json packages/kintone-core/src/auth.ts \
  packages/kintone-core/src/write-client.ts packages/kintone-settings/src/guard.ts \
  packages/kintone-settings/src/apply.ts packages/kintone-settings/src/plan.ts \
  packages/kintone-settings/src/approval.ts packages/kintone-settings/src/git.ts .npmrc packages/kintone-core/.npmrc \
  npm-shrinkwrap.json packages/kintone-core/npm-shrinkwrap.json; do
  kintone_no=$((${kintone_no:-0} + 1))
  new_case "stop-kintone-gated-${kintone_no}"
  main_config "${GATED_KINTONE}"
  fixture files-7 "$(jq -cn --arg p "${p}" '[{"filename":"src/a.ts"},{"filename":$p}]')"
  expect_stop "gated-path path=${p}"; done_case
done

# kintone のゲートのパスから名前を変えたファイルも止める。
new_case stop-kintone-gated-renamed
main_config "${GATED_KINTONE}"
fixture files-7 '[{"filename":"config/policy.old.json","previous_filename":"config/policy.json","status":"renamed"}]'
expect_stop "gated-path path=config/policy.json"; done_case

# kintone のゲートに当たらない変更は止めない（ゲートのパスと似た名前を含む）。
new_case check-kintone-other-paths
main_config "${GATED_KINTONE}"
fixture files-7 '[{"filename":"apps/sample/src/desktop/index.ts"},{"filename":".github/workflows/ci.yml"},
  {"filename":".claude/rules/kintone-events.md"},{"filename":"config/environments/staging.example.json"},
  {"filename":"tests/fixtures/project/.mcp.json"},{"filename":"docs/config/policy.json"},
  {"filename":".claude/settings.local.json"},{"filename":"CLAUDE.md"},
  {"filename":"packages/kintone-settings/src/diff.ts"},{"filename":"packages/kintone-settings/tests/plan.test.ts"}]'
check; expect_rc 0; expect_out "result=ok"
grep -q '/files' "${FIXTURE_DIR}/calls.log" || fail "files were not read with the kintone gated_paths"
done_case

# PR のブランチ（と作業ツリー）の設定ファイルは読まない。main が gated_paths を持てば、PR が設定ファイルで
# gated_paths を空にしても止まる。
new_case stop-config-pr-branch-ignored
main_config "${GATED_GAS}"
git -C "${D}/a" fetch -q origin
tgit -C "${D}/a" checkout -q -b claude/12-fix-x origin/main
config_json '[]' > "${D}/a/.claude/repo-workflow.json"
tgit -C "${D}/a" commit -q -am "empty gated_paths"
tgit -C "${D}/a" push -q origin HEAD:refs/heads/claude/12-fix-x
fixture files-7 '[{"filename":".claude/repo-workflow.json"},{"filename":"app/src/appsscript.json"}]'
expect_stop "gated-path path=app/src/appsscript.json"; done_case

# 逆に、PR のブランチが gated_paths を足しても、main が空なら止めない。
new_case check-config-pr-branch-added-ignored
tgit -C "${D}/a" checkout -q -b claude/12-fix-x origin/main
config_json "${GATED_GAS}" > "${D}/a/.claude/repo-workflow.json"
tgit -C "${D}/a" commit -q -am "add gated_paths"
fixture files-7 '[{"filename":".claude/repo-workflow.json"},{"filename":"app/src/appsscript.json"}]'
check; expect_rc 0; expect_out "result=ok"; done_case

# 手元の origin/main が古くても、origin の main の先頭の設定を読む。
new_case stop-config-stale-local-main
old_main="$(git -C "${D}/a" rev-parse origin/main)"
main_config "${GATED_GAS}"
fixture files-7 '[{"filename":"app/src/appsscript.json"}]'
expect_stop "gated-path path=app/src/appsscript.json"
[ "$(git -C "${D}/a" rev-parse origin/main)" != "${old_main}" ] || fail "origin/main was not fetched"
done_case

# main の設定ファイルがない（作業ツリーにあっても読まない）。
new_case stop-config-missing
git -C "${D}/seed" rm -q .claude/repo-workflow.json
tgit -C "${D}/seed" commit -q -m "remove config"
tgit -C "${D}/seed" push -q "${ORIGIN}" HEAD:refs/heads/main
mkdir -p "${D}/a/.claude"
config_json '[]' > "${D}/a/.claude/repo-workflow.json"
expect_stop "config-missing"; done_case

# origin に main がない（main を読めないものとして扱う）。
new_case unknown-config-no-main
git --git-dir="${ORIGIN}" update-ref -d refs/heads/main
expect_unknown "config"; done_case

# ls-remote のパターンは名前の末尾でも一致する。名前が refs/heads/main と完全に一致する ref だけを main とする。
# claude/1-x/refs/heads/main のブランチ（並びで main より前に来る）が gated_paths を空にしていても止まる。
new_case stop-config-decoy-main-branch
main_config "${GATED_GAS}"
tgit -C "${D}/seed" checkout -q -b decoy
config_json '[]' > "${D}/seed/.claude/repo-workflow.json"
tgit -C "${D}/seed" commit -q -am "decoy"
tgit -C "${D}/seed" push -q "${ORIGIN}" HEAD:refs/heads/claude/1-x/refs/heads/main
[ "$(git -C "${D}/a" ls-remote origin refs/heads/main | head -n 1 | cut -f 2)" = "refs/heads/claude/1-x/refs/heads/main" ] \
  || fail "setup: the decoy branch is not listed first"
# 偽のブランチのコミットを手元に置く（PR のブランチを取得済みの状態を模す）。末尾一致で読むと、取得なしで
# gated_paths が空の設定ファイルを読み、止まらずに result=ok になる。
tgit -C "${D}/a" fetch -q origin refs/heads/claude/1-x/refs/heads/main
fixture files-7 '[{"filename":"app/src/appsscript.json"}]'
expect_stop "gated-path path=app/src/appsscript.json"; done_case

# 形が正しくない設定ファイル。
for bad in 'not json' '' '[]' '{"plugin_sha":"0123456789abcdef0123456789abcdef01234567"}' \
  '{"gated_paths":"app/src/appsscript.json"}' '{"gated_paths":[1]}' '{"gated_paths":[null]}' \
  '{"gated_paths":[""]}' '{"gated_paths":["a\nb"]}' '{"gated_paths":[]} {"gated_paths":[]}' '{"gated_paths":null}' \
  '{"gated_paths":false}'; do
  bad_no=$((${bad_no:-0} + 1))
  new_case "stop-config-invalid-${bad_no}"
  main_raw "${bad}"
  expect_stop "config-invalid"; done_case
done

# 設定ファイルが正しくないときは、gated_paths に当たる変更がなくても止める（先の理由があればそれが出る）。
new_case stop-config-invalid-before-ok
main_raw '{"gated_paths":{}}'
fixture files-7 '[{"filename":"src/a.sh"}]'
expect_stop "config-invalid"; done_case

new_case stop-config-invalid-after-evidence
main_raw 'not json'
set_body "Closes #12"
expect_stop "evidence-missing"; done_case

# ---------------------------------------------------------------- マージの結果

new_case merge-refused-409
echo 409 > "${FIXTURE_DIR}/merge.http"
merge; expect_rc 1; expect_out "result=stop pr=7 reason=merge-refused http=409"; expect_put_once; done_case

new_case merge-refused-405
echo 405 > "${FIXTURE_DIR}/merge.http"
merge; expect_rc 1; expect_out "result=stop pr=7 reason=merge-refused http=405"; expect_put_once; done_case

new_case merge-unknown-422
echo 422 > "${FIXTURE_DIR}/merge.http"
merge; expect_rc 3; expect_out "result=unknown step=merge"; expect_put_once; done_case

new_case merge-unknown-500
echo 500 > "${FIXTURE_DIR}/merge.http"
merge; expect_rc 3; expect_out "result=unknown step=merge"; expect_put_once; done_case

# PUT が 405 / 409 以外で失敗したが、GitHub の側ではマージされていた（応答が届かなかったなど）。
# PR を 1 回読み直し、マージ済みなら result=merged とする。PUT はやり直さない。
new_case merge-failed-but-merged
echo 502 > "${FIXTURE_DIR}/merge.http"
: > "${FIXTURE_DIR}/merge.applied"
merge; expect_merged; expect_put_once
# PR の読み取りは、確認の 2 回、PUT の直前の 1 回、失敗した PUT の後の 1 回。
[ "$(grep -c '^GET repos/owner/repo/pulls/7$' "${FIXTURE_DIR}/calls.log")" = 4 ] || fail "PR was not read again after the failed PUT"
done_case

# 405 / 409 は読み直さない（GitHub がマージを拒否した）。
new_case merge-refused-no-reread
echo 409 > "${FIXTURE_DIR}/merge.http"
merge; expect_rc 1; expect_out "result=stop pr=7 reason=merge-refused http=409"
[ "$(grep -c '^GET repos/owner/repo/pulls/7$' "${FIXTURE_DIR}/calls.log")" = 3 ] || fail "PR was read again after 409"
done_case

# 読み直しも失敗したときは unknown step=merge のままにする。
new_case merge-failed-reread-failed
echo 500 > "${FIXTURE_DIR}/merge.http"
: > "${FIXTURE_DIR}/merge.breakpr"
merge; expect_rc 3; expect_out "result=unknown step=merge"; expect_put_once; done_case

# PUT は成功したが、読み直した PR がマージ済みでない。
new_case merge-unknown-verify
: > "${FIXTURE_DIR}/merge.noeffect"
merge; expect_rc 3; expect_out "result=unknown step=verify"; expect_put_once; done_case

# ---------------------------------------------------------------- unknown（読み取りの失敗）

for name in pr-7 issue-12 compare reviews-7 check-runs status; do
  new_case "unknown-${name}"
  : > "${FIXTURE_DIR}/${name}.fail"
  case "${name}" in
    pr-7) step=pr ;;
    issue-12) step="issue issue=12" ;;
    reviews-7) step=reviews ;;
    *) step="${name}" ;;
  esac
  expect_unknown "${step}"
  done_case
done

# files API は 3000 件までしか返さない。一覧の件数が changed_files と違うときは、一覧にないファイルを
# 確かめられないため止める（一覧に止める変更のパスがなくても）。
new_case stop-files-incomplete-mismatch
main_config "${GATED_EXAMPLE}"
fixture files-7 '[{"filename":"src/a.sh"},{"filename":"src/b.sh"}]'
pr_set '.changed_files = 3500'
expect_stop "files-incomplete listed=2 changed_files=3500"; done_case

# 件数が一致しても、3000 件以上のときは止める。
new_case stop-files-incomplete-limit
main_config "${GATED_EXAMPLE}"
fixture files-7 "$(jq -cn '[range(3000) | {filename: "src/f\(.).sh"}]')"
expect_stop "files-incomplete listed=3000 changed_files=3000"; done_case

# 2 ページ目まで読んだ件数で比べる。
new_case check-files-two-pages
main_config "${GATED_EXAMPLE}"
fixture files-7 "$(jq -cn '[range(100) | {filename: "src/f\(.).sh"}]')"
fixture files-7.p2 '[{"filename":"src/last.sh"}]'
check; expect_rc 0; expect_out "result=ok"; done_case

# changed_files が数でない。
new_case unknown-files-no-changed-files
main_config "${GATED_EXAMPLE}"
fixture files-7 '[{"filename":"src/a.sh"}]'
pr_set 'del(.changed_files)'
check; expect_rc 3; expect_out "result=unknown step=files"; done_case

# gated_paths が空のときは一覧を読まないので、件数が違っても止めない。
new_case check-files-mismatch-no-gated-paths
pr_set '.changed_files = 3500'
check; expect_rc 0; expect_out "result=ok"; done_case

new_case unknown-files
main_config "${GATED_EXAMPLE}"
fixture files-7 '[]'
: > "${FIXTURE_DIR}/files-7.fail"
check; expect_rc 3; expect_out "result=unknown step=files"; done_case

# 紐付く Issue が見つからない（404）ときも判定できないとする。
new_case unknown-issue-missing
rm "${FIXTURE_DIR}/issue-12.json"
check; expect_rc 3; expect_out "result=unknown step=issue issue=12"; done_case

new_case unknown-develop
git -C "${D}/a" remote set-url origin "${D}/missing/owner/repo.git"
check; expect_rc 3; expect_out "result=unknown step=develop"; expect_no_put; done_case

new_case unknown-pr-parse
printf 'not json\n' > "${FIXTURE_DIR}/pr-7.json"
check; expect_rc 3; expect_out "result=unknown step=pr"; done_case

new_case unknown-pr-parse-crlf
printf 'not json\n' > "${FIXTURE_DIR}/pr-7.json"
run_crlf check --pr 7 --head "${H}" --develop "${DEVELOP}"; expect_rc 3; expect_out "result=unknown step=pr"; done_case

# ---------------------------------------------------------------- リポジトリの名前

# origin がない。
new_case unknown-no-origin
git -C "${D}/a" remote remove origin
expect_unknown "repo"
[ ! -s "${FIXTURE_DIR}/calls.log" ] || fail "gh was called without an origin"
done_case

# GH_REPO が origin から求めた名前と違うときは、何も読まずに止める。
new_case unknown-gh-repo-mismatch
GH_REPO="other/repo" check; expect_rc 3; expect_out "result=unknown step=repo-mismatch"
[ ! -s "${FIXTURE_DIR}/calls.log" ] || fail "gh was called with a mismatched GH_REPO"
done_case

# GH_REPO がないときは origin の URL の末尾 2 要素を使う（ssh、https、ssh://、セッションのプロキシ、SSH の 443 番の形）。
# URL はつながらないため、PR を読んだ後の develop の読み取りで unknown になる。PR を owner/repo で読んだことを確かめる。
for url in "git@github.com:owner/repo.git" "https://github.com/owner/repo.git" "https://github.com/owner/repo/" \
  "ssh://git@github.com/owner/repo.git" "http://local_proxy@127.0.0.1:34567/git/owner/repo" \
  "ssh://git@ssh.github.com:443/owner/repo.git"; do
  url_no=$((${url_no:-0} + 1))
  new_case "resolve-repo-${url_no}"
  git -C "${D}/a" remote set-url origin "${url}"
  RUN_ENV=(-u GH_REPO)
  check; expect_rc 3; expect_out "result=unknown step=develop"
  [ "$(head -n 1 "${FIXTURE_DIR}/calls.log")" = "GET repos/owner/repo/pulls/7" ] || fail "PR was not read from owner/repo"
  [ "$(head -n 1 "${FIXTURE_DIR}/hosts.log")" = "github.com" ] || fail "GH_HOST was not github.com"
  done_case
done

# gh api の宛先は origin のホストに固定する。GH_HOST か GH_REPO のホストが違えば、何も読まずに止める。
# 1 文字のホスト名（SSH のエイリアス）もそのホストにする（g:/owner/repo の形を含む。ドライブ文字のパスとはみなさない）。
for pair in "https://GHE.example.com/owner/repo.git ghe.example.com" "ssh://git@g/owner/repo.git g" "g:owner/repo.git g" \
  "g:/owner/repo.git g" "C:/owner/repo.git c"; do
  host_case=$((${host_case:-0} + 1))
  new_case "resolve-host-${host_case}"
  git -C "${D}/a" remote set-url origin "${pair% *}"
  RUN_ENV=(-u GH_REPO -u GH_HOST)
  check; expect_rc 3; expect_out "result=unknown step=develop"
  [ "$(head -n 1 "${FIXTURE_DIR}/hosts.log")" = "${pair#* }" ] || fail "GH_HOST was not the origin host ${pair#* }"
  done_case
done
# origin の URL が受け付ける形でないとき（git と解釈がずれうる形）は、何も読まずに止める。
for url in ":owner/repo.git" "git@:owner/repo.git" "github.com:x@[evil.example]:owner/repo" \
  "ssh://github.com/x@[evil.example]/owner/repo" "https://evil.invalid#@github.com/owner/repo" \
  "https://evil.invalid?@github.com/owner/repo" 'https://evil.invalid\@github.com/owner/repo' \
  "https://user:pass@github.com/owner/repo" "localhost::evil.example/owner/repo" "file://github.com/owner/repo" \
  "https://[::1]/owner/repo" "localhost://evil.example/owner/repo" \
  "github.com://evil.example/owner/repo" "git://x@localhost/owner/repo" "ftp://evil.example/owner/repo" \
  "ssh://github.com:4294967318/owner/repo" \
  "https://ghe.example.com:8443/owner/repo.git" "ssh://git@github.com:22/owner/repo.git"; do
  bad_url_no=$((${bad_url_no:-0} + 1))
  new_case "unknown-origin-url-${bad_url_no}"
  git -C "${D}/a" remote set-url origin "${url}"
  RUN_ENV=(-u GH_REPO -u GH_HOST)
  check; expect_rc 3; expect_out "result=unknown step=origin-url"
  [ ! -s "${FIXTURE_DIR}/calls.log" ] || fail "gh was called with an unrecognized origin URL"
  done_case
done
for env_set in "GH_HOST=other.example.com" "GH_REPO=other.example.com/owner/repo"; do
  host_no=$((${host_no:-0} + 1))
  new_case "unknown-host-mismatch-${host_no}"
  RUN_ENV=(-u GH_REPO -u GH_HOST "${env_set}")
  check; expect_rc 3; expect_out "result=unknown step=host-mismatch"
  [ ! -s "${FIXTURE_DIR}/calls.log" ] || fail "gh was called with a mismatched host"
  run merge-main --pr 7 --head "${H}" --main "${H}"; expect_rc 3; expect_out "result=unknown step=host-mismatch"
  [ ! -s "${FIXTURE_DIR}/calls.log" ] || fail "gh was called with a mismatched host (main mode)"
  done_case
done

# ---------------------------------------------------------------- フェーズ（#42）

R="3333333333333333333333333333333333333333"
# main_phase <phase の JSON>: origin の main の設定ファイルに phase を足す（gated_paths は空）。
main_phase() { main_raw "$(config_json '[]' | jq -c --argjson p "$1" '.phase = $p')"; }
# set_reviewed_body [R]: PR 本文の証跡を reviewed=<R> の形にする。
set_reviewed_body() { set_body "Closes #12"$'\n'"$(evidence) reviewed=${1:-${R}}"; }
# compare_reviewed [behind_by]: R...H の compare の応答を置く（2 コミット、2 ファイル）。
compare_reviewed() {
  fixture "compare-${R}" "$(jq -cn --argjson b "${1:-0}" \
    '{status: (if $b > 0 then "diverged" else "ahead" end), ahead_by: 2, behind_by: $b, total_commits: 2,
      files: [{filename: "src/a.sh"}, {filename: "docs/b.md"}]}')"
}
expect_warning() {
  grep -qF "warning: phase=$1: the evidence is self-reported; merge-pr.sh cannot prove that the 2 commit(s) after reviewed=${R} were reviewed" "${D}/stderr" \
    || fail "no self-reported evidence warning"
  grep -qF "warning: files changed after reviewed=${R}: src/a.sh docs/b.md" "${D}/stderr" || fail "no file list warning"
}

# design から beta は reviewed=<R> の形を受け付け、R から H までの変更を警告に出す。
for p in design prototype alpha beta; do
  new_case "check-phase-${p}-reviewed"
  main_phase "\"${p}\""
  set_reviewed_body; compare_reviewed
  check; expect_rc 0; expect_out "result=ok"; expect_warning "${p}"
  grep -qx "GET repos/owner/repo/compare/${R}...${H}" "${FIXTURE_DIR}/calls.log" || fail "R...H was not compared"
  merge; expect_merged; expect_put_once
  done_case
done

# bugfix と production（値なしを含む）は reviewed=<R> の形を証跡としない。R を確かめない。
for p in bugfix production none; do
  new_case "stop-phase-${p}-reviewed"
  [ "${p}" = none ] || main_phase "\"${p}\""
  set_reviewed_body; compare_reviewed
  expect_stop "evidence-missing"
  ! grep -q "compare/${R}" "${FIXTURE_DIR}/calls.log" || fail "R was compared in ${p}"
  done_case
done

# 旧形式の証跡は、どのフェーズでも受け付ける。
for p in design prototype alpha beta bugfix production; do
  new_case "check-phase-${p}-old-evidence"
  main_phase "\"${p}\""
  check; expect_rc 0; expect_out "result=ok"
  merge; expect_merged; done_case
done

# phase の不正値（null、空、未知の値、大文字、末尾の改行、複数行、配列、数）は config-invalid。
for bad in 'null' '""' '"staging"' '"Beta"' '"beta\n"' '"beta\nalpha"' '["beta"]' '1'; do
  phase_bad_no=$((${phase_bad_no:-0} + 1))
  new_case "stop-phase-invalid-${phase_bad_no}"
  main_phase "${bad}"
  expect_stop "config-invalid"; done_case
done

# 設定ファイルがないときは、reviewed=<R> の形でも config-missing。
new_case stop-phase-config-missing-reviewed
git -C "${D}/seed" rm -q .claude/repo-workflow.json
tgit -C "${D}/seed" commit -q -m "remove config"
tgit -C "${D}/seed" push -q "${ORIGIN}" HEAD:refs/heads/main
set_reviewed_body; compare_reviewed
expect_stop "config-missing"; done_case

# PR の本文の phase は読まない（main に phase がなければ production）。
new_case stop-phase-from-body-ignored
set_body "Closes #12"$'\n'"phase: beta"$'\n'"$(evidence) reviewed=${R}"; compare_reviewed
expect_stop "evidence-missing"; done_case

# R が H の祖先でない。
new_case stop-phase-reviewed-not-ancestor
main_phase '"beta"'
set_reviewed_body; compare_reviewed 1
expect_stop "reviewed-not-ancestor reviewed=${R}"; done_case

new_case unknown-phase-compare-reviewed
main_phase '"beta"'
set_reviewed_body
: > "${FIXTURE_DIR}/compare-${R}.json"
: > "${FIXTURE_DIR}/compare-${R}.fail"
expect_unknown "compare-reviewed"; done_case

# R が GitHub にない（compare API が 404）。main 用では reviewed-not-ancestor になる（main-stop-reviewed-missing）。
new_case unknown-phase-reviewed-not-found
main_phase '"beta"'
set_reviewed_body
mv "${FIXTURE_DIR}/compare.json" "${FIXTURE_DIR}/compare-${DEVELOP}.json"
expect_unknown "compare-reviewed"
grep -qF "(HTTP 404)" "${D}/stderr" || fail "R was found by the compare API"
done_case

# R が H と同じ（レビューの後に変更がない）。変更ファイルの警告は出さない。
new_case check-phase-reviewed-is-head
main_phase '"beta"'
set_reviewed_body "${H}"
fixture "compare-${H}" '{"status":"identical","ahead_by":0,"behind_by":0,"total_commits":0,"files":[]}'
check; expect_rc 0; expect_out "result=ok"
! grep -q "files changed after" "${D}/stderr" || fail "file list printed for R = H"
done_case

# reviewed=<R> の形でも、head と develop は H と D に完全に一致し、R は完全な sha である。
new_case stop-phase-reviewed-other-head
main_phase '"beta"'
set_body "Closes #12"$'\n'"$(evidence "${H2}") reviewed=${R}"; compare_reviewed
expect_stop "evidence-missing"; done_case

new_case stop-phase-reviewed-short-sha
main_phase '"beta"'
set_reviewed_body "${R:0:7}"; compare_reviewed
expect_stop "evidence-missing"; done_case

# beta でも、チェックの 0 件は成功とし（check-phase-beta-reviewed）、失敗と実行中は止める（現行どおり）。
new_case stop-phase-beta-check-failed
main_phase '"beta"'
set_reviewed_body; compare_reviewed
fixture check-runs '{"total_count":1,"check_runs":[{"name":"ci","status":"completed","conclusion":"failure"}]}'
expect_stop "check-failed name=ci"; done_case

new_case stop-phase-beta-check-pending
main_phase '"beta"'
set_reviewed_body; compare_reviewed
fixture status '{"state":"pending","statuses":[{"context":"ext","state":"pending"}]}'
expect_stop "check-pending name=ext"; done_case

# beta でも、fork、Draft、読み取りの欠落は現行どおり止める。
new_case stop-phase-beta-fork
main_phase '"beta"'
set_reviewed_body; compare_reviewed
pr_set '.head.repo.full_name = "someone/repo"'
expect_stop "head-from-fork"; done_case

new_case stop-phase-beta-draft
main_phase '"beta"'
set_reviewed_body; compare_reviewed
pr_set '.draft = true'
merge; expect_rc 1; expect_out "result=stop pr=7 reason=draft"; expect_no_put; done_case

for name in issue-12 check-runs status reviews-7 files-7; do
  new_case "unknown-phase-beta-${name}"
  main_raw "$(config_json "${GATED_EXAMPLE}" | jq -c '.phase = "beta"')"
  set_reviewed_body; compare_reviewed
  fixture files-7 '[{"filename":"src/a.sh"}]'
  : > "${FIXTURE_DIR}/${name}.fail"
  case "${name}" in
    issue-12) step="issue issue=12" ;;
    reviews-7) step=reviews ;;
    files-7) step=files ;;
    *) step="${name}" ;;
  esac
  expect_unknown "${step}"
  done_case
done

# 手元の origin/main が fetch の後も origin の main と一致しない（ref が古い）。ls-remote だけ別の sha を返す
# git を PATH の先頭に置いて模す。
mkdir -p "${work}/stale-bin"
REAL_GIT="$(command -v git)"
export REAL_GIT
cat > "${work}/stale-bin/git" <<'STALE'
#!/usr/bin/env bash
if [ "${1:-}" = "ls-remote" ]; then
  out="$("${REAL_GIT}" "$@")" || exit $?
  while IFS=$'\t' read -r sha ref; do
    [ "${ref}" != "refs/heads/main" ] || sha="4444444444444444444444444444444444444444"
    printf '%s\t%s\n' "${sha}" "${ref}"
  done <<< "${out}"
  exit 0
fi
exec "${REAL_GIT}" "$@"
STALE
chmod +x "${work}/stale-bin/git"
new_case unknown-phase-stale-main
saved_path="${PATH}"
export PATH="${work}/stale-bin:${PATH}"
expect_unknown "config"
export PATH="${saved_path}"
done_case

# ---------------------------------------------------------------- 確認と PUT の間の状態の変更（#42）

# once <fixture の名前> <script>: その fixture を 1 回目に読んだ後に script を実行させる。
once() { printf '%s\n' "$2" > "${FIXTURE_DIR}/$1.once.sh"; }
# pr_once <jq filter>: 1 回目の確認の後に pr-7.json を書き換える。
pr_once() {
  once status "jq '$1' '${FIXTURE_DIR}/pr-7.json' > '${FIXTURE_DIR}/t' && mv '${FIXTURE_DIR}/t' '${FIXTURE_DIR}/pr-7.json'"
}

# main が進んだ（フェーズを bugfix に変えた）。M が 1 回目と違えば PUT しない。1 回目の M を固定した後に読む
# compare（R...H）の応答の後に main を進める。
new_case stop-recheck-main-moved
main_phase '"beta"'
set_reviewed_body; compare_reviewed
config_json '[]' | jq -c '.phase = "bugfix"' > "${D}/bugfix.json"
once "compare-${R}" "cp '${D}/bugfix.json' '${D}/seed/.claude/repo-workflow.json' && cd '${D}/seed' \
  && git -c user.name=t -c user.email=t@example.invalid commit -q -am bugfix && git push -q '${ORIGIN}' HEAD:refs/heads/main"
merge; expect_rc 1; expect_out "result=stop pr=7 reason=main-moved actual=$(git --git-dir="${ORIGIN}" rev-parse refs/heads/main)"
expect_no_put; done_case

# main が設定ファイルのないコミットに進んだときは、config-missing ではなく main-moved で止める。
new_case stop-recheck-main-moved-config-missing
main_phase '"beta"'
set_reviewed_body; compare_reviewed
once "compare-${R}" "cd '${D}/seed' && git rm -q .claude/repo-workflow.json \
  && git -c user.name=t -c user.email=t@example.invalid commit -q -m 'remove config' && git push -q '${ORIGIN}' HEAD:refs/heads/main"
merge; expect_rc 1; expect_out "result=stop pr=7 reason=main-moved actual=$(git --git-dir="${ORIGIN}" rev-parse refs/heads/main)"
expect_no_put; done_case

new_case stop-recheck-label
pr_once '.labels += [{name: "gate:blocked"}]'
merge; expect_rc 1; expect_out "result=stop pr=7 reason=label-gate-blocked on=pr"; expect_no_put; done_case

new_case stop-recheck-issue-label
printf '%s\n' '{"number":12,"labels":[{"name":"ai:blocked"}]}' > "${D}/issue-12.json"
once status "cp '${D}/issue-12.json' '${FIXTURE_DIR}/issue-12.json'"
merge; expect_rc 1; expect_out "result=stop pr=7 reason=label-ai-blocked on=issue-12"; expect_no_put; done_case

new_case stop-recheck-head-moved
pr_once ".head.sha = \"${H2}\""
merge; expect_rc 1; expect_out "result=stop pr=7 reason=head-moved actual=${H2}"; expect_no_put; done_case

new_case stop-recheck-base-changed
pr_once '.base.ref = "main"'
merge; expect_rc 1; expect_out "result=stop pr=7 reason=base-not-develop base=main"; expect_no_put; done_case

new_case stop-recheck-draft
pr_once '.draft = true'
merge; expect_rc 1; expect_out "result=stop pr=7 reason=draft"; expect_no_put; done_case

new_case stop-recheck-review-requested
pr_once '.requested_reviewers = [{login: "carol"}]'
merge; expect_rc 1; expect_out "result=stop pr=7 reason=review-requested"; expect_no_put; done_case

new_case stop-recheck-changes-requested
printf '%s\n' '[{"user":{"login":"carol"},"state":"CHANGES_REQUESTED","submitted_at":"2026-12-10T00:00:00Z"}]' > "${D}/reviews.json"
once status "cp '${D}/reviews.json' '${FIXTURE_DIR}/reviews-7.json'"
merge; expect_rc 1; expect_out "result=stop pr=7 reason=changes-requested reviewer=carol"; expect_no_put; done_case

# ---------------------------------------------------------------- フェーズの変更（#42）

# branch_change <develop の変更> <H の変更>: clone h で、develop に 1 つ目の変更（空なら作らない）を push し、
# その子に 2 つ目の変更を作って claude/12-fix-x に push する。DEVELOP、H、PR の head.sha と本文の証跡を合わせる。
# clone a はどちらのコミットも持たない（merge-pr.sh が取得する）。
branch_change() {
  local h="${D}/h"
  git clone -q "${ORIGIN}" "${h}" 2>/dev/null
  git -C "${h}" checkout -q -B work origin/develop
  if [ -n "$1" ]; then
    (cd "${h}" && eval "$1")
    tgit -C "${h}" add -A
    tgit -C "${h}" commit -q -m "base"
    tgit -C "${h}" push -q origin HEAD:refs/heads/develop
    DEVELOP="$(git -C "${h}" rev-parse HEAD)"
  fi
  (cd "${h}" && eval "$2")
  tgit -C "${h}" add -A
  tgit -C "${h}" commit -q --allow-empty -m "head"
  tgit -C "${h}" push -q origin +HEAD:refs/heads/claude/12-fix-x
  H="$(git -C "${h}" rev-parse HEAD)"
  pr_set ".head.sha = \"${H}\""
  set_body "Closes #12"$'\n'"$(evidence)"
}
FRAG=".claude/ext/a/repo-workflow.json"
# frag <内容> [パス]: 断片を書く（既定は FRAG）。
frag() { mkdir -p "$(dirname "${2:-${FRAG}}")" && printf '%s\n' "$1" > "${2:-${FRAG}}"; }
set_phase() { jq -c --argjson p "$1" '.phase = $p' .claude/repo-workflow.json > t && mv t .claude/repo-workflow.json; }

new_case stop-phase-change-add-composite
branch_change "" "set_phase '\"beta\"'"
expect_stop "phase-change"; done_case

new_case stop-phase-change-composite-value
branch_change "set_phase '\"alpha\"'" "set_phase '\"beta\"'"
expect_stop "phase-change"; done_case

new_case stop-phase-change-add-fragment
branch_change "" "frag '{\"phase\":\"beta\"}'"
expect_stop "phase-change"; done_case

new_case stop-phase-change-remove-key
branch_change "frag '{\"phase\":\"alpha\",\"x\":1}'" "frag '{\"x\":1}'"
expect_stop "phase-change"; done_case

new_case stop-phase-change-value
branch_change "frag '{\"phase\":\"alpha\"}'" "frag '{\"phase\":\"beta\"}'"
expect_stop "phase-change"; done_case

new_case stop-phase-change-null
branch_change "frag '{\"phase\":\"alpha\"}'" "frag '{\"phase\":null}'"
expect_stop "phase-change"; done_case

new_case stop-phase-change-delete
branch_change "frag '{\"phase\":\"alpha\"}'" "git rm -q ${FRAG}"
expect_stop "phase-change"; done_case

new_case stop-phase-change-rename-dir
branch_change "frag '{\"phase\":\"alpha\"}'" "git mv .claude/ext/a .claude/ext/b"
expect_stop "phase-change"; done_case

new_case stop-phase-change-rename-out
branch_change "frag '{\"phase\":\"alpha\"}'" "git mv ${FRAG} ${FRAG}.bak"
expect_stop "phase-change"; done_case

new_case stop-phase-change-invalid-json
branch_change "frag '{\"phase\":\"alpha\"}'" "frag 'not json'"
expect_stop "phase-change"; done_case

# JSON として読めない断片の内容が変われば、phase を読めなくても止める。
new_case stop-phase-change-invalid-to-invalid
branch_change "frag 'not json {\"phase\":\"alpha\"}'" "frag 'not json {\"phase\":\"beta\"}'"
expect_stop "phase-change"; done_case

# 引用符付きで出る名前の断片（確かめられない）は unknown。
new_case unknown-phase-change-quoted-name
branch_change "" "frag '{\"x\":1}' '.claude/ext/a\"b/repo-workflow.json'"
expect_unknown "phase-change"; done_case

# 断片の名前に当たらない、引用符付きで出る名前（.claude/docs/example"repo-workflow.json）は止めない。
docs_quoted() { mkdir -p .claude/docs && printf '{}\n' > '.claude/docs/example"repo-workflow.json'; }
new_case check-phase-quoted-other-path
branch_change "docs_quoted" ":"
check; expect_rc 0; expect_out "result=ok"
merge; expect_merged; done_case

# 断片は .claude/ext/ の下の 1 階層だけ（#43）。それより深いパスは、phase を変えても、引用符付きの名前でも断片としない。
new_case check-phase-deep-fragment-ignored
branch_change "" "frag '{\"phase\":\"beta\"}' .claude/ext/a/b/repo-workflow.json"
check; expect_rc 0; expect_out "result=ok"; done_case

new_case check-phase-deep-quoted-ignored
branch_change "" "frag '{\"x\":1}' '.claude/ext/a/b\"c/repo-workflow.json'"
check; expect_rc 0; expect_out "result=ok"; done_case

# 値が同じなら、書式の変更、ほかのキーの変更、phase のない断片の改名、gated_paths の変更では止めない。
new_case check-phase-unchanged
branch_change "frag '{\"phase\":\"alpha\",\"x\":1}'; frag '{\"x\":1}' .claude/ext/c/repo-workflow.json" \
  "frag '{
  \"x\": 2,
  \"phase\": \"alpha\"
}'; git mv .claude/ext/c .claude/ext/d; jq -c '.gated_paths = [\"a\"]' .claude/repo-workflow.json > t && mv t .claude/repo-workflow.json"
check; expect_rc 0; expect_out "result=ok"
merge; expect_merged; done_case

# beta でも止める。
new_case stop-phase-change-beta
main_phase '"beta"'
branch_change "" "frag '{\"phase\":\"bugfix\"}'"
set_reviewed_body; compare_reviewed
expect_stop "phase-change"; done_case

# H を取得できない（PR の head のブランチに H がない）。
new_case unknown-phase-change-head-missing
H="5555555555555555555555555555555555555555"
pr_set ".head.sha = \"${H}\""
set_body "Closes #12"$'\n'"$(evidence)"
expect_unknown "phase-change"; done_case

# PR の head のブランチは取得できるが、H がない（ファイルの一覧を読めない）。
new_case unknown-phase-change-list-failed
branch_change "" ":"
H="5555555555555555555555555555555555555555"
pr_set ".head.sha = \"${H}\""
set_body "Closes #12"$'\n'"$(evidence)"
expect_unknown "phase-change"; done_case

# ---------------------------------------------------------------- 曖昧な応答と取り込まれた先（#42）

# 状態コードのない失敗（成功か失敗か判別できない）。読み直してマージ済みなら merged。PUT はやり直さない。
new_case merge-ambiguous-applied
: > "${FIXTURE_DIR}/merge.ambiguous"
: > "${FIXTURE_DIR}/merge.applied"
merge; expect_merged; expect_put_once; done_case

new_case merge-ambiguous-not-applied
: > "${FIXTURE_DIR}/merge.ambiguous"
merge; expect_rc 3; expect_out "result=unknown step=merge"; expect_put_once; done_case

# 読み直した PR がマージ済みでも、取り込まれた base か head が違えば merged としない。
new_case merge-ambiguous-other-base
: > "${FIXTURE_DIR}/merge.ambiguous"
: > "${FIXTURE_DIR}/merge.applied"
echo main > "${FIXTURE_DIR}/merge.base"
merge; expect_rc 3; expect_out "result=unknown step=merge"; expect_put_once; done_case

new_case merge-ambiguous-other-head
: > "${FIXTURE_DIR}/merge.ambiguous"
: > "${FIXTURE_DIR}/merge.applied"
echo "${H2}" > "${FIXTURE_DIR}/merge.head"
merge; expect_rc 3; expect_out "result=unknown step=merge"; expect_put_once; done_case

new_case merge-verify-other-head
echo "${H2}" > "${FIXTURE_DIR}/merge.head"
merge; expect_rc 3; expect_out "result=unknown step=verify"; expect_put_once; done_case

# マージコミットの親が D、H の順でなければ merged としない（H でない head、develop が動いた後のマージ）。
new_case merge-ambiguous-other-parent
: > "${FIXTURE_DIR}/merge.ambiguous"
: > "${FIXTURE_DIR}/merge.applied"
fixture commit "{\"sha\":\"${MERGE_SHA}\",\"parents\":[{\"sha\":\"${DEVELOP}\"},{\"sha\":\"${H2}\"}]}"
merge; expect_rc 3; expect_out "result=unknown step=merge"; expect_put_once; done_case

new_case merge-verify-develop-moved
fixture commit "{\"sha\":\"${MERGE_SHA}\",\"parents\":[{\"sha\":\"${H2}\"},{\"sha\":\"${H}\"}]}"
merge; expect_rc 3; expect_out "result=unknown step=verify"; expect_put_once; done_case

# ---------------------------------------------------------------- PUT の直前の読み直し（#42）

# 2 回目の確認の後（2 回目の status の後）に base が変わる。PUT の直前の読み直しで止める。
new_case stop-final-read-base-changed
printf '%s\n' "jq '.base.ref = \"main\"' '${FIXTURE_DIR}/pr-7.json' > '${FIXTURE_DIR}/t' && mv '${FIXTURE_DIR}/t' '${FIXTURE_DIR}/pr-7.json'" \
  > "${D}/retarget.sh"
once status "cp '${D}/retarget.sh' '${FIXTURE_DIR}/status.once.sh'"
merge; expect_rc 1; expect_out "result=stop pr=7 reason=pr-changed"; expect_no_put
[ -f "${FIXTURE_DIR}/status.once.sh.done" ] && [ ! -f "${FIXTURE_DIR}/status.once.sh" ] || fail "base was not changed in the second pass"
done_case

# 1 回目と 2 回目でレビューの状態が違う（APPROVED の後に DISMISSED）。
new_case stop-review-changed
fixture reviews-7 '[{"user":{"login":"carol"},"state":"APPROVED","submitted_at":"2026-12-10T00:00:00Z"}]'
printf '%s\n' '[{"user":{"login":"carol"},"state":"APPROVED","submitted_at":"2026-12-10T00:00:00Z"},
  {"user":{"login":"carol"},"state":"DISMISSED","submitted_at":"2026-12-11T00:00:00Z"}]' > "${D}/reviews.json"
once status "cp '${D}/reviews.json' '${FIXTURE_DIR}/reviews-7.json'"
merge; expect_rc 1; expect_out "result=stop pr=7 reason=review-changed"; expect_no_put; done_case

# ---------------------------------------------------------------- PUT の直前の最終確認（#42）

# once2 <fixture の名前> <script>: その fixture を 2 回目に読んだ後（2 回目の確認の中）に script を実行させる。
once2() {
  printf '%s\n' "$2" > "${D}/once2-$1.sh"
  once "$1" "cp '${D}/once2-$1.sh' '${FIXTURE_DIR}/$1.once.sh'"
}

# 2 回目のレビューの読み取りの後に変更の要求が来る。
new_case stop-final-review-changes-requested
printf '%s\n' '[{"user":{"login":"carol"},"state":"CHANGES_REQUESTED","submitted_at":"2026-12-11T00:00:00Z"}]' > "${D}/reviews.json"
once2 reviews-7 "cp '${D}/reviews.json' '${FIXTURE_DIR}/reviews-7.json'"
merge; expect_rc 1; expect_out "result=stop pr=7 reason=review-changed"; expect_no_put; done_case

# 2 回目の R...H の compare の間に main が beta から bugfix に進む。
new_case stop-final-main-moved
main_phase '"beta"'
set_reviewed_body; compare_reviewed
config_json '[]' | jq -c '.phase = "bugfix"' > "${D}/bugfix.json"
once2 "compare-${R}" "cp '${D}/bugfix.json' '${D}/seed/.claude/repo-workflow.json' && cd '${D}/seed' \
  && git -c user.name=t -c user.email=t@example.invalid commit -q -am bugfix && git push -q '${ORIGIN}' HEAD:refs/heads/main"
merge; expect_rc 1; expect_out "result=stop pr=7 reason=main-moved actual=$(git --git-dir="${ORIGIN}" rev-parse refs/heads/main)"
expect_no_put; done_case

# 2 回目の確認の間（status の後）に develop が進む。
new_case stop-final-develop-moved
once2 status "cd '${D}/seed' && git -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m dev \
  && git push -q '${ORIGIN}' HEAD:refs/heads/develop"
merge; expect_rc 1; expect_out "result=stop pr=7 reason=develop-moved actual=$(git --git-dir="${ORIGIN}" rev-parse refs/heads/develop)"
expect_no_put; done_case

# 2 回目の確認の後に本文から証跡が消える。
new_case stop-final-evidence-removed
once2 status "jq '.body = \"Closes #12\"' '${FIXTURE_DIR}/pr-7.json' > '${FIXTURE_DIR}/t' && mv '${FIXTURE_DIR}/t' '${FIXTURE_DIR}/pr-7.json'"
merge; expect_rc 1; expect_out "result=stop pr=7 reason=pr-changed"; expect_no_put; done_case

# 2 回目の確認の後に、gate:blocked の Issue への Closes が本文に足される。
new_case stop-final-blocked-issue-linked
fixture issue-13 '{"number":13,"labels":[{"name":"gate:blocked"}]}'
once2 status "jq '.body += \"\\nCloses #13\"' '${FIXTURE_DIR}/pr-7.json' > '${FIXTURE_DIR}/t' && mv '${FIXTURE_DIR}/t' '${FIXTURE_DIR}/pr-7.json'"
merge; expect_rc 1; expect_out "result=stop pr=7 reason=pr-changed"; expect_no_put
grep -q '^GET repos/owner/repo/issues/13$' "${FIXTURE_DIR}/calls.log" && fail "issue 13 was read before the final check" || true
done_case

# 2 回目の Issue の読み取りの後に、紐付く Issue に gate:blocked が付く。
new_case stop-final-issue-label
printf '%s\n' '{"number":12,"state":"open","labels":[{"name":"gate:blocked"}]}' > "${D}/issue-12.json"
once2 issue-12 "cp '${D}/issue-12.json' '${FIXTURE_DIR}/issue-12.json'"
merge; expect_rc 1; expect_out "result=stop pr=7 reason=label-gate-blocked on=issue-12"; expect_no_put; done_case

# 2 つの Issue に、2 回目の確認の後にラベルが付く。最終確認は Issue を 1 件ずつ読んで止めるため、先に読んだ Issue の
# 理由を出す。check は、すべての Issue を読んだ後に gate:blocked から順に確かめるため、同じ状態で別の理由を出す。
# final_two_issues <Issue 13 を変えるコマンド>: Issue 12 に gate:needs-human を付け、Issue 13 を変えて merge する。
final_two_issues() {
  fixture issue-13 '{"number":13,"labels":[]}'
  set_body "Closes #12"$'\n'"Closes #13"$'\n'"$(evidence)"
  printf '%s\n' '{"number":12,"labels":[{"name":"gate:needs-human"}]}' > "${D}/issue-12.json"
  once2 issue-13 "cp '${D}/issue-12.json' '${FIXTURE_DIR}/issue-12.json' && $1"
  merge; expect_rc 1; expect_out "result=stop pr=7 reason=label-needs-human on=issue-12"; expect_no_put
  [ "$(grep -c '^GET repos/owner/repo/issues/13$' "${FIXTURE_DIR}/calls.log")" = 2 ] || fail "issue 13 was read after the stop"
}
new_case stop-final-two-issues-label
printf '%s\n' '{"number":13,"labels":[{"name":"gate:blocked"}]}' > "${D}/issue-13.json"
final_two_issues "cp '${D}/issue-13.json' '${FIXTURE_DIR}/issue-13.json'"
check; expect_rc 1; expect_out "result=stop pr=7 reason=label-gate-blocked on=issue-13"; done_case
new_case stop-final-second-issue-unreadable
final_two_issues ": > '${FIXTURE_DIR}/issue-13.fail'"
check; expect_rc 3; expect_out "result=unknown step=issue issue=13"; done_case

# 2 回目の確認の後に PR 自身に付いたラベルは、PR の状態の違いとして止める（main 用は main-stop-final-pr-label）。
new_case stop-final-pr-label
once2 status "jq '.labels += [{name: \"gate:needs-human\"}]' '${FIXTURE_DIR}/pr-7.json' > '${FIXTURE_DIR}/t' && mv '${FIXTURE_DIR}/t' '${FIXTURE_DIR}/pr-7.json'"
merge; expect_rc 1; expect_out "result=stop pr=7 reason=pr-changed"; expect_no_put; done_case

# 最終確認の PR で base.sha だけが変わる。
new_case stop-final-base-sha
once2 status "jq '.base.sha = \"${H2}\"' '${FIXTURE_DIR}/pr-7.json' > '${FIXTURE_DIR}/t' && mv '${FIXTURE_DIR}/t' '${FIXTURE_DIR}/pr-7.json'"
merge; expect_rc 1; expect_out "result=stop pr=7 reason=pr-changed"; expect_no_put; done_case

# ---------------------------------------------------------------- 作業ツリーの位置と NUL（#42）

# サブディレクトリで実行しても、フェーズの変更を見つける。
new_case stop-phase-change-from-subdir
branch_change "" "frag '{\"phase\":\"beta\"}'"
mkdir -p "${D}/a/sub"
RUN_SUBDIR=sub expect_stop "phase-change"; done_case

new_case check-ok-from-subdir
mkdir -p "${D}/a/sub"
RUN_SUBDIR=sub check; expect_rc 0; expect_out "result=ok"; done_case

# 設定ファイルの NUL は消さずに config-invalid とする（消すと "be\0ta" が beta になる）。
new_case stop-phase-config-nul
printf '{"plugin_sha":"%s","gated_paths":[],"phase":"be\0ta"}\n' "${PLUGIN_SHA}" > "${D}/seed/.claude/repo-workflow.json"
tgit -C "${D}/seed" commit -q -am "nul"
tgit -C "${D}/seed" push -q "${ORIGIN}" HEAD:refs/heads/main
set_reviewed_body; compare_reviewed
expect_stop "config-invalid"; done_case

# 断片の NUL も消さない（"al\0pha" を alpha と同じとしない）。
frag_nul() { mkdir -p "$(dirname "${FRAG}")" && printf '{"phase":"al\0pha"}\n' > "${FRAG}"; }
new_case stop-phase-change-nul
branch_change "frag '{\"phase\":\"alpha\"}'" "frag_nul"
expect_stop "phase-change"; done_case

# ---------------------------------------------------------------- main 用モード（#43）

# new_main_case <name> [phase]: main（phase の設定、自己保護のパスの見本のファイルを持つ）
# から develop を作り直し、PR 31（Issue 131 に紐付く）を develop にマージした形にする。PR 7 は develop -> main。
# M は main の先頭、H は develop の先頭。clone w で develop を進める。
MAIN_SEEDS=".claude/settings.json .claude/hooks/h.sh scripts/run-checks.sh CLAUDE.md .github/workflows/ci.yml"
new_main_case() {
  local f
  new_case "$1"
  for f in ${MAIN_SEEDS}; do mkdir -p "${D}/seed/$(dirname "${f}")" && echo seed > "${D}/seed/${f}"; done
  tgit -C "${D}/seed" add -A
  main_raw "$(config_json '[]' | jq -c --arg p "${2:-beta}" '.phase = $p')"
  M="$(git --git-dir="${ORIGIN}" rev-parse refs/heads/main)"
  git --git-dir="${ORIGIN}" update-ref refs/heads/develop "${M}"
  git clone -q "${ORIGIN}" "${D}/w" 2>/dev/null
  git -C "${D}/w" checkout -q develop
  H="${M}"
  dev_pr 31 "mkdir -p src && echo a > src/a.txt"
  MAIN_PHASE="${2:-beta}"
  main_pr_sync
}
# dev_pr <n> <変更のコマンド> [本文の証跡を書かない]: clone w で develop から claude/<n+100>-x を作って変更し、
# develop へ --no-ff でマージして push する。commits/<c>/pulls の応答と、PR と Issue のラベルを置く。H を進める。
dev_pr() {
  local n="$1" w="${D}/w" x p1 c body
  git -C "${w}" checkout -q -B "claude/$((n + 100))-x" develop
  (cd "${w}" && eval "$2")
  tgit -C "${w}" add -A
  tgit -C "${w}" commit -q --allow-empty -m "pr ${n}"
  x="$(git -C "${w}" rev-parse HEAD)"
  git -C "${w}" checkout -q develop
  tgit -C "${w}" merge -q --no-ff --no-edit -m "Merge pull request #${n}" "${x}"
  tgit -C "${w}" push -q origin develop
  p1="$(git -C "${w}" rev-parse HEAD^1)"
  c="$(git -C "${w}" rev-parse HEAD)"
  body="Closes #$((n + 100))"
  [ -n "${3:-}" ] || body+=$'\n\n'"develop-merge-evidence: head=${x} develop=${p1} review=APPROVE"
  fixture "pr-${n}" "$(jq -cn --argjson n "${n}" --arg c "${c}" --arg x "${x}" --arg b "${body}" '{number: $n,
    state: "closed", merged: true, merge_commit_sha: $c, merged_at: "2026-12-10T00:00:00Z", base: {ref: "develop"},
    head: {ref: "claude/\($n + 100)-x", sha: $x}, labels: [], body: $b}')"
  fixture "pulls-${c}" "[$(cat "${FIXTURE_DIR}/pr-${n}.json")]"
  fixture "issue-${n}" "{\"number\":${n},\"labels\":[]}"
  fixture "issue-$((n + 100))" "{\"number\":$((n + 100)),\"labels\":[]}"
  H="${c}"
  LAST_PR_COMMIT="${c}"
}
# included_cmd <n> <jq filter>: 含まれる PR n（pr-<n> と、pulls-<c> の一覧の要素）を書き換えるコマンドを出す。
included_cmd() {
  local c
  c="pulls-$(jq -r .merge_commit_sha "${FIXTURE_DIR}/pr-$1.json")"
  printf "cd '%s' && jq '%s' pr-%s.json > t && mv t pr-%s.json && jq 'map(%s)' %s.json > t && mv t %s.json" \
    "${FIXTURE_DIR}" "$2" "$1" "$1" "$2" "${c}" "${c}"
}
included_set() { (eval "$(included_cmd "$@")"); }
# before_final <script>: 1 回目の確認の後、最終確認の読み取りの前に script を実行させる。
before_final() { once user "$1"; }
# main_pr_sync: PR 7 を develop -> main の形（head は H、本文の証跡は H、M、MAIN_PHASE）にし、compare M...H の件数を置く。
main_pr_sync() {
  pr_set ".base.ref = \"main\" | .base.sha = \"${M}\" | .head.ref = \"develop\" | .head.sha = \"${H}\""
  set_body "Closes #12"$'\n\n'"$(main_evidence)"
  fixture "compare-${M}" "{\"total_commits\":$(git --git-dir="${ORIGIN}" rev-list --count "${H}" "^${M}")}"
}
main_evidence() { echo "main-merge-evidence: head=${1:-${H}} main=${2:-${M}} phase=${3:-${MAIN_PHASE}}"; }
check_main() { run check-main --pr 7 --head "${H}" --main "${M}"; }
merge_main() { run merge-main --pr 7 --head "${H}" --main "${M}"; }
expect_stop_main() {
  check_main; expect_rc 1; expect_out "result=stop pr=7 reason=$1"
  merge_main; expect_rc 1; expect_out "result=stop pr=7 reason=$1"
  expect_no_put
}
expect_unknown_main() {
  check_main; expect_rc 3; expect_out "result=unknown step=$1"
  merge_main; expect_rc 3; expect_out "result=unknown step=$1"
  expect_no_put
}
# main_change <変更のコマンド>: PR 32 として develop に変更を足し、PR 7 を合わせる。
main_change() { dev_pr 32 "$1"; main_pr_sync; }

new_main_case main-check-ok
check_main; expect_rc 0; expect_out "result=ok"; expect_no_put
grep -qF "warning: phase=beta: main-merge-evidence and develop-merge-evidence are self-reported" "${D}/stderr" \
  || fail "no self-reported evidence warning"
grep -qF "note: no checks on ${H}; phase=beta permits this" "${D}/stderr" || fail "no note about zero checks"
grep -q '^GET repos/owner/repo/issues/31$' "${FIXTURE_DIR}/calls.log" || fail "included PR labels were not read"
grep -q '^GET repos/owner/repo/issues/131$' "${FIXTURE_DIR}/calls.log" || fail "included PR issue was not read"
done_case

new_main_case main-merge-ok
merge_main; expect_merged
expect_put_once
grep -qx "PUT repos/owner/repo/pulls/7/merge merge_method=merge sha=${H}" "${FIXTURE_DIR}/calls.log" \
  || fail "PUT was not called with merge_method=merge and sha=H"
grep -qF "フェーズ beta の規則で Claude が main にマージした（${MERGE_SHA}）" "${D}/stderr" \
  || fail "no comment guidance"
# 条件の全件の確認は 1 回だけで、最終確認では履歴と差分を読み直さない。
[ "$(grep -c "^GET repos/owner/repo/compare/" "${FIXTURE_DIR}/calls.log")" = 1 ] || fail "history was read twice"
done_case

# 2 つの PR と、reviewed=<R> の形の証跡を含む履歴。R は、その PR の head の祖先でなければならない。
reviewed_case() {
  new_main_case "$1"
  dev_pr 32 "echo b > b.txt"
  included_set 32 ".body += \" reviewed=$(git -C "${D}/w" rev-parse "${2/LAST/${LAST_PR_COMMIT}}")\""
  main_pr_sync
}
for r in LAST^2 LAST^2~1; do
  reviewed_no=$((${reviewed_no:-0} + 1))
  reviewed_case "main-check-two-prs-reviewed-${reviewed_no}" "${r}"
  check_main; expect_rc 0; expect_out "result=ok"; done_case
done
# 存在しないコミットと、実在するが head の祖先でないコミット（マージコミット自身）。
reviewed_case main-stop-reviewed-missing "${H2}"
expect_stop_main "reviewed-not-ancestor pr=32 reviewed=${H2}"; done_case
reviewed_case main-stop-reviewed-not-ancestor LAST
expect_stop_main "reviewed-not-ancestor pr=32 reviewed=${LAST_PR_COMMIT}"; done_case

# base が main の PR がまだ 1 件もマージされていない（閉じただけの PR は数えない）。
new_main_case main-stop-first-main-pr
fixture main-pulls '[{"merged_at":null}]'
expect_stop_main "first-main-pr"
fixture main-pulls '[]'
expect_stop_main "first-main-pr"; done_case
new_main_case main-check-merged-main-pr-page2
fixture main-pulls '[{"merged_at":null}]'
fixture main-pulls.p2 '[{"merged_at":"2026-12-01T00:00:00Z"}]'
check_main; expect_rc 0; expect_out "result=ok"; done_case
new_main_case main-unknown-main-pulls
: > "${FIXTURE_DIR}/main-pulls.fail"
expect_unknown_main "main-pulls"; done_case

# 手元の refs/replace で M の設定ファイルを beta のものに差し替えても、M の実際の内容を読む。
new_main_case main-stop-replace-ref bugfix
git -C "${D}/a" fetch -q origin
beta_blob="$(config_json '[]' | jq -c '.phase = "beta"' | git -C "${D}/a" hash-object -w --stdin)"
git -C "${D}/a" replace "$(git -C "${D}/a" rev-parse "${M}:.claude/repo-workflow.json")" "${beta_blob}"
set_body "$(main_evidence "${H}" "${M}" beta)"
expect_stop_main "phase-not-allowed phase=bugfix"; done_case

# フェーズ: design から beta だけを受け付ける。
for p in design prototype alpha beta; do
  new_main_case "main-check-phase-${p}" "${p}"
  check_main; expect_rc 0; expect_out "result=ok"
  merge_main; expect_merged; done_case
done
for p in bugfix production; do
  new_main_case "main-stop-phase-${p}" "${p}"
  expect_stop_main "phase-not-allowed phase=${p}"; done_case
done
new_main_case main-stop-phase-none
main_raw "$(config_json '[]')"
git --git-dir="${ORIGIN}" update-ref refs/heads/develop "$(git -C "${D}/w" rev-parse develop)"
M="$(git --git-dir="${ORIGIN}" rev-parse refs/heads/main)"
pr_set ".base.sha = \"${M}\""
expect_stop_main "phase-not-allowed phase=production"; done_case
for bad in '"staging"' 'null' '"Beta"'; do
  main_bad_no=$((${main_bad_no:-0} + 1))
  new_main_case "main-stop-phase-invalid-${main_bad_no}"
  main_raw "$(config_json '[]' | jq -c --argjson p "${bad}" '.phase = $p')"
  M="$(git --git-dir="${ORIGIN}" rev-parse refs/heads/main)"
  pr_set ".base.sha = \"${M}\""
  expect_stop_main "config-invalid"; done_case
done
# 証跡の行の完全一致。
new_main_case main-stop-evidence-missing
set_body "Closes #12"
expect_stop_main "evidence-missing"; done_case
new_main_case main-stop-evidence-other-phase
set_body "$(main_evidence "${H}" "${M}" alpha)"
expect_stop_main "evidence-missing"; done_case
new_main_case main-stop-evidence-other-main
set_body "$(main_evidence "${H}" "${H2}")"
expect_stop_main "evidence-missing"; done_case
new_main_case main-stop-evidence-other-head
set_body "$(main_evidence "${H2}")"
expect_stop_main "evidence-missing"; done_case
new_main_case main-stop-evidence-inline
set_body "see $(main_evidence)"
expect_stop_main "evidence-missing"; done_case
new_main_case main-stop-evidence-suffix
set_body "$(main_evidence) ok"
expect_stop_main "evidence-missing"; done_case
new_main_case main-check-evidence-crlf
set_body "Closes #12"$'\r\n'"  $(main_evidence)  "$'\r\n'
check_main; expect_rc 0; expect_out "result=ok"; done_case

# M が origin の main の先頭でない（古い M）。H が develop の先頭でない。
new_main_case main-stop-main-stale
real_m="${M}"
M="${H2}"
set_body "$(main_evidence)"
# GitHub の PR の base の sha も古い M のまま（origin の main だけが進んだ形）。
pr_set ".base.sha = \"${M}\""
expect_stop_main "main-moved actual=${real_m}"; done_case
new_main_case main-stop-develop-moved
tgit -C "${D}/w" commit -q --allow-empty -m "direct" && git -C "${D}/w" push -q origin develop
expect_stop_main "develop-moved actual=$(git -C "${D}/w" rev-parse HEAD)"; done_case

# PR の形。
new_main_case main-stop-base
pr_set '.base.ref = "develop"'
expect_stop_main "base-not-main base=develop"; done_case
new_main_case main-stop-head-ref
pr_set '.head.ref = "release/1.0"'
expect_stop_main "head-not-develop head=release/1.0"; done_case
new_main_case main-stop-draft
pr_set '.draft = true'
expect_stop_main "draft"; done_case
new_main_case main-stop-fork
pr_set '.head.repo.full_name = "someone/repo"'
expect_stop_main "head-from-fork"; done_case
new_main_case main-stop-head-moved
pr_set ".head.sha = \"${H2}\""
expect_stop_main "head-moved actual=${H2}"; done_case
# GitHub の PR の base の sha が M でなければ止める（PUT は base の sha を指定できない）。
new_main_case main-stop-base-moved
pr_set ".base.sha = \"${H2}\""
expect_stop_main "base-moved actual=${H2}"; done_case
new_main_case main-stop-base-sha-missing
pr_set 'del(.base.sha)'
expect_stop_main "base-moved actual=none"; done_case
new_main_case main-stop-merged
pr_set '.state = "closed" | .merged = true'
expect_stop_main "merged"; done_case
new_main_case main-stop-mergeable-false
pr_set '.mergeable = false'
expect_stop_main "mergeable-false"; done_case
# mergeable は、止めるラベルより先に判定する。PR が開いているかは、本文を読むより先に判定する。
new_main_case main-stop-mergeable-false-before-label
pr_set '.mergeable = false | .labels += [{name: "gate:blocked"}]'
expect_stop_main "mergeable-false"; done_case
new_main_case main-stop-not-open-before-body
pr_set '.state = "closed" | .body = 5'
expect_stop_main "not-open"; done_case

# 止めるラベル: PR、PR の Issue、含まれる PR、含まれる PR の Issue。
new_main_case main-stop-label-pr
pr_set '.labels += [{name: "gate:needs-human"}]'
expect_stop_main "label-needs-human on=pr"; done_case
new_main_case main-stop-label-issue
fixture issue-12 '{"number":12,"labels":[{"name":"gate:blocked"}]}'
expect_stop_main "label-gate-blocked on=issue-12"; done_case
new_main_case main-stop-label-included-pr
fixture issue-31 '{"number":31,"labels":[{"name":"gate:needs-human"}]}'
expect_stop_main "label-needs-human on=pr-31"; done_case
new_main_case main-stop-label-included-issue
fixture issue-131 '{"number":131,"labels":[{"name":"ai:blocked"}]}'
expect_stop_main "label-ai-blocked on=issue-131"; done_case
new_main_case main-unknown-included-issue-missing
rm "${FIXTURE_DIR}/issue-131.json"
expect_unknown_main "issue issue=131"; done_case

# 手動の関連付け（timeline の connected）は相手を特定できないため止める。
new_main_case main-stop-linked-pr
fixture timeline-7 '[{"event":"connected"}]'
expect_stop_main "linked-issue-unidentified on=pr"; done_case
new_main_case main-stop-linked-included
fixture timeline-31 '[{"event":"cross-referenced"},{"event":"connected"}]'
expect_stop_main "linked-issue-unidentified on=pr-31"; done_case
new_main_case main-unknown-timeline
: > "${FIXTURE_DIR}/timeline-7.fail"
expect_unknown_main "timeline issue=7"; done_case
# クローズキーワード: 同じリポジトリの Issue（リポジトリ名付きと URL）のラベルを読み、別のリポジトリなら止める。
new_main_case main-stop-qualified-issue-label
fixture issue-13 '{"number":13,"labels":[{"name":"gate:blocked"}]}'
set_body "closes Owner/repo#13"$'\n'"$(main_evidence)"
expect_stop_main "label-gate-blocked on=issue-13"
main_pr_sync
included_set 31 '.body += "\nFixes https://github.com/owner/repo/issues/13"'
expect_stop_main "label-gate-blocked on=issue-13"; done_case
new_main_case main-stop-other-repo-issue
set_body "Closes other/repo#13"$'\n'"$(main_evidence)"
expect_stop_main "linked-issue-unidentified on=pr"
main_pr_sync
included_set 31 '.body += "\nresolve https://github.com/other/repo/issues/13"'
expect_stop_main "linked-issue-unidentified on=pr-31"; done_case

# レビュー。
new_main_case main-stop-review-requested
pr_set '.requested_reviewers = [{login: "carol"}]'
expect_stop_main "review-requested"; done_case
new_main_case main-stop-changes-requested
fixture reviews-7 '[{"user":{"login":"carol"},"state":"CHANGES_REQUESTED","submitted_at":"2026-12-10T00:00:00Z"}]'
expect_stop_main "changes-requested reviewer=carol"; done_case

# チェック: 失敗、取り消し、時間切れ、実行中、待機中は止める。skipped と neutral は止めない。
for c in completed:failure completed:cancelled completed:timed_out completed:action_required in_progress: queued: waiting:; do
  main_check_no=$((${main_check_no:-0} + 1))
  new_main_case "main-stop-check-${main_check_no}"
  fixture check-runs "$(jq -cn --arg s "${c%%:*}" --arg c "${c#*:}" '{total_count: 1,
    check_runs: [{name: "ci", status: $s, conclusion: (if $c == "" then null else $c end)}]}')"
  if [ "${c%%:*}" = completed ]; then expect_stop_main "check-failed name=ci"; else expect_stop_main "check-pending name=ci"; fi
  done_case
done
new_main_case main-stop-status-pending
fixture status '{"state":"pending","statuses":[{"context":"ext","state":"pending"}]}'
expect_stop_main "check-pending name=ext"; done_case
new_main_case main-check-skipped-neutral
fixture check-runs '{"total_count":2,"check_runs":[{"name":"a","status":"completed","conclusion":"skipped"},
  {"name":"b","status":"completed","conclusion":"neutral"}]}'
check_main; expect_rc 0; expect_out "result=ok"
! grep -qF "no checks on" "${D}/stderr" || fail "note about zero checks with two checks"
done_case
new_main_case main-stop-status-page2
fixture status '{"state":"failure","total_count":2,"statuses":[{"context":"a","state":"success"}]}'
fixture status.p2 '{"state":"failure","total_count":2,"statuses":[{"context":"b","state":"error"}]}'
expect_stop_main "check-failed name=b"; done_case
new_main_case main-unknown-checks-incomplete
fixture status '{"state":"success","total_count":101,"statuses":[{"context":"a","state":"success"}]}'
expect_unknown_main "status"; done_case

# main_config_merge <設定の JSON>: 設定の変更を develop に push し、人間が develop を main へマージした形（main の
# マージコミット。develop は持たない）にする。M はそのマージコミット。
main_config_merge() {
  local w="${D}/w"
  git -C "${w}" checkout -q develop
  printf '%s\n' "$1" > "${w}/.claude/repo-workflow.json"
  tgit -C "${w}" commit -q -am "config"
  tgit -C "${w}" push -q origin develop
  git -C "${w}" fetch -q origin
  git -C "${w}" checkout -q -B mm origin/main
  tgit -C "${w}" merge -q --no-ff --no-edit develop
  tgit -C "${w}" push -q origin HEAD:refs/heads/main
  M="$(git -C "${w}" rev-parse mm)"
  git -C "${w}" checkout -q develop
}
# 含まれる変更の特定。
new_main_case main-stop-direct-push
tgit -C "${D}/w" commit -q --allow-empty -m "direct" && git -C "${D}/w" push -q origin develop
H="$(git -C "${D}/w" rev-parse HEAD)"; main_pr_sync
expect_stop_main "unattributed-commit commit=${H}"; done_case
new_main_case main-stop-merge-without-pr
dev_pr 32 "echo b > b.txt"
rm "${FIXTURE_DIR}/pulls-${LAST_PR_COMMIT}.json"
main_pr_sync
expect_stop_main "unattributed-commit commit=${LAST_PR_COMMIT}"; done_case
# 親が 3 つのマージコミット。2 つ目の親を head とする PR があっても止める。
new_main_case main-stop-octopus
for b in o1 o2; do
  git -C "${D}/w" checkout -q -B "${b}" develop
  echo "${b}" > "${D}/w/${b}.txt" && tgit -C "${D}/w" add -A && tgit -C "${D}/w" commit -q -m "${b}"
done
git -C "${D}/w" checkout -q develop
tgit -C "${D}/w" merge -q --no-ff --no-edit o1 o2 2>/dev/null
tgit -C "${D}/w" push -q origin develop
H="$(git -C "${D}/w" rev-parse HEAD)"
[ "$(git -C "${D}/w" rev-list --parents -n 1 HEAD | wc -w)" = 4 ] || fail "setup: not an octopus merge"
jq --arg c "${H}" --arg x "$(git -C "${D}/w" rev-parse o1)" '.merge_commit_sha = $c | .head.sha = $x | [.]' \
  "${FIXTURE_DIR}/pr-31.json" > "${FIXTURE_DIR}/pulls-${H}.json"
main_pr_sync
expect_stop_main "unattributed-commit commit=${H}"; done_case
# PR の head がマージコミットの 2 つ目の親と違う。
new_main_case main-stop-pr-other-head
included_set 31 ".head.sha = \"${H2}\""
expect_stop_main "unattributed-commit commit=${LAST_PR_COMMIT}"; done_case
new_main_case main-stop-pr-other-merge-commit
jq --arg x "${H2}" '.[0].merge_commit_sha = $x' "${FIXTURE_DIR}/pulls-${LAST_PR_COMMIT}.json" > "${D}/t" \
  && mv "${D}/t" "${FIXTURE_DIR}/pulls-${LAST_PR_COMMIT}.json"
expect_stop_main "unattributed-commit commit=${LAST_PR_COMMIT}"; done_case
# 条件に合う PR が 2 件あれば、どちらの変更か決められない。
new_main_case main-stop-two-prs-one-commit
jq '. + [.[0] | .number = 39]' "${FIXTURE_DIR}/pulls-${LAST_PR_COMMIT}.json" > "${D}/t" \
  && mv "${D}/t" "${FIXTURE_DIR}/pulls-${LAST_PR_COMMIT}.json"
expect_stop_main "unattributed-commit commit=${LAST_PR_COMMIT}"; done_case
new_main_case main-stop-pr-base-main
jq '.[0].base.ref = "main"' "${FIXTURE_DIR}/pulls-${LAST_PR_COMMIT}.json" > "${D}/t" \
  && mv "${D}/t" "${FIXTURE_DIR}/pulls-${LAST_PR_COMMIT}.json"
expect_stop_main "unattributed-commit commit=${LAST_PR_COMMIT}"; done_case
new_main_case main-stop-develop-evidence-missing
dev_pr 32 "echo b > b.txt" no-evidence
main_pr_sync
expect_stop_main "develop-evidence-missing pr=32"; done_case
new_main_case main-stop-nothing-to-merge
H="${M}"; main_pr_sync
git --git-dir="${ORIGIN}" update-ref refs/heads/develop "${M}"
expect_stop_main "nothing-to-merge"; done_case
# 履歴の件数が compare API と違う（浅い clone などで一覧が欠ける）、PR の一覧や compare を読めない。
new_main_case main-unknown-history-count
fixture "compare-${M}" '{"total_commits":99}'
expect_unknown_main "history"; done_case
new_main_case main-unknown-history-pulls
: > "${FIXTURE_DIR}/pulls-${LAST_PR_COMMIT}.fail"
expect_unknown_main "history-pulls commit=${LAST_PR_COMMIT}"; done_case
new_main_case main-unknown-included-pr
: > "${FIXTURE_DIR}/pr-31.fail"
expect_unknown_main "included-pr pr=31"; done_case
# 変更ファイルの一覧を読めない（git diff-tree の失敗）。
mkdir -p "${work}/diff-bin"
printf '%s\n' '#!/usr/bin/env bash' '[ "${1:-}" != "diff-tree" ] || exit 128' 'exec "${REAL_GIT}" "$@"' > "${work}/diff-bin/git"
chmod +x "${work}/diff-bin/git"
new_main_case main-unknown-diff-tree
saved_path="${PATH}"
export PATH="${work}/diff-bin:${PATH}"
expect_unknown_main "files"
export PATH="${saved_path}"
done_case
new_main_case main-unknown-compare
: > "${FIXTURE_DIR}/compare-${M}.fail"
expect_unknown_main "compare"; done_case
new_main_case main-unknown-checks
: > "${FIXTURE_DIR}/check-runs.fail"
expect_unknown_main "check-runs"; done_case

# 自己保護のパス（gated_paths は空）× 操作: 追加、変更、削除、改名元、種別変更（通常ファイルをシンボリックリンクにする）。
# main 用モードは、自己保護のパスと gated_paths を git diff-tree の一覧（含まれる PR ごとと、M から H まで）に当てる。
# files API は使わない（check と merge が gated_paths のためだけに使う）。
SP_PATHS=".claude/repo-workflow.json .claude/ext/a/b/repo-workflow.json .claude/settings.local.json .claude/hooks/new.sh
  .claude/rules/x.md .claude/docs-refresh.json .claude/routines/x.sh .github/workflows/x.yml .github/dependabot.yml
  .github/CODEOWNERS scripts/validate-repo.sh scripts/tests/test-validate-repo.sh scripts/new.py CODEOWNERS docs/CODEOWNERS
  REVIEW.md .mcp.json .gitmodules CLAUDE.md sub/dir/CLAUDE.md CLAUDE.local.md sub/CLAUDE.local.md AGENTS.md sub/AGENTS.md
  .Claude/Settings.json SCRIPTS/a.sh packages/x/.claude/settings.json packages/x/.claude/skills/y/SKILL.md sub/.mcp.json
  Sub/.Claude/Rules/a.md"
for p in ${SP_PATHS}; do
  for op in add modify delete rename-from type-change; do
    case "${op}" in
      add) cmd="mkdir -p '$(dirname "${p}")' && echo x >> '${p}'" ;;
      modify) cmd="echo y >> '${p}'" ;;
      delete) cmd="git rm -q '${p}'" ;;
      rename-from) cmd="mkdir -p other && git mv '${p}' other/moved.txt" ;;
      type-change) cmd="rm '${p}' && ln -s ../x '${p}'" ;;
    esac
    # 設定ファイルは M に必ずあるため、追加は作れない（変更の試験が同じパスを確かめる）。
    [ "${p}:${op}" != ".claude/repo-workflow.json:add" ] || continue
    # git は .gitmodules をシンボリックリンクにできない（invalid path）ため、ファイルからサブモジュール（gitlink）に変える。
    [ "${p}:${op}" != ".gitmodules:type-change" ] || cmd="git rm -q .gitmodules && git init -q .gitmodules && tgit -C .gitmodules commit -q --allow-empty -m s"
    seed="${p}"; [ "${op}" != add ] || seed=unrelated.txt
    MAIN_SEEDS="${seed}" new_main_case "main-stop-self-protected-${op}-${p//\//_}"
    main_change "${cmd}"
    expect_stop_main "self-protected path=${p}"; done_case
  done
done
# 変更、削除、改名元、実行権限、シンボリックリンク、サブモジュール、ディレクトリをファイルに変える。
main_sp() {
  new_main_case "main-stop-self-protected-$1"
  main_change "$2"
  expect_stop_main "self-protected path=$3"; done_case
}
main_sp modify "echo y >> CLAUDE.md" CLAUDE.md
main_sp delete "git rm -q .github/workflows/ci.yml" .github/workflows/ci.yml
main_sp rename-from "mkdir -p other && git mv .claude/hooks/h.sh other/h.sh" .claude/hooks/h.sh
main_sp chmod "git update-index --chmod=+x scripts/run-checks.sh && chmod +x scripts/run-checks.sh" scripts/run-checks.sh
main_sp symlink "rm .claude/settings.json && ln -s ../x .claude/settings.json" .claude/settings.json
main_sp submodule "git init -q .claude/hooks/sub && tgit -C .claude/hooks/sub commit -q --allow-empty -m s" .claude/hooks/sub
# 下の階層の .claude そのものがサブモジュール（一覧には .claude だけが出る）。
main_sp nested-claude-submodule "git init -q packages/x/.claude && tgit -C packages/x/.claude commit -q --allow-empty -m s" \
  packages/x/.claude
# 作業ツリーの .gitmodules の ignore = all があっても、サブモジュールの変更を見つける。
new_main_case main-stop-self-protected-submodule-ignored
main_change "git init -q .claude/hooks/sub && tgit -C .claude/hooks/sub commit -q --allow-empty -m s"
printf '[submodule "s"]\n\tpath = .claude/hooks/sub\n\turl = ../s\n\tignore = all\n' > "${D}/a/.gitmodules"
git -C "${D}/a" fetch -q origin
[ -z "$(git -C "${D}/a" diff-tree -r --name-only "${M}" "${H}" -- .claude)" ] || fail "setup: the submodule change is not ignored"
expect_stop_main "self-protected path=.claude/hooks/sub"; done_case
for p in .claude .github scripts; do
  new_main_case "main-stop-self-protected-dir-to-file-${p#.}"
  main_change "git rm -q -r ${p} && echo x > ${p}"
  check_main; expect_rc 1; expect_out_re "^result=stop pr=7 reason=self-protected path=${p/./\\.}(/[a-z/.-]+)?\$"
  merge_main; expect_rc 1; expect_out_re "^result=stop pr=7 reason=self-protected path=${p/./\\.}(/[a-z/.-]+)?\$"
  expect_no_put; done_case
done

# 自己保護のパスと名前が似ているだけのファイルと、ルートだけを保護する名前の下の階層のファイルは止めない。
new_main_case main-check-similar-paths
main_change "mkdir -p docs/scripts sub/.github sub/my.claude sub/.claude2 && echo x > docs/CLAUDE.txt && echo x > docs/scripts/a.sh \
  && echo x > sub/.github/a.yml && echo x > sub/REVIEW.md && echo x > MYAGENTS.md && echo x > scripts2 && echo x > .claudeignore \
  && echo x > sub/.claudeignore && echo x > sub/my.claude/x && echo x > sub/.claude2/x && echo x > sub/x.mcp.json \
  && echo x > sub/.mcp.json.bak && echo x > sub/CODEOWNERS && echo x > sub/.gitmodules"
check_main; expect_rc 0; expect_out "result=ok"; done_case

# gated_paths は PR ごとの変更に当てる（後の PR で元に戻しても止める）。
new_main_case main-stop-gated-per-pr
main_config_merge "$(config_json '["src/*"]' | jq -c '.phase = "beta"')"
dev_pr 34 "echo b > src/b.txt"
dev_pr 35 "git rm -q src/b.txt"
main_pr_sync
expect_stop_main "gated-path path=src/b.txt"; done_case

# 自己保護のパスが gated_paths にも当たるときは、自己保護の理由を出す。
new_main_case main-stop-self-protected-before-gated
main_config_merge "$(config_json '["scripts/*"]' | jq -c '.phase = "beta"')"
dev_pr 34 "echo x > scripts/x.sh"
main_pr_sync
expect_stop_main "self-protected path=scripts/x.sh"; done_case

# 改行を含む名前は、そのままパターンに当て、出力では ? に置き換える。
new_main_case main-stop-gated-newline
main_config_merge "$(config_json '["private[[:space:]]*"]' | jq -c '.phase = "beta"')"
dev_pr 34 "echo x > \$'private\\nreport'"
main_pr_sync
expect_stop_main "gated-path path=private?report"; done_case

# main だけにある変更（develop にない）も、M と H の差分として自己保護に当てる。
new_main_case main-stop-main-only-change
echo changed > "${D}/seed/.claude/settings.json"
tgit -C "${D}/seed" commit -q -am "hotfix on main"
tgit -C "${D}/seed" push -q "${ORIGIN}" HEAD:refs/heads/main
M="$(git --git-dir="${ORIGIN}" rev-parse refs/heads/main)"
main_pr_sync
expect_stop_main "self-protected path=.claude/settings.json"; done_case

# diff.relative の設定があり、サブディレクトリから実行しても、リポジトリ全体の変更を自己保護に当てる。
new_main_case main-stop-self-protected-diff-relative
main_change "echo x >> .claude/settings.json"
git -C "${D}/a" config diff.relative true
mkdir -p "${D}/a/src"
RUN_SUBDIR=src expect_stop_main "self-protected path=.claude/settings.json"; done_case

# 1 回目の確認の後の変更は、PUT の直前の最終確認で止める。
# final_case <name> <script> <reason>
final_case() {
  new_main_case "main-stop-final-$1"
  before_final "$2"
  merge_main; expect_rc 1; expect_out "result=stop pr=7 reason=$3"
  expect_no_put
  [ -f "${FIXTURE_DIR}/user.once.sh.done" ] || fail "stopped before the final check"
  done_case
}
# fx_write <fixture> <json>: fixture を書き換えるコマンド。pr7_cmd <jq filter>: PR 7 を書き換えるコマンド。
fx_write() { printf "echo '%s' > \"\${FIXTURE_DIR}/%s.json\"" "$2" "$1"; }
pr7_cmd() { printf "cd \"\${FIXTURE_DIR}\" && jq '%s' pr-7.json > t && mv t pr-7.json" "$1"; }
RUN_OK='{"name":"ci","status":"completed","conclusion":"success"}'
final_case pr-body "$(pr7_cmd '.body += " "')" "pr-changed"
final_case pr-base-sha "$(pr7_cmd ".base.sha = \"${H2}\"")" "base-moved actual=${H2}"
final_case pr-draft "$(pr7_cmd '.draft = true')" "draft"
final_case pr-closed "$(pr7_cmd '.state = "closed"')" "not-open"
final_case pr-label "$(pr7_cmd '.labels += [{name: "gate:needs-human"}]')" "label-needs-human on=pr"
final_case pr-review-requested "$(pr7_cmd '.requested_reviewers = [{login: "carol"}]')" "review-requested"
final_case pr-linked "$(fx_write timeline-7 '[{"event":"connected"}]')" "linked-issue-unidentified on=pr"
final_case issue-label "$(fx_write issue-12 '{"labels":[{"name":"gate:blocked"}]}')" "label-gate-blocked on=issue-12"
final_case changes-requested \
  "$(fx_write reviews-7 '[{"user":{"login":"carol"},"state":"CHANGES_REQUESTED","submitted_at":"2026-12-11T00:00:00Z"}]')" \
  "changes-requested reviewer=carol"
final_case review-changed \
  "$(fx_write reviews-7 '[{"user":{"login":"carol"},"state":"APPROVED","submitted_at":"2026-12-11T00:00:00Z"}]')" "review-changed"
final_case check-failed "$(fx_write check-runs "{\"total_count\":1,\"check_runs\":[${RUN_OK/success/failure}]}")" "check-failed name=ci"
final_case check-pending "$(fx_write status '{"statuses":[{"context":"ext","state":"pending"}]}')" "check-pending name=ext"
final_case check-added "$(fx_write check-runs "{\"total_count\":1,\"check_runs\":[${RUN_OK}]}")" "pr-changed"
final_case included-label "$(fx_write issue-31 '{"labels":[{"name":"gate:blocked"}]}')" "label-gate-blocked on=pr-31"
final_case included-issue-label "$(fx_write issue-131 '{"labels":[{"name":"gate:needs-human"}]}')" "label-needs-human on=issue-131"
final_case included-linked "$(fx_write timeline-31 '[{"event":"connected"}]')" "linked-issue-unidentified on=pr-31"
# included_final <name> <jq filter> <reason>: 含まれる PR 31 を最終確認の前に書き換える。
included_final() {
  new_main_case "main-stop-final-$1"
  fixture issue-13 '{"number":13,"labels":[{"name":"gate:blocked"}]}'
  before_final "$(included_cmd 31 "$2")"
  merge_main; expect_rc 1; expect_out "result=stop pr=7 reason=$3"
  expect_no_put; done_case
}
included_final included-body '.body += "\nedited"' "pr-changed"
included_final included-evidence-removed '.body = "Closes #131"' "develop-evidence-missing pr=31"
included_final included-issue-linked '.body += "\nCloses #13"' "label-gate-blocked on=issue-13"

new_main_case main-stop-final-main-moved
before_final "cd '${D}/seed' && git -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m m \
  && git push -q '${ORIGIN}' HEAD:refs/heads/main"
merge_main; expect_rc 1; expect_out "result=stop pr=7 reason=main-moved actual=$(git --git-dir="${ORIGIN}" rev-parse refs/heads/main)"
[ "$(git --git-dir="${ORIGIN}" rev-parse refs/heads/main)" != "${M}" ] || fail "setup: main did not move"
expect_no_put; done_case
new_main_case main-stop-final-develop-moved
before_final "cd '${D}/w' && git -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m dev \
  && git push -q origin develop"
merge_main; expect_rc 1; expect_out "result=stop pr=7 reason=develop-moved actual=$(git --git-dir="${ORIGIN}" rev-parse refs/heads/develop)"
[ "$(git --git-dir="${ORIGIN}" rev-parse refs/heads/develop)" != "${H}" ] || fail "setup: develop did not move"
expect_no_put; done_case

# 実行者を読めなければ PUT しない。曖昧な応答は、マージ先、親、実行者を照合する。PUT は 1 回だけ。
new_main_case main-unknown-user
: > "${FIXTURE_DIR}/user.fail"
merge_main; expect_rc 3; expect_out "result=unknown step=user"; expect_no_put; done_case
new_main_case main-merge-ambiguous-applied
: > "${FIXTURE_DIR}/merge.ambiguous"; : > "${FIXTURE_DIR}/merge.applied"
merge_main; expect_merged; expect_put_once; done_case
new_main_case main-merge-ambiguous-not-applied
: > "${FIXTURE_DIR}/merge.ambiguous"
merge_main; expect_rc 3; expect_out "result=unknown step=merge"; expect_put_once; done_case
new_main_case main-merge-ambiguous-other-actor
: > "${FIXTURE_DIR}/merge.ambiguous"; : > "${FIXTURE_DIR}/merge.applied"; echo someone > "${FIXTURE_DIR}/merge.by"
merge_main; expect_rc 3; expect_out "result=unknown step=merge"; expect_put_once; done_case
new_main_case main-merge-ambiguous-other-base
: > "${FIXTURE_DIR}/merge.ambiguous"; : > "${FIXTURE_DIR}/merge.applied"; echo develop > "${FIXTURE_DIR}/merge.base"
merge_main; expect_rc 3; expect_out "result=unknown step=merge"; expect_put_once; done_case
# main が最後の読み直しと PUT の間に動いた（マージコミットの 1 つ目の親が M でない）。
new_main_case main-merge-verify-main-moved
fixture commit "{\"sha\":\"${MERGE_SHA}\",\"parents\":[{\"sha\":\"${H2}\"},{\"sha\":\"${H}\"}]}"
merge_main; expect_rc 3; expect_out "result=unknown step=verify"; expect_put_once; done_case
new_main_case main-merge-refused
echo 409 > "${FIXTURE_DIR}/merge.http"
merge_main; expect_rc 1; expect_out "result=stop pr=7 reason=merge-refused http=409"; expect_put_once; done_case

# ---------------------------------------------------------------- 引数

new_case bad-args
for args in "" "check" "push --pr 7 --head ${H} --develop ${DEVELOP}" \
  "check --pr 07 --head ${H} --develop ${DEVELOP}" "check --pr x --head ${H} --develop ${DEVELOP}" \
  "check --pr 7 --head ${H:0:7} --develop ${DEVELOP}" "check --pr 7 --head ${H} --develop ABC" \
  "check --pr 7 --head ${H}" "check --pr 7 --head ${H} --develop ${DEVELOP} --extra 1" \
  "check --pr 7 --head ${DEVELOP^^} --develop ${DEVELOP}" "check --pr 7 --head ${H} --develop" \
  "check --pr 7 --head ${H} --main ${DEVELOP}" "check-main --pr 7 --head ${H} --develop ${DEVELOP}" \
  "check-main --pr 7 --head ${H}" "merge-main --pr 7 --head ${H} --main ${DEVELOP:0:7}" \
  "merge-main --pr 7 --head ${H} --main ${DEVELOP} --develop ${DEVELOP}" "check-main --pr x --head ${H} --main ${DEVELOP}"; do
  # shellcheck disable=SC2086
  run ${args}
  [ "${RC}" = 2 ] || fail "args '${args}': exit code ${RC}, expected 2"
  [[ "${OUT}" == "result=invalid-args detail="* ]] || fail "args '${args}': output ${OUT}"
done
[ ! -s "${FIXTURE_DIR}/calls.log" ] || fail "gh was called for invalid args"
done_case

echo "passed: ${passed}, failed: ${failed}"
[ "${failed}" -eq 0 ]
