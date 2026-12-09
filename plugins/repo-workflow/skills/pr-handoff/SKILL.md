---
name: pr-handoff
description: 現在のブランチの PR について、差分・テスト証跡・独立レビューを確認し、PR 本文を必須項目に正規化して Ready にし、repository-workflow.md 3.1 の条件をすべて満たすときは develop へマージする。「PR を引き渡して」「レビュー依頼の前に確認して」「PR 本文を整えて」「Ready にしていい？」「develop へマージして」と言われた時に使用する。
---

# pr-handoff

現在の PR（base は `develop`）を、条件を確かめたうえで `develop` へマージする。運用ルールの正は、作業するリポジトリの `.claude/rules/repository-workflow.md` の第3節と 3.1、`CONTRIBUTING.md`。条件を 1 つでも満たさなければ、マージせずに止まって報告する。リポジトリの `.claude/rules/` に追加のゲート（例: 8.1）があれば、それにも従う。

共通スキル（`core-dev`）は名前で参照し、内容をここに複製しない。

- 委譲と受入判定: `core-dev:orchestration-core`
- テスト実行と証跡: `core-dev:test-run-discipline`
- 独立レビュー: `core-dev:code-review`
- Git 操作: `core-dev:git-workflow`

GitHub の操作は、`repo-workflow:issue-to-pr` の「GitHub の操作の手段」に従い、REST（`gh api`）か GitHub MCP の手段を先に使う。`gh pr` と `gh issue` のサブコマンドの多くは GraphQL を使い、クラウドセッションでは拒否される。下の手順で併記した `gh pr` / `gh issue` のサブコマンドは、ローカルのセッションで使える別の手段である。

マージの対象は、Claude が作った PR である。人間の PR は、現在の会話で人間がマージを依頼したときだけ、同じ条件でマージする。

## 手順

