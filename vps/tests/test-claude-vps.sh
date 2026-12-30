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
in_script "${STUB} WORK_DIR=\"\${TMP}\"; getent() { echo 'vps-admins:x:999:alice,bob'; }; ADMIN_USERS=alice; DRY_RUN=1; step_ssh"; has "外した管理者をグループから外す" "RUN gpasswd -M alice vps-admins"
in_script "${STUB} WORK_DIR=\"\${TMP}\"; getent() { echo 'vps-admins:x:999:bob,alice'; }; ADMIN_USERS='alice bob'; DRY_RUN=1; step_ssh"; hasnt "同じなら変えない" "gpasswd"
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

# ---- ホストのコマンドを代役にした試験 ----
# /etc、/run、配布元の systemd の単位も一時ディレクトリに変えた写しと、ホストを調べるコマンドと変えるコマンドの代役を読み込む
HOST="${TMP}/root"
sed -e "s|/etc/|${HOST}/etc/|g" -e "s|/run/|${HOST}/run/|g" -e "s|/usr/lib/systemd/system/|${HOST}/units/|g" "${TMP}/copy.sh" > "${TMP}/host.sh"
mkdir -p "${HOST}/etc/claude-code/managed-settings.d" "${HOST}/run/systemd/resolve" "${HOST}/units" "${TMP}/os"
echo '/dev/vda1 / ext4 defaults 0 1' > "${HOST}/etc/fstab"
echo '127.0.0.1 localhost' > "${HOST}/etc/hosts"
printf 'nameserver 127.0.0.53\nnameserver 192.0.2.53\nnameserver 2001:db8::53\n' > "${HOST}/run/systemd/resolve/resolv.conf"
echo '{"permissions": {"disableBypassPermissionsMode": "disable"}}' > "${HOST}/etc/claude-code/managed-settings.d/50-claude-vps.json"
cp "${DIR}/config.example.env" "${TMP}/etc/config.env"
cat > "${TMP}/stubs.sh" <<'STUBS'
require_root() { :; }
preflight() { OS_CODENAME=noble; ARCH=amd64; }
node_memory_mb() { echo 15990; }
node_disk_gb() { echo 788; }
for c in chmod loginctl pkill setquota usermod; do eval "${c}() { echo \"RUN ${c} \$*\"; }"; done
useradd() { echo "RUN useradd $*"; : > "${TMP}/os/${!#}"; }
id() { case "$1" in -u) echo 20001 ;; -nG) echo vps-devs ;; *) [ -e "${TMP}/os/$1" ] ;; esac; }
getent() {
  case "$1:${2:-}" in
    passwd:) printf 'root:x:0:0::/root:/bin/sh\nold:x:20004:20004::/home/old:/bin/sh\nprobe:x:29999:29999::/:/bin/sh\n' ;;
    passwd:*) echo "$2:x:20001:20001::${TMP}/home/$2:/bin/bash" ;;
    group:*) echo "$2:x:999:ubuntu" ;;
    ahostsv4:*) echo "192.0.2.10 STREAM $2" ;;
  esac
}
count_keys() { cat >/dev/null; echo 1; }
sh_as_user() { echo "AS $1"; cat; }
setup_rootless_docker() { echo "DOCKER $1"; }
set_docker_proxy() { echo "DOCKER-PROXY $1"; }
RESOLVED=enabled/active
systemctl() {
  case "$*" in
    "is-enabled systemd-resolved.service") echo "${RESOLVED%/*}" ;;
    "is-active systemd-resolved.service") echo "${RESOLVED#*/}" ;;
    "is-active -q systemd-resolved.service") [ "${RESOLVED#*/}" = active ] ;;
    "list-unit-files --no-legend systemd-resolved*") printf 'systemd-resolved.service x\nsystemd-resolved-varlink.socket x\n' ;;
    "is-enabled claude-vps-net.service") echo enabled ;;
    "is-active claude-vps-net.service") echo active ;;
    "is-active docker.service") echo inactive ;;
    is-active*) return 3 ;;
    *MemoryCurrent*) echo 5242880000 ;;
    *MemoryMax*) echo 4294967296 ;;
    *CPUQuotaPerSecUSec*) echo 2s ;;
    *) echo "RUN systemctl $*" ;;
  esac
}
timedatectl() { echo Etc/UTC; }
swapon() { :; }
blkid() { :; }
findmnt() { case "$*" in *FSTYPE*) echo ext4 ;; *OPTIONS*) echo rw ;; esac; }
modprobe() { :; }
quotaon() { echo 'user quota on / (/dev/vda1) is on'; }
sysctl() { echo 1; }
ss() { echo 'LISTEN 0 128 0.0.0.0:2222 0.0.0.0:* users:(("sshd",pid=1,fd=3))'; }
hostname() { echo vps-test; }
git() { :; }
nft() { case "$*" in *input*) echo 'policy drop' ;; *output*) echo 'meta skuid { 20000-29999, 100000-4294967294 } jump dev_egress' ;; esac; }
sshd() { printf '%s\n' 'passwordauthentication no' 'permitrootlogin no' 'allowgroups vps-admins' 'allowgroups vps-devs' "authorizedkeysfile ${KEYS_DIR}/%u"; }
claude() { echo '2.1.400 (Claude Code)'; }
sudo() { echo "not allowed"; }
quota() { echo '/ 1 99614720 104857600'; }
du() { printf '12M\t/x\n'; }
STUBS
in_host() { OUT="$(TMP="${TMP}" bash -c 'source "${TMP}/host.sh"; trap - ERR; source "${TMP}/stubs.sh"; '"$1" 2>&1)"; RC=$?; }
same() { if [ "$2" = "$3" ]; then pass; else fail "$1: 期待「$2」、実際「$3」"; fi; }
IN=in_host

