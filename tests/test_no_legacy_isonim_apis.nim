## The module's IsoNim code uses no retired reactive API, and keeps no
## hand-written async state that IsoNim's async primitive replaces.
##
## WHAT IS RETIRED. IsoNim retires its resource, suspense and transition
## APIs (`createResource`, `createDeferredResource`, `createServerResource`,
## `SuspenseContext`, `useTransition`, `startTransition`, the other names in
## `RetiredIdents`, and the modules `isonim/core/{resource,suspense,transition}`
## and `isonim/server/data_loading` that define them) in favour of
## `createAsync` / `createAsyncStream` and the `AsyncValue` they return: its
## status, `inFlight` and `done` say what a hand-written phase enum or
## pending flag said, and a superseded answer is dropped by the primitive,
## so no caller counts loads to recognise a stale answer.
##
## The streaming renderer's hand-filled out-of-order boundaries are retired
## too: `ssrSuspense` / `resolveBoundary` of `isonim/ssr/streaming`, and
## `renderToStringAsync` and `SuspenseBoundary` with them. Content that must
## hydrate is streamed with `streamLoading` / `finishStream` (the
## `stream_loading` end-to-end app); the synchronous streaming fixture (the
## `deferred` end-to-end app) writes its late part with plain flushes.
##
## WHAT THIS CHECKS, over the checkout's own Nim sources (`*.nim`, `*.nims`,
## `*.nimble`), tests included:
##   1. no file names a retired identifier or imports a retired module, in
##      its syntax tree (an identifier, compared the way Nim compares them,
##      so `create_resource` is `createResource`; a module of an `import`,
##      `from`, `include` or `export`, bracket groups such as
##      `isonim/core/[resource]` expanded) or anywhere in its text (a
##      mention in a comment or a string is a mention; comments are not in
##      the syntax tree, so the text is scanned as well);
##   2. no file that imports IsoNim (`isonim` or `isonim/...`) steps a
##      stale-answer counter (an identifier `generation`, `gen`, `epoch`,
##      `token`, or ending in `Generation`, `Gen`, `Epoch` or `Token`, held
##      directly or in a signal: IsoNim's consumers name load counters
##      `loadToken`, `readToken`, `routeToken`, ...) up, or counts down a
##      join of loads by hand (a count of answers still out whose name says
##      pending, waiting, remaining or outstanding), in any of these forms
##      (`stepOf`): `inc` / `dec` called in any syntax, `+=` / `-=`, an
##      assignment whose right side steps the counter (`x = x + n`,
##      `x = succ(x)`), or IsoNim's own `Signal.update` given a function
##      that steps its argument (a `proc` literal, a `do` block, a `=>`
##      lambda, or `succ` / `pred` themselves); it also flags the creation of
##      a loading, pending, busy, fetching, waiting or in-flight signal or an
##      `AsyncState` signal (`createSignal[AsyncState](...)`, or
##      `createSignal(asIdle)` and the other `AsyncState` values), and a
##      phase enum (named `*Phase`, `*State`, `*Status` or `*Stage`) with a
##      loading, pending, busy, fetching, in-flight, waiting or refreshing
##      member. A call is read in every syntax Nim has for it, the same way
##      for every verb (`callView`): plain, backticked, module-qualified
##      (`system.inc x`, `a.b.verb`), a generic instantiation (`verb[T]`),
##      parenthesized, method-call syntax, an operator as a routine
##      (`` `+=`(x, 1) ``). A counter is read through every wrapper
##      (`operands`): an index with any number of keys (`vm.gen[path]`), a
##      dereference, parentheses, a signal's `val`, `addr`, a table's
##      `mgetOrPut`, a type conversion (`int(x)`, `Gen(x)`, `cast[int](x)`).
##      A signal is bound to every name of its definition (`var a, b = ...`),
##      of a tuple unpacking or of a tuple assignment (`boundNames`);
##   3. what rule 2 finds is exactly `Allowed`, each entry a file, a kind
##      and a symbol with the reason it stays: a finding not listed fails,
##      and so does a listed entry that is no longer found (a stale list
##      would let the symbol come back unnoticed). The list is empty: this
##      repository has no ViewModel, and nothing here keeps such state.
## Rule 2 is scoped to IsoNim code: the transport, the Boundary channels
## and the shared-memory zones keep calls in flight, pending bytes and
## counters of their own, which are state of the server and not a reactive
## read. Every finding is reported, any
## number on a line. A step made through a named procedure
## (`gen.update(bump)`) or through a local copy is not followed.
##
## WHAT IT DOES NOT READ (known limits; each is a spelling no module here
## uses, and following it needs the symbol table, not the syntax tree):
## the counter passed to `inc` / `dec` by parameter name
## (`inc(x = vm.loadGen)`); a step inside `std/with` whose counter is the
## `with` subject (`with vm.loadGen: inc()`; `with vm: inc loadGen` is
## read); `createSignal` reached through a template or another alias
## (`template mk(x): untyped = createSignal(x)`); a signal's setter called
## as a routine (`` `val=`(vm.loadGen, vm.loadGen.val + 1) ``); wrapping
## or saturating arithmetic (`+%`, `-%`); and an `AsyncState` value given
## to `createSignal` by parameter name (`createSignal(value = asIdle)`; a
## pending name is still read, `let loading = createSignal(value = false)`).
##
## HOW IT READS A FILE. With the Nim compiler's own parser
## (`compiler/parser.parseString`, the one `nim c` runs), not with a lexer
## of its own: comments, string and char literals of every kind, nesting of
## block and doc comments and the joining of a statement continued over
## several lines are decided exactly as the compiler decides them, and each
## detector is a match on the kinds of the syntax tree's nodes. A file the
## parser reports an error in fails the gate, since what it cannot parse it
## cannot check. So does a file with a source code filter (a `#?` first
## line, `sourceFilterLine`): `nim c` compiles the filter's output, not the
## text this gate reads. The compiler's source ships with every Nim installation
## next to its standard library; `CompilerDir` finds it from the running
## compiler's own library path (`std/compilesettings.querySetting(libPath)`),
## so no path is written down here, and `-d:nimCompilerSrc=<dir>` names
## another one for a toolchain that keeps it elsewhere.
##
## WHY THE GATE CANNOT PASS VACUOUSLY. It asserts the scope it read (enough
## files, the module's apps among the IsoNim ones, every file parsed)
## and runs every detector against planted code that must be caught before
## trusting a clean tree: hand-written controls, and generated
## cross-products of every callee form, wrapper and binding form on every
## detector, each with negative controls that must stay clean. Every word
## of every name rule (`isGenName`, `saysPending`, `isJoinName`, the phase
## type suffixes, `AsyncStateValues`) has a hand control of its own, and
## the generated cases take their expected answers from lists written as
## data, never from those rules: a rule that lost a word would otherwise
## move the expectation with the finding.
##
## NO MOCKS: the real files of this checkout, read from the filesystem, and
## the real compiler front end. It does not shell out to git, so it runs in
## any tree that holds the sources. It is a native test only: the compiler's
## modules do not build for the JavaScript back end, and nothing here needs
## to run there.

import std/[compilesettings, macros, monotimes, os, strutils, times, unittest]

const NimCompilerSrc {.strdefine.} = ""
  ## A directory holding the compiler's sources (`parser.nim`, ...), for a
  ## toolchain that does not keep them beside its standard library.

const CompilerDir =
  when NimCompilerSrc.len > 0: NimCompilerSrc
  else: querySetting(libPath).parentDir / "compiler"
    ## `<nim>/lib` is the standard library the running compiler uses; its
    ## own sources are `<nim>/compiler` in every distribution of Nim (the
    ## release archives, the Nix package, choosenim, a source build).

macro importCompilerModules(names: varargs[untyped]): untyped =
  ## `import <CompilerDir>/<name>` for each name, refusing with the path it
  ## looked at when a module is not there.
  result = newNimNode(nnkImportStmt)
  for n in names:
    let path = CompilerDir / $n
    if not fileExists(path & ".nim"):
      error("the Nim compiler's source is not at " & path & ".nim; pass " &
            "-d:nimCompilerSrc=<dir of parser.nim>", n)
    result.add newLit(path)

importCompilerModules(ast, idents, lexer, lineinfos, llstream, options,
                      parser, pathutils)

const RepoRoot = currentSourcePath().parentDir.parentDir
  ## `tests/<this file>` -> the checkout root.

const ThisFile = "tests/test_no_legacy_isonim_apis.nim"
  ## Names every pattern it looks for, so it is the one file not scanned.

const
  RetiredIdents = ["createResource", "createDeferredResource",
                   "createServerResource", "DeferredResource",
                   "ResourceState", "ResourceFetcherInfo",
                   "ownedResourceStates", "SuspenseContext",
                   "newSuspenseContext", "inSuspense", "registerPending",
                   "resolvePending", "useTransition", "startTransition",
                   "TransitionState", "ssrSuspense", "resolveBoundary",
                   "renderToStringAsync", "SuspenseBoundary"]
    ## Every exported name of the retired modules that is specific to them
    ## (their generic `loading`, `refresh` and `val` are left out: the
    ## current primitive and plain signals use the same words), and the
    ## retired hand-filled boundary names of `isonim/ssr/streaming` (the
    ## module itself stays: it defines `streamLoading` / `finishStream`).
  RetiredModules = ["isonim/core/resource", "isonim/core/suspense",
                    "isonim/core/transition", "isonim/server/data_loading"]
  SkippedDirs = ["build", "nimcache", "node_modules", "result"]
  AsyncStateValues = ["asIdle", "asLoading", "asReady", "asError"]
    ## `AsyncState`'s members (nim-agents' data seam): a signal created with
    ## one of them is an `AsyncState` signal written by hand.

type
  Kind = enum
    kCounter = "counter", kJoinCounter = "join counter",
    kPendingSignal = "pending signal", kPhaseEnum = "phase enum"

  Finding = object
    file: string
    kind: Kind
    symbol: string
    line: int

  Allowance = tuple[file: string; kind: Kind; symbol, reason: string]

const Allowed: seq[Allowance] = @[]
  ## Empty: this repository has no ViewModel, and its IsoNim code keeps no
  ## hand-written async state. An entry needs a file, a kind, a symbol and
  ## the reason it stays.

# --- Reading a file with the compiler's front end ---------------------------

type
  Parsed = object
    ast: PNode
    errors: seq[string]  ## `line:column: message` of each parse error

proc dedent(lines: seq[string]): string =
  ## The lines joined, with the indentation of the first non-blank one
  ## removed from every line that carries it, so a snippet cut from inside a
  ## routine parses as top-level code. A file starts at column 0 and is
  ## unchanged; a line indented less (the inside of a multi-line string) is
  ## kept as it is.
  var indent = 0
  for l in lines:
    if l.strip.len > 0:
      indent = l.len - l.strip(trailing = false).len
      break
  let prefix = repeat(' ', indent)
  for k, l in lines:
    if k > 0: result.add '\n'
    result.add(if l.startsWith(prefix): l[indent .. ^1] else: l)

proc sourceFilterLine(text: string): int =
  ## The 1-based line of the source code filter `nim c` applies to `text`,
  ## or 0 for none. The test is the compiler's own (`parsePipe` in
  ## `compiler/syntaxes.nim`): after an optional UTF-8 byte order mark and
  ## an optional shebang line (`#!` and, after blanks, a `/`), a line that
  ## starts with `#?` names a filter (`stdtmpl`, `replace`, `strip`;
  ## manual, "Source Code Filters").
  var lines = text.split('\n', maxsplit = 2)
  var i = if text.startsWith("\xEF\xBB\xBF"): 3 else: 0
  var lineNo = 1
  let first = lines[0]
  if i + 1 < first.len and first[i] == '#' and first[i + 1] == '!':
    var j = i + 2
    while j < first.len and first[j] in Whitespace: inc j
    if j < first.len and first[j] == '/':
      if lines.len < 2: return 0
      lines = lines[1 .. ^1]
      i = 0
      lineNo = 2
  let l = lines[0]
  if i + 1 < l.len and l[i] == '#' and l[i + 1] == '?': lineNo else: 0

proc parseNim(lines: seq[string]; file = "snippet.nim"; snippet = true;
              conf: ConfigRef = nil; cache: IdentCache = nil): Parsed =
  ## The syntax tree of `lines`, by `compiler/parser.parseString`, and the
  ## errors the parser and its lexer report. The handler keeps every error
  ## instead of printing it or stopping, so a snippet that does not parse
  ## whole still yields the tree of what does. A `snippet` (a control's
  ## lines) is dedented first; a file of the checkout is read exactly as it
  ## is, since removing indentation could change what its lines mean.
  ## `conf` and `cache` may be given to reuse them over many snippets (the
  ## parser keeps no state in them that changes what it reads next); each
  ## parse makes its own otherwise.
  ##
  ## A file with a source code filter is refused with an error: `nim c`
  ## compiles what the filter makes of the text, `parseString` reads the
  ## text as it is, so the tree checked would not be the code compiled
  ## (`#? replace(sub = "bump", by = "inc")` turns `bump gen` into
  ## `inc gen`). The compiler's filters run only through a file the
  ## compiler has registered (`syntaxes.openParser`), which this gate does
  ## not set up, and no module here needs one.
  var errors: seq[string]
  let text = if snippet: dedent(lines) else: lines.join("\n")
  let filter = sourceFilterLine(text)
  if filter > 0:
    errors.add $filter & ":1: a source code filter (`#?`): the gate reads " &
      "the text, `nim c` compiles the filter's output, so the file cannot " &
      "be checked; write it without a filter"
  proc onMessage(conf: ConfigRef; info: TLineInfo; msg: TMsgKind;
                 arg: string) =
    if msg in errMin .. errMax:
      errors.add $info.line & ":" & $(info.col + 1) & ": " & arg
  let conf = if conf != nil: conf else: newConfigRef()
  conf.errorMax = high(int)
  let cache = if cache != nil: cache else: newIdentCache()
  var ast: PNode = nil
  try:
    ast = parseString(text, cache, conf, file, 0, onMessage)
  except CatchableError as e:
    errors.add "the parser stopped: " & e.msg
  if ast == nil: ast = newNode(nkStmtList)
  Parsed(ast: ast, errors: errors)

