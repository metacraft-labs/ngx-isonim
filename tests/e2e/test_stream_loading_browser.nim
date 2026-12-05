## test_stream_loading_browser.nim
##
## A loading boundary streamed after the shell and hydrated in a browser:
## real nginx with the real module (harness.nim) serves the
## `stream_loading` page (apps/stream_loading_app.nim) at an `isonim_rpc`
## location, under a nonce-based Content-Security-Policy.
##
## * test_stream_loading_content_after_shell_under_nonce: over a raw
##   socket, the shell arrives whole (the fallback between markers, the
##   swap function, the answers script with the value's call pending, the
##   rest of the page after the boundary) while the value's service is
##   still waiting for a byte on a socket this test holds; only after the
##   test sends it does the chunk arrive: the answers script with the
##   answer, then the `<template>` whose content carries the boundary's
##   content keys (`<n>c1`), then the swap; then the end of the page.
##   Every `<script` carries the response's nonce, which is the one in the
##   CSP header (128 bits).  The order is established by data arriving, not
##   by time.
## * test_stream_loading_hydrates_in_the_browser: Chromium, through
##   Playwright's library (browser/stream_loading.cjs), hydrates the page
##   with browser/stream_loading_client.nim (built here with
##   `-d:isonimHydrateAnswers`): after the swap, the content the swap
##   inserted is adopted, with no miss, no hydration mismatch and no call
##   to the client's service; before the chunk, the client keeps its own
##   nodes and shows the answer the chunk delivers, with no call, also
##   with the boundary straight in the hydrated root.  Negative controls in
##   the same run: with no answers sent (`record=off`) or no replay
##   (`replay=off`) the client calls its service, and both the call counter
##   and the request log see it.
## * Falsifying mutation: the swap function without its hydrated-page
##   guard (in a copy of IsoNim's `ssr/streaming.nim`) puts the server's
##   content beside the client's when the boundary is straight in the
##   root, and the before-the-chunk scenario of that layout fails.
##
## The browser: Playwright's library (`playwright-core`) and the Chromium
## build nixpkgs packages for it, from the flake's `e2e-browser` output
## (`NGX_ISONIM_E2E_BROWSER` names a built one; otherwise this test builds
## it with `nix build`).  Node runs the driver.
##
## No mocks: the page, the module, nginx, the client and the browser are
## real.  The one stand-in is the socket that releases the server's answer
## (in the driver as here), which makes the order of shell, hydration and
## content deterministic instead of timed.
##
## Run: nim c -r tests/e2e/test_stream_loading_browser.nim  (in the dev shell)

import std/[unittest, strutils, sequtils, json, os, osproc, net, nativesockets,
            times, monotimes, base64, posix, streams]
import harness

const
  Answer = "Hello from the server: greeting"
  StepTimeoutMs = 10_000

proc wwwDir(): string =
  ## Where the client bundle is built, served at /static/.
  getTempDir() / ("ngx-isonim-stream-loading-" & $getCurrentProcessId())

proc locationsFor(www: string): string =
  "    location /stream-loading/ { isonim_rpc on; isonim_rpc_app stream_loading; }\n" &
  "    location = /stream-loading-answer { default_type text/plain; " &
    "return 200 \"asked by the client\"; }\n" &
  "    location /static/ { alias " & www & "/; }\n"

proc buildClient(www: string) =
  ## The client bundle, against the sibling IsoNim and nim-everywhere.
  createDir(www)
  let ws = repoRoot.parentDir
  let (output, code) = execCmdEx("nim js -d:isonimHydrateAnswers -d:release " &
    "--hints:off --path:" & quoteShell(ws / "isonim/src") &
    " --path:" & quoteShell(ws / "nim-everywhere/src") &
    " -o:" & quoteShell(www / "stream_loading_client.js") & " " &
    quoteShell(repoRoot / "tests/e2e/browser/stream_loading_client.nim"))
  if code != 0:
    raise newException(OSError, "building the client failed:\n" & output)

proc browserDir(): string =
  ## node, playwright-core and the Chromium build (the flake's e2e-browser).
  result = getEnv("NGX_ISONIM_E2E_BROWSER")
  if result.len == 0:
    let (output, code) = execCmdEx("nix build --no-link --print-out-paths " &
      quoteShell(repoRoot & "#e2e-browser"))
    if code != 0:
      raise newException(OSError, "building e2e-browser failed:\n" & output)
    result = output.strip.splitLines[^1]

