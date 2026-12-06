# Xray VLESS-Reality — краткая инструкция

## Требования

- VPS (Linux Ubuntu/Debian), порт **443/tcp** открыт в firewall
- Клиент на Windows: [v2rayN](https://github.com/2dust/v2rayN/releases)

---

## 1. Установка на сервере

```bash
cd /opt/vpn/xray
sudo bash install-server.sh
sudo bash generate-config.sh
```

При установке выбор порта 443:

- **1** — Xray напрямую
- **2** — Nginx: `ssl_preread` на 443, сайт на `127.0.0.1:8443`, Xray на `127.0.0.1:10000`. Клиенты по-прежнему ходят на 443. SNI Reality прописывается в карту Nginx на шаге `generate-config.sh`

В `generate-config.sh`:

- Профиль: **ru**
- Транспорт: **1** tcp или **2** xhttp (см. ниже)
- Порт: **443** (Enter; в режиме Nginx порт не спрашивается)
- SNI: **1** (apple) или другой из списка

Сохраните **vless://** ссылку из вывода.

Если сервис не стартует:

```bash
sudo bash fix-xray.sh
```

### Транспорт: tcp или xhttp

| | tcp | xhttp |
|---|-----|-------|
| Что это | классический VLESS + Reality + Vision | тот же Reality, данные идут как HTTP-запросы |
| Flow | `xtls-rprx-vision` | пусто (не ставить Vision) |
| Доп. вопросы | нет | **path**, **mode** |

**path** — HTTP-путь на сервере, например `/a1b2c3d4`. Должен совпасть в клиенте и на сервере. Скрипт предлагает случайный — обычно достаточно Enter.

**mode** — как XHTTP шлёт данные:

| mode | Когда |
|------|--------|
| `auto` | по умолчанию; сервер принимает любой, клиент выбирает сам |
| `packet-up` | максимальная совместимость (CDN / странные прокси) |
| `stream-up` | длинный streaming POST |
| `stream-one` | один POST туда-обратно; часто с Reality |

Для Reality обычно: path = Enter, mode = `auto`.

Примеры конфигов: `config.server.example.json` (tcp), `config.server.xhttp.example.json` (xhttp).

---

## 2. Клиент (Windows, Мегафон)

1. Импорт ссылки: v2rayN → **Серверы → Импорт из буфера**
2. **TUN Mode** — включить
3. Fingerprint: **chrome**
4. Для **tcp**: **Параметры → Fragment** → `tlshello`, length `100-200`, interval `10-20`
5. Для **xhttp**: Fragment обычно не нужен; в ссылке уже есть `type=xhttp`, `path`, `mode`

Если на мобильном «замирает» через 10–20 сек — нужен RU-мост: `bridge-ru.md`

---

## 3. Управление клиентами

```bash
sudo bash clients.sh list              # список
sudo bash clients.sh add имя           # добавить
sudo bash clients.sh link имя          # ссылка vless://
sudo bash clients.sh remove имя        # удалить
```

---

## 4. Полезные команды

```bash
sudo bash change-port.sh 443          # сменить порт
sudo systemctl status xray             # статус
sudo bash diagnose-xray.sh             # диагностика
sudo journalctl -u xray -n 20          # логи
ss -tlnp | grep 443                   # порт слушается?
```

---

## 4.1 Версия и обновление

```bash
bash version.sh                        # текущая vs актуальная версия
sudo bash update-xray.sh               # обновить до последней
sudo bash update-xray.sh 25.3.6        # установить конкретную версию
sudo bash update-xray.sh force         # переустановить текущую
```

`version.sh` коды выхода: `0` — актуальна, `1` — есть обновление, `2` — не установлен.
`update-xray.sh` обновляет только бинарник, конфиг и сервис сохраняются, при ошибке — автооткат.

---

## 5. Файлы

| Файл | Назначение |
|------|------------|
| `install-server.sh` | Установка Xray (опционально за Nginx) |
| `version.sh` | Проверка текущей и актуальной версии |
| `update-xray.sh` | Обновление бинарника до актуальной версии |
| `generate-config.sh` | Первичная настройка: профиль, tcp/xhttp, SNI |
| `fix-xray.sh` | Исправить ключи и права |
| `clients.sh` | Клиенты: list / add / remove / link |
| `change-port.sh` | Сменить порт (например 443) |
| `config.server.example.json` | Пример inbound tcp + Reality |
| `config.server.xhttp.example.json` | Пример inbound xhttp + Reality |
| `bridge-ru.md` | Мост RU → EU для Мегафон |

Конфиг: `/usr/local/etc/xray/config.json`  
Параметры клиента: `/usr/local/etc/xray/client.env` (`NETWORK`, `XHTTP_PATH`, `XHTTP_MODE`, …)

---

## 6. Параметры подключения

| Параметр | tcp | xhttp |
|----------|-----|-------|
| Протокол | VLESS | VLESS |
| Порт | 443 | 443 |
| Network | `tcp` | `xhttp` |
| Flow | `xtls-rprx-vision` | пусто |
| Path | — | например `/a1b2c3d4` |
| Mode | — | обычно `auto` |
| Security | Reality | Reality |
| Fingerprint | chrome | chrome |

UUID, public key, shortId, SNI, path — из вывода `generate-config.sh` или `clients.sh link`.
