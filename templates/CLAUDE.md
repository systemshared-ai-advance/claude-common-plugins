# チーム共有 Claude Code 運用ガイド

> これはチーム共有の CLAUDE.md テンプレートです。プロジェクトのルートに配置する `CLAUDE.md`、または `~/.claude/CLAUDE.md` にコピーし、既存のルールとマージして使用してください。
> 本ガイドが参照する各論スキル（コーディング規約・テスト・セキュリティ・レビュー・Git）は、`mori-claude-tools` マーケットプレイスの `core-dev` プラグインとして提供されます。

このドキュメントは、標準（バニラ）の Claude Code のみを前提とした共有版の運用ガイドです。委譲方針と各論スキルは `core-dev` プラグインの導入を前提とします。詳細な各論（コーディング規約・テスト・セキュリティ・レビュー・Git）は同梱スキルへ分離しており、必要な場面で自動的に読み込まれます。

---

## オーケストレーション方針

### メインセッションの役割

- **委譲の判断**: サブエージェントに委譲するかどうか、どの単位で分けるかは、作業に応じて判断する。
- **委譲した成果物の受入判定**: `git status` / `git diff --stat`（jj 管理のリポジトリでは `jj status` / `jj diff --stat`）/ `ls` / 生成物先頭数行の Read などで、返却された報告と実際の変更を突き合わせる。
- **詳細は orchestration-core スキル**: サブエージェントに委譲するときは、タスク分解・モデル選択・委譲文作成・受入判定の前に `core-dev:orchestration-core` スキルを読む。モデル階層と割り当て、委譲の実行規律、エスカレーション、結果の検証の正は同スキル（references/ を含む）である。
- **orchestration-core が未導入の場合**: `core-dev:orchestration-core` スキルが利用できない場合は、作業を始める前に `core-dev` プラグインをインストールする。マーケットプレイスが未登録なら、`.claude/settings.json` の `extraKnownMarketplaces.mori-claude-tools.source.ref` の版に固定して `claude plugin marketplace add systemshared-ai-advance/claude-common-plugins#<source.ref> --scope project` を実行し（`source.ref` がなければ `#<source.ref>` を付けない）、続けて `claude plugin install core-dev@mori-claude-tools --scope project` を実行する。インストール後もスキルが読み込まれない場合は、Claude Code の再起動をユーザーに依頼する。

### Agent Teams

- 自分の立場は起動プロンプトで決まる。冒頭に `[TEAMMATE]` がある = チームメイト: 「メインセッションの役割」と `core-dev:orchestration-core` を自分の作業単位に限って適用する（チームメイトは起動しない・サブエージェントの Agent 呼び出しは `name` なし・報告先はリード。詳細は `core-dev:orchestration-core` の `references/agent-teams.md`）。`[NO RE-DELEGATION]` を含む = 通常のサブエージェント: メインセッションの規則は適用されず、タスクを自分で実行する。どちらもない = メインセッション（リード）。
- チームは `core-dev:orchestration-core` の routing.md が適すると判定したときだけ組む。

### 並列実行の補足

- **並列とコスト効率**:
  - 並列化は速度のためではなくタスクの独立性のために行う。エージェント1体ごとにコンテキスト読み込みコストが乗るため、数行で済む断片まで別エージェントに割らない（意味のある独立単位が最小粒度）。
  - 各断片には最も安い十分なモデル（多くは Haiku/Sonnet）を割り当てる。
  - 同時並列数はレート制限を圧迫しない範囲に抑える（目安3〜4並列。超える分は順次バッチで処理する）。
- **大量タスクはパイプライン化**: 10件超の同型タスク（大量移行、監査、横断レビュー等）は個別起動ではなく、Workflow ツール等でパイプライン化する。Workflow ツールはユーザーが使用を明示した場合に使い、明示がなければ概算コストを示して確認する。Workflow ツールが利用できない、または使用の確認が取れない場合は、バッチに分割して Agent の並列起動で代替する。

---

## 機能実装ワークフロー

1. **調査と再利用（コードベースにないユーティリティ、ライブラリ相当のもの、部品を新しく作る前）**: `gh search repos` / `gh search code`（gh CLI が使えない場合は GitHub の Web 検索等で代替）で既存の実装・テンプレート・パターンを先に探す。API の挙動・パッケージの使い方・バージョン固有の詳細は公式ドキュメントや Web 検索で確認する。npm / PyPI / crates.io 等のパッケージレジストリを確認し、実績あるライブラリを優先する。要件を満たすなら実績ある実装の採用・移植を優先する。
2. **計画優先**: 実装の前に計画を立て、依存関係とリスクを洗い出し、フェーズに分解する。
3. **TDD**: RED → GREEN → IMPROVE。詳細は `core-dev:tdd-testing` スキル。
4. **コードレビュー**: PR の作成前（PR を使わない場合は push 前）に、それまでの変更をまとめて、実装したモデルとは別のモデル（ユーザーが明示的に指示したときは Codex）でレビューする。編集やコミットのたびにはレビューしない。詳細は `core-dev:code-review` スキル。
5. **コミットとプッシュ**: 詳細は `core-dev:git-workflow` スキル。
6. **レビュー前チェック**: マージ競合が解消済み・対象ブランチに追随済みであることを確認してから依頼する。CI の有無、検査と CI の結果をどうマージの条件にするかは、リポジトリの規則に従う。未実行を合格扱いしない。

---

## 固有ルール

- **Git 安全規律**: サブエージェントの並列実行中は、`git stash` / `git reset` / `git checkout .`（jj では `jj restore` / `jj abandon` / `jj undo`）など作業ツリー全体に及ぶ操作を行わない。進行中の編集が通知なく失われる。
- **飾らない文章（mannered prose を書かない）**: 比喩や修辞で直接表現を置き換えない（「ダイヤルを回す価値がある」ではなく「変えてみる価値があるパラメータ」）。文字どおりの表現があるときはそれを使う。ユーザー向け報告・計画書・レビュー所見のすべてに適用し、委譲文の冒頭には次の固定句を含める: `[PLAIN PROSE] Remove all mannered prose: say what you mean; when a literal phrase is available, use it.`
