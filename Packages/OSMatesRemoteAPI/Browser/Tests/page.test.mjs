import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";
import test from "node:test";
import { ACTIONS } from "../app/actions.js";
import { canAllow, means } from "../app/questions.js";
import { call } from "../app/api.js";

const read = (name) => readFileSync(new URL(`../${name}`, import.meta.url), "utf8");

test("the program that serves the page has every file of it", () => {
  const swift = read("BrowserPage.swift");
  for (const name of readdirSync(new URL("../app", import.meta.url))) {
    assert.ok(swift.includes(`PackageResources.${name.replaceAll(/[.-]/g, "_")}`), name);
    if (name.endsWith(".js")) assert.ok(swift.includes(`("${name.slice(0, -3)}",`), name);
  }
});

// A POST without the key the document wants is refused, and one with a key it doesn't know leaves a row for nothing.
test("each action is an operation of the document, with a key when it wants one", () => {
  const document = readFileSync(new URL("../../openapi.yaml", import.meta.url), "utf8");
  for (const [kind, { path, isSafe = false }] of Object.entries(ACTIONS)) {
    const [, operations] = document.split(`\n  /v1/machines/{machineId}/${path}:\n`);
    assert.ok(operations, kind);
    const post = operations.split(/\n {2}\S/)[0].split("\n    post:\n").at(-1);
    assert.equal(post.includes("IdempotencyKey"), !isSafe, kind);
  }
});

test("an Allow is offered only for what the page can show", () => {
  assert.equal(canAllow({ kind: "copyFile" }), true);
  assert.equal(canAllow({ kind: "useCamera" }), false);
  assert.equal(canAllow({ kind: "useMachine", critical: ["useMachine.camera"] }), false);
});

test("the short Allow is exactly the one the Mac named", () => {
  const quick = { isAllowed: true, scopes: ["observe", "input"], duration: "session" };
  assert.equal(means(quick, { isAllowed: true, scopes: ["input", "observe"], duration: "session" }), true);
  assert.equal(means(quick, { ...quick, duration: "24h" }), false);
  assert.equal(means(quick, { ...quick, scopes: ["observe"] }), false);
  assert.equal(means(undefined, quick), false);
});

test("a request that needs the passkey goes again byte for byte", async (t) => {
  const asked = [];
  const json = (status, body) => new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/problem+json" } });
  t.mock.method(globalThis, "fetch", async (path, init) => {
    asked.push({ path, ...init });
    if (path === "/v1/confirmations") return new Response(null, { status: 204 });
    return asked.length === 1 ? json(401, { code: "confirmationRequired", title: "Confirm", confirmation: { ticket: "t", publicKey: { challenge: "t" } } })
      : json(200, { id: "job" });
  });
  const credential = { id: "c" };
  globalThis.PublicKeyCredential = class { static parseRequestOptionsFromJSON(options) { return options; } toJSON() { return credential; } };
  Object.defineProperty(globalThis, "navigator", { configurable: true, value: {
    credentials: { get: async ({ publicKey }) => Object.assign(new PublicKeyCredential(), { publicKey }) },
  } });
  assert.deepEqual(await call("POST", "/v1/machines/m/force-stop", { once: true }), { id: "job" });
  const [first, confirmation, again] = asked;
  assert.deepEqual(again, first);
  assert.match(first.headers["Idempotency-Key"], /^"[0-9a-f-]{36}"$/);
  assert.deepEqual(JSON.parse(confirmation.body), { ticket: "t", credential });
});
