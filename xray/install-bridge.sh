#!/usr/bin/env bash
set -euo pipefail

# RU-мост: клиент → этот VPS (РФ) → зарубежный Xray
# Запуск на российском VPS: sudo bash install-bridge.sh
# Ключи Reality моста и EU — разные (не копировать одну пару).

XRAY_VERSION="${XRAY_VERSION:-latest}"
INSTALL_DIR="/usr/local/bin"
CONFIG_DIR="/usr/local/etc/xray"
CONFIG_FILE="${CONFIG_DIR}/config.json"
ENV_FILE="${CONFIG_DIR}/client.env"
SERVICE_NAME="xray"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=lib/reality-keys.sh
source "${SCRIPT_DIR}/lib/reality-keys.sh"

if [[ "${EUID}" -ne 0 ]]; then
  echo "Запустите от root: sudo bash install-bridge.sh"
  exit 1
fi

ensure_xray_binary() {
  if command -v xray >/dev/null 2>&1; then
    echo "Xray уже установлен: $(xray version | head -1)"
    return 0
  fi

  echo "Установка Xray..."
  apt-get update -qq
  apt-get install -y curl jq uuid-runtime openssl ca-certificates unzip

  local arch xray_arch asset release_url tmp
  arch="$(uname -m)"
  case "${arch}" in
    x86_64)  xray_arch="64" ;;
    aarch64) xray_arch="arm64-v8a" ;;
    armv7l)  xray_arch="arm32-v7a" ;;
    *)
      echo "Неподдерживаемая архитектура: ${arch}"
      exit 1
      ;;
  esac
  asset="Xray-linux-${xray_arch}.zip"
  if [[ "${XRAY_VERSION}" == "latest" ]]; then
    release_url="$(curl -fsSL https://api.github.com/repos/XTLS/Xray-core/releases/latest | jq -r --arg name "${asset}" '.assets[] | select(.name == $name) | .browser_download_url')"
  else
    release_url="https://github.com/XTLS/Xray-core/releases/download/v${XRAY_VERSION}/${asset}"
  fi
  if [[ -z "${release_url}" || "${release_url}" == "null" ]]; then
    echo "Не найден релиз ${asset}"
    exit 1
  fi

  tmp="$(mktemp -d)"
  curl -fsSL "${release_url}" -o "${tmp}/xray.zip"
  unzip -q "${tmp}/xray.zip" -d "${tmp}"
  install -m 755 "${tmp}/xray" "${INSTALL_DIR}/xray"
  rm -rf "${tmp}"

  cat > "/etc/systemd/system/${SERVICE_NAME}.service" <<EOF
[Unit]
Description=Xray Bridge Service
After=network.target nss-lookup.target

[Service]
Type=simple
User=nobody
Group=nogroup
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
AmbientCapabilities=CAP_NET_BIND_SERVICE
NoNewPrivileges=true
ExecStart=${INSTALL_DIR}/xray run -config ${CONFIG_DIR}/config.json
Restart=on-failure
RestartSec=3
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable "${SERVICE_NAME}"
  echo "Xray установлен: $(xray version | head -1)"
}

ask_transport() {
  local prompt_default="$1"
  local choice
  echo "  1) xhttp  (рекомендуется для смартфона)"
  echo "  2) grpc"
  echo "  3) tcp    (Vision; на мобильном часто режется)"
  read -rp "Выбор [${prompt_default}]: " choice
  choice="${choice:-${prompt_default}}"
  case "${choice}" in
    2|grpc|GRPC) echo "grpc" ;;
    3|tcp|TCP) echo "tcp" ;;
    *) echo "xhttp" ;;
  esac
}

ensure_xray_binary
mkdir -p "${CONFIG_DIR}"

echo ""
echo "=========================================="
echo " RU-мост → зарубежный Xray"
echo "=========================================="
echo "Клиент подключается к IP ЭТОГО сервера (РФ)."
echo "Параметры ниже — с зарубежного узла (client.env / clients.sh link)."
echo ""

