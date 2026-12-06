# Мост RU → зарубежный сервер (максимальная устойчивость в РФ)

## Зачем

С 2025 года ТСПУ на мобильных и части домашних провайдеров «замораживает» TCP-сессии
к зарубежным IP после ~16–20 KB данных в одном соединении. Reality это не обходит сам по себе.

**Схема:** клиент в РФ → VPS в РФ (мост) → ваш Xray за рубежом.

ТСПУ обычно не режет трафик между клиентом и российским IP так агрессивно.

```
[Вы, Windows] --VLESS-Reality--> [VPS RU] --VLESS-Reality--> [VPS EU]
```

## Чеклист (обязательно)

1. На **мосте** и на **зарубежном** узле — **разные** Reality-ключи (`privateKey` / publicKey / shortId). Не копировать одну пару на оба сервера.
2. Клиент в v2rayN подключается **только к IP моста (RU)**, не к EU напрямую.
3. В routing клиента: IP моста → **direct** (иначе TUN зациклит туннель).
4. dest/SNI маскировки — `www.apple.com` (не `www.microsoft.com` на Xray ≤26.3.x).
5. После смены ключей/sid — переимпорт ссылок у всех клиентов.

## 1. Зарубежный сервер (уже есть)

`generate-config.sh` с профилем `ru`, порт 443, dest apple.
Сохраните UUID, public key, shortId, SNI, network (tcp или xhttp) — они пойдут в **outbound** моста.

## 2. Российский VPS (мост)

Минимальный тариф (1 vCPU, 512 MB), IP в РФ (Timeweb, Selectel, VDSina).

### Автоустановка

На RU VPS скопируйте каталог `xray/` и запустите:

```bash
cd /opt/vpn/xray
sudo bash install-bridge.sh
```

Скрипт:
- поставит Xray (если ещё нет);
- спросит параметры **зарубежного** hop (из `client.env` / `clients.sh link` на EU);
- создаст **свои** Reality-ключи для inbound моста;
- выдаст `vless://` ссылку на **RU IP**.

Inbound по умолчанию — xhttp+Reality (для смартфона). Outbound подстраивается под tcp/xhttp/grpc и reality/tls EU.

### Вручную

На мосте: отдельный `xray x25519` → свои ключи. Inbound для клиентов + outbound на EU.

### Пример: tcp + Reality на обоих hops

`/usr/local/etc/xray/config.json` на мосте:

```json
{
  "inbounds": [
    {
      "listen": "0.0.0.0",
      "port": 443,
      "protocol": "vless",
      "settings": {
        "clients": [{ "id": "UUID-ДЛЯ-КЛИЕНТОВ", "flow": "xtls-rprx-vision" }],
        "decryption": "none"
      },
      "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
          "dest": "www.apple.com:443",
          "serverNames": ["www.apple.com", "apple.com"],
          "privateKey": "PRIVATE-KEY-МОСТА",
          "shortIds": ["abcd1234"]
        }
      },
      "tag": "from-clients"
    }
  ],
  "outbounds": [
    {
      "protocol": "vless",
      "settings": {
        "vnext": [{
          "address": "IP-ЗАРУБЕЖНОГО-VPS",
          "port": 443,
          "users": [{ "id": "UUID-ЗАРУБЕЖНОГО", "encryption": "none", "flow": "xtls-rprx-vision" }]
        }]
      },
      "streamSettings": {
        "network": "tcp",
        "security": "reality",
        "realitySettings": {
          "fingerprint": "chrome",
          "serverName": "www.apple.com",
          "publicKey": "PUBLIC-KEY-ЗАРУБЕЖНОГО",
          "shortId": "SHORT-ID-ЗАРУБЕЖНОГО",
          "spiderX": "/"
        }
      },
      "tag": "to-foreign"
    },
    { "protocol": "freedom", "tag": "direct" }
  ],
  "routing": {
    "rules": [
      { "type": "field", "inboundTag": ["from-clients"], "outboundTag": "to-foreign" }
    ]
  }
}
```

### Вариант: xhttp на зарубежном hop

Если EU настроен с `network: xhttp`, outbound моста:

- `flow` у пользователя outbound — **пустая строка** (не Vision)
- `streamSettings.network` = `xhttp`
- `xhttpSettings.path` / `mode` — как на EU (`auto` и path из `client.env`)

Если EU за CDN (`tls+cdn`): адрес = CDN-домен, `security=tls`, mode `packet-up`, `host` = тот же домен. См. [cdn.md](cdn.md).

Inbound моста для клиентов можно оставить tcp+Vision или тоже xhttp — главное не смешивать Vision с xhttp на одном hop.

## 3. Клиент (Windows)

1. Импорт ссылки **моста** (ключи/SNI inbound A).
2. Адрес = IP RU, не EU.
3. TUN: IP моста → direct.
4. Fragment — только если inbound моста **tcp**; на xhttp не включать Fragment и не ставить Vision.

## 4. Выбор VPS

| Роль | Рекомендация |
|------|----------------|
| Зарубежный | Не Hetzner/DO/OVH если режут ASN; Турция, KZ, FI, AE |
| Мост RU | Недорогой RU VPS |

## 5. Проверка лимита провайдера

Отключите VPN: https://hyperion-cs.github.io/dpi-checkers/ru/tcp-16-20/

Если тест красный — мост или Fragment (tcp) обязательны.
