export const canPlay = () => typeof AudioDecoder === "function" && typeof AudioContext === "function";

// In s. A short store hides an uneven network. More than that is late sound, which is left out.
const START = 0.06;
const MOST = 0.2;

// Opus packets of 20 ms, each played right after the one before. Made in a click, as browsers want it.
export class Sound {
  #context = new AudioContext({ sampleRate: 48_000, latencyHint: "interactive" });
  #next = 0;
  #decoder = null;

  constructor() {
    this.#context.resume();
    this.#start();
  }

  #start() {
    this.#decoder = new AudioDecoder({ output: (samples) => this.#queue(samples), error: () => { this.#decoder = null; } });
    this.#decoder.configure({ codec: "opus", sampleRate: 48_000, numberOfChannels: 2 });
  }

  play({ packet, microseconds }) {
    if (!this.#decoder) this.#start();
    if (this.#next - this.#context.currentTime > MOST) return;
    this.#decoder.decode(new EncodedAudioChunk({ type: "key", timestamp: microseconds, data: packet }));
  }

  #queue(samples) {
    const { numberOfFrames, numberOfChannels, sampleRate } = samples;
    const buffer = this.#context.createBuffer(numberOfChannels, numberOfFrames, sampleRate);
    for (let channel = 0; channel < numberOfChannels; channel += 1) {
      samples.copyTo(buffer.getChannelData(channel), { planeIndex: channel, format: "f32-planar" });
    }
    samples.close();
    const now = this.#context.currentTime;
    if (this.#next < now) this.#next = now + START;
    const source = new AudioBufferSourceNode(this.#context, { buffer });
    source.connect(this.#context.destination);
    source.start(this.#next);
    this.#next += buffer.duration;
  }

  stop() {
    if (this.#decoder?.state === "configured") this.#decoder.close();
    this.#decoder = null;
    this.#context.close();
  }
}
