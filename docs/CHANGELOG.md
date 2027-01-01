# 変更履歴 (CHANGELOG)

本ドキュメントは claude-common-plugins の変更履歴を記録します。

<!-- 新しいエントリはこの行の直下に追加 -->

## [0.1.37] - 2027-01-01

push のガード `pre-push-guard.sh` の修正である。0.1.36 で入った後退（前の版は拒否していた push を許可するもの）を含む。版は repo-workflow 0.2.13 である。スクリプトのパス、引数、出力の形、終了コードは変えていない。

### 修正
- `pre-push-guard.sh`: 空の文字列になりうる置換か変数で始まるコマンド（`$(true) git push origin main`、`env $(echo) gh pr merge 1`、`$EMPTY git push origin main` など）を判定していなかった問題を直した。0.1.36 では、置換を前に付けると、`main` と `develop` への push、force push、リモート ref の削除、PR のマージのどれも拒否されなかった
- `pre-push-guard.sh`: 前の `git checkout`、`git switch`、`cd` が失敗したか、実行されなかったときに、`main` への push を許可していた問題を直した。既にあるブランチを `git checkout -b` で作る、ないブランチへ切り替える、`if`、ループ、`&&` の後にあって実行されない、などの場合である。実行された後と、されなかったときの両方で判定する
- `pre-push-guard.sh`: ブランチを変えない `git checkout -p`、`--patch`、`--pathspec-from-file` を、ブランチの切り替えとして扱っていた問題を直した
- `pre-push-guard.sh`: bash 5.3 のコマンドの置換 `${ コマンド; }` と `${| コマンド; }` の中の push を判定していなかった問題を直した
- `pre-push-guard.sh`: 閉じていない `$((` が多いコマンドの判定に時間がかかりすぎていた問題を直した。1,000 個で 12 秒を超えていたものが、1 秒ほどになる（bash 5.2 と 3.2 の実測）。状態を分けて追うようにしたため、ほかの長い入力の判定は 0.1.36 より遅い。よく使う短いコマンドは 0.03 秒ほどで変わらないが、コマンドが数千個並ぶ入力で 1.5 倍から 2 倍ほど、`git switch` が 100 個並ぶ入力で 4 倍ほど（約 5 秒）、ブランチの切り替えと `if` が数百個並ぶ入力では、それより大きくなる

### 変更
- `pre-push-guard.sh`: `main` か `develop` にいて、`git switch claude/x; git push` のように、切り替えと push を `;` か改行でつないだものは、拒否するようになった（切り替えが失敗すると `main` へ push するため）。`git switch claude/x && git push`、`git switch claude/x || exit 1`、または `git push origin claude/x` の形で書く。拒否の理由にも、この書き方を示す。まだないブランチを現在のコミットから作るだけの `git checkout -b claude/new; git push` は、今までどおり許可する。開始点を書いたもの（`git checkout -b claude/new origin/develop`）は、変更があると失敗しうるため、`&&` でつなぐ
- `pre-push-guard.sh`: `||` の後の `cd` と切り替えは、「決められない」とせずに、実行されたときと、されなかったときの両方で判定する。どちらも作業ブランチなら許可する
- `pre-push-guard.sh`: `exit` の後に続く、ブランチの名前を書かない `git push` は、実行されないものでも拒否する（読み違えに備えるため）。`git switch claude/x || exit 1; git push` は許可する。`( )` と `bash -c` の中の `exit` は終了コードを見ないため、`(git switch claude/x || exit 1) && git push` は `main` では拒否する
- `pre-push-guard.sh`: シェルが実行するヒアドキュメント（`bash <<EOF`）の中の切り替えを、その開始行の後ろにある push にも反映する
- `pre-push-guard.sh`: `command -v` と `command -V` の引数は、実行されないため判定しない

### consumer が `plugin_sha` を上げるとき
- 0.1.36 を取り込んだリポジトリは、この版へ上げる。まだ取り込んでいないリポジトリは、0.1.35 と 0.1.36 の同じ節の作業と合わせて、この版へまとめて上げてよい
- ガードの写しを、claude-dev-template の `scripts/vendor-docsys.sh` で作り直す
- フックのテストの写し（`.claude/hooks/tests/test-pre-push-guard.sh`）に、足した節（23 から 28）を移し、期待値が変わった 4 件（`cd A || cd B; git push`、`git checkout main; git checkout main; git checkout claude/x; git push` と、`if true; then cd ...; fi; git push` の 2 件）を合わせる

## [0.1.36] - 2026-12-30

0.1.35 の整理で見つけた不具合の修正である。どれも repo-workflow プラグインの変更で、版は repo-workflow 0.2.12 である。スキルの名前、スクリプトのパス、引数、出力の形、終了コードは変えていない。

### 変更
- `pre-push-guard.sh`: 現在のブランチで宛先が決まる `git push`（refspec がないもの、`HEAD` や `@` で書いたもの）は、現在のブランチを決められないとき（存在しないディレクトリ、パスを変数で書いた `cd`、detached HEAD など）、許可せずに拒否する（#25 の AC-002）。`$(git branch --show-current)` と `$(git rev-parse --abbrev-ref HEAD)` で書いた宛先も、`HEAD` と同じに扱う。拒否の理由に、`git push origin <ブランチの名前>` の形で書くように示す。ブランチの名前を書いた push の判定は変わらない
- `merge-pr.sh`: 自己保護のパスのうち `.claude`（とその下のすべて）と `.mcp.json` を、ルートだけでなく、どの階層でも対象にした。サブディレクトリの設定も Claude Code が読むためである。これに触れる `develop` -> `main` の PR は、beta までのフェーズでも人間がマージする

