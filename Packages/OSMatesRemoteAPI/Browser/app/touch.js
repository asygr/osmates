// Fingers as a pointer: a tap clicks where it is, a finger that moves drags from where it came down, one that rests is
// a secondary click. Two fingers scroll, or zoom the view and then move it. `act` has press, move, release, click,
// secondary, scroll and zoom. Places are the page's.
const SLOP = 8;
const REST = 500;

export class Touches {
  #act;
  #fingers = new Map();
  #start = null;
  #mode = "none";
  #timer = null;
  #pinch = null;

  constructor(act) { this.#act = act; }

  down(id, x, y, time) {
    this.#fingers.set(id, { x, y });
    clearTimeout(this.#timer);
    if (this.#fingers.size === 1) {
      this.#start = { x, y };
      this.#mode = "waits";
      this.#timer = setTimeout(() => {
        this.#mode = "over";
        this.#act.secondary(x, y, time + REST);
      }, REST);
    } else {
      if (this.#mode === "drags") this.#act.release(time);
      this.#mode = "two";
      this.#pinch = this.#measure();
    }
  }

  move(id, x, y, time) {
    if (!this.#fingers.has(id)) return;
    this.#fingers.set(id, { x, y });
    if (this.#mode === "waits" && Math.hypot(x - this.#start.x, y - this.#start.y) > SLOP) {
      clearTimeout(this.#timer);
      this.#mode = "drags";
      this.#act.press(this.#start.x, this.#start.y, time);
    }
    if (this.#mode === "drags") this.#act.move(x, y, time);
    if (this.#mode !== "two" || this.#fingers.size < 2) return;
    const [last, now] = [this.#pinch, this.#measure()];
    this.#pinch = now;
    this.#act.zoom({ x: now.x, y: now.y, by: now.spread / last.spread, dx: now.x - last.x, dy: now.y - last.y }, time);
  }

  up(id, time) {
    if (!this.#fingers.delete(id)) return;
    clearTimeout(this.#timer);
    if (this.#mode === "waits") this.#act.click(this.#start.x, this.#start.y, time);
    if (this.#mode === "drags") this.#act.release(time);
    this.#mode = this.#fingers.size ? "over" : "none";
  }

  // The browser took the fingers, so what they began isn't a click.
  cancel(time) {
    clearTimeout(this.#timer);
    if (this.#mode === "drags") this.#act.release(time);
    this.#fingers.clear();
    this.#mode = "none";
  }

  #measure() {
    const [one, other] = [...this.#fingers.values()];
    return { x: (one.x + other.x) / 2, y: (one.y + other.y) / 2, spread: Math.max(1, Math.hypot(one.x - other.x, one.y - other.y)) };
  }
}
