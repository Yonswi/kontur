# Third-party components

The build copies only files listed in the SHA-256 manifests under `Vendor/`. The initial build can download the pinned Astral runtime and the exact wheels in `Scripts/tg-requirements.txt`. It copies license notices for the vendored sources and the runtime, and preserves the wheels' `.dist-info` metadata and licenses.

| Component | Version and corresponding source | Notices |
| --- | --- | --- |
| Zapret tpws | [v72.13](https://github.com/bol-van/zapret/tree/v72.13) | MIT. The macOS resolver patch is separate in `Scripts/`. |
| epoll-shim | Vendored with Zapret [v72.13](https://github.com/bol-van/zapret/tree/v72.13/tpws/epoll-shim) | MIT. [Upstream notice](https://github.com/jiixyj/epoll-shim/blob/v0.0.20230411/LICENSE). |
| TG WS Proxy | [v1.12.0](https://github.com/Flowseal/tg-ws-proxy/tree/v1.12.0), console sources | MIT. `Scripts/tg-security.patch` removes key and invite logging, requires TLS WebSocket hostname and handshake checks, and prevents automatic WebSocket downgrade to HTTP. |
| CPython and Python Build Standalone | [CPython 3.12.16](https://www.python.org/downloads/release/python-31216/), [Astral release 20261201](https://github.com/astral-sh/python-build-standalone/releases/tag/20261201) | Python Software Foundation license and bundled third-party notices. |
| OpenSSL used by Python and cryptography | [3.5.10](https://github.com/openssl/openssl/tree/openssl-3.5.10) and [4.1.1](https://github.com/openssl/openssl/tree/openssl-4.1.1), respectively | Apache-2.0. |
| h2, hpack, hyperframe | [h2 4.4.1](https://github.com/python-hyper/h2/tree/v4.4.1), [hpack 4.2.0](https://github.com/python-hyper/hpack/tree/v4.2.0), [hyperframe 6.1.0](https://github.com/python-hyper/hyperframe/tree/v6.1.0) | MIT. Source and separate notices are in `Vendor/tg-http2/`. |
| certifi | [2026.11.20 source distribution](https://pypi.org/project/certifi/2026.11.20/#files) | MPL-2.0. Download the corresponding `.tar.gz` from the linked release's source distribution section. |
| Other Python wheels | Exact versions in [tg-requirements.txt](Scripts/tg-requirements.txt) | Preserved under `TG/Modules/*.dist-info`, with details in each wheel's `METADATA` file and `licenses/` directory. |

The `TG/Notices/` directory in a built bundle contains runtime and native-library notices. The archive carries the vendored source files and manifests. Keep this inventory and the component notices with any binary release. Review the runtime's complete native dependency inventory and downstream redistribution terms before distributing the app.