### 修正
- `pre-push-guard.sh`: 次の形の push を判定していなかった問題を直した
  - `git push --branches`（`--all` の別名）
  - 同じコマンドの中の `cd`、`pushd`、`popd`、`git checkout`、`git switch` の後の push。移った先のディレクトリと、切り替えた後のブランチで判定する
  - Windows の形のパス（`C:/...`、`C:\...`）を `git -C` や `cd` に渡した push と、`git.exe` のように `.exe` を付けたコマンド
  - `timeout`、`gtimeout`、`nice`、`ionice`、`stdbuf`、`setsid`、`xargs`、`coproc`、`winpty`、`env -S` を通した push と、`bash -o pipefail -c` のように、`-c` の前にオプションの値がある形
  - 二重引用符の中のコマンド置換（`$( )` とバッククォート）の中の push と、シェルへ渡すヒアストリング（`<<<`）。`echo` や `printf` の出力をシェルへ渡すものは、以前と同じく判定しない
  - `\'` を含む `$'...'`、空白や引用符を含む `${...}` の後の push
  - 先頭、途中、語の直後にリダイレクトがある push（`2>/dev/null git push origin main`、`git push origin main>log` など）と、`VAR+=値`、`git --attr-source <値>` の後の push
  - 宛先の `*` が `main` か `develop` に一致する refspec（`refs/heads/m*:refs/heads/m*` など）と、入れ子にしたブレース展開
- `pre-push-guard.sh`: 作業ディレクトリが `main` のチェックアウトで、`cd` で別の worktree に移った後の `git push` を、`main` への push として拒否していた問題を直した（#25 の AC-003）
- `pre-push-guard.sh`: 長いコマンドの判定に時間がかかりすぎていた問題を直した。短い行が 5,000 行あるヒアドキュメント（49 KB）で 6 秒かかっていたものが 0.2 秒、コマンド置換が 1,000 個あるコマンド（33 KB）で 12 秒を超えていたものが 2 秒ほどになる（bash 5.2 の実測）。コマンド置換が数千個あるコマンドでは、今も数秒以上かかる
- `issue-to-pr` と `issue-launch`: `description` の「Issue #N」の `#` から後が YAML のコメントになり、説明が途中で切れていた。引用符で囲んだ
- `issue-to-pr`: 着手条件の確認に、親 Issue（Sub-issues を持つ）でないこと、依存（blocked by）がすべて完了していること、`develop` の CI が失敗していないことを足した。`issue-launch` は以前から確かめている

### 追加
- `tests/test-skill-frontmatter.sh`: 全プラグインのスキル、エージェント、コマンドの frontmatter に、値が途中で切れる書き方がないことを確かめる。`run-all.sh` から実行する

### consumer が `plugin_sha` を上げるとき
- 0.1.35 の同じ節の作業に加えて、次を行う。0.1.35 を飛ばして、この版へまとめて上げてよい
- ガードの写しは、claude-dev-template の `scripts/vendor-docsys.sh` が docsys の写しと一緒に作り直す。写しの更新を忘れると、`scripts/validate-repo.sh` の検査 18 が失敗する（0.1.35 の節の「忘れても失敗する検査はない」は、検査 18 を持つ版には当たらない）
- フックのテストの写し（`.claude/hooks/tests/test-pre-push-guard.sh`）に、足した節を移す。作業ディレクトリが、存在しないディレクトリと git リポジトリでないディレクトリのときの `git push` の期待値は、許可から拒否に変わった
- 規則 `development-phases.md` の 4.2 の自己保護のパスの一覧を、新しい範囲に合わせる（`.claude` と `.mcp.json` を、ルートだけの対象から、どの階層でも対象にするものへ移す）

## [0.1.35] - 2026-12-30

スクリプトの整理と、文書の全面的な見直しである。スキルの名前、スクリプトのパス、引数、出力の形、終了コードは変えていない。

### 変更
- repo-workflow プラグイン: `merge-pr.sh` と `pre-push-guard.sh` の重複した処理を関数にまとめた。判定、出力、GitHub への呼び出しは変えていない（repo-workflow 0.2.11）
- docs プラグイン: docsys（`docgen.py`、`schemacheck.py`、`svgembed.py`、図の部品の `diagsvg.py` と `pkgplan.py`）の重複した処理をまとめた。生成する HTML と SVG は変わらない。Windows でだけ、パッケージ図の仕様の文字列に CRLF があるとき、改行を 2 つではなく 1 つと数える（docs 0.2.7）
- core-dev プラグイン: `run-tests.sh` と `check-sync.sh` を整理した。`run-tests.sh --selftest` は、自分が作ったログを終わりに消す（core-dev 0.2.13）
- 開発 VPS（`vps/`）: `claude-vps.sh` の重複を関数と定数にまとめた。動作は変えておらず、スクリプトの版は 0.2.0 のままである。設定済みの VPS でやり直す作業はない

