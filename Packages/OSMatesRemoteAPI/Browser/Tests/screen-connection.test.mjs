import assert from "node:assert/strict";
import test from "node:test";
import { ScreenConnection } from "../app/screen-connection.js";
import { CLOSE, CODECS } from "../app/screen-wire.js";

const bytes = (...values) => Uint8Array.from(values).buffer;
const mark = (number) => bytes(0x0b, 0, 0, 0, number);
const status = (takesInput, picture = 0) => bytes(0x0a, picture, takesInput ? 1 : 0);
const done = (through) => bytes(0x07, 0, 0, 0, through);
const shown = { codecs: CODECS.h264, frameRate: 60, wantsSound: false, displays: [{ id: 0, width: 10, height: 10 }] };
const press = (isDown = true) => ({ type: "key", usage: 4, isDown });

function open(t) {
  const socket = { readyState: 1, sent: [], send(one) { this.sent.push(one); }, close(code) { this.closed = code; } };
  const heard = [];
  const clock = { now: 1000 };
  const connection = new ScreenConnection(socket, {
    message: ({ type }) => heard.push(type), stalled: (lost) => heard.push(["stalled", lost]),
    resumed: () => heard.push("resumed"), ended: (code, lost) => heard.push(["ended", code, lost]),
  }, () => clock.now);
  t.after(() => connection.close());
  const read = (...messages) => { for (const data of messages) socket.onmessage({ data }); };
  const sent = () => socket.sent.splice(0).map((one) => one[0]);
  return { socket, heard, clock, connection, read, sent };
}

function ready(t) {
  const all = open(t);
  all.connection.view(shown);
  all.read(mark(1), status(true));
  all.sent();
  return all;
}

test("no input before a mark, the Mac's word and a view", (t) => {
  const { connection, read, sent, clock } = open(t);
  assert.equal(connection.input(press(), clock.now), false);
  read(mark(1));
  assert.deepEqual(sent(), [0x4b]);
  assert.equal(connection.input(press(), clock.now), false);
  read(status(true));
  assert.equal(connection.input(press(), clock.now), false);
  connection.view(shown);
  assert.equal(connection.input(press(), clock.now), true);
  assert.deepEqual(sent(), [0x41, 0x44]);
  connection.view({ ...shown, displays: [] });
  assert.equal(connection.input(press(false), clock.now), false);
});

test("an input has the time of its event", (t) => {
  const { connection, socket, clock } = ready(t);
  clock.now = 1500;
  connection.input(press(), 1400);
  assert.equal(new DataView(socket.sent[0].buffer).getUint32(1), 400);
});

test("giving control back sends nothing more, and keeping it lets go of what is down", (t) => {
  const { connection, clock, sent } = ready(t);
  connection.input(press(), clock.now);
  connection.stopInput();
  assert.equal(connection.input(press(false), clock.now), false);
  assert.deepEqual(sent(), [0x44]);
  connection.resumeInput();
  assert.deepEqual(sent(), [0x44]);
});

test("the Mac that takes no input has let go of everything", (t) => {
  const { connection, clock, read, sent } = ready(t);
  connection.input(press(), clock.now);
  sent();
  read(status(false), status(true));
  connection.stopInput();
  connection.resumeInput();
  assert.deepEqual(sent(), []);
});

test("an input without an answer for 3 s is a stall, which any message ends", (t) => {
  const { connection, clock, read, sent, heard } = ready(t);
  connection.input(press(), clock.now);
  clock.now += 2900;
  connection.check();
  assert.deepEqual(heard, ["mark", "status"]);
  clock.now += 200;
  connection.check();
  assert.deepEqual(heard.at(-1), ["stalled", 0]);
  assert.equal(connection.input(press(false), clock.now), false);
  sent();
  read(done(1));
  assert.deepEqual(heard.slice(-2), ["resumed", "inputDone"]);
  assert.deepEqual(sent(), [0x44], "the key that was down");
});

test("a still picture is no stall until a mark is late", (t) => {
  const { connection, clock, heard } = ready(t);
  clock.now += 12_900;
  connection.check();
  assert.equal(heard.length, 2);
  clock.now += 200;
  connection.check();
  assert.deepEqual(heard.at(-1), ["stalled", 0]);
});

test("30 s of silence, a broken message and more done than sent end it", (t) => {
  const silent = ready(t);
  silent.clock.now += 30_001;
  silent.connection.check();
  assert.deepEqual(silent.heard.at(-1), ["ended", CLOSE.silent, 0]);
  assert.equal(silent.socket.closed, CLOSE.silent);
  for (const data of [bytes(0x0b, 0), done(1), "text"]) {
    const { read, heard, socket } = ready(t);
    read(data);
    assert.deepEqual(heard.at(-1), ["ended", CLOSE.malformed, 0]);
    assert.equal(socket.closed, CLOSE.malformed);
  }
});

test("a type of a later version is passed over", (t) => {
  const { read, heard } = ready(t);
  read(bytes(0x3f, 1, 2));
  assert.deepEqual(heard, ["mark", "status"]);
});

test("the end says how many inputs had no answer, once", (t) => {
  const { connection, clock, heard, socket } = ready(t);
  connection.input(press(), clock.now);
  socket.onclose({ code: CLOSE.machineStopped });
  socket.onclose({ code: CLOSE.machineStopped });
  assert.deepEqual(heard.slice(2), [["ended", CLOSE.machineStopped, 1]]);
});
