// What a service worker that keeps pages does once the server says nobody is signed in. Shared by
// the chores, lists, timers and games workers (importScripts).
//
// A kept page opens the same whether or not anyone is signed in, so without this a signed-out app
// goes on opening with nothing it does landing. Each worker passes the server's answer for a page to
// `heard`, and answers a page load with `insteadOf` before opening its kept copy.
//
// The Agenda and Familiar workers have their own, tied up with how they refresh their pages.

const SignedOutPages = (() => {
  // How long a page load that's probably signed out waits to hear, before the kept copy opens.
  const HEAR_WAIT_MS = 4000;

  // A refusal, or the redirect to the login page, which a page load's own request hands back
  // unfollowed and unnamed.
  function looksRefused(response) {
    if (!response) return false;
    if (response.status === 401 || response.type === "opaqueredirect") return true;
    return !!response.redirected && new URL(response.url).pathname === "/login";
  }

  // Whether an answer for a page came from nobody being signed in. A page that's gone redirects
  // too, and sending someone signed in to the login page for it would send them straight back.
  async function isRefusal(response) {
    if (!looksRefused(response)) return false;
    try {
      const answer = await fetch("/signed_in", {
        credentials: "same-origin",
        cache:       "no-store",
        headers:     { Accept: "application/json" },
      });
      return answer.ok && (await answer.json()).signed_in === false;
    } catch (_) {
      return false;
    }
  }

  async function tellPages() {
    const pages = await self.clients.matchAll({ includeUncontrolled: true });
    pages.forEach((page) => page.postMessage({ kind: "signed_out" }));
  }

  // `marker` is an address in the worker's own cache, kept from a refusal until a page comes back.
  function using(cacheName, marker) {
    // Takes the server's answer for a page, null for no answer. Answers whether it was a refusal.
    async function heard(response) {
      const refused = await isRefusal(response);
      if (!refused && !response?.ok) return false;

      const cache = await caches.open(cacheName);
      if (refused) {
        await cache.put(marker, new Response("1"));
        await tellPages();
      } else {
        await cache.delete(marker);
      }
      return refused;
    }

    async function isSignedOut() {
      return !!(await (await caches.open(cacheName)).match(marker));
    }

    // For a page load, while the last word was that nobody is signed in: the server's page if
    // that's been put right, the sign-in page if it hasn't, and null, for the kept copy, when it
    // was fine all along or the server can't be reached. `network` is the request for that page.
    async function insteadOf(url, network) {
      const answer = Promise.resolve(network).catch(() => null);
      if (!(await isSignedOut())) return null;

      const waited = new Promise((resolve) => setTimeout(() => resolve(null), HEAR_WAIT_MS));
      const response = await Promise.race([answer, waited]);
      if (await isRefusal(response)) return signInPage(url);
      return response?.ok ? response.clone() : null;
    }

    // Pages already open from before can't tell they're signed out, so they're opened again, which
    // goes to sign in. For a worker that has just taken over.
    async function reopenPages() {
      if (!(await isSignedOut())) return;

      const pages = await self.clients.matchAll({ type: "window" });
      await Promise.all(pages.map((page) => page.navigate(page.url).catch(() => null)));
    }

    return { heard, insteadOf, reopenPages };
  }

  // A page that goes to sign in, rather than a redirect, which an app's web view may follow without
  // asking the app: it signs in by itself when a page goes there.
  function signInPage(url) {
    const back = JSON.stringify(`/login?return_to=${encodeURIComponent(url.pathname + url.search)}`);
    return new Response(
      `<!doctype html><meta charset="utf-8"><title>Sign in</title><script>location.replace(${back})</script>`,
      { headers: { "Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store" } },
    );
  }

  return { using, signInPage };
})();
