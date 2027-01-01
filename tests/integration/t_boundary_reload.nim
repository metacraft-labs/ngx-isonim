## t_boundary_reload.nim
##
## test_boundary_listener_reloads_renewed_certificate: the node's own
## workload certificate is short-lived and is renewed well before its
## notAfter; the renewal reaches the Boundary listener by the renewal
## signal, a reload of nginx (the node agent runs the node's reload command
## once the new certificate and key are in place), and no channel outlives
## the certificate it was opened on.
##
## The node is a real nginx with eight workers and the real module
## (boundary_support.nim, shared with t_boundary_channel.nim), its Boundary
## listener's `ssl_certificate` and `ssl_certificate_key` two files the test
## replaces on renewal, as the node agent does: the key first, then the
## certificate, each by a rename.  The first certificate lives
## `firstLifetime` seconds.
##
## * The renewal reaches new channels: with a peer's channels covering every
##   worker and two calls in flight on detached requests (the peer holds
##   their replies), the certificate is renewed and nginx signalled.  New
##   channels see the renewed certificate (its serial, read from each new
##   connection's handshake), the call answered after the reload completes
##   on its old worker, and the call never answered loses its channel at
##   the old certificate's notAfter (`bcLost`), long before its own
##   deadline: no channel is open on the old certificate past its notAfter.
##   After it, a call from every worker is answered over the renewed
##   certificate.  The window the renewal opens is checked as a client meets
##   it.  A full reload on every renewal is acceptable because the peer
##   re-covers every new worker within the `Retry-After: 1` that a write
##   refused for want of a channel carries.  So a write through a new worker
##   before the peer has re-covered it is refused `503` with `Retry-After`
##   (the app's `write`, how an application answers `bcNoChannel`), and a
##   write through every new worker after that many seconds succeeds.  The
##   first write is sent before the peer starts re-covering (and again when
##   an old worker that has not yet stopped accepting took it), so a new
##   worker refuses it, and the test checks that it did (vacuity guard).
##   This check still reads
##   the clock, because the requirement does: it is stated in the seconds of
##   `Retry-After`.  On a host busy enough, the retry is refused, and that
##   is the requirement failing, not the test.  The time from the signal
##   until every new worker holds `min_channels` live channels (its own
##   status, read through the app) is measured and printed, not checked, so
##   that a slow drift stays visible.  A call through every new worker then
##   succeeds.
##   Under rr the retry's outcome alone is not checked (`underRr`): rr runs
##   one thread of all the processes at a time, so the time that passes is
##   mostly rr's.  The test then prints a line that starts with
##   `CHECKS_SKIPPED_UNDER_RR`.
## * Negative control: without the renewal signal (the certificate files
##   replaced, nginx not signalled: what a node does that reads its
##   certificate only when nginx starts), the run fails explicitly when the
##   old certificate expires: a verifying peer's new channel fails its TLS
##   handshake on the expired certificate, and a peer that does not verify
##   the node is refused `503` by the module itself.
## * Fail closed: a renewal whose new key does not match its certificate is
##   refused by nginx's reload (the old workers keep serving the old
##   certificate), and at the old certificate's notAfter every channel on it
##   is closed and no new channel opens.
## * Mutant: the peer's re-cover delayed by 2 s (`coverDelayMs`; the peer is
##   the side that re-covers): the retry after `Retry-After` is refused.
## * Mutant: the module not enforcing its own certificate's notAfter
##   (`ngx_http_isonim_boundary_ends` returning the peer's alone) keeps the
##   channel of the unanswered call open on the old certificate until the
##   call's deadline, and fails the first case.
##
## MOCKING POLICY.  As t_boundary_channel.nim's (its header): the test peer
## (h2_peer.nim) stands in for the Interior peer, and the workload
## certificates are the test's own, made with the `openssl` CLI in the
## format the module reads; the renewal signal is the SIGHUP a node agent
## (the separate program that installs a renewed certificate) sends through
## the node's reload command, sent here by the test, which installs the
## files in the node agent's order.  Everything else is real: nginx, its
## workers and their reload, TLS, HTTP/2, the module.
##
## Synchronization, never sleeps: every wait is for a condition (a frame, a
## stream's end, a worker set, a log line, a moment on the clock that a
## certificate expires at), polled on the event loop with a deadline.  Two
## waits are for a moment on the clock by design: the client's retry at the
## second its `Retry-After` names, and the mutant's 2 s delay of the peer.
##
## Run: nim c -r tests/integration/t_boundary_reload.nim  (in the dev
## shell; `just test-boundary-reload`, part of `just test-e2e`).

