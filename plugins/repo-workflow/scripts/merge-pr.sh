#!/usr/bin/env bash
# base が develop の PR（check、merge）と、develop -> main の PR（check-main、merge-main）を、マージの直前の条件を
# 確かめてからマージする（マージコミット）。先に develop 用を説明し、main 用だけのことは下の「main 用モード」に書く。
# 規則: consumer リポジトリの .claude/rules/repository-workflow.md 3.1 と development-phases.md。
# 手順書: develop 用は repo-workflow:pr-handoff の手順 9（マージ）、main 用は repo-workflow:release-prep の「main へのマージ」。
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
# どのフェーズでも、D と H の間で、合成済み設定（.claude/repo-workflow.json）と断片（.claude/ext/<1 階層>/repo-workflow.json）
# の phase が追加、削除、変更されれば（ファイルの削除と改名を含む）phase-change で止める（人間がマージする）。
# 使うのは、consumer の main の .claude/repo-workflow.json の plugin_sha が指す claude-common-plugins の
# コミットにあるこのファイルの写しである（PR のブランチやセッションが読み込んだプラグインのものは使わない）。
# 取得の手順は repo-workflow:issue-pickup の「スクリプトの取得」。
#
# 使い方（clone の作業ツリーで実行する。リモートは origin）:
#   merge-pr.sh check --pr <n> --head <H> --develop <D>
#   merge-pr.sh merge --pr <n> --head <H> --develop <D>
# check-main と merge-main の使い方は、下の「main 用モード」にある。
#
# 結果は 1 行で標準出力に出す。
#   result=ok                                    （check、check-main: 条件をすべて満たす）
#   result=merged pr=<n> merge_sha=<sha>         （merge、merge-main: マージした）
#   result=stop pr=<n> reason=<r> [k=v]          （条件を満たさない。マージしない）
#   result=unknown step=<s>                      （状態を確認できない。マージしない）
#   result=invalid-args detail=<...>             （引数の誤り）
# 終了コード: 0 = ok / merged、1 = stop、2 = 引数の誤り（何もしない）、3 = unknown。
#
# unknown の step（読めなかったもの、または判定できなかったもの）:
#   始める前: bash-4.2-required、repo（origin がない、または URL から owner/repo を決められない）、origin-url、
#     repo-mismatch、host-mismatch
#   共通: pr、issue issue=<n>、reviews、check-runs、status、compare（develop 用は D...H、main 用は M...H）、
#     config、develop（origin の develop の先頭）、files（変更ファイルの一覧）
#   develop 用だけ: compare-reviewed（R...H の compare）、phase-change
#   main 用だけ: timeline issue=<n>、main-pulls（base が main の閉じた PR）、history、history-pulls commit=<sha>、
#     included-pr pr=<n>、user（gh api user）
#   PUT の後: merge（PUT が失敗し、マージされたことも確かめられない）、verify（PUT は成功したが、マージされたことを
#     確かめられない）
#
# 確かめる順（最初に当てはまった理由で止まる）:
#   not-open / merged、base-not-develop base=<ref>、head-is-lock、head-from-fork、head-moved actual=<sha>、
#   develop-moved actual=<sha|none>、not-up-to-date behind_by=<k>、draft（merge のときだけ）、
#   label-gate-blocked on=<pr|issue-N>、label-ai-blocked on=...、label-needs-human on=...、
#   review-requested、changes-requested reviewer=<login>、check-failed name=<name>、check-pending name=<name>、
#   mergeable-false、evidence-missing（どちらの形の行もない）、main-moved actual=<sha>（merge の再読のときだけ）、
#   config-missing、config-invalid、evidence-missing（reviewed=<R> の形の行だけがあり、フェーズが bugfix か production）、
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
#
# main 用モード（develop -> main の PR。フェーズが design から beta のときだけ）:
#   merge-pr.sh check-main --pr <n> --head <H> --main <M>    （読み取りだけ。PUT は 0 回）
#   merge-pr.sh merge-main --pr <n> --head <H> --main <M>    （PUT は最大 1 回）
# H は origin の develop の先頭、M は origin の main の先頭である。結果の行と終了コードは develop 用と同じ。
# main へマージしてよいのは、人間が始めた対話のセッションと repo-workflow:issue-launch の親セッションだけである
# （子のセッションとワーカープールが起動するセッションは develop まで）。この制限は規則（consumer の
# repository-workflow.md）と運用で守るもので、技術的には強制できない（すべてのセッションが所有者のトークンを使う）。
# このスクリプトは、セッションの種別を PR 本文、引数、環境変数の自己申告から判定しないし、出力にも記録しない。
# 確かめる順（最初に当てはまった理由で止まる）:
#   not-open / merged、base-not-main base=<ref>、head-not-develop head=<ref>、head-from-fork、head-moved actual=<sha>、
#   base-moved actual=<sha|none>（GitHub の PR の base の sha が M でない）、draft、mergeable-false、linked-issue-unidentified on=pr（本文のクローズキーワードが別のリポジトリの Issue を指す）、
#   label-* on=<pr|issue-N>、linked-issue-unidentified on=pr（PR の timeline に connected の事象がある）、review-requested、changes-requested、
#   check-failed、check-pending、main-moved actual=<sha|none>（origin の main が M でない）、
#   develop-moved actual=<sha|none>（origin の develop が H でない）、config-missing、config-invalid、
#   phase-not-allowed phase=<p>（bugfix、production、キーなし）、first-main-pr（base が main の PR が 1 件もマージ
#   されていない。人間がマージする）、evidence-missing（本文に main-merge-evidence: head=<H> main=<M> phase=<M の phase>
#   の行がない）、nothing-to-merge、M..H の first-parent の各コミットについて unattributed-commit commit=<sha>
#   （develop にマージされた PR のマージコミットでない。直接の push、PR のないマージ、squash、親が 3 つ以上）と、
#   self-protected path=<path>、gated-path path=<path>（その PR の変更）、M と H の差分の self-protected と gated-path、
#   含まれる PR ごとに develop-evidence-missing pr=<n>（その PR の本文に、マージコミットの親に一致する
#   develop-merge-evidence の行がない）、reviewed-not-ancestor pr=<n> reviewed=<R>（R がその PR の head の祖先でない）、
#   linked-issue-unidentified on=pr-<n>、すべての PR の後に label-* on=<pr-N|issue-N>。
# 含まれる変更の特定: M..H の履歴は、取得した M と H のコミットで git rev-list を使って読み、compare API（M...H）の
# total_commits と件数が一致することを確かめる（違えば unknown step=history。浅い clone など）。各 PR は
# commits/<sha>/pulls から、merge_commit_sha がそのコミットで base が develop の PR に限って特定する。
# 変更ファイルは、PR ごとに（マージコミットの 1 つ目の親からマージコミットまで）と、M から H まで、
# git diff-tree -r --no-renames --no-relative --ignore-submodules=none で読む（改名は元と先の両方、削除、実行権限とシンボリックリンクの変更、
# サブモジュールを含む。一覧の上限はない）。
# 自己保護のパス（RE_SELF_PROTECTED。大文字と小文字を区別しない）に触れる PR は人間がマージする。範囲は
# このファイルに固定し、設定からは弱められない。M の gated_paths は追加として当てる（空でも自己保護は確かめる）。
# チェックは H のもの（check run とコミットの status）。失敗か実行中が 1 件でもあれば止める。0 件では止めず、標準
# エラーにその旨を 1 行出す（フェーズが design から beta であることを許可とする）。読めた件数が total_count より
# 少なければ unknown step=check-runs か status（develop 用も同じ）。
# merge-main は、条件を 1 回確かめて gh api user で実行者を読んだ後、PUT の直前の最終確認として、含まれる PR（本文、
# ラベル、timeline、本文から求め直した Issue のラベル）、main の PR（状態、ref と sha、Draft、ラベル、レビューの依頼、
# 本文、timeline、紐付く Issue のラベル）、レビュー、チェック、origin の main と develop の先頭を読み直す。止める
# 条件があればその理由で、値が違えば review-changed か pr-changed で止める。PUT（merge_method=merge、sha=H）は
# 1 回だけで、再試行しない。応答が曖昧なときと成功の後は、PR がマージ済みで base が main、head が H、
# マージした人が PUT の前に読んだ実行者であり、マージコミットの親が M、H の順であるときだけ result=merged を出す。
# 受け入れている残余リスク（README にも書く）:
#   - 最終確認と PUT の間の変更は防げない（PUT は base の sha を指定できない。最終確認では PR の base の sha が M で
#     あることを確かめる）。フェーズを変える人間は、先に main へ
#     マージしうるすべてのセッション（対話のものを含む）を止め、merge-main が動いていないことを確かめてから、
#     フェーズを変える PR をマージする。PUT の後に 1 つ目の親が M でなければ unknown step=verify で報告する。
#   - 別の PR のブランチに重ねた PR では、内側の PR のラベルを確かめられない（外側の PR だけを特定する）。
#   - 8.1 のうちパスで決まらないものの判定をしたかどうかは、gate:needs-human のラベルでしか分からない。
#     このラベルはマージの後も PR から外さない。
#   - 証跡の行は PR 本文の自己申告で、編集できる。レビューの後の変更も検出できない（毎回、標準エラーに警告を出す）。
#   - このスクリプトが M の plugin_sha のものであることは、呼び出す側が確かめる（スクリプトは確かめない）。
# マージの後は、標準エラーの案内のとおり、Issue と PR に同じマージ SHA のコメントがないことを確かめてから
# 「フェーズ <p> の規則で Claude が main にマージした（<sha>）」とコメントする。マージの後に再び実行すると
# result=stop reason=merged になる。そのときは release-prep の「コメントの補完」のとおり、引数の PR に、実行者
# （gh api user の login）が投稿した同じ merge_commit_sha のコメントがあるときだけ、残りのコメントを書く。
# merged_by はすべてのセッションで所有者になるため、どのセッションのマージかの判定に使わない。
#
# 使うコマンドは bash、git、gh、jq と、jq の出力から CR を除き設定ファイルの NUL を置き換える tr だけである（gh api の --jq は使わない）。
# GitHub のリポジトリは origin の URL の末尾 2 要素で決める。GH_REPO があり、それと違えば
# result=unknown step=repo-mismatch で止める。ホストも origin の URL で決めて GH_HOST に固定する（ホストのない URL と
# セッションのプロキシ localhost、127.0.0.1、SSH の 443 番の ssh.github.com は github.com）。GH_HOST か GH_REPO のホストがそれと違えば
# result=unknown step=host-mismatch で止める。origin の URL が host_of の受け付ける形でなければ
# result=unknown step=origin-url で止める。
set -euo pipefail

