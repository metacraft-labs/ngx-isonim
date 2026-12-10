## test_csp_nonce.nim
##
## test_csp_nonce_differs_per_response: every response gets a fresh CSP
## nonce, the same one in its header and on its scripts.
##
## Real nginx with the real module (tests/e2e/harness.nim).  The `csp` app
## sets `Content-Security-Policy` with its response's nonce
## (`resp.cspNonceSource`); the module puts the nonce on the hydration
## bootstrap script.  The same location is requested 1,000 times.
##
## * Vacuity guard: every response carries a Content-Security-Policy header
##   whose nonce equals the bootstrap script's nonce attribute; all 1,000
##   nonces are distinct and each decodes to 16 bytes (128 bits).
## * A streamed page (the async `stream_loading` app, whose loading
##   boundary is answered `defer_ms` after the shell was sent) has exactly
##   the scripts it should, and every one of them, the late chunk's
##   included, carries the nonce of its header.
## * Falsifying mutations: a module whose nonce is a fixed value (as when
##   it was read from the location configuration) fails the distinctness
##   assertion while the header/script agreement still holds; a streamer
##   that leaves the nonce off the late chunk's swap script fails the
##   streamed page's nonce assertion while its script count still holds.
##
## No mocks.
##
## Run: nim c -r tests/e2e/test_csp_nonce.nim  (in the dev shell)

import std/[unittest, base64, strutils, sets]
import harness

const locations = """
    location /csp      { isonim_ssr on; isonim_ssr_app csp; }
    location /csp-b    { isonim_ssr on; isonim_ssr_app csp; isonim_ssr_mode buffered; }
    location /stream-loading/ { isonim_rpc on; isonim_rpc_app stream_loading; }
"""

type Sample = object
  headerNonce, scriptNonce: string

proc between(s, before, after: string): string =
  ## The text between the first `before` and the next `after`, or "".
  let a = s.find(before)
  if a < 0: return ""
  let start = a + before.len
  let e = s.find(after, start)
  if e < 0: "" else: s[start ..< e]

proc cspNonce(header: string): string =
  ## The nonce of the header's single 'nonce-…' source.
  if header.count("'nonce-") != 1: return ""
  between(header, "'nonce-", "'")

proc hydrationNonce(body: string): string =
  ## The nonce attribute of the _$HY bootstrap script.
  let i = body.find("window._$HY")
  if i < 0: return ""
  let tag = body.rfind("<script", last = i)
  if tag < 0: return ""
  between(body[tag ..< i], "nonce=\"", "\"")

proc fetchMany(n: Nginx; path: string; count: int): seq[Sample] =
  ## `count` sequential requests on one curl process (keep-alive), each
  ## response delimited by a marker written after it.
  var args = @["-sS", "-i", "-w", "\n--END-OF-RESPONSE--\n"]
  for i in 0 ..< count:
    args.add n.url(path & "?i=" & $i)
  let r = curl(args)
  doAssert r.exitCode == 0, "curl failed: " & r.stderr
  for raw in r.output.split("\n--END-OF-RESPONSE--\n"):
    if raw.len == 0: continue
    let resp = splitResponse(raw)
    var s: Sample
    let csp = resp.headers.headerValues("Content-Security-Policy")
    if csp.len == 1:
      s.headerNonce = cspNonce(csp[0])
    s.scriptNonce = hydrationNonce(resp.body)
    result.add s

proc distinctnessFailures(samples: seq[Sample]; expected: int): seq[string] =
  var seen = initHashSet[string]()
  for s in samples: seen.incl s.headerNonce
  if samples.len != expected:
    result.add "got " & $samples.len & " responses, expected " & $expected
  if seen.len != samples.len:
    result.add "distinctness: only " & $seen.len & " distinct nonces in " &
      $samples.len & " responses"

proc agreementFailures(samples: seq[Sample]): seq[string] =
  for i, s in samples:
    if s.headerNonce.len == 0:
      result.add "response " & $i & ": no nonce in the CSP header"
    elif s.headerNonce != s.scriptNonce:
      result.add "response " & $i & ": header nonce " & s.headerNonce &
        " != script nonce " & s.scriptNonce

proc entropyFailures(samples: seq[Sample]): seq[string] =
  for i, s in samples:
    let bytes = try: base64.decode(s.headerNonce) except ValueError: ""
    if bytes.len < 16:
      result.add "response " & $i & ": nonce " & s.headerNonce &
        " carries " & $(bytes.len * 8) & " bits"