proc tokens(line: string): seq[tuple[kind: TokType; text: string]] =
  ## The tokens of `line` as the compiler's lexer reads them, comments left
  ## out: what is code and what is a literal, used by the controls below.
  var L: Lexer
  openLexer(L, AbsoluteFile"snippet.nim", llStreamOpen(line), newIdentCache(),
            newConfigRef())
  L.errorHandler = proc(conf: ConfigRef; info: TLineInfo; msg: TMsgKind;
                        arg: string) = discard
  var tok: Token
  while true:
    rawGetTok(L, tok)
    if tok.tokType == tkEof: break
    if tok.tokType != tkComment:
      let text =
        if tok.ident != nil: tok.ident.s
        elif tok.tokType in {tkStrLit .. tkCharLit}: tok.literal
        else: $tok
      result.add (tok.tokType, text)
  closeLexer(L)

proc identifiers(line: string): seq[string] =
  ## The identifier and keyword tokens of a line, in order, outside comments
  ## and literals.
  for t in line.tokens:
    if t.kind == tkSymbol or t.kind in tokKeywordLow .. tokKeywordHigh:
      result.add t.text

proc literals(line: string): seq[string] =
  ## The values of the string and char literals of a line.
  for t in line.tokens:
    if t.kind in {tkStrLit .. tkCharLit}: result.add t.text

# --- Names ------------------------------------------------------------------

proc identName(n: PNode): string =
  ## The identifier `n` names: a plain one, a backtick-quoted one, or the
  ## name under an export marker or a pragma; "" for anything else.
  case n.kind
  of nkIdent: result = n.ident.s
  of nkAccQuoted:
    for c in n: result.add identName(c)
  of nkPostfix: result = identName(n[^1])
  of nkPragmaExpr: result = identName(n[0])
  else: result = ""

proc sameIdent(a, b: string): bool =
  ## Nim's identifier equality: the first character exactly, the rest
  ## without case and underscores (manual, "Identifier equality").
  a.len > 0 and b.len > 0 and a[0] == b[0] and
    cmpIgnoreStyle(a[1 .. ^1], b[1 .. ^1]) == 0

proc isGenName(id: string): bool =
  id in ["generation", "gen", "epoch", "token"] or
    id.endsWith("Generation") or id.endsWith("Gen") or
    id.endsWith("Epoch") or id.endsWith("Token")

proc saysPending(id: string): bool =
  let l = id.toLowerAscii
  for w in ["loading", "pending", "busy", "fetching", "inflight", "in_flight",
            "waiting", "refreshing"]:
    # `waiting` also covers `awaiting`.
    if w in l: return true

proc isJoinName(id: string): bool =
  ## A name that says "answers still out": the pending words of
  ## `saysPending`, and `remaining` / `outstanding`.
  let l = id.toLowerAscii
  id.saysPending or "remaining" in l or "outstanding" in l

proc unparen(n: PNode): PNode =
  result = n
  while result.kind == nkPar and result.len == 1: result = result[0]

# --- Calls: one reading of every call syntax --------------------------------
#
# Every detector asks the same two questions of a node: which routine does it
# call (`callView`), and which variable does an argument name (`operands`).
# Each is answered once, here, for every form the syntax allows, so a new
# spelling of a call or of a counter is taught to every detector at once.

type
  Callee = object
    ## The routine a callee node names.
    verb: string          ## its name; "" when the node names no routine
    generics: seq[PNode]  ## the explicit generic arguments of `verb[T, U]`
    receiver: PNode       ## `r` of `r.verb`: a module or a receiver; or nil

  CallView = object
    ## A call in any of Nim's syntaxes.
    verb: string               ## the routine called; "" for no call
    generics: seq[PNode]       ## `verb[T]`'s explicit generic arguments
    readings: seq[seq[PNode]]  ## the argument lists the call can mean

proc resolveCallee(c: PNode): Callee =
  ## The routine a callee node names, whatever form it takes: `verb`,
  ## `` `verb` ``, `m.verb` or `a.b.verb`, `verb[T]` (a generic
  ## instantiation, also `m.verb[T]`), any of them in parentheses. A
  ## dotted callee keeps what stands before the dot as `receiver`: the
  ## syntax tree cannot tell a module (`system.inc(x)`) from the receiver
  ## of method-call syntax (`x.inc(2)`), so `callView` reads it both ways.
  var c = unparen(c)
  if c.kind == nkBracketExpr and c.len > 0:
    for i in 1 ..< c.len: result.generics.add c[i]
    c = unparen(c[0])
  if c.kind == nkDotExpr and c.len == 2:
    result.verb = identName(c[1])
    result.receiver = c[0]
  else:
    result.verb = identName(c)

proc nameOf(n: PNode): string =
  ## The name a reference ends in: `x`, `` `x` ``, `m.x`, `T.x`, `x[T]`.
  resolveCallee(n).verb

proc callView(n: PNode): CallView =
  ## `n` as a call: the routine and every argument list it can mean.
  ##   * `f(a, b)`, `f a, b`, `` `f`(a) ``, `f[T](a)`, `(f)(a)`, `f"lit"`:
  ##     one reading, `[a, b]`;
  ##   * `r.f(a)`, `r.f a`, `r.f[T](a)`, `m.r.f(a)`: method-call syntax,
  ##     `[r, a]`, and a module's routine, `[a]`. The counter is the
  ##     receiver in the first and the first argument in the second; which
  ##     one `r` is is a fact of the symbol table, not of the syntax, so
  ##     both are kept and a detector matches either (the loud direction:
  ##     `items.inc(gen)`, which adds `gen` to `items`, is read as a step
  ##     of `gen` too);
  ##   * `r.f`, a dot expression not called: method-call syntax, `[r]`;
  ##   * `a op b` (`x += 1`, `x - 1`): the operator's call, `[a, b]`.
  case n.kind
  of nkCall, nkCommand, nkCallStrLit:
    if n.len == 0: return
    let c = resolveCallee(n[0])
    result.verb = c.verb
    result.generics = c.generics
    var rest: seq[PNode]
    for i in 1 ..< n.len: rest.add n[i]
    if c.receiver != nil:
      result.readings.add @[c.receiver] & rest
    result.readings.add rest
  of nkDotExpr:
    if n.len == 2:
      result.verb = identName(n[1])
      result.readings.add @[n[0]]
  of nkInfix:
    if n.len == 3:
      result.verb = identName(n[0])
      result.readings.add @[n[1], n[2]]
  else: discard

proc firstArgs(v: CallView): seq[PNode] =
  ## The first argument of each reading of a call: where its counter is.
  for args in v.readings:
    if args.len > 0: result.add args[0]

# --- Operands: the variable an expression names, through every wrapper -----

const
  WrapperVerbs = ["val", "addr", "unsafeAddr", "[]", "mgetOrPut",
                  "getOrDefault"]
    ## Routines whose first argument is the variable they reach: a signal's
    ## `val`, an address, and the element of a table (`[]`, std/tables'
    ## `mgetOrPut` for a write and `getOrDefault` for a read).
  BuiltinTypes = ["int", "int8", "int16", "int32", "int64", "uint", "uint8",
                  "uint16", "uint32", "uint64", "byte", "char", "bool",
                  "float", "float32", "float64", "Natural", "Positive",
                  "BiggestInt", "BiggestUInt", "SomeInteger", "Ordinal"]

proc isConversion(verb: string): bool =
  ## Whether a call of `verb` with one argument is a type conversion: a
  ## built-in type, or a name starting with a capital (Nim's convention for
  ## type names; a distinct counter type such as `Gen`). Conversions are
  ## seen through because a conversion reads its argument (`gen =
  ## Gen(int(gen) + 1)` steps `gen`), and Nim lets a conversion stand where
  ## a variable is written (manual, "Type conversions": a conversion to a
  ## distinct type of a variable is an l-value).
  verb in BuiltinTypes or (verb.len > 0 and verb[0] in {'A' .. 'Z'})

proc operands(n: PNode; fields = true): seq[string] =
  ## The names of the variable `n` names, with every wrapper stripped:
  ## parentheses; an index or a dereference, `x[]`, `x[i]`, `x[i, j]`,
  ## `` `[]`(x, i) ``, `x.mgetOrPut(k, 0)`; a signal's value, `x.val`,
  ## `val(x)`, `x.val()`; an address, `addr x`, `unsafeAddr(x)`; a
  ## conversion, `int(x)`, `x.int`, `Gen(x)`, `cast[int](x)`. What remains
  ## is an identifier or a field: `x`, `` `x` ``, the last field of
  ## `a.b.x`. With `fields` false (a lambda's own parameter) a field is not
  ## the variable: `other.p` does not name `p`. A call read two ways
  ## (`callView`) can yield two names; "" names none.
  let n = unparen(n)
  case n.kind
  of nkIdent, nkAccQuoted:
    let id = identName(n)
    if id.len > 0: result.add id
  of nkBracketExpr, nkDerefExpr, nkHiddenDeref, nkAddr, nkHiddenAddr:
    if n.len > 0: result = operands(n[0], fields)
  of nkCast, nkConv, nkHiddenStdConv, nkHiddenSubConv:
    if n.len > 0: result = operands(n[^1], fields)
  of nkDotExpr:
    if n.len == 2:
      let f = identName(n[1])
      if f in WrapperVerbs or isConversion(f): result = operands(n[0], fields)
      elif fields and f.len > 0: result.add f
  of nkCall, nkCommand:
    let v = callView(n)
    let conv = isConversion(v.verb)
    if v.verb in WrapperVerbs or conv:
      for args in v.readings:
        if args.len > 0 and (not conv or args.len == 1):
          for x in operands(args[0], fields):
            if x notin result: result.add x
  else: discard

proc operand(n: PNode): string =
  ## The first name `operands` gives, or "".
  let all = operands(n)
  if all.len > 0: all[0] else: ""

proc firstLine(n: PNode): int =
  ## The line a node's text starts on: the smallest line along its leftmost
  ## children (a call's node carries the line of its parenthesis).
  result = int(n.info.line)
  var k = n
  while k.safeLen > 0:
    k = k[0]
    let l = int(k.info.line)
    if l > 0 and (result == 0 or l < result): result = l

# --- Bindings: the names a value is bound to ---------------------------------

proc isTupleShaped(n: PNode): bool =
  n.kind in {nkTupleConstr, nkVarTuple} or (n.kind == nkPar and n.len > 1)

proc tupleItem(t: PNode; i: int): PNode =
  ## The `i`-th element of a tuple pattern or constructor, or nil.
  let t = unparen(t)
  if not t.isTupleShaped: return nil
  let count = if t.kind == nkVarTuple: t.len - 2 else: t.len
  if i < count: t[i] else: nil

proc flattenNames(t: PNode): seq[string] =
  ## Every name a binding target binds: `x`, `x*`, `x {.p.}`, `vm.x`,
  ## `vm.x[k]`, a tuple pattern `(a, (b, c))`.
  let t = unparen(t)
  case t.kind
  of nkVarTuple:
    for i in 0 ..< t.len - 2: result.add flattenNames(t[i])
  of nkTupleConstr, nkPar:
    for c in t: result.add flattenNames(c)
  of nkIdent, nkAccQuoted, nkPostfix, nkPragmaExpr:
    let id = identName(t)
    if id.len > 0: result.add id
  else:
    let x = operand(t)
    if x.len > 0: result.add x

proc assignedPairs(lhs, rhs: PNode): seq[(PNode, PNode)] =
  ## The (target, value) pairs of an assignment, a tuple assignment taken
  ## element by element: `(a, b) = (x, y)` is `a = x` and `b = y`.
  let l = unparen(lhs)
  let r = unparen(rhs)
  if l.isTupleShaped and r.isTupleShaped and l.kind != nkVarTuple and
      r.kind != nkVarTuple and l.len == r.len:
    for i in 0 ..< l.len: result.add assignedPairs(l[i], r[i])
  else:
    result.add (lhs, rhs)

type
  Frame = tuple[node: PNode; child: int]
    ## An ancestor of the node being visited and which child led down.

