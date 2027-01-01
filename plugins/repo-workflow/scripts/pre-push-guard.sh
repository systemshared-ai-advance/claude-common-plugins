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
#     先頭コマンドだけを見る。先頭の VAR=val と VAR+=val、シェルの語({ } ! if then do else elif while until function)、
#     ほかのコマンドを実行するコマンド(env / sudo / command / builtin / exec / time / nohup / busybox / timeout / gtimeout /
#     nice / ionice / stdbuf / setsid / xargs / coproc / winpty)とそのオプションは読み飛ばす。
#     パスと拡張子 .exe を除いた名前で比較する(/usr/bin/git も C:\...\git.exe も git)。
#   - コマンドの名前の位置にある置換と変数は、空の文字列になりうるため、ないものとして後の語もコマンドとして判定する
#     ($(true) git push、$EMPTY git push、$(true)git push)。引用符の中にあるものも同じ(拒否側に倒す)。
#   - リダイレクト(2>/dev/null、2>&1、&>log など)は、語の途中と先頭にあるものを含めて、引数から取り除く。
#   - bash / sh / zsh / dash / ksh の -c の引数、env -S の値、eval の引数は、入れ子として 3 段まで再判定する。
#   - $'...' は \' と \n などを置き換えた文字列、${...} は対応する } までを 1 つの語の一部として扱う。
#     (\x61、\141、\u0061 のように文字を番号で書いたものは置き換えない。)
#   - 置換($( )、` `、<( )、>( )、bash 5.3 の ${ コマンド; } と ${| コマンド; })の中身は、二重引用符の中にあるものを含めて判定する。置換の全体は、それを書いた
#     コマンドの引数の一部として扱う。
#   - ヒアドキュメント(<< / <<-)の本文の行は判定しない。終端行の後の行と、開始行の後続のコマンドは判定する。
#     ただし開始行にシェル(bash <<EOF、cat <<EOF | bash など)があれば本文を判定し、区切り語を引用しない
#     本文のコマンド置換 $( ) と ` ` の中身は、入れ子として判定する。
#     シェル(bash / sh / zsh / dash / ksh、busybox 経由を含む)、source、.、eval は本文を実行しうるものとして扱う。
#     これらに渡すヒアストリング(<<<)も判定する。
#   - git: グローバルオプション(-C, -c, --git-dir など)を読み飛ばし、サブコマンドが push のときだけ判定する。
#   - git push の拒否: --force 系 / +refspec / --all(--branches) / --mirror / --prune / main・develop への refspec
#     (heads/main、refs/heads/main、ブレース展開 {main,x}、引用符分断 ma""in、宛先の * が一致する refs/heads/m* を含む)。
#     長いオプションは省略形(--mir、--force-w など)も、短いオプションは結合(-uf、-vd など)も判定する。
#   - refspec のない push と、refspec に HEAD / @(現在ブランチの名前を出力する $(git branch --show-current) などを含む)が
#     ある push は、現在ブランチが main / develop / claude/active-work なら拒否する。現在ブランチを決められないとき
#     (ディレクトリがない、変数などのためにパスが分からない、git リポジトリでない、detached HEAD)も拒否する(claude-common-plugins#25)。
#     ブランチの名前を書いた push(git push origin <ブランチの名前>)は、現在ブランチによらず名前だけで判定する。
#   - 現在ブランチを調べるディレクトリは、入力 JSON の cwd(無ければ .)に、同じコマンドのそれより前の cd / pushd / popd と、
#     git -C の値を順に適用したもの。パスの先頭の ~ と $HOME と $(git rev-parse --show-toplevel) は置き換え、C:/ や C:\ で始まるパスは絶対パスとして扱う。
#     サブシェル ( )、置換、パイプの中、& で終わる並び、シェルの -c の中の cd は、その外に及ばない(複合コマンド
#     { }、if、for、while、until、select、case をつないだものも同じ)。
#   - 同じコマンドのそれより前の git checkout / git switch による、ブランチの切り替えと作成を反映する。- と @{-1} は、
#     直前のブランチに戻るものとして扱う。checkout の -p と --pathspec-from-file は、ブランチを変えない。
#   - cd と切り替えが実行されないか失敗するかもしれないときは、実行された後と、されなかったときの両方のディレクトリとブランチで
#     判定し、どちらかが拒否の対象なら拒否する。&& と || でつないだもの、if、for、while、until、case の分岐、関数の本体を、
#     成功したときと失敗したときに分けて追う(git switch x && git push は x だけ、git switch x; git push は、x と元のブランチの
#     両方で判定する)。|| exit は、失敗したときに後が実行されないものとして扱う。まだないブランチを現在のコミットから作るだけの
#     git checkout -b / git switch -c(開始点の指定がないか HEAD のもの)と、あるディレクトリへの cd は、成功するものとして扱う。
#     exit の後などの、実行されないと読んだ push も、ブランチの名前を書いていなければ、読み違えに備えて拒否する。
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
#   - ループの本体は 1 回だけ実行するものとして扱う(2 回目の始まりの状態は反映しない)。break、continue、return の後も、
#     続くときの状態を残す。set -e と、呼び出した関数の中の exit で終わることは反映しない(git switch x || die の後は、
#     失敗したときも続くものとして扱う)。
#   - ( ) と bash -c の中の exit は、終了コードによらず、成功と失敗のどちらにもなりうるものとして扱う
#     ((git switch x || exit 1) && git push は、元のブランチでも判定する)。
#   - 1 つのコマンドの中で、とりうる状態(ディレクトリとブランチの組)が 16 を超えると「決められない」になる。
#   - パイプと & で同時に動くコマンドも、書いた順に実行するものとして扱う(git push | git checkout main など、
#     実行の順序で結果が変わるものは判定できない)。
#   - 関数の本体の cd と切り替えは、定義した所で実行されたときと、されなかったときの両方で判定する(呼び出しは追わない)。
#   - 同じコマンドの中で作るディレクトリ(git worktree add、git clone など)への cd、pushd の前の popd、+N / -N / -n を付けた
#     pushd と popd、@{-2} より前のブランチへの切り替えの後は「決められない」になる。
#   - 関数の中の push は、関数を定義した所のディレクトリとブランチで判定する(呼び出す所では判定しない)。
#   - git branch -m、gh pr checkout、git rebase など、checkout と switch のほかの操作による現在ブランチの変化と、
#     env -C、sudo -D、--git-dir、GIT_DIR は反映しない。push.default や remote.pushDefault などの git 設定は考慮しない。
#
# 既知の制限(コマンドの分割):
#   - (true)#x の # は bash ではコメントだが、本スクリプトは語の途中として扱い、後続を判定する(拒否側に倒す)。
#   - 先頭コマンドの前に読み飛ばすのは「判定の概要」に挙げた語だけである。ほかのコマンドを介した実行(flock、watch、
#     find -exec など)は判定しない。xargs が標準入力から加える引数は分からない。
#   - シェルに渡しても、echo や printf が出力する文字列(echo '...' | bash、bash <(echo '...') など)と、trap の引数は判定しない。
#   - 古い書き方の算術式 $[ ] の中の << は、ヒアドキュメントの始まりとして扱う。
#   - git、gh、jj とサブコマンドの間にある、空の文字列になりうる置換と変数(git $(true) push、git $OPTS push)は読み飛ばさない。
#   - 対応する ) が見つからない置換があると、それより後の置換は中身を分けずに判定する。二重引用符の中の置換は判定しない。
#   - ${変数:-値} の値は文字列として扱う。値を展開した結果をシェルに渡すもの(bash -c "... ${v:-a; git push}" など)は判定しない。
#   - git push と jj git push で判定するのは「判定の概要」に挙げたオプションと refspec だけである。refspec を変数や、
#     上に挙げたもののほかの置換で書いたものは、値が分からないため許可する。git checkout -b "$B" と
#     git checkout -B "claude/$N" のように変数で書いた名前のブランチへの push も同じ(claude/active-work になる場合を含む)。
#   - refspec のない git push --tags はタグだけを push するが、refspec のない push として、現在ブランチで判定する。
#
# 既知の制限(ヒアドキュメント):
#   - xargs / ssh などは本文を入力として受け取るが、ローカルでは実行しないため許可する(意図した動作)。
#   - 上記以外で本文を実行するコマンド(python -c 'exec(input())'、perl など)は検出しない。
#   - 本文がシェルへ渡るかは開始行のセグメントだけで判定する(cat <<EOF | の次の行のシェルと、exec 0<&3 のような
#     fd の付け替えは追跡しない)。
#   - 開始行の後ろにある、ブランチの名前を書かない push は、本文の中の切り替えの後の状態でも判定する。git -C を付けた push も
#     シェルのディレクトリで調べるため、拒否しすぎることがある。
#   - 行継続(行末の \)の次の行にある終端の語のうち、<<- の先頭のタブの後にあるものと、置換の中で直後に ) があるものは、
#     終端として読まない。行末の CR は、\ の後のものを含めて取り除いてから読む。
#
# 既知の制限(gh): 次は検出しない。
#   - gh の別名(gh alias)と、gh 以外の HTTP クライアント(curl など)。
#   - GraphQL の問い合わせをファイルで渡すもの(-F query=@file、--input file)。ファイルの中身は読まない。
#   - 上に挙げたもののほかの GraphQL の mutation と REST のエンドポイント。repos/<owner>/<repo>/ を含まないパス
#     (変数で組み立てたものなど)も検出しない(pulls/<n>/ccr/auto_merge を除く)。
#   - xargs など、引数を別のコマンドに渡して gh を実行するもの。
#   - エンドポイントの大文字(Repos/...)や .. を含むパス、URL エンコードしたパス。
set -uo pipefail
# 判定に使う文字は ASCII だけなので、バイト単位で扱う(長いコマンドで、文字を数える時間を減らす)。
LC_ALL=C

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

