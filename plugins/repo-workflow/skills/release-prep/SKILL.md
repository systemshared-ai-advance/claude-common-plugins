---
name: release-prep
description: リリース準備として、リリースブランチの作成、CHANGELOG エントリの追記（バージョンは見出しにのみ存在する）、受入テスト手順書の作成、develop 宛てのリリース PR の作成と develop へのマージ、後続の develop -> main PR 用の Closes 一覧と人間が確認する変更の一覧の作成、人間が頼んだときの develop -> main PR の作成、フェーズが beta までのときの develop -> main PR の main 用モード（merge-pr.sh の check-main、merge-main）でのマージを行う。「リリース準備をして」「vX.Y.Z のリリース PR を作って」「リリースに含まれる Issue を集めて」「develop -> main の PR を作って」「main へマージして」と言われた時に使用する。
argument-hint: "<X.Y.Z またはバンプ種別>"
---

# release-prep

リリース PR（`claude/release-vX.Y.Z` -> `develop`）を用意し、`repo-workflow:pr-handoff` の手順で `develop` へマージする。運用ルールの正は、作業するリポジトリの `.claude/rules/repository-workflow.md` の 3.1、第4節と第7節、`CONTRIBUTING.md` の「リリースの流れ」。リポジトリの `.claude/rules/` に追加のゲート（例: 8.1）や、リリースについての追加の規則があれば、それにも従う。

共通スキル（`core-dev`）は名前で参照し、内容をここに複製しない。

- CHANGELOG の記載ルール（機能単位の集約、実装詳細を書かない）だけを `core-dev:changelog-commit` から参照する。そのブランチ作成・バージョン検出・コミット・PR 作成の手順は使わない（ブランチと PR は下の手順で作る）
- 委譲と受入判定: `core-dev:orchestration-core`
- Git 操作: `core-dev:git-workflow`

GitHub の操作は、`repo-workflow:issue-to-pr` の「GitHub の操作の手段」に従い、REST（`gh api`）か GitHub MCP の手段を先に使う。`gh pr` のサブコマンドの多くは GraphQL を使い、クラウドセッションでは拒否される。下の手順で併記した `gh pr` のサブコマンドは、ローカルのセッションで使える別の手段である。`gh run list` と `gh run view` は REST を使い、クラウドセッションでも動いた（2026-11-17）。

バージョンは `docs/CHANGELOG.md` の `## [X.Y.Z] - YYYY-MM-DD` 見出しにだけ持つ。`package.json` があっても、その `version` は使わず、更新もしない。`changelog-commit` のバージョン検出（`package.json` の参照）には頼らない。

## 手順

1. **前提の確認**
   - 人間から `X.Y.Z` またはバンプ種別（major / minor / build）を受け取る。バンプ種別だけの場合は、`docs/CHANGELOG.md` の先頭見出しのバージョンから `X.Y.Z` を計算し、人間に確認する。指定がなければ報告して止まる。
   - `git fetch origin +refs/heads/main:refs/remotes/origin/main +refs/heads/develop:refs/remotes/origin/develop` の後、`git rev-parse --verify 'refs/remotes/origin/develop^{commit}'` で `develop` の先頭コミット（以下 D）を取得する。この節では、`main` と `develop` を git のコマンドに渡すときは短い名前（`origin/main`、`origin/develop`）を使わず、完全な名前か sha を使う（理由は `repo-workflow:issue-pickup` の 2.0 の手順 1）。
   - beta までと `bugfix`（フェーズは `repo-workflow:pr-handoff` の「フェーズ」の手順で読む）は、この項の `bash scripts/run-checks.sh` と `pre_check_commands` を実行せず、記録に「全件の検査は行っていない（フェーズ `<p>`）」と書いて次の項へ進む（人間が現在の会話で頼んだときは、下と同じく実行し、その結果を書く。`production` へフェーズを変える PR での実行は、下の「Closes 一覧と人間が確認する変更の一覧」の手順 8）。`production`（`phase` のキーがないリポジトリを含む）は、`develop` の先頭のツリーで `bash scripts/run-checks.sh` を実行する。これは全件の検査を実行する契機の 1 つである（作業ブランチの PR では実行しない。もう 1 つの契機は、所有者が対話のセッションで依頼したとき）。別の作業ツリー（`git worktree add --detach <ディレクトリ> <D>`）で実行するか、`git switch --detach <D>` の後で実行する。実行の前に `git status --short` が空である（未コミットの変更と未追跡のファイルがない）ことを確認し、空でなければ報告して止まる。`run-checks.sh` の前に、同じ作業ツリーで、`origin` の `main` の `.claude/repo-workflow.json`（`repo-workflow:issue-pickup` の 2.0 の手順 1 のとおり、`refs/remotes/origin/main` から求めた sha で読む）の `pre_check_commands` を順に実行する（同じく 2.0.1）。どれかが失敗したら報告して止まる。終了コード 0 のときだけ `PASS`。失敗なら報告して止まる。
   - 続けて `gh api "repos/{owner}/{repo}/actions/workflows/ci.yml"` で `ci.yml` があるかを確かめる。`HTTP 404` で失敗したときは `ci.yml` がないリポジトリで、上の項の結果（`run-checks.sh` を実行したときは、その `PASS`）だけで判定し、この項の残りを行わない。ほかの失敗のときは報告して止まる。`ci.yml` があれば、`gh run list --workflow ci.yml --commit <先頭の sha> --json databaseId,status,conclusion,createdAt,url` を読み、実行ごとに `gh run view <id> --json jobs` で OS ごとの結論を読む。その sha に対する実行のうち、ある OS のジョブの結論が `failure` または `timed_out` で、同じ OS についてそれより後に成功した実行がないものがあれば、CI が失敗しているとして報告して止まる。実行がなければ `NOT_CONFIGURED` と記録する。判定できないとき（実行中、結論を読めない、どの OS のジョブか分からないなど）は、報告して止まる。
