# Changelog

[Русский](#русский)

## English

### 0.6.17

- Fixed Zapret getting stuck on “Stopping” when disconnected from a VPN while waiting for the network.
- Fixed a cancelled restart when requesting network access from Repair.

### 0.6.16

- Fixed first-run Zapret setup on downloaded DMG builds: Touch ID network service approval now runs immediately before profile selection, strips `com.apple.quarantine` when installing the helper and app bundle, and falls back to Direct Mode if daemon setup fails.
- Fixed Auto-Repair network service setup so fresh Macs install the helper directly instead of silently closing the menu, without skipping VPN/proxy/port repairs.
- Hardened security and updates: embedded the network helper SHA-256 into the app binary, verified bundle signatures before elevation, validated `KonturUpdatePublicKey` and `CDHash` in the updater, and prevented update rollback timeouts.
- Improved reliability across sleep, VPN, and non-primary interfaces, fixed Direct Mode Touch ID retry and UI recovery, added official Telegram Desktop (`org.telegram.desktop`) support, and hardened Telegram key startup checks.

### 0.6.15

- Reduced disk usage by compacting the bundled Python library and stripping local symbols. Precompiled modules speed up Telegram startup.
- The menu loads on demand. Idle diagnostics skip unchanged states.

- Separated the system routing job from the legacy registration. Repair checks whether launchd has loaded it. Failed migrations restore the previous files.

### 0.6.14

- Metro shows Zapret and Telegram on independent lines with service checks at each stop.
- Redesigned diagnostics, settings and activity. Reduced animation work while the menu is idle.
- Improved connection recovery after sleep and VPN changes. Added regression checks for automatic repair.

### 0.6.13

- Added a one-time Touch ID network service setup (`local.kontur.network` LaunchDaemon pinned to Kontur's exact client CDHash): confirm once after installation and Kontur never asks for Touch ID again, automatically restoring macOS SOCKS5 even on crash, quit, or reboot.
- Fixed internet loss after Mac sleep/wake and restart: Kontur waits for Wi-Fi reconnection on wake, keeps the local Zapret listener alive whenever macOS SOCKS5 is still configured, and reuses the existing route on the same port.
- Live VPN status detection: shows a clear notice while VPN is active (without falsely flagging a broken system) and automatically clears it back to inactive as soon as VPN is turned off.

### 0.6.12

- Updated the bundled OpenSSL versions used by Python and cryptography, and removed/blocked unused XML/Expat and SQLite modules in the Telegram proxy runtime.
- Hardened the Telegram proxy and updater: prevented TLS-to-HTTP fallback in Cloudflare worker connections, enforced HTTPS-only redirects, bounded handshake headers and splitter buffers, and isolated relay list fetches from system SOCKS5 proxies.
- Fixed Auto-Repair interactive authorization in Direct Mode (Touch ID) and improved process teardown speed.
- Reduced idle RAM, CPU, and battery usage: released menu bar UI resources when closed, replaced periodic Python probe launches with a native Swift MTProto check, switched Zapret route monitoring to event-driven macOS notifications, and trimmed idle Telegram proxy connection pools.

### 0.6.11

- Removed the privileged network executables. Zapret uses standard macOS authorization for network changes.
- Limited update download size and included DMG and source checksums in the signed release manifest.
- Refused symbolic links in all public source packaging paths.

### 0.6.10

- Zapret opens macOS network service approval on first setup and starts when approval is granted.

### 0.6.9

- Prevented an automatic update from hanging while Kontur shuts down a running proxy.

### 0.6.8

- Enabled automatic updates from signed GitHub releases. Install this build from the DMG once to enable the update channel.

### 0.6.7 (2026-12-05)

- Auto-Repair waits for macOS to release the VPN route, checks the network again, and restores SOCKS settings before restarting Zapret.
- Repair progress stays available when switching to the VPN app. If macOS needs permission or the tunnel is still active, Kontur reports the blocking step.
- Process cleanup checks the executable path before stopping a stale process.

### 0.6.6 (2026-12-03)

- Added update settings, automatic checks for signed Kontur releases, rollback on startup failure, and release notes in the menu bar.
- Added scheduled upstream checks and candidate builds for Zapret and TG WS Proxy.

### 0.6.5 (2026-12-01)

- Auto-Repair opens on its own screen from the Kontur menu bar, with diagnostics and repair progress kept there.

### 0.6.4 (2026-12-01)

- Made the menu background less transparent and more consistent across the dashboard and settings.

### 0.6.3 (2026-12-01)

- The popover dismisses on outside clicks, when changing macOS Spaces, and when its menu bar icon moves.

### 0.6.2 (2026-12-01)

- Settings and Activity now open inside the Kontur menu on the current macOS desktop.
- Starting Kontur and toggling Zapret no longer request interactive authorization automatically. If macOS requires permission, Kontur offers a separate confirmation action.
- If macOS still routes traffic through Zapret during shutdown, Kontur keeps the local listener available while the route is restored.

### 0.6.1 (2026-11-30)
- **Active Space Window Fix**: Clicking **Repair**, **Settings**, or **Zapret Setup** now always presents the window on the currently active macOS Desktop / Space instead of jumping to another Desktop.
- **GitHub & Release Polish**: Added MIT `LICENSE`, expanded `PRIVACY.md`, `TERMS.md`, `SECURITY.md`, `.gitignore`, volume icon integration in `Scripts/package-dmg.sh`, and verified DMG + source release artifacts.

### 0.6.0 (2026-11-30)
- **Proactive Auto-Repair («Автопочинка»)**: Added diagnostic analyzer (`RepairAnalyzer`), live system inspector (`lsof`, `ps`, `scutil`, direct `--noproxy *` connectivity check, active VPN app detection), proactive *"Try to fix?"* popover banner, per-card quick fix triggers, and a dedicated Repair panel with step-by-step live status and explicit opt-in handling for occupied ports.

### 0.5.9 (2026-11-30)
- Moved Zapret default port from `10808` to `10880` with automatic free-port fallback (`10880–10950`) to prevent collisions with local VPN cores (`10808`/`10809`).
- Prevented title wrapping on `TG WS Proxy` inside the 348pt popover.

### 0.5.7 – 0.5.8 (2026-11-30)
- Introduced Kontur's original minimalist Split-K vector brand mark and app icon.
- Redesigned menu bar popover (**«Пульс»**) with automatic macOS Light & Dark theme support and smooth CoreAnimation status indicators.

### 0.5.4 – 0.5.6 (2026-11-30)
- Added automatic Direct Mode (Touch ID) fallback when ad-hoc `SMAppService` daemons encounter macOS Launch Constraints.
- Fixed pipe-EOF deadlock in `ProxyCheck`, off-main-actor `SCPreferences` locking, non-blocking route release teardown, and 6 ordered Zapret strategies with strict real-endpoint checks (`YouTube`, `YT Media`, `Discord`).

---

## Русский

### 0.6.17

- Исправили зависание Zapret на «Остановке» при отключении VPN во время ожидания сети.
- Исправили повторный запуск Zapret при настройке сетевого доступа из «Починки».

### 0.6.16

- Исправлен первый запуск Zapret из скачанного DMG: запрос Touch ID для сетевой службы открывается сразу до подбора профилей, при установке снимается `com.apple.quarantine`, а при сбое службы выполняется откат в прямой режим.
- Исправлена «Починка» на новых Mac: установка сетевой службы запускается напрямую из починки, не закрывает меню впустую и не пропускает исправление прокси, портов и VPN.
- Усилена безопасность и автообновление: SHA-256 сетевого демона вшит в бинарник Kontur, добавлена проверка подписи бандла перед повышением прав, проверка `KonturUpdatePublicKey` и `CDHash` в апдейтере и защита от ложного отката обновлений.
- Повышена стабильность при сне, смене сети и работе в прямом режиме, добавлена поддержка официального Telegram Desktop (`org.telegram.desktop`) и строгая проверка ключа Telegram при запуске.

### 0.6.15

- Уменьшили размер приложения и ускорили запуск прокси Telegram. Стандартную библиотеку Python упаковали в архив и заранее скомпилировали модули.
- Интерфейс меню загружается при первом открытии. Фоновая диагностика пропускает повторные события с тем же состоянием.

- Сетевая служба получила отдельное имя в launchd. «Починка» проверяет её загрузку. При ошибке переноса установщик восстанавливает прежние файлы.

### 0.6.14

- Новая схема Metro показывает Zapret и Telegram на отдельных линиях. На станциях видны результаты проверок YouTube, Media, Discord и Telegram DC2.
- Обновили диагностику, настройки и журнал. Снизили нагрузку от анимаций в режиме ожидания.
- Улучшили восстановление связи после сна и отключения VPN. Добавили тесты автоматической починки.

### 0.6.13

- Добавлена разовая настройка сетевой службы через Touch ID: подтверди разрешение один раз после установки, и Kontur больше никогда не будет спрашивать Touch ID, а также автоматически восстановит настройки сети при выходе, сбое или перезагрузке Mac.
- Исправлено пропадание интернета после сна/пробуждения и перезагрузки Mac: Kontur ждёт восстановления Wi-Fi после пробуждения и никогда не оставляет системный SOCKS5 на мёртвом порту.
- Автоматическое отслеживание VPN: при включённом VPN показывает спокойное уведомление, что Zapret не может запуститься, а сразу после отключения VPN автоматически убирает предупреждение и возвращает Zapret в неактивное состояние.

### 0.6.12

- Обновлены обе копии OpenSSL в Python и cryptography, а неиспользуемые модули XML/Expat и SQLite удалены и заблокированы в рантайме Telegram-прокси.
- Усилена безопасность прокси и обновлений: закрыт откат с TLS на HTTP для CF-воркеров, запрещены редиректы на HTTP, ограничены буферы и заголовки WebSocket, а загрузка списка резервных узлов Telegram ограничена по размеру и изолирована от системного прокси.
- Исправлено подтверждение через Touch ID в «Автопочинке» и ускорено завершение фоновых процессов.
- Снижен расход памяти и нагрузки на систему: интерфейс освобождает ресурсы и анимации при закрытии меню, проверка Telegram DC2 переведена на нативный Swift без запуска Python каждую минуту, отслеживание маршрута Zapret переведено на системные события macOS вместо опроса раз в 3 секунды, сокращены фоновые пулы соединений.

### 0.6.11

- Убрана привилегированная сетевая служба. Zapret запрашивает изменение сети напрямую у macOS.
- Ограничен размер загрузки обновлений. Подпись релиза теперь покрывает и DMG, и архив исходников.
- Упаковка исходников отклоняет символические ссылки на всём пути к файлам.

### 0.6.10

- При первой настройке Zapret открывает разрешение сетевой службы macOS и запускается сразу после его выдачи.

### 0.6.9

- Исправлено зависание автообновления при остановке запущенного прокси.

### 0.6.8

- Подключены автообновления из подписанных релизов GitHub. Чтобы включить канал обновлений, один раз установи эту сборку из DMG.

### 0.6.7 (2026-12-05)

- «Починка» дожидается освобождения маршрута VPN, повторно проверяет сеть и восстанавливает системный SOCKS перед запуском Zapret.
- Ход починки сохраняется при переходе в VPN-приложение. Если туннель остался активен или macOS требует разрешение, Kontur показывает, на каком шаге остановилась починка.
- Перед завершением зависшего процесса Kontur проверяет путь к его исполняемому файлу.

### 0.6.6 (2026-12-03)

- Добавлены настройки обновлений, автопроверка подписанных релизов Kontur, откат при сбое запуска и экран «Что нового».
- Добавлены проверки новых версий Zapret и TG WS Proxy и сборка кандидатов по расписанию.

### 0.6.5 (2026-12-01)

- «Починка» открывается на своём экране из строки меню Kontur. Там же видны результаты диагностики и ход исправления.

### 0.6.4 (2026-12-01)

- Фон меню стал плотнее и выглядит единообразно на главном экране и в настройках.

### 0.6.3 (2026-12-01)

- Меню закрывается при клике снаружи, смене рабочего стола и сдвиге значка Kontur в строке меню.

### 0.6.2 (2026-12-01)

- Настройки и журнал открываются внутри меню Kontur на текущем рабочем столе macOS.
- При запуске Kontur и переключении Zapret подтверждение не открывается автоматически. Если macOS требует разрешение, Kontur показывает отдельную кнопку в меню.
- Если при выключении Zapret macOS ещё использует системный SOCKS5, Kontur сохраняет локальный прокси доступным до восстановления маршрута.

### 0.6.1 (2026-11-30)
- **Исправление переключения рабочих столов (Spaces)**: окна «Автопочинки», «Настроек» и мастера «Настройка Zapret» теперь всегда открываются на текущем активном рабочем столе macOS и не перекидывают на другой экран.
- **Подготовка к публикации на GitHub**: добавлена лицензия `LICENSE` (MIT), расширены `PRIVACY.md`, `TERMS.md`, `SECURITY.md`, `.gitignore`, добавлена иконка тома в DMG (`Scripts/package-dmg.sh`) и собраны релизные артефакты.

### 0.6.0 (2026-11-30)
- **Проактивная «Автопочинка»**: диагностика первопричин сбоев (VPN, сторонний системный прокси, зависшие бэкапы маршрута, занятые порты, зависшие процессы Kontur, битый `telegram.key`, отсутствие интернета, сбой профилей), баннер *«Попробовать починить?»* в меню, кнопки починки в карточках и отдельное окно с живым прогрессом и проверкой результата.

### 0.5.9 (2026-11-30)
- Порт Zapret по умолчанию перенесён с `10808` на `10880` с автоподбором свободного порта (`10880–10950`) при конфликтах.
- Исправлен перенос названия `TG WS Proxy` на две строки в меню.

### 0.5.7 – 0.5.8 (2026-11-30)
- Создан минималистичный логотип и иконка Kontur (Split-K).
- Обновлён дизайн меню («Пульс») с автоматической поддержкой светлой и тёмной темы macOS и плавными индикаторами.

### 0.5.4 – 0.5.6 (2026-11-30)
- Добавлен автоматический резервный прямой режим (Touch ID) при блокировке фоновой службы macOS.
- Устранены зависания проверки (`ProxyCheck`), блокировки UI при работе с `SCPreferences`, ложная красная ошибка при выключении Zapret и усилена проверка `YouTube`, `YT Медиа`, `Discord`.
