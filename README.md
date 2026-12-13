# Kontur

![Kontur — Zapret, Telegram and Auto-Repair for macOS](docs/kontur-cover.png)

[**Скачать DMG**](../../releases/latest) · [English](#english) · [Что нового](CHANGELOG.md)

**macOS 13+ · Apple Silicon · MIT**

**Kontur (`0.6.15`)** — нативное приложение для строки меню macOS (Apple Silicon, светлая и тёмная тема macOS), управляющее локальными прокси **Zapret (SOCKS5)** и **TG WS Proxy (MTProto)** со встроенной системой **Автопочинки**.

## Что умеет Kontur

- **Zapret (`tpws` v72.13)** — локальный SOCKS5-прокси на `127.0.0.1:10880` (при занятости порта автоматически подбирает свободный `10880–10950`). Перебирает до 6 стратегий обхода DPI и в реальном времени показывает индикаторы доступности **YouTube**, **Медиа** и **Discord**.
- **TG WS Proxy (`v1.12.0`)** — встроенный MTProto WebSocket-прокси на `127.0.0.1:11443` со своим Python 3.12 рантаймом, проверкой TLS-сертификатов, контролем **DC2** и быстрым подключением в проверенный клиент Telegram (`TG ↗`).
- **Автопочинка** — автоматически выявляет первопричины сбоев (активный VPN, чужой системный прокси macOS, зависший или битый бэкап маршрута, занятые порты, зависшие дочерние процессы, повреждённый `telegram.key`, отсутствие интернета, блокировка фоновой службы), проактивно предлагает починить проблему прямо в меню и проверяет результат после исправления.
- **Автозапуск Zapret** — при установке разреши фоновую службу Kontur. Для обычного входа с той же сборкой повторное подтверждение не требуется, если служба доступна. При смене подписи настройку нужно подтвердить заново. Прямой режим требует разрешения macOS.

## Установка из DMG

1. В [Releases](../../releases/latest) скачай `Kontur-0.6.15.dmg`. Сверь контрольную сумму с файлом `Kontur-0.6.15.sha256` из того же релиза.
2. Открой образ `.dmg` и перетащи **`Kontur.app`** в папку **`Программы` (`Applications`)**.
3. Запусти **Kontur** из «Программ». Значок появится в строке меню.

   Сборка подписана локально. Если macOS остановит запуск, открой **Системные настройки → Конфиденциальность и безопасность → Открыть всё равно**. Также можно [собрать приложение из исходников](#build--package-locally).

## Как пользоваться

1. Открой Kontur из строки меню. Включи **Zapret**, чтобы использовать локальный SOCKS5 в приложениях, которые учитывают системные настройки прокси. Если требуется разрешение macOS, Kontur покажет кнопку «Разрешить…» в меню.
2. Для Telegram включи **TG WS Proxy** и нажми **TG ↗**. Подтверди подключение к прокси в Telegram Desktop.
3. Если что-то перестало работать, открой **Починка**. Kontur покажет результаты диагностики и предложит подходящие действия.

Настройки, ключ Telegram-прокси и журнал диагностики хранятся на твоём Mac. Проверки доступности обращаются к внешним сервисам, а прокси передают трафик подключённых клиентов. [Политика конфиденциальности](PRIVACY.md)

## Полное удаление

1. Выключи **Zapret** и **TG WS Proxy**, чтобы Kontur вернул прежние сетевые параметры macOS.
2. В **Настройках** Kontur отключи автозапуск и при необходимости сними регистрацию сетевой службы.
3. Закрой Kontur и удали `/Applications/Kontur.app` в Корзину.

[Лицензия MIT](LICENSE) · [Политика конфиденциальности](PRIVACY.md) · [Условия использования](TERMS.md) · [Безопасность](SECURITY.md) · [Сторонние компоненты](THIRD_PARTY.md) · [История версий](CHANGELOG.md).

---

## English

Kontur (`0.6.15`) runs in the macOS menu bar, adapts automatically to macOS Light and Dark appearance, and manages two loopback (`127.0.0.1`) proxies:

- **Zapret (`tpws` v72.13)** — local SOCKS5 proxy on `127.0.0.1:10880` (with automatic free-port fallback `10880–10950` if another app uses a port). Tests 6 ordered DPI-bypass profiles and displays per-target status pills for **YouTube**, **YT Media**, and **Discord**.
- **TG WS Proxy (`v1.12.0`)** — bundled Python 3.12 MTProto-over-WebSocket proxy on `127.0.0.1:11443` with TLS verification patches, live **DC2** health check, and 1-click verified Telegram invitation link (`TG ↗`).
- **Auto-Repair («Автопочинка»)** — detects root-cause failures (active VPN tunnels, conflicting macOS proxies, stale/corrupted backups, busy ports, orphaned child processes, corrupted `telegram.key`, missing permissions, blocked background service, offline network, or failed profiles), proactively offers *"Try to fix?"* in the popover, and runs guided/automatic fixes with live verification.
- **Zapret at login** — approve the network service during setup. Normal logins with the same build use the available service without another prompt. A changed signing hash requires fresh approval. Direct mode uses macOS authorization.

### Install from DMG (GitHub Release)

1. Download `Kontur-0.6.15.dmg` from [Releases](../../releases/latest) and verify it against the `Kontur-0.6.15.sha256` file in the same release.
2. Open the DMG and drag **`Kontur.app`** into **`Applications`**.
3. Open **Kontur** from Applications.
   - *Ad-hoc signature note*: Until signed with an Apple Developer ID and notarized, macOS Gatekeeper may warn on first launch of a downloaded DMG (`"Kontur cannot be verified"` → **System Settings → Privacy & Security → Open Anyway**, or inspect source and build locally below).
4. Toggle **Zapret** and/or **TG WS Proxy**. If an issue occurs, click **Fix / Починить** or open **Repair / Починка** from the bottom dock.

### Build & Package Locally

Requirements: Apple Silicon (`arm64`), macOS 13+, Xcode Command Line Tools (`swiftc` / Swift 6), Python 3 (`uv` or pre-bundled runtime).

```sh
Scripts/build.sh
Scripts/package-dmg.sh
```

Outputs are written to `dist/Kontur.app` and `dist/Kontur-<version>.dmg`. All 8 automated test suites run during `Scripts/build.sh`, including `Scripts/test-auto-repair.swift` and `Scripts/smoke-proxies.py`.

### Clean Uninstall

1. Turn off **Zapret** and **TG WS Proxy** so Kontur restores your network SOCKS5 configuration.
2. Open **Kontur → Settings**, unregister the network service (if registered), and disable **Open Kontur at Login**.
3. Quit Kontur and move `/Applications/Kontur.app` to Trash.

[MIT License](LICENSE) · [Privacy](PRIVACY.md) · [Terms](TERMS.md) · [Security](SECURITY.md) · [Third-party notices](THIRD_PARTY.md) · [Release verification](RELEASE.md)
