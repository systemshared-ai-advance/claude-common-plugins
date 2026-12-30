#!/usr/bin/env bash
# claude-vps.sh: 複数の開発者が Claude Code の CLI を使う開発 VPS（Ubuntu）の共通セットアップ
#
# 使い方は `claude-vps.sh help`、手順と設計は同じディレクトリの docs/ を参照。
# 何度実行しても同じ状態になる（冪等）。秘密値（API キー、トークン、Claude のログイン）は扱わない。
set -Eeuo pipefail
# 「... | write_file」の write_file を今のシェルで動かす。別のシェルで動くと CHANGED が残らず、変えた設定が反映されない
shopt -s lastpipe
export LC_ALL=C.UTF-8
umask 022

readonly VERSION="0.2.0"
readonly ETC_DIR="/etc/claude-vps"
readonly CONFIG_FILE="${ETC_DIR}/config.env"
readonly USERS_DIR="${ETC_DIR}/users"
# 開発者の公開鍵は root が持つ。本人の権限で動く処理が鍵を足せないように、ホームの authorized_keys は使わない
readonly KEYS_DIR="${ETC_DIR}/authorized_keys"
readonly BACKUP_DIR="/var/backups/claude-vps"
readonly SELF_INSTALL="/usr/local/sbin/claude-vps"
readonly DEV_GROUP="vps-devs"
readonly ADMIN_GROUP="vps-admins"
# 開発者の UID はこの範囲から割り当てる。外向き通信の制限は、この範囲と subuid（コンテナの利用者）に掛ける。
# 間の番号（61184〜65534）は、systemd の一時的な利用者と nobody が使うため含めない。
readonly DEV_UID_MIN=20000
readonly DEV_UID_MAX=29999
readonly SUBUID_MIN=100000
# 検査で「開発者」として通信を試すときの UID（利用者には割り当てない）
readonly PROBE_UID=29999
readonly AS_PROBE=(setpriv --reuid "${PROBE_UID}" --regid 65534 --clear-groups)
# プロキシのアドレス。rootless Docker のコンテナからも届くように、127.0.0.1 ではなく lo に足したアドレスを使う。
readonly PROXY_ADDR="10.254.254.1"
# squid が止まっている間に開発者がこのポートを使えないように、1024 より小さい番号にする。
readonly PROXY_PORT="880"
readonly PROXY_URL="http://${PROXY_ADDR}:${PROXY_PORT}"
readonly NO_PROXY_HOSTS="localhost,127.0.0.1,::1,${PROXY_ADDR}"
readonly MANAGED_SETTINGS="/etc/claude-code/managed-settings.d/50-claude-vps.json"

DRY_RUN=0
CHANGED=0
WORK_DIR=""

# ---- 設定の既定値（config.env で上書きする） ----
ADMIN_USERS="ubuntu"
SSH_PORT="22"
SSH_ALLOW_FROM=""
EGRESS_MODE="allowlist"
EXTRA_ALLOWED_DOMAINS=""
SANDBOX_MODE="available"
CLAUDE_CHANNEL="stable"
CLAUDE_MIN_VERSION="2.1.352"
CLAUDE_ORG_UUID=""
NODE_MAJOR="22"
DOCKER_MODE="rootless"
SWAP_GB="4"
TIMEZONE="Asia/Tokyo"
RESERVED_MEMORY_MB="4096"
RESERVED_DISK_GB="200"
readonly CONFIG_KEYS=" ADMIN_USERS SSH_PORT SSH_ALLOW_FROM EGRESS_MODE EXTRA_ALLOWED_DOMAINS SANDBOX_MODE CLAUDE_CHANNEL CLAUDE_MIN_VERSION CLAUDE_ORG_UUID NODE_MAJOR DOCKER_MODE SWAP_GB TIMEZONE RESERVED_MEMORY_MB RESERVED_DISK_GB "

# ---- 共通の関数 ----
log()  { printf '[claude-vps] %s\n' "$*"; }
warn() { printf '[claude-vps] 警告: %s\n' "$*" >&2; }
die()  { printf '[claude-vps] エラー: %s\n' "$*" >&2; exit 1; }
trap 'printf "[claude-vps] エラー: %s 行目のコマンドが失敗した（終了コード %s）\n" "${LINENO}" "$?" >&2' ERR

# host と user-add で状態を変えるコマンドは、run を通すか、DRY_RUN を先に確かめる（--dry-run では表示だけにする）。
# ほかのコマンドに --dry-run はない
run() {
  if [ "${DRY_RUN}" = 1 ]; then
    printf '[dry-run]'; printf ' %q' "$@"; printf '\n'
  else
    "$@"
  fi
}

# 標準出力を捨てて実行する（--dry-run の表示は捨てない）
run_quiet() { if [ "${DRY_RUN}" = 1 ]; then run "$@"; else "$@" >/dev/null; fi; }

# write_file <mode> <path>: 標準入力の内容を置く。同じ内容なら何もしない。
# 変えたとき CHANGED=1。最初に変えるときだけ、元のファイルを BACKUP_DIR に残す。
write_file() {
  local mode="$1" path="$2" tmp
  CHANGED=0
  tmp="$(mktemp)"
  cat > "${tmp}"
  if [ -f "${path}" ] && cmp -s "${tmp}" "${path}" && [ "$(stat -c %a "${path}")" = "${mode#0}" ]; then
    rm -f "${tmp}"
    return 0
  fi
  CHANGED=1
  if [ "${DRY_RUN}" = 1 ]; then
    printf '[dry-run] write %s (mode %s)\n' "${path}" "${mode}"
    if [ -f "${path}" ]; then diff -u "${path}" "${tmp}" || true; else sed 's/^/    + /' "${tmp}"; fi
    rm -f "${tmp}"
    return 0
  fi
  if [ -f "${path}" ] && [ ! -e "${BACKUP_DIR}${path}" ]; then
    install -d -m 0700 "${BACKUP_DIR}"
    mkdir -p "${BACKUP_DIR}$(dirname "${path}")"
    cp -a "${path}" "${BACKUP_DIR}${path}"
  fi
  install -d -m 0755 "$(dirname "${path}")"
  install -m "${mode}" "${tmp}" "${path}"
  rm -f "${tmp}"
  log "書いた: ${path}"
}

# ファイルを書いた後、反映（再読み込みなど）が終わるまで印を残す。途中で止まっても、次の実行が反映をやり直す。
# 印は /run に置く（再起動すれば、すべて新しい内容で始まるため）。
PENDING=" "
mark_if_changed() { [ "${CHANGED}" = 0 ] || { PENDING+="$1 "; [ "${DRY_RUN}" = 1 ] || : > "/run/claude-vps.$1"; }; }
pending() { [[ "${PENDING}" == *" $1 "* ]] || [ -e "/run/claude-vps.$1" ]; }
applied() { PENDING="${PENDING/ $1 / }"; [ "${DRY_RUN}" = 1 ] || rm -f "/run/claude-vps.$1"; }
apply_pending() { # <印> <コマンド...>
  local m="$1"; shift
  pending "${m}" || return 0
  run "$@"
  applied "${m}"
}

is_uint() { [[ "$1" =~ ^[0-9]{1,9}$ ]]; }

# 設定ファイルは source せず、決めたキーの KEY=VALUE だけを読む（値の展開と実行をしない）
load_config() {
  local file="$1" line key value n=0
  [ -f "${file}" ] || die "設定ファイルがない: ${file}"
  while IFS= read -r line || [ -n "${line}" ]; do
    n=$((n + 1))
    line="${line%$'\r'}"
    [[ "${line}" =~ ^[[:space:]]*(#.*)?$ ]] && continue
    [[ "${line}" =~ ^([A-Z_]+)=(.*)$ ]] || die "${file}:${n}: KEY=VALUE の形ではない"
    key="${BASH_REMATCH[1]}"; value="${BASH_REMATCH[2]}"
    [[ "${CONFIG_KEYS}" == *" ${key} "* ]] || die "${file}:${n}: 知らないキー: ${key}"
    if [[ "${value}" =~ ^\"([^\"]*)\"$ ]]; then value="${BASH_REMATCH[1]}"; fi
    [[ "${value}" =~ ^[A-Za-z0-9\ ._:/,+-]*$ ]] || die "${file}:${n}: ${key} に使えない文字がある"
    printf -v "${key}" '%s' "${value}"
  done < "${file}"
}

validate_config() {
  local u d c
  [ -n "${ADMIN_USERS// /}" ] || die "ADMIN_USERS が空である"
  for u in ${ADMIN_USERS}; do
    [[ "${u}" =~ ^[a-z_][a-z0-9_-]{0,30}$ ]] && [ "${u}" != root ] || die "ADMIN_USERS の名前が正しくない: ${u}"
  done
  # 1024 以上は、sshd が止まっている間に開発者のプロセスが待ち受けに使えるため、許さない
  is_uint "${SSH_PORT}" && [ "${SSH_PORT}" -ge 1 ] && [ "${SSH_PORT}" -le 1023 ] && [ "${SSH_PORT}" != "${PROXY_PORT}" ] \
    || die "SSH_PORT は 1 から 1023 まで（プロキシの ${PROXY_PORT} を除く）: ${SSH_PORT}"
  for c in ${SSH_ALLOW_FROM}; do
    python3 -I -c 'import ipaddress, sys; ipaddress.ip_network(sys.argv[1], strict=False)' "${c}" 2>/dev/null \
      || die "SSH_ALLOW_FROM はアドレスか CIDR を空白で区切って書く: ${c}"
  done
  case "${EGRESS_MODE}" in allowlist|guard) ;; *) die "EGRESS_MODE は allowlist か guard: ${EGRESS_MODE}" ;; esac
  for d in ${EXTRA_ALLOWED_DOMAINS}; do
    [[ "${d}" =~ ^\.?[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$ ]] || die "EXTRA_ALLOWED_DOMAINS の名前が正しくない: ${d}"
  done
  case "${SANDBOX_MODE}" in available|required) ;; *) die "SANDBOX_MODE は available か required" ;; esac
  case "${CLAUDE_CHANNEL}" in stable|latest) ;; *) die "CLAUDE_CHANNEL は stable か latest" ;; esac
  [[ "${CLAUDE_MIN_VERSION}" =~ ^([0-9]+\.[0-9]+\.[0-9]+)?$ ]] || die "CLAUDE_MIN_VERSION は X.Y.Z の形"
  [[ "${CLAUDE_ORG_UUID}" =~ ^([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})?$ ]] || die "CLAUDE_ORG_UUID が UUID ではない"
  [[ "${NODE_MAJOR}" =~ ^[0-9]{2}$ ]] || die "NODE_MAJOR は 2 桁の数"
  case "${DOCKER_MODE}" in rootless|none) ;; *) die "DOCKER_MODE は rootless か none" ;; esac
  is_uint "${SWAP_GB}" || die "SWAP_GB は 0 以上の整数"
  is_uint "${RESERVED_MEMORY_MB}" || die "RESERVED_MEMORY_MB は整数"
  is_uint "${RESERVED_DISK_GB}" || die "RESERVED_DISK_GB は整数"
  [ -e "/usr/share/zoneinfo/${TIMEZONE}" ] || die "TIMEZONE が正しくない: ${TIMEZONE}"
}