### 追加
- `core-dev` のスクリプトの試験（`plugins/core-dev/tests/`）を足し、`merge-pr.sh`、2 つのガード、docsys、`claude-vps.sh` の試験を増やした
- README: リポジトリの構成、試験の一覧と所要時間、consumer が `plugin_sha` を上げる手順の節を足した

### 修正
- README、MIGRATION.md: 今の状態と違う記述を直した（validate のコマンドと検査の範囲、クラウドセッションでのプラグインの導入、ガードの写しの扱い、版とタグの運用、config-sync の拠点の数など）
- repo-workflow プラグイン: スキルの記述を、ワーカープールによる API 起動、フェーズごとの条件、CI を導入したリポジトリの扱いを定めた consumer の規則に合わせた
- core-dev プラグイン: orchestration-core のモデルと effort の決まり方、Agent Teams の動作を今の Claude Code に合わせた。code-review は、不具合でない HIGH が残るときも `VERDICT: REQUEST_CHANGES` とすることを明記した。git-workflow は、リポジトリの規則が PR の本文の形を定めるときはそれに従うと書いた
- core-dev プラグイン: api-design の例（`Sunset` ヘッダーの日付、`z.email()`、DRF の `IsAuthenticated` の import）、test-run-discipline の Bash の出力の上限の説明、config-sync の claude-dev-template への反映の手順（Issue と `develop` 宛ての PR）を直した
- java-dev プラグイン: Spring Boot 4、JUnit 6、Testcontainers 2 に合わせて例を直した。コンパイルできない例と、転送ヘッダーの設定の誤り、git の履歴を検査しない `git secrets` のコマンドを直した（java-dev 0.1.5）
- dotnet-dev プラグイン: コンパイルできない minimal API の例、EF Core 9 以降で失敗する `WebApplicationFactory` の例を直し、xUnit v3 と .NET 10 の試験の実行の説明を足した。対応していない NUnit の記述を消した（dotnet-dev 0.1.4）
- python-dev プラグイン: 存在しない `scripts/stack-check.sh` への参照を、検査の断片（`.claude/ext/`）の説明に置き換え、確かめた版を更新した（python-dev 0.1.3）
- web-dev プラグイン: `wrangler d1 migrations apply` の既定の対象と、`wrangler types` が Secret の型を作ることの記述の誤りを直し、TypeScript、Node.js、Hono の版の条件を足した（web-dev 0.1.3）
- docs プラグイン: `pack_doc.py` のエラーの番号、docsys のキーと制限、写しを持つリポジトリでの手順、anydoc と officecli の導入の説明を、実装と配布元に合わせた
- docs プラグイン: frontend-slides の確かめる画面サイズの参照先、markdown-conventions の md のままにする文書、uml-svg の部品と配色と制限の説明、doc-reviewer の `<root>` の決め方を直した
- `marketplace.json` と `plugin.json`、repo-workflow の `hooks/hooks.json` の `description` を今の内容に合わせた
- 開発 VPS: 手順書と設計書の抜けと誤りを直した（外向き通信の制限の範囲、ログインの期限、開発者の停止と再開、設定の値の書き方など）

### consumer が `plugin_sha` を上げるとき
- `.claude/hooks/pre-push-guard.sh` の写しを新しい版と同じ内容にする。忘れても失敗する検査はない。`mcp-branch-guard.sh` と、`hooks/hooks.json` の matcher は変わっていない
- フックのテストの写し（`.claude/hooks/tests/` の `test-pre-push-guard.sh` と `test-mcp-branch-guard.sh`）にも、新しい版の変更を入れる。`mcp-branch-guard.sh` は変わっていないが、その試験は変わった。写しは、ガードのパスと、`settings.json` の登録と `permissions.deny` を確かめる部分がプラグインの試験と違うため、ファイルごと置き換えない
- docsys の写し（`.claude/vendor/docsys/`）を作り直す。手順は README の「consumer が `plugin_sha` を上げる手順」

### この文書の補足
- 0.1.24 は欠番である。ブランチで使った後、マージの前に 0.1.25 と 0.1.26 へ振り直した
- 次の PR は、項目を足さずにマージし、後の項目にも書いていない: #1（2026-09-25、changelog-commit に、タグを push できない環境で Release のワークフローを `workflow_dispatch` で起動してタグを作る手順を足した、版は上げていない）、#17（2026-11-19、所有者の名前の修正、repo-workflow 0.1.2）、#22（2026-12-02、changelog-commit を使う時期、core-dev 0.2.6）、#24（2026-12-03、作業ブランチの PR の検査を変更した範囲の試験と `validate-repo.sh` にし、証跡の行から `run-checks=PASS` を外した、repo-workflow 0.2.0）、#27（2026-12-04、CI を導入していないリポジトリの扱い、repo-workflow 0.2.1）、#29（2026-12-09、レビューの判定の統一と委譲の指示の見直し、repo-workflow 0.2.2、core-dev 0.2.7、docs 0.1.7、java-dev と dotnet-dev 0.1.3、python-dev と web-dev 0.1.1）、#31（2026-12-09、スキルを規則の PR 本文と検査の記録に合わせる、repo-workflow 0.2.3）、#55（2026-12-22、`merge-pr.sh` の自己保護のパスの試験だけの変更、版は上げていない）

