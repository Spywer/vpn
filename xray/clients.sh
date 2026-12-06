#!/usr/bin/env bash

CONFIG_DIR="/usr/local/etc/xray"
CONFIG_FILE="${CONFIG_DIR}/config.json"
ENV_FILE="${CONFIG_DIR}/client.env"

ensure_root() {
  if [[ "${EUID}" -ne 0 ]]; then
    echo "Запустите от root: sudo bash clients.sh ..." >&2
    exit 1
  fi
}

ensure_jq() {
  command -v jq >/dev/null 2>&1 || {
    apt-get update -qq && apt-get install -y jq
  }
}

ensure_config() {
  if [[ ! -f "${CONFIG_FILE}" ]]; then
    echo "Конфиг не найден: ${CONFIG_FILE}" >&2
    echo "Сначала запустите generate-config.sh" >&2
    exit 1
  fi
}

# shellcheck source=lib/reality-keys.sh
source_clients_lib() {
  local script_dir
  script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  # shellcheck source=lib/reality-keys.sh
  source "${script_dir}/lib/reality-keys.sh"
}

load_server_env() {
  if [[ -f "${ENV_FILE}" ]]; then
    # shellcheck disable=SC1090
    source "${ENV_FILE}"
  fi

  SERVER_IP="${SERVER_IP:-$(curl -4 -fsS ifconfig.me 2>/dev/null || curl -4 -fsS icanhazip.com 2>/dev/null || hostname -I | awk '{print $1}')}"
  if [[ "${NGINX_MODE:-0}" == "1" && -n "${PUBLIC_PORT:-}" ]]; then
    PORT="${PUBLIC_PORT}"
  else
    PORT="$(jq -r '.inbounds[] | select(.protocol == "vless") | .port' "${CONFIG_FILE}" | head -1)"
  fi
  SECURITY="$(jq -r '.inbounds[] | select(.protocol == "vless") | .streamSettings.security // "reality"' "${CONFIG_FILE}" | head -1)"
  SECURITY="${SECURITY:-reality}"
  NETWORK="$(jq -r '.inbounds[] | select(.protocol == "vless") | .streamSettings.network // "tcp"' "${CONFIG_FILE}" | head -1)"
  NETWORK="${NETWORK:-tcp}"
  if [[ "${SECURITY}" == "tls" ]]; then
    SNI="${SNI:-${TLS_DOMAIN:-${CLIENT_ADDRESS:-}}}"
    if [[ -z "${SNI}" ]]; then
      SNI="$(jq -r '.inbounds[] | select(.protocol == "vless") | .streamSettings.tlsSettings.serverName // empty' "${CONFIG_FILE}" | head -1)"
    fi
    CLIENT_ADDRESS="${CLIENT_ADDRESS:-${TLS_DOMAIN:-${SNI:-${SERVER_IP}}}}"
  else
    SNI="$(jq -r '.inbounds[] | select(.protocol == "vless") | .streamSettings.realitySettings.serverNames[0]' "${CONFIG_FILE}")"
    SHORT_ID="$(jq -r '.inbounds[] | select(.protocol == "vless") | .streamSettings.realitySettings.shortIds[] | select(. != "")' "${CONFIG_FILE}" | head -1)"
    if [[ -z "${SHORT_ID}" || "${SHORT_ID}" == "null" ]]; then
      echo "Внимание: в конфиге нет непустого shortId — перегенерируйте generate-config.sh." >&2
    fi
    CLIENT_ADDRESS="${CLIENT_ADDRESS:-${SERVER_IP}}"
    if [[ -z "${PUBLIC_KEY:-}" ]]; then
      local private_key derived
      private_key="$(jq -r '.inbounds[] | select(.protocol == "vless") | .streamSettings.realitySettings.privateKey' "${CONFIG_FILE}")"
      if [[ -n "${private_key}" && "${private_key}" != "null" && "${private_key}" != "" ]]; then
        derived="$(xray x25519 -i "${private_key}" 2>&1 || true)"
        PUBLIC_KEY="$(printf '%s\n' "${derived}" | awk -F':' '/Password|Public key/ {sub(/^[^:]*:[[:space:]]*/,""); gsub(/^[ \t]+|[ \t]+$/,""); print; exit}')"
      fi
    fi
  fi
  XHTTP_PATH="$(jq -r '.inbounds[] | select(.protocol == "vless") | .streamSettings.xhttpSettings.path // empty' "${CONFIG_FILE}" | head -1)"
  XHTTP_MODE="$(jq -r '.inbounds[] | select(.protocol == "vless") | .streamSettings.xhttpSettings.mode // "auto"' "${CONFIG_FILE}" | head -1)"
  XHTTP_MODE="${XHTTP_MODE:-auto}"
  XHTTP_HOST="${XHTTP_HOST:-$(jq -r '.inbounds[] | select(.protocol == "vless") | .streamSettings.xhttpSettings.host // empty' "${CONFIG_FILE}" | head -1)}"
  CDN="${CDN:-0}"
  CDN_HOST="${CDN_HOST:-${XHTTP_HOST:-${TLS_DOMAIN:-}}}"
  if [[ "${CDN}" == "1" ]]; then
    CLIENT_XHTTP_MODE="${CLIENT_XHTTP_MODE:-packet-up}"
    XHTTP_HOST="${XHTTP_HOST:-${CDN_HOST}}"
  else
    CLIENT_XHTTP_MODE="${CLIENT_XHTTP_MODE:-${XHTTP_MODE}}"
  fi
  GRPC_SERVICE_NAME="$(jq -r '.inbounds[] | select(.protocol == "vless") | .streamSettings.grpcSettings.serviceName // empty' "${CONFIG_FILE}" | head -1)"
  FINGERPRINT="${FINGERPRINT:-chrome}"
  SPIDER_X="${SPIDER_X:-/}"
  if [[ "${NETWORK}" == "xhttp" || "${NETWORK}" == "grpc" ]]; then
    FLOW=""
  else
    FLOW="${FLOW:-xtls-rprx-vision}"
  fi
}

