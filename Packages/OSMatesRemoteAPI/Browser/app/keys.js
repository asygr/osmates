const range = (names, first) => names.map((name, index) => [name, first + index]);

// USB HID keyboard usages by KeyboardEvent.code, which names a key's place whatever the layout.
export const USAGES = new Map([
  ...range([..."ABCDEFGHIJKLMNOPQRSTUVWXYZ"].map((letter) => `Key${letter}`), 0x04),
  ...range([..."1234567890"].map((digit) => `Digit${digit}`), 0x1e),
  ...range(["Enter", "Escape", "Backspace", "Tab", "Space", "Minus", "Equal", "BracketLeft", "BracketRight", "Backslash"], 0x28),
  ...range(["Semicolon", "Quote", "Backquote", "Comma", "Period", "Slash", "CapsLock"], 0x33),
  ...range(Array.from({ length: 12 }, (_, index) => `F${index + 1}`), 0x3a),
  ...range(["PrintScreen", "ScrollLock", "Pause", "Insert", "Home", "PageUp", "Delete", "End", "PageDown", "ArrowRight",
    "ArrowLeft", "ArrowDown", "ArrowUp", "NumLock", "NumpadDivide", "NumpadMultiply", "NumpadSubtract", "NumpadAdd",
    "NumpadEnter"], 0x46),
  ...range([..."1234567890"].map((digit) => `Numpad${digit}`), 0x59),
  ["NumpadDecimal", 0x63], ["IntlBackslash", 0x64], ["ContextMenu", 0x65], ["NumpadEqual", 0x67],
  ...range(Array.from({ length: 12 }, (_, index) => `F${index + 13}`), 0x68),
  ["NumpadComma", 0x85], ["IntlRo", 0x87], ["KanaMode", 0x88], ["IntlYen", 0x89], ["Convert", 0x8a], ["NonConvert", 0x8b],
  ["Lang1", 0x90], ["Lang2", 0x91],
  ...range(["ControlLeft", "ShiftLeft", "AltLeft", "MetaLeft", "ControlRight", "ShiftRight", "AltRight", "MetaRight"], 0xe0),
]);

const modifierOf = (key) => /^(Control|Shift|Alt|Meta)(Left|Right)$/.exec(key)?.[1] ?? null;

export const isApple = () => /^(Mac|iPhone|iPad|iPod)/.test(navigator.platform);

// Mac Style from an Apple keyboard, where Command is the guest's Control. PC Style's Windows key is the guest's own.
// None for a Mac in the machine.
export const shortcutStyle = (system, apple) => (system === "macOS" ? null : apple ? "mac" : "pc");

// Browsers say whether a modifier is down, not which side: both sides count as down.
export const modifiersDown = (event) => [["ctrlKey", "Control"], ["shiftKey", "Shift"], ["altKey", "Alt"], ["metaKey", "Meta"]]
  .filter(([flag]) => event[flag]).flatMap(([, name]) => [`${name}Left`, `${name}Right`]);

// The machine window's KeyRouter: from the browser's keys to the guest's. Each answer is a list of { key, isDown }.
// Keys pressed with Command go up with it, as a Mac's browsers tell no release of them.
export class KeyRouter {
  #style;
  #system;
  #commands = [];
  #isDecided = false;
  // What Command is in the guest.
  #role = new Set();
  // In Mac Style a Control waits for what follows, as a click with it is a secondary one.
  #waitingControl = null;
  #modifiers = new Set();
  #keys = new Set();
  #withCommand = new Set();
  #dropped = new Set();

  constructor(style, system) { [this.#style, this.#system] = [style, system]; }

  get #guestModifiers() { return new Set([...this.#modifiers, ...this.#role]); }
  #has(modifier) { return [...this.#guestModifiers].some((key) => modifierOf(key) === modifier); }

  #press(key, set) {
    const was = this.#guestModifiers.has(key);
    set.add(key);
    return was ? [] : [{ key, isDown: true }];
  }

  #release(key, set) {
    return set.delete(key) && !this.#guestModifiers.has(key) ? [{ key, isDown: false }] : [];
  }

