import { call, get, post } from "./api.js";
import { button, doing, el } from "./dom.js";

const isApplePhone = () => /iPhone|iPad/.test(navigator.userAgent) || (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1);

const same = (key, text) => {
  const bytes = String.fromCharCode(...new Uint8Array(key ?? new ArrayBuffer(0)));
  return btoa(bytes).replaceAll("+", "-").replaceAll("/", "_").replaceAll("=", "") === text;
};

// The Mac forgets a subscription with its passkey, so this page tells it again each time it opens.
async function subscribe(registration) {
  const { publicKey } = await get("/v1/push-subscriptions");
  let subscription = await registration.pushManager.getSubscription();
  if (subscription && !same(subscription.options.applicationServerKey, publicKey)) {
    await subscription.unsubscribe();
    subscription = null;
  }
  subscription ??= await registration.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: publicKey });
  const { endpoint, keys } = subscription.toJSON();
  return { subscription, id: (await post("/v1/push-subscriptions", { endpoint, keys })).id };
}

export function notifications(mac) {
  const place = el("section", {}, el("h2", { text: "Notifications" }));
  if (!("serviceWorker" in navigator) || !("PushManager" in globalThis) || !("Notification" in globalThis)) {
    place.append(el("p", {
      text: isApplePhone() ? "To get notifications, add this page to your Home Screen and open it from there."
        : "This browser has no notifications for pages.",
    }));
    return place;
  }
  const [state, problem] = [el("div"), el("div")];
  place.append(state, problem);
  function isOff() {
    if (Notification.permission === "denied") {
      return state.replaceChildren(el("p", { text: "Notifications are off for this page in the browser's settings." }));
    }
    state.replaceChildren(el("p", { text: `Hear from ${mac.name} when an agent asks something.` }),
      button("Turn On Notifications", doing(async () => {
        if (await Notification.requestPermission() !== "granted") return isOff();
        isOn(await subscribe(await navigator.serviceWorker.ready));
      }, problem)));
  }
  function isOn({ subscription, id }) {
    state.replaceChildren(el("p", { text: "This browser is told when an agent asks something." }),
      button("Turn Off Notifications", doing(async () => {
        await call("DELETE", `/v1/push-subscriptions/${encodeURIComponent(id)}`);
        await subscription.unsubscribe();
        isOff();
      }, problem)));
  }
  isOff();
  if (Notification.permission === "granted") {
    navigator.serviceWorker.ready.then(async (registration) => {
      if (await registration.pushManager.getSubscription()) isOn(await subscribe(registration));
    }).catch(() => {});
  }
  return place;
}
