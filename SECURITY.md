# Kontur Security Policy

*Applies to Kontur 0.6.x for macOS*

[Русский](#русский)

## English

Use the latest published release when testing or verifying a security issue, and state the exact build version (`CFBundleShortVersionString` and `CFBundleVersion`).

### Report a Security Issue Privately

In the GitHub repository, use **Security → Advisories → Report a vulnerability** when private reporting is enabled. If private advisories are unavailable, request a private communication channel from the maintainer without posting exploit details or sensitive data publicly.

Include the Kontur version, macOS version, architecture (Apple Silicon arm64), affected component (`Kontur`, `KonturNetworkDaemon`, `KonturNetworkClient`, `EngineRunner`, `AutoRepair`, or bundled proxy), reproduction steps, and observed impact. **Remove** `telegram.key`, `tg://proxy` links, local IP logs, or personal details before sharing reports.

### Security Scope & Design Boundaries

In scope for Kontur reports:
- **Bundled runtime & transport verification**: TLS certificate and hostname checks patched into TG WS Proxy (`Scripts/tg-security.patch`), preventing key logging and unverified downgrade.
- **Privileged network control**: XPC code-signing requirement + active console UID check in `KonturNetworkDaemon`, off-main-actor Touch ID Direct Mode (`SCPreferencesCreateWithAuthorization`), backup validation, and atomic recovery.
- **Local secrets**: Cryptographic creation (`0600`) and non-symlinked atomic replacement of `telegram.key` (including Auto-Repair's `resetAndRecreate`).
- **Auto-Repair safeguards**: Strict exclusion of root/system processes and unrelated user applications during automatic cleanup (`killOrphanedKonturProcesses` targets only Kontur bundle processes belonging to the current UID; third-party process termination requires a dedicated explicit click).
- **Installer safety**: Strict nested static signature & bundle-ID validation and atomic `renameatx_np` replacement inside `/Applications/Kontur.app`.

---

## Русский

При проверке уязвимостей используйте последнюю опубликованную сборку и указывайте точный номер версии и сборки.

### Как сообщить об уязвимости конфиденциально

Используйте раздел **Security → Advisories → Report a vulnerability** в репозитории GitHub. Если приватные отчёты отключены, запросите закрытый канал связи у сопровождающего проекта, не публикуя детали эксплуатации открыто.

Укажите версию Kontur, версию macOS, архитектуру (Apple Silicon arm64), затронутый компонент (`Kontur`, `KonturNetworkDaemon`, `KonturNetworkClient`, `EngineRunner`, `AutoRepair` или встроенный прокси), шаги воспроизведения и последствия. **Обязательно удалите** перед отправкой ключ `telegram.key`, ссылки `tg://proxy`, личные IP-адреса и посторонние журналы.

### Область ответственности

В область отчётов входят:
- проверка TLS и изоляция встроенного Telegram-прокси (`Scripts/tg-security.patch`);
- привилегированный сетевой помощник (`KonturNetworkDaemon`), XPC-валидация, прямой режим Touch ID и восстановление настроек `SOCKS5`;
- криптостойкое создание (`0600`) и защита от подмены симлинком для `telegram.key` (включая `resetAndRecreate` в Автопочинке);
- ограничения безопасности Автопочинки (автоматическое завершение ограничено только процессами Kontur текущего пользователя; завершение стороннего пользовательского процесса возможно только отдельной явной кнопкой);
- проверка подписи и атомарная установка бандла в `/Applications/Kontur.app`.