# quotaon -p は、有効なときに 1 を返す
quota_on() { grep -q 'is on' <<< "$(quotaon -pu / 2>/dev/null || true)"; }

# 利用者のホームディレクトリ。return がないと、失敗の表示（ERR の trap）がこの関数の中でも出て 1 行増える
user_home() { getent passwd "$1" | cut -d: -f6 || return; }

require_root() { [ "$(id -u)" = 0 ] || die "root で実行する（sudo を付ける）"; }

# 大きさの定義
# 出力: vCPU メモリ(MB) ディスク(GB) プロセス数の上限
size_spec() {
  case "$1" in
    S)  echo "1 2048 50 2048" ;;
    M)  echo "2 4096 100 4096" ;;
    L)  echo "4 8192 200 8192" ;;
    XL) echo "6 16384 400 16384" ;;
    *)  die "大きさは S、M、L、XL のどれか: $1" ;;
  esac
}

# 大きさに合わせた Claude Code の設定値
# 出力: CLAUDE_CODE_TOOL_MEMORY_LIMIT CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS
claude_limits() { # <大きさ>
  local spec
  read -r -a spec <<< "$(size_spec "$1")"
  echo "$((spec[1] * 3 / 4))M $((spec[0] * 2))"
}

node_memory_mb() { awk '/^MemTotal:/ {print int($2 / 1024)}' /proc/meminfo; }
node_disk_gb() { df --output=size -BG / | awk 'NR==2 {sub("G", "", $1); print $1}'; }

# ---- host ----
# 読み込まずに値だけを取り出す（VERSION などの名前がこのスクリプトの変数と重なるため）
os_release() { sed -n "s/^$1=//p" /etc/os-release | tr -d '"'; }

preflight() {
  local u home
  [ "$(os_release ID)" = ubuntu ] || die "Ubuntu ではない: $(os_release ID)"
  case "$(os_release VERSION_ID)" in 24.04|26.04) ;; *) die "対応するのは Ubuntu 24.04 と 26.04 だけ: $(os_release VERSION_ID)" ;; esac
  OS_CODENAME="$(os_release VERSION_CODENAME)"
  ARCH="$(dpkg --print-architecture)"
  case "${ARCH}" in amd64|arm64) ;; *) die "対応しない CPU: ${ARCH}" ;; esac
  [ "$(ps -p 1 -o comm=)" = systemd ] || die "PID 1 が systemd ではない（コンテナでは使えない）"
  [ "$(stat -fc %T /sys/fs/cgroup)" = cgroup2fs ] || die "cgroup v2 ではない"
  # SSH をこれから鍵だけにするため、締め出されないことを先に確かめる
  for u in ${ADMIN_USERS}; do
    id "${u}" >/dev/null 2>&1 || die "管理者の利用者がいない: ${u}（先に作る）"
    [[ " $(id -nG "${u}") " == *" sudo "* ]] || die "${u} が sudo グループにいない"
    home="$(user_home "${u}")"
    ssh-keygen -l -f "${home}/.ssh/authorized_keys" >/dev/null 2>&1 \
      || die "${u} の ~/.ssh/authorized_keys に有効な公開鍵がない。鍵で入れることを確かめてからやり直す"
  done
}

fetch_key() { # <url> <path> <指紋（空白区切り）>
  local url="$1" path="$2" want="$3" tmp got f
  if [ "${DRY_RUN}" = 1 ]; then log "[dry-run] 署名鍵を取得して指紋を照合する: ${url}"; return 0; fi
  tmp="$(mktemp)"
  curl -fsSL --retry 3 --max-time 60 "${url}" -o "${tmp}" || die "署名鍵を取得できない: ${url}"
  # 主鍵の指紋がすべて、決めた指紋のどれかと一致することを確かめる（知らない鍵が混ざっていれば止まる）
  got="$(gpg --batch --show-keys --with-colons "${tmp}" 2>/dev/null | awk -F: '$1=="pub"{p=1} $1=="fpr"&&p{print $10; p=0}')"
  [ -n "${got}" ] || die "署名鍵を読めない: ${url}"
  for f in ${got}; do
    [[ " ${want} " == *" ${f} "* ]] || die "署名鍵の指紋が違う: ${url}: ${f}"
  done
  install -d -m 0755 /etc/apt/keyrings
  if grep -q 'BEGIN PGP PUBLIC KEY BLOCK' "${tmp}"; then
    install -m 0644 "${tmp}" "${path}"
  else
    gpg --batch --enarmor < "${tmp}" 2>/dev/null \
      | sed 's/PGP ARMORED FILE/PGP PUBLIC KEY BLOCK/; /^Comment:/d' > "${path}"
    chmod 0644 "${path}"
  fi
  rm -f "${tmp}"
}

apt_source() { # <名前> <URL> <suite> <component> <鍵のファイル>
  write_file 0644 "/etc/apt/sources.list.d/claude-vps-$1.sources" <<SRC
# claude-vps.sh が書いた。手で変えない。
Types: deb
URIs: $2
Suites: $3
Components: $4
Architectures: ${ARCH}
Signed-By: $5
SRC
}

step_packages() {
  log "パッケージ"
  export DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1
  run apt-get -qq update
  run_quiet apt-get -y -qq install ca-certificates curl gnupg jq git tmux build-essential python3 python3-venv ripgrep unzip rsync \
    nftables unattended-upgrades bubblewrap socat uidmap dbus-user-session slirp4netns quota acl

  fetch_key https://downloads.claude.ai/keys/claude-code.asc /etc/apt/keyrings/claude-code.asc \
    "31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE"
  apt_source claude-code "https://downloads.claude.ai/claude-code/apt/${CLAUDE_CHANNEL}" "${CLAUDE_CHANNEL}" main /etc/apt/keyrings/claude-code.asc
  fetch_key https://cli.github.com/packages/githubcli-archive-keyring.gpg /etc/apt/keyrings/githubcli.asc \
    "2C6106201985B60E6C7AC87323F3D4EA75716059 7F38BBB59D064DBCB3D84D725612B36462313325"
  apt_source github-cli https://cli.github.com/packages stable main /etc/apt/keyrings/githubcli.asc
  fetch_key https://deb.nodesource.com/gpgkey/nodesource.gpg.key /etc/apt/keyrings/nodesource.asc \
    "6F71F525282841EEDAF851B42F59B5F99B1BE0B4"
  apt_source nodejs "https://deb.nodesource.com/node_${NODE_MAJOR}.x" nodistro main /etc/apt/keyrings/nodesource.asc
  if [ "${DOCKER_MODE}" = rootless ]; then
    fetch_key https://download.docker.com/linux/ubuntu/gpg /etc/apt/keyrings/docker.asc \
      "9DC858229FC7DD38854AE2D88D81803C0EBFCD88"
    apt_source docker https://download.docker.com/linux/ubuntu "${OS_CODENAME}" stable /etc/apt/keyrings/docker.asc
  fi
  run apt-get -qq update
  run_quiet apt-get -y -qq install claude-code gh nodejs
  if [ "${DOCKER_MODE}" = rootless ]; then
    run_quiet apt-get -y -qq install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin docker-ce-rootless-extras
    # root で動く Docker は使わない（docker グループは root と同じ権限になり、公開ポートがファイアウォールを通らない）
    run systemctl disable -q --now docker.service docker.socket containerd.service
  fi
}

step_updates() {
  log "自動更新"
  write_file 0644 /etc/apt/apt.conf.d/20auto-upgrades <<'CONF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
CONF
  # Ubuntu のセキュリティ更新は既定で対象になる。このスクリプトが足した apt の配布元も対象にする。
  # 再起動は自動で行わない（実行中のセッションが止まるため）。check が再起動の要否を出す。
  write_file 0644 /etc/apt/apt.conf.d/52claude-vps <<'CONF'
Unattended-Upgrade::Origins-Pattern {
  "site=downloads.claude.ai";
  "site=cli.github.com";
  "site=deb.nodesource.com";
  "site=download.docker.com";
};
Unattended-Upgrade::Automatic-Reboot "false";
CONF
}