# 拒否する操作の語がどれもないコマンドは、判定せずに許可する(長いコマンドに時間をかけないため)。
# 引用符などで分けて書いた語(pu""sh)も見つけるため、引用符、バックスラッシュ、$、改行を取り除いて調べる。
WORDS=$(printf '%s' "$COMMAND" | tr -d "\"'\\\\\$\n") || WORDS="$COMMAND"
case "$WORDS" in
  *push*|*merge*|*update-branch*|*api*) ;;
  *) exit 0 ;;
esac

REASON=""
GIT_CDIRS=()
# 状態: コマンドが実行されるときの、ディレクトリと現在ブランチの組。前のコマンドが失敗するか実行されないかもしれないときは
# 2 つ以上になり、ブランチの名前を書かない push は、どれか 1 つでも拒否の対象になれば拒否する。
# 状態の集合は、SEP_WORLD で終わる文字列をつないだもの(空は、そこが実行されないことを表す)。1 つの状態は、次の 4 つを
# SEP_FIELD でつないだものである。load_world が取り出す。
#   DIR、PREV_DIR、DIR_STACK: 現在のディレクトリ、cd - の行き先、pushd で積んだディレクトリ(新しい順に、改行で終える)。
#     空は「決められない」を表す。
#   BRANCHES: 同じコマンドの中の git checkout / git switch で変わった現在ブランチ。作業ツリーごとに 1 行で、git ディレクトリ、
#     現在のブランチ、直前のブランチをタブで区切る(空のブランチは「決められない」を表す)。* は、どれも決められないことを表す。
SEP_FIELD=$'\034'
SEP_WORLD=$'\036'
WORLDS="$CWD$SEP_FIELD$SEP_FIELD$SEP_FIELD$SEP_WORLD"
DIR=""; PREV_DIR=""; DIR_STACK=""; BRANCHES=""
# 最後のコマンドが失敗したときの状態の集合。SPLIT が 0 のときは、成功しても失敗しても WORLDS である。SURE が 1 のときは、
# 失敗するとは考えにくい(新しいブランチの作成)ため、|| の後だけで使う。
FAILED=""
SPLIT=0
SURE=0
# 置換 $( ) などの入れ子の深さと、対応する ) を見つけられなかったために入れ子の追跡をやめたかどうか。
SUBST_NEST=0
SUBST_OFF=0
# 1 のとき、ヒアドキュメントの本文をコマンドとして判定する(eval の引数と、コマンド置換を含むシェル -c の引数の中)。
HD_EXEC=0
# 現在のブランチへの push を判定した回数(ヒアドキュメントの開始行の後ろに push があったかを調べるため)。
NAMELESS=0

deny() {
  REASON="$1"
}

# 状態 $1 を DIR、PREV_DIR、DIR_STACK、BRANCHES に取り出す。
load_world() {
  local w="${1%"$SEP_WORLD"}"
  DIR="${w%%"$SEP_FIELD"*}"; w="${w#*"$SEP_FIELD"}"
  PREV_DIR="${w%%"$SEP_FIELD"*}"; w="${w#*"$SEP_FIELD"}"
  DIR_STACK="${w%%"$SEP_FIELD"*}"; BRANCHES="${w#*"$SEP_FIELD"}"
}

# 状態の集合 $1 と $2 を合わせて UNION に設定する。16 を超えたら、何も決められない 1 つの状態にする。
union() {
  local r="$2" w count=0
  UNION="${1:-$2}"
  [ -n "$1" ] && [ -n "$2" ] && [ "$1" != "$2" ] || return 0
  while [ -n "$r" ]; do
    w="${r%%"$SEP_WORLD"*}$SEP_WORLD"
    r="${r#*"$SEP_WORLD"}"
    case "$SEP_WORLD$UNION" in
      *"$SEP_WORLD$w"*) ;;
      *) UNION+="$w" ;;
    esac
  done
  # bash 3.2 の ${変数//パターン/} は長い文字列で遅いため、1 つずつ数える。
  r="$UNION"
  while [ -n "$r" ]; do count=$((count + 1)); r="${r#*"$SEP_WORLD"}"; done
  [ "$count" -le 16 ] || UNION="$SEP_FIELD$SEP_FIELD$SEP_FIELD*$SEP_WORLD"
}

# 取り出した状態を、状態の集合 $1 に加えて UNION に設定する。
add_loaded() {
  union "$1" "$DIR$SEP_FIELD$PREV_DIR$SEP_FIELD$DIR_STACK$SEP_FIELD$BRANCHES$SEP_WORLD"
}

# 状態の集合 $2 の現在ブランチと、$1 のディレクトリを組み合わせて UNION に設定する。
with_dirs() {
  local r="$2" b branches out=""
  while [ -n "$r" ]; do
    load_world "${r%%"$SEP_WORLD"*}"; branches="$BRANCHES"
    r="${r#*"$SEP_WORLD"}"
    b="$1"
    while [ -n "$b" ]; do
      load_world "${b%%"$SEP_WORLD"*}"; BRANCHES="$branches"
      b="${b#*"$SEP_WORLD"}"
      add_loaded "$out"; out="$UNION"
    done
  done
  UNION="$out"
}

# 子のシェルで実行したものの後で、ディレクトリだけを $1(実行する前の状態の集合)に戻す。
restore_dirs() {
  if [ "$WORLDS" != "$1" ]; then with_dirs "$1" "$WORLDS"; WORLDS="$UNION"; fi
  if [ "$SPLIT" = 1 ] && [ "$FAILED" != "$1" ]; then with_dirs "$1" "$FAILED"; FAILED="$UNION"; fi
}

