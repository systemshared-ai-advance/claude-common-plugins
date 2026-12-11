#!/usr/bin/env bash
# base が develop の PR を、マージの直前の条件を確かめてからマージする（マージコミット）。
# 規則: consumer リポジトリの .claude/rules/repository-workflow.md 3.1。手順書: repo-workflow:issue-pickup 6 章。
# このスクリプトは試験の実行とレビューをしない。PR 本文の証跡の行
#   develop-merge-evidence: head=<H> develop=<D> review=APPROVE
#   develop-merge-evidence: head=<H> develop=<D> review=APPROVE reviewed=<R>   （フェーズが design から beta のときだけ）
# が、マージの時点の PR の先頭（H）と develop の先頭（D）に対するものであることと、PR の状態がマージしてよい
# 形であることだけを確かめる。証跡の行は表示用で、自己申告である。reviewed=<R> の形では、R が H の祖先であることを
# compare API で確かめ、R から H までのコミット数と変更ファイルを標準エラーに警告として出す。R の後の変更が
# レビューされたことは、このスクリプトでは証明できない（残余リスク）。
#
# フェーズは、origin の main を取得して固定した sha（M）の .claude/repo-workflow.json の phase から読む
# （design、prototype、alpha、beta、bugfix、production。キーがなければ production）。PR の head、Issue、PR 本文、
# コメントからは読まない。bugfix と production は reviewed=<R> の形を証跡としない（evidence-missing）。
# どのフェーズでも、D と H の間で、合成済み設定（.claude/repo-workflow.json）と断片（.claude/ext/*/repo-workflow.json）
# の phase が追加、削除、変更されれば（ファイルの削除と改名を含む）phase-change で止める（人間がマージする）。
# 使うのは、consumer の main の .claude/repo-workflow.json の plugin_sha が指す claude-common-plugins の
# コミットにあるこのファイルの写しである（PR のブランチやセッションが読み込んだプラグインのものは使わない）。
# 取得の手順は repo-workflow:issue-pickup の「スクリプトの取得」。
#
# 使い方（clone の作業ツリーで実行する。リモートは origin）:
#   merge-pr.sh check --pr <n> --head <H> --develop <D>
#   merge-pr.sh merge --pr <n> --head <H> --develop <D>
#
# 結果は 1 行で標準出力に出す。
#   result=ok                                    （check: 条件をすべて満たす）
#   result=merged pr=<n> merge_sha=<sha>         （merge: マージした）
#   result=stop pr=<n> reason=<r> [k=v]          （条件を満たさない。マージしない）
#   result=unknown step=<s>                      （状態を確認できない。マージしない）
#   result=invalid-args detail=<...>             （引数の誤り）
# 終了コード: 0 = ok / merged、1 = stop、2 = 引数の誤り（何もしない）、3 = unknown。
#
# 確かめる順（最初に当てはまった理由で止まる）:
#   not-open / merged、base-not-develop base=<ref>、head-is-lock、head-from-fork、head-moved actual=<sha>、
#   develop-moved actual=<sha|none>、not-up-to-date behind_by=<k>、draft（merge のときだけ）、
#   label-gate-blocked on=<pr|issue-N>、label-ai-blocked on=...、label-needs-human on=...、
#   review-requested、changes-requested reviewer=<login>、check-failed name=<name>、check-pending name=<name>、
#   mergeable-false、evidence-missing、config-missing、config-invalid、main-moved actual=<sha>（merge の再読のときだけ）、
#   reviewed-not-ancestor reviewed=<R>、files-incomplete listed=<k> changed_files=<n>、gated-path path=<path>、
#   phase-change、review-changed と pr-changed（merge のときだけ。1 回目と 2 回目のレビューの状態が違う、または
#   PUT の直前の最終確認の PR とレビューの状態が 2 回目と違う）。最終確認では、紐付く Issue の止めるラベル
#   （label-*）、main-moved、develop-moved も出す。
# フェーズと止める変更のパスは、M の .claude/repo-workflow.json の phase と gated_paths から読む。M は、
# origin の main を git fetch して git rev-parse で得た sha で、その後に git ls-remote で読んだ main と一致することを
# 確かめる。作業ツリーと PR のブランチの設定ファイルは読まない。
#   そのコミットに設定ファイルがない: result=stop reason=config-missing。
#   JSON でない、オブジェクトでない、gated_paths が空でない文字列（制御文字を含まない）の配列でない、
#   phase があり 6 つの値のどれとも完全に一致しない（null、空、配列を含む）: result=stop reason=config-invalid。
#   main を読めない（fetch の失敗、main がない、ls-remote の失敗、名前が refs/heads/main と完全に一致する行が
#   2 行以上、fetch の後の ls-remote の main が M と違う）: result=unknown step=config。
# phase-change を確かめるため、H と D のコミットが手元になければ、origin の PR の head のブランチと develop を
# git fetch する。それでもなければ result=unknown step=phase-change。
# ls-remote の結果は、ref の名前が refs/heads/main、refs/heads/develop と完全に一致する行だけを使う
# （ls-remote のパターンは名前の末尾でも一致するため、claude/x/refs/heads/main のようなブランチを除く）。
# develop がないときは result=stop reason=develop-moved actual=none、ls-remote の失敗と、完全に一致する行が
# 2 行以上のときは result=unknown step=develop。
# gated_paths が空でないときは、PR の files API（3000 件まで）の一覧の件数を PR の changed_files と比べる。
#   違うとき、または changed_files が 3000 以上のとき: result=stop reason=files-incomplete（一覧にないファイルを
#   確かめられないため）。changed_files が数でないとき: result=unknown step=files。
# merge は、すべて満たすときに、PUT の直前にすべての条件をもう一度確かめ（PR、Issue、レビュー、チェック、M）、
# M が 1 回目と違えば main-moved で止める。すべて満たすときだけ
# PUT repos/{owner}/{repo}/pulls/{n}/merge（merge_method=merge、sha=H）を 1 回呼ぶ。
#   HTTP 405 / 409 は result=stop reason=merge-refused http=<code>。ほかの失敗は PR を 1 回読み直し、
#   マージ済みで base が develop、head が H なら result=merged、そうでなければ result=unknown step=merge。
#   マージ済みのときは、マージコミットの親が D、H の順であることも確かめる。
#   PUT は再試行しない。成功の後に PR を読み直し、同じ条件のときだけ result=merged を出す（違えば unknown step=verify）。
#   PUT の直前の最終確認（PR の state、base、head、draft、ラベル、レビューの依頼、本文、紐付く Issue の止めるラベル、
#   人ごとの最新のレビュー、origin の main と develop の先頭）と PUT の間の変更は防げない（残余リスク）。
# name= と path= は行の最後のキーで、その後ろはすべてデータである（制御文字は ? に置き換える）。
# 使うコマンドは bash、git、gh、jq と、jq の出力から CR を除き設定ファイルの NUL を置き換える tr だけである（gh api の --jq は使わない）。
# GitHub のリポジトリは origin の URL の末尾 2 要素で決める。GH_REPO があり、それと違えば
# result=unknown step=repo-mismatch で止める。
set -euo pipefail

