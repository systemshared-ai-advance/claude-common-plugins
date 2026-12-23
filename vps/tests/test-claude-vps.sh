#!/usr/bin/env bash
# claude-vps.sh の単体テスト。root も VPS も要らない（ホストを変えるコマンドは実行しない）。
# 実行: bash vps/tests/test-claude-vps.sh
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${DIR}/claude-vps.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "${TMP}"' EXIT
PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL: %s\n' "$*"; }

# 関数だけを読み込んだ別のシェルで式を実行する。標準出力と標準エラーを OUT、終了コードを RC に入れる
in_script() {
  OUT="$(SCRIPT="${SCRIPT}" TMP="${TMP}" bash -c 'source "${SCRIPT}"; trap - ERR; '"$1" 2>&1)"; RC=$?
}
# ファイルを書く関数の試験では、置き場（/etc、/var、/run）を一時ディレクトリに変えた写しを読み込む
sed -e "s|^readonly ETC_DIR=.*|readonly ETC_DIR=\"${TMP}/etc\"|" -e "s|^readonly BACKUP_DIR=.*|readonly BACKUP_DIR=\"${TMP}/backup\"|" \
  -e "s|/run/claude-vps\.|${TMP}/mark.|g" "${SCRIPT}" > "${TMP}/copy.sh"
IN=in_script
ok_when() { "${IN}" "$2"; if [ "${RC}" = 0 ]; then pass; else fail "$1: 終了コード ${RC}: ${OUT}"; fi; }
ng_when() { # <説明> <式> <出力に含まれる文>
  "${IN}" "$2"
  if [ "${RC}" != 0 ] && [[ "${OUT}" == *"$3"* ]]; then pass; else fail "$1: 終了コード ${RC}: ${OUT}"; fi
}
has() { if [[ "${OUT}" == *"$2"* ]]; then pass; else fail "$1: 「$2」がない"; fi; }
hasnt() { if [[ "${OUT}" != *"$2"* ]]; then pass; else fail "$1: 「$2」がある"; fi; }
config() { printf '%s\n' "$@" > "${TMP}/c.env"; }
LOAD='load_config "${TMP}/c.env"; validate_config'

# ---- 設定ファイル ----
cp "${DIR}/config.example.env" "${TMP}/c.env"
ok_when "見本の設定を読める" "${LOAD}"
in_script 'for k in ${CONFIG_KEYS}; do grep -q "^${k}=" '"'${DIR}/config.example.env'"' || echo "ない ${k}"; done'
hasnt "見本がすべてのキーを持つ" "ない"
in_script 'before="$(for k in ${CONFIG_KEYS}; do echo "${k}=${!k}"; done)"; '"${LOAD}"'; after="$(for k in ${CONFIG_KEYS}; do echo "${k}=${!k}"; done)"; [ "${before}" = "${after}" ] && echo SAME'
has "見本の値がスクリプトの既定値と同じ" "SAME"
config 'EGRESS_MODE=guard' '# 注記' '' 'SSH_PORT="222"'
in_script "${LOAD}"'; echo "${EGRESS_MODE} ${SSH_PORT}"'; has "引用符のある値とない値" "guard 222"
printf 'SSH_PORT="222"\r\n' > "${TMP}/c.env"
in_script "${LOAD}"'; echo "[${SSH_PORT}]"'; has "CRLF の設定" "[222]"
config 'PATH=/tmp'; ng_when "知らないキー" "${LOAD}" "知らないキー"
config 'export SSH_PORT=22'; ng_when "KEY=VALUE でない行" "${LOAD}" "KEY=VALUE"
config 'TIMEZONE="$(touch '"${TMP}"'/pwned)"'; ng_when "コマンドの置き換え" "${LOAD}" "使えない文字"
config 'TIMEZONE=`touch '"${TMP}"'/pwned`'; ng_when "逆引用符" "${LOAD}" "使えない文字"
if [ ! -e "${TMP}/pwned" ]; then pass; else fail "設定の値が実行された"; fi
while IFS='|' read -r line msg; do
  config "${line}"; ng_when "正しくない値 ${line}" "${LOAD}" "${msg}"
