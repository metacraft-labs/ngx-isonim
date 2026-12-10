## e2e_apps.nim
##
## Apps compiled into the module for the end-to-end tests (built with
## `-d:ngxIsonimTestApps`, see src/apps.nim).  Each is driven over real
## nginx by a test under tests/e2e/.
##
## * `echo`, `echo_stream`: report the request they received and shape the
##   response from query parameters (test_request_context.nim).
## * `routed`: per-request routing through IsoNim's SSR router.
## * `csp`: a CSP header carrying the response's nonce (test_csp_nonce.nim).
## * `deferred`: a synchronous streaming page whose shell is sent before
##   its late part (test_streaming_debug.sh).
## * `sized`: a body of a requested size, written in flushed 1 KiB parts
##   (test_max_buffer_size.nim).
## * `async_dashboard`, `boom`: the legacy streaming fixture and a renderer
##   that raises (test_e2e.sh).
## * the server functions and the async app `rpc_echo` of rpc_app.nim
##   (test_rpc.nim).
## * the server functions of timer_app.nim, which time std/asyncdispatch
##   timers in the worker (test_event_loop_timer.nim).
## * the shared-memory zone apps `shm_test` and `shm_undeclared` of
##   shm_app.nim (test_shm_zone.nim).
## * the Boundary channel app `boundary_test` of boundary_app.nim
##   (tests/integration/t_boundary_channel.nim).
## * the streaming async apps `stream_*` of stream_app.nim
##   (test_async_streaming.nim).
## * the background task and the app `start_test` of start_app.nim
##   (test_worker_start.nim).
## * `stream_loading` of stream_loading_app.nim: a loading boundary streamed
##   after the shell and hydrated in a browser
##   (test_stream_loading_browser.nim).

import std/[json, base64, strutils, monotimes, times]
import ../../../src/app_registry
import ../../../src/ssr_router
import isonim/ssr/streaming
import async_app
import rpc_app
import timer_app
import shm_app
import boundary_app
import stream_app
import start_app
import stream_loading_app

proc echoJson(req: SsrRequest): string =
  ## The request as the renderer saw it.
  var headers = newJArray()
  for (k, v) in req.headers:
    headers.add %*[k, v]
  var cookies = newJArray()
  for (k, v) in req.cookies:
    cookies.add %*[k, v]
  var params = newJArray()
  for (k, v) in req.queryParams:
    params.add %*[k, v]
  $(%*{
    "method": req.httpMethod,
    "path": req.path,
    "rawUri": req.rawUri,
    "query": req.query,
    "host": req.host,
    "clientAddr": req.clientAddr,
    "headers": headers,
    "cookies": cookies,
    "queryParams": params,
  })

proc shape(req: SsrRequest; resp: SsrResponse) =
  ## Applies the shaping the query asks for:
  ##   status=NNN                    status code
  ##   header=Name:Value (repeat)    addHeader
  ##   cookie=name=value (repeat)    setCookie, Path=/; HttpOnly; SameSite=Lax
  ##   content_type=...              content type
  ##   redirect=URL[&redirect_status=NNN]
  for (k, v) in req.queryParams:
    case k
    of "status":
      resp.status = parseInt(v)
    of "header":
      let colon = v.find(':')
      resp.addHeader(v[0 ..< colon], v[colon + 1 .. ^1])
    of "cookie":
      let eq = v.find('=')
      resp.setCookie(v[0 ..< eq], v[eq + 1 .. ^1],
        CookieOptions(path: "/", httpOnly: true, sameSite: sameSiteLax))
    of "content_type":
      resp.contentType = v
    else:
      discard
  if req.hasQueryParam("redirect"):
    resp.redirect(req.queryParam("redirect"),
                  parseInt(req.queryParam("redirect_status", "302")))

proc echoPage(req: SsrRequest): string =
  "<html><body><div id=\"echo\" data-echo=\"" & base64.encode(echoJson(req)) &
    "\"></div></body></html>"

proc spin(ms: int) =
  ## Stands in for a late part whose data takes `ms` of work to produce.
  ## It deliberately occupies the worker: the test measures that the shell
  ## reached the client before this work finished.
  if ms <= 0: return
  let deadline = getMonoTime() + initDuration(milliseconds = ms)
  while getMonoTime() < deadline:
    discard

proc registerE2eApps*() =
  registerRpcApps()
  registerShmApps()
  registerBoundaryApps()
  registerStreamApps()
  registerStartApps()
  registerStreamLoadingApps()

  registerApp("echo", proc(req: SsrRequest; resp: SsrResponse): string =
    shape(req, resp)
    echoPage(req))

  registerStreamingApp("echo_stream",
    proc(req: SsrRequest; resp: SsrResponse; body: ResponseBody) =
      shape(req, resp)
      if resp.isRedirect:
        return
      let page = echoPage(req)
      let half = page.len div 2
      body.write(page[0 ..< half])
      body.flush()
      if req.hasQueryParam("late_header"):
        # Committed by the flush above: this must raise.
        resp.setHeader("X-Too-Late", "1")
      body.write(page[half .. ^1]))

  registerApp("routed", routedApp(
    proc(req: SsrRequest; resp: SsrResponse): seq[SsrRouteEntry] =
      @[
        SsrRouteEntry(pattern: parsePattern("/routed"),
          component: proc(): string = "<h1 id=\"page\">routed-index</h1>"),
        SsrRouteEntry(pattern: parsePattern("/routed/users/:id"),
          component: proc(): string =
            # The component reads its parameter from the request path.
            "<h1 id=\"page\">routed-user-" & req.path.split('/')[^1] &
              "</h1>"),
      ]))

  registerApp("csp", proc(req: SsrRequest; resp: SsrResponse): string =
    resp.setHeader("Content-Security-Policy",
      "default-src 'none'; script-src 'self' " & resp.cspNonceSource &
      "; object-src 'none'; base-uri 'none'")
    "<html><body><h1>CSP</h1></body></html>")

  registerStreamingApp("deferred",
    proc(req: SsrRequest; resp: SsrResponse; body: ResponseBody) =
      # The shell goes out through IsoNim's streaming renderer, which
      # flushes it at once; the late part is written and flushed after
      # `defer_ms` of work.  A synchronous renderer returns before the
      # worker's event loop turns, so the late part is plain markup:
      # content that must hydrate is streamed by an async app instead
      # (`stream_loading`).
      let deferMs = parseInt(req.queryParam("defer_ms", "0"))
      discard renderToStream(
        proc(ctx: StreamContext): string =
          "<!DOCTYPE html><html><body><h1 id=\"shell\">Shell</h1>",
        body.outputStream)
      spin(deferMs)
      body.write("<p id=\"deferred-content\">Deferred content</p>" &
        "</body></html>")
      body.flush())

  registerStreamingApp("sized",
    proc(req: SsrRequest; resp: SsrResponse; body: ResponseBody) =
      let size = parseInt(req.queryParam("size", "0"))
      var written = 0
      while written < size:
        let n = min(1024, size - written)
        body.write(repeat('x', n))
        body.flush()
        written += n)

  registerStreamingApp("async_dashboard", asyncStreamingApp)

  registerApp("boom", proc(req: SsrRequest; resp: SsrResponse): string =
    raise newException(ValueError, "boom"))