build_vless_uri() {
  local uuid="$1"
  local name="$2"
  local tag spx_enc path_enc link_mode
  tag="$(echo "${name}" | sed 's/ /_/g')"
  spx_enc="$(printf '%s' "${SPIDER_X:-/}" | sed 's|/|%2F|g')"
  link_mode="${CLIENT_XHTTP_MODE:-${XHTTP_MODE}}"
  if [[ "${SECURITY}" == "tls" && "${NETWORK}" == "xhttp" ]]; then
    path_enc="$(printf '%s' "${XHTTP_PATH:-/}" | sed 's|/|%2F|g')"
    if [[ "${CDN}" == "1" && -n "${XHTTP_HOST}" ]]; then
      printf 'vless://%s@%s:%s?encryption=none&security=tls&sni=%s&fp=%s&alpn=h2%%2Chttp%%2F1.1&type=xhttp&host=%s&path=%s&mode=%s#%s' \
        "${uuid}" "${CLIENT_ADDRESS}" "${PORT}" "${SNI}" "${FINGERPRINT}" "${XHTTP_HOST}" "${path_enc}" "${link_mode}" "${tag}"
    else
      printf 'vless://%s@%s:%s?encryption=none&security=tls&sni=%s&fp=%s&alpn=h2%%2Chttp%%2F1.1&type=xhttp&path=%s&mode=%s#%s' \
        "${uuid}" "${CLIENT_ADDRESS}" "${PORT}" "${SNI}" "${FINGERPRINT}" "${path_enc}" "${link_mode}" "${tag}"
    fi
  elif [[ "${SECURITY}" == "tls" && "${NETWORK}" == "grpc" ]]; then
    printf 'vless://%s@%s:%s?encryption=none&security=tls&sni=%s&fp=%s&alpn=h2&type=grpc&serviceName=%s&mode=multi#%s' \
      "${uuid}" "${CLIENT_ADDRESS}" "${PORT}" "${SNI}" "${FINGERPRINT}" "${GRPC_SERVICE_NAME}" "${tag}"
  elif [[ "${NETWORK}" == "xhttp" ]]; then
    path_enc="$(printf '%s' "${XHTTP_PATH:-/}" | sed 's|/|%2F|g')"
    printf 'vless://%s@%s:%s?encryption=none&security=reality&sni=%s&fp=%s&pbk=%s&sid=%s&spx=%s&type=xhttp&path=%s&mode=%s#%s' \
      "${uuid}" "${CLIENT_ADDRESS}" "${PORT}" "${SNI}" "${FINGERPRINT}" "${PUBLIC_KEY}" "${SHORT_ID}" "${spx_enc}" "${path_enc}" "${XHTTP_MODE}" "${tag}"
  elif [[ "${NETWORK}" == "grpc" ]]; then
    printf 'vless://%s@%s:%s?encryption=none&security=reality&sni=%s&fp=%s&pbk=%s&sid=%s&spx=%s&type=grpc&serviceName=%s&mode=multi#%s' \
      "${uuid}" "${CLIENT_ADDRESS}" "${PORT}" "${SNI}" "${FINGERPRINT}" "${PUBLIC_KEY}" "${SHORT_ID}" "${spx_enc}" "${GRPC_SERVICE_NAME}" "${tag}"
  else
    printf 'vless://%s@%s:%s?encryption=none&flow=xtls-rprx-vision&security=reality&sni=%s&fp=%s&pbk=%s&sid=%s&spx=%s&type=tcp#%s' \
      "${uuid}" "${CLIENT_ADDRESS}" "${PORT}" "${SNI}" "${FINGERPRINT}" "${PUBLIC_KEY}" "${SHORT_ID}" "${spx_enc}" "${tag}"
  fi
}