read -rp "Адрес зарубежного сервера (IP или домен): " FOREIGN_ADDR
[[ -n "${FOREIGN_ADDR}" ]] || { echo "Адрес обязателен"; exit 1; }
read -rp "Порт зарубежного [443]: " FOREIGN_PORT
FOREIGN_PORT="${FOREIGN_PORT:-443}"
read -rp "UUID зарубежного клиента: " FOREIGN_UUID
[[ -n "${FOREIGN_UUID}" ]] || { echo "UUID обязателен"; exit 1; }

echo ""
echo "Security зарубежного hop:"
echo "  1) reality"
echo "  2) tls"
read -rp "Выбор [1]: " FSEC
FSEC="${FSEC:-1}"
case "${FSEC}" in
  2|tls|TLS) FOREIGN_SECURITY="tls" ;;
  *) FOREIGN_SECURITY="reality" ;;
esac

echo ""
echo "Транспорт зарубежного hop:"
FOREIGN_NETWORK="$(ask_transport 1)"

FOREIGN_FLOW=""
FOREIGN_XHTTP_PATH=""
FOREIGN_XHTTP_MODE="auto"
FOREIGN_XHTTP_HOST=""
FOREIGN_GRPC_SERVICE=""
FOREIGN_PBK=""
FOREIGN_SID=""
FOREIGN_SNI=""
FOREIGN_SPX="/"

if [[ "${FOREIGN_NETWORK}" == "tcp" && "${FOREIGN_SECURITY}" == "reality" ]]; then
  FOREIGN_FLOW="xtls-rprx-vision"
