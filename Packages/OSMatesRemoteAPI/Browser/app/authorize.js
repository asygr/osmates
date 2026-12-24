import { get, post } from "./api.js";
import { button, el, problemText, show } from "./dom.js";

// A cloud client's OAuth request: who asks, where its code goes and what it may do. Then the Mac asks too, and the
// client's own address gets the code or the refusal.
export async function authorize(query) {
  const [mac, request] = await Promise.all([get("/v1/mac"), post("/v1/authorizations", { query })]);
  if (request.redirect) return location.replace(request.redirect);
  const client = request.clientName ?? "A client";
  const status = el("div", { role: "status" });
  const profile = el("select", { id: "profile" },
    ...(request.profiles ?? []).map(({ value, title }) => el("option", { value, text: title, selected: value === "operator" })));
  const answer = (continues) => async () => {
    for (const one of [allow, refuse]) one.disabled = true;
    status.replaceChildren(el("p", { text: continues ? `Allow it on ${mac.name} too. OSMates shows the request there.` : "Telling the client…" }));
    const path = `/v1/authorizations/${encodeURIComponent(request.id)}`;
    try {
      let now = await post(`${path}/answer`, continues ? { continues, profile: profile.value } : { continues });
      while (now.state === "waitsForMac") now = await get(`${path}?wait=25`);
      if (now.redirect) return location.replace(now.redirect);
      throw new Error("The request is over. Start again in the client.");
    } catch (error) {
      status.replaceChildren(problemText(error));
      if (error.code === "offline") for (const one of [allow, refuse]) one.disabled = false;
    }
  };
  const allow = button("Continue", answer(true), { class: "primary" });
  const refuse = button("Don't Allow", answer(false));
  show("Connect a Client",
    el("h1", { text: `“${client}” wants to use OSMates on ${mac.name}` }),
    request.clientHost && el("p", { text: `If you continue, ${request.clientHost} gets the access.` }),
    request.documentHost && el("p", { class: "detail", text: `Its name comes from ${request.documentHost}.` }),
    !request.documentHost && el("p", { class: "detail", text: "The client chose this name itself." }),
    request.isOnThisComputer && el("p", {
      class: "problem",
      text: "Its code goes to a program on this computer, and any program here can take it. Continue only if you started this here.",
    }),
    el("label", { for: "profile", text: "What it may do" }), profile,
    el("div", { class: "actions" }, refuse, allow), status);
}
