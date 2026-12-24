import { LIMITS, input as message } from "./screen-wire.js";

const merged = (last, next) => {
  if (last.type === "pointer" && next.type === "pointer") return next;
  if (last.type !== "pointerRelative" || next.type !== "pointerRelative") return null;
  const [dx, dy] = [last.dx + next.dx, last.dy + next.dy];
  const fits = (sum) => sum >= -32768 && sum <= 32767;
  return fits(dx) && fits(dy) ? { ...next, dx, dy } : null;
};

// The inputs on their way to the machine and those that wait here, so a burst that a slow machine can't take at once
// doesn't break the Mac's limits and end the view. As OSMatesScreenViewer's InputWindow.
export class InputWindow {
  #waiting = [];
  #onTheWay = [];
  #bytes = 0;
  #done = 0;
  #buttons = 0;
  // What the machine has down by the messages sent, whatever waits or was dropped here.
  #heldKeys = [];
  #lastPointer = null;

  get unanswered() { return this.#onTheWay.length + this.#waiting.length; }
  get oldest() { return this.#onTheWay[0]?.time ?? null; }

  // The messages to send now. `time` is the event's own, also when it goes later: the Mac decides whether it is too old.
  add(input, time) {
    const isMove = input.buttons === this.#buttons;
    this.#buttons = input.buttons ?? this.#buttons;
    const last = this.#waiting.at(-1);
    const one = isMove && last?.isMove ? merged(last.input, input) : null;
    if (one) {
      last.input = one;
      // A sum is as old as its older half.
      if (one.type === "pointer") last.time = time;
    } else {
      this.#waiting.push({ input, time, isMove });
    }
    return this.#room();
  }

  // Null when the Mac says it took more than was sent.
  done(through) {
    const count = (through - this.#done) >>> 0;
    if (count > this.#onTheWay.length) return null;
    this.#done = through;
    for (const { bytes } of this.#onTheWay.splice(0, count)) this.#bytes -= bytes;
    return this.#room();
  }

  // What waits here never goes. How many that were.
  drop() {
    const count = this.#waiting.length;
    this.#waiting = [];
    this.#buttons = this.#lastPointer?.buttons ?? 0;
    return count;
  }

  // The messages that let go of what the machine still has down, as an up can be among what was dropped.
  letGo(time) {
    const ups = this.#heldKeys.toReversed().map((usage) => ({ type: "key", usage, isDown: false }));
    if (this.#lastPointer?.buttons) ups.push({ ...this.#lastPointer, buttons: 0 });
    return ups.flatMap((one) => this.add(one, time));
  }

  // The Mac let go of everything itself.
  forgetHeld() {
    this.#heldKeys = [];
    this.#lastPointer = null;
    this.#buttons = 0;
  }

  #room() {
    const made = [];
    while (this.#waiting.length && this.#onTheWay.length < LIMITS.unansweredInputs) {
      const next = this.#waiting[0];
      let bytes;
      try {
        bytes = message(next.time, next.input);
      } catch {
        // Text no machine takes is left out. The Mac counts what it gets.
        this.#waiting.shift();
        continue;
      }
      if (this.#bytes + bytes.length > LIMITS.unansweredBytes) break;
      this.#waiting.shift();
      this.#onTheWay.push({ bytes: bytes.length, time: next.time });
      this.#bytes += bytes.length;
      this.#note(next.input);
      made.push(bytes);
    }
    return made;
  }

  #note(input) {
    if (input.type === "pointer") this.#lastPointer = input;
    if (input.type !== "key") return;
    this.#heldKeys = this.#heldKeys.filter((usage) => usage !== input.usage);
    if (input.isDown) this.#heldKeys.push(input.usage);
  }
}

const graphemes = new Intl.Segmenter("en", { granularity: "grapheme" });
const keys = { "\n": 0x28, "\r\n": 0x28, "\r": 0x28, "\t": 0x2b };
const utf8 = new TextEncoder();

// Text as inputs the Mac takes: line ends and tabs are keys, the rest is cut between characters.
export function typing(text) {
  const made = [];
  let part = "";
  const flush = () => {
    if (part) made.push({ type: "text", text: part });
    part = "";
  };
  for (const { segment } of graphemes.segment(text)) {
    if (keys[segment]) {
      flush();
      made.push(...[true, false].map((isDown) => ({ type: "key", usage: keys[segment], isDown })));
      continue;
    }
    if (/\p{Cc}/u.test(segment) || utf8.encode(segment).length > LIMITS.text) continue;
    if (utf8.encode(part + segment).length > LIMITS.text) flush();
    part += segment;
  }
  flush();
  return made;
}
