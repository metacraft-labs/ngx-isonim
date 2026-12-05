// stream_loading.cjs
//
// The browser half of tests/e2e/test_stream_loading_browser.nim: Chromium,
// driven through Playwright's library, loads the `stream_loading` page
// (tests/e2e/apps/stream_loading_app.nim) from real nginx with the real
// module and hydrates it with tests/e2e/browser/stream_loading_client.nim.
//
//   node stream_loading.cjs <base-url> <playwright-core directory> [names]
//
// `names`, comma-separated, runs only those scenarios (a mutant's run).
//
// The page's async value answers on the server once it reads one byte from
// a socket this script holds (`port=`), so the script decides when the
// content is streamed: after the shell, and before or after the client
// hydrates.  Scenarios:
//
// * `after_the_swap`: the client runs after the content was swapped in.
//   The content element the swap inserted is the one the hydrated page
//   shows, with the server's answer; no miss, no hydration mismatch, no
//   call to the client's service and no request for the answer.
// * `before_the_chunk`: the client hydrates while the fallback shows; then
//   the answer is released.  The client's nodes are kept (the boundary's
//   host and the page section are the same nodes), the answer shows once,
//   the fallback and the chunk's template are gone; no miss, no mismatch,
//   no call.
// * `before_the_chunk_top`: the same with the boundary straight in the
//   hydrated root (`layout=top`), where hydration leaves the server's
//   placeholder in place: the swap must still leave the client's nodes
//   alone (the answer shows once).
// * `control_no_answers` (`record=off`: the server sends no answers) and
//   `control_no_replay` (`replay=off`: the client does not replay): the
//   client calls its service.  They show that the call and miss counters
//   above can see a call: without them, "0 calls" could mean the counters
//   are blind.
//
// In every scenario the page runs under its nonce-based CSP: a violation,
// a page error or a failed script load fails it.
//
// Prints one line per scenario, `SCENARIO <json>` with `name`, `ok`,
// `failures` and what was observed, and exits 1 if any failed.
//
// No mocks: the page, the module, nginx and the browser are real; the only
// stand-in is the socket that releases the server's answer, which is what
// makes the order of shell, hydration and content deterministic instead of
// timed.

"use strict";

const net = require("net");
const path = require("path");

const [base, playwrightCore, only] = process.argv.slice(2);
if (!base || !playwrightCore) {
  console.error("usage: node stream_loading.cjs <base-url> <playwright-core>");
  process.exit(2);
}
const { chromium } = require(path.resolve(playwrightCore));

const ANSWER = "Hello from the server: greeting";
const TIMEOUT = 15000;

// A socket server the page's service connects to; `release()` sends the
// byte it waits for.  With `immediate`, the byte goes out on connect.
function gate(immediate) {
  return new Promise((resolve, reject) => {
    const sockets = [];
    let released = immediate;
    let connected;
    const connectedP = new Promise((r) => (connected = r));
    const server = net.createServer((s) => {
      sockets.push(s);
      if (released) s.end("x");
      connected();
    });
    server.on("error", reject);
    server.listen(0, "127.0.0.1", () => {
      resolve({
        port: server.address().port,
        connected: connectedP,
        release() {
          released = true;
          for (const s of sockets) s.end("x");
        },
        close() {
          for (const s of sockets) s.destroy();
          server.close();
        },
      });
    });
  });
}

// `p`, or a rejection naming `what` after TIMEOUT: no step waits forever.
function withTimeout(p, what) {
  let timer;
  const t = new Promise((_, reject) => {
    timer = setTimeout(() => reject(new Error("timed out: " + what)), TIMEOUT);
  });
  return Promise.race([p, t]).finally(() => clearTimeout(timer));
}