## [0.1.34] - 2026-12-25

### 修正
- repo-workflow プラグイン: `pre-push-guard.sh` とその試験のコメントにある番号だけの Issue の参照を、`claude-dev-template#<番号>` の形にした（repo-workflow 0.2.10）。写しを持つ consumer では、別の Issue を指していた。ガードの動作は変えていない

## [0.1.33] - 2026-12-23

### 修正
- repo-workflow プラグイン: ガードのフックの対象を広げた（repo-workflow 0.2.9）。`mcp-branch-guard.sh` は、GitHub MCP による PR のマージ、auto-merge の有効化、PR のブランチの更新も拒否し、サーバーの名前が `github` のほかのとき（プラグイン、コネクター）も判定する。`pre-push-guard.sh` は、`gh api` の `pulls/<n>/ccr/auto_merge` による auto-merge の有効化と、`-i` とまとめて書いたメソッドの指定（`-iXPUT`）を判定する。consumer は `plugin_sha` を上げる PR で、写しと `.claude/settings.json` の matcher を一緒に変える（README の「フック」）

## [0.1.32] - 2026-12-23

### 変更
- 開発 VPS（`vps/`、`claude-vps.sh` 0.2.0）: 設定 `ALLOW_BYPASS_PERMISSIONS` をなくし、ホストでは bypassPermissions を常に禁じる。`SSH_PORT` は 1023 までにした。開発者の公開鍵を root が持つファイルに移した。0.1.0 で設定した VPS では、`/etc/claude-vps/config.env` から `ALLOW_BYPASS_PERMISSIONS` の行を消し、`host` の後に開発者ごとに `user-add` をやり直す

### 修正
- 開発 VPS: `ADMIN_USERS` から外した管理者が SSH で入れる問題、`docker build` とコンテナの中にプロキシの設定が渡らない問題、AF_SMC のソケットで外向きの制限を避けられる問題を直した
- 開発 VPS: `/` の再マウントに失敗したときに `/etc/fstab` を戻す。`EGRESS_MODE` を guard に変えたときに、GitHub の URL の書き換えを消す。手順書の抜けと誤りを直した

## [0.1.31] - 2026-12-23

### 変更
- templates/CLAUDE.md、core-dev、repo-workflow プラグイン: Codex によるレビューを、ユーザーが明示的に指示したときだけにした。既定のレビュアーは、実装や立案と別の Claude モデルである（core-dev 0.2.12、repo-workflow 0.2.8）

## [0.1.30] - 2026-12-22

### 追加
- 開発 VPS の共通セットアップを足した（`vps/`）。`claude-vps.sh` は、Ubuntu 24.04 / 26.04 のホストの設定（SSH、ファイアウォール、外向き通信の許可リスト、資源の上限、Claude Code の managed settings）、開発者の追加と停止、状態の検査、クローンごとのプラグインの導入（`repo-setup`）を行う。設計書と手順書は `vps/docs/`

プラグインの内容と版は変えていない。0.1.29 は #60 で使う。

## [0.1.29] - 2026-12-22

### 変更
- templates/CLAUDE.md、core-dev、java-dev、python-dev、web-dev プラグイン: 別のモデルによるレビューの時期を、PR の作成前（PR を使わない場合は push 前）にまとめて 1 回にした。編集やコミットのたびのレビューを求める記述を消した。マージ前のレビューを定めるリポジトリの規則は、そのまま効く。
- templates/CLAUDE.md: 「調査と再利用」を求める範囲を、すべての新規実装から、コードベースにないユーティリティ、ライブラリ相当のもの、部品を新しく作るときに限った。
- core-dev プラグイン: config-sync の `cp` と意味編集を、毎回サブエージェントに委譲する指示を消した。

### 修正
- docs プラグイン: cognitive-rhythm-writing の点検手順の番号と、残してよい形の数の誤りを直した。

プラグインの版は、core-dev 0.2.11、docs 0.2.6、java-dev 0.1.4、python-dev 0.1.2、web-dev 0.1.2 である。

## [0.1.28] - 2026-12-22

### 修正
- repo-workflow プラグイン: release-prep の main へのマージで、`reason=check-pending` のやり直しの前にも Issue 番号を集め直す。コメントの補完は、引数の PR（手順 1 から入るときは head が H のマージ済みの PR）を対象にし、自分が投稿したコメントだけを印にする。beta までのリリースの範囲を前回のリリース PR の head からの履歴で決め、リリース PR の作成からマージまでの間に develop に入った PR が漏れないようにした。`self-protected` の説明を `merge-pr.sh` の対象に合わせた。`merge-pr.sh` の先頭の説明と README の再開の手順を、コメントの補完の条件にそろえた。PR 本文の一覧と Issue の一致は、スクリプトでは確かめない（#53、repo-workflow 0.2.7）

## [0.1.27] - 2026-12-22

