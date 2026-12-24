import { CLOSE, NO_PICTURE } from "./screen-wire.js";

const at = NO_PICTURE;

// Why there is no picture and what to do, in the Mac app's words.
const reasons = {
  [at.displayAsleep]: (name) => [`${name}'s display is asleep.`, "Click or press a key in the view to wake it."],
  [at.captureSuspended]: (name) => [`macOS in ${name} stopped sending its screen for now.`, "It comes back by itself. If it doesn't, open the machine's window on its Mac."],
  [at.screenRecordingNotAllowed]: (name) => [`OSMates Agent in ${name} isn't allowed to record the screen.`, "In the machine's window on its Mac, allow OSMates Agent in System Settings > Privacy & Security > Screen & System Audio Recording."],
  [at.loginWindow]: (name) => [`${name} is at its login window. OSMates Agent sends the screen once someone signs in.`, "Sign in to view it."],
  [at.locked]: (name) => [`${name}'s screen is locked, and nothing behind the lock is sent.`, "Sign in to view it."],
  [at.loginScreen]: (name) => [`${name} shows its login screen, which isn't sent.`, "Restart it to sign in again."],
  [at.nobodySignedIn]: (name) => [`Nobody is signed in to ${name} yet.`, "It signs in by itself in a moment."],
  [at.consent]: (name) => [`${name} asks on its own screen whether OSMates Agent may share it.`, "Allow it once in the machine's window on its Mac, with the option to remember it on."],
  [at.consentRefused]: (name) => [`Sharing ${name}'s screen was declined or stopped in the machine.`, "Open the view again to ask again."],
  [at.unsupportedFormat]: (name) => [`${name}'s screen uses a pixel format OSMates can't send.`, "Use a 32-bit color mode in the machine."],
  [at.displayTooLarge]: (name) => [`${name}'s display is too large to view from here.`, "Set it to at most 16.7 million pixels, such as 5120 x 3200."],
  [at.captureFailed]: (name) => [`${name} stopped sending its screen.`, "It starts again by itself in a moment."],
  [at.noDisplay]: (name) => [`${name} has no display, so there's nothing to view.`, "Give it a display in its settings."],
  [at.waylandUnsupported]: (name) => [`${name} runs a Wayland desktop without a screen sharing portal OSMates can use.`, "Install xdg-desktop-portal with the desktop's back end in the machine."],
  [at.agentNotUp]: (name) => [`${name} shows its screen once its guest agent answers.`, "Wait for it to start."],
  [at.agentTooOld]: (name) => [`${name}'s guest agent is too old to send its screen.`, "Wait a moment while it updates itself."],
  [at.encoderUnavailable]: (name) => [`The Mac couldn't start a video encoder for ${name}.`, "Open the view again. If it still fails, restart that Mac."],
};

export const noPicture = (code, name) => reasons[code]?.(name) ?? ["No picture right now.", ""];
export const needsSignIn = (code) => code === at.loginWindow || code === at.locked;

const endings = {
  [CLOSE.machineStopped]: "The machine stopped.",
  [CLOSE.deviceRemoved]: "This browser may no longer view this Mac's machines.",
  [CLOSE.malformed]: "The view got a message it doesn't know. Reload the page.",
  [CLOSE.tooManyViewers]: "It is viewed from two places already, the most it takes. Close one of those, then open it again.",
};

// Null for an end after which another try can help.
export const ending = (code) => endings[code] ?? null;
