## stream_loading_app.nim
##
## `stream_loading`: a page whose loading boundary is streamed after the
## shell and hydrated in the browser (tests/e2e/test_stream_loading_browser.nim,
## whose client is tests/e2e/browser/stream_loading_client.nim).  Registered
## by e2e_apps.nim and served at an `isonim_rpc` location: an async app, so
## the worker's event loop turns between the shell and the content, which is
## what lets the boundary's value answer after the shell was sent.
##
## The page, under a nonce-based Content-Security-Policy:
##
## * the shell: IsoNim's hydration bootstrap, then a `ui:` page whose
##   boundary is `streamLoading` over an async value (`createAsync`), with
##   its fallback between markers; `renderToStream` adds the swap function
##   and the answers recorded so far (the value's call, pending);
## * the chunk: when the value's service answers, the answers script, the
##   content in a `<template>` keyed as the shell would have keyed it, and
##   the swap (`$dl`);
## * `finishStream`, which ends a boundary still waiting and marks a call
##   still pending as absent.
##
## The value's service is wrapped by an `AnswerRecorder` (`server` policy),
## so the answer reaches the client with the page and the client's replay
## takes it instead of asking.  Query parameters:
##
## * `port=P`: the service answers once it has read one byte from
##   `127.0.0.1:P` (a socket the test holds), so the test decides when the
##   content is sent relative to the shell and to hydration; otherwise
##   `defer_ms=N` (default 0) is a timer;
## * `client=early|late|none`: where the page loads its client
##   (`/static/stream_loading_client.js`): right after the shell (it
##   hydrates before the content arrives), after `finishStream` (it hydrates
##   after the swap), or not at all (default);
## * `record=off`: the service is not wrapped, so no answer is sent (the
##   negative control: the client has to ask for it);
## * `wait_ms=N` (default 5000): how long the page waits for the boundary
##   before `finishStream` ends it;
## * `layout=top`: the boundary is the root's only child, with no element
##   around it (see `topBody`).
##
## The markup must be the one the client builds, element for element: the
## client adopts the n-th server element as its n-th element, so the two
## `ui` blocks below and in the client are written alike.

import std/[asyncdispatch, asyncnet, strutils]
import isonim/server/context
import isonim/core/owner
# `createAsync`'s generic code assigns its signals where it is instantiated,
# so the module that calls it needs the signal operations in scope.
import isonim/core/signals
import isonim/services/async_value
import isonim/ssr/[streaming, markers, answers, escape]
import isonim/dsl/ui
import ../../../src/app_registry

const
  Question* = "greeting"
    ## The one question the page asks.
  ClientScript* = "/static/stream_loading_client.js"

proc answerFor*(question: string): string =
  ## The server's answer to `question`.
  "Hello from the server: " & question

proc gatedAnswer(port, deferMs: int): proc(q: string): Future[string] =
  ## The service: answers after the test's byte arrives (`port` > 0) or
  ## after `deferMs`.
  result = proc(q: string): Future[string] {.async.} =
    if port > 0:
      let sock = newAsyncSocket()
      try:
        await sock.connect("127.0.0.1", Port(port))
        discard await sock.recv(1)
      finally:
        sock.close()
    else:
      await sleepAsync(deferMs)
    return answerFor(q)

proc greetingView(av: AsyncValue[string]): proc(): string =
  result = proc(): string =
    ui:
      span(id = "greeting"): text av.read

proc greetingFallback(): string =
  ui:
    span(class = "loading"): text "Loading..."

proc pageBody(sc: StreamContext; av: AsyncValue[string]): string =
  ## The hydrated part of the page.  The boundary is rendered inline, where
  ## its markup goes, so that it takes its hydration key in document order.
  ui:
    section(id = "page"):
      tdiv(id = "host"):
        raw sc.streamLoading(greetingView(av), greetingFallback)
      p(id = "after"): text "after the boundary"

proc topBody(sc: StreamContext; av: AsyncValue[string]): string =
  ## `layout=top`: the boundary is the hydrated root's only child.  The
  ## root itself is not hydrated (the client renders into it), so the
  ## boundary's placeholder survives hydration: only the page's hydrated
  ## state keeps the swap off the client's nodes.
  sc.streamLoading(greetingView(av), greetingFallback)

proc pageHead(nonce: string): string =
  ## Everything before the hydrated root: the bootstrap that creates `_$HY`
  ## (the answers scripts write into it) comes first.
  "<!DOCTYPE html><html><head><meta charset=\"utf-8\">" &
    "<title>streamLoading</title>" & generateHydrationScript(nonce = nonce) &
    "</head><body><div id=\"root\">"

proc clientTag(nonce: string): string =
  "<script nonce=\"" & nonce & "\" src=\"" & ClientScript & "\"></script>"

proc streamLoadingPage(ctx: RequestContext): Future[void] {.async.} =
  let req = ctx.request
  let resp = ctx.response
  let body = ctx.bodyWriter
  let port = parseInt(req.queryParam("port", "0"))
  let deferMs = parseInt(req.queryParam("defer_ms", "0"))
  let waitMs = parseInt(req.queryParam("wait_ms", "5000"))
  let client = req.queryParam("client", "none")
  let top = req.queryParam("layout", "page") == "top"
  let nonce = resp.cspNonce
  # Scripts run only with the nonce; the client's own service may call the
  # answer endpoint (connect-src 'self'), which the test counts.
  resp.setHeader("Content-Security-Policy",
    "default-src 'none'; script-src " & resp.cspNonceSource &
    "; connect-src 'self'; base-uri 'none'")
  resp.contentType = "text/html; charset=utf-8"
  let rec = newAnswerRecorder()
  var service = gatedAnswer(port, deferMs)
  if req.queryParam("record", "on") != "off":
    service = rec.record("greeting", service)
  let allDone = newFuture[void]("stream_loading: boundaries resolved")
  var sr: StreamResult
  var dispose: proc()
  createRoot proc(d: proc()) =
    dispose = d
    let av = createAsync(proc(): string = Question, service)
    sr = renderToStream(proc(sc: StreamContext): string =
      pageHead(nonce) &
        (if top: topBody(sc, av) else: pageBody(sc, av)) & "</div>"
    , body.outputStream, StreamOptions(nonce: nonce, answers: rec,
      onCompleteAll: proc() =
        if not allDone.finished: allDone.complete()))
  try:
    if client == "early":
      body.write(clientTag(nonce))
      body.flush()
    discard await withTimeout(allDone, waitMs)
    sr.ctx.finishStream()
    if client == "late":
      body.write(clientTag(nonce))
    body.write("</body></html>")
    body.flush()
  finally:
    dispose()

proc registerStreamLoadingApps*() =
  registerAsyncApp("stream_loading", streamLoadingPage)
