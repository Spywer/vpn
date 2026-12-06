#!/usr/bin/env bash
# Диагностика Xray — запуск: sudo bash diagnose-xray.sh

CONFIG="/usr/local/etc/xray/config.json"
ENV_FILE="/usr/local/etc/xray/client.env"
INSTALL_ENV="/usr/local/etc/xray/install.env"

check_ntp() {
  echo "=== Время / NTP ==="
  date -u '+UTC: %Y-%m-%d %H:%M:%S'
  if command -v timedatectl >/dev/null 2>&1; then
    timedatectl | grep -E 'Local time|Universal time|System clock synchronized|NTP service' || timedatectl
    if timedatectl 2>/dev/null | grep -qi 'System clock synchronized: no'; then
      echo "Внимание: часы не синхронизированы — Reality может отдавать real certificate."
      echo "  apt-get install -y systemd-timesyncd && timedatectl set-ntp true"
    fi
    return 0
  fi
  if command -v chronyc >/dev/null 2>&1; then
    chronyc tracking 2>&1 | head -15
    return 0
  fi
  if command -v ntpq >/dev/null 2>&1; then
    ntpq -p 2>&1 | head -15
    return 0
  fi
  echo "NTP-утилиты не найдены (timedatectl/chronyc/ntpq). Проверьте время вручную."
}

echo "=== Xray binary ==="
command -v xray && xray version | head -1 || echo "xray не найден в PATH"
XRAY_VER="$(xray version 2>/dev/null | head -1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)"

echo ""
echo "=== systemd ==="
systemctl status xray --no-pager -l 2>&1 | head -20

echo ""
echo "=== Последние логи ==="
journalctl -u xray -n 25 --no-pager 2>&1

echo ""
check_ntp

echo ""
echo "=== Конфиг ==="
if [[ -f "${CONFIG}" ]]; then
  ls -la "${CONFIG}"
  echo ""
  xray run -test -config "${CONFIG}" 2>&1 || true
else
  echo "Файл ${CONFIG} не найден — запустите generate-config.sh"
fi

NGINX_MODE=0
PUBLIC_PORT=443
XRAY_PORT=""
WEB_TLS_ADDR=""
if [[ -f "${INSTALL_ENV}" ]]; then
  # shellcheck disable=SC1090
  source "${INSTALL_ENV}"
fi

