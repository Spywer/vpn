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
- Транспорт (профиль `ru`): **1** xhttp, **2** grpc, **3** tcp
- Для xhttp/grpc — шифрование: **1** reality или **2** tls (свой домен + сертификат)
- Порт: **443** (Enter; в режиме Nginx порт не спрашивается)
- Reality: SNI **1** (apple). TLS: домен VPN и пути к сертификату / certbot

Сохраните **vless://** ссылку из вывода.

Если сервис не стартует:

```bash
sudo bash fix-xray.sh
```

### Транспорт: tcp или xhttp

Практика на мобильных (РФ):

| Комбинация | Смартфон |
|------------|----------|
| VLESS / XHTTP / Reality | работает |
| VLESS / XHTTP / TLS | работает |
| VLESS / gRPC / Reality | работает |
| VLESS / TCP / TLS | **не работает** |
| VLESS / TCP / Reality + Vision | часто режется; нужен Fragment или [мост](bridge-ru.md) |

Как выбрать XHTTP:

1. Транспорт → **1) xhttp**
2. Шифрование → **1) reality** (без домена) или **2) tls** (домен + Let's Encrypt)

| | Reality | TLS |
|---|---------|-----|
| Домен | не нужен | обязателен (лучше отдельный поддомен) |
| Адрес в клиенте | IP VPS | ваш домен |
| SNI | apple и т.п. | ваш домен |
| Сертификат | нет | fullchain + privkey |

В профиле `ru` по умолчанию транспорт **xhttp**, security **reality**.

**path** (xhttp) — например `/a1b2c3d4`. **mode** — обычно `auto`.  
**serviceName** (grpc) — например `grpca1b2c3d4`. Vision не ставить на xhttp/grpc.

Примеры: `config.server.example.json`, `config.server.xhttp.example.json`, `config.server.xhttp-tls.example.json`, `config.server.grpc.example.json`.

---

## 2. Клиент (Windows, Мегафон)

1. Импорт ссылки: v2rayN → **Серверы → Импорт из буфера**
2. **TUN Mode** — включить
3. Fingerprint: **chrome**
4. Routing: **IP сервера (и IP моста) → direct** — иначе TUN зациклит туннель на себя
5. Для **tcp**: **Параметры → Fragment** → `tlshello`, length `100-200`, interval `10-20`
6. Для **xhttp** / **grpc**: Fragment **не** включать; `flow` пустой; `path`/`serviceName` только из ссылки

### Анти-DPI (кратко)

| Ситуация | Что делать |
|----------|------------|
| Смартфон | XHTTP+Reality или gRPC+Reality; не TCP+TLS |
| tcp + РФ | Fragment tlshello; на мобильном лучше xhttp/grpc |
| xhttp / grpc | без Vision; Fragment на них → тихие обрывы |
| TUN петля | IP VPS → direct, выше общего proxy-правила |
| «Замирает» через 15–20 KB | DPI-тест → xhttp/grpc, Fragment или [bridge-ru.md](bridge-ru.md) |
| Ядра | server ≈ client; на сервере: `sudo bash update-xray.sh` |

DPI-тест (VPN выкл.): https://hyperion-cs.github.io/dpi-checkers/ru/tcp-16-20/

Перед массовой раздачей ссылок проверьте один клиент end-to-end.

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
| `config.server.xhttp-tls.example.json` | Пример inbound xhttp + TLS |
| `config.server.grpc.example.json` | Пример inbound gRPC + Reality |
| `bridge-ru.md` | Мост RU → EU для Мегафон |

Конфиг: `/usr/local/etc/xray/config.json`  
Параметры клиента: `/usr/local/etc/xray/client.env` (`NETWORK`, `XHTTP_PATH`, `XHTTP_MODE`, …)

---

## 6. Параметры подключения

| Параметр | tcp+Reality | xhttp+Reality | xhttp+TLS | grpc+Reality |
|----------|-------------|---------------|-----------|--------------|
| Address | IP | IP | домен | IP |
| Flow | Vision | пусто | пусто | пусто |
| Path / serviceName | — | path | path | serviceName |
| Security | reality | reality | tls | reality |
| Ключи Reality | да | да | нет | да |
| Сертификат | нет | нет | Let's Encrypt | нет |

Параметры ссылки — из `generate-config.sh` или `clients.sh link`.