proc boundNames(path: seq[Frame]): seq[string] =
  ## The names the value at the end of `path` is bound to, in every binding
  ## form: a `let` / `var` / `const` / field / parameter definition with
  ## one name or several (`var a, b = v` binds both); a tuple unpacking
  ## (`let (a, (b, c)) = (x, (v, y))` binds `b`; `let (a, b) = v` binds
  ## both); an assignment, a tuple assignment among them; an object
  ## constructor's or a named tuple's `field: value`, a named argument
  ## `name = value`. Parentheses and a statement list expression's last
  ## statement are seen through. Empty when it is bound to no name.
  var positions: seq[int]  ## tuple positions, innermost first
  for i in countdown(path.high, 0):
    let (a, child) = path[i]
    var target: PNode = nil
    case a.kind
    of nkPar:
      if a.len > 1: positions.add child
      continue
    of nkTupleConstr:
      positions.add child
      continue
    of nkStmtListExpr:
      if child != a.len - 1: return
      continue
    of nkExprColonExpr, nkExprEqExpr:
      if child == 1:
        let id = identName(a[0])
        if id.len > 0: result.add id
      return
    of nkIdentDefs, nkConstDef:
      if child != a.len - 1: return
      for k in 0 ..< a.len - 2: result.add flattenNames(a[k])
      return
    of nkVarTuple:
      if child != a.len - 1: return
      target = a
    of nkAsgn:
      if child != 1: return
      target = a[0]
    else: return
    for k in countdown(positions.high, 0):
      let item = tupleItem(target, positions[k])
      if item == nil: break
      target = item
    return flattenNames(target)

# --- The detectors ----------------------------------------------------------

type
  StepRule = object
    ## One direction of a counter step.
    isName: proc(id: string): bool {.nimcall.}
    verb, stepFn, op: string  ## `inc`, `succ`, `+` (or `dec`, `pred`, `-`)

proc upRule(): StepRule =
  StepRule(isName: isGenName, verb: "inc", stepFn: "succ", op: "+")

proc downRule(): StepRule =
  StepRule(isName: isJoinName, verb: "dec", stepFn: "pred", op: "-")

proc containsStep(n: PNode; name: string; r: StepRule; bare = false): bool =
  ## Whether `n` holds, anywhere, `name` stepped in `r`'s direction:
  ## `name <op> e` (also `e + name` going up) or `<stepFn>(name)`, each in
  ## any call syntax (`callView`). `name` is matched as `operands` reads a
  ## variable (`vm.gen`, `gen.val`, `int(gen)`), or, when `bare` (a
  ## lambda's parameter), without taking a field for it: `other.p + 1`
  ## does not step the parameter `p`.
  if n == nil: return false
  let e = unparen(n)
  proc names(x: PNode): bool = name in operands(x, fields = not bare)
  if e.kind in {nkCall, nkCommand, nkCallStrLit, nkDotExpr, nkInfix}:
    let v = callView(e)
    for args in v.readings:
      if v.verb == r.op and args.len == 2 and
          (names(args[0]) or (r.op == "+" and names(args[1]))):
        return true
      if v.verb == r.stepFn and args.len > 0 and names(args[0]):
        return true
  for i in 0 ..< e.safeLen:
    if containsStep(e[i], name, r, bare): return true

proc firstParam(n: PNode): string =
  ## The first parameter of a `=>` lambda's head: `p`, `(p)`, `(p: int)`.
  let n = unparen(n)
  case n.kind
  of nkIdent, nkAccQuoted: identName(n)
  of nkTupleConstr, nkPar:
    if n.len > 0: firstParam(n[0]) else: ""
  of nkExprColonExpr: identName(n[0])
  else: ""

proc lambdaSteps(f: PNode; r: StepRule): bool =
  ## Whether the function handed to `Signal.update` steps the value it is
  ## given: `succ` / `pred` themselves (in any reference form: `succ`,
  ## `` `succ` ``, `system.succ`, `succ[int]`), or a `proc` literal, a `do`
  ## block or a `=>` lambda whose body steps its first parameter. A named
  ## procedure is not followed.
  let f = unparen(f)
  case f.kind
  of nkIdent, nkAccQuoted, nkDotExpr, nkBracketExpr: nameOf(f) == r.stepFn
  of nkLambda, nkDo:
    let params = f[paramsPos]
    if params.kind == nkFormalParams and params.len > 1 and
        params[1].kind == nkIdentDefs:
      let p = identName(params[1][0])
      p.len > 0 and containsStep(f[bodyPos], p, r, bare = true)
    else: false
  of nkInfix:
    if f.len == 3 and identName(f[0]) == "=>":
      let p = firstParam(f[1])
      p.len > 0 and containsStep(f[2], p, r, bare = true)
    else: false
  else: false

proc stepOf(n: PNode; isCallee: bool; r: StepRule): string =
  ## The counter node `n` itself steps in `r`'s direction, or "":
  ##   * `<verb>(x)`, `<verb>(x, n)` in every call syntax `callView` reads
  ##     (`inc x`, `x.inc`, `system.inc(x)`, `` `inc`(x) ``, `inc[int](x)`,
  ##     ...), with `x` any operand `operands` reads (`vm.x[k]`, `x.val`,
  ##     `int(x)`, ...);
  ##   * `x <op>= n`, also called as a routine (`` `+=`(x, n) ``);
  ##   * `x = <right side stepping x>`: `x + n`, `n + x`, `succ(x)`, any
  ##     call syntax of them; a tuple assignment element by element;
  ##   * `update(x, f)` in every call syntax, with `f` stepping its argument
  ##     (`lambdaSteps`).
  ## A dot expression that is the callee of a call is that call's, and is
  ## left to it.
  case n.kind
  of nkCall, nkCommand, nkCallStrLit, nkDotExpr, nkInfix:
    if n.kind == nkDotExpr and isCallee: return ""
    let v = callView(n)
    for args in v.readings:
      if args.len == 0: continue
      for x in operands(args[0]):
        if not r.isName(x): continue
        if v.verb == r.verb or v.verb == r.op & "=": return x
        if v.verb == "update" and args.len >= 2 and lambdaSteps(args[1], r):
          return x
  of nkAsgn:
    if n.len == 2:
      for (lhs, rhs) in assignedPairs(n[0], n[1]):
        for x in operands(lhs):
          if r.isName(x) and containsStep(rhs, x, r): return x
  else: discard
  ""

proc isAsyncStateValue(a: PNode): bool =
  ## Whether a value is one of `AsyncState`'s: `asIdle`, `AsyncState.asIdle`,
  ## `m.AsyncState.asIdle`, or a conversion to it (`AsyncState(0)`,
  ## `x.AsyncState`).
  let a = unparen(a)
  let name = nameOf(a)
  name in AsyncStateValues or name == "AsyncState" or
    (a.kind in {nkCall, nkCommand} and callView(a).verb == "AsyncState")

proc pendingSignalOf(n: PNode; path: seq[Frame]; isCallee: bool): seq[string] =
  ## The names of the pending or `AsyncState` signal `n` creates, if it
  ## creates one: `createSignal` in every call syntax (`callView`), an
  ## `AsyncState` signal by its generic argument or its first value, bound
  ## to any name `boundNames` reads. An `AsyncState` signal bound to no
  ## name is reported as `createSignal`.
  if n.kind notin {nkCall, nkCommand, nkCallStrLit, nkDotExpr}: return
  if n.kind == nkDotExpr and isCallee: return
  let v = callView(n)
  if v.verb != "createSignal": return
  var asyncState = false
  for g in v.generics:
    if nameOf(g) == "AsyncState": asyncState = true
  for a in v.firstArgs:
    if isAsyncStateValue(a): asyncState = true
  let names = boundNames(path)
  for name in names:
    if asyncState or name.saysPending: result.add name
  if asyncState and names.len == 0: result.add "createSignal"

proc phaseEnumOf(n: PNode): string =
  ## The name of a `*Phase` / `*State` / `*Status` / `*Stage` enum type
  ## definition with a loading, pending, ... member, or "".
  if n.kind != nkTypeDef or n.len < 3 or n[2].kind != nkEnumTy: return ""
  let name = identName(n[0])
  if not (name.endsWith("Phase") or name.endsWith("State") or
          name.endsWith("Status") or name.endsWith("Stage")): return ""
  for i in 1 ..< n[2].len:
    let m = n[2][i]
    let member =
      if m.kind == nkEnumFieldDef: identName(m[0]) else: identName(m)
    if member.saysPending: return name
  ""

proc modulePaths(n: PNode): seq[string] =
  ## The module paths an `import` / `from` / `include` / `export` item
  ## names, a bracket group expanded: `std/[os, strutils]` is `std/os` and
  ## `std/strutils`; `a as b` is `a`; a `pkg/` prefix is dropped.
  let n = unparen(n)
  case n.kind
  of nkIdent, nkAccQuoted: result = @[identName(n)]
  of nkStrLit .. nkTripleStrLit: result = @[n.strVal]
  of nkBracket:
    for c in n: result.add modulePaths(c)
  of nkInfix:
    if n.len == 3:
      let op = identName(n[0])
      if op == "/":
        for l in modulePaths(n[1]):
          for r in modulePaths(n[2]): result.add l & "/" & r
      elif op == "as":
        result = modulePaths(n[1])
  of nkImportAs: result = modulePaths(n[0])
  of nkPrefix:
    if n.len == 2 and identName(n[0]) == "/":
      for r in modulePaths(n[1]): result.add "/" & r
  else: discard
  for p in result.mitems:
    if p.startsWith("pkg/"): p = p[4 .. ^1]

proc importedModules(n: PNode): seq[string] =
  ## The modules `n` and its children import, include or export.
  if n == nil: return
  case n.kind
  of nkImportStmt, nkIncludeStmt, nkExportStmt:
    for c in n: result.add modulePaths(c)
  of nkFromStmt, nkImportExceptStmt, nkExportExceptStmt:
    if n.len > 0: result.add modulePaths(n[0])
  else:
    for i in 0 ..< n.safeLen: result.add importedModules(n[i])

type
  Scan = object
    ## What one file holds, read from its syntax tree.
    findings: seq[Finding]                  ## rule 2, every one
    retired: seq[tuple[line: int; name: string]]  ## rule 1, in the tree
    modules: seq[string]                    ## what it imports

proc inCalleePosition(path: seq[Frame]): bool =
  ## Whether the node at the end of `path` is what a call calls: child 0 of
  ## a call, through the parentheses and the generic instantiation of the
  ## callee (`(m.f)(x)`, `m.f[T](x)`).
  var i = path.high
  while i >= 0 and path[i].child == 0 and path[i].node.kind in {nkPar,
      nkBracketExpr}:
    dec i
  i >= 0 and path[i].child == 0 and
    path[i].node.kind in {nkCall, nkCommand, nkCallStrLit}

proc visit(n: PNode; path: var seq[Frame]; file: string; s: var Scan) =
  if n == nil: return
  let isCallee = inCalleePosition(path)
  let line = firstLine(n)
  template add(k: Kind; sym: string) =
    s.findings.add Finding(file: file, kind: k, symbol: sym, line: line)
  let up = stepOf(n, isCallee, upRule())
  if up.len > 0: add(kCounter, up)
  let down = stepOf(n, isCallee, downRule())
  if down.len > 0: add(kJoinCounter, down)
  for name in pendingSignalOf(n, path, isCallee): add(kPendingSignal, name)
  let phase = phaseEnumOf(n)
  if phase.len > 0: add(kPhaseEnum, phase)
  if n.kind in {nkIdent, nkAccQuoted}:
    let id = identName(n)
    for r in RetiredIdents:
      if sameIdent(id, r): s.retired.add (line, r)
    return
  for m in importedModules(if n.kind in {nkImportStmt, nkIncludeStmt,
      nkExportStmt, nkFromStmt, nkImportExceptStmt, nkExportExceptStmt}: n
      else: nil):
    for r in RetiredModules:
      if m == r: s.retired.add (line, r)
  for i in 0 ..< n.safeLen:
    path.add (n, i)
    visit(n[i], path, file, s)
    discard path.pop

proc scan(file: string; p: Parsed): Scan =
  var path: seq[Frame]
  visit(p.ast, path, file, result)
  result.modules = importedModules(p.ast)

proc isIsoNim(module: string): bool =
  module == "isonim" or module.startsWith("isonim/")

# --- The detectors' entry points (what the controls call) -------------------

proc findings(file: string; lines: seq[string]): seq[Finding] =
  ## What rule 2 finds in one file (scope aside), every finding.
  scan(file, parseNim(lines, file)).findings

proc stepsIn(lines: seq[string]; kind: Kind): seq[Finding] =
  for f in findings("snippet.nim", lines):
    if f.kind == kind: result.add f

proc counterIncrementIn(lines: seq[string]; n: int): string =
  ## The stale-answer counter stepped up by the statement that starts on
  ## line `n` (0-based) of a snippet, or "".
  for f in stepsIn(lines, kCounter):
    if f.line == n + 1: return f.symbol

proc joinCountdownIn(lines: seq[string]; n: int): string =
  ## The join counter counted down by the statement that starts on line
  ## `n` (0-based) of a snippet, or "".
  for f in stepsIn(lines, kJoinCounter):
    if f.line == n + 1: return f.symbol

proc counterIncrement(line: string): string =
  ## The first stale-answer counter a line steps up, or "".
  for f in stepsIn(@[line], kCounter): return f.symbol

proc joinCountdown(line: string): string =
  ## The first join counter a line counts down, or "".
  for f in stepsIn(@[line], kJoinCounter): return f.symbol

