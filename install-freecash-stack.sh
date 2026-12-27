#!/usr/bin/env bash
# Fresh Ubuntu installer for a Freecash node and p2pool.
# Installs Docker, loads the Freecash 1.0.5 image, builds p2pool,
# writes freecash.conf with a random RPC user and password, then starts
# both containers so they come back after a reboot.
set -euo pipefail

FC_MINER_URL="${FC_MINER_URL:-https://github.com/freecashorg/freecash/releases/download/v1.0.5/fc_miner_docker_1.0.5.zip}"
P2POOL_GIT="${P2POOL_GIT:-https://github.com/nobodyoffc/p2pool.git}"
P2POOL_IMAGE="${P2POOL_IMAGE:-freecash/p2pool:0.1.snapshot}"
FC_IMAGE="${FC_IMAGE:-fc.io:latest}"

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
MINER_DIR="${ROOT}/fc_miner"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [[ "${RUN_USER}" == "root" ]]; then
  echo "Run this script as a normal user with sudo, not as root."
  exit 1
fi

sudo -v

log() { printf '\n== %s\n' "$*"; }

# Abort a transfer that connects but sends no data. A real download of the
# Freecash image is hundreds of MB, so this only trips when the rate stays
# under 1KB/s for 20 seconds.
fetch_url() {
  curl -fL --connect-timeout 15 --speed-limit 1024 --speed-time 20 --retry 1 --retry-all-errors "$@"
}

rand_hex() {
  local nbytes="$1"
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -hex "${nbytes}"
  else
    python3 -c "import secrets; print(secrets.token_hex(${nbytes}))"
  fi
}

