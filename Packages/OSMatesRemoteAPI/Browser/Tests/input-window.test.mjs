import assert from "node:assert/strict";
import test from "node:test";
import { InputWindow, typing } from "../app/input-window.js";

const key = (usage, isDown = true) => ({ type: "key", usage, isDown });
const pointer = (x, buttons = 0) => ({ type: "pointer", display: 0, buttons, x, y: 1 });
const kinds = (messages) => messages.map((bytes) => bytes[0]);
const timeOf = (bytes) => new DataView(bytes.buffer).getUint32(1);

function full() {
  const window = new InputWindow();
  for (let index = 0; index < 64; index += 1) assert.equal(window.add({ type: "text", text: "a" }, index).length, 1);
  return window;
}

test("at most 64 are on the way, and the rest keep their order and their time", () => {
  const window = full();
  assert.deepEqual(window.add(key(4), 100), []);
  assert.deepEqual(window.add(key(4, false), 101), []);
  assert.equal(window.unanswered, 66);
  const sent = window.done(2);
  assert.deepEqual(sent.map(timeOf), [100, 101]);
});

test("8 KiB are on the way at most", () => {
  const window = new InputWindow();
  const text = { type: "text", text: "a".repeat(1000) };
  for (let index = 0; index < 8; index += 1) assert.equal(window.add(text, 0).length, 1);
  assert.equal(window.add(text, 0).length, 0);
  assert.equal(window.done(1).length, 1);
});

test("more done than sent is the Mac's fault", () => assert.equal(new InputWindow().done(1), null));

test("waiting moves become one, and one that changes a button stays", () => {
  const window = full();
  window.add(pointer(1), 200);
  window.add(pointer(2), 201);
  window.add(pointer(3, 1), 202);
  window.add(pointer(4, 1), 203);
  window.add(pointer(5, 1), 204);
  const sent = window.done(64);
  assert.deepEqual(sent.map(timeOf), [201, 202, 204]);
});

test("a sum of steps is as old as its older half", () => {
  const window = full();
  window.add({ type: "pointerRelative", buttons: 0, dx: 3, dy: 1 }, 200);
  window.add({ type: "pointerRelative", buttons: 0, dx: 4, dy: 1 }, 201);
  const [sum] = window.done(64);
  assert.equal(timeOf(sum), 200);
  assert.equal(new DataView(sum.buffer).getInt16(6), 7);
});

test("what the machine has down is let go of, whatever was dropped", () => {
  const window = new InputWindow();
  window.add(key(0xe1), 0);
  window.add(key(4), 0);
  window.add(pointer(1, 1), 0);
  assert.deepEqual(kinds(window.letGo(5)), [0x44, 0x44, 0x45]);
  assert.deepEqual(window.letGo(6), []);
  window.add(key(4), 7);
  window.forgetHeld();
  assert.deepEqual(window.letGo(8), []);
});

test("a dropped press isn't what the next move compares with", () => {
  const window = full();
  window.add(pointer(1, 1), 1);
  assert.equal(window.drop(), 1);
  window.add(pointer(2), 2);
  window.add(pointer(3), 3);
  assert.equal(window.done(64).length, 1);
});

test("typed text is cut between characters, and Return and Tab are keys", () => {
  assert.deepEqual(typing("a\tb\r\n"), [
    { type: "text", text: "a" }, key(0x2b), key(0x2b, false), { type: "text", text: "b" }, key(0x28), key(0x28, false),
  ]);
  const parts = typing("👨‍👩‍👧".repeat(100));
  assert.ok(parts.length > 1);
  assert.ok(parts.every(({ text }) => new TextEncoder().encode(text).length <= 1024 && text.length % 8 === 0));
  assert.deepEqual(typing("\u001b"), []);
});
