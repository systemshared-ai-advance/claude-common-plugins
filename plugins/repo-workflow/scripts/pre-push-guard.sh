#!/bin/bash
# PreToolUse hook (matcher: Bash): 次の操作をするコマンドを拒否する。
#   - git push と jj git push による main / develop / claude/active-work への push、force push、
#     全ブランチを対象とする push、リモート ref の削除。
#   - gh による PR のマージと PR のブランチの更新。
#   - gh api による main / develop / claude/active-work への書き込み。
# 誤操作を防ぐガードであり、セキュリティ境界ではない(変数・エイリアス・スクリプト経由の
# 間接実行は検出しない)。
#
# 仕様の根拠:
#   出典: https://code.claude.com/docs/en/hooks.md (参照日 2026-11-06)
#   - 入力: stdin の JSON。tool_name="Bash"、コマンドは tool_input.command、
#     作業ディレクトリは cwd。
#   - 拒否: exit 2 と stderr の理由、または exit 0 と
#     {"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny",
#      "permissionDecisionReason":"..."}} の JSON。両者は混在させない。本スクリプトは後者を使う。
#   - matcher: settings.json の hooks.PreToolUse[].matcher にツール名(例 "Bash")を書く。
#
# 依存: jq(JSON の解析と拒否 JSON の生成)、git(ブランチの名前を書かない push の現在ブランチの解決)。
#
# fail-open(判定できないときは許可する。Bash 呼び出しをすべて止めるとセッションが壊れるため):
#   - jq が無い場合: stderr に警告を出して exit 0(ガードは無効になる)。
#   - 入力が空、または JSON として読めない場合: exit 0。
#   - 入れ子(下の「判定の概要」)が 3 段を超える場合: 4 段目からの中身は判定しない。
#
# 判定の概要:
#   - コマンドを引用符・エスケープを考慮して分割し、各セグメント(; & | 改行 ( ) で区切る)の
#     先頭コマンドだけを見る。先頭の VAR=val、シェルの語({ } ! if then do else elif while until function)、
#     ほかのコマンドを実行するコマンド(env / sudo / command / builtin / exec / time / nohup / busybox / timeout / nice /
#     ionice / stdbuf / setsid / xargs / coproc / winpty)とそのオプションは読み飛ばす。
#     basename で比較する(/usr/bin/git も git)。
#   - リダイレクト(2>/dev/null、2>&1、&>log など)は、語の途中と先頭にあるものを含めて、引数から取り除く。
#   - bash / sh / zsh / dash / ksh の -c の引数、env -S の値、eval の引数は、入れ子として 3 段まで再判定する。
#   - 置換($( )、` `、<( )、>( ))の中身は、二重引用符の中にあるものを含めて判定する。置換の全体は、それを書いた
#     コマンドの引数の一部として扱う。
#   - ヒアドキュメント(<< / <<-)の本文の行は判定しない。終端行の後の行と、開始行の後続のコマンドは判定する。
#     ただし開始行にシェル(bash <<EOF、cat <<EOF | bash など)があれば本文を判定し、区切り語を引用しない
#     本文のコマンド置換 $( ) と ` ` の中身は、入れ子として判定する。
#     シェル(bash / sh / zsh / dash / ksh、busybox 経由を含む)、source、.、eval は本文を実行しうるものとして扱う。
#   - git: グローバルオプション(-C, -c, --git-dir など)を読み飛ばし、サブコマンドが push のときだけ判定する。
#   - git push の拒否: --force 系 / +refspec / --all(--branches) / --mirror / --prune / main・develop への refspec
#     (heads/main、refs/heads/main、ブレース展開 {main,x}、引用符分断 ma""in を含む)。
#     長いオプションは省略形(--mir、--force-w など)も、短いオプションは結合(-uf、-vd など)も判定する。
#   - refspec のない push と、refspec に HEAD / @(現在ブランチの名前を出力する $(git branch --show-current) などを含む)が
#     ある push は、現在ブランチが main / develop / claude/active-work なら拒否する。現在ブランチを決められないとき
#     (ディレクトリがない、変数などのためにパスが分からない、git リポジトリでない、detached HEAD)も拒否する(claude-common-plugins#25)。
#     ブランチの名前を書いた push(git push origin <ブランチの名前>)は、現在ブランチによらず名前だけで判定する。
#   - 現在ブランチを調べるディレクトリは、入力 JSON の cwd(無ければ .)に、同じコマンドのそれより前の cd / pushd と、
#     git -C の値を順に適用したもの。パスの先頭の ~ と $HOME は置き換え、C:/ や C:\ で始まるパスは絶対パスとして扱う。
#     サブシェル ( )、置換、パイプの中、& で終わる並び、シェルの -c の中の cd は、その外に及ばない。
#   - 同じコマンドのそれより前の git checkout / git switch による、ブランチの切り替えと作成を反映する。
#   - jj: 先頭コマンドが jj のとき、グローバルオプションを読み飛ばし git push だけを判定する。
#     --all と --tracked、main・develop を指す -b・--bookmark / -r・--revisions、
#     claude/active-work を指す -b・--bookmark / -r・--revisions / --named を拒否する。
#
# リモート ref の削除: --delete / -d / :<ref> / <空>:refs/heads/<ref> は、ref によらずすべて拒否する
# (claude/active-work を含む。ref の削除は人間が GitHub の UI から行う)。refspec の src が空でない
# 通常の push は削除として扱わない。
#
# 自動着手のロック claude/active-work: 宛先がこの ref の git push(<src>:claude/active-work、
# <src>:refs/heads/claude/active-work、<src>:heads/claude/active-work、ブレース展開を含む)、宛先の * が
# この ref に一致する git push(claude/*、refs/heads/*、* など)と、jj git push の bookmark とリビジョンの
# 指定はすべて拒否する。ロックは pickup.sh(repo-workflow の scripts/ にあり、
# consumer の .claude/repo-workflow.json の plugin_sha から一時ディレクトリに写したもの)だけで操作する。
# hook はコマンド行だけを調べ、bash -c / sh -c / eval 以外の bash <ファイル> の中身は再判定しないため、
# bash <一時ディレクトリ>/pickup.sh ... は許可される。
#
# PR のマージ: develop へのマージは、plugin_sha から一時ディレクトリに写した merge-pr.sh だけで行う
# (.claude/rules/repository-workflow.md 3.1、repo-workflow:issue-pickup の「スクリプトの取得」)。
# bash <写したファイル> merge ... は、ファイルの中身を判定しないため許可される。次の gh のコマンドを拒否する。
#   - gh pr merge(--auto、--admin などのオプションによらない)。
#   - gh api の pulls/<n>/merge へのリクエストで、メソッドが GET 以外のもの(-X / --method の指定、または
#     -f / -F / --field / --raw-field / --input があり既定のメソッドが POST になるもの)。
#   - gh api の pulls/<n>/ccr/auto_merge(クラウドのセッションのプロキシが持つ auto-merge の経路)へのリクエストで、
#     メソッドが GET と DELETE 以外のもの。
#   - gh api の repos/<owner>/<repo>/merges(ブランチを base へ直接マージする API)。メソッドによらない。
#   - gh api graphql で、引数に mergePullRequest、enablePullRequestAutoMerge、mergeBranch を含むもの。
#   - gh pr update-branch と、gh api の pulls/<n>/update-branch へのメソッドが GET 以外のリクエスト
#     (develop への追随は作業ブランチで git merge refs/remotes/origin/develop を実行して push する)。
#
# API による main / develop への書き込み: git push を通らない書き込みも拒否する。メソッドの決め方は上と同じ。
#   - gh api の repos/<owner>/<repo>/git/refs と git/ref 以下へのリクエストで、メソッドが GET 以外のもの
#     (ref の作成、更新、削除。ref によらない)。
#   - gh api の repos/<owner>/<repo>/contents/<path> へのリクエストで、メソッドが GET 以外のもの
#     (PUT / DELETE)のうち、-f / -F / --field / --raw-field の branch がない(デフォルトブランチ main に書く)、
#     main / develop / claude/active-work を指す、または --input で本文を渡すもの。
#
# 既知の制限(現在ブランチの解決):
#   - hook はコマンドの実行前に動くため、それより前のコマンドは成功するものとして cd と git checkout / git switch の結果を
#     反映する。条件(if、case、ループ、&&)の中にあるものも、順に実行するものとして扱う。|| の後のものは、結果が変わるときに
#     「決められない」とする。
#   - パイプと & で同時に動くコマンドも、書いた順に実行するものとして扱う(git push | git checkout main など、
#     実行の順序で結果が変わるものは判定できない)。
#   - { } や for などの複合コマンドをパイプか & でつないだときと、関数の定義の中の cd は、その外に及ぶものとして扱う。
#   - 同じコマンドの中で作るディレクトリ(git worktree add、git clone など)への cd の後は「決められない」になる。
#   - git branch -m、gh pr checkout、git rebase など、checkout と switch のほかの操作による現在ブランチの変化と、
#     env -C、sudo -D、--git-dir、GIT_DIR は反映しない。push.default や remote.pushDefault などの git 設定は考慮しない。
#
# 既知の制限(コマンドの分割):
#   - (true)#x の # は bash ではコメントだが、本スクリプトは語の途中として扱い、後続を判定する(拒否側に倒す)。
#   - 先頭コマンドの前に読み飛ばすのは「判定の概要」に挙げた語だけである。ほかのコマンドを介した実行(flock、watch、
#     find -exec など)は判定しない。xargs が標準入力から加える引数は分からない。
#   - 対応する ) が見つからない置換があると、それより後の置換は中身を分けずに判定する。二重引用符の中の置換は判定しない。
#   - git push と jj git push で判定するのは「判定の概要」に挙げたオプションと refspec だけである。refspec を変数や、
#     上に挙げたもののほかの置換で書いたものは、値が分からないため許可する。
#
# 既知の制限(ヒアドキュメント):
#   - xargs / ssh などは本文を入力として受け取るが、ローカルでは実行しないため許可する(意図した動作)。
#   - 上記以外で本文を実行するコマンド(python -c 'exec(input())'、perl など)は検出しない。
#   - 本文がシェルへ渡るかは開始行のセグメントだけで判定する(exec 0<&3 のような fd の付け替えは追跡しない)。
#
# 既知の制限(gh): 次は検出しない。
#   - gh の別名(gh alias)と、gh 以外の HTTP クライアント(curl など)。
#   - GraphQL の問い合わせをファイルで渡すもの(-F query=@file、--input file)。ファイルの中身は読まない。
#   - 上に挙げたもののほかの GraphQL の mutation と REST のエンドポイント。repos/<owner>/<repo>/ を含まないパス
#     (変数で組み立てたものなど)も検出しない(pulls/<n>/ccr/auto_merge を除く)。
#   - xargs など、引数を別のコマンドに渡して gh を実行するもの。
#   - エンドポイントの大文字(Repos/...)や .. を含むパス、URL エンコードしたパス。
set -uo pipefail