# 最後のコマンドが成功したか失敗したかを区別しない状態にする。
merge_status() {
  if [ "$SPLIT" = 1 ] && [ "$SURE" = 0 ]; then union "$WORLDS" "$FAILED"; WORLDS="$UNION"; fi
  FAILED=""; SPLIT=0; SURE=0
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
# 入れ子と、2 つ以上のブレースは、合わせて 3 つまで展開する($3 は展開した数)。
any_brace_element() {
  local pred="$1" tok="$2" count="${3:-0}" re='^(.*)\{([^{}]*,[^{}]*)\}(.*)$' e before after
  local -a els
  if [ "$count" -lt 3 ] && [[ "$tok" =~ $re ]]; then
    before="${BASH_REMATCH[1]}"; after="${BASH_REMATCH[3]}"
    IFS=, read -ra els <<<"${BASH_REMATCH[2]}"
    for e in ${els[@]+"${els[@]}"}; do
      if any_brace_element "$pred" "$before$e$after" $((count + 1)); then return 0; fi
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

# refspec $1 の宛先が * を含み、ブランチ $2 に一致するか(claude/*、refs/heads/*、* など)。
glob_dst_matches() {
  local dst="${1#+}"
  dst="${dst##*:}"
  [[ "$dst" == *'*'* ]] || return 1
  # shellcheck disable=SC2053
  [[ "$2" == $dst || "refs/heads/$2" == $dst ]]
}

LOCK_REASON="claude/active-work への push は禁止です。ロックは repo-workflow の \`pickup.sh\`(plugin_sha から一時ディレクトリに写したもの)だけで操作する"
UPDATE_BRANCH_REASON="PR のブランチの更新(gh pr update-branch、pulls/<n>/update-branch)は行いません。develop への追随は作業ブランチで git merge refs/remotes/origin/develop を実行して push します(.claude/rules/repository-workflow.md 3.1 の手順 3)"
API_WRITE_REASON="gh api による main / develop / claude/active-work への書き込み(Contents API の PUT / DELETE、Git refs API の GET 以外)は禁止です。作業ブランチに git push し、develop 宛の PR を作成してください"
MERGE_REASON="PR のマージは plugin_sha から一時ディレクトリに写した repo-workflow の \`merge-pr.sh\` だけで行います(.claude/rules/repository-workflow.md 3.1)。gh pr merge、gh api によるマージ、auto-merge の有効化は行いません"

UNSURE_BRANCH_HINT="。この時点のブランチは、前の cd、git checkout、git switch が成功したかどうかで変わり、その 1 つがこのブランチです。git push origin <ブランチの名前> の形で書くか、作業ブランチへの切り替えと push を && でつないでください"
UNKNOWN_BRANCH_REASON="現在のブランチを決められないため、ブランチの名前を書かない git push(refspec がないもの、HEAD や @ で書いたもの)は禁止です。git push origin <ブランチの名前> の形で書いてください"

# $1 が絶対パスか(Windows のドライブ文字 C:/ と C:\、\ で始まるパスを含む)。
is_absolute() {
  case "$1" in
    /*|\\*|[A-Za-z]:[/\\]*) return 0 ;;
  esac
  return 1
}

# ディレクトリ $1 にいるときの、ディレクトリの指定 $2 を EXPANDED に設定する。先頭の ~ と $HOME は、フックの環境の HOME に、
# $(git rev-parse --show-toplevel) は、作業ツリーのルートに置き換える。
expand_dir() {
  local h="${HOME:-}" top
  local re='^(\$\(|`)[[:space:]]*git[[:space:]]+rev-parse[[:space:]]+--show-toplevel[[:space:]]*(2>[[:space:]]*/dev/null[[:space:]]*)?(\)|`)(/.*)?$'
  EXPANDED="$2"
  if [ -n "$1" ] && [[ "$2" =~ $re ]]; then
    top=$(git -C "$1" rev-parse --show-toplevel 2>/dev/null) || return 0
    EXPANDED="$top${BASH_REMATCH[4]}"
    return 0
  fi
  [ -n "$h" ] || return 0
  # shellcheck disable=SC2016,SC2088
  case "$2" in
    '~'|'$HOME'|'${HOME}') EXPANDED="$h" ;;
    '~/'*|'$HOME/'*|'${HOME}/'*) EXPANDED="$h/${2#*/}" ;;
  esac
}

# parse_git が集めた git -C の値を DIR に順に適用したディレクトリを GIT_DIR_NOW に設定する。決められなければ空にする。
git_working_dir() {
  local x
  GIT_DIR_NOW="$DIR"
  for x in ${GIT_CDIRS[@]+"${GIT_CDIRS[@]}"}; do
    [ -n "$x" ] || continue
    # 値の中の置換は、前の -C の値によらず、シェルのディレクトリで実行される。
    expand_dir "$DIR" "$x"
    if is_absolute "$EXPANDED"; then
      GIT_DIR_NOW="$EXPANDED"
    elif [ -n "$GIT_DIR_NOW" ]; then
      GIT_DIR_NOW="$GIT_DIR_NOW/$EXPANDED"
    fi
  done
}

# git のディレクトリ $1 の現在ブランチの名前を BRANCH に、作業ツリーの git ディレクトリを REPO に設定する。$2 が previous なら、
# その直前のブランチ(@{-1})にする。決められなければ空にする(リポジトリでない、パスを解決できない、detached HEAD、
# 同じコマンドの中の切り替えの結果を決められない)。リポジトリでなければ 1 を返す。
current_branch() {
  local which="${2:-}" line
  BRANCH=""; REPO=""
  [ -n "$1" ] && REPO=$(git -C "$1" rev-parse --absolute-git-dir 2>/dev/null) || return 1
  [ "$BRANCHES" != '*' ] || return 0
  case $'\n'"$BRANCHES" in
    *$'\n'"$REPO"$'\t'*)
      line=$'\n'"$BRANCHES"
      line="${line#*$'\n'"$REPO"$'\t'}"; line="${line%%$'\n'*}"
      if [ -z "$which" ]; then BRANCH="${line%%$'\t'*}"; else BRANCH="${line#*$'\t'}"; fi ;;
    *)
      if [ -z "$which" ]; then
        BRANCH=$(git -C "$1" symbolic-ref -q HEAD 2>/dev/null) || BRANCH=""
      else
        BRANCH=$(git -C "$1" rev-parse --symbolic-full-name '@{-1}' 2>/dev/null) || BRANCH=""
      fi ;;
  esac
  BRANCH="${BRANCH#refs/heads/}"
}

# 作業ツリー $1(git ディレクトリ)の現在ブランチを $2、直前のブランチを $3 として BRANCHES に記録する。
record_branch() {
  local r="$BRANCHES" line out=""
  [ "$r" != '*' ] || return 0
  while [ -n "$r" ]; do
    line="${r%%$'\n'*}"; r="${r#*$'\n'}"
    [ "${line%%$'\t'*}" = "$1" ] || out+="$line"$'\n'
  done
  BRANCHES="$out$1"$'\t'"$2"$'\t'"$3"$'\n'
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
  if [ "$cmd" != cd ] && [[ "$v" == [-+]* ]]; then
    # +N、-N、-n は、積んだ順序を変えるか、積んだものを取り除く。
    DIR=""; DIR_STACK=""
  elif [ "$cmd" = popd ] || { [ "$cmd" = pushd ] && [ "$given" = 0 ]; }; then
    # 積んだものがないことが分かっているとき(change_dirs が置く !)は、失敗して移らない。
    [ "${DIR_STACK%%$'\n'*}" != '!' ] || return 0
    # 引数のない pushd は、現在のディレクトリと、最後に積んだものを入れ替える。
    DIR="${DIR_STACK%%$'\n'*}"; DIR_STACK="${DIR_STACK#*$'\n'}"
    [ "$cmd" = popd ] || DIR_STACK="$old"$'\n'"$DIR_STACK"
  elif [ "$given" = 1 ] && [ "$v" = "-" ]; then
    DIR="$PREV_DIR"
  else
    [ "$given" = 1 ] || v='~'
    expand_dir "$DIR" "$v"
    v="$EXPANDED"
    if is_absolute "$v"; then
      DIR=$(CDPATH='' cd -- "$v" 2>/dev/null && pwd) || DIR=""
    elif [ -n "$DIR" ]; then
      DIR=$(CDPATH='' cd -- "$DIR" 2>/dev/null && CDPATH='' cd -- "$v" 2>/dev/null && pwd) || DIR=""
    fi
    [ "$cmd" = cd ] || DIR_STACK="$old"$'\n'"$DIR_STACK"
  fi
  PREV_DIR="$old"
}

# WORLDS のすべての状態で、cd / pushd / popd を実行する。移る先が決まらないときは失敗しうるため、移らない状態を FAILED に置く。
change_dirs() {
  local r="$WORLDS" w out="" failed="" unsure=0
  while [ -n "$r" ]; do
    w="${r%%"$SEP_WORLD"*}"; r="${r#*"$SEP_WORLD"}"
    load_world "$w"
    change_dir "$@"
    if [ -n "$DIR" ]; then
      add_loaded "$failed"
    else
      unsure=1
      add_loaded "$out"; out="$UNION"
      load_world "$w"
      # 移れなかった pushd は何も積まない。その後の popd は、積んだものがなければ失敗して移らない。
      if [ "$1" = pushd ] && [ -z "$DIR_STACK" ]; then DIR_STACK='!'$'\n'; fi
      add_loaded "$failed"; failed="$UNION"
      continue
    fi
    failed="$UNION"
    add_loaded "$out"; out="$UNION"
  done
  WORLDS="$out"
  if [ "$unsure" = 1 ]; then FAILED="$failed"; SPLIT=1; SURE=0; fi
}

# git checkout / git switch($2)の引数 $3 以降から、$1 で実行した後の現在ブランチを NEW_BRANCH に設定する。
# 決められなければ空にする。ブランチを変えないコマンド(ファイルの取り出しなど)のときは 1 を返す。
branch_after_switch() {
  local dir="$1" cmd="$2" arg g want=0 skip=0 created=0 reset=0 detach=0 track=0 rest=0 paths=0 create=bB
  local -a pos=()
  shift 2
  [ "$cmd" = checkout ] || create=cC
  NEW_BRANCH=""
  for arg in "$@"; do
    if [ "$want" = 1 ]; then NEW_BRANCH="$arg"; created=1; want=0; continue; fi
    if [ "$skip" = 1 ]; then skip=0; continue; fi
    if [ "$rest" = 1 ]; then
      # checkout の -- の後はパス、switch の -- の後はブランチの名前である。
      if [ "$cmd" = checkout ]; then paths=1; else pos+=("$arg"); fi
      continue
    fi
    case "$arg" in
      --) rest=1 ;;
      -|[!-]*) pos+=("$arg") ;;
      --force) ;;
      --*)
        g="${arg#--}"; g="${g%%=*}"
        if [ "$cmd" = checkout ] && abbrev_of "$g" patch pathspec-from-file; then
          # ファイルの取り出しである(switch にはないオプションで、--p は --progress の省略形になる)。
          return 1
        elif abbrev_of "$g" conflict; then
          [[ "$arg" == *=* ]] || skip=1
        elif abbrev_of "$g" orphan create force-create; then
          [[ "$g" != f* ]] || reset=1
          if [[ "$arg" == *=* ]]; then NEW_BRANCH="${arg#*=}"; created=1; else want=1; fi
        elif abbrev_of "$g" detach; then
          detach=1
        elif abbrev_of "$g" track; then
          track=1
        fi ;;
      *)
        # 結合した短いオプション(-qb など)。b / B(switch では c / C)以降はブランチの名前である。
        g="${arg#-}"
        while [ -n "$g" ]; do
          [[ "$g" != ["${create:1}"]* ]] || reset=1
          case "$g" in
            ["$create"]) want=1 ;;
            ["$create"]?*) NEW_BRANCH="${g:1}"; created=1; break ;;
            p*) [ "$cmd" != checkout ] || return 1 ;;
            d*) detach=1 ;;
            t*) track=1 ;;
          esac
          g="${g:1}"
        done ;;
    esac
  done
  if [ "$created" = 1 ]; then
    # -B、-C は、既にあるブランチにも切り替える。変数や置換の前の部分から main か develop になりうる名前は決められない。
    g="${NEW_BRANCH%%[\$\`]*}"
    if [ "$reset" = 1 ] && [ "$g" != "$NEW_BRANCH" ] && [[ main == "$g"* || develop == "$g"* ]]; then NEW_BRANCH=""; fi
    return 0
  fi
  [ "$paths" = 0 ] || return 1
  [ "$detach" = 0 ] || return 0
  # ブランチ名のない checkout / switch と、<ツリー> <パス>... の形はブランチを変えない。
  [ "${#pos[@]}" = 1 ] || return 1
  arg="${pos[0]}"
  case "$arg" in
    HEAD|@) return 1 ;;
    -|'@{-1}') current_branch "$dir" previous; NEW_BRANCH="$BRANCH"; return 0 ;;
    @\{*|*'$'*|*'`'*) return 0 ;;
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

# ディレクトリ $1 での git checkout / git switch($3。$4 以降は引数)が、まだないブランチ $2 を現在のコミットから作るだけで、
# 失敗するとは考えにくいものか。
creates_new_branch() {
  local dir="$1" name="$2" opt=-b long=-b arg n=0 p
  if [ "$3" = switch ]; then opt=-c; long=--create; fi
  shift 3
  for arg in "$@"; do
    case "$arg" in
      -q|--quiet) ;;
      HEAD|@) n=$((n + 100)) ;;
      "$opt"|"-q${opt#-}"|"$long") n=$((n + 1)) ;;
      "$opt$name"|"-q${opt#-}$name"|"$long=$name") n=$((n + 11)) ;;
      "$name") n=$((n + 10)) ;;
      *) return 1 ;;
    esac
  done
  [[ "$n" = 11 || "$n" = 111 ]] && git check-ref-format --branch "$name" >/dev/null 2>&1 || return 1
  # 変数や置換で書いた名前は分からない。同じコマンドの中で、前に作ったか切り替えたブランチは、既にある。
  case "$name" in *[\$\`]*) return 1 ;; esac
  case "$BRANCHES" in *$'\t'"$name"$'\t'*|*$'\t'"$name"$'\n'*) return 1 ;; esac
  # 同じ名前、この名前の下(name/...)、上の階層の名前のブランチがあると、作れない。
  [ -z "$(git -C "$dir" for-each-ref --count=1 "refs/heads/$name" 2>/dev/null)" ] || return 1
  p="$name"
  while [[ "$p" == */* ]]; do
    p="${p%/*}"
    if git -C "$dir" show-ref --verify -q "refs/heads/$p" 2>/dev/null; then return 1; fi
  done
}

# git checkout / git switch($1)の結果を、WORLDS のすべての状態に反映する。失敗したときの状態を FAILED に置く。
track_switch() {
  local r="$WORLDS" w ok="" failed="" sure=1
  while [ -n "$r" ]; do
    w="${r%%"$SEP_WORLD"*}"; r="${r#*"$SEP_WORLD"}"
    load_world "$w"
    git_working_dir
    if current_branch "$GIT_DIR_NOW" && branch_after_switch "$GIT_DIR_NOW" "$@"; then
      creates_new_branch "$GIT_DIR_NOW" "$NEW_BRANCH" "$@" || sure=0
      current_branch "$GIT_DIR_NOW"
      if [ -n "$BRANCH" ] && [ "$BRANCH" = "$NEW_BRANCH" ]; then
        # 現在ブランチへの切り替えでは、現在ブランチは変わらない。@{-1} は、実行されれば現在ブランチに変わる。
        BRANCH=""
      fi
      record_branch "$REPO" "$NEW_BRANCH" "$BRANCH"
    else
      # ファイルの取り出しは失敗しうる。
      sure=0
    fi
    add_loaded "$ok"; ok="$UNION"
    union "$failed" "$w$SEP_WORLD"; failed="$UNION"
  done
  WORLDS="$ok"; FAILED="$failed"; SPLIT=1; SURE="$sure"
}

# refspec $1 が、現在ブランチの名前を出力する git のコマンド置換($(git branch --show-current) など)で書かれているか。
is_branch_subst() {
  local DST re='^(\$\(|`)[[:space:]]*git[[:space:]]+(branch[[:space:]]+--show-current|rev-parse[[:space:]]+--abbrev-ref[[:space:]]+(HEAD|@)|symbolic-ref[[:space:]]+(-q[[:space:]]+)?--short[[:space:]]+(-q[[:space:]]+)?HEAD)[[:space:]]*(2>[[:space:]]*/dev/null[[:space:]]*)?(\)|`)$'
  dst_branch "$1"
  [[ "$DST" =~ $re ]]
}

# 現在ブランチへの push を、WORLDS のすべての状態で判定する。$1 が shell なら、git -C の値によらず、シェルのディレクトリで調べる。
# 状態がないとき(exit の後)は、実行されないと読み違えている場合に備えて、決められないものとして扱う。
check_current_branch() {
  local r="$WORLDS" found="" differ=0
  NAMELESS=$((NAMELESS + 1))
  [ -n "$r" ] || { deny "$UNKNOWN_BRANCH_REASON"; return; }
  while [ -n "$r" ]; do
    load_world "${r%%"$SEP_WORLD"*}"; r="${r#*"$SEP_WORLD"}"
    GIT_DIR_NOW="$DIR"
    [ "$1" = shell ] || git_working_dir
    current_branch "$GIT_DIR_NOW" || :
    case "$BRANCH" in
      '') deny "$UNKNOWN_BRANCH_REASON"; return ;;
      claude/active-work) deny "$LOCK_REASON"; return ;;
      main|develop)
        [ -z "$found" ] || [ "$found" = "$BRANCH" ] || differ=1
        found="$BRANCH" ;;
      *) differ=1 ;;
    esac
  done
  [ -n "$found" ] || return 0
  [ "$differ" = 0 ] || found="$found)への push は禁止です$UNSURE_BRANCH_HINT"
  [ "$differ" = 1 ] || found="$found)への push は禁止です"
  deny "現在のブランチ($found"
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
        if is_lock_token "$arg" || glob_dst_matches "$arg" claude/active-work; then
          deny "$LOCK_REASON"; return
        fi
        if glob_dst_matches "$arg" main || glob_dst_matches "$arg" develop; then
          deny "main / develop への push は禁止です"; return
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
      check_current_branch shell
      [ -z "$REASON" ] || return 0
    fi
  done
  [ "$resolve" = 0 ] || check_current_branch git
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
      -c|--git-dir|--work-tree|--namespace|--super-prefix|--config-env|--attr-source) j=$((j + 2)) ;;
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
  local before="$WORLDS"
  "$@"
  restore_dirs "$before"
}

# in_subshell と同じ判定を、終了の状態が後のコマンドに関係しないもの(置換など)に対して行う。
judge_aside() {
  in_subshell "$@"
  merge_status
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
      '<('*) judge_aside process_line_exec "$w" $((depth + 1)) ;;
    esac
  done
}

# 1 セグメント(トークン配列)を判定する。第 1 引数は入れ子の深さ。置換か変数を含む語は、それを取り除いた残りが、呼び出し元の
# process_line の tok_plain の同じ位置にある。
check_segment() {
  local depth="$1"; shift
  local -a t=("$@")
  local n=${#t[@]} i=0 w name base wrap="" options=0 skip_duration=0 k maybe=0 before="$WORLDS"
  SEG_SHELL=0
  local duration='^[0-9.]+[smhd]?$' assign='^[A-Za-z_][A-Za-z0-9_]*\+?=' split='^(-[iv0]*S|--split-string$|--split-string=)(.*)$'
  while [ "$i" -lt "$n" ]; do
    w="${t[i]}"
    # 置換と変数は空の文字列になりうるため、取り除いた残りをコマンドの名前とする($(true)git は git)。全体が空になりうる語は、
    # ないものとして、後の語をコマンドとして判定する($(true) git push、$EMPTY git push)。
    name="${tok_plain[i]-$w}"
    if [ -n "$w" ] && [ -z "$name" ]; then
      maybe=1
      if [ "$skip_duration" = 1 ] && ! [[ "${t[i+1]:-}" =~ $duration ]]; then skip_duration=0; options=0; fi
      i=$((i + 1)); continue
    fi
    # Windows のパス(C:\...\git.exe)と拡張子 .exe も、名前だけにして比べる。
    base="${name##*[/\\]}"
    case "$base" in *.[Ee][Xx][Ee]) base="${base%.*}" ;; esac
    if [[ "$w" =~ $assign ]]; then i=$((i + 1)); continue; fi
    case "$w" in
      '{'|'}'|'!'|if|then|do|else|elif|while|until) i=$((i + 1)); continue ;;
      function) i=$((i + 2)); continue ;;
    esac
    if [ "$options" = 1 ] && [[ "$w" == -* ]]; then
      if [ "$w" = -- ]; then
        options=0; i=$((i + 1))
      elif [ "$wrap" = 'command' ] && [[ "$w" == -*[vV]* ]]; then
        # command -v と -V は、コマンドを実行せずに、その情報を出力する。
        return 0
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
  local -a rest=("${t[@]:i+1}")
  case "$base" in
    git) parse_git ${rest[@]+"${rest[@]}"} ;;
    jj) parse_jj ${rest[@]+"${rest[@]}"} ;;
    gh) parse_gh ${rest[@]+"${rest[@]}"} ;;
    cd|pushd|popd)
      # シェルの組み込みコマンドとして実行されるときだけ、後のコマンドのディレクトリが変わる。
      case "$wrap" in
        ''|command|builtin|time) change_dirs "$base" ${rest[@]+"${rest[@]}"} ;;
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
    exit)
      # この後は実行されない。子のシェルの中なら、その外に戻るときに rejoin_exited が戻す。
      # 引数は終了コードだけである(exit --help は終了しない)。
      [ "${#rest[@]}" -le 1 ] && [[ "${rest[0]-}" != -* ]] || wrap=-
      case "$wrap$maybe" in
        0|command0|builtin0) union "$exited" "$WORLDS"; exited="$UNION"; WORLDS="" ;;
      esac ;;
    break|continue|return)
      # 後の exit で、ループか関数をここで終えたときの状態を失わないように、それを終えた後の状態に加える。
      for ((k = groups - 1; k >= 0; k--)); do
        case "$base ${group_kind[k]}" in
          'return function'|break\ for|break\ select|break\ while|break\ until|continue\ for|continue\ select|continue\ while|continue\ until)
            union "${group_out[k]}" "$WORLDS"; group_out[k]="$UNION" ;;
        esac
      done ;;
    'case') [ "$maybe" = 1 ] || case_open=$((case_open + 1)) ;;
    'esac') [ "$maybe" = 1 ] || case_open=$((case_open - 1)) ;;
  esac
  if [ "$maybe" = 1 ]; then
    # 置換や変数が空でなければ、後の語は引数で、cd や git switch は実行されない。
    merge_status
    union "$WORLDS" "$before"; WORLDS="$UNION"
  fi
}

# 読んでいる語 cur の、位置 $1 から終わりまでが、空の文字列になりうる置換か変数であることを記録する。
mark_expansion() {
  plain+="${cur:plain_at:$1-plain_at}"; plain_at=${#cur}; expanded=1
}

# 読み終えた語を tok に加える。リダイレクトの対象の語は加えない(入力の対象は in_words に加える)。
flush_tok() {
  local w
  if [ "$has" = 1 ]; then
    case "$redir" in
      '')
        if [ "$lead" = 2 ] || { [ "$lead" = 1 ] && [ "${#tok[@]}" = 0 ] && [[ "$prev_sep" = ')' || "$prev_sep" = '((' ]]; }; then
          # 複合コマンド、( )、(( )) の終わりの直後には、区切りなしで then、} などを書ける。
          [ "$lead" = 1 ] || lead=0
          case "$cur" in
            then|do|else|elif|'}'|fi|done|'esac')
              w="$cur"; cur=""; has=0
              end_seg ';'
              cur="$w"; has=1 ;;
          esac
        fi
        [ "$expanded" = 0 ] || tok_plain[${#tok[@]}]="$plain${cur:plain_at}"
        tok+=("$cur")
        # case のパターンの語(done) など)は、複合コマンドの終わりではない。
        if [ "$lead" = 1 ] && [ "$arith" = 0 ] && { [ "$pattern" = 0 ] || [ "$cur" = 'esac' ]; }; then read_keyword "$cur"; fi ;;
      '<') in_words+=("$cur") ;;
    esac
    redir=""
  fi
  cur=""; has=0; plain=""; plain_at=0; expanded=0
}

# コマンドの並び(; などで終わるまで)を、現在の状態から始める。
start_list() {
  after_and=""; after_or=""; list_start="$WORLDS"; last_ok="$WORLDS"; last_failed="$WORLDS"
}

# 並びを終える区切りの後で、最後の並びの成功と失敗を、それを含む複合コマンドやサブシェルの結果にする。
take_list_status() {
  WORLDS="$last_ok"; FAILED="$last_failed"; SPLIT=1; SURE=0
}

# exit で終えた状態は、読んでいる並びのものを exited、同じシェルの前の並びのものを exited_done に置く。
# 子のシェルの中の exit は、その外を終えないため、子のシェルを終えるときに、その中で終えた状態を戻す。
rejoin_shell() {
  union "$exited" "$exited_done"; exited="$UNION"; exited_done=""
  rejoin_exited
}

rejoin_exited() {
  [ -n "$exited" ] || return 0
  union "$WORLDS" "$exited"; WORLDS="$UNION"
  if [ "$SPLIT" = 1 ]; then union "$FAILED" "$exited"; FAILED="$UNION"; fi
  exited=""
}

# セグメントの先頭の語 $1 が、複合コマンドの始まり、区切り、終わりなら、状態を変える。group_else は、本体が実行されないときの
# 状態(if では、else と elif の始まりの状態)、group_out は、終えた分岐の後の状態である。
read_keyword() {
  local g=$((groups - 1)) kind=""
  [ "$g" -lt 0 ] || kind="${group_kind[g]}"
  case "$1" in
    '{'|if|while|until|for|select|'case')
      g=$groups; groups=$((groups + 1))
      group_kind[g]="$1"; group_before[g]="$WORLDS"; group_else[g]=""; group_out[g]=""
      group_list[g]="$list_start"; group_and[g]="$after_and"; group_or[g]="$after_or"
      group_not[g]="$seg_not"; seg_not=0
      group_pipe[g]="$seg_coproc"
      if [ "$prev_sep" = '|' ] && [ "$seg_opened" = 0 ]; then group_pipe[g]=1; fi
      group_fn[g]="$fn_next"
      group_exited[g]="$exited"; group_done[g]="$exited_done"; exited=""; exited_done=""
      seg_opened=1; seg_name=0; seg_coproc=0
      start_list
      case "$1" in
        '{')
          # 関数の本体は、呼び出すまで実行されない。
          if [ "$fn_next" = 1 ]; then group_kind[g]=function; group_else[g]="$WORLDS"; fi ;;
        'case') group_else[g]="$WORLDS"; lead=0; seg_opened=2 ;;
        for|select) lead=0 ;;
      esac
      fn_next=0 ;;
    then|do)
      case "$kind" in
        if|while) group_else[g]="$last_failed"; WORLDS="$last_ok" ;;
        until) group_else[g]="$last_ok"; WORLDS="$last_failed" ;;
        for|select) group_else[g]="$WORLDS" ;;
      esac
      start_list ;;
    else|elif)
      [ "$kind" = if ] || return 0
      union "${group_out[g]}" "$WORLDS"; group_out[g]="$UNION"
      WORLDS="${group_else[g]}"
      [ "$1" = elif ] || group_else[g]=""
      start_list ;;
    '}'|fi|done|'esac')
      lead=0; pattern=0
      [ "$groups" -gt 0 ] || return 0
      groups=$g; seg_closed=1; lead=2
      union "$exited" "$exited_done"; exited="$UNION"; exited_done="${group_done[g]}"
      if [ "$1" = '}' ]; then take_list_status; fi
      union "$WORLDS" "${group_out[g]}"; union "$UNION" "${group_else[g]}"; WORLDS="$UNION"
      if [ "$SPLIT" = 1 ]; then union "$FAILED" "${group_else[g]}"; FAILED="$UNION"; fi
      # { } のほかの複合コマンドも、関数の本体なら、呼び出すまで実行されない。
      if [ "${group_fn[g]}" = 1 ]; then union "$WORLDS" "${group_before[g]}"; WORLDS="$UNION"; fi
      [ "${group_not[g]}" = 0 ] || merge_status
      list_start="${group_list[g]}"; after_and="${group_and[g]}"; after_or="${group_or[g]}" ;;
    '!') seg_not=$((1 - seg_not)) ;;
    time) ;;
    function) seg_name=1; fn_next=1 ;;
    coproc) seg_name=1; seg_coproc=1 ;;
    *)
      # function と coproc の後の名前は読み飛ばす。
      if [ "$seg_name" = 1 ]; then seg_name=0; else lead=0; fi ;;
  esac
}

# 終えたコマンドの状態を、区切り $1 の後に実行されるコマンドの状態にする。after_and は && の前が失敗したとき、after_or は
# || の前が成功したときに、それぞれの後を飛ばした状態で、並びの終わりなどで合わせる。
join_list() {
  [ "$SPLIT" = 1 ] || FAILED="$WORLDS"
  case "$1" in
    '||')
      union "$after_or" "$WORLDS"; after_or="$UNION"
      union "$FAILED" "$after_and"; WORLDS="$UNION"; after_and="" ;;
    '&&')
      if [ "$SURE" = 0 ]; then union "$after_and" "$FAILED"; after_and="$UNION"; fi
      union "$WORLDS" "$after_or"; WORLDS="$UNION"; after_or="" ;;
    '|') merge_status ;;
    '('|'((') return 0 ;;
    *)
      [ "$SURE" = 0 ] || FAILED=""
      union "$WORLDS" "$after_or"; last_ok="$UNION"
      union "$FAILED" "$after_and"; last_failed="$UNION"
      union "$last_ok" "$last_failed"; WORLDS="$UNION"
      after_and=""; after_or=""
      if [ "$1" = '&' ]; then
        # & で終わる並び(a && b & など)は子のシェルで実行される。
        SPLIT=0
        rejoin_exited
        restore_dirs "$list_start"
        last_ok="$WORLDS"; last_failed="$WORLDS"
      elif [ -n "$exited" ]; then
        union "$exited_done" "$exited"; exited_done="$UNION"; exited=""
      fi
      list_start="$WORLDS" ;;
  esac
  FAILED=""; SPLIT=0; SURE=0
}

# 区切り $1(; & | && || 改行 ( ) 、入力の終わりは空)で終わるセグメントを判定する。
end_seg() {
  local sep="$1" before w outer
  flush_tok
  redir=""
  if [ "$arith" = 1 ]; then
    # 算術式の中の語は変数の名前と数である。閉じていない (( の後のコマンドのために判定はするが、状態を変えない。
    if [ "${#tok[@]}" -gt 0 ]; then
      before="$WORLDS"; outer="$exited"; w="$case_open"
      check_segment "$depth" "${tok[@]}"
      WORLDS="$before"; exited="$outer"; case_open="$w"; FAILED=""; SPLIT=0; SURE=0
    fi
    tok=(); in_words=(); tok_plain=(); prev_sep='(('
    return 0
  fi
  if [ "$sep" = ')' ] && [ "$case_open" -gt "$case_base" ] && [ "${#tok[@]}" = 1 ] && [ "${tok[0]}" != 'esac' ]; then
    # case のパターン。コマンドではない。
    prev_sep="$sep"
  elif [ "${#tok[@]}" -gt 0 ]; then
    SEG_SHELL=0
    before="$WORLDS"; outer="$exited"
    if [ "$seg_closed" = 1 ]; then
      before="${group_before[groups]}"; outer="${group_exited[groups]}"
    else
      exited=""
    fi
    check_segment "$depth" "${tok[@]}"
    if [ "$sep" = '|' ] || { [ "$prev_sep" = '|' ] && [ "$seg_opened" = 0 ]; } ||
      { [ "$seg_closed" = 1 ] && [ "${group_pipe[groups]}" = 1 ]; }; then
      # パイプでつないだコマンドは子のシェルで実行される。
      rejoin_exited
      restore_dirs "$before"
    fi
    if [ -n "$outer" ]; then union "$exited" "$outer"; exited="$UNION"; fi
    if [ "$SEG_SHELL" = 1 ]; then
      line_shell=1
      # シェルが標準入力から読むヒアストリングとプロセス置換を判定する。
      for w in ${in_words[@]+"${in_words[@]}"}; do judge_aside process_line_exec "$w" $((depth + 1)); done
    fi
    if [ "$seg_not" = 1 ] && [ "$SPLIT" = 1 ]; then
      w="$WORLDS"; WORLDS="$FAILED"; FAILED="$w"; SURE=0
    fi
    join_list "$sep"
    [ "$seg_opened" != 2 ] || pattern=1
    # function <名前> の次の行の { } も、関数の本体である。
    [ "$sep" = $'\n' ] && [ "${#tok[@]}" -ge 2 ] && [ "${tok[${#tok[@]}-2]}" = function ] || fn_next=0
    prev_sep="$sep"
  elif [ "$sep" = $'\n' ] && [[ "$prev_sep" = '&&' || "$prev_sep" = '|'* ]]; then
    # && と || と | の直後の改行は、コマンドの並びを終えない。
    return 0
  else
    case "$prev_sep" in
      ''|'('|$'\n'|'&') ;;
      ';')
        if [[ "$sep" = [\;\&] ]] && [ "$groups" -gt 0 ] && [ "${group_kind[groups-1]}" = 'case' ]; then
          # ;; と ;& と ;;& は、case の 1 つの分岐を終える。次はパターンである。
          pattern=1
          union "${group_out[groups-1]}" "$WORLDS"
          case "$sep" in
            ';') group_out[groups-1]="$UNION"; WORLDS="${group_else[groups-1]}"; start_list ;;
            '&') union "$UNION" "${group_else[groups-1]}"; WORLDS="$UNION"; start_list ;;
          esac
        fi ;;
      *) join_list "$sep" ;;
    esac
    prev_sep="$sep"
  fi
  tok=(); in_words=(); tok_plain=()
  lead=1; seg_opened=0; seg_closed=0; seg_name=0; seg_coproc=0
  [ "$sep" = '(' ] || seg_not=0
}

# 文字列 $1 の位置 $2(開きの (( の次)から始まるものが算術式か。bash と同じく、中の括弧の対応を取った後の最初の ) の直後が )
# なら算術式、そうでなければ ( で始まるサブシェルの入れ子とする。閉じていなければ算術式とする。
# 調べた範囲の括弧の対応を、呼び出し元の paren_match(開きの位置ごとの閉じの位置)に置き、paren_known までは読み直さない。
is_arith() {
  local s before p=$(($2 - 1)) top=0 close
  local -a open=()
  if [ "$p" -ge "$paren_known" ]; then
    s="${1:p}"
    while :; do
      before="${s%%[()]*}"
      p=$((p + ${#before})); s="${s:${#before}}"
      case "$s" in
        '('*) open[top]=$p; top=$((top + 1)) ;;
        ')'*) top=$((top - 1)); paren_match[open[top]]=$p ;;
        *) break ;;
      esac
      p=$((p + 1)); s="${s:1}"
      [ "$top" -gt 0 ] || break
    done
    paren_known=$p
  fi
  close="${paren_match[$2-1]-}"
  [ -z "$close" ] || [ "${1:close+1:1}" = ')' ]
}

# 置換 $( )、<( )、>( )、${ } の開きの括弧の次からの文字列 $1 を判定する。$3 は、process_line に渡す置換の種類(1 か 2)。対応する
# 括弧までの長さ(その括弧を含む)を SUBST_LEN に設定する。見つからないときは 0 にし、それ以降は入れ子を追跡しない。
judge_subst() {
  SUBST_LEN=0
  [ "$SUBST_OFF" = 0 ] && [ "$SUBST_NEST" -lt 20 ] || return 0
  SUBST_NEST=$((SUBST_NEST + 1))
  if [ "$3" = 1 ]; then
    judge_aside process_line "$1" "$2" 1
  else
    # ${ コマンド; } は、子のシェルではなく、置換を書いたシェルで実行される。
    process_line "$1" "$2" 2
    merge_status
  fi
  SUBST_NEST=$((SUBST_NEST - 1))
  [ "$SUBST_LEN" -gt 0 ] || SUBST_OFF=1
}

# 開きの引用符の次からの文字列 $1 を、閉じの引用符 $2(` か ')まで読む。中身を INNER に、閉じの引用符までの長さ
# (その引用符を含む)を INNER_LEN に設定する。閉じていなければ INNER_LEN を 0 にし、最後までを中身とする。
# \ の次の文字が $3 に含まれるときは \ を取り除く。' のとき($'...')は、\n と \t を改行とタブにする。
read_escaped() {
  local s="$1" before ch
  INNER=""; INNER_LEN=0
  while :; do
    before="${s%%["$2"\\]*}"
    INNER+="$before"
    s="${s:${#before}}"
    [ -n "$s" ] || return 0
    if [ "${s:0:1}" = "$2" ]; then INNER_LEN=$((${#1} - ${#s} + 1)); return 0; fi
    ch="${s:1:1}"
    s="${s:2}"
    case "$2$ch" in
      "'n") INNER+=$'\n' ;;
      "'t") INNER+=$'\t' ;;
      *)
        [[ "$3" == *"$ch"* ]] || INNER+='\'
        INNER+="$ch" ;;
    esac
  done
}

