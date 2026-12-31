/// Install at document start, in the main frame's isolated .defaultClient
/// world. Only a fixed signal crosses the bridge. The native side decides
/// when to take a fresh read-only snapshot of the visible player.
enum PlayerEvents {
    static let script: String = #"""
    (() => {
      "use strict";
      if (window.top !== window) return;
      const installed = Symbol.for("net.tidefetch.playerEvents.v1");
      if (globalThis[installed]) return;
      Object.defineProperty(globalThis, installed, { value: true });

      const options = { capture: true, passive: true };
      let pending = null, due = Infinity, lastPost = -Infinity, suspended = false;

      function cancelPending() {
        if (pending !== null) clearTimeout(pending);
        pending = null;
        due = Infinity;
      }
      function schedule(durationOnly = false) {
        if (suspended || document.hidden) return;
        const now = performance.now();
        // Coalesce start-up bursts without indefinitely deferring detection.
        // Live streams can change duration continuously. A genuine source or
        // playback change can advance the pending slow refresh.
        const next = Math.max(now + 240, lastPost + (durationOnly ? 6000 : 1400));
        if (due <= next) return;
        cancelPending();
        due = next;
        pending = setTimeout(() => {
          pending = null;
          due = Infinity;
          if (suspended || document.hidden) return;
          lastPost = performance.now();
          try {
            window.webkit.messageHandlers.tidePlayerChanged.postMessage("media");
          } catch (_) { /* The native handler may already have been removed. */ }
        }, Math.ceil(next - now));
      }
      function playerChanged(event) {
        if (event.target instanceof HTMLMediaElement) schedule(event.type === "durationchange");
      }
      for (const type of ["loadstart", "loadedmetadata", "loadeddata", "canplay", "playing", "durationchange", "emptied"]) {
        document.addEventListener(type, playerChanged, options);
      }
      window.addEventListener("pagehide", () => {
        suspended = true;
        cancelPending();
      }, options);
      window.addEventListener("pageshow", () => {
        suspended = false;
        schedule();
      }, options);
      window.addEventListener("focus", event => {
        if (event.target === window) schedule();
      }, options);
      for (const type of ["popstate", "hashchange"]) {
        window.addEventListener(type, () => schedule(), options);
      }
      document.addEventListener("visibilitychange", () => {
        if (document.hidden) cancelPending();
        else schedule();
      }, options);
    })();
    """#
}
