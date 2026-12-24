import { post } from "./api.js";
import { Picture, canShow, codecs } from "./picture.js";
import { ScreenConnection } from "./screen-connection.js";
import { ending } from "./screen-words.js";
import { HIDDEN_POINTER, POINTER_IN_PICTURE, frameDone, pixelAtPlace, placeOfPixel } from "./screen-wire.js";

export { canShow };

// In ms: between tries, twice as long each time.
const DELAYS = { first: 500, longest: 10_000 };

// Of `openView`: what another try can change.
const passing = (problem) => problem.code === "offline" || problem.status >= 500 || problem.status === 429;

const clamp = (value, side) => Math.min(Math.max(value, 0), side - 1);

// One machine's screen as this page has it, opened again when it breaks off. `changed` is called after every change a
// person sees. As OSMatesScreenViewer's ScreenViewer.
export class Screen {
  phase = "connecting";
  // Why it ended, or why it isn't open yet.
  problem = null;
  isStalled = false;
  hasPicture = false;
  // Of the Status message: 0 while there is a picture.
  noPicture = 0;
  displays = [];
  displayID = null;
  // `look` is "own", "hidden", "inPicture" or an image. The place is in the display's pixels.
  pointer = { x: 0, y: 0, look: "own" };
  didLoseInput = false;
  isInputStopped = false;

  #machine;
  #picture;
  #changed;
  #codecs;
  #connection = null;
  #hostTakesInput = false;
  #size = null;
  #sent = "";
  #sound = null;
  #images = new Map();
  #moved = -Infinity;
  #buttons = 0;
  #keys = [];
  #timer = null;
  #delay = DELAYS.first;
  // Rises with each start and end, so an answer to an older one is left out.
  #turn = 0;

