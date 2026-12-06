#!/usr/bin/env bash
set -euo pipefail

# Генерация конфига Xray VLESS-Reality (профиль для РФ)
# Запуск на VPS: sudo bash generate-config.sh

CONFIG_DIR="/usr/local/etc/xray"
CONFIG_FILE="${CONFIG_DIR}/config.json"
ENV_FILE="${CONFIG_DIR}/client.env"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=lib/reality-keys.sh
source "${SCRIPT_DIR}/lib/reality-keys.sh"
# shellcheck source=lib/nginx-reality.sh
source "${SCRIPT_DIR}/lib/nginx-reality.sh"
# shellcheck source=lib/cdn-tls.sh
source "${SCRIPT_DIR}/lib/cdn-tls.sh"

# Неблокирующая проверка маскировки Reality (timeout 5с). Не роняет генерацию.
check_reality_dest() {
  local dest="$1"
  local host="${dest%%:*}"
  local port="${dest##*:}"
  local out rc=1
  [[ "${port}" == "${host}" ]] && port="443"
  out="$(mktemp)"

  echo "Проверка dest ${host}:${port} (до 5с)..."
  if command -v timeout >/dev/null 2>&1; then
    if timeout 5 xray tls ping "${host}" "${port}" >"${out}" 2>&1; then
      echo "  dest OK (xray tls ping)."
      rm -f "${out}"
      return 0
    fi
    if timeout 5 openssl s_client -connect "${host}:${port}" -servername "${host}" -tls1_3 </dev/null >"${out}" 2>&1; then
      rc=0
    fi
  else
    if openssl s_client -connect "${host}:${port}" -servername "${host}" -tls1_3 </dev/null >"${out}" 2>&1; then
      rc=0
    fi
  fi

  if [[ "${rc}" -eq 0 ]]; then
    if grep -qiE 'Protocol[[:space:]]*:[[:space:]]*TLSv1\.3|ALPN protocol: h2' "${out}"; then
      echo "  dest OK (TLS1.3/openssl)."
    else
      echo "  Внимание: ${host} ответил, но TLS1.3/h2 не подтверждены. Reality может быть нестабилен."
    fi
    rm -f "${out}"
    return 0
  fi

  echo "  Внимание: dest ${host}:${port} не проверен (таймаут/сеть)."
  echo "  Конфиг всё равно будет создан. Проверьте позже: xray tls ping ${host} ${port}"
  rm -f "${out}"
  return 0
}

warn_microsoft_dest() {
  local dest="$1"
  if [[ "${dest}" == *microsoft.com* ]]; then
    echo ""
    echo "Внимание: ${dest} на Xray ≤26.3.x часто ломает Reality (сертификат >8192 байт)."
    echo "Рекомендуется www.apple.com или обновить ядро: sudo bash update-xray.sh"
  fi
}

if [[ "${EUID}" -ne 0 ]]; then
  echo "Запустите от root: sudo bash generate-config.sh"
  exit 1
fi

if ! command -v xray >/dev/null 2>&1; then
  echo "Xray не найден. Сначала запустите install-server.sh"
  exit 1
fi

echo ""
echo "Профиль устойчивости к блокировкам:"
echo "  ru   — для клиентов из России (рекомендуется)"
echo "  intl — для остальных регионов"
read -rp "Профиль [ru]: " PROFILE
PROFILE="${PROFILE:-ru}"

echo ""
echo "Транспорт (на мобильных: XHTTP/Reality, XHTTP/TLS, gRPC/Reality;"
echo "VLESS/TCP/TLS не работает; TCP+Vision — Fragment или мост):"
if [[ "${PROFILE}" == "ru" ]]; then
  echo "  1) xhttp — рекомендуется для смартфона"
  echo "  2) grpc  — смартфон"
  echo "  3) tcp   — ПК (Reality + Vision)"
  read -rp "Выбор [1]: " TRANSPORT_CHOICE
  TRANSPORT_CHOICE="${TRANSPORT_CHOICE:-1}"
  case "${TRANSPORT_CHOICE}" in
    2|grpc|GRPC) NETWORK="grpc" ;;
    3|tcp|TCP) NETWORK="tcp" ;;
    *) NETWORK="xhttp" ;;
  esac