if ! command -v jq >/dev/null 2>&1; then
  echo "pre-push-guard: jq が見つからないため判定をスキップします(fail-open)" >&2
  exit 0
fi

INPUT=$(cat 2>/dev/null || true)
COMMAND=$(printf '%s' "$INPUT" | jq -r '.tool_input.command // empty' 2>/dev/null || true)
if [ -z "$COMMAND" ]; then
  exit 0
fi
CWD=$(printf '%s' "$INPUT" | jq -r '.cwd // empty' 2>/dev/null || true)
[ -n "$CWD" ] || CWD="."

# Windows の jq.exe は改行を CRLF で出力するため、CR を取り除く。
COMMAND=${COMMAND//$'\r'/}
CWD=${CWD//$'\r'/}

REASON=""
GIT_CDIRS=()
# 判定しているコマンドが実行されるディレクトリと、cd - の行き先。空は「決められない」を表す。
DIR="$CWD"
PREV_DIR=""
# 同じコマンドの中の git checkout / git switch で変わる現在ブランチ。BRANCH_REPOS は作業ツリーごとの git ディレクトリ、
# BRANCH_NAMES は切り替えた後のブランチの名前(空は「決められない」を表す)。
BRANCH_REPOS=()
BRANCH_NAMES=()
# 置換 $( ) などの入れ子の深さと、対応する ) を見つけられなかったために入れ子の追跡をやめたかどうか。
SUBST_NEST=0
SUBST_OFF=0
# 1 のとき、ヒアドキュメントの本文をコマンドとして判定する(eval の引数と、コマンド置換を含むシェル -c の引数の中)。
HD_EXEC=0

deny() {
  REASON="$1"
}

# refspec の宛先のブランチ名(先頭の +、: までの src、refs/heads/ と heads/ を除いたもの)を DST に設定する。
dst_branch() {
  DST="${1#+}"
  DST="${DST##*:}"
  DST="${DST#refs/heads/}"
  DST="${DST#heads/}"
}

is_protected() {
  local DST
  dst_branch "$1"
  [ "$DST" = "main" ] || [ "$DST" = "develop" ]
}

is_lock() {
  local DST
  dst_branch "$1"
  [ "$DST" = "claude/active-work" ]
}

# 語そのもの、またはブレース展開 {a,b} の各要素を当てはめた語のどれかが、判定関数 $1 を満たすか。
any_brace_element() {
  local pred="$1" tok="$2" re='^(.*)\{([^{}]*,[^{}]*)\}(.*)$' e
  local -a els
  if [[ "$tok" =~ $re ]]; then
    IFS=, read -ra els <<<"${BASH_REMATCH[2]}"
    for e in "${els[@]}"; do
      if "$pred" "${BASH_REMATCH[1]}$e${BASH_REMATCH[3]}"; then return 0; fi
    done
  fi
  "$pred" "$tok"
}

is_protected_token() {
  any_brace_element is_protected "$1"
}

is_lock_token() {
  any_brace_element is_lock "$1"
}

# jj のリビジョン指定が main / develop を名指ししているか。
names_protected() {
  local v="$1" re='(^|[^A-Za-z0-9_/-])(main|develop)($|[^A-Za-z0-9_/-])'
  is_protected_token "$v" || [[ "$v" =~ $re ]]
}

# jj のリビジョン指定が claude/active-work を名指ししているか。
names_lock() {
  local v="$1" re='(^|[^A-Za-z0-9_/-])claude/active-work($|[^A-Za-z0-9_/-])'
  is_lock_token "$v" || [[ "$v" =~ $re ]]
}

# refspec の宛先が * を含み、claude/active-work に一致するか(claude/*、refs/heads/*、* など)。
lock_glob_dst() {
  local dst="${1#+}"
  dst="${dst##*:}"
  [[ "$dst" == *'*'* ]] || return 1
  # shellcheck disable=SC2053
  [[ "claude/active-work" == $dst || "refs/heads/claude/active-work" == $dst ]]
}

LOCK_REASON="claude/active-work への push は禁止です。ロックは repo-workflow の \`pickup.sh\`(plugin_sha から一時ディレクトリに写したもの)だけで操作する"
UPDATE_BRANCH_REASON="PR のブランチの更新(gh pr update-branch、pulls/<n>/update-branch)は行いません。develop への追随は作業ブランチで git merge refs/remotes/origin/develop を実行して push します(.claude/rules/repository-workflow.md 3.1 の手順 3)"
API_WRITE_REASON="gh api による main / develop / claude/active-work への書き込み(Contents API の PUT / DELETE、Git refs API の GET 以外)は禁止です。作業ブランチに git push し、develop 宛の PR を作成してください"
MERGE_REASON="PR のマージは plugin_sha から一時ディレクトリに写した repo-workflow の \`merge-pr.sh\` だけで行います(.claude/rules/repository-workflow.md 3.1)。gh pr merge、gh api によるマージ、auto-merge の有効化は行いません"

UNKNOWN_BRANCH_REASON="現在のブランチを決められないため、ブランチの名前を書かない git push(refspec がないもの、HEAD や @ で書いたもの)は禁止です。git push origin <ブランチの名前> の形で書いてください"

# $1 が絶対パスか(Windows のドライブ文字 C:/ と C:\、\ で始まるパスを含む)。
is_absolute() {
  case "$1" in
    /*|\\*|[A-Za-z]:[/\\]*) return 0 ;;
  esac
  return 1
}

# ディレクトリの指定 $1 の先頭の ~ と $HOME を、フックの環境の HOME に置き換えて EXPANDED に設定する。
expand_home() {
  local h="${HOME:-}"
  EXPANDED="$1"
  [ -n "$h" ] || return 0
  # shellcheck disable=SC2016,SC2088
  case "$1" in
    '~'|'$HOME'|'${HOME}') EXPANDED="$h" ;;
    '~/'*|'$HOME/'*|'${HOME}/'*) EXPANDED="$h/${1#*/}" ;;
  esac
}

# parse_git が集めた git -C の値を DIR に順に適用したディレクトリを GIT_DIR_NOW に設定する。決められなければ空にする。
git_working_dir() {
  local x
  GIT_DIR_NOW="$DIR"
  for x in ${GIT_CDIRS[@]+"${GIT_CDIRS[@]}"}; do
    [ -n "$x" ] || continue
    expand_home "$x"
    if is_absolute "$EXPANDED"; then
      GIT_DIR_NOW="$EXPANDED"
    elif [ -n "$GIT_DIR_NOW" ]; then
      GIT_DIR_NOW="$GIT_DIR_NOW/$EXPANDED"
    fi
  done
}

# git のディレクトリ $1 の現在ブランチの名前を BRANCH に設定する。決められなければ空にする
# (リポジトリでない、パスを解決できない、detached HEAD、同じコマンドの中の切り替えの結果を決められない)。
current_branch() {
  local repo k
  BRANCH=""
  [ -n "$1" ] || return 0
  repo=$(git -C "$1" rev-parse --absolute-git-dir 2>/dev/null) || return 0
  for ((k = 0; k < ${#BRANCH_REPOS[@]}; k++)); do
    if [ "${BRANCH_REPOS[k]}" = "$repo" ]; then BRANCH="${BRANCH_NAMES[k]}"; return 0; fi
  done
  BRANCH=$(git -C "$1" symbolic-ref -q HEAD 2>/dev/null) || BRANCH=""
  BRANCH="${BRANCH#refs/heads/}"
}

# cd / pushd / popd($1)の後のディレクトリを DIR に設定する。行き先がないときと決められないときは空にする。
change_dir() {
  local cmd="$1" v="" old="$DIR" arg given=0
  shift
  for arg in "$@"; do
    case "$arg" in
      --) ;;
      -[LPe@]|-[LPe@][LPe@]) ;;
      *) v="$arg"; given=1; break ;;
    esac
  done
  if [ "$cmd" = popd ] || { [ "$cmd" = pushd ] && { [ "$given" = 0 ] || [[ "$v" == [-+]* ]]; }; }; then
    DIR=""
  elif [ "$given" = 1 ] && [ "$v" = "-" ]; then
    DIR="$PREV_DIR"
  else
    [ "$given" = 1 ] || v='~'
    expand_home "$v"
    v="$EXPANDED"
    if is_absolute "$v"; then
      DIR=$(CDPATH='' cd -- "$v" 2>/dev/null && pwd) || DIR=""
    elif [ -n "$DIR" ]; then
      DIR=$(CDPATH='' cd -- "$DIR" 2>/dev/null && CDPATH='' cd -- "$v" 2>/dev/null && pwd) || DIR=""
    fi
  fi
  PREV_DIR="$old"
}

# git checkout / git switch($2)の引数 $3 以降から、$1 で実行した後の現在ブランチを NEW_BRANCH に設定する。
# 決められなければ空にする。ブランチを変えないコマンド(ファイルの取り出しなど)のときは 1 を返す。
branch_after_switch() {
  local dir="$1" cmd="$2" arg g want=0 created=0 detach=0 track=0 rest=0 paths=0 create=bB
  local -a pos=()
  shift 2
  [ "$cmd" = checkout ] || create=cC
  NEW_BRANCH=""
  for arg in "$@"; do
    if [ "$want" = 1 ]; then NEW_BRANCH="$arg"; created=1; want=0; continue; fi
    if [ "$rest" = 1 ]; then paths=1; continue; fi
    case "$arg" in
      --) rest=1 ;;
      --orphan|--create|--force-create) want=1 ;;
      --orphan=*|--create=*|--force-create=*) NEW_BRANCH="${arg#*=}"; created=1 ;;
      --detach) detach=1 ;;
      --track|--track=*) track=1 ;;
      -|[!-]*) pos+=("$arg") ;;
      --*) ;;
      *)
        # 結合した短いオプション(-qb など)。b / B(switch では c / C)以降はブランチの名前である。
        g="${arg#-}"
        while [ -n "$g" ]; do
          case "$g" in
            ["$create"]) want=1 ;;
            ["$create"]?*) NEW_BRANCH="${g:1}"; created=1; break ;;
            d*) detach=1 ;;
            t*) track=1 ;;
          esac
          g="${g:1}"
        done ;;
    esac
  done
  [ "$created" = 0 ] || return 0
  [ "$paths" = 0 ] || return 1
  [ "$detach" = 0 ] || return 0
  # ブランチ名のない checkout / switch と、<ツリー> <パス>... の形はブランチを変えない。
  [ "${#pos[@]}" = 1 ] || return 1
  arg="${pos[0]}"
  case "$arg" in
    HEAD|@) return 1 ;;
    -|@\{*|*'$'*|*'`'*) return 0 ;;
  esac
  if [ "$track" = 1 ]; then
    arg="${arg#refs/}"; arg="${arg#remotes/}"
    NEW_BRANCH="${arg#*/}"
    return 0
  fi
  if [ "$cmd" = checkout ] && ! git -C "$dir" show-ref --verify -q "refs/heads/$arg" 2>/dev/null; then
    # ブランチでないコミット(タグ、sha、origin/main など)は detached HEAD になる。
    if git -C "$dir" rev-parse -q --verify "$arg^{commit}" >/dev/null 2>&1; then return 0; fi
    if [ -e "$dir/$arg" ] || git -C "$dir" ls-files --error-unmatch -- "$arg" >/dev/null 2>&1; then return 1; fi
  fi
  NEW_BRANCH="$arg"
}

