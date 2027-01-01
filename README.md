# claude-common-plugins

チーム共有用の Claude Code プラグイン群（マーケットプレイス名: `mori-claude-tools`）。

## Overview

このリポジトリは、これまで各自の `~/.claude` に置かれていた開発規約・レビュー観点・文書作成規範を、Claude Code のプラグインとして再構成し、チームで共有できるようにしたものである。

配布単位は 7 プラグイン。`repo-workflow` を除く 6 プラグインは、hooks・MCP サーバー・実行バイナリを同梱していない。インストールしてもローカル環境でコマンドを実行せず、Windows 固有の実行系にも依存しない。`core-dev` と `docs` は、スキルを使うときに Claude が実行するスクリプトを持つ。

- `core-dev`: テストを実行する `run-tests.sh` と、同期の状態を調べる `check-sync.sh`（bash）。
- `docs`: 設計書の生成器 docsys（`plugins/docs/docsys/`）、HTML 資料を 1 ファイルにまとめる `pack_doc.py`、図を確かめる `compare.py` と `montage.py`（Python）。

`repo-workflow` だけは、フック（`hooks/hooks.json`）とシェルスクリプト（`scripts/`。bash、git、gh、jq を使う）を同梱する。フックは有効にすると PreToolUse で、Bash のツール呼び出しと、GitHub MCP の書き込み・マージ・ブランチの更新のツール呼び出しのたびに動く。拒否するのは、`main`・`develop`・ロックのブランチへの push と書き込み、force push、リモートの ref の削除、`gh` と GitHub MCP による PR のマージ・auto-merge の有効化・PR のブランチの更新である。`bin/` と MCP サーバーは同梱しない。詳細は [repo-workflow](#repo-workflow-1) の節を参照。

移行の経緯・出典・既知の劣化については [MIGRATION.md](MIGRATION.md) を参照。

## Plugins

| Plugin | Skills | Agents | 用途 |
| --- | --- | --- | --- |
| `core-dev` | 10 | 3 | 言語非依存の開発ワークフロー（規約・レビュー・TDD・セキュリティ・git・API 設計・テスト実行規律・オーケストレーション） |
| `java-dev` | 5 | 1 | Java / Spring Boot の規約・パターン・セキュリティ・テスト・検証ループ |
| `dotnet-dev` | 4 | 1 | C# / .NET / ASP.NET Core / EF Core の規約・パターン・セキュリティ・テスト |
| `web-dev` | 4 | 1 | TypeScript / React + Vite / Hono の規約・パターン、Vitest のテスト |
| `python-dev` | 3 | 1 | Python / uv / FastAPI / Pydantic の規約・パターン、pytest のテスト |
| `repo-workflow` | 5 | 0 | テンプレートから作ったリポジトリの Issue -> PR -> develop の手順（着手、PR の引き渡しと develop へのマージ、リリース準備、親セッションによる子のセッションの起動。凍結した自動着手の手順書を含む）、マージのスクリプト（と凍結したロックのスクリプト）、push と PR のマージのガードのフック |
| `docs` | 9 | 1 | 技術文書作成（日本語ライティング、Markdown、YAML 正本から生成する HTML 設計書、HTML 資料、Office 文書、HTML スライド、SVG の図） |

プラグインは個別にインストールでき、必要なものだけを有効化してよい。

## Available Skills

スキル名はインストール後に `plugin:skill` の形で名前空間化される。

### core-dev

| Skill | 用途 |
| --- | --- |
| `core-dev:api-design` | REST/HTTP API のリソース命名、HTTP メソッドとステータスコード、エラー応答、ページング、バージョニングの設計規範 |
| `core-dev:changelog-commit` | CHANGELOG 更新・バージョンバンプ・コミット・push を一括実行する。タグは major / minor か、明示して頼まれたときだけ作成する（統合ブランチ（develop 等）を置くリポジトリでは、統合ブランチから main への PR を出す直前に使い、リリースブランチから統合ブランチへの PR を作成する。このときタグは作成しない。統合ブランチがないリポジトリでは main ブランチで実行する） |
| `core-dev:code-review` | 変更差分を深刻度付きでレビューし、承認・警告・ブロックの可否を判断する |
| `core-dev:config-sync` | HOME（`~/.claude`）・training-project-skills・claude-common-plugins・claude-dev-template の 4 拠点で CLAUDE.md / rules / skills / commands を同期し、差分を検査する。claude-dev-template へは、`templates/CLAUDE.md` の共通部を一方向に反映するだけである |
| `core-dev:coding-standards` | 命名、ファイル分割、エラー処理、入力検証など、コードを書く側の品質規約 |
| `core-dev:git-workflow` | コミットメッセージと PR の作法、サブエージェント並列実行中の git 操作規律 |
| `core-dev:orchestration-core` | サブエージェントへの委譲・モデル選択・委譲プロンプト雛形・受入判定と検証の手順。`templates/CLAUDE.md` が参照する。Codex はユーザーが明示的に指示したときだけ使う |
| `core-dev:security-check` | コミット前のセキュリティ点検（認証・認可・入力検証・DB クエリ・秘密情報の扱い） |
| `core-dev:tdd-testing` | RED-GREEN-REFACTOR の TDD サイクルとカバレッジ基準に沿ってテストを書く |
| `core-dev:test-run-discipline` | テスト実行と結果報告の作法。実行は同梱の `run-tests.sh` 経由に統一する |

### java-dev

| Skill | 用途 |
| --- | --- |
| `java-dev:java-conventions` | Java の命名、不変性、モダン構文、Optional/Stream、例外、プロジェクト構成、アーキテクチャパターン |
| `java-dev:java-security` | 秘密情報管理、SQL インジェクション対策、入力検証、認証・認可、依存スキャン |
| `java-dev:java-testing` | JUnit（Jupiter）、Mockito、AssertJ、MockMvc、Testcontainers、JaCoCo カバレッジ |
| `java-dev:springboot-patterns` | Spring Boot の REST 設計、レイヤ構成、JPA、キャッシュ、非同期、リトライ、レート制限、可観測性 |
| `java-dev:springboot-verification` | PR 前・リファクタ後・デプロイ前のビルド、静的解析、テスト、セキュリティスキャン、差分レビューの検証ループ |

### dotnet-dev

| Skill | 用途 |
| --- | --- |
| `dotnet-dev:aspnet-patterns` | ASP.NET Core / EF Core のオプション束縛、DI ライフタイム、Minimal API、ミドルウェア、Result パターン、リポジトリ |
| `dotnet-dev:dotnet-conventions` | C# の null 許容参照型、不変性、async/await、エラー処理、ガード節、書式 |
| `dotnet-dev:dotnet-security` | 秘密情報管理、SQL インジェクション対策、入力検証、認証・認可、安全なエラー処理 |
| `dotnet-dev:dotnet-testing` | xUnit、FluentAssertions、モック、統合テスト、テストコードの構成 |

### web-dev

| Skill | 用途 |
| --- | --- |
| `web-dev:typescript-conventions` | TypeScript のコンパイラオプション、実行環境ごとの tsconfig、型安全、型だけの import、I/O と現在時刻を持たないドメイン層、ESLint、Prettier、npm の使い方 |
| `web-dev:react-patterns` | React + Vite の構成、コンポーネント、中断できるデータ取得、取得中・失敗・取得済みの区別、エラー境界、型付きの API クライアント、アクセシビリティ、クライアント側のセキュリティ |
| `web-dev:hono-patterns` | Hono の依存を注入するアプリのファクトリ、型付きの Bindings と Variables、ルーターとミドルウェアの順序、入力の検証、エラー応答、Web 標準の API だけを使う制約、Cloudflare Workers と D1 |
| `web-dev:vitest-testing` | Vitest のテストの配置、実行環境ごとの projects、`app.request` による Hono のテスト、Testing Library と jsdom による React のテスト、モック、時刻の固定、テストの実行 |

### python-dev

| Skill | 用途 |
| --- | --- |
| `python-dev:python-conventions` | Python の最低バージョン、uv のプロジェクトとロックファイル、pyproject.toml、検査コマンド（ruff、mypy、pytest、pip-audit）、型ヒント、I/O と現在時刻を持たないドメイン層、例外の扱い、クラウドセッションでのパッケージの取得 |
| `python-dev:fastapi-patterns` | FastAPI のアプリのファクトリと lifespan、`Depends` と `Annotated` による依存、pydantic-settings による設定、ルーター、入力と出力で分けた Pydantic モデル、入力の検証、エラー応答、`def` と `async def` の使い分け、データベースへのアクセス |
| `python-dev:pytest-testing` | pytest のテストの配置と pyproject.toml の設定、fixture と conftest.py、`TestClient` による FastAPI のテスト、`dependency_overrides` による依存の差し替え、parametrize、時刻と環境変数の固定、SQLite のテスト用データベース、uv によるテストの実行 |

### repo-workflow

| Skill | 用途 |
| --- | --- |
| `repo-workflow:issue-to-pr` | Issue の着手条件を確かめ、実装・テスト・独立レビューを行い、base が develop の Draft PR を作り、`repo-workflow:pr-handoff` へ進める |
| `repo-workflow:pr-handoff` | PR の差分・テスト証跡・独立レビューを確かめ、本文を必須項目にそろえて Ready にし、条件を満たせば `merge-pr.sh` で develop へマージする。フェーズが design から beta までは、独立レビューを PR ごとに 1 回とし、セキュリティに関係しない HIGH の不具合を `review-finding` の Issue にして延期できる。PR か紐付く Issue に `ai:review` ラベルがあれば、Ready にした後に `@codex review` とコメントして Codex のレビューを依頼する（結果は参考で、マージの条件にしない） |
| `repo-workflow:release-prep` | リリースブランチ、CHANGELOG、受入テスト手順書、develop 宛てのリリース PR、develop -> main の PR 用の Closes 一覧と人間が確認する変更の一覧を作り、人間が頼んだときは develop -> main の PR を作る（bugfix 以降は、マージは人間が行う）。フェーズが design から beta までは、develop -> main の PR を `merge-pr.sh` の `check-main` と `merge-main` でマージする |
| `repo-workflow:issue-launch` | ワーカープールが有効でないリポジトリと、ワーカープールの API 起動が使えないときの、暫定の起動。人間が起動した親セッションが、`ai:ready` の Issue ごとに子のクラウドセッションを固定の指示で 1 件ずつ起動し、起動の前と子の完了の後に状態を確かめる。同じリポジトリで、ワーカープールの起動と重ねない。ロックは使わない（#8 D4）。フェーズが design から beta までは、子の PR のマージの後に親が develop -> main をマージする |
| `repo-workflow:issue-pickup` | **凍結**。新しい作業には使わず、ワーカープールへの移行で削除する（#8 D4）。`scripts/pickup.sh` も凍結し、使ってよいのは親セッションが次の Issue を選ぶための `pickup.sh queue`（読み取りだけ）に限る。2.0（`plugin_sha` からのスクリプトの取得）と 2.0.1（`pre_check_commands`）は、ほかのスキルと consumer の規則が参照する手順として引き続き有効で、削除の前に別の場所へ移す（移す先は決まっていない） |

### docs

| Skill | 用途 |
| --- | --- |
| `docs:anydoc` | Office ファイル（xlsx/docx/pptx/pdf/ods 等）を Markdown へ変換する CLI `anydoc` の導入と使用 |
| `docs:cognitive-rhythm-writing` | 説明的な文章に緩急（認知モードの切替と未回収の緊張）を設計するための規範 |
| `docs:frontend-slides` | アニメーション付き HTML プレゼンテーションの新規作成、および PowerPoint からの変換 |
| `docs:html-design-doc` | 設計書を正本の `.doc.yaml`（表・箇条書き・図だけ。説明の散文なし）に書き、docsys の `docgen.py build` で HTML を生成し、`check` で一致を確かめる。docsys は、リポジトリに写し（`.claude/vendor/docsys/`）があればその写しを、なければ `plugins/docs/docsys/` を使う |
| `docs:html-handout` | 設計書以外の HTML 資料（講義資料の PDF 保存、手順 D のインタラクティブ版、資料の中の Mermaid・PlantUML の図。図だけの依頼は `docs:uml-svg`）を手書きのスタンドアロン HTML で作り、`pack_doc.py` で 1 ファイルにまとめる |
| `docs:japanese-tech-writing` | 日本語技術文書の整形、段落と論証の構成、論証の厳密さ、冗長の排除 |
| `docs:markdown-conventions` | Markdown 出力時に必ず適用する記述規範。md は人間が読まないメモだけに使い、README.md と CONTRIBUTING.md は md のまま（HTML 変換を前提とした空行ルール等） |
| `docs:officecli` | `officecli` CLI による Office 文書（.docx/.xlsx/.pptx）の作成・解析・校正・修正 |
| `docs:uml-svg` | UML 8 種を、編集できて拡大しても劣化しない手書き SVG で作図する（部品は `docsys/diagrams/`。PNG 描画と記法チェックリストで検証）。設計書の `figure` で取り込む図（UML 以外を含む）と、PlantUML・Mermaid を名指しした図だけの依頼にも自動で使う。それ以外の構成案パッケージ図・画像からの SVG 再現・UML 以外の図は `/docs:uml-svg` の明示呼び出し時のみ |

## Available Agents

8 エージェントはいずれもこのリポジトリで新規に作成したものである（`~/.claude/agents` は存在せず、移行元のエージェント資産はない）。レビュー系の 7 つは `disallowedTools: Write, Edit` を指定しており、Write と Edit のツールを使えない。差分の確認とテストの実行に使う Bash は制限していない。

| Agent | Model | 用途 |
| --- | --- | --- |
| `core-dev:code-reviewer` | sonnet | PR の作成前（PR を使わない場合は push 前）に、それまでの変更をまとめてレビューし、深刻度順の結果を返す |
| `core-dev:security-reviewer` | sonnet | 認証・認可・入力・DB・ファイル操作・暗号・決済に触れる変更の脆弱性レビュー |
| `core-dev:planner` | opus | 複数ファイルにまたがる機能実装やリファクタの実装計画（フェーズ、スコープ、リスク、テスト戦略）を立てる |
| `java-dev:java-reviewer` | sonnet | Java / Spring Boot の変更（コントローラ、サービス、リポジトリ、DTO、テスト、ビルドファイル）のレビュー |
| `dotnet-dev:dotnet-reviewer` | sonnet | C# / .NET の変更（ASP.NET Core、EF Core、xUnit のテストプロジェクト）のレビュー |
| `web-dev:web-reviewer` | sonnet | TypeScript の Web の変更（React + Vite、Hono、Vitest のテスト、tsconfig・ESLint・package.json）のレビュー |
| `python-dev:python-reviewer` | sonnet | Python の変更（FastAPI、Pydantic、pytest のテスト、pyproject.toml・uv.lock）のレビュー |
| `docs:doc-reviewer` | sonnet | 日本語技術文書・Markdown 成果物・設計書の正本（`.doc.yaml`）を、このプラグインのライティング規範に照らしてレビュー |

## Team CLAUDE.md template

`templates/CLAUDE.md` は、`training-project-skills` の `claude-share/CLAUDE.md` を移行したチーム共有版の CLAUDE.md ひな形である。標準（バニラ）の Claude Code のみを前提としており、参照している各論スキル（コーディング規約・テスト・セキュリティ・レビュー・Git）は `core-dev` プラグインが提供する。

導入方法は、プロジェクトのルートに `CLAUDE.md` としてコピーするか、個人設定として `~/.claude/CLAUDE.md` にマージするかのいずれか。すでに `CLAUDE.md` がある場合は上書きせず、既存のルールと内容をマージすること。テンプレート（claude-dev-template）から作ったリポジトリは、この内容を共通部に持つ `CLAUDE.md` を持っているため、コピーしない。

マーケットプレイスを登録すると、ひな形は `~/.claude/plugins/marketplaces/mori-claude-tools/templates/CLAUDE.md` に置かれる。次のコマンドは、`CLAUDE.md` がまだないプロジェクトのルートで実行する。`cp -n` は、コピー先のファイルがあれば上書きしない。

```
claude plugin marketplace add systemshared-ai-advance/claude-common-plugins --scope project
claude plugin install core-dev@mori-claude-tools --scope project
cp -n ~/.claude/plugins/marketplaces/mori-claude-tools/templates/CLAUDE.md ./CLAUDE.md
```

## Installation

マーケットプレイスを登録し、必要なプラグインを個別にインストールする。チームでは `--scope project` を付ける。これにより、マーケットプレイスとプラグインがリポジトリの `.claude/settings.json` に記録され、git 経由でチームメンバーと共有される。

```
claude plugin marketplace add systemshared-ai-advance/claude-common-plugins --scope project
claude plugin install core-dev@mori-claude-tools --scope project
claude plugin install java-dev@mori-claude-tools --scope project
claude plugin install dotnet-dev@mori-claude-tools --scope project
claude plugin install web-dev@mori-claude-tools --scope project
claude plugin install python-dev@mori-claude-tools --scope project
claude plugin install repo-workflow@mori-claude-tools --scope project
claude plugin install docs@mori-claude-tools --scope project
```

共有されるのは設定だけで、プラグインの本体はほかのメンバーの環境にダウンロードされない。各メンバーは、クローンのフォルダを信頼してマーケットプレイスが登録された後、クローンごとに 1 回、使うプラグインの `claude plugin install <名前>@mori-claude-tools --scope project` を実行する。

`repo-workflow` は、テンプレート（`systemshared-ai-advance/claude-dev-template` とその派生）から作ったリポジトリだけで有効にする。使う前に、下の [repo-workflow](#repo-workflow-1) の節の設定ファイルと sha の固定を行う。

### 個人環境へのインストール（オプション）

プロジェクト単位ではなく、個人環境として全プロジェクト共通でインストールしたい場合は、CLI の既定値である `--scope user` を使う。

```
claude plugin marketplace add systemshared-ai-advance/claude-common-plugins --scope user
claude plugin install core-dev@mori-claude-tools --scope user
cp -n ~/.claude/plugins/marketplaces/mori-claude-tools/templates/CLAUDE.md ./CLAUDE.md
```

最後の行は、`CLAUDE.md` がまだないプロジェクトのルートで、ひな形を使うときだけ実行する。

### プロジェクト単位での自動登録

上記の `--scope project` コマンドは、以下と同じ設定をリポジトリの `.claude/settings.json` に自動で書き込む。手動で書きたい場合のために JSON を示す。Java を使わないリポジトリで `java-dev` を有効にする必要はないので、`enabledPlugins` はプロジェクトごとに取捨選択する。手動で書いたときも、各メンバーが上の「Installation」のとおりプラグインをインストールする。

```json
{
  "extraKnownMarketplaces": {
    "mori-claude-tools": { "source": { "source": "github", "repo": "systemshared-ai-advance/claude-common-plugins" } }
  },
  "enabledPlugins": { "core-dev@mori-claude-tools": true, "docs@mori-claude-tools": true }
}
```

### Claude Code on the Web

Anthropic がホストするクラウドセッションは、リポジトリの `.claude/settings.json` の `extraKnownMarketplaces` に書いたマーケットプレイスを登録しない。登録にはワークスペースの信頼の確認が要り、クラウドセッションはその確認を表示しないためである（公式ドキュメントの [What carries over from your setup](https://code.claude.com/docs/en/cloud-environments.md#what-carries-over-from-your-setup) と [Plugins shared through a repository](https://code.claude.com/docs/en/plugins/loading.md#plugins-shared-through-a-repository)）。自分の PC のユーザー設定だけで有効にしたプラグインも使えない。

クラウドセッションでプラグインを使う方法は次のとおり。

- リポジトリの SessionStart フック、または環境のセットアップスクリプトで、`claude plugin marketplace add` と `claude plugin install` を実行する。claude-dev-template の `.claude/hooks/session-start.sh` はこの方法を使い、`.claude/settings.json` の `extraKnownMarketplaces`（`source.ref` の固定を含む）と `enabledPlugins` のとおりに登録とインストールを行う。
- claude.ai のアカウントの [プラグインの画面](https://claude.ai/customize/plugins) で追加し、新しいセッションを始める（公式ドキュメントの [Install a plugin](https://code.claude.com/docs/en/plugins/install.md#install-a-plugin)）。

`systemshared-ai-advance/claude-common-plugins` は公開リポジトリである。`repo-workflow:issue-pickup` の 2.0（スクリプトの取得）は、このリポジトリを認証なしの https で `git fetch` するため、公開であることを前提にしている。非公開に変えると、この取得が失敗し、2.0 の「取得に失敗したとき」のとおり、セッション（対話のセッションと `repo-workflow:issue-launch` の子のセッション）はマージせずに止まる。

`repo-workflow` を除くプラグインは hooks を同梱していないため、Windows 固有のシェルやスクリプトを実行しない。`repo-workflow` の `merge-pr.sh` と `pickup.sh` は、bash 4.2 以降、git、gh、jq を使う。フックの 2 つのガードは macOS の `/bin/bash`（3.2）でも動き、jq を使う（`pre-push-guard.sh` は git も）。jq がないときは、警告を出してすべての操作を許可する。

## repo-workflow

`repo-workflow` は、テンプレートから作ったリポジトリ（以下 consumer）が写しとして持っていたスキル、手順書、スクリプト、フックをまとめたプラグインである（#8、#9）。consumer のルールファイル（`.claude/rules/` の `repository-workflow.md`、`development-phases.md`、`dashboard-contract.md` など）、`scripts/run-checks.sh`、`.claude/hooks/session-start.sh`、ガードのフックの写し（`.claude/hooks/`。「フック」の節）は consumer に残す。

| パス | 内容 |
| --- | --- |
| `skills/` | `issue-to-pr`、`pr-handoff`、`release-prep`、`issue-launch`、`issue-pickup`（凍結） |
| `scripts/merge-pr.sh` | develop へのマージ（`check`、`merge`）と、design から beta のフェーズの develop -> main のマージ（`check-main`、`merge-main`）の直前の条件を確かめてマージする |
| `scripts/pickup.sh` | **凍結**。自動着手のロック（`claude/active-work`）とキューを操作する。新しい作業には使わず、ワーカープールへの移行で削除する。使ってよいのは `pickup.sh queue`（読み取りだけ）に限る |
| `scripts/pre-push-guard.sh`、`scripts/mcp-branch-guard.sh` | PreToolUse のガード（`hooks/hooks.json` で登録する） |
| `tests/` | 上のスクリプトのテストと、全プラグインのスキル、エージェント、コマンドの frontmatter の検査。`bash plugins/repo-workflow/tests/run-all.sh` で全件を実行する |
| `config/repo-workflow.example.json` | consumer の設定ファイルの例。省略できる `phase` は書いていない |

### consumer の設定ファイル（`.claude/repo-workflow.json`）

consumer のリポジトリのルートの `.claude/repo-workflow.json` に置く。プラグインには置かない。

テンプレートから作ったリポジトリでは、このファイルは `bash scripts/compose-config.sh` が共通の土台と断片から作る出力で、直接は書き換えない（出力が合成の結果と違うと `bash scripts/validate-repo.sh` が失敗する）。`plugin_sha` は `.claude/common/repo-workflow.base.json` に、`gated_paths` と `pre_check_commands` は `.claude/ext/stack/repo-workflow.json`（スタック）か `.claude/ext/repo/repo-workflow.json`（リポジトリ）に、`phase` は `.claude/ext/repo/repo-workflow.json` だけに書く。

```json
{
  "plugin_sha": "<claude-common-plugins の 40 桁のコミット sha>",
  "gated_paths": ["app/src/appsscript.json"],
  "pre_check_commands": ["npm ci"]
}
```

| キー | 必須 | 形 | 意味 |
| --- | --- | --- | --- |
| `plugin_sha` | はい | 40 桁の小文字の 16 進数 | `merge-pr.sh` と `pickup.sh`（と手順書）を取得する claude-common-plugins のコミット。タグ、ブランチ名、短い sha は使わない |
| `gated_paths` | はい | 空でない文字列の配列（空の配列も可） | `merge-pr.sh` が `reason=gated-path` で止める変更のパス。bash のパターンで、`*` は `/` にも一致する。PR の変更ファイルと、名前を変えたファイルの元の名前に当てる。旧 `merge-pr.sh` の `GATED_PATHS` と同じ書き方 |
| `pre_check_commands` | いいえ（既定は空） | 文字列の配列 | 作業ブランチの PR での変更した範囲の試験と `bash scripts/validate-repo.sh` の前、および `develop` の先頭での全件の検査（`bash scripts/run-checks.sh`）の前に、リポジトリのルートで順に実行するコマンド（例: `["npm ci"]`）。どれかが失敗すると検査の失敗として扱う |
| `phase` | いいえ（ないときは `production`） | `design`、`prototype`、`alpha`、`beta`、`bugfix`、`production` のどれか（文字列） | 開発フェーズ。`merge-pr.sh` が、develop へのマージの証跡の形と、develop -> main の PR をマージしてよいか（`design` から `beta` だけ）を決める。`.claude/ext/repo/` の断片にだけ書く。変更は、人間が成果物を確かめた後に人間がマージする PR だけで行う |

読み方の規則（止まる理由 `reason` と読めなかったもの `step` の全部の一覧と、確かめる順は、`scripts/merge-pr.sh` の先頭のコメントにある）:

- 設定はすべて consumer の `origin` の `main` の版を読む。作業ツリー、作業ブランチ、PR のブランチの設定ファイルは読まない。このため、PR が設定ファイルを変えても、人間がその変更を `main` へマージするまで判定は変わらない。
- `merge-pr.sh` は、`origin` の `main` を `git fetch` し、`git rev-parse` で得た sha（M）に固定し、その後に `git ls-remote` で読んだ `main` が M と一致することを確かめる。M の設定ファイルから `phase` と `gated_paths` を読む。M に設定ファイルがないときは `result=stop reason=config-missing`、JSON でない、オブジェクトでない、`gated_paths` が空でない文字列（制御文字を含まない）の配列でない、`phase` があり 6 つの値のどれとも完全に一致しない（`null`、空文字、未知の値、複数行、配列）ときは `result=stop reason=config-invalid` で止める。`main` を読めないとき（`fetch` の失敗、`main` がない、`ls-remote` の失敗、名前が `refs/heads/main` と完全に一致する行が 2 行以上、`ls-remote` の `main` が M と違う）は `result=unknown step=config`。`merge` は PUT の直前にすべての条件をもう一度確かめ、M が 1 回目と違えば `result=stop reason=main-moved actual=<sha>` で止める。
- `phase` は M の設定ファイルだけから読む。PR の head、Issue、PR 本文、コメントからは読まない。PR が `develop` の先頭（D）と PR の先頭（H）の間で、合成済み設定（`.claude/repo-workflow.json`）か断片（`.claude/ext/*/repo-workflow.json`。`*` は `.claude/ext/` の下の 1 階層だけ）の `phase` を追加、削除、変更する（ファイルの削除と改名、JSON として読めない断片の内容の変更を含む）ときは、フェーズを問わず `result=stop reason=phase-change` で止める。この PR は人間がマージする。D か H のファイルの一覧や内容を読めないときは `result=unknown step=phase-change`。
- `phase` が `bugfix` と `production` のときは、証跡の行 `develop-merge-evidence: head=<H> develop=<D> review=APPROVE` だけを受け付ける（現行の条件）。`design` から `beta` のときは、`develop-merge-evidence: head=<H> develop=<D> review=APPROVE reviewed=<R>` も受け付ける。行は前後の空白（CR を含む）を除いてから比べ、行の全体がこの形と一致する行だけを数える。`head` と `develop` は H と D に完全に一致し、R は完全な sha である。R が H の祖先でない（compare API の `behind_by` が 0 でない）ときは `result=stop reason=reviewed-not-ancestor reviewed=<R>`、compare API を読めないときは `result=unknown step=compare-reviewed`。CI のチェック、レビューの状態、ラベルの条件はフェーズによらず同じである。
- 証跡の行は表示用の自己申告である。行がなければ止めるが、行に書かれたレビューが行われたことは確かめない。レビューについて `merge-pr.sh` が GitHub から確かめるのは、レビューの状態（未回答の依頼と変更要求）と、R が H の祖先であること（compare API）だけである。R から H までに変更がある場合は止めず、そのコミット数と変更ファイルの一覧を標準エラーに警告の行として出す（compare API の一覧は 300 件で切れるため、一覧は不完全なことがある）。`develop` の取り込みだけの差分を除く条件は consumer の規則で決める。
- `merge` は、2 回目の確認でレビューの状態（人ごとの最新）が 1 回目と違えば `result=stop reason=review-changed` で止める。PUT の直前の最後の読み取りとして、PR（state、merged、base の名前と sha、head の名前と sha、draft、ラベル、レビューの依頼の数、本文）、紐付く Issue の止めるラベル、人ごとの最新のレビュー、`origin` の `main` と `develop` の先頭を読み、2 回目の確認の値と違えば `pr-changed`、`label-gate-blocked` などのラベルの理由、`review-changed`、`main-moved actual=<sha>`、`develop-moved actual=<sha>` で止める。PUT の応答が曖昧なときと成功の後は、PR がマージ済みで base が `develop`、head が H であり、マージコミットの親が D、H の順であるときだけ `result=merged` を出す。最後の読み取りと PUT の間の変更は防げない。
- 残余リスク: 信頼できる実行主体がないため、`reviewed=<R>` の後の変更がレビューされたことを `merge-pr.sh` は証明できない。`reviewed=<R>` の形を受け付けるたびに、そのことを標準エラーの警告の行（`merge-pr.sh: warning: phase=<phase>: the evidence is self-reported; ...`）で出す。
- `gated_paths` が空でないとき、`merge-pr.sh` は PR の変更ファイルの一覧（`pulls/<n>/files`。GitHub は 3000 件までしか返さない）の件数を PR の `changed_files` と比べる。違うとき、または 3000 件以上のときは、一覧にないファイルを確かめられないため `result=stop reason=files-incomplete listed=<k> changed_files=<n>` で止める。`changed_files` が数でないときは `result=unknown step=files`。
- `ls-remote` のパターンは ref の名前の末尾でも一致する（`claude/1-x/refs/heads/main` というブランチも `refs/heads/main` に当たる）。`merge-pr.sh` と `pickup.sh` は、名前が `refs/heads/main`、`refs/heads/develop`、`refs/heads/claude/active-work` と完全に一致する行だけを使う。
- #8 D1 の付随の決定により、`.claude/repo-workflow.json` と `.claude/settings.json` を既定の `gated_paths` に入れない（D-07 のまま）。必要なリポジトリは自分の `gated_paths` に書く。

### develop -> main のマージ（`check-main`、`merge-main`。#43）

フェーズが `design`、`prototype`、`alpha`、`beta` のときだけ、Claude が develop -> main の PR を `merge-pr.sh check-main --pr <n> --head <H> --main <M>`（読み取りだけ）と `merge-pr.sh merge-main --pr <n> --head <H> --main <M>`（PUT は最大 1 回）でマージできる。H は `origin` の `develop` の先頭、M は `origin` の `main` の先頭である。`bugfix`、`production`、`phase` がないときは `result=stop reason=phase-not-allowed phase=<p>` で止まり、人間がマージする。

- main へマージしてよいのは、人間が始めた対話のセッションと `repo-workflow:issue-launch` の親セッションだけである。子のセッションとワーカープールが起動するセッションは develop まで。この制限は consumer の規則と運用で守るもので、技術的には強制できない（すべてのセッションが所有者のトークンを使う）。`merge-pr.sh` は、セッションの種別を PR 本文、引数、環境変数の自己申告から判定せず、出力にも記録しない。
- 進む条件: PR が open で、base が `main`、head が `develop`、同じリポジトリ、head の sha が H、base の sha が M、Draft でない、GitHub がマージできない（競合など）と判定していない（`mergeable-false`）。`origin` の `develop` が H、`origin` の `main` が M（違えば `develop-moved`、`main-moved`）。設定、フェーズ、`gated_paths`、自己保護の比較はすべて M から読む。`git` の置き換え（`refs/replace`）は無効にして読む。
- 初回: base が `main` の PR が 1 件もマージされていないリポジトリでは、`result=stop reason=first-main-pr` で止まり、人間がマージする。
- 証跡 `main-merge-evidence: head=<H> main=<M> phase=<p>` が PR 本文の 1 行（前後の空白は除く）と一致し、`phase` は M から読んだ値と一致する（違えば `evidence-missing`）。証跡は表示用の自己申告である。行がなければ止めるが、ほかの判定は GitHub の PR と Issue とレビューの状態、チェックの結果、compare API と、取得した M と H のコミットで行う。
- 含まれる変更: M..H にコミットがなければ `nothing-to-merge` で止める。M..H の first-parent のコミットは、すべて develop にマージされた PR のマージコミットでなければならない（`commits/<sha>/pulls` で、`merge_commit_sha` がそのコミットで base が `develop`、head がマージコミットの 2 つ目の親である PR を 1 件だけ特定する）。直接の push、PR のないマージ、squash、親が 3 つ以上のマージは `unattributed-commit commit=<sha>`。各 PR の本文に、マージコミットの親に一致する `develop-merge-evidence: head=<親 2> develop=<親 1> review=APPROVE`（`reviewed=<R>` 付きを含む）がなければ `develop-evidence-missing pr=<n>`。R がその PR の head の祖先でなければ `reviewed-not-ancestor pr=<n> reviewed=<R>`。手元の履歴の件数が compare API の `total_commits` と違えば（浅い clone など）`result=unknown step=history`。
- 止めるラベル（`gate:blocked`、`ai:blocked`、`gate:needs-human`）は、PR、PR に紐付く Issue、含まれる各 PR、その PR に紐付く Issue で確かめる。紐付く Issue は、ブランチ名と、本文のクローズキーワード（`Closes #N`、`Closes OWNER/REPO#N`、`Closes https://github.com/OWNER/REPO/issues/N`。GitHub のすべてのキーワードで、大文字と小文字を区別しない）から求める。別のリポジトリの Issue を指すクローズキーワードがあるとき、または PR の timeline に `connected` の事象（Development の欄での手動の関連付け。REST では相手が分からない）があるときは、`linked-issue-unidentified on=<pr|pr-N>` で止める。develop 用の `check` と `merge` も同じ形のクローズキーワードを読むが、別のリポジトリの Issue は確かめずに進む。timeline は読まないため、Development の欄で手動で関連付けた Issue では止まらず、そのラベルも確かめない。
- 変更のパス: 含まれる各 PR（マージコミットの 1 つ目の親からマージコミットまで）と、M から H まで（main だけにある変更も含む）を `git diff-tree -r --no-renames --no-relative --ignore-submodules=none` で読み、自己保護のパスに当たれば `self-protected path=<path>`、M の `gated_paths` に当たれば `gated-path path=<path>` で止める。改名は元と先の両方、削除、実行権限とシンボリックリンクの変更、サブモジュールも対象である。後の PR で元に戻した変更も PR ごとの確認で止まる。
- 自己保護のパスは `merge-pr.sh` の `RE_SELF_PROTECTED` に固定し、設定から弱められない（`gated_paths` は追加だけ）。大文字と小文字を区別しない。範囲は、どの階層でも `.claude` とその下のすべて、`.mcp.json`、`CLAUDE.md`、`CLAUDE.local.md`、`AGENTS.md`、ルートだけで `.github` と `scripts` とその下のすべて、`REVIEW.md`、`.gitmodules`、ルートと `docs/` で `CODEOWNERS` である（`.claude`、`.github`、`scripts` をファイル、リンク、サブモジュールに変える変更を含む）。これに触れる develop -> main の PR は常に人間がマージする。
- チェック（H の check run とコミットの status）は、失敗、取り消し、時間切れ、実行中、待機中が 1 件でもあれば止める。`skipped` と `neutral` は止めない。0 件でも止めず、標準エラーにその旨を 1 行出す（フェーズが `design` から `beta` であることを許可とする）。全ページを読み、読めた件数が `total_count` より少なければ `result=unknown step=check-runs` か `step=status`（develop 用の `check` と `merge` も同じ）。check run は API の既定（`filter=latest`）で読むため、同じスイートで同じ名前の run が複数あると最新のものだけを見る（省かれた古い run が実行中でも止めない。受け入れている限界）。レビューは、未回答の依頼と人ごとの最新の変更要求があれば止める。
- `merge-main` は、条件を 1 回確かめて `gh api user` で実行者を読んだ後、PUT の直前の最終確認として、変わりうるものをすべて読み直す: 含まれる各 PR の本文、ラベル、timeline、本文から求め直した Issue のラベル、main の PR の状態、ref と sha、Draft、ラベル、レビューの依頼、本文、timeline、紐付く Issue のラベル、レビュー、H のチェック、`origin` の `main` と `develop` の先頭。止める条件があればその理由で、1 回目と値が違えば `review-changed` か `pr-changed` で止める。PUT（`merge_method=merge`、`sha=H`）は 1 回だけで、再試行しない。応答が曖昧なときと成功の後は、PR がマージ済みで base が `main`、head が H、マージした人が PUT の前に読んだ実行者であり、マージコミットの親が M、H の順であるときだけ `result=merged` を出す。
- マージの後: 標準エラーの案内のとおり、PR と紐付く Issue に、同じマージ SHA のコメントがないことを確かめてから「フェーズ <p> の規則で Claude が main にマージした（<sha>）」とコメントする（再開しても二重にならない）。マージの後に再び実行すると `result=stop reason=merged` になるため、再開では、release-prep の「コメントの補完」のとおり、引数の PR に自分（`gh api user` の `login`）が投稿した同じ `merge_commit_sha` のコメントがあるときだけ、残りをコメントする（`merged_by` はすべてのセッションで所有者になるため使わない）。

フェーズを変えるときに、`merge-main` と競合しないための順（手順の全体は consumer の `.claude/rules/development-phases.md` の 5 章）:

1. main へマージしうるすべてのセッション（対話のセッションと `repo-workflow:issue-launch` の親セッション）を止める。
2. 実行中の `merge-main` がないことを確かめる。
3. 人間が、フェーズを変える PR を main へマージする。
4. セッションを再開する。

受け入れている残余リスク:

- 最終確認と PUT の間の変更は防げない。PUT は base の sha を指定できないため、この間に main が進むと、進んだ main へマージされる（最終確認では GitHub の PR の base の sha が M であることを確かめ、違えば `base-moved` で止める）。PUT の後にマージコミットの 1 つ目の親が M でなければ `result=unknown step=verify` で報告する。フェーズの変更との競合は上の手順で避ける。
- 別の PR のブランチに重ねた PR では、外側の PR だけを特定する。内側の PR のラベルは確かめられない。
- 8.1 のうちパスで決まらないものを判定したかどうかは、`gate:needs-human` のラベルでしか分からない。このラベルは、develop へのマージの後も PR から外さない。
- 証跡の行は PR 本文の自己申告で、編集できる。M から H の差分に対する独立レビューとチェックの結果を、信頼できる実行主体から得る仕組みはなく、レビューの後の変更も検出できない（`check-main` と `merge-main` は毎回、標準エラーに警告の行を出す）。
- `gh api` の宛先は origin の URL のホストで決める。受け付ける origin の URL は、ローカルのパス、`(https|http|ssh)://[user@]host[:port]/path`（ポートは、プロキシと `ssh.github.com` のときだけ）、`[user@]host:path` の形だけで、ほかの形（パスワード付き、IPv6、`file://` など）は `unknown step=origin-url` で止める。ホストのない URL、セッションのプロキシ（localhost、127.0.0.1）、`ssh.github.com` は github.com とみなすため、プロキシの転送先が GitHub Enterprise のときは、git で確かめたリポジトリと API の宛先が別になりうる。github.com で使う前提である。
- 本文のクローズキーワードの Issue の URL は `github.com` の形だけを紐付く Issue として読む（GitHub Enterprise の URL の Issue のラベルは確かめない）。
- `merge-pr.sh` は、自分が M の `plugin_sha` のコミットのものであることを確かめない。呼び出す側が、`--main` に渡す M の `plugin_sha` から取得する。

リポジトリごとの値の例（「なし」はキーを書いていないことを表す）:

| リポジトリ | `gated_paths` | `pre_check_commands` | 出どころ |
| --- | --- | --- | --- |
| claude-dev-template | `[]` | なし | `main` の設定ファイル（2026-12-30） |
| claude-portfolio-dashboard | `[]` | `["npm ci"]` | `main` の設定ファイル（2026-12-30） |
| GAS のスタックを使うリポジトリ | `["app/src/appsscript.json", ".claude/ext/stack/*"]` | なし | claude-dev-template の `main` の `stacks/gas/` の断片（2026-12-30） |
| claude-dev-template-test | `[]` | `[]` | #8 の差分の表 |
| kintone-ai-dev-template | #8 の時点の `GATED_PATHS` の 28 個のパターン（`tests/test-merge-pr.sh` の `GATED_KINTONE`）と `.claude/repo-workflow.json`（`GATED_PATHS` にあった `.claude/routines/merge-pr.sh` に代わり、`plugin_sha` と `gated_paths` の変更を止める） | `["npm ci"]` | #8 の差分の表 |

### スクリプトの取得と sha の固定

スキルと手順書は、`merge-pr.sh` と `pickup.sh` を、セッションが読み込んだプラグインからではなく、consumer の `main` の `plugin_sha` のコミットから一時ディレクトリへ取得して使う（#8 D1-B）。手順は `repo-workflow:issue-pickup` の 2.0 に書いてある。要点は次のとおり。

```
d="$(mktemp -d)"
git fetch --quiet origin +refs/heads/main:refs/remotes/origin/main
m="$(git rev-parse --verify 'refs/remotes/origin/main^{commit}')"   # 短い名前 origin/main はタグ refs/tags/origin/main が先に当たるため使わない
git show "$m":.claude/repo-workflow.json > "$d/repo-workflow.json"
jq -r '.plugin_sha' "$d/repo-workflow.json"          # ^[0-9a-f]{40}$ であることを確かめる
git init --quiet --bare "$d/plugin.git"
git -C "$d/plugin.git" fetch --quiet https://github.com/systemshared-ai-advance/claude-common-plugins +refs/heads/main:refs/remotes/upstream/main
git -C "$d/plugin.git" merge-base --is-ancestor <plugin_sha> refs/remotes/upstream/main   # 終了コード 0 のときだけ続ける
git -C "$d/plugin.git" show <plugin_sha>:plugins/repo-workflow/scripts/merge-pr.sh > "$d/merge-pr.sh"
git -C "$d/plugin.git" show <plugin_sha>:plugins/repo-workflow/scripts/pickup.sh > "$d/pickup.sh"
```

どれかの手順が失敗したときは、マージもロックの操作もせずに止まって報告する。`plugin_sha` が claude-common-plugins の `main` の履歴にないとき（`merge-base --is-ancestor` の終了コードが 0 でないとき）も失敗とする。GitHub はフォークに push されたコミットも元のリポジトリの URL で渡すため、sha だけを取得せず、`main` を取得してその履歴にあることを確かめる。`main` は `--depth` を付けずに取得する（深さを限ると、それより古い `plugin_sha` の祖先関係を確かめられないため）。Bash から `${CLAUDE_PLUGIN_ROOT}` でスクリプトを呼ばない（Bash ツールの環境にはこの変数が入らず、指す版もセッションの読み込みで決まるため）。

#8 D3-C により、consumer の `.claude/settings.json` のマーケットプレイスも同じ sha に固定する。

```json
{
  "extraKnownMarketplaces": {
    "mori-claude-tools": {
      "source": { "source": "github", "repo": "systemshared-ai-advance/claude-common-plugins", "ref": "<plugin_sha と同じ sha>" }
    }
  },
  "enabledPlugins": { "core-dev@mori-claude-tools": true, "repo-workflow@mori-claude-tools": true }
}
```

- `source.ref` に commit sha を書くには Claude Code v2.1.324 以降が要る。
- `ref` を固定すると、同じマーケットプレイスの全プラグイン（core-dev、docs など）が同じ sha に固定される。
- 上げるときは、consumer への 1 つの PR で `plugin_sha` と `ref` を同時に変える。claude-common-plugins の `main` が変わっても、consumer の `main` の固定値を変える PR を人間が `main` へマージするまで、consumer の判定は変わらない。
- `plugins/repo-workflow/` を変える claude-common-plugins の PR は、人間がマージする（#8 D1）。

### consumer が `plugin_sha` を上げる手順

claude-dev-template では、次の順で 1 つの PR で行う。詳細は claude-dev-template の `docs/operations/manual-operations.md` の 9.10 にある。claude-dev-template から作ったリポジトリは、この手順を実行せず、テンプレートの変更の取り込み（スキル `template-sync`）で受け取る。

1. 上げる先の、claude-common-plugins の `main` にあるコミットを決める。今の `plugin_sha` からの変更を [docs/CHANGELOG.md](docs/CHANGELOG.md) で読む。
2. `.claude/common/repo-workflow.base.json` の `plugin_sha` と `.claude/common/settings.base.json` の `source.ref` を、そのコミットの 40 桁の sha にする。
3. claude-common-plugins の作業コピーで `git fetch origin` を実行した後、`bash scripts/vendor-docsys.sh --from <claude-common-plugins の作業コピー>` を実行する。docsys の写し（`.claude/vendor/docsys/`）を作り直し、続けて、ガードの写し（`.claude/hooks/` の `pre-push-guard.sh` と `mcp-branch-guard.sh`）と記録 `.claude/hooks/SOURCE.json` を同じコミットから書く。そのコミットに 2 つのガードのどちらかがないとき、またはモードが 100755 でないときは、何も書かずに止まる。出力に「足した」のファイルがあれば一覧表（`.claude/common/manifest.tsv`）に必須の行を足し、「消した」のファイルの行は `removed` にする。
4. 3 で写らないものを合わせる。ガードのテストが変わったときは、変わった部分だけを `.claude/hooks/tests/` の写しに移す。`hooks/hooks.json` の matcher が変わったときは、`.claude/common/settings.base.json` の `hooks` も合わせる。
5. `bash scripts/compose-config.sh`、`python -X utf8 -I -B .claude/vendor/docsys/docgen.py build .`、`git add -A`、`bash scripts/apply-common.sh --update-manifest` の順に実行する。`stacks/gas/` のファイルが変わったときは、`bash scripts/apply-stack.sh --update-manifest gas` も実行する。
6. `bash scripts/validate-repo.sh` の終了コードが 0 であることを確かめる。

**3 のガードの写しを忘れると、`scripts/validate-repo.sh` の検査 18 が失敗する**（#10）。検査 18 は、記録の `plugin_sha` を設定と比べ、2 つのファイルの sha256 を記録と比べる。4 のテストの写しと、matcher と `hooks` の一致は、どの検査も確かめない。

3 のガードの写しと検査 18 は、検査 18 を持つ版の claude-dev-template に当てはまる。それより前の版では、2 つのガードを手で `.claude/hooks/` に写し、プラグインのスクリプトと `diff` で比べて確かめる（忘れても、どの検査も失敗しない）。

この PR は `.claude/` を変えるため、`main` へは人間がマージする。`merge-pr.sh` と `pickup.sh` は consumer に写しがなく、新しい `plugin_sha` が consumer の `main` に入った後に新しい版が使われる。

### フック

`hooks/hooks.json` は、`pre-push-guard.sh`（matcher `Bash`）と `mcp-branch-guard.sh`（matcher `^mcp__.+__(push_files|create_or_update_file|delete_file|merge_pull_request|enable_pr_auto_merge|update_pull_request_branch)$`）を `"${CLAUDE_PLUGIN_ROOT}"/scripts/...` で登録する。

consumer は、プラグインのフックに加えて、自分の `.claude/hooks/` のガードの写しも `.claude/settings.json` から呼ぶ（#8 の D2 の結論、2026-11-17）。プラグインが読み込まれないセッションでもガードが働くようにするためである。プラグインを有効にしたセッションでは同じガードが 2 回動き、どちらも同じ操作を拒否する。写しの内容は、`plugin_sha` の版のスクリプトと同じにする。

どちらのガードも、誤操作を防ぐためのもので、セキュリティ境界ではない。jq がないときと、入力を読めないときは許可する。

`pre-push-guard.sh` は、Bash のコマンドのうち次のものを拒否する。全部の一覧、判定のしかた、検出しない形は、スクリプトの先頭のコメントにある。

- `git push` と `jj git push` による `main`・`develop`・`claude/active-work` への push、force push、全ブランチを対象とする push（`--all`、`--branches`、`--mirror`、`--prune`）、リモートの ref の削除（どの ref でも）。
- 現在のブランチで宛先が決まる `git push`（refspec がないもの、`HEAD`、`@`、`$(git branch --show-current)` などで書いたもの）のうち、現在のブランチが `main`・`develop`・`claude/active-work` であるものと、現在のブランチを決められないもの。同じコマンドの中の `cd`、`pushd`、`popd`、`git -C`、`git checkout`、`git switch` を、成功したときと、失敗したか実行されなかったときに分けて反映し、どちらかが拒否の対象なら拒否する（`git switch claude/x; git push` は `main` では拒否し、`git switch claude/x && git push` は許可する）。決められずに拒否されたときは、`git push origin <ブランチの名前>` の形で書く。
- `gh pr merge`、`gh pr update-branch` と、`gh api` による PR のマージ、auto-merge の有効化、ブランチのマージ（`merges`）、PR のブランチの更新。
- `gh api` による、ref の作成・更新・削除と、`main`・`develop`・`claude/active-work` へのファイルの書き込み（Contents API。ブランチの指定がないものを含む）。

`mcp-branch-guard.sh` は、GitHub MCP による `main`・`develop`・`claude/active-work` へのファイルの書き込みと、PR のマージ、auto-merge の有効化、PR のブランチの更新を拒否する。GitHub のサーバーの名前はプラグインやコネクターで変わるため、ツール名の末尾で判定する。マージ、auto-merge、ブランチの更新のツールは、どのサーバーのものも拒否する。ファイルのツールは、`github` のほかのサーバーでは、引数に `owner` と `repo` があるときだけ判定する。matcher とスクリプトの両方が対象を決めるので、consumer の `.claude/settings.json` の matcher も上と同じ形にする。`plugin_sha` を上げてスクリプトか matcher が変わるときは、同じ PR で写しと matcher の両方を合わせる。

プラグインは `permissions` を持てない。PR のマージ、auto-merge の有効化、PR のブランチの更新の拒否は、consumer の `.claude/settings.json` の `permissions.deny` にも残す。`mcp__*__merge_pull_request`、`mcp__*__enable_pr_auto_merge`、`mcp__*__update_pull_request_branch` の形で書くと、ほかの名前の GitHub サーバーにも当たる。

## 開発 VPS

数人の開発者が 1 台の VPS で Claude Code を使うための共通セットアップ（スクリプト、設定の見本、手順書、設計書）を [vps/](vps/README.md) に置く。プラグインではなく、マーケットプレイスからはインストールされない。

## Repository layout

| パス | 内容 |
| --- | --- |
| `.claude-plugin/marketplace.json` | マーケットプレイスの定義（プラグインの一覧） |
| `plugins/` | プラグイン。1 つのディレクトリが 1 つのプラグインで、`.claude-plugin/plugin.json`、`skills/`、`agents/`（`repo-workflow` にはない）を持つ |
| `plugins/*/tests/` | プラグインのスクリプトのテスト（`core-dev` と `repo-workflow`）。`docs` のテストは `plugins/docs/docsys/tests/` と `plugins/docs/skills/html-handout/scripts/` にある |
| `plugins/repo-workflow/` | ほかのプラグインにない `hooks/`、`scripts/`、`config/` を持つ（[repo-workflow](#repo-workflow-1)） |
| `plugins/docs/docsys/` | 設計書の生成器。`.doc.yaml` を検証して HTML を作る `docgen.py`、スキーマ（`schemas/`）、図の部品（`diagrams/`）、テスト（`tests/`）。使い方は [plugins/docs/docsys/README.md](plugins/docs/docsys/README.md)。claude-dev-template とそこから作ったリポジトリは、写しを `.claude/vendor/docsys/` に持つ |
| `templates/` | チーム共有の `CLAUDE.md` のひな形（[Team CLAUDE.md template](#team-claudemd-template)） |
| `vps/` | 開発 VPS の共通セットアップ（スクリプト、設定の見本、手順書、設計書、テスト）。プラグインではない（[開発 VPS](#開発-vps)） |
| `docs/` | 変更の履歴（[docs/CHANGELOG.md](docs/CHANGELOG.md)） |
| `.github/` | タグの push で GitHub Release を作るワークフロー（`workflows/release.yml`） |
| `MIGRATION.md` | 最初のリリースで `~/.claude` から移行したときの記録 |

## Development

ローカルのプラグインディレクトリを直接読み込んで動作確認できる。フラグは繰り返し指定できる。

```
claude --plugin-dir ./plugins/core-dev
claude --plugin-dir ./plugins/core-dev --plugin-dir ./plugins/docs
```

`plugins/*/skills` 配下を編集した場合は、この方法でスキルが認識されること、および description のトリガー文が意図どおり発火することを確認してから push する。

## Validation

次のコマンドがすべて終了コード 0 であることを確認する（Claude Code の CLI が必要。全部で数秒）。

```
claude plugin validate . --strict
claude plugin validate ./plugins/core-dev --strict
claude plugin validate ./plugins/java-dev --strict
claude plugin validate ./plugins/dotnet-dev --strict
claude plugin validate ./plugins/web-dev --strict
claude plugin validate ./plugins/python-dev --strict
claude plugin validate ./plugins/repo-workflow --strict
claude plugin validate ./plugins/docs --strict
```

- `.` の検証は `marketplace.json` だけを対象にし、各プラグインの中身を見ない。プラグインのディレクトリの検証は、`plugin.json` に加えて、`skills`、`agents`、`hooks/hooks.json` を対象にする（Claude Code 2.1.358 で確認）。このため、`.` と 7 つのプラグインのすべてを検証する。
- スキルとエージェントの frontmatter がないことと、`description` がないことは失敗になる。閉じていない `[` や引用符のような YAML の値の書き誤りは検出されないため、`--plugin-dir` で読み込んで一覧に正しく出ることを確かめる。書き誤りのうち、引用符で囲んでいない値の、空白の後の `#`（以降がコメントになり、値が途中で切れる）と、後に空白がある `:` は、`bash plugins/repo-workflow/tests/test-skill-frontmatter.sh` で見つかる。

### Tests

変えた部分のテストを実行する。どれも失敗があれば終了コードが 0 以外になり、ネットワークも root も使わない。リポジトリのルートで実行する。所要時間は、Linux（4 CPU）で 2026-12-30 に測った値である。

| 対象 | コマンド | 必要なもの | 所要時間 |
| --- | --- | --- | --- |
| `repo-workflow` のスクリプトとフック、全プラグインのスキルなどの frontmatter | `bash plugins/repo-workflow/tests/run-all.sh` | bash 4.2 以降、git、jq | 5 分から 6 分 |
| `core-dev:test-run-discipline` の `run-tests.sh` | `bash plugins/core-dev/tests/test-run-tests.sh` | bash 3.2 以降 | 1 秒 |
| 同じスクリプトの自己診断 | `bash plugins/core-dev/skills/test-run-discipline/scripts/run-tests.sh --selftest` | bash 3.2 以降 | 1 秒未満 |
| `core-dev:config-sync` の `check-sync.sh` | `bash plugins/core-dev/tests/test-check-sync.sh` | bash 3.2 以降、git | 4 秒 |
| docsys | `python3 -X utf8 -I -B plugins/docs/docsys/tests/run_all.py` | Python 3.12 以降（標準ライブラリだけ） | 1 秒 |
| `.doc.yaml` と生成した HTML の一致 | `python3 -X utf8 -I -B plugins/docs/docsys/docgen.py check .` | Python 3.12 以降 | 1 秒未満 |
| `docs:html-handout` の `pack_doc.py` | `python3 -I plugins/docs/skills/html-handout/scripts/test_pack_doc.py` | Python 3（標準ライブラリだけ） | 1 秒 |
| `vps/` | `bash vps/tests/test-claude-vps.sh` | bash 4 以降、jq、python3 | 3 秒 |

- `docgen.py check .` は、docsys 自身のディレクトリを除く、リポジトリのすべての `.doc.yaml`（今は `vps/docs/` だけにある）を確かめる。
- `vps/docs/` の `.doc.yaml` を変えたときは、`python3 -X utf8 -I -B plugins/docs/docsys/docgen.py build vps/docs` で HTML を作り直す。
- `vps/tests/test-claude-vps.sh` のうち nftables の規則の構文の確認は、nft があり root で実行したときだけ行う。

### JSON の構文

JSON の構文チェックは次のようにする。

```
python -c "import json,os; fs=[os.path.join(r,n) for r,d,f in os.walk('.') if '.git' not in r.split(os.sep) for n in f if n.endswith('.json')]; [json.load(open(p,encoding='utf-8')) for p in fs]; print('OK',len(fs))"
```

`glob.glob('**/*.json', recursive=True)` は使わないこと。glob は既定で先頭がドットのパスにマッチしないため、`.claude-plugin/` 配下のマニフェストを 1 つも拾わず、それらを検査しないまま成功してしまう。Python 3.11 以降であれば `glob.glob(..., include_hidden=True)` でも代替できる。

## Update policy

- プラグインのバージョンは SemVer に従い、`0.1.0` から始める。
- プラグインの中身（skills / agents / スクリプト / フック / docsys）を変えたら、同じ PR で、該当プラグインの `plugin.json` の `version` を上げ、[docs/CHANGELOG.md](docs/CHANGELOG.md) に項目を足す。`version` が同じままだと、インストール済みの利用者には新しい内容が届かない。
- `docs/CHANGELOG.md` の見出しのバージョンは、リポジトリ全体の番号で、各 `plugin.json` の `version` とは別である。プラグインの外（`vps/`、`templates/` など）だけを変えたときは、CHANGELOG だけに足す。
- `1.0.0` 以降は、破壊的変更（スキル名の変更・削除、トリガー条件の非互換な変更）でメジャーを上げる。

利用側が更新を取り込む方法は、版を固定しているかどうかで違う。

- 固定していないとき: `claude plugin marketplace update mori-claude-tools` で一覧を更新し、プラグインごとに `claude plugin update <名前>@mori-claude-tools --scope <インストールしたときのスコープ>` を実行する。このマーケットプレイスの自動更新は、既定で無効である。
- 固定しているとき（テンプレートから作ったリポジトリ）: `main` のコミットの sha を `plugin_sha` と `source.ref` に書いて固定している。`main` が進んでも変わらず、固定値を上げる PR で取り込む（[consumer が `plugin_sha` を上げる手順](#consumer-が-plugin_sha-を上げる手順)）。

タグと GitHub Release は `v0.1.0` から `v0.1.6` までにだけある。それより後のバージョンは、CHANGELOG の見出しと `main` のコミットだけで表し、タグを作っていない。`.github/workflows/release.yml` は `v*` のタグの push でだけ動き、CHANGELOG の該当する節で GitHub Release を作り、Slack の Webhook の Secret があれば通知する。タグを作るときは `/core-dev:changelog-commit` を使う（タグを作るのは major / minor か、明示して頼んだときだけ）。

`plugin.json` の `version` は省略しない。`claude plugin validate --strict` が、`version` の欠落を失敗として扱う。

`marketplace.json` については、ルート直下の `description` をバリデータがそのまま受け付けたため、`metadata` ブロックは追加していない。

## Local-only configuration

以下は個人環境固有のため、このリポジトリには移さず `~/.claude` に残す。

- `CLAUDE.md`（個人のオーケストレーション方針。Codex / ECC への依存を含む）
- `skills/codex-brief-review`（Codex 前提。`skills/orchestration-core` は `core-dev:orchestration-core` として移行済み）
- `skills/local-vision-analysis`（lemonade server と PowerShell スクリプト、絶対パス依存）
- `skills/image-generation-style`（gpt-image-2 MCP サーバー前提）
- `rules/common/{agents,performance,hooks,development-workflow}.md`（Codex / ECC への言及を含む）
- `settings.json` / `settings.local.json`（権限設定、autoMode、マシン固有の絶対パス、絶対パス指定の `wt-local` マーケットプレイス）
- `.credentials.json`、`settings.json.glm`（認証情報を含む。**内容を共有・出力しないこと**）
- `.claude.json` の MCP `codex` サーバー定義

共有しない理由は 4 つに整理できる。第一に Codex / ECC プラグインへの依存があること。第二にローカル LLM や MCP サーバーという、マシンごとに存在が異なる実行系に依存すること。第三に絶対パスを含むこと。第四に認証情報そのものであること。

## Relationship to training-project-skills（棲み分け）

`training-project-skills` は、研修教材ドメインと個人方針を担当する。

- 研修教材ドメイン: `commands/MajorLectureMaterials/*`、`commands/generate-design-doc/*`
- 個人の Codex 依存方針: `claude-codex/`（CLAUDE.md、orchestration-core、rules/common）
- `claude-share/`（`templates/CLAUDE.md` + `core-dev` プラグインに置き換え済み。`training-project-skills` 側での削除は別作業として行うため、それまでは残る）

このリポジトリは、ドメインに依存しない再利用可能なプラグインを担当する。

両方に存在するスキルがある（`cognitive-rhythm-writing`、`html-design-doc`（このリポジトリでは `docs:html-handout`）、`japanese-tech-writing`、`test-run-discipline`、`changelog-commit`、および `claude-share/skills/*`）。これらの扱いは、次の 2 つの記述が食い違っており、どちらにするかは決まっていない。

- 最初のリリースのときの計画（[MIGRATION.md](MIGRATION.md)）では、別作業として `training-project-skills` 側から削除する。
- `core-dev:config-sync` の対応表（`plugins/core-dev/skills/config-sync/references/sync-map.tsv`）は、上の 5 つのスキルを `training-project-skills` にも置いて同期する対象にしている。
