"""Run the bundled headless Flowseal proxy or Kontur's isolated local probe."""
import logging
import os
import runpy
import sys
from pathlib import Path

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