# git checkout / git switch の結果を BRANCH_REPOS と BRANCH_NAMES に記録する。
track_switch() {
  local dir repo k
  git_working_dir
  dir="$GIT_DIR_NOW"
  [ -n "$dir" ] || return 0
  repo=$(git -C "$dir" rev-parse --absolute-git-dir 2>/dev/null) || return 0
  branch_after_switch "$dir" "$@" || return 0
  # || の後のコマンドは実行されるとは限らないため、ブランチが変わるときは決められないものとする。
  if [ "$prev_sep" = '||' ]; then
    current_branch "$dir"
    [ "$BRANCH" = "$NEW_BRANCH" ] || NEW_BRANCH=""
  fi
  for ((k = 0; k < ${#BRANCH_REPOS[@]}; k++)); do
    if [ "${BRANCH_REPOS[k]}" = "$repo" ]; then BRANCH_NAMES[k]="$NEW_BRANCH"; return 0; fi
  done
  BRANCH_REPOS+=("$repo")
  BRANCH_NAMES+=("$NEW_BRANCH")
}

# refspec $1 が、現在ブランチの名前を出力する git のコマンド置換($(git branch --show-current) など)で書かれているか。
is_branch_subst() {
  local DST re='^(\$\(|`)[[:space:]]*git[[:space:]]+(branch[[:space:]]+--show-current|rev-parse[[:space:]]+--abbrev-ref[[:space:]]+(HEAD|@)|symbolic-ref[[:space:]]+(-q[[:space:]]+)?--short[[:space:]]+(-q[[:space:]]+)?HEAD)[[:space:]]*(2>[[:space:]]*/dev/null[[:space:]]*)?(\)|`)$'
  dst_branch "$1"
  [[ "$DST" =~ $re ]]
}

# git のディレクトリ $1 の現在ブランチへの push を判定する。
check_current_branch() {
  current_branch "$1"
  case "$BRANCH" in
    '') deny "$UNKNOWN_BRANCH_REASON" ;;
    main|develop) deny "現在のブランチ($BRANCH)への push は禁止です" ;;
    claude/active-work) deny "$LOCK_REASON" ;;
  esac
}