apply_config() {
  local tmp
  tmp="$(mktemp)"
  jq '.' "${CONFIG_FILE}" > "${tmp}"
  mv "${tmp}" "${CONFIG_FILE}"
  source_clients_lib
  fix_xray_permissions
  xray run -test -config "${CONFIG_FILE}"
  systemctl reset-failed xray 2>/dev/null || true
  systemctl restart xray
}

cmd_list() {
  ensure_config
  ensure_jq
  local count
  count="$(jq '[.inbounds[] | select(.protocol == "vless") | .settings.clients[]] | length' "${CONFIG_FILE}")"

  echo "Клиентов: ${count}"
  echo ""
  printf "%-4s %-38s %-20s\n" "№" "UUID" "Имя (email)"
  printf "%-4s %-38s %-20s\n" "--" "------------------------------------" "--------------------"

  jq -r '
    [.inbounds[] | select(.protocol == "vless") | .settings.clients[]]
    | to_entries[]
    | "\(.key + 1)\t\(.value.id)\t\(.value.email // "-")"
  ' "${CONFIG_FILE}" | while IFS=$'\t' read -r num uuid email; do
    printf "%-4s %-38s %-20s\n" "${num}" "${uuid}" "${email}"
  done
}

cmd_add() {
  ensure_root
  ensure_config
  ensure_jq

  local name uuid tmp
  name="${1:-}"
  if [[ -z "${name}" ]]; then
    read -rp "Имя клиента (например: megafon-phone): " name
  fi
  if [[ -z "${name}" ]]; then
    name="client-$(date +%Y%m%d-%H%M%S)"
  fi

  uuid="$(uuidgen | tr '[:upper:]' '[:lower:]')"

  if jq -e --arg id "${uuid}" '[.inbounds[] | select(.protocol == "vless") | .settings.clients[]] | any(.id == $id)' "${CONFIG_FILE}" >/dev/null; then
    echo "Клиент с таким UUID уже существует." >&2
    exit 1
  fi

  load_server_env
  local client_flow="xtls-rprx-vision"
  if [[ "${NETWORK}" == "xhttp" || "${NETWORK}" == "grpc" ]]; then
    client_flow=""
  fi

  tmp="$(mktemp)"
  jq --arg id "${uuid}" --arg email "${name}" --arg flow "${client_flow}" '
    .inbounds |= map(
      if .protocol == "vless" then
        .settings.clients += [{"id": $id, "flow": $flow, "email": $email}]
      else .
      end
    )
  ' "${CONFIG_FILE}" > "${tmp}"
  mv "${tmp}" "${CONFIG_FILE}"

  echo "Клиент добавлен:"
  echo "  Имя:  ${name}"
  echo "  UUID: ${uuid}"
  echo ""

  apply_config
  cmd_link "${uuid}"
}

