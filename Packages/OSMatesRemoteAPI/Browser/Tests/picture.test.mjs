import assert from "node:assert/strict";
import test from "node:test";
import { Picture } from "../app/picture.js";

globalThis.EncodedVideoChunk = class { constructor(init) { Object.assign(this, init); } };

function make() {
  const sent = [], decoders = [];
  const clock = { now: 0 };
  const context = { drawImage() {}, clearRect() {} };
  const picture = new Picture({ width: 0, height: 0, getContext: () => context }, {
    send: (bytes) => sent.push(bytes), shown() {}, clock: () => clock.now,
    make(init) {
      const decoder = { ...init, chunks: [], configure() {}, decode(chunk) { this.chunks.push(chunk); }, close() { this.state = "closed"; } };
      decoders.push(decoder);
      return decoder;
    },
  });
  // As [sequence, shown] for a Frame done and "key" for a Key frame.
  const said = () => sent.splice(0).map((bytes) => (bytes[0] === 0x43 ? "key"
    : [new DataView(bytes.buffer).getUint32(2), bytes[6] === 1]));
  const frame = (sequence, isKey = false, configuration = 1) => picture.show({ display: 0, configuration, isKey, sequence, data: new Uint8Array(1) }, clock.now);
  const out = (sequence) => decoders.at(-1).output({ timestamp: sequence, displayWidth: 4, displayHeight: 2, close() {} });
  return { picture, clock, said, frame, out, decoders };
}
const configuration = { display: 0, configuration: 1, width: 4, height: 2, codec: "avc1.640033", record: new Uint8Array(1) };

test("every frame gets its answer in order", () => {
  const { picture, said, frame, out } = make();
  picture.configure(configuration);
  frame(1, true);
  frame(2);
  frame(3);
  assert.deepEqual(said(), []);
  out(1);
  // The decoder left the second one out.
  out(3);
  assert.deepEqual(said(), [[1, true], [2, false], [3, true]]);
});

test("nothing is decoded before a key frame, which is asked for once a second", () => {
  const { picture, clock, said, frame, decoders } = make();
  picture.configure(configuration);
  frame(1);
  frame(2);
  clock.now = 1001;
  frame(3);
  assert.deepEqual(said(), [[1, false], "key", [2, false], [3, false], "key"]);
  assert.equal(decoders[0].chunks.length, 0);
});

test("a decoder that fails answers for what it held, and a new one starts at a key frame", () => {
  const { picture, said, frame, out, decoders } = make();
  picture.configure(configuration);
  frame(1, true);
  frame(2);
  decoders[0].error(new Error());
  assert.deepEqual(said(), [[1, false], [2, false], "key"]);
  assert.equal(decoders.length, 2);
  frame(3, true);
  out(3);
  assert.deepEqual(said(), [[3, true]]);
});

test("a frame of another configuration isn't shown", () => {
  const { picture, said, frame } = make();
  picture.configure(configuration);
  frame(1, true, 9);
  assert.deepEqual(said(), [[1, false], "key"]);
});
