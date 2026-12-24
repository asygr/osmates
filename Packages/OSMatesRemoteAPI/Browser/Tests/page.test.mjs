import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";
import test from "node:test";
import { ACTIONS } from "../app/actions.js";
import { canAllow, wordsOf } from "../app/questions.js";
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
  const asked = { kind: "folder", folder: { path: "/Users/alex/Projects", access: "from" }, durations: ["always", "once"] };
  assert.equal(canAllow(asked), true);
  assert.equal(canAllow({ kind: "newMachines", durations: ["session"] }), true);
  assert.equal(canAllow({ ...asked, kind: "useCamera" }), false);
  assert.equal(canAllow({ ...asked, folder: undefined }), false);
  assert.equal(canAllow({ ...asked, folder: { ...asked.folder, access: "through" } }), false);
  assert.equal(canAllow({ ...asked, durations: ["week"] }), false);
  assert.equal(canAllow({ ...asked, critical: ["folder.camera"] }), false);
});

test("a question reads as on the Mac, and one of a later Mac in its words", () => {
  const agent = { name: "Codex", identity: "signed", signer: "OpenAI" };
  const folder = { path: "/Users/alex/Projects", access: "from" };
  assert.deepEqual(wordsOf({ kind: "folder", agent, folder, durations: ["always", "once"] }),
    ["Let “Codex” by OpenAI copy files from “Projects”?", "/Users/alex/Projects, for every machine it uses."]);
  assert.equal(wordsOf({ kind: "folder", agent, folder, durations: ["once"] })[1], "/Users/alex/Projects");
  assert.deepEqual(wordsOf({ kind: "deleteMachine", agent, machineName: "Debian", deleteMachine: { snapshotCount: 3 }, durations: ["once"] }),
    ["Delete “Debian”?", "“Codex” by OpenAI asks. Its disk and every snapshot (3) are deleted too, and this can’t be undone."]);
  const forwards = [{ transport: "tcp", macPort: 8080, guestAddress: "localhost", guestPort: 80 }, { transport: "udp", macPort: 9000, guestAddress: "::1", guestPort: 9000 }];
  assert.deepEqual(wordsOf({ kind: "forward", agent, machineName: "Debian", forward: { forwards }, durations: ["once"] }),
    ["Let “Codex” by OpenAI forward 2 ports of your Mac to “Debian”?", "Programs on your Mac will reach the machine there: 8080 → 80 and 9000 (udp) → [::1]:9000."]);
  assert.deepEqual(wordsOf({ kind: "useCamera", agent, title: "Let “Codex” use the camera?", summary: "All of it.", durations: ["once"] }),
    ["Let “Codex” use the camera?", "All of it."]);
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
