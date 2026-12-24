import { call, get, signedOut } from "./api.js";
import { authorize } from "./authorize.js";
import { button, el, problemText, show } from "./dom.js";
import { machines } from "./machines.js";
import { question } from "./questions.js";
import { addPasskey, signIn } from "./sign-in.js";
import { viewer } from "./viewer.js";

const worker = "/app/worker.js";
// The page's one policy, for the one script it starts by its address.
const scripts = globalThis.trustedTypes?.createPolicy("osmates", {
  createScriptURL(address) {
    if (address !== worker) throw new TypeError("No other script.");
    return address;
  },
});

function route() {
  const [, place, id] = location.pathname.split("/").map(decodeURIComponent);
  switch (place) {
    case "view": return () => viewer(id);
    case "approve": return () => question(id);
    case "oauth": return () => authorize(location.search.slice(1));
    default: return machines;
  }
}

async function open() {
  if (location.pathname === "/passkeys/new") {
    const code = location.hash.slice(1);
    // Out of the address bar, the history and a screenshot.
    history.replaceState(null, "", "/passkeys/new");
    return addPasskey(code);
  }
  try {
    if (!(await get("/v1/session")).isSignedIn) await signIn();
    const signOut = document.getElementById("sign-out");
    signOut.hidden = false;
    signOut.onclick = async () => {
      await call("DELETE", "/v1/session").catch(() => {});
      location.replace("/");
    };
    navigator.serviceWorker?.register(scripts ? scripts.createScriptURL(worker) : worker, { scope: "/" }).catch(() => {});
    await route()();
  } catch (problem) {
    if (problem.code === "signInNeeded") return;
    show("OSMates", el("h1", { text: "OSMates" }), problemText(problem),
      el("div", { class: "actions" }, button("Try Again", () => location.reload()), el("a", { class: "button", href: "/", text: "Machines" })));
  }
}

// The session ended on the Mac: the page starts anew and asks for the passkey.
signedOut.addEventListener("signedout", () => location.reload(), { once: true });
open();