2. **リリースブランチ**: 同名のブランチが既にないことを `git ls-remote --heads origin claude/release-vX.Y.Z` で確認し（出力に名前（2 列目）が `refs/heads/claude/release-vX.Y.Z` と完全に一致する行がないこと。`ls-remote` のパターンは名前の末尾でも一致するため、出力が空かどうかでは判断しない。コマンドが失敗したときは確認できないものとして止まる）、同じバージョンの Open の PR がないことを `gh api --paginate "repos/{owner}/{repo}/pulls?state=open&per_page=100" --jq '.[] | [.number, .head.ref] | @tsv'`（ローカルでは `gh pr list --state open --json number,headRefName` でもよい）で確認する。どちらかがあれば、作らずに報告して止まる。なければ `git switch -c claude/release-vX.Y.Z <D>` で作る。
3. **CHANGELOG エントリ**: `docs/CHANGELOG.md` のアンカー行（`<!-- 新しいエントリはこの行の直下に追加 -->`）の直下に、`## [X.Y.Z] - YYYY-MM-DD` の見出しで直接追記する。既存エントリの書式（`### 追加` / `### 変更` / `### 修正`）に従い、`core-dev:changelog-commit` の記載ルールに沿って機能単位で簡潔に書く。内容は、前回のリリース以降に `develop` へマージされた PR（下の Closes 一覧の手順 1〜2 で集めたもの）から作る。`package.json` やその他のバージョンファイルは作らない。
4. **受入テスト手順書**: `docs/acceptance/vX.Y.Z.md` を `docs/acceptance/README.md` の書式で作る。`X.Y.Z` は CHANGELOG に追記した見出しのバージョンと一致させる。このリリースに含まれる Issue の AC ごとに、手順・期待結果・判定欄（未実施）を持つブロックを置く。実施は人間がテスト環境で行う。Claude は実施しない。
5. **コミットと push**: CHANGELOG と受入テスト手順書を意味のある単位でコミットし（メッセージは `<type>: <description>`）、`git push -u origin claude/release-vX.Y.Z` で push する。
6. **リリース PR**: 手順書をコミットした後に、base が `develop` の Draft PR を、GitHub MCP の `create_pull_request`（`draft=true`）、または `gh api -X POST repos/{owner}/{repo}/pulls --input <JSON>` で作る（ローカルでは `gh pr create --draft --base develop` でもよい）。本文の節の名前と順は `repo-workflow:pr-handoff` の手順 7 と同じで、`docs/acceptance/vX.Y.Z.md` へのリンクは「人間が見るべき点」に書く。紐付く Issue がないため、手順 1〜6 の成果物の確認項目を「受入基準の判定」の表に AC として書く（リポジトリの規則の 3.1 の手順 5）。CI 状態の書き方は `repo-workflow:pr-handoff` と同じ。人間に `ci.yml` の手動実行を依頼しない。
7. **`develop` へのマージ**: `repo-workflow:pr-handoff` の手順（`repository-workflow.md` 3.1）でリリース PR を `develop` へマージする。条件を満たさなければマージせずに止まる。bugfix 以降は、受入テストを `develop` -> `main` の前に人間が実施する。beta までは、受入テスト手順書は作るが、`main` へのマージは受入テストの実施を待たない。`main` へのマージは、この手順に続けては行わず、下の「main へのマージ」の節の条件のときだけ行う。Claude は受入テストを実施しない。

