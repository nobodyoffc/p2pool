#!/usr/bin/env bash
# Reset the payout address, node IP, share difficulty, and optionally RPC
# credentials after this machine changes place or owner. Block data is kept.
# Press Enter at each prompt to keep the current value.
# RPC credentials change only when requested, because other programs may use them.
# A running node is restarted only when RPC credentials change.
# A running p2pool is recreated when the payout address or node IP changes,
# because those values are part of the container command.
set -euo pipefail

P2POOL_IMAGE="${P2POOL_IMAGE:-freecash/p2pool:0.1.snapshot}"

if [[ "$(uname -s)" != "Linux" ]]; then
  echo "This script must be run on Ubuntu."
  exit 1
fi
if [[ ! -r /etc/os-release ]] || ! grep -q '^ID=ubuntu$' /etc/os-release; then
  echo "This script has only been tested on Ubuntu."
  exit 1
fi

if [[ "${EUID}" -eq 0 && -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
  RUN_USER="${SUDO_USER}"
  RUN_HOME="$(getent passwd "${SUDO_USER}" | cut -d: -f6)"
else
  RUN_USER="${USER}"
  RUN_HOME="${HOME}"
fi

ROOT="${FC_STACK_ROOT:-${RUN_HOME}/freecash-stack}"
DATA_DIR="${FC_DATA_DIR:-${RUN_HOME}/fc_data}"
P2POOL_DIR="${ROOT}/p2pool"

if [[ "${RUN_USER}" == "root" ]]; then
  echo "Run this script as a normal user with sudo, not as root."
  exit 1
fi

sudo -v

log() { printf '\n== %s\n' "$*"; }

rand_hex() {
  local nbytes="$1"
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex "${nbytes}"
  else
    python3 -c "import secrets; print(secrets.token_hex(${nbytes}))"
  fi
}

detect_ip() {
  ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i = 1; i <= NF; i++) if ($i == "src") { print $(i + 1); exit }}'
}

container_running() {
  sudo docker ps --format '{{.Names}}' | grep -qx "$1"
}

container_exists() {
  sudo docker ps -a --format '{{.Names}}' | grep -qx "$1"
}

write_private() {
  local path="$1"
  local src="$2"
  local dir
  dir="$(dirname "${path}")"
  mkdir -p "${dir}" 2>/dev/null || sudo mkdir -p "${dir}"
  if [[ -w "${dir}" ]]; then
    cat "${src}" > "${path}"
    chmod 600 "${path}"
  else
    sudo tee "${path}" < "${src}" >/dev/null
    sudo chmod 600 "${path}"
  fi
}

load_current() {
  CURRENT_ADDRESS=""
  CURRENT_IP=""
  CURRENT_SANE=""
  CURRENT_RPCUSER=""
  local script="${P2POOL_DIR}/run_docker.sh"
  local pool_conf="${P2POOL_DIR}/fc.conf"
  local node_conf="${DATA_DIR}/freecash.conf"
  if container_exists freecash_p2pool; then
    local parsed
    parsed="$(sudo docker inspect freecash_p2pool --format '{{json .Config.Cmd}}' | python3 -c '
import json, sys
cmd = json.load(sys.stdin)
def after(flag):
    if flag in cmd:
        i = cmd.index(flag)
        if i + 1 < len(cmd):
            return cmd[i + 1]
    return ""
print(after("-a"))
print(after("--bitcoind-address"))
')"
    CURRENT_ADDRESS="$(printf '%s\n' "${parsed}" | sed -n '1p')"
    CURRENT_IP="$(printf '%s\n' "${parsed}" | sed -n '2p')"
  fi
  if [[ -z "${CURRENT_ADDRESS}" && -f "${script}" ]]; then
    CURRENT_ADDRESS="$(sed -n 's/^payout_address=//p' "${script}" | head -n 1)"
  fi
  if [[ -z "${CURRENT_IP}" && -f "${script}" ]]; then
    CURRENT_IP="$(sed -n 's/^fc_node_ip=//p' "${script}" | head -n 1)"
  fi
  if [[ -f "${pool_conf}" ]]; then
    CURRENT_SANE="$(sed -n 's/^sanetargetdiff=//p' "${pool_conf}" | head -n 1)"
    CURRENT_RPCUSER="$(sed -n 's/^rpcuser=//p' "${pool_conf}" | head -n 1)"
  fi
  if [[ -z "${CURRENT_RPCUSER}" && -f "${node_conf}" ]]; then
    CURRENT_RPCUSER="$(sudo sed -n 's/^rpcuser=//p' "${node_conf}" | head -n 1)"
  fi
}

