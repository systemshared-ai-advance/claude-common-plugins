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

- SSH を鍵だけにし、内向きの通信を SSH だけにする（IPv4 と IPv6）。
- 開発者ごとに、CPU、メモリ、プロセス数、ディスクの上限を掛ける（大きさ S、M、L、XL）。
- 開発者の外向きの通信を、許可したホスト名への HTTPS だけにする（squid と nftables。DNS の抜け道になる systemd-resolved は止める）。
- Claude Code、gh、Node.js、rootless Docker を、署名の鍵の指紋を確かめた apt の配布元から入れる。
- Claude Code の managed settings で、bypassPermissions、PR のマージのツール、`/ship` を止める。

スクリプトは、API キー、トークン、Claude のログインを扱わない。

## 変えたとき

```bash
bash -n vps/claude-vps.sh
bash vps/tests/test-claude-vps.sh
python3 -X utf8 -I -B plugins/docs/docsys/docgen.py check vps/docs
```

ホストを変える処理は単体テストの対象外である。変えたときは、捨ててよい VM で `host`、2 回目の `host`、`user-add`、`check`、再起動の後の `check` を実行する。