done <<'CASES'
ADMIN_USERS=""|ADMIN_USERS
ADMIN_USERS="root"|ADMIN_USERS
SSH_PORT="0"|SSH_PORT
SSH_PORT="1024"|SSH_PORT
SSH_PORT="880"|SSH_PORT
SSH_ALLOW_FROM="example.com"|SSH_ALLOW_FROM
SSH_ALLOW_FROM="999.1.1.1"|SSH_ALLOW_FROM
SSH_ALLOW_FROM="192.0.2.0/99"|SSH_ALLOW_FROM
SSH_ALLOW_FROM="2001:db8::/200"|SSH_ALLOW_FROM
SSH_ALLOW_FROM="192.0.2.1,192.0.2.2"|SSH_ALLOW_FROM
EGRESS_MODE="open"|EGRESS_MODE
EXTRA_ALLOWED_DOMAINS="https://example.com"|EXTRA_ALLOWED_DOMAINS
EXTRA_ALLOWED_DOMAINS="com"|EXTRA_ALLOWED_DOMAINS
SANDBOX_MODE="off"|SANDBOX_MODE
CLAUDE_CHANNEL="beta"|CLAUDE_CHANNEL
CLAUDE_MIN_VERSION="2.1"|CLAUDE_MIN_VERSION
CLAUDE_ORG_UUID="abc"|CLAUDE_ORG_UUID
NODE_MAJOR="lts"|NODE_MAJOR
DOCKER_MODE="root"|DOCKER_MODE
SWAP_GB="-1"|SWAP_GB
RESERVED_MEMORY_MB="4g"|RESERVED_MEMORY_MB
TIMEZONE="Asia/Nowhere"|TIMEZONE
CASES
config 'ALLOW_BYPASS_PERMISSIONS=yes'; ng_when "ホストで bypassPermissions を許す設定はない" "${LOAD}" "知らないキー"

# ---- 名前と大きさ ----
for n in taro dev-1 a1; do ok_when "名前 ${n}" "check_user_name ${n}"; done
for n in Taro 1dev a ../etc 'a b' root_x; do ng_when "名前 ${n}" "check_user_name '${n}'" "利用者の名前"; done
in_script 'size_spec M'; has "大きさ M" "2 4096 100 4096"
ng_when "知らない大きさ" "size_spec XXL" "大きさは"

# ---- 割り当て ----
FAKE='source "${TMP}/copy.sh"; trap - ERR; node_memory_mb() { echo 15990; }; node_disk_gb() { echo 788; };'
in_copy() { OUT="$(TMP="${TMP}" bash -c "${FAKE} $1" 2>&1)"; RC=$?; }
mkdir -p "${TMP}/etc/users"; printf 'size=M\nstate=active\n' > "${TMP}/etc/users/a"; printf 'size=L\nstate=disabled\n' > "${TMP}/etc/users/b"
IN=in_copy
ok_when "空きがあれば通る（停止中は数えない）" "require_capacity c L"
ng_when "メモリの空きが足りない" "require_capacity c XL" "メモリの空きが足りない"
ok_when "自分の今の割り当ては数えない" "require_capacity a L"
printf 'size=L\nstate=active\n' > "${TMP}/etc/users/b"
ok_when "契約のメモリちょうどまで割り当てられる（16 GB）" "require_capacity a M"
ng_when "ディスクの空きが足りない" "node_disk_gb() { echo 390; }; RESERVED_MEMORY_MB=0; require_capacity c M" "ディスクの空きが足りない"
ng_when "超えて割り当てない" "require_capacity c M" "メモリの空きが足りない"
IN=in_script