## Closes 一覧と人間が確認する変更の一覧（後続の `develop` -> `main` PR 用）

GitHub は `Closes` を `main` に届いたときだけ働かせるため、`develop` -> `main` の PR 本文に全 Issue を列挙する必要がある。その一覧を作る。あわせて、人間が確認する変更の一覧を作る（bugfix 以降は `main` へのマージの前に、beta までは Claude のマージの後に人間が読む。`repository-workflow.md` 第4節）。

1. 直近の `main` へのマージ日時を求める。`gh api --paginate "repos/{owner}/{repo}/pulls?state=closed&base=main&per_page=100" --jq '.[] | select(.merged_at != null) | [.number, .merged_at] | @tsv'`（ローカルでは `gh pr list --base main --state merged --json number,mergedAt --limit 20` でもよい）の結果から `merged_at` が最大のものを取る。結果が空（初回リリース）の場合は日時を使わず、`git log refs/remotes/origin/main..refs/remotes/origin/develop` の範囲を対象とする（手順 1 で両方を取得済み）。beta まで（`repo-workflow:pr-handoff` の「フェーズ」）は、PR ごとに `main` へマージするため、リリース PR の CHANGELOG と受入テスト手順書の範囲には `main` へのマージ日時を使わず、日時ではなく履歴で境を決める。`gh api --paginate "repos/{owner}/{repo}/pulls?state=closed&base=develop&per_page=100" --jq '.[] | select(.merged_at != null) | {number, head: .head.ref, head_sha: .head.sha, merged_at}'` の結果のうち、head が `claude/release-v` で始まるマージ済みの PR（今回のリリース PR を除く）で `merged_at` が最大のものの `head.sha`（以下 P。前回のリリース PR を作ったときの `develop` の先頭を含む）を境にする。前回のリリース PR を作った後で、そのマージより前に `develop` へマージされた PR も、今回の範囲に入る。そのような PR がなければ、`develop` にマージ済みのすべての PR を対象にする。
2. beta までで手順 1 の P があるときは、日時で絞らず、`git rev-list --first-parent <D> ^<P>` の各コミットから、下の「main へのマージ」の手順 3 と同じ規則で `develop` の PR を求める（前回と今回のリリース PR は除く。特定できないコミットがあれば止まって報告する）。それ以外のときは、手順 1 で決めた境（直近の `main` へのマージ日時）より後に `develop` へマージされた PR を集める。境がないとき（初回リリース、beta までで前回のリリース PR がない）は、日時で絞らず、手順 1 に書いた範囲のすべてを対象にする。`gh api --paginate "repos/{owner}/{repo}/pulls?state=closed&base=develop&per_page=100" --jq '.[] | select(.merged_at != null) | {number, title, body, head: .head.ref, head_sha: .head.sha, merged_at}'` の結果のうち、`merged_at` が境より後のものを使う（ローカルでは `gh pr list --base develop --state merged --search "merged:>=<日時>" --json number,title,body,headRefName,headRefOid,mergedAt,closingIssuesReferences --limit 200` でもよい。`merged:>=` は境界を含むため、`mergedAt` で再確認し、境以前のものは除く）。
3. Issue 番号は主に、各 PR 本文の `Closes` / `Fixes` / `Resolves` `#N` の行と、head のブランチ名の `claude/<n>-` から集める。ローカルの `gh pr list` で取得したときの `closingIssuesReferences` は補助とする（GraphQL だけの項目で、デフォルトブランチ以外が base の PR では通常空になる）。重複を除き、リリース PR 自身は対象に含めない。
4. 次の形式で出力する。PR 本文の「含まれる Issue」に貼れる形にし、Issue 番号ごとに由来の PR 番号と行ったことを同じ行に併記する。

