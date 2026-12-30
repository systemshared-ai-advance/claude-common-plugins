---
name: markdown-conventions
description: Markdownファイル（.md）を作成・編集するときに必ず適用する記述規範。mdで書いてよい文書の範囲と、HTML変換前提の空行ルールなどを定める。README、CONTRIBUTING、人間が読まないメモ等のMarkdown出力時に使用。人が読む設計書には使用不可 — `docs:html-design-doc` を使用すること。人が読む講義資料・配布資料には使用不可 — `docs:html-handout` を使用すること。
---

# Markdown 記述規範

## mdで書いてよい文書

- mdは人間が読まないメモだけに使う。
- 例外として、GitHubが表示する `README.md` と `CONTRIBUTING.md` はmdのまま書く。
- リポジトリの規則がmdのままにすると定める文書（例: `CHANGELOG.md`、`docs/acceptance/*.md`、`tasks/*.md`、`specs/README.md`、`CLAUDE.md` やスキルなどClaudeが読む指示）もmdで書く。
- 人が読む設計書は `.doc.yaml` に書いてHTMLを生成する（`docs:html-design-doc`）。
- 人が読む設計書以外の資料はHTMLで作る（`docs:html-handout`）。

## 記述ルール

MarkdownはHTMLに変換される前提で記述する。

- ブロック要素の境界には空行を入れ、変換器が構文を確実に判別できるようにする。
  - 引用ブロック内で箇条書きを書く場合は、箇条書きの前後に空行（`>` のみの行）を挟んで確実に改行させる。
  - 見出し・表・コードフェンス・リストの前後にも空行を入れる。
- リストのネストはインデントを揃え、変換後に階層が崩れないようにする。

## Origin

user skills directory (markdown-conventions)