step_system() {
  log "時刻、sysctl、スワップ、cron"
  [ "$(timedatectl show -p Timezone --value)" = "${TIMEZONE}" ] || run timedatectl set-timezone "${TIMEZONE}"
  write_file 0644 /etc/sysctl.d/60-claude-vps.conf <<'CONF'
fs.inotify.max_user_watches = 524288
fs.inotify.max_user_instances = 1024
kernel.dmesg_restrict = 1
CONF
  mark_if_changed sysctl; apply_pending sysctl sysctl -q --system
  # 途中で止まっても続きから進むように、段階ごとに確かめる
  if [ "${SWAP_GB}" -gt 0 ] && [ -z "$(swapon --noheadings --show=NAME)" ]; then
    if [ "$(blkid -p -s TYPE -o value /swapfile 2>/dev/null)" != swap ]; then
      run rm -f /swapfile
      run fallocate -l "${SWAP_GB}G" /swapfile
      run chmod 0600 /swapfile
      run mkswap -q /swapfile
    fi
    grep -qE '^/swapfile[[:space:]]' /etc/fstab || { cat /etc/fstab; echo "/swapfile none swap sw 0 0"; } | write_file 0644 /etc/fstab
    run swapon /swapfile
  fi
  # cron と at のジョブは利用者の slice の外で動き、資源の上限が掛からないため、開発者には許さない
  local allow
  allow="$(echo root; tr ' ' '\n' <<< "${ADMIN_USERS}" | sed '/^$/d')"
  write_file 0644 /etc/cron.allow <<< "${allow}"
  write_file 0644 /etc/at.allow <<< "${allow}"
}

step_quota() {
  log "ディスクのクォータ"
  local fstype
  fstype="$(findmnt -no FSTYPE /)"
  if [ "${fstype}" != ext4 ]; then warn "/ が ext4 ではない（${fstype}）ため、ディスクのクォータを設定しない"; return 0; fi
  if ! modprobe -n quota_v2 2>/dev/null; then
    # クラウド用の小さいカーネルは quota のモジュールを別のパッケージに持つ
    run_quiet apt-get -y -qq install "linux-modules-extra-$(uname -r)" || true
    # 次の版のカーネルにも入るように、版のない名前のパッケージも入れる
    if grep -q '^ii' <<< "$(dpkg-query -W -f '${db:Status-Abbrev}\n' linux-image-virtual 2>/dev/null)"; then
      run_quiet apt-get -y -qq install linux-image-extra-virtual || true
    fi
  fi
  if ! modprobe -n quota_v2 2>/dev/null && [ "${DRY_RUN}" = 0 ]; then
    warn "カーネルに quota_v2 がないため、ディスクのクォータを設定しない"; return 0
  fi
  if ! grep -qE '(^|,)(usrquota|usrjquota=)' <<< "$(findmnt -no OPTIONS /)"; then
    cp -a /etc/fstab "${WORK_DIR}/fstab"
    awk '$1 !~ /^#/ && $2 == "/" && $3 == "ext4" && $4 !~ /usrjquota|usrquota/ {
           $4 = $4 ",usrjquota=aquota.user,jqfmt=vfsv1" } {print}' /etc/fstab | write_file 0644 /etc/fstab
    if [ "${DRY_RUN}" = 0 ] && ! findmnt --verify >/dev/null 2>&1; then
      cp -a "${WORK_DIR}/fstab" /etc/fstab
      die "/etc/fstab の検査に失敗したため、元に戻した（findmnt --verify）"
    fi
    run systemctl daemon-reload
    # 効かない指定を残すと、次の起動で / が読み取り専用になりうる
    run mount -o remount / || {
      cp -a "${WORK_DIR}/fstab" /etc/fstab; systemctl daemon-reload
      die "クォータを付けた / の再マウントに失敗したため、/etc/fstab を元に戻した"
    }
  fi
  if [ ! -e /aquota.user ]; then run quotacheck -cum /; fi
  if ! quota_on; then run quotaon -u /; fi
}

step_cgroup() {
  log "資源の上限（既定）"
  # 開発者ごとの上限は user-add が user-<UID>.slice.d に書く。これは全利用者に掛ける最低限の上限
  write_file 0644 /etc/systemd/system/user-.slice.d/50-claude-vps.conf <<'CONF'
[Slice]
CPUAccounting=yes
MemoryAccounting=yes
TasksAccounting=yes
TasksMax=8192
CONF
  mark_if_changed systemd
  # rootless Docker のコンテナの CPU と入出力の上限を、利用者の systemd に任せる（既定は memory と pids だけ）
  write_file 0644 /etc/systemd/system/user@.service.d/50-claude-vps-delegate.conf <<'CONF'
[Service]
Delegate=cpu cpuset io memory pids
CONF
  mark_if_changed systemd; apply_pending systemd systemctl daemon-reload
}

step_apparmor() {
  log "AppArmor（bubblewrap の user namespace）"
  # 公式文書の手順（sandbox-troubleshooting の「Add an AppArmor profile for bubblewrap」）
  if [ "$(sysctl -n kernel.apparmor_restrict_unprivileged_userns 2>/dev/null || echo 0)" = 1 ]; then
    if grep -rlsqE '^profile +[^ ]+ +/usr/bin/bwrap' /etc/apparmor.d --exclude=bwrap; then
      warn "bwrap のプロファイルが既にあるため、足さない"
      return 0
    fi
    write_file 0644 /etc/apparmor.d/bwrap <<'CONF'
abi <abi/4.0>,
include <tunables/global>

profile bwrap /usr/bin/bwrap flags=(unconfined) {
  userns,
  include if exists <local/bwrap>
}
CONF
    mark_if_changed apparmor; apply_pending apparmor systemctl reload apparmor
  fi
}

allowed_domains() {
  # 先頭の「.」は、その名前とすべてのサブドメインを表す（squid の dstdomain）。
  # 誰でも置き場を作れるホスト（storage.googleapis.com など）は、データの持ち出し先になるため既定では入れない。
  cat <<'LIST'
api.anthropic.com
mcp-proxy.anthropic.com
.claude.ai
.claude.com
.frame.claudeusercontent.com
.github.com
.githubusercontent.com
ghcr.io
registry.npmjs.org
pypi.org
files.pythonhosted.org
LIST
  if [ "${DOCKER_MODE}" = rootless ]; then
    cat <<'LIST'
.docker.io
production.cloudflare.docker.com
production.cloudfront.docker.com
docker-images-prod.6aa30f8b08e16409b46e0173d6de2f56.r2.cloudflarestorage.com
LIST
  fi
  tr ' ' '\n' <<< "${EXTRA_ALLOWED_DOMAINS}" | sed '/^$/d'
}

step_proxy() {
  if [ "${EGRESS_MODE}" != allowlist ]; then
    if [ -e /usr/lib/systemd/system/squid.service ]; then run systemctl disable --now squid.service; fi
    return 0
  fi
  log "許可リストのプロキシ（squid）"
  # 配布元の設定のまま起動すると、手元からの通信をすべて通すため、設定を置くまで起動させない
  [ -e /usr/lib/systemd/system/squid.service ] || run systemctl mask -q squid.service
  run_quiet apt-get -y -qq install squid
  allowed_domains | sort -u | write_file 0644 "${ETC_DIR}/allowed-domains.txt"; mark_if_changed squid
  write_file 0644 /etc/squid/squid.conf <<CONF
# claude-vps.sh が書いた。手で変えない（元のファイルは ${BACKUP_DIR} にある）。
# 開発者の外向き通信を、許可したホスト名への HTTPS だけに限る。TLS の中は見ない。
http_port ${PROXY_ADDR}:${PROXY_PORT}
acl to_private dst 0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.168.0.0/16 224.0.0.0/4 240.0.0.0/4 ::1 64:ff9b::/96 fc00::/7 fe80::/10 ff00::/8
acl https_port port 443
acl CONNECT method CONNECT
acl allowed dstdomain -n "${ETC_DIR}/allowed-domains.txt"
http_access deny !CONNECT
http_access deny !https_port
http_access deny !allowed
http_access deny to_private
http_access allow allowed
http_access deny all
cache deny all
cache_mem 8 MB
via off
forwarded_for delete
shutdown_lifetime 3 seconds
coredump_dir /var/spool/squid
CONF
  mark_if_changed squid
  write_file 0644 /etc/systemd/system/squid.service.d/50-claude-vps.conf <<'CONF'
[Unit]
Requires=claude-vps-net.service
After=claude-vps-net.service
CONF
  mark_if_changed squid; mark_if_changed systemd; apply_pending systemd systemctl daemon-reload
  if [ "${DRY_RUN}" = 0 ]; then
    squid -k parse >/dev/null 2>&1 || { squid -k parse 2>&1 | grep -iE 'error|fatal' >&2; die "squid の設定が正しくない"; }
  fi
  run systemctl unmask -q squid.service
  run systemctl enable -q squid.service
  if pending squid || ! systemctl is-active -q squid.service; then run systemctl restart squid.service; applied squid; fi
}

