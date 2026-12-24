// scripts/test/test-browser-page.sh runs it.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import * as wire from "../app/screen-wire.js";

const rows = readFileSync(new URL("../../Vectors/screen.txt", import.meta.url), "utf8").split("\n")
  .filter((line) => line && !line.startsWith("#")).map((line) => line.split(" "));
const of = (kind) => rows.filter(([one]) => one === kind).map(([, ...values]) => values);
const numbers = (kind) => Object.fromEntries(of(kind).map(([name, number]) => [name, Number(number)]));
const bytes = (hex) => Uint8Array.from(hex === "-" ? [] : Buffer.from(hex, "hex"));
const plain = (value) => JSON.parse(JSON.stringify(value, (_, one) => (one instanceof Uint8Array ? [...one] : one)));

const host = {
  displays: { type: "displays", displays: [
    { id: 0, isPrimary: true, width: 1920, height: 1200, x: 0, y: 0 },
    { id: 1, isPrimary: false, width: 2560, height: 1600, x: -2560, y: 40 },
  ] },
  configuration: {
    type: "configuration", display: 0, configuration: 3, width: 1920, height: 1200, codec: "avc1.640033",
    record: [1, 0x64, 0, 0x33],
  },
  frame: {
    type: "frame", display: 0, configuration: 3, isKey: true, sequence: 7, microseconds: 5_000_000_000,
    data: [0, 0, 0, 1, 0x65],
  },
  pointerImage: { type: "pointerImage", slot: 2, hotX: 4, hotY: 5, png: [0x89, 0x50] },
  pointer: { type: "pointer", display: 0, slot: 2, x: 32768, y: 1 },
  sound: { type: "sound", microseconds: 20_000, packet: [0xfc, 1, 2] },
  inputDone: { type: "inputDone", through: 41 },
  clipboardChanged: { type: "clipboardChanged", serial: 9, bytes: 12 },
  clipboard: { type: "clipboard", serial: 9, text: "xin chào 👋" },
  status: { type: "status", picture: wire.NO_PICTURE.locked, takesInput: true },
  mark: { type: "mark", number: 3 },
  noDisplays: { type: "displays", displays: [] },
  clipboardWithByteOrderMark: { type: "clipboard", serial: 1, text: "\ufeffa" },
  statusOfLaterVersion: { type: "status", picture: 200, takesInput: false },
};

const { h264, hevc } = wire.CODECS;
const { left, back } = wire.BUTTONS;
const viewer = {
  view: wire.view({
    codecs: h264 | hevc, frameRate: 60, wantsSound: true, displays: [{ id: 0, width: 2622, height: 1206 }],
  }),
  frameDone: wire.frameDone(0, 7, true, 4200),
  keyFrame: wire.keyFrame(1),
  key: wire.input(100, { type: "key", usage: 0xe3, isDown: true }),
  pointer: wire.input(101, { type: "pointer", display: 1, buttons: left | back, x: 1, y: 65535 }),
  pointerRelative: wire.input(102, { type: "pointerRelative", buttons: 0, dx: -3, dy: 500 }),
  scroll: wire.input(103, { type: "scroll", dx: 0, dy: -120 }),
  text: wire.input(104, { type: "text", text: "Tiếng Việt 日本語" }),
  setClipboard: wire.setClipboard("a\nb"),
  getClipboard: wire.getClipboard(9),
  markSeen: wire.markSeen(3, 1234),
  viewPaused: wire.view({ codecs: h264, frameRate: 60, wantsSound: false, displays: [] }),
  viewOfTwo: wire.view({
    codecs: h264, frameRate: 30, wantsSound: false,
    displays: [{ id: 0, width: 1280, height: 800 }, { id: 4, width: 65535, height: 1 }],
  }),
  keyUp: wire.input(110, { type: "key", usage: 0x28, isDown: false }),
  clipboardEmptied: wire.setClipboard(""),
};

test("reads what the host sends", () => {
  const read = Object.fromEntries(of("host").map(([name, hex]) => [name, plain(wire.readHost(bytes(hex).buffer))]));
  assert.deepEqual(read, host);
});

test("passes over what a later version adds", () => {
  for (const [name, hex] of of("host-later")) {
    assert.deepEqual(plain(wire.readHost(bytes(hex).buffer)), host[name], name);
  }
  for (const [name, hex] of of("host-unknown")) assert.equal(wire.readHost(bytes(hex).buffer), null, name);
});

test("refuses what breaks the format or a limit", () => {
  assert.ok(of("host-bad").length > 0);
  for (const [name, hex] of of("host-bad")) assert.throws(() => wire.readHost(bytes(hex).buffer), undefined, name);
  const frame = (size) => {
    const made = new Uint8Array(size);
    made[0] = 3;
    return made.buffer;
  };
  assert.equal(wire.readHost(frame(wire.LIMITS.largestToViewer)).type, "frame");
  assert.throws(() => wire.readHost(frame(wire.LIMITS.largestToViewer + 1)), RangeError);
});

test("writes what the host reads", () => {
  const hex = Object.fromEntries(Object.entries(viewer).map(([name, one]) => [name, Buffer.from(one).toString("hex")]));
  assert.deepEqual(hex, Object.fromEntries(of("viewer")));
});

test("writes nothing the host refuses", () => {
  const shown = { id: 1, width: 1, height: 1 };
  const view = (change) => () =>
    wire.view({ codecs: h264, frameRate: 60, wantsSound: false, displays: [shown], ...change });
  const text = (text) => () => wire.input(0, { type: "text", text });
  const displays = Array.from({ length: 17 }, (_, id) => ({ ...shown, id }));
  for (const write of [
    view({ frameRate: 0 }), view({ displays: [shown, shown] }), view({ displays: [{ ...shown, width: 0 }] }),
    view({ displays: [{ ...shown, height: 65536 }] }), view({ displays }), text(""), text("a\u001b[A"),
    text("a".repeat(wire.LIMITS.text + 1)), () => wire.setClipboard("a".repeat(wire.LIMITS.clipboard + 1)),
  ]) assert.throws(write, RangeError);
  assert.equal(text("a".repeat(wire.LIMITS.text))().length, 5 + wire.LIMITS.text);
});

test("has the numbers of the vectors", () => {
  assert.deepEqual(wire.LIMITS, numbers("limit"));
  assert.deepEqual(wire.CLOSE, numbers("close"));
  assert.deepEqual(wire.NO_PICTURE, numbers("no-picture"));
  for (const [pixel, side, place] of of("place").map((row) => row.map(Number))) {
    assert.equal(wire.placeOfPixel(pixel, side), place);
    assert.equal(wire.pixelAtPlace(place, side), pixel);
  }
  assert.equal(wire.placeOfPixel(-1, 10), 0);
  assert.equal(wire.pixelAtPlace(wire.placeOfPixel(99, 10), 10), 9);
});
