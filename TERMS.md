# Kontur Terms of Use & Disclaimer

*Last updated: 2026-11-30 · Applies to Kontur 0.6.x for macOS*

[Русский](#русский)

## English

### 1. Scope
These terms describe use of the **Kontur** macOS application. The [MIT License](LICENSE) governs the original Kontur code. The [Third-Party Notices](THIRD_PARTY.md) identify the licenses for bundled components.

### 2. Lawful and Authorized Use Only
- You may use Kontur only on devices, operating system accounts, and networks that you own or are explicitly authorized to configure.
- You are solely responsible for ensuring that your use of local proxies complies with all applicable local, national, and international laws as well as the rules of the networks, employers, institutions, and third-party services you access.
- You must **not** use Kontur to intercept third-party communications without authorization, evade lawful security auditing on managed corporate hardware without consent, or attack, overload, or disrupt external devices, networks, or services.

### 3. System Modifications & Auto-Repair Actions
- Enabling **Zapret** modifies the active macOS network service's `SOCKS5` proxy settings (via the approved privileged helper or Touch ID Direct Mode) for applications that honor system proxy settings, and restores prior settings when stopped.
- Using **Auto-Repair («Автопочинка»)** can, when initiated or confirmed by you: clear conflicting macOS system proxy entries (`SOCKS5`/`HTTP`/`HTTPS`/`PAC`/`Auto Discovery`), restore stale Kontur backups, disconnect native macOS VPN services, switch Kontur proxy ports, regenerate a corrupted local `telegram.key`, terminate orphaned Kontur child processes, and — **only upon your separate explicit click** — send a graceful `SIGTERM` signal to a user-owned process occupying a port configured for Kontur.
- You accept responsibility for backing up custom proxy setups before triggering repair actions and for turning Zapret off (or running Auto-Repair / Restore) before uninstalling Kontur.

### 4. Technical Limitations (Not a VPN)
Kontur is a local proxy manager, **not** a Virtual Private Network (VPN) and not an anonymity or encryption tool:
- It does not route traffic from applications that ignore macOS system SOCKS5 settings or require kernel-level TUN/UDP tunneling.
- Health checks probe specific test endpoints (YouTube, Discord API, Telegram DC2) and cannot guarantee access to every website, voice channel, or regional network configuration.
- Performance, stability, and connectivity depend entirely on your network provider, macOS environment, and external services.

### 5. Disclaimer of Warranties
TO THE MAXIMUM EXTENT PERMITTED BY APPLICABLE LAW, THE SOFTWARE IS PROVIDED **"AS IS"** AND **"AS AVAILABLE"**, WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE, NON-INFRINGEMENT, UNINTERRUPTED OPERATION, OR COMPATIBILITY WITH ANY NETWORK OR SERVICE.

### 6. Limitation of Liability
TO THE MAXIMUM EXTENT PERMITTED BY APPLICABLE LAW, IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING LOSS OF DATA, NETWORK INTERRUPTION, ACCOUNT RESTRICTIONS BY THIRD-PARTY SERVICES, OR SYSTEM MISCONFIGURATION) ARISING IN ANY WAY OUT OF THE USE OF OR INABILITY TO USE THE SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGES.

### 7. Third-Party Software & Statutory Rights
Upstream components (`zapret`, `epoll-shim`, `tg-ws-proxy`, CPython, OpenSSL, Python libraries) are governed by their respective open-source licenses in [THIRD_PARTY.md](THIRD_PARTY.md). Nothing in these Terms restricts non-waivable statutory consumer rights under applicable law or rights granted by open-source licenses.

See the [Privacy Policy](PRIVACY.md) for local data handling and [Security Policy](SECURITY.md) for vulnerability reporting.

---

## Русский

### 1. Область действия
Эти условия описывают использование приложения **Kontur** для macOS. На собственный код Kontur распространяется [лицензия MIT](LICENSE). Лицензии встроенных компонентов указаны в [уведомлениях о сторонних компонентах](THIRD_PARTY.md).

### 2. Только законное и разрешённое использование
- Используйте Kontur только на собственных устройствах либо в сетях и на системах, где у вас есть законное право изменять сетевые параметры и запускать локальные прокси.
- Вы несёте единоличную ответственность за соблюдение законодательства вашей юрисдикции, а также правил используемых сетей, корпоративных политик и пользовательских соглашений сторонних сервисов.
- **Запрещается** использовать Kontur для несанкционированного перехвата чужого трафика, обхода корпоративного контроля на управляемых устройствах без разрешения или нарушения работы чужих сетей и сервисов.