nft_rules() {
  local ssh_src4="" ssh_src6="" c
  for c in ${SSH_ALLOW_FROM}; do
    if [[ "${c}" == *:* ]]; then ssh_src6+="${ssh_src6:+, }${c}"; else ssh_src4+="${ssh_src4:+, }${c}"; fi
  done
  cat <<NFT
#!/usr/sbin/nft -f
# claude-vps.sh が書いた。手で変えない。ほかのテーブル（ufw など）には触れない。
table inet claude_vps
delete table inet claude_vps
table inet claude_vps {
  set ssh4 { type ipv4_addr; flags dynamic, timeout; timeout 1m; size 65535; }
  set ssh6 { type ipv6_addr; flags dynamic, timeout; timeout 1m; size 65535; }

  chain input {
    type filter hook input priority filter; policy drop;
    ct state established,related accept
    ct state invalid drop
    iif "lo" accept
    icmpv6 type { nd-neighbor-solicit, nd-neighbor-advert, nd-router-advert, packet-too-big, mld-listener-query } accept
    meta l4proto { icmp, ipv6-icmp } limit rate 50/second burst 100 packets accept
    udp sport 67 udp dport 68 accept
    udp sport 547 udp dport 546 accept
    tcp dport ${SSH_PORT} ct state new jump ssh_in
  }

  chain ssh_in {
    update @ssh4 { ip saddr limit rate over 30/minute burst 30 packets } counter drop
    update @ssh6 { ip6 saddr limit rate over 30/minute burst 30 packets } counter drop
NFT
  if [ -z "${SSH_ALLOW_FROM// /}" ]; then
    echo "    accept"
  else
    [ -z "${ssh_src4}" ] || echo "    ip saddr { ${ssh_src4} } accept"
    [ -z "${ssh_src6}" ] || echo "    ip6 saddr { ${ssh_src6} } accept"
  fi
  cat <<NFT
  }

  chain output {
    type filter hook output priority filter; policy accept;
    ct state established,related accept
    meta skuid { ${DEV_UID_MIN}-${DEV_UID_MAX}, ${SUBUID_MIN}-4294967294 } jump dev_egress
    meta skuid 0-4294967294 accept
    # 持ち主の分からない接続。AF_SMC のように、カーネルが中で TCP を使うソケットで、開発者の制限を避けられないようにする
    oif != "lo" meta l4proto { tcp, udp } ct state new counter reject with icmpx admin-prohibited
  }

  # 開発者（rootless Docker のコンテナと subuid を含む）の外向き通信
  chain dev_egress {
NFT
  # 名前解決はプロキシが行う。DNS を使った外への送信を減らすため、手元のリゾルバーへの問い合わせも止める
  if [ "${EGRESS_MODE}" = allowlist ]; then
    echo '    meta l4proto { tcp, udp } th dport 53 limit rate 6/minute burst 10 packets log prefix "claude-vps dns: "'
    echo '    meta l4proto { tcp, udp } th dport 53 counter reject with icmpx admin-prohibited'
  fi
  echo '    oif "lo" accept'
  if [ "${EGRESS_MODE}" = guard ]; then
    cat <<'NFT'
    ip daddr { 0.0.0.0/8, 10.0.0.0/8, 100.64.0.0/10, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16 } counter reject with icmpx admin-prohibited
    ip6 daddr { fc00::/7, fe80::/10 } counter reject with icmpx admin-prohibited
    tcp dport { 22, 80, 443 } accept
    udp dport { 53, 443 } accept
    tcp dport 53 accept
NFT
  fi
  cat <<'NFT'
    limit rate 6/minute burst 10 packets log prefix "claude-vps egress: "
    counter reject with icmpx admin-prohibited
  }
}
NFT
}

# sshd が今受けているポート（手元のアドレスへの転送は除く）
ssh_ports() {
  if systemctl is-active -q ssh.socket; then systemctl show ssh.socket -p Listen --value | grep -oE ':[0-9]+ ' | tr -d ': '
  else ss -Hltnp | awk '/"sshd"/ && $4 !~ /^(127\.|\[::1\])/ {n=split($4, a, ":"); print a[n]}'; fi | sort -u | xargs
}

step_network() {
  log "ファイアウォール（nftables）"
  if systemctl is-active -q ufw.service && grep -q '^Status: active' <<< "$(ufw status 2>/dev/null)"; then
    warn "ufw が有効である。SSH のポート ${SSH_PORT} を ufw でも許可していることを確かめる"
  fi
  # 正しくない規則を置くと次の起動で制限がなくなるため、確かめてから置く
  nft_rules > "${WORK_DIR}/rules.nft"
  if [ "${DRY_RUN}" = 0 ]; then nft -c -f "${WORK_DIR}/rules.nft" || die "nftables の規則が正しくない（今の規則は変えていない）"; fi
  write_file 0644 "${ETC_DIR}/nftables.nft" < "${WORK_DIR}/rules.nft"; mark_if_changed net
  write_file 0644 /etc/systemd/system/claude-vps-net.service <<CONF
[Unit]
Description=claude-vps firewall and proxy address
DefaultDependencies=no
Wants=network-pre.target
Before=network-pre.target shutdown.target
After=local-fs.target systemd-modules-load.service
Conflicts=shutdown.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/sbin/nft -f ${ETC_DIR}/nftables.nft
ExecStart=/usr/sbin/ip address replace ${PROXY_ADDR}/32 dev lo
ExecReload=/usr/sbin/nft -f ${ETC_DIR}/nftables.nft

[Install]
WantedBy=sysinit.target
CONF
  mark_if_changed net; mark_if_changed systemd; apply_pending systemd systemctl daemon-reload
  run systemctl enable -q claude-vps-net.service
  if pending net || ! systemctl is-active -q claude-vps-net.service || ! nft list table inet claude_vps >/dev/null 2>&1; then
    run systemctl restart claude-vps-net.service; applied net
  fi
  # SSH_PORT を変えるときは、sshd が移るまで今のポートも同じ条件で許す。step_ssh の後に消す。
  # この規則はファイルに書かないため、途中で止まったときは、再起動の前に host をやり直す
  local p
  for p in $(ssh_ports || true); do
    [ "${p}" != "${SSH_PORT}" ] || continue
    CHANGED=1; mark_if_changed net
    run nft insert rule inet claude_vps input tcp dport "${p}" ct state new jump ssh_in
  done
  # 規則がないときは、利用者のサービス（linger で起動時に始まるもの）を始めない
  write_file 0644 /etc/systemd/system/user@.service.d/51-claude-vps-net.conf <<'CONF'
[Unit]
After=claude-vps-net.service squid.service
[Service]
ExecStartPre=+/bin/sh -c '/usr/sbin/nft list chain inet claude_vps dev_egress >/dev/null'
CONF
  mark_if_changed systemd; apply_pending systemd systemctl daemon-reload
}

resolved_masked() { [ "$(systemctl is-enabled systemd-resolved.service 2>/dev/null || true)" = masked ]; }

step_dns() {
  # systemd-resolved は、だれの問い合わせも自分の UID で外へ送る（D-Bus と varlink）。
  # 開発者の DNS を止めても抜け道になるため、allowlist では止めて、上流のサーバーを直接書いた resolv.conf を使う。
  local units u servers
  if [ "${EGRESS_MODE}" = allowlist ]; then
    # 自分のホスト名も resolved が答えていたため、/etc/hosts に書く（ないと sudo が警告を出す）
    grep -qwF -- "$(hostname)" /etc/hosts || { cat /etc/hosts; echo "127.0.1.1 $(hostname)"; } | write_file 0644 /etc/hosts
    if resolved_masked && ! systemctl is-active -q systemd-resolved.service; then return 0; fi
    [ -e /usr/lib/systemd/system/systemd-resolved.service ] || return 0
    log "名前解決（systemd-resolved を止める）"
    servers="$(awk '$1 == "nameserver" && $2 !~ /^127\./ && $2 != "::1" {print $2}' /run/systemd/resolve/resolv.conf 2>/dev/null || true)"
    [ -n "${servers}" ] || die "上流の DNS サーバーが分からない（/run/systemd/resolve/resolv.conf）"
    # リンクを、中身を持つファイルに一度に置き換える（途中で止まっても名前を引けるようにする）
    { echo "# claude-vps.sh が書いた。DNS サーバーを変えるときは、/etc/resolv.conf を直して squid を再起動する。"
      while IFS= read -r u; do echo "nameserver ${u}"; done <<< "${servers}"; } | write_file 0644 "${ETC_DIR}/resolv.conf"
    run cp "${ETC_DIR}/resolv.conf" /etc/resolv.conf.claude-vps
    run mv -f /etc/resolv.conf.claude-vps /etc/resolv.conf
    CHANGED=1; mark_if_changed squid
    units="$(systemctl list-unit-files --no-legend 'systemd-resolved*' | awk '{print $1}')"
    for u in ${units}; do run systemctl mask -q --now "${u}"; done
  elif resolved_masked; then
    log "名前解決（systemd-resolved を戻す）"
    units="$(systemctl list-unit-files --no-legend 'systemd-resolved*' | awk '{print $1}')"
    for u in ${units}; do run systemctl unmask -q "${u}"; done
    run systemctl enable -q --now systemd-resolved.service
    run ln -sf ../run/systemd/resolve/stub-resolv.conf /etc/resolv.conf
  fi
}

proxy_env() { # KEY=VALUE を 1 行ずつ
  [ "${EGRESS_MODE}" = allowlist ] || return 0
  printf '%s\n' "HTTPS_PROXY=${PROXY_URL}" "https_proxy=${PROXY_URL}" "HTTP_PROXY=${PROXY_URL}" "http_proxy=${PROXY_URL}" \
    "NO_PROXY=${NO_PROXY_HOSTS}" "no_proxy=${NO_PROXY_HOSTS}" \
    "NODE_USE_ENV_PROXY=1" "CLAUDE_CODE_PROXY_RESOLVES_HOSTS=1"
}

step_proxy_env() {
  local v
  # systemd の利用者のサービス（rootless Docker）に渡す。SSH のセッションには sshd の SetEnv で渡す
  if [ "${EGRESS_MODE}" = allowlist ]; then
    proxy_env | write_file 0644 /etc/environment.d/60-claude-vps-proxy.conf; mark_if_changed user-env
    # SSH（22 番）の外向き通信は止まるため、GitHub は HTTPS で使う
    run git config --system --replace-all "url.https://github.com/.insteadOf" "git@github.com:" '^git@github\.com:$'
    run git config --system --replace-all "url.https://github.com/.insteadOf" "ssh://git@github.com/" '^ssh://git@github\.com/$'
  else
    if [ -e /etc/environment.d/60-claude-vps-proxy.conf ]; then
      run rm -f /etc/environment.d/60-claude-vps-proxy.conf
      CHANGED=1; mark_if_changed user-env
    fi
    for v in '^git@github\.com:$' '^ssh://git@github\.com/$'; do
      if git config --system --get-all "url.https://github.com/.insteadOf" "${v}" >/dev/null 2>&1; then
        run git config --system --unset-all "url.https://github.com/.insteadOf" "${v}"
      fi
    done
  fi
}

