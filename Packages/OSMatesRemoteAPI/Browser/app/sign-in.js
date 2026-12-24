import { post } from "./api.js";
import { button, doing, el, show } from "./dom.js";
import { confirming, making } from "./passkeys.js";

// Until this browser has a session.
export function signIn() {
  return new Promise((resolve) => {
    const problem = el("div");
    const work = async () => {
      const { ticket, publicKey } = await post("/v1/session/options");
      const credential = await confirming(publicKey);
      await post("/v1/session", { ticket, credential });
      resolve();
    };
    show("Sign In",
      el("h1", { text: "Sign In" }), el("p", { text: `Use your passkey for ${location.hostname}.` }),
      el("div", { class: "actions" }, button("Sign In with Passkey", doing(work, problem), { class: "primary" })), problem,
      el("p", { class: "detail", text: "No passkey yet? On your Mac, open OSMates > Settings > Remote and click Add a Passkey." }));
  });
}

// From the link the Mac made. Its code came after `#`.
export function addPasskey(code) {
  if (!code) {
    show("Add a Passkey", el("h1", { text: "Add a Passkey" }),
      el("p", { text: "Open the link from Settings > Remote on your Mac again." }), el("a", { href: "/", text: "Sign In" }));
    return;
  }
  const isPhone = /iPhone|iPad|Android/.test(navigator.userAgent);
  const name = el("input", {
    id: "passkey-name", required: true, maxlength: 64, autocomplete: "off", value: isPhone ? "My Phone" : "My Browser",
  });
  const problem = el("div");
  const add = button("Add Passkey", doing(async () => {
    if (!name.value.trim()) return name.focus();
    const { ticket, publicKey } = await post("/v1/passkeys/options", { code });
    const credential = await making(publicKey);
    await post("/v1/passkeys", { code, ticket, name: name.value.trim(), credential });
    location.replace("/");
  }, problem), { class: "primary" });
  show("Add a Passkey", el("h1", { text: "Add a Passkey" }),
    el("p", { text: "Who has it sees this Mac's machines, uses them and answers agents. The link works once." }),
    el("label", { for: "passkey-name", text: "Name, as your Mac lists it" }), name,
    el("div", { class: "actions" }, add), problem);
}
