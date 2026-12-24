const isSupported = () => typeof PublicKeyCredential === "function"
  && typeof PublicKeyCredential.parseRequestOptionsFromJSON === "function"
  && typeof PublicKeyCredential.prototype.toJSON === "function";

const words = {
  NotAllowedError: "The passkey wasn't used. Try again.",
  AbortError: "The passkey wasn't used. Try again.",
  InvalidStateError: "This device has a passkey for this Mac already. Sign in with it.",
  NotSupportedError: "This device can't make a passkey this Mac takes.",
};

async function ceremony(work) {
  if (!isSupported()) {
    throw new Error("This browser is too old for passkeys. Safari 18.4, Chrome 129, Firefox 135 or later has them.");
  }
  try {
    return (await work()).toJSON();
  } catch (error) {
    throw new Error(words[error.name] ?? "The passkey didn't work in this browser.", { cause: error });
  }
}

export const making = (options) =>
  ceremony(() => navigator.credentials.create({ publicKey: PublicKeyCredential.parseCreationOptionsFromJSON(options) }));

export const confirming = (options) =>
  ceremony(() => navigator.credentials.get({ publicKey: PublicKeyCredential.parseRequestOptionsFromJSON(options) }));