prompt_settings() {
  if [[ -n "${FCH_ADDRESS:-}" && -n "${FC_NODE_IP:-}" ]]; then
    return
  fi
  if [[ ! -t 0 ]]; then
    echo "Non-interactive run requires environment variables FCH_ADDRESS and FC_NODE_IP."
    exit 1
  fi

  local default_ip
  default_ip="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i = 1; i <= NF; i++) if ($i == "src") { print $(i + 1); exit }}')"
  default_ip="${default_ip:-127.0.0.1}"

  while true; do
    read -r -p "Payout address (the Freecash address that receives mining rewards): " FCH_ADDRESS
    if [[ "${FCH_ADDRESS}" =~ ^[1-9A-HJ-NP-Za-km-z]{25,40}$ ]]; then
      break
    fi
    echo "That is not a payout address. Enter the Freecash address, 25 to 40 characters."
  done

  while true; do
    read -r -p "Node IP address for p2pool to reach this Freecash node [${default_ip}]: " FC_NODE_IP
    FC_NODE_IP="${FC_NODE_IP:-${default_ip}}"
    if [[ "${FC_NODE_IP}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
      break
    fi
    echo "Enter an IPv4 address, for example ${default_ip}"
  done
}

have_base_packages() {
  command -v curl >/dev/null 2>&1 \
    && command -v git >/dev/null 2>&1 \
    && command -v unzip >/dev/null 2>&1 \
    && command -v openssl >/dev/null 2>&1 \
    && command -v python3 >/dev/null 2>&1
}

use_package_location() {
  local loc="$1"
  local work="${ROOT}/base-debs"
  mkdir -p "${work}"
  if [[ "${loc}" =~ ^https?:// ]]; then
    local codename
    codename="$(. /etc/os-release && echo "${VERSION_CODENAME}")"
    printf 'deb %s %s main restricted universe multiverse\n' "${loc%/}" "${codename}" \
      | sudo tee /etc/apt/sources.list.d/freecash-manual-mirror.list >/dev/null
    sudo apt-get update || return 1
    sudo apt-get install -y ca-certificates curl git unzip openssl python3 || return 1
    have_base_packages
    return
  fi
  if [[ -d "${loc}" ]]; then
    shopt -s nullglob
    local debs=("${loc}"/*.deb)
    shopt -u nullglob
    if [[ ${#debs[@]} -eq 0 ]]; then
      echo "No .deb packages in directory: ${loc}"
      return 1
    fi
    sudo dpkg -i "${debs[@]}" || true
    sudo apt-get install -f -y || return 1
  elif [[ -f "${loc}" && "${loc}" == *.deb ]]; then
    sudo dpkg -i "${loc}" || true
    sudo apt-get install -f -y || return 1
  else
    echo "Provide an apt mirror URL, a .deb file, or a directory of .deb files."
    return 1
  fi
  have_base_packages
}

install_packages() {
  log "Install base packages"
  sudo rm -f /etc/apt/sources.list.d/docker.list
  if have_base_packages; then
    sudo apt-get update || echo "apt-get update failed. Installed tools are still usable."
    return
  fi
  if sudo apt-get update && sudo apt-get install -y ca-certificates curl git unzip openssl python3 && have_base_packages; then
    return
  fi
  echo "Base package download failed."
  while true; do
    ask_location "Base package download failed." \
      "Use an apt mirror URL such as http://mirrors.aliyun.com/ubuntu, a directory of .deb files, or one .deb file." \
      APT_MIRROR
    if use_package_location "${ASK_LOCATION}" && have_base_packages; then
      return
    fi
    echo "Packages could not be installed from that location. Try another."
  done
}

ask_location() {
  local title="$1"
  local hint="$2"
  local env_name="${3:-}"
  ASK_LOCATION=""
  if [[ -n "${env_name}" && -n "${!env_name:-}" ]]; then
    ASK_LOCATION="${!env_name}"
    unset "${env_name}"
    return 0
  fi
  if [[ ! -t 0 ]]; then
    echo "${title}"
    if [[ -n "${env_name}" ]]; then
      echo "Non-interactive run requires ${env_name} set to a local path or download URL."
    fi
    exit 1
  fi
  echo "${title}"
  echo "${hint}"
  local value
  while true; do
    read -r -p "Local path or download URL (press Enter to cancel): " value
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"
    value="${value#\"}"
    value="${value%\"}"
    value="${value#\'}"
    value="${value%\'}"
    if [[ -z "${value}" ]]; then
      if [[ "${4:-}" == "allow-empty" ]]; then
        ASK_LOCATION=""
        return 0
      fi
      echo "Cancelled."
      exit 1
    fi
    if [[ "${value}" == "~" ]]; then
      value="${RUN_HOME}"
    elif [[ "${value}" == "~/"* ]]; then
      value="${RUN_HOME}/${value:2}"
    fi
    if [[ "${value}" =~ ^https?:// || "${value}" =~ ^git@ || "${value}" == *:* || -e "${value}" ]]; then
      ASK_LOCATION="${value}"
      return 0
    fi
    echo "Not found: ${value}"
  done
}

install_docker_ce() {
  sudo install -m 0755 -d /etc/apt/keyrings
  sudo curl -fL --connect-timeout 15 --speed-limit 1024 --speed-time 20 --retry 1 --retry-all-errors https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
  sudo chmod a+r /etc/apt/keyrings/docker.asc
  local codename
  codename="$(. /etc/os-release && echo "${VERSION_CODENAME}")"
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu ${codename} stable" \
    | sudo tee /etc/apt/sources.list.d/docker.list >/dev/null
  sudo apt-get update
  sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
}

use_docker_location() {
  local loc="$1"
  local work="${ROOT}/docker-debs"
  mkdir -p "${work}"
  if [[ "${loc}" =~ ^https?:// ]]; then
    if [[ "${loc}" == *.deb ]]; then
      fetch_url -o "${work}/manual.deb" "${loc}" || return 1
      loc="${work}/manual.deb"
    else
      sudo rm -f /etc/apt/sources.list.d/docker.list
      local codename arch
      codename="$(. /etc/os-release && echo "${VERSION_CODENAME}")"
      arch="$(dpkg --print-architecture)"
      echo "deb [arch=${arch}] ${loc%/} ${codename} stable" | sudo tee /etc/apt/sources.list.d/docker.list >/dev/null
      sudo apt-get update || return 1
      sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin \
        || sudo apt-get install -y docker.io || return 1
      sudo docker info >/dev/null 2>&1
      return
    fi
  fi
  if [[ -d "${loc}" ]]; then
    shopt -s nullglob
    local debs=("${loc}"/*.deb)
    shopt -u nullglob
    if [[ ${#debs[@]} -eq 0 ]]; then
      echo "No .deb packages in directory: ${loc}"
      return 1
    fi
    sudo dpkg -i "${debs[@]}" || true
    sudo apt-get install -f -y || return 1
  elif [[ -f "${loc}" && "${loc}" == *.deb ]]; then
    sudo dpkg -i "${loc}" || true
    sudo apt-get install -f -y || return 1
  else
    echo "Provide a .deb file, a directory of .deb files, or an apt mirror URL."
    return 1
  fi
  sudo docker info >/dev/null 2>&1
}

install_docker_from_prompt() {
  local hint="Use a directory of .deb files, one .deb file, or an apt mirror URL."
  while true; do
    ask_location "Docker download or install failed." "${hint}" DOCKER_PACKAGE_PATH
    if use_docker_location "${ASK_LOCATION}"; then
      return 0
    fi
    echo "Docker could not be installed from that location. Try another."
  done
}

install_docker() {
  if sudo docker info >/dev/null 2>&1; then
    log "Docker is already running, skip install"
  else
    log "Install Docker Engine"
    if ! install_docker_ce; then
      log "Docker official repo unavailable, using Ubuntu docker.io"
      sudo rm -f /etc/apt/sources.list.d/docker.list
      sudo apt-get update || true
      if ! sudo apt-get install -y docker.io; then
        echo "Ubuntu package docker.io also failed to install."
      fi
    fi
    if ! sudo docker info >/dev/null 2>&1; then
      install_docker_from_prompt
    fi
  fi
  if ! sudo docker info >/dev/null 2>&1; then
    echo "Docker is still not installed."
    exit 1
  fi
  sudo systemctl enable --now docker
  sudo usermod -aG docker "${RUN_USER}"
}

resolve_fc_archive() {
  local loc="$1"
  FC_ARCHIVE=""
  if [[ "${loc}" =~ ^https?:// ]]; then
    mkdir -p "${MINER_DIR}"
    local name dest
    name="$(basename "${loc%%\?*}")"
    [[ -n "${name}" ]] || name="fc-miner-download"
    dest="${MINER_DIR}/${name}"
    fetch_url -o "${dest}" "${loc}" || return 1
    loc="${dest}"
  fi
  if [[ -d "${loc}" ]]; then
    FC_ARCHIVE="$(find "${loc}" -type f -name 'fc.io*.tar.gz' | head -n 1)"
    [[ -n "${FC_ARCHIVE}" ]]
    return
  fi
  if [[ "${loc}" == *.zip ]]; then
    mkdir -p "${MINER_DIR}/unpacked"
    unzip -o "${loc}" -d "${MINER_DIR}/unpacked" || return 1
    FC_ARCHIVE="$(find "${MINER_DIR}/unpacked" -type f -name 'fc.io*.tar.gz' | head -n 1)"
    [[ -n "${FC_ARCHIVE}" ]]
    return
  fi
  if [[ "${loc}" == *.tar.gz || "${loc}" == *.tgz ]]; then
    FC_ARCHIVE="${loc}"
    return 0
  fi
  echo "Need an fc.io tar.gz, a zip that contains it, or an unpacked directory."
  return 1
}

load_fc_archive() {
  local archive="$1"
  sudo docker load -i "${archive}"
  if sudo docker image inspect fc.io:1.0.5 >/dev/null 2>&1; then
    sudo docker tag fc.io:1.0.5 "${FC_IMAGE}"
  elif sudo docker image inspect "${FC_IMAGE}" >/dev/null 2>&1; then
    return 0
  else
    echo "Loaded files did not contain an fc.io image."
    return 1
  fi
}

load_freecash_image() {
  if sudo docker image inspect fc.io:1.0.5 >/dev/null 2>&1; then
    log "Freecash image already present, skip download"
    sudo docker tag fc.io:1.0.5 "${FC_IMAGE}"
    return
  fi
  log "Download Freecash node image"
  mkdir -p "${MINER_DIR}"
  local zip="${MINER_DIR}/fc_miner_docker_1.0.5.zip"
  local archive="" hint="Use an fc.io tar.gz, a zip, or an unpacked directory."
  if fetch_url -o "${zip}" "${FC_MINER_URL}"; then
    unzip -o "${zip}" -d "${MINER_DIR}" || true
    archive="$(find "${MINER_DIR}" -type f -name 'fc.io*.tar.gz' | head -n 1)"
  else
    echo "Download failed: ${FC_MINER_URL}"
    rm -f "${zip}"
  fi
  while [[ -z "${archive}" ]] || ! load_fc_archive "${archive}"; do
    ask_location "Freecash node download failed." "${hint}" FC_MINER_PATH
    if resolve_fc_archive "${ASK_LOCATION}"; then
      archive="${FC_ARCHIVE}"
    else
      archive=""
      echo "That location has no usable Freecash image. Try another."
    fi
  done
}

PYTHON_BASE="${PYTHON_BASE:-python:2.7.18-slim-stretch}"

ensure_python_base() {
  if sudo docker image inspect "${PYTHON_BASE}" >/dev/null 2>&1; then
    return 0
  fi
  local mirror
  for mirror in \
    "${PYTHON_BASE}" \
    "docker.m.daocloud.io/library/python:2.7.18-slim-stretch"
  do
    log "Pull ${mirror}"
    if timeout 180 sudo docker pull "${mirror}"; then
      if [[ "${mirror}" != "${PYTHON_BASE}" ]]; then
        sudo docker tag "${mirror}" "${PYTHON_BASE}"
      fi
      return 0
    fi
    echo "Pull failed: ${mirror}"
  done
  return 1
}

load_image_as() {
  local loc="$1"
  local target="$2"
  if sudo docker image inspect "${loc}" >/dev/null 2>&1; then
    sudo docker tag "${loc}" "${target}"
    return 0
  fi
  if [[ -f "${loc}" ]]; then
    sudo docker load -i "${loc}"
    if sudo docker image inspect "${target}" >/dev/null 2>&1; then
      return 0
    fi
    echo "Loaded the tar, but it did not contain ${target}."
    return 1
  fi
  echo "Need a docker image tar, or an image name already loaded."
  return 1
}

write_p2pool_dockerfile() {
  cat > "${P2POOL_DIR}/Dockerfile.stack" <<'EOF'
FROM python:2.7.18-slim-stretch

# Debian Stretch has moved to the archive. A fresh build needs that mirror
# before pip can install Twisted's build dependencies.
RUN set -eux; \
    if [ -f /etc/apt/sources.list ]; then \
      sed -i 's|http://deb.debian.org/debian|http://archive.debian.org/debian|g; s|http://security.debian.org/debian-security|http://archive.debian.org/debian-security|g; s|http://security.debian.org/|http://archive.debian.org/|g' /etc/apt/sources.list; \
      sed -i '/stretch-updates/d' /etc/apt/sources.list; \
      printf 'Acquire::Check-Valid-Until "false";\n' > /etc/apt/apt.conf.d/99no-check-valid; \
    fi; \
    pip install --no-cache-dir 'Twisted==20.3.0'
EOF
}

preserve_p2pool_local() {
  local stash="${ROOT}/p2pool-local-keep"
  mkdir -p "${stash}"
  if [[ -d "${P2POOL_DIR}/data" ]]; then
    rm -rf "${stash}/data"
    mv "${P2POOL_DIR}/data" "${stash}/data"
  fi
  if [[ -f "${P2POOL_DIR}/fc.conf" ]]; then
    mv "${P2POOL_DIR}/fc.conf" "${stash}/fc.conf"
  fi
}

restore_p2pool_local() {
  local stash="${ROOT}/p2pool-local-keep"
  [[ -d "${stash}" ]] || return 0
  mkdir -p "${P2POOL_DIR}"
  if [[ -d "${stash}/data" && ! -d "${P2POOL_DIR}/data" ]]; then
    mv "${stash}/data" "${P2POOL_DIR}/data"
  fi
  if [[ -f "${stash}/fc.conf" && ! -f "${P2POOL_DIR}/fc.conf" ]]; then
    mv "${stash}/fc.conf" "${P2POOL_DIR}/fc.conf"
  fi
  rm -rf "${stash}"
}

place_p2pool_source() {
  local loc="$1"
  local packed="" name dest found
  preserve_p2pool_local
  if [[ "${loc}" =~ ^https?:// || "${loc}" =~ ^git@ ]]; then
    if [[ "${loc}" == *.zip || "${loc}" == *.tar.gz || "${loc}" == *.tgz ]]; then
      mkdir -p "${ROOT}"
      name="$(basename "${loc%%\?*}")"
      dest="${ROOT}/${name}"
      if ! fetch_url -o "${dest}" "${loc}"; then
        restore_p2pool_local
        return 1
      fi
      loc="${dest}"
    else
      rm -rf "${P2POOL_DIR}"
      if ! git -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=20 clone --depth 1 "${loc}" "${P2POOL_DIR}"; then
        restore_p2pool_local
        return 1
      fi
      restore_p2pool_local
      return
    fi
  fi
  if [[ -d "${loc}" && -f "${loc}/run_p2pool.py" ]]; then
    rm -rf "${P2POOL_DIR}"
    mkdir -p "${P2POOL_DIR}"
    cp -a "${loc}/." "${P2POOL_DIR}/"
    restore_p2pool_local
    return 0
  fi
  if [[ -f "${loc}" && ( "${loc}" == *.zip || "${loc}" == *.tar.gz || "${loc}" == *.tgz ) ]]; then
    packed="${ROOT}/p2pool-unpacked"
    rm -rf "${packed}"
    mkdir -p "${packed}"
    if [[ "${loc}" == *.zip ]]; then
      if ! unzip -o "${loc}" -d "${packed}"; then
        restore_p2pool_local
        return 1
      fi
    else
      if ! tar -xzf "${loc}" -C "${packed}"; then
        restore_p2pool_local
        return 1
      fi
    fi
    found="$(find "${packed}" -type f -name run_p2pool.py | head -n 1)"
    if [[ -z "${found}" ]]; then
      restore_p2pool_local
      return 1
    fi
    rm -rf "${P2POOL_DIR}"
    mkdir -p "${P2POOL_DIR}"
    cp -a "$(dirname "${found}")/." "${P2POOL_DIR}/"
    restore_p2pool_local
    return 0
  fi
  echo "Need a directory containing run_p2pool.py, or a git, zip, or tar.gz URL."
  restore_p2pool_local
  return 1
}

build_p2pool_image() {
  log "Get p2pool source"
  mkdir -p "${ROOT}"
  local hint="Use a directory containing run_p2pool.py, or a git or zip URL."
  if [[ -f "${P2POOL_DIR}/run_p2pool.py" ]]; then
    if ! git -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=20 -C "${P2POOL_DIR}" pull --ff-only; then
      echo "Could not update p2pool from ${P2POOL_GIT}"
      while true; do
        ask_location "p2pool update failed. Press Enter to keep the local source." "${hint}" P2POOL_PATH allow-empty
        if [[ -z "${ASK_LOCATION}" ]]; then
          echo "Keeping the local p2pool source."
          break
        fi
        if place_p2pool_source "${ASK_LOCATION}"; then
          break
        fi
        echo "That location has no usable p2pool source. Try another."
      done
    fi
  elif ! git -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=20 clone --depth 1 "${P2POOL_GIT}" "${P2POOL_DIR}"; then
    echo "Clone failed: ${P2POOL_GIT}"
    rm -rf "${P2POOL_DIR}"
    while true; do
      ask_location "p2pool download failed." "${hint}" P2POOL_PATH
      if place_p2pool_source "${ASK_LOCATION}"; then
        break
      fi
      echo "That location has no usable p2pool source. Try another."
    done
  fi
  if [[ -f "${SCRIPT_DIR}/patch_sane_target.py" ]]; then
    python3 "${SCRIPT_DIR}/patch_sane_target.py" "${P2POOL_DIR}"
  elif grep -q sane_easy_diff_from_difficulty "${P2POOL_DIR}/p2pool/bitcoin/networks/freecash.py"; then
    echo "p2pool source already adjusts share difficulty."
  else
    echo "This p2pool source does not adjust share difficulty, and patch_sane_target.py is not next to the installer."
    echo "Download patch_sane_target.py into the same directory, or clone https://github.com/nobodyoffc/p2pool."
    exit 1
  fi
  if sudo docker image inspect "${P2POOL_IMAGE}" >/dev/null 2>&1; then
    log "p2pool image already present, skip build"
    return
  fi
  log "Build p2pool image"
  if ! ensure_python_base; then
    echo "Could not download ${PYTHON_BASE} from Docker Hub or the mirror."
    while true; do
      ask_location "p2pool base image download failed." \
        "Use a tar from 'docker save ${PYTHON_BASE}', or an image name already on this machine." \
        PYTHON_IMAGE_PATH
      if load_image_as "${ASK_LOCATION}" "${PYTHON_BASE}"; then
        break
      fi
      echo "That location has no usable Python image. Try another."
    done
  fi
  write_p2pool_dockerfile
  if sudo docker build -f "${P2POOL_DIR}/Dockerfile.stack" -t "${P2POOL_IMAGE}" "${P2POOL_DIR}"; then
    return
  fi
  echo "p2pool image build failed. Twisted or another package inside the image may not have downloaded."
  while true; do
    ask_location "p2pool image build failed." \
      "Use a tar from 'docker save ${P2POOL_IMAGE}', or an image name already on this machine." \
      P2POOL_IMAGE_PATH
    if load_image_as "${ASK_LOCATION}" "${P2POOL_IMAGE}"; then
      return
    fi
    echo "That location has no usable p2pool image. Try another."
  done
}

write_private() {
  local path="$1"
  local dir
  dir="$(dirname "${path}")"
  if [[ -w "${dir}" ]]; then
    cat > "${path}"
    chmod 600 "${path}"
  else
    sudo tee "${path}" >/dev/null
    sudo chmod 600 "${path}"
  fi
}

write_configs() {
  log "Write config"
  mkdir -p "${DATA_DIR}"
  local node_conf="${DATA_DIR}/freecash.conf"
  local pool_conf="${P2POOL_DIR}/fc.conf"
  local rpcuser rpcpassword

  if [[ -f "${node_conf}" && -f "${pool_conf}" ]]; then
    echo "Keeping existing RPC credentials in ${node_conf} and ${pool_conf}."
    return
  fi
  if [[ -f "${node_conf}" || -f "${pool_conf}" ]]; then
    echo "Only one config file exists. Fix these so the node and p2pool share one RPC password:"
    echo "  ${node_conf}"
    echo "  ${pool_conf}"
    exit 1
  fi

  rpcuser="fc$(rand_hex 3)"
  rpcpassword="$(rand_hex 24)"

  write_private "${node_conf}" <<EOF
server=1
listen=1
txindex=1
maxconnections=100
rpcuser=${rpcuser}
rpcpassword=${rpcpassword}
rpcport=8332
rpcallowip=127.0.0.1
rpcallowip=10.0.0.0/8
rpcallowip=172.16.0.0/12
rpcallowip=192.168.0.0/16
EOF

  write_private "${pool_conf}" <<EOF
rpcuser=${rpcuser}
rpcpassword=${rpcpassword}
rpcport=8332
EOF
  echo "RPC username: ${rpcuser}"
  echo "RPC password written to:"
  echo "  ${node_conf}"
  echo "  ${pool_conf}"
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

start_node() {
  log "Start Freecash node"
  if sudo docker ps -a --format '{{.Names}}' | grep -qx fc_miner; then
    echo "Container fc_miner already exists. To keep its data and enable boot start:"
    echo "  sudo docker update --restart unless-stopped fc_miner"
    echo "If the container main process is bash instead of freecashd, remove the container and run this script again."
    exit 1
  fi
  sudo docker run -d \
    --name fc_miner \
    --restart unless-stopped \
    --net=host \
    -v "${DATA_DIR}:/opt/newcoin" \
    "${FC_IMAGE}" \
    freecashd -listen=1 -server=1 -datadir=/opt/newcoin -logtimemicros -gen=0 -txindex -maxconnections=100

  echo "Waiting for the node to load the block index..."
  local i
  for i in $(seq 1 60); do
    if sudo docker exec fc_miner freecash-cli -datadir=/opt/newcoin getblockcount >/dev/null 2>&1; then
      echo "Node RPC is responding."
      return
    fi
    sleep 2
  done
  echo "Node is still loading. p2pool will keep retrying."
}

configure_sane_target() {
  log "Set SANE_TARGET_RANGE"
  local info diff="unknown" hash_th="unknown" suggested="50000" choice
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
  echo "Press Enter to let p2pool follow the node difficulty. While the node is still syncing, the suggestion is too low."
  choice="${FCH_SANE_TARGET_DIFF:-}"
  if [[ -z "${choice}" && -t 0 ]]; then
    read -r -p "Enter an integer to pin share difficulty, or press Enter to adjust automatically: " choice
  fi
  if [[ -n "${choice}" ]]; then
    if [[ ! "${choice}" =~ ^[0-9]+$ ]]; then
      echo "Share difficulty must be a positive integer."
      exit 1
    fi
    printf 'sanetargetdiff=%s\n' "${choice}" >> "${P2POOL_DIR}/fc.conf"
    echo "Pinned sanetargetdiff=${choice}"
  else
    echo "Share difficulty will follow the node automatically."
  fi
}

start_p2pool() {
  log "Start p2pool"
  if sudo docker ps -a --format '{{.Names}}' | grep -qx freecash_p2pool; then
    echo "Container freecash_p2pool already exists. You can run:"
    echo "  sudo docker update --restart unless-stopped freecash_p2pool"
    exit 1
  fi
  sudo docker run -d \
    --name freecash_p2pool \
    --restart unless-stopped \
    -v "${P2POOL_DIR}:/opt/p2pool" \
    -p 19666:19666 -p 19667:19667 -p 9666:9666 -p 9667:9667 \
    "${P2POOL_IMAGE}" \
    python /opt/p2pool/run_p2pool.py --net freecash \
      -a "${FCH_ADDRESS}" \
      --bitcoind-address "${FC_NODE_IP}" \
      --bitcoind-config-path /opt/p2pool/fc.conf \
      --no-bugreport
}

main() {
  prompt_settings
  install_packages
  install_docker
  load_freecash_image
  build_p2pool_image
  write_configs
  patch_run_script
  start_node
  configure_sane_target
  start_p2pool

  log "Done"
  echo "Payout address: ${FCH_ADDRESS}"
  echo "Node IP:      ${FC_NODE_IP}"
  echo "Data directory: ${DATA_DIR}"
  echo "p2pool:   ${P2POOL_DIR}"
  echo "Stats page: http://${FC_NODE_IP}:9667/"
  echo
  echo "Both containers use --restart unless-stopped, and Docker starts on boot."
  echo "After a reboot, the Freecash node and p2pool start automatically."
  echo
  sudo docker ps --filter name=fc_miner --filter name=freecash_p2pool
  echo
  echo "Logs:"
  echo "  sudo docker logs -n 50 -f fc_miner"
  echo "  sudo docker logs -n 50 -f freecash_p2pool"
}

main "$@"