if [ "${BASH_VERSINFO[0]}" -lt 4 ] || { [ "${BASH_VERSINFO[0]}" -eq 4 ] && [ "${BASH_VERSINFO[1]}" -lt 2 ]; }; then
  echo "merge-pr.sh: bash 4.2 or later is required (running ${BASH_VERSION})" >&2
  echo "result=unknown step=bash-4.2-required"
  exit 3
fi

readonly REMOTE="origin"
readonly LOCK_BRANCH="claude/active-work"
readonly RE_SHA='^[0-9a-f]{40}([0-9a-f]{24})?$'
export GIT_TERMINAL_PROMPT=0 GH_PROMPT_DISABLED=1

# consumer の設定ファイル（origin の main から読む）。
readonly CONFIG_PATH=".claude/repo-workflow.json"
# M（load_config が固定した origin の main の sha）と、M の設定ファイルの phase（キーがなければ production）。
# EXPECT_MAIN は merge の 2 回目の確認で、1 回目の M を入れる。
MAIN_SHA="" PHASE="" EXPECT_MAIN=""
# run_checks が読んだ PR の状態（JQ_PR_SNAP）と、人ごとの最新のレビューの状態。
PR_SNAP="" REVIEW_SNAP="" PR_AUTHOR="" ISSUES=""
# マージを止める変更のパス（bash のパターン。* は / にも一致する）。load_config が設定ファイルの
# gated_paths で埋める。PR の変更ファイル（名前を変えたファイルは元の名前も）のどれかが当てはまれば gated-path で止める。
GATED_PATHS=()