elif [[ "${FOREIGN_NETWORK}" == "xhttp" ]]; then
  read -rp "XHTTP path зарубежного (как в ссылке): " FOREIGN_XHTTP_PATH
  [[ -n "${FOREIGN_XHTTP_PATH}" ]] || { echo "path обязателен"; exit 1; }
  [[ "${FOREIGN_XHTTP_PATH}" == /* ]] || FOREIGN_XHTTP_PATH="/${FOREIGN_XHTTP_PATH}"
  if [[ "${FOREIGN_SECURITY}" == "tls" ]]; then
    read -rp "XHTTP mode зарубежного [packet-up]: " FOREIGN_XHTTP_MODE
    FOREIGN_XHTTP_MODE="${FOREIGN_XHTTP_MODE:-packet-up}"
    read -rp "XHTTP host зарубежного (CDN-домен, Enter = как адрес): " FOREIGN_XHTTP_HOST
  else
    read -rp "XHTTP mode зарубежного [auto]: " FOREIGN_XHTTP_MODE
    FOREIGN_XHTTP_MODE="${FOREIGN_XHTTP_MODE:-auto}"
  fi
elif [[ "${FOREIGN_NETWORK}" == "grpc" ]]; then
  read -rp "gRPC serviceName зарубежного: " FOREIGN_GRPC_SERVICE
  [[ -n "${FOREIGN_GRPC_SERVICE}" ]] || { echo "serviceName обязателен"; exit 1; }
fi

read -rp "SNI зарубежного: " FOREIGN_SNI
[[ -n "${FOREIGN_SNI}" ]] || { echo "SNI обязателен"; exit 1; }
if [[ "${FOREIGN_NETWORK}" == "xhttp" && "${FOREIGN_SECURITY}" == "tls" ]]; then
  FOREIGN_XHTTP_HOST="${FOREIGN_XHTTP_HOST:-${FOREIGN_ADDR}}"
fi
read -rp "Fingerprint зарубежного [chrome]: " FOREIGN_FP
FOREIGN_FP="${FOREIGN_FP:-chrome}"

if [[ "${FOREIGN_SECURITY}" == "reality" ]]; then
  read -rp "Public key (pbk) зарубежного: " FOREIGN_PBK
  read -rp "Short ID (sid) зарубежного: " FOREIGN_SID
  [[ -n "${FOREIGN_PBK}" && -n "${FOREIGN_SID}" ]] || { echo "pbk и sid обязательны для Reality"; exit 1; }
fi

echo ""
echo "Inbound моста (что видит клиент в РФ):"
LOCAL_NETWORK="$(ask_transport 1)"
read -rp "Порт inbound моста [443]: " LOCAL_PORT
LOCAL_PORT="${LOCAL_PORT:-443}"

LOCAL_XHTTP_PATH=""
LOCAL_XHTTP_MODE="auto"
LOCAL_GRPC_SERVICE=""
LOCAL_FLOW=""
if [[ "${LOCAL_NETWORK}" == "xhttp" ]]; then
  LOCAL_XHTTP_PATH="/$(openssl rand -hex 8)"
  read -rp "XHTTP path моста [${LOCAL_XHTTP_PATH}]: " LOCAL_XHTTP_PATH_IN
  LOCAL_XHTTP_PATH="${LOCAL_XHTTP_PATH_IN:-${LOCAL_XHTTP_PATH}}"
  [[ "${LOCAL_XHTTP_PATH}" == /* ]] || LOCAL_XHTTP_PATH="/${LOCAL_XHTTP_PATH}"
elif [[ "${LOCAL_NETWORK}" == "grpc" ]]; then
  LOCAL_GRPC_SERVICE="grpc$(openssl rand -hex 4)"
  read -rp "gRPC serviceName моста [${LOCAL_GRPC_SERVICE}]: " LOCAL_GRPC_IN
  LOCAL_GRPC_SERVICE="${LOCAL_GRPC_IN:-${LOCAL_GRPC_SERVICE}}"
  LOCAL_GRPC_SERVICE="${LOCAL_GRPC_SERVICE#/}"
elif [[ "${LOCAL_NETWORK}" == "tcp" ]]; then
  LOCAL_FLOW="xtls-rprx-vision"
fi

echo ""
echo "SNI/dest inbound моста (маскировка Reality):"
echo "  1) www.apple.com"
echo "  2) www.bing.com"
echo "  3) www.samsung.com"
echo "  4) Свой"
read -rp "Выбор [1]: " DEST_CHOICE
DEST_CHOICE="${DEST_CHOICE:-1}"
case "${DEST_CHOICE}" in
  2) LOCAL_DEST="www.bing.com:443"; LOCAL_SNI="www.bing.com"; LOCAL_EXTRA="" ;;
  3) LOCAL_DEST="www.samsung.com:443"; LOCAL_SNI="www.samsung.com"; LOCAL_EXTRA="" ;;
  4)
    read -rp "dest (host:443): " LOCAL_DEST
    LOCAL_SNI="${LOCAL_DEST%%:*}"
    LOCAL_EXTRA=""
    ;;
  *) LOCAL_DEST="www.apple.com:443"; LOCAL_SNI="www.apple.com"; LOCAL_EXTRA='"apple.com"' ;;
esac

LOCAL_UUID="$(uuidgen | tr '[:upper:]' '[:lower:]')"
LOCAL_SHORT_ID="$(openssl rand -hex 4)"
echo "Генерация Reality-ключей МОСТА (отдельные от EU)..."
parse_reality_keys
LOCAL_PRIVATE_KEY="${PRIVATE_KEY}"
LOCAL_PUBLIC_KEY="${PUBLIC_KEY}"

BRIDGE_IP="$(curl -4 -fsS ifconfig.me 2>/dev/null || curl -4 -fsS icanhazip.com 2>/dev/null || hostname -I | awk '{print $1}')"

if [[ -n "${LOCAL_EXTRA}" ]]; then
  LOCAL_SERVER_NAMES="\"${LOCAL_SNI}\", ${LOCAL_EXTRA}"
else
  LOCAL_SERVER_NAMES="\"${LOCAL_SNI}\""
fi

# --- inbound stream ---
if [[ "${LOCAL_NETWORK}" == "xhttp" ]]; then
  IN_STREAM="$(cat <<EOF
        "network": "xhttp",
        "xhttpSettings": {
          "path": "${LOCAL_XHTTP_PATH}",
          "mode": "${LOCAL_XHTTP_MODE}"
        },
EOF
)"
  IN_CLIENT="$(cat <<EOF
            {
              "id": "${LOCAL_UUID}",
              "flow": "",
              "email": "bridge-client"
            }
EOF
)"
elif [[ "${LOCAL_NETWORK}" == "grpc" ]]; then
  IN_STREAM="$(cat <<EOF
        "network": "grpc",
        "grpcSettings": {
          "serviceName": "${LOCAL_GRPC_SERVICE}"
        },
EOF
)"
  IN_CLIENT="$(cat <<EOF
            {
              "id": "${LOCAL_UUID}",
              "flow": "",
              "email": "bridge-client"
            }
EOF
)"
else
  IN_STREAM="$(cat <<EOF
        "network": "tcp",
EOF
)"
  IN_CLIENT="$(cat <<EOF
            {
              "id": "${LOCAL_UUID}",
              "flow": "xtls-rprx-vision",
              "email": "bridge-client"
            }
EOF
)"
fi

# --- outbound stream ---
if [[ "${FOREIGN_NETWORK}" == "xhttp" ]]; then
  if [[ -n "${FOREIGN_XHTTP_HOST}" ]]; then
    OUT_STREAM="$(cat <<EOF
        "network": "xhttp",
        "xhttpSettings": {
          "path": "${FOREIGN_XHTTP_PATH}",
          "host": "${FOREIGN_XHTTP_HOST}",
          "mode": "${FOREIGN_XHTTP_MODE}"
        },
EOF
)"
  else
    OUT_STREAM="$(cat <<EOF
        "network": "xhttp",
        "xhttpSettings": {
          "path": "${FOREIGN_XHTTP_PATH}",
          "mode": "${FOREIGN_XHTTP_MODE}"
        },
EOF
)"
  fi
elif [[ "${FOREIGN_NETWORK}" == "grpc" ]]; then
  OUT_STREAM="$(cat <<EOF
        "network": "grpc",
        "grpcSettings": {
          "serviceName": "${FOREIGN_GRPC_SERVICE}"
        },
EOF
)"
else
  OUT_STREAM="$(cat <<EOF
        "network": "tcp",
EOF
)"
fi

if [[ "${FOREIGN_SECURITY}" == "tls" ]]; then
  OUT_SEC="$(cat <<EOF
        "security": "tls",
        "tlsSettings": {
          "serverName": "${FOREIGN_SNI}",
          "fingerprint": "${FOREIGN_FP}",
          "alpn": ["h2", "http/1.1"]
        }
EOF
)"
else
  OUT_SEC="$(cat <<EOF
        "security": "reality",
        "realitySettings": {
          "fingerprint": "${FOREIGN_FP}",
          "serverName": "${FOREIGN_SNI}",
          "publicKey": "${FOREIGN_PBK}",
          "shortId": "${FOREIGN_SID}",
          "spiderX": "${FOREIGN_SPX}"
        }
EOF
)"
fi

cat > "${CONFIG_FILE}" <<EOF
{
  "log": {
    "loglevel": "warning"
  },
  "inbounds": [
    {
      "tag": "from-clients",
      "listen": "0.0.0.0",
      "port": ${LOCAL_PORT},
      "protocol": "vless",
      "settings": {
        "clients": [
${IN_CLIENT}
        ],
        "decryption": "none"
      },
      "streamSettings": {
${IN_STREAM}
        "security": "reality",
        "realitySettings": {
          "show": false,
          "dest": "${LOCAL_DEST}",
          "xver": 0,
          "serverNames": [
            ${LOCAL_SERVER_NAMES}
          ],
          "privateKey": "${LOCAL_PRIVATE_KEY}",
          "shortIds": [
            "${LOCAL_SHORT_ID}"
          ],
          "maxTimeDiff": 60000,
          "spiderX": "/"
        }
      },
      "sniffing": {
        "enabled": true,
        "destOverride": ["http", "tls", "quic"]
      }
    }
  ],
  "outbounds": [
    {
      "tag": "to-foreign",
      "protocol": "vless",
      "settings": {
        "vnext": [
          {
            "address": "${FOREIGN_ADDR}",
            "port": ${FOREIGN_PORT},
            "users": [
              {
                "id": "${FOREIGN_UUID}",
                "encryption": "none",
                "flow": "${FOREIGN_FLOW}"
              }
            ]
          }
        ]
      },
      "streamSettings": {
${OUT_STREAM}
${OUT_SEC}
      }
    },
    {
      "protocol": "freedom",
      "tag": "direct"
    },
    {
      "protocol": "blackhole",
      "tag": "block"
    }
  ],
  "routing": {
    "domainStrategy": "AsIs",
    "rules": [
      {
        "type": "field",
        "inboundTag": ["from-clients"],
        "outboundTag": "to-foreign"
      }
    ]
  }
}
EOF

cat > "${ENV_FILE}" <<EOF
ROLE=bridge
PROFILE=ru
SERVER_IP=${BRIDGE_IP}
CLIENT_ADDRESS=${BRIDGE_IP}
PORT=${LOCAL_PORT}
UUID=${LOCAL_UUID}
PUBLIC_KEY=${LOCAL_PUBLIC_KEY}
SHORT_ID=${LOCAL_SHORT_ID}
SNI=${LOCAL_SNI}
SECURITY=reality
NETWORK=${LOCAL_NETWORK}
FLOW=${LOCAL_FLOW}
FINGERPRINT=chrome
SPIDER_X=/
XHTTP_PATH=${LOCAL_XHTTP_PATH}
XHTTP_MODE=${LOCAL_XHTTP_MODE}
GRPC_SERVICE_NAME=${LOCAL_GRPC_SERVICE}
FOREIGN_ADDR=${FOREIGN_ADDR}
FOREIGN_PORT=${FOREIGN_PORT}
FOREIGN_UUID=${FOREIGN_UUID}
FOREIGN_SECURITY=${FOREIGN_SECURITY}
FOREIGN_NETWORK=${FOREIGN_NETWORK}
FOREIGN_SNI=${FOREIGN_SNI}
EOF

fix_xray_permissions

echo ""
echo "Проверка конфига..."
if ! xray run -test -config "${CONFIG_FILE}"; then
  echo "Конфиг невалиден."
  exit 1
fi

if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
  ufw allow "${LOCAL_PORT}/tcp" || true
fi

systemctl daemon-reload
systemctl reset-failed xray 2>/dev/null || true
systemctl restart xray
systemctl --no-pager --full status xray || true

SPX_ENC="%2F"
PATH_ENC="$(printf '%s' "${LOCAL_XHTTP_PATH}" | sed 's|/|%2F|g')"
if [[ "${LOCAL_NETWORK}" == "xhttp" ]]; then
  VLESS_URI="vless://${LOCAL_UUID}@${BRIDGE_IP}:${LOCAL_PORT}?encryption=none&security=reality&sni=${LOCAL_SNI}&fp=chrome&pbk=${LOCAL_PUBLIC_KEY}&sid=${LOCAL_SHORT_ID}&spx=${SPX_ENC}&type=xhttp&path=${PATH_ENC}&mode=${LOCAL_XHTTP_MODE}#RU-Bridge-XHTTP"
elif [[ "${LOCAL_NETWORK}" == "grpc" ]]; then
  VLESS_URI="vless://${LOCAL_UUID}@${BRIDGE_IP}:${LOCAL_PORT}?encryption=none&security=reality&sni=${LOCAL_SNI}&fp=chrome&pbk=${LOCAL_PUBLIC_KEY}&sid=${LOCAL_SHORT_ID}&spx=${SPX_ENC}&type=grpc&serviceName=${LOCAL_GRPC_SERVICE}&mode=multi#RU-Bridge-gRPC"
else
  VLESS_URI="vless://${LOCAL_UUID}@${BRIDGE_IP}:${LOCAL_PORT}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${LOCAL_SNI}&fp=chrome&pbk=${LOCAL_PUBLIC_KEY}&sid=${LOCAL_SHORT_ID}&spx=${SPX_ENC}&type=tcp#RU-Bridge-TCP"
fi

echo ""
echo "=========================================="
echo " Мост готов"
echo "=========================================="
echo "RU IP:        ${BRIDGE_IP}"
echo "Port:         ${LOCAL_PORT}"
echo "Network:      ${LOCAL_NETWORK}"
echo "SNI:          ${LOCAL_SNI}"
echo "UUID:         ${LOCAL_UUID}"
echo "Public key:   ${LOCAL_PUBLIC_KEY}"
echo "Short ID:     ${LOCAL_SHORT_ID}"
echo "Foreign:      ${FOREIGN_ADDR}:${FOREIGN_PORT} (${FOREIGN_NETWORK}/${FOREIGN_SECURITY})"
echo ""
echo "Ссылка для клиента (импортируйте ЭТУ, не EU):"
echo "${VLESS_URI}"
echo ""
echo "В v2rayN: IP моста ${BRIDGE_IP} → direct (анти-петля TUN)."
echo "Параметры: ${ENV_FILE}"
echo "Подробнее: bridge-ru.md"