# $1 が残りの引数のいずれかの前方一致か(git は長いオプションの一意な省略形を受け付ける)。
abbrev_of() {
  local p="$1" full
  shift
  for full in "$@"; do
    if [ "${full#"$p"}" != "$full" ]; then return 0; fi
  done
  return 1
}

check_git_push() {
  local -a pos=()
  local delete=0 arg skip=0 r lopt grp
  for arg in "$@"; do
    if [ "$skip" = 1 ]; then skip=0; continue; fi
    case "$arg" in
      --) ;;
      -o|--push-option|--repo|--receive-pack|--exec) skip=1 ;;
      -o?*|--push-option=*|--repo=*|--receive-pack=*|--exec=*) ;;
      --*)
        # 曖昧な省略形(--f など)は git がエラーにするため、拒否側に倒しても害はない。
        lopt="${arg#--}"
        lopt="${lopt%%=*}"
        if abbrev_of "$lopt" force force-with-lease force-if-includes; then
          deny "force push は禁止です"; return
        fi
        if abbrev_of "$lopt" all branches mirror prune; then
          deny "git push $arg は全ブランチを対象とするため禁止です"; return
        fi
        if abbrev_of "$lopt" delete; then delete=1; fi ;;
      -*)
        # 結合した短いオプション(-vd、-uf など)。o 以降は -o の値である。
        grp="${arg#-}"
        if [[ "$grp" == *o* ]]; then
          [ -n "${grp#*o}" ] || skip=1
          grp="${grp%%o*}"
        fi
        if [[ "$grp" == *f* ]]; then
          deny "force push は禁止です"; return
        fi
        if [[ "$grp" == *d* ]]; then delete=1; fi ;;
      +*)
        deny "force push(+refspec)は禁止です"; return ;;
      *)
        pos+=("$arg")
        if is_protected_token "$arg"; then
          deny "main / develop への push は禁止です"; return
        fi
        if is_lock_token "$arg" || lock_glob_dst "$arg"; then
          deny "$LOCK_REASON"; return
        fi ;;
    esac
  done
  # リモート ref の削除はすべて拒否する。pos[0] は通常リポジトリだが、拒否側に倒すため 0 から見る。
  for ((r = 0; r < ${#pos[@]}; r++)); do
    if [ "$delete" = 1 ] || [[ "${pos[r]}" == :* ]]; then
      deny "リモート ref の削除は禁止です。ref の削除は人間が GitHub の UI から行ってください"; return
    fi
  done
  # refspec がないとき、または HEAD か @ があるときは、現在ブランチを確認する。
  # --repo を指定しても、git は位置引数があれば pos[0] をリポジトリとして使うため、refspec は pos[1] から見る(claude-dev-template#55)。
  local resolve=0
  [ "${#pos[@]}" -gt 1 ] || resolve=1
  for ((r = 1; r < ${#pos[@]}; r++)); do
    if [ "${pos[r]}" = HEAD ] || [ "${pos[r]}" = '@' ]; then
      resolve=1
    elif is_branch_subst "${pos[r]}"; then
      # 置換の中の git は、push の -C の値によらず、シェルのディレクトリで実行される。
      check_current_branch "$DIR"
      [ -z "$REASON" ] || return 0
    fi
  done
  if [ "$resolve" = 1 ]; then
    git_working_dir
    check_current_branch "$GIT_DIR_NOW"
  fi
}

check_jj_push() {
  local arg prev=""
  for arg in "$@"; do
    case "$arg" in
      --bookmark=*|-b=*|--revisions=*|-r=*|--named=*)
        if names_lock "${arg#*=}"; then deny "$LOCK_REASON"; return; fi ;;
      -b?*)
        if names_lock "${arg#-b}"; then deny "$LOCK_REASON"; return; fi ;;
      -r?*)
        if names_lock "${arg#-r}"; then deny "$LOCK_REASON"; return; fi ;;
    esac
    case "$prev" in
      -b|--bookmark|-r|--revisions|--named)
        if names_lock "$arg"; then deny "$LOCK_REASON"; return; fi ;;
    esac
    case "$arg" in
      --all|--tracked)
        deny "jj git push $arg は禁止です"; return ;;
      --bookmark=*|-b=*)
        if names_protected "${arg#*=}"; then deny "main / develop への push は禁止です"; return; fi ;;
      -b?*)
        if names_protected "${arg#-b}"; then deny "main / develop への push は禁止です"; return; fi ;;
      --revisions=*|-r=*)
        if names_protected "${arg#*=}"; then deny "main / develop を含む push は禁止です"; return; fi ;;
      -r?*)
        if names_protected "${arg#-r}"; then deny "main / develop を含む push は禁止です"; return; fi ;;
    esac
    case "$prev" in
      -b|--bookmark|-r|--revisions)
        if names_protected "$arg"; then deny "main / develop への push は禁止です"; return; fi ;;
    esac
    prev="$arg"
  done
}

parse_git() {
  local -a a=("$@")
  local m=${#a[@]} j=0
  GIT_CDIRS=()
  while [ "$j" -lt "$m" ]; do
    case "${a[j]}" in
      -C) GIT_CDIRS+=("${a[j+1]:-}"); j=$((j + 2)) ;;
      -c|--git-dir|--work-tree|--namespace|--super-prefix|--config-env) j=$((j + 2)) ;;
      -*) j=$((j + 1)) ;;
      *) break ;;
    esac
  done
  [ "$j" -lt "$m" ] || return 0
  case "${a[j]}" in
    push) check_git_push "${a[@]:j+1}" ;;
    checkout|switch) track_switch "${a[@]:j}" ;;
  esac
}

# gh のフィールド(-f / -F / --field / --raw-field)の値 key=value が branch=... なら、呼び出し元の parse_gh の
# branch と branch_set に記録する。
gh_field() {
  case "$1" in
    branch=*) branch="${1#branch=}"; branch_set=1 ;;
  esac
}

# gh のコマンドを判定する(PR のマージ、PR のブランチの更新、main / develop への API での書き込み)。
# 位置引数の 1 番目と 2 番目でサブコマンドを決める。
parse_gh() {
  local -a pos=()
  local arg skip=0 method="" fields=0 input=0 branch="" branch_set=0 all=""
  for arg in "$@"; do
    all+=" $arg"
    if [ "$skip" != 0 ]; then
      case "$skip" in
        method) method="$arg" ;;
        field) gh_field "$arg" ;;
      esac
      skip=0
      continue
    fi
    # -i(--include)は値を取らないため、後ろのオプションとまとめて書ける(-iXPUT、-iX PUT)。取り除いて判定する。
    while [[ "$arg" == -i?* ]]; do arg="-${arg#-i}"; done
    case "$arg" in
      -X|--method) skip=method ;;
      -X?*) method="${arg#-X}" ;;
      --method=*) method="${arg#*=}" ;;
      --input) fields=1; input=1; skip=1 ;;
      --input=*) fields=1; input=1 ;;
      -f|-F|--field|--raw-field) fields=1; skip=field ;;
      -f?*|-F?*) fields=1; gh_field "${arg#-?}" ;;
      --field=*|--raw-field=*) fields=1; gh_field "${arg#*=}" ;;
      -R|--repo|-H|--header|-q|--jq|-t|--template|--hostname|--cache|-p|--preview) skip=1 ;;
      -*) ;;
      *) pos+=("$arg") ;;
    esac
  done
  if [ "${pos[0]:-}" = "pr" ] && [ "${pos[1]:-}" = "merge" ]; then
    deny "$MERGE_REASON"; return
  fi
  if [ "${pos[0]:-}" = "pr" ] && [ "${pos[1]:-}" = "update-branch" ]; then
    deny "$UPDATE_BRANCH_REASON"; return
  fi
  [ "${pos[0]:-}" = "api" ] || return 0
  check_gh_api "${pos[1]:-}"
}

