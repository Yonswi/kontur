"""Run the bundled headless Flowseal proxy or Kontur's isolated local probe."""
import logging
import os
import runpy
import sys
from pathlib import Path

# Block XML/Expat modules completely at runtime; the proxy does not parse XML.
for _blocked in ("pyexpat", "_elementtree", "xml", "xml.parsers", "xml.parsers.expat", "xmlrpc"):
    sys.modules[_blocked] = None

root = Path(sys.argv.pop(1))
sys.path.insert(0, str(root / "Modules"))
secret = os.environ.pop("MENUBAR_TG_SECRET", None)

if sys.argv[1:2] == ["--kontur-probe"] and secret:
    sys.argv.append(secret)
    runpy.run_path(str(root / "Resources" / "probe.py"), run_name="__main__")
    raise SystemExit(0)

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