import std/[unittest, asyncdispatch, httpclient, json, os, osproc, strutils,
            tables, sets, sequtils, times, monotimes, net, posix, math]
import ../e2e/harness
import h2_peer

include boundary_support

const
  firstLifetime = 30          ## seconds the first certificate lives
  closeSlack = 2.0            ## seconds after a notAfter a close may take

let underRr = getEnv("RUNNING_UNDER_RR") == "1"
  ## Whether rr records this process (rr sets the variable in it).

type
  RenewalMode = enum
    rmSignal       ## the certificate renewed and nginx signalled
    rmNoSignal     ## the files replaced, nginx not signalled
    rmInvalid      ## a renewal whose key is not its certificate's, signalled

  RenewalRun = object
    failures: seq[string]           ## what the case requires and did not get
    oldSerial, newSerial: string
    firstOnOld: bool                ## every first channel was opened on the old certificate
    renewedSerials: seq[string]     ## what new channels saw after the renewal
    reloadRefused: bool             ## nginx logged the refused reload
    lostFailedLogged: bool
    doneOk: bool
    oldOpenPastExpiry: int          ## channels on the old certificate open after it
    verifyingAfter: string          ## "ok <serial>" or "error <why>"
    nonVerifyingAfter: int          ## the status a non-verifying peer got after expiry
    nonVerifyingSaw: string         ## the serial it was presented ("old", "new")
    recoverSeconds: float           ## from the renewal signal until every new
                                    ##   worker holds min_channels live channels
    refused: bool                   ## the first write after the reload was refused
    retryAfter: int                 ## the seconds its `Retry-After` named
    retryOk: bool                   ## the write through every new worker then succeeded
    retryAnswers: string            ## what the retry got, by worker
    afterReloadOk: bool             ## a call through every new worker then succeeded

proc derOf(pem: string): string =
  let derFile = pem & ".der"
  sh("openssl x509 -in " & quoteShell(pem) & " -outform DER -out " & quoteShell(derFile) & " 2>&1")
  readFile(derFile)

proc serialOf(pem: string): string =
  let (o, code) = execCmdEx("openssl x509 -in " & quoteShell(pem) & " -noout -serial")
  doAssert code == 0, o
  o.strip.split('=')[^1].toLowerAscii

proc install(src: Cert; live: Cert) =
  ## The node agent's order: the key, then the certificate, each by rename.
  for (a, b) in [(src.key, live.key), (src.pem, live.pem)]:
    copyFile(a, b & ".tmp")
    moveFile(b & ".tmp", b)

proc waitUntil(f: Fleet; t: float) =
  ## Until the clock reads `t` (epoch seconds), on the event loop.
  while epochTime() < t:
    discard waitFor f.chans[0].conn.waitChangeFor(
      max(1, min(200, int((t - epochTime()) * 1000))))

type WriteAnswer = object
  status: int
  retryAfter: int                   ## its `Retry-After`, 0 when none
  json: JsonNode

proc appWrite(port: int; tag: string): Future[WriteAnswer] {.async.} =
  ## The app's `write`, on a fresh connection, whatever its status.
  let c = newAsyncHttpClient()
  try:
    let r = await c.request("http://127.0.0.1:" & $port & "/b/write?tag=" & tag,
      HttpPost, "")
    result.status = r.code.int
    result.json = parseJson(await r.body)
    if r.headers.hasKey("Retry-After"):
      result.retryAfter = parseInt(r.headers["Retry-After"])
  finally:
    c.close()

