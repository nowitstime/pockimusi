#!/usr/bin/env node
// ============================================================================
// tests/test_wasm_bridge.js — Phase N6 End-to-End WASM + Worklet + Bridge Test
//
// Verifies the real compiled `pockidsp.wasm`, `web/pockidsp-worklet.js`,
// `web/pockidsp-bridge.js`, and `tools/web_theme.py` together under Node.js.
// ============================================================================

"use strict";

const assert = require("assert");
const fs = require("fs");
const os = require("os");
const path = require("path");
const { execFileSync } = require("child_process");

const repoRoot = path.resolve(__dirname, "..");
const wasmPath =
  process.argv[2] ||
  path.join(repoRoot, "native", "zig-out", "libs", "wasm", "pockidsp.wasm");

const { PockiDspProcessor } = require(path.join(repoRoot, "web", "pockidsp-worklet.js"));
const BridgeMod = require(path.join(repoRoot, "web", "pockidsp-bridge.js"));

async function run() {
  console.log("=== Phase N6 WASM + AudioWorklet + Bridge tests ===");

  // 1. Verify pockidsp.wasm binary has ZERO imports
  assert(fs.existsSync(wasmPath), "pockidsp.wasm exists at " + wasmPath);
  const wasmBytes = fs.readFileSync(wasmPath);
  const mod = new WebAssembly.Module(wasmBytes);
  const imports = WebAssembly.Module.imports(mod);
  assert.strictEqual(imports.length, 0, "pockidsp.wasm must have 0 imports");
  console.log(`  PASS  wasm zero-imports (${wasmBytes.length} bytes)`);

  // 2. Wire real PockiDspProcessor <-> real createBridge() with mock Emscripten Module + MEMFS
  const memfs = new Map();
  const printedRegular = [];
  const fakeModule = {
    print(line) {
      printedRegular.push(line);
    },
    FS: {
      writeFile(p, data) {
        memfs.set(p, data);
      },
      readFile(p) {
        return memfs.get(p);
      },
    },
  };

  const bridge = BridgeMod.createBridge();
  bridge.supported = true;
  bridge.workletSupported = true;
  bridge.attachModule(fakeModule);

  const processor = new PockiDspProcessor({ processorOptions: { sampleRate: 44100 } });
  let readyInfo = null;
  let lastTelemMsg = null;

  processor.port.postMessage = (msg) => {
    if (msg.type === "ready") {
      readyInfo = msg;
      bridge.ready = true;
      bridge.sampleRate = msg.sampleRate;
      bridge.initMs = msg.initMs;
      bridge.audioCtx = { state: "running" };
      bridge.node = {
        port: {
          postMessage(m) {
            processor._onMessage(m);
          },
        },
      };
      // Flush any commands queued prior to ready
      for (const w of bridge.pendingCmds) {
        processor._onMessage({ type: "cmds", words: w });
      }
      bridge.pendingCmds.length = 0;
      bridge.writeTelemetryMemfs();
    } else if (msg.type === "telem") {
      lastTelemMsg = msg.data;
      bridge.lastTelem = msg.data;
      bridge.writeTelemetryMemfs();
    } else if (msg.type === "error") {
      throw new Error("Worklet error: " + msg.err);
    }
  };

  // Send HELLO via Module.print (as backend_web.lua does) and regular print pass-through
  fakeModule.print("normal boot log");
  assert.strictEqual(printedRegular.length, 1, "non-PDSP lines pass through to original print");
  fakeModule.print("@@PDSP:HELLO,/fake/save");
  assert.strictEqual(printedRegular.length, 1, "@@PDSP lines are intercepted cleanly");
  assert.strictEqual(bridge.saveDir, "/fake/save", "bridge captured saveDir from HELLO");

  // Initialize WASM inside worklet processor (using ArrayBuffer copy)
  const ab = wasmBytes.buffer.slice(wasmBytes.byteOffset, wasmBytes.byteOffset + wasmBytes.byteLength);
  processor._onMessage({ type: "init", wasmBytes: ab, sampleRate: 44100, seed: 1337 });

  // Wait for async WebAssembly.instantiate inside _initWasm
  for (let i = 0; i < 50 && !readyInfo; i++) {
    await new Promise((r) => setTimeout(r, 10));
  }
  assert(readyInfo, "worklet emitted ready message");
  assert.strictEqual(readyInfo.sampleRate, 44100, "worklet sampleRate");
  assert(readyInfo.memBytes > 2000000, "worklet memBytes reported");
  console.log(`  PASS  worklet init (arena=${readyInfo.memBytes} B, init=${readyInfo.initMs.toFixed(1)} ms)`);

  // 3. Push a rich batched @@PDSP frame exercising Master, Track Mix, Track FX (chorus/echo/space/punch),
  //    NoteOn + Pitch + Tone + Wobble, and Electronic + Acoustic PCM Drums
  const batchLine =
    "@@PDSP:" +
    [
      "G,0.85,1,120,0,1,0",
      "M,1,0.85,-0.2,0,1",
      "M,2,0.85,0.2,0,3",
      "XX,1,0,1,1,0.35,0.30,0.12", // TONE (3-param TRACK_FX_EX)
      "XX,1,1,11,1,0.45,0.40,0.85", // CRUSH (Wave 2 FX)
      "XX,1,2,6,1,0.50,0.40,0.65", // CHORUS
      "XX,1,3,16,1,0.55,0.65,0.65", // SHIMMER (Wave 2 FX)
      "XX,2,2,9,1,0.50,0.25,0.55", // ECHO
      "CP,2,0,4", // Custom synth wave = SUPER
      "CP,2,3,0.75", // Custom synth cutoff
      "N,0,1,1,14,0,0.85,0.01,0.3,_,18,0.7,0.5,1,0,4,1", // pad_warm
      "N,128,2,2,43,0,0.9,0.01,0.3,-12,24,0.8,0.4,0,0,3,1", // custom_1 with glide
      "P,256,2,5,20,0",
      "T,256,2,0.9,0.6",
      "W,256,2,4,0.7,1,1",
      "D,0,1,1,0,0.95,1,1", // kick_808
      "D,256,1,6,0,0.90,1,1", // kick_funk (acoustic PCM drum)
    ].join(";");

  fakeModule.print(batchLine);

  // Render 60 AudioWorklet blocks (60 * 128 = 7680 frames ~ 174 ms)
  const outL = new Float32Array(128);
  const outR = new Float32Array(128);
  const chunksL = [];
  const chunksR = [];
  let peak = 0;
  let sqL = 0;
  let sqR = 0;
  let sqDiff = 0;
  const totalFrames = 60 * 128;

  for (let b = 0; b < 60; b++) {
    outL.fill(0);
    outR.fill(0);
    processor.process([], [[outL, outR]]);
    chunksL.push(new Float32Array(outL));
    chunksR.push(new Float32Array(outR));
    for (let i = 0; i < 128; i++) {
      const l = outL[i];
      const r = outR[i];
      assert(Number.isFinite(l) && Number.isFinite(r), "worklet audio sample is finite");
      const a = Math.max(Math.abs(l), Math.abs(r));
      if (a > peak) peak = a;
      sqL += l * l;
      sqR += r * r;
      const d = l - r;
      sqDiff += d * d;
    }
  }

  const rmsL = Math.sqrt(sqL / totalFrames);
  const rmsR = Math.sqrt(sqR / totalFrames);
  const diffRms = Math.sqrt(sqDiff / totalFrames);
  assert(rmsL > 0.02 && rmsR > 0.02, `stereo audio non-silent (rmsL=${rmsL}, rmsR=${rmsR})`);
  assert(diffRms > 0.002, `true stereo spread L!=R (diffRms=${diffRms})`);
  assert(peak <= 0.968, `brickwall limiter ceiling respected (peak=${peak})`);
  console.log(
    `  PASS  worklet stereo render (rms=${rmsL.toFixed(3)}/${rmsR.toFixed(3)}, diff=${diffRms.toFixed(3)}, peak=${peak.toFixed(3)})`
  );

  // 4. Verify telemetry written to Emscripten MEMFS matches exact format expected by backend_web.lua
  const telemText = memfs.get("/fake/save/_pockidsp_telem.txt");
  assert(typeof telemText === "string" && telemText.length > 20, "MEMFS telemetry file written");
  const fields = telemText.split(",").map(Number);
  assert(fields.length >= 25, "telemetry has 25 numeric fields");
  assert.strictEqual(fields[0], 1, "ready == 1");
  assert.strictEqual(fields[1], 44100, "sampleRate == 44100");
  assert.strictEqual(fields[2], totalFrames, "exact sample_pos == " + totalFrames);
  assert(fields[3] >= 2, "active_voices >= 2");
  assert.strictEqual(fields[6], 0, "nan_resets == 0");
  assert(fields[15] > 0.01 && fields[16] > 0.01, "master L/R RMS populated in MEMFS");
  console.log(`  PASS  MEMFS telemetry round-trip (sample_pos=${fields[2]}, voices=${fields[3]}, nan=${fields[6]})`);

  // 5. Verify reset (R) zeroes output immediately
  fakeModule.print("@@PDSP:R");
  processor.process([], [[outL, outR]]);
  let resetPeak = 0;
  for (let i = 0; i < 128; i++) {
    resetPeak = Math.max(resetPeak, Math.abs(outL[i]), Math.abs(outR[i]));
  }
  assert.strictEqual(resetPeak, 0, "WOP_RESET zeroes audio immediately");
  console.log("  PASS  WOP_RESET immediate silence");

  // 6. Verify browser RIFF/WAVE encoder (16-bit & 24-bit)
  const wav16 = BridgeMod.encodeWavBytes(chunksL, chunksR, totalFrames, 44100, 16);
  assert.strictEqual(wav16.length, 44 + totalFrames * 4, "16-bit WAV exact byte length");
  assert.strictEqual(String.fromCharCode(...wav16.slice(0, 4)), "RIFF", "16-bit RIFF magic");
  assert.strictEqual(String.fromCharCode(...wav16.slice(8, 12)), "WAVE", "16-bit WAVE magic");
  const wav24 = BridgeMod.encodeWavBytes(chunksL, chunksR, totalFrames, 44100, 24);
  assert.strictEqual(wav24.length, 44 + totalFrames * 6, "24-bit WAV exact byte length");
  console.log("  PASS  browser WAV encoder (16-bit & 24-bit)");

  // 7. Verify tools/web_theme.py stages assets and wires bridge cleanly into mock love.js index.html
  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), "pockimusi-web-"));
  try {
    const mockHtml = `<!doctype html><html><head><title>Pockimusi</title></head><body><center><h1>Pockimusi</h1><canvas id="canvas"></canvas></center><script>var Module = { print: console.log };</script><script src="love.js"></script></body></html>`;
    fs.writeFileSync(path.join(tmpDir, "index.html"), mockHtml, "utf8");
    execFileSync(
      "python3",
      [path.join(repoRoot, "tools", "web_theme.py"), tmpDir, "--wasm", wasmPath],
      { stdio: "pipe" }
    );
    assert(fs.existsSync(path.join(tmpDir, "pockidsp.wasm")), "web_theme copied pockidsp.wasm");
    assert(fs.existsSync(path.join(tmpDir, "pockidsp-worklet.js")), "web_theme copied pockidsp-worklet.js");
    assert(fs.existsSync(path.join(tmpDir, "pockidsp-bridge.js")), "web_theme copied pockidsp-bridge.js");
    const themed = fs.readFileSync(path.join(tmpDir, "index.html"), "utf8");
    assert(themed.includes('<script src="pockidsp-bridge.js"></script>'), "bridge script tag injected");
    assert(themed.includes("PockiDspBridge.attachModule(Module)"), "Module hook injected before love.js");
    assert(themed.includes('id="pmAudioBanner"'), "Audio Engine v2 status banner injected");
    assert(!themed.includes("disabled in WebAudio"), "old EFX-disabled warning removed");
    console.log("  PASS  tools/web_theme.py staging & HTML injection");
  } finally {
    fs.rmSync(tmpDir, { recursive: true, force: true });
  }

  // 8. Verify pre-gesture transient note/drum dropping & fallback MEMFS telemetry (-1)
  {
    const memfs2 = new Map();
    const mod2 = {
      print() {},
      FS: {
        writeFile(p, d) { memfs2.set(p, d); },
        readFile(p) { return memfs2.get(p); },
      },
    };
    const b2 = BridgeMod.createBridge();
    b2.supported = true;
    b2.workletSupported = true;
    b2.attachModule(mod2);
    mod2.print("@@PDSP:HELLO,/fake2");
    assert.strictEqual(b2.ready, false, "bridge starts not ready");
    // Transient-only batch before ready must be dropped (zero pending bursts)
    mod2.print("@@PDSP:N,0,1,1,14,0,0.8,0.01,0.3,_,18,0.5,0,0,0,4,1;D,0,1,1,0,0.9,1,1");
    assert.strictEqual(b2.pendingCmds.length, 0, "pre-gesture transient N/D commands dropped");
    // Persistent mix/master config before ready is preserved
    mod2.print("@@PDSP:G,0.85,1,120,0,1,0;D,0,1,1,0,0.9,1,1");
    assert.strictEqual(b2.pendingCmds.length, 1, "pre-gesture persistent G command preserved");
    assert.strictEqual(b2.pendingCmds[0][0], BridgeMod.WOP.MASTER, "only MASTER opcode kept");
    // Simulated unsupported/failed state writes ready=-1 to MEMFS
    b2.failed = true;
    b2.writeTelemetryMemfs();
    const t2 = memfs2.get("/fake2/_pockidsp_telem.txt");
    assert(typeof t2 === "string" && t2.startsWith("-1,"), "failure writes -1 to MEMFS for v1 fallback");
    console.log("  PASS  pre-gesture transient filter & failure MEMFS fallback");
  }

  console.log("Result: all Phase N6 WASM/Worklet/Bridge tests passed");
}

run().catch((err) => {
  console.error("FAIL:", err);
  process.exit(1);
});