echo ""
echo "=== Reality из config.json ==="
if [[ -f "${CONFIG}" ]] && command -v jq >/dev/null 2>&1; then
  DEST="$(jq -r '.inbounds[] | select(.protocol=="vless") | .streamSettings.realitySettings.dest // empty' "${CONFIG}" | head -1)"
  SNI_LIST="$(jq -r '.inbounds[] | select(.protocol=="vless") | .streamSettings.realitySettings.serverNames // [] | join(", ")' "${CONFIG}" | head -1)"
  NETWORK="$(jq -r '.inbounds[] | select(.protocol=="vless") | .streamSettings.network // "tcp"' "${CONFIG}" | head -1)"
  LISTEN="$(jq -r '.inbounds[] | select(.protocol=="vless") | "\(.listen // "0.0.0.0"):\(.port)"' "${CONFIG}" | head -1)"
  SHORT_IDS="$(jq -r '.inbounds[] | select(.protocol=="vless") | .streamSettings.realitySettings.shortIds // [] | map(if .=="" then "(empty)" else . end) | join(", ")' "${CONFIG}" | head -1)"
  XHTTP_PATH="$(jq -r '.inbounds[] | select(.protocol=="vless") | .streamSettings.xhttpSettings.path // empty' "${CONFIG}" | head -1)"
  XHTTP_HOST="$(jq -r '.inbounds[] | select(.protocol=="vless") | .streamSettings.xhttpSettings.host // empty' "${CONFIG}" | head -1)"
  SEC="$(jq -r '.inbounds[] | select(.protocol=="vless") | .streamSettings.security // "reality"' "${CONFIG}" | head -1)"
  GRPC_SVC="$(jq -r '.inbounds[] | select(.protocol=="vless") | .streamSettings.grpcSettings.serviceName // empty' "${CONFIG}" | head -1)"
  echo "listen:    ${LISTEN}"
  echo "network:   ${NETWORK}"
  echo "security:  ${SEC}"
  echo "dest:      ${DEST}"
  echo "serverNames: ${SNI_LIST}"
  echo "shortIds:  ${SHORT_IDS}"
  [[ -n "${XHTTP_PATH}" ]] && echo "xhttp path: ${XHTTP_PATH}"
  [[ -n "${XHTTP_HOST}" ]] && echo "xhttp host: ${XHTTP_HOST}"
  [[ -n "${GRPC_SVC}" ]] && echo "grpc serviceName: ${GRPC_SVC}"
  if [[ -f "${ENV_FILE}" ]]; then
    # shellcheck disable=SC1090
    source "${ENV_FILE}"
    [[ "${CDN:-0}" == "1" ]] && echo "CDN:       yes (${CDN_HOST:-${TLS_DOMAIN:-}})"
  fi

  if [[ "${SHORT_IDS}" == *"(empty)"* ]]; then
    echo "Внимание: в shortIds есть пустой sid — лучше один явный shortId."
  fi
  if [[ "${DEST}" == *microsoft.com* ]]; then
    echo "Внимание: dest=${DEST}. На Xray ≤26.3.x часто ломает Reality (cert >8192)."
    if [[ -n "${XRAY_VER}" ]]; then
      echo "  Текущая версия: ${XRAY_VER}. Рекомендуется apple + sudo bash update-xray.sh"
    fi
  fi

  if [[ -n "${DEST}" ]]; then
    host="${DEST%%:*}"
    port="${DEST##*:}"
    [[ "${port}" == "${host}" ]] && port="443"
    echo ""
    echo "=== Ping dest ${host}:${port} ==="
    if command -v timeout >/dev/null 2>&1; then
      timeout 5 xray tls ping "${host}" "${port}" 2>&1 | head -20 || \
        timeout 5 openssl s_client -connect "${host}:${port}" -servername "${host}" </dev/null 2>&1 | head -15 || \
        echo "dest не ответил за 5с"
    else
      openssl s_client -connect "${host}:${port}" -servername "${host}" </dev/null 2>&1 | head -15 || true
    fi
  fi
elif [[ -f "${CONFIG}" ]]; then
  echo "jq не установлен — ставьте: apt-get install -y jq"
  grep -E 'privateKey|shortIds|"dest"|"network"' "${CONFIG}" | head -10
fi

echo ""
echo "=== Порты (ss) ==="
ss -tulpn 2>/dev/null | grep -E ':(443|10000|8443)\b' || ss -tlnp | grep -E ':(443|10000|8443)\b' || echo "443/10000/8443 не слушаются"

echo ""
echo "=== install.env vs факт ==="
echo "NGINX_MODE=${NGINX_MODE:-0} PUBLIC_PORT=${PUBLIC_PORT:-} XRAY_PORT=${XRAY_PORT:-} WEB_TLS_ADDR=${WEB_TLS_ADDR:-}"
if [[ "${NGINX_MODE:-0}" == "1" ]]; then
  if ss -tlnp 2>/dev/null | grep -qE '[:.]443\b.*nginx'; then
    echo "443: nginx OK"
  else
    echo "Внимание: NGINX_MODE=1, но nginx не виден на 443"
  fi
  if [[ -n "${XRAY_PORT:-}" ]]; then
    if ss -tlnp 2>/dev/null | grep -qE "[:.]${XRAY_PORT}\\b.*xray"; then
      echo "Xray на ${XRAY_PORT}: OK"
    else
      echo "Внимание: Xray не слушает ${XRAY_PORT}"
    fi
  fi
  echo ""
  echo "=== Nginx ==="
  if command -v nginx >/dev/null 2>&1; then
    systemctl is-active nginx 2>&1 || true
    nginx -t 2>&1 || true
    if [[ -f /etc/nginx/nginx.conf ]] && grep -q 'BEGIN XRAY REALITY STREAM\|ssl_preread' /etc/nginx/nginx.conf; then
      echo "stream/ssl_preread: найден в nginx.conf"
      grep -E 'ssl_preread|vpn|web;|microsoft|apple|server_name' /etc/nginx/nginx.conf /etc/nginx/conf.d/*.conf 2>/dev/null | head -30 || true
    fi
  else
    echo "nginx не установлен, а NGINX_MODE=1"
  fi
fi

if [[ -f "${ENV_FILE}" ]]; then
  echo ""
  echo "=== client.env (без секретов целиком) ==="
  grep -E '^(PROFILE|SERVER_IP|PORT|NETWORK|SNI|XHTTP_|NGINX_|FLOW|FINGERPRINT)=' "${ENV_FILE}" 2>/dev/null || true
fi