  constructor(machine, canvas, changed) {
    [this.#machine, this.#changed, this.#codecs] = [machine, changed, codecs()];
    this.#picture = new Picture(canvas, {
      send: (bytes) => this.#connection?.send(bytes),
      shown: () => {
        if (this.hasPicture) return;
        this.hasPicture = true;
        this.#changed();
      },
    });
  }

  get display() { return this.displays.find(({ id }) => id === this.displayID) ?? null; }
  get hasControl() { return this.phase === "live" && this.#hostTakesInput && !this.isInputStopped; }
  // What the person does reaches the machine now.
  get takesInput() { return this.hasControl && !this.isStalled; }

  async start() {
    this.#leave();
    const turn = this.#turn;
    this.phase = "connecting";
    this.#changed();
    try {
      const ticket = await post(`/v1/machines/${encodeURIComponent(this.#machine)}/views`);
      if (turn !== this.#turn) return;
      const socket = new WebSocket(`wss://${location.host}${ticket.path}`, ticket.protocol);
      this.#connection = new ScreenConnection(socket, {
        message: (message, arrival) => this.#take(message, arrival),
        stalled: (lost) => {
          this.isStalled = true;
          this.#lost(lost);
          this.#forgetHeld();
          this.#changed();
        },
        resumed: () => {
          this.isStalled = false;
          this.#changed();
        },
        ended: (code, lost) => {
          this.#lost(lost);
          const words = ending(code);
          this.#leave();
          this.#over(words && { message: words }, !words);
        },
      });
    } catch (problem) {
      if (turn === this.#turn) this.#over(problem, passing(problem));
    }
  }

  #over(problem, tries) {
    this.problem = problem;
    this.phase = tries ? "waiting" : "ended";
    if (tries) {
      this.#timer = setTimeout(() => this.start(), this.#delay);
      this.#delay = Math.min(this.#delay * 2, DELAYS.longest);
    }
    this.#changed();
  }

  end() {
    this.#leave();
    this.setSound(null);
    this.phase = "ended";
  }

  #leave() {
    this.#turn += 1;
    clearTimeout(this.#timer);
    this.#connection?.close();
    this.#connection = null;
    this.#images.forEach(({ address }) => URL.revokeObjectURL(address));
    this.#images.clear();
    [this.isStalled, this.#hostTakesInput, this.isInputStopped, this.#sent] = [false, false, false, ""];
    this.#forgetHeld();
  }

  #lost(count) { if (count > 0) this.didLoseInput = true; }

  // MARK: - From the Mac

  #take(message, arrival) {
    switch (message.type) {
      case "displays": {
        this.displays = message.displays;
        if (!this.display) {
          this.displayID = (message.displays.find(({ isPrimary }) => isPrimary) ?? message.displays[0])?.id ?? null;
          this.#centerPointer();
        }
        this.#movePointer(this.pointer.x, this.pointer.y);
        [this.phase, this.problem, this.#delay] = ["live", null, DELAYS.first];
        this.#sendView();
        break;
      }
      case "configuration":
        if (message.display === this.displayID) this.#picture.configure(message);
        return;
      case "frame":
        // One sent before the Mac knew of another display.
        if (message.display === this.displayID) this.#picture.show(message, arrival);
        else this.#connection.send(frameDone(message.display, message.sequence, false, 0));
        return;
      case "pointerImage": {
        const address = URL.createObjectURL(new Blob([message.png], { type: "image/png" }));
        const old = this.#images.get(message.slot);
        if (old) URL.revokeObjectURL(old.address);
        this.#images.set(message.slot, { address, hotX: message.hotX, hotY: message.hotY });
        return;
      }
      case "pointer": {
        if (message.display !== this.displayID || !this.display) return;
        const { width, height } = this.display;
        this.pointer.look = message.slot === HIDDEN_POINTER ? "hidden" : message.slot === POINTER_IN_PICTURE ? "inPicture"
          : this.#images.get(message.slot) ?? this.pointer.look;
        // While the person moves it, the Mac's word is older than the hand.
        if (performance.now() - this.#moved > 500) this.#movePointer(pixelAtPlace(message.x, width), pixelAtPlace(message.y, height));
        break;
      }
      case "sound":
        this.#sound?.play(message);
        return;
      case "status":
        this.noPicture = message.picture;
        this.#hostTakesInput = message.takesInput;
        if (!message.takesInput) {
          this.isInputStopped = false;
          this.#forgetHeld();
        }
        break;
      default:
        return;
    }
    this.#changed();
  }

  #centerPointer() {
    if (this.display) this.#movePointer(this.display.width / 2, this.display.height / 2);
  }

  #movePointer(x, y) {
    if (!this.display) return;
    this.pointer.x = clamp(Math.floor(x), this.display.width);
    this.pointer.y = clamp(Math.floor(y), this.display.height);
  }

  // MARK: - What the person looks at

  // In the screen's own pixels. Null while the page isn't in front, which pauses the picture and the sound.
  setSize(size) {
    this.#size = size;
    this.#sendView();
  }

  showDisplay(id) {
    if (id === this.displayID) return;
    this.letGo();
    this.displayID = id;
    this.#centerPointer();
    this.hasPicture = false;
    this.#picture.clear();
    this.#sendView();
    this.#changed();
  }

  setSound(sound) {
    this.#sound?.stop();
    this.#sound = sound;
    this.#sendView();
  }

  async #sendView() {
    const known = await this.#codecs;
    if (!this.#connection || !this.display || this.#size === undefined) return;
    const side = (pixels) => Math.min(65535, Math.max(1, Math.round(pixels)));
    const displays = this.#size
      ? [{ id: this.displayID, width: side(this.#size.width), height: side(this.#size.height) }] : [];
    const request = { codecs: known, frameRate: 60, wantsSound: !!this.#sound, displays };
    if (JSON.stringify(request) === this.#sent) return;
    this.#sent = JSON.stringify(request);
    this.#connection.view(request);
  }

  // MARK: - What the person does

  // From now on nothing goes to the machine, until the Mac takes input anew or `resumeInput`.
  stopInput() {
    this.isInputStopped = true;
    this.#connection?.stopInput();
    this.#forgetHeld();
    this.#changed();
  }

  resumeInput() {
    if (!this.isInputStopped) return;
    this.isInputStopped = false;
    this.#connection?.resumeInput();
    this.#changed();
  }

  #send(input, time) { return this.takesInput && this.#connection.input(input, time); }

  // `x` and `y` are in the display's pixels.
  move(x, y, time) {
    if (!this.takesInput || !this.display) return;
    this.#movePointer(x, y);
    this.#moved = performance.now();
    this.#sendPointer(time);
    this.#changed();
  }

  setButtons(buttons, time) {
    if (!this.takesInput || buttons === this.#buttons) return;
    this.#buttons = buttons;
    this.#sendPointer(time);
  }

  #sendPointer(time) {
    const { id, width, height } = this.display;
    this.#send({
      type: "pointer", display: id, buttons: this.#buttons, x: placeOfPixel(this.pointer.x, width),
      y: placeOfPixel(this.pointer.y, height),
    }, time);
  }

  // In 1/120 of a notch, positive down and right.
  scroll(dx, dy, time) {
    const whole = (step) => Math.max(-32768, Math.min(32767, Math.trunc(step)));
    if (whole(dx) || whole(dy)) this.#send({ type: "scroll", dx: whole(dx), dy: whole(dy) }, time);
  }

  key(usage, isDown, time) {
    if (isDown === this.#keys.includes(usage) || !this.#send({ type: "key", usage, isDown }, time)) return;
    this.#keys = isDown ? [...this.#keys, usage] : this.#keys.filter((one) => one !== usage);
  }

  // Pressed in this order and let go in the other.
  press(usages, time) {
    const wanted = usages.filter((usage) => !this.#keys.includes(usage));
    for (const usage of wanted) this.key(usage, true, time);
    for (const usage of wanted.toReversed()) this.key(usage, false, time);
  }

  type(inputs, time) { for (const one of inputs) this.#send(one, time); }

  letGo() {
    const now = performance.now();
    for (const usage of this.#keys.toReversed()) this.key(usage, false, now);
    this.setButtons(0, now);
    this.#forgetHeld();
  }

  #forgetHeld() { [this.#keys, this.#buttons] = [[], 0]; }
}
