import { spawn } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const HTML_PATH = path.join(__dirname, "demo_scene.html");
const AUDIO_PATH = path.join(__dirname, "demo_audio.wav");
const OUTPUT_MP4 = path.join(__dirname, "Flexible_Volume_LinkedIn_Demo.mp4");
const PREVIEW_DIR = path.join(__dirname, "previews");

const WIDTH = 1920;
const HEIGHT = 1080;
const FPS = 30;
const DURATION = 30.0;
const TOTAL_FRAMES = Math.round(DURATION * FPS);
const CHROME_BIN = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome";
const CDP_PORT = 9337;

const PREVIEW_SECONDS = [2.2, 7.0, 11.4, 19.2, 22.0, 25.0, 28.5];
const PREVIEW_FRAME_SET = new Set(PREVIEW_SECONDS.map((s) => Math.round(s * FPS)));

// 1. Generate a clean, subtle, agency-grade UI sound bed + tactile click sounds (48kHz stereo WAV)
function generateAudioTrack(outPath, durationSec) {
  const sampleRate = 48000;
  const numSamples = Math.floor(sampleRate * durationSec);
  const numChannels = 2;
  const bytesPerSample = 2;
  const dataSize = numSamples * numChannels * bytesPerSample;
  const buffer = Buffer.alloc(44 + dataSize);

  buffer.write("RIFF", 0);
  buffer.writeUInt32LE(36 + dataSize, 4);
  buffer.write("WAVE", 8);
  buffer.write("fmt ", 12);
  buffer.writeUInt32LE(16, 16);
  buffer.writeUInt16LE(1, 20); // PCM
  buffer.writeUInt16LE(numChannels, 22);
  buffer.writeUInt32LE(sampleRate, 24);
  buffer.writeUInt32LE(sampleRate * numChannels * bytesPerSample, 28);
  buffer.writeUInt16LE(numChannels * bytesPerSample, 32);
  buffer.writeUInt16LE(16, 34);
  buffer.write("data", 36);
  buffer.writeUInt32LE(dataSize, 40);

  // Soft warm ambient chord progression (Cadd9 -> G -> Am7 -> Fmaj7) + crisp subtle click pops
  const chords = [
    { start: 0, end: 8, freqs: [130.81, 196.0, 246.94, 293.66, 329.63] },
    { start: 8, end: 16, freqs: [110.0, 164.81, 220.0, 261.63, 329.63] },
    { start: 16, end: 24, freqs: [87.31, 174.61, 220.0, 261.63, 329.63] },
    { start: 24, end: 30, freqs: [130.81, 196.0, 261.63, 329.63, 392.0] }
  ];
  const clicks = [5.6, 9.2, 14.0, 17.1, 21.25, 23.75, 24.65];
  const chimes = [
    { t: 5.65, f: 523.25 },
    { t: 21.30, f: 659.25 },
    { t: 26.30, f: 783.99 }
  ];

  for (let i = 0; i < numSamples; i++) {
    const t = i / sampleRate;
    const masterEnv =
      Math.min(1, t / 1.2) * Math.min(1, Math.max(0, (durationSec - t) / 1.8));

    let left = 0;
    let right = 0;

    // Warm pad bed
    for (const c of chords) {
      const fadeIn = Math.min(1, Math.max(0, (t - c.start) / 1.2));
      const fadeOut = Math.min(1, Math.max(0, (c.end - t) / 1.2));
      const w = fadeIn * fadeOut;
      if (w <= 0) continue;
      for (let k = 0; k < c.freqs.length; k++) {
        const f = c.freqs[k];
        const lfo = 0.85 + 0.15 * Math.sin(2 * Math.PI * 0.25 * t + k);
        const s = Math.sin(2 * Math.PI * f * t + k * 0.4) * 0.032 * w * lfo;
        const pan = (k / (c.freqs.length - 1)) * 0.6 + 0.2;
        left += s * (1 - pan * 0.4);
        right += s * (0.6 + pan * 0.4);
      }
    }

    // Subtle tactile UI click
    for (const ct of clicks) {
      const dt = t - ct;
      if (dt >= 0 && dt < 0.035) {
        const env = Math.exp(-dt * 150);
        const click = Math.sin(2 * Math.PI * (900 + dt * 6000) * dt) * env * 0.18;
        left += click;
        right += click;
      }
    }

    // Soft glass chime on hero moments
    for (const ch of chimes) {
      const dt = t - ch.t;
      if (dt >= 0 && dt < 1.2) {
        const env = Math.min(1, dt / 0.015) * Math.exp(-dt * 3.8);
        const tone =
          (Math.sin(2 * Math.PI * ch.f * dt) + 0.35 * Math.sin(2 * Math.PI * ch.f * 2 * dt)) *
          env *
          0.08;
        left += tone * 0.9;
        right += tone * 1.1;
      }
    }

    const lSample = Math.max(-1, Math.min(1, left * masterEnv));
    const rSample = Math.max(-1, Math.min(1, right * masterEnv));
    const offset = 44 + i * 4;
    buffer.writeInt16LE(Math.round(lSample * 32767), offset);
    buffer.writeInt16LE(Math.round(rSample * 32767), offset + 2);
  }

  fs.writeFileSync(outPath, buffer);
}