# ---- ファイアウォール ----
in_script 'nft_rules'
has "内向きは既定で拒否" "hook input priority filter; policy drop"
has "開発者の外向きを制限する" "meta skuid { 20000-29999, 100000-4294967294 } jump dev_egress"
has "開発者の規則の最後は拒否" $'log prefix "claude-vps egress: "\n    counter reject with icmpx admin-prohibited\n  }'
has "持ち主の分からない新しい接続を拒む" $'meta skuid 0-4294967294 accept\n'; has "持ち主の分からない新しい接続を拒む（規則）" 'oif != "lo" meta l4proto { tcp, udp } ct state new counter reject'
has "allowlist では DNS を止める" "th dport 53 counter reject"
hasnt "allowlist では 443 を直接許さない" "443"
in_script 'EGRESS_MODE=guard; nft_rules'
has "guard は社内のアドレスを止める" "169.254.0.0/16"
hasnt "guard は DNS を止めない" "th dport 53 counter reject"
in_script 'SSH_ALLOW_FROM="192.0.2.0/24 2001:db8::/32"; nft_rules'
has "SSH の送信元 IPv4" "ip saddr { 192.0.2.0/24 } accept"
has "SSH の送信元 IPv6" "ip6 saddr { 2001:db8::/32 } accept"
if command -v nft >/dev/null && [ "$(id -u)" = 0 ]; then
  for c in '' 'EGRESS_MODE=guard;' 'SSH_ALLOW_FROM="192.0.2.0/24 2001:db8::/32";'; do
    in_script "${c} nft_rules > \"\${TMP}/r.nft\"; nft -c -f \"\${TMP}/r.nft\""
    if [ "${RC}" = 0 ]; then pass; elif [[ "${OUT}" == *"not permitted"* || "${OUT}" == *"not supported"* ]]; then echo "SKIP: nft -c（この環境では使えない）"; else fail "nft の構文: ${OUT}"; fi
  done
else echo "SKIP: nft -c（nft と root が要る）"; fi

# ---- プロキシと sshd ----
in_script 'EXTRA_ALLOWED_DOMAINS=".example.co.jp"; allowed_domains'
has "Docker Hub の配信のホストを許す" "production.cloudfront.docker.com"
has "Claude のホスト" "api.anthropic.com"; has "足したホスト" ".example.co.jp"
hasnt "だれでも書ける置き場を既定で入れない" "storage.googleapis.com"
in_script 'DOCKER_MODE=none; allowed_domains'; hasnt "Docker を使わなければ docker.io を入れない" "docker.io"
in_script 'sshd_conf'
has "鍵だけ" "PasswordAuthentication no"; has "root を拒否" "PermitRootLogin no"
has "開発者の鍵は root のファイルだけ" 'AuthorizedKeysFile /etc/claude-vps/authorized_keys/%u'
has "開発者にプロキシを渡す" '"HTTPS_PROXY=http://10.254.254.1:880"'
in_script 'EGRESS_MODE=guard; sshd_conf'; hasnt "guard ではプロキシを渡さない" "HTTPS_PROXY"

# ---- managed settings ----
SETTINGS='WORK_DIR="${TMP}"; write_file() { cat; };'
in_script "${SETTINGS} step_claude_settings | sed 1d"
if jq -e '.permissions.disableBypassPermissionsMode == "disable" and (.permissions.deny | length) == 3 and .env.CLAUDE_CODE_DISABLE_SHIP == "1"
  and .env.HTTPS_PROXY == "http://10.254.254.1:880" and .requiredMinimumVersion == "2.1.352" and .sandbox == null
  and .allowManagedHooksOnly == null and .extraKnownMarketplaces == null and .env.CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC == null' <<< "${OUT}" >/dev/null 2>&1
then pass; else fail "managed settings の既定: ${OUT}"; fi
in_script "${SETTINGS} SANDBOX_MODE=required; EGRESS_MODE=allowlist; step_claude_settings 2>/dev/null | sed 1d"
if jq -e '.permissions.disableBypassPermissionsMode == "disable" and .sandbox.failIfUnavailable and .sandbox.allowUnsandboxedCommands == false' <<< "${OUT}" >/dev/null 2>&1
then pass; else fail "managed settings（sandbox）: ${OUT}"; fi

