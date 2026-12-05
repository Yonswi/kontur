"""Exercise the bundled WebSocket policy with local test doubles."""
import asyncio
from io import BytesIO
import ssl
import sys
from unittest.mock import AsyncMock, patch

sys.path.insert(0, sys.argv[1])
from proxy import bridge, cf_websocket, config, pool, raw_websocket, utils
import urllib.request


def verify_domain_list_limit():
    class Response(BytesIO):
        def read(self, size=-1):
            assert size == 64 * 1024 + 1
            return super().read(size)

    with patch.object(config, "build_github_opener") as opener:
        opener.return_value.open.side_effect = [
            Response(b"example.org\n"),
            Response(b"example.org\n" * 10_000),
        ]
        assert config._fetch_cfproxy_domain_list() == ["example.org"]
        assert config._fetch_cfproxy_domain_list() == []

    opener = utils.build_github_opener()
    redirect = next(handler for handler in opener.handlers if isinstance(handler, utils._NoRedirect))
    assert redirect.redirect_request(None, None, 302, "", {}, "http://example.org/") is None
    assert not any(isinstance(handler, urllib.request.ProxyHandler) for handler in opener.handlers)


def verify_splitter_bounds():
    splitter = bridge.MsgSplitter(utils.PROTO_INTERMEDIATE_INT)
    # A forged 100 MiB length prefix must immediately disable buffering and flush.
    forged = (100 * 1024 * 1024).to_bytes(4, "little") + b"A" * 12
    parts = splitter.split(forged, forged)
    assert parts == [forged]
    assert splitter._disabled
    assert len(splitter._cipher_buf) == 0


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

    # _CfWorkerPool.connect_one must never downgrade to port 80 on TLS timeout.
    worker_pool = pool._CfWorkerPool()
    worker_connect = AsyncMock(side_effect=[TimeoutError(), object()])
    with patch.object(raw_websocket.RawWebSocket, "connect", worker_connect):
        worker_res = await worker_pool.connect_one(["a.example.com", "b.example.org"], "149.154.167.51", 2)
    assert worker_res is not None
    assert len(worker_connect.await_args_list) == 2
    assert all(call.kwargs["secure"] is True for call in worker_connect.await_args_list)

    verify_domain_list_limit()
    verify_splitter_bounds()
    print("TG policy: TLS, worker failover, splitter bounds, relay list size and redirect checks passed")


asyncio.run(main())