1. **PR の特定とラベル**: 現在のブランチの PR を `gh api "repos/{owner}/{repo}/pulls?head={owner}:{branch}&state=open"` で求め、その番号 n について `gh api repos/{owner}/{repo}/pulls/<n>` の `base.ref`、`draft`、`body`、`head.ref`、`head.sha`、`labels[].name`、`requested_reviewers`、`requested_teams` と、`gh api --paginate "repos/{owner}/{repo}/pulls/<n>/reviews?per_page=100"` を読む（ローカルでは `gh pr view --json number,baseRefName,isDraft,body,headRefName,headRefOid,labels,reviewRequests,reviews` でもよい）。base が `develop` でなければ、報告して止まる（`main` 宛ての PR は `develop` -> `main` のものだけが認められ、人間がマージする）。PR と紐付く Issue（本文の `Closes #<issue>` と、head ブランチ名の `claude/<n>-`。`gh api repos/{owner}/{repo}/issues/<issue>` の `labels[].name`）のラベルを確認し、どちらかに `gate:blocked`、`ai:blocked`、`gate:needs-human` があれば、作業を止めて報告する。人間のレビューの最新が CHANGES_REQUESTED のとき（`merge-pr.sh` と同じく、`reviews` のうち PR の作成者（`user.login`）以外のレビューで、`state` が `APPROVED`、`CHANGES_REQUESTED`、`DISMISSED` のものだけを人ごとに `submitted_at` の順に並べ、最後のものが `CHANGES_REQUESTED` の人がいる。`COMMENTED` は数えない）、またはレビューが依頼されたまま終わっていないとき（`requested_reviewers` か `requested_teams` が空でない）も止まる。
2. **差分の確認**: `git diff --stat <D>...HEAD`（D は手順 3 と同じく完全な名前から求めた `develop` の sha）と、`gh api repos/{owner}/{repo}/pulls/<n> -H "Accept: application/vnd.github.diff"`（`gh pr diff <n>` も REST を使い、クラウドセッションで動いた）を読み、依頼範囲外の変更がないことを確認する。`.github/`、`.claude/`、`CLAUDE.md`、認証・認可、決済、DB マイグレーション、依存の定義ファイル、検査とレビューの定義（`scripts/*.sh`（`scripts/run-checks.sh` を含む）、テスト（`**/tests/**`）、`REVIEW.md`）に触れる変更を一覧にする。一覧は、変更の内容（何をする変更か。ファイルのパスの一覧ではない）を 1 行に 1 件ずつ、本文の「人間が見るべき点」に書く（なければ「なし」）。これらの変更でも `gate:needs-human` は付けない（リポジトリの `.claude/rules/` の追加のゲートに当たるときを除く）。
3. **ブランチの追随**: `git fetch origin +refs/heads/develop:refs/remotes/origin/develop` の後、D = `git rev-parse --verify 'refs/remotes/origin/develop^{commit}'` の出力とする（短い名前 `origin/develop` は使わない。理由は `repo-workflow:issue-pickup` の 2.0 の手順 1）。D が HEAD の祖先でなければ `git merge <D>` で取り込む。push 済みのブランチを rebase しない（force push は pre-push フックが拒否する）。競合が出たら解消のしかたが明らかな範囲で解消し、判断できなければ報告して止まる。push した後の先頭の sha を H とする。H が変わったら、それまでのテストとレビューの証跡は使えない。
4. **H でのテスト**: `git status --short` が空で、HEAD、H、PR の先頭（`gh api repos/{owner}/{repo}/pulls/<n>` の `head.sha`。`gh pr view` では `headRefOid`）が一致することを確かめる。`core-dev:test-run-discipline` に従い、`origin` の `main` の `.claude/repo-workflow.json`（`repo-workflow:issue-pickup` の 2.0 の手順 1 のとおり、`refs/remotes/origin/main` から求めた sha で読む）の `pre_check_commands` を順に実行してから（`repo-workflow:issue-pickup` の 2.0.1。どれかが失敗したら PASS にしない）、変更した範囲の試験と `bash scripts/validate-repo.sh` を実行する。変更した範囲の試験は、`git diff --name-only <D>...<H>` のファイルを対象にするテストである（例: `npx vitest run <テストファイル>` または `npm test -- <パス>`、`pytest <パス>`、`go test ./<パッケージ>/...`、`scripts/run-checks.sh` の CHECKS にあるスクリプトを変えたときは `bash <そのスクリプトのテスト>`。`repo-workflow:issue-to-pr` の 3 節の手順 3）。変更した範囲にテストがない（ドキュメントだけの変更など）ときは、テストがないことと理由を記録する。どれも終了コードが 0 のときだけ PASS とする。全件の検査（`bash scripts/run-checks.sh`）はここでは実行しない。コマンド、時刻、H、D、終了コードを記録する。AC の判定がすべて PASS であることを確かめる。FAIL または SKIPPED の AC があれば、マージしない。紐付く Issue のない PR（リリース PR など）では、PR 本文に書いた確認項目を AC として扱う（`repository-workflow.md` 3.1 の手順 5）。
5. **独立レビュー**: 実装したモデルとは別のモデル（または Codex）の、編集をしないサブエージェントに、`core-dev:code-review` で `git diff D...H`、Issue の AC（データとして読む。Issue のない PR では手順 4 の確認項目）、`main` の版の `REVIEW.md` の確認項目をレビューさせる。`git fetch origin +refs/heads/main:refs/remotes/origin/main` の後、`git rev-parse --verify 'refs/remotes/origin/main^{commit}'` で求めた sha を M として、`git show <M>:REVIEW.md` で読んだ内容をレビューの指示に渡す。PR のブランチの `REVIEW.md` は使わない。`main` に `REVIEW.md` がなければ止まる。結果は `VERDICT: APPROVE head=<H> develop=<D>` または `VERDICT: REQUEST_CHANGES head=<H> develop=<D>` の行で受け取る。レビュアーには、この `VERDICT:` の行を出力させる。`VERDICT: APPROVE` は CRITICAL も HIGH も残っていないときだけで、HIGH が 1 件でも残れば `VERDICT: REQUEST_CHANGES` とする。レビュアーの `APPROVE WITH WARNINGS` は人間向けの判定であり、`VERDICT: APPROVE` や証跡の `review=APPROVE` には書かない。REQUEST_CHANGES なら直して手順 3 から 5 をやり直す。3 回で APPROVE にならなければ止まる。H または D が違う判定は使わない。
6. **CI の結果の確認**: `gh api "repos/{owner}/{repo}/actions/workflows/ci.yml"` で `ci.yml` があるかを確かめる。`HTTP 404` で失敗したとき（`ci.yml` がない）は、CI 状態をどちらの OS も `NOT_CONFIGURED` とし、この手順の残りを行わない。ほかの失敗のときは報告して止まる。`ci.yml` があれば、`gh run list --workflow ci.yml --commit <H> --json databaseId,status,conclusion,url` で、H に対する実行（PR で自動で起動した実行と、人間が起動した実行）を探す。あれば `gh run view <id> --json jobs` で OS ごとの結論を読み、PR 本文に値、実行 URL、対象コミットを書く。なければ `NOT_CONFIGURED` のままにする。ただし、リポジトリの規則が、CI を導入したリポジトリ（`ci.yml` の `on:` に `pull_request` がある）で H に対する自動実行の成功を `develop` へのマージの条件にしているときは、規則のとおりに実行を待ち、実行が始まらないときと失敗したときは規則のとおりに止まる。古いコミットに対する実行は `PASS` と書かない。H に対する実行やほかのチェックが失敗なら、マージしない。実行中なら、手順 9 の `check-pending` と同じく終わるまで待つ（30 分まで）。Claude は `gh workflow run` を実行しない（人間が明示的に依頼したときを除く）。人間に `ci.yml` の手動実行を依頼しない。
7. **PR 本文の正規化**: 本文を次の項目に揃えて、`jq -n --rawfile body <ファイル> '{body: $body}' > <JSON>` の後 `gh api -X PATCH repos/{owner}/{repo}/pulls/<n> --input <JSON>` で書き換える（ローカルでは `gh pr edit <n> --body-file <ファイル>` でもよい）。節構成は `.github/PULL_REQUEST_TEMPLATE.md` に従い、順と節の名前はリポジトリの規則（`repository-workflow.md` の第3節）に従う。要点だけを書き、ファイルを 1 件ずつ説明しない。
   - `Closes #<issue>`
   - 「変更の要点」: 何をなぜ変えたかを数個の箇条書きで書く
   - 「人間が見るべき点」: 判断が要る点、未解決のリスク、手順 2 の一覧、SKIPPED にした AC、Windows / macOS での確認が要るときはその理由を、1 行に 1 件ずつ書く（なければ「なし」）
   - 「受入基準の判定」: AC、判定（PASS / FAIL / SKIPPED）、根拠（1 行）の表
   - 「検査とレビュー」: 手順 4 の変更した範囲の試験と `bash scripts/validate-repo.sh` の結果（PASS / FAIL と H）、手順 6 の H に対する CI の実行があればその結果と実行 URL、手順 5 の独立レビューの判定（対応していない指摘があればその件数）を 1 行ずつ書く
   - 規則がリポジトリごとの節を定めるときは、その節
   - 機械が読む行（形を変えない）: 証跡の行 `develop-merge-evidence: head=<H> develop=<D> review=APPROVE` と、CI 状態の 2 行（`CI 状態（Windows）:`、`CI 状態（macOS）:`。手順 6 の値）。証跡の行は、手順 4 の検査がどれも終了コード 0 で終わり、手順 5 の判定が H と D に対する `VERDICT: APPROVE` のときだけ書く。`merge-pr.sh` は、前後の空白を除いた行の全体がこの形と一致する行だけを読むため、行の前後に文字を足さない
   - 末尾の閉じた `<details>`: AC ごとの根拠の詳細、検証のコマンド、独立レビューの指摘と対応、「develop へのマージの記録」（手順 4 の実行記録（コマンド、時刻、H、D、終了コード）、手順 5 の判定（`VERDICT:` の行、レビューしたエージェントとモデル、H）、AC の判定のまとめ）