### 変更
- repo-workflow プラグイン: merge-pr.sh は、証跡の行（`develop-merge-evidence`、`main-merge-evidence`）の前後の空白（CR を含む）を除いてから、行の全体を比べる。この動作を仕様とし、README の develop 用モードの条件に書いた。後ろに文字が続く行を証跡としない試験を足した（#51）
- repo-workflow プラグイン: merge-pr.sh の引数エラーのときの標準エラーの使用法は、0.1.22（#43）から、どのモードでも 4 つのモード（`check`、`merge`、`check-main`、`merge-main`）を出す。終了コード（2）と標準出力の `result=invalid-args` は変わらない（#51）

## [0.1.26] - 2026-12-22

### 修正
- docs プラグイン: docsys の文書の探索で、一覧は読めるが入れない空のディレクトリ（mode 0444）を NG にした。文書の拡張子でないシンボリックリンクの項目はリンク先をたどって判定せず、無視する。Windows で失敗したファイルと文書のルートが別のドライブのとき、`os.path.relpath` の `ValueError` で落ちずに `NG` を出す。生成する HTML は変わらない（docs 0.2.5、#48）

## [0.1.25] - 2026-12-20

### 修正
- docs プラグイン: 図だけの依頼（「PlantUML でシーケンス図を描いて」「Mermaid で図を」など）を受けるスキルを uml-svg に決めた。uml-svg は PlantUML・Mermaid を名指しされても SVG を作る。html-handout は図だけの依頼に使わず、Mermaid・PlantUML は資料の中に図を入れる明示指示があるときだけ使う（#41、docs 0.2.4）
- docs プラグイン: 「設計書そのものを HTML のスライドで」という依頼で、html-design-doc と frontend-slides が互いに渡し合わないようにした。設計書は html-design-doc が作り、スライドは設計書とは別の成果物として frontend-slides が作る（#41）

## [0.1.23] - 2026-12-13

### 変更
- repo-workflow プラグイン: スキルをフェーズに合わせた。フェーズは origin の main の `.claude/repo-workflow.json` の `phase` から読む（pr-handoff の「フェーズ」）。design から beta までは、独立レビューを PR ごとに 1 回行って結果を PR にコメントし、証跡を `develop-merge-evidence: ... review=APPROVE reviewed=<R>` の形で書く。セキュリティに関係しない HIGH の不具合は `review-finding` の Issue にして延期できる（CRITICAL、セキュリティの指摘、AC の FAIL は止めて直す）。全件の検査（run-checks.sh）を求めない。release-prep は develop -> main の PR を作り、`merge-pr.sh` の `check-main` と `merge-main` でマージする。issue-launch の親セッションは、子の PR のマージの後に同じ手順で main へマージする。design から beta までは、受入テスト手順書は作るが、実施を待たずに main へマージする。bugfix 以降は従来の手順のまま（#44、repo-workflow 0.2.6）
- repo-workflow プラグイン: issue-launch の子の固定の指示に、どのフェーズでも main へマージしない文を足した（#44）
- core-dev プラグイン: code-review に、呼び出し側が design から beta のフェーズを渡したときだけ、セキュリティに関係しない HIGH の不具合を Issue 化を条件に `VERDICT: APPROVE` とする例外を足した。セキュリティの指摘と AC の FAIL が残るときは、重大度とフェーズによらず `VERDICT: REQUEST_CHANGES` とする（#44、core-dev 0.2.10）

## [0.1.22] - 2026-12-11

### 追加
- repo-workflow プラグイン: merge-pr.sh に develop -> main の PR 用のモード `check-main` と `merge-main`（`--pr <n> --head <H> --main <M>`）を足した。フェーズが design から beta で、base が main の PR が 1 件以上マージ済みのときだけ進む。証跡 `main-merge-evidence: head=<H> main=<M> phase=<p>`、M..H の各コミットが develop にマージされた PR のマージコミットで `develop-merge-evidence` を持つこと、PR と含まれる PR とそれぞれの Issue の止めるラベル、特定できない Issue の関連付けがないこと、PR ごとと M..H の変更が自己保護のパス（`.claude`、`.github`、`scripts` の全体と指示のファイルなど）と `gated_paths` に当たらないこと、レビュー、チェック（0 件は止めない）を確かめる。`merge-main` は PUT の直前に変わりうるものをすべて読み直し、PUT は 1 回だけ行い、マージ先、マージコミットの親、実行者を照合する（#43、repo-workflow 0.2.5）

### 修正
- repo-workflow プラグイン: merge-pr.sh の断片の照合を `.claude/ext/` の下の 1 階層だけにした（それより深い `repo-workflow.json` を断片として扱い、`phase-change` や `unknown step=phase-change` で止めていた）（#43）
- repo-workflow プラグイン: merge-pr.sh の `gh api` の宛先を origin の URL のホストに `GH_HOST` で固定した（ホストのない URL、セッションのプロキシ、`ssh.github.com` は github.com）。`GH_HOST` か `GH_REPO` のホストが違えば `unknown step=host-mismatch`、origin の URL が決まった形でなければ `unknown step=origin-url` で、何も読まずに止める。main 用モードは GitHub の PR の base の sha が M でなければ `base-moved` で止める（#43）
- repo-workflow プラグイン: merge-pr.sh がチェックの一覧を引数ではなく標準入力で jq に渡すようにした（一覧が大きいと引数の長さの上限を超えて `unknown step=check-runs` で止まっていた）（#43）
- repo-workflow プラグイン: merge-pr.sh の `check` と `merge` が、コミットの status を全ページ読み、読めた件数が `total_count` より少ないチェックの一覧では判定しないようにした。クローズキーワードの `OWNER/REPO#N` と Issue の URL の形も、同じリポジトリなら紐付く Issue として止めるラベルを確かめる。`git` の `refs/replace` を無効にして読む（#43）

