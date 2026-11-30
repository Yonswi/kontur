"""Exercise the bundled WebSocket policy with local test doubles."""
import asyncio
import ssl
import sys
from unittest.mock import AsyncMock, patch

sys.path.insert(0, sys.argv[1])
from proxy import cf_websocket, raw_websocket


async def main():
    # An alternate SNI name must still be checked against the TLS certificate.
    async def reject_connection(_host, port, **options):
        assert port == 443
        assert options["server_hostname"] == "example.org"
        assert options["ssl"].check_hostname
        assert options["ssl"].verify_mode == ssl.CERT_REQUIRED
        raise ConnectionRefusedError

    with patch.object(raw_websocket.asyncio, "open_connection", reject_connection):
        try:
            await raw_websocket.RawWebSocket.connect("127.0.0.1", "example.com", sni="example.org")
        except ConnectionRefusedError:
            pass
        else:
            raise AssertionError("Unexpected connection")

    # A timed-out secure candidate may select a different host, always using TLS.
    secure_connect = AsyncMock(side_effect=[TimeoutError(), object()])
    with patch.object(raw_websocket.RawWebSocket, "connect", secure_connect):
        result = await cf_websocket.connect_cf_domains(
            [("one", "example.com"), ("two", "example.org")], label="test", secure=True
        )
    assert result is not None and result[1] == "two"
    assert len(secure_connect.await_args_list) == 2
    assert all(call.kwargs["secure"] is True for call in secure_connect.await_args_list)
    print("TG policy: certificate hostname verification and TLS-only failover verified")


asyncio.run(main())
