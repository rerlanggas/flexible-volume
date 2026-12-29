const BRIDGE_URL = "ws://127.0.0.1:48921";
const ext = typeof browser !== "undefined" ? browser : chrome;

// Domains kept visible in the mixer even during brief pauses (e.g. when nobody speaks on Google Meet)
const STICKY_MEDIA_DOMAINS = [
  "meet.google.com",
  "youtube.com",
  "music.youtube.com",
  "open.spotify.com",
  "twitch.tv",
  "zoom.us",
  "teams.microsoft.com",
  "discord.com",
  "soundcloud.com",
  "netflix.com",
  "disneyplus.com",
  "primevideo.com",
  "whereby.com"
];

const tabSettings = new Map(); // tabId -> { volume: number, isMuted: boolean }
const recentlyAudibleTabs = new Set(); // tabId set for tabs that played audio in this session

let ws = null;
let isConnected = false;
let reconnectTimer = null;
let syncDebounceTimer = null;

function detectBrowserIdentity() {
  const ua = navigator.userAgent || "";
  const brands = (navigator.userAgentData?.brands || []).map((b) => b.brand.toLowerCase()).join(" ");

  if (ua.includes("Firefox/")) {
    return { id: "firefox", name: "Firefox", bundleId: "org.mozilla.firefox" };
  }
  if (ua.includes("Edg/") || brands.includes("microsoft edge")) {
    return { id: "edge", name: "Microsoft Edge", bundleId: "com.microsoft.edgemac" };
  }
  if (ua.includes("Vivaldi/")) {
    return { id: "vivaldi", name: "Vivaldi", bundleId: "com.vivaldi.Vivaldi" };
  }
  if (ua.includes("OPR/") || brands.includes("opera")) {
    return { id: "opera", name: "Opera", bundleId: "com.operasoftware.Opera" };
  }
  if (brands.includes("brave")) {
    return { id: "brave", name: "Brave Browser", bundleId: "com.brave.Browser" };
  }
  return { id: "chrome", name: "Google Chrome", bundleId: "com.google.Chrome" };
}

const browserInfo = detectBrowserIdentity();

function extractDomain(urlString) {
  try {
    return new URL(urlString).hostname.replace(/^www\./, "");
  } catch {
    return "";
  }
}

function isMediaDomain(domain) {
  const host = domain.toLowerCase();
  return STICKY_MEDIA_DOMAINS.some((d) => host === d || host.endsWith("." + d));
}

function getSetting(tabId) {
  return tabSettings.get(tabId) || { volume: 1.0, isMuted: false };
}

async function queryTabs(queryInfo = {}) {
  return new Promise((resolve) => {
    try {
      const maybePromise = ext.tabs.query(queryInfo, (tabs) => {
        resolve(tabs || []);
      });
      if (maybePromise && typeof maybePromise.then === "function") {
        maybePromise.then((tabs) => resolve(tabs || [])).catch(() => resolve([]));
      }
    } catch {
      resolve([]);
    }
  });
}

async function applyVolumeToTab(tabId, volume, isMuted) {
  const clamped = Math.min(Math.max(Number(volume ?? 1.0), 0), 2);
  const muted = Boolean(isMuted);

  if (!muted && Math.abs(clamped - 1.0) <= 0.004) {
    tabSettings.delete(tabId);
  } else {
    tabSettings.set(tabId, { volume: clamped, isMuted: muted });
  }

  // Sync browser native tab mute as a guaranteed hard-mute backstop
  try {
    await ext.tabs.update(tabId, { muted });
  } catch {}

  // Deliver exact gain (0...200%) to all frames in the tab
  try {
    await ext.tabs.sendMessage(tabId, {
      type: "SET_VOLUME",
      volume: clamped,
      isMuted: muted
    });
  } catch {
    // Tab might have been opened before extension install — inject hooks on the fly!
    await injectHooksIntoTab(tabId);
    try {
      await ext.tabs.sendMessage(tabId, {
        type: "SET_VOLUME",
        volume: clamped,
        isMuted: muted
      });
    } catch {}
  }

  scheduleSync();
}

async function injectHooksIntoTab(tabId) {
  if (!ext.scripting?.executeScript) return;
  try {
    await ext.scripting.executeScript({
      target: { tabId, allFrames: true },
      files: ["page-audio-hook.js"],
      world: "MAIN"
    });
  } catch {}
  try {
    await ext.scripting.executeScript({
      target: { tabId, allFrames: true },
      files: ["bridge-content.js"],
      world: "ISOLATED"
    });
  } catch {}
}

async function buildTrackedTabPayloads() {
  const allTabs = await queryTabs({});
  const result = [];

  for (const tab of allTabs) {
    if (typeof tab.id !== "number" || !tab.url) continue;
    if (!tab.url.startsWith("http://") && !tab.url.startsWith("https://")) continue;

    if (tab.audible) {
      recentlyAudibleTabs.add(tab.id);
    }

    const domain = extractDomain(tab.url);
    const mediaSite = isMediaDomain(domain);
    const hasCustomSetting = tabSettings.has(tab.id);
    const wasAudible = recentlyAudibleTabs.has(tab.id);

    if (!tab.audible && !mediaSite && !hasCustomSetting && !wasAudible) {
      continue;
    }

    const setting = getSetting(tab.id);
    result.push({
      tabId: tab.id,
      windowId: tab.windowId ?? 0,
      title: tab.title || domain || "Tab",
      url: tab.url,
      domain,
      favIconUrl: tab.favIconUrl || null,
      audible: Boolean(tab.audible),
      isMediaSite: mediaSite,
      volume: setting.volume,
      isMuted: setting.isMuted || Boolean(tab.mutedInfo?.muted)
    });
  }

  return result;
}