### 変更
- README: main 用モードの条件、自己保護のパス、フェーズを変える手順、セッションの制限が技術的に強制できないこと、受け入れている残余リスクを書いた

## [0.1.21] - 2026-12-11

### 変更
- repo-workflow プラグイン: merge-pr.sh が origin の main を固定した sha の `.claude/repo-workflow.json` の `phase`（design、prototype、alpha、beta、bugfix、production。ないときは production）を読み、design から beta では証跡 `develop-merge-evidence: head=<H> develop=<D> review=APPROVE reviewed=<R>` も受け付けるようにした（R が H の祖先であることを compare API で確かめ、R から H までの変更を警告に出す）。PR が合成済み設定か断片の `phase` を変えるときは `phase-change` で止め、`merge` は条件を 2 回確かめた後、PUT の直前に PR、紐付く Issue、レビュー、main と develop の先頭を読み直して 2 回目と比べ、曖昧な応答の後はマージ先の base、head、マージコミットの親を照合する。引数と終了コードは変えていない（#42、repo-workflow 0.2.4）
- README: repo-workflow の設定ファイルに `phase` を足し、`merge-pr.sh` のフェーズの読み方、証跡の形、残余リスクを書いた

## [0.1.20] - 2026-12-11

### 修正
- docs プラグイン: docsys の文書の探索で読めないディレクトリを飛ばさず、`build` も `check` もそのパスを挙げて NG にした（docs 0.2.2、#46）

## [0.1.19] - 2026-12-10

### 変更
- docs プラグイン: 設計書そのものは Mermaid の図やインタラクティブ版を求められても html-design-doc で作り、図は uml-svg の SVG にすると、html-design-doc、html-handout、uml-svg に書いた。html-handout は設計書とは別の資料を明示的に求められた時だけ使う（docs 0.2.1）
- docs プラグイン: uml-svg の発動条件を description にそろえ、figure の確認を build の後の check にし、`*_review.md` を人に渡さない作業メモにし、package-plan.md に pkgplan.py と diagsvg.py を一緒にコピーすると書いた
- docs プラグイン: html-handout の見本の文面と出力ファイル名の例を、設計書以外の資料に直した
- core-dev プラグイン: config-sync の対応表（sync-map.tsv）の html-handout の既知の差分を更新した（core-dev 0.2.9）
- MIGRATION.md: html-handout の構成の記述から embed_images.py を除いた

## [0.1.18] - 2026-12-10

### 追加
- docs プラグイン: docsys（設計書の正本 `.doc.yaml` から HTML を決定論的に生成し、`check` で一致を確かめる生成器。#32、#36、docs 0.1.8〜0.1.9）
- docs プラグイン: html-handout スキル（設計書以外の HTML 資料。講義資料の PDF 保存、手順 D のインタラクティブ版、Mermaid、PlantUML。html-design-doc から `pack_doc.py`、`references/`、試験を移した）（docs 0.2.0）

### 変更
- docs プラグイン: html-design-doc を、`.doc.yaml` を書いて `docgen.py build` で HTML を生成する手順に書き換えた。手書き HTML の手順は html-handout に移した
- docs プラグイン: uml-svg の部品の参照先を `docsys/diagrams/` にし、設計書の `figure` に取り込む SVG の決まりを追加した。`scripts/diagsvg.py` と `scripts/pkgplan.py`（互換の入口）を削除した
- docs プラグイン: markdown-conventions に、md は人間が読まないメモだけに使い、README.md と CONTRIBUTING.md は md のままとする決まりを追加した
- docs プラグイン: doc-reviewer が `.doc.yaml` を対象にできるようにした。frontend-slides の誘導を html-design-doc と html-handout に直した
- core-dev プラグイン: config-sync の対応表（sync-map.tsv）の CCP 側の html-design-doc を html-handout に直した（core-dev 0.2.8）
- README、MIGRATION.md、marketplace.json: スキル一覧、スキル分割の対応表、docs の説明を更新した

## [0.1.17] - 2026-11-24

### 変更
- core-dev プラグイン: orchestration-core を個人設定の現行の版に同期した。モデルの早見表を SKILL.md だけに置き、4 軸の採点を判断基準に改め、メインセッションが 1〜2 行の自明な修正を直接行ってよいことを明記し、/compact と「残り 20%」の規則を削除し、Fable の用途を最重要タスクの検証・レビュー、重要な設計、大規模な計画に限り、エスカレーションの最後をユーザーへの報告とし、git の操作に jj の操作を併記し、`model` と `effort` の解決順を記載し、Workflow ツールをユーザーが求めたときだけ使うよう変更し、Codex の呼び出しの記述を実際の動作に合わせ、強調語を条件と動作の文に置き換え、重複した規則を参照先の記述に置き換えた。既定のサブエージェントを Sonnet に変更した（core-dev 0.2.5）
- core-dev プラグイン: config-sync の対応表（sync-map.tsv）を更新した
- templates/CLAUDE.md: 上記の規則の変更に合わせて更新した