type Scenario = object
  name: string
  ok: bool
  failures: seq[string]
  observed: JsonNode

proc runDriver(n: Nginx; only = ""): tuple[code: int; scenarios: seq[Scenario]; log: string] =
  ## Runs browser/stream_loading.cjs against `n`.
  let browser = browserDir()
  putEnv("PLAYWRIGHT_BROWSERS_PATH", browser / "browsers")
  putEnv("PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS", "true")
  var args = @[repoRoot / "tests/e2e/browser/stream_loading.cjs",
               "http://127.0.0.1:" & $n.port, browser / "lib/playwright-core"]
  if only.len > 0: args.add only
  let p = startProcess(browser / "bin/node", args = args,
                       options = {poStdErrToStdOut})
  result.log = p.outputStream.readAll()
  result.code = p.waitForExit()
  p.close()
  for line in result.log.splitLines:
    if line.startsWith("SCENARIO "):
      let j = parseJson(line["SCENARIO ".len .. ^1])
      var s = Scenario(name: j["name"].getStr, ok: j["ok"].getBool,
                       observed: j{"observed"})
      if s.observed == nil: s.observed = newJNull()
      for f in j["failures"]: s.failures.add f.getStr
      result.scenarios.add s

proc find(r: seq[Scenario]; name: string): Scenario =
  for s in r:
    if s.name == name: return s
  Scenario(name: name, ok: false, failures: @["the scenario did not run"],
           observed: newJNull())

proc report(s: Scenario) =
  if not s.ok:
    echo "    ", s.name, ": ", s.failures.join("; ")
    echo "    observed: ", $s.observed

# --- The raw-socket half ----------------------------------------------------

proc readable(s: Socket; deadline: MonoTime): bool =
  let left = (deadline - getMonoTime()).inMilliseconds
  if left <= 0: return false
  var pfd = TPollfd(fd: cint(s.getFd), events: POLLIN)
  let ready = posix.poll(addr pfd, 1, cint(left))
  if ready < 0: raiseOSError(osLastError())
  ready > 0

proc readUntil(s: Socket; raw: var string; done: proc(raw: string): bool;
               timeoutMs = StepTimeoutMs): bool =
  ## Reads into `raw` until `done(raw)` or the peer closes (false then, as
  ## on a timeout).
  let deadline = getMonoTime() + initDuration(milliseconds = timeoutMs)
  while not done(raw):
    if not s.readable(deadline): return false
    var buf = newString(65536)
    let n = posix.recv(s.getFd, addr buf[0], 65536, 0)
    if n < 0: raiseOSError(osLastError())
    if n == 0: return done(raw)
    buf.setLen(n)
    raw.add buf
  true

proc dechunk(raw: string; start: int): string =
  ## The body of a chunked response so far (complete chunks only).
  var i = start
  while true:
    let eol = raw.find("\r\n", i)
    if eol < 0: return
    let size = parseHexInt(raw[i ..< eol].split(';')[0].strip())
    if size == 0 or eol + 2 + size + 2 > raw.len: return
    result.add raw[eol + 2 ..< eol + 2 + size]
    i = eol + 4 + size

proc headerOf(raw, name: string): seq[string]

proc bodyOf(raw: string): string =
  ## The body received so far: decoded when chunked, as it came otherwise
  ## (an error page).
  let sep = raw.find("\r\n\r\n")
  if sep < 0: ""
  elif "chunked" in raw.headerOf("Transfer-Encoding"): dechunk(raw, sep + 4)
  else: raw[sep + 4 .. ^1]

proc headerOf(raw, name: string): seq[string] =
  let sep = raw.find("\r\n\r\n")
  if sep < 0: return
  for line in raw[0 ..< sep].split("\r\n")[1 .. ^1]:
    let colon = line.find(':')
    if colon > 0 and cmpIgnoreCase(line[0 ..< colon], name) == 0:
      result.add line[colon + 1 .. ^1].strip()

proc between(s, before, after: string): string =
  let a = s.find(before)
  if a < 0: return ""
  let start = a + before.len
  let e = s.find(after, start)
  if e < 0: "" else: s[start ..< e]

const AnswersMark = "(function(h,n){if(!h)return;"
  ## The start of every answers script (once per script).

