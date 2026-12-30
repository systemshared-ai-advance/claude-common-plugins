# docsys

設計書の正本 `<name>.doc.yaml` から、同じディレクトリの `<name>.html` を決定論的に生成し、生成済みの HTML が正本と一致するかを検査する。
Python の標準ライブラリだけで動く（Node、PyYAML、cairosvg、Pillow を使わない）。

## 実行環境

- 最低 Python 版: 3.12（試験は Windows の 3.12.16 と Linux の 3.12.3、3.13.18 で通している）
- コマンド: この文書の `python` は Python 3.12 以上を指す。`python` がないか 3.12 より古い環境では、3.12 以上の `python3` などに読み替える
- 外部パッケージ: なし

## 使い方

```
python -X utf8 -I -B <docsys>/docgen.py build [--replace-handwritten] <root>
python -X utf8 -I -B <docsys>/docgen.py check <root>
```

| コマンド | 動作 | 終了コード |
| --- | --- | --- |
| `build` | `<root>` 以下のすべての文書を検証して HTML を書く。検証と出力先の確認で 1 件でもエラーがあれば何も書かない | 0: 成功、1: エラー、2: 使い方の誤り |
| `check` | `build` と同じ関数（`render_all`）で HTML を作り、ファイルに書かずにバイト単位で比べる | 0: OK、1: NG、2: 使い方の誤り |

- 同梱のモジュール、スキーマ、CSS、JS は `docgen.py` の位置（`__file__`）から読むため、作業ディレクトリはどこでもよい。
- `docgen.py` は `sys.dont_write_bytecode` を設定するため、`-B` を付けなくてもバイトコードを書かない。

`check` が NG にするもの:

- 正本から作った内容と一致しない HTML（古い HTML、手書きの HTML）
- HTML のない `.doc.yaml`
- 生成済みマーカーがあり、同じディレクトリの `<name>.doc.yaml` がない HTML、またはマーカーの `source` が自分の `<name>.doc.yaml` でない HTML
- 構文、スキーマ、参照（未定義・曖昧な `[[ID]]`）、図のエラー

## 文書の探索と出力

| 項目 | 決まり |
| --- | --- |
| 探索 | `<root>` 以下を再帰的にたどり、`*.doc.yaml` を集める。名前が `.` で始まるディレクトリ（`.git`、`.claude` など）と、実行している docsys 自身のディレクトリ（`<root>` そのものである場合を除く）はたどらない。シンボリックリンクのディレクトリもたどらず、その中の文書はエラーも警告もなく対象から外れる。読めない・入れないディレクトリや種類を調べられないエントリがあれば（`<root>` 自身を含む）、`build` も `check` もそのパスを挙げて NG にする |
| 出力先 | `<dir>/<name>.doc.yaml` から `<dir>/<name>.html` |
| 文書名 | `<name>`。`[A-Za-z0-9][A-Za-z0-9._-]{0,99}`（100 文字まで）に合わなければエラー。`<root>` の中で一意でなければエラー |
| リンク | `.doc.yaml`、出力先の HTML、図の SVG は、`<root>` の中にあり、`<root>` から下の各区間がシンボリックリンクでもジャンクションでもないこと。これに反するものは NG にする（ジャンクションのディレクトリは、たどったうえで中の文書を NG にする）。`check` は、リンクを通る HTML を開かずに NG にする |
| 書き込み | 書く前にすべての出力先を確かめ、ファイル以外（ディレクトリなど）があればどれも書かずにエラーにする。同じディレクトリの一時ファイルに書き、`os.replace` で 1 件ずつ置き換える。書き込みに失敗したとき（権限、空き容量など）は一時ファイルを消し、終了コード 1 で終わる。それまでに置き換えた HTML は元に戻さない。検査から書き込みまでの間にディレクトリを差し替えられることは検出しない（信頼できるローカルの作業コピーで使う前提） |
| 生成済みマーカー | HTML の 1 行目に `<!-- docsys:generated version=<VERSION> source=<name>.doc.yaml -->` |
| 手書きの HTML | 出力先に、自分の `<name>.doc.yaml` を名指すマーカーのない HTML があると、`build` はエラーで止まり上書きしない。置き換えるときは `build --replace-handwritten` を使う |
| 改行 | 生成済み HTML は LF で置く（git では `eol=lf`）。CRLF でチェックアウトすると `check` はマーカーを読めず、内容も一致しない |
| 決定論 | 出力は UTF-8（BOM なし）、改行は LF。時刻、乱数、絶対パスを入れない。版は `VERSION` から入れる。ディレクトリの一覧は名前順に並べる |
| 埋め込み | CSS（`style.css`）は `<style>` に埋め込む。JS（`toc.js`）は目次の開閉だけ |