## [0.1.16] - 2026-11-17

### 追加
- repo-workflow プラグイン: issue-launch スキル（ワーカープールがセッションを起動できるまでの暫定の起動。人間が起動した親セッションが、ai:ready の Issue ごとに子のクラウドセッションを固定の指示で 1 件ずつ起動し、起動の前と子の完了の後に状態を確かめる。ロック claude/active-work は使わない）（repo-workflow 0.1.1）

### 変更
- repo-workflow プラグイン: スケジュールタスクを使わない決定（#8 の D4）により、issue-pickup スキルと pickup.sh を凍結した（新しい作業には使わず、ワーカープールへの移行で削除する。pickup.sh queue は親セッションが読み取りだけで使ってよい。issue-pickup の 2.0 と 2.0.1 はほかのスキルが参照する手順として残す）
- repo-workflow プラグイン: issue-to-pr、pr-handoff、release-prep で、クラウドセッションで拒否される GraphQL の gh pr / gh issue のサブコマンドの代わりに、REST（gh api）と GitHub MCP の手段を先に書き、gh のサブコマンドはローカルのセッションの別の手段として併記した。issue-to-pr の着手条件に、最後に ai:ready を付けた人の権限の確認と、develop にマージ済みの PR がないことの確認を加えた
- README: repo-workflow の説明を、スケジュールタスクから暫定の起動（issue-launch）と凍結の記述に改めた

## [0.1.15] - 2026-11-17

### 追加
- repo-workflow プラグイン: テンプレートから作ったリポジトリの issue-to-pr、pr-handoff、release-prep、issue-pickup の 4 スキル、merge-pr.sh と pickup.sh、push のガードのフック（hooks/hooks.json）とそのテストを、claude-dev-template から移して追加（repo-workflow 0.1.0）
- repo-workflow プラグイン: リポジトリごとの値を consumer の設定ファイル `.claude/repo-workflow.json`（`plugin_sha`、`gated_paths`、`pre_check_commands`）に書く形にした。merge-pr.sh は `gated_paths` を origin の main の設定ファイルから読み、ないか形が正しくないときは止める。スキルと手順書は、merge-pr.sh と pickup.sh を `plugin_sha` のコミット（claude-common-plugins の main の履歴にあることを確かめる）から一時ディレクトリへ取得して使う

### 変更
- README: repo-workflow がフックとスクリプトを同梱することと、設定ファイルと sha の固定の手順を記載

## [0.1.14] - 2026-11-14

### 追加
- python-dev プラグイン: Python の API スタック（FastAPI、Pydantic、pytest、uv）向けに、python-conventions、fastapi-patterns、pytest-testing の 3 スキルと、python-reviewer エージェントを追加（python-dev 0.1.0）

## [0.1.13] - 2026-11-14

### 追加
- web-dev プラグイン: TypeScript の Web スタック（React + Vite、Hono、Vitest）向けに、typescript-conventions、react-patterns、hono-patterns、vitest-testing の 4 スキルと、web-reviewer エージェントを追加（web-dev 0.1.0）

## [0.1.12] - 2026-11-10

### 削除
- docs プラグイン: workshop-slides スキル（training-project-skills へ移動）（docs 0.1.6）

## [0.1.11] - 2026-11-09

### 追加
- docs プラグイン: workshop-slides スキル（研修設計書から、段階表示や回答例のクリック表示・作業タイマー付きの HTML スライド、手書き用ワークシート、ステークホルダー向け概要 HTML を作成して検証し、設計書へ反映する）（docs 0.1.5）
- core-dev プラグイン: changelog-commit にリリースPRモードを追加（main への直接 push を禁止し統合ブランチを置くリポジトリでは、リリースブランチから PR を作成し、タグは作成しない）（core-dev 0.2.4）

### 変更
- core-dev プラグイン: 統合ブランチを定めたリポジトリでは、PR の base を統合ブランチにするよう変更
- core-dev プラグイン: PR で CI を実行しないリポジトリでは、ローカルのテスト結果と独立レビュー結果を PR に残し、CI 状態を NOT_CONFIGURED と記録するよう変更
- core-dev プラグイン: config-sync で claude-dev-template の CLAUDE.md を、全文コピーではなく共通部だけの意味編集で同期するよう変更

## [0.1.10] - 2026-11-02

### 追加
- docs プラグイン: uml-svg スキル（UML 8 種と構成案パッケージ図を、編集できて拡大しても劣化しない手書き SVG で作図。画像の再現と文章からの新規作図に対応し、PNG 描画と記法チェックリストで検証）。自動発動は UML 図の依頼時のみで、構成案パッケージ図・画像再現・UML 以外の図は明示呼び出し時のみ（docs 0.1.4）

### その他
- Python のキャッシュファイルを追跡対象外に設定

## [0.1.9] - 2026-10-30

### 変更
- core-dev プラグイン: orchestration-core の Codex レビュー effort を xhigh から high に変更（core-dev 0.2.3）
- core-dev プラグイン: Codex の config.toml 既定 effort を xhigh と記載していた箇所を修正

## [0.1.8] - 2026-10-27

### 追加
- docs: html-design-doc: SVG 作図の規約（配色・寸法・title/desc・矢印）

