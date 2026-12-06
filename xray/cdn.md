# TLS + XHTTP через Cloudflare CDN

Схема: клиент → край Cloudflare → ваш VPS (Xray). DPI видит «сайт на CF», IP origin не светится.

```
[Клиент] --TLS 443--> [Cloudflare] --TLS--> [VPS Xray xhttp]
```

Reality через CDN **не** работает. Нужны TLS + XHTTP (или gRPC с Network → gRPC On).

## Автоустановка

На зарубежном VPS:

```bash
sudo bash generate-config.sh
```

- Транспорт → **1) xhttp**
- Шифрование → **3) tls+cdn**
- Домен с оранжевым облаком (например `cdn.example.com`)
- Сертификат → **1) Cloudflare Origin CA**

Скрипт положит cert в `/usr/local/etc/xray/cert/origin.pem` (+ `.key`) и выдаст `vless://` с `mode=packet-up` и `host=`.

## Cloudflare (чеклист)

1. Домен на NS Cloudflare.
2. DNS: **A** `cdn` → IP VPS, **Proxied** (оранжевое).
3. SSL/TLS → Overview → **Full (strict)**.
4. SSL/TLS → Origin Server → **Create Certificate** → PEM на VPS.
5. Клиент подключается к **домену:порт**, не к IP VPS.
6. Порт клиента = порт origin. CF Free/Pro: `443`, `2053`, `2083`, `2087`, `2096`, `8443`.

## Клиент

- Импорт ссылки из `generate-config.sh` / `clients.sh link`
- Fragment и Vision **выкл.**
- XHTTP mode: **packet-up**
- TUN: IP origin → direct (на всякий); трафик идёт на CF

## Если 443 занят Reality/Nginx

В `generate-config` без Nginx-режима выберите другой HTTPS-порт CF (например `8443`).  
С Nginx stream: CDN-домен прописывается в `ssl_preread` → Xray на `127.0.0.1:10000` — клиент остаётся на `:443`.

## Мост RU → CDN

На RU: `install-bridge.sh`, зарубежный hop = TLS + xhttp, адрес = CDN-домен, mode `packet-up`, host = тот же домен.