```
Closes #12（#21: 行ったこと）
Closes #15（#24: 行ったこと）
```

5. Issue 番号を持たない PR があれば、一覧とは別に「Issue 未紐付けの PR」として報告する。推測で Issue 番号を補わない。
6. `main` へのマージ前に人間が確かめる変更の一覧を作る。手順 2 の PR ごとに、本文の「人間が見るべき点」を読み、`gh api --paginate "repos/{owner}/{repo}/pulls/<n>/files?per_page=100" --jq '.[] | [.filename, (.previous_filename // "")] | @tsv'`（ローカルでは `gh pr view <n> --json files` でもよい）のファイル一覧と突き合わせる（名前を変えたファイルは元の名前も見る）。`.github/`、`.claude/`、`CLAUDE.md`、認証・認可、決済、DB マイグレーション、依存の定義ファイル、検査とレビューの定義（`scripts/*.sh`（`scripts/run-checks.sh` を含む）、`scripts/*.py`、テスト（`**/tests/**`）、`REVIEW.md`）に当たる変更を、何をする変更か（ファイルのパスの一覧ではない）で、1 行に 1 件ずつ、PR 番号を添えて次の形式で出力する。本文の節に書かれていない、または本文と食い違う変更は、差分を読んで内容を書き、そのことを併記する。どの PR にもなければ「なし」と書く。

```
#21: develop へのマージの条件を CI から開発環境の検査に変えた
#24: ci.yml に pull_request のトリガーを足した（PR 本文の「人間が見るべき点」に記載なし）
```

7. リリース PR を作るときは、一覧を報告に添える。リリース PR の作成後に `develop` へマージされた PR は一覧に入らないため、`develop` -> `main` の PR を作る時点で、手順 1〜6 をやり直して一覧を作り直す。
8. `develop` -> `main` の PR は、人間が頼んだときに Claude が作る（人間が自分で作ってもよい）。head は `develop`、base は `main` で、Draft にしない（GitHub MCP の `create_pull_request`（`draft=false`）、または `gh api -X POST repos/{owner}/{repo}/pulls --input <JSON>`）。本文の節の名前と順は、リポジトリの規則（`repository-workflow.md` の第4節と 4.1）と `.github/PULL_REQUEST_TEMPLATE.md` に従う。手順 4 の一覧を「含まれる Issue」に、手順 6 の一覧を確かめる内容として「人間が見るべき点」に書く。検査の記録には、フェーズが `production` のとき（`phase` のキーがないリポジトリを含む）と、`production` へフェーズを変える PR のときは、`develop` の先頭で、上の「手順」の 1 と同じく実行した `bash scripts/run-checks.sh` の結果（PASS / FAIL、コミット、時刻）を書く。`production` へフェーズを変える PR では、その PR の head の sha で実行した結果に限る（`development-phases.md` の 5 章）。ほかの PR では「全件の検査は行っていない（フェーズ `<p>`）」と書く（人間が頼んで実行したときは、その結果を書く）。`develop` の先頭が変わったときは、新しい先頭で実行し直し、一覧と記録を書き直す。bugfix 以降は、マージは人間が行い、Claude はマージしない。beta までは、下の「main へのマージ」に従う。

## main へのマージ（beta まで）

フェーズ（`repo-workflow:pr-handoff` の「フェーズ」の手順で読む。以下 `<p>`）が beta までのときだけ、Claude が `develop` -> `main` の PR を作り、`merge-pr.sh` の main 用モード（`check-main`、`merge-main`）でマージする。bugfix 以降は、この節を使わず、一覧の手順 8 のとおり人間がマージする。規則がこの節と食い違うときは規則に従う。この節は、人間がこの会話で `main` へのマージを頼んだときと、`repo-workflow:issue-launch` の 4.1 から使う。リリース PR を `develop` にマージした後に、依頼なしで続けて行わない。この節で「一覧の手順」と書くのは、上の「Closes 一覧と人間が確認する変更の一覧」の節の手順である。

`main` へマージしてよいのは、人間が始めた対話のセッションと、`repo-workflow:issue-launch` の親セッションだけである。`repo-workflow:issue-launch` の子のセッションと、ワーカープールが起動したセッションは、この節を使わない。この制限は規則と運用で守るもので、技術的には強制できない（すべてのセッションが所有者のトークンを使う）。

