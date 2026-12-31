# 開発 VPS の共通セットアップ

数人の開発者が 1 台の VPS（Ubuntu）で Claude Code を使うための、共通のセットアップである。

| ファイル | 内容 |
| --- | --- |
| [claude-vps.sh](claude-vps.sh) | ホストと開発者の設定、状態の検査を行うスクリプト |
| [config.example.env](config.example.env) | 設定の見本（秘密値を書かない） |
| [docs/claude-vps-setup.html](docs/claude-vps-setup.html) | 手順書（契約から使い始めと運用まで）。正本は `claude-vps-setup.doc.yaml` |
| [docs/claude-vps-design.html](docs/claude-vps-design.html) | 設計書（決定と理由、残るリスク、所有者が決めること）。正本は `claude-vps-design.doc.yaml` |
| [tests/test-claude-vps.sh](tests/test-claude-vps.sh) | 単体テスト（ホストを変えない） |

## 最短の手順

管理者が、VPS に SSH で入って実行する（`ubuntu` は sudo と SSH の公開鍵を持つ利用者）。

```bash
cp config.example.env config.env   # 値を直す
sudo bash claude-vps.sh host --config config.env --dry-run
sudo bash claude-vps.sh host --config config.env
# 今の接続を残したまま、別の端末から SSH で入れることを確かめる
sudo claude-vps user-add <名前> --ssh-key-file <公開鍵> --size M
sudo claude-vps check
```

開発者は、自分の名前で入り、自分のアカウントでログインする。

```bash
claude auth login
gh auth login --hostname github.com --git-protocol https --web
gh auth setup-git
# クローンごとに 1 回
claude-vps repo-setup   # 表示された内容を確かめて y と答える
```

## スクリプトが行うこと

- SSH を鍵だけにし、入れる利用者を管理者と開発者だけにする。内向きの新しい接続は SSH だけを許す（IPv4 と IPv6）。
- 開発者ごとに、CPU、メモリ、プロセス数、ディスクの上限を掛ける（大きさ S、M、L、XL）。
- 開発者の外向きの通信を、許可したホスト名への HTTPS だけにする（既定の `EGRESS_MODE=allowlist`。squid と nftables を使い、DNS の抜け道になる systemd-resolved は止める）。
- Claude Code、gh、Node.js、rootless Docker を、署名の鍵の指紋を確かめた apt の配布元から入れる。
- セキュリティ更新と、足した配布元のパッケージの更新を自動で入れる（再起動は自動で行わない）。
- Claude Code の managed settings で、bypassPermissions、PR のマージのツール、`/ship`、本人による更新を止め、ログインを claude.ai のアカウントに限り、最低の版を決める。
- cron と at を、root と管理者だけに許す（ジョブには開発者の上限が掛からないため）。

スクリプトは、API キー、トークン、Claude のログインを扱わない。コマンドの一覧は `claude-vps help` で見る。何も変えずに内容を表示する `--dry-run` は、`host` と `user-add` にある。

## 変えたとき

```bash
bash -n vps/claude-vps.sh
bash vps/tests/test-claude-vps.sh
# vps/docs の .doc.yaml を変えたときは、build で HTML を作り直してから check を実行する
python3 -X utf8 -I -B plugins/docs/docsys/docgen.py build vps/docs
python3 -X utf8 -I -B plugins/docs/docsys/docgen.py check vps/docs
```

単体テストには、bash、jq、git、python3 が要る。`ssh-keygen` がないときは公開鍵を数える試験を、root の権限と `nft` がそろわないときは nftables の規則の構文の試験を省き、`SKIP` の行を出す。

| 確かめ方 | 対象 |
| --- | --- |
| 単体テスト（関数の結果） | 設定の読み込みと検証、利用者の名前と大きさ、割り当ての空き、nftables の規則、許可リスト、sshd の設定、managed settings、コンテナのプロキシの設定、管理者のグループ、`/etc/fstab` を元に戻す処理、ファイルの置き換え、`repo-setup` が読む内容と拒否 |
| 単体テスト（ホストのコマンドを代役に替える） | 署名の鍵の照合、名前解決の切り替え、`user-add`、`user-resize`、`user-disable`、`user-enable`、`user-list`、`host --dry-run`、`check` の結果と終了コード |
| 実際の VM だけ | パッケージの導入、systemd の単位と slice の上限、SSH のログイン、通信の遮断、squid の設定の検査と起動、クォータ、rootless Docker、再起動の後の状態、`repo-setup` によるプラグインの導入 |

ホストを変える処理を変えたときは、捨ててよい VM で `host`、2 回目の `host`、`user-add`、`check`、再起動の後の `check` を実行する。