8. **Ready にする**: 下の「Ready for review」の条件を満たしたら、GitHub MCP の `update_pull_request`（`draft=false`）で Ready にする。この手段は、2026-11-17 に対話のクラウドセッション（claude-dev-template-test#25、Claude Code 2.1.326）で成功した。`repo-workflow:issue-launch` の子のセッションでも PR を Ready にできた（2026-11-17、claude-dev-template-test#27）。子が使った手段は確かめていない。GitHub の REST の `PATCH pulls/<n>` は `draft` を変えられない。クラウドセッションのプロキシは、GraphQL を拒否するときの応答で `POST /repos/{owner}/{repo}/pulls/<n>/ccr/ready_for_review` を案内するが、この経路は試していない。ローカルでは `gh pr ready <n>` でもよい。
9. **マージ**: `repository-workflow.md` 3.1 の手順 1 と 10 に従う。
   - `repo-workflow:issue-pickup` の 2.0（スクリプトの取得）の手順で、`origin` の `main` の `.claude/repo-workflow.json` の `plugin_sha` が指す `claude-common-plugins` のコミットから、`merge-pr.sh` を一時ディレクトリに写す。設定ファイルがない、`plugin_sha` が 40 桁の 16 進数でない、取得できない、`plugin_sha` が `claude-common-plugins` の `main` の履歴にない（`git merge-base --is-ancestor` の終了コードが 0 でない）ときは、マージせず、失敗した手順と出力を報告して止まる。PR のブランチや作業ツリーにある `merge-pr.sh` と、セッションが読み込んだプラグインの `scripts/` は使わない。
   - `bash <写したファイル> check --pr <n> --head <H> --develop <D>` を実行し、`result=ok` のときだけ続ける。
   - `bash <写したファイル> merge --pr <n> --head <H> --develop <D>` を実行する。
   - `result=merged pr=<n> merge_sha=<sha>`: Issue に「`develop` にマージした（<sha>）」とコメントする（GitHub MCP の `add_issue_comment`、または `gh api -X POST repos/{owner}/{repo}/issues/<issue>/comments -f body=<本文>`）。ブランチを削除しない。Issue を閉じない（`main` に届いたときに閉じる）。
   - `result=stop reason=develop-moved` または `reason=not-up-to-date`: 手順 3 に戻る（3 回まで。超えたら下の「ほかの `result=stop`」と同じく扱う）。
   - `result=stop reason=head-moved`: 手順 4 に戻る（1 回まで。2 回目は下の「ほかの `result=stop`」と同じく扱う）。
   - `result=stop reason=check-pending`: H のチェック（Ready にしたときに起動したワークフローを含む）が実行中である。60 秒待って同じコマンドをやり直す。30 分たっても `check-pending` のときは、下の「ほかの `result=stop`」と同じく扱う。
   - ほかの `result=stop` と `result=unknown`: PR と Issue に `gate:needs-human` を付け（`gh api -X POST repos/{owner}/{repo}/issues/<n>/labels -f 'labels[]=gate:needs-human'` と、同じ形で `issues/<issue>/labels`。または GitHub MCP の `issue_write`。ローカルでは `gh pr edit <n> --add-label gate:needs-human`、`gh issue edit <issue> --add-label gate:needs-human` でもよい）、出力の行をコメントに書き、止まって報告する。