# ---- 署名鍵 ----
# gpg の代役は、鍵のファイルの代わりに colons の行（pub と sub の後に、その指紋の fpr が続く）を返す
key_colons() { local k; for k in "$@"; do printf '%s:x:\nfpr:::::::::%s:\n' "${k%=*}" "${k#*=}"; done > "${TMP}/colons"; }
KEY='curl() { echo "${KEY_TEXT:------BEGIN PGP PUBLIC KEY BLOCK-----}" > "${!#}"; }
gpg() { case "$*" in *--show-keys*) cat "${TMP}/colons" ;; *) printf "%s\n" "-----BEGIN PGP ARMORED FILE-----" "Comment: x" "" AAAA "-----END PGP ARMORED FILE-----" ;; esac; }
KEYRING="${TMP}/root/etc/apt/keyrings/k.asc"; rm -f "${KEYRING}"; fetch() { fetch_key https://example.com/k "${KEYRING}" "AAAA1111 BBBB2222"; };'
key_colons pub=BBBB2222 sub=CCCC3333
ok_when "決めた主鍵と副鍵だけの鍵を置く" "${KEY} fetch; [ -f \"\${KEYRING}\" ]"
in_host "${KEY} KEY_TEXT=binary; fetch; cat \"\${KEYRING}\""
same "バイナリの鍵は ASCII の形にして置く" $'RUN chmod 0644 '"${HOST}"$'/etc/apt/keyrings/k.asc\n-----BEGIN PGP PUBLIC KEY BLOCK-----\n\nAAAA\n-----END PGP PUBLIC KEY BLOCK-----' "${OUT}"
key_colons pub=AAAA1111 pub=CCCC3333
ng_when "知らない主鍵が混ざっていれば止まる" "${KEY} fetch" "署名鍵の指紋が違う: https://example.com/k: CCCC3333"
if [ ! -e "${HOST}/etc/apt/keyrings/k.asc" ]; then pass; else fail "指紋が違う鍵を置いた"; fi
key_colons pub=AAAA; ng_when "指紋の一部だけの一致を認めない" "${KEY} fetch" "署名鍵の指紋が違う"
: > "${TMP}/colons"; ng_when "主鍵がなければ止まる" "${KEY} fetch" "署名鍵を読めない"
in_host "curl() { echo CURL; }; DRY_RUN=1; fetch_key https://example.com/k /x AAAA"; same "dry-run は鍵を取得しない" "[claude-vps] [dry-run] 署名鍵を取得して指紋を照合する: https://example.com/k" "${OUT}"

# ---- 名前解決 ----
DNS='run() { echo "RUN $*"; }; write_file() { echo "WRITE $2"; cat; };'
in_host "${DNS} step_dns"; same "単位がなければ止めない" $'WRITE '"${HOST}"$'/etc/hosts\n127.0.0.1 localhost\n127.0.1.1 vps-test' "${OUT}"
: > "${HOST}/units/systemd-resolved.service"
in_host "${DNS} step_dns; pending squid && echo PENDING"
has "上流の DNS サーバーだけを resolv.conf に書く" $'直して squid を再起動する。\nnameserver 192.0.2.53\nnameserver 2001:db8::53\nRUN cp'
has "allowlist では systemd-resolved の単位をすべて止める" $'RUN systemctl mask -q --now systemd-resolved.service\nRUN systemctl mask -q --now systemd-resolved-varlink.socket\nPENDING'
rm -f "${TMP}/mark.squid"
in_host "${DNS} RESOLVED=masked/inactive; step_dns"; hasnt "止めた後は何もしない" "RUN"
in_host "${DNS} RESOLVED=masked/active; step_dns"; has "動いていれば止め直す" "RUN systemctl mask -q --now systemd-resolved.service"
rm -f "${TMP}/mark.squid"
in_host "${DNS} EGRESS_MODE=guard; step_dns"; same "guard では動いている systemd-resolved に触れない" "" "${OUT}"
in_host "${DNS} EGRESS_MODE=guard; RESOLVED=masked/inactive; step_dns"
has "guard では止めた単位を戻す" $'RUN systemctl unmask -q systemd-resolved.service\nRUN systemctl unmask -q systemd-resolved-varlink.socket\nRUN systemctl enable -q --now systemd-resolved.service\nRUN ln -sf'

# ---- 開発者 ----
rm -f "${TMP}/etc/users/"*; printf 'size=L\nstate=disabled\n' > "${TMP}/etc/users/ben"; : > "${TMP}/os/ben"
slice() { cat "${HOST}/etc/systemd/system/user-20001.slice.d/60-claude-vps-size.conf"; }
in_host 'apply_limits aoi M'
same "M の上限" $'# aoi: 大きさ M（claude-vps.sh が書いた。手で変えない）\n[Slice]\nCPUQuota=200%\nMemoryHigh=3686M\nMemoryMax=4096M\nMemorySwapMax=1024M\nTasksMax=4096' "$(slice)"
has "M のディスクの上限" "RUN setquota -u aoi 99614720 104857600 4750000 5000000 /"
in_host 'quotaon() { :; }; apply_limits aoi S'; has "S は小さいと知らせる" "大きさ S（2 GB）は"; has "クォータが無効なら知らせる" "aoi のディスクの上限を掛けていない"; hasnt "クォータが無効なら掛けない" "setquota"

echo 'ssh-ed25519 AAAA aoi' > "${TMP}/aoi.pub"; ADD='cmd_user_add aoi --ssh-key-file "${TMP}/aoi.pub"'
in_host "${ADD} --dry-run"; same "user-add の dry-run は終了コード 0" 0 "${RC}"
has "次の UID を割り当てる（検査用の UID は数えない）" "[dry-run] useradd --create-home --shell /bin/bash --uid 20005 --user-group --groups vps-devs aoi"
if [ ! -e "${TMP}/etc/users/aoi" ]; then pass; else fail "user-add の dry-run が記録を書いた"; fi
in_host "${ADD}"; same "user-add の終了コード" 0 "${RC}"; has "user-add の結果" "作った: aoi（大きさ M、UID 20001）"
has "M の Claude Code の初期値" $'"CLAUDE_CODE_TOOL_MEMORY_LIMIT": "3072M",\n    "CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS": "4"'
has "ホームを本人だけに開く" "RUN chmod 0700 ${TMP}/home/aoi"; has "ログアウトの後も動かす" $'RUN loginctl enable-linger aoi\nDOCKER aoi'
same "鍵を置く" "$(cat "${TMP}/aoi.pub")" "$(cat "${TMP}/etc/authorized_keys/aoi")"; same "作った記録" $'size=M\nstate=active' "$(cat "${TMP}/etc/users/aoi")"
in_host "${ADD} --size L; ${ADD}"; same "大きさを書かなければ今の大きさのまま" $'size=L\nstate=active' "$(cat "${TMP}/etc/users/aoi")"
ng_when "停止した開発者は user-add で戻さない" 'cmd_user_add ben --ssh-key-file "${TMP}/aoi.pub"' "user-enable を使う"
while read -r size mem agents; do
  in_host "cmd_user_resize aoi ${size}"; has "user-resize ${size}" "変えた: aoi（大きさ ${size}）"
  has "${size} の値を知らせる" "CLAUDE_CODE_TOOL_MEMORY_LIMIT を ${mem}、CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS を ${agents} にする"
done <<'SIZES'
S 1536M 2
L 6144M 8
M 3072M 4
SIZES
ng_when "空きを超える大きさにしない" 'cmd_user_resize aoi XL' "メモリの空きが足りない（空き 11894 MB、必要 16384 MB）"
ng_when "停止した開発者の大きさは変えない" 'cmd_user_resize ben M' "停止している"
ng_when "記録のない利用者を扱わない" 'cmd_user_disable nobody' "claude-vps で作った利用者ではない"
mkdir "${TMP}/etc/users/sub"; in_host 'cmd_user_list'; rmdir "${TMP}/etc/users/sub"; hasnt "記録のファイルでないものを一覧に出さない" $'\nsub'
has "一覧（有効）" $'\naoi                  M     active    20001   5000MB       12M\n'; has "一覧（停止）" $'\nben                  L     disabled  20001   5000MB       12M\n'
has "一覧の空きは、有効な割り当てだけを引く" "割り当ての空き: メモリ 7798 MB、ディスク 488 GB"
in_host 'cmd_user_disable aoi'
has "user-disable のコマンド" $'RUN usermod --expiredate 1 aoi\nRUN loginctl disable-linger aoi\nRUN loginctl terminate-user aoi\nRUN systemctl stop user-20001.slice\nRUN pkill -KILL -U 20001'
same "停止の記録" $'size=M\nstate=disabled' "$(cat "${TMP}/etc/users/aoi")"
in_host 'cmd_user_enable aoi'
has "user-enable のコマンド" $'RUN usermod --expiredate  aoi\nRUN loginctl enable-linger aoi'; has "再開したらコンテナのプロキシを合わせる" $'DOCKER-PROXY aoi\n[claude-vps] 再開した: aoi'
same "再開の記録" $'size=M\nstate=active' "$(cat "${TMP}/etc/users/aoi")"

# ---- host の dry-run ----
for mode in allowlist guard; do
  sed "s/^EGRESS_MODE=.*/EGRESS_MODE=${mode}/" "${DIR}/config.example.env" > "${TMP}/c.env"
  before="$(find "${HOST}" "${TMP}/etc" | sort)"
  in_host 'main host --config "${TMP}/c.env" --dry-run'; same "host の dry-run（${mode}）の終了コード: ${OUT}" 0 "${RC}"
  has "host の dry-run（${mode}）が最後まで進む" "host の設定が終わった"; hasnt "host の dry-run（${mode}）はコマンドを実行しない" "RUN "
  same "host の dry-run（${mode}）はファイルを置かない" "${before}" "$(find "${HOST}" "${TMP}/etc" | sort)"
done

# ---- check ----
# setpriv の代役は、開発者の UID で試すコマンドを記録し、制限が働いているときの結果を返す
CHECK='setpriv() {
  echo "$*" >> "${TMP}/setpriv.log"
  case "$*" in
    *" bwrap "*) : ;;
    *" getent "*) return 2 ;;
    *" python3 "*) echo rejected ;;
    *"--proxy "*" https://api.anthropic.com/") echo 200/200 ;;
    *"--proxy "*) echo 000/403 ;;
    *) echo "${DIRECT:-000/000}" ;;
  esac
}
timeout() { shift; "$@"; }
stat() { case "$2" in "%U %a") echo "root 644" ;; *) echo 700 ;; esac; }
sysctl() { echo 0; }; RESOLVED=masked/inactive;'
headings() { grep -E '^(==|結果|$)' <<< "${OUT}"; }
in_host "${CHECK} cmd_check"; same "すべて OK なら終了コード 0: ${OUT}" 0 "${RC}"
same "check の節と結果" $'== ホスト\n== 外向きの通信（開発者の UID で試す）\n== 開発者\n\n結果: OK' "$(headings)"
hasnt "NG がない" "NG "; has "停止した開発者は WARN" "WARN  ben: 有効ではない（disabled）"
has "開発者の上限を記録の大きさと比べる" $'OK    aoi: メモリの上限\nOK    aoi: CPU の上限（1 秒あたり）\nOK    aoi: ディスクの上限（KB）'
AS='--reuid 29999 --regid 65534 --clear-groups'
same "開発者の UID で試すコマンド" "${AS} bwrap --ro-bind / / --unshare-net true
${AS} env -i PATH=/usr/bin:/bin curl --silent --output /dev/null --max-time 20 --write-out %{http_code}/%{http_connect} --proxy http://10.254.254.1:880 https://api.anthropic.com/
${AS} env -i PATH=/usr/bin:/bin curl --silent --output /dev/null --max-time 20 --write-out %{http_code}/%{http_connect} --proxy http://10.254.254.1:880 https://example.com/
${AS} env -i PATH=/usr/bin:/bin curl --silent --output /dev/null --max-time 20 --write-out %{http_code}/%{http_connect} --noproxy * --resolve api.anthropic.com:443:192.0.2.10 https://api.anthropic.com/
${AS} timeout 20 getent ahosts example.com
${AS} python3 -I -c " "$(grep -E "^${AS} " "${TMP}/setpriv.log")"
in_host "${CHECK} DIRECT=200/000; RESOLVED=enabled/active; quotaon() { :; }; cmd_check"; same "NG があれば終了コード 1" 1 "${RC}"
same "NG の数" $'== ホスト\n== 外向きの通信（開発者の UID で試す）\n== 開発者\n\n結果: NG 3 件' "$(headings)"
has "期待した値と実際の値を出す" "NG    systemd-resolved が止まっている（期待: masked/inactive、実際: enabled/active）"
in_host "${CHECK} sshd() { return 255; }; cmd_check"; has "調べるコマンドが失敗しても最後まで調べる" "結果: NG 4 件"
has "失敗した項目を NG にする" "NG    SSH: パスワード認証が無効（期待: no、実際: なし）"
sed -i "s/^EGRESS_MODE=.*/EGRESS_MODE=guard/" "${TMP}/etc/config.env"
in_host "${CHECK} DIRECT=404/000; cmd_check"; same "guard で OK" 0 "${RC}"; has "guard の節" $'OK    api.anthropic.com に届く\nWARN  EGRESS_MODE=guard'
IN=in_script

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