## YAML のサブセット（yamlsub.py）

受理する文法:

- ブロックの mapping（`key: value`、`key:` の下に字下げした子）。キーは `A-Z a-z 0-9 _ -` だけで、引用符で囲まない
- ブロックの sequence（`- value`）。`- key: value` で始まる mapping の列、`- - value` の入れ子、`key:` と同じ字下げの `- ` の列も受理する
- プレーンの scalar。` #` から後はコメント。次の値は引用符で囲む
  - `: ` を含むか `:` で終わる値、`- ` で始まる値、`` ` ``、`@`、`%`、`?`、`&`、`*`、`!`、`|`、`>`、`{`、`[` で始まる値（囲まないとエラー。空の sequence `[]` を除く）
  - `#` で始まる値と ` #` を含む値（囲まないとエラーにならずに `#` から後が消える。`#123` は空文字列になる）。Issue の番号は `"#123"` と書く
- 二重引用符の scalar。エスケープは `\\`、`\"`、`\/`、`\n`、`\t`、`\uXXXX`（サロゲートの範囲 D800〜DFFF は不可）
- 単一引用符の scalar。`''` で `'` を表す
- 空の sequence `[]`
- コメント（行全体の `#`、値の後ろの ` #`）と空行

拒否するもの: anchor（`&`）、alias（`*`）、tag（`!`）、複数文書（`---`、`...`）、ブロック scalar（`|`、`>`）、flow mapping（`{}`）、`[]` 以外の flow sequence、重複キー、タブの字下げ、字下げの不整合、BOM、32 段を超える入れ子。

scalar はすべて文字列で返す。値のないキーは空文字列になる。型変換はスキーマが `integer` か `boolean` を指定したときだけ行う。
エラーは行番号つきで報告する。

## スキーマ

`schemas/` の JSON Schema のサブセット（schemacheck.py）を使う。
実装するキーワードは `type`、`required`、`properties`、`additionalProperties: false`、`items`、`enum`、`pattern`、`maxLength`、`minItems`、`$ref` と、`$ref` の参照先を置く `$defs` だけである。

- 不明なキーワードは、スキーマを読み込むときにエラーにする。`enum` には `string`、`integer`、`boolean` のどれかの `type` を明示する。`enum` の比較は型も見る（`1` は `enum: [true]` を通らず、`true` は `enum: [1]` を通らない）。
- `integer` への変換は 18 桁までの整数だけを受け付ける。
- `$ref` は同じファイルの `#/$defs/<name>` だけを許す。外部参照と循環参照は読み込み時にエラーにする。
- `pattern` は部分一致で調べる。全体を縛るときは `^` と `$` を書く。

検査の順序（前の段階にエラーがあれば、その段階のエラーだけを報告する）:

| 段階 | 内容 |
| --- | --- |
| 1 | 構文（YAML のサブセット） |
| 2 | 型変換（スキーマが `integer`、`boolean` を指定した値） |
| 3 | 型。ブロックが 1 つのキーの mapping であること、選択表にあるブロック種別であること |
| 4 | `required`、`additionalProperties`、`minItems` |
| 5 | `enum`、`pattern`、`maxLength` |
| 6 | 一律制約（すべての文字列） |

スキーマを通った文書に対して、続けて ID の重複と予約、`[[ID]]` の解決、表の列数、図を検査する。

一律制約（`schemacheck.py` の定数）:

| 定数 | 値 | 意味 |
| --- | --- | --- |
| `MAX_CHARS` | 160 | 文字列の最大の文字数 |
| `MAX_PERIODS` | 1 | 1 つの文字列に含める「。」の最大数（1 項目 1 文） |
| なし | なし | 改行（`\n`、`\r`、U+0085、U+2028、U+2029）を含めない。mapping のキーと、スキーマの `properties` にない値にも同じ制約を当てる |

### スキーマの選択表

`schema` の値で外枠のスキーマを、`schema` の値・`kind`・ブロック種別でブロックのスキーマを選ぶ（`docgen.py` の `FRAME` と `BLOCKS`）。表にない組み合わせはエラーにする。

| `schema` | `kind` | ブロック種別 | スキーマ |
| --- | --- | --- | --- |
| `docsys/1` | すべて | （外枠） | `doc.schema.json` |
| `docsys/1` | すべて | `table`、`list`、`deflist`、`figure`、`note` | `generic.schema.json#/$defs/<種別>` |
| `docsys/1` | `requirements` | `requirements` | `requirements.schema.json#/$defs/requirements` |
| `docsys/1` | `decisions` | `decision` | `decisions.schema.json#/$defs/decision` |
| `docsys/1` | `security` | `threats`、`controls`、`risks` | `security.schema.json#/$defs/<種別>` |
| `docsys/1` | `open-issues` | `issues` | `open-issues.schema.json#/$defs/issues` |
| `docsys/1` | `procedure` | `steps` | `procedure.schema.json#/$defs/steps` |

`kind` は `generic`、`requirements`、`decisions`、`security`、`open-issues`、`procedure` のどれかである。

## 文書の形

```yaml
schema: docsys/1
kind: decisions
title: 決定記録
version: "0.1"
status: ドラフト            # ドラフト、レビュー中、確定
date: 2026-12-10
sections:
  - id: records             # 省略すると sec-<番号>
    title: 決定
    blocks:
      - list:
          - 1 段目の項目
          - text: 子を持つ項目
            items:
              - 2 段目の項目
          - text: 外部の資料
            link: https://example.com/manual
      - figure:
          svg: figures/flow.svg
          caption: 処理の流れ
```

文書と節のキー:

| 場所 | キー | 必須 | 値 |
| --- | --- | --- | --- |
| 文書 | `schema` | 必須 | `docsys/1` |
| 文書 | `kind` | 必須 | 上の選択表の `kind` |
| 文書 | `title` | 必須 | 80 文字まで |
| 文書 | `version` | 必須 | `0.1` か `0.1.0` の形 |
| 文書 | `status` | 必須 | ドラフト、レビュー中、確定 |
| 文書 | `date` | 必須 | `YYYY-MM-DD` の形（実在する日付かは調べない） |
| 文書 | `sections` | 必須 | 節の列。1 件以上 |
| 節 | `id` | 任意 | 英字で始まる英数字、`_`、`-`。40 文字まで |
| 節 | `title` | 必須 | 80 文字まで |
| 節 | `blocks` | 必須 | ブロックの列。1 件以上。1 つのブロックは、ブロック種別 1 つをキーに持つ mapping |

ブロックの形（ここにないキーはエラー。「列」は 1 件以上の sequence。「文字列の列」と書いた欄は、値が 1 つでも `- ` で書く）:

| ブロック | 必須のキー | 任意のキー | 表示 |
| --- | --- | --- | --- |
| `table` | `columns`（文字列の列）、`rows`（行の列。1 行は文字列の列で、列数は `columns` と同じ） | なし | 表 |
| `list` | 項目の列。項目は、文字列か、`text` を持つ mapping | mapping の項目の `items`（2 段目の文字列の列）、`link`（`https://` で始まり、空白、`"`、`<`、`>` を含まない URL） | 2 段までの箇条書き |
| `deflist` | `term` と `desc`（文字列）を持つ mapping の列 | なし | 定義リスト |
| `figure` | `svg`（文書からの相対パス。`.svg` で終わる）と `caption`（文字列）を持つ mapping。ブロック形式で書く | なし | 図と図番号つきの説明 |
| `note` | 文字列 | なし | 注記 |
| `decision` | 1 件の mapping。`id`（`D-01`）、`title`（文字列）、`status`（採用、却下、保留）、`decision` と `reasons`（文字列の列） | `rejected`、`related`（文字列の列） | 見出しと定義リスト |
| `requirements` | mapping の列。`id`（`FR-010`、`NFR-01`、`CON-01`）、`title`（文字列）、`priority`（必須、推奨、任意） | `acceptance`、`related`（文字列の列） | 表 |
| `threats` | mapping の列。`id`（`T-01`）、`title`（文字列）、`impact`（文字列の列） | `controls`（文字列の列） | 表 |
| `controls` | mapping の列。`id`（`S-01`）、`title`（文字列）、`measures`（文字列の列） | `threats`（文字列の列） | 表 |
| `risks` | mapping の列。`id`（`R-01`）、`title`（文字列）、`reason`（文字列の列） | `response`（文字列の列） | 表 |
| `issues` | mapping の列。`id`（`OI-01`）、`title`（文字列）、`status`（未決定、決定済み） | `options`、`next`（文字列の列） | 表 |
| `steps` | mapping の列。`id`（`P-01`）、`title`（文字列） | `commands`、`checks`（文字列の列） | 表。`commands` はコード |

- 記録の `id` の数字は、`FR` が 3 桁、`NFR` と `CON` が 2 桁、`D`、`T`、`S`、`R`、`OI`、`P` が 2 桁以上である。
- `title` と `[[ID]]`、`link` の制限は次の段落、`id` の重複と予約は「ID と参照」、`svg` のパスは「図の取り込み（figure）」にある。

インラインの記法は `` `code` `` と `[[ID]]` だけである。文書の `title` と節の `title` には `[[` を書けない（`` `code` `` は見出しでも使える）。`link` を持つ項目の `text` には `[[ID]]` を書けない。ほかの文字（`<`、`&` など）はすべてエスケープする。

## ID と参照

| 項目 | 決まり |
| --- | --- |
| ID を持つもの | 節の `id`、各ブロックの記録の `id`（`D-01`、`T-01` など） |
| 文書内の参照 | `[[ID]]` |
| 文書間の参照 | `[[<文書名>#ID]]`（例: `[[decisions#D-01]]`）。文書名は `.doc.yaml` を除いたファイル名。リンク先のパスは区間ごとにパーセント符号化し、`./` か `../` で始める |
| 修飾のない参照の解決 | ID を持つ文書が全体で 1 つだけのとき、その文書へのリンクにする。同じ ID を持つ文書が 2 つ以上あれば、自分の文書を含んでいても曖昧としてエラーにし、`[[<文書名>#ID]]` で修飾させる |
| エラー | 文書内の ID の重複、未定義の参照、2 つ以上の文書にあり修飾のない参照（自分の文書を含めて曖昧）、予約された ID |
| 予約された ID | `toc`、`toc-toggle`、`main`、`sec-<数字>`、`f<数字>-` で始まる ID |
| 外部へのリンク | `list` の項目に `text` と `link`（`https://` で始まる URL）を書く。これ以外の形では外部へリンクしない |

## 図の取り込み（figure）

- `svg` は文書のディレクトリからの相対パスで、区切りは `/` だけを使う。
- 絶対パス、`\`、`.` と `..` と空の区間、途中にシンボリックリンクやジャンクションを含むパスはエラーにする。図は文書のディレクトリより下に置く。
- SVG は UTF-8 で、NUL を含まず、UTF-8 以外の `encoding` を宣言しない。ルート要素は `<svg>` とする。`<!DOCTYPE>` と `<!ENTITY>` はエラーにする。
- 1 つの SVG の中で id が重複しているか、空の id があればエラーにする。
- 文字参照（`&#13;`、`&#xD;`）で書いた CR は、属性の値と文字列のどこにあってもエラーにする（HTML は CR を LF に変えるため）。
- 埋め込むたびに文書内の出現順で接頭辞 `f<番号>-` を割り当て、`id`、`href="#..."`、`xlink:href`、`url(#...)`、`aria-labelledby`、`aria-describedby` を一緒に書き換える。同じ図を 2 回埋め込んでも id は重複しない。未定義の id への参照はエラーにする。

許可する要素（`svgembed.py` の `ELEMENTS`）:

`svg`、`g`、`defs`、`symbol`、`use`、`title`、`desc`、`path`、`rect`、`circle`、`ellipse`、`line`、`polyline`、`polygon`、`text`、`tspan`、`marker`、`filter`、`feDropShadow`、`feGaussianBlur`、`feOffset`、`feFlood`、`feBlend`、`feComposite`、`feMerge`、`feMergeNode`、`linearGradient`、`radialGradient`、`stop`、`clipPath`、`pattern`、および下の形の `style`

許可する属性（`svgembed.py` の `ATTRIBUTES`）:

- 表示属性（`PRESENTATION`）: `fill`、`fill-opacity`、`fill-rule`、`stroke`、`stroke-width`、`stroke-linecap`、`stroke-linejoin`、`stroke-dasharray`、`stroke-dashoffset`、`stroke-opacity`、`stroke-miterlimit`、`opacity`、`clip-path`、`clip-rule`、`filter`、`marker-start`、`marker-mid`、`marker-end`、`font-family`、`font-size`、`font-weight`、`font-style`、`text-anchor`、`dominant-baseline`、`alignment-baseline`、`baseline-shift`、`letter-spacing`、`word-spacing`、`text-decoration`、`visibility`、`display`、`paint-order`、`vector-effect`、`color`、`flood-color`、`flood-opacity`、`stop-color`、`stop-opacity`
- そのほか: `id`、`role`、`aria-label`、`aria-labelledby`、`aria-describedby`、`aria-hidden`、`x`、`y`、`x1`、`y1`、`x2`、`y2`、`cx`、`cy`、`r`、`rx`、`ry`、`fx`、`fy`、`width`、`height`、`d`、`points`、`pathLength`、`transform`、`viewBox`、`preserveAspectRatio`、`dx`、`dy`、`rotate`、`textLength`、`lengthAdjust`、`href`、`xlink:href`、`refX`、`refY`、`markerWidth`、`markerHeight`、`markerUnits`、`orient`、`filterUnits`、`primitiveUnits`、`stdDeviation`、`in`、`in2`、`result`、`mode`、`operator`、`offset`、`gradientUnits`、`gradientTransform`、`spreadMethod`、`clipPathUnits`、`patternUnits`、`patternContentUnits`、`patternTransform`

拒否するもの:

- `script`、`foreignObject`、`image`、`a` など、上にない要素
- `on` で始まるイベント属性、`style` 属性、`class` 属性など、上にない属性
- `href` と `xlink:href` の `#id` 以外の値
- 資源を参照できる属性（`fill`、`stroke`、`filter`、`clip-path`、`marker-start`、`marker-mid`、`marker-end`）の値のうち、全体が英字だけのキーワード、`#` で始まる 16 進の色、`rgb()` か `rgba()` の数値、1 つの `url(#id)`（`#id` は引用符で囲んでもよい。大文字と小文字を区別しない）のどれでもないもの。外部参照、`image()`、`image-set()`、閉じていない `url(` がこれに当たる
- 上の資源を参照できる属性を除く表示属性（`PRESENTATION`）で、`url`、`image`、`(` を含む値
- `transform` の値のうち、英数字、`(`、`)`、`,`、`.`、`+`、`-`、空白のほかの文字を含むか、`url` を含むもの
- `\` を含む属性の値（CSS のエスケープで `url(` を隠す形を含む）

図内の `<style>` は、属性と子要素を持たず、`要素名{表示属性:値;...}` の規則の並び（セレクタは許可した要素名とそのカンマ区切り）だけを許す。
規則は同じ図の該当する要素の表示属性に置き換え、`<style>` 要素は出力しない。置き換えた値も上の属性の検査を受ける。
`url(`、`@`、`\`、`<`、`>`、`!`（`!important` など）、`expression`、コメントを含む値、空の値と、それ以外の形はエラーにする。
宣言は、文字列（`"..."`、`'...'`）の外の `;` で区切る。文字列の中の `;` は値の一部として残す。閉じていない文字列はエラーにする。

## ファイル

| パス | 内容 |
| --- | --- |
| `docgen.py` | 生成器（`build`、`check`） |
| `yamlsub.py` | YAML のサブセットのパーサー |
| `schemacheck.py` | JSON Schema のサブセットの検証 |
| `svgembed.py` | SVG の許可リストの検査と id の書き換え |
| `schemas/` | 外枠と文書の種類ごとのスキーマ |
| `style.css`、`toc.js` | 埋め込む CSS と目次の開閉の JS |
| `diagrams/` | 図の部品（`diagsvg.py`、`pkgplan.py`）。uml-svg スキルが使う |
| `VERSION` | 生成済みマーカーに入れる版 |
| `tests/` | 試験とフィクスチャ。利用側のリポジトリの写し（`.claude/vendor/docsys/`）には入らない |

## 試験

```
python -X utf8 -I -B tests/run_all.py
```

docsys のディレクトリで実行する。標準ライブラリの `unittest` で、`tests/test_*.py` をすべて実行する。1 件でも失敗すれば終了コードが 1 になる。

| ファイル | 確かめること |
| --- | --- |
| `test_yamlsub.py` | YAML のサブセットの受理と拒否（`tests/yaml/accept/` の `.yaml` と期待値の `.json`、`tests/yaml/reject/`）、行番号、入れ子の上限 |
| `test_schema.py` | スキーマの読み込みのエラー、検査の段階の順、選択表とスキーマの対応 |
| `test_docgen.py` | `build` と `check` の結果、終了コード、エラーの行、文書の探索、リンク、手書きの HTML、ID と参照、図のパス |
| `test_svg.py` | 拒否する SVG、id と `<style>` の書き換え、`diagrams/` の部品の出力。uml-svg スキルの例のスクリプトを実行し、作った SVG がコミットしてある SVG と一致することも確かめる |
| `test_svgembed.py` | `svgembed.embed` のエラーの全文と、検査の順 |

`tests/docs/` の生成済み HTML はコミットしてあり、試験はそれが正本と一致することを確かめる。

次の試験は、右の場合に SKIP と表示して飛ばす:

| 試験 | 飛ばす場合 |
| --- | --- |
| シンボリックリンクの試験 | シンボリックリンクを作れない環境（特権のない Windows など） |
| `test_docgen.py` のディレクトリの権限の試験 4 件 | POSIX でない環境と、root で実行したとき |
| `test_svg.py` の uml-svg スキルの文書と例を読む試験 3 件 | uml-svg スキルが docsys と同じプラグインにないとき |