if [ "${BASH_VERSINFO[0]}" -lt 4 ] || { [ "${BASH_VERSINFO[0]}" -eq 4 ] && [ "${BASH_VERSINFO[1]}" -lt 2 ]; }; then
  echo "merge-pr.sh: bash 4.2 or later is required (running ${BASH_VERSION})" >&2
  echo "result=unknown step=bash-4.2-required"
  exit 3
fi

readonly REMOTE="origin"
readonly LOCK_BRANCH="claude/active-work"
readonly RE_SHA='^[0-9a-f]{40}([0-9a-f]{24})?$'
# GIT_NO_REPLACE_OBJECTS: 手元の refs/replace が M と H の内容を差し替えないようにする。
export GIT_TERMINAL_PROMPT=0 GH_PROMPT_DISABLED=1 GIT_NO_REPLACE_OBJECTS=1

# consumer の設定ファイル（origin の main から読む）。
readonly CONFIG_PATH=".claude/repo-workflow.json"
# M（load_config が固定した origin の main の sha）と、M の設定ファイルの phase（キーがなければ production）。
# EXPECT_MAIN は期待する M（merge の 2 回目の確認では 1 回目の M、main 用モードでは引数の値）。
MAIN_SHA="" PHASE="" EXPECT_MAIN=""
# read_pr が読んだ引数の PR の JSON と、そこから作った、読み直しで比べる値（JQ_PR_SNAP）。
PR_JSON="" PR_SNAP=""
# check_reviews が読んだ人ごとの最新のレビューの状態（JQ_REVIEW_SNAP）と、それを求めるときに除く PR の作成者。
REVIEW_SNAP="" PR_AUTHOR=""
# run_checks が PR から求めた紐付く Issue の番号（linked_issues の出力）。final_snapshot が、求め直した値と比べる。
ISSUES=""
# マージを止める変更のパス（bash のパターン。* は / にも一致する）。load_config が設定ファイルの
# gated_paths で埋める。PR の変更ファイル（名前を変えたファイルは元の名前も）のどれかが当てはまれば gated-path で止める。
GATED_PATHS=()
# 止めるラベルを読み直す対象（issue-<n> か pr-<n>。issues API はどちらのラベルも返す）。
LABEL_TARGETS=()
# read_issue_labels が読んだ Issue か PR の止めるラベルの判定（JQ_STOP_LABELS の 1 行）。
ISSUE_FLAGS=""
# マージ先の base と、マージコミットの 1 つ目の親として期待する sha。MERGER は merge-main の実行者。
BASE_REF="develop" BASE_SHA="" MERGER=""
# 含まれる PR（「番号 マージコミットの 1 つ目の親 2 つ目の親」）と、最終確認で比べる PR の値。check_ci が読んだチェック。
PULLS=() INCLUDED_SNAP="" CI_SNAP=""
# 断片の名前（.claude/ext/ の下の 1 階層）。引用符付きの形は制御文字や " を含む名前。
readonly RE_FRAGMENT='^\.claude/ext/[^/]+/repo-workflow\.json$'
readonly RE_FRAGMENT_QUOTED='^"\.claude/ext/[^/]+/repo-workflow\.json"$'
# 自己保護のパス（小文字にしたパスに当てる）。マージの判定を変えられるファイルを、ディレクトリごとに含む。
# どの階層も: .claude とその下のすべて、.mcp.json、CLAUDE.md、CLAUDE.local.md、AGENTS.md（Claude Code などが
# サブディレクトリのものも読むため）。ほかはルートだけ（CODEOWNERS は docs/ の直下も）。
readonly RE_SELF_PROTECTED='(^|/)\.claude(/|$)|^(\.github|scripts)(/|$)|(^|/)((claude(\.local)?|agents)\.md|\.mcp\.json)$|^(review\.md|(docs/)?codeowners|\.gitmodules)$'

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
    '  merge-pr.sh merge --pr <n> --head <H> --develop <D>' \
    '  merge-pr.sh check-main --pr <n> --head <H> --main <M>' \
    '  merge-pr.sh merge-main --pr <n> --head <H> --main <M>' >&2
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