# jq の出力から CR を除く（pickup.sh と同じ。Windows の jq.exe は改行を CRLF で出力する）。jq の終了コードを返す。
jq() {
  local -a st
  command jq "$@" | tr -d '\r'
  st=("${PIPESTATUS[@]}")
  [ "${st[0]}" -eq 0 ] || return "${st[0]}"
  return "${st[1]}"
}

usage() {
  printf '%s\n' 'usage:' \
    '  merge-pr.sh check --pr <n> --head <H> --develop <D>' \
    '  merge-pr.sh merge --pr <n> --head <H> --develop <D>' >&2
}

bad_args() {
  echo "result=invalid-args detail=$*"
  echo "merge-pr.sh: $*" >&2
  usage
  exit 2
}

stop() {
  echo "result=stop pr=${PR} reason=$*"
  exit 1
}

unknown() {
  echo "result=unknown step=$*"
  exit 3
}

# repo_of <url または owner/repo>: 末尾 2 要素を owner/repo の形で出す（ssh、https、ssh://、プロキシの URL、
# ホスト名付きの GH_REPO を同じ規則で扱う）。
repo_of() {
  local r="$1"
  r="${r%/}"
  r="${r%.git}"
  r="${r//:/\/}"
  local name="${r##*/}" rest="${r%/*}"
  local owner="${rest##*/}"
  printf '%s/%s' "${owner}" "${name}"
}

