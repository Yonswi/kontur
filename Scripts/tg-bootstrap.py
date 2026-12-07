"""Run the bundled headless Flowseal proxy."""
import logging
import os
import stat
import sys
from pathlib import Path

# Block XML/Expat modules completely at runtime; the proxy does not parse XML.
for _blocked in ("pyexpat", "_elementtree", "xml", "xml.parsers", "xml.parsers.expat", "xmlrpc"):
    sys.modules[_blocked] = None

root = Path(sys.argv.pop(1))
sys.path.insert(0, str(root / "Modules"))


def _read_secret_file() -> str | None:
    key_path = Path.home() / "Library" / "Application Support" / "Kontur" / "telegram.key"
    try:
        fd = os.open(str(key_path), os.O_RDONLY | os.O_NOFOLLOW | os.O_CLOEXEC | os.O_NONBLOCK)
    except OSError:
        return None
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid() or (st.st_mode & 0o077) != 0:
            return None
        raw = os.read(fd, 65).decode("ascii", errors="strict").strip()
    except (OSError, UnicodeDecodeError):
        return None
    finally:
        os.close(fd)
    if len(raw) == 32 and all(c in "0123456789abcdef" for c in raw):
        return raw
    return None


secret = os.environ.pop("MENUBAR_TG_SECRET", None)
if not secret and "--secret" not in sys.argv and "--help" not in sys.argv and "-h" not in sys.argv:
    secret = _read_secret_file()

if secret:
    # This changes Python's internal argument list only. The key never becomes argv at the OS level.
    sys.argv.extend(("--secret", secret))

try:
    _stderr_stat = os.fstat(2)
    _null_stat = os.stat("/dev/null")
    if _stderr_stat.st_rdev == _null_stat.st_rdev and _stderr_stat.st_mode == _null_stat.st_mode:
        # Avoid per-connection log formatting and regex censoring when stderr is /dev/null.
        logging.disable(logging.INFO)
except OSError:
    pass

from proxy.tg_ws_proxy import main, proxy_config


class PrivateProxyLogs(logging.Filter):
    def filter(self, record):
        secret = proxy_config.secret
        message = record.getMessage()
        if secret and secret in message:
            record.msg = message.replace(secret, "[redacted]")
            record.args = ()
        return True


logging.getLogger("tg-mtproto-proxy").addFilter(PrivateProxyLogs())
main()
