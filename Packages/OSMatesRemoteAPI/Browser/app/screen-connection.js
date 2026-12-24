import { InputWindow } from "./input-window.js";
import { CLOSE, LIMITS, markSeen, readHost, view } from "./screen-wire.js";

// In ms. A page can't send a WebSocket ping and isn't told of the Mac's, so with nothing on the screen the Marks are
// the only sign of life: one is late after `markInterval`. An input without an answer tells sooner.
export const TIMING = { stall: 3000, silence: LIMITS.longestSilence, mark: LIMITS.markInterval };

// The viewer's end of the screen's socket (docs/remote-protocol.md section 5.1), as OSMatesScreenViewer's
// ScreenConnection. `on` has message, stalled, resumed and ended. `clock` gives the time events have.
export class ScreenConnection {
  #inputs = new InputWindow();
  // After the first mark: before it the Mac can't tell how old an input is.
  #isMarked = false;
  #takesInput = false;
  #isStopped = false;
  #isViewed = false;
  #isStalled = false;
  #didEnd = false;
  #opened;
  #lastHeard;
  #socket;
  #on;
  #clock;
  #watch;

  constructor(socket, on, clock = () => performance.now()) {
    [this.#socket, this.#on, this.#clock] = [socket, on, clock];
    this.#opened = this.#lastHeard = clock();
    socket.binaryType = "arraybuffer";
    socket.onmessage = ({ data }) => this.#read(data);
    socket.onclose = ({ code }) => this.#end(code);
    this.#watch = setInterval(() => this.check(), 500);
  }

  get #canSend() {
    return this.#isMarked && this.#takesInput && !this.#isStopped && this.#isViewed && !this.#isStalled && !this.#didEnd;
  }

  #time(at) { return Math.max(0, Math.round(at - this.#opened)) >>> 0; }
  #send(messages) { for (const one of messages) this.#socket.send(one); }

  send(bytes) {
    if (!this.#didEnd && this.#socket.readyState === 1) this.#socket.send(bytes);
  }

  view(request) {
    this.#isViewed = request.displays.length > 0;
    this.send(view(request));
  }

  // False when it can't go now.
  input(one, madeAt) {
    if (!this.#canSend) return false;
    this.#send(this.#inputs.add(one, this.#time(madeAt)));
    return true;
  }

  // Nothing the person did so far goes to the machine anymore.
  stopInput() {
    this.#isStopped = true;
    this.#inputs.drop();
  }

  resumeInput() {
    this.#isStopped = false;
    this.#letGo();
  }

  close(code = CLOSE.done) {
    if (this.#didEnd) return;
    this.#didEnd = true;
    clearInterval(this.#watch);
    // A page may close with 1000 and 3000 to 4999.
    this.#socket.close(code);
  }

  #letGo() {
    if (this.#canSend) this.#send(this.#inputs.letGo(this.#time(this.#clock())));
  }

  #read(data) {
    if (this.#didEnd) return;
    const arrival = this.#clock();
    this.#heard(arrival);
    let message;
    try {
      message = readHost(data);
      if (message) this.#take(message, arrival);
    } catch {
      return this.#fail(CLOSE.malformed);
    }
    if (message) this.#on.message(message, arrival);
  }

  #take(message, arrival) {
    switch (message.type) {
      case "mark":
        this.#isMarked = true;
        this.send(markSeen(message.number, this.#time(arrival)));
        break;
      case "inputDone": {
        const room = this.#inputs.done(message.through);
        if (!room) throw new RangeError("More is done than was sent.");
        this.#send(room);
        break;
      }
      case "status":
        this.#takesInput = message.takesInput;
        if (message.takesInput) break;
        this.#isStopped = false;
        this.#inputs.drop();
        this.#inputs.forgetHeld();
        break;
      default:
    }
  }

  #heard(now) {
    this.#lastHeard = now;
    if (!this.#isStalled) return;
    this.#isStalled = false;
    this.#letGo();
    this.#on.resumed();
  }

  // How long the Mac has owed an answer without a sign of life.
  #wait(now) {
    const silence = now - this.#lastHeard;
    const oldest = this.#inputs.oldest;
    return Math.max(silence - TIMING.mark, oldest === null ? 0 : Math.min(silence, now - this.#opened - oldest));
  }

  check() {
    const now = this.#clock();
    if (now - this.#lastHeard > TIMING.silence) return this.#fail(CLOSE.silent);
    if (this.#isStalled || this.#wait(now) <= TIMING.stall) return;
    this.#isStalled = true;
    this.#on.stalled(this.#inputs.drop());
  }

  #fail(code) {
    this.#socket.close(code);
    this.#end(code);
  }

  #end(code) {
    if (this.#didEnd) return;
    this.#didEnd = true;
    clearInterval(this.#watch);
    this.#on.ended(code, this.#inputs.unanswered);
  }
}