# ~/.docker/config.json に足すプロキシの設定（コンテナと docker build の中に渡る）。本人が書いた値は残す。
# squid は HTTPS だけを通すため、httpProxy は置かない（置くと、コンテナ同士の http:// の通信も squid に向かって止まる）
docker_proxy_filter() { # 標準入力: 今の config.json
  jq --arg mode "${EGRESS_MODE}" --arg url "${PROXY_URL}" --arg no "${NO_PROXY_HOSTS}" '
    if $mode == "allowlist" then .proxies.default |= ({noProxy: $no} + . + {httpsProxy: $url})
    elif .proxies.default.httpsProxy? == $url then del(.proxies.default.httpsProxy) | if .proxies.default.noProxy == $no then del(.proxies.default.noProxy) else . end
    else . end'
}

set_docker_proxy() { # <名前>
  local old new tmp
  tmp="$(mktemp)"
  # 本人のプロセスが出力を開いたままでも待たないように、パイプではなくファイルで受ける
  # shellcheck disable=SC2016
  sh_as_user "$1" 'if [ -s "$HOME/.docker/config.json" ]; then head -c 1048576 "$HOME/.docker/config.json"; else echo "{}"; fi' </dev/null > "${tmp}" \
    && old="$(cat "${tmp}")" \
    && new="$(docker_proxy_filter <<< "${old}" 2>/dev/null)" \
    || { warn "$1 の ~/.docker/config.json を読めないため、コンテナのプロキシを設定していない"; rm -f "${tmp}"; return 0; }
  rm -f "${tmp}"
  [ "$(jq -S . <<< "${old}")" != "$(jq -S . <<< "${new}")" ] || return 0
  # shellcheck disable=SC2016
  sh_as_user "$1" 'mkdir -p "$HOME/.docker" && cat > "$HOME/.docker/config.json.claude-vps" && mv -f "$HOME/.docker/config.json.claude-vps" "$HOME/.docker/config.json"' <<< "${new}" \
    || warn "$1 の ~/.docker/config.json に書けないため、コンテナのプロキシを設定していない"
}

# EGRESS_MODE を切り替えたときに、作ってある開発者へ反映する
step_users() {
  local name names
  if [ "${DOCKER_MODE}" = rootless ] && [ "${DRY_RUN}" = 0 ]; then
    mapfile -t names < <(managed_users)
    for name in "${names[@]}"; do
      if [ "$(user_state "${name}" state)" = active ]; then set_docker_proxy "${name}"; fi
    done
  fi
  # 動いている利用者の systemd と rootless Docker は、前の環境変数のまま動き続ける。印は再起動で消える
  if pending user-env && [ -n "$(ls -A "${USERS_DIR}" 2>/dev/null)" ]; then
    warn "プロキシの環境変数を変えた。開発者に知らせてから、VPS を再起動する（再起動するまで、動いている rootless Docker は前の設定のまま）"
  fi
}

step_claude_settings() {
  log "Claude Code の managed settings"
  if [ "${DRY_RUN}" = 1 ] && ! command -v jq >/dev/null; then log "[dry-run] jq がまだないため、内容を表示できない"; return 0; fi
  # 置かないもの: allowManagedHooksOnly と allowManagedPermissionRulesOnly（リポジトリのガードが止まる）、
  # extraKnownMarketplaces と strictKnownMarketplaces（リポジトリごとの版の固定と食い違う）、
  # CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC（Remote Control が使えなくなる）
  # deny と DISABLE_SHIP は、リポジトリの設定が読まれないセッションでも、マージと /ship の push を止めるために置く
  proxy_env | jq -Rn '[inputs | capture("^(?<key>[^=]+)=(?<value>.*)$")] | from_entries' > "${WORK_DIR}/proxy.json"
  jq -n --slurpfile proxy "${WORK_DIR}/proxy.json" --arg org "${CLAUDE_ORG_UUID}" --arg min "${CLAUDE_MIN_VERSION}" --arg sandbox "${SANDBOX_MODE}" \
    --argjson deny '["mcp__*__merge_pull_request", "mcp__*__enable_pr_auto_merge", "mcp__*__update_pull_request_branch"]' '
    {forceLoginMethod: "claudeai", parentSettingsBehavior: "merge",
     env: ({DISABLE_UPDATES: "1", CLAUDE_CODE_PLUGIN_PREFER_HTTPS: "1", CLAUDE_CODE_DISABLE_SHIP: "1"} + $proxy[0])}
    + (if $org != "" then {forceLoginOrgUUID: $org} else {} end)
    + (if $min != "" then {requiredMinimumVersion: $min} else {} end)
    + {permissions: {deny: $deny, disableBypassPermissionsMode: "disable"}}
    + (if $sandbox == "required" then {sandbox: {enabled: true, failIfUnavailable: true, allowUnsandboxedCommands: false}} else {} end)
  ' | write_file 0644 "${MANAGED_SETTINGS}"
}

sshd_conf() {
  local l
  cat <<CONF
# claude-vps.sh が書いた。手で変えない。
# sshd は同じ項目の最初の値を使うため、cloud-init の 50-cloud-init.conf より先に読まれる名前にする。
Port ${SSH_PORT}
PermitRootLogin no
PasswordAuthentication no
KbdInteractiveAuthentication no
PubkeyAuthentication yes
AllowGroups ${ADMIN_GROUP} ${DEV_GROUP}
MaxAuthTries 4
LoginGraceTime 30
X11Forwarding no
AllowAgentForwarding no
AllowTcpForwarding local
GatewayPorts no
CONF
  # CLAUDE_CODE_WARN_* は settings の env では効かず、起動する環境に置く必要がある
  printf 'Match Group %s\n  AuthorizedKeysFile %s/%%u\n  SetEnv' "${DEV_GROUP}" "${KEYS_DIR}"
  { proxy_env; echo CLAUDE_CODE_WARN_DISK_FREE_GIB=10; echo CLAUDE_CODE_WARN_MEMORY_FREE_GIB=1; } \
    | while IFS= read -r l; do printf ' "%s"' "${l}"; done
  printf '\nMatch all\n'
}

# グループのメンバーと ADMIN_USERS を比べるための、並べた一覧（カンマ区切り）
admin_list() { tr -s ' ,' '\n' <<< "$1" | sed '/^$/d' | sort -u | paste -sd, -; }

step_ssh() {
  log "SSH"
  local conf=/etc/ssh/sshd_config.d/10-claude-vps.conf
  getent group "${ADMIN_GROUP}" >/dev/null || run groupadd --system "${ADMIN_GROUP}"
  # 足すだけでなく置き換える。ADMIN_USERS から外した管理者は、SSH で入れなくなる
  if [ "$(admin_list "$(getent group "${ADMIN_GROUP}" | cut -d: -f4)")" != "$(admin_list "${ADMIN_USERS}")" ]; then
    run gpasswd -M "$(admin_list "${ADMIN_USERS}")" "${ADMIN_GROUP}"
  fi
  [ "${DRY_RUN}" = 1 ] || install -d -m 0755 /run/sshd
  [ ! -f "${conf}" ] || cp -a "${conf}" "${WORK_DIR}/sshd.conf"
  sshd_conf | write_file 0644 "${conf}"
  mark_if_changed ssh
  if pending ssh && [ "${DRY_RUN}" = 0 ]; then
    if ! sshd -t; then
      if [ -f "${WORK_DIR}/sshd.conf" ]; then cp -a "${WORK_DIR}/sshd.conf" "${conf}"; else rm -f "${conf}"; fi
      die "sshd の設定が正しくないため、元に戻した。直して host をやり直すまで、再起動しない"
    fi
    systemctl daemon-reload
    # 今の接続は切れない。前の実行がここで止まっていても、必ず新しいポートに移る
    if systemctl is-enabled -q ssh.socket 2>/dev/null; then systemctl restart ssh.socket; fi
    systemctl try-reload-or-restart ssh.service
    applied ssh
    log "今の接続を切らずに、別の端末から SSH で入れることを確かめる"
  fi
  if pending net; then run systemctl restart claude-vps-net.service; applied net; fi
}

cmd_host() {
  local config=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --config) config="${2:?--config にファイルが要る}"; shift 2 ;;
      --dry-run) DRY_RUN=1; shift ;;
      *) die "知らない引数: $1" ;;
    esac
  done
  require_root
  if [ -n "${config}" ]; then load_config "${config}"; elif [ -f "${CONFIG_FILE}" ]; then load_config "${CONFIG_FILE}"; fi
  validate_config
  preflight
  WORK_DIR="$(mktemp -d)"
  trap 'rm -rf "${WORK_DIR}"' EXIT
  getent group "${DEV_GROUP}" >/dev/null || run groupadd --system "${DEV_GROUP}"
  run install -d -m 0755 "${ETC_DIR}"
  run install -d -m 0755 "${USERS_DIR}"
  run install -d -m 0755 "${KEYS_DIR}"
  local k
  for k in ${CONFIG_KEYS}; do printf '%s="%s"\n' "${k}" "${!k}"; done | write_file 0644 "${CONFIG_FILE}"
  if [ "${DRY_RUN}" = 1 ]; then log "[dry-run] このスクリプトを ${SELF_INSTALL} に置く"; else write_file 0755 "${SELF_INSTALL}" < "${BASH_SOURCE[0]}"; fi
  step_packages
  step_updates
  step_system
  step_quota
  step_cgroup
  step_apparmor
  step_network
  # 許すポートと sshd のポートがずれる時間を短くするため、ファイアウォールのすぐ後に行う
  step_ssh
  step_dns
  step_proxy
  step_proxy_env
  step_claude_settings
  step_users
  log "host の設定が終わった。続けて「claude-vps check」を実行する"
}

