#!/usr/bin/env bash
set -euo pipefail

# Быстрое исправление: ключи + права + перезапуск
# Запуск: sudo bash fix-xray.sh

CONFIG_DIR="/usr/local/etc/xray"
CONFIG_FILE="${CONFIG_DIR}/config.json"
ENV_FILE="${CONFIG_DIR}/client.env"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=lib/reality-keys.sh
source "${SCRIPT_DIR}/lib/reality-keys.sh"

if [[ "${EUID}" -ne 0 ]]; then
  echo "Запустите от root: sudo bash fix-xray.sh"
  exit 1
fi

if [[ ! -f "${CONFIG_FILE}" ]]; then
  echo "Конфиг не найден: ${CONFIG_FILE}"
  echo "Сначала запустите generate-config.sh"
  exit 1
fi

if ! command -v jq >/dev/null 2>&1; then
  apt-get update -qq && apt-get install -y jq
fi

SECURITY="$(jq -r '.inbounds[0].streamSettings.security // "reality"' "${CONFIG_FILE}")"
if [[ -f "${ENV_FILE}" ]]; then
  # shellcheck disable=SC1090
  source "${ENV_FILE}"
fi

if [[ "${SECURITY}" == "reality" ]]; then
  echo "Генерация ключей Reality..."
  parse_reality_keys
  echo "Private key: ${PRIVATE_KEY:0:12}..."
  echo "Public key:  ${PUBLIC_KEY:0:12}..."
  tmp="$(mktemp)"
  jq --arg pk "${PRIVATE_KEY}" \
    '.inbounds[0].streamSettings.realitySettings.privateKey = $pk' \
    "${CONFIG_FILE}" > "${tmp}"
  mv "${tmp}" "${CONFIG_FILE}"
  if [[ -f "${ENV_FILE}" ]]; then
    sed -i "s/^PUBLIC_KEY=.*/PUBLIC_KEY=${PUBLIC_KEY}/" "${ENV_FILE}" 2>/dev/null || true
  fi
else
  echo "Режим TLS — ключи Reality не нужны, только права и перезапуск."
fi

fix_xray_permissions

echo "Проверка конфига..."
xray run -test -config "${CONFIG_FILE}"

systemctl reset-failed xray 2>/dev/null || true
systemctl daemon-reload
systemctl restart xray
systemctl --no-pager status xray

PORT="$(jq -r '.inbounds[0].port' "${CONFIG_FILE}")"
NETWORK="$(jq -r '.inbounds[0].streamSettings.network // "tcp"' "${CONFIG_FILE}")"
XHTTP_PATH="$(jq -r '.inbounds[0].streamSettings.xhttpSettings.path // empty' "${CONFIG_FILE}")"
XHTTP_MODE="$(jq -r '.inbounds[0].streamSettings.xhttpSettings.mode // "auto"' "${CONFIG_FILE}")"
XHTTP_MODE="${XHTTP_MODE:-auto}"
XHTTP_HOST="${XHTTP_HOST:-$(jq -r '.inbounds[0].streamSettings.xhttpSettings.host // empty' "${CONFIG_FILE}")}"
CDN="${CDN:-0}"
if [[ "${CDN}" == "1" ]]; then
  CLIENT_XHTTP_MODE="${CLIENT_XHTTP_MODE:-packet-up}"
  XHTTP_HOST="${XHTTP_HOST:-${CDN_HOST:-${TLS_DOMAIN:-}}}"
else
  CLIENT_XHTTP_MODE="${CLIENT_XHTTP_MODE:-${XHTTP_MODE}}"
fi
GRPC_SERVICE_NAME="$(jq -r '.inbounds[0].streamSettings.grpcSettings.serviceName // empty' "${CONFIG_FILE}")"
if [[ -f "${CONFIG_DIR}/install.env" ]]; then
  # shellcheck disable=SC1091
  source "${CONFIG_DIR}/install.env"
