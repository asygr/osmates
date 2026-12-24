import { CODECS, frameDone, keyFrame } from "./screen-wire.js";

const KEY_FRAME_WAIT = 1000;

const settings = (codec, record) => ({
  codec, description: record, optimizeForLatency: true,
  // The stream names BT.709's curve, which a machine doesn't draw in.
  colorSpace: { primaries: "bt709", transfer: "iec61966-2-1", matrix: "bt709", fullRange: false },
});

export const canShow = () => typeof VideoDecoder === "function";

// The codecs of View: H.264 always, HEVC where the browser says it has it.
export async function codecs() {
  const hevc = { codec: "hvc1.1.6.L153.B0", codedWidth: 1920, codedHeight: 1080 };
  const has = await VideoDecoder.isConfigSupported(hevc).then(({ supported }) => supported, () => false);
  return CODECS.h264 | (has ? CODECS.hevc : 0);
}

// One display's frames, decoded and drawn. Every frame gets its Frame done in order, shown or not.
export class Picture {
  #canvas;
  #context;
  #send;
  #shown;
  #make;
  #clock;
  #decoder = null;
  #configuration = null;
  #needsKey = true;
  #asked = -Infinity;
  // Those with the decoder, oldest first.
  #waiting = [];

  constructor(canvas, { send, shown, make = (init) => new VideoDecoder(init), clock = () => performance.now() }) {
    this.#canvas = canvas;
    this.#context = canvas.getContext("2d", { alpha: false, desynchronized: true });
    [this.#send, this.#shown, this.#make, this.#clock] = [send, shown, make, clock];
  }

  configure(configuration) {
    this.#configuration = configuration;
    this.#restart();
  }

  show(frame, arrival) {
    if (frame.configuration !== this.#configuration?.configuration || (this.#needsKey && !frame.isKey)) {
      this.#settle(frame.sequence);
      this.#send(frameDone(frame.display, frame.sequence, false, 0));
      return this.#askKey(frame.display);
    }
    this.#needsKey = false;
    this.#waiting.push({ display: frame.display, sequence: frame.sequence, arrival });
    try {
      this.#decoder.decode(new EncodedVideoChunk({ type: frame.isKey ? "key" : "delta", timestamp: frame.sequence, data: frame.data }));
    } catch {
      this.#failed();
    }
  }

  // For another display, or the end.
  clear() {
    this.#stop();
    this.#configuration = null;
    this.#context.clearRect(0, 0, this.#canvas.width, this.#canvas.height);
  }

  #restart() {
    this.#stop();
    // An old decoder's last words are not the new one's.
    const decoder = this.#make({
      output: (frame) => (decoder === this.#decoder ? this.#draw(frame) : frame.close()),
      error: () => decoder === this.#decoder && this.#failed(),
    });
    this.#decoder = decoder;
    decoder.configure(settings(this.#configuration.codec, this.#configuration.record));
  }

  #stop() {
    const decoder = this.#decoder;
    this.#decoder = null;
    if (decoder && decoder.state !== "closed") decoder.close();
    this.#settle(Infinity);
    this.#needsKey = true;
  }

  #failed() {
    const display = this.#configuration.display;
    this.#stop();
    try {
      this.#restart();
    } catch {
      return;
    }
    this.#askKey(display);
  }

  #askKey(display) {
    if (this.#clock() - this.#asked < KEY_FRAME_WAIT) return;
    this.#asked = this.#clock();
    this.#send(keyFrame(display));
  }

  // The frames before `sequence` that are still with the decoder won't come.
  #settle(sequence) {
    while (this.#waiting.length && this.#waiting[0].sequence < sequence) {
      const { display, sequence } = this.#waiting.shift();
      this.#send(frameDone(display, sequence, false, 0));
    }
  }

  #draw(frame) {
    this.#settle(frame.timestamp);
    const { displayWidth, displayHeight } = frame;
    if (this.#canvas.width !== displayWidth || this.#canvas.height !== displayHeight) {
      this.#canvas.width = displayWidth;
      this.#canvas.height = displayHeight;
    }
    this.#context.drawImage(frame, 0, 0);
    frame.close();
    const done = this.#waiting.shift();
    if (!done) return;
    this.#asked = -Infinity;
    this.#send(frameDone(done.display, done.sequence, true, Math.min(0xffffffff, Math.round((this.#clock() - done.arrival) * 1000))));
    this.#shown();
  }
}
