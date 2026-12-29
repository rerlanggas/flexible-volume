const ext = typeof browser !== "undefined" ? browser : chrome;

function render(status) {
  const badge = document.getElementById("status");
  const list = document.getElementById("list");

  if (status.connected) {
    badge.textContent = "Connected to Mac App";
    badge.className = "badge ok";
  } else {
    badge.textContent = "Open Flexible Volume.app";
    badge.className = "badge wait";
  }

  list.innerHTML = "";
  const tabs = status.tabs || [];
  if (!tabs.length) {
    list.innerHTML = `<div class="empty">No active media or meeting tabs.<br/>Open YouTube, Google Meet, or Spotify Web.</div>`;
    return;
  }

  for (const tab of tabs) {
    const row = document.createElement("div");
    row.className = "tab-row";

    const top = document.createElement("div");
    top.className = "tab-top";
    const title = document.createElement("div");
    title.className = "tab-title";
    title.textContent = (tab.audible ? "🔊 " : "") + tab.title;
    top.appendChild(title);

    const controls = document.createElement("div");
    controls.className = "tab-controls";

    const slider = document.createElement("input");
    slider.type = "range";
    slider.min = "0";
    slider.max = "200";
    slider.value = String(Math.round((tab.volume ?? 1) * 100));

    const pct = document.createElement("span");
    pct.className = "pct";
    pct.textContent = tab.isMuted ? "MUTE" : `${slider.value}%`;

    slider.addEventListener("input", () => {
      const vol = Number(slider.value) / 100;
      pct.textContent = `${slider.value}%`;
      ext.runtime.sendMessage({
        type: "POPUP_SET_TAB_VOLUME",
        tabId: tab.tabId,
        volume: vol,
        isMuted: false
      });
    });

    controls.appendChild(slider);
    controls.appendChild(pct);
    row.appendChild(top);
    row.appendChild(controls);
    list.appendChild(row);
  }
}

ext.runtime.sendMessage({ type: "POPUP_GET_STATUS" }, (resp) => {
  if (resp) render(resp);
});
