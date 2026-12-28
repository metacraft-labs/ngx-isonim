## test_event_loop_timer.nim
##
## The timer that runs Nim's event loop inside the worker (src/async_loop.nim's
## `pump` and `ngx_http_isonim_async_arm` in src/ngx_http_isonim_module.c)
## against real nginx with the real module (tests/e2e/harness.nim), driving
## the server functions of tests/e2e/apps/timer_app.nim over HTTP.  One
## worker process, so every request below is served by the same worker and
## the same event loop.
##
## Every pump ends by arming that one nginx timer, for the dispatcher's next
## due timer or for the next turn while work is left.  nginx's `ngx_add_timer`
## keeps an armed timer's old expiry when the new one is less than
## `NGX_TIMER_LAZY_DELAY` (300 ms) away from it (src/event/ngx_event_timer.h,
## https://github.com/nginx/nginx/blob/release-1.28.3/src/event/ngx_event_timer.h).
## The pump that `nim_handle_rpc` runs for a new request finds the timer
## still armed for the Nim timer that was due first until then; when the
## request's handler adds one due sooner, the expiry must still move to it,
## or a std/asyncdispatch timer inside nginx (`sleepAsync`, `withTimeout`, a
## deadline) runs up to 300 ms late.
##
## Each test keeps a later timer pending with `hold` (one request), waits
## until the hold is waiting, then sends the timed request, whose handler
## starts its wait `afterHoldMs` (δ) after the hold armed its timer.  Both
## the question and the timed request go over one connection kept open, so δ
## holds no start of a program (a curl for each made δ 170 to 220 ms under a
## recorder).
## Nothing else reaches the worker until the timed request has answered, so
## no other event runs the loop sooner.  Times are measured in the worker.
##
## * A 200 ms deadline (`withTimeout`) armed while a 450 ms hold is pending.
##   Its pump asks for about 201 ms, 250 - δ ms before the armed expiry; had
##   nginx kept that expiry, the deadline would fire with the hold, 450 - δ ms
##   after it was armed.  It must fire 200 ms or more, and less than 330 ms,
##   after it was armed: 130 ms of slack for a loaded host to wake the
##   worker, and with δ under 80 ms (`maxLeadMs`) still 40 ms short of the
##   370 ms that is the earliest the kept expiry fires.
## * 200 rounds of the loop (`yieldTurns`) while a 280 ms hold is pending.
##   The pump stops after 64 rounds (`maxRoundsPerPump`) with work still due
##   and arms the timer for the next turn, 280 - δ ms before the armed expiry;
##   had nginx kept that expiry, the rest would wait for the hold, 200 ms or
##   more with δ under 80 ms.  Three more pumps, a turn apart, finish the
##   rounds in a few milliseconds: all of them must take less than 120 ms,
##   which leaves more than 100 ms of slack and is still 80 ms short of what
##   the kept expiry costs.
##
## Both also check that the hold was still waiting when the timed wait
## ended, and that the hold ended on time (within 130 ms after its own
## duration): replacing the expiry must not lose the later timer.
##
## A run in which the timed wait started `maxLeadMs` or more after the hold
## (a host too loaded to send the request promptly: the kept expiry would
## then fire too close to the bound to tell) is not counted; it is repeated
## until one counts, for `arrangeLimit` at most.  That limit guards against a
## host on which none ever does: the test then fails with "setup never fast
## enough".  The bounds on the times are not eased by it.
##
## Falsifying mutation (`buildMutant`): the timer re-armed with
## `ngx_add_timer` alone, as the module did before, fails both: the deadline
## fires after 330 ms or more, and the rounds take 120 ms or more.
##
## No mocks.
##
## Run: nim c -r tests/e2e/test_event_loop_timer.nim  (in the dev shell)

import std/[unittest, strutils, json, osproc, streams, times, monotimes,
            httpclient]
import harness

const locations = """
    location /api/ { isonim_rpc on; }
"""

const anonToken = "e2e-anon-token"

const maxLeadMs = 80
  ## A run counts when the timed wait started less than this long after the
  ## hold armed its timer (see the module documentation).

const arrangeLimit = initDuration(seconds = 60)
  ## How long runs are repeated until one counts.

type Run = object
  ms: int           ## the timed wait, measured in the worker
  afterHoldMs: int  ## δ: from the hold arming its timer to the timed wait's start
  holdsLeft: int    ## holds still waiting when the timed wait ended
  heldMs: int       ## how long the hold waited
  runs: int         ## runs made until one counted

proc rpcArgs(n: Nginx; fn, body: string): seq[string] =
  ## curl arguments for a call of timer_app.nim's `fn`, as the generated
  ## client sends it.
  let origin = "http://127.0.0.1:" & $n.port
  @["-sS", "-i", "--max-time", "5", "-X", "POST",
    "-H", "Content-Type: application/json",
    "-H", "Origin: " & origin,
    "-H", "Sec-Fetch-Site: same-origin",
    "-H", "X-CSRF-Token: " & anonToken,
    "-H", "Cookie: __Host-Anon-CSRF=" & anonToken,
    "--data-binary", body, n.url("/api/timer_app/" & fn)]

