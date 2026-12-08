## timer_app.nim
##
## Server functions compiled into the end-to-end module (imported by
## e2e_apps.nim) that time std/asyncdispatch timers inside the worker,
## driven over real nginx by tests/e2e/test_event_loop_timer.nim.  Their
## endpoints are `/api/timer_app/<proc>`.  Every time is measured in the
## worker with the monotonic clock, so neither curl's nor the connection's
## latency is part of it.
##
## * `hold`: awaits `sleepAsync(ms)`, so a timer that far ahead is pending
##   on the worker's event loop meanwhile; answers how long it waited.
##   `holdsNow` tells how many are waiting.
## * `deadline`: a `withTimeout` deadline of `ms` over a future that never
##   completes, so the deadline is what ends the wait.
## * `yieldTurns`: `turns` awaits of `sleepAsync(0)`, each a round of the
##   event loop: more rounds than one pump runs (src/async_loop.nim's
##   `maxRoundsPerPump`) leave the rest for the loop's next turn.
##
## `deadline` and `yieldTurns` answer a `Timing`.

{.used.}   # e2e_apps.nim imports it for the server functions it registers alone

import std/[monotimes, times]
import isonim/server/[pragma, rpc]

type Timing* = object
  ms*: int           ## how long the wait took
  afterHoldMs*: int  ## from the latest `hold` arming its timer to this
                     ## wait's start
  holdsLeft*: int    ## the `hold` calls still waiting when it ended

var
  holds: int           ## how many `hold` calls are waiting right now
  heldSince: MonoTime  ## when the latest `hold` armed its timer

proc hold(ms: int): Future[int] {.server(auth = aPublic, csrf = csrfAnon).} =
  let started = getMonoTime()
  heldSince = started
  inc holds
  try:
    await sleepAsync(ms)
  finally:
    dec holds
  return int((getMonoTime() - started).inMilliseconds)

proc holdsNow(): Future[int] {.server(auth = aPublic, csrf = csrfAnon).} =
  ## Lets a test wait until a `hold` is waiting.
  return holds

proc timingSince(started: MonoTime): Timing =
  Timing(ms: int((getMonoTime() - started).inMilliseconds),
         afterHoldMs: int((started - heldSince).inMilliseconds),
         holdsLeft: holds)

proc deadline(ms: int): Future[Timing] {.server(auth = aPublic, csrf = csrfAnon).} =
  let started = getMonoTime()
  let never = newFuture[void]("timer_app.deadline: never completes")
  discard await withTimeout(never, ms)
  return timingSince(started)

proc yieldTurns(turns: int): Future[Timing] {.server(auth = aPublic, csrf = csrfAnon).} =
  let started = getMonoTime()
  for _ in 1 .. turns:
    await sleepAsync(0)
  return timingSince(started)
