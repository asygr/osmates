import { get, post } from "./api.js";
import { button, el, problemText, show } from "./dom.js";
import { follow, latest } from "./events.js";
import { time } from "./actions.js";

export const isWaiting = (entry) => !entry.closing && Date.parse(entry.question.expiresAt) > Date.now();

const list = (items) => new Intl.ListFormat("en").format(items);
const fileName = (path) => path.split("/").filter(Boolean).at(-1) ?? path;

function agentOf({ name, identity, signer, device }) {
  const program = {
    signed: signer ? `“${name}” by ${signer}` : `“${name}”`, adHoc: `“${name}” (unverified)`, unsigned: `“${name}” (unverified)`,
    unidentified: "an unidentified program", guest: name, remote: `token “${name}”`,
  }[identity] ?? `“${name}”`;
  return device ? `${program} on “${device}”` : program;
}

const use = "It can see the screen, type, run programs, change files inside, and start or stop it.";

function portsOf({ transport, macPort, guestAddress, guestPort }) {
  const address = !guestAddress || guestAddress === "localhost" ? "" : guestAddress.includes(":") ? `[${guestAddress}]:` : `${guestAddress}:`;
  return `${macPort}${transport === "udp" ? " (udp)" : ""} → ${address}${guestPort}`;
}

// The sentences of the Mac's own panel, by kind.
const kinds = {
  newMachines: (agent) => [`Let ${agent} make virtual machines?`, "It can use the machines it makes without asking again."],
  machine: (agent, { machineName, machine: { shares } }) => [`Let ${agent} use “${machineName}”?`, shares.length
    ? `${use} It also reaches the folders of your Mac the machine shares: ${list(shares.map(({ folder, isReadOnly }) => folder + (isReadOnly ? " (read-only)" : "")))}.`
    : use],
  folder: (agent, { folder: { path, access }, durations }) => [`Let ${agent} copy files ${access} “${fileName(path)}”?`,
    durations.every((duration) => duration === "once") ? path : `${path}, for every machine it uses.`],
  file: (agent, { file: { path, access } }) => [access === "into" ? `Let ${agent} write “${fileName(path)}” on your Mac?`
    : `Let ${agent} copy “${fileName(path)}” from your Mac?`, path],
  forward: (agent, { machineName, forward: { forwards } }) => [forwards.length === 1
    ? `Let ${agent} forward port ${forwards[0].macPort} of your Mac to “${machineName}”?`
    : `Let ${agent} forward ${forwards.length} ports of your Mac to “${machineName}”?`,
    `Programs on your Mac will reach the machine there: ${list(forwards.map(portsOf))}.`],
  destination: (agent, { machineName, destination: { rule, reason } }) => [`Let ${agent} connect “${machineName}” to ${rule}?`,
    `Its reason: “${reason}”`],
  usb: (agent, { machineName, usb: { name } }) => [`Let ${agent} attach “${name}” to “${machineName}”?`,
    "Your Mac can’t use the device until it is detached."],
  deleteMachine: (agent, { machineName, deleteMachine: { snapshotCount } }) => [`Delete “${machineName}”?`, snapshotCount
    ? `${agent} asks. Its disk and every snapshot (${snapshotCount}) are deleted too, and this can’t be undone.`
    : `${agent} asks. Its disk is deleted too, and this can’t be undone.`],
};

const durations = { once: "This Time", session: "This Session", "24h": "24 Hours", always: "Always" };

// Of the durations of a question, those this page has words for.
const offered = (question) => question.durations.filter((duration) => Object.hasOwn(durations, duration));

// Whether this page can show everything an Allow gives. It knows no member that would be named in `critical`.
export const canAllow = (question) => {
  const { kind, critical, [kind]: details } = question;
  return Object.hasOwn(kinds, kind) && (kind === "newMachines" || !!details)
    && ["from", "into", undefined].includes(details?.access) && !critical?.length && offered(question).length > 0;
};

// The title and the detail, in the Mac's words where this page has none.
export const wordsOf = (question) =>
  canAllow(question) ? kinds[question.kind](agentOf(question.agent), question) : [question.title, question.summary];

const closings = {
  allowed: "Allowed", denied: "Not allowed", expired: "Expired", withdrawn: "No longer asked", replaced: "Asked anew",
};

export async function question(id) {
  const path = `/v1/questions/${encodeURIComponent(id)}`;
  const back = el("p", {}, el("a", { href: "/", text: "Machines" }));
  let entry = await get(path);

  const { question, digest } = entry;
  const [title, detail] = wordsOf(question);

  function closed() {
    const { reason, by } = entry.closing ?? { reason: "expired" };
    show(title, el("h1", { text: title }),
      el("p", { text: `${closings[reason] ?? "Closed"}${by ? ` from ${by}` : ""}.` }), back);
  }
  if (!isWaiting(entry)) return closed();

  const status = el("div", { role: "status" });
  const lasting = el("select", { id: "duration" },
    ...offered(question).map((duration) => el("option", { value: duration, text: durations[duration] })));
  const isDeletion = question.kind === "deleteMachine";
  const allow = isDeletion ? "Delete" : lasting.length === 1 && lasting.value === "once" ? "Allow Once" : "Allow";
  const buttons = [];
  // Every Allow of a browser goes with the passkey.
  const answer = (isAllowed) => async () => {
    for (const one of buttons) one.disabled = true;
    status.replaceChildren();
    const decision = isAllowed ? { isAllowed, duration: lasting.value } : { isAllowed };
    try {
      entry = await post(`${path}/${isAllowed ? "confirmed-answer" : "answer"}`, { digest, decision });
      stop();
      closed();
    } catch (problem) {
      if (["questionClosed", "questionExpired", "questionChanged"].includes(problem.code)) read();
      status.replaceChildren(problemText(problem));
      for (const one of buttons) one.disabled = false;
    }
  };
  buttons.push(button(isDeletion ? "Keep" : "Don’t Allow", answer(false)));
  if (canAllow(question)) buttons.push(button(allow, answer(true), { class: isDeletion ? "destructive" : "primary" }));

  show(title, el("h1", { text: title }), el("p", { text: detail }),
    question.agent.reportedName && el("p", { class: "detail", text: `Calls itself “${question.agent.reportedName}”.` }),
    canAllow(question) ? lasting.length > 1 && el("p", {}, el("label", { for: "duration", text: "Allow for" }), " ", lasting)
      : el("p", { text: "This page can’t show all of what it asks. Answer on your Mac to allow it." }),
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
