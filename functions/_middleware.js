import { route } from "./_lib/handle.js";

// Only the secret path is handled here. Every other request, including pages
// added later, is returned untouched. If the path cannot be recognised, the
// request falls through, so a fault here cannot replace the public site.
export async function onRequest(context) {
  return route(context);
}
