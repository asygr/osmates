// A push names the Mac, the machine and the question, never what is asked.
self.addEventListener("push", (event) => {
  let notice = {};
  try {
    notice = event.data?.json() ?? {};
  } catch {}
  const words = (value, limit) => (typeof value === "string" ? value.slice(0, limit) : null);
  const question = /^[\w-]{1,64}$/.test(notice.question ?? "") ? notice.question : null;
  const machine = words(notice.machine, 128);
  event.waitUntil(self.registration.showNotification(`An agent asks on ${words(notice.mac, 64) ?? "your Mac"}`, {
    body: machine ? `About ${machine}. Open to answer.` : "Open to answer.", tag: question ?? "osmates", icon: "/app/icon.svg",
    data: { path: question ? `/approve/${question}` : "/" },
  }));
});

self.addEventListener("notificationclick", (event) => {
  event.notification.close();
  event.waitUntil(self.clients.openWindow(event.notification.data?.path ?? "/"));
});