### 変更
- docs: html-design-doc: 作図の既定を Mermaid から SVG 直書きに変更（Mermaid・PlantUML は明示指示時のみ）
- docs プラグインのバージョンを 0.1.3 に更新

## [0.1.7] - 2026-10-23

### 変更
- core-dev の changelog-commit: タグの作成を major / minor のバンプ、またはユーザーがタグ作成を明示した場合だけに変更。build（引数なしの既定を含む）ではタグを作成せず、GitHub Release も作成しない
- core-dev プラグインのバージョンを 0.2.2 に更新

## [0.1.6] - 2026-10-21

### 変更
- core-dev の orchestration-core: サブエージェントの effort はモデルごとの既定を使う方針に変更。Agent ツールの `effort` と Workflow の `opts.effort` はユーザーが明示した場合のみ指定し、委譲文冒頭で思考の深さを指示する運用を廃止
- core-dev の config-sync: 同期拠点に claude-dev-template を追加。同期対象は CLAUDE.md のみで、templates/CLAUDE.md を同期元とする
- core-dev プラグインのバージョンを 0.2.1 に更新

## [0.1.5] - 2026-10-19

### 追加
- core-dev の orchestration-core に Agent Teams の運用ルール（チームメイトの役割規則、チームを組む判断基準、チームメイトのモデル選択、チームメイト起動文の雛形）
- テンプレート CLAUDE.md に Agent Teams の節（自分の立場の判定、チームを組む条件）
- docs: html-design-doc に pack_doc.py（原稿の CSS・JS・画像を 1 つの単体 HTML にまとめる）を追加。印刷時は目次が PDF の 1 ページ目になり、図の `figure` / `figcaption` と手動改ページ用のスタイルを追加

### 改善
- docs: html-design-doc の原稿は CSS・JS を `<link>` / `<script src>` で参照する構成に変更。テンプレートが大幅に短くなり、検証は pack_doc.py の実行に一本化

### 変更
- core-dev プラグインのバージョンを 0.2.0 に更新
- config-sync の同期対象表を pack_doc.py・test_pack_doc.py の追加に合わせて更新

### 削除
- docs: html-design-doc の embed_images.py（画像の data URI 化は pack_doc.py に統合）

## [0.1.4] - 2026-10-05

### 追加
- core-dev に orchestration-core スキル（モデルルーティング、委譲規律、エスカレーション、検証）

### 変更
- テンプレート CLAUDE.md を縮小し、方針の詳細を core-dev:orchestration-core 参照に変更。スキル未導入時に core-dev プラグインをインストールする指示を追加
- README と MIGRATION を orchestration-core の同梱に合わせて更新

### 削除
- テンプレート CLAUDE.md のモデル割り当て以降の方針詳細、ワークフロー（機能実装ワークフローを除く）、タスク管理、コア原則、スキルの利用の各節

## [0.1.3] - 2026-09-25

### 変更
- config-sync の同期対象外リストを更新（coding-standards / api-design を対象外から外す）

## [0.1.2] - 2026-09-14

### 追加
- core-dev: config-sync スキル（HOME・training-project-skills・claude-common-plugins の3拠点で CLAUDE.md / rules / skills / commands を同期し、差分を検査する）
- docs: html-design-doc に手順D「インタラクティブ・ビジュアル版」を追加（KPIタイル・タブ・シナリオ切替などの表示切替を持つ経営層向け資料。ダッシュボード型・スクロール物語型・フロー中心型の3レイアウトから選択。JavaScript無効時と印刷時にも全内容が読める段階的強化）

### 改善
- docs: html-design-doc の検証手順に手順D向けチェック（JavaScript無効表示・印刷展開・外部参照ゼロ・id/aria 整合）を追加

## [0.1.1] - 2026-09-04

### 改善
- 飾らない文章（mannered prose 禁止）ルールをテンプレート CLAUDE.md と全レビュアー/プランナーエージェントに追加（Fable 5.1 ガイド準拠）
- インストール手順の既定を --scope project に変更

## [0.1.0] - 2026-09-03

### 追加

- Claude Code 共通プラグインマーケットプレイス `mori-claude-tools` を新設（core-dev / java-dev / dotnet-dev / docs の 4 プラグイン、24 スキル、6 エージェント）
- core-dev: コーディング規約・コードレビュー・TDD・セキュリティチェック・Git 運用・API 設計・テスト実行規律・CHANGELOG リリースのスキルと、code-reviewer / security-reviewer / planner エージェント
- java-dev: Java / Spring Boot の規約・セキュリティ・テスト・パターン・検証ループのスキルと java-reviewer エージェント
- dotnet-dev: C# / ASP.NET Core / EF Core の規約・セキュリティ・テスト・パターンのスキルと dotnet-reviewer エージェント
- docs: 日本語テクニカルライティング・Markdown 規約・HTML 設計書・Office 文書ツール・HTML スライドのスキルと doc-reviewer エージェント
- チーム共有 CLAUDE.md テンプレート（templates/CLAUDE.md）
- タグ push で GitHub Release 作成と Slack 通知を行うリリースワークフロー

### その他

- 移行元・ローカル専用設定・削除候補を記録した MIGRATION.md を同梱