# ---- user-* ----
# 記録のある開発者の名前を 1 行に 1 つずつ出す。呼び出し側は、改行だけで分けるように mapfile で読む
managed_users() {
  local f
  for f in "${USERS_DIR}"/*; do
    if [ -f "${f}" ]; then basename "${f}"; fi
  done
}

user_state() { # <名前> <キー>
  awk -F= -v k="$2" '$1==k {print $2; exit}' "${USERS_DIR}/$1" 2>/dev/null
}

check_user_name() {
  [[ "$1" =~ ^[a-z][a-z0-9-]{1,30}$ ]] || die "利用者の名前は小文字の英字で始まる英数字とハイフン（2〜31 文字）: $1"
}

require_managed_user() {
  check_user_name "$1"
  [ -f "${USERS_DIR}/$1" ] || die "claude-vps で作った利用者ではない: $1"
}

# 有効な割り当ての合計（$1 の利用者を除く）。出力: メモリ(MB) ディスク(GB)
allocated() {
  local mem=0 disk=0 name names spec
  mapfile -t names < <(managed_users)
  for name in "${names[@]}"; do
    [ "${name}" != "$1" ] && [ "$(user_state "${name}" state)" = active ] || continue
    read -r -a spec <<< "$(size_spec "$(user_state "${name}" size)")"
    mem=$((mem + spec[1])); disk=$((disk + spec[2]))
  done
  echo "${mem} ${disk}"
}

# メモリとディスクは超えて割り当てない
require_capacity() { # <名前> <大きさ>
  local spec used mem disk
  read -r -a spec <<< "$(size_spec "$2")"
  read -r -a used <<< "$(allocated "$1")"
  mem=$(( $(node_memory_mb) - RESERVED_MEMORY_MB - used[0] ))
  disk=$(( $(node_disk_gb) - RESERVED_DISK_GB - used[1] ))
  # MemTotal はカーネルの分だけ契約のメモリより少ないため、5% までの不足は許す
  [ $(( mem + $(node_memory_mb) / 20 )) -ge "${spec[1]}" ] || die "メモリの空きが足りない（空き ${mem} MB、必要 ${spec[1]} MB）"
  [ $(( disk + $(node_disk_gb) / 20 )) -ge "${spec[2]}" ] || die "ディスクの空きが足りない（空き ${disk} GB、必要 ${spec[2]} GB）"
}

apply_limits() { # <名前> <大きさ>
  local uid spec
  uid="$(id -u "$1")"
  read -r -a spec <<< "$(size_spec "$2")"
  [ "$2" != S ] || warn "大きさ S（2 GB）は Claude Code の最低の要件（4 GB）より小さい。Claude Code を動かすなら M 以上にする"
  write_file 0644 "/etc/systemd/system/user-${uid}.slice.d/60-claude-vps-size.conf" <<CONF
# $1: 大きさ $2（claude-vps.sh が書いた。手で変えない）
[Slice]
CPUQuota=$((spec[0] * 100))%
MemoryHigh=$((spec[1] * 9 / 10))M
MemoryMax=${spec[1]}M
MemorySwapMax=$((spec[1] / 4))M
TasksMax=${spec[3]}
CONF
  mark_if_changed systemd; apply_pending systemd systemctl daemon-reload
  if quota_on; then
    # ファイルの数も限る（1 GB あたり 50,000 個。ext4 の既定の割合より少し少ない）
    run setquota -u "$1" $((spec[2] * 1024 * 1024 * 95 / 100)) $((spec[2] * 1024 * 1024)) $((spec[2] * 47500)) $((spec[2] * 50000)) /
  else
    warn "クォータが無効のため、$1 のディスクの上限を掛けていない"
  fi
}

save_user() { # <名前> <大きさ> <状態>
  printf 'size=%s\nstate=%s\n' "$2" "$3" | write_file 0644 "${USERS_DIR}/$1"
}

# 利用者の systemd に届く環境でコマンドを実行する
# 本人が FIFO などを置いて root の処理を止められないように、as_user と sh_as_user は時間で打ち切る
as_user() {
  local name="$1" uid; shift
  uid="$(id -u "${name}")"
  timeout -k 5 120 setsid --wait runuser -u "${name}" -- env -C "$(user_home "${name}")" HOME="$(user_home "${name}")" \
    XDG_RUNTIME_DIR="/run/user/${uid}" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/${uid}/bus" PATH=/usr/bin:/usr/sbin:/bin:/sbin "$@"
}

setup_rootless_docker() {
  local name="$1" uid tries=60
  uid="$(id -u "${name}")"
  if [ "${DRY_RUN}" = 1 ]; then log "[dry-run] rootless Docker を ${name} に入れる"; return 0; fi
  while [ ! -S "/run/user/${uid}/bus" ] && [ "${tries}" -gt 0 ]; do sleep 1; tries=$((tries - 1)); done
  [ -S "/run/user/${uid}/bus" ] || { warn "${name} の systemd が起動しないため、rootless Docker を入れていない"; return 0; }
  as_user "${name}" dockerd-rootless-setuptool.sh install >/dev/null 2>&1 \
    || { warn "${name} の rootless Docker を入れられなかった。本人が dockerd-rootless-setuptool.sh install を実行して原因を見る"; return 0; }
  as_user "${name}" docker context use rootless >/dev/null 2>&1 || true
  set_docker_proxy "${name}"
}

# 標準入力の公開鍵の数（読めなければ 0）
count_keys() { { ssh-keygen -l -f /dev/stdin 2>/dev/null || true; } | wc -l; }

# 本人の権限で sh のスクリプトを実行する。ホームの中は本人がリンクに置き換えられるため、root では書かない
sh_as_user() { # <名前> <スクリプト>
  timeout -k 5 30 setsid --wait runuser -u "$1" -- env HOME="$(user_home "$1")" sh -c "umask 077; $2"
}

load_installed_config() {
  [ -f "${CONFIG_FILE}" ] || die "先に host を実行する"
  load_config "${CONFIG_FILE}"
  validate_config
}

cmd_user_add() {
  local name="" size="" keyfile="" uid home n limits key
  while [ $# -gt 0 ]; do
    case "$1" in
      --size) size="${2:?--size に値が要る}"; shift 2 ;;
      --ssh-key-file) keyfile="${2:?--ssh-key-file に値が要る}"; shift 2 ;;
      --dry-run) DRY_RUN=1; shift ;;
      -*) die "知らない引数: $1" ;;
      *) [ -z "${name}" ] || die "利用者の名前は 1 つだけ"; name="$1"; shift ;;
    esac
  done
  require_root; load_installed_config
  check_user_name "${name}"
  # 大きさを書かなければ、作った開発者では今の大きさ、新しい開発者では M
  [ -n "${size}" ] || size="$(user_state "${name}" size || true)"
  size="${size:-M}"; size_spec "${size}" >/dev/null
  [ -n "${keyfile}" ] && [ -f "${keyfile}" ] || die "--ssh-key-file に公開鍵のファイルを渡す"
  # 確かめた後に入れ替えられないように、中身を 1 回だけ読む
  key="$(cat "${keyfile}")"
  if [[ "${key}" == *'PRIVATE KEY'* ]]; then die "秘密鍵のファイルである。公開鍵（.pub）を渡す"; fi
  n="$(count_keys <<< "${key}")"
  [ "${n}" -ge 1 ] || die "公開鍵を読めない: ${keyfile}"
  [ "${n}" = "$(grep -cvE '^[[:space:]]*(#|$)' <<< "${key}")" ] || die "公開鍵ではない行がある: ${keyfile}"
  if id "${name}" >/dev/null 2>&1 && [ ! -f "${USERS_DIR}/${name}" ]; then die "同じ名前の利用者が既にいる: ${name}"; fi
  [ "$(user_state "${name}" state)" != disabled ] || die "${name} は停止している。user-enable を使う"
  require_capacity "${name}" "${size}"
  if ! id "${name}" >/dev/null 2>&1; then
    uid="$(getent passwd | awk -F: -v min="${DEV_UID_MIN}" -v max="$((DEV_UID_MAX - 1))" 'BEGIN{n=min} $3>=min && $3<=max && $3>=n {n=$3+1} END{print n}')"
    [ "${uid}" -lt "${DEV_UID_MAX}" ] || die "割り当てる UID がない"
    # 先に記録を書く。useradd の後で止まっても、次の実行が続きから進む
    save_user "${name}" "${size}" creating
    run useradd --create-home --shell /bin/bash --uid "${uid}" --user-group --groups "${DEV_GROUP}" "${name}"
  fi
  if [ "${DRY_RUN}" = 1 ]; then log "[dry-run] ${name} の鍵、上限、linger、Docker を設定する"; return 0; fi
  home="$(user_home "${name}")"
  chmod 0700 "${home}"
  write_file 0644 "${KEYS_DIR}/${name}" <<< "${key}"
  save_user "${name}" "${size}" active
  apply_limits "${name}" "${size}"
  # 大きさに合わせた Claude Code の初期値。本人のファイルなので、ないときだけ置く
  read -r -a limits <<< "$(claude_limits "${size}")"
  # shellcheck disable=SC2016
  jq -n --arg mem "${limits[0]}" --arg n "${limits[1]}" \
    '{env: {CLAUDE_CODE_TOOL_MEMORY_LIMIT: $mem, CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS: $n}}' \
    | sh_as_user "${name}" 'mkdir -p "$HOME/.claude"; [ -e "$HOME/.claude/settings.json" ] || cat > "$HOME/.claude/settings.json"; cat > /dev/null'
  # ログアウトの後も tmux と rootless Docker を動かし続ける
  loginctl enable-linger "${name}"
  [ "${DOCKER_MODE}" != rootless ] || setup_rootless_docker "${name}"
  log "作った: ${name}（大きさ ${size}、UID $(id -u "${name}")）"
}

cmd_user_resize() {
  local name="${1:-}" size="${2:-}" limits
  [ $# = 2 ] || die "使い方: user-resize <名前> <大きさ>"
  require_root; load_installed_config; require_managed_user "${name}"; size_spec "${size}" >/dev/null
  [ "$(user_state "${name}" state)" = active ] || die "${name} は停止している"
  require_capacity "${name}" "${size}"
  save_user "${name}" "${size}" active
  apply_limits "${name}" "${size}"
  read -r -a limits <<< "$(claude_limits "${size}")"
  log "変えた: ${name}（大きさ ${size}）。本人の ~/.claude/settings.json は変えていないため、CLAUDE_CODE_TOOL_MEMORY_LIMIT を ${limits[0]}、CLAUDE_CODE_MAX_CONCURRENT_SUBAGENTS を ${limits[1]} にするよう本人に伝える"
}

cmd_user_disable() {
  local name="${1:-}"
  [ $# = 1 ] || die "使い方: user-disable <名前>"
  require_root; load_installed_config; require_managed_user "${name}"
  usermod --expiredate 1 "${name}"
  loginctl disable-linger "${name}"
  loginctl terminate-user "${name}" 2>/dev/null || true
  systemctl stop "user-$(id -u "${name}").slice" 2>/dev/null || true
  pkill -KILL -U "$(id -u "${name}")" || true
  save_user "${name}" "$(user_state "${name}" size)" disabled
  log "停止した: ${name}。ホームディレクトリは残る（消すのは、本人の確認の後に人が行う）"
}

cmd_user_enable() {
  local name="${1:-}" size
  [ $# = 1 ] || die "使い方: user-enable <名前>"
  require_root; load_installed_config; require_managed_user "${name}"
  size="$(user_state "${name}" size)"
  require_capacity "${name}" "${size}"
  usermod --expiredate '' "${name}"
  loginctl enable-linger "${name}"
  save_user "${name}" "${size}" active
  apply_limits "${name}" "${size}"
  # 停止している間に EGRESS_MODE が変わっていることがある
  [ "${DOCKER_MODE}" != rootless ] || set_docker_proxy "${name}"
  log "再開した: ${name}"
}

cmd_user_list() {
  require_root; load_installed_config
  local name names uid memory used
  printf '%-20s %-5s %-9s %-7s %-12s %s\n' NAME SIZE STATE UID MEMORY HOME_USED
  mapfile -t names < <(managed_users)
  for name in "${names[@]}"; do
    uid="$(id -u "${name}" 2>/dev/null || echo -)"
    memory="$(systemctl show "user-${uid}.slice" -p MemoryCurrent --value 2>/dev/null || true)"
    if is_uint "${memory%??????}"; then memory="$((memory / 1048576))MB"; else memory="-"; fi
    printf '%-20s %-5s %-9s %-7s %-12s %s\n' "${name}" "$(user_state "${name}" size)" "$(user_state "${name}" state)" "${uid}" "${memory}" \
      "$(du -sh --one-file-system "$(user_home "${name}")" 2>/dev/null | cut -f1)"
  done
  read -r -a used <<< "$(allocated "")"
  printf '割り当ての空き: メモリ %s MB、ディスク %s GB\n' \
    "$(( $(node_memory_mb) - RESERVED_MEMORY_MB - used[0] ))" "$(( $(node_disk_gb) - RESERVED_DISK_GB - used[1] ))"
}

# ---- repo-setup（開発者が自分のクローンで実行する） ----
# .claude/settings.json が宣言するプラグインを、宣言された版でクローンごとに入れる。
# 対話のセッションは、宣言しただけのプラグインを読み込まない（Claude Code 2.1.349 から）。
repo_plan() { # <settings.json>: 「marketplace<TAB>名前<TAB>repo[#ref]」と「plugin<TAB>id」を出す
  jq -r '
    (.extraKnownMarketplaces // {} | to_entries[] | select(.value.source.source == "github")
      | ["marketplace", .key, .value.source.repo + (if .value.source.ref then "#" + .value.source.ref else "" end)]),
    (.enabledPlugins // {} | to_entries[] | select(.value == true) | ["plugin", .key]) | @tsv' "$1"
}

cmd_repo_setup() {
  local dir="" yes=0 settings plan kind a b
  while [ $# -gt 0 ]; do
    case "$1" in
      --yes) yes=1; shift ;;
      -*) die "知らない引数: $1" ;;
      *) [ -z "${dir}" ] || die "使い方: repo-setup [<クローンのディレクトリ>] [--yes]"; dir="$1"; shift ;;
    esac
  done
  dir="${dir:-.}"
  [ "$(id -u)" != 0 ] || die "root では実行しない。クローンを使う本人が実行する"
  dir="$(git -C "${dir}" rev-parse --show-toplevel 2>/dev/null)" || die "git のクローンではない"
  settings="${dir}/.claude/settings.json"
  [ -f "${settings}" ] || { log "${settings} がないため、入れるプラグインはない"; return 0; }
  plan="$(repo_plan "${settings}")" || die "読めない: ${settings}"
  [ -n "${plan}" ] || { log "宣言されたプラグインはない"; return 0; }
  cd "${dir}"
  # 画面に出す前に、すべての形を確かめる（端末の制御文字で一覧をごまかせないようにする）
  while IFS=$'\t' read -r kind a b; do
    case "${kind}" in
      marketplace)
        [[ "${a}" =~ ^[A-Za-z0-9._-]+$ && "${b}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9._-]+(#[A-Za-z0-9._/-]+)?$ ]] || die "マーケットプレイスの形が正しくない" ;;
      plugin)
        [[ "${a}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*@[A-Za-z0-9._-]+$ ]] || die "プラグインの形が正しくない" ;;
    esac
  done <<< "${plan}"
  # プラグインはフックを持ち、本人の権限で動く。入れる前に、入れるものを見せて確かめる
  log "${settings} が宣言する、次のマーケットプレイスとプラグインを入れる"
  printf '%s\n' "${plan}"
  if [ "${yes}" = 0 ]; then
    [ -t 0 ] || die "端末がない。内容を確かめたうえで --yes を付ける"
    read -r -p "このリポジトリを信頼し、入れてよいか [y/N] " a
    [[ "${a}" =~ ^[Yy]$ ]] || die "入れていない"
  fi
  while IFS=$'\t' read -r kind a b; do
    case "${kind}" in
      marketplace)
        log "マーケットプレイス ${a}: ${b}"
        # --scope project を付ける。付けないと利用者の設定に登録が残り、別の版を使うクローンで登録が失敗する
        claude plugin marketplace add "${b}" --scope project </dev/null ;;
      plugin)
        log "プラグイン ${a}"
        claude plugin install "${a}" --scope project </dev/null
        # 既に入っているプラグインは install では変わらないため、宣言された版にそろえる
        claude plugin update "${a}" --scope project </dev/null ;;
    esac
  done <<< "${plan}"
  b="$(claude plugin list --json </dev/null)"
  while IFS=$'\t' read -r kind a _; do
    [ "${kind}" = plugin ] || continue
    jq -e --arg id "${a}" --arg dir "${dir}" 'any(.[]; .id == $id and .enabled and .projectPath == $dir)' <<< "${b}" >/dev/null || die "入っていない: ${a}"
  done <<< "${plan}"
  [ -z "$(git status --porcelain -- .claude/settings.json)" ] || warn ".claude/settings.json に差分がある。git diff で確かめる"
  log "終わった。初回は claude を起動して、このフォルダを信頼する"
}

# ---- check ----
NG=0
ok()  { printf 'OK    %s\n' "$*"; }
ng()  { printf 'NG    %s\n' "$*"; NG=$((NG + 1)); }
wn()  { printf 'WARN  %s\n' "$*"; }
expect() { # <説明> <期待する値> <実際の値>
  if [ "$2" = "$3" ]; then ok "$1"; else ng "$1（期待: $2、実際: ${3:-なし}）"; fi
}

# 開発者の UID で HTTPS を試し、curl の終了コードと HTTP の状態を返す
probe() { # <proxy|direct> <URL>
  local ip args=(--silent --output /dev/null --max-time 20 --write-out '%{http_code}/%{http_connect}')
  if [ "$1" = proxy ]; then args+=(--proxy "${PROXY_URL}"); else
    # 名前解決の失敗と区別するため、root が調べたアドレスへ直接つなぐ
    ip="$(getent ahostsv4 "$(cut -d/ -f3 <<< "$2")" | awk 'NR==1 {print $1}')"
    args+=(--noproxy '*' --resolve "$(cut -d/ -f3 <<< "$2"):443:${ip}")
  fi
  "${AS_PROBE[@]}" env -i PATH=/usr/bin:/bin curl "${args[@]}" "$2" 2>/dev/null || true
}

# 開発者の UID で、AF_SMC（43）のソケットから直接つなぐ。結果を connected、rejected、unavailable、error で出す
smc_probe() {
  local ip
  ip="$(getent ahostsv4 api.anthropic.com | awk 'NR==1 {print $1}')"
  # Python の socket.connect は AF_SMC のアドレスを扱えないため、libc を直接呼ぶ
  timeout 20 "${AS_PROBE[@]}" python3 -I -c '
import ctypes, errno, socket, struct, sys
addr = struct.pack("=H", socket.AF_INET) + struct.pack("!H4s8x", 443, socket.inet_aton(sys.argv[1]))
libc = ctypes.CDLL(None, use_errno=True)
fd = libc.socket(43, socket.SOCK_STREAM, 0)
if fd < 0:
    print("unavailable")
elif libc.connect(fd, addr, len(addr)) == 0:
    print("connected")
else:
    print("rejected" if ctypes.get_errno() == errno.EHOSTUNREACH else "error")' "${ip}" 2>/dev/null || echo error
}

check_host() {
  local conf r
  echo "== ホスト"
  install -d -m 0755 /run/sshd
  conf="$(sshd -T -C user=nobody,host=x,addr=192.0.2.1 2>/dev/null)"
  expect "SSH: パスワード認証が無効" "no" "$(awk '$1=="passwordauthentication"{print $2}' <<< "${conf}")"
  expect "SSH: root のログインが無効" "no" "$(awk '$1=="permitrootlogin"{print $2}' <<< "${conf}")"
  expect "SSH: 入れるのは管理者と開発者のグループだけ" "${ADMIN_GROUP} ${DEV_GROUP}" "$(awk '$1=="allowgroups"{print $2}' <<< "${conf}" | xargs)"
  expect "SSH: 管理者のグループが ADMIN_USERS と同じ" "$(admin_list "${ADMIN_USERS}")" "$(admin_list "$(getent group "${ADMIN_GROUP}" | cut -d: -f4)")"
  expect "ファイアウォールの単位が有効" "enabled/active" "$(systemctl is-enabled claude-vps-net.service 2>/dev/null)/$(systemctl is-active claude-vps-net.service 2>/dev/null)"
  if grep -q 'policy drop' <<< "$(nft list chain inet claude_vps input 2>/dev/null)"; then ok "内向きの通信は既定で拒否"; else ng "内向きの通信の既定が拒否ではない"; fi
  if grep -qE "skuid \{ *${DEV_UID_MIN}-" <<< "$(nft list chain inet claude_vps output 2>/dev/null)"; then ok "開発者の外向きの規則がある"; else ng "開発者の外向きの規則がない"; fi
  if [ "${DOCKER_MODE}" = rootless ]; then
    expect "root で動く Docker が止まっている" "inactive" "$(systemctl is-active docker.service 2>/dev/null)"
  fi
  if quota_on; then ok "ディスクのクォータが有効"; else ng "ディスクのクォータが無効（開発者のディスクの上限が掛からない）"; fi
  if command -v claude >/dev/null; then ok "claude: $(claude --version 2>/dev/null)"; else ng "claude がない"; fi
  if jq -e . "${MANAGED_SETTINGS}" >/dev/null 2>&1; then
    expect "managed settings: bypassPermissions を禁じる設定" "disable" "$(jq -r '.permissions.disableBypassPermissionsMode' "${MANAGED_SETTINGS}")"
  else ng "managed settings を読めない"; fi
  if "${AS_PROBE[@]}" bwrap --ro-bind / / --unshare-net true 2>/dev/null; then
    ok "bubblewrap が一般の利用者で動く（Bash のサンドボックスを使える）"
  else ng "bubblewrap が一般の利用者で動かない"; fi
  if [ "$(sysctl -n vm.overcommit_memory)" = 2 ]; then ng "vm.overcommit_memory が 2（claude が起動できないことがある）"; else ok "vm.overcommit_memory が 2 ではない"; fi
  if [ -n "${CLAUDE_MIN_VERSION}" ] && command -v claude >/dev/null; then
    r="$(claude --version 2>/dev/null | awk '{print $1}')"
    if [ "$(printf '%s\n' "${CLAUDE_MIN_VERSION}" "${r}" | sort -V | head -1)" = "${CLAUDE_MIN_VERSION}" ]; then ok "claude の版が最低の版（${CLAUDE_MIN_VERSION}）以上"; else ng "claude の版 ${r} が最低の版（${CLAUDE_MIN_VERSION}）より古い"; fi
  fi
  if [ -e /run/reboot-required ]; then wn "再起動が要る更新がある（/run/reboot-required）"; fi
}

check_egress() {
  local r
  echo "== 外向きの通信（開発者の UID で試す）"
  if [ "${EGRESS_MODE}" = allowlist ]; then
    r="$(probe proxy https://api.anthropic.com/)"
    if [[ "${r}" == */200 ]]; then ok "許可したホスト（api.anthropic.com）にプロキシで届く"; else ng "許可したホスト（api.anthropic.com）に届かない（${r}）"; fi
    expect "許可していないホスト（example.com）をプロキシが拒む" "000/403" "$(probe proxy https://example.com/)"
    expect "プロキシを通らない通信が届かない" "000/000" "$(probe direct https://api.anthropic.com/)"
    if "${AS_PROBE[@]}" timeout 20 getent ahosts example.com >/dev/null 2>&1; then
      ng "開発者が外の名前を引ける（DNS で外へ送れる）"
    else ok "開発者が外の名前を引けない"; fi
    case "$(smc_probe)" in
      rejected|unavailable) ok "開発者が AF_SMC のソケットで外へつなげない" ;;
      connected) ng "開発者が AF_SMC のソケットで外へつなげる（外向きの制限を避けられる）" ;;
      *) ng "AF_SMC のソケットの制限を確かめられない" ;;
    esac
    expect "systemd-resolved が止まっている" "masked/inactive" "$(systemctl is-enabled systemd-resolved.service 2>/dev/null)/$(systemctl is-active systemd-resolved.service 2>/dev/null)"
  else
    r="$(probe direct https://api.anthropic.com/)"
    if [[ "${r}" != 000/* ]]; then ok "api.anthropic.com に届く"; else ng "api.anthropic.com に届かない"; fi
    wn "EGRESS_MODE=guard: 外向きの宛先をホスト名で限っていない"
  fi
}

check_users() {
  local name names uid spec home u r
  echo "== 開発者"
  mapfile -t names < <(managed_users)
  for name in "${names[@]}"; do
    if [ "$(user_state "${name}" state)" != active ]; then wn "${name}: 有効ではない（$(user_state "${name}" state)）"; continue; fi
    if ! id "${name}" >/dev/null 2>&1; then ng "${name}: OS の利用者がいない"; continue; fi
    uid="$(id -u "${name}")"; home="$(user_home "${name}")"
    read -r -a spec <<< "$(size_spec "$(user_state "${name}" size)")"
    u="$(id -nG "${name}" | tr ' ' '\n' | grep -xE 'sudo|admin|docker|lxd|adm|root|disk' | xargs || true)"
    expect "${name}: 管理の権限を持つグループにいない" "" "${u}"
    if grep -q 'may run' <<< "$(sudo -n -l -U "${name}" 2>/dev/null)"; then ng "${name}: sudo の規則がある"; else ok "${name}: sudo の規則がない"; fi
    expect "${name}: 公開鍵のファイル（root だけが書ける）" "root 644" "$(stat -c '%U %a' "${KEYS_DIR}/${name}" 2>/dev/null)"
    r="$(sshd -T -C "user=${name},host=x,addr=192.0.2.1" 2>/dev/null)"
    expect "${name}: SSH が使う公開鍵の置き場" "${KEYS_DIR}/%u" "$(awk '$1=="authorizedkeysfile"{$1=""; print substr($0, 2)}' <<< "${r}")"
    expect "${name}: ホームディレクトリの権限" "700" "$(stat -c %a "${home}")"
    expect "${name}: メモリの上限" "$((spec[1] * 1048576))" "$(systemctl show "user-${uid}.slice" -p MemoryMax --value)"
    expect "${name}: CPU の上限（1 秒あたり）" "${spec[0]}s" "$(systemctl show "user-${uid}.slice" -p CPUQuotaPerSecUSec --value)"
    if quota_on; then
      expect "${name}: ディスクの上限（KB）" "$((spec[2] * 1024 * 1024))" "$(quota -u -p -v --show-mntpoint --hide-device "${name}" 2>/dev/null | awk '$1=="/"{print $4}')"
    fi
  done
}

cmd_check() {
  require_root; load_installed_config
  # 状態を調べるコマンドの失敗は、止まらずに結果の行で表す
  trap - ERR; set +e
  check_host
  check_egress
  check_users
  echo
  if [ "${NG}" -gt 0 ]; then echo "結果: NG ${NG} 件"; return 1; fi
  echo "結果: OK"
}

usage() {
  cat <<USAGE
claude-vps.sh ${VERSION}: 開発 VPS（Ubuntu 24.04 / 26.04）の共通セットアップ

  host [--config <ファイル>] [--dry-run]     ホストを設定する。2 回目からは ${CONFIG_FILE} を使う
  user-add <名前> --ssh-key-file <公開鍵> [--size S|M|L|XL] [--dry-run]
                                             開発者を作る（既に作った開発者では鍵を置き換え、--size があれば大きさも変える）
  user-resize <名前> <大きさ>                大きさを変える
  user-disable <名前>                        ログインを止めて割り当てを空ける（データは残す）
  user-enable <名前>                         止めた開発者を再開する
  user-list                                  開発者と空きの一覧
  repo-setup [<ディレクトリ>] [--yes]        クローンが宣言するプラグインを入れる（開発者が sudo なしで実行する）
  check                                      状態を検査する（NG があれば終了コード 1）
USAGE
}

main() {
  local cmd="${1:-help}"
  [ $# -eq 0 ] || shift
  case "${cmd}" in
    host) cmd_host "$@" ;;
    user-add) cmd_user_add "$@" ;;
    user-resize) cmd_user_resize "$@" ;;
    user-disable) cmd_user_disable "$@" ;;
    user-enable) cmd_user_enable "$@" ;;
    user-list) cmd_user_list "$@" ;;
    repo-setup) cmd_repo_setup "$@" ;;
    check) cmd_check "$@" ;;
    help|-h|--help) usage ;;
    *) usage >&2; die "知らないコマンド: ${cmd}" ;;
  esac
}

# テストから関数だけを読み込めるように、直接実行したときだけ main を呼ぶ
if [ "${BASH_SOURCE[0]}" = "$0" ]; then main "$@"; fi