proc pendingSignals(src: string): seq[string] =
  ## The names of the pending and `AsyncState` signals a snippet creates.
  for f in stepsIn(src.splitLines, kPendingSignal): result.add f.symbol

proc phaseEnums(lines: seq[string]): seq[(int, string)] =
  ## The 1-based line and name of each phase enum of a snippet.
  for f in stepsIn(lines, kPhaseEnum): result.add (f.line, f.symbol)

proc importsIsoNim(lines: seq[string]): bool =
  for m in importedModules(parseNim(lines).ast):
    if m.isIsoNim: return true

proc isWordChar(c: char): bool = c.isAlphaNumeric or c == '_'

proc hasWord(hay, needle: string): bool =
  ## Whether `needle` occurs in `hay` with no word character on either side.
  var start = 0
  while true:
    let at = hay.find(needle, start)
    if at < 0: return false
    let before = if at == 0: ' ' else: hay[at - 1]
    let after = if at + needle.len >= hay.len: ' ' else: hay[at + needle.len]
    if not before.isWordChar and not after.isWordChar: return true
    start = at + needle.len

proc retiredMention(line: string): string =
  ## The retired identifier or module a line's TEXT names (code, comments
  ## and literals alike: a mention is a mention), or "". Comments are not in
  ## the syntax tree, so this text scan is what finds a retired name in one.
  for id in RetiredIdents:
    if line.hasWord(id): return id
  for m in RetiredModules:
    if m in line: return m

proc retiredInCode(lines: seq[string]): seq[string] =
  ## The retired identifiers and modules a snippet's syntax tree names.
  for r in scan("snippet.nim", parseNim(lines)).retired: result.add r.name

proc retiredUse(line: string): string =
  ## The retired name a line uses, in its tree or in its text, or "".
  let inCode = retiredInCode(@[line])
  if inCode.len > 0: inCode[0] else: retiredMention(line)

proc collectSources(dir, rel: string; acc: var seq[string]) =
  ## Walks `dir` (the checkout path `rel`), pruning hidden and build
  ## directories before descending.
  ## Symbolic links are not followed (a Nix `result` link points outside
  ## the checkout).
  for kind, name in walkDir(dir, relative = true, skipSpecial = true):
    let r = if rel.len == 0: name else: rel & "/" & name
    case kind
    of pcDir:
      if not (name.startsWith(".") or name in SkippedDirs):
        collectSources(dir / name, r, acc)
    of pcFile:
      if r != ThisFile and (r.endsWith(".nim") or r.endsWith(".nims") or
          r.endsWith(".nimble")):
        acc.add r
    else: discard

proc sources(): seq[string] =
  collectSources(RepoRoot, "", result)

proc allows(f: Finding; list: openArray[Allowance] = Allowed): bool =
  for a in list:
    if a.file == f.file and a.kind == f.kind and a.symbol == f.symbol:
      return true