proc writeEveryWorker(n: Node; prefix: string;
                      old: seq[int]): Future[Table[int, WriteAnswer]] {.async.} =
  ## The first `write` answer of every worker not in `old`, by pid, in waves of eight
  ## concurrent requests (fresh connections, which reuseport spreads).
  var wave = 0
  while result.len < workers:
    inc wave
    if wave > 300:
      raise newException(IOError, "only workers " & $toSeq(result.keys) &
        " answered")
    var futs: seq[Future[WriteAnswer]]
    for k in 0 ..< workers:
      futs.add appWrite(n.nginx.port, prefix & "-" & $wave & "-" & $k)
    for f in futs:
      let a = await f
      let pid = a.json["pid"].getInt
      if pid notin old and pid notin result:
        result[pid] = a

proc coverAfter(f: Fleet; delayMs: int) {.async.} =
  ## The peer's re-cover, `delayMs` late (0 in every case but the mutant's).
  if delayMs > 0:
    await sleepAsync(delayMs)
  await f.cover()

proc watchRecovery(n: Node; f: Fleet; old: seq[int]; covering: Future[void];
                   signalledAt: float): Future[(float, string)] {.async.} =
  ## Seconds from the signal until every new worker holds `min_channels`
  ## LIVE channels (the worker has read the peer's handshake, which follows
  ## the node's handshake the peer counts in `cover` by a scheduling delay),
  ## and a failure when that never happens.  (Not waitLive: the channels
  ## held on old workers share slot numbers with the new workers'.  The app
  ## port reaches the new workers only.)
  await covering
  let liveDeadline = getMonoTime() + initDuration(seconds = 10)
  while true:
    let st = await statusAll(n)
    if toSeq(st.values).allIt(it["pid"].getInt notin old and
                              it["live"].getInt >= f.minChannels):
      return (epochTime() - signalledAt, "")
    if getMonoTime() > liveDeadline:
      return (epochTime() - signalledAt,
              "a new worker never held min_channels live channels: " & $st)