else
  echo "  1) tcp"
  echo "  2) xhttp"
  echo "  3) grpc"
  read -rp "Выбор [1]: " TRANSPORT_CHOICE
  TRANSPORT_CHOICE="${TRANSPORT_CHOICE:-1}"
  case "${TRANSPORT_CHOICE}" in
    2|xhttp|XHTTP) NETWORK="xhttp" ;;
    3|grpc|GRPC) NETWORK="grpc" ;;
    *) NETWORK="tcp" ;;
  esac
fi

SECURITY="reality"
CDN=0
CDN_HOST=""
CLIENT_XHTTP_MODE=""
if [[ "${NETWORK}" == "xhttp" || "${NETWORK}" == "grpc" ]]; then
  echo ""
  echo "Шифрование / маскировка:"
  echo "  1) reality — без своего домена (SNI чужого сайта)"
  echo "  2) tls     — свой домен напрямую (Let's Encrypt)"
  echo "  3) tls+cdn — TLS+XHTTP через Cloudflare (IP origin скрыт)"
  read -rp "Выбор [1]: " SEC_CHOICE
  SEC_CHOICE="${SEC_CHOICE:-1}"
  case "${SEC_CHOICE}" in
    2|tls|TLS) SECURITY="tls"; CDN=0 ;;
    3|cdn|CDN|tls+cdn|TLS+CDN)
      SECURITY="tls"
      CDN=1
      if [[ "${NETWORK}" == "grpc" ]]; then
        echo "gRPC через CDN: в Cloudflare включите Network → gRPC = On."
      fi
      ;;
    *) SECURITY="reality"; CDN=0 ;;
  esac
else
  echo "Для tcp используется только Reality (TCP/TLS на мобильном обычно не работает)."
  SECURITY="reality"
fi