# リポジトリは origin の URL から決める。GH_REPO があれば、origin から求めた名前と一致することを確かめる
# （大文字と小文字は区別しない）。一致しなければ repo-mismatch で止める（何も読まない）。
resolve_repo() {
  local url
  url=$(git remote get-url "${REMOTE}" 2>/dev/null) || unknown "repo"
  REPO=$(repo_of "${url}")
  [[ "${REPO}" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || unknown "repo"
  if [ -n "${GH_REPO:-}" ]; then
    local g
    g=$(repo_of "${GH_REPO}")
    [ "${g,,}" = "${REPO,,}" ] || unknown "repo-mismatch"
  fi
}

# gh_list <path>: --paginate で全ページを読み、配列を 1 つにまとめて出す。
gh_list() {
  local raw
  raw=$(gh api --paginate "$1") || return 1
  printf '%s' "${raw}" | jq -cs 'map(if type == "array" then . else [.] end) | add // []'
}

# PR から、紐付く Issue 番号を 1 行ずつ出す jq（pickup.sh の JQ_PR_LINKS と同じ正規表現。重複は除く）。
readonly JQ_PR_LINKS='[ ((.head.ref // "") | capture("^claude/(?<n>[0-9]+)-") | .n),
  ((.body // "") | scan("(?i)\\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?):?[ \\t]+#([0-9]+)\\b") | .[0])
  | tonumber ] | unique | .[] | tostring'

# ラベルの名前を 1 行ずつ出す jq の式の、ラベルごとの判定（gate:blocked、ai:blocked、gate:needs-human の順）。
# PR の状態の比較に使う値（merge の 2 回目の確認と PUT の直前の最終確認を比べる）。本文は証跡と Issue の紐付けを含む。
readonly JQ_PR_SNAP='[.state, .merged, .base.ref, .base.sha, .head.ref, .head.sha, .draft,
  ([(.labels // [])[].name] | sort), (((.requested_reviewers // []) + (.requested_teams // [])) | length), .body]'
# 人ごとの最新のレビューの状態（$a は PR の作成者。作成者と COMMENTED は数えない）。
readonly JQ_REVIEW_SNAP='map(select((.user.login // "") != "" and .user.login != $a
    and (.state == "APPROVED" or .state == "CHANGES_REQUESTED" or .state == "DISMISSED")))
  | group_by(.user.login) | map(sort_by(.submitted_at // "") | last | [.user.login, .state])'

readonly JQ_STOP_LABELS='(.labels // []) | map(.name) as $l
  | [("gate:blocked", "ai:blocked", "gate:needs-human") | . as $x | ($l | any(. == $x)) | if . then "1" else "0" end]
  | join(" ")'

# remote_ref_sha <完全な ref の名前>: origin のその ref の sha を出す。名前が完全に一致する行だけを使う
# （ls-remote のパターンは末尾一致でも当たるため）。ref がなければ空を出す。ls-remote の失敗は 1、
# 一致する行が 2 行以上は 2 を返す。
remote_ref_sha() {
  local out sha ref found="" n=0
  out=$(git ls-remote "${REMOTE}" "$1" 2>/dev/null) || return 1
  while IFS=$'\t' read -r sha ref; do
    [ "${ref}" = "$1" ] || continue
    n=$((n + 1))
    found="${sha}"
  done <<< "${out}"
  [ "${n}" -le 1 ] || return 2
  printf '%s' "${found}"
}

# PR の files API が返すファイルの数の上限。
readonly FILES_LIMIT=3000

# load_config: origin の main を取得して M を固定し、M の設定ファイルから PHASE と GATED_PATHS を読む。
# 読めなければ stop（config-missing、config-invalid、main-moved）か unknown（config）で終わる。
load_config() {
  local remote json list p
  local -a lines
  git fetch --quiet --no-tags "${REMOTE}" "+refs/heads/main:refs/remotes/${REMOTE}/main" >/dev/null 2>&1 \
    || unknown "config"
  MAIN_SHA=$(git rev-parse --verify --quiet "refs/remotes/${REMOTE}/main^{commit}") || unknown "config"
  [[ "${MAIN_SHA}" =~ ${RE_SHA} ]] || unknown "config"
  # fetch の後に origin の main を読み直し、手元の ref が古くないことを確かめる。
  remote=$(remote_ref_sha refs/heads/main) || unknown "config"
  [ "${remote}" = "${MAIN_SHA}" ] || unknown "config"
  [ -z "${EXPECT_MAIN}" ] || [ "${MAIN_SHA}" = "${EXPECT_MAIN}" ] || stop "main-moved actual=${MAIN_SHA}"
  git cat-file -e "${MAIN_SHA}:${CONFIG_PATH}" 2>/dev/null || stop "config-missing"
  # NUL は bash の変数に入らず消えるため、JSON にならない文字に置き換えてから読む。
  json=$(git show "${MAIN_SHA}:${CONFIG_PATH}" 2>/dev/null | tr '\0' '\001') || stop "config-invalid"
  # 1 行目に phase、2 行目からに gated_paths を出す。phase は 6 つの値との完全一致で確かめる（正規表現の $ は
  # 末尾の改行の前にも一致するため使わない）。
  list=$(jq -rs 'if length == 1 and (.[0] | type == "object") and (.[0].gated_paths | type == "array")
      and (.[0].gated_paths | all(type == "string" and length > 0 and (test("[[:cntrl:]]") | not)))
      and ((.[0] | has("phase") | not)
        or (.[0].phase | IN("design", "prototype", "alpha", "beta", "bugfix", "production")))
    then (.[0].phase // "production"), .[0].gated_paths[] else error("invalid config") end' <<< "${json}" 2>/dev/null) \
    || stop "config-invalid"
  mapfile -t lines <<< "${list}"
  PHASE="${lines[0]}"
  GATED_PATHS=()
  for p in "${lines[@]:1}"; do
    [ -z "${p}" ] || GATED_PATHS+=("${p}")
  done
}

# phase_lines <commit>: そのコミットの合成済み設定と断片のうち phase を持つものを「パス<TAB>値の JSON」で 1 行ずつ
# 出す（JSON として読めないファイルは値を「invalid <blob の sha>」とする）。ファイルの一覧や内容を読めなければ 1 を返す。
phase_lines() {
  local c="$1" names p raw v
  names=$(git -c core.quotePath=false ls-tree --full-tree -r --name-only "${c}" -- .claude 2>/dev/null) || return 1
  while IFS= read -r p; do
    # 制御文字や " を含む名前は引用符付きで出る。断片の名前なら確かめられないため止める（合成済み設定の名前は
    # 引用符付きにならない）。
    [[ "${p}" != \".claude/ext/*/repo-workflow.json\" ]] || return 1
    [[ "${p}" == "${CONFIG_PATH}" || "${p}" == .claude/ext/*/repo-workflow.json ]] || continue
    raw=$(git show "${c}:${p}" 2>/dev/null | tr '\0' '\001') || return 1
    v=$(jq -cs '[.[] | objects | select(has("phase")) | .phase] | select(length > 0)' <<< "${raw}" 2>/dev/null) \
      || v="invalid $(git rev-parse "${c}:${p}")" || return 1
    [ -z "${v}" ] || printf '%s\t%s\n' "${p}" "${v}"
  done <<< "${names}"
}

# check_reviewed <R>: R が H の祖先であることを compare API で確かめ、R から H までのコミット数と変更ファイルを
# 標準エラーに警告として出す。
check_reviewed() {
  local r="$1" json line behind commits files
  json=$(gh api "repos/${REPO}/compare/${r}...${HEAD_SHA}") || unknown "compare-reviewed"
  line=$(jq -r '[(.behind_by | if type == "number" then tostring else error("no behind_by") end),
      (.total_commits | if type == "number" then tostring else error("no total_commits") end)] | join(" ")' \
    <<< "${json}" 2>/dev/null) || unknown "compare-reviewed"
  read -r behind commits <<< "${line}"
  [ "${behind}" = "0" ] || stop "reviewed-not-ancestor reviewed=${r}"
  files=$(jq -r '[(.files // [])[] | (.filename // empty)] | join(" ") | gsub("[[:cntrl:]]"; "?")' <<< "${json}" 2>/dev/null) \
    || unknown "compare-reviewed"
  echo "merge-pr.sh: warning: phase=${PHASE}: the evidence is self-reported; merge-pr.sh cannot prove that the ${commits} commit(s) after reviewed=${r} were reviewed" >&2
  [ "${commits}" = "0" ] || echo "merge-pr.sh: warning: files changed after reviewed=${r}: ${files}" >&2
}

run_checks() {
  local mode="$1" json line

  # PR
  json=$(gh api "repos/${REPO}/pulls/${PR}") || unknown "pr"
  line=$(jq -r '[ (.state // ""), (.merged == true | tostring), (.base.ref // ""), (.head.ref // ""),
      (.head.sha // ""), (.draft == true | tostring), (.mergeable | tostring), (.user.login // ""),
      (((.requested_reviewers // []) + (.requested_teams // [])) | length | tostring),
      (.head.repo.full_name // "-") ]
      | map(gsub("[[:cntrl:][:space:]]"; "?")) | join(" ")' <<< "${json}" 2>/dev/null) || unknown "pr"
  local state merged base head_ref head_sha draft mergeable author nreq head_repo
  read -r state merged base head_ref head_sha draft mergeable author nreq head_repo <<< "${line}"
  [ -n "${head_repo:-}" ] || unknown "pr"
  local pr_labels issues evidence reviewed changed_files
  # 変更ファイルの数（9. で files API の一覧が全件か確かめる）。数でなければ空にする。
  changed_files=$(jq -r '.changed_files | if type == "number" then tostring else "" end' <<< "${json}" 2>/dev/null) \
    || unknown "pr"
  PR_SNAP=$(jq -c "${JQ_PR_SNAP}" <<< "${json}" 2>/dev/null) || unknown "pr"
  pr_labels=$(jq -r "${JQ_STOP_LABELS}" <<< "${json}") || unknown "pr"
  issues=$(jq -r "${JQ_PR_LINKS}" <<< "${json}") || unknown "pr"
  evidence=$(jq -r --arg e "develop-merge-evidence: head=${HEAD_SHA} develop=${DEVELOP_SHA} review=APPROVE" \
    '(.body // "") | split("\n") | map(gsub("^[ \t\r]+|[ \t\r]+$"; "")) | any(. == $e) | tostring' <<< "${json}") \
    || unknown "pr"
  # reviewed=<R> の形の証跡の R（H と D がこの実行の値と一致する最初の行）。
  reviewed=$(jq -r --arg p "develop-merge-evidence: head=${HEAD_SHA} develop=${DEVELOP_SHA} review=APPROVE reviewed=" \
    '(.body // "") | split("\n") | map(gsub("^[ \t\r]+|[ \t\r]+$"; "") | select(startswith($p)) | ltrimstr($p))
    | map(select(test("^[0-9a-f]{40}([0-9a-f]{24})?$"))) | .[0] // empty' <<< "${json}") || unknown "pr"

  # 1. 状態、base、head
  if [ "${state}" != "open" ]; then
    [ "${merged}" = "true" ] && stop "merged"
    stop "not-open"
  fi
  [ "${base}" = "develop" ] || stop "base-not-develop base=${base}"
  [ "${head_ref}" != "${LOCK_BRANCH}" ] || stop "head-is-lock"
  [ "${head_repo,,}" = "${REPO,,}" ] || stop "head-from-fork"
  [ "${head_sha}" = "${HEAD_SHA}" ] || stop "head-moved actual=${head_sha}"

  # 2. develop の先頭と、develop への追随
  local remote_develop
  remote_develop=$(remote_ref_sha refs/heads/develop) || unknown "develop"
  [ "${remote_develop}" = "${DEVELOP_SHA}" ] || stop "develop-moved actual=${remote_develop:-none}"
  local behind
  json=$(gh api "repos/${REPO}/compare/${DEVELOP_SHA}...${HEAD_SHA}") || unknown "compare"
  behind=$(jq -r '.behind_by | if type == "number" then tostring else error("no behind_by") end' <<< "${json}" 2>/dev/null) \
    || unknown "compare"
  [ "${behind}" = "0" ] || stop "not-up-to-date behind_by=${behind}"

  # 3. Draft（merge のときだけ。check は Ready にする前に使う）
  if [ "${mode}" = "merge" ] && [ "${draft}" = "true" ]; then
    stop "draft"
  fi

  # 4. 止めるラベル（PR と紐付く Issue）
  local -a targets=("pr") flags=("${pr_labels}")
  local n
  ISSUES="${issues}"
  for n in ${issues}; do
    json=$(gh api "repos/${REPO}/issues/${n}") || unknown "issue issue=${n}"
    line=$(jq -r "${JQ_STOP_LABELS}" <<< "${json}" 2>/dev/null) || unknown "issue issue=${n}"
    targets+=("issue-${n}")
    flags+=("${line}")
  done
  local i k reason
  local -a f
  for k in 0 1 2; do
    reason=$(case "${k}" in 0) echo label-gate-blocked ;; 1) echo label-ai-blocked ;; *) echo label-needs-human ;; esac)
    for i in "${!targets[@]}"; do
      read -ra f <<< "${flags[i]}"
      [ "${f[k]:-0}" != "1" ] || stop "${reason} on=${targets[i]}"
    done
  done

  # 5. レビュー
  [ "${nreq}" = "0" ] || stop "review-requested"
  local who
  json=$(gh_list "repos/${REPO}/pulls/${PR}/reviews?per_page=100") || unknown "reviews"
  # 人ごとの最新のレビューの状態（merge の 1 回目、2 回目、最終確認で比べる）。
  PR_AUTHOR="${author}"
  REVIEW_SNAP=$(jq -c --arg a "${author}" "${JQ_REVIEW_SNAP}" <<< "${json}" 2>/dev/null) || unknown "reviews"
  who=$(jq -r --arg a "${author}" '
    map(select((.user.login // "") != "" and .user.login != $a
      and (.state == "APPROVED" or .state == "CHANGES_REQUESTED" or .state == "DISMISSED")))
    | group_by(.user.login) | map(sort_by(.submitted_at // "") | last)
    | map(select(.state == "CHANGES_REQUESTED")) | sort_by(.user.login) | .[0].user.login // empty' \
    <<< "${json}" 2>/dev/null) || unknown "reviews"
  [ -z "${who}" ] || stop "changes-requested reviewer=${who}"

  # 6. H に対するチェック（check run とコミットの status）。失敗を実行中より先に判定する。
  local raw runs statuses res
  raw=$(gh api --paginate "repos/${REPO}/commits/${HEAD_SHA}/check-runs?per_page=100") || unknown "check-runs"
  runs=$(printf '%s' "${raw}" | jq -cs 'map(.check_runs // []) | add // []' 2>/dev/null) || unknown "check-runs"
  json=$(gh api "repos/${REPO}/commits/${HEAD_SHA}/status?per_page=100") || unknown "status"
  statuses=$(jq -c '.statuses // []' <<< "${json}" 2>/dev/null) || unknown "status"
  res=$(jq -rn --argjson runs "${runs}" --argjson st "${statuses}" '
    def clean: tostring | gsub("[[:cntrl:]]"; "?");
    ([ ($runs[] | select(.status == "completed"
          and ((.conclusion // "") | IN("success", "neutral", "skipped") | not)) | .name),
       ($st[] | select(.state == "failure" or .state == "error") | .context) ] | .[0]) as $f
    | ([ ($runs[] | select(.status != "completed") | .name),
         ($st[] | select(.state == "pending") | .context) ] | .[0]) as $p
    | if $f != null then "check-failed name=\($f | clean)"
      elif $p != null then "check-pending name=\($p | clean)"
      else "" end') || unknown "check-runs"
  [ -z "${res}" ] || stop "${res}"

  # 7. GitHub のマージ可否（null は計算中。PUT の側で GitHub が判定する）
  [ "${mergeable}" != "false" ] || stop "mergeable-false"

  # 8. 証跡の行（H と D がこの実行の値と一致する行）。reviewed=<R> の形は design から beta のときだけ受け付ける。
  [ "${evidence}" = "true" ] || [ -n "${reviewed}" ] || stop "evidence-missing"
  load_config
  if [ "${evidence}" != "true" ]; then
    case "${PHASE}" in
      design|prototype|alpha|beta) check_reviewed "${reviewed}" ;;
      *) stop "evidence-missing" ;;
    esac
  fi

  # 9. 止める変更のパス（M の設定ファイルから読む）
  if [ "${#GATED_PATHS[@]}" -gt 0 ]; then
    local files p pat listed
    json=$(gh_list "repos/${REPO}/pulls/${PR}/files?per_page=100") || unknown "files"
    # files API は 3000 件までしか返さない。一覧の件数が PR の changed_files と違うとき、または 3000 件以上の
    # ときは、一覧に入らなかったファイルを確かめられないため止める。changed_files が数でなければ unknown。
    [[ "${changed_files}" =~ ^[0-9]+$ ]] || unknown "files"
    listed=$(jq -r 'length' <<< "${json}" 2>/dev/null) || unknown "files"
    if [ "${listed}" != "${changed_files}" ] || [ "${changed_files}" -ge "${FILES_LIMIT}" ]; then
      stop "files-incomplete listed=${listed} changed_files=${changed_files}"
    fi
    files=$(jq -r '.[] | (.filename // empty), (.previous_filename // empty) | gsub("[[:cntrl:]]"; "?")' \
      <<< "${json}" 2>/dev/null) || unknown "files"
    while IFS= read -r p; do
      [ -n "${p}" ] || continue
      for pat in "${GATED_PATHS[@]}"; do
        # shellcheck disable=SC2053
        [[ "${p}" != ${pat} ]] || stop "gated-path path=${p}"
      done
    done <<< "${files}"
  fi

  # 10. フェーズの変更（D と H の合成済み設定と断片の phase）。H と D が手元になければ取得する。
  if ! git cat-file -e "${HEAD_SHA}^{commit}" 2>/dev/null || ! git cat-file -e "${DEVELOP_SHA}^{commit}" 2>/dev/null; then
    git fetch --quiet --no-tags "${REMOTE}" "refs/heads/${head_ref}" refs/heads/develop >/dev/null 2>&1 \
      || unknown "phase-change"
  fi
  local before after
  before=$(phase_lines "${DEVELOP_SHA}") || unknown "phase-change"
  after=$(phase_lines "${HEAD_SHA}") || unknown "phase-change"
  [ "${before}" = "${after}" ] || stop "phase-change"
}

# final_snapshot: PUT の直前の最後の読み取りとして、PR、紐付く Issue、レビュー、origin の main と develop を読み、
# 2 回目の確認で判定に使った値と比べる。違えば pr-changed、label-*、review-changed、main-moved、develop-moved で止める。
# この読み取りと PUT の間の変更は防げない（残余リスク）。
final_snapshot() {
  local json snap remote
  json=$(gh api "repos/${REPO}/pulls/${PR}") || unknown "pr"
  snap=$(jq -c "${JQ_PR_SNAP}" <<< "${json}" 2>/dev/null) || unknown "pr"
  [ "${snap}" = "${PR_SNAP}" ] || stop "pr-changed"
  # 紐付く Issue の集合と、それぞれの止めるラベル。
  snap=$(jq -r "${JQ_PR_LINKS}" <<< "${json}") || unknown "pr"
  [ "${snap}" = "${ISSUES}" ] || stop "pr-changed"
  local n line
  local -a f
  for n in ${ISSUES}; do
    json=$(gh api "repos/${REPO}/issues/${n}") || unknown "issue issue=${n}"
    line=$(jq -r "${JQ_STOP_LABELS}" <<< "${json}" 2>/dev/null) || unknown "issue issue=${n}"
    read -ra f <<< "${line}"
    [ "${f[0]:-0}" != "1" ] || stop "label-gate-blocked on=issue-${n}"
    [ "${f[1]:-0}" != "1" ] || stop "label-ai-blocked on=issue-${n}"
    [ "${f[2]:-0}" != "1" ] || stop "label-needs-human on=issue-${n}"
  done
  json=$(gh_list "repos/${REPO}/pulls/${PR}/reviews?per_page=100") || unknown "reviews"
  snap=$(jq -c --arg a "${PR_AUTHOR}" "${JQ_REVIEW_SNAP}" <<< "${json}" 2>/dev/null) || unknown "reviews"
  [ "${snap}" = "${REVIEW_SNAP}" ] || stop "review-changed"
  remote=$(remote_ref_sha refs/heads/main) || unknown "config"
  [ "${remote}" = "${MAIN_SHA}" ] || stop "main-moved actual=${remote:-none}"
  remote=$(remote_ref_sha refs/heads/develop) || unknown "develop"
  [ "${remote}" = "${DEVELOP_SHA}" ] || stop "develop-moved actual=${remote:-none}"
}

# read_merged: PR を読み直し、マージ済みなら result=merged を出して終了する。そうでなければ 1 を返す。
read_merged() {
  local json line merged sha
  json=$(gh api "repos/${REPO}/pulls/${PR}") || return 1
  # マージ先が develop で、取り込まれた head が H であることも照合する。
  line=$(jq -r --arg h "${HEAD_SHA}" \
    '"\(.merged == true and .base.ref == "develop" and .head.sha == $h) \(.merge_commit_sha // "")"' \
    <<< "${json}" 2>/dev/null) || return 1
  read -r merged sha <<< "${line}"
  if [ "${merged}" = "true" ] && [[ "${sha:-}" =~ ${RE_SHA} ]]; then
    # マージコミットの親が、固定した D と H の順であることを確かめる（違えば develop が動いた後のマージ）。
    json=$(gh api "repos/${REPO}/commits/${sha}") || return 1
    line=$(jq -r '[(.parents // [])[].sha] | join(" ")' <<< "${json}" 2>/dev/null) || return 1
    [ "${line}" = "${DEVELOP_SHA} ${HEAD_SHA}" ] || return 1
    echo "result=merged pr=${PR} merge_sha=${sha}"
    exit 0
  fi
  return 1
}

do_merge() {
  local rc=0 err
  err=$( { gh api -X PUT "repos/${REPO}/pulls/${PR}/merge" -f merge_method=merge -f "sha=${HEAD_SHA}" >/dev/null; } 2>&1 ) || rc=$?
  [ -z "${err}" ] || printf '%s\n' "${err}" >&2
  if [ "${rc}" -ne 0 ]; then
    if [[ "${err}" =~ \(HTTP\ (405|409)\) ]]; then
      stop "merge-refused http=${BASH_REMATCH[1]}"
    fi
    # 応答が失敗しても GitHub の側でマージされたことがある。PR を 1 回だけ読み直す（PUT はやり直さない）。
    read_merged || unknown "merge"
  fi
  read_merged || unknown "verify"
}

main() {
  [ $# -ge 1 ] || bad_args "missing subcommand"
  local mode="$1"
  shift
  case "${mode}" in
    check|merge) ;;
    *) bad_args "unknown subcommand: ${mode}" ;;
  esac
  PR="" HEAD_SHA="" DEVELOP_SHA=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --pr|--head|--develop)
        [ $# -ge 2 ] || bad_args "$1 needs a value"
        case "$1" in
          --pr) PR="$2" ;;
          --head) HEAD_SHA="$2" ;;
          --develop) DEVELOP_SHA="$2" ;;
        esac
        shift ;;
      *) bad_args "unknown argument: $1" ;;
    esac
    shift
  done
  [[ "${PR}" =~ ^[1-9][0-9]{0,8}$ ]] || bad_args "--pr must be a number"
  [[ "${HEAD_SHA}" =~ ${RE_SHA} ]] || bad_args "--head must be a full lowercase commit sha"
  [[ "${DEVELOP_SHA}" =~ ${RE_SHA} ]] || bad_args "--develop must be a full lowercase commit sha"
  resolve_repo

  run_checks "${mode}"
  if [ "${mode}" = "check" ]; then
    echo "result=ok"
    exit 0
  fi
  # PUT の直前に、PR、Issue、レビュー、チェック、M を読み直す。M が 1 回目と違えば main-moved で止める。
  local review1="${REVIEW_SNAP}"
  EXPECT_MAIN="${MAIN_SHA}"
  run_checks "${mode}"
  [ "${REVIEW_SNAP}" = "${review1}" ] || stop "review-changed"
  final_snapshot
  do_merge
}

main "$@"