suite "test_stream_loading":
  let www = wwwDir()
  buildClient(www)
  let module = testModule()
  let n = startNginx(module, locationsFor(www))

  test "test_stream_loading_content_after_shell_under_nonce":
    let gate = newSocket()
    gate.setSockOpt(OptReuseAddr, true)
    gate.bindAddr(Port(0), "127.0.0.1")
    gate.listen()
    let gatePort = int(gate.getLocalAddr()[1])
    let c = newSocket()
    c.connect("127.0.0.1", Port(n.port))
    c.send("GET /stream-loading/?port=" & $gatePort & " HTTP/1.1\r\n" &
           "Host: 127.0.0.1\r\nConnection: close\r\n\r\n")
    var raw = ""
    # The shell: everything up to the answers script after the page's root.
    let shellArrived = c.readUntil(raw, proc(r: string): bool =
      let b = r.bodyOf
      "id=\"after\"" in b and AnswersMark in b[b.find("id=\"after\"") .. ^1])
    check shellArrived
    let shell = raw.bodyOf
    # The service is still waiting for our byte: nothing of the content yet.
    check Answer notin shell
    check "<template id=\"S:1\">" notin shell
    check "function $dl(" in shell
    check "<!--!$S:1-->" in shell and "<!--pl-S:1-end-->" in shell
    # The fallback carries the boundary's fallback key (section 1, its div
    # 2, the boundary 3), the content will carry its content key.
    check "data-hk=\"3f1\"" in shell and "Loading...</span>" in shell
    check shell.find("<!--!$S:1-->") < shell.find("id=\"after\"")
    # Release the answer: the service has connected to the gate by now.
    let connected = gate.readable(getMonoTime() +
      initDuration(milliseconds = StepTimeoutMs))
    check connected
    var server: Socket = nil
    if connected:
      gate.accept(server)
      server.send("x")
    let ended = c.readUntil(raw, proc(r: string): bool =
      "</body></html>" in r.bodyOf)
    check ended
    if server != nil: server.close()
    c.close()
    gate.close()
    let body = raw.bodyOf
    let rest = body[shell.len .. ^1]
    let answersAt = rest.find(AnswersMark)
    let answerAt = rest.find(Answer)
    let templateAt = rest.find("<template id=\"S:1\">")
    let swapAt = rest.find("$dl(\"S:1\")")
    check answersAt >= 0 and answerAt > answersAt
    check templateAt > answerAt and swapAt > templateAt
    let content = rest[templateAt ..< swapAt]
    check "data-hk=\"3c1\"" in content and ">" & Answer & "</span>" in content
    check "data-hk=\"3f1\"" notin content
    check rest.count(AnswersMark) == 1   # finishStream: nothing left pending
    check body.endsWith("</body></html>")
    # The nonce: one, 128 bits, on every script.
    let csp = raw.headerOf("Content-Security-Policy")
    check csp.len == 1
    let nonce = if csp.len == 1: between(csp[0], "'nonce-", "'") else: ""
    check base64.decode(nonce).len == 16
    check body.count("<script") >= 5
    check body.count("<script") == body.count("<script nonce=\"" & nonce & "\"")

  test "test_stream_loading_hydrates_in_the_browser":
    let r = runDriver(n)
    for name in ["after_the_swap", "before_the_chunk", "before_the_chunk_top",
                 "control_no_answers", "control_no_replay"]:
      let s = r.scenarios.find(name)
      s.report()
      check s.ok
    if r.code != 0: echo r.log
    check r.code == 0

  test "falsifying mutation: a swap that ignores the hydrated page":
    let mutant = buildMutantFiles("dl-unguarded", [(
      "isonim/src/isonim/ssr/streaming.nim",
      "\"if(t&&p&&!(h&&h.done)){var s=p.parentNode,n=p.nextSibling;\" &",
      "\"if(t&&p){var s=p.parentNode,n=p.nextSibling;\" &")])
    let m = startNginx(mutant, locationsFor(www))
    try:
      let r = runDriver(m, "before_the_chunk_top")
      let s = r.scenarios.find("before_the_chunk_top")
      # The scenario ran to its checks (it observed the page), and failed.
      check s.observed.kind == JObject
      check not s.ok
      check s.failures.anyIt("shows once" in it)
    finally:
      m.stop()

  n.stop()