# 呼び出し元の process_line の位置 i が置換か ${ の始まりなら、置換の中身を判定して全体を語 cur に加え、i を置換の最後の文字に
# 進める。${ のときは、} までを読む状態にする。どちらでもないとき、または閉じていないときは 1 を返し、何も変えない。
take_subst() {
  local len from=${#cur} dq=0 pattern='^[!#]?([A-Za-z_][A-Za-z0-9_]*|[0-9]+|[@*#?$!-])(\[[^]]*\])?[#%/^,]'
  case "$c${line:i+1:1}" in
    '$$')
      # プロセスの番号。次の文字と合わせて ${ や $( と読まない。
      cur+='$$'; has=1; i=$((i + 1))
      return 0 ;;
    '${')
      case "${line:i+2:1}" in
        ' '|$'\t'|$'\n'|'|')
          # コマンドの置換 ${ コマンド; } と ${| コマンド; }(bash 5.3)。
          SUBST_LEN=0
          [ "$SUBST_OFF" = 1 ] || [ "$SUBST_NEST" -ge 20 ] || judge_subst "${line:i+3}" "$depth" 2
          if [ "$SUBST_LEN" -gt 0 ]; then
            len=$((SUBST_LEN + 3))
            cur+="${line:i:len}"; has=1
            i=$((i + len - 1))
            [ "$braces" -gt 0 ] || mark_expansion "$from"
            return 0
          elif [ "$sub" != 0 ]; then
            # 閉じていない。残りは最後まで判定したため、外側の置換では読み直さない(読み直すのは、最も外側の 1 回だけ)。
            cur+='${'; has=1; i=$n
            return 0
          fi ;;
      esac
      [ "$braces" -gt 0 ] || brace_from=$from
      # 二重引用符の中の ${x:-...} では ' は文字のままで、${x#...}、${x%...}、${x/.../} などのパターンでは引用符である。
      if [ "$q" = '"' ] || { [ "$braces" -gt 0 ] && [ "${brace_dq[braces-1]}" != 0 ]; }; then
        dq=1
        if [[ "${line:i+2:200}" =~ $pattern ]]; then dq=2; fi
      fi
      brace_q[braces]="$q"; brace_dq[braces]="$dq"
      braces=$((braces + 1))
      q=""; cur+='${'; has=1; i=$((i + 1))
      return 0 ;;
    '$('|'<('|'>(')
      if [ "$c" = '$' ] && [ "${line:i+2:1}" = '(' ] && is_arith "$line" $((i + 3)); then return 1; fi
      judge_subst "${line:i+2}" "$depth" 1
      [ "$SUBST_LEN" -gt 0 ] || return 1
      len=$((SUBST_LEN + 2)) ;;
    '`'*)
      read_escaped "${line:i+1}" '`' '`\$'"$q"
      [ "$INNER_LEN" -gt 0 ] || return 1
      len=$((INNER_LEN + 1))
      judge_aside process_line "$INNER" "$depth" ;;
    *) return 1 ;;
  esac
  cur+="${line:i:len}"; has=1
  case "$c" in
    '$'|'`') [ "$braces" -gt 0 ] || mark_expansion "$from" ;;
  esac
  i=$((i + len - 1))
}