cmd_remove() {
  ensure_root
  ensure_config
  ensure_jq

  local query="$1"
  if [[ -z "${query}" ]]; then
    cmd_list
    echo ""
    read -rp "UUID или имя клиента для удаления: " query
  fi
  if [[ -z "${query}" ]]; then
    echo "Укажите UUID или имя." >&2
    exit 1
  fi

  local count_before removed_uuid removed_name tmp
  count_before="$(jq '[.inbounds[] | select(.protocol == "vless") | .settings.clients[]] | length' "${CONFIG_FILE}")"

  removed_uuid="$(jq -r --arg q "${query}" "
    [.inbounds[] | select(.protocol == \"vless\") | .settings.clients[]]
    | map(select(.id == \$q or .email == \$q))
    | .[0].id // empty
  " "${CONFIG_FILE}")"

  if [[ -z "${removed_uuid}" ]]; then
    echo "Клиент не найден: ${query}" >&2
    exit 1
  fi

  removed_name="$(jq -r --arg id "${removed_uuid}" "
    [.inbounds[] | select(.protocol == \"vless\") | .settings.clients[]]
    | map(select(.id == \$id)) | .[0].email // \"-\"
  " "${CONFIG_FILE}")"

  tmp="$(mktemp)"
  jq --arg id "${removed_uuid}" '
    .inbounds |= map(
      if .protocol == "vless" then
        .settings.clients |= map(select(.id != $id))
      else .
      end
    )
  ' "${CONFIG_FILE}" > "${tmp}"
  mv "${tmp}" "${CONFIG_FILE}"

  if [[ "$(jq '[.inbounds[] | select(.protocol == "vless") | .settings.clients[]] | length' "${CONFIG_FILE}")" -eq 0 ]]; then
    echo "Внимание: клиентов не осталось. Добавьте нового: sudo bash clients.sh add" >&2
  fi

  echo "Удалён клиент:"
  echo "  Имя:  ${removed_name}"
  echo "  UUID: ${removed_uuid}"
  echo ""

  apply_config
}

cmd_link() {
  ensure_config
  ensure_jq
  load_server_env

  local query="${1:-}"
  if [[ -z "${query}" ]]; then
    cmd_list
    echo ""
    read -rp "UUID или имя клиента: " query
  fi
  if [[ -z "${query}" ]]; then
    echo "Укажите UUID или имя." >&2
    exit 1
  fi

  local uuid name
  uuid="$(jq -r --arg q "${query}" "
    [.inbounds[] | select(.protocol == \"vless\") | .settings.clients[]]
    | map(select(.id == \$q or .email == \$q))
    | .[0].id // empty
  " "${CONFIG_FILE}")"

  if [[ -z "${uuid}" ]]; then
    echo "Клиент не найден: ${query}" >&2
    exit 1
  fi

  name="$(jq -r --arg id "${uuid}" "
    [.inbounds[] | select(.protocol == \"vless\") | .settings.clients[]]
    | map(select(.id == \$id)) | .[0].email // \"client\"
  " "${CONFIG_FILE}")"

  if [[ "${SECURITY}" != "tls" && -z "${PUBLIC_KEY:-}" ]]; then
    echo "Public key не найден. Запустите fix-xray.sh" >&2
    exit 1
  fi

  echo "Клиент: ${name}"
  echo "UUID:   ${uuid}"
  echo ""
  build_vless_uri "${uuid}" "${name}"
  echo ""
}

cmd_help() {
  cat <<'EOF'
Управление клиентами Xray VLESS-Reality

  sudo bash clients.sh list              — список клиентов
  sudo bash clients.sh add [имя]         — добавить клиента
  sudo bash clients.sh remove <uuid|имя> — удалить клиента
  sudo bash clients.sh link [uuid|имя]   — показать vless:// ссылку

Примеры:
  sudo bash clients.sh list
  sudo bash clients.sh add megafon-phone
  sudo bash clients.sh link megafon-phone
  sudo bash clients.sh remove 465d4081-e220-494b-b59c-f7727541bd7e
EOF
}

main() {
  local cmd="${1:-help}"
  shift || true

  case "${cmd}" in
    list|ls)   cmd_list "$@" ;;
    add)       cmd_add "$@" ;;
    remove|rm|del|delete) cmd_remove "$@" ;;
    link|uri|url) cmd_link "$@" ;;
    help|-h|--help) cmd_help ;;
    *)
      echo "Неизвестная команда: ${cmd}" >&2
      cmd_help
      exit 1
      ;;
  esac
}

main "$@"