# gh api の呼び出しを、エンドポイント $1 と、呼び出し元の parse_gh が引数から集めた値で判定する。
#   method: 指定されたメソッド(なければ空)。fields: 1 なら既定のメソッドが POST になる。input: 1 なら --input がある。
#   branch、branch_set: フィールド branch の値と、その有無。all: 空白でつないだすべての引数。
check_gh_api() {
  local ep="$1"
  if [ "$ep" = "graphql" ] || [[ "$ep" == */graphql ]]; then
    case "$all" in
      *mergePullRequest*|*enablePullRequestAutoMerge*|*mergeBranch*) deny "$MERGE_REASON" ;;
    esac
    return
  fi
  ep="${ep%%[?#]*}"
  while [[ "$ep" == */ ]]; do ep="${ep%/}"; done
  if [[ "$ep" =~ (^|/)repos/[^/]+/[^/]+/merges$ ]]; then
    deny "$MERGE_REASON"; return
  fi
  if [ -z "$method" ]; then
    if [ "$fields" = 1 ]; then method=POST; else method=GET; fi
  fi
  # macOS の /bin/bash 3.2 は ${var^^} を使えないため、case で大文字と小文字を区別せずに比べる。
  case "$method" in
    [Gg][Ee][Tt]) return 0 ;;
  esac
  if [[ "$ep" =~ (^|/)repos/[^/]+/[^/]+/pulls/[^/]+/merge$ ]]; then
    deny "$MERGE_REASON"; return
  fi
  if [[ "$ep" =~ (^|/)pulls/[^/]+/ccr/auto_merge$ ]]; then
    # DELETE は auto-merge を外すだけなので許可する。
    case "$method" in
      [Dd][Ee][Ll][Ee][Tt][Ee]) return 0 ;;
    esac
    deny "$MERGE_REASON"; return
  fi
  if [[ "$ep" =~ (^|/)repos/[^/]+/[^/]+/pulls/[^/]+/update-branch$ ]]; then
    deny "$UPDATE_BRANCH_REASON"; return
  fi
  if [[ "$ep" =~ (^|/)repos/[^/]+/[^/]+/git/refs?(/|$) ]]; then
    deny "$API_WRITE_REASON"; return
  fi
  if [[ "$ep" =~ (^|/)repos/[^/]+/[^/]+/contents(/|$) ]]; then
    # branch がなければ GitHub はデフォルトブランチ(main)に書く。--input の本文は読まないため拒否側に倒す。
    if [ "$input" = 1 ] || [ "$branch_set" = 0 ]; then
      deny "$API_WRITE_REASON"; return
    fi
    branch="${branch#refs/heads/}"
    branch="${branch#heads/}"
    case "$branch" in
      ""|main|develop|claude/active-work) deny "$API_WRITE_REASON"; return ;;
    esac
  fi
}

parse_jj() {
  local -a a=("$@")
  local m=${#a[@]} j=0
  while [ "$j" -lt "$m" ]; do
    case "${a[j]}" in
      -R|--repository|--config|--config-toml|--config-file|--at-op|--at-operation|--color)
        j=$((j + 2)) ;;
      -*) j=$((j + 1)) ;;
      *) break ;;
    esac
  done
  if [ "$((j + 1))" -lt "$m" ] && [ "${a[j]}" = "git" ] && [ "${a[j+1]}" = "push" ]; then
    check_jj_push "${a[@]:j+2}"
  fi
}

# 短いオプションのまとまり $2(-nu など)が、値を次の引数に取るか。$1 は値を取るオプションの文字。
takes_next_value() {
  local g="${2#-}"
  while [ -n "$g" ]; do
    if [[ "$1" == *"${g:0:1}"* ]]; then [ "${#g}" = 1 ]; return; fi
    g="${g:1}"
  done
  return 1
}

# ほかのコマンドを実行するコマンド $1 のオプション $2 が、値を次の引数に取るか。
wrapper_option_takes_value() {
  local short="" long=""
  case "$1" in
    env) short=uCPLUa; long="unset chdir argv0" ;;
    sudo) short=ughpCDRTUrt; long="user group host prompt close-from chdir chroot command-timeout other-user role type" ;;
    exec) short=a ;;
    time) short=fo; long="format output" ;;
    timeout|gtimeout) short=ks; long="kill-after signal" ;;
    nice) short=n; long="adjustment" ;;
    ionice) short=cnpPu; long="class classdata pid pgid uid" ;;
    stdbuf) short=ioe; long="input output error" ;;
    xargs) short=InPLdasEJRS; long="arg-file delimiter max-args max-procs max-chars process-slot-var" ;;
  esac
  case "$2" in
    --*=*) return 1 ;;
    # shellcheck disable=SC2086
    --?*) [ -n "$long" ] && abbrev_of "${2#--}" $long ;;
    *) takes_next_value "$short" "$2" ;;
  esac
}

# 子のシェルで実行されるコマンドを、関数 $1 で判定する。中の cd の結果は、呼び出し元のディレクトリに及ばない。
in_subshell() {
  local d="$DIR" p="$PREV_DIR"
  "$@"
  DIR="$d"; PREV_DIR="$p"
}

# シェル(bash、sh など)の引数から -c のコマンドを探して判定する。コマンドは、すべてのオプションの後の
# 最初の引数である(bash -o pipefail -c "..."、bash -c -e "..." など)。
check_shell_command() {
  local -a a=("$@")
  local m=${#a[@]} k=0 g has_c=0
  while [ "$k" -lt "$m" ]; do
    case "${a[k]}" in
      -|--) k=$((k + 1)); break ;;
      --rcfile|--init-file) k=$((k + 2)) ;;
      --*) k=$((k + 1)) ;;
      [-+]*)
        g="${a[k]}"
        k=$((k + 1))
        if [[ "$g" == -*c* ]]; then has_c=1; fi
        # -o と -O(+o と +O)は、1 つごとに次の引数を値に取る。
        g="${g//[!oO]/}"
        k=$((k + ${#g})) ;;
      *) break ;;
    esac
  done
  [ "$has_c" = 1 ] && [ "$k" -lt "$m" ] || return 0
  # 引数のコマンド置換の出力はコマンドとして実行されるため、その中のヒアドキュメントの本文も判定する。
  if [[ "${a[k]}" == *'$('* || "${a[k]}" == *'`'* ]]; then
    in_subshell process_line_exec "${a[k]}" $((depth + 1))
  else
    in_subshell process_line "${a[k]}" $((depth + 1))
  fi
}

# シェルと source の引数のプロセス置換 <( ) を、その出力をコマンドとして実行するものとして判定する。
check_process_subst() {
  local w
  for w in "$@"; do
    case "$w" in
      '<('*) in_subshell process_line_exec "$w" $((depth + 1)) ;;
    esac
  done
}

