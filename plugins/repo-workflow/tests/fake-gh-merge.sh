#!/usr/bin/env bash
# merge-pr.sh のテスト用の偽 gh。`gh api` の GET を FIXTURE_DIR の JSON で応答し、PUT（マージ）を記録する。
# --jq は受け付けない（merge-pr.sh は gh の出力を jq に渡すため）。
# --paginate のとき <name>.p2.json があれば、2 ページ目として続けて出す（gh と同じく別々の JSON になる）。
# 呼び出しは 1 行ずつ FIXTURE_DIR/calls.log に記録する（"GET <path>"、"PUT <path> <field> ..."）。
# 呼び出しごとの GH_HOST の値を FIXTURE_DIR/hosts.log に 1 行ずつ記録する。
# GET の名前: pr-<n>、reviews-<n>、files-<n>、issue-<n>、timeline-<n>、pulls-<sha>（commits/<sha>/pulls）、user、
#   main-pulls（base が main の閉じた PR。既定はマージ済みの 1 件を含む）、compare、check-runs、status。
#   timeline と pulls は既定で []、user は既定で {"login":"owner1"} を返す。
#   compare/<B>...<X> は、compare-<B>.json があればそれを、なければ compare.json を返す。
#   pr-<n> は、PUT が成功した後（FIXTURE_DIR/merged がある）はマージ済みの形にして返す。FIXTURE_DIR/merge.base、
#   merge.head があれば、マージ済みの形の base.ref、head.sha をその内容にする（実際に取り込まれた base と head）。
#   merged_by.login は merge.by の内容（なければ owner1）にする。
#   <name>.once.sh があれば、応答を出した後に bash で 1 回だけ実行して消す（確認と PUT の間の状態の変更を模す）。
#   reviews と files は既定で []、check-runs と status は既定で空の一覧を返す。ほかは <name>.json がなければ HTTP 404。
# <name>.fail、または FIXTURE_DIR/gh.fail があれば HTTP 500 として失敗する。
# PUT repos/owner/repo/pulls/<n>/merge:
#   FIXTURE_DIR/merge.http に HTTP の状態コードがあれば、その状態で失敗する。merge.applied もあれば、
#   失敗を返す前に FIXTURE_DIR/merged を作る（GitHub の側ではマージされたが応答が失敗した形）。
#   merge.breakpr があれば、失敗を返した後の pr-<n> の読み取りを HTTP 500 で失敗させる。
#   merge.ambiguous があれば、HTTP の状態コードのない失敗（接続の切断など。成功か失敗か判別できない）を返す。
#   merge.applied もあれば、失敗を返す前に FIXTURE_DIR/merged を作る。
#   なければ成功し、FIXTURE_DIR/merged を作る（merge.noeffect があれば作らない）。
#   FIXTURE_DIR/merged を作るときに commit.json がなければ、マージコミットの親を origin の PR の base（pr-<n> の
#   base.ref）の先頭と PUT の sha にした commit.json を作る。
# GET repos/owner/repo/commits/<sha> は commit.json を返す（テストが置けば、その親でマージされた形になる）。
# 知らない引数の形は終了コード 2 で失敗させ、テストで取りこぼさないようにする。
set -euo pipefail

die() { echo "fake gh: $*" >&2; exit 2; }

[ "${1:-}" = "api" ] || die "unsupported command: $*"
shift
path="" paginate="" method="GET"
fields=()
while [ $# -gt 0 ]; do
  case "$1" in
    --paginate) paginate=1 ;;
    --jq) die "--jq is not supported: pipe the output to jq" ;;
    -X) [ $# -ge 2 ] || die "-X needs a value"; method="$2"; shift ;;
    -f) [ $# -ge 2 ] || die "-f needs a value"; fields+=("$2"); shift ;;
    -*) die "unknown option: $1" ;;
    *) [ -z "${path}" ] || die "more than one path: ${path} $1"; path="$1" ;;
  esac
  shift
done
[ -n "${path}" ] || die "missing path"
echo "${method} ${path}${fields[*]+ ${fields[*]}}" >> "${FIXTURE_DIR}/calls.log"
echo "${GH_HOST:-}" >> "${FIXTURE_DIR}/hosts.log"

fail_http() {
  echo "gh: $2 (HTTP $1)" >&2
  exit 1
}

# applied: マージされた形にする（merged と、なければ commit.json を作る）。
applied() {
  : > "${FIXTURE_DIR}/merged"
  [ ! -f "${FIXTURE_DIR}/commit.json" ] || return 0
  local f h="" d
  for f in "${fields[@]}"; do [[ "${f}" != sha=* ]] || h="${f#sha=}"; done
  d="$(git ls-remote origin "refs/heads/$(jq -r .base.ref "${FIXTURE_DIR}/pr-${path//[^0-9]/}.json" | tr -d '\r')" | cut -f1)"
  jq -n --arg d "${d}" --arg h "${h}" '{sha: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", parents: [{sha: $d}, {sha: $h}]}' \
    > "${FIXTURE_DIR}/commit.json"
}

