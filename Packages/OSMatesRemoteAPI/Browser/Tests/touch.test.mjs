import assert from "node:assert/strict";
import test from "node:test";
import { Touches } from "../app/touch.js";

function make(t) {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const did = [];
  const act = Object.fromEntries(["press", "move", "release", "click", "secondary", "zoom"].map((name) =>
    [name, (...values) => did.push([name, ...values.slice(0, name === "zoom" ? 1 : 2)])]));
  return { did, touches: new Touches(act) };
}

test("a tap clicks, also when the finger trembles", (t) => {
  const { did, touches } = make(t);
  touches.down(1, 10, 10, 0);
  touches.move(1, 12, 11, 5);
  touches.up(1, 20);
  assert.deepEqual(did, [["click", 10, 10]]);
});

test("a finger that moves drags from where it came down", (t) => {
  const { did, touches } = make(t);
  touches.down(1, 10, 10, 0);
  touches.move(1, 40, 10, 5);
  touches.up(1, 20);
  assert.deepEqual(did, [["press", 10, 10], ["move", 40, 10], ["release", 20]]);
});

test("a finger that rests is a secondary click, and its end isn't another", (t) => {
  const { did, touches } = make(t);
  touches.down(1, 10, 10, 0);
  t.mock.timers.tick(500);
  touches.up(1, 600);
  assert.deepEqual(did, [["secondary", 10, 10]]);
});

test("two fingers zoom and move, and never click", (t) => {
  const { did, touches } = make(t);
  touches.down(1, 0, 0, 0);
  touches.down(2, 100, 0, 1);
  touches.move(2, 200, 0, 2);
  touches.up(1, 3);
  touches.move(2, 250, 0, 4);
  touches.up(2, 5);
  assert.deepEqual(did, [["zoom", { x: 100, y: 0, by: 2, dx: 50, dy: 0 }]]);
});

test("fingers the browser took are no click", (t) => {
  const { did, touches } = make(t);
  touches.down(1, 0, 0, 0);
  touches.cancel(1);
  touches.up(1, 2);
  t.mock.timers.tick(1000);
  assert.deepEqual(did, []);
});