prompt_owner() {
  local detected entered
  detected="$(detect_ip)"
  detected="${detected:-127.0.0.1}"

  if [[ -z "${FCH_ADDRESS:-}" && ! -t 0 ]]; then
    FCH_ADDRESS="${CURRENT_ADDRESS}"
  fi
  if [[ -z "${FC_NODE_IP:-}" && ! -t 0 ]]; then
    FC_NODE_IP="${CURRENT_IP}"
  fi
  if [[ ! -t 0 && ( -z "${FCH_ADDRESS}" || -z "${FC_NODE_IP}" ) ]]; then
    echo "Non-interactive run requires FCH_ADDRESS and FC_NODE_IP when they are not already configured."
    exit 1
  fi

  if [[ -z "${FCH_ADDRESS:-}" ]]; then
    while true; do
      if [[ -n "${CURRENT_ADDRESS}" ]]; then
        echo "Current payout address: ${CURRENT_ADDRESS}"
        read -r -p "Payout address (press Enter to keep it): " entered
        FCH_ADDRESS="${entered:-${CURRENT_ADDRESS}}"
      else
        read -r -p "Payout address (the Freecash address that receives mining rewards): " FCH_ADDRESS
      fi
      if [[ "${FCH_ADDRESS}" =~ ^[1-9A-HJ-NP-Za-km-z]{25,40}$ ]]; then
        break
      fi
      echo "That is not a payout address. Enter the Freecash address, 25 to 40 characters."
      FCH_ADDRESS=""
    done
  fi

  echo "Detected IP on this machine: ${detected}"
  if [[ -z "${FC_NODE_IP:-}" ]]; then
    while true; do
      if [[ -n "${CURRENT_IP}" ]]; then
        echo "Current node IP: ${CURRENT_IP}"
        read -r -p "Node IP address (press Enter to keep it): " entered
        FC_NODE_IP="${entered:-${CURRENT_IP}}"
      else
        read -r -p "Node IP address for p2pool to reach this Freecash node [${detected}]: " entered
        FC_NODE_IP="${entered:-${detected}}"
      fi
      if [[ "${FC_NODE_IP}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
        break
      fi
      echo "Enter an IPv4 address, for example ${detected}"
      FC_NODE_IP=""
    done
  fi

  if [[ "${FCH_ADDRESS}" == "${CURRENT_ADDRESS}" ]]; then
    ADDRESS_CHANGED=0
  else
    ADDRESS_CHANGED=1
  fi
  if [[ "${FC_NODE_IP}" == "${CURRENT_IP}" ]]; then
    IP_CHANGED=0
  else
    IP_CHANGED=1
  fi
}

prompt_rpc() {
  CHANGE_RPC=0
  local answer="${FCH_CHANGE_RPC:-}"
  if [[ -z "${answer}" && -t 0 ]]; then
    if [[ -n "${CURRENT_RPCUSER}" ]]; then
      echo "Current RPC username: ${CURRENT_RPCUSER}"
    else
      echo "No RPC username is configured yet."
    fi
    echo "Other programs may be using this RPC username and password."
    read -r -p "Change RPC username and password? Press Enter to keep them, or type yes: " answer
  fi
  answer="$(printf '%s' "${answer}" | tr '[:upper:]' '[:lower:]')"
  if [[ "${answer}" == "yes" || "${answer}" == "y" ]]; then
    CHANGE_RPC=1
  fi
}

rewrite_credentials() {
  local node_conf="${DATA_DIR}/freecash.conf"
  local pool_conf="${P2POOL_DIR}/fc.conf"
  local rpcuser rpcpassword node_tmp pool_tmp
  rpcuser="fc$(rand_hex 3)"
  rpcpassword="$(rand_hex 24)"
  node_tmp="$(mktemp)"
  pool_tmp="$(mktemp)"
  if [[ -f "${node_conf}" ]]; then
    sudo cat "${node_conf}" > "${node_tmp}.src"
  else
    : > "${node_tmp}.src"
  fi
  if [[ -f "${pool_conf}" ]]; then
    cat "${pool_conf}" > "${pool_tmp}.src"
  else
    : > "${pool_tmp}.src"
  fi
  RPCUSER="${rpcuser}" RPCPASS="${rpcpassword}" python3 - "${node_tmp}.src" "${node_tmp}" "${pool_tmp}.src" "${pool_tmp}" <<'PY'
import os, sys
node_src, node_dst, pool_src, pool_dst = sys.argv[1:5]
rpcuser = os.environ["RPCUSER"]
rpcpassword = os.environ["RPCPASS"]

def load(path):
    if not os.path.exists(path):
        return []
    return open(path).read().splitlines()

def upsert(lines, required, drop):
    seen = set()
    out = []
    for line in lines:
        raw = line.strip()
        if not raw or raw.startswith("#") or "=" not in raw:
            out.append(line)
            continue
        key = raw.split("=", 1)[0].strip()
        if key in drop:
            continue
        if key in required:
            out.append("%s=%s" % (key, required[key]))
            seen.add(key)
        else:
            out.append(line)
    for key, value in required.items():
        if key not in seen:
            out.append("%s=%s" % (key, value))
    return out

node_required = {
    "server": "1",
    "listen": "1",
    "txindex": "1",
    "maxconnections": "100",
    "rpcuser": rpcuser,
    "rpcpassword": rpcpassword,
    "rpcport": "8332",
}
node_lines = upsert(load(node_src), node_required, set())
if not any(line.startswith("rpcallowip=") for line in node_lines):
    node_lines.extend([
        "rpcallowip=127.0.0.1",
        "rpcallowip=10.0.0.0/8",
        "rpcallowip=172.16.0.0/12",
        "rpcallowip=192.168.0.0/16",
    ])
pool_required = {
    "rpcuser": rpcuser,
    "rpcpassword": rpcpassword,
    "rpcport": "8332",
}
pool_lines = upsert(load(pool_src), pool_required, set())
open(node_dst, "w").write("\n".join(node_lines) + "\n")
open(pool_dst, "w").write("\n".join(pool_lines) + "\n")
PY
  write_private "${node_conf}" "${node_tmp}"
  write_private "${pool_conf}" "${pool_tmp}"
  rm -f "${node_tmp}" "${node_tmp}.src" "${pool_tmp}" "${pool_tmp}.src"
  echo "RPC username: ${rpcuser}"
  echo "RPC password written to:"
  echo "  ${node_conf}"
  echo "  ${pool_conf}"
}

restart_node_if_running() {
  if container_running fc_miner; then
    log "Restart Freecash node"
    sudo docker restart fc_miner
    echo "Waiting for the node to load the block index..."
    local i
    for i in $(seq 1 60); do
      if sudo docker exec fc_miner freecash-cli -datadir=/opt/newcoin getblockcount >/dev/null 2>&1; then
        echo "Node RPC is responding."
        return
      fi
      sleep 2
    done
    echo "Node is still loading. The share-difficulty suggestion may be too low."
    return
  fi
  if container_exists fc_miner; then
    echo "fc_miner is stopped. The new RPC credentials apply the next time it starts."
  else
    echo "fc_miner is not running. The new RPC credentials are saved for the next start."
  fi
}

mining_suggestion() {
  local info diff="unknown" hash_th="unknown" suggested="50000"
  info="$(sudo docker exec fc_miner freecash-cli -datadir=/opt/newcoin getmininginfo 2>/dev/null || true)"
  if [[ "${info}" == *networkhashps* ]]; then
    read -r diff hash_th suggested < <(INFO="${info}" python3 - <<'PY'
import json, os
raw = os.environ["INFO"]
info = json.loads(raw[raw.find("{"):])
difficulty = float(info.get("difficulty") or 0)
hashps = float(info.get("networkhashps") or 0)
if hashps > 0:
    suggested = int(round(hashps / 1e9))
    hash_th = "%.1f" % (hashps / 1e12)
elif difficulty > 0:
    suggested = int(round(difficulty * 2**32 / 60 / 1e9))
    hash_th = "unknown"
else:
    suggested = 50000
    hash_th = "unknown"
if suggested < 1:
    suggested = 1
print("%s %s %s" % (difficulty, hash_th, suggested))
PY
)
  fi
  echo "Network difficulty ${diff}, hashrate about ${hash_th} TH/s."
  echo "Suggested easiest share difficulty: ${suggested}. Rule of thumb: about 1000 per TH/s, so 50 TH/s is about 50000."
  echo "While the node is still syncing, the suggestion is too low."
}

prompt_sane() {
  log "Set SANE_TARGET_RANGE"
  local label entered choice
  SANE_VALUE="${CURRENT_SANE}"
  SANE_CHANGED=0
  if [[ -n "${CURRENT_SANE}" ]]; then
    label="${CURRENT_SANE}"
  else
    label="automatic"
  fi
  echo "Current share difficulty: ${label}"
  mining_suggestion
  if [[ -n "${FCH_SANE_TARGET_DIFF+x}" ]]; then
    choice="${FCH_SANE_TARGET_DIFF}"
    if [[ "${choice}" == "auto" ]]; then
      choice=""
    fi
  elif [[ ! -t 0 ]]; then
    choice="${CURRENT_SANE}"
  else
    while true; do
      read -r -p "Share difficulty (integer to pin, auto to follow the node, Enter to keep ${label}): " entered
      if [[ -z "${entered}" ]]; then
        choice="${CURRENT_SANE}"
        break
      fi
      if [[ "${entered}" == "auto" ]]; then
        choice=""
        break
      fi
      if [[ "${entered}" =~ ^[0-9]+$ ]]; then
        choice="${entered}"
        break
      fi
      echo "Enter a positive integer, auto, or press Enter to keep ${label}."
    done
  fi
  if [[ -n "${choice}" && ! "${choice}" =~ ^[0-9]+$ ]]; then
    echo "Share difficulty must be a positive integer, or auto."
    exit 1
  fi
  SANE_VALUE="${choice}"
  if [[ "${SANE_VALUE}" != "${CURRENT_SANE}" ]]; then
    SANE_CHANGED=1
  fi
}

apply_sane() {
  local pool_conf="${P2POOL_DIR}/fc.conf"
  local tmp
  tmp="$(mktemp)"
  if [[ -f "${pool_conf}" ]]; then
    if [[ -r "${pool_conf}" ]]; then
      cat "${pool_conf}" > "${tmp}"
    else
      sudo cat "${pool_conf}" > "${tmp}"
    fi
  fi
  grep -v '^sanetargetdiff=' "${tmp}" > "${tmp}.next" || true
  mv "${tmp}.next" "${tmp}"
  if [[ -n "${SANE_VALUE}" ]]; then
    printf 'sanetargetdiff=%s\n' "${SANE_VALUE}" >> "${tmp}"
    echo "Pinned sanetargetdiff=${SANE_VALUE}"
  else
    echo "Share difficulty will follow the node automatically."
  fi
  write_private "${pool_conf}" "${tmp}"
  rm -f "${tmp}"
}

patch_run_script() {
  local script="${P2POOL_DIR}/run_docker.sh"
  [[ -f "${script}" ]] || return 0
  python3 - "${script}" "${FCH_ADDRESS}" "${FC_NODE_IP}" <<'PY'
import sys
path, address, ip = sys.argv[1:]
text = open(path).read()
lines = []
for line in text.splitlines(True):
    if line.startswith("payout_address="):
        line = "payout_address=%s\n" % address
    elif line.startswith("fc_node_ip="):
        line = "fc_node_ip=%s\n" % ip
    elif "docker run -itd --name freecash_p2pool" in line and "--restart" not in line:
        line = line.replace("docker run -itd --name freecash_p2pool", "docker run -itd --restart unless-stopped --name freecash_p2pool", 1)
    lines.append(line)
open(path, "w").write("".join(lines))
PY
  chmod +x "${script}"
}

p2pool_run_args() {
  P2POOL_RUN_ARGS=(
    --name freecash_p2pool
    --restart unless-stopped
    -v "${P2POOL_DIR}:/opt/p2pool"
    -p 19666:19666
    -p 19667:19667
    -p 9666:9666
    -p 9667:9667
    "${P2POOL_IMAGE}"
    python
    /opt/p2pool/run_p2pool.py
    --net
    freecash
    -a
    "${FCH_ADDRESS}"
    --bitcoind-address
    "${FC_NODE_IP}"
    --bitcoind-config-path
    /opt/p2pool/fc.conf
    --no-bugreport
  )
}

recreate_p2pool_if_running() {
  local was_running=0
  if ! container_exists freecash_p2pool; then
    echo "freecash_p2pool is not running. The payout address and node IP are saved in ${P2POOL_DIR}/run_docker.sh."
    return
  fi
  if ! sudo docker image inspect "${P2POOL_IMAGE}" >/dev/null 2>&1; then
    echo "Image ${P2POOL_IMAGE} is missing, so the running p2pool container was left unchanged."
    exit 1
  fi
  if container_running freecash_p2pool; then
    was_running=1
    log "Recreate p2pool"
    echo "The payout address and node IP are part of the container command. Recreating it keeps the share-chain files in ${P2POOL_DIR}/data."
  else
    log "Replace stopped p2pool container"
    echo "The stopped container still has the old command. Replacing it does not start p2pool."
  fi
  sudo docker rm -f freecash_p2pool >/dev/null
  p2pool_run_args
  if [[ "${was_running}" -eq 1 ]]; then
    sudo docker run -d "${P2POOL_RUN_ARGS[@]}"
  else
    sudo docker create "${P2POOL_RUN_ARGS[@]}" >/dev/null
  fi
}

apply_p2pool() {
  if [[ "${ADDRESS_CHANGED}" -eq 1 || "${IP_CHANGED}" -eq 1 ]]; then
    recreate_p2pool_if_running
    return
  fi
  if [[ "${CHANGE_RPC}" -eq 1 || "${SANE_CHANGED}" -eq 1 ]]; then
    if container_running freecash_p2pool; then
      log "Restart p2pool"
      sudo docker restart freecash_p2pool
    elif container_exists freecash_p2pool; then
      echo "freecash_p2pool is stopped. The new settings apply the next time it starts."
    else
      echo "freecash_p2pool is not running. The new settings are saved."
    fi
    return
  fi
  echo "Payout address, node IP, share difficulty, and RPC credentials are unchanged."
  echo "Containers were left as they are."
}

main() {
  if [[ ! -d "${P2POOL_DIR}" ]]; then
    echo "p2pool directory not found: ${P2POOL_DIR}"
    exit 1
  fi
  load_current
  prompt_owner
  prompt_rpc
  prompt_sane
  if [[ "${CHANGE_RPC}" -eq 1 ]]; then
    log "Write new RPC credentials"
    rewrite_credentials
  else
    echo "Keeping the current RPC username and password."
  fi
  if [[ "${SANE_CHANGED}" -eq 1 ]]; then
    apply_sane
  fi
  patch_run_script
  if [[ "${CHANGE_RPC}" -eq 1 ]]; then
    restart_node_if_running
  fi
  apply_p2pool

  log "Done"
  echo "Payout address: ${FCH_ADDRESS}"
  echo "Node IP:      ${FC_NODE_IP}"
  if [[ -n "${SANE_VALUE}" ]]; then
    echo "Share difficulty: ${SANE_VALUE}"
  else
    echo "Share difficulty: automatic"
  fi
  if [[ "${CHANGE_RPC}" -eq 1 ]]; then
    echo "RPC credentials: replaced"
  else
    echo "RPC credentials: unchanged"
  fi
  echo "Block data:   ${DATA_DIR}"
  echo "Stats page:   http://${FC_NODE_IP}:9667/"
  echo
  sudo docker ps --filter name=fc_miner --filter name=freecash_p2pool
}

main "$@"