async function sendTabsUpdate() {
  if (!ws || ws.readyState !== WebSocket.OPEN) return;
  const tabs = await buildTrackedTabPayloads();
  const payload = {
    type: "tabs_update",
    browserId: browserInfo.id,
    browserName: browserInfo.name,
    browserBundleId: browserInfo.bundleId,
    tabs
  };
  try {
    ws.send(JSON.stringify(payload));
  } catch {}
}

function scheduleSync() {
  if (syncDebounceTimer) clearTimeout(syncDebounceTimer);
  syncDebounceTimer = setTimeout(() => {
    syncDebounceTimer = null;
    sendTabsUpdate();
  }, 80);
}

function connectBridge() {
  if (ws && (ws.readyState === WebSocket.OPEN || ws.readyState === WebSocket.CONNECTING)) {
    return;
  }

  try {
    const socket = new WebSocket(BRIDGE_URL);
    ws = socket;

    socket.onopen = () => {
      isConnected = true;
      try {
        socket.send(
          JSON.stringify({
            type: "hello",
            browserId: browserInfo.id,
            browserName: browserInfo.name,
            browserBundleId: browserInfo.bundleId
          })
        );
      } catch {}
      sendTabsUpdate();
    };

    socket.onmessage = async (event) => {
      try {
        const msg = JSON.parse(event.data);
        if (msg.type === "set_tab_volume" && typeof msg.tabId === "number") {
          await applyVolumeToTab(msg.tabId, msg.volume, msg.isMuted);
        } else if (msg.type === "request_sync") {
          await sendTabsUpdate();
        } else if (msg.type === "focus_tab" && typeof msg.tabId === "number") {
          try {
            await ext.tabs.update(msg.tabId, { active: true });
            if (typeof msg.windowId === "number" && msg.windowId > 0) {
              await ext.windows.update(msg.windowId, { focused: true });
            }
          } catch {}
        }
      } catch {}
    };

    socket.onclose = () => {
      isConnected = false;
      if (ws === socket) ws = null;
      scheduleReconnect();
    };

    socket.onerror = () => {
      isConnected = false;
      try {
        socket.close();
      } catch {}
    };
  } catch {
    isConnected = false;
    scheduleReconnect();
  }
}

function scheduleReconnect() {
  if (reconnectTimer) return;
  reconnectTimer = setTimeout(() => {
    reconnectTimer = null;
    connectBridge();
  }, 2500);
}

// Tab event listeners
ext.tabs.onUpdated.addListener((tabId, changeInfo) => {
  if (
    "audible" in changeInfo ||
    "title" in changeInfo ||
    "url" in changeInfo ||
    "mutedInfo" in changeInfo ||
    changeInfo.status === "complete"
  ) {
    if (changeInfo.audible) {
      recentlyAudibleTabs.add(tabId);
    }
    // Re-apply stored volume if the tab finished navigating
    if (changeInfo.status === "complete" && tabSettings.has(tabId)) {
      const s = getSetting(tabId);
      ext.tabs.sendMessage(tabId, { type: "SET_VOLUME", volume: s.volume, isMuted: s.isMuted }).catch?.(() => {});
    }
    scheduleSync();
  }
});

ext.tabs.onRemoved.addListener((tabId) => {
  tabSettings.delete(tabId);
  recentlyAudibleTabs.delete(tabId);
  scheduleSync();
});

// Messages from content scripts & popup
ext.runtime.onMessage.addListener((message, sender, sendResponse) => {
  if (!message) return;

  if (message.type === "GET_TAB_STATE") {
    const tabId = sender.tab?.id;
    const setting = typeof tabId === "number" ? getSetting(tabId) : { volume: 1.0, isMuted: false };
    sendResponse(setting);
    return;
  }

  if (message.type === "POPUP_GET_STATUS") {
    buildTrackedTabPayloads().then((tabs) => {
      sendResponse({
        connected: isConnected,
        browserName: browserInfo.name,
        tabs
      });
    });
    return true;
  }

  if (message.type === "POPUP_SET_TAB_VOLUME" && typeof message.tabId === "number") {
    applyVolumeToTab(message.tabId, message.volume, message.isMuted).then(() => {
      sendResponse({ ok: true });
    });
    return true;
  }
});

// Keep MV3 service worker awake & reconnected
if (ext.alarms) {
  ext.alarms.create("fv-keepalive", { periodInMinutes: 0.4 });
  ext.alarms.onAlarm.addListener((alarm) => {
    if (alarm.name === "fv-keepalive") {
      connectBridge();
      if (isConnected) {
        sendTabsUpdate();
      }
    }
  });
}

// On first install, inject hooks into already-open audible/media tabs so the user doesn't have to reload Google Meet!
ext.runtime.onInstalled.addListener(async () => {
  const tabs = await queryTabs({});
  for (const tab of tabs) {
    if (typeof tab.id !== "number" || !tab.url) continue;
    if (!tab.url.startsWith("http://") && !tab.url.startsWith("https://")) continue;
    if (tab.audible || isMediaDomain(extractDomain(tab.url))) {
      await injectHooksIntoTab(tab.id);
    }
  }
  connectBridge();
});

connectBridge();
