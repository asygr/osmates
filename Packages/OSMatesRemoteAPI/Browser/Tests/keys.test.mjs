import assert from "node:assert/strict";
import test from "node:test";
import { KeyRouter, USAGES, modifiersDown, shortcutStyle } from "../app/keys.js";

const flags = { Control: "ctrlKey", Shift: "shiftKey", Alt: "altKey", Meta: "metaKey" };

// Presses as a browser tells them: +code and -code, with the flags of what is down.
function keyboard(style, system, apple = style !== "pc") {
  const router = new KeyRouter(style, system);
  const down = new Set();
  const state = () => Object.fromEntries(Object.entries(flags).map(([name, flag]) =>
    [flag, [...down].some((code) => code.startsWith(name))]));
  const words = (steps) => steps.map(({ key, isDown }) => (isDown ? "+" : "-") + key).join(" ");
  const press = (line) => words(line.split(" ").flatMap((one) => {
    const code = one.slice(1), isDown = one[0] === "+";
    if (isDown) down.add(code);
    else down.delete(code);
    return router.key({ type: isDown ? "keydown" : "keyup", code, key: /^Key/.test(code) ? code.at(-1).toLowerCase() : code, repeat: false, ...state() }, apple);
  }));
  return { router, press, words, state, forget: (code) => down.delete(code) };
}

test("usages are the HID tables'", () => {
  const known = { KeyA: 0x04, KeyZ: 0x1d, Digit1: 0x1e, Digit0: 0x27, Enter: 0x28, Slash: 0x38, CapsLock: 0x39, F12: 0x45,
    Delete: 0x4c, ArrowUp: 0x52, NumpadEnter: 0x58, Numpad0: 0x62, ContextMenu: 0x65, F24: 0x73, ControlLeft: 0xe0, MetaRight: 0xe7 };
  for (const [code, usage] of Object.entries(known)) assert.equal(USAGES.get(code), usage, code);
  assert.equal(new Set(USAGES.values()).size, USAGES.size);
});

test("a Mac in the machine gets a Mac's keys as they are", () => {
  assert.equal(shortcutStyle("macOS", true), null);
  assert.equal(keyboard(null, "macOS").press("+MetaLeft +KeyC -MetaLeft"), "+MetaLeft +KeyC -KeyC -MetaLeft");
});

test("Command is Control in Mac Style, and a key without a release goes up with it", () => {
  const { press } = keyboard("mac", "windows");
  assert.equal(press("+MetaLeft"), "");
  assert.equal(press("+KeyC"), "+ControlLeft +KeyC");
  assert.equal(press("-MetaLeft"), "-KeyC -ControlLeft");
  assert.equal(press("-KeyC"), "");
});

test("Command with Tab, Space and Q do what a Mac's do", () => {
  const { press } = keyboard("mac", "windows");
  assert.equal(press("+MetaLeft +Tab -Tab +Tab -MetaLeft"), "+AltLeft +Tab -Tab +Tab -Tab -AltLeft");
  assert.equal(press("+MetaLeft +Space -Space -MetaLeft"), "+MetaLeft -MetaLeft");
  assert.equal(press("+MetaLeft +KeyQ -KeyQ -MetaLeft"), "+AltLeft +F4 -F4 -AltLeft");
  assert.equal(keyboard("mac", "linux").press("+MetaLeft +KeyQ -MetaLeft"), "+ControlLeft +KeyQ -KeyQ -ControlLeft");
});

test("a lone Command is nothing in Mac Style and the Windows key in PC Style", () => {
  assert.equal(keyboard("mac", "windows").press("+MetaLeft -MetaLeft"), "");
  assert.equal(keyboard("pc", "windows").press("+MetaLeft -MetaLeft"), "+MetaLeft -MetaLeft");
  assert.equal(keyboard("pc", "windows").press("+MetaLeft +KeyR -KeyR -MetaLeft"), "+MetaLeft +KeyR -KeyR -MetaLeft");
});

test("Control waits in Mac Style, for a click that is the other button's", () => {
  const { router, press, state, words } = keyboard("mac", "windows");
  assert.equal(press("+ControlLeft"), "");
  assert.equal(router.isSecondary(state()), true);
  assert.equal(press("-ControlLeft"), "");
  assert.equal(press("+ControlLeft -ControlLeft"), "+ControlLeft -ControlLeft");
  press("+ControlLeft");
  assert.equal(words(router.pointer(state())), "+ControlLeft");
  assert.equal(press("+KeyA -KeyA -ControlLeft"), "+KeyA -KeyA -ControlLeft");
  assert.equal(keyboard("pc", "windows").router.isSecondary({ ctrlKey: true }), false);
});

test("Command with a click is Control's", () => {
  const { router, press, state, words } = keyboard("mac", "windows");
  press("+MetaLeft");
  assert.equal(words(router.pointer(state())), "+ControlLeft");
  assert.equal(press("-MetaLeft"), "-ControlLeft");
});

test("a modifier whose release never came goes up with the next event", () => {
  const { press, forget } = keyboard("pc", "windows");
  press("+ShiftLeft");
  forget("ShiftLeft");
  assert.equal(press("+KeyA"), "-ShiftLeft +KeyA");
});

test("Caps Lock is a press for each change a Mac's browser tells", () => {
  const press = "+CapsLock -CapsLock";
  assert.equal(keyboard("mac", "windows").press("+CapsLock"), press);
  assert.equal(keyboard("mac", "windows").press("-CapsLock"), press);
  assert.equal(keyboard("pc", "windows").press("+CapsLock -CapsLock"), press);
});

test("losing the keyboard lets go of everything once", () => {
  const { router, press, words } = keyboard("mac", "windows");
  press("+ShiftLeft +KeyA");
  assert.equal(words(router.letGo()), "-KeyA -ShiftLeft");
  assert.deepEqual(router.letGo(), []);
  assert.deepEqual(modifiersDown({ altKey: true }), ["AltLeft", "AltRight"]);
});