# 呼び出し元の process_line の位置 i の $ を、変数なら名前まで、そうでなければ $ だけを語 cur に加える。
take_dollar() {
  local from=${#cur} re='^([A-Za-z_][A-Za-z0-9_]*|[0-9@*!])'
  cur+='$'; has=1
  if [ "$braces" = 0 ] && [[ "${line:i+1:200}" =~ $re ]]; then
    cur+="${BASH_REMATCH[1]}"; i=$((i + ${#BASH_REMATCH[1]}))
    mark_expansion "$from"
  fi
}

# 区切り語を引用しないヒアドキュメントの本文 $1 から、コマンド置換 $( ) と ` ` の中身を取り出して判定する
# (bash は本文を展開するため)。\ の次の文字はエスケープとして読み飛ばす。閉じていなければ本文の終わりまでを中身とする。
check_heredoc_subst() {
  local s="$1" d="$2" before paren_known=0
  local -a paren_match=()
  while [ -z "$REASON" ]; do
    before="${s%%[\\\$\`]*}"
    s="${s:${#before}}"
    case "$s" in
      '') return 0 ;;
      '\'*) s="${s:2}" ;;
      '$('*)
        if [ "${s:2:1}" = '(' ] && is_arith "$1" $((${#1} - ${#s} + 3)); then s="${s:3}"; continue; fi
        judge_subst "${s:2}" "$d" 1
        if [ "$SUBST_LEN" = 0 ]; then judge_aside process_line "${s:2}" "$d"; return 0; fi
        s="${s:SUBST_LEN+2}" ;;
      '${'[$' \t\n|']*)
        judge_subst "${s:3}" "$d" 2
        if [ "$SUBST_LEN" = 0 ]; then judge_aside process_line "${s:3}" "$d"; return 0; fi
        s="${s:SUBST_LEN+3}" ;;
      '$$'*) s="${s:2}" ;;
      '$'*) s="${s:1}" ;;
      *)
        read_escaped "${s:1}" '`' '`\$'
        judge_aside process_line "$INNER" "$d"
        [ "$INNER_LEN" -gt 0 ] || return 0
        s="${s:INNER_LEN+1}" ;;
    esac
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
      '$') case "${line:p+1:1}" in "'"|'"') ;; *) HD_WORD+="$hc" ;; esac ;;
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