proc renewalRun(module: string; mode: RenewalMode; coverDelayMs = 0): RenewalRun =
  let d = pki.dir / ("renewal-" & $mode & "-" & $getCurrentProcessId())
  removeDir(d)
  createDir(d)
  let notAfter1 = epochTime() + float(firstLifetime)
  let v1 = issue(d, "node-v1", pki.ca, "forum", "serving", "edge-node-1",
    notAfter = fromUnixFloat(notAfter1).utc.format("yyyyMMddHHmmss") & "Z")
  let notAfter1Exact = notAfter1.floor    # whole seconds, as issued
  let live = Cert(pem: d / "live.pem", key: d / "live.key")
  install(v1, live)
  result.oldSerial = serialOf(v1.pem)
  let oldDer = derOf(v1.pem)
  var n = startNode(module, nodeCert = live)
  defer: n.stop()
  let f = newFleet(n)
  waitFor f.cover()
  discard waitFor waitLive(n, f)
  result.firstOnOld = f.chans.allIt(it.conn.serverCertDer == oldDer)
  if not result.firstOnOld:
    result.failures.add "a first channel did not see the first certificate"

  # Two calls in flight, each on a request that is already over, so only
  # the module's hold keeps their workers through a reload.
  f.holdReplies = true
  let done = waitFor appCall(n.nginx.port, "/b/detached?batch=held-done&timeout_ms=60000")
  let lost = waitFor appCall(n.nginx.port, "/b/detached?batch=held-lost&timeout_ms=60000")
  let holders = @[done["pid"].getInt, lost["pid"].getInt].deduplicate
  let deadline = getMonoTime() + initDuration(seconds = 10)
  while (f.batches.getOrDefault("held-done").len < 1 or
         f.batches.getOrDefault("held-lost").len < 1) and getMonoTime() < deadline:
    discard waitFor f.chans[0].conn.waitChangeFor(50)
  if f.batches.getOrDefault("held-done").len != 1 or
      f.batches.getOrDefault("held-lost").len != 1:
    result.failures.add "the peer never received the calls"
    return
  let lostOn = f.batches["held-lost"][0][0]
  let old = n.nginx.workerPids

  # The renewal.
  let v2 = issue(d, "node-v2", pki.ca, "forum", "serving", "edge-node-1")
  result.newSerial = serialOf(v2.pem)
  let newDer = derOf(v2.pem)
  case mode
  of rmSignal, rmNoSignal:
    install(v2, live)
  of rmInvalid:
    let stray = issue(d, "stray", pki.ca, "forum", "serving", "edge-node-1")
    install(Cert(pem: v2.pem, key: stray.key), live)
  let signalledAt = epochTime()
  if mode in {rmSignal, rmInvalid}:
    n.nginx.reload(n.nginx.httpConf)          # the renewal signal: SIGHUP
  if mode == rmSignal:
    try:
      discard n.nginx.waitForWorkers(old, keep = holders)
    except OSError as e:
      result.failures.add "the reload did not complete: " & e.msg
      return
    # New connections reach the new workers only; they see the renewal.
    f.reported.clear()
    let before = f.chans.len
    # The window a renewal opens, as a client meets it.  Until a new worker
    # holds a live channel, a write reaching it is refused `bcNoChannel` at
    # once, which an application answers `503` with `Retry-After: 1`.  The
    # first write goes before the peer starts re-covering, so it is refused.
    # `waitForWorkers` does not say that the kept old workers have stopped
    # accepting: one that took the write has a channel, so it is sent again.
    var first = waitFor appWrite(n.nginx.port, "renewal-first")
    let firstDeadline = getMonoTime() + initDuration(seconds = 10)
    while first.json["pid"].getInt in old and getMonoTime() < firstDeadline:
      first = waitFor appWrite(n.nginx.port, "renewal-first")
    let refusedAt = getMonoTime()
    result.refused = first.status == 503 and
      first.json{"error"}.getStr == "bcNoChannel"
    result.retryAfter = first.retryAfter
    let covering = f.coverAfter(coverDelayMs)
    let recovering = watchRecovery(n, f, old, covering, signalledAt)
    if result.refused and result.retryAfter > 0:
      # The client's retry, at the moment its `Retry-After` names, while the
      # peer re-covers; through every new worker, each of which must take it.
      let retryAt = refusedAt + initDuration(seconds = result.retryAfter)
      let wait = (retryAt - getMonoTime()).inMilliseconds
      if wait >= 0:
        waitFor sleepAsync(int(wait) + 1)     # rounded up: never early
      let again = waitFor writeEveryWorker(n, "renewal-retry", old)
      var seen: seq[string]
      for pid, a in again:
        seen.add $pid & ":" & $a.status
      result.retryAnswers = seen.join(" ")
      result.retryOk = again.len > 0 and
        toSeq(again.values).allIt(it.status == 200 and it.json["ok"].getBool)
    let (seconds, never) = waitFor recovering
    result.recoverSeconds = seconds
    if never.len > 0:
      result.failures.add never
    if coverDelayMs > 0:
      # The mutant's run ends with its retry: the rest is the case above.
      waitFor f.closeAll()
      return
    for ch in f.chans[before .. ^1]:
      result.renewedSerials.add(
        if ch.conn.serverCertDer == newDer: result.newSerial
        elif ch.conn.serverCertDer == oldDer: result.oldSerial
        else: "other")
    if result.renewedSerials.len == 0 or
        result.renewedSerials.anyIt(it != result.newSerial):
      result.failures.add "a new channel after the renewal saw " &
        $result.renewedSerials.deduplicate & ", not the renewed " & result.newSerial
    # The call answered after the reload completes on its old worker.
    waitFor f.replyBatch("held-done")
    let okLine = "boundary_test: detached call held-done (pid " & $done["pid"].getInt & "): ok"
    let logDeadline = getMonoTime() + initDuration(seconds = 10)
    while not n.nginx.errorLogText.contains(okLine) and getMonoTime() < logDeadline:
      discard waitFor f.chans[0].conn.waitChangeFor(50)
    result.doneOk = n.nginx.errorLogText.contains(okLine)
    # From here the peer answers every call (the unanswered one has no
    # reply coming: its batch arrived while replies were held).
    f.holdReplies = false
    if not result.doneOk:
      result.failures.add "the call in flight across the reload was not answered"
    # A write through every new worker, over the renewed channels.
    let fresh = waitFor callEveryWorker(n, 1, "after-reload")
    result.afterReloadOk = fresh.len > 0 and
      toSeq(fresh.values).allIt(it["results"][0]["ok"].getBool)
    if not result.afterReloadOk:
      var peerSide: seq[string]
      for ch in f.chans:
        peerSide.add $ch.slot & (if ch.ended: ":ended" else: ":open") &
          (if ch.conn.serverCertDer == newDer: ":new" else: ":old")
      result.failures.add "a call through a new worker after the renewal failed: " & $fresh &
        "; the peer's channels (slot:state:certificate) " & $peerSide &
        "; the workers' status " & $(waitFor statusAll(n))
  elif mode == rmInvalid:
    let logDeadline = getMonoTime() + initDuration(seconds = 10)
    while not n.nginx.errorLogText.contains("key values mismatch") and
        getMonoTime() < logDeadline:
      discard waitFor f.chans[0].conn.waitChangeFor(50)
    result.reloadRefused = n.nginx.errorLogText.contains("key values mismatch") and
      n.nginx.workerPids.toHashSet == old.toHashSet

  # The old certificate's notAfter, and a moment after it.
  f.waitUntil(notAfter1Exact + closeSlack)
  for ch in f.chans:
    if ch.conn.serverCertDer == oldDer and not ch.conn.ended:
      inc result.oldOpenPastExpiry
  if result.oldOpenPastExpiry > 0:
    result.failures.add $result.oldOpenPastExpiry & " channels on the old " &
      "certificate outlived its notAfter"
  if not lostOn.conn.ended:
    result.failures.add "the channel of the unanswered call is open past the " &
      "old certificate's notAfter"
  let lostLine = "boundary_test: detached call held-lost (pid " & $lost["pid"].getInt & "): failed"
  let lostDeadline = getMonoTime() + initDuration(seconds = 5)
  while not n.nginx.errorLogText.contains(lostLine) and getMonoTime() < lostDeadline:
    discard waitFor f.chans[0].conn.waitChangeFor(50)
  result.lostFailedLogged = n.nginx.errorLogText.contains(lostLine)
  if not result.lostFailedLogged:
    result.failures.add "the unanswered call did not fail with its channel at the " &
      "old certificate's notAfter"

  # After the old notAfter: a verifying peer, and one that does not verify.
  try:
    let conn = waitFor connectPeer(f.ctx, "127.0.0.1", n.bport)
    let st = waitFor conn.openStream(f.authority)
    result.verifyingAfter = "ok " & (if conn.serverCertDer == newDer: result.newSerial
                                     elif conn.serverCertDer == oldDer: result.oldSerial
                                     else: "other") & " " & $st
    conn.close()
  except CatchableError as e:
    # The handshake's own error (asyncdispatch prefixes its traceback).
    result.verifyingAfter = "error " & e.msg.split("Exception message: ")[^1].strip
  if not result.verifyingAfter.startsWith("ok " & result.newSerial & " 200"):
    result.failures.add "after the old certificate's notAfter, a new channel " &
      "failed: " & result.verifyingAfter
  let blind = newPeerContext(pki.writer.pem, pki.writer.key, pki.ca.pem,
                             verifyServer = false)
  try:
    let conn = waitFor connectPeer(blind, "127.0.0.1", n.bport)
    result.nonVerifyingAfter = waitFor conn.openStream(f.authority)
    result.nonVerifyingSaw = (if conn.serverCertDer == newDer: "new"
                              elif conn.serverCertDer == oldDer: "old" else: "other")
    conn.close()
  except CatchableError:
    result.nonVerifyingAfter = -1
  if mode == rmSignal:
    f.reported.clear()
    waitFor f.cover()
    let after = waitFor callEveryWorker(n, 1, "after-expiry")
    for pid, a in after:
      if not a["results"][0]["ok"].getBool:
        result.failures.add "after the old certificate's notAfter: " & $a
  waitFor f.closeAll()