マージするセッションは、手順 5 の `check-main` の前に、次の 4 つを確かめる（M と H は手順 1、PR は手順 3 で決まる）。`merge-pr.sh` はこれらを確かめない（`ci.yml` については、登録されたチェックの失敗と実行中だけを確かめる）。1 つでも満たさないとき、または決められないときは、`check-main` を実行せず、マージせずに止まって人間に報告する。H か M が変わったら確かめ直す。

- **運用の開始条件**（`development-phases.md` の 4.5）: 3 つの条件が揃ったことを、人間が現在の会話で伝えている（`repo-workflow:issue-launch` の親セッションでは、人間が起動するときに伝えている）。
- **`ci.yml` の自動実行**（同 4.3）: `ci.yml` の `on:` に `pull_request` がある（CI を導入した）リポジトリでは、H に対する自動実行が登録され、すべてのジョブが成功で終わっている。実行の探し方と待つ時間は `repository-workflow.md` の 3.1 の手順 4 と同じ。
- **`release.yml`**（同 3.3）: M の `.github/workflows/release.yml` の `on:` に `push` がない（ファイルがないときは満たす）。
- **人間の判断が要る変更**（同 3.3、4.1 の 10）: この PR と、含まれる PR の本文の「人間が見るべき点」に、人間の判断が要る点も未解決のリスクもない。何をする変更かの記載だけのときは満たす。規則のとおりに延期して Issue にした指摘は数えない。

1. **先頭の取得**: `git fetch origin +refs/heads/main:refs/remotes/origin/main +refs/heads/develop:refs/remotes/origin/develop` の後、M = `git rev-parse --verify 'refs/remotes/origin/main^{commit}'`、H = `git rev-parse --verify 'refs/remotes/origin/develop^{commit}'` とする。フェーズは M から読む。H が M の祖先なら（`git merge-base --is-ancestor <H> <M>` の終了コードが 0。M と H が同じときを含む）、マージするものがないので、下の「コメントの補完」だけを行って終わる。
2. **検査**: beta までは `bash scripts/run-checks.sh`（全件の検査）を実行しない（人間が現在の会話で頼んだときは実行してよい。実行したときは、下の文の代わりに結果（PASS / FAIL、コミット、時刻）を書き、FAIL ならマージせずに止まって報告する）。受入テスト（`docs/acceptance/`）の実施も待たない（手順書があっても、判定欄は未実施のままでよい）。PR 本文の検査の記録には「全件の検査は行っていない（フェーズ `<p>`）」と書く。
3. **PR**: head が `develop`、base が `main` の Open の PR を `gh api "repos/{owner}/{repo}/pulls?state=open&base=main&head={owner}:develop"` で探す。なければ、一覧の手順 8 と同じ手段で、Draft にせずに作る。あれば、その PR の本文を `gh api -X PATCH repos/{owner}/{repo}/pulls/<n> --input <JSON>` で書き直す。含まれる `develop` の PR は、日時ではなく履歴から求める: `git rev-list --first-parent <H> ^<M>` の各コミットについて、`gh api --paginate "repos/{owner}/{repo}/commits/<sha>/pulls?per_page=100"` の結果（全ページ）のうち、`merge_commit_sha` がそのコミットで、`base.ref` が `develop` で、マージ済みで、`head.sha` がそのコミットの 2 つ目の親である PR を取る。コミットの親が 2 つでないとき、当てはまる PR が 1 件でないときは、含まれる変更を特定できないので、止まって報告する（`merge-pr.sh` も同じ条件で確かめ、`reason=unattributed-commit` で止まる）。一覧の手順 3〜6 は、この PR の集合について行う。Issue 番号は、一覧の手順 3 の形ではなく、`merge-pr.sh` が紐付く Issue を読むのと同じ規則で集める: PR の `head.ref` が `claude/<n>-` で始まるときの n と、PR の本文に次の正規表現（jq の `scan`。大文字と小文字を区別しない）が一致したときの最後の数字。1 つ目か 2 つ目の括弧（`OWNER/REPO`）があるときは、同じリポジトリのものだけを使う（`OWNER/REPO` は大文字と小文字を区別せずに比べる）。

   ```
   (?i)\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?):?[ \t]+(?:([\w.-]+/[\w.-]+)?#|https?://(?:www\.)?github\.com/([\w.-]+/[\w.-]+)/issues/)([0-9]+)\b
   ```

   別のリポジトリの Issue を指すクローズキーワードがあれば、`merge-main` は `reason=linked-issue-unidentified` で止まる。本文は、その一覧を使い、規則と `.github/PULL_REQUEST_TEMPLATE.md` の節に従って、次を書く。
   - 「含まれる Issue」: 一覧の手順 4 の `Closes` の一覧（Issue ごとに由来の `develop` の PR の番号を併記する）と、含まれる `develop` の PR の番号の一覧（Issue を持たない PR も書く）。
   - 「人間が見るべき点」: 一覧の手順 6 の一覧。
   - 証跡の行 `main-merge-evidence: head=<H> main=<M> phase=<p>`。前後の空白を除いた行の全体がこの形と一致するように書く。H、M、`<p>`、含まれる PR から集めた Issue 番号の集合のどれかが変わったら、本文を書き直す。