  #sendControl() {
    const waiting = this.#waitingControl;
    this.#waitingControl = null;
    return waiting ? this.#press(waiting.key, this.#modifiers) : [];
  }

  #liftWithCommand() {
    const steps = [...this.#withCommand].filter((key) => this.#keys.delete(key)).map((key) => ({ key, isDown: false }));
    this.#withCommand.clear();
    return steps;
  }

  // What an undecided Command becomes, from the key that follows it, or a click or scroll without one.
  #decide(key = null, typed = null) {
    if (!this.#commands.length || this.#isDecided) return { steps: [] };
    const steps = this.#sendControl();
    if (this.#style === "pc") {
      this.#isDecided = true;
      return { steps: [...steps, ...this.#commands.flatMap((command) => this.#press(command, this.#role))] };
    }
    const others = [...this.#modifiers].map(modifierOf);
    const tap = (...keys) => [
      ...keys.map((key) => ({ key, isDown: true })), ...keys.toReversed().map((key) => ({ key, isDown: false })),
    ];
    if (key === "Space" && !others.length) {
      this.#dropped.add(key);
      return { steps: tap("MetaLeft"), isTaken: true };
    }
    if (typed?.toLowerCase() === "q" && !others.length && this.#system === "windows") {
      this.#dropped.add(key);
      return { steps: tap("AltLeft", "F4"), isTaken: true };
    }
    this.#isDecided = true;
    const isSwitcher = key === "Tab" && others.every((other) => other === "Shift");
    return { steps: [...steps, ...this.#press(isSwitcher ? "AltLeft" : "ControlLeft", this.#role)] };
  }

  #keyDown(key, typed) {
    this.#dropped.delete(key);
    const steps = this.#sendControl();
    const decision = this.#decide(key, typed);
    steps.push(...decision.steps);
    if (decision.isTaken) return steps;
    this.#keys.add(key);
    if (this.#commands.length || this.#has("Meta")) this.#withCommand.add(key);
    return [...steps, { key, isDown: true }];
  }

  #keyUp(key) {
    if (this.#dropped.delete(key) || !this.#keys.delete(key)) return [];
    this.#withCommand.delete(key);
    return [{ key, isDown: false }];
  }

  #commandDown(key) {
    if (this.#commands.includes(key)) return [];
    this.#commands.push(key);
    return this.#style === "pc" && this.#isDecided ? this.#press(key, this.#role) : [];
  }

  // `isLost` when its release never came: then it isn't a tap.
  #commandUp(key, isLost = false) {
    if (!this.#commands.includes(key)) return [];
    // A lone tap opens Start or the overview. Mac Style sends nothing for it.
    const steps = !isLost && !this.#isDecided && this.#style === "pc" ? this.#decide().steps : [];
    this.#commands = this.#commands.filter((other) => other !== key);
    if (!this.#commands.length) steps.push(...this.#liftWithCommand());
    if (this.#isDecided && this.#style === "pc") steps.push(...this.#release(key, this.#role));
    if (this.#commands.length) return steps;
    for (const one of [...this.#role]) steps.push(...this.#release(one, this.#role));
    this.#isDecided = false;
    return steps;
  }

  #modifierDown(key) {
    if (this.#waitingControl?.key === key) return [];
    if (modifierOf(key) === "Control" && this.#style === "mac" && !this.#waitingControl && !this.#guestModifiers.size) {
      this.#waitingControl = { key, isUsed: false };
      return [];
    }
    return [...this.#sendControl(), ...this.#press(key, this.#modifiers)];
  }

  // A waiting Control let go unused is a tap. Used by a secondary click it is nothing.
  #modifierUp(key) {
    if (this.#waitingControl?.key === key) {
      const { isUsed } = this.#waitingControl;
      this.#waitingControl = null;
      return isUsed ? [] : [{ key, isDown: true }, { key, isDown: false }];
    }
    if (!this.#modifiers.has(key)) return [];
    const steps = modifierOf(key) === "Meta" ? this.#liftWithCommand() : [];
    return [...steps, ...this.#release(key, this.#modifiers)];
  }

  // The modifiers the browser no longer has down go up in the guest, but for `own`, whose event this is.
  #sync(down, own) {
    const isGone = (key) => key !== own && !down.includes(key);
    const steps = this.#commands.filter(isGone).flatMap((key) => this.#commandUp(key, true));
    steps.push(...[...this.#modifiers].filter(isGone).flatMap((key) => this.#release(key, this.#modifiers)));
    if (this.#waitingControl && isGone(this.#waitingControl.key)) this.#waitingControl = null;
    return steps;
  }

  // `event` has type, code, key, repeat and the modifiers' flags of a KeyboardEvent.
  key(event, apple) {
    const { code } = event;
    if (!USAGES.has(code)) return [];
    const isDown = event.type === "keydown";
    const modifier = modifierOf(code);
    const steps = this.#sync(modifiersDown(event), modifier && code);
    // The guest repeats a key it holds itself.
    if (isDown && event.repeat) return steps;
    if (code === "CapsLock") {
      // A Mac's browser tells each change of Caps Lock as a key down or up, another one a press as its key down.
      if (!isDown && !apple) return steps;
      return [...steps, ...this.#sendControl(), { key: code, isDown: true }, { key: code, isDown: false }];
    }
    if (modifier === "Meta" && this.#style) return [...steps, ...(isDown ? this.#commandDown(code) : this.#commandUp(code))];
    if (modifier) return [...steps, ...(isDown ? this.#modifierDown(code) : this.#modifierUp(code))];
    const typed = [...(event.key ?? "")].length === 1 ? event.key : null;
    return [...steps, ...(isDown ? this.#keyDown(code, typed) : this.#keyUp(code))];
  }

  // Before a press or a scroll.
  pointer(event) {
    return [...this.#sync(modifiersDown(event), null), ...this.#sendControl(), ...this.#decide().steps];
  }

  // In Mac Style a press with Control alone is the secondary button's, and that Control isn't the guest's.
  isSecondary(event) {
    const only = event.ctrlKey && !event.shiftKey && !event.altKey && !event.metaKey;
    const isIt = this.#style === "mac" && only && !this.#commands.length && !this.#guestModifiers.size;
    if (isIt && this.#waitingControl) this.#waitingControl.isUsed = true;
    return isIt;
  }

  // The view lost the keyboard: everything the guest has down goes up.
  letGo() {
    const keys = [...this.#keys, ...this.#guestModifiers];
    [this.#commands, this.#isDecided, this.#waitingControl] = [[], false, null];
    for (const set of [this.#role, this.#modifiers, this.#keys, this.#withCommand, this.#dropped]) set.clear();
    return keys.map((key) => ({ key, isDown: false }));
  }
}
