import { get, post } from "./api.js";
import { button, el, problemText, show } from "./dom.js";
import { follow, latest } from "./events.js";
import { time } from "./actions.js";
import { isWaiting } from "./machines.js";

const kinds = ["useMachine", "useAgain", "createMachines", "copyFile", "readFile", "deleteMachine", "forwardPorts", "reachAddress"];

// Whether this page can show everything an Allow gives. It knows no member that would be named in `critical`.
export const canAllow = (question) => kinds.includes(question.kind) && !question.critical?.length;

const sorted = (scopes) => [...(scopes ?? [])].sort().join();
export const means = (one, other) => !!one && one.isAllowed === other.isAllowed && one.duration === other.duration
  && sorted(one.scopes) === sorted(other.scopes);

const identities = {
  adHoc: "Not signed by a known developer.", unsigned: "Not signed.", unidentified: "The Mac couldn't check who made it.",
  guest: "Runs in a machine.", remote: "Runs on another Mac.",
};

const wordsOf = (words) => el("p", {}, ...(words ?? []).map(({ text, quotes }) =>
  quotes ? el("q", { class: "quoted", title: quotes === "agent" ? "The agent's words" : "The machine's words", text }) : text));

function choices(name, title, items) {
  return el("fieldset", {}, el("legend", { text: title }), ...items.map(({ value, text, type, isOn, isFixed }, index) =>
    el("label", { for: `${name}-${index}` },
      el("input", { id: `${name}-${index}`, type, name, value, checked: isOn, disabled: isFixed }), " ", text)));
}

function asker(agent) {
  const from = agent.signer ? `Signed by ${agent.signer}.` : identities[agent.identity];
  return [agent.reportedName && `It calls itself “${agent.reportedName}”.`, from, agent.device && `On ${agent.device}.`]
    .filter(Boolean).join(" ");
}

const closings = {
  allowed: "Allowed", denied: "Not allowed", expired: "Expired", withdrawn: "No longer asked", replaced: "Asked anew",
};

export async function question(id) {
  const path = `/v1/questions/${encodeURIComponent(id)}`;
  const back = el("p", {}, el("a", { href: "/", text: "Machines" }));
  let entry = await get(path);

  function closed() {
    const { reason, by } = entry.closing ?? { reason: "expired" };
    show(entry.question.title, el("h1", { text: entry.question.title }),
      el("p", { text: `${closings[reason] ?? "Closed"}${by ? ` from ${by}` : ""}.` }), back);
  }
  if (!isWaiting(entry)) return closed();

  const { question, digest } = entry;
  const access = question.useMachine ?? question.createMachines;
  const status = el("div", { role: "status" });
  const scopes = access ? [
    ...access.needed.map(({ scope, title }) => ({ value: scope, text: title, type: "checkbox", isOn: true, isFixed: true })),
    ...access.offered.map(({ scope, title }) => ({ value: scope, text: title, type: "checkbox" })),
  ] : [];
  const durations = (question.durations ?? []).map(({ duration, title }) => ({ value: duration, text: title, type: "radio" }));
  if (question.kind === "copyFile" && durations.length) durations.unshift({ value: "", text: "This time only", type: "radio" });
  if (durations.length) durations[0].isOn = true;
  const form = el("form", {}, scopes.length ? choices("scopes", "It may", scopes) : null,
    durations.length ? choices("duration", "For how long", durations) : null);

  function allowed() {
    const decision = { isAllowed: true };
    if (access) decision.scopes = [...form.querySelectorAll("[name=scopes]:checked")].map((one) => one.value);
    const duration = form.querySelector("[name=duration]:checked")?.value;
    if (duration) decision.duration = duration;
    return decision;
  }
  const buttons = [];
  const answer = (decide) => async () => {
    for (const one of buttons) one.disabled = true;
    status.replaceChildren();
    const decision = decide();
    // The one Allow the Mac takes without the passkey.
    const isShort = !decision.isAllowed || means(question.quickAllow, decision);
    try {
      entry = await post(`${path}/${isShort ? "answer" : "confirmed-answer"}`, { digest, decision });
      stop();
      closed();
    } catch (problem) {
      if (["questionClosed", "questionExpired", "questionChanged"].includes(problem.code)) read();
      status.replaceChildren(problemText(problem));
      for (const one of buttons) one.disabled = false;
    }
  };
  buttons.push(button("Don't Allow", answer(() => ({ isAllowed: false }))));
  if (canAllow(question)) buttons.push(button("Allow", answer(allowed), { class: "primary" }));

  const details = question.copyFile ? [["From", question.copyFile.direction === "toMac" ? question.copyFile.guestPath : question.copyFile.macPath],
    ["To", question.copyFile.direction === "toMac" ? question.copyFile.macPath : question.copyFile.guestPath], ["Folder", question.copyFile.folder]]
    : question.reachAddress ? [["Address", question.reachAddress.destination], ["Ports", question.reachAddress.ports]]
      : question.readFile ? [["File", question.readFile.path]] : [];
  show(question.title, el("h1", { text: question.title }),
    el("p", {}, el("strong", { text: question.agent.name }), " ", el("span", { class: "detail", text: asker(question.agent) })),
    question.machineName && el("p", { text: `Machine: ${question.machineName}` }), wordsOf(question.summary),
    el("dl", {}, ...details.filter(([, value]) => value).flatMap(([name, value]) => [el("dt", { text: name }), el("dd", { text: value })])),
    ...(access?.shares ?? []).map((share) => el("p", { class: "detail", text: `Folder ${share.folder}${share.isReadOnly ? ", read only" : ""}` })),
    canAllow(question) ? form : el("p", { text: "This page can't show all of what it asks. Answer on your Mac to allow it." }),
    el("p", { class: "detail", text: `Asked ${time(question.askedAt)}. It ends ${time(question.expiresAt)}.` }),
    el("div", { class: "actions" }, ...buttons), status, back);

  const read = latest(async () => {
    entry = await get(path).catch(() => entry);
    if (!isWaiting(entry)) {
      stop();
      closed();
    }
  });
  const stop = follow({ caughtUp: read, changed: (name, { questionId }) => name === "questionChanged" && questionId === id && read() });
}