# ---- コンテナのプロキシ ----
F='f() { jq -c .proxies.default; };'
in_script "${F} echo '{}' | docker_proxy_filter | f"; has "空の設定にプロキシを足す" '"httpsProxy":"http://10.254.254.1:880"'
in_script "echo '{\"currentContext\":\"rootless\",\"proxies\":{\"default\":{\"noProxy\":\"db\",\"httpsProxy\":\"http://old\"}}}' | docker_proxy_filter | jq -c '[.currentContext, .proxies.default.noProxy, .proxies.default.httpsProxy, .proxies.default.httpProxy]'"
has "本人の設定を残してプロキシだけ替える" '["rootless","db","http://10.254.254.1:880",null]'
in_script "${F} echo '{}' | docker_proxy_filter | EGRESS_MODE=guard docker_proxy_filter | f"; has "guard では足したプロキシを消す" "{}"
in_script "${F} echo '{\"proxies\":{\"default\":{\"noProxy\":\"db\"}}}' | docker_proxy_filter | EGRESS_MODE=guard docker_proxy_filter | f"; has "guard でも本人の noProxy は残す" '{"noProxy":"db"}'
in_script "${F} EGRESS_MODE=guard; echo '{\"proxies\":{\"default\":{\"httpsProxy\":\"http://mine\"}}}' | docker_proxy_filter | f"; has "guard でも本人のプロキシは消さない" "http://mine"
in_script "echo broken | docker_proxy_filter"; if [ "${RC}" != 0 ]; then pass; else fail "壊れた設定は失敗にする"; fi

# ---- 管理者 ----
in_script 'admin_list " bob  alice bob "; admin_list "alice,bob"; admin_list ""'; has "管理者の一覧を比べられる形にする" $'alice,bob\nalice,bob'

STUB='run() { echo "RUN $*"; }; write_file() { cat >/dev/null; };'
in_script "${STUB} getent() { echo 'vps-admins:x:999:alice,bob'; }; ADMIN_USERS=alice; DRY_RUN=1; step_ssh"; has "外した管理者をグループから外す" "RUN gpasswd -M alice vps-admins"
in_script "${STUB} getent() { echo 'vps-admins:x:999:bob,alice'; }; ADMIN_USERS='alice bob'; DRY_RUN=1; step_ssh"; hasnt "同じなら変えない" "gpasswd"
in_script "${STUB} git() { :; }; EGRESS_MODE=guard; step_proxy_env"; has "guard では GitHub の URL の書き換えを消す" "RUN git config --system --unset-all url.https://github.com/.insteadOf"

# ---- fstab ----
FST='WORK_DIR="${TMP}"; findmnt() { case "$*" in *FSTYPE*) echo ext4 ;; *OPTIONS*) echo rw ;; esac; }; modprobe() { :; }; systemctl() { :; }; mount() { return 32; }; cp() { echo "cp $*"; }; awk() { :; }; write_file() { cat >/dev/null; };'
ng_when "再マウントに失敗したら止まる" "${FST} step_quota" "元に戻した"; has "再マウントに失敗したら fstab を戻す" "/fstab /etc/fstab"

