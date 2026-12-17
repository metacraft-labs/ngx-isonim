# ngx-isonim

nginx dynamic module that serves IsoNim SSR responses directly from nginx
worker processes.

The module compiles IsoNim applications (Nim C target) into a shared library
loaded by nginx, handling HTTP requests via nginx's event-driven async I/O.

## Architecture

The key integration piece is a faststreams `OutputStreamVTable` adapter that
translates `OutputStream.write` calls into `ngx_buf_t` allocations and
`ngx_http_output_filter` calls. This makes nginx the third async backend
alongside Chronos and asyncdispatch.

## Build

```bash
# Enter dev shell
direnv allow   # or: nix develop

# Build the module
just build

# Run unit tests (mock mode, no real nginx needed)
just test

# Run E2E tests against real nginx (builds the module with the test apps)
just test-e2e
```

## Project Structure

```
src/
  ngx_http_isonim_module.c  # Module registration, directives, C helpers
  handler.nim             # Nim entry points (nim_handle_request, nim_handle_rpc)
  serve.nim               # The SSR pipeline (shared with the unit tests)
  rpc.nim                 # The isonim_rpc pipeline (server functions, async apps)
  async_loop.nim          # Nim's event loop (asyncdispatch) inside the worker's
  request.nim             # SsrRequest (IsoNim's isonim/server/request)
  response.nim            # SsrResponse (IsoNim's isonim/server/response)
  response_body.nim       # ResponseBody: the streaming writer
  app_registry.nim        # App name -> renderer or async app
  apps.nim                # Apps compiled in (and -d:ngxIsonimAppModule=<file>)
  ssr_router.nim          # routedApp: per-request routing via IsoNim's SSR router
  config.nim              # Directive model
  shm_table.nim           # Shared-memory zones: shmTable, ShmTypedTable
  boundary.nim            # Interior-opened Boundary channels: boundaryCall
  ngx_http_isonim_shm.h   # The zone header's layout (C and Nim)
  nginx_types.nim         # nginx C API bindings (and their mocks)
scripts/
  build-module.sh         # The module build (release or debug)
tests/
  test_*.nim              # Unit tests (mock mode)
  e2e/                    # E2E tests against real nginx
  integration/            # Boundary channels against real nginx (HTTP/2 test peer)
nix/
  nginx-dev-headers.nix   # Extracts configured nginx headers
  ngx-isonim-module.nix   # Builds the .so module (runs build-module.sh)
  nginx-with-isonim.nix   # Wraps nginx with the module
```

## nginx Directives

```nginx
location /app {
    isonim_ssr on;
    isonim_ssr_app my_app;
    isonim_ssr_hydration on;          # text/html only: bootstrap script, per-response CSP nonce
    isonim_ssr_mode streaming;        # default; or: buffered
    isonim_ssr_max_buffer_size 1m;    # 0 (default) = unlimited
}

# IsoNim server functions (POST <rpcPrefix>/<module>/<proc>), or with
# isonim_rpc_app an async app such as a route manifest's dispatch.
location /api/v1/rpc/ {
    isonim_rpc on;
    isonim_rpc_max_body_size 1m;      # default 1m; larger bodies get 413
    isonim_rpc_timeout 60s;           # default 60s; then 504
}
# A long-lived response (a stream): no overall timeout, but its header is
# bounded, and a reload's old worker answers it before exiting.
location = /api/v1/stream {
    isonim_rpc on;
    isonim_rpc_app app;
    isonim_rpc_timeout 0;             # 0 = none
    isonim_rpc_header_timeout 30s;    # only with isonim_rpc_timeout 0; default 60s;
                                      # no header by then: 504
}
location / {
    isonim_rpc on;
    isonim_rpc_app forum;             # registerAsyncApp("forum", manifestApp(...))
}
```

An application is compiled into the module with
`scripts/build-module.sh release out.so -d:ngxIsonimAppModule=/abs/app.nim`;
the module calls the app module's `registerApps()`.

Node-wide state shared by every worker lives in a shared-memory zone,
declared in the `http` block and bound by name (`src/shm_table.nim`):

```nginx
http {
    # name: [a-z0-9_]{1,64}; size: 64k..4g; max_value: default 4k, <= size/4
    isonim_shm_zone forum_routes size=8m max_value=1k;
}
```

```nim
import shm_table
let routes = shmTable("forum_routes")          # ShmZoneError if undeclared
var value: string
let version = routes.get("example.org", value)  # Option[uint64]; value copied out
case routes.putIf("example.org", "cell-7", version.get(0)).kind
of stored: discard
of conflict: discard                            # another worker stored first
of tooLarge, full: discard
discard routes.incr("admitted:inst-1", 1, 0, 500)  # bounded counter
```