const
  streamedScripts = 5
    ## The scripts of a `stream_loading` page whose boundary is answered
    ## after the shell: in the shell, the hydration bootstrap (`_$HY`), the
    ## swap function (`$dl`) and the answers script that lists the call as
    ## pending; in the late chunk, the answers script carrying its answer
    ## and the swap call.  `finishStream` adds none: nothing changed since.

proc streamedPageFailures(n: Nginx): seq[string] =
  ## Requests a `stream_loading` page whose boundary answers 50 ms after
  ## the shell and returns what is wrong with it: its CSP header must
  ## carry one 128-bit nonce, its boundary must really have been streamed
  ## late (the fallback in the shell, the content in a later template),
  ## and it must have exactly `streamedScripts` scripts, each carrying the
  ## header's nonce.
  let r = curl(["-sS", "-i", n.url("/stream-loading/?defer_ms=50")])
  if r.exitCode != 0:
    return @["curl exit " & $r.exitCode & ": " & r.stderr]
  let resp = splitResponse(r.output)
  let csp = resp.headers.headerValues("Content-Security-Policy")
  if csp.len != 1:
    return @["expected one Content-Security-Policy header, got " & $csp.len]
  let nonce = cspNonce(csp[0])
  let bytes = try: base64.decode(nonce) except ValueError: ""
  if nonce.len != 24 or bytes.len != 16:
    result.add "nonce '" & nonce & "' is not 128 bits"
  let fallback = resp.body.find("Loading...")
  let late = resp.body.find("<template id=\"S:1\">")
  if fallback < 0 or late < 0 or late < fallback or
      resp.body.find("id=\"greeting\"", late) < 0:
    result.add "the boundary was not streamed after the shell"
  let scripts = resp.body.count("<script")
  if scripts != streamedScripts:
    result.add "got " & $scripts & " scripts, expected " & $streamedScripts
  let withNonce = resp.body.count("<script nonce=\"" & nonce & "\">")
  if withNonce != scripts:
    result.add $(scripts - withNonce) & " of " & $scripts &
      " scripts lack the response's nonce"

suite "test_csp_nonce_differs_per_response":
  let module = testModule()
  let n = startNginx(module, locations)

  test "1,000 responses: header nonce = script nonce, all distinct, 128 bits":
    let samples = fetchMany(n, "/csp", 1000)
    let failures = agreementFailures(samples) & entropyFailures(samples) &
                   distinctnessFailures(samples, 1000)
    check failures.len == 0
    if failures.len > 0: echo failures[0 ..< min(10, failures.len)].join("\n")

  test "the buffered transport does the same":
    let samples = fetchMany(n, "/csp-b", 100)
    check (agreementFailures(samples) & entropyFailures(samples) &
           distinctnessFailures(samples, 100)).len == 0

  test "every script of a streamed page carries the response's nonce":
    for i in 0 ..< 20:
      let failures = streamedPageFailures(n)
      check failures.len == 0
      if failures.len > 0: echo failures.join("\n")

  test "falsifying mutation: a fixed nonce fails the distinctness assertion":
    let mutant = buildMutant("fixed-nonce", "isonim/src/isonim/server/response.nim",
      "    r.nonce = generateCspNonce()",
      "    r.nonce = \"Zml4ZWQtcGVyLWxvY2F0aW9u\"  # as if from the location conf")
    let m = startNginx(mutant, locations)
    try:
      let samples = fetchMany(m, "/csp", 20)
      check distinctnessFailures(samples, 20).len > 0
      # The header and the script still agree: the distinctness assertion
      # is the one that catches this mutation.
      check agreementFailures(samples).len == 0
    finally:
      m.stop()

  test "falsifying mutation: a late swap script without the nonce is caught":
    let mutant = buildMutant("late-script-without-nonce",
      "isonim/src/isonim/ssr/streaming.nim",
      "scriptOpenTag(ctx.nonce) & \"$dl(\\\"\"",
      "\"<script>\" & \"$dl(\\\"\"")
    let m = startNginx(mutant, locations)
    try:
      let failures = streamedPageFailures(m)
      echo "mutant: ", failures.join("; ")
      # Only the nonce assertion fails: the page still streams its
      # boundary late, with the same scripts.
      check failures == @["1 of " & $streamedScripts &
                          " scripts lack the response's nonce"]
    finally:
      m.stop()

  test "no worker crashed":
    n.stop()
    check "exited on signal" notin n.errorLogText
    check "[alert]" notin n.errorLogText
