import { ACTIONS, perform } from "./actions.js";
import { all, get } from "./api.js";
import { button, el, problemText, say, sentence, show } from "./dom.js";
import { follow, latest } from "./events.js";
import { typing } from "./input-window.js";
import { KeyRouter, USAGES, isApple, shortcutStyle } from "./keys.js";
import { actionMenu, isWaiting, offers, stateOf } from "./machines.js";
import { Screen, canShow } from "./screen.js";
import { needsSignIn, noPicture } from "./screen-words.js";
import { Sound, canPlay } from "./sound.js";
import { Touches } from "./touch.js";

// A wheel's step in 1/120 of a notch: browsers give 100 pixels or 3 lines for one.
const NOTCH = [1.2, 40, 120];
const POWER = ["start", "resume", "startFromDisk", "suspend", "restart", "shutDown", "forceStop"];
const SESSION = ["takeControl", "returnControl", "endSession", "undoSession", "signIn"];

const back = () => el("p", {}, el("a", { href: "/", text: "Machines" }));

export async function viewer(id) {
  const path = `/v1/machines/${encodeURIComponent(id)}`;
  let details = await get(path);
  const machine = () => details.summary;
  if (!canShow()) {
    return show(machine().name, el("h1", { text: machine().name }),
      el("p", { text: "This browser can't show a machine's screen, because it has no WebCodecs. Safari, Chrome and Edge have it, and Firefox on a computer. Everything else on this page works." }),
      back());
  }

  const canvas = el("canvas", { role: "img", "aria-label": `The screen of ${machine().name}` });
  const pointer = el("img", { class: "pointer", alt: "", hidden: true });
  const arrow = el("div", { class: "arrow", hidden: true });
  const note = el("div", { class: "note", role: "status" });
  const stage = el("div", { class: "stage", tabindex: "0", role: "application", "aria-label": `${machine().name}. What you type goes to the machine while you have control.` },
    canvas, arrow, pointer, note);
  const driver = el("p", { class: "driver", role: "status" });
  const asks = el("a", { class: "button primary", href: "/", hidden: true });
  const control = button("Take Control", () => run(control.dataset.kind), { class: "primary", hidden: true });
  const menuPlace = el("span");
  const combinations = el("select", { "aria-label": "Send Keys" });
  const displayMenu = el("select", { "aria-label": "Display", hidden: true });
  const typed = el("input", {
    type: "text", placeholder: "Type here, then Return", "aria-label": "Text to send", autocapitalize: "off",
    autocomplete: "off", spellcheck: "false", enterkeyhint: "send",
  });
  const soundButton = button("Sound", () => {
    const isOn = soundButton.getAttribute("aria-pressed") !== "true";
    soundButton.setAttribute("aria-pressed", isOn);
    screen.setSound(isOn ? new Sound() : null);
  }, { "aria-pressed": "false", hidden: !canPlay() });
  const fullButton = button("Full Screen", async () => {
    await stage.requestFullscreen();
    // Only Chrome and Edge give a page Escape, Command-Tab and the like.
    await navigator.keyboard?.lock?.().catch(() => {});
  }, { hidden: !document.fullscreenEnabled });
  const toolbar = el("div", { class: "toolbar", role: "toolbar", "aria-label": "Machine" },
    el("a", { class: "button", href: "/", text: "Done" }), asks, control, menuPlace, combinations, displayMenu, soundButton,
    fullButton, typed, driver);
  show(machine().name, toolbar, stage);
  document.getElementById("main").className = "viewer";

  const screen = new Screen(id, canvas, () => draw());
  const apple = isApple();
  const router = new KeyRouter(shortcutStyle(machine().system, apple), machine().system);
  let zoom = { scale: 1, x: 0, y: 0 };
  let isTouched = false;
  let busy = null;

  async function run(kind) {
    if (busy) return;
    busy = kind;
    // Control goes back before the agent goes on: nothing the person did lands under it.
    if (kind === "returnControl") screen.stopInput();
    draw();
    say(kind === "takeControl" ? "" : ACTIONS[kind].title.replace("…", ""));
    try {
      const isDone = await perform(kind, machine());
      say("");
      if (isDone && ["start", "resume", "startFromDisk"].includes(kind)) screen.start();
    } catch (problem) {
      if (kind === "returnControl") screen.resumeInput();
      say(sentence(problem));
    }
    busy = null;
    await read();
  }

  const read = latest(async () => {
    try {
      details = await get(path);
      offer();
      draw();
    } catch (problem) {
      if (problem.code !== "noSuchMachine") return;
      stop();
      show("Machine", el("h1", { text: "This machine isn't listed" }), problemText(problem), back());
    }
  });
  const readQuestions = latest(async () => {
    const waiting = (await all("/v1/questions").catch(() => [])).filter(isWaiting);
    asks.hidden = !waiting.length;
    asks.textContent = waiting.length > 1 ? `${waiting.length} Questions` : "Question";
    if (waiting.length) asks.href = waiting.length > 1 ? "/" : `/approve/${encodeURIComponent(waiting[0].question.id)}`;
  });

  // The menus are made again only when what they offer changed, so an open one stays as it is.
  let offered = "";
  function offer() {
    const now = JSON.stringify([machine().actions, details.keyCombinations]);
    if (now === offered) return;
    offered = now;
    menuPlace.replaceChildren(actionMenu(machine(), [...POWER, ...SESSION], run));
    combinations.replaceChildren(el("option", { value: "", text: "Send Keys" }),
      ...details.keyCombinations.map(({ title }, index) => el("option", { value: index, text: title })));
  }

  // MARK: - What is on the screen

  let displaysShown = "";
  function draw() {
    const { agent, name } = machine();
    const kind = agent && ["takeControl", "returnControl"].find((one) => offers(machine(), one));
    control.hidden = !kind;
    control.disabled = !!busy;
    if (kind) {
      control.textContent = ACTIONS[kind].title;
      control.dataset.kind = kind;
    }
    driver.textContent = agent ? agent.isPaused ? `You have control. “${agent.name}” is paused.`
      : `“${agent.name}” uses this machine. Take control to use it yourself.` : "";
    combinations.disabled = !screen.takesInput;
    const displays = JSON.stringify([screen.displays, screen.displayID]);
    if (displays !== displaysShown) {
      displaysShown = displays;
      displayMenu.hidden = screen.displays.length < 2;
      displayMenu.replaceChildren(...screen.displays.map(({ id, width, height }, index) =>
        el("option", { value: id, text: `Display ${index + 1}, ${width} x ${height}`, selected: id === screen.displayID })));
    }
    place();
    explain(name);
  }

  // The canvas fits the stage, and the fingers may have made it larger.
  function place() {
    const { width, height } = canvas;
    const [w, h] = [stage.clientWidth, stage.clientHeight];
    const fit = Math.min(w / width, h / height) * zoom.scale;
    const [cw, ch] = [width * fit, height * fit];
    const keep = (offset, side, whole) => (side <= whole ? (whole - side) / 2 : Math.min(0, Math.max(whole - side, offset)));
    [zoom.x, zoom.y] = [keep(zoom.x, cw, w), keep(zoom.y, ch, h)];
    Object.assign(canvas.style, { width: `${cw}px`, height: `${ch}px`, transform: `translate(${zoom.x}px, ${zoom.y}px)` });
    const { display, pointer: at, hasControl } = screen;
    const { look } = at;
    const isImage = typeof look === "object";
    // The person's own cursor shows where it is, but for a finger or the machine's own shape.
    const usesCursor = hasControl && !isTouched && look === "own";
    stage.style.cursor = hasControl && !usesCursor ? "none" : "default";
    const isHidden = !display || !screen.hasPicture || look === "hidden" || look === "inPicture";
    pointer.hidden = isHidden || !isImage;
    arrow.hidden = isHidden || isImage || usesCursor;
    if (!display) return;
    const scale = cw / display.width;
    const [x, y] = [zoom.x + (at.x + 0.5) * scale, zoom.y + (at.y + 0.5) * (ch / display.height)];
    arrow.style.transform = `translate(${x}px, ${y}px)`;
    if (!isImage) return;
    if (pointer.src !== look.address) pointer.src = look.address;
    pointer.style.transform = `translate(${x}px, ${y}px) scale(${scale}) translate(${-look.hotX}px, ${-look.hotY}px)`;
  }

  let explained = "";
  function explain(name) {
    const isOff = !["running", "paused", "starting"].includes(machine().state);
    let [title, detail, actions] = ["", "", []];
    if (screen.phase === "ended") {
      title = isOff ? `“${name}” is ${stateOf(machine()).toLowerCase()}.` : screen.problem?.message ?? "The view ended.";
      detail = isOff ? "" : screen.problem?.detail ?? "";
      const start = ["resume", "start"].find((kind) => offers(machine(), kind));
      actions = isOff ? start ? [start] : [] : ["open"];
    } else if (screen.phase !== "live") {
      title = screen.phase === "waiting" ? "Connecting again…" : "Connecting…";
    } else if (screen.isStalled) {
      title = "Your Mac isn't answering. The picture is old.";
    } else if (screen.noPicture) {
      [title, detail] = noPicture(screen.noPicture, name);
      if (needsSignIn(screen.noPicture) && offers(machine(), "signIn")) actions = ["signIn"];
    } else if (screen.didLoseInput) {
      title = "Your last input may not have reached the machine.";
      actions = ["seen"];
    } else if (!screen.hasPicture) title = "Waiting for the picture…";
    const now = JSON.stringify([title, detail, actions, busy]);
    if (now === explained) return;
    explained = now;
    const pressed = { open: ["Open Again", () => screen.start()], seen: ["OK", () => { screen.didLoseInput = false; draw(); }] };
    note.hidden = !title;
    stage.classList.toggle("old", !!title && !screen.didLoseInput);
    note.replaceChildren(el("strong", { text: title }), detail ? el("span", { text: detail }) : "",
      ...actions.map((kind) => (pressed[kind] ? button(...pressed[kind]) : button(ACTIONS[kind].title, () => run(kind), { disabled: !!busy }))));
  }

  // MARK: - What the person does

  const spot = (x, y) => {
    const box = canvas.getBoundingClientRect();
    return [((x - box.left) / box.width) * screen.display.width, ((y - box.top) / box.height) * screen.display.height];
  };
  const sendKeys = (steps, time) => { for (const { key, isDown } of steps) screen.key(USAGES.get(key), isDown, time); };
  const isStage = (event) => screen.display && !note.contains(event.target);

  function onKey(event) {
    if (event.isComposing || !screen.takesInput || event.target !== stage) return;
    event.preventDefault();
    sendKeys(router.key(event, apple), event.timeStamp);
  }
  stage.addEventListener("keydown", onKey);
  stage.addEventListener("keyup", onKey);

  // The bits of MouseEvent.buttons are the wire's.
  let isSecondary = false;
  const buttonsOf = (event) => (isSecondary && event.buttons & 1 ? (event.buttons & ~1) | 2 : event.buttons) & 31;
  const touches = new Touches({
    press: (x, y, time) => { screen.move(...spot(x, y), time); screen.setButtons(1, time); },
    move: (x, y, time) => screen.move(...spot(x, y), time),
    release: (time) => screen.setButtons(0, time),
    click: (x, y, time) => { screen.move(...spot(x, y), time); screen.setButtons(1, time); screen.setButtons(0, time); },
    secondary: (x, y, time) => { screen.move(...spot(x, y), time); screen.setButtons(2, time); screen.setButtons(0, time); },
    zoom({ x, y, by, dx, dy }, time) {
      const scale = Math.min(6, Math.max(1, zoom.scale * by));
      if (scale === 1 && Math.abs(by - 1) < 0.02) return screen.scroll(-dx * 3, -dy * 3, time);
      const box = stage.getBoundingClientRect();
      const [px, py, by2] = [x - box.left, y - box.top, scale / zoom.scale];
      zoom = { scale, x: px - (px - zoom.x) * by2 + dx, y: py - (py - zoom.y) * by2 + dy };
      place();
    },
  });

  stage.addEventListener("pointerdown", (event) => {
    if (!isStage(event)) return;
    stage.focus({ preventScroll: true });
    event.preventDefault();
    stage.setPointerCapture(event.pointerId);
    isTouched = event.pointerType === "touch";
    if (isTouched) return touches.down(event.pointerId, event.clientX, event.clientY, event.timeStamp);
    isSecondary = event.button === 0 && router.isSecondary(event);
    if (!isSecondary) sendKeys(router.pointer(event), event.timeStamp);
    screen.move(...spot(event.clientX, event.clientY), event.timeStamp);
    screen.setButtons(buttonsOf(event), event.timeStamp);
  });
  stage.addEventListener("pointermove", (event) => {
    if (!isStage(event)) return;
    isTouched = event.pointerType === "touch";
    if (isTouched) return touches.move(event.pointerId, event.clientX, event.clientY, event.timeStamp);
    screen.move(...spot(event.clientX, event.clientY), event.timeStamp);
    // A second button of a mouse comes as a move.
    screen.setButtons(buttonsOf(event), event.timeStamp);
  });
  stage.addEventListener("pointerup", (event) => {
    if (!screen.display) return;
    if (event.pointerType === "touch") return touches.up(event.pointerId, event.timeStamp);
    screen.setButtons(buttonsOf(event), event.timeStamp);
  });
  stage.addEventListener("pointercancel", (event) => {
    if (event.pointerType === "touch") return touches.cancel(event.timeStamp);
    screen.setButtons(0, event.timeStamp);
  });
  stage.addEventListener("contextmenu", (event) => event.preventDefault());

  let rest = [0, 0];
  stage.addEventListener("wheel", (event) => {
    if (!isStage(event)) return;
    event.preventDefault();
    sendKeys(router.pointer(event), event.timeStamp);
    const notch = NOTCH[event.deltaMode] ?? 1;
    rest = [rest[0] + event.deltaX * notch, rest[1] + event.deltaY * notch];
    const whole = rest.map(Math.trunc);
    rest = rest.map((step, index) => step - whole[index]);
    screen.scroll(...whole, event.timeStamp);
  }, { passive: false });

  const letGo = () => {
    router.letGo();
    screen.letGo();
  };
  stage.addEventListener("blur", letGo);
  globalThis.addEventListener("blur", letGo);
  typed.addEventListener("keydown", (event) => {
    if (event.key !== "Enter" || event.isComposing) return;
    event.preventDefault();
    if (!screen.takesInput) return;
    // Return alone is the key.
    screen.type(typing(typed.value || "\n"), event.timeStamp);
    typed.value = "";
  });
  combinations.addEventListener("change", (event) => {
    const chosen = details.keyCombinations[combinations.value];
    combinations.value = "";
    if (chosen) screen.press(chosen.usages, event.timeStamp);
  });
  displayMenu.addEventListener("change", () => screen.showDisplay(Number(displayMenu.value)));

  // MARK: - Life

  let resizing = null;
  const size = () => {
    const ratio = globalThis.devicePixelRatio || 1;
    screen.setSize(document.hidden ? null : { width: stage.clientWidth * ratio, height: stage.clientHeight * ratio });
  };
  new ResizeObserver(() => {
    place();
    clearTimeout(resizing);
    resizing = setTimeout(size, 200);
  }).observe(stage);
  document.addEventListener("visibilitychange", () => {
    if (document.hidden) letGo();
    size();
    if (!document.hidden && screen.phase === "waiting") screen.start();
  });
  globalThis.addEventListener("online", () => screen.phase === "waiting" && screen.start());
  // A page the browser keeps for Back has no socket anymore.
  globalThis.addEventListener("pagehide", () => stop());
  globalThis.addEventListener("pageshow", (event) => event.persisted && location.reload());

  const unfollow = follow({
    caughtUp: () => { read(); readQuestions(); },
    changed: (name, { machineId }) => {
      if (name === "questionChanged") readQuestions();
      else if (machineId === id) read();
    },
  });
  function stop() {
    unfollow();
    screen.end();
  }
  offer();
  size();
  screen.start();
  stage.focus({ preventScroll: true });
}
