---
name: code-review
description: PR の作成前（PR を使わない場合は push 前）、「レビューして」「この変更を確認して」と言われた時、指摘の深刻度や承認可否を判断する時に使用する。セキュリティ観点のみの点検には使用不可 — `core-dev:security-check` を使用すること。コードを書く側の規約判断にも使用不可 — `core-dev:coding-standards` を使用すること。
---

# コードレビュー

## レビューの時期

- PR の作成前（PR を使わない場合は push 前）に、それまでの変更をまとめて行う。編集やコミットのたびには行わない。
- セキュリティ関連（認証・決済・ユーザーデータ）やアーキテクチャの変更も、このレビューで重点的に確認する。
- リポジトリの規則がマージ前のレビューを定めているときは、それにも従う。

## 実装者とレビュアーの分離

実装したモデルとは別のモデル（ユーザーが明示的に指示したときは Codex）にレビューさせる。実装したモデルと同じモデルの別インスタンスによるレビューは、独立したレビューとして扱わない。

## 深刻度レベル

| レベル | 意味 | アクション |
|--------|------|-----------|
| CRITICAL | 脆弱性・データ損失リスク | **BLOCK**（マージ前に必須修正） |
| HIGH | バグ・重大な品質問題 | **WARN**（マージ前に修正すべき） |
| MEDIUM | 保守性の懸念 | **INFO**（可能なら修正） |
| LOW | スタイル・軽微な提案 | **NOTE**（任意） |

## レビューワークフロー

1. `git diff` で変更を把握する。
2. セキュリティチェックリストを先に確認する（`core-dev:security-check` スキル）。
3. コード品質チェックリストを確認する（`core-dev:coding-standards` スキル）。
4. 関連テストがある場合は実行する。実行できなければ理由を報告する。
5. 新規コードのカバレッジが 80% 以上であることを確認する。
6. 実装したモデルとは別のモデルで詳細レビューを行う。

## よく捕まえる問題

- **セキュリティ**: ハードコード資格情報、SQL インジェクション、XSS、パストラバーサル、CSRF 欠如、認証バイパス。
- **品質**: 巨大関数（分割）、巨大ファイル（モジュール抽出）、深いネスト（早期リターン）、エラー処理欠如、破壊的変更、テスト欠如。
- **パフォーマンス**: N+1 クエリ（JOIN / バッチ化）、ページネーション欠如（LIMIT）、無制限クエリ、キャッシュ欠如。

## 承認基準

- **承認**: CRITICAL / HIGH なし
- **警告付き**: HIGH のみ（注意してマージ）
- **ブロック**: CRITICAL あり

`repo-workflow:pr-handoff` などが `VERDICT:` の行を求めるときは、CRITICAL も HIGH も残っていない場合だけ `VERDICT: APPROVE` とし、HIGH が 1 件でも残れば `VERDICT: REQUEST_CHANGES` とする。セキュリティの指摘（重大度によらない）か、受入基準（AC）の FAIL が 1 件でも残るときも、フェーズによらず `VERDICT: REQUEST_CHANGES` とする。警告付きの承認（`APPROVE WITH WARNINGS`）は人間向けの判定であり、`VERDICT: APPROVE` や証跡の `review=APPROVE` には書かない。

### フェーズによる例外

呼び出し側が、リポジトリのフェーズとして `design`、`prototype`、`alpha`、`beta` のどれかを渡したときだけ、次の例外を使う。フェーズが渡されないとき、`bugfix` か `production` が渡されたとき、ほかの値が渡されたときは、例外を使わず、上の規則のままとする。このスキルはフェーズを自分では読まない（リポジトリの設定、Issue、PR、コメントから推測しない）。

- セキュリティに関係しない HIGH の不具合だけが残るときは、呼び出し側がその指摘を 1 件ごとに Issue にすることを条件に、`VERDICT: REQUEST_CHANGES` にせず `VERDICT: APPROVE` とする。指摘は HIGH のまま一覧に残し、延期の対象であることを書く。
- この例外が緩めるのは、セキュリティに関係しない HIGH の不具合だけである。CRITICAL、セキュリティの指摘、AC の FAIL、不具合でない HIGH（重大な品質問題）が 1 件でも残れば、上の規則のとおり `VERDICT: REQUEST_CHANGES` とする。
- セキュリティに関係するかどうかを決められない HIGH は、セキュリティの指摘として扱う。

## Pre-Review Requirements

Before requesting review, ensure:

- All automated checks (CI/CD) are passing (when CI runs on the PR). CI status values: `PASS`, `FAILED`, `UNKNOWN` (running, or could not confirm), `NOT_CONFIGURED` (CI has not run for the head commit of the PR, for example because the repository has not introduced CI). Only `PASS` counts as passing
- If the PR does not exist yet, or CI does not run on the PR (the repository has not introduced CI, or runs it only after merge), the author gives the reviewer the local test results for the head commit under review (in the PR body or in the review request), and the reviewer records CI as `NOT_CONFIGURED` (`UNKNOWN` when CI will run once the PR is created). The independent review result is added to the PR after the review; it is not required before the first independent review
- Merge conflicts are resolved
- Branch is up to date with target branch
