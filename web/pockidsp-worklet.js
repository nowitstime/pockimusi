// ============================================================================
// web/pockidsp-worklet.js — Phase N6 AudioWorkletProcessor for pockidsp.wasm
//
// Runs the portable C99/C11 Audio Engine v2 (pockidsp.wasm, zero imports) on
// the browser's dedicated real-time audio rendering thread.
// Works without SharedArrayBuffer or COOP/COEP headers (plain GitHub Pages).
// ============================================================================

(function (globalScope) {
  "use strict";

  const TELEM_LEN = 24;
  const TELEM_EVERY_BLOCKS = 6; // ~16 ms at 44.1 / 48 kHz (128-frame blocks)
  const MAX_EARLY_QUEUE = 128;

  const BaseProcessor =
    typeof globalScope.AudioWorkletProcessor === "function"
      ? globalScope.AudioWorkletProcessor
      : class MockAudioWorkletProcessor {
          constructor() {
            this.port = {
              onmessage: null,
              postMessage() {},
            };
          }
        };

  class PockiDspProcessor extends BaseProcessor {
    constructor(options) {
      super(options);
      this._exports = null;
      this._memBuf = null;
      this._cmdPtr = 0;
      this._cmdCap = 0;
      this._outLPtr = 0;
      this._outRPtr = 0;
      this._cmdView = null;
      this._outLView = null;
      this._outRView = null;
      this._outL128 = null;
      this._outR128 = null;
      this._telemPtr = 0;
      this._telemView = null;
      this._telemPool = [new Float32Array(TELEM_LEN), new Float32Array(TELEM_LEN)];
      this._telemMsg = { type: "telem", data: null };
      this._telemXfer = [null];
      this._ready = false;
      this._earlyQueue = [];
      this._blockCount = 0;
      this._sr =
        (options && options.processorOptions && options.processorOptions.sampleRate) ||
        (typeof globalScope.sampleRate === "number" ? globalScope.sampleRate : 44100);

      this.port.onmessage = (ev) => this._onMessage(ev && ev.data ? ev.data : ev);
    }

    _refreshViews() {
      const ex = this._exports;
      if (!ex || !ex.memory) return;
      if (this._memBuf === ex.memory.buffer) return;
      this._memBuf = ex.memory.buffer;
      this._cmdView = new Uint32Array(this._memBuf, this._cmdPtr, this._cmdCap);
      this._outLView = new Float32Array(this._memBuf, this._outLPtr, 512);
      this._outRView = new Float32Array(this._memBuf, this._outRPtr, 512);
      this._outL128 = this._outLView.subarray(0, 128);
      this._outR128 = this._outRView.subarray(0, 128);
      if (this._telemPtr) {
        this._telemView = new Float32Array(this._memBuf, this._telemPtr, TELEM_LEN);
      }
    }

    _dispatchWords(words) {
      if (!words || !words.length || !this._exports) return;
      this._refreshViews();
      const ex = this._exports;
      const cap = this._cmdCap;
      if (words.length <= cap) {
        this._cmdView.set(words, 0);
        ex.wasm_push_cmds(words.length);
        return;
      }
      // Unlikely (> 4096 words in one frame): clamp safely at cap
      this._cmdView.set(words.subarray(0, cap), 0);
      ex.wasm_push_cmds(cap);
    }

    async _initWasm(wasmBytes, seed) {
      try {
        const t0 =
          typeof performance !== "undefined" && performance.now ? performance.now() : Date.now();
        const result = await WebAssembly.instantiate(wasmBytes, {});
        const instance = result.instance || result;
        const ex = instance.exports;
        const ok = ex.wasm_init(this._sr, (seed >>> 0) || 0x504f434b);
        if (!ok) {
          this.port.postMessage({ type: "error", err: "wasm_init returned 0" });
          return;
        }
        this._exports = ex;
        this._cmdPtr = ex.wasm_cmd_buf_ptr();
        this._cmdCap = ex.wasm_cmd_buf_cap();
        this._outLPtr = ex.wasm_out_l_ptr();
        this._outRPtr = ex.wasm_out_r_ptr();
        this._telemPtr = ex.wasm_telemetry_f32_ptr();
        this._memBuf = null;
        this._refreshViews();
        this._ready = true;

        // Drain any commands buffered while WASM was instantiating
        for (let i = 0; i < this._earlyQueue.length; i++) {
          this._dispatchWords(this._earlyQueue[i]);
        }
        this._earlyQueue.length = 0;

        const t1 =
          typeof performance !== "undefined" && performance.now ? performance.now() : Date.now();
        this.port.postMessage({
          type: "ready",
          sampleRate: this._sr,
          memBytes: ex.wasm_mem_size(),
          initMs: Math.max(0, t1 - t0),
        });
        this._postTelemetry();
      } catch (err) {
        this.port.postMessage({
          type: "error",
          err: err && err.message ? err.message : String(err),
        });
      }
    }

    _onMessage(msg) {
      if (!msg || typeof msg !== "object") return;
      if (msg.type === "init" && msg.wasmBytes) {
        if (typeof msg.sampleRate === "number" && msg.sampleRate > 0) {
          this._sr = msg.sampleRate;
        }
        this._initWasm(msg.wasmBytes, msg.seed);
      } else if (msg.type === "cmds" && msg.words) {
        const words =
          msg.words instanceof Uint32Array ? msg.words : new Uint32Array(msg.words);
        if (this._ready) {
          this._dispatchWords(words);
        } else if (this._earlyQueue.length < MAX_EARLY_QUEUE) {
          this._earlyQueue.push(words);
        }
      } else if (msg.type === "telem_ack" && msg.buf instanceof ArrayBuffer) {
        if (this._telemPool.length < 4 && msg.buf.byteLength === TELEM_LEN * 4) {
          this._telemPool.push(new Float32Array(msg.buf));
        }
      } else if (msg.type === "reset") {
        this._earlyQueue.length = 0;
        if (this._ready && this._exports) {
          this._exports.wasm_reset();
        }
      }
    }

    _postTelemetry() {
      if (!this._ready || !this._exports) return;
      this._refreshViews();
      // Always invoke wasm_telemetry_f32_ptr() so C refreshes the snapshot buffer
      const ptr = this._exports.wasm_telemetry_f32_ptr();
      if (!this._telemView || this._telemPtr !== ptr) {
        this._telemPtr = ptr;
        this._telemView = new Float32Array(this._exports.memory.buffer, ptr, TELEM_LEN);
      }
      const copy = this._telemPool.length > 0 ? this._telemPool.pop() : new Float32Array(TELEM_LEN);
      copy.set(this._telemView);
      this._telemMsg.data = copy;
      this._telemXfer[0] = copy.buffer;
      this.port.postMessage(this._telemMsg, this._telemXfer);
      this._telemMsg.data = null;
      this._telemXfer[0] = null;
    }

    process(_inputs, outputs) {
      const out = outputs && outputs[0];
      if (!out || out.length === 0) return true;
      const outL = out[0];
      const outR = out.length > 1 ? out[1] : null;
      const frames = outL.length;

      if (!this._ready || !this._exports) {
        outL.fill(0);
        if (outR) outR.fill(0);
        return true;
      }

      this._refreshViews();
      this._exports.wasm_render_planar(frames);
      outL.set(frames === 128 ? this._outL128 : this._outLView.subarray(0, frames));
      if (outR) {
        outR.set(frames === 128 ? this._outR128 : this._outRView.subarray(0, frames));
      }

      this._blockCount++;
      if (this._blockCount >= TELEM_EVERY_BLOCKS) {
        this._blockCount = 0;
        this._postTelemetry();
      }
      return true;
    }
  }

  if (typeof globalScope.registerProcessor === "function") {
    globalScope.registerProcessor("pockidsp-processor", PockiDspProcessor);
  }

  if (typeof module !== "undefined" && module.exports) {
    module.exports = { PockiDspProcessor };
  }
})(typeof globalThis !== "undefined" ? globalThis : self);
