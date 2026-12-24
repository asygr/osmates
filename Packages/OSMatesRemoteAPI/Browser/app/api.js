import { confirming } from "./passkeys.js";

// A refusal in the Mac's words (RFC 9457), or no answer at all.
export class Problem extends Error {
  constructor({ title, detail, code, status, confirmation, words }) {
    super(title ?? "Your Mac didn't answer.");
    Object.assign(this, { detail, code, status, confirmation, words });
  }
}

export const signedOut = new EventTarget();

async function send(method, path, init) {
  let response;
  try {
    response = await fetch(path, { method, cache: "no-store", credentials: "same-origin", redirect: "error", ...init });
  } catch (error) {
    if (error.name === "AbortError") throw error;
    throw new Problem({ detail: "Check that this device is in the tailnet and that the Mac is awake.", code: "offline" });
  }
  if (response.status === 204) return null;
  const isJSON = /^application\/(problem\+)?json/.test(response.headers.get("Content-Type") ?? "");
  const answer = isJSON ? await response.json().catch(() => null) : null;
  if (response.ok && answer) return answer;
  const problem = new Problem({ ...answer, status: response.status });
  if (problem.code === "signInNeeded") signedOut.dispatchEvent(new Event("signedout"));
  throw problem;
}

// `once` gives the request a key, so that a second copy of it does nothing. When the Mac wants the passkey first, the
// same request goes again, byte for byte.
export async function call(method, path, { body, once = false, signal } = {}) {
  const headers = {};
  if (body !== undefined) headers["Content-Type"] = "application/json";
  if (once) headers["Idempotency-Key"] = `"${crypto.randomUUID()}"`;
  const init = { headers, body: body === undefined ? undefined : JSON.stringify(body), signal };
  try {
    return await send(method, path, init);
  } catch (problem) {
    if (problem.code !== "confirmationRequired" || !problem.confirmation) throw problem;
    const { ticket, publicKey } = problem.confirmation;
    const credential = await confirming(publicKey);
    await send("POST", "/v1/confirmations", {
      headers: { "Content-Type": "application/json" }, body: JSON.stringify({ ticket, credential }),
    });
    return send(method, path, init);
  }
}

export const get = (path, signal) => call("GET", path, { signal });
export const post = (path, body, once = false) => call("POST", path, { body, once });

export async function all(path) {
  const items = [];
  let cursor = null;
  do {
    const page = await get(cursor ? `${path}?cursor=${encodeURIComponent(cursor)}` : path);
    items.push(...page.items);
    cursor = page.nextCursor;
  } while (cursor);
  return items;
}

// Until the job is over. Throws why it failed.
export async function finished(job, signal) {
  while (job.state === "running") job = await get(`/v1/jobs/${encodeURIComponent(job.id)}?wait=25`, signal);
  if (job.state === "failed") throw new Problem(job.problem ?? { title: `${job.title} failed.` });
  return job;
}