# host_of <url>: URL のホスト名を小文字で出す。受け付ける形は次の 3 つだけで、ほかは 1 を返す（git と解釈がずれる形を
# 推測しない）。
#   - : を含まない文字列（ローカルのパス）: github.com
#   - (https|http|ssh)://[user@]host[:port]/path（port は、プロキシと ssh.github.com のときだけ）
#   - [user@]host:path（path は // で始まらない。C:/ のようなドライブ文字のパスも、ホスト c として扱う）
# user、host、path は英数字と . _ - （path は / も）だけとする。プロキシ（localhost、127.0.0.1）と ssh.github.com は
# github.com を出す。
host_of() {
  local u="$1" h="" name='[A-Za-z0-9._-]+' path='[A-Za-z0-9._/-]+'
  if [[ "${u}" != *:* ]]; then
    h="github.com"
  elif [[ "${u}" =~ ^(https?|ssh)://(${name}@)?(${name})(:[0-9]{1,5})?/${path}$ ]]; then
    h="${BASH_REMATCH[3]}"
    [[ -z "${BASH_REMATCH[4]}" || "${h,,}" =~ ^(localhost|127\.0\.0\.1|ssh\.github\.com)$ ]] || return 1
  elif [[ "${u}" =~ ^(${name}@)?(${name}):/?[A-Za-z0-9._-]${path}$ ]]; then
    h="${BASH_REMATCH[2]}"
  else
    return 1
  fi
  h="${h,,}"
  case "${h}" in
    localhost|127.0.0.1|ssh.github.com) h="github.com" ;;
  esac
  printf '%s' "${h}"
}

# リポジトリとホストは origin の URL から決め、gh api の宛先を GH_HOST でそのホストに固定する。GH_REPO があれば、
# origin から求めた名前と一致することを確かめる（大文字と小文字は区別しない）。一致しなければ repo-mismatch、
# GH_HOST か GH_REPO（HOST/OWNER/REPO の形）のホストが違えば host-mismatch で止める（何も読まない）。
# origin の URL が host_of の受け付ける形でなければ origin-url で止める。
resolve_repo() {
  local url host
  url=$(git remote get-url "${REMOTE}" 2>/dev/null) || unknown "repo"
  REPO=$(repo_of "${url}")
  [[ "${REPO}" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || unknown "repo"
  host=$(host_of "${url}") || unknown "origin-url"
  [ -z "${GH_HOST:-}" ] || [ "${GH_HOST,,}" = "${host}" ] || unknown "host-mismatch"
  if [ -n "${GH_REPO:-}" ]; then
    local g
    g=$(repo_of "${GH_REPO}")
    [ "${g,,}" = "${REPO,,}" ] || unknown "repo-mismatch"
    [[ "${GH_REPO}" != */*/* ]] || [ "$(host_of "https://${GH_REPO}")" = "${host}" ] || unknown "host-mismatch"
  fi
  export GH_HOST="${host}"
}

# gh_list <path>: --paginate で全ページを読み、配列を 1 つにまとめて出す。
gh_list() {
  local raw
  raw=$(gh api --paginate "$1") || return 1
  printf '%s' "${raw}" | jq -cs 'map(if type == "array" then . else [.] end) | add // []'
}

# linked_issues <PR の JSON>: 紐付く Issue 番号（ブランチ名と、本文のクローズキーワード。#N、OWNER/REPO#N、Issue の
# URL）を重複なしで 1 行ずつ出す。別のリポジトリの Issue は、main 用モードでは最後の行に other と出し、develop 用では除く。
linked_issues() {
  jq -r --arg r "${REPO}" --arg b "${BASE_REF}" '[ ((.head.ref // "") | capture("^claude/(?<n>[0-9]+)-") | .n | tonumber),
    ((.body // "") | scan("(?i)\\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?):?[ \\t]+(?:([\\w.-]+/[\\w.-]+)?#|https?://(?:www\\.)?github\\.com/([\\w.-]+/[\\w.-]+)/issues/)([0-9]+)\\b")
      | if (([.[0:2][] | strings | select(. != "")][0] // $r) | ascii_downcase) == ($r | ascii_downcase) then .[2] | tonumber
        elif $b == "main" then "other" else empty end) ] | unique | .[]' <<< "$1"
}

# PR の状態の比較に使う値（merge の 2 回目の確認と PUT の直前の最終確認を比べる）。本文は証跡と Issue の紐付けを含む。
readonly JQ_PR_SNAP='[.state, .merged, .base.ref, .base.sha, .head.ref, .head.sha, .draft,
  ([(.labels // [])[].name] | sort), (((.requested_reviewers // []) + (.requested_teams // [])) | length), .body]'
# 人ごとの最新のレビューの状態（$a は PR の作成者。作成者と COMMENTED は数えない）。
readonly JQ_REVIEW_SNAP='map(select((.user.login // "") != "" and .user.login != $a
    and (.state == "APPROVED" or .state == "CHANGES_REQUESTED" or .state == "DISMISSED")))
  | group_by(.user.login) | map(sort_by(.submitted_at // "") | last | [.user.login, .state])'

# ページごとの応答の $k の配列を 1 つにまとめる jq。total_count に足りなければ失敗する。
readonly JQ_ALL_PAGES='(map(.[$k] | arrays) | add) as $l | if $l != null and ($l | length) >= (map(.total_count // 0) | max)
  then $l else error("incomplete list") end'

# PR の判定に使う値を空白区切りの 1 行にする jq（state merged base head_ref head_sha draft mergeable author nreq head_repo）。
readonly JQ_PR_LINE='[ (.state // ""), (.merged == true | tostring), (.base.ref // ""), (.head.ref // ""),
    (.head.sha // ""), (.draft == true | tostring), (.mergeable | tostring), (.user.login // ""),
    (((.requested_reviewers // []) + (.requested_teams // [])) | length | tostring),
    (.head.repo.full_name // "-") ]
    | map(gsub("[[:cntrl:][:space:]]"; "?")) | join(" ")'

# 止めるラベルが付いているかを、gate:blocked、ai:blocked、gate:needs-human の順に 1 か 0 で、空白区切りの 1 行に出す jq。
# STOP_LABEL_REASONS は、同じ順に並べた stop の理由である。
readonly JQ_STOP_LABELS='(.labels // []) | map(.name) as $l
  | [("gate:blocked", "ai:blocked", "gate:needs-human") | . as $x | ($l | any(. == $x)) | if . then "1" else "0" end]
  | join(" ")'
readonly STOP_LABEL_REASONS=(label-gate-blocked label-ai-blocked label-needs-human)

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

# phase_until_beta: M の phase が design から beta のどれかなら 0、bugfix か production なら 1 を返す。
phase_until_beta() {
  case "${PHASE}" in
    design|prototype|alpha|beta) return 0 ;;
    *) return 1 ;;
  esac
}

# phase_lines <commit>: そのコミットの合成済み設定と断片のうち phase を持つものを「パス<TAB>値の JSON」で 1 行ずつ
# 出す（JSON として読めないファイルは値を「invalid <blob の sha>」とする）。ファイルの一覧や内容を読めなければ 1 を返す。
phase_lines() {
  local c="$1" names p raw v
  names=$(git -c core.quotePath=false ls-tree --full-tree -r --name-only "${c}" -- .claude 2>/dev/null) || return 1
  while IFS= read -r p; do
    # 制御文字や " を含む名前は引用符付きで出る。断片の名前なら確かめられないため止める（合成済み設定の名前は
    # 引用符付きにならない）。
    [[ ! "${p}" =~ ${RE_FRAGMENT_QUOTED} ]] || return 1
    [[ "${p}" == "${CONFIG_PATH}" || "${p}" =~ ${RE_FRAGMENT} ]] || continue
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

# read_issue_labels <番号>: Issue か PR を issues API で読み、止めるラベルの判定を ISSUE_FLAGS に入れる。
# unknown で終了することがあるため、$( ) の中で呼ばない。
read_issue_labels() {
  local json
  json=$(gh api "repos/${REPO}/issues/$1") || unknown "issue issue=$1"
  ISSUE_FLAGS=$(jq -r "${JQ_STOP_LABELS}" <<< "${json}" 2>/dev/null) || unknown "issue issue=$1"
}

# check_labels <PR のラベルの判定>: LABEL_TARGETS をすべて読んだ後に、PR と LABEL_TARGETS の止めるラベルを
# gate:blocked、ai:blocked、gate:needs-human の順に確かめる（1 件ずつ読んで止める final_snapshot とは順が違う）。
check_labels() {
  local -a targets=("pr") flags=("$1") f
  local t i k
  for t in ${LABEL_TARGETS[@]+"${LABEL_TARGETS[@]}"}; do
    read_issue_labels "${t#*-}"
    targets+=("${t}")
    flags+=("${ISSUE_FLAGS}")
  done
  for k in "${!STOP_LABEL_REASONS[@]}"; do
    for i in "${!targets[@]}"; do
      read -ra f <<< "${flags[i]}"
      [ "${f[k]:-0}" != "1" ] || stop "${STOP_LABEL_REASONS[k]} on=${targets[i]}"
    done
  done
}

# check_reviews <PR の作成者> <未回答のレビューの依頼の数>: 依頼と、人ごとの最新の変更要求で止める。
check_reviews() {
  local json who
  [ "$2" = "0" ] || stop "review-requested"
  json=$(gh_list "repos/${REPO}/pulls/${PR}/reviews?per_page=100") || unknown "reviews"
  # 人ごとの最新のレビューの状態（merge の 1 回目、2 回目、最終確認で比べる）。
  PR_AUTHOR="$1"
  REVIEW_SNAP=$(jq -c --arg a "$1" "${JQ_REVIEW_SNAP}" <<< "${json}" 2>/dev/null) || unknown "reviews"
  # 変更を要求している人のうち、login の順で最初の人（JQ_REVIEW_SNAP は login の順に並ぶ）。
  who=$(jq -r 'map(select(.[1] == "CHANGES_REQUESTED")) | .[0][0] // empty' <<< "${REVIEW_SNAP}" 2>/dev/null) \
    || unknown "reviews"
  [ -z "${who}" ] || stop "changes-requested reviewer=${who}"
}

# check_ci: H の check run とコミットの status を全ページ読み（CI_SNAP）、失敗、実行中の順に止める。読めた件数が
# total_count より少なければ判定しない。
check_ci() {
  local raw runs sts res
  raw=$(gh api --paginate "repos/${REPO}/commits/${HEAD_SHA}/check-runs?per_page=100") || unknown "check-runs"
  runs=$(jq -cs "${JQ_ALL_PAGES}" --arg k check_runs <<< "${raw}" 2>/dev/null) || unknown "check-runs"
  raw=$(gh api --paginate "repos/${REPO}/commits/${HEAD_SHA}/status?per_page=100") || unknown "status"
  sts=$(jq -cs "${JQ_ALL_PAGES}" --arg k statuses <<< "${raw}" 2>/dev/null) || unknown "status"
  # 一覧は引数の長さの上限を超えうるため、標準入力で渡す。
  CI_SNAP=$(printf '%s\n%s\n' "${runs}" "${sts}" | jq -cs '.[0] as $runs | .[1] as $st
    | [$runs[] | [.name, .status, .conclusion]] + [$st[] | [.context, .state]] | sort') || unknown "check-runs"
  res=$(printf '%s\n%s\n' "${runs}" "${sts}" | jq -rs '.[0] as $runs | .[1] as $st
    | def clean: tostring | gsub("[[:cntrl:]]"; "?");
    ([ ($runs[] | select(.status == "completed"
          and ((.conclusion // "") | IN("success", "neutral", "skipped") | not)) | .name),
       ($st[] | select(.state == "failure" or .state == "error") | .context) ] | .[0]) as $f
    | ([ ($runs[] | select(.status != "completed") | .name),
         ($st[] | select(.state == "pending") | .context) ] | .[0]) as $p
    | if $f != null then "check-failed name=\($f | clean)"
      elif $p != null then "check-pending name=\($p | clean)"
      else "" end') || unknown "check-runs"
  [ -z "${res}" ] || stop "${res}"
}

# check_unidentified_links <番号> <対象>: PR の timeline に connected の事象（Development の欄での手動の関連付け）が
# あれば止める。REST の事象は関連付けの相手を持たないため、ラベルを確かめられない。
check_unidentified_links() {
  local json any
  json=$(gh_list "repos/${REPO}/issues/$1/timeline?per_page=100") || unknown "timeline issue=$1"
  any=$(jq -r 'any(.[]; .event == "connected")' <<< "${json}" 2>/dev/null) || unknown "timeline issue=$1"
  [ "${any}" != "true" ] || stop "linked-issue-unidentified on=$2"
}

# stop_if_gated <パス> <出力する名前>: パスが gated_paths のどれかに当たれば、出力する名前を付けて止める。
stop_if_gated() {
  local pat
  for pat in ${GATED_PATHS[@]+"${GATED_PATHS[@]}"}; do
    # shellcheck disable=SC2053
    [[ "$1" != ${pat} ]] || stop "gated-path path=$2"
  done
}

# check_paths <from> <to>: 2 つのコミットの間で変わったパス（改名は元と先の両方）を、自己保護のパスと
# gated_paths に当てる。名前は NUL 区切りのまま読み、出力するときだけ制御文字を置き換える。git が成功したときだけ
# 最後に //end（パスにならない名前）を出し、それを読めなければ一覧が欠けているとする。submodule の ignore の設定は使わない。
check_paths() {
  local p=""
  while IFS= read -r -d '' p && [ "${p}" != "//end" ]; do
    [[ ! "${p,,}" =~ ${RE_SELF_PROTECTED} ]] || stop "self-protected path=${p//[[:cntrl:]]/?}"
    stop_if_gated "${p}" "${p//[[:cntrl:]]/?}"
  done < <(git diff-tree -r -z --no-renames --no-relative --ignore-submodules=none --name-only "$1" "$2" 2>/dev/null && printf '//end\0')
  [ "${p}" = "//end" ] || unknown "files"
}

# develop_evidence <PR の JSON> <H> <D>: develop-merge-evidence の行を読む。review=APPROVE で終わる行があれば full、
# なければ最初の reviewed=<R> の R、どちらもなければ空を出す。
develop_evidence() {
  jq -r --arg e "develop-merge-evidence: head=$2 develop=$3 review=APPROVE" '
    ((.body // "") | split("\n") | map(gsub("^[ \t\r]+|[ \t\r]+$"; ""))) as $l
    | if any($l[]; . == $e) then "full"
      else first($l[] | select(startswith($e + " reviewed=")) | ltrimstr($e + " reviewed=")
        | select(test("^[0-9a-f]{40}([0-9a-f]{24})?$"))) end' <<< "$1"
}

# check_history: M..H の first-parent のコミットが、すべて develop にマージされた PR のマージコミットであることを
# 確かめて PULLS に入れ、PR ごとの変更のパスを確かめる。
check_history() {
  local list count json total c p1 p2 extra n
  list=$(git rev-list --first-parent "${HEAD_SHA}" "^${MAIN_SHA}" 2>/dev/null) || unknown "history"
  [ -n "${list}" ] || stop "nothing-to-merge"
  # 履歴が欠けていない（浅い clone でない）ことを、compare API の件数と比べて確かめる。
  count=$(git rev-list --count "${HEAD_SHA}" "^${MAIN_SHA}" 2>/dev/null) || unknown "history"
  json=$(gh api "repos/${REPO}/compare/${MAIN_SHA}...${HEAD_SHA}") || unknown "compare"
  total=$(jq -r '.total_commits | if type == "number" then tostring else error("no total_commits") end' \
    <<< "${json}" 2>/dev/null) || unknown "compare"
  [ "${total}" = "${count}" ] || unknown "history"
  for c in ${list}; do
    read -r _ p1 p2 extra <<< "$(git rev-list --parents -n 1 "${c}")"
    [ -n "${p2:-}" ] && [ -z "${extra:-}" ] || stop "unattributed-commit commit=${c}"
    json=$(gh_list "repos/${REPO}/commits/${c}/pulls?per_page=100") || unknown "history-pulls commit=${c}"
    n=$(jq -r --arg c "${c}" --arg h "${p2}" 'map(select(.merge_commit_sha == $c and .base.ref == "develop"
        and .merged_at != null and .head.sha == $h) | .number | numbers) | if length == 1 then .[0] else empty end' \
      <<< "${json}" 2>/dev/null) || unknown "history-pulls commit=${c}"
    [ -n "${n}" ] || stop "unattributed-commit commit=${c}"
    PULLS+=("${n} ${p1} ${p2}")
    check_paths "${p1}" "${c}"
  done
}

# check_included: 含まれる PR（PULLS）ごとに、本文の証跡、手動の関連付け、ラベル（PR と、本文から求めた Issue）を読んで
# 確かめ、INCLUDED_SNAP に本文とラベルを残す。merge-main は PUT の直前にもう一度呼ぶ。
check_included() {
  local item n p1 p2 json r links t
  LABEL_TARGETS=() INCLUDED_SNAP=""
  for item in "${PULLS[@]}"; do
    read -r n p1 p2 <<< "${item}"
    json=$(gh api "repos/${REPO}/pulls/${n}") || unknown "included-pr pr=${n}"
    INCLUDED_SNAP+=$(jq -c "${JQ_PR_SNAP}" <<< "${json}" 2>/dev/null) || unknown "included-pr pr=${n}"
    r=$(develop_evidence "${json}" "${p2}" "${p1}") || unknown "included-pr pr=${n}"
    [ -n "${r}" ] || stop "develop-evidence-missing pr=${n}"
    [ "${r}" = "full" ] || git merge-base --is-ancestor "${r}" "${p2}" 2>/dev/null \
      || stop "reviewed-not-ancestor pr=${n} reviewed=${r}"
    links=$(linked_issues "${json}") || unknown "included-pr pr=${n}"
    [[ "${links}" != *other* ]] || stop "linked-issue-unidentified on=pr-${n}"
    check_unidentified_links "${n}" "pr-${n}"
    LABEL_TARGETS+=("pr-${n}")
    for t in ${links}; do LABEL_TARGETS+=("issue-${t}"); done
  done
  check_labels "0 0 0"
}

# read_pr: 引数の PR を読み、PR_JSON と PR_SNAP に入れる。判定に使う値（JQ_PR_LINE の 10 個）は、同じ名前の変数に入れる。
# 呼び出す側は、その 10 個を local で宣言してから呼ぶ。
read_pr() {
  local line
  PR_JSON=$(gh api "repos/${REPO}/pulls/${PR}") || unknown "pr"
  line=$(jq -r "${JQ_PR_LINE}" <<< "${PR_JSON}" 2>/dev/null) || unknown "pr"
  read -r state merged base head_ref head_sha draft mergeable author nreq head_repo <<< "${line}"
  [ -n "${head_repo:-}" ] || unknown "pr"
  PR_SNAP=$(jq -c "${JQ_PR_SNAP}" <<< "${PR_JSON}" 2>/dev/null) || unknown "pr"
}

# stop_unless_open <state> <merged>: PR が開いていなければ、merged か not-open で止める。
stop_unless_open() {
  [ "$1" != "open" ] || return 0
  [ "$2" != "true" ] || stop "merged"
  stop "not-open"
}

# check_main_pr: develop -> main の PR の状態、ラベル（PR と紐付く Issue）、手動の関連付け、レビュー、チェックを読んで
# 確かめる。merge-main は PUT の直前にもう一度呼ぶ。
check_main_pr() {
  local state merged base head_ref head_sha draft mergeable author nreq head_repo
  local line links n
  read_pr
  stop_unless_open "${state}" "${merged}"
  [ "${base}" = "main" ] || stop "base-not-main base=${base}"
  [ "${head_ref}" = "develop" ] || stop "head-not-develop head=${head_ref}"
  [ "${head_repo,,}" = "${REPO,,}" ] || stop "head-from-fork"
  [ "${head_sha}" = "${HEAD_SHA}" ] || stop "head-moved actual=${head_sha}"
  # PUT は base の sha を指定できないため、GitHub が持つ PR の base の sha が M であることを確かめる。
  line=$(jq -r '.base.sha // "none"' <<< "${PR_JSON}" 2>/dev/null) || unknown "pr"
  [ "${line}" = "${MAIN_SHA}" ] || stop "base-moved actual=${line//[^0-9a-z]/?}"
  [ "${draft}" != "true" ] || stop "draft"
  [ "${mergeable}" != "false" ] || stop "mergeable-false"
  links=$(linked_issues "${PR_JSON}") || unknown "pr"
  [[ "${links}" != *other* ]] || stop "linked-issue-unidentified on=pr"
  LABEL_TARGETS=()
  for n in ${links}; do LABEL_TARGETS+=("issue-${n}"); done
  line=$(jq -r "${JQ_STOP_LABELS}" <<< "${PR_JSON}") || unknown "pr"
  check_labels "${line}"
  check_unidentified_links "${PR}" "pr"
  check_reviews "${author}" "${nreq}"
  check_ci
}

# check_refs: origin の main と develop の先頭が、固定した M と D（main 用モードでは H）のままであることを確かめる。
check_refs() {
  local remote
  remote=$(remote_ref_sha refs/heads/main) || unknown "config"
  [ "${remote}" = "${MAIN_SHA}" ] || stop "main-moved actual=${remote:-none}"
  remote=$(remote_ref_sha refs/heads/develop) || unknown "develop"
  [ "${remote}" = "${DEVELOP_SHA}" ] || stop "develop-moved actual=${remote:-none}"
}

# check_gated_files <PR の changed_files>: PR の files API の一覧（改名は元の名前も）を gated_paths に当てる。
# gated_paths が空なら一覧を読まない。制御文字は、当てる前に ? に置き換える（check_paths は元の名前に当てる）。
check_gated_files() {
  local changed_files="$1" json listed files p
  [ "${#GATED_PATHS[@]}" -gt 0 ] || return 0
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
    stop_if_gated "${p}" "${p}"
  done <<< "${files}"
}

# check_phase_change <PR の head のブランチ名>: D と H で、合成済み設定と断片の phase が違えば止める。H と D が手元に
# なければ取得する。
check_phase_change() {
  local before after
  if ! git cat-file -e "${HEAD_SHA}^{commit}" 2>/dev/null || ! git cat-file -e "${DEVELOP_SHA}^{commit}" 2>/dev/null; then
    git fetch --quiet --no-tags "${REMOTE}" "refs/heads/$1" refs/heads/develop >/dev/null 2>&1 \
      || unknown "phase-change"
  fi
  before=$(phase_lines "${DEVELOP_SHA}") || unknown "phase-change"
  after=$(phase_lines "${HEAD_SHA}") || unknown "phase-change"
  [ "${before}" = "${after}" ] || stop "phase-change"
}

# run_checks <mode>: check と merge の条件を、ヘッダーの「確かめる順」で確かめる。merge は 2 回呼ぶ。
run_checks() {
  local mode="$1" json
  local state merged base head_ref head_sha draft mergeable author nreq head_repo
  local pr_labels issues evidence changed_files

  # PR。使う値をすべて取り出してから、状態を確かめる（取り出せなければ、閉じた PR でも unknown）。
  read_pr
  # 変更ファイルの数（9. で files API の一覧が全件か確かめる）。数でなければ空にする。
  changed_files=$(jq -r '.changed_files | if type == "number" then tostring else "" end' <<< "${PR_JSON}" 2>/dev/null) \
    || unknown "pr"
  pr_labels=$(jq -r "${JQ_STOP_LABELS}" <<< "${PR_JSON}") || unknown "pr"
  issues=$(linked_issues "${PR_JSON}") || unknown "pr"
  evidence=$(develop_evidence "${PR_JSON}" "${HEAD_SHA}" "${DEVELOP_SHA}") || unknown "pr"

  # 1. 状態、base、head
  stop_unless_open "${state}" "${merged}"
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
  local n
  ISSUES="${issues}"
  LABEL_TARGETS=()
  for n in ${issues}; do LABEL_TARGETS+=("issue-${n}"); done
  check_labels "${pr_labels}"

  # 5. レビュー
  check_reviews "${author}" "${nreq}"

  # 6. H に対するチェック（check run とコミットの status）。失敗を実行中より先に判定する。
  check_ci

  # 7. GitHub のマージ可否（null は計算中。PUT の側で GitHub が判定する）
  [ "${mergeable}" != "false" ] || stop "mergeable-false"

  # 8. 証跡の行（H と D がこの実行の値と一致する行）。reviewed=<R> の形は design から beta のときだけ受け付ける。
  [ -n "${evidence}" ] || stop "evidence-missing"
  load_config
  if [ "${evidence}" != "full" ]; then
    phase_until_beta || stop "evidence-missing"
    check_reviewed "${evidence}"
  fi

  # 9. 止める変更のパス（M の設定ファイルから読む）
  check_gated_files "${changed_files}"

  # 10. フェーズの変更（D と H の合成済み設定と断片の phase）
  check_phase_change "${head_ref}"
}

# final_snapshot: develop 用の PUT の直前の最後の読み取りとして、PR、紐付く Issue、レビュー、origin の main と develop を読み、
# 2 回目の確認で判定に使った値と比べる。違えば pr-changed、label-*、review-changed、main-moved、develop-moved で止める。
# この読み取りと PUT の間の変更は防げない（残余リスク）。
final_snapshot() {
  local json snap
  json=$(gh api "repos/${REPO}/pulls/${PR}") || unknown "pr"
  snap=$(jq -c "${JQ_PR_SNAP}" <<< "${json}" 2>/dev/null) || unknown "pr"
  [ "${snap}" = "${PR_SNAP}" ] || stop "pr-changed"
  # 紐付く Issue の集合と、それぞれの止めるラベル。Issue を 1 件ずつ読み、止めるラベルがあれば次の Issue を読まずに止める。
  snap=$(linked_issues "${json}") || unknown "pr"
  [ "${snap}" = "${ISSUES}" ] || stop "pr-changed"
  local t k
  local -a f
  for t in ${LABEL_TARGETS[@]+"${LABEL_TARGETS[@]}"}; do
    read_issue_labels "${t#*-}"
    read -ra f <<< "${ISSUE_FLAGS}"
    for k in "${!STOP_LABEL_REASONS[@]}"; do
      [ "${f[k]:-0}" != "1" ] || stop "${STOP_LABEL_REASONS[k]} on=${t}"
    done
  done
  json=$(gh_list "repos/${REPO}/pulls/${PR}/reviews?per_page=100") || unknown "reviews"
  snap=$(jq -c --arg a "${PR_AUTHOR}" "${JQ_REVIEW_SNAP}" <<< "${json}" 2>/dev/null) || unknown "reviews"
  [ "${snap}" = "${REVIEW_SNAP}" ] || stop "review-changed"
  check_refs
}

# read_merged: PR を読み直し、マージ済みなら result=merged を出して終了する。そうでなければ 1 を返す。
read_merged() {
  local json line merged sha
  json=$(gh api "repos/${REPO}/pulls/${PR}") || return 1
  # マージ先が BASE_REF で、取り込まれた head が H であること（main 用モードではマージした人が MERGER であること）も照合する。
  line=$(jq -r --arg h "${HEAD_SHA}" --arg b "${BASE_REF}" --arg u "${MERGER}" \
    '"\(.merged == true and .base.ref == $b and .head.sha == $h
      and ($u == "" or (.merged_by.login // "") == $u)) \(.merge_commit_sha // "")"' \
    <<< "${json}" 2>/dev/null) || return 1
  read -r merged sha <<< "${line}"
  if [ "${merged}" = "true" ] && [[ "${sha:-}" =~ ${RE_SHA} ]]; then
    # マージコミットの親が、固定した D（main 用モードでは M）と H の順であることを確かめる（違えば base が動いた後のマージ）。
    json=$(gh api "repos/${REPO}/commits/${sha}") || return 1
    line=$(jq -r '[(.parents // [])[].sha] | join(" ")' <<< "${json}" 2>/dev/null) || return 1
    [ "${line}" = "${BASE_SHA} ${HEAD_SHA}" ] || return 1
    if [ "${BASE_REF}" = "main" ]; then
      echo "merge-pr.sh: next: if no comment with merge sha ${sha} exists yet, comment on PR #${PR} and each linked Issue: フェーズ ${PHASE} の規則で Claude が main にマージした（${sha}）" >&2
    fi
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

# main_mode <mode>: check-main と merge-main。M は引数の値に固定する。
main_mode() {
  local mode="$1" json snap review1
  EXPECT_MAIN="${MAIN_ARG}" MAIN_SHA="${MAIN_ARG}" DEVELOP_SHA="${HEAD_SHA}" BASE_REF="main" BASE_SHA="${MAIN_ARG}"
  check_main_pr
  check_refs
  load_config
  phase_until_beta || stop "phase-not-allowed phase=${PHASE}"
  json=$(gh_list "repos/${REPO}/pulls?state=closed&base=main&per_page=100") || unknown "main-pulls"
  json=$(jq -r 'any(.[]; .merged_at != null)' <<< "${json}" 2>/dev/null) || unknown "main-pulls"
  [ "${json}" = "true" ] || stop "first-main-pr"
  # 証跡の行（表示用。M から読んだ phase と一致する）。最終確認では、本文が変わっていないことで確かめる。
  jq -e --arg e "main-merge-evidence: head=${HEAD_SHA} main=${MAIN_SHA} phase=${PHASE}" '(.body // "") | split("\n")
    | map(gsub("^[ \t\r]+|[ \t\r]+$"; "")) | any(. == $e)' <<< "${PR_JSON}" >/dev/null 2>&1 || stop "evidence-missing"
  if ! git cat-file -e "${HEAD_SHA}^{commit}" 2>/dev/null; then
    git fetch --quiet --no-tags "${REMOTE}" "+refs/heads/develop:refs/remotes/${REMOTE}/develop" >/dev/null 2>&1 \
      || unknown "history"
    git cat-file -e "${HEAD_SHA}^{commit}" 2>/dev/null || unknown "history"
  fi
  check_history
  # M から H の差分（main だけにある変更も、差分として当てる）
  check_paths "${MAIN_SHA}" "${HEAD_SHA}"
  check_included
  echo "merge-pr.sh: warning: phase=${PHASE}: main-merge-evidence and develop-merge-evidence are self-reported PR body lines that can be edited; no trusted actor verifies the independent review and checks of ${MAIN_SHA}..${HEAD_SHA}, and changes after the review cannot be detected" >&2
  [ "${CI_SNAP}" != "[]" ] || echo "merge-pr.sh: note: no checks on ${HEAD_SHA}; phase=${PHASE} permits this" >&2
  if [ "${mode}" = "check-main" ]; then
    echo "result=ok"
    exit 0
  fi
  # 実行者を PUT の前に読む（読めなければ PUT しない）。
  json=$(gh api user) || unknown "user"
  MERGER=$(jq -r '.login // empty' <<< "${json}" 2>/dev/null) || unknown "user"
  [ -n "${MERGER}" ] || unknown "user"
  # PUT の直前の最終確認。変わりうるものをすべて読み直す。この読み取りと PUT の間の変更は防げない（残余リスク）。
  snap="${PR_SNAP}${INCLUDED_SNAP}${CI_SNAP}" review1="${REVIEW_SNAP}"
  check_included
  check_main_pr
  [ "${REVIEW_SNAP}" = "${review1}" ] || stop "review-changed"
  [ "${PR_SNAP}${INCLUDED_SNAP}${CI_SNAP}" = "${snap}" ] || stop "pr-changed"
  check_refs
  do_merge
}

main() {
  [ $# -ge 1 ] || bad_args "missing subcommand"
  local mode="$1" base_opt="--develop"
  shift
  case "${mode}" in
    check|merge) ;;
    check-main|merge-main) base_opt="--main" ;;
    *) bad_args "unknown subcommand: ${mode}" ;;
  esac
  PR="" HEAD_SHA="" DEVELOP_SHA="" MAIN_ARG=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --pr|--head|"${base_opt}")
        [ $# -ge 2 ] || bad_args "$1 needs a value"
        case "$1" in
          --pr) PR="$2" ;;
          --head) HEAD_SHA="$2" ;;
          --develop) DEVELOP_SHA="$2" ;;
          --main) MAIN_ARG="$2" ;;
        esac
        shift ;;
      *) bad_args "unknown argument: $1" ;;
    esac
    shift
  done
  [[ "${PR}" =~ ^[1-9][0-9]{0,8}$ ]] || bad_args "--pr must be a number"
  [[ "${HEAD_SHA}" =~ ${RE_SHA} ]] || bad_args "--head must be a full lowercase commit sha"
  if [ "${base_opt}" = "--main" ]; then
    [[ "${MAIN_ARG}" =~ ${RE_SHA} ]] || bad_args "--main must be a full lowercase commit sha"
    resolve_repo
    main_mode "${mode}"
  fi
  [[ "${DEVELOP_SHA}" =~ ${RE_SHA} ]] || bad_args "--develop must be a full lowercase commit sha"
  resolve_repo
  BASE_SHA="${DEVELOP_SHA}"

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
