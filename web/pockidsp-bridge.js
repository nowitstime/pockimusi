// ============================================================================
// web/pockidsp-bridge.js — Phase N6 Browser Bridge (love.js <-> AudioWorklet)
//
// Bridges Pockimusi's Lua `backend_web.lua` running inside `love.js` to the
// real-time `pockidsp.wasm` AudioWorkletProcessor WITHOUT forking `love.js`,
// WITHOUT `eval`, and WITHOUT SharedArrayBuffer / COOP-COEP headers:
//
//   Lua -> JS : Batched command lines emitted via `Module.print` with prefix
//               `@@PDSP:` (~0.05 ms/frame) -> packed Uint32Array transferred
//               zero-copy to AudioWorkletNode.port.
//   JS -> Lua : Worklet telemetry (sample_pos, meters, pump, voices, xruns,
//               nan_resets) written every ~16 ms into Emscripten MEMFS at
//               `<saveDir>/_pockidsp_telem.txt` and read by `backend_web.lua`.
//   Export    : Supports browser `.wav` Blob download directly from MEMFS or
//               via an isolated offline `pockidsp.wasm` instance!
// ============================================================================

(function (root) {
  "use strict";

  const PREFIX = "@@PDSP:";
  const TELEM_FILE = "_pockidsp_telem.txt";

  // Must match WOP_* enum in native/src/wasm_exports.c
  const WOP = {
    RESET: 1,
    NOTE_ON: 2,
    NOTE_OFF: 3,
    VOICE_RESUME: 4,
    VOICE_PITCH: 5,
    VOICE_TONE: 6,
    VOICE_WOBBLE: 7,
    DRUM: 8,
    CHOKE_TRACK: 9,
    CANCEL_FUTURE: 10,
    TRACK_MIX: 11,
    TRACK_FX: 12,
    MASTER: 13,
    BENCH_SETUP: 14,
    TRACK_FX_EX: 15,
    CUSTOM_PARAM: 16,
  };

  // Exact IEEE-754 float32 -> uint32 bit reinterpretation
  const _fbuf = new ArrayBuffer(4);
  const _f32 = new Float32Array(_fbuf);
  const _u32 = new Uint32Array(_fbuf);
  const NAN_U32 = 0x7fc00000;

  function f32ToU32(val) {
    if (Number.isNaN(val)) return NAN_U32;
    _f32[0] = val;
    return _u32[0];
  }

  function parseF(tok, defVal) {
    if (tok === undefined || tok === "" || tok === "_") return defVal;
    const v = Number(tok);
    return Number.isNaN(v) ? defVal : v;
  }

  function parseOptF(tok) {
    if (tok === undefined || tok === "" || tok === "_" || tok === "nan") return NaN;
    return Number(tok);
  }

  function parseI(tok, defVal) {
    if (tok === undefined || tok === "" || tok === "_") return defVal;
    const v = parseInt(tok, 10);
    return Number.isNaN(v) ? defVal : v;
  }

  function pushU64(out, n) {
    const v = n > 0 && Number.isFinite(n) ? Math.floor(n) : 0;
    out.push(v >>> 0, Math.floor(v / 4294967296) >>> 0);
  }

  // Encode a semicolon-separated @@PDSP command payload into a packed Uint32Array.
  // When opts.dropTransient is true (pre-gesture before AudioWorklet is ready),
  // transient voice/drum triggers are dropped so they never burst on wake while
  // persistent mix/FX/custom-synth state commands are preserved.
  function encodeBatch(payload, opts) {
    if (!payload) return null;
    const dropTransient = !!(opts && opts.dropTransient);
    const parts = payload.split(";");
    const w = [];

    for (let i = 0; i < parts.length; i++) {
      const rec = parts[i];
      if (!rec) continue;
      const f = rec.split(",");
      const tag = f[0];
      if (
        dropTransient &&
        (tag === "N" ||
          tag === "F" ||
          tag === "U" ||
          tag === "P" ||
          tag === "T" ||
          tag === "W" ||
          tag === "D" ||
          tag === "K" ||
          tag === "C")
      ) {
        continue;
      }

      if (tag === "R") {
        w.push(WOP.RESET);
      } else if (tag === "N") {
        // N,at,vid,trk,patch,semi,vel,atk,rel,gf,gr,br,mv,flags,bud,oct,dec
        w.push(WOP.NOTE_ON);
        pushU64(w, parseF(f[1], 0));
        w.push(parseI(f[2], 0) >>> 0);
        const trk = parseI(f[3], 0) & 0xff;
        const pat = parseI(f[4], 0) & 0xffff;
        w.push(((pat << 8) | trk) >>> 0);
        w.push(f32ToU32(parseF(f[5], 0)));
        w.push(f32ToU32(parseF(f[6], 0.8)));
        w.push(f32ToU32(parseF(f[7], -1)));
        w.push(f32ToU32(parseF(f[8], -1)));
        w.push(f32ToU32(parseOptF(f[9])));
        w.push(f32ToU32(parseF(f[10], 18)));
        w.push(f32ToU32(parseF(f[11], 0.5)));
        w.push(f32ToU32(parseF(f[12], 0)));
        const flags = parseI(f[13], 0) & 0xff;
        const bud = parseI(f[14], 0) & 0xff;
        const oct = parseI(f[15], 4) & 0xff;
        w.push(((oct << 16) | (bud << 8) | flags) >>> 0);
        w.push(f32ToU32(parseF(f[16], 1)));
      } else if (tag === "F") {
        // F,at,vid,damp
        w.push(WOP.NOTE_OFF);
        pushU64(w, parseF(f[1], 0));
        w.push(parseI(f[2], 0) >>> 0);
        w.push(f32ToU32(parseF(f[3], 0)));
      } else if (tag === "U") {
        // U,at,vid
        w.push(WOP.VOICE_RESUME);
        pushU64(w, parseF(f[1], 0));
        w.push(parseI(f[2], 0) >>> 0);
      } else if (tag === "P") {
        // P,at,vid,semi,gr,inst
        w.push(WOP.VOICE_PITCH);
        pushU64(w, parseF(f[1], 0));
        w.push(parseI(f[2], 0) >>> 0);
        w.push(f32ToU32(parseOptF(f[3])));
        w.push(f32ToU32(parseF(f[4], 0)));
        w.push((parseI(f[5], 0) ? 1 : 0) >>> 0);
      } else if (tag === "T") {
        // T,at,vid,br,mv
        w.push(WOP.VOICE_TONE);
        pushU64(w, parseF(f[1], 0));
        w.push(parseI(f[2], 0) >>> 0);
        w.push(f32ToU32(parseOptF(f[3])));
        w.push(f32ToU32(parseOptF(f[4])));
      } else if (tag === "W") {
        // W,at,vid,rate,depth,shape,open
        w.push(WOP.VOICE_WOBBLE);
        pushU64(w, parseF(f[1], 0));
        w.push(parseI(f[2], 0) >>> 0);
        w.push(f32ToU32(parseF(f[3], 0)));
        w.push(f32ToU32(parseF(f[4], 0)));
        const sh = parseI(f[5], 0) & 0xff;
        const op = parseI(f[6], 0) ? 1 : 0;
        w.push(((op << 8) | sh) >>> 0);
      } else if (tag === "D") {
        // D,at,trk,drum,semi,vel,dec,tone
        w.push(WOP.DRUM);
        pushU64(w, parseF(f[1], 0));
        const trk = parseI(f[2], 0) & 0xff;
        const didx = parseI(f[3], 0) & 0xffff;
        w.push(((didx << 8) | trk) >>> 0);
        w.push(f32ToU32(parseF(f[4], 0)));
        w.push(f32ToU32(parseF(f[5], 0.8)));
        w.push(f32ToU32(parseF(f[6], 1)));
        w.push(f32ToU32(parseF(f[7], 1)));
      } else if (tag === "K") {
        // K,at,trk,fade
        w.push(WOP.CHOKE_TRACK);
        pushU64(w, parseF(f[1], 0));
        w.push((parseI(f[2], 0) & 0xff) >>> 0);
        w.push(f32ToU32(parseF(f[3], 0.02)));
      } else if (tag === "C") {
        // C,after
        w.push(WOP.CANCEL_FUTURE);
        pushU64(w, parseF(f[1], 0));
      } else if (tag === "M") {
        // M,trk,vol,pan,muted,pump
        w.push(WOP.TRACK_MIX);
        const trk = parseI(f[1], 0) & 0xff;
        const muted = parseI(f[4], 0) ? 1 : 0;
        const pump = parseI(f[5], 1) & 0xff;
        w.push(((pump << 16) | (muted << 8) | trk) >>> 0);
        w.push(f32ToU32(parseF(f[2], 0.8)));
        w.push(f32ToU32(parseF(f[3], 0)));
      } else if (tag === "X") {
        // X,trk,slot,fxid,on,amt
        w.push(WOP.TRACK_FX);
        const trk = parseI(f[1], 0) & 0xff;
        const slot = parseI(f[2], 0) & 0xff;
        const fxid = parseI(f[3], 0) & 0xff;
        const on = parseI(f[4], 0) ? 1 : 0;
        w.push(((on << 24) | (fxid << 16) | (slot << 8) | trk) >>> 0);
        w.push(f32ToU32(parseF(f[5], 0.5)));
      } else if (tag === "XX") {
        // XX,trk,slot,fxid,on,p0,p1,p2
        w.push(WOP.TRACK_FX_EX);
        const trk = parseI(f[1], 0) & 0xff;
        const slot = parseI(f[2], 0) & 0xff;
        const fxid = parseI(f[3], 0) & 0xff;
        const on = parseI(f[4], 0) ? 1 : 0;
        w.push(((on << 24) | (fxid << 16) | (slot << 8) | trk) >>> 0);
        w.push(f32ToU32(parseF(f[5], 0.5)));
        w.push(f32ToU32(parseF(f[6], 0.5)));
        w.push(f32ToU32(parseF(f[7], 0.5)));
      } else if (tag === "CP") {
        // CP,trk,param_id,val
        w.push(WOP.CUSTOM_PARAM);
        const trk = parseI(f[1], 0) & 0xff;
        const pid = parseI(f[2], 0) & 0xff;
        w.push(((pid << 8) | trk) >>> 0);
        w.push(f32ToU32(parseF(f[3], 0.0)));
      } else if (tag === "G") {
        // G,vol,fade,bpm,bph,play,mask
        w.push(WOP.MASTER);
        w.push(f32ToU32(parseF(f[1], 0.85)));
        w.push(f32ToU32(parseF(f[2], 1)));
        w.push(f32ToU32(parseF(f[3], 115)));
        w.push(f32ToU32(parseF(f[4], 0)));
        const play = parseI(f[5], 0) ? 1 : 0;
        const mask = parseI(f[6], 0) & 0xff;
        w.push(((mask << 8) | play) >>> 0);
      } else if (tag === "B") {
        w.push(WOP.BENCH_SETUP, parseI(f[1], 0) ? 1 : 0);
      }
    }

    return w.length > 0 ? new Uint32Array(w) : null;
  }

  // Format 24-float worklet telemetry into a compact single-line text record for MEMFS
  // readyState: 1 = active, 0 = waiting user gesture / loading, -1 = unsupported/failed (fallback to v1)
  function formatTelemetryLine(readyState, sr, data, initMs) {
    const r = typeof readyState === "number" ? readyState : readyState ? 1 : 0;
    if (!data || data.length < 24) {
      return (
        r +
        "," +
        Math.round(sr || 44100) +
        ",0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,1,1,1,1," +
        (initMs || 0).toFixed(1)
      );
    }
    const samplePos = Math.round(data[17]) + Math.round(data[18]) * 16777216;
    const nums = [
      r,
      Math.round(data[23] || sr || 44100),
      samplePos,
      Math.round(data[19]), // active_voices
      Math.round(data[20]), // xruns
      Math.round(data[21]), // cmd_drops
      Math.round(data[22]), // nan_resets
      // track_rms[0..3]
      data[0].toFixed(4),
      data[1].toFixed(4),
      data[2].toFixed(4),
      data[3].toFixed(4),
      // track_peak[0..3]
      data[4].toFixed(4),
      data[5].toFixed(4),
      data[6].toFixed(4),
      data[7].toFixed(4),
      // master rms/peak/gr
      data[8].toFixed(4),
      data[9].toFixed(4),
      data[10].toFixed(4),
      data[11].toFixed(4),
      data[12].toFixed(4),
      // pump_now[0..3]
      data[13].toFixed(4),
      data[14].toFixed(4),
      data[15].toFixed(4),
      data[16].toFixed(4),
      (initMs || 0).toFixed(1),
    ];
    return nums.join(",");
  }

  // Build standard 44.1 kHz stereo PCM RIFF/WAVE bytes from float32 L/R chunks
  function encodeWavBytes(chunksL, chunksR, totalFrames, sampleRate, bitDepth) {
    const bd = bitDepth === 24 ? 24 : 16;
    const bps = bd / 8;
    const blockAlign = 2 * bps;
    const dataBytes = totalFrames * blockAlign;
    const buf = new ArrayBuffer(44 + dataBytes);
    const dv = new DataView(buf);
    const u8 = new Uint8Array(buf);

    function writeStr(off, s) {
      for (let i = 0; i < s.length; i++) u8[off + i] = s.charCodeAt(i);
    }
    writeStr(0, "RIFF");
    dv.setUint32(4, 36 + dataBytes, true);
    writeStr(8, "WAVE");
    writeStr(12, "fmt ");
    dv.setUint32(16, 16, true);
    dv.setUint16(20, 1, true);
    dv.setUint16(22, 2, true);
    dv.setUint32(24, sampleRate, true);
    dv.setUint32(28, sampleRate * blockAlign, true);
    dv.setUint16(32, blockAlign, true);
    dv.setUint16(34, bd, true);
    writeStr(36, "data");
    dv.setUint32(40, dataBytes, true);

    let outOff = 44;
    let written = 0;
    for (let c = 0; c < chunksL.length && written < totalFrames; c++) {
      const cl = chunksL[c];
      const cr = chunksR[c];
      const n = Math.min(cl.length, totalFrames - written);
      for (let i = 0; i < n; i++) {
        let l = cl[i];
        let r = cr[i];
        if (l > 1) l = 1;
        else if (l < -1) l = -1;
        if (r > 1) r = 1;
        else if (r < -1) r = -1;
        if (bd === 24) {
          let sl = Math.round(l * 8388607);
          let sr = Math.round(r * 8388607);
          if (sl > 8388607) sl = 8388607;
          else if (sl < -8388608) sl = -8388608;
          if (sr > 8388607) sr = 8388607;
          else if (sr < -8388608) sr = -8388608;
          u8[outOff++] = sl & 0xff;
          u8[outOff++] = (sl >> 8) & 0xff;
          u8[outOff++] = (sl >> 16) & 0xff;
          u8[outOff++] = sr & 0xff;
          u8[outOff++] = (sr >> 8) & 0xff;
          u8[outOff++] = (sr >> 16) & 0xff;
        } else {
          let sl = Math.round(l * 32767);
          let sr = Math.round(r * 32767);
          if (sl > 32767) sl = 32767;
          else if (sl < -32768) sl = -32768;
          if (sr > 32767) sr = 32767;
          else if (sr < -32768) sr = -32768;
          dv.setInt16(outOff, sl, true);
          dv.setInt16(outOff + 2, sr, true);
          outOff += 4;
        }
      }
      written += n;
    }
    return u8;
  }

  function createBridge(opts) {
    opts = opts || {};
    const bridge = {
      supported:
        typeof AudioContext !== "undefined" || typeof webkitAudioContext !== "undefined",
      workletSupported:
        typeof AudioWorkletNode !== "undefined",
      wasmUrl: opts.wasmUrl || "pockidsp.wasm",
      workletUrl: opts.workletUrl || "pockidsp-worklet.js",
      wasmBytes: null,
      audioCtx: null,
      node: null,
      ready: false,
      starting: false,
      failed: false,
      lastError: null,
      sampleRate: 44100,
      initMs: 0,
      saveDir: null,
      moduleRef: null,
      pendingCmds: [],
      lastTelem: null,
    };

    function updateBanner(kind, text) {
      if (typeof document === "undefined") return;
      const el = document.getElementById("pmAudioBanner");
      if (!el) return;
      el.dataset.state = kind;
      el.innerHTML = text;
    }

    function resolveFS() {
      const mod = bridge.moduleRef;
      if (mod && mod.FS) return mod.FS;
      if (typeof root !== "undefined" && root && root.FS) return root.FS;
      return null;
    }

    function writeTelemetryMemfs() {
      const fs = resolveFS();
      if (!fs || !bridge.saveDir) return false;
      if (bridge.telemForSaveDir !== bridge.saveDir) {
        bridge.telemForSaveDir = bridge.saveDir;
        bridge.telemDir = bridge.saveDir.replace(/\/+$/, "");
        bridge.telemPath = bridge.telemDir + "/" + TELEM_FILE;
        bridge.lastTelemLine = null;
      }
      const dir = bridge.telemDir;
      const path = bridge.telemPath;
      let readyState = 0;
      if (bridge.failed || !bridge.supported || !bridge.workletSupported) {
        readyState = -1;
      } else if (bridge.ready && bridge.audioCtx && bridge.audioCtx.state === "running") {
        readyState = 1;
      }
      const line = formatTelemetryLine(
        readyState,
        bridge.sampleRate,
        bridge.lastTelem,
        bridge.initMs
      );
      if (line === bridge.lastTelemLine) return true;
      try {
        fs.writeFile(path, line);
        bridge.lastTelemLine = line;
        return true;
      } catch (_e) {
        try {
          if (typeof fs.mkdirTree === "function" && dir) {
            fs.mkdirTree(dir);
            fs.writeFile(path, line);
            bridge.lastTelemLine = line;
            return true;
          }
        } catch (_e2) {}
        return false;
      }
    }

    function sendWords(words) {
      if (!words || !words.length) return;
      if (bridge.node && bridge.ready) {
        bridge.node.port.postMessage({ type: "cmds", words: words }, [words.buffer]);
      } else {
        if (bridge.pendingCmds.length >= 64) bridge.pendingCmds.shift();
        bridge.pendingCmds.push(words);
      }
    }

    function flushPending() {
      if (!bridge.node || !bridge.ready) return;
      for (let i = 0; i < bridge.pendingCmds.length; i++) {
        const w = bridge.pendingCmds[i];
        bridge.node.port.postMessage({ type: "cmds", words: w }, [w.buffer]);
      }
      bridge.pendingCmds.length = 0;
    }

    function triggerDownload(relPath) {
      if (typeof document === "undefined" || typeof Blob === "undefined") return;
      const fs = resolveFS();
      if (!fs || !bridge.saveDir) return;
      const full = bridge.saveDir.replace(/\/+$/, "") + "/" + relPath.replace(/^\/+/, "");
      try {
        const bytes = fs.readFile(full);
        const blob = new Blob([bytes], { type: "audio/wav" });
        const url = URL.createObjectURL(blob);
        const a = document.createElement("a");
        a.href = url;
        a.download = relPath.split("/").pop() || "pockimusi.wav";
        document.body.appendChild(a);
        a.click();
        document.body.removeChild(a);
        setTimeout(() => URL.revokeObjectURL(url), 5000);
      } catch (e) {
        console.warn("[PockiDSP] download failed:", e);
      }
    }

    // Pre-fetch pockidsp.wasm immediately so user-gesture wake is instantaneous
    let wasmFetchPromise = null;
    function prefetchWasm() {
      if (bridge.wasmBytes) return Promise.resolve(bridge.wasmBytes);
      if (wasmFetchPromise) return wasmFetchPromise;
      if (typeof fetch !== "function") return Promise.resolve(null);
      wasmFetchPromise = fetch(bridge.wasmUrl)
        .then((r) => {
          if (!r.ok) throw new Error("HTTP " + r.status + " fetching " + bridge.wasmUrl);
          return r.arrayBuffer();
        })
        .then((buf) => {
          bridge.wasmBytes = buf;
          return buf;
        })
        .catch((err) => {
          bridge.lastError = err && err.message ? err.message : String(err);
          bridge.failed = true;
          writeTelemetryMemfs();
          updateBanner(
            "fallback",
            "<strong>Browser Audio Fallback:</strong> pockidsp.wasm unavailable (" +
              bridge.lastError +
              ") — using WebAudio v1."
          );
          return null;
        });
      return wasmFetchPromise;
    }

    async function startWorklet() {
      if (bridge.failed) return false;
      if (bridge.audioCtx) {
        if (bridge.audioCtx.state === "suspended" || bridge.audioCtx.state === "interrupted") {
          try {
            await bridge.audioCtx.resume();
            writeTelemetryMemfs();
            if (bridge.ready) {
              updateBanner(
                "active",
                "<strong>Audio Engine v2 Active (WASM AudioWorklet):</strong> " +
                  (bridge.sampleRate / 1000).toFixed(1) +
                  " kHz stereo · All 16 per-track FX, hall reverb, pump & brickwall limiter."
              );
            }
          } catch (_e) {}
        }
        return bridge.ready;
      }
      if (bridge.starting) return false;
      if (!bridge.supported || !bridge.workletSupported) {
        bridge.failed = true;
        bridge.lastError = "AudioWorklet unavailable in this browser";
        writeTelemetryMemfs();
        updateBanner(
          "fallback",
          "<strong>Browser Audio Fallback:</strong> AudioWorklet unavailable in this browser — using WebAudio v1."
        );
        return false;
      }

      bridge.starting = true;
      try {
        const Ctx = root.AudioContext || root.webkitAudioContext;
        let ctx;
        try {
          ctx = new Ctx({ latencyHint: "interactive" });
        } catch (_e) {
          ctx = new Ctx();
        }
        bridge.audioCtx = ctx;
        bridge.sampleRate = ctx.sampleRate || 44100;
        ctx.onstatechange = () => {
          if (ctx.state === "running" && bridge.ready) {
            setGestureHooksEnabled(false);
          } else if (ctx.state === "suspended" || ctx.state === "interrupted") {
            setGestureHooksEnabled(true);
          }
          writeTelemetryMemfs();
        };

        if (!ctx.audioWorklet || typeof ctx.audioWorklet.addModule !== "function") {
          throw new Error("ctx.audioWorklet.addModule missing");
        }

        const [wasmBuf] = await Promise.all([
          prefetchWasm(),
          ctx.audioWorklet.addModule(bridge.workletUrl),
        ]);
        if (!wasmBuf) throw new Error(bridge.lastError || "pockidsp.wasm failed to load");

        const node = new AudioWorkletNode(ctx, "pockidsp-processor", {
          numberOfInputs: 0,
          numberOfOutputs: 1,
          outputChannelCount: [2],
          processorOptions: { sampleRate: bridge.sampleRate },
        });
        node.connect(ctx.destination);
        bridge.node = node;

        node.port.onmessage = (ev) => {
          const msg = ev && ev.data;
          if (!msg) return;
          if (msg.type === "ready") {
            bridge.ready = true;
            bridge.sampleRate = msg.sampleRate || bridge.sampleRate;
            bridge.initMs = msg.initMs || 0;
            if (bridge.audioCtx && bridge.audioCtx.state === "running") {
              setGestureHooksEnabled(false);
            }
            flushPending();
            writeTelemetryMemfs();
            updateBanner(
              "active",
              "<strong>Audio Engine v2 Active (WASM AudioWorklet):</strong> " +
                (bridge.sampleRate / 1000).toFixed(1) +
                " kHz stereo · All 16 per-track FX, hall reverb, pump & brickwall limiter."
            );
          } else if (msg.type === "telem" && msg.data) {
            const prev = bridge.lastTelem;
            bridge.lastTelem = msg.data;
            writeTelemetryMemfs();
            // Return spent Float32Array buffer to the worklet for zero-alloc reuse
            if (prev && prev.buffer && prev.buffer.byteLength === 96 && bridge.node) {
              try {
                bridge.node.port.postMessage({ type: "telem_ack", buf: prev.buffer }, [prev.buffer]);
              } catch (_e) {}
            }
          } else if (msg.type === "error") {
            bridge.failed = true;
            bridge.lastError = msg.err || "worklet error";
            writeTelemetryMemfs();
            updateBanner(
              "fallback",
              "<strong>Browser Audio Fallback:</strong> " + bridge.lastError
            );
          }
        };

        // Pass a copy of wasmBytes (keeping bridge.wasmBytes reusable for offline export)
        const copy = wasmBuf.slice(0);
        node.port.postMessage(
          { type: "init", wasmBytes: copy, sampleRate: bridge.sampleRate, seed: 0x504f434b },
          [copy]
        );

        if (ctx.state === "suspended" || ctx.state === "interrupted") {
          await ctx.resume().catch(() => {});
        }
        bridge.starting = false;
        return true;
      } catch (err) {
        bridge.starting = false;
        bridge.failed = true;
        bridge.lastError = err && err.message ? err.message : String(err);
        writeTelemetryMemfs();
        console.warn("[PockiDSP] AudioWorklet init failed:", err);
        updateBanner(
          "fallback",
          "<strong>Browser Audio Fallback:</strong> " + bridge.lastError
        );
        return false;
      }
    }

    function handleLine(line) {
      if (typeof line !== "string" || !line.startsWith(PREFIX)) return false;
      const payload = line.slice(PREFIX.length);
      if (payload.startsWith("HELLO")) {
        const comma = payload.indexOf(",");
        if (comma !== -1) {
          bridge.saveDir = payload.slice(comma + 1).trim();
          bridge.telemDir = bridge.saveDir.replace(/\/+$/, "");
          bridge.telemPath = bridge.telemDir + "/" + TELEM_FILE;
          bridge.lastTelemLine = null;
        }
        writeTelemetryMemfs();
        return true;
      }
      if (payload.startsWith("DL:")) {
        triggerDownload(payload.slice(3).trim());
        return true;
      }
      const words = encodeBatch(payload, { dropTransient: !bridge.ready });
      if (words) sendWords(words);
      return true;
    }

    function attachModule(mod) {
      if (!mod || mod.__pockiDspAttached) return mod;
      mod.__pockiDspAttached = true;
      bridge.moduleRef = mod;
      const origPrint = typeof mod.print === "function" ? mod.print.bind(mod) : console.log;
      mod.print = function (text) {
        if (typeof text === "string" && text.startsWith(PREFIX)) {
          handleLine(text);
          return;
        }
        return origPrint(text);
      };
      return mod;
    }

    const GESTURE_EVENTS = ["pointerdown", "keydown", "touchstart", "mousedown", "gamepadconnected"];
    let gestureHooksAttached = false;
    function onUserGesture() {
      startWorklet();
    }
    function setGestureHooksEnabled(enable) {
      if (typeof window === "undefined") return;
      if (enable && !gestureHooksAttached) {
        gestureHooksAttached = true;
        for (let i = 0; i < GESTURE_EVENTS.length; i++) {
          window.addEventListener(GESTURE_EVENTS[i], onUserGesture, { passive: true });
        }
      } else if (!enable && gestureHooksAttached) {
        gestureHooksAttached = false;
        for (let i = 0; i < GESTURE_EVENTS.length; i++) {
          window.removeEventListener(GESTURE_EVENTS[i], onUserGesture, { passive: true });
        }
      }
    }

    function installGestureHooks() {
      if (typeof window === "undefined") return;
      setGestureHooksEnabled(true);
      // Poll briefly for already-connected gamepad button presses
      if (typeof navigator !== "undefined" && typeof navigator.getGamepads === "function") {
        const timer = setInterval(() => {
          if (bridge.ready || bridge.failed) {
            clearInterval(timer);
            return;
          }
          const pads = navigator.getGamepads();
          if (!pads) return;
          for (let i = 0; i < pads.length; i++) {
            const p = pads[i];
            if (p && p.buttons && p.buttons.some((b) => b && b.pressed)) {
              startWorklet();
              break;
            }
          }
        }, 250);
      }
    }

    bridge.encodeBatch = encodeBatch;
    bridge.formatTelemetryLine = formatTelemetryLine;
    bridge.encodeWavBytes = encodeWavBytes;
    bridge.handleLine = handleLine;
    bridge.attachModule = attachModule;
    bridge.startWorklet = startWorklet;
    bridge.prefetchWasm = prefetchWasm;
    bridge.writeTelemetryMemfs = writeTelemetryMemfs;
    bridge.installGestureHooks = installGestureHooks;
    return bridge;
  }

  if (typeof window !== "undefined") {
    const instance = createBridge();
    window.PockiDspBridge = instance;
    instance.prefetchWasm();
    instance.installGestureHooks();
  }

  if (typeof module !== "undefined" && module.exports) {
    module.exports = {
      WOP,
      PREFIX,
      TELEM_FILE,
      encodeBatch,
      formatTelemetryLine,
      encodeWavBytes,
      createBridge,
    };
  }
})(typeof globalThis !== "undefined" ? globalThis : window);