async function waitForCDP(port, timeoutMs = 10000) {
  const start = Date.now();
  while (Date.now() - start < timeoutMs) {
    try {
      const res = await fetch(`http://127.0.0.1:${port}/json/list`);
      if (res.ok) {
        const pages = await res.json();
        const page = pages.find((p) => p.type === "page" && p.webSocketDebuggerUrl);
        if (page) return page.webSocketDebuggerUrl;
      }
    } catch {}
    await new Promise((r) => setTimeout(r, 150));
  }
  throw new Error("Timed out waiting for Chrome DevTools Protocol");
}

function createCDPClient(wsUrl) {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(wsUrl);
    let nextId = 1;
    const pending = new Map();

    ws.addEventListener("open", () => {
      resolve({
        send(method, params = {}) {
          const id = nextId++;
          return new Promise((res, rej) => {
            pending.set(id, { res, rej });
            ws.send(JSON.stringify({ id, method, params }));
          });
        },
        close() {
          ws.close();
        }
      });
    });

    ws.addEventListener("message", (event) => {
      const msg = JSON.parse(event.data);
      if (msg.id && pending.has(msg.id)) {
        const { res, rej } = pending.get(msg.id);
        pending.delete(msg.id);
        if (msg.error) rej(new Error(msg.error.message));
        else res(msg.result);
      }
    });

    ws.addEventListener("error", reject);
  });
}

async function main() {
  fs.mkdirSync(PREVIEW_DIR, { recursive: true });
  console.log("==> Generating subtle UI sound track...");
  generateAudioTrack(AUDIO_PATH, DURATION);

  const userDataDir = fs.mkdtempSync("/tmp/fv-chrome-render-");
  const fileUrl = `file://${encodeURI(HTML_PATH)}`;

  console.log("==> Launching Headless Chrome...");
  const chrome = spawn(
    CHROME_BIN,
    [
      "--headless=new",
      `--remote-debugging-port=${CDP_PORT}`,
      `--user-data-dir=${userDataDir}`,
      `--window-size=${WIDTH},${HEIGHT}`,
      "--force-device-scale-factor=1",
      "--hide-scrollbars",
      "--disable-background-timer-throttling",
      "--no-first-run",
      "--no-default-browser-check",
      fileUrl
    ],
    { stdio: "ignore" }
  );

  let cdp = null;
  try {
    const wsUrl = await waitForCDP(CDP_PORT);
    cdp = await createCDPClient(wsUrl);
    await cdp.send("Page.enable");
    await cdp.send("Runtime.enable");
    await cdp.send("Emulation.setDeviceMetricsOverride", {
      width: WIDTH,
      height: HEIGHT,
      deviceScaleFactor: 1,
      mobile: false
    });

    // Wait for page fonts & layout to settle
    await new Promise((r) => setTimeout(r, 600));

    console.log(`==> Rendering ${TOTAL_FRAMES} frames (${WIDTH}x${HEIGHT} @ ${FPS}fps) directly into ffmpeg...`);
    const ffmpeg = spawn(
      "ffmpeg",
      [
        "-y",
        "-f", "image2pipe",
        "-vcodec", "mjpeg",
        "-framerate", String(FPS),
        "-i", "-",
        "-i", AUDIO_PATH,
        "-c:v", "libx264",
        "-preset", "medium",
        "-crf", "17",
        "-pix_fmt", "yuv420p",
        "-c:a", "aac",
        "-b:a", "192k",
        "-movflags", "+faststart",
        "-shortest",
        OUTPUT_MP4
      ],
      { stdio: ["pipe", "inherit", "inherit"] }
    );

    const ffmpegDone = new Promise((resolve, reject) => {
      ffmpeg.on("close", (code) => {
        if (code === 0) resolve();
        else reject(new Error(`ffmpeg exited with code ${code}`));
      });
    });

    for (let frame = 0; frame < TOTAL_FRAMES; frame++) {
      const t = frame / FPS;
      await cdp.send("Runtime.evaluate", {
        expression: `window.renderFrame(${t.toFixed(4)})`,
        returnByValue: false
      });

      const { data } = await cdp.send("Page.captureScreenshot", {
        format: "jpeg",
        quality: 94,
        fromSurface: true
      });
      const buf = Buffer.from(data, "base64");

      if (PREVIEW_FRAME_SET.has(frame)) {
        const previewPath = path.join(PREVIEW_DIR, `frame_${String(frame).padStart(4, "0")}_${t.toFixed(1)}s.jpg`);
        fs.writeFileSync(previewPath, buf);
      }

      if (!ffmpeg.stdin.write(buf)) {
        await new Promise((resolve) => ffmpeg.stdin.once("drain", resolve));
      }

      if (frame % 90 === 0 || frame === TOTAL_FRAMES - 1) {
        const pct = Math.round(((frame + 1) / TOTAL_FRAMES) * 100);
        console.log(`    Progress: ${pct}% (${frame + 1}/${TOTAL_FRAMES})`);
      }
    }

    ffmpeg.stdin.end();
    await ffmpegDone;
    fs.rmSync(AUDIO_PATH, { force: true });

    const stats = fs.statSync(OUTPUT_MP4);
    console.log(`==> Done! Output: ${OUTPUT_MP4} (${(stats.size / (1024 * 1024)).toFixed(2)} MB)`);
  } finally {
    if (cdp) cdp.close();
    chrome.kill("SIGTERM");
    await new Promise((r) => setTimeout(r, 300));
    try {
      fs.rmSync(userDataDir, { recursive: true, force: true });
    } catch {}
  }
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
