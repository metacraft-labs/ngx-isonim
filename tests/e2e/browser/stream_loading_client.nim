## stream_loading_client.nim
##
## The browser half of the `stream_loading` page
## (tests/e2e/apps/stream_loading_app.nim): the same page built with the web
## renderer, hydrated over the server's markup.  Its async value's service is
## wrapped by an `AnswerReplay`, so while the page hydrates it answers from
## the answers the server streamed with the page instead of asking; the
## loading boundary (`Loading`) adopts the server's content, or, when the
## client runs before the content arrived, keeps its own nodes and shows the
## answer the content's chunk delivers.
##
## Built by tests/e2e/test_stream_loading_browser.nim:
##   nim js -d:isonimHydrateAnswers -o:<www>/stream_loading_client.js \
##     tests/e2e/browser/stream_loading_client.nim
##
## What the browser test reads, on `window`:
##
## * `__ngxClientCalls`: how many times the client's own service was called
##   (it would fetch the answer from `/stream-loading-answer`);
## * `__ngxStreamLoading()`: `{hydrated, misses, mismatches, replayed}`,
##   read when asked (a call the replay makes after hydration, for an entry
##   the server marked absent, counts too).
##
## `?replay=off` in the page's URL builds the value over the service itself
## (the negative control: the client then asks); `?layout=top` builds the
## server's `layout=top` page.

import std/jsffi
import nim_everywhere/async_compat
import isonim/rxcore
import isonim/core/owner
import isonim/services/[async_value, deferred]
import isonim/web/[dom_api, web_renderer, hydration]
import isonim/web/loading as webLoading
import isonim/web/answers as webAnswers
import isonim/dsl/ui

const Question = "greeting"
  ## The page's one question; the same as the server's.

proc fetchAnswer(q: string): PlatformFuture[string] =
  ## The client's own service: counts the call, then asks the server.
  let d = newDeferred[string]("stream_loading: client fetch")
  let onText = proc(text: cstring) = d.resolve($text)
  let onError = proc(message: cstring) = d.reject($message)
  {.emit: ["""
    globalThis.__ngxClientCalls = (globalThis.__ngxClientCalls || 0) + 1;
    fetch('/stream-loading-answer?q=' + encodeURIComponent(""", cstring(q), """))
      .then(function (r) { return r.text(); })
      .then(function (t) { """, onText, """(t); },
            function (e) { """, onError, """(String(e)); });
  """].}
  d.future

proc replayWanted(): bool =
  {.emit: [result, " = !/[?&]replay=off(&|$)/.test(location.search);"].}

proc clientPage(r: WebRenderer; av: AsyncValue[string]): Element =
  ## The server's `pageBody`, element for element.
  let body = proc(): Element =
    ui(r):
      span(id = "greeting"): text av.read
  let fallback = proc(): Element =
    ui(r):
      span(class = "loading"): text "Loading..."
  var host: Element
  ui(r):
    section(id = "page"):
      tdiv(ref = host, id = "host"):
        block:
          webLoading.Loading(r, host, body, fallback)
      p(id = "after"): text "after the boundary"

proc topLayout(): bool =
  {.emit: [result, " = /[?&]layout=top(&|$)/.test(location.search);"].}

proc topPage(r: WebRenderer; root: Element; av: AsyncValue[string]): Node =
  ## The server's `topBody`: the boundary straight in the root, which
  ## hydration renders into without adopting it.
  let body = proc(): Element =
    ui(r):
      span(id = "greeting"): text av.read
  let fallback = proc(): Element =
    ui(r):
      span(class = "loading"): text "Loading..."
  webLoading.Loading(r, root, body, fallback)
  root.Node.firstChild

proc start() =
  var rp: AnswerReplay = nil
  var service: proc(q: string): PlatformFuture[string] = fetchAnswer
  if replayWanted():
    rp = openAnswerReplay()
    service = rp.replay("greeting", fetchAnswer)
  let root = document.getElementById("root")
  let r = WebRenderer()
  var av: AsyncValue[string]
  createRoot proc(dispose: proc()) =
    av = createAsync(proc(): string = Question, service)
    if topLayout():
      hydrate(proc(): Node = topPage(r, root, av), root)
    else:
      hydrate(proc(): Node = Node(clientPage(r, av)), root)
  if rp != nil:
    rp.close()
  let readState = proc(): JsObject =
    result = newJsObject()
    result["hydrated"] = true
    result["misses"] = (if rp == nil: 0 else: rp.misses)
    result["mismatches"] = hydrationMismatches()
    result["replayed"] = rp != nil
  {.emit: ["globalThis.__ngxStreamLoading = ", readState, ";"].}

start()