suite "the detectors catch a planted use":
  # The positive controls: a detector that cannot see these lines would
  # report every tree clean. A control that is a fragment of a statement
  # (a constructor's field, a type's member) is completed to the smallest
  # statement holding it: the gate parses whole files.
  test "retired identifiers and modules":
    check retiredUse("  let r = createResource(fetchUser)") == "createResource"
    check retiredUse("import isonim/core/suspense") == "isonim/core/suspense"
    check retiredUse("startTransition(proc() = discard)") == "startTransition"
    check retiredUse("  if r.state == ResourceState.Ready:") == "ResourceState"
    check retiredUse("  # a mention in a comment: SuspenseContext") == "SuspenseContext"
    check retiredUse("let r = createAsync(fetchUser)") == ""
    check retiredUse("let fd = createAsyncNativeSocket(d)") == ""
    # The streaming renderer's hand-filled boundaries are retired.
    check retiredUse("  ctx.ssrSuspense(\"<p>Loading...</p>\", nil, \"deferred\")") == "ssrSuspense"
    check retiredUse("  sr.ctx.resolveBoundary(\"deferred\", \"<p>later</p>\")") == "resolveBoundary"
    check retiredUse("let html = waitFor renderToStringAsync(app)") == "renderToStringAsync"
    check retiredUse("  # a mention in a comment: SuspenseBoundary") == "SuspenseBoundary"
    check retiredUse("  let b = ctx.streamLoading(\"<p>Loading...</p>\")") == ""
    # In the tree: Nim's identifier equality, quoting and bracket imports,
    # which no text match sees.
    check retiredInCode(@["let r = create_resource(fetchUser)"]) == @["createResource"]
    check retiredInCode(@["let r = createresource(fetchUser)"]) == @["createResource"]
    check retiredInCode(@["let r = `createResource`(fetchUser)"]) == @["createResource"]
    check retiredInCode(@["import isonim/core/[signals, suspense]"]) ==
      @["isonim/core/suspense"]
    check retiredInCode(@["from isonim/core/transition import useTransition"]) ==
      @["isonim/core/transition", "useTransition"]
    check retiredInCode(@["import pkg/isonim/server/data_loading"]) ==
      @["isonim/server/data_loading"]
    check retiredInCode(@["let r = CreateResource(x)"]).len == 0
    check retiredInCode(@["# createResource", "echo \"createResource\""]).len == 0
    check retiredMention("echo \"createResource\"") == "createResource"
  test "stale-answer counters":
    check counterIncrement("    inc vm.loadGeneration") == "loadGeneration"
    check counterIncrement("  inc(self.gen)") == "gen"
    check counterIncrement("  epoch += 1") == "epoch"
    check counterIncrement("  gen = gen + 1") == "gen"
    check counterIncrement("  vm.loadGeneration.inc()") == "loadGeneration"
    check counterIncrement("  vm.epoch.val += 1") == "epoch"
    check counterIncrement("  self.gen = self.gen + 1") == "gen"
    check counterIncrement("  vm.gen.val = vm.gen.val + 1") == "gen"
    check counterIncrement("  let current = gen; gen += 1") == "gen"
    # The viewmodels' own spelling of a load counter.
    # A one-line body: `inc` after a proc head, not only at a line's start.
    check counterIncrement("proc bumpGen() = inc gripLoadGen") == "gripLoadGen"
    check joinCountdown("proc settled() = dec pending") == "pending"
    check counterIncrement("  inc vm.routeToken") == "routeToken"
    check counterIncrement("  inc target.loadToken") == "loadToken"
    check counterIncrement("  vm.readToken.val = vm.readToken.val + 1") == "readToken"
    # A counter held in a signal, stepped by the keyword or the method.
    check counterIncrement("  inc vm.gen.val") == "gen"
    check counterIncrement("  vm.epoch.val.inc") == "epoch"
    check counterIncrement("  inc(vm.loadToken, 2)") == "loadToken"
    check counterIncrement("  inc val(vm.loadToken)") == "loadToken"
    check counterIncrement("  inc vm.loadToken.val()") == "loadToken"
    check counterIncrement("  vm.loadToken.inc 2") == "loadToken"
    check counterIncrement("  inc count") == ""
    check counterIncrement("  let n = vm.loadGeneration") == ""
    check counterIncrement("  echo \"gen += 1\"") == ""
    check counterIncrement("  if gen == current: return") == ""
    check counterIncrement("  if token != target.loadToken: return") == ""
    check counterIncrement("    check ClampTokenUsage.maxTokens > 0") == ""
  test "join counters":
    check joinCountdown("    dec pending") == "pending"
    check joinCountdown("  dec(vm.pendingLoads)") == "pendingLoads"
    check joinCountdown("  waiting -= 1") == "waiting"
    check joinCountdown("  self.pending.val -= 1") == "pending"
    # The mirror of every increment form above (review r7: an assignment
    # and a method-call `dec` passed the earlier detector).
    check joinCountdown("  dec waiting") == "waiting"
    check joinCountdown("  dec(pending)") == "pending"
    check joinCountdown("  dec(vm.outstanding, 2)") == "outstanding"
    check joinCountdown("  vm.pendingLoads.dec()") == "pendingLoads"
    check joinCountdown("  waiting.dec") == "waiting"
    check joinCountdown("  remaining.dec(2)") == "remaining"
    check joinCountdown("  outstanding -= 2") == "outstanding"
    check joinCountdown("  pending = pending - 1") == "pending"
    check joinCountdown("  self.remainingLoads = self.remainingLoads - 1") ==
      "remainingLoads"
    check joinCountdown("  vm.pending.val = vm.pending.val - 1") == "pending"
    check joinCountdown("  vm.waiting.val -= 1") == "waiting"
    check joinCountdown("  dec vm.pending.val") == "pending"
    check joinCountdown("  vm.outstanding.val.dec()") == "outstanding"
    check joinCountdown("  let left = remaining; remaining -= 1") == "remaining"
    # One-line bodies.
    check joinCountdown("proc settled() = pending -= 1") == "pending"
    check joinCountdown("proc settled() = waiting.dec") == "waiting"
    check joinCountdown("  let answer = proc() = (outstanding = outstanding - 1)") ==
      "outstanding"
    # Ordinary arithmetic and reads are not a countdown.
    check joinCountdown("  width = width - 1") == ""
    check joinCountdown("  let last = items[idx - 1]") == ""
    check joinCountdown("  idx -= 1") == ""
    check joinCountdown("  dec idx") == ""
    check joinCountdown("  let shown = pending - 1") == ""
    check joinCountdown("  if pending == pending - 1: return") == ""
    check joinCountdown("  vm.pending.val = 0") == ""
    check joinCountdown("  pending = total - 1") == ""
    check joinCountdown("  pending = total - pending") == ""
    check joinCountdown("  inc pending") == ""
    check joinCountdown("  pending.decode()") == ""
    # A word or an operator inside a string literal (the viewmodels'
    # tests/test_changes_vm).
    check joinCountdown("  let pending = changesOver(\"all-pending\")") == ""
    check joinCountdown("  echo \"pending = pending - 1\"") == ""
    check counterIncrement("  let gen = load(\"gen+next\")") == ""
    check joinCountdown("  while b >= a and s[b] in {' '}: dec b") == ""
    check joinCountdown("        dec left") == ""
    check joinCountdown("    dec: SuggestionDecision") == ""
    check joinCountdown("    if pending > 0: return") == ""
    check joinCountdown("  echo \"dec pending\"") == ""
  test "a counter stepped through a signal's update":
    # IsoNim steps its own counters so (isonim's editor views:
    # page_preview.nim, component_edit.nim, component_detail.nim).
    check counterIncrement("      pageSrcdocGeneration.update(proc(previous: int): int = previous + 1)") ==
      "pageSrcdocGeneration"
    check counterIncrement("      srcdocGeneration.update(proc(previous: int): int = previous + 1)") ==
      "srcdocGeneration"
    check counterIncrement("      detailSrcdocGeneration.update(proc(previous: int): int = previous + 1)") ==
      "detailSrcdocGeneration"
    check counterIncrement("  vm.loadToken.update(proc(t: int): int = t + 1)") == "loadToken"
    check joinCountdown("  vm.pending.update(proc(n: int): int = n - 1)") == "pending"
    # The call, method, `.val`, `do` and `=>` spellings, and the bodies.
    check counterIncrement("  update(vm.loadToken, proc(t: int): int = t + 1)") == "loadToken"
    check counterIncrement("  update vm.gen, proc(p: int): int = p + 1") == "gen"
    check counterIncrement("  vm.gen.val.update(proc(p: int): int = p + 1)") == "gen"
    check counterIncrement("  vm.epoch.update do (e: int) -> int: e + 1") == "epoch"
    check counterIncrement("  vm.gen.update((p) => p + 1)") == "gen"
    check counterIncrement("  vm.gen.update(p => p + 1)") == "gen"
    check counterIncrement("  vm.gen.update((p: int) => p + 2)") == "gen"
    check counterIncrement("  gen.update(proc(p: int): int = 1 + p)") == "gen"
    check counterIncrement("  gen.update(proc(p: int): int = succ(p))") == "gen"
    check counterIncrement("  gen.update(proc(p: int): int = p.succ)") == "gen"
    check counterIncrement("  gen.update(proc(p: int): int = result = p + 1)") == "gen"
    check counterIncrement("  gen.update(proc(p: int): int = return p + 1)") == "gen"
    check counterIncrement("  gen.update(succ)") == "gen"
    check joinCountdown("  update(pending, proc(n: int): int = pred(n))") == "pending"
    check joinCountdown("  vm.waiting.update do (w: int) -> int: w - 1") == "waiting"
    check joinCountdown("  remaining.update(r => r - 1)") == "remaining"
    check joinCountdown("  vm.outstanding.val.update(proc(o: int): int = o.pred)") ==
      "outstanding"
    check joinCountdown("  pending.update(pred)") == "pending"
    # Across lines: the statement is read whole, and found at its first line.
    check counterIncrementIn(@["  vm.loadToken.update(proc(t: int): int =",
                               "    t + 1)"], 0) == "loadToken"
    check counterIncrementIn(@["  vm.epoch.update do (e: int) -> int:",
                               "    e + 1"], 0) == "epoch"
    check joinCountdownIn(@["  vm.pending.update(proc(", "      n: int): int = n - 1)"], 0) ==
      "pending"
    check joinCountdownIn(@["  dec(", "    pending)"], 0) == "pending"
    check joinCountdownIn(@["  dec(", "    pending)"], 1) == ""
    check counterIncrementIn(@["  gen =", "    gen + 1"], 0) == "gen"
    # Not a step: another operation, another name, another direction.
    check counterIncrement("  x.update(proc(p: int): int = p * 2)") == ""
    check counterIncrement("  gen.update(proc(p: int): int = p * 2)") == ""
    check counterIncrement("  items.update(proc(xs: seq[int]): seq[int] = xs & @[1])") == ""
    check counterIncrement("  vm.items.update(proc(n: int): int = n + 1)") == ""
    check counterIncrement("  gen.update(proc(p: int): int = other + 1)") == ""
    check counterIncrement("  gen.update(proc(p: int): int = other.p + 1)") == ""
    check counterIncrement("  gen.update(proc(p: int): int = p - 1)") == ""
    check counterIncrement("  gen.update(bump)") == ""
    check joinCountdown("  pending.update(proc(n: int): int = n + 1)") == ""
    check joinCountdown("  pending.update(proc(n: int): int = 1 - n)") == ""
    check counterIncrement("      if update() and commitDraft != nil: commitDraft(close))") == ""
    check counterIncrementIn(@["  gen.update(proc(p: int): int =", "    p * 2)"], 0) == ""
  test "succ and pred":
    check counterIncrement("  gen = succ(gen)") == "gen"
    check counterIncrement("  gen = gen.succ") == "gen"
    check counterIncrement("  vm.gen.val = vm.gen.val.succ") == "gen"
    check counterIncrement("  vm.loadToken = succ(vm.loadToken, 2)") == "loadToken"
    check joinCountdown("  pending = pred(pending)") == "pending"
    check joinCountdown("  vm.pending.val = vm.pending.val.pred") == "pending"
    check counterIncrement("  let next = succ(gen)") == ""
    check counterIncrement("  gen = pred(gen)") == ""
    check joinCountdown("  pending = succ(pending)") == ""
  test "literals and comments hide only themselves":
    # A char literal holding a quote or a hash (review r8).
    check counterIncrement("  if c == '\"': inc gen") == "gen"
    check joinCountdown("  if c == '#': dec pending") == "pending"
    check counterIncrement("  if c == '\\'': inc gen") == "gen"
    check joinCountdown("  if c == '\\\\': dec pending") == "pending"
    check counterIncrement("  let q = '\\x22'; inc gen") == "gen"
    check counterIncrement("  let b = 1'u8; inc gen") == "gen"
    check counterIncrement("  echo \"it's\"; inc gen") == "gen"
    # A raw string: a backslash is plain, `\"\"` is a quote (review r8).
    check counterIncrement("  let p = r\"C:\\\"; inc gen") == "gen"
    check counterIncrement("  let p = R\"a\"\"b\"; inc gen") == "gen"
    check joinCountdown("  let p = r\"a\"\"#\"; dec pending") == "pending"
    check counterIncrement("  let p = fmt\"{x}\\\"; inc gen") == "gen"
    check counterIncrement("  let s = r\"\"\"C:\\\"\"\"; inc gen") == "gen"
    check counterIncrement("  let s = \"\"\"a\"\"\"\"; inc gen") == "gen"
    # What a literal or a comment holds is not code.
    check counterIncrement("  echo r\"inc gen\"") == ""
    check joinCountdown("  echo fmt\"dec {pending}\"") == ""
    check counterIncrement("  let c = '#' # inc gen") == ""
    check counterIncrement("  if c == '#': discard x") == ""
    check joinCountdown("  if c == '#': discard x") == ""
    # Across lines: a triple-quoted string and the comment blocks.
    let triple = @["  let s = \"\"\"", "inc gen", "\"\"\"; inc gen"]
    check counterIncrementIn(triple, 1) == ""
    check counterIncrementIn(triple, 2) == "gen"
    let blockComment = @["#[ a", "inc gen #[ nested ]#", "]# inc gen"]
    check counterIncrementIn(blockComment, 1) == ""
    check counterIncrementIn(blockComment, 2) == "gen"
    check counterIncrementIn(@["##[ doc ]## inc gen"], 0) == "gen"
    # The tokens: the compiler's lexer, so a char literal holding `#` opens
    # no comment and a raw string's backslash is plain.
    check identifiers("let c = '#'; gen") == @["let", "c", "gen"]
    check identifiers("  if c == '#': x # note") == @["if", "c", "x"]
    check literals("  if c == '#': x # note") == @["#"]
    check literals("x = r\"a\\\"") == @["a\\"]
    check literals("x = \"a\\\"b\"") == @["a\"b"]
  test "pending signals":
    check pendingSignals("  let loading = createSignal(false)") == @["loading"]
    check pendingSignals("type Vm = object\n  isPending*: Signal[bool] = createSignal(false)") ==
      @["isPending"]
    check pendingSignals("  st = createSignal[AsyncState](asIdle)") == @["st"]
    check pendingSignals("  let waitingForReply = createSignal(false)") == @["waitingForReply"]
    check pendingSignals("  InboxVm(cursorPending: createSignal(false), fast: newCursor())") ==
      @["cursorPending"]
    check pendingSignals("  Vm(revision: createSignal(0), state: createSignal(asIdle))") ==
      @["state"]
    check pendingSignals("  SourceFeed[T](state: createSignal(asLoading), error: createSignal(\"\"))") ==
      @["state"]
    check pendingSignals("  let st = createSignal(AsyncState.asReady)") == @["st"]
    check pendingSignals("  register(createSignal(asIdle))") == @["createSignal"]
    check pendingSignals("  let count = createSignal(0)").len == 0
    check pendingSignals("  let shown = createSignal(asked)").len == 0
    check pendingSignals("  let loading = 0; let shown = createSignal(false)").len == 0
  test "IsoNim imports":
    check importsIsoNim(@["import isonim/core/signals"])
    check importsIsoNim(@["import isonim"])
    check importsIsoNim(@["import std/[os, strutils], isonim"])
    check importsIsoNim(@["from isonim import createSignal"])
    check importsIsoNim(@["import std/os,", "  isonim/dsl/ui"])
    check importsIsoNim(@["when defined(js):", "  import isonim/dsl/ui"])
    check importsIsoNim(@["import isonim as iso"])
    check not importsIsoNim(@["import isonim_tui/app"])
    check not importsIsoNim(@["# import isonim"])
    check not importsIsoNim(@["import std/os"])
    # A package named after IsoNim is not IsoNim's (the viewmodels' umbrella).
    check not importsIsoNim(@["import nim_agents_isonim_viewmodels"])
    # The module's sources import IsoNim inside a `when` branch.
    check importsIsoNim(@["when not defined(isNginxTest):",
                          "  import isonim/core/signals"])
  test "phase enums":
    check phaseEnums(@["type", "  LoadPhase = enum", "    lpIdle", "    lpLoading",
                       "  Other = object"]) == @[(2, "LoadPhase")]
    check phaseEnums(@["type ReplyState* = enum rsIdle, rsPending, rsDone"]) ==
      @[(1, "ReplyState")]
    check phaseEnums(@["type FetchStatus* {.pure.} = enum", "  idle, fetching"]) ==
      @[(1, "FetchStatus")]
    check phaseEnums(@["type Stage2Stage = enum", "  s0 = \"idle\", s1 = \"busy\"", "  sRefreshing = 3"]) ==
      @[(1, "Stage2Stage")]
    check phaseEnums(@["type LoadState = enum ls0 = \"loading\", ls1"]).len == 0
    check phaseEnums(@["type Color = enum red, loadingRed"]).len == 0
    check phaseEnums(@["type ToolState = enum tsOn, tsOff"]).len == 0
  test "every word of every name rule, one control each":
    # Each line holds exactly one word of a rule, so taking that word out
    # of the rule fails at least this line (the generated suites below
    # check the same words in every form, against answers written as data).
    # A stale-answer counter: the whole words and the suffixes.
    check counterIncrement("  inc generation") == "generation"
    check counterIncrement("  inc gen") == "gen"
    check counterIncrement("  inc epoch") == "epoch"
    check counterIncrement("  inc token") == "token"
    check counterIncrement("  inc vm.loadGeneration") == "loadGeneration"
    check counterIncrement("  inc vm.loadGen") == "loadGen"
    check counterIncrement("  inc vm.loadEpoch") == "loadEpoch"
    check counterIncrement("  inc vm.loadToken") == "loadToken"
    # A pending signal: one name per pending word.
    check pendingSignals("  let loading = createSignal(false)") == @["loading"]
    check pendingSignals("  let isPending = createSignal(false)") == @["isPending"]
    check pendingSignals("  let isBusy = createSignal(false)") == @["isBusy"]
    check pendingSignals("  let isFetching = createSignal(false)") == @["isFetching"]
    check pendingSignals("  let inFlight = createSignal(false)") == @["inFlight"]
    check pendingSignals("  let requestInFlight = createSignal(false)") ==
      @["requestInFlight"]
    check pendingSignals("  let request_in_flight = createSignal(false)") ==
      @["request_in_flight"]
    check pendingSignals("  let awaitingReply = createSignal(false)") == @["awaitingReply"]
    check pendingSignals("  let refreshing = createSignal(false)") == @["refreshing"]
    # An `AsyncState` signal: one value each, with no generic argument and
    # a name that says nothing.
    check pendingSignals("  let st = createSignal(asIdle)") == @["st"]
    check pendingSignals("  let st = createSignal(asLoading)") == @["st"]
    check pendingSignals("  let st = createSignal(asReady)") == @["st"]
    check pendingSignals("  let st = createSignal(asError)") == @["st"]
    # A phase enum: one member per pending word, in a `*State` enum ...
    check phaseEnums(@["type ReplyState = enum rsIdle, rsLoading"]) == @[(1, "ReplyState")]
    check phaseEnums(@["type ReplyState = enum rsIdle, rsPending"]) == @[(1, "ReplyState")]
    check phaseEnums(@["type ReplyState = enum rsIdle, rsBusy"]) == @[(1, "ReplyState")]
    check phaseEnums(@["type ReplyState = enum rsIdle, rsFetching"]) == @[(1, "ReplyState")]
    check phaseEnums(@["type ReplyState = enum rsIdle, rsInFlight"]) == @[(1, "ReplyState")]
    check phaseEnums(@["type ReplyState = enum rs_idle, rs_in_flight"]) ==
      @[(1, "ReplyState")]
    check phaseEnums(@["type ReplyState = enum rsIdle, rsAwaiting"]) == @[(1, "ReplyState")]
    check phaseEnums(@["type ReplyState = enum rsIdle, rsRefreshing"]) == @[(1, "ReplyState")]
    # ... and one enum per name suffix, with an in-flight member.
    check phaseEnums(@["type ReplyPhase = enum rpIdle, rpInFlight"]) == @[(1, "ReplyPhase")]
    check phaseEnums(@["type ReplyStatus = enum rpIdle, rpInFlight"]) == @[(1, "ReplyStatus")]
    check phaseEnums(@["type ReplyStage = enum rpIdle, rpInFlight"]) == @[(1, "ReplyStage")]
    # A join counter: one name per pending word, `remaining`, `outstanding`.
    check joinCountdown("  dec loadingCount") == "loadingCount"
    check joinCountdown("  dec pendingLoads") == "pendingLoads"
    check joinCountdown("  dec busyWorkers") == "busyWorkers"
    check joinCountdown("  dec fetchingLeft") == "fetchingLeft"
    check joinCountdown("  dec inFlight") == "inFlight"
    check joinCountdown("  dec requests_in_flight") == "requests_in_flight"
    check joinCountdown("  dec awaitingCount") == "awaitingCount"
    check joinCountdown("  dec refreshingLeft") == "refreshingLeft"
    check joinCountdown("  dec remaining") == "remaining"
    check joinCountdown("  dec outstanding") == "outstanding"
    # The near misses: no word of a rule, so no finding.
    check counterIncrement("  inc tokens") == ""
    check counterIncrement("  inc generator") == ""
    check pendingSignals("  let flightTime = createSignal(0)").len == 0
    check pendingSignals("  let loaded = createSignal(false)").len == 0
    check phaseEnums(@["type ReplyState = enum rsIdle, rsFlight"]).len == 0
    check phaseEnums(@["type ReplyKind = enum rkIdle, rkInFlight"]).len == 0
    check joinCountdown("  dec flightTime") == ""
  test "in flight, as a phase member and as a signal":
    # What a request in flight looks like when it is written by hand: the
    # phase of a reply, and the flag of a request.
    let src = @["type ReplyPhase = enum rpIdle, rpInFlight",
                "type Vm = object",
                "  requestInFlight: Signal[bool]",
                "proc newVm(): Vm =",
                "  let inFlight = createSignal(false)",
                "  Vm(requestInFlight: createSignal(false))"]
    check phaseEnums(src) == @[(1, "ReplyPhase")]
    check pendingSignals(src.join("\n")) == @["inFlight", "requestInFlight"]
  test "a file that does not parse is reported":
    check parseNim(@["proc f() =", "  inc(gen"]).errors.len > 0
    check parseNim(@["echo \"abc"]).errors.len > 0
    check parseNim(@["proc f() =", "  inc gen"]).errors.len == 0
  test "the allowlist matches by file, kind and symbol":
    # `Allowed` is empty here, so the matching is checked on a list of one.
    let list: seq[Allowance] = @[("src/apps.nim", kPendingSignal,
                                  "cursorPending", "a reason")]
    let f = Finding(file: "src/apps.nim",
                    kind: kPendingSignal, symbol: "cursorPending")
    check f.allows(list)
    check not f.allows
    var other = f
    other.symbol = "readPending"
    check not other.allows(list)
    other = f
    other.kind = kCounter
    check not other.allows(list)
    other = f
    other.file = "src/handler.nim"
    check not other.allows(list)