An Interior service (for example, the one that executes an application's
writes) can open channels to the node and receive the application's requests
over them (`src/boundary.nim`): it sends `POST /_boundary/v1/channel` over
HTTP/2 with its workload certificate and keeps the stream open, and keeps
opening connections until every worker's handshake reports `min_channels`:

```nginx
server {
    listen 10.0.0.5:8443 ssl reuseport;   # a private address
    http2 on;
    ssl_certificate     /run/credentials/forum/workload/cert.pem;
    ssl_certificate_key /run/credentials/forum/workload/key.pem;
    ssl_client_certificate /run/credentials/forum/workload/ca.pem;
    ssl_verify_client on;                  # required by nginx -t
    isonim_boundary on;
    isonim_boundary_peer_class writer;     # the only class accepted
    isonim_boundary_max_frame 1m;          # default 1m
    isonim_boundary_min_channels 2;        # default 2
}
```

```nim
import boundary
# A JSON object with a msg_id; completes with the peer's frame carrying it.
let reply = await boundaryCall(toBytes($(%*{"v": 1, "msg_id": id, "type": t})),
                               initDuration(seconds = 5))
# Fails at once with BoundaryError(kind: bcNoChannel) when this worker has
# no channel (nothing is queued), bcLost when the channel closes first,
# bcTimeout at the deadline.
```

## Writing an App

```nim
registerApp("my_app", proc(req: SsrRequest; resp: SsrResponse): string =
  if not req.hasCookie("sid"):
    resp.redirect("/login", 303)
    return ""
  resp.setHeader("Cache-Control", "private, no-cache, must-revalidate")
  resp.setHeader("Content-Security-Policy",
                 "script-src 'self' " & resp.cspNonceSource)
  "<h1>Hello " & req.queryParam("name", "world") & "</h1>")
```

## Contract

What the module does with the directives above. Each module's documentation
has the details: `src/serve.nim` (SSR locations), `src/rpc.nim` (`isonim_rpc`
locations), `src/shm_table.nim` (zones) and `src/boundary.nim` (Boundary
channels).

### Directives

| Directive | Context | Default | Meaning |
| :--- | :--- | :--- | :--- |
| `isonim_ssr on\|off` | location | `off` | Renders the location with `isonim_ssr_app`; `off` leaves the request to other handlers |
| `isonim_ssr_app <name>` | location | none | The app registered as `<name>`; `nginx -t` fails when `isonim_ssr on` has none |
| `isonim_ssr_hydration on\|off` | location | `on` | Appends IsoNim's hydration bootstrap script (with the response's CSP nonce) only when the response media type is `text/html`, ignoring parameters such as charset and comparing case-insensitively. Never for a redirect, a header-only response (HEAD, 204, 304) or any other media type. A streamed response uses the media type committed with its headers. At an `isonim_rpc` location the module appends nothing and passes the setting to an async app (`isonim_rpc_app`); the server-function registry does not see it |
| `isonim_ssr_mode streaming\|buffered` | location | `streaming` | `streaming`: chunked, each flush sent at once; `buffered`: the whole body with `Content-Length` |
| `isonim_ssr_max_buffer_size <size>` | location | `0` (none) | The largest body, hydration script included; at an `isonim_rpc` location, the largest buffer between two flushes |
| `isonim_rpc on\|off` | location | `off` | Serves the location with the server-function registry or, with `isonim_rpc_app`, an async app. `nginx -t` fails when it shares a location with `isonim_ssr on` |
| `isonim_rpc_app <name>` | location | none | The app registered with `registerAsyncApp`; none means the server-function registry |
| `isonim_rpc_max_body_size <size>` | location | `1m` | Larger request bodies get `413`; `0` means no limit. nginx's `client_max_body_size` applies first |
| `isonim_rpc_timeout <time>` | location | `60s` | A handler still running then gets `504` while nothing has been sent, and has its connection closed without the last chunk once the response has started (see Responses); `0` means none |
| `isonim_rpc_header_timeout <time>` | location | `60s` | Only with `isonim_rpc_timeout 0`: a handler that has not sent its response header by then gets `504`; `0` means none |
| `isonim_shm_zone <name> size=<size> [max_value=<size>]` | http | none | A shared-memory zone, bound with `shmTable("<name>")`. The name is 1 to 64 characters of `[a-z0-9_]`, the size `64k` to `4g`, `max_value` (default `4k`) at most a quarter of the size. `nginx -t` fails on anything else and on a name declared twice |
| `isonim_boundary on\|off` | server | `off` | Makes the server a Boundary listener, where every request is a channel request. `nginx -t` fails without `ssl_verify_client on` and `isonim_boundary_peer_class`, and in an nginx built without `ngx_http_ssl_module` |
| `isonim_boundary_peer_class <class>` | server | none | The only workload class accepted: 1 to 64 characters of `[a-z0-9_-]`, checked by `nginx -t` in a server with `isonim_boundary on` |
| `isonim_boundary_max_frame <size>` | server | `1m` | The largest frame either way, `1k` to `64m`, checked by `nginx -t` in a server with `isonim_boundary on` |
| `isonim_boundary_min_channels <n>` | server | `2` | The channels a peer should keep to every worker, reported in each handshake; `1` to `64`, checked by `nginx -t` in a server with `isonim_boundary on` |