# ---- write_file と反映の印 ----
in_copy 'f="${TMP}/w"; write() { echo "$1" | write_file 0644 "$f" >/dev/null; }; write a; echo "1:${CHANGED}"; write a; echo "2:${CHANGED}"; chmod 600 "$f"; write a; echo "3:${CHANGED}"; write b; echo "4:${CHANGED}"'
has "新しいファイル" "1:1"; has "同じ内容なら変えない" "2:0"; has "権限が違えば直す" "3:1"; has "内容が違えば直す" "4:1"
if [ "$(cat "${TMP}/backup${TMP}/w")" = a ]; then pass; else fail "最初の内容を控える"; fi
in_copy 'DRY_RUN=1; write_file 0644 "${TMP}/dry" <<< x; [ ! -e "${TMP}/dry" ] && echo NOFILE'; has "dry-run は書かない" "NOFILE"
# パイプで渡した変更でも印が付き、途中で止まった後の実行でも残る
in_copy 'echo x | write_file 0644 "${TMP}/m" >/dev/null; mark_if_changed t'
in_copy 'echo x | write_file 0644 "${TMP}/m" >/dev/null; mark_if_changed t; pending t && echo P1; apply_pending t echo RAN; pending t || echo P2; apply_pending t echo AGAIN'
has "止まった後の実行に印が残る" "P1"; has "反映のコマンドを実行する" "RAN"; has "反映した後に印を消す" "P2"; hasnt "2 回は反映しない" "AGAIN"
in_copy 'false_cmd() { return 1; }; CHANGED=1; mark_if_changed u; apply_pending u false_cmd'; in_copy 'pending u && echo STILL'; has "反映に失敗したら印を残す" "STILL"
in_copy 'DRY_RUN=1; run_quiet apt-get install x'; has "dry-run は捨てる出力のコマンドも表示する" "[dry-run] apt-get install x"

# 何もないホストでも、dry-run が最後まで進む（step_system の例）
in_copy 'DRY_RUN=1; timedatectl() { echo x; }; swapon() { :; }; step_system; echo END'; has "dry-run の step_system" "END"

# ---- repo-setup の計画 ----
cat > "${TMP}/settings.json" <<'JSON'
{"enabledPlugins": {"a@m": true, "b@m": false},
 "extraKnownMarketplaces": {"m": {"source": {"source": "github", "repo": "o/r", "ref": "abc"}}, "n": {"source": {"source": "directory", "path": "/x"}}}}
JSON
in_script 'repo_plan "${TMP}/settings.json"'
has "版を固定した登録" "$(printf 'marketplace\tm\to/r#abc')"; has "有効なプラグイン" "$(printf 'plugin\ta@m')"
hasnt "無効なプラグインを入れない" "b@m"; hasnt "github 以外の登録を扱わない" "/x"

if ! command -v ssh-keygen >/dev/null; then echo "SKIP: 公開鍵（ssh-keygen が要る）"; else
  ssh-keygen -q -t ed25519 -N '' -f "${TMP}/k"
  in_script 'count_keys < "${TMP}/k.pub"'; if [ "${OUT// /}" = 1 ]; then pass; else fail "公開鍵を数える: ${OUT}"; fi
  in_script 'echo junk | count_keys'; if [ "${OUT// /}" = 0 ] && [ "${RC}" = 0 ]; then pass; else fail "鍵でない行を数えない: ${OUT}"; fi
fi

git init -q "${TMP}/repo"; mkdir "${TMP}/repo/.claude"
if [ "$(id -u)" = 0 ]; then ROOT='id() { echo 1000; };'; else ROOT=''; fi
printf '{"enabledPlugins": {"a@m": true, "b\\u001b[2K@m": true}}' > "${TMP}/repo/.claude/settings.json"
ng_when "制御文字を含む名前を画面に出さずに拒む" "${ROOT} cmd_repo_setup \"\${TMP}/repo\" --yes" "形が正しくない"; hasnt "一覧を出していない" "宣言する"
printf '{"enabledPlugins": {"a@m": true}}' > "${TMP}/repo/.claude/settings.json"
ng_when "端末がなければ確かめずに入れない" "${ROOT} cmd_repo_setup \"\${TMP}/repo\" < /dev/null" "--yes を付ける"

# ---- 引数 ----
ok_when "help" 'main help'
ng_when "知らないコマンド" 'main foo' "知らないコマンド"
if [ "$(id -u)" != 0 ]; then ng_when "root が要る" 'main check' "root で実行する"; else ng_when "repo-setup は root で実行しない" 'main repo-setup .' "root では実行しない"; fi

printf '合格 %s 件、失敗 %s 件\n' "${PASS}" "${FAIL}"
[ "${FAIL}" = 0 ]
