"""Exercise the bundled WebSocket policy with local test doubles."""
import asyncio
from io import BytesIO
import ssl
import sys
from unittest.mock import AsyncMock, patch

sys.path.insert(0, sys.argv[1])
from proxy import balancer, bridge, cf_websocket, config, pool, raw_websocket, utils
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

    # _WsPool._connect_one must never use domain fronting (sni must be None).
    ws_pool_obj = pool._WsPool()
    ws_connect = AsyncMock(return_value=object())
    with patch.object(raw_websocket.RawWebSocket, "connect", ws_connect):
        ws_res = await ws_pool_obj._connect_one("149.154.167.51", ["kws2.web.telegram.org"])
    assert ws_res is not None
    assert ws_connect.await_args.kwargs.get("sni") is None

    # Balancer must tolerate an empty domain list safely.
    bal = type(balancer.balancer)()
    bal.update_domains_list(["a.example.com"])
    bal.update_domains_list([])
    assert bal.domains == []
    assert list(bal.get_domains_for_dc(2)) == []

    # _cfproxy_fallback must reject unknown DC ids immediately.
    unknown_dc = await bridge._cfproxy_fallback(None, None, None, "test", None, 999, False)
    assert unknown_dc is False

    # RawWebSocket.connect must reject invalid Sec-WebSocket-Accept and excessive header lines.
    class FakeReader:
        def __init__(self, lines):
            self._lines = list(lines)

        async def readline(self):
            return self._lines.pop(0) if self._lines else b""

    class FakeTransport:
        def get_extra_info(self, _name, default=None):
            return default

        def abort(self):
            pass

        def is_closing(self):
            return False

    class FakeWriter:
        def __init__(self):
            self.closed = False
            self.transport = FakeTransport()

        def write(self, _data):
            pass

        async def drain(self):
            pass

        def close(self):
            self.closed = True

        async def wait_closed(self):
            pass

    async def fake_open_bad_accept(*_a, **_kw):
        return FakeReader([
            b"HTTP/1.1 101 Switching Protocols\r\n",
            b"Upgrade: websocket\r\n",
            b"Connection: Upgrade\r\n",
            b"Sec-WebSocket-Accept: invalid-accept-value\r\n",
            b"\r\n",
        ]), FakeWriter()

    with patch.object(raw_websocket.asyncio, "open_connection", fake_open_bad_accept):
        try:
            await raw_websocket.RawWebSocket.connect("127.0.0.1", "example.com")
        except raw_websocket.WsHandshakeError:
            pass
        else:
            raise AssertionError("Accepted invalid Sec-WebSocket-Accept")

    async def fake_open_too_many_headers(*_a, **_kw):
        lines = [b"HTTP/1.1 101 Switching Protocols\r\n"] + [b"X-Pad: a\r\n"] * 70 + [b"\r\n"]
        return FakeReader(lines), FakeWriter()

    with patch.object(raw_websocket.asyncio, "open_connection", fake_open_too_many_headers):
        try:
            await raw_websocket.RawWebSocket.connect("127.0.0.1", "example.com")
        except raw_websocket.WsHandshakeError:
            pass
        else:
            raise AssertionError("Accepted >64 handshake header lines")

    print("TG policy: TLS, worker failover, splitter bounds, WS handshake, balancer, DC guard, relay list size and redirect checks passed")


asyncio.run(main())