4. **スクリプトの取得**: `repo-workflow:pr-handoff` の手順 9 と同じく、`repo-workflow:issue-pickup` の 2.0 の手順で、M の `.claude/repo-workflow.json` の `plugin_sha` から `merge-pr.sh` を一時ディレクトリに写す。取得できないときは止まって報告する。
5. **確認**: 手順の前に挙げた 4 つを確かめてから、`bash <写したファイル> check-main --pr <n> --head <H> --main <M>` を実行する。`result=ok` のときだけ続ける。`result=stop` と `result=unknown` は、手順 6 の同じ項のとおりに扱う。`result=invalid-args detail=unknown subcommand: check-main` のときは、`plugin_sha` の版に main 用モードがない。ほかの `detail` のときは引数の誤りである。どちらも、出力の行を添えて止まって報告する。
6. **マージ**: 実行の直前に、含まれる PR の本文を読み直し、手順 3 の規則で Issue 番号を集め直す。PR 本文の「含まれる Issue」と違えば、マージせずに手順 1 からやり直す（下の「手順 1 からやり直す」の 1 回に数える。2 回目も違えば、マージせず、食い違った Issue 番号を PR にコメントし、人間に報告する）。同じなら `bash <写したファイル> merge-main --pr <n> --head <H> --main <M>` を実行する。`merge-pr.sh` は PR 本文の一覧と Issue の一致を確かめないため、集め直しとマージの間に本文が変わる場合は防げない（受け入れている残余のリスクで、スクリプトでは確かめない）。このため、マージの後にもう一度集め直す（次の項）。`gh pr merge`、GitHub MCP のマージ、auto-merge は使わない。
   - `result=merged pr=<n> merge_sha=<sha>`（このときだけコメントする）: 含まれる PR の本文をもう一度読み、手順 3 の規則で Issue 番号を集め直す。先に PR、次に集め直した Issue のそれぞれの順で、同じ `<sha>` のコメントがまだないことを確かめてから、「フェーズ <p> の規則で Claude が main にマージした（<sha>）」とコメントする。集め直した Issue のうち PR 本文の `Closes` の一覧にないものは、`main` に届いても自動では閉じない。その番号を PR にコメントし、人間に報告する（人間が閉じる）。`Closes` の一覧にあって集め直した集合にない Issue も、番号を PR にコメントし、人間に報告する。どちらも、同じ番号を書いたコメントが PR に既にあれば書かない。タグと GitHub Release は作らない。
   - `result=unknown step=merge` と `step=verify`: PUT を呼んだ後である。PUT はやり直さない。PR の `merged`、`merge_commit_sha`、マージコミットの親を読む。スクリプトがマージの結果を確かめられなかったので、「Claude が main にマージした」のコメントは書かない。読んだ値（マージ済みかどうか、マージコミットの親が M、H の順かどうか）を PR にコメントし、人間に報告する。人間が確かめる。
   - `result=stop` で `reason=merged`: PR はマージ済みである。下の「コメントの補完」を、引数の PR（`--pr <n>`）を対象にして行う。補完の条件のコメントが PR にないときは、コメントせずに、マージ済みであることを人間に報告する（すべてのセッションが所有者のトークンを使うため、`merged_by.login` ではどのセッションのマージかを決められない）。
   - `result=stop` の `reason` が `head-moved`、`develop-moved`、`main-moved`、`base-moved`、`evidence-missing` のどれか: 手順 1 からやり直す（一覧と証跡の行を作り直す。1 回まで。2 回目は下の「ほかの」と同じく扱う）。
   - `result=stop` で `reason=check-pending`: 60 秒待ち、この手順の冒頭と同じく含まれる PR の本文から Issue 番号を集め直して PR 本文の「含まれる Issue」と比べる。違えば、マージせずに手順 1 からやり直す（「手順 1 からやり直す」の 1 回に数える）。同じなら同じコマンドをやり直す。30 分たっても `check-pending` なら、下の「ほかの」と同じく扱う。
   - ほかの `result=stop` と `result=unknown`: マージしない。出力の行を PR にコメントし、人間に報告する。人間がマージする。止まった後に、ほかの手段でマージしない。次のものは、Claude がマージしない変更である。
     - `self-protected path=<path>`、`gated-path path=<path>`: 自己保護のパス（`merge-pr.sh` の `RE_SELF_PROTECTED`。ルートだけ: `.github`、`scripts` とその下のすべて、`REVIEW.md`、`.gitmodules`、`CODEOWNERS`、`docs/CODEOWNERS`。どの階層も: `.claude` とその下のすべて、`.mcp.json`、`CLAUDE.md`、`CLAUDE.local.md`、`AGENTS.md`。大文字と小文字を区別しない）と `gated_paths` に当たる変更。フェーズを変える PR（beta -> bugfix、bugfix -> production など。`phase` は `.claude/` の下の設定にある）もここで止まる。人間が成果物を確かめた後にマージする。
     - `phase-not-allowed phase=<p>`: bugfix 以降である。
     - `first-main-pr`: base が `main` の PR が 1 件もマージされていない。
     - `label-gate-blocked`、`label-ai-blocked`、`label-needs-human`（`on=` は main の PR、含まれる PR、その Issue）。
     - `develop-evidence-missing pr=<n>`、`reviewed-not-ancestor pr=<n> reviewed=<R>`、`unattributed-commit commit=<sha>`、`linked-issue-unidentified`: 含まれる変更を確かめられない。

