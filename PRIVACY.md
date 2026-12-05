# Kontur Privacy Policy

*Last updated: 2026-12-05 · Applies to Kontur 0.6.x for macOS*

[Русский](#русский)

## English

Kontur is a local macOS menu bar application for operating local Zapret (SOCKS5) and Telegram (MTProto) proxies. Kontur operates without user accounts and contains **no** first-party analytics, tracking SDKs, advertising frameworks, telemetry servers, or remote crash-reporting services.

### 1. Data Stored Locally on Your Mac

All application settings and runtime artifacts remain strictly on your local Mac:

| Data | Storage & Purpose |
| --- | --- |
| User preferences (`interface.language`, configured ports, autostart flags, check interval, last working Zapret profile, Telegram offer state, network mode preference, and daemon build fingerprint) | Stored in standard macOS `UserDefaults` for `local.kontur.menubar` until modified or deleted by you. Automatic language selection reads the system's preferred UI language. |
| Local Telegram MTProto secret key | Generated with the macOS cryptographic random generator and stored in `~/Library/Application Support/Kontur/telegram.key` with `0600` file permissions. Kontur passes it locally to TG WS Proxy and embeds it in the `tg://proxy` invitation URL, which is opened automatically only in a Telegram Desktop app whose code-signing identity Kontur can verify. Copying the link places it on your clipboard. |
| System SOCKS5 route backup (`zapret.systemSOCKS.backup`) | Stored temporarily while Zapret alters the active macOS network service's SOCKS5 settings (either via the privileged network helper or Touch ID Direct Mode) so Kontur can restore prior settings on stop, repair, quit, or recovery. Removed once settings are verified as restored. |
| In-app Activity Journal & Auto-Repair step log | Stores up to 150 recent status events per proxy and current repair steps in RAM only. Nothing is uploaded, and logs clear automatically when Kontur exits. |

### 2. Local System Inspection (Auto-Repair)

When Auto-Repair («Автопочинка») runs diagnostics on your request or after a failure, it reads local system state strictly on-device:
- Active macOS network service and system proxy flags (`SCDynamicStore` / `SCPreferences`) to detect stale backups or conflicting `SOCKS5`/`HTTP`/`HTTPS`/`PAC`/`WPAD` proxies;
- Active VPN tunnel status (`scutil --nc list`, primary interface names such as `utun*`) and visible running VPN app names (`NSWorkspace`) so Auto-Repair can guide or trigger VPN disconnection before starting Zapret;
- Local TCP socket ownership (`/usr/sbin/lsof`) on your configured Zapret/Telegram ports and orphaned Kontur child processes (`/bin/ps`) so Kontur can safely switch ports or stop stale Kontur workers.

All inspection results remain in memory inside the local UI and are never transmitted over the network.

### 3. Network Activity & External Endpoints

Both proxies listen on loopback (`127.0.0.1`) and send traffic from connected clients to their destinations or upstream services. Kontur also makes these outbound diagnostic requests:
- **Zapret health checks** (routed through the local Zapret SOCKS5 listener while running): lightweight requests to `https://www.youtube.com/generate_204`, `https://i.ytimg.com/vi/dQw4w9WgXcQ/default.jpg`, and `https://discord.com/api/v10/gateway`.
- **Auto-Repair direct reachability check** (bypassing system proxies via `--noproxy *` during manual diagnostics/repair): requests to `https://captive.apple.com/hotspot-detect.html` and, if needed, `https://ya.ru/generate_204` to distinguish ISP/Wi-Fi outages from proxy failures.
- **TG WS Proxy check**: an unauthenticated MTProto handshake probe against Telegram DC2.
- **TG WS Proxy fallback**: while running, the proxy downloads the public fallback relay list from Flowseal’s repository on GitHub at startup and roughly hourly. If direct delivery fails, the proxy may relay Telegram traffic through an endpoint on that list. A relay can observe the connection IP address and timing.
- **Update checks**: builds with a release verification key check GitHub Releases on request or, when automatic checks are on, at startup and once a day. Installation downloads a signed update package. These requests carry no local diagnostics or settings.

Kontur does not send local settings, the Telegram proxy key, or diagnostic results to these services. Network requests can reveal the public IP address and timing of the connection. Client traffic sent through the proxies is subject to the privacy policies of the services it reaches. GitHub downloads and issues are governed by GitHub's Privacy Statement.

macOS and other applications manage their own backups, clipboard features, and diagnostic sharing. If you copy a Telegram proxy link or share a screenshot or log, check it for keys and personal information first.

### 4. Deleting Local Data & Uninstalling

1. Turn off **Zapret** and **TG WS Proxy** inside Kontur so your macOS SOCKS5 settings are restored.
2. In **Kontur → Settings**, unregister the network service (if registered) and turn off **Open Kontur at Login**.
3. Quit Kontur and move `/Applications/Kontur.app` to Trash.
4. Optionally remove `~/Library/Application Support/Kontur/` and `~/Library/Preferences/local.kontur.menubar.plist`, and delete the saved proxy entry inside the Telegram app.

For privacy questions, contact the maintainer through the official GitHub repository. Keep personal information out of public issues.

---

## Русский

Kontur — локальное приложение для строки меню macOS, управляющее локальными прокси Zapret (SOCKS5) и Telegram (MTProto). Приложение работает **без учётных записей** и не содержит встроенной аналитики, рекламных модулей, телеметрии или удалённой отправки отчётов о сбоях.

### 1. Какие данные хранятся локально на вашем Mac

Все настройки и рабочие файлы остаются исключительно на вашем устройстве:

| Данные | Назначение и срок хранения |
| --- | --- |
| Пользовательские настройки (язык интерфейса, локальные порты, автозапуск, интервал проверок, последний рабочий профиль Zapret, отметка о предложении ссылки Telegram, режим сетевого доступа и отпечаток сборки службы) | Хранятся в стандартном хранилище `UserDefaults` (`local.kontur.menubar`) до изменения или удаления вами. При выборе языка «Как в системе» используется предпочтительный язык macOS. |
| Локальный секретный ключ Telegram MTProto | Генерируется криптостойким генератором macOS и сохраняется в `~/Library/Application Support/Kontur/telegram.key` с правами `0600`. Передаётся локальному прокси Telegram и включается в ссылку `tg://proxy`, которая автоматически открывается только в клиенте Telegram с проверенной подписью. При копировании ссылки ключ попадает в буфер обмена. |
| Временная резервная копия SOCKS5 (`zapret.systemSOCKS.backup`) | Создаётся при включении Zapret для сохранения прежних сетевых параметров macOS и удаляется после подтверждённого восстановления при выключении, починке или выходе из приложения. |
| Журнал событий и шаги «Автопочинки» | До 150 последних записей на компонент и текущие шаги починки хранятся только в оперативной памяти и очищаются при закрытии Kontur. |

### 2. Локальная диагностика системы («Автопочинка»)

Когда запускается «Автопочинка», приложение проверяет состояние macOS исключительно локально:
- параметры системных прокси активной сети (`SCDynamicStore` / `SCPreferences`) для поиска зависших записей и конфликтующих прокси (`SOCKS5`/`HTTP`/`HTTPS`/`PAC`/`Автообнаружение`);
- активный VPN-туннель (`scutil --nc list`, основной интерфейс вроде `utun*`) и названия открытых VPN-приложений (`NSWorkspace`), чтобы корректно отключить штатный VPN или предложить выключить сторонний VPN;
- занятость настроенных локальных портов (`/usr/sbin/lsof`) и зависшие дочерние процессы Kontur (`/bin/ps`).

Результаты проверки никуда не отправляются и используются только для отображения в окне «Автопочинки» и исправления сбоя на устройстве.

### 3. Сетевые соединения и внешние запросы

Оба прокси слушают локальный интерфейс `127.0.0.1` и передают трафик подключённых клиентов адресатам или вышестоящим сервисам. Для диагностики Kontur также выполняет следующие внешние запросы:
- **Проверка Zapret** (через локальный SOCKS5-прокси): запросы к `https://www.youtube.com/generate_204`, `https://i.ytimg.com/vi/dQw4w9WgXcQ/default.jpg` и `https://discord.com/api/v10/gateway`.
- **Прямая проверка интернета в «Автопочинке»** (в обход прокси, `--noproxy *`): запросы к `https://captive.apple.com/hotspot-detect.html` и, при необходимости, `https://ya.ru/generate_204`, чтобы отличать отсутствие интернета от сбоя прокси.
- **Проверка TG WS Proxy**: проверочный MTProto-запрос к дата-центру Telegram DC2 без авторизации в аккаунте.
- **Резервные узлы TG WS Proxy**: при запуске и примерно раз в час прокси скачивает список резервных узлов из открытого репозитория Flowseal на GitHub. Если прямое подключение недоступно, трафик Telegram может пройти через узел из этого списка. Узел может видеть IP-адрес и время подключения.
- **Проверка обновлений**: сборки с ключом проверки релизов обращаются к GitHub Releases по запросу либо при запуске и раз в сутки, если включена автопроверка. При установке скачивается подписанный пакет обновления. Локальные настройки и результаты диагностики с этими запросами не передаются.

Kontur не отправляет этим сервисам локальные настройки, ключ Telegram-прокси и результаты диагностики. Сетевые запросы могут раскрывать внешний IP-адрес и время подключения. На трафик клиентов, проходящий через прокси, распространяются политики конфиденциальности сервисов, к которым они подключаются. Загрузка релиза и обсуждения на GitHub регулируются политикой GitHub.

Резервное копирование, функции буфера обмена и отправку системной диагностики macOS и другие приложения настраивают отдельно. Перед отправкой скриншотов или журналов проверьте, нет ли в них ссылок `tg://proxy`, ключей или личных данных.

### 4. Удаление данных и деинсталляция

1. Выключите **Zapret** и **TG WS Proxy**, чтобы вернуть прежние сетевые настройки macOS.
2. В разделе **Настройки** Kontur при необходимости снимите регистрацию сетевой службы и отключите запуск при входе.
3. Закройте Kontur и удалите `/Applications/Kontur.app` в Корзину.
4. При желании удалите `~/Library/Application Support/Kontur/`, `~/Library/Preferences/local.kontur.menubar.plist` и запись прокси внутри клиента Telegram.

По вопросам конфиденциальности свяжитесь с сопровождающим через официальный репозиторий на GitHub. Не указывайте персональные данные в публичных обсуждениях.