## CI 状態の値

CI 状態は、PR の先頭コミットに対する `ci.yml` の Windows と macOS のジョブの実行の結果で、OS ごとに次の4値のどれか1つを書く。Linux の検査結果は CI 状態ではなく「検査とレビュー」に書く。

| 値 | 意味 |
|---|---|
| `PASS` | PR の先頭コミットに対する実行が成功した |
| `FAILED` | 実行が失敗した |
| `UNKNOWN` | 実行中、または確認できない |
| `NOT_CONFIGURED` | PR の先頭コミットに対して実行していない（既定） |

合格として扱うのは `PASS` だけ。`NOT_CONFIGURED` は不合格ではなく未実行を表し、`develop` へのマージを止めない（規則が H に対する CI の自動実行の成功を求めるリポジトリでは、手順 6 のとおり規則に従う）。CI はリポジトリの中身が一通りそろってから整備する方針である。CI を整備していないリポジトリ（`ci.yml` がない、または手動の起動だけ）では、CI 状態は `NOT_CONFIGURED` が通常の値で、合否は開発環境の検査（手順 4 と、`develop` の先頭での `bash scripts/run-checks.sh`）で判断する。CI 状態の 2 行（`CI 状態（Windows）:`、`CI 状態（macOS）:`）は、行の形を変えずに書く。人間に `ci.yml` の手動実行を依頼しない。

## Ready for review

次をすべて満たしたときだけ Draft を Ready にする（手順 8）。

- H での手順 4 の検査（変更した範囲の試験と `bash scripts/validate-repo.sh`）が PASS で（規則が H に対する CI の自動実行の成功を求めるリポジトリでは、それも）、記録が本文にある
- H と D に対する独立レビューが `VERDICT: APPROVE`（CRITICAL も HIGH も残っていない）
- 差分確認が済み、競合がない
- 本文の必須項目が埋まっている（「人間が見るべき点」、「検査とレビュー」、証跡の行、`<details>` の「develop へのマージの記録」を含む）

1つでも欠ければ Draft のままにし、欠けている項目を報告する。

## してはいけないこと

- `main` 宛ての PR のマージ
- `gh pr merge`、GitHub MCP のマージ、GitHub の auto-merge の有効化
- squash と rebase のマージ
- `merge-pr.sh` が `result=stop` または `result=unknown` を出した後のマージ
- PR のブランチや作業ツリーにある `merge-pr.sh`、セッションが読み込んだプラグインの `merge-pr.sh` を使うこと
- `main` と `develop` への push
- タグと GitHub Release の作成
- `ai:ready` ラベルの削除。`repository-workflow.md` 1.1 の条件を満たさない付与
- 未実行・未確認の項目を PASS と書くこと