**コメントの補完**: `result=merged` の後のコメントが途中で止まったときに、残りを書く。対象の PR は次のとおりに決める。

- 手順 6 の `reason=merged` から入るとき: 引数の PR（`--pr <n>`）。
- 手順 1 から入るとき: `gh api --paginate "repos/{owner}/{repo}/pulls?state=closed&base=main&head={owner}:develop&per_page=100"` の結果のうち、マージ済みで `head.sha` が手順 1 の H と同じ PR。1 件でなければ、何も書かずに終わる（H を `main` に入れた PR を 1 件に決められない）。

対象の PR に、自分（`gh api user` の `login`）が投稿した「フェーズ <p> の規則で Claude が main にマージした（<sha>）」のコメントがあり、その `<sha>` が PR の `merge_commit_sha` と同じときだけ、手順 6 の `result=merged` の項の残りを行う: その PR のマージコミットの親（M、H の順）から手順 3 の規則で含まれる PR と Issue 番号を集め直し、同じ `<sha>` のコメントがない Issue に PR のコメントと同じ文を書き、`Closes` の一覧と食い違う Issue の番号を PR にコメントして人間に報告する。コメントがないとき、投稿者が自分でないとき、`<sha>` が違うときは、何も書かない。すべてのセッションが所有者のトークンを使うため、投稿者の条件では、Claude のコメントと所有者本人が書いた同じ文のコメントを区別できない。

## してはいけないこと

- `main` への push
- `develop` への push（リリースブランチからの PR 経由でのみ入れる）
- bugfix 以降の `develop` -> `main` の PR のマージ（人間が行う）
- beta まででも、`merge-pr.sh` の `check-main` と `merge-main` を通さない `main` へのマージ、`merge-main` が `result=stop` または `result=unknown` を出した後のマージ、`repo-workflow:issue-launch` の子のセッションとワーカープールが起動したセッションでの `main` へのマージ
- `repo-workflow:pr-handoff`（`repository-workflow.md` 3.1）を通さないリリース PR のマージ
- タグの作成と GitHub Release の作成（`main` へのマージ後に人間が行う）