# 1 セグメント(トークン配列)を判定する。第 1 引数は入れ子の深さ。
check_segment() {
  local depth="$1"; shift
  local -a t=("$@")
  local n=${#t[@]} i=0 w base wrap="" options=0 skip_duration=0 k
  SEG_SHELL=0
  local assign='^[A-Za-z_][A-Za-z0-9_]*=' split='^(-[iv0]*S|--split-string$|--split-string=)(.*)$'
  while [ "$i" -lt "$n" ]; do
    w="${t[i]}"; base="${w##*/}"
    if [[ "$w" =~ $assign ]]; then i=$((i + 1)); continue; fi
    case "$w" in
      '{'|'}'|'!'|if|then|do|else|elif|while|until) i=$((i + 1)); continue ;;
      function) i=$((i + 2)); continue ;;
    esac
    if [ "$options" = 1 ] && [[ "$w" == -* ]]; then
      if [ "$w" = -- ]; then
        options=0; i=$((i + 1))
      elif [ "$wrap" = env ] && [[ "$w" =~ $split ]]; then
        # env -S の値は、語に分けてから、後ろの引数とつないで実行される。
        w="${BASH_REMATCH[2]}"
        i=$((i + 1))
        if [ -z "$w" ]; then w="${t[i]:-}"; i=$((i + 1)); fi
        for ((k = i; k < n; k++)); do w+=" $(printf '%q' "${t[k]}")"; done
        process_line "env $w" $((depth + 1))
        return 0
      elif wrapper_option_takes_value "$wrap" "$w"; then
        i=$((i + 2))
      else
        i=$((i + 1))
      fi
      continue
    fi
    if [ "$skip_duration" = 1 ]; then skip_duration=0; options=0; i=$((i + 1)); continue; fi
    case "$base" in
      env|sudo|command|builtin|exec|time|nohup|busybox|nice|ionice|stdbuf|setsid|xargs|winpty)
        wrap="$base"; options=1; i=$((i + 1)); continue ;;
      timeout|gtimeout)
        # オプションの後の最初の引数は時間である。
        wrap="$base"; options=1; skip_duration=1; i=$((i + 1)); continue ;;
      coproc)
        # coproc NAME { ...; } の NAME を読み飛ばす。
        wrap="$base"; options=0
        if [ "${t[i+2]:-}" = '{' ]; then i=$((i + 2)); else i=$((i + 1)); fi
        continue ;;
    esac
    break
  done
  [ "$i" -lt "$n" ] || return 0
  base="${t[i]##*/}"
  local -a rest=("${t[@]:i+1}")
  case "$base" in
    git) parse_git ${rest[@]+"${rest[@]}"} ;;
    jj) parse_jj ${rest[@]+"${rest[@]}"} ;;
    gh) parse_gh ${rest[@]+"${rest[@]}"} ;;
    cd|pushd|popd)
      # シェルの組み込みコマンドとして実行されるときだけ、後のコマンドのディレクトリが変わる。
      case "$wrap" in
        ''|command|builtin|time) change_dir "$base" ${rest[@]+"${rest[@]}"} ;;
      esac ;;
    bash|sh|zsh|dash|ksh)
      check_shell_command ${rest[@]+"${rest[@]}"}
      check_process_subst ${rest[@]+"${rest[@]}"}
      # 先頭コマンドがシェルであることを呼び出し元に知らせる(標準入力のヒアドキュメントなどを実行するため)。
      SEG_SHELL=1 ;;
    eval)
      # eval の引数のヒアドキュメント(コマンド置換の中を含む)の本文はコマンドとして実行されうるため判定する。
      process_line_exec "${rest[*]:-}" $((depth + 1))
      SEG_SHELL=1 ;;
    source|.)
      check_process_subst ${rest[@]+"${rest[@]}"}
      # 引数によらず、標準入力のヒアドキュメントを実行しうるものとして扱う(拒否側に倒す)。
      SEG_SHELL=1 ;;
    'case') case_open=$((case_open + 1)) ;;
    'esac') case_open=$((case_open - 1)) ;;
  esac
}

# 読み終えた語を tok に加える。リダイレクトの対象の語は加えない(入力の対象は in_words に加える)。
flush_tok() {
  if [ "$has" = 1 ]; then
    case "$redir" in
      '') tok+=("$cur") ;;
      '<') in_words+=("$cur") ;;
    esac
    redir=""
  fi
  cur=""; has=0
}

# 区切り $1(; & | && || 改行 ( ) 、入力の終わりは空)で終わるセグメントを判定する。
end_seg() {
  local sep="$1" d="$DIR" p="$PREV_DIR" w
  flush_tok
  redir=""
  if [ "${#tok[@]}" -gt 0 ]; then
    SEG_SHELL=0
    check_segment "$depth" "${tok[@]}"
    if [ "$prev_sep" = '|' ] || [ "$sep" = '|' ]; then
      # パイプでつないだコマンドは子のシェルで実行される。
      DIR="$d"; PREV_DIR="$p"
    elif [ "$prev_sep" = '||' ] && [ "$DIR" != "$d" ]; then
      # || の後の cd は実行されるとは限らない。
      DIR=""
    fi
    if [ "$SEG_SHELL" = 1 ]; then
      line_shell=1
      # シェルが標準入力から読むヒアストリングとプロセス置換を判定する。
      for w in ${in_words[@]+"${in_words[@]}"}; do in_subshell process_line_exec "$w" $((depth + 1)); done
    fi
    prev_sep="$sep"
  elif [ "$sep" != $'\n' ] || [[ "$prev_sep" != '&&' && "$prev_sep" != '|'* ]]; then
    # && と || と | の直後の改行は、コマンドの並びを終えない。
    prev_sep="$sep"
  fi
  tok=(); in_words=()
  case "$sep" in
    '&')
      # & で終わる並び(a && b & など)は子のシェルで実行される。
      DIR="$list_dir" ;;
    ';'|$'\n'|'(') list_dir="$DIR" ;;
  esac
}

# (( の次からの文字列 $1 が算術式か。bash と同じく、中の括弧の対応を取った後の最初の ) の直後が ) なら算術式、
# そうでなければ ( で始まるサブシェルの入れ子とする。
is_arith() {
  local s="$1" k open=1 L=${#1}
  for ((k = 0; k < L; k++)); do
    case "${s:k:1}" in
      '(') open=$((open + 1)) ;;
      ')')
        open=$((open - 1))
        if [ "$open" = 0 ]; then [ "${s:k+1:1}" = ')' ]; return; fi ;;
    esac
  done
}

# 置換 $( )、<( )、>( ) の開きの括弧の次からの文字列 $1 を判定する。対応する ) までの長さ(その ) を含む)を
# SUBST_LEN に設定する。見つからないときは 0 にし、それ以降は入れ子を追跡しない。
judge_subst() {
  SUBST_LEN=0
  [ "$SUBST_OFF" = 0 ] && [ "$SUBST_NEST" -lt 20 ] || return 0
  SUBST_NEST=$((SUBST_NEST + 1))
  in_subshell process_line "$1" "$2" 1
  SUBST_NEST=$((SUBST_NEST - 1))
  [ "$SUBST_LEN" -gt 0 ] || SUBST_OFF=1
}

# 開きの ` の次からの文字列 $1 から、` ` の中身(\`、\\、\$ のエスケープを外したもの)を BT_INNER に、閉じの ` までの
# 長さ(その ` を含む)を BT_LEN に設定する。閉じていなければ BT_LEN を 0 にする。$2 が " なら \" も外す。
read_backtick() {
  local s="$1" k L=${#1} ch
  BT_INNER=""; BT_LEN=0
  for ((k = 0; k < L; k++)); do
    ch="${s:k:1}"
    if [ "$ch" = '`' ]; then BT_LEN=$((k + 1)); return 0; fi
    if [ "$ch" = '\' ]; then
      case "${s:k+1:1}" in
        '`'|'\'|'$') k=$((k + 1)); ch="${s:k:1}" ;;
        '"') if [ "$2" = '"' ]; then k=$((k + 1)); ch='"'; fi ;;
      esac
    fi
    BT_INNER+="$ch"
  done
}

# 呼び出し元の process_line の位置 i が置換の始まりなら、中身を判定し、置換の全体を語 cur に加え、i を置換の最後の文字に
# 進める。置換でないとき、または閉じていないときは 1 を返し、何も変えない。
take_subst() {
  local len
  case "$c${line:i+1:1}" in
    '$('|'<('|'>(')
      if [ "$c" = '$' ] && [ "${line:i+2:1}" = '(' ] && is_arith "${line:i+3}"; then return 1; fi
      judge_subst "${line:i+2}" "$depth"
      [ "$SUBST_LEN" -gt 0 ] || return 1
      len=$((SUBST_LEN + 2)) ;;
    '`'*)
      read_backtick "${line:i+1}" "$q"
      [ "$BT_LEN" -gt 0 ] || return 1
      len=$((BT_LEN + 1))
      in_subshell process_line "$BT_INNER" "$depth" ;;
    *) return 1 ;;
  esac
  cur+="${line:i:len}"; has=1
  i=$((i + len - 1))
}

