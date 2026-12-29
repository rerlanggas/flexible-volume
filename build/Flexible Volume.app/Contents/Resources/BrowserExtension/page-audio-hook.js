(() => {
  if (window.__FLEXIBLE_VOLUME_HOOKED__) return;
  window.__FLEXIBLE_VOLUME_HOOKED__ = true;

  let tabVolume = 1.0; // 0.0 ... 2.0
  let tabMuted = false;

  const mediaRefs = new Set(); // Set<WeakRef<HTMLMediaElement>>
  const trackedMedia = new WeakSet();
  const siteVolumes = new WeakMap();
  const siteMuted = new WeakMap();
  const mediaBoostNodes = new WeakMap(); // el -> { ctx, gainNode, isStreamBoost }

  const webAudioMasters = new Set(); // Set<WeakRef<{ ctx, gainNode }>>
  const contextMasterMap = new WeakMap();

  const proto = HTMLMediaElement.prototype;
  const origVolumeDesc = Object.getOwnPropertyDescriptor(proto, "volume");
  const origMutedDesc = Object.getOwnPropertyDescriptor(proto, "muted");
  const origSrcObjectDesc = Object.getOwnPropertyDescriptor(proto, "srcObject");
  const origPlay = proto.play;

  function clamp(v, lo, hi) {
    return Math.min(Math.max(v, lo), hi);
  }

  function perceptualGain(sliderVolume) {
    const v = clamp(Number(sliderVolume) || 0, 0, 2);
    if (v <= 0.001) return 0;
    if (v <= 1.0) return Math.pow(v, 1.8);
    return 1.0 + (v - 1.0) * 1.5; // up to 2.5x boost
  }

  function isSafeForMediaElementSource(el) {
    if (el.srcObject) return false; // handled by stream boost path
    const src = el.currentSrc || el.src || "";
    if (!src || src.startsWith("blob:") || src.startsWith("data:")) return true;
    try {
      const parsed = new URL(src, window.location.href);
      if (parsed.origin === window.location.origin) return true;
    } catch {
      return false;
    }
    return Boolean(el.crossOrigin);
  }

  function ensureBoostGraph(el) {
    const existing = mediaBoostNodes.get(el);
    if (existing) {
      if (existing.isStreamBoost && existing.stream !== el.srcObject) {
        try {
          existing.source.disconnect();
          existing.ctx.close();
        } catch {}
        mediaBoostNodes.delete(el);
      } else {
        return existing;
      }
    }

    const AudioCtx = window.AudioContext || window.webkitAudioContext;
    if (!AudioCtx) return null;

    try {
      if (el.srcObject instanceof MediaStream) {
        const ctx = new AudioCtx();
        const source = ctx.createMediaStreamSource(el.srcObject);
        const gainNode = ctx.createGain();
        const limiter = ctx.createDynamicsCompressor();
        limiter.threshold.value = -3;
        limiter.knee.value = 6;
        limiter.ratio.value = 12;
        limiter.attack.value = 0.003;
        limiter.release.value = 0.1;

        origConnect.call(source, gainNode);
        origConnect.call(gainNode, limiter);
        origConnect.call(limiter, ctx.destination);

        const entry = { ctx, source, gainNode, isStreamBoost: true, stream: el.srcObject };
        mediaBoostNodes.set(el, entry);
        return entry;
      }

      if (isSafeForMediaElementSource(el)) {
        const ctx = new AudioCtx();
        const source = ctx.createMediaElementSource(el);
        const gainNode = ctx.createGain();
        const limiter = ctx.createDynamicsCompressor();
        limiter.threshold.value = -3;
        limiter.knee.value = 6;
        limiter.ratio.value = 12;
        limiter.attack.value = 0.003;
        limiter.release.value = 0.1;

        origConnect.call(source, gainNode);
        origConnect.call(gainNode, limiter);
        origConnect.call(limiter, ctx.destination);

        const entry = { ctx, source, gainNode, isStreamBoost: false, stream: null };
        mediaBoostNodes.set(el, entry);
        return entry;
      }
    } catch {
      return null;
    }
    return null;
  }

  function applyToMediaElement(el) {
    if (!origVolumeDesc || !origMutedDesc) return;
    const baseVol = siteVolumes.has(el) ? siteVolumes.get(el) : origVolumeDesc.get.call(el);
    const baseMuted = siteMuted.has(el) ? siteMuted.get(el) : origMutedDesc.get.call(el);
    const effectiveMuted = Boolean(baseMuted || tabMuted);
    const gain = effectiveMuted ? 0 : perceptualGain(tabVolume);

    const existingGraph = mediaBoostNodes.get(el);

    if (!effectiveMuted && gain > 1.005) {
      const graph = ensureBoostGraph(el);
      if (graph) {
        if (graph.ctx.state === "suspended") {
          graph.ctx.resume().catch(() => {});
        }
        if (graph.isStreamBoost) {
          // Silence direct element path and output boosted WebRTC stream via GainNode
          origMutedDesc.set.call(el, false);
          origVolumeDesc.set.call(el, 0);
          graph.gainNode.gain.setTargetAtTime(clamp(baseVol, 0, 1) * gain, graph.ctx.currentTime, 0.015);
        } else {
          // MediaElementSource already intercepts element audio; keep element at baseVol
          origMutedDesc.set.call(el, false);
          origVolumeDesc.set.call(el, clamp(baseVol, 0, 1));
          graph.gainNode.gain.setTargetAtTime(gain, graph.ctx.currentTime, 0.015);
        }
        return;
      }
    }

    if (existingGraph) {
      if (existingGraph.isStreamBoost) {
        existingGraph.gainNode.gain.setTargetAtTime(0, existingGraph.ctx.currentTime, 0.015);
        origMutedDesc.set.call(el, effectiveMuted);
        origVolumeDesc.set.call(el, clamp(baseVol * gain, 0, 1));
      } else {
        origMutedDesc.set.call(el, effectiveMuted);
        origVolumeDesc.set.call(el, clamp(baseVol, 0, 1));
        existingGraph.gainNode.gain.setTargetAtTime(gain, existingGraph.ctx.currentTime, 0.015);
      }
      return;
    }

    origMutedDesc.set.call(el, effectiveMuted);
    origVolumeDesc.set.call(el, clamp(baseVol * gain, 0, 1));
  }

  function registerMedia(el) {
    if (!el || !(el instanceof HTMLMediaElement)) return;
    if (!trackedMedia.has(el)) {
      trackedMedia.add(el);
      if (origVolumeDesc) {
        siteVolumes.set(el, origVolumeDesc.get.call(el));
      }
      if (origMutedDesc) {
        siteMuted.set(el, origMutedDesc.get.call(el));
      }
      mediaRefs.add(new WeakRef(el));
    }
    applyToMediaElement(el);
  }

  function applyToAllMedia() {
    for (const ref of Array.from(mediaRefs)) {
      const el = ref.deref();
      if (!el) {
        mediaRefs.delete(ref);
        continue;
      }
      applyToMediaElement(el);
    }

    const gain = tabMuted ? 0 : perceptualGain(tabVolume);
    for (const ref of Array.from(webAudioMasters)) {
      const entry = ref.deref();
      if (!entry) {
        webAudioMasters.delete(ref);
        continue;
      }
      try {
        entry.gainNode.gain.setTargetAtTime(gain, entry.ctx.currentTime, 0.015);
      } catch {}
    }
  }

  // Override HTMLMediaElement.prototype.volume so website sliders never fight our tab volume
  if (origVolumeDesc && origVolumeDesc.configurable) {
    Object.defineProperty(proto, "volume", {
      configurable: true,
      enumerable: origVolumeDesc.enumerable,
      get() {
        if (siteVolumes.has(this)) {
          return siteVolumes.get(this);
        }
        return origVolumeDesc.get.call(this);
      },
      set(val) {
        const numeric = clamp(Number(val), 0, 1);
        if (!Number.isFinite(numeric)) return;
        siteVolumes.set(this, numeric);
        registerMedia(this);
      }
    });
  }

  if (origMutedDesc && origMutedDesc.configurable) {
    Object.defineProperty(proto, "muted", {
      configurable: true,
      enumerable: origMutedDesc.enumerable,
      get() {
        if (siteMuted.has(this)) {
          return siteMuted.get(this);
        }
        return origMutedDesc.get.call(this);
      },
      set(val) {
        siteMuted.set(this, Boolean(val));
        registerMedia(this);
      }
    });
  }

  // Catch detached WebRTC <audio> elements (e.g. Google Meet) when srcObject is attached
  if (origSrcObjectDesc && origSrcObjectDesc.configurable) {
    Object.defineProperty(proto, "srcObject", {
      configurable: true,
      enumerable: origSrcObjectDesc.enumerable,
      get() {
        return origSrcObjectDesc.get.call(this);
      },
      set(val) {
        origSrcObjectDesc.set.call(this, val);
        if (val) {
          registerMedia(this);
        }
      }
    });
  }

  proto.play = function (...args) {
    registerMedia(this);
    return origPlay.apply(this, args);
  };

  // Catch document.createElement('audio'/'video') and new Audio()
  const origCreateElement = Document.prototype.createElement;
  Document.prototype.createElement = function (tagName, options) {
    const el = origCreateElement.call(this, tagName, options);
    if (typeof tagName === "string") {
      const lower = tagName.toLowerCase();
      if (lower === "audio" || lower === "video") {
        registerMedia(el);
      }
    }
    return el;
  };

  if (typeof window.Audio === "function") {
    const OrigAudio = window.Audio;
    window.Audio = function (...args) {
      const el = new OrigAudio(...args);
      registerMedia(el);
      return el;
    };
    window.Audio.prototype = OrigAudio.prototype;
  }

  // Hook Web Audio API (AudioNode.prototype.connect -> ctx.destination)
  const origConnect = AudioNode.prototype.connect;
  function getMasterGainForContext(ctx) {
    let entry = contextMasterMap.get(ctx);
    if (entry) return entry;

    const gainNode = ctx.createGain();
    gainNode.gain.value = tabMuted ? 0 : perceptualGain(tabVolume);
    const limiter = ctx.createDynamicsCompressor();
    limiter.threshold.value = -2;
    limiter.knee.value = 6;
    limiter.ratio.value = 12;

    origConnect.call(gainNode, limiter);
    origConnect.call(limiter, ctx.destination);

    entry = { ctx, gainNode, limiter };
    contextMasterMap.set(ctx, entry);
    webAudioMasters.add(new WeakRef(entry));
    return entry;
  }

  AudioNode.prototype.connect = function (destination, ...rest) {
    if (destination && this.context && destination === this.context.destination) {
      try {
        const master = getMasterGainForContext(this.context);
        if (this !== master.gainNode && this !== master.limiter) {
          return origConnect.call(this, master.gainNode, ...rest);
        }
      } catch {}
    }
    return origConnect.call(this, destination, ...rest);
  };

  // Scan any already-present media elements (e.g. if injected into an already-open tab)
  function scanExisting() {
    try {
      document.querySelectorAll("audio, video").forEach(registerMedia);
    } catch {}
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", scanExisting, { once: true });
  } else {
    scanExisting();
  }

  const observer = new MutationObserver((mutations) => {
    for (const m of mutations) {
      for (const node of m.addedNodes) {
        if (node instanceof HTMLMediaElement) {
          registerMedia(node);
        } else if (node instanceof Element && node.querySelectorAll) {
          node.querySelectorAll("audio, video").forEach(registerMedia);
        }
      }
    }
  });

  const startObserver = () => {
    if (document.documentElement) {
      observer.observe(document.documentElement, { childList: true, subtree: true });
    }
  };
  if (document.documentElement) {
    startObserver();
  } else {
    document.addEventListener("readystatechange", startObserver, { once: true });
  }

  // Listen for volume updates from bridge-content.js
  window.addEventListener("message", (event) => {
    if (event.source !== window) return;
    const data = event.data;
    if (!data || data.source !== "flexible-volume-ext") return;
    if (data.type === "SET_VOLUME") {
      tabVolume = clamp(Number(data.volume ?? 1.0), 0, 2);
      tabMuted = Boolean(data.isMuted);
      scanExisting();
      applyToAllMedia();
    }
  });
})();