proc answer(fn, raw: string): JsonNode =
  ## The JSON value of a server function's 200 response (`curl -i` output).
  let resp = splitResponse(raw)
  doAssert resp.statusLine == "HTTP/1.1 200 OK",
    fn & " answered " & resp.statusLine & ": " & resp.body
  parseJson(resp.body)

proc call(client: HttpClient; n: Nginx; fn, body: string): JsonNode =
  ## The same call over `client`'s open connection.
  let origin = "http://127.0.0.1:" & $n.port
  let r = client.request(n.url("/api/timer_app/" & fn), HttpPost, body,
    newHttpHeaders({"Content-Type": "application/json", "Origin": origin,
      "Sec-Fetch-Site": "same-origin", "X-CSRF-Token": anonToken,
      "Cookie": "__Host-Anon-CSRF=" & anonToken}))
  let answered = r.body
  doAssert r.status == "200 OK", fn & " answered " & r.status & ": " & answered
  parseJson(answered)

proc underHold(n: Nginx; holdMs: int; fn, body: string): Run =
  ## Starts `hold(holdMs)` (a curl in the background), waits (bounded)
  ## until it is waiting, calls `fn` with `body`, and collects both answers.
  ## A run whose timed wait started `maxLeadMs` or more after the hold's
  ## timer does not count and is repeated; if none counted within
  ## `arrangeLimit`, that is a failure, raised here.
  let client = newHttpClient(timeout = 30_000)
  defer: client.close()
  let arrangeEnd = getMonoTime() + arrangeLimit
  var run = 0
  while true:
    inc run
    let hold = startProcess("curl",
      args = n.rpcArgs("hold", "{\"ms\": " & $holdMs & "}"), options = {poUsePath})
    # A bound against a hang: curl has to start first.
    let deadline = getMonoTime() + initDuration(seconds = 30)
    while client.call(n, "holdsNow", "{}").getInt != 1:
      doAssert getMonoTime() < deadline, "the hold never started waiting"
    let t = client.call(n, fn, body)
    let held = hold.outputStream.readAll()
    let code = hold.waitForExit()
    hold.close()
    doAssert code == 0, "hold: curl exited with " & $code
    result = Run(ms: t["ms"].getInt, afterHoldMs: t["afterHoldMs"].getInt,
                 holdsLeft: t["holdsLeft"].getInt,
                 heldMs: answer("hold", held).getInt, runs: run)
    if result.afterHoldMs < maxLeadMs:
      return
    if getMonoTime() >= arrangeEnd:
      raise newException(CatchableError, "setup never fast enough: in " &
        $run & " runs over " & $arrangeLimit.inSeconds & " s the timed wait " &
        "never started within " & $maxLeadMs & " ms of the hold; last " & $result)

suite "the event loop's timer against real nginx":
  let module = testModule()
  let n = startNginx(module, locations)

  test "a deadline armed while a later timer is pending fires on time":
    let r = n.underHold(450, "deadline", """{"ms": 200}""")
    echo "    ", r
    # The arrangement: the hold was armed first, and soon enough before.
    check r.afterHoldMs >= 0 and r.afterHoldMs < maxLeadMs
    check r.ms >= 200 and r.ms < 330
    check r.holdsLeft == 1
    check r.heldMs >= 450 and r.heldMs < 580

  test "work left for the next turn runs then while a later timer is pending":
    let r = n.underHold(280, "yieldTurns", """{"turns": 200}""")
    echo "    ", r
    check r.afterHoldMs >= 0 and r.afterHoldMs < maxLeadMs
    check r.ms < 120
    check r.holdsLeft == 1
    check r.heldMs >= 280 and r.heldMs < 410

  test "falsifying mutation: re-armed with ngx_add_timer alone, both run late":
    let mutant = buildMutant("lazy-rearm", "src/ngx_http_isonim_module.c",
      "    if (ev->timer_set) {\n" &
      "        ngx_del_timer(ev);\n" &
      "    }\n" &
      "    if (msec >= 0) {\n" &
      "        ngx_add_timer(ev, (ngx_msec_t) msec);\n" &
      "    }\n",
      "    if (msec < 0) {\n" &
      "        if (ev->timer_set) {\n" &
      "            ngx_del_timer(ev);\n" &
      "        }\n" &
      "        return;\n" &
      "    }\n" &
      "    ngx_add_timer(ev, (ngx_msec_t) msec);\n")
    let m = startNginx(mutant, locations)
    var d, y: Run
    try:
      d = m.underHold(450, "deadline", """{"ms": 200}""")
      y = m.underHold(280, "yieldTurns", """{"turns": 200}""")
    finally:
      m.stop()
    echo "    mutant: ", d, "\n            ", y
    check d.afterHoldMs < maxLeadMs and y.afterHoldMs < maxLeadMs
    check d.ms >= 330
    check y.ms >= 120

  n.stop()
  test "nginx logged no alert":
    check "[alert]" notin n.errorLogText
