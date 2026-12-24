// Elements made with text only: what a guest or an agent wrote never becomes markup.
export function el(tag, properties = {}, ...children) {
  const element = document.createElement(tag);
  for (const [name, value] of Object.entries(properties)) {
    if (value === undefined || value === null || value === false) continue;
    if (name === "text") element.textContent = value;
    else if (name.startsWith("on")) element.addEventListener(name.slice(2), value);
    else element.setAttribute(name, value === true ? "" : value);
  }
  element.append(...children.filter((child) => child !== null && child !== undefined));
  return element;
}

export const button = (text, onclick, properties = {}) => el("button", { type: "button", text, onclick, ...properties });

export function show(title, ...children) {
  document.title = title === "OSMates" ? title : `${title} - OSMates`;
  const main = document.getElementById("main");
  main.className = "";
  main.replaceChildren(...children.filter(Boolean));
  main.focus({ preventScroll: true });
}

// Read out by a screen reader, and shown at the bottom.
export function say(text) {
  document.getElementById("status").textContent = text;
}

export const sentence = (problem) => [problem.message, problem.detail].filter(Boolean).join(" ");
export const problemText = (problem) => el("p", { class: "problem", role: "alert", text: sentence(problem) });

// Asks before something that can't be taken back. True for the action.
export function ask(title, words, action) {
  return new Promise((resolve) => {
    const dialog = el("dialog", { "aria-labelledby": "ask-title" },
      el("form", { method: "dialog" },
        el("h2", { id: "ask-title", text: title }), ...words.filter(Boolean).map((text) => el("p", { text })),
        el("div", { class: "actions" },
          el("button", { value: "cancel", text: "Cancel", autofocus: true }),
          el("button", { value: "do", class: "destructive", text: action }))));
    dialog.addEventListener("close", () => {
      dialog.remove();
      resolve(dialog.returnValue === "do");
    });
    document.body.append(dialog);
    dialog.showModal();
  });
}

// One press at a time, with what went wrong under it.
export function doing(work, place) {
  return async (event) => {
    const pressed = event.currentTarget;
    pressed.disabled = true;
    place.replaceChildren();
    try {
      await work();
    } catch (problem) {
      place.replaceChildren(problemText(problem));
    } finally {
      pressed.disabled = false;
    }
  };
}