proc show(r: RenewalRun) =
  echo "    old ", r.oldSerial, ", renewed ", r.newSerial, "; new channels saw ",
    r.renewedSerials.deduplicate, "; old open past notAfter ", r.oldOpenPastExpiry,
    "; after it: verifying peer ", r.verifyingAfter, ", non-verifying ",
    r.nonVerifyingAfter, " (presented the ", r.nonVerifyingSaw, " certificate)",
    "; re-covered ", formatFloat(r.recoverSeconds, ffDecimal, 3), " s after the signal",
    "; first write refused ", r.refused, " (Retry-After ", r.retryAfter,
    "), its retry by worker (pid:status) ", r.retryAnswers
  if r.failures.len > 0:
    echo "    failures: ", r.failures.join("\n      ")

suite "test_boundary_listener_reloads_renewed_certificate":
  test "the renewal reaches new channels; nothing outlives the old certificate":
    let r = renewalRun(testModule(), rmSignal)
    r.show
    check r.firstOnOld
    check r.renewedSerials.len > 0 and r.renewedSerials.allIt(it == r.newSerial)
    check r.doneOk
    check r.recoverSeconds > 0
    # Vacuity guard: the window was met, and the refusal named a retry.
    check r.refused
    check r.retryAfter == 1
    if underRr:
      echo "CHECKS_SKIPPED_UNDER_RR 1: a write refused for want of a channel " &
        "succeeds on its retry after Retry-After (", r.retryAnswers,
        "; re-covered ", formatFloat(r.recoverSeconds, ffDecimal, 3), " s)"
    else:
      check r.retryOk
    check r.afterReloadOk
    check r.lostFailedLogged
    check r.oldOpenPastExpiry == 0
    check r.nonVerifyingAfter == 200 and r.nonVerifyingSaw == "new"
    check r.failures.len == 0

  test "mutant: the re-cover delayed by 2 s":
    let r = renewalRun(testModule(), rmSignal, coverDelayMs = 2000)
    r.show
    check r.refused
    check r.retryAfter == 1
    # The falsified property: the retry after Retry-After is refused.
    check ":503" in r.retryAnswers
    check not r.retryOk

  test "negative control: without the renewal signal the run fails at the old notAfter":
    let r = renewalRun(testModule(), rmNoSignal)
    r.show
    # It fails explicitly, on the expired certificate, not on anything else:
    # the verifying peer's handshake fails, and the node is still presenting
    # the old certificate.
    check r.failures.anyIt("after the old certificate's notAfter, a new channel failed" in it)
    check r.verifyingAfter.startsWith("error ")
    check r.nonVerifyingSaw == "old"
    # The module itself refuses a peer that does not verify it.
    check r.nonVerifyingAfter == 503
    check r.oldOpenPastExpiry == 0

  test "an invalid renewal fails closed":
    let r = renewalRun(testModule(), rmInvalid)
    r.show
    check r.reloadRefused
    check r.oldOpenPastExpiry == 0
    check r.lostFailedLogged
    check r.verifyingAfter.startsWith("error ")
    check r.nonVerifyingSaw == "old"
    check r.nonVerifyingAfter == 503

  test "mutant: the node's own certificate's notAfter not enforced":
    let module = buildMutant("own-expiry-ignored", "src/ngx_http_isonim_module.c",
      "    if (ch->own_not_after > 0 && ch->own_not_after < ch->peer_not_after) {",
      "    if (0) {   /* MUTANT: own notAfter ignored */")
    let r = renewalRun(module, rmSignal)
    r.show
    check r.failures.anyIt("outlived its notAfter" in it)