suite "review r7: adversarial detector controls":
  test "ADV-S1 join countdown written as an assignment":
    check joinCountdown("  pending = pending - 1") == "pending"
    check joinCountdown("  vm.pending.val = vm.pending.val - 1") == "pending"
  test "ADV-S2 join countdown through a method-call dec":
    check joinCountdown("  vm.pendingLoads.dec()") == "pendingLoads"
    check joinCountdown("  waiting.dec") == "waiting"
  test "ADV-S3 other forms already claimed":
    check counterIncrement("  inc(vm.loadGen)") == "loadGen"
    check counterIncrement("  vm.loadToken.inc") == "loadToken"
    check pendingSignals("  let isFetching = createSignal[bool](false)") == @["isFetching"]
    # Completed from the fragment `awaitingReply: createSignal(false),`.
    check pendingSignals("  Vm(awaitingReply: createSignal(false))") == @["awaitingReply"]
    check importsIsoNim(@["import std/os, isonim/core/[signals]"])
    check importsIsoNim(@["import", "  std/os,", "  isonim/core/signals"])
    check importsIsoNim(@["import pkg/isonim/core/signals"])

suite "review r8: adversarial detector controls":
  test "R8-1 a signal-held counter stepped through Signal.update (IsoNim's own idiom)":
    # isonim/src/isonim/editor/views/page_preview.nim:479 steps its counter so.
    check counterIncrement("      pageSrcdocGeneration.update(proc(previous: int): int = previous + 1)") ==
      "pageSrcdocGeneration"
    check counterIncrement("  vm.loadToken.update(proc(t: int): int = t + 1)") == "loadToken"
    check joinCountdown("  vm.pending.update(proc(n: int): int = n - 1)") == "pending"
  test "R8-2 a char literal holding a quote or a hash hides nothing":
    check counterIncrement("  if c == '\"': inc gen") == "gen"
    check joinCountdown("  if c == '#': dec pending") == "pending"
  test "R8-3 a raw string ending in a backslash hides nothing":
    check counterIncrement("  let p = r\"C:\\\"; inc gen") == "gen"
  test "R8-4 strings and escapes elsewhere on the line hide nothing":
    check counterIncrement("  log(\"a\\\"b\"); inc gen") == "gen"
    check joinCountdown("  log(\"x\\\\\"); dec pending") == "pending"
    check counterIncrement("  log(\"\"\"tri\"\"\"); inc gen") == "gen"
    check joinCountdown("  let s = \"\"; pending -= 1") == "pending"
  test "R8-5 comments do not count (consistent with the documented rule)":
    check counterIncrement("  # inc gen") == ""
    check joinCountdown("  discard  ## dec pending") == ""
    check counterIncrement("  let x = 1 # gen += 1") == ""
  test "R8-6 a multi-line dec":
    check joinCountdown("  dec(") == ""
    check joinCountdown("    pending)") == ""
  test "R8-7 names are substrings, not whole words (loud direction only)":
    check joinCountdown("  dec dispending") == "dispending"
    check joinCountdown("  pendingly -= 1") == "pendingly"
    check counterIncrement("  inc generations") == ""
    check counterIncrement("  inc regeneration") == ""
  test "R8-8 crash-free on edge lines":
    for l in ["", "\"", "\\", "'", "inc", "dec", "x.", ".val", "gen.val", "pending =",
              "pending -", "\"unterminated \\", "inc(", "gen.", "a#", "gen.val.inc",
              "r\"", "'\\''"]:
      discard counterIncrement(l)
      discard joinCountdown(l)
      discard pendingSignals(l)
      discard retiredUse(l)

suite "review r9: lexer and joining controls":
  test "R9-1 a doc comment that mentions #[ closes at its ]## (Nim's lexer nests only ##[ there)":
    # compiler/lexer.nim skipMultiLineComment: with isDoc, only `##[` nests
    # and only `]##` closes. The code after the comment must be scanned.
    let src = @["##[ a block comment is written #[ like this ]#, see the manual ]##",
                "proc reload(vm: Vm) =",
                "  inc vm.loadGen"]
    check counterIncrementIn(src, 2) == "loadGen"
    check findings("x.nim", src).len == 1
  test "R9-2 a trailing operator does not swallow the next statement's counter":
    let src = @["  let w = total -", "    1", "  inc gen"]
    check counterIncrementIn(src, 2) == "gen"
    let src2 = @["  let s = a &", "    b", "  dec pending"]
    check joinCountdownIn(src2, 2) == "pending"
    check findings("x.nim", @["  let w = total -", "  inc gen"]).len >= 1
  test "R9-3 an unterminated literal on one line does not hide the next":
    check counterIncrementIn(@["  echo \"abc", "  inc gen"], 1) == "gen"
    check counterIncrementIn(@["  let c = '", "  inc gen"], 1) == "gen"
  test "R9-4 numeric suffixes and escaped chars":
    check counterIncrement("  let b = 0xFF'u8; inc gen") == "gen"
    check counterIncrement("  let f = 1.5'f32; inc gen") == "gen"
    check counterIncrement("  if s[i] == '\\'' and t == '\"': inc gen") == "gen"
  test "R9-5 a do block whose body is two statements":
    let src = @["  vm.epoch.update do (e: int) -> int:",
                "    log \"bump\"",
                "    e + 1"]
    check counterIncrementIn(src, 0) == "epoch"
  test "R9-6 a proc literal whose step is on its tenth line":
    var src = @["  gen.update(proc(p: int): int ="]
    for k in 0 ..< 8: src.add "    # step the generation, line " & $k
    src.add "    p + 1)"
    check counterIncrementIn(src, 0) == "gen"
  test "R9-7 a backtick-quoted counter":
    check counterIncrement("  inc `gen`") == "gen"
  test "R9-8 a second counter on the line of an allowed one":
    let fs = findings("x.nim", @["  inc feed.generation; inc feed.loadGen"])
    var syms: seq[string]
    for f in fs: syms.add f.symbol
    check "loadGen" in syms
  test "R9-1b a doc comment holding an unmatched #[ hides nothing after its ]##":
    # Nim closes this comment at `]##` (the `#[` inside does not nest in a
    # doc comment); the gate keeps it open to the end of the file.
    let src = @["##[ A block comment opens with `#[`; this module has none. ]##",
                "proc reload(vm: Vm) =",
                "  inc vm.loadGen",
                "proc settle(vm: Vm) =",
                "  dec vm.pendingLoads"]
    check counterIncrementIn(src, 2) == "loadGen"
    check joinCountdownIn(src, 4) == "pendingLoads"
    check findings("x.nim", src).len == 2
  test "R9-1c the same comment as a ## line comment is fine (control of the control)":
    let src = @["## A block comment opens with `#[`; this module has none.",
                "proc reload(vm: Vm) =",
                "  inc vm.loadGen"]
    check counterIncrementIn(src, 2) == "loadGen"

suite "every finding is reported":
  test "two counters on one line, and both kinds on one line":
    let fs = findings("x.nim", @["  inc feed.generation; inc feed.loadGen"])
    check fs.len == 2
    check fs[0].symbol == "generation" and fs[1].symbol == "loadGen"
    check fs[0].line == 1 and fs[1].line == 1
    let mixed = findings("x.nim", @["  inc vm.gen; dec vm.pending; let busy = createSignal(false)"])
    var kinds: seq[Kind]
    for f in mixed: kinds.add f.kind
    check kinds == @[kCounter, kJoinCounter, kPendingSignal]
  test "a step far down a long body is found at its statement":
    var src = @["proc reload(vm: Vm) ="]
    for k in 0 ..< 40: src.add "  discard " & $k
    src.add "  vm.loadToken.update(proc(t: int): int ="
    for k in 0 ..< 20: src.add "    # line " & $k
    src.add "    t + 1)"
    let fs = findings("x.nim", src)
    check fs.len == 1
    check fs[0].symbol == "loadToken" and fs[0].line == 42

suite "the checkout's Nim sources":
  let files = sources()
  var isonimFiles: seq[string]
  var found: seq[Finding]
  var unparsed: seq[string]
  var retiredInTree: seq[string]
  for f in files:
    let lines = readFile(RepoRoot / f).splitLines
    let parsed = parseNim(lines, f, snippet = false)
    for e in parsed.errors: unparsed.add f & ":" & e
    let s = scan(f, parsed)
    for r in s.retired: retiredInTree.add f & ":" & $r.line & ": " & r.name
    var iso = false
    for m in s.modules:
      if m.isIsoNim: iso = true
    if iso:
      isonimFiles.add f
      found.add s.findings
  echo "  scanned ", files.len, " Nim files, ", isonimFiles.len,
    " of them IsoNim code; ", found.len, " findings"
  for f in found:
    echo "    ", f.file, ":", f.line, ": ", f.kind, ": ", f.symbol

  test "the gate read the right tree":
    check files.len >= 50
    check isonimFiles.len >= 15
    for vm in ["src/apps.nim", "tests/e2e/apps/isonim_task_app.nim"]:
      check vm in isonimFiles
    # Every allowed entry names a file the gate read as IsoNim code.
    for a in Allowed:
      check a.file in isonimFiles
      check a.reason.len > 0

  test "every scanned file parses":
    for e in unparsed:
      checkpoint e
      fail()

  test "no file names a retired resource, suspense or transition API":
    for e in retiredInTree:
      checkpoint e
      fail()
    for f in files:
      let lines = readFile(RepoRoot / f).splitLines
      for n, line in lines:
        let use = retiredMention(line)
        if use.len > 0:
          checkpoint f & ":" & $(n + 1) & ": " & use
          fail()

  test "no IsoNim file keeps hand-written async state that is not allowed":
    for f in found:
      if not f.allows:
        checkpoint f.file & ":" & $f.line & ": " & $f.kind & ": " & f.symbol
        fail()

  test "every allowed entry is still found (no stale allowlist)":
    for a in Allowed:
      var seen = false
      for f in found:
        if a.file == f.file and a.kind == f.kind and a.symbol == f.symbol:
          seen = true
      if not seen:
        checkpoint a.file & ": " & $a.kind & ": " & a.symbol & " is allowed but gone"
        fail()


suite "review r10: adversarial controls (parser approach)":
  test "R10-1 counters inside a template body and a quote do block are found":
    let src = @["import std/macros",
                "template reload(vm: untyped) =",
                "  inc vm.loadGen",
                "macro bump(vm: untyped): untyped =",
                "  quote do:",
                "    `vm`.loadToken.update(proc(t: int): int = t + 1)",
                "    dec `vm`.pendingLoads"]
    check counterIncrementIn(src, 2) == "loadGen"
    check counterIncrementIn(src, 5) == "loadToken"
    check joinCountdownIn(src, 6) == "pendingLoads"
  test "R10-2 both branches of when defined(js) are read":
    let src = @["when defined(js):", "  proc reload(vm: Vm) = inc vm.loadGen",
                "else:", "  proc reload(vm: Vm) = vm.epoch += 1",
                "  let busy = createSignal(false)"]
    check counterIncrementIn(src, 1) == "loadGen"
    check counterIncrementIn(src, 3) == "epoch"
    check pendingSignals(src.join("\n")) == @["busy"]
  test "R10-3 a qualified call of inc / dec (system.inc) is a step":
    check counterIncrement("  system.inc(vm.loadGen)") == "loadGen"
    check joinCountdown("  system.dec vm.pendingLoads") == "pendingLoads"
  test "R10-4 a keyed counter table stepped per key":
    # A keyed load guarding stale answers per key: `inc vm.loadGen[path]`.
    check counterIncrement("  inc vm.loadGen[path]") == "loadGen"
    check counterIncrement("  vm.fileToken[path] += 1") == "fileToken"
    check joinCountdown("  dec vm.pendingLoads[key]") == "pendingLoads"
  test "R10-5 a file the parser cannot read is reported, not scanned short":
    # Nothing after a stray `)` at top level reaches the tree; the error must show.
    let p = parseNim(@["proc a() = discard", ")", "proc b(vm: Vm) = inc vm.loadGen"])
    check p.errors.len > 0
    # A macro-heavy DSL body that is still valid syntax parses whole.
    let q = parseNim(@["buildHtml(tdiv):", "  button(onclick = proc() = inc vm.loadGen):",
                       "    text \"x\""])
    check q.errors.len == 0
    check counterIncrementIn(@["buildHtml(tdiv):", "  button(onclick = proc() = inc vm.loadGen):",
                               "    text \"x\""], 1) == "loadGen"
  test "R10-6 an included file is scanned as code (it is in src/ or tests/)":
    check findings("x.nim", @["proc reload(vm: Vm) = inc vm.loadGen"]).len == 1
  test "R10-7 a source-code filter does not hide a step from the gate":
    # `nim c` applies the filter of a `#?` first line; the tree read without it
    # shows `bump`, which the compiler runs as `inc`.
    let src = @["#? replace(sub = \"bump\", by = \"inc\")",
                "proc reload(vm: Vm) = bump vm.loadGen"]
    check findings("x.nim", src).len == 1 or parseNim(src).errors.len > 0
  test "R10-8 a module-qualified createSignal":
    check pendingSignals("  let loading = isonim.createSignal[bool](false)") == @["loading"]
    check pendingSignals("  let st = signals.createSignal(asIdle)") == @["st"]
    check pendingSignals("  let loading = signals.createSignal(false)") == @["loading"]
  test "R10-9 several names in one definition":
    check pendingSignals("  var shown, loading = createSignal(false)").len > 0
  test "R10-10 the qualified forms' controls of the control":
    check counterIncrement("  inc(vm.loadGen)") == "loadGen"
    check pendingSignals("  let st = createSignal(asIdle)") == @["st"]

