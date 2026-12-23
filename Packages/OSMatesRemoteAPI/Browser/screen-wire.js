// The screen's messages for a browser, as OSMatesScreenWire has them in Swift (docs/remote-protocol.md section 5).
export const SUBPROTOCOL = "v1.screen.osmates.com";

export const LIMITS = {
  largestToViewer: 8 << 20, largestToHost: 512 << 10, displays: 16, record: 64 << 10, pointerImage: 256 << 10,
  sound: 1275, clipboard: 256 << 10, text: 1024, pointerSlots: 32, firstKeyUsage: 0x04, lastKeyUsage: 0xe7,
  // In ms.
  markInterval: 10_000, pingInterval: 10_000, pingIntervalWithPictures: 500, longestSilence: 30_000,
  inputOnArrival: 3_000, inputWhenTaken: 10_000,
  waitingInputs: 128, waitingBytes: 16 << 10, unreadBytes: 64 << 10, unansweredInputs: 64, unansweredBytes: 8 << 10,
};

export const CLOSE = {
  done: 1000, goingAway: 1001, machineStopped: 4000, deviceRemoved: 4001, malformed: 4002, tooManyViewers: 4003,
  silent: 4004, inputTooLate: 4005,
};

export const NO_PICTURE = {
  displayAsleep: 1, captureSuspended: 2, screenRecordingNotAllowed: 3, loginWindow: 5, locked: 6, loginScreen: 7,
  nobodySignedIn: 8, consent: 13, consentRefused: 14, unsupportedFormat: 17, displayTooLarge: 18, captureFailed: 19,
  noDisplay: 20, waylandUnsupported: 21, agentNotUp: 65, agentTooOld: 66, encoderUnavailable: 68,
};

export const CODECS = { h264: 1, hevc: 2 };
export const BUTTONS = { left: 1, right: 2, middle: 4, back: 8, forward: 16 };
export const HIDDEN_POINTER = 0;
export const POINTER_IN_PICTURE = 255;

// A pixel's middle as a fraction of the display's side in 1/65536, and back.
export const placeOfPixel = (pixel, side) =>
  Math.min(65535, Math.max(0, Math.floor(((2 * pixel + 1) * 32768) / side)));
export const pixelAtPlace = (place, side) => Math.floor((place * side) / 65536);

const utf8 = new TextEncoder();
const text = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true });
const control = /\p{Cc}/u;

function check(holds) {
  if (!holds) throw new RangeError("The message breaks a limit.");
}

function checkDisplays(displays) {
  const isSide = (side) => side > 0 && side <= 65535;
  check(displays.length <= LIMITS.displays && displays.every(({ width, height }) => isSide(width) && isSide(height)));
  check(new Set(displays.map(({ id }) => id)).size === displays.length);
}

// Takes an ArrayBuffer. Null for a type this version doesn't know. Throws for a message that ends early or breaks a
// limit, which closes the socket with `CLOSE.malformed`.
export function readHost(buffer) {
  check(buffer.byteLength <= LIMITS.largestToViewer);
  const view = new DataView(buffer);
  const flag = (at) => (view.getUint8(at) & 1) !== 0;
  const rest = (at, limit) => {
    check(buffer.byteLength >= at && buffer.byteLength - at <= limit);
    return new Uint8Array(buffer, at);
  };
  switch (view.getUint8(0)) {
    case 0x01: {
      const count = view.getUint8(1);
      check(count <= LIMITS.displays);
      const displays = Array.from({ length: count }, (_, i) => {
        const at = 2 + i * 14;
        return {
          id: view.getUint8(at), isPrimary: flag(at + 1), width: view.getUint16(at + 2), height: view.getUint16(at + 4),
          x: view.getInt32(at + 6), y: view.getInt32(at + 10),
        };
      });
      checkDisplays(displays);
      return { type: "displays", displays };
    }
    case 0x02: {
      const [width, height, length] = [view.getUint16(3), view.getUint16(5), view.getUint8(7)];
      check(width > 0 && height > 0 && buffer.byteLength >= 8 + length);
      return {
        type: "configuration", display: view.getUint8(1), configuration: view.getUint8(2), width, height,
        codec: text.decode(new Uint8Array(buffer, 8, length)), record: rest(8 + length, LIMITS.record),
      };
    }
    case 0x03:
      return {
        type: "frame", display: view.getUint8(1), configuration: view.getUint8(2), isKey: flag(3),
        sequence: view.getUint32(4), microseconds: Number(view.getBigUint64(8)), data: rest(16, LIMITS.largestToViewer),
      };
    case 0x04: {
      const slot = view.getUint8(1);
      check(slot >= 1 && slot <= LIMITS.pointerSlots);
      return {
        type: "pointerImage", slot, hotX: view.getUint16(2), hotY: view.getUint16(4), png: rest(6, LIMITS.pointerImage),
      };
    }
    case 0x05:
      return {
        type: "pointer", display: view.getUint8(1), slot: view.getUint8(2), x: view.getUint16(3), y: view.getUint16(5),
      };
    case 0x06:
      return { type: "sound", microseconds: Number(view.getBigUint64(1)), packet: rest(9, LIMITS.sound) };
    case 0x07:
      return { type: "inputDone", through: view.getUint32(1) };
    case 0x08:
      return { type: "clipboardChanged", serial: view.getUint32(1), bytes: view.getUint32(5) };
    case 0x09:
      return { type: "clipboard", serial: view.getUint32(1), text: text.decode(rest(5, LIMITS.clipboard)) };
    case 0x0a:
      return { type: "status", picture: view.getUint8(1), takesInput: flag(2) };
    case 0x0b:
      return { type: "mark", number: view.getUint32(1) };
    default:
      return null;
  }
}