### 3. Системные изменения и действия «Автопочинки»
- Включение **Zapret** изменяет параметр системного прокси `SOCKS5` активной сети macOS (через фоновую службу или прямой режим Touch ID) для приложений, использующих системный прокси, и восстанавливает прежние значения при выключении.
- Функция **«Автопочинка»** по вашей команде или подтверждению может очищать конфликтующие системные прокси macOS (`SOCKS5`/`HTTP`/`HTTPS`/`PAC`/автообнаружение), сбрасывать зависшие резервные записи Kontur, отключать встроенный VPN macOS, переключать локальные порты, пересоздавать повреждённый `telegram.key`, останавливать зависшие дочерние процессы Kontur и — **только по отдельной явной кнопке пользователя** — завершать (`SIGTERM`) сторонний пользовательский процесс, занимающий нужный порт.
- Пользователь самостоятельно следит за тем, чтобы перед удалением приложения выключить Zapret и восстановить сетевые настройки.

### 4. Технические ограничения (это не VPN)
Kontur — локальный менеджер прокси, а **не** VPN и не средство анонимизации трафика:
- приложения, игнорирующие системный `SOCKS5` macOS или требующие TUN/UDP-туннелирования (например, некоторые игры или голосовой трафик), могут не использовать Zapret;
- встроенные проверки тестируют конкретные точки доступа (`YouTube`, `YT Media`, `Discord API`, `Telegram DC2`) и не гарантируют стабильность или доступность всех ресурсов в любой сети.

### 5. Отказ от гарантий
В МАКСИМАЛЬНО ДОПУСТИМОЙ ПРИМЕНИМЫМ ЗАКОНОДАТЕЛЬСТВОМ СТЕПЕНИ ПО ПРЕДОСТАВЛЯЕТСЯ **«КАК ЕСТЬ» (AS IS)** И **«ПО МЕРЕ ДОСТУПНОСТИ» (AS AVAILABLE)**, БЕЗ КАКИХ-ЛИБО ЯВНЫХ ИЛИ ПОДРАЗУМЕВАЕМЫХ ГАРАНТИЙ, ВКЛЮЧАЯ ГАРАНТИИ ПРИГОДНОСТИ ДЛЯ КОНКРЕТНОЙ ЦЕЛИ, НЕПРЕРЫВНОЙ РАБОТЫ ИЛИ СОВМЕСТИМОСТИ С ЛЮБЫМИ СЕТЯМИ И СЕРВИСАМИ.

### 6. Ограничение ответственности
В МАКСИМАЛЬНО ДОПУСТИМОЙ ЗАКОНОМ СТЕПЕНИ АВТОРЫ И ПРАВООБЛАДАТЕЛИ НЕ НЕСУТ ОТВЕТСТВЕННОСТИ ЗА ЛЮБЫЕ ПРЯМЫЕ ИЛИ КОСВЕННЫЕ УБЫТКИ (ВКЛЮЧАЯ СБОИ СЕТИ, ПОТЕРЮ ДАННЫХ, ОГРАНИЧЕНИЯ СО СТОРОНЫ ВНЕШНИХ СЕРВИСОВ ИЛИ НАРУШЕНИЕ КОНФИГУРАЦИИ СИСТЕМЫ), ВОЗНИКШИЕ В СВЯЗИ С ИСПОЛЬЗОВАНИЕМ ИЛИ НЕВОЗМОЖНОСТЬЮ ИСПОЛЬЗОВАНИЯ ПО.

### 7. Стороннее ПО и законные права
Сторонние компоненты (`zapret`, `epoll-shim`, `tg-ws-proxy`, CPython, OpenSSL и библиотеки Python) регулируются их собственными открытыми лицензиями ([THIRD_PARTY.md](THIRD_PARTY.md)). Настоящие условия не ограничивают неотчуждаемые права потребителей, предусмотренные законом, и права по лицензиям открытого ПО.

Подробности о локальных данных см. в [Политике конфиденциальности](PRIVACY.md), о сообщениях об уязвимостях — в [SECURITY.md](SECURITY.md).