# --- Generated cross-products: every form on every detector -----------------
#
# The controls above are hand-listed; each review found a spelling none of
# them listed. These are generated instead: every callee form of every verb,
# every wrapper on every counter, every binding form on every detector, each
# with its negative controls, so a form the gate misses on one verb or one
# detector cannot hide behind a form it reads on another. Every generated
# snippet must parse without an error, so a case cannot pass because the
# parser dropped it.

type
  CalleeForm = enum
    cfCall = "call", cfCommand = "command", cfQuotedCall = "backticked call",
    cfQuotedCommand = "backticked command",
    cfQualifiedCall = "qualified call",
    cfQualifiedCommand = "qualified command",
    cfQualifiedQuoted = "qualified backticked call",
    cfGenericCall = "generic call",
    cfQualifiedGeneric = "qualified generic call",
    cfParenCallee = "parenthesized callee",
    cfParenQualified = "parenthesized qualified callee",
    cfMethodCall = "method call", cfMethodCommand = "method command",
    cfMethodBare = "method call without parentheses",
    cfQuotedMethod = "backticked method call",
    cfGenericMethod = "generic method call"

const
  QualifiedForms = {cfQualifiedCall, cfQualifiedCommand, cfQualifiedQuoted,
                    cfQualifiedGeneric, cfParenQualified}
  GenericForms = {cfGenericCall, cfQualifiedGeneric, cfGenericMethod}
  CommandForms = {cfCommand, cfQuotedCommand, cfQualifiedCommand,
                  cfMethodCommand}
    ## `f a, b`: inside a list a command takes the items after it as its
    ## own arguments (that is Nim, not the gate), so a command is generated
    ## only where nothing follows it in the same list.
  Qualifiers = ["system", "isonim", "isonim.core", "seq", "strutils"]
    ## A module (`system.inc`), a package path written as one
    ## (`a.b.verb`), and names that are not counters (`seq.inc`,
    ## `strutils.dec`): the qualifier never makes the step or hides it.
  WrapperShapes = ["$", "($)", "$[]", "$[path]", "$[a, b]", "$[path][k]",
                   "$.val", "val($)", "$.val()", "$[].val", "$.val[path]",
                   "(addr $)[]", "addr($)[]", "unsafeAddr($)[]", "int($)",
                   "$.int", "Gen($)", "cast[int]($)",
                   "$.mgetOrPut(path, 0)", "mgetOrPut($, path, 0)",
                   "`[]`($, path)"]
  AllForms = {low(CalleeForm) .. high(CalleeForm)}
    ## Every wrapper `operands` strips, `$` the expression it wraps.

proc render(form: CalleeForm; verb: string; args: seq[string];
            qualifier = "system"; generic = "int"): string =
  ## `verb` called with `args` in `form`, or "" when the form cannot carry
  ## that many arguments (a command needs one, a method call a receiver).
  let all = args.join(", ")
  let rest = if args.len > 1: args[1 .. ^1].join(", ") else: ""
  let q = qualifier & "."
  case form
  of cfCall: verb & "(" & all & ")"
  of cfCommand: (if args.len == 0: "" else: verb & " " & all)
  of cfQuotedCall: "`" & verb & "`(" & all & ")"
  of cfQuotedCommand: (if args.len == 0: "" else: "`" & verb & "` " & all)
  of cfQualifiedCall: q & verb & "(" & all & ")"
  of cfQualifiedCommand: (if args.len == 0: "" else: q & verb & " " & all)
  of cfQualifiedQuoted: q & "`" & verb & "`(" & all & ")"
  of cfGenericCall: verb & "[" & generic & "](" & all & ")"
  of cfQualifiedGeneric: q & verb & "[" & generic & "](" & all & ")"
  of cfParenCallee: "(" & verb & ")(" & all & ")"
  of cfParenQualified: "(" & q & verb & ")(" & all & ")"
  of cfMethodCall:
    (if args.len == 0: "" else: args[0] & "." & verb & "(" & rest & ")")
  of cfMethodCommand:
    (if args.len < 2: "" else: args[0] & "." & verb & " " & rest)
  of cfMethodBare: (if args.len != 1: "" else: args[0] & "." & verb)
  of cfQuotedMethod:
    (if args.len == 0: "" else: args[0] & ".`" & verb & "`(" & rest & ")")
  of cfGenericMethod:
    (if args.len == 0: "" else:
      args[0] & "." & verb & "[" & generic & "](" & rest & ")")

proc renderings(verb: string; args: seq[string]; generics = @["int"];
                forms = AllForms):
    seq[tuple[form: CalleeForm; generic, text: string]] =
  ## `verb(args)` in every form of `forms`, every qualifier on a qualified
  ## form and every generic argument of `generics` on a generic one.
  for form in forms:
    let qs = if form in QualifiedForms: @Qualifiers else: @["system"]
    let gs = if form in GenericForms: generics else: @["int"]
    for q in qs:
      for g in gs:
        let t = render(form, verb, args, q, g)
        if t.len > 0: result.add (form, g, t)

proc wrap(shape, e: string): string = shape.replace("$", e)

proc bases(name: string): seq[string] =
  ## Where a counter lives: a variable, a field, a field of a field, quoted,
  ## through a dereferenced object.
  @[name, "vm." & name, "vm.a." & name, "`" & name & "`", "vm.`" & name & "`",
    "self[].state." & name]

proc oneLevel(name: string): seq[string] =
  ## Every wrapper on every place `name` lives.
  for b in bases(name):
    for w in WrapperShapes: result.add wrap(w, b)

proc startsWithAddr(e: string): bool =
  ## `addr` is a keyword: the parser takes no command argument that starts
  ## with it after `addr` itself (`addr addr(x)`) or on the right side of
  ## `=` (`x = succ addr(y)[]`). Those texts are not Nim, so they are not
  ## generated.
  e.startsWith("addr")

proc twoLevel(name: string): seq[string] =
  ## Every pair of wrappers on `vm.<name>`.
  for outer in WrapperShapes:
    for inner in WrapperShapes:
      let e = wrap(inner, "vm." & name)
      if outer == "(addr $)[]" and e.startsWithAddr: continue
      result.add wrap(outer, e)

proc representative(name: string): seq[string] =
  ## Every place `name` lives, and every wrapper on `vm.<name>`.
  result = bases(name)
  for w in WrapperShapes:
    let e = wrap(w, "vm." & name)
    if e notin result: result.add e

const TwoLevelForms = {cfCall, cfCommand, cfQualifiedCall, cfMethodCall,
                       cfMethodBare}
  ## The callee forms the wrapper products are taken in: one of each kind
  ## of callee (plain, command, qualified, method, method without a call).

proc lambdaBodies(r: StepRule; p: string): seq[string] =
  ## Every way a body can step its parameter `p` in `r`'s direction.
  result = @[p & " " & r.op & " 1", "int(" & p & ") " & r.op & " 1",
             "Gen(int(" & p & ") " & r.op & " 1)", p & ".val " & r.op & " 1"]
  if r.op == "+": result.add "1 + " & p
  for (_, _, t) in renderings(r.stepFn, @[p]): result.add t
  for (_, _, t) in renderings(r.stepFn, @[p, "2"]): result.add t

proc lambdas(r: StepRule; full: bool): seq[string] =
  ## The functions handed to `update` that step their argument: every
  ## lambda syntax around every body when `full`, one of each otherwise,
  ## and the step function itself in every reference form.
  let bodies = if full: lambdaBodies(r, "p") else: @["p " & r.op & " 1"]
  for b in bodies:
    result.add "proc(p: int): int = " & b
    result.add "proc(p: int): int = result = " & b
    result.add "proc(p: int): int = return " & b
    result.add "(p) => " & b
    result.add "p => " & b
    result.add "(p: int) => " & b
  result.add @[r.stepFn, "`" & r.stepFn & "`", "system." & r.stepFn,
               r.stepFn & "[int]"]

proc stepShapes(r: StepRule; w: string; full: bool; forms = AllForms):
    seq[string] =
  ## Every statement that steps the counter `w` in `r`'s direction: the
  ## verb in every callee form, `op=` as an operator and as a routine, an
  ## assignment whose right side steps it (the step function in every
  ## callee form; a tuple assignment), and `update` in every callee form
  ## with every function of `lambdas`. With `full` false the `update`
  ## functions are one per lambda syntax; `forms` limits the callee forms.
  for (_, _, t) in renderings(r.verb, @[w], forms = forms): result.add t
  for (_, _, t) in renderings(r.verb, @[w, "2"], forms = forms): result.add t
  result.add w & " " & r.op & "= 1"
  for (_, _, t) in renderings(r.op & "=", @[w, "1"],
                              forms = {cfQuotedCall, cfQualifiedQuoted,
                                       cfQuotedMethod}):
    result.add t
  result.add w & " = " & w & " " & r.op & " 1"
  result.add w & " = Gen(int(" & w & ") " & r.op & " 1)"
  if r.op == "+": result.add w & " = 1 + " & w
  let rhsForms = if w.startsWithAddr: forms - CommandForms else: forms
  for (_, _, t) in renderings(r.stepFn, @[w], forms = rhsForms):
    result.add w & " = " & t
  # A command of two arguments cannot be the right side of `=` (Nim reads
  # `x = f a, b` as an error), so the two-argument step is not one.
  for (_, _, t) in renderings(r.stepFn, @[w, "2"], forms = forms - CommandForms):
    result.add w & " = " & t
  result.add "(" & w & ", other) = (" & w & " " & r.op & " 1, other)"
  result.add "(other, " & w & ") = (other, " & r.stepFn & "(" & w & "))"
  for f in lambdas(r, full):
    for (_, _, t) in renderings("update", @[w, f], forms = forms): result.add t
  result.add w & ".update do (p: int) -> int: p " & r.op & " 1"
  result.add "update(" & w & ") do (p: int) -> int: p " & r.op & " 1"

proc nonStepShapes(r: StepRule; w: string): seq[string] =
  ## Statements that name the counter `w` and do not step it: another
  ## operation, a read, a step of something else.
  result = @[w & " = " & w & " * 2", w & " = other " & r.op & " 1",
             "let shown = " & w & " " & r.op & " 1", "echo " & w,
             "let next = " & r.stepFn & "(" & w & ")",
             "other = " & r.stepFn & "(" & w & ")"]
  for (_, _, t) in renderings("update", @[w, "proc(p: int): int = p * 2"]):
    result.add t
  for (_, _, t) in renderings("update", @[w, "(p) => other.p " & r.op & " 1"]):
    result.add t
  for (_, _, t) in renderings("update", @[w, "bump"]): result.add t

type
  Tally = object
    cases: int
    failures: seq[string]  ## the first misses
    missed: int            ## all of them
    started: MonoTime
    conf: ConfigRef        ## one front end for all the cases
    cache: IdentCache

proc miss(t: var Tally; what: string) =
  inc t.missed
  if t.failures.len < 40: t.failures.add what

proc parsedFindings(t: var Tally; src: string): (bool, seq[Finding]) =
  inc t.cases
  let p = parseNim(src.splitLines, conf = t.conf, cache = t.cache)
  if p.errors.len > 0:
    t.miss "does not parse (" & p.errors[0] & "): " & src
    return (false, @[])
  (true, scan("x.nim", p).findings)

proc expectFound(t: var Tally; src: string; kind: Kind; symbol: string) =
  let (ok, fs) = parsedFindings(t, src)
  if not ok: return
  for f in fs:
    if f.kind == kind and f.symbol == symbol: return
  t.miss "missed " & $kind & " " & symbol & ": " & src

proc expectNone(t: var Tally; src: string; kinds: set[Kind]) =
  let (ok, fs) = parsedFindings(t, src)
  if not ok: return
  for f in fs:
    if f.kind in kinds:
      t.miss "false " & $f.kind & " " & f.symbol & ": " & src

proc tally(): Tally =
  Tally(started: getMonoTime(), conf: newConfigRef(), cache: newIdentCache())

template report(t: Tally; what: string) =
  ## Inside a test: prints the size and fails with the first misses.
  echo "    ", what, ": ", t.cases, " generated cases in ",
    (getMonoTime() - t.started).inMilliseconds, " ms"
  for f in t.failures: checkpoint f
  check t.missed == 0
  check t.cases > 0