# 区切り語を引用しないヒアドキュメントの本文 $1 から、コマンド置換 $( ) と ` ` の中身を取り出して判定する
# (bash は本文を展開するため)。\ の次の文字はエスケープとして読み飛ばす。閉じていなければ本文の終わりまでを中身とする。
check_heredoc_subst() {
  local s="$1" d="$2" k=0 L=${#1}
  while [ "$k" -lt "$L" ]; do
    [ -z "$REASON" ] || return 0
    case "${s:k:1}" in
      '\') k=$((k + 1)) ;;
      '$')
        if [ "${s:k+1:1}" = '(' ] && ! { [ "${s:k+2:1}" = '(' ] && is_arith "${s:k+3}"; }; then
          judge_subst "${s:k+2}" "$d"
          if [ "$SUBST_LEN" = 0 ]; then
            in_subshell process_line "${s:k+2}" "$d"
            return 0
          fi
          k=$((k + SUBST_LEN + 1))
        fi ;;
      '`')
        read_backtick "${s:k+1}" ''
        in_subshell process_line "$BT_INNER" "$d"
        [ "$BT_LEN" -gt 0 ] || return 0
        k=$((k + BT_LEN)) ;;
    esac
    k=$((k + 1))
  done
}

# ヒアドキュメントの区切り語を読む。$1 は << の直後の位置。HD_WORD(引用符とバックスラッシュを
# 取り除いた語)と HD_END(語の直後の位置)を設定する。<<- のときは HD_TABS=1 にする。
# 語が引用符またはバックスラッシュを含むときは HD_QUOTED=1 にする(本文の行継続を連結しない)。
read_heredoc_word() {
  local line="$1" p="$2" n=${#1} hq="" hc
  HD_WORD=""; HD_TABS=0; HD_QUOTED=0
  if [ "${line:p:1}" = "-" ]; then HD_TABS=1; p=$((p + 1)); fi
  while [ "$p" -lt "$n" ] && { [ "${line:p:1}" = ' ' ] || [ "${line:p:1}" = $'\t' ]; }; do
    p=$((p + 1))
  done
  for ((; p < n; p++)); do
    hc="${line:p:1}"
    if [ -n "$hq" ]; then
      if [ "$hc" = "$hq" ]; then hq=""; else HD_WORD+="$hc"; fi
      continue
    fi
    case "$hc" in
      "'"|'"') hq="$hc"; HD_QUOTED=1 ;;
      '\')
        # バックスラッシュ + 改行は行継続として取り除く(<<E\ + 改行 + OF の区切り語は EOF)。
        p=$((p + 1))
        if [ "${line:p:1}" != $'\n' ]; then HD_WORD+="${line:p:1}"; HD_QUOTED=1; fi ;;
      ' '|$'\t'|$'\n'|';'|'&'|'|'|'('|')'|'<'|'>'|'`') break ;;
      *) HD_WORD+="$hc" ;;
    esac
  done
  HD_END=$p
}