XHTTP_PATH=""
XHTTP_MODE="auto"
XHTTP_HOST=""
GRPC_SERVICE_NAME=""
FLOW="xtls-rprx-vision"
if [[ "${NETWORK}" == "xhttp" ]]; then
  FLOW=""
  DEFAULT_PATH="/$(openssl rand -hex 8)"
  read -rp "XHTTP path [${DEFAULT_PATH}]: " XHTTP_PATH
  XHTTP_PATH="${XHTTP_PATH:-${DEFAULT_PATH}}"
  [[ "${XHTTP_PATH}" == /* ]] || XHTTP_PATH="/${XHTTP_PATH}"
  if [[ "${CDN}" == "1" ]]; then
    # Сервер auto принимает все режимы; клиенту через CDN нужен packet-up.
    XHTTP_MODE="auto"
    CLIENT_XHTTP_MODE="packet-up"
    echo "XHTTP mode на сервере: auto; в клиентской ссылке: packet-up (CDN)."
  else
    read -rp "XHTTP mode [auto]: " XHTTP_MODE
    XHTTP_MODE="${XHTTP_MODE:-auto}"
    case "${XHTTP_MODE}" in
      auto|packet-up|stream-up|stream-one) ;;
      *)
        echo "Неизвестный mode: ${XHTTP_MODE}, использую auto"
        XHTTP_MODE="auto"
        ;;
    esac
    CLIENT_XHTTP_MODE="${XHTTP_MODE}"
  fi
elif [[ "${NETWORK}" == "grpc" ]]; then
  FLOW=""
  DEFAULT_SVC="grpc$(openssl rand -hex 4)"
  read -rp "gRPC serviceName [${DEFAULT_SVC}]: " GRPC_SERVICE_NAME
  GRPC_SERVICE_NAME="${GRPC_SERVICE_NAME:-${DEFAULT_SVC}}"
  GRPC_SERVICE_NAME="${GRPC_SERVICE_NAME#/}"
  [[ -n "${GRPC_SERVICE_NAME}" ]] || GRPC_SERVICE_NAME="${DEFAULT_SVC}"
fi

load_nginx_install_env
if [[ "${CDN}" == "1" && "${NGINX_MODE}" == "1" ]]; then
  echo ""
  echo "Nginx+Reality на 443: CDN-домен пропишется в ssl_preread → Xray."
  echo "Клиент ходит на CDN:443; Cloudflare бьёт в origin:443 с вашим SNI."
fi
if [[ "${NGINX_MODE}" == "1" && "${CDN}" != "1" ]]; then
  PORT="${PUBLIC_PORT}"
  LISTEN_ADDR="${XRAY_BIND}"
  LISTEN_PORT="${XRAY_PORT}"
  echo "Режим Nginx: клиенты на порту ${PORT}, Xray слушает ${LISTEN_ADDR}:${LISTEN_PORT}"
elif [[ "${NGINX_MODE}" == "1" && "${CDN}" == "1" ]]; then
  PORT="${PUBLIC_PORT:-443}"
  LISTEN_ADDR="${XRAY_BIND}"
  LISTEN_PORT="${XRAY_PORT}"
  echo "CDN + Nginx: публичный ${PORT}, Xray ${LISTEN_ADDR}:${LISTEN_PORT}"
else
  if [[ "${CDN}" == "1" ]]; then
    echo ""
    echo "Порт origin (тот же, что у клиента; HTTPS-порты CF:"
    echo "  443, 2053, 2083, 2087, 2096, 8443)"
    read -rp "Порт [443]: " PORT
    PORT="${PORT:-443}"
    if ! is_cdn_https_port "${PORT}"; then
      echo "Внимание: ${PORT} Cloudflare Free/Pro может не проксировать."
    fi
  else
    read -rp "Порт Xray [443]: " PORT
    PORT="${PORT:-443}"
  fi
  LISTEN_ADDR="0.0.0.0"
  LISTEN_PORT="${PORT}"
fi

read -rp "UUID клиента (Enter = сгенерировать): " CLIENT_UUID
if [[ -z "${CLIENT_UUID}" ]]; then
  CLIENT_UUID="$(uuidgen | tr '[:upper:]' '[:lower:]')"
fi

DEST=""
SNI=""
EXTRA_SNIS=""
SHORT_ID=""
SHORT_IDS_JSON='""'
SPIDER_X="/"
FINGERPRINT="chrome"
PRIVATE_KEY=""
PUBLIC_KEY=""
TLS_DOMAIN=""
CERT_FILE=""
KEY_FILE=""
CLIENT_ADDRESS=""

SERVER_IP="$(curl -4 -fsS ifconfig.me 2>/dev/null || curl -4 -fsS icanhazip.com 2>/dev/null || hostname -I | awk '{print $1}')"

if [[ "${SECURITY}" == "tls" ]]; then
  echo ""
  if [[ "${CDN}" == "1" ]]; then
    echo "CDN: поддомен с оранжевым облаком Cloudflare (A → IP VPS, Proxied)."
    echo "Рекомендуется отдельный хост, например cdn.example.com / vpn.example.com."
  else
    echo "TLS: нужен домен с A-записью на этот VPS (серое облако / без CDN)."
  fi
  if [[ "${NGINX_MODE}" == "1" && -n "${WEB_DOMAIN:-}" ]]; then
    echo "Сайт уже на ${WEB_DOMAIN}. Для VPN лучше отдельный поддомен."
  fi
  read -rp "Домен для VPN TLS: " TLS_DOMAIN
  if [[ ! "${TLS_DOMAIN}" =~ ^[A-Za-z0-9_]([A-Za-z0-9_.-]{0,61}[A-Za-z0-9_])?(\.[A-Za-z0-9_]([A-Za-z0-9_.-]{0,61}[A-Za-z0-9_])?)+$ ]]; then
    echo "Некорректный домен: ${TLS_DOMAIN}"
    exit 1
  fi
  SNI="${TLS_DOMAIN}"
  CLIENT_ADDRESS="${TLS_DOMAIN}"
  CDN_HOST="${TLS_DOMAIN}"
  if [[ "${NETWORK}" == "xhttp" ]]; then
    XHTTP_HOST="${TLS_DOMAIN}"
  fi

  if [[ "${CDN}" == "1" ]]; then
    echo ""
    echo "Сертификат origin (Cloudflare → VPS):"
    echo "  1) Cloudflare Origin CA (рекомендуется, до 15 лет, без certbot)"
    echo "  2) Уже есть PEM (Let's Encrypt / Origin)"
    read -rp "Выбор [1]: " CERT_CHOICE
    CERT_CHOICE="${CERT_CHOICE:-1}"
    case "${CERT_CHOICE}" in
      2)
        CERT_FILE="/etc/letsencrypt/live/${TLS_DOMAIN}/fullchain.pem"
        KEY_FILE="/etc/letsencrypt/live/${TLS_DOMAIN}/privkey.pem"
        read -rp "Путь к fullchain/origin.pem [${CERT_FILE}]: " CERT_IN
        CERT_FILE="${CERT_IN:-${CERT_FILE}}"
        read -rp "Путь к privkey/origin.key [${KEY_FILE}]: " KEY_IN
        KEY_FILE="${KEY_IN:-${KEY_FILE}}"
        if [[ ! -f "${CERT_FILE}" || ! -f "${KEY_FILE}" ]]; then
          echo "Нужны ${CERT_FILE} и ${KEY_FILE}"
          exit 1
        fi
        ;;
      *)
        if ! install_cdn_origin_cert "${CDN_DEFAULT_CERT}" "${CDN_DEFAULT_KEY}"; then
          exit 1
        fi
        ;;
    esac
  else
    CERT_FILE="/etc/letsencrypt/live/${TLS_DOMAIN}/fullchain.pem"
    KEY_FILE="/etc/letsencrypt/live/${TLS_DOMAIN}/privkey.pem"
    read -rp "Путь к fullchain [${CERT_FILE}]: " CERT_IN
    CERT_FILE="${CERT_IN:-${CERT_FILE}}"
    read -rp "Путь к privkey [${KEY_FILE}]: " KEY_IN
    KEY_FILE="${KEY_IN:-${KEY_FILE}}"

    if [[ ! -f "${CERT_FILE}" || ! -f "${KEY_FILE}" ]]; then
      read -rp "Сертификатов нет. Получить через certbot (webroot /var/www/html)? [Y/n]: " CB
      CB="${CB:-y}"
      if [[ "${CB}" =~ ^[Yy]$ ]]; then
        apt-get install -y certbot
        mkdir -p /var/www/html
        if ! certbot certonly --webroot -w /var/www/html -d "${TLS_DOMAIN}" \
          --non-interactive --agree-tos --register-unsafely-without-email; then
          echo "Certbot не выдал сертификат. Положите файлы вручную и перезапустите generate-config.sh"
          exit 1
        fi
        CERT_FILE="/etc/letsencrypt/live/${TLS_DOMAIN}/fullchain.pem"
        KEY_FILE="/etc/letsencrypt/live/${TLS_DOMAIN}/privkey.pem"
      else
        echo "Нужны ${CERT_FILE} и ${KEY_FILE}"
        exit 1
      fi
    fi
  fi
else
  echo ""
  if [[ "${PROFILE}" == "ru" ]]; then
    echo "SNI/dest из whitelist (сайты доступны в РФ):"
    echo "  1) www.apple.com:443          (рекомендуется)"
    echo "  2) www.bing.com:443"
    echo "  3) gateway.icloud.com:443"
    echo "  4) www.samsung.com:443"
    echo "  5) update.microsoft.com:443   (осторожно на старом Xray)"
    echo "  6) www.microsoft.com:443      (не рекомендуется ≤26.3.x)"
    echo "  7) Свой"
    read -rp "Выбор [1]: " DEST_CHOICE
    DEST_CHOICE="${DEST_CHOICE:-1}"
    case "${DEST_CHOICE}" in
      1) DEST="www.apple.com:443"; SNI="www.apple.com"; EXTRA_SNIS='"apple.com"' ;;
      2) DEST="www.bing.com:443"; SNI="www.bing.com"; EXTRA_SNIS="" ;;
      3) DEST="gateway.icloud.com:443"; SNI="gateway.icloud.com"; EXTRA_SNIS="" ;;
      4) DEST="www.samsung.com:443"; SNI="www.samsung.com"; EXTRA_SNIS="" ;;
      5) DEST="update.microsoft.com:443"; SNI="update.microsoft.com"; EXTRA_SNIS="" ;;
      6) DEST="www.microsoft.com:443"; SNI="www.microsoft.com"; EXTRA_SNIS='"microsoft.com"' ;;
      7)
        read -rp "dest (host:443): " DEST
        SNI="${DEST%%:*}"
        EXTRA_SNIS=""
        ;;
      *) DEST="www.apple.com:443"; SNI="www.apple.com"; EXTRA_SNIS='"apple.com"' ;;
    esac
    SHORT_ID="$(openssl rand -hex 4)"
  else
    echo "Выберите сайт-маскировку (SNI / dest):"
    echo "  1) www.apple.com:443"
    echo "  2) www.cloudflare.com:443"
    echo "  3) www.samsung.com:443"
    echo "  4) www.microsoft.com:443"
    echo "  5) Свой"
    read -rp "Выбор [1]: " DEST_CHOICE
    DEST_CHOICE="${DEST_CHOICE:-1}"
    case "${DEST_CHOICE}" in
      1) DEST="www.apple.com:443"; SNI="www.apple.com"; EXTRA_SNIS="" ;;
      2) DEST="www.cloudflare.com:443"; SNI="www.cloudflare.com"; EXTRA_SNIS="" ;;
      3) DEST="www.samsung.com:443"; SNI="www.samsung.com"; EXTRA_SNIS="" ;;
      4) DEST="www.microsoft.com:443"; SNI="www.microsoft.com"; EXTRA_SNIS="" ;;
      5)
        read -rp "dest (host:443): " DEST
        SNI="${DEST%%:*}"
        EXTRA_SNIS=""
        ;;
      *) DEST="www.apple.com:443"; SNI="www.apple.com"; EXTRA_SNIS="" ;;
    esac
    SHORT_ID="$(openssl rand -hex 8)"
  fi
  SHORT_IDS_JSON="\"${SHORT_ID}\""
  CLIENT_ADDRESS="${SERVER_IP}"

  warn_microsoft_dest "${DEST}"
  check_reality_dest "${DEST}"

  echo "Генерация ключей Reality..."
  parse_reality_keys
  echo "Private key: ${PRIVATE_KEY:0:12}..."
  echo "Public key:  ${PUBLIC_KEY:0:12}..."
fi

mkdir -p "${CONFIG_DIR}"

if [[ -n "${EXTRA_SNIS}" ]]; then
  SERVER_NAMES="\"${SNI}\", ${EXTRA_SNIS}"
else
  SERVER_NAMES="\"${SNI}\""
fi

if [[ "${NETWORK}" == "xhttp" ]]; then
  if [[ -n "${XHTTP_HOST}" ]]; then
    STREAM_NETWORK_JSON="$(cat <<EOF
        "network": "xhttp",
        "xhttpSettings": {
          "path": "${XHTTP_PATH}",
          "host": "${XHTTP_HOST}",
          "mode": "${XHTTP_MODE}"
        },
EOF
)"
  else
    STREAM_NETWORK_JSON="$(cat <<EOF
        "network": "xhttp",
        "xhttpSettings": {
          "path": "${XHTTP_PATH}",
          "mode": "${XHTTP_MODE}"
        },
EOF
)"
  fi
  CLIENT_JSON="$(cat <<EOF
          {
            "id": "${CLIENT_UUID}",
            "flow": ""
          }
EOF
)"
elif [[ "${NETWORK}" == "grpc" ]]; then
  STREAM_NETWORK_JSON="$(cat <<EOF
        "network": "grpc",
        "grpcSettings": {
          "serviceName": "${GRPC_SERVICE_NAME}"
        },
EOF
)"
  CLIENT_JSON="$(cat <<EOF
          {
            "id": "${CLIENT_UUID}",
            "flow": ""
          }
EOF
)"
else
  STREAM_NETWORK_JSON="$(cat <<EOF
        "network": "tcp",
EOF
)"
  CLIENT_JSON="$(cat <<EOF
          {
            "id": "${CLIENT_UUID}",
            "flow": "xtls-rprx-vision"
          }
EOF
)"
fi

if [[ "${SECURITY}" == "tls" ]]; then
  SECURITY_JSON="$(cat <<EOF
        "security": "tls",
        "tlsSettings": {
          "certificates": [
            {
              "certificateFile": "${CERT_FILE}",
              "keyFile": "${KEY_FILE}"
            }
          ],
          "alpn": ["h2", "http/1.1"]
        }
EOF
)"
else
  SECURITY_JSON="$(cat <<EOF
        "security": "reality",
        "realitySettings": {
          "show": false,
          "dest": "${DEST}",
          "xver": 0,
          "serverNames": [
            ${SERVER_NAMES}
          ],
          "privateKey": "${PRIVATE_KEY}",
          "shortIds": [
            ${SHORT_IDS_JSON}
          ],
          "maxTimeDiff": 60000,
          "spiderX": "${SPIDER_X:-/}"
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
      "listen": "${LISTEN_ADDR}",
      "port": ${LISTEN_PORT},
      "protocol": "vless",
      "settings": {
        "clients": [
${CLIENT_JSON}
        ],
        "decryption": "none"
      },
      "streamSettings": {
${STREAM_NETWORK_JSON}
${SECURITY_JSON}
      },
      "sniffing": {
        "enabled": true,
        "destOverride": [
          "http",
          "tls",
          "quic"
        ]
      }
    }
  ],
  "outbounds": [
    {
      "protocol": "freedom",
      "tag": "direct"
    },
    {
      "protocol": "blackhole",
      "tag": "block"
    }
  ]
}
EOF

CLIENT_XHTTP_MODE="${CLIENT_XHTTP_MODE:-${XHTTP_MODE}}"
cat > "${ENV_FILE}" <<EOF
PROFILE=${PROFILE}
SERVER_IP=${SERVER_IP}
CLIENT_ADDRESS=${CLIENT_ADDRESS}
PORT=${PORT}
NGINX_MODE=${NGINX_MODE}
PUBLIC_PORT=${PORT}
XRAY_PORT=${LISTEN_PORT}
UUID=${CLIENT_UUID}
PUBLIC_KEY=${PUBLIC_KEY}
SHORT_ID=${SHORT_ID}
SNI=${SNI}
SECURITY=${SECURITY}
CDN=${CDN}
CDN_HOST=${CDN_HOST}
NETWORK=${NETWORK}
FLOW=${FLOW}
FINGERPRINT=${FINGERPRINT}
SPIDER_X=${SPIDER_X}
XHTTP_PATH=${XHTTP_PATH}
XHTTP_MODE=${XHTTP_MODE}
XHTTP_HOST=${XHTTP_HOST}
CLIENT_XHTTP_MODE=${CLIENT_XHTTP_MODE}
GRPC_SERVICE_NAME=${GRPC_SERVICE_NAME}
TLS_DOMAIN=${TLS_DOMAIN}
CERT_FILE=${CERT_FILE}
KEY_FILE=${KEY_FILE}
EOF

chmod 640 "${CONFIG_FILE}"
chmod 640 "${ENV_FILE}"
fix_xray_permissions

echo ""
echo "Проверка конфига..."
if ! xray run -test -config "${CONFIG_FILE}"; then
  echo ""
  echo "Конфиг невалиден. Сервис не перезапускался."
  exit 1
fi

if [[ "${NGINX_MODE}" == "1" ]]; then
  sni_args=("${SNI}")
  if [[ "${SECURITY}" == "reality" && -n "${EXTRA_SNIS}" ]]; then
    extra_host="${EXTRA_SNIS//\"/}"
    sni_args+=("${extra_host}")
  fi
  if [[ "${SNI}" == "${WEB_DOMAIN}" || "${extra_host:-}" == "${WEB_DOMAIN}" ]]; then
    echo "SNI совпадает с доменом сайта. Этот SNI уйдёт в Xray, сайт по нему открываться не будет."
  fi
  write_reality_snis "${sni_args[@]}"
  write_stream_conf
  nginx -t
  systemctl reload nginx
fi

systemctl daemon-reload
if ! systemctl restart xray; then
  echo ""
  echo "Сервис не запустился. Смотрите:"
  echo "  journalctl -u xray -n 30 --no-pager"
  exit 1
fi
systemctl --no-pager --full status xray || true

SPX_ENC="$(printf '%s' "${SPIDER_X:-/}" | sed 's|/|%2F|g')"
PATH_ENC="$(printf '%s' "${XHTTP_PATH}" | sed 's|/|%2F|g')"
LINK_XHTTP_MODE="${CLIENT_XHTTP_MODE:-${XHTTP_MODE}}"
if [[ "${CDN}" == "1" ]]; then
  TAG_NAME="VLESS-${NETWORK}-cdn"
else
  TAG_NAME="VLESS-${NETWORK}-${SECURITY}"
fi
if [[ "${SECURITY}" == "tls" ]]; then
  if [[ "${NETWORK}" == "xhttp" ]]; then
    if [[ "${CDN}" == "1" && -n "${XHTTP_HOST}" ]]; then
      VLESS_URI="vless://${CLIENT_UUID}@${CLIENT_ADDRESS}:${PORT}?encryption=none&security=tls&sni=${SNI}&fp=${FINGERPRINT}&alpn=h2%2Chttp%2F1.1&type=xhttp&host=${XHTTP_HOST}&path=${PATH_ENC}&mode=${LINK_XHTTP_MODE}#${TAG_NAME}"
    else
      VLESS_URI="vless://${CLIENT_UUID}@${CLIENT_ADDRESS}:${PORT}?encryption=none&security=tls&sni=${SNI}&fp=${FINGERPRINT}&alpn=h2%2Chttp%2F1.1&type=xhttp&path=${PATH_ENC}&mode=${LINK_XHTTP_MODE}#${TAG_NAME}"
    fi
  elif [[ "${NETWORK}" == "grpc" ]]; then
    VLESS_URI="vless://${CLIENT_UUID}@${CLIENT_ADDRESS}:${PORT}?encryption=none&security=tls&sni=${SNI}&fp=${FINGERPRINT}&alpn=h2&type=grpc&serviceName=${GRPC_SERVICE_NAME}&mode=multi#${TAG_NAME}"
  fi
elif [[ "${NETWORK}" == "xhttp" ]]; then
  VLESS_URI="vless://${CLIENT_UUID}@${CLIENT_ADDRESS}:${PORT}?encryption=none&security=reality&sni=${SNI}&fp=${FINGERPRINT}&pbk=${PUBLIC_KEY}&sid=${SHORT_ID}&spx=${SPX_ENC}&type=xhttp&path=${PATH_ENC}&mode=${XHTTP_MODE}#${TAG_NAME}"
elif [[ "${NETWORK}" == "grpc" ]]; then
  VLESS_URI="vless://${CLIENT_UUID}@${CLIENT_ADDRESS}:${PORT}?encryption=none&security=reality&sni=${SNI}&fp=${FINGERPRINT}&pbk=${PUBLIC_KEY}&sid=${SHORT_ID}&spx=${SPX_ENC}&type=grpc&serviceName=${GRPC_SERVICE_NAME}&mode=multi#${TAG_NAME}"
else
  VLESS_URI="vless://${CLIENT_UUID}@${CLIENT_ADDRESS}:${PORT}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${SNI}&fp=${FINGERPRINT}&pbk=${PUBLIC_KEY}&sid=${SHORT_ID}&spx=${SPX_ENC}&type=tcp#${TAG_NAME}"
fi

echo ""
echo "=========================================="
echo " Сервер настроен (профиль: ${PROFILE})"
echo "=========================================="
echo "Address:     ${CLIENT_ADDRESS}"
echo "IP:          ${SERVER_IP}"
echo "Port:        ${PORT}"
echo "UUID:        ${CLIENT_UUID}"
echo "Security:    ${SECURITY}$([[ "${CDN}" == "1" ]] && echo " (CDN)")"
echo "Network:     ${NETWORK}"
echo "SNI:         ${SNI}"
if [[ "${SECURITY}" == "reality" ]]; then
  echo "Public key:  ${PUBLIC_KEY}"
  echo "Short ID:    ${SHORT_ID}"
else
  echo "Cert:        ${CERT_FILE}"
  [[ "${CDN}" == "1" ]] && echo "CDN host:    ${CDN_HOST}"
fi
if [[ "${NETWORK}" == "xhttp" ]]; then
  echo "XHTTP path:  ${XHTTP_PATH}"
  echo "XHTTP mode:  server=${XHTTP_MODE}, client=${LINK_XHTTP_MODE}"
  [[ -n "${XHTTP_HOST}" ]] && echo "XHTTP host:  ${XHTTP_HOST}"
  echo "Flow:        (пусто)"
elif [[ "${NETWORK}" == "grpc" ]]; then
  echo "gRPC service: ${GRPC_SERVICE_NAME}"
  echo "Flow:        (пусто)"
else
  echo "Flow:        xtls-rprx-vision"
fi
echo "Fingerprint: ${FINGERPRINT}"
echo ""
echo "Клиентская ссылка (v2rayN / Nekoray / Hiddify):"
echo "${VLESS_URI}"
echo ""
echo "Параметры: ${ENV_FILE}"
if [[ "${SECURITY}" == "reality" ]]; then
  echo "Внимание: shortId сменился — переимпортируйте ссылки у всех клиентов."
fi
echo "Держите ядро актуальным: sudo bash update-xray.sh"
echo ""
if [[ "${NGINX_MODE}" == "1" ]]; then
  echo "Nginx: 443/tcp. Сайт ${WEB_DOMAIN} → ${WEB_BACKEND}. Xray ${LISTEN_ADDR}:${LISTEN_PORT}."
  if [[ "${SECURITY}" == "tls" ]]; then
    echo "SNI ${SNI} уходит в Xray (TLS). Не используйте тот же домен для сайта."
  fi
else
  echo "Откройте порт ${PORT}/tcp в ufw и панели VPS."
fi

if [[ "${CDN}" == "1" ]]; then
  print_cdn_cloudflare_checklist "${TLS_DOMAIN}" "${PORT}"
fi

if [[ "${PROFILE}" == "ru" ]]; then
  echo ""
  echo "=========================================="
  echo " Рекомендации для клиентов из РФ"
  echo "=========================================="
  case "${CDN}/${NETWORK}/${SECURITY}" in
    1/*/tls)
      echo "1. ${NETWORK}+TLS через CDN — адрес ${CLIENT_ADDRESS}:${PORT}, не IP VPS."
      echo "   Fragment/Vision не включать; mode=packet-up."
      echo "   В routing: домен ${CLIENT_ADDRESS} → proxy; IP origin можно не трогать."
      ;;
    0/tcp/*)
      echo "1. На смартфоне TCP часто режется. Лучше xhttp+reality, xhttp+tls или tls+cdn."
      echo "   Если оставляете tcp: Fragment → tlshello (100-200 / 10-20)."
      ;;
    0/*/tls)
      echo "1. ${NETWORK}+TLS — адрес в клиенте: домен ${CLIENT_ADDRESS}, SNI=${SNI}."
      echo "   Fragment/Vision не включать."
      ;;
    0/grpc/*)
      echo "1. gRPC+Reality — рабочий вариант для смартфона."
      echo "   Fragment/Vision не включать; serviceName только из ссылки."
      ;;
    *)
      echo "1. xhttp+Reality — нормальный выбор для мобильного."
      echo "   Fragment не включать; flow пустой; path/mode только из ссылки."
      ;;
  esac
  echo "2. TUN Mode + fingerprint chrome. IP ${SERVER_IP} (и домен VPN) → direct (кроме CDN-домена)."
  echo "3. Не работает на мобильном: VLESS/TCP/TLS. Рабочие: XHTTP/Reality, XHTTP/TLS, XHTTP/CDN, gRPC/Reality."
  echo "4. Избегайте VPS у Hetzner/DO/OVH. Лучше: TR/KZ/FI и менее известные DC."
  echo "5. Если всё равно «замирает» — мост: bridge-ru.md или CDN: cdn.md"
  echo "6. DPI-тест: https://hyperion-cs.github.io/dpi-checkers/ru/tcp-16-20/"
fi