suite "every form of every detector (generated cross-products)":
  let up = upRule()
  let down = downRule()
  # The expected answer of every generated case is written here as data,
  # never computed by a classifier of the detector (`isGenName`,
  # `isJoinName`, `saysPending`, ...): a classifier that lost a word would
  # otherwise change the expectation in step with the finding, and the case
  # would pass. Each list names every word its classifier is documented to
  # take, each word in a name holding no other one.
  const UpNames = [
    "gen", "generation", "epoch", "token",            # the whole words
    "loadGen", "loadGeneration", "loadEpoch", "fileToken"]  # the suffixes
    ## Stale-answer counters: stepping one up is a finding.
  const DownNames = [
    "pendingLoads", "loadingCount", "busyWorkers", "fetchingLeft", "inFlight",
    "requests_in_flight", "waiting", "awaitingCount", "refreshingLeft",
    "remaining", "outstanding"]
    ## Join counters, one per word of a join name (the pending words, then
    ## `remaining` and `outstanding`): counting one down is a finding.
  const NeitherNames = ["items", "count", "idx", "width", "tokens", "loaded",
                        "flightTime"]
    ## Neither: a step of one is no finding (`tokens`, `loaded` and
    ## `flightTime` are near misses of the words above).

  test "every callee form of inc and dec on every wrapper of every counter":
    var t = tally()
    for (r, names, kind) in [(up, @UpNames, kCounter), (down, @DownNames, kJoinCounter)]:
      for name in names:
        for w in oneLevel(name):
          for (_, _, s) in renderings(r.verb, @[w]): t.expectFound(s, kind, name)
          for (_, _, s) in renderings(r.verb, @[w, "2"]): t.expectFound(s, kind, name)
    t.report "verbs x callee forms x wrappers x counters"

  test "every step shape on every wrapper, and two wrappers deep":
    # Pairwise: every shape in every callee form on every place a counter
    # lives and every wrapper of `vm.<name>`; every wrapper on every place,
    # and every pair of wrappers, in the plain, command, qualified and
    # method forms. (Inc and dec above take every form on every wrapper.)
    var t = tally()
    for (r, name, kind) in [(up, "loadGen", kCounter), (down, "pendingLoads", kJoinCounter)]:
      for w in representative(name):
        for s in stepShapes(r, w, full = false): t.expectFound(s, kind, name)
      for w in oneLevel(name) & twoLevel(name):
        for s in stepShapes(r, w, full = false, forms = TwoLevelForms):
          t.expectFound(s, kind, name)
    t.report "step shapes x wrappers"

  test "update with every lambda and body in every callee form":
    var t = tally()
    for (r, name, kind) in [(up, "loadToken", kCounter), (down, "pending", kJoinCounter)]:
      for s in stepShapes(r, "vm." & name, full = true): t.expectFound(s, kind, name)
    t.report "update functions x callee forms"

  test "negative: the same shapes on names that are not counters":
    var t = tally()
    for r in [up, down]:
      for name in NeitherNames:
        for w in representative(name):
          for s in stepShapes(r, w, full = false):
            t.expectNone(s, {kCounter, kJoinCounter})
        for w in oneLevel(name):
          for s in stepShapes(r, w, full = false, forms = TwoLevelForms):
            t.expectNone(s, {kCounter, kJoinCounter})
    t.report "non-counter names"

  test "negative: each direction's shapes on the other direction's counters":
    var t = tally()
    for (r, name, other) in [(up, "pendingLoads", kJoinCounter), (down, "loadGen", kCounter)]:
      for w in representative(name):
        for s in stepShapes(r, w, full = false): t.expectNone(s, {other})
      for w in oneLevel(name):
        for s in stepShapes(r, w, full = false, forms = TwoLevelForms):
          t.expectNone(s, {other})
    t.report "opposite direction"

  test "negative: counters named but not stepped":
    var t = tally()
    for (r, name, kind) in [(up, "loadGen", kCounter), (down, "pendingLoads", kJoinCounter)]:
      for w in oneLevel(name):
        for s in nonStepShapes(r, w): t.expectNone(s, {kind})
    t.report "non-steps"

  test "the documented over-reading of a qualified-or-method callee":
    # `r.f(x)` is a module's routine or method-call syntax; the gate reads
    # both, so a counter given as the amount is read as stepped (loud).
    check counterIncrement("  items.inc(gen)") == "gen"
    check counterIncrement("  seq.inc(count)") == ""
    check joinCountdown("  strutils.dec(idx)") == ""

  # The signals: every callee form of `createSignal`, every initial value
  # and generic argument, bound in every binding form.
  const
    PendingArgs = ["false", "0", "nil"]
    AsyncArgs = ["asIdle", "AsyncState.asLoading", "data.asReady",
                 "data.AsyncState.asError", "AsyncState(0)"]
    Generics = @["bool", "AsyncState", "data.AsyncState"]
  type Binder = tuple[shape: string; alsoBound: seq[string]; inList: bool]
    ## `$N` the name, `$V` the value; `alsoBound` the other names bound to
    ## the same value; `inList` when something follows the value in a list.
  let binders: seq[Binder] = @[
    ("let $N = $V", @[], false), ("var $N = $V", @[], false),
    ("const $N = $V", @[], false), ("let $N*: Signal[bool] = $V", @[], false),
    ("let $N {.used.} = $V", @[], false), ("var other, $N = $V", @["other"], false),
    ("var $N, other = $V", @["other"], false),
    ("let (other, $N) = (createSignal(0), $V)", @[], false),
    ("let ($N, other) = ($V, createSignal(0))", @[], true),
    ("let (x, ($N, y)) = (1, ($V, 2))", @[], true),
    ("let (x, (y, $N)) = (1, (2, $V))", @[], false),
    ("let ($N, other) = $V", @["other"], false),
    ("$N = $V", @[], false), ("vm.$N = $V", @[], false),
    ("vm.$N[k] = $V", @[], false), ("(other, $N) = (1, $V)", @[], false),
    ("Vm($N: $V)", @[], false), ("Vm($N: $V, x: 1)", @[], true),
    ("make($N = $V)", @[], false), ("let t = ($N: $V, x: 1)", @[], true),
    ("type Vm = object\n  $N: Signal[bool] = $V", @[], false),
    ("proc f($N = $V) = discard", @[], false),
    ("let $N = ($V)", @[], false), ("let $N = (discard 0; $V)", @[], false)]

  proc values(verb: string; args: openArray[string]; asyncByGeneric: bool):
      seq[tuple[form: CalleeForm; text: string; async: bool]] =
    for a in args:
      for (form, g, text) in renderings(verb, @[a], generics = Generics):
        let viaGeneric = form in GenericForms and "AsyncState" in g
        result.add (form, text, a in AsyncArgs or (asyncByGeneric and viaGeneric))

  const SignalNames = [
    (name: "loading", pending: true), (name: "isPending", pending: true),
    (name: "isBusy", pending: true), (name: "fetchingRows", pending: true),
    (name: "inFlight", pending: true), (name: "requestInFlight", pending: true),
    (name: "request_in_flight", pending: true),
    (name: "waitingForReply", pending: true),
    (name: "awaitingReply", pending: true), (name: "refreshing", pending: true),
    (name: "shown", pending: false), (name: "loaded", pending: false),
    (name: "fetched", pending: false), (name: "flightTime", pending: false),
    (name: "waited", pending: false), (name: "refreshed", pending: false)]
    ## The names a signal is bound to, each with its own answer: a signal
    ## of a name that says loading, pending, busy, fetching, in flight
    ## (`inFlight` and `in_flight`), waiting (also `awaiting`) or
    ## refreshing is a pending signal whatever its value; the near misses
    ## after them are not.

  test "createSignal in every callee form, bound in every binding form":
    var t = tally()
    for (form, v, async) in values("createSignal", @PendingArgs & @AsyncArgs, true):
      for b in binders:
        if b.inList and form in CommandForms: continue
        for (name, pending) in SignalNames:
          let src = b.shape.replace("$N", name).replace("$V", v)
          if async or pending:
            t.expectFound(src, kPendingSignal, name)
            if async:
              for o in b.alsoBound: t.expectFound(src, kPendingSignal, o)
          else:
            t.expectNone(src, {kPendingSignal})
      if async:
        t.expectFound("register(" & v & ")", kPendingSignal, "createSignal")
      else:
        t.expectNone("register(" & v & ")", {kPendingSignal})
    t.report "createSignal values x binders x names"

  test "negative: another routine in the same forms and bindings":
    var t = tally()
    for (form, v, _) in values("createMemo", @PendingArgs & @AsyncArgs, false):
      for b in binders:
        if b.inList and form in CommandForms: continue
        t.expectNone(b.shape.replace("$N", "loading").replace("$V", v), {kPendingSignal})
    t.report "createMemo"

  test "phase enums in every declaration form and member form":
    var t = tally()
    let decls = ["type $T = enum", "type $T* = enum", "type $T {.pure.} = enum",
                 "type $T* {.pure.} = enum"]
    let members = ["$M", "$M = 3", "$M = \"x\"", "`$M`"]
    # Each name and each member carries its own answer, written as data: a
    # phase enum is a type named `*Phase`, `*State`, `*Status` or `*Stage`
    # with a member saying loading, pending, busy, fetching, in flight,
    # waiting or refreshing.
    const TypeNames = [
      (name: "LoadPhase", phase: true), (name: "ReplyState", phase: true),
      (name: "FetchStatus", phase: true), (name: "SyncStage", phase: true),
      (name: "LoadMode", phase: false), (name: "Color", phase: false),
      (name: "PhaseKind", phase: false), (name: "StateMachine", phase: false)]
    const Members = [
      (name: "lpLoading", pending: true), (name: "rsPending", pending: true),
      (name: "fsFetching", pending: true), (name: "ssBusy", pending: true),
      (name: "xInFlight", pending: true), (name: "x_in_flight", pending: true),
      (name: "xWaiting", pending: true), (name: "xAwaitingReply", pending: true),
      (name: "xRefreshing", pending: true), (name: "lpReady", pending: false),
      (name: "lpDone", pending: false), (name: "lpLoaded", pending: false),
      (name: "xFlight", pending: false), (name: "xWaited", pending: false)]
    for (tname, phaseName) in TypeNames:
      for (mname, pendingMember) in Members:
        let isPhase = phaseName and pendingMember
        for d in decls:
          for m in members:
            let head = d.replace("$T", tname)
            let mem = m.replace("$M", mname)
            for src in [head & " idle, " & mem, head & "\n  idle\n  " & mem,
                        "type\n  Other = object\n  " & head[5 .. ^1] & "\n    idle\n    " & mem]:
              if isPhase: t.expectFound(src, kPhaseEnum, tname)
              else: t.expectNone(src, {kPhaseEnum})
    t.report "enum names x members x declarations x layouts"

  test "retired names in every callee form, spelling and import form":
    var t = tally()
    for r in RetiredIdents:
      var spellings = @[r]
      spellings.add r[0] & r[1 .. ^1].toLowerAscii
      spellings.add r[0 .. 5] & "_" & r[6 .. ^1]
      for sp in spellings:
        for (_, _, s) in renderings(sp, @["x"]):
          inc t.cases
          if r notin retiredInCode(@[s]): t.miss "missed " & r & ": " & s
    for m in RetiredModules:
      let cut = m.rfind('/')
      for src in ["import " & m, "import " & m & " as r", "from " & m & " import x",
                  "include " & m, "import pkg/" & m, "import std/os, " & m,
                  "import " & m[0 ..< cut] & "/[signals, " & m[cut + 1 .. ^1] & "]",
                  "import " & m & " except x", "import \"" & m & "\""]:
        inc t.cases
        if m notin retiredInCode(@[src]): t.miss "missed " & m & ": " & src
    # Negative: the current names in the same forms.
    for name in ["createAsync", "createAsyncStream", "CreateResource"]:
      for (_, _, s) in renderings(name, @["x"]):
        inc t.cases
        if retiredInCode(@[s]).len > 0: t.miss "false retired: " & s
    t.report "retired names x callee forms"

suite "a source code filter is refused":
  test "a filter on the first line, after a byte order mark or a shebang":
    for src in [@["#? replace(sub = \"bump\", by = \"inc\")", "proc reload(vm: Vm) = bump vm.loadGen"],
                @["#? stdtmpl", "#proc page(): string ="],
                @["\xEF\xBB\xBF#? strip", "inc gen"],
                @["#!/usr/bin/env nim", "#? replace(sub = \"x\", by = \"y\")", "inc gen"],
                @["#! /usr/bin/nim", "#?stdtmpl | replace(sub = \"a\", by = \"b\")"]]:
      let p = parseNim(src, snippet = false)
      checkpoint src.join("\\n")
      check p.errors.len > 0
      check "source code filter" in p.errors[0]
  test "not a filter: what the compiler does not read as one":
    for src in [@["# ? a comment", "inc gen"], @["## #? in a doc comment", "inc gen"],
                @["#!not-a-shebang", "#? replace(sub = \"x\", by = \"y\")", "inc gen"],
                @["inc gen", "#? replace(sub = \"x\", by = \"y\")"],
                @["  #? indented", "inc gen"]]:
      let p = parseNim(src, snippet = false)
      checkpoint src.join("\\n")
      check p.errors.len == 0
