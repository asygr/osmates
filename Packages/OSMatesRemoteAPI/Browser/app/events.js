import { get } from "./api.js";

// What changed on the Mac, as it changes (docs/remote-protocol.md section 6). `changed` gets each event's name and data,
// and `caughtUp` once everything has to be read. Only while the page is in front: the Mac keeps two streams for a
// session, and a third tab would end the first one's.
export function follow({ changed, caughtUp }) {
  const names = ["macChanged", "machineCreated", "machineDeleted", "machineChanged", "questionChanged", "jobChanged"];
  let source = null, delay = 2000, timer = null;
  function open() {
    clearTimeout(timer);
    if (source || document.hidden) return;
    source = new EventSource("/v1/events");
    let hasRead = false;
    source.addEventListener("caughtUp", () => {
      delay = 2000;
      if (!hasRead) caughtUp();
      hasRead = true;
    });
    source.addEventListener("resync", () => { hasRead = false; });
    for (const name of names) source.addEventListener(name, (event) => hasRead && changed(name, JSON.parse(event.data)));
    source.addEventListener("error", () => {
      // The browser opens a stream that broke off by itself, but not one that was refused.
      if (source?.readyState !== EventSource.CLOSED) return;
      close();
      timer = setTimeout(async () => {
        await get("/v1/mac").catch(() => null);
        open();
      }, delay);
      delay = Math.min(delay * 2, 60_000);
    });
  }
  function close() {
    source?.close();
    source = null;
  }
  const turn = () => (document.hidden ? close() : open());
  document.addEventListener("visibilitychange", turn);
  open();
  return () => {
    clearTimeout(timer);
    document.removeEventListener("visibilitychange", turn);
    close();
  };
}

// Runs `work` now or once more after the run under way, never twice at the same time.
export function latest(work) {
  let isRunning = false, isAsked = false;
  return async function run() {
    if (isRunning) return void (isAsked = true);
    isRunning = true;
    do {
      isAsked = false;
      await work();
    } while (isAsked);
    isRunning = false;
  };
}