// Records, before any page script runs: CSP violations, and the first
// `#greeting` element inserted into the document (by the server's swap,
// when the client has not run yet).
const INIT = `
  window.__cspViolations = [];
  document.addEventListener("securitypolicyviolation", (e) => {
    window.__cspViolations.push(e.violatedDirective + " " + e.blockedURI);
  });
  new MutationObserver((records) => {
    for (const r of records) for (const n of r.addedNodes) {
      if (window.__firstGreeting) return;
      if (n.nodeType !== 1) continue;
      const g = n.id === "greeting" ? n : n.querySelector && n.querySelector("#greeting");
      if (g) window.__firstGreeting = g;
    }
  }).observe(document, { childList: true, subtree: true });
`;

async function openPage(browser) {
  const context = await browser.newContext();
  await context.addInitScript(INIT);
  const page = await context.newPage();
  const seen = { answerRequests: 0, pageErrors: [], failedRequests: [] };
  page.on("request", (r) => {
    if (r.url().includes("/stream-loading-answer")) seen.answerRequests++;
  });
  page.on("pageerror", (e) => seen.pageErrors.push(String(e)));
  page.on("requestfailed", (r) => seen.failedRequests.push(r.url()));
  return { context, page, seen };
}

async function state(page) {
  return page.evaluate(() => {
    const st = window.__ngxStreamLoading ? window.__ngxStreamLoading() : null;
    const greetings = document.querySelectorAll("#greeting");
    return {
      hydrated: !!(st && st.hydrated),
      misses: st ? st.misses : -1,
      mismatches: st ? st.mismatches : -1,
      replayed: st ? st.replayed : null,
      clientCalls: window.__ngxClientCalls || 0,
      greetings: greetings.length,
      greetingText: greetings.length ? greetings[0].textContent : null,
      fallbacks: document.querySelectorAll("#root .loading").length,
      templates: document.querySelectorAll("template").length,
      // The content chunk's template (`S:1`); the placeholder's (`pl-S:1`)
      // stays where hydration does not adopt it (a boundary straight in
      // the root).
      chunkTemplate: !!document.getElementById("S:1"),
      hyDone: !!(window._$HY && window._$HY.done),
      csp: window.__cspViolations.slice(),
    };
  });
}

function common(st, seen, check) {
  check(st.hydrated, "the client hydrated");
  check(st.csp.length === 0, "no CSP violation: " + JSON.stringify(st.csp));
  check(seen.pageErrors.length === 0, "no page error: " + JSON.stringify(seen.pageErrors));
  check(seen.failedRequests.length === 0,
        "no failed request: " + JSON.stringify(seen.failedRequests));
}

async function afterTheSwap(browser, query, expectHandoff) {
  const g = await gate(true);
  const { context, page, seen } = await openPage(browser);
  const failures = [];
  const check = (ok, what) => { if (!ok) failures.push(what); };
  let st = null;
  try {
    await page.goto(`${base}/stream-loading/?client=late&port=${g.port}${query}`,
                    { waitUntil: "load", timeout: TIMEOUT });
    await page.waitForFunction(() => window.__ngxStreamLoading, null, { timeout: TIMEOUT });
    // A client call, and the request it makes, settle on a later turn: give
    // them the same time in both cases, so "no call" below is observed over
    // the window in which the controls do see one.
    await page.waitForTimeout(500);
    st = await state(page);
    st.adopted = await page.evaluate(() =>
      !!window.__firstGreeting && window.__firstGreeting.isConnected &&
      window.__firstGreeting === document.getElementById("greeting"));
    st.answerRequests = seen.answerRequests;
    common(st, seen, check);
    if (expectHandoff) {
      check(st.replayed, "the client replayed");
      check(st.adopted, "the element the swap inserted is the hydrated page's");
      check(st.greetings === 1 && st.greetingText === ANSWER,
            "the server's answer shows once: " + st.greetings + " " + st.greetingText);
      check(st.fallbacks === 0, "no fallback left");
      check(!st.chunkTemplate, "the chunk's template was removed");
      check(st.misses === 0, "no miss: " + st.misses);
      check(st.mismatches === 0, "no hydration mismatch: " + st.mismatches);
      check(st.clientCalls === 0, "no call to the client's service: " + st.clientCalls);
      check(st.answerRequests === 0, "no request for the answer: " + st.answerRequests);
    } else {
      // The control: the client has to ask, and both counters see it.
      check(st.clientCalls >= 1, "the client called its service: " + st.clientCalls);
      check(st.answerRequests >= 1, "the answer was requested: " + st.answerRequests);
    }
  } catch (e) {
    failures.push("error: " + e);
  } finally {
    await context.close();
    g.close();
  }
  return { failures, observed: st };
}

