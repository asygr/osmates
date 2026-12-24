import { finished, get, post } from "./api.js";
import { ask } from "./dom.js";

// What the page does with a machine, in the Mac app's words and order. The Mac says which it offers.
export const ACTIONS = {
  start: { title: "Start", path: "start" },
  startFromDisk: { title: "Start from Disk…", path: "start-from-disk" },
  resume: { title: "Resume", path: "resume", isSafe: true },
  suspend: { title: "Suspend", path: "suspend" },
  restart: { title: "Restart", path: "restart" },
  shutDown: { title: "Shut Down", path: "shut-down" },
  forceStop: { title: "Force Stop…", path: "force-stop" },
  signIn: { title: "Sign In", path: "sign-in" },
  takeControl: { title: "Take Control", path: "agent/pause", isSafe: true },
  returnControl: { title: "Resume Agent", path: "agent/resume", isSafe: true },
  endSession: { title: "End Agent Session", path: "agent/end", isSafe: true },
  undoSession: { title: "Undo Agent Session…", path: "agent/undo" },
};

const stopped = {
  breaksShutdown: "It is shutting down now, and stopping it here can damage its disk.",
  breaksUpdate: "It is installing an update, and stopping it here can damage its system.",
};

const saved = {
  disk: "OSMates saves the disk first. Unsaved work in open apps is lost.",
  diskAndMemory: "OSMates saves the machine as it is first.",
  nothing: "Nothing is saved first.",
};

export const time = (text) => new Date(text).toLocaleString("en", { dateStyle: "medium", timeStyle: "short" });

export function undoWords(name, undo) {
  return [
    `The disks of “${name}” return to ${time(undo.returnsTo)}. Changes since then are lost, yours included.`,
    undo.turnsOff && "It’s turned off without shutting down, and writes to shared folders it hadn’t finished are lost too.",
    undo.copiedFiles && "Files the agent copied to the Mac stay there.",
    saved[undo.savesFirst] ?? "",
  ];
}

// False when the person said no.
export async function perform(kind, machine) {
  const { path, isSafe } = ACTIONS[kind];
  const base = `/v1/machines/${encodeURIComponent(machine.id)}/`;
  let body;
  if (kind === "forceStop") {
    const { forceStopWarning } = await get(`/v1/machines/${encodeURIComponent(machine.id)}`);
    const words = stopped[forceStopWarning] ?? "Unsaved work in it is lost.";
    if (!await ask(`Stop “${machine.name}” by force?`, [words], "Force Stop")) return false;
  }
  if (kind === "startFromDisk") {
    const words = "What it had open when it was suspended is lost.";
    if (!await ask(`Start “${machine.name}” from its disk?`, [words], "Start from Disk")) return false;
  }
  if (kind === "undoSession") {
    const undo = await get(base + path);
    if (!await ask(`Undo the session of “${undo.agent}”?`, undoWords(machine.name, undo), "Undo Session")) return false;
    body = { snapshotId: undo.snapshotId };
  }
  const answer = await post(base + path, body, !isSafe);
  // Of an operation that goes on.
  if (answer?.state === "running" && answer.kind) await finished(answer);
  return true;
}