# skip_heredoc_bodies の位置 p から 1 行を bl に読み、p を次の行の先頭に進める。入力の全体を行ごとに写すと、長い本文で
# 時間がかかるため、2048 文字ずつ window に切り出して読む。
read_body_line() {
  bl="${window:p-window_at}"
  while [[ "$bl" != *$'\n'* ]] && [ $((p + ${#bl})) -lt "$n" ]; do
    window_at=$((p + ${#bl})); window="${line:window_at:2048}"
    bl+="$window"
  done
  bl="${bl%%$'\n'*}"
  p=$((p + ${#bl} + 1))
}

# 開始行で記録したヒアドキュメント(呼び出し元の process_line の hd_words、hd_tabs、hd_quoted、hd_worlds)の本文を順に読み飛ばす。
# 呼び出したときの i は開始行を終える改行の位置で、戻るときは最後の終端行を終える改行の位置に進める
# (ヒアドキュメントがなければ変えない)。
# 区切り語を引用しない本文のコマンド置換は判定する。$1 が 1 のときは、本文をシェルが実行するため、本文のコマンドも判定する。
# それらを拒否したとき(REASON が空でないとき)は i を進めずに戻る。
skip_heredoc_bodies() {
  local exec="$1" h p=$((i + 1)) start bl bs joined hd_body word tail before window="" window_at=$((i + 1))
  for ((h = 0; h < ${#hd_words[@]}; h++)); do
    hd_body=""; word="${hd_words[h]}"; tail=0
    while [ "$p" -lt "$n" ]; do
      start=$p
      read_body_line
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
        joined=""
        while [ "$p" -lt "$n" ]; do
          bs="${bl%"${bl##*[!\\]}"}"
          bs="${bl:${#bs}}"
          [ $(( ${#bs} % 2 )) = 1 ] || break
          joined+="${bl%\\}"
          read_body_line
        done
        bl="$joined$bl"
      fi
      [ "$bl" != "$word" ] || break
      hd_body+="$bl"$'\n'
    done
    # 本文は、ヒアドキュメントを書いたコマンドを実行するディレクトリで判定する。
    before="$WORLDS"
    with_dirs "${hd_worlds[h]}" "$before"
    WORLDS="${UNION:-${hd_worlds[h]}}"
    if [ "${hd_quoted[h]}" = 0 ] && [[ "$hd_body" == *'$'[\({]* || "$hd_body" == *'`'* ]]; then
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
      judge_aside process_line "$hd_body" "$depth"
    fi
    if [ -n "$before" ]; then restore_dirs "$before"; else WORLDS=""; fi
    [ -z "$REASON" ] || return 0
    [ "$tail" = 0 ] || break
  done
  hd_words=(); hd_tabs=(); hd_quoted=(); hd_worlds=()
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
# $2 は入れ子の深さ。$3 が 1 のときは $( ) など、2 のときは ${ } の置換の中身として判定し、対応する ) か } で終えて、
# そこまでの長さを SUBST_LEN に設定する。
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
  local -a tok=() tok_plain=() in_words=() hd_words=() hd_tabs=() hd_quoted=() hd_worlds=()
  # 並びの状態(start_list と join_list)と、exit で終えた状態。
  local after_and after_or list_start last_ok last_failed exited="" exited_done=""
  # 開いている ( ごとに、その前の値と、関数の本体か(1)、! の後にあるか(1)を置く。
  local -a paren_before=() paren_list=() paren_and=() paren_or=() paren_case=() paren_fn=() paren_not=() paren_at=() paren_exited=() paren_done=()
  # 開いている複合コマンドごとに、種類、その前の値、| の後にあるか(1)、! の後にあるか(1)などを置く。
  local -a group_kind=() group_before=() group_list=() group_and=() group_or=() group_else=() group_out=() group_pipe=() group_not=()
  local -a group_exited=() group_done=() group_fn=()
  # セグメントの先頭の語を読んでいるか(2 は、複合コマンドの終わりの直後)、! の数(0 か 1)、複合コマンドを始めたか(2 は case)、終えたか、次の語が名前か、
  # coproc の後か(hd_mark は、行の最初のヒアドキュメントを読んだときの NAMELESS)。次の { } か ( ) が関数の本体か、case のパターンを読んでいるか。
  local hd_mark=0 lead=1 seg_not=0 seg_opened=0 seg_closed=0 seg_name=0 seg_coproc=0 fn_next=0 pattern=0
  # 語の中の置換と変数を取り除いたもの(mark_expansion)と、is_arith が調べた括弧の対応。
  local plain="" plain_at=0 expanded=0 brace_from=0 paren_known=0
  local -a paren_match=()
  # 開いている ${ ごとに、閉じた後に戻す引用符の状態と、二重引用符の中にあるか(1 と 2。2 はパターン)を置く。
  local -a brace_q=() brace_dq=()
  local cur="" has=0 q="" c nx i n=${#line} window="" window_at=0 window_end=0 braces=0 arith=0 apd=0 gl=0 line_shell=0 body bl
  local redir="" prev_sep="" parens=0 groups=0 case_open=0 case_base=0 fd='^([0-9]+|\{[A-Za-z_][A-Za-z0-9_]*\})$'
  local HD_WORD HD_TABS HD_QUOTED HD_END
  start_list
  for ((i = 0; i < n; i++)); do
    [ -z "$REASON" ] || return 0
    # 長い入力から 1 文字を取り出すと、入力の長さに比例する時間がかかるため、512 文字ずつ window に切り出して読む。
    if [ "$i" -ge "$window_end" ]; then window="${line:i:512}"; window_at=$i; window_end=$((i + 512)); fi
    c="${window:i-window_at:1}"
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
        '$') take_subst || take_dollar ;;
        '`') take_subst || cur+="$c" ;;
        *) cur+="$c" ;;
      esac
    else
      if [ "$braces" -gt 0 ]; then
        # ${ } の中では、引用符、エスケープ、置換だけが特別な文字である。
        case "$c" in
          '}') braces=$((braces - 1)); q="${brace_q[braces]}"; cur+="$c"
            [ "$braces" -gt 0 ] || mark_expansion "$brace_from"
            continue ;;
          "'") if [ "${brace_dq[braces-1]}" = 1 ]; then cur+="$c"; continue; fi ;;
          '"'|'\'|'$'|'`') ;;
          *) cur+="$c"; continue ;;
        esac
      fi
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
        '$')
          nx="${line:i+1:1}"
          if [ "$nx" = '"' ]; then
            # $"..." は "..." と同じに扱う。
            continue
          elif [ "$nx" = "'" ] && read_escaped "${line:i+2}" "'" "'\"?\\" && [ "$INNER_LEN" -gt 0 ]; then
            # $'...'。
            cur+="$INNER"; has=1; i=$((i + INNER_LEN + 1))
          else
            take_subst || take_dollar
          fi ;;
        '}')
          if [ "$sub" = 2 ] && [ "$has" = 0 ] && [ "$lead" != 0 ] && [ "$groups" = 0 ] && [ "$parens" = 0 ]; then
            # 置換 ${ コマンド; } の終わり。
            end_seg ';'
            SUBST_LEN=$((i + 1))
            take_list_status
            rejoin_shell
            return 0
          fi
          cur+="$c"; has=1 ;;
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
              [ "${#hd_words[@]}" -gt 0 ] || hd_mark=$NAMELESS
              hd_words+=("$HD_WORD"); hd_tabs+=("$HD_TABS"); hd_quoted+=("$HD_QUOTED"); hd_worlds+=("$WORLDS")
              i=$((HD_END - 1))
            else
              redir="$c"
              case "$c${nx:0:1}" in
                '<&'|'<>'|'>>'|'>&'|'>|') redir='>'; i=$((i + 1)) ;;
              esac
            fi
          fi ;;
        '(')
          # 算術式 (( )) の中では括弧の数(apd)を数え、対応する )) で算術式を閉じる。算術式はコマンドの並びを終えない。
          gl=0
          if [ "$arith" = 1 ]; then
            apd=$((apd + 1)); end_seg '(('
          elif [ "${line:i+1:1}" = '(' ] && is_arith "$line" $((i + 2)); then
            end_seg '(('; arith=1; apd=0; i=$((i + 1))
          else
            end_seg '('
            paren_before[parens]="$WORLDS"; paren_list[parens]="$list_start"
            paren_and[parens]="$after_and"; paren_or[parens]="$after_or"
            paren_fn[parens]="$fn_next"; fn_next=0
            paren_not[parens]="$seg_not"; seg_not=0
            paren_at[parens]=$i
            paren_exited[parens]="$exited"; paren_done[parens]="$exited_done"; exited=""; exited_done=""
            paren_case[parens]="$case_base"; case_base="$case_open"
            parens=$((parens + 1))
            start_list
          fi ;;
        ')')
          if [ "$arith" = 1 ]; then
            end_seg '(('
            if [ "$apd" -gt 0 ]; then
              apd=$((apd - 1))
            elif [ "${line:i+1:1}" = ')' ]; then
              arith=0; i=$((i + 1))
            fi
          else
            end_seg ')'
            pattern=0
            if [ "$case_open" -gt "$case_base" ]; then
              # case のパターンの終わり。* の分岐があれば、どの分岐も実行されないことはない。
              if [ "$groups" -gt 0 ] && [ "${group_kind[groups-1]}" = 'case' ] && [ "$i" -ge 3 ] && [[ "${line:i-3:3}" = [!\\][$' \t\n;']'*' ]]; then
                group_else[groups-1]=""
              fi
            elif [ "$parens" -gt 0 ]; then
              # サブシェルの中の cd と exit は、その外に及ばない。
              parens=$((parens - 1))
              take_list_status
              rejoin_shell
              exited="${paren_exited[parens]}"; exited_done="${paren_done[parens]}"
              restore_dirs "${paren_before[parens]}"
              if [ "${paren_fn[parens]}" = 1 ]; then union "$WORLDS" "${paren_before[parens]}"; WORLDS="$UNION"; fi
              [ "${paren_not[parens]}" = 0 ] || merge_status
              list_start="${paren_list[parens]}"; after_and="${paren_and[parens]}"; after_or="${paren_or[parens]}"
              case_base="${paren_case[parens]}"
              # 名前の後の ( ) は関数の定義で、次の { } か ( ) が本体である。
              body="${line:paren_at[parens]+1:i-paren_at[parens]-1}"
              # 空の配列の代入(名前=( ))は、関数の定義ではない。
              [ -n "${body//[[:space:]]/}" ] || [ "${line:paren_at[parens]-1:1}" = '=' ] || fn_next=1
            elif [ "$sub" = 1 ]; then
              SUBST_LEN=$((i + 1))
              take_list_status
              rejoin_shell
              return 0
            fi
          fi
          gl=1 ;;
        $'\n')
          end_seg "$c"
          gl=0
          # 開始行にシェルがあれば、本文をシェルが実行する。
          [ "$HD_EXEC" = 0 ] || line_shell=1
          bl="$WORLDS"
          skip_heredoc_bodies "$line_shell"
          if [ -z "$REASON" ] && [ "$WORLDS" != "$bl" ]; then
            # 本文の中の切り替えは、開始行のコマンドの結果である。開始行の後ろにある push にも及ぶ。
            union "$bl" "$WORLDS"; WORLDS="$UNION"
            union "$last_ok" "$WORLDS"; last_ok="$UNION"
            union "$last_failed" "$WORLDS"; last_failed="$UNION"
            [ -z "$after_and" ] || { union "$after_and" "$WORLDS"; after_and="$UNION"; }
            [ -z "$after_or" ] || { union "$after_or" "$WORLDS"; after_or="$UNION"; }
            [ "$NAMELESS" = "$hd_mark" ] || check_current_branch shell
          fi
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
  take_list_status
  rejoin_shell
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