# 開始行で記録したヒアドキュメント(呼び出し元の process_line の hd_words、hd_tabs、hd_quoted、hd_dirs)の本文を順に読み飛ばす。
# 呼び出したときの i は開始行を終える改行の位置で、戻るときは最後の終端行を終える改行の位置に進める
# (ヒアドキュメントがなければ変えない)。
# 区切り語を引用しない本文のコマンド置換は判定する。$1 が 1 のときは、本文をシェルが実行するため、本文のコマンドも判定する。
# それらを拒否したとき(REASON が空でないとき)は i を進めずに戻る。
skip_heredoc_bodies() {
  local exec="$1" h p=$((i + 1)) start body bl bs next hd_body word tail d
  for ((h = 0; h < ${#hd_words[@]}; h++)); do
    hd_body=""; word="${hd_words[h]}"; tail=0
    while [ "$p" -lt "$n" ]; do
      start=$p
      body="${line:p}"
      bl="${body%%$'\n'*}"
      p=$((p + ${#bl} + 1))
      if [ "${hd_tabs[h]}" = 1 ]; then
        while [ "${bl:0:1}" = $'\t' ]; do bl="${bl:1}"; start=$((start + 1)); done
      fi
      # 置換の中では、終端の語の直後の ) も本文を終える(bash と同じ)。
      if [ "$sub" = 1 ] && [[ "$bl" == "$word)"* ]]; then
        tail=1; p=$((start + ${#word}))
        break
      fi
      # 区切り語を引用しないときは、行末の奇数個のバックスラッシュ + 改行を次の行と連結する。
      # 連結した行の先頭のタブは <<- でも取り除かない(bash と同じ)。
      if [ "${hd_quoted[h]}" = 0 ]; then
        while [ "$p" -le "$n" ]; do
          bs="${bl%"${bl##*[!\\]}"}"
          bs="${bl:${#bs}}"
          [ $(( ${#bs} % 2 )) = 1 ] && [ "$p" -lt "$n" ] || break
          body="${line:p}"
          next="${body%%$'\n'*}"
          p=$((p + ${#next} + 1))
          bl="${bl%\\}$next"
        done
      fi
      [ "$bl" != "$word" ] || break
      hd_body+="$bl"$'\n'
    done
    # 本文は、ヒアドキュメントを書いたコマンドを実行するディレクトリで判定する。
    d="$DIR"; DIR="${hd_dirs[h]}"
    if [ "${hd_quoted[h]}" = 0 ] && [[ "$hd_body" == *'$('* || "$hd_body" == *'`'* ]]; then
      check_heredoc_subst "$hd_body" "$depth"
    fi
    if [ "$exec" = 1 ] && [ -z "$REASON" ]; then
      if [ "${hd_quoted[h]}" = 0 ]; then
        # シェルへ渡る本文では、エスケープ \$、\`、\\ の \ が取り除かれている。
        hd_body="${hd_body//'\\\\'/$'\001'}"
        hd_body="${hd_body//'\$'/$}"
        hd_body="${hd_body//'\`'/\`}"
        hd_body="${hd_body//$'\001'/\\}"
      fi
      in_subshell process_line "$hd_body" "$depth"
    fi
    DIR="$d"
    [ -z "$REASON" ] || return 0
    [ "$tail" = 0 ] || break
  done
  hd_words=(); hd_tabs=(); hd_quoted=(); hd_dirs=()
  i=$((p - 1))
}

# process_line と同じ判定を、ヒアドキュメントの本文もコマンドとして判定する状態(HD_EXEC=1)で行う。
process_line_exec() {
  local old_exec="$HD_EXEC"
  HD_EXEC=1
  process_line "$1" "$2"
  HD_EXEC="$old_exec"
}

# コマンド $1 を、引用符・エスケープを考慮して分割して判定する。引用符そのものは取り除く(ma""in は main になる)。
# $2 は入れ子の深さ。$3 が 1 のときは、置換の中身として判定し、対応する ) で終えて、そこまでの長さを SUBST_LEN に設定する。
# ヒアドキュメント(<< / <<-)は区切り語を記録し、その行を終える改行の後から終端行までの本文を
# 判定の対象から外す(本文はコマンドではなく入力の文字列であるため)。1 行に複数あれば順に読み飛ばす。
# 終端行が無ければ残りすべてを本文とする(bash と同じ)。引用符の中の <<、ヒアストリング <<<、
# 算術式 (( )) の中の << はヒアドキュメントとして扱わない。
# 語の先頭の #(入力の先頭、空白、; & | ( 改行の直後)から行末まではコメントとして読み飛ばす。
# 語の途中の #(a#b、${#x}、$#、$(true)#x、`true`#x)はコメントではない。
# 行継続(バックスラッシュ + 改行)は取り除いて前後をつなぐ。ヒアドキュメントの本文では、区切り語を
# 引用したときは連結せず、引用しないときは終端と比べる前に連結する(bash と同じ)。
# 例外: 開始行のどれかのセグメントの先頭コマンドがシェル(bash <<EOF、cat <<EOF | bash など)のときは、
# 本文を独立したコマンドの並びとして判定する。区切り語を引用しない本文のコマンド置換は判定する。
process_line() {
  local line="$1" depth="${2:-0}" sub="${3:-0}"
  [ "$depth" -le 3 ] || return 0
  local -a tok=() in_words=() hd_words=() hd_tabs=() hd_quoted=() hd_dirs=()
  # 開いている ( ごとに、閉じた後に戻す値を置く。
  local -a paren_dir=() paren_prev=() paren_list=() paren_case=()
  local cur="" has=0 q="" c nx i n=${#line} arith=0 apd=0 gl=0 line_shell=0 body bl
  local redir="" prev_sep="" list_dir="$DIR" parens=0 case_open=0 case_base=0 fd='^([0-9]+|\{[A-Za-z_][A-Za-z0-9_]*\})$'
  local HD_WORD HD_TABS HD_QUOTED HD_END
  for ((i = 0; i < n; i++)); do
    [ -z "$REASON" ] || return 0
    c="${line:i:1}"
    if [ "$q" = "'" ]; then
      # 単一引用符の中のバックスラッシュ + 改行は、bash では文字のままだが、拒否側に倒すため連結する。
      if [ "$c" = "'" ]; then
        q=""
      elif [ "$c" = '\' ] && [ "${line:i+1:1}" = $'\n' ]; then
        i=$((i + 1))
      else
        cur+="$c"
      fi
    elif [ "$q" = '"' ]; then
      case "$c" in
        '"') q="" ;;
        '\')
          nx="${line:i+1:1}"
          case "$nx" in
            '"'|'\'|'$'|'`') cur+="$nx"; i=$((i + 1)) ;;
            $'\n') i=$((i + 1)) ;;
            *) cur+='\' ;;
          esac ;;
        '$'|'`') take_subst || cur+="$c" ;;
        *) cur+="$c" ;;
      esac
    else
      case "$c" in
        "'") q="'"; has=1 ;;
        '"') q='"'; has=1 ;;
        '\')
          if [ "$((i + 1))" -lt "$n" ]; then
            i=$((i + 1)); nx="${line:i:1}"
            if [ "$nx" != $'\n' ]; then cur+="$nx"; has=1; fi
          fi ;;
        ' '|$'\t') flush_tok; gl=0 ;;
        '#')
          # gl=1 は直前が ) であることを示す。その # は語の途中である。
          if [ "$has" = 0 ] && [ "$gl" = 0 ]; then
            # 語の先頭の # はコメント。次の改行の直前まで読み飛ばす(改行は下の $'\n' で扱う)。
            body="${line:i}"
            bl="${body%%$'\n'*}"
            i=$((i + ${#bl} - 1))
          else
            cur+="$c"
          fi ;;
        '$') take_subst || { cur+="$c"; has=1; } ;;
        '`')
          # 閉じていない ` は区切りとして扱う。
          take_subst || end_seg ';' ;;
        '<'|'>')
          if [ "$arith" = 1 ]; then
            cur+="$c"; has=1
          elif [ "${line:i+1:1}" = '(' ]; then
            take_subst || { cur+="$c"; has=1; }
          else
            # リダイレクト。演算子の前の fd の指定(2>、{fd}>)と、対象の語は、コマンドの引数に含めない。
            if [ "$redir" = "" ] && [[ "$cur" =~ $fd ]]; then cur=""; has=0; fi
            flush_tok
            nx="${line:i+1:2}"
            if [ "$c$nx" = '<<<' ]; then
              redir='<'; i=$((i + 2))
            elif [ "$c${nx:0:1}" = '<<' ]; then
              # ヒアドキュメント。
              read_heredoc_word "$line" $((i + 2))
              hd_words+=("$HD_WORD"); hd_tabs+=("$HD_TABS"); hd_quoted+=("$HD_QUOTED"); hd_dirs+=("$DIR")
              i=$((HD_END - 1))
            else
              redir="$c"
              case "$c${nx:0:1}" in
                '<&'|'<>'|'>>'|'>&'|'>|') redir='>'; i=$((i + 1)) ;;
              esac
            fi
          fi ;;
        '(')
          # 算術式 (( )) の中では括弧の数(apd)を数え、対応する )) で算術式を閉じる。
          gl=0
          if [ "$arith" = 1 ]; then
            apd=$((apd + 1)); end_seg ';'
          elif [ "${line:i+1:1}" = '(' ] && is_arith "${line:i+2}"; then
            arith=1; apd=0; i=$((i + 1)); end_seg ';'
          else
            end_seg '('
            paren_dir[parens]="$DIR"; paren_prev[parens]="$PREV_DIR"; paren_list[parens]="$list_dir"
            paren_case[parens]="$case_base"; case_base="$case_open"
            parens=$((parens + 1))
          fi ;;
        ')')
          if [ "$arith" = 1 ]; then
            if [ "$apd" -gt 0 ]; then
              apd=$((apd - 1))
            elif [ "${line:i+1:1}" = ')' ]; then
              arith=0; i=$((i + 1))
            fi
            end_seg ';'
          else
            end_seg ')'
            if [ "$case_open" -gt "$case_base" ]; then
              # case のパターンの終わり。
              :
            elif [ "$parens" -gt 0 ]; then
              # サブシェルの中の cd は、その外に及ばない。
              parens=$((parens - 1))
              DIR="${paren_dir[parens]}"; PREV_DIR="${paren_prev[parens]}"; list_dir="${paren_list[parens]}"
              case_base="${paren_case[parens]}"
            elif [ "$sub" = 1 ]; then
              SUBST_LEN=$((i + 1))
              return 0
            fi
          fi
          gl=1 ;;
        $'\n')
          end_seg "$c"
          gl=0
          # 開始行にシェルがあれば、本文をシェルが実行する。
          [ "$HD_EXEC" = 0 ] || line_shell=1
          skip_heredoc_bodies "$line_shell"
          line_shell=0 ;;
        ';') end_seg ';'; gl=0 ;;
        '&'|'|')
          gl=0
          nx="${line:i+1:1}"
          if [ "$c$nx" = '&>' ]; then
            # &> と &>>。
            flush_tok
            redir='>'; i=$((i + 1))
            [ "${line:i+1:1}" != '>' ] || i=$((i + 1))
          elif [ "$c" = "$nx" ]; then
            i=$((i + 1)); end_seg "$c$c"
          else
            [ "$c$nx" != '|&' ] || i=$((i + 1))
            end_seg "$c"
          fi ;;
        *) cur+="$c"; has=1 ;;
      esac
    fi
  done
  end_seg ''
  # 置換の中を判定しているときは、対応する ) が見つからなかったことを知らせる。
  [ "$sub" = 0 ] || SUBST_LEN=0
}

process_line "$COMMAND" 0

if [ -n "$REASON" ]; then
  if [ "$REASON" = "$LOCK_REASON" ] || [ "$REASON" = "$MERGE_REASON" ]; then
    MSG="$REASON。"
  else
    MSG="${REASON}。main / develop への直接 push と force push は行いません。作業ブランチ(claude/<issue-number>-<slug>)を push し、develop 宛の PR を作成してください。"
  fi
  jq -n --arg r "$MSG" '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}'
fi
exit 0
