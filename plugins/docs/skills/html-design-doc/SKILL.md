---
name: html-design-doc
description: 設計書（要件、決定記録、セキュリティ、未決事項、手順書、そのほかの設計文書）を、正本の `.doc.yaml` に表・箇条書き・図で書き、docsys の `docgen.py build` で HTML を生成する。「設計書を作って」「要件をまとめて」「決定記録を残して」「設計書を HTML で」と言われた時、既存の `.doc.yaml` か生成済みの設計書 HTML を直す時に使用。設計書そのものは、Mermaid の図やインタラクティブ版を求められても常にこのスキルで作り、図は `docs:uml-svg` の SVG にする。設計書とは別の資料（講義資料・配布資料・インタラクティブ版）を明示的に求められた時は、その資料だけ `docs:html-handout` を使用すること。UML などの図の SVG を描く作業には使用不可 — `docs:uml-svg` を使用すること。スライドには使用不可 — `docs:frontend-slides` を使用すること。「設計書そのものを HTML のスライドで」と求められても、設計書はこのスキルで作り、スライドは設計書とは別の成果物として `docs:frontend-slides` が作る（互いに引き渡さない）。
---

# html-design-doc

設計書の正本は `<name>.doc.yaml` である。
HTML は docsys が生成し、手で書かない。

docsys の仕様（YAML のサブセット、スキーマ、ブロック、ID と参照、図の取り込み）は `${CLAUDE_PLUGIN_ROOT}/docsys/README.md` にある。書き始める前に読む。リポジトリに docsys の写し（`.claude/vendor/docsys/`）があるときは、写しの `README.md` を読む。

## 方針

| 項目 | 決まり |
| --- | --- |
| 正本 | `<dir>/<name>.doc.yaml`。生成物は同じディレクトリの `<name>.html` |
| 本文の形 | 表（`table`）、箇条書き（`list`）、定義リスト（`deflist`）、図（`figure`）、注記（`note`）と、`kind` ごとの記録のブロックだけ |
| 散文 | 説明の段落を書かない。1 つの文字列は 1 文（「。」は 1 つまで）、160 文字まで |
| 図 | SVG のファイルを文書のディレクトリより下に置き、`figure` で取り込む。HTML に SVG を直接書かない |
| 生成 | `docgen.py build` だけで作る。生成済み HTML を手で編集しない |
| Markdown | 設計書を Markdown で書かない |
| 担当 | 設計書そのものは常にこのスキルで作る。Mermaid や PlantUML を求められても図は `docs:uml-svg` の SVG にする。設計書とは別の資料（講義資料、配布資料、インタラクティブ版）を明示的に求められたときだけ、その資料を `docs:html-handout` で作る。設計書のスライドは、設計書とは別の成果物として `docs:frontend-slides` が作る。このスキルはスライドを作らず、設計書を作る作業を `docs:frontend-slides` へ渡さない |

## 手順

1. 文書の種類（`kind`）を選ぶ。

   | `kind` | 内容 | 専用のブロック |
   | --- | --- | --- |
   | `requirements` | 要件 | `requirements`（`FR-010`、`NFR-01`、`CON-01`） |
   | `decisions` | 決定記録 | `decision`（`D-01`） |
   | `security` | 脅威、対策、リスク | `threats`、`controls`、`risks`（`T-01`、`S-01`、`R-01`） |
   | `open-issues` | 未決事項 | `issues`（`OI-01`） |
   | `procedure` | 手順書 | `steps`（`P-01`） |
   | `generic` | 上のどれでもない設計文書 | なし |

2. `<name>.doc.yaml` を書く。外枠は次の形にする。

   ```yaml
   schema: docsys/1
   kind: decisions
   title: 決定記録
   version: "0.1"
   status: ドラフト            # ドラフト、レビュー中、確定
   date: 2026-12-10
   sections:
     - id: records
       title: 決定
       blocks:
         - list:
             - 1 段目の項目
   ```

   - ブロックの形、インラインの記法（`` `code` `` と `[[ID]]`）、ID の決まりは docsys の README の「文書の形」と「ID と参照」に従う。
   - 文書をまたぐ参照は `[[<文書名>#ID]]` で書く。

3. 図が要るときは `docs:uml-svg` で SVG を作り、文書のディレクトリより下（例: `figures/`）に置く。

   ```yaml
   - figure:
       svg: figures/flow.svg
       caption: 処理の流れ
   ```

4. HTML を生成する。`<root>` の下の `*.doc.yaml` をすべて生成する。

   ```
   python -X utf8 -I -B "<docsys>/docgen.py" build <root>
   ```

   | リポジトリ | `<docsys>` | `<root>` |
   | --- | --- | --- |
   | `.claude/vendor/docsys/docgen.py` がある | `.claude/vendor/docsys` | リポジトリの検査と同じ値（リポジトリのルート `.`） |
   | ない | `${CLAUDE_PLUGIN_ROOT}/docsys` | 設計書を置くディレクトリ |

   - 写しがあるリポジトリで別の版や別の `<root>` を使うと、リポジトリの検査が NG になることがある。生成済みマーカーに docsys の版が入り、`[[ID]]` は `<root>` の全体で解決するためである。
   - `python` は 3.12 以上を指す。`python` がないか 3.12 より古い環境では、3.12 以上の `python3` などを使う。
   - 終了コードが 1 のときは、エラーの行番号の箇所を `.doc.yaml` で直し、もう一度実行する。検証のエラーのときは何も書かれていない。書き込みのエラー（権限、空き容量など）のときは、一部の HTML だけが新しくなっていることがある。
   - 出力先に手書きの HTML があると止まる。正本で置き換えてよいと確かめたときだけ `build --replace-handwritten` を使う。

5. 生成した HTML が正本と一致することを確かめる。

   ```
   python -X utf8 -I -B "<docsys>/docgen.py" check <root>
   ```

   - `<docsys>` と `<root>` は手順 4 と同じにする。
   - 終了コード 0 で完了とする。
   - `.doc.yaml` と生成した HTML を両方コミットする。生成済み HTML は LF で置く（git では `eol=lf`）。

6. 文面のレビューは `docs:doc-reviewer` に `.doc.yaml` を渡して行う。

## 禁止事項

- HTML を手で書くこと、生成済み HTML を編集すること。
- 説明の散文の段落、1 つの文字列に 2 文以上を入れること。
- HTML に SVG やスクリプトを直接書くこと。図は `figure` だけで取り込む。
- 設計書を Markdown で書くこと。