fi
if [[ "${NGINX_MODE:-0}" == "1" && -n "${PUBLIC_PORT:-}" ]]; then
  PORT="${PUBLIC_PORT}"
fi
UUID="$(jq -r '.inbounds[0].settings.clients[0].id' "${CONFIG_FILE}")"
SERVER_IP="$(curl -4 -fsS ifconfig.me 2>/dev/null || curl -4 -fsS icanhazip.com 2>/dev/null || hostname -I | awk '{print $1}')"
CLIENT_ADDRESS="${CLIENT_ADDRESS:-${TLS_DOMAIN:-${SERVER_IP}}}"
SPX_ENC="$(printf '%s' "${SPIDER_X:-/}" | sed 's|/|%2F|g')"
PATH_ENC="$(printf '%s' "${XHTTP_PATH:-/}" | sed 's|/|%2F|g')"

if [[ "${SECURITY}" == "tls" ]]; then
  SNI="${SNI:-${TLS_DOMAIN:-${CLIENT_ADDRESS}}}"
else
  SNI="$(jq -r '.inbounds[0].streamSettings.realitySettings.serverNames[0]' "${CONFIG_FILE}")"
  SHORT_ID="$(jq -r '.inbounds[0].streamSettings.realitySettings.shortIds[] | select(. != "")' "${CONFIG_FILE}" | head -1)"
fi

echo ""
echo "Клиентская ссылка:"
if [[ "${SECURITY}" == "tls" && "${NETWORK}" == "xhttp" ]]; then
  if [[ "${CDN}" == "1" && -n "${XHTTP_HOST}" ]]; then
    echo "vless://${UUID}@${CLIENT_ADDRESS}:${PORT}?encryption=none&security=tls&sni=${SNI}&fp=chrome&alpn=h2%2Chttp%2F1.1&type=xhttp&host=${XHTTP_HOST}&path=${PATH_ENC}&mode=${CLIENT_XHTTP_MODE}#VLESS-xhttp-cdn"
  else
    echo "vless://${UUID}@${CLIENT_ADDRESS}:${PORT}?encryption=none&security=tls&sni=${SNI}&fp=chrome&alpn=h2%2Chttp%2F1.1&type=xhttp&path=${PATH_ENC}&mode=${CLIENT_XHTTP_MODE}#VLESS-xhttp-tls"
  fi
elif [[ "${SECURITY}" == "tls" && "${NETWORK}" == "grpc" ]]; then
  echo "vless://${UUID}@${CLIENT_ADDRESS}:${PORT}?encryption=none&security=tls&sni=${SNI}&fp=chrome&alpn=h2&type=grpc&serviceName=${GRPC_SERVICE_NAME}&mode=multi#VLESS-grpc-tls"
elif [[ "${NETWORK}" == "xhttp" ]]; then
  echo "vless://${UUID}@${CLIENT_ADDRESS}:${PORT}?encryption=none&security=reality&sni=${SNI}&fp=chrome&pbk=${PUBLIC_KEY}&sid=${SHORT_ID}&spx=${SPX_ENC}&type=xhttp&path=${PATH_ENC}&mode=${XHTTP_MODE}#VLESS-XHTTP-Reality"
elif [[ "${NETWORK}" == "grpc" ]]; then
  echo "vless://${UUID}@${CLIENT_ADDRESS}:${PORT}?encryption=none&security=reality&sni=${SNI}&fp=chrome&pbk=${PUBLIC_KEY}&sid=${SHORT_ID}&spx=${SPX_ENC}&type=grpc&serviceName=${GRPC_SERVICE_NAME}&mode=multi#VLESS-gRPC-Reality"
else
  echo "vless://${UUID}@${CLIENT_ADDRESS}:${PORT}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${SNI}&fp=chrome&pbk=${PUBLIC_KEY}&sid=${SHORT_ID}&spx=${SPX_ENC}&type=tcp#VLESS-Reality"
fi