if [ "${method}" = "PUT" ]; then
  case "${path}" in
    repos/owner/repo/pulls/*/merge) ;;
    *) die "unknown PUT path: ${path}" ;;
  esac
  [ ${#fields[@]} -gt 0 ] || die "PUT without fields"
  if [ -f "${FIXTURE_DIR}/merge.http" ]; then
    [ ! -f "${FIXTURE_DIR}/merge.applied" ] || applied
    [ ! -f "${FIXTURE_DIR}/merge.breakpr" ] || : > "${FIXTURE_DIR}/pr-${path//[^0-9]/}.fail"
    fail_http "$(cat "${FIXTURE_DIR}/merge.http")" "merge refused"
  fi
  if [ -f "${FIXTURE_DIR}/merge.ambiguous" ]; then
    [ ! -f "${FIXTURE_DIR}/merge.applied" ] || applied
    echo "gh: unexpected EOF" >&2
    exit 1
  fi
  [ -f "${FIXTURE_DIR}/merge.noeffect" ] || applied
  echo '{"sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","merged":true,"message":"Pull Request successfully merged"}'
  exit 0
fi
[ "${method}" = "GET" ] || die "unsupported method: ${method}"
[ ${#fields[@]} -eq 0 ] || die "GET with fields"

default=""
case "${path}" in
  repos/owner/repo/pulls/*/reviews\?per_page=100)
    n="${path#repos/owner/repo/pulls/}"; name="reviews-${n%%/*}"; default='[]' ;;
  repos/owner/repo/pulls/*/files\?per_page=100)
    n="${path#repos/owner/repo/pulls/}"; name="files-${n%%/*}"; default='[]' ;;
  repos/owner/repo/issues/*/timeline\?per_page=100)
    n="${path#repos/owner/repo/issues/}"; name="timeline-${n%%/*}"; default='[]' ;;
  repos/owner/repo/commits/*/pulls\?per_page=100)
    n="${path#repos/owner/repo/commits/}"; name="pulls-${n%%/*}"; default='[]' ;;
  repos/owner/repo/pulls\?state=closed\&base=main\&per_page=100)
    name=main-pulls; default='[{"merged_at":null},{"merged_at":"2026-12-01T00:00:00Z"}]' ;;
  user)
    name=user; default='{"login":"owner1"}' ;;
  repos/owner/repo/pulls/*)
    n="${path#repos/owner/repo/pulls/}"
    [[ "${n}" =~ ^[0-9]+$ ]] || die "unknown path: ${path}"
    name="pr-${n}" ;;
  repos/owner/repo/issues/*)
    n="${path#repos/owner/repo/issues/}"
    [[ "${n}" =~ ^[0-9]+$ ]] || die "unknown path: ${path}"
    name="issue-${n}" ;;
  repos/owner/repo/compare/*...*)
    b="${path#repos/owner/repo/compare/}"; b="${b%%...*}"
    name=compare; [ ! -f "${FIXTURE_DIR}/compare-${b}.json" ] || name="compare-${b}" ;;
  repos/owner/repo/commits/*/check-runs\?per_page=100)
    name=check-runs; default='{"total_count":0,"check_runs":[]}' ;;
  repos/owner/repo/commits/*/status\?per_page=100)
    name=status; default='{"state":"pending","statuses":[]}' ;;
  repos/owner/repo/commits/*)
    n="${path#repos/owner/repo/commits/}"
    [[ "${n}" =~ ^[0-9a-f]{40}$ ]] || die "unknown path: ${path}"
    name=commit ;;
  *) die "unknown path: ${path}" ;;
esac

if [ -f "${FIXTURE_DIR}/gh.fail" ] || [ -f "${FIXTURE_DIR}/${name}.fail" ]; then
  fail_http 500 "Server Error"
fi
file="${FIXTURE_DIR}/${name}.json"
if [ -f "${file}" ]; then
  if [[ "${name}" == pr-* ]] && [ -f "${FIXTURE_DIR}/merged" ]; then
    mb="$(cat "${FIXTURE_DIR}/merge.base" 2>/dev/null || true)"
    mh="$(cat "${FIXTURE_DIR}/merge.head" 2>/dev/null || true)"
    by="$(cat "${FIXTURE_DIR}/merge.by" 2>/dev/null || echo owner1)"
    jq --arg b "${mb}" --arg h "${mh}" --arg by "${by}" '.state = "closed" | .merged = true | .merged_by = {login: $by}
      | .merge_commit_sha = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
      | if $b != "" then .base.ref = $b else . end | if $h != "" then .head.sha = $h else . end' "${file}"
  else
    cat "${file}"
  fi
elif [ -n "${default}" ]; then
  printf '%s\n' "${default}"
else
  fail_http 404 "Not Found"
fi
if [ -n "${paginate}" ] && [ -f "${FIXTURE_DIR}/${name}.p2.json" ]; then
  cat "${FIXTURE_DIR}/${name}.p2.json"
fi
if [ -f "${FIXTURE_DIR}/${name}.once.sh" ]; then
  mv "${FIXTURE_DIR}/${name}.once.sh" "${FIXTURE_DIR}/${name}.once.sh.done"
  bash "${FIXTURE_DIR}/${name}.once.sh.done" >&2
fi
