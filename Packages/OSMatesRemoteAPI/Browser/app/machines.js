import { ACTIONS, perform } from "./actions.js";
import { all, get } from "./api.js";
import { button, el, problemText, say, sentence, show } from "./dom.js";
import { follow, latest } from "./events.js";
import { notifications } from "./notifications.js";

const states = {
  starting: "Starting", waitingToStart: "Waiting to Start", running: "Running", paused: "Paused", stopping: "Stopping",
  off: "Off", failed: "Failed", suspended: "Suspended", offline: "Offline",
};
export const stateOf = (machine) => machine.stateTitle ?? states[machine.state] ?? machine.state;
export const offers = (machine, kind) => machine.actions.some((one) => one.kind === kind && one.isAvailable);
export const isWaiting = (entry) => !entry.closing && Date.parse(entry.question.expiresAt) > Date.now();

// A menu of what the machine can do now.
export function actionMenu(machine, kinds, run) {
  const offered = kinds.filter((kind) => offers(machine, kind));
  const menu = el("select", { "aria-label": `Actions for ${machine.name}`, disabled: !offered.length },
    el("option", { value: "", text: "Actions" }),
    ...offered.map((kind) => el("option", { value: kind, text: ACTIONS[kind].title })));
  menu.addEventListener("change", () => {
    const kind = menu.value;
    menu.value = "";
    if (kind) run(kind);
  });
  return menu;
}

function row(machine, run) {
  const canStart = ["start", "resume"].find((kind) => offers(machine, kind));
  const canOpen = offers(machine, "open");
  const others = Object.keys(ACTIONS).filter((kind) => kind !== canStart);
  const details = [
    stateOf(machine), machine.systemTitle, machine.agent && `${machine.agent.name} ${machine.agent.isPaused ? "is paused" : "uses it"}`,
    machine.place?.title,
  ];
  return el("li", {},
    el("div", {}, el("strong", { text: machine.name }), el("div", { class: "detail", text: details.filter(Boolean).join(", ") }),
      machine.stateProblem && el("div", { class: "detail", text: machine.stateProblem.title })),
    el("div", { class: "actions" },
      canOpen && el("a", { class: "button primary", href: `/view/${encodeURIComponent(machine.id)}`, text: "Open", "aria-label": `Open ${machine.name}` }) || null,
      canStart ? button(ACTIONS[canStart].title, () => run(canStart), { "aria-label": `${ACTIONS[canStart].title} ${machine.name}` }) : null,
      actionMenu(machine, others, run)));
}

export async function machines() {
  const mac = await get("/v1/mac");
  const [problem, asks, list] = [el("div"), el("section"), el("section")];
  show(mac.name, el("h1", { text: mac.name }), asks, el("h2", { text: "Machines" }), problem, list, notifications(mac));

  // What the person has open or has the focus on stays while nothing in it changed.
  let shown = "", asked = "";
  const readMachines = latest(async () => {
    try {
      const found = (await all("/v1/machines")).filter((machine) => !machine.isTemplate);
      problem.replaceChildren();
      if (JSON.stringify(found) === shown) return;
      shown = JSON.stringify(found);
      const run = (machine) => async (kind) => {
        say(`${ACTIONS[kind].title.replace("…", "")}: ${machine.name}`);
        try {
          await perform(kind, machine);
          say("");
        } catch (error) {
          say(sentence(error));
        }
        readMachines();
      };
      list.replaceChildren(found.length ? el("ul", {}, ...found.map((machine) => row(machine, run(machine))))
        : el("p", { text: "No machines yet. Make one in OSMates on the Mac." }));
    } catch (error) {
      problem.replaceChildren(problemText(error));
    }
  });
  const readQuestions = latest(async () => {
    try {
      const waiting = (await all("/v1/questions")).filter(isWaiting);
      if (JSON.stringify(waiting) === asked) return;
      asked = JSON.stringify(waiting);
      asks.replaceChildren(...(waiting.length ? [el("h2", { text: "Questions" }), el("ul", {}, ...waiting.map(({ question }) =>
        el("li", {}, el("div", {}, el("strong", { text: question.title }), el("div", { class: "detail", text: question.agent.name })),
          el("a", { class: "button primary", href: `/approve/${encodeURIComponent(question.id)}`, text: "Answer" }))))] : []));
    } catch (error) {
      problem.replaceChildren(problemText(error));
    }
  });
  follow({
    caughtUp: () => { readMachines(); readQuestions(); },
    changed: (name) => {
      if (name === "questionChanged") readQuestions();
      else readMachines();
    },
  });
  await Promise.all([readMachines(), readQuestions()]);
}
