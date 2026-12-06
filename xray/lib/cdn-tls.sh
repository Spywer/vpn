#!/usr/bin/env bash
# TLS+XHTTP через CDN (Cloudflare). Подключается из generate-config.sh.

CDN_CERT_DIR="${XRAY_CONFIG_DIR:-/usr/local/etc/xray}/cert"
CDN_DEFAULT_CERT="${CDN_CERT_DIR}/origin.pem"
CDN_DEFAULT_KEY="${CDN_CERT_DIR}/origin.key"

# Порты HTTPS, которые Cloudflare проксирует на origin (Free/Pro).
CDN_CF_HTTPS_PORTS=(443 2053 2083 2087 2096 8443)

is_cdn_https_port() {
  local p="$1" x
  for x in "${CDN_CF_HTTPS_PORTS[@]}"; do
    [[ "${p}" == "${x}" ]] && return 0
  done
  return 1
}

install_cdn_origin_cert() {
  local cert_file="$1"
  local key_file="$2"
  mkdir -p "$(dirname "${cert_file}")"
  if [[ ! -f "${cert_file}" || ! -f "${key_file}" ]]; then
    echo ""
    echo "Положите Cloudflare Origin Certificate на сервер:"
    echo "  SSL/TLS → Origin Server → Create Certificate"
    echo "  Сертификат → ${cert_file}"
    echo "  Private Key → ${key_file}"
    echo ""
    read -rp "Путь к origin.pem [${cert_file}]: " c_in
    cert_file="${c_in:-${cert_file}}"
    read -rp "Путь к origin.key [${key_file}]: " k_in
    key_file="${k_in:-${key_file}}"
  fi
  if [[ ! -f "${cert_file}" || ! -f "${key_file}" ]]; then
    echo "Файлы сертификата не найдены: ${cert_file} / ${key_file}"
    return 1
  fi
  if ! openssl x509 -in "${cert_file}" -noout -subject >/dev/null 2>&1; then
    echo "Не похоже на PEM-сертификат: ${cert_file}"
    return 1
  fi
  chmod 644 "${cert_file}"
  chmod 640 "${key_file}"
  CERT_FILE="${cert_file}"
  KEY_FILE="${key_file}"
  return 0
}

print_cdn_cloudflare_checklist() {
  local domain="$1"
  local port="$2"
  echo ""
  echo "=========================================="
  echo " Cloudflare (сделайте до проверки клиента)"
  echo "=========================================="
  echo "1. DNS: A ${domain} → IP VPS, Proxy status = Proxied (оранжевое облако)."
  echo "2. SSL/TLS → Overview → Full (strict)."
  echo "3. SSL/TLS → Origin Server → Origin Certificate на VPS (уже в конфиге)."
  echo "4. Клиент ходит на ${domain}:${port} (не на IP origin)."
  if [[ "${port}" != "443" ]]; then
    echo "5. Порт ${port} — один из HTTPS-портов CF: 443, 2053, 2083, 2087, 2096, 8443."
  fi
  echo "6. Reality через CDN не работает — только TLS + XHTTP (или gRPC с Network→gRPC On)."
  echo "7. Режим клиента XHTTP: packet-up (в ссылке уже так)."
}