function message(type, size, tail = new Uint8Array(0)) {
  const bytes = new Uint8Array(1 + size + tail.length);
  bytes[0] = type;
  bytes.set(tail, 1 + size);
  return [bytes, new DataView(bytes.buffer)];
}

export function view({ codecs, frameRate, wantsSound, displays }) {
  check(frameRate >= 1 && frameRate <= 255);
  checkDisplays(displays);
  const [bytes, out] = message(0x41, 4 + 5 * displays.length);
  out.setUint8(1, codecs & 0b11);
  out.setUint8(2, frameRate);
  out.setUint8(3, wantsSound ? 1 : 0);
  out.setUint8(4, displays.length);
  displays.forEach(({ id, width, height }, i) => {
    out.setUint8(5 + i * 5, id);
    out.setUint16(6 + i * 5, width);
    out.setUint16(8 + i * 5, height);
  });
  return bytes;
}

export function frameDone(display, sequence, isShown, heldMicroseconds) {
  const [bytes, out] = message(0x42, 10);
  out.setUint8(1, display);
  out.setUint32(2, sequence);
  out.setUint8(6, isShown ? 1 : 0);
  out.setUint32(7, heldMicroseconds);
  return bytes;
}

export function keyFrame(display) {
  const [bytes, out] = message(0x43, 1);
  out.setUint8(1, display);
  return bytes;
}

const inputs = {
  key({ usage, isDown }) {
    const [bytes, out] = message(0x44, 7);
    out.setUint16(5, usage);
    out.setUint8(7, isDown ? 1 : 0);
    return bytes;
  },
  pointer({ display, buttons, x, y }) {
    const [bytes, out] = message(0x45, 10);
    out.setUint8(5, display);
    out.setUint8(6, buttons & 0b11111);
    out.setUint16(7, x);
    out.setUint16(9, y);
    return bytes;
  },
  pointerRelative({ buttons, dx, dy }) {
    const [bytes, out] = message(0x46, 9);
    out.setUint8(5, buttons & 0b11111);
    out.setInt16(6, dx);
    out.setInt16(8, dy);
    return bytes;
  },
  scroll({ dx, dy }) {
    const [bytes, out] = message(0x47, 8);
    out.setInt16(5, dx);
    out.setInt16(7, dy);
    return bytes;
  },
  text({ text }) {
    const typed = utf8.encode(text);
    check(typed.length >= 1 && typed.length <= LIMITS.text && !control.test(text));
    return message(0x48, 4, typed)[0];
  },
};

// `one` has a `type` of `inputs` and that one's fields. The time is in ms on the viewer's clock.
export function input(milliseconds, one) {
  const bytes = inputs[one.type](one);
  new DataView(bytes.buffer).setUint32(1, milliseconds);
  return bytes;
}

export function setClipboard(string) {
  const copied = utf8.encode(string);
  check(copied.length <= LIMITS.clipboard);
  return message(0x49, 0, copied)[0];
}

export function getClipboard(serial) {
  const [bytes, out] = message(0x4a, 4);
  out.setUint32(1, serial);
  return bytes;
}

export function markSeen(number, milliseconds) {
  const [bytes, out] = message(0x4b, 8);
  out.setUint32(1, number);
  out.setUint32(5, milliseconds);
  return bytes;
}
