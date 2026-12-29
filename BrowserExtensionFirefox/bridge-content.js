(() => {
  if (window.__FLEXIBLE_VOLUME_BRIDGE__) return;
  window.__FLEXIBLE_VOLUME_BRIDGE__ = true;

  const runtime = typeof browser !== "undefined" ? browser.runtime : chrome.runtime;

  function forwardToPage(volume, isMuted) {
    window.postMessage(
      {
        source: "flexible-volume-ext",
        type: "SET_VOLUME",
        volume: Number(volume ?? 1.0),
        isMuted: Boolean(isMuted)
      },
      "*"
    );
  }

  runtime.onMessage.addListener((message, _sender, sendResponse) => {
    if (!message || message.type !== "SET_VOLUME") return;
    forwardToPage(message.volume, message.isMuted);
    sendResponse({ ok: true });
  });

  // Pull current tab's saved volume immediately when frame loads
  try {
    const maybePromise = runtime.sendMessage({ type: "GET_TAB_STATE" });
    if (maybePromise && typeof maybePromise.then === "function") {
      maybePromise
        .then((resp) => {
          if (resp && typeof resp.volume === "number") {
            forwardToPage(resp.volume, resp.isMuted);
          }
        })
        .catch(() => {});
    }
  } catch {
    try {
      runtime.sendMessage({ type: "GET_TAB_STATE" }, (resp) => {
        if (chrome.runtime?.lastError) return;
        if (resp && typeof resp.volume === "number") {
          forwardToPage(resp.volume, resp.isMuted);
        }
      });
    } catch {}
  }
})();