Nested locations inherit the `isonim_ssr*` and `isonim_rpc*` directives.

### Responses

At an `isonim_ssr` location:

- Only `GET` and `HEAD` are served (`405` otherwise); a request body is
  discarded.
- The response carries the renderer's status, content type, headers and
  cookies (`200` and `text/html; charset=utf-8` when it sets none). A
  redirect has no body; `HEAD`, `204` and `304` get the headers only.
- The hydration script (`isonim_ssr_hydration`, default on) is appended
  only when the response media type is `text/html`. Parameters such as
  charset are ignored and the comparison is case-insensitive, so
  `text/html; charset=utf-8` and `TEXT/HTML` get the script and
  `text/plain` and `application/json` do not: those bodies are the bytes
  the renderer wrote. It is never appended for a redirect, a header-only
  response (`HEAD`, `204`, `304`) or any other media type. A streamed
  response uses the media type committed with its headers. The script
  carries the response's CSP nonce. The `Content-Security-Policy` header
  is the renderer's to set (`resp.cspNonceSource`). A `HEAD` of an HTML
  document sends no body; its `Content-Length` is that of the `GET`
  representation, script included.
- An unknown app, a renderer that raises, or a body over
  `isonim_ssr_max_buffer_size` gets `500` while nothing has been sent. Once
  a streamed response has started, the connection is closed with the chunked
  body unterminated. Both are logged; a client that goes away ends the
  request.

At an `isonim_rpc` location:

- A handler that never flushes is answered when its future completes, with
  `Content-Length`. An async app that flushes `ctx.bodyWriter` streams: its
  first flush sends the status and headers (chunked), each flush goes out at
  once, and completion sends the last chunk. nginx keeps what a slow client
  has not read yet, and the writer's `unsentBytes` reports it.
- An unknown `isonim_rpc_app` gets `500`. A handler that raises or a buffer
  over `isonim_ssr_max_buffer_size` gets `500` `{"error":"internal"}`, and a
  timeout `504` `{"error":"timeout"}`, while nothing has been sent; after
  that the connection is closed without the last chunk. All are logged. When
  the client goes away, the handler's next write raises
  `ClientConnectionError`.
- On a reload, an exiting worker keeps each request until it is answered or
  `isonim_rpc_timeout` expires. With `isonim_rpc_timeout 0` it keeps a
  request only until its response header is sent (or
  `isonim_rpc_header_timeout` expires), and with both timeouts `0` it keeps
  no request at all; a long-lived stream then ends with the old worker, and
  the client has to reconnect.

At an `isonim_boundary` server a channel is `POST /_boundary/v1/channel` over
HTTP/2 (`505` for HTTP/1.x; `404` for another path, `405` for another
method). The peer's verified client certificate must carry exactly one
workload URI SAN, `NGX_HTTP_ISONIM_SPIFFE_PREFIX` (in
`src/ngx_http_isonim_module.c`) followed by `<app>/class/<class>/node/<node>`,
naming the node's own app and the class `isonim_boundary_peer_class` accepts;
otherwise the request gets `403`. The node's own certificate must carry such
a SAN too (`500` otherwise) and must not have expired (`503`). A channel
closes when either end's certificate expires, and when its peer takes none of
the output pending for it for nginx's `send_timeout` (each time the peer
reads, the timeout starts again; frames the application sends do not restart
it).

### Single-process mode

With `master_process off`, nginx serves no request after a SIGHUP
reconfiguration, with or without the module (`tests/e2e/test_single_process.nim`
keeps that control); restart nginx to apply a new configuration. The module
logs a warning once per start in this mode, and an error at each
reconfiguration.