async function beforeTheChunk(browser, top) {
  const g = await gate(false);
  const { context, page, seen } = await openPage(browser);
  const failures = [];
  const check = (ok, what) => { if (!ok) failures.push(what); };
  let st = null;
  try {
    const layout = top ? "&layout=top" : "";
    const loaded = page.goto(`${base}/stream-loading/?client=early&port=${g.port}${layout}`,
                             { waitUntil: "load", timeout: TIMEOUT });
    loaded.catch(() => {});  // awaited below; a failure before that is reported there
    // The client hydrates while the server's service still waits for us.
    await withTimeout(g.connected, "the server's service connecting to the gate");
    await page.waitForFunction(() => window.__ngxStreamLoading, null, { timeout: TIMEOUT });
    const before = await state(page);
    check(before.hyDone, "hydration finished before the content");
    check(before.greetings === 0 && before.fallbacks === 1,
          "the fallback shows before the content: " + JSON.stringify(before));
    check(before.misses === 0, "no miss while waiting: " + before.misses);
    await page.evaluate(() => {
      window.__hostBefore = document.getElementById("host");
      window.__pageBefore = document.getElementById("page");
    });
    g.release();
    await loaded;
    await page.waitForFunction(() => document.getElementById("greeting"), null,
                               { timeout: TIMEOUT });
    st = await state(page);
    st.before = before;
    st.kept = top || await page.evaluate(() =>
      window.__hostBefore === document.getElementById("host") &&
      window.__pageBefore === document.getElementById("page") &&
      window.__hostBefore.isConnected);
    st.answerRequests = seen.answerRequests;
    common(st, seen, check);
    check(st.replayed, "the client replayed");
    check(st.kept, "the client's nodes are kept");
    check(st.greetings === 1 && st.greetingText === ANSWER,
          "the server's answer shows once: " + st.greetings + " " + st.greetingText);
    check(st.fallbacks === 0, "no fallback left");
    check(!st.chunkTemplate, "the chunk's template was removed");
    check(st.misses === 0, "no miss: " + st.misses);
    check(st.mismatches === 0, "no hydration mismatch: " + st.mismatches);
    check(st.clientCalls === 0, "no call to the client's service: " + st.clientCalls);
    check(st.answerRequests === 0, "no request for the answer: " + st.answerRequests);
  } catch (e) {
    failures.push("error: " + e);
  } finally {
    await context.close();
    g.close();
  }
  return { failures, observed: st };
}

(async () => {
  // The full Chromium build in its headless mode (`channel: "chromium"`):
  // the build nixpkgs packages for this Playwright version, which has no
  // separate headless shell.
  const browser = await chromium.launch({ headless: true, channel: "chromium" });
  const scenarios = [
    ["after_the_swap", () => afterTheSwap(browser, "", true)],
    ["before_the_chunk", () => beforeTheChunk(browser, false)],
    ["before_the_chunk_top", () => beforeTheChunk(browser, true)],
    ["control_no_answers", () => afterTheSwap(browser, "&record=off", false)],
    ["control_no_replay", () => afterTheSwap(browser, "&replay=off", false)],
  ];
  let failed = 0;
  const wanted = only ? only.split(",") : null;
  for (const [name, run] of scenarios) {
    if (wanted && !wanted.includes(name)) continue;
    const { failures, observed } = await run();
    if (failures.length) failed++;
    console.log("SCENARIO " + JSON.stringify({ name, ok: failures.length === 0, failures, observed }));
  }
  await browser.close();
  process.exit(failed ? 1 : 0);
})().catch((e) => {
  console.error(e);
  process.exit(2);
});
