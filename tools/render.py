#!/usr/bin/env python3
"""Render Pockimusi sounds to .wav files to listen to them without the device.

Supports both Audio Engine v1 (LuaJIT/LÖVE procedural SoundData via lupa) and
Audio Engine v2 (native C `libpockidsp` via ctypes), plus side-by-side loudness
and peak comparison (`--engine=both`).

    python3 tools/render.py                              # v1: every patch, drum and break
    python3 tools/render.py --engine=v2 bass_reese       # v2: one patch (stereo 16-bit WAV)
    python3 tools/render.py --engine=both patches        # v1 + v2 + RMS/peak comparison table
    python3 tools/render.py --engine=both drums          # every drum sound (v1 + v2)
    python3 tools/render.py --engine=both breaks         # every break on its default kit
    python3 tools/render.py --engine=v2 break:amen       # one break (add :KIT NAME for a kit)
    python3 tools/render.py --engine=v2 kit:FUNK BREAKS  # a two-bar test beat on a kit
"""
import ctypes
import json
import math
import os
import platform
import struct
import subprocess
import sys
import wave

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "renders")
SR = 44100
V2_SEED = 1337

BOOT = r"""
package.path = "pockimusi/?.lua;pockimusi/?/init.lua;tests/?.lua;" .. package.path
H = require("helpers")
H.captureSamples = true
M = H.fresh({ realSynth = true })
S = M.Synth
S:init()
S:ensureAllDrums()
Catalog = require("src.synth.catalog")

local function samples(sd)
    local out, n = {}, sd.n
    for i = 0, n - 1 do out[i + 1] = sd.samples[i] or 0.0 end
    return out, n
end

-- One held note of a patch: { samples }, bright = 0..1
function renderPatch(id, seconds, bright)
    local p = S:preparePatch(id)
    if not p or p.silent then return nil end
    local att, na = {}, 0
    if p.attack then att, na = samples(S.pools[p.attack].data) end
    local loop, nl, br, nb
    if p.loop then loop, nl = samples(S.loopPools[p.loop].data) end
    if p.bright then br, nb = samples(S.loopPools[p.bright].data) end
    local total = math.floor(seconds * 44100)
    if not p.loop then total = math.max(total, na) end
    local rel = math.max(0.02, p.release or 0.1)
    local holdEnd = p.loop and (total - math.floor(rel * 44100)) or total
    local out = {}
    local xf = math.max(0.004, p.xfade or 0.01)
    for i = 0, total - 1 do
        local t = i / 44100
        local s = (i < na) and att[i + 1] or 0.0
        if loop then
            local env = math.min(1.0, t / xf) * (p.sustain or 0.5)
            if i >= holdEnd then env = env * math.max(0.0, 1.0 - (i - holdEnd) / (rel * 44100)) end
            local l = loop[(i % nl) + 1]
            if br and bright > 0 then l = l + br[(i % nb) + 1] * bright end
            s = s + l * env
        end
        out[i + 1] = s
    end
    return out
end

function patchIds()
    local out = {}
    for _, id in ipairs(S.patchOrder) do
        if not S.patches[id].silent then out[#out + 1] = id end
    end
    return out
end

function patchMeta(id)
    local p = Catalog.PATCH_BY_ID[id]
    if not p then return nil end
    return { p.index, p.octave or 4, p.release or 0.15, p.hasBright and 1 or 0, p.hasLoop and 1 or 0 }
end

function hasBright(id) return S.patches[id].bright ~= nil end

function drumIds()
    local out = {}
    for _, item in ipairs(S.drumCatalog) do out[#out + 1] = item.id end
    return out
end

function drumMeta(id)
    local d = Catalog.DRUM_BY_ID[id]
    if not d then return nil end
    return { d.index, d.dur or 0.30 }
end

function drumSamples(id)
    local pool = S.pools[id]
    if not pool then return nil end
    return (samples(pool.data))
end

-- A pattern as hits { time, sound, vol, semis } (from src/breaks.lua when present)
function breakIds()
    local ok, B = pcall(require, "src.breaks")
    if not ok then return {} end
    local out = {}
    for _, b in ipairs(B.LIST) do out[#out + 1] = b.id end
    return out
end

function breakHits(id, kitName, bpm, loops)
    local B = require("src.breaks")
    return B.renderHits(id, kitName, bpm or 170, loops or 2)
end

function kitHits(kitName, bpm)
    local B = require("src.breaks")
    return B.renderHits("two_step", kitName, bpm or 170, 2)
end
"""


class PockiNoteOpts(ctypes.Structure):
    _fields_ = [
        ("attack_sec", ctypes.c_float),
        ("release_sec", ctypes.c_float),
        ("glide_from", ctypes.c_float),
        ("glide_rate", ctypes.c_float),
        ("bright", ctypes.c_float),
        ("move", ctypes.c_float),
        ("vibrato", ctypes.c_uint8),
        ("no_attack", ctypes.c_uint8),
        ("register_oct", ctypes.c_int8),
        ("voice_budget", ctypes.c_uint8),
        ("decay_mod", ctypes.c_float),
    ]


def find_native_lib():
    sys_name = platform.system().lower()
    mach = platform.machine().lower()
    if mach in ("amd64", "x86_64"):
        arch = "x86_64"
    elif mach in ("aarch64", "arm64"):
        arch = "aarch64"
    else:
        arch = mach

    if sys_name == "windows":
        plat_dir, fname = "windows-x64", "pockidsp.dll"
    elif sys_name == "darwin":
        plat_dir, fname = f"macos-{arch}", "libpockidsp.dylib"
    else:
        plat_dir, fname = f"linux-{arch}", "libpockidsp.so"

    candidates = [
        os.path.join(ROOT, "pockimusi", "libs", plat_dir, fname),
        os.path.join(ROOT, "pockimusi", "libs", fname),
        os.path.join(ROOT, "native", "zig-out", "libs", plat_dir, fname),
        os.path.join(ROOT, "native", "zig-out", "lib", fname),
    ]
    for p in candidates:
        if os.path.isfile(p):
            return p
    return None


class PockiV2:
    def __init__(self, lib_path=None):
        path = lib_path or find_native_lib()
        if not path:
            raise RuntimeError(
                "libpockidsp not found; build with `cd native && zig build` or `zig build libs`"
            )
        self.path = path
        lib = ctypes.CDLL(path)
        lib.pocki_mem_size.argtypes = []
        lib.pocki_mem_size.restype = ctypes.c_size_t
        lib.pocki_init.argtypes = [ctypes.c_void_p, ctypes.c_float, ctypes.c_uint32]
        lib.pocki_init.restype = ctypes.c_int
        lib.pocki_cmd_master.argtypes = [
            ctypes.c_void_p, ctypes.c_float, ctypes.c_float, ctypes.c_float,
            ctypes.c_uint8, ctypes.c_float, ctypes.c_uint8,
        ]
        lib.pocki_cmd_master.restype = ctypes.c_int
        lib.pocki_cmd_track_mix.argtypes = [
            ctypes.c_void_p, ctypes.c_uint8, ctypes.c_float, ctypes.c_float,
            ctypes.c_uint8, ctypes.c_uint8,
        ]
        lib.pocki_cmd_track_mix.restype = ctypes.c_int
        lib.pocki_cmd_note_on.argtypes = [
            ctypes.c_void_p, ctypes.c_uint64, ctypes.c_uint32, ctypes.c_uint8,
            ctypes.c_uint16, ctypes.c_float, ctypes.c_float, ctypes.POINTER(PockiNoteOpts),
        ]
        lib.pocki_cmd_note_on.restype = ctypes.c_int
        lib.pocki_cmd_note_off.argtypes = [
            ctypes.c_void_p, ctypes.c_uint64, ctypes.c_uint32, ctypes.c_float,
        ]
        lib.pocki_cmd_note_off.restype = ctypes.c_int
        lib.pocki_cmd_drum.argtypes = [
            ctypes.c_void_p, ctypes.c_uint64, ctypes.c_uint8, ctypes.c_uint16,
            ctypes.c_float, ctypes.c_float, ctypes.c_float, ctypes.c_float,
        ]
        lib.pocki_cmd_drum.restype = ctypes.c_int
        lib.pocki_render.argtypes = [
            ctypes.c_void_p, ctypes.POINTER(ctypes.c_float), ctypes.c_uint32,
        ]
        lib.pocki_render.restype = None

        self.lib = lib
        self.mem_size = lib.pocki_mem_size()
        # 16-byte aligned engine arena (matches pockidsp.h alignment invariant)
        self.arena = (ctypes.c_uint8 * (self.mem_size + 16))()
        base_addr = ctypes.addressof(self.arena)
        aligned_addr = (base_addr + 15) & ~15
        self.eng = ctypes.c_void_p(aligned_addr)
        lib.pocki_init(self.eng, float(SR), V2_SEED)

    def _reset(self, bpm=120.0):
        self.lib.pocki_init(self.eng, float(SR), V2_SEED)
        # Unity master + track volume to match raw v1 render.py output scale
        self.lib.pocki_cmd_master(self.eng, 1.0, 1.0, float(bpm), 1, 0.0, 0)
        self.lib.pocki_cmd_track_mix(self.eng, 1, 1.0, 0.0, 0, 0)

    def _render_frames(self, total_frames, events=None):
        """Render total_frames interleaved stereo floats, scheduling sorted events."""
        events = sorted(events or [], key=lambda e: e[0])
        ev_idx = 0
        ev_count = len(events)
        block = 256
        buf = (ctypes.c_float * (block * 2))()
        out = []
        done = 0
        while done < total_frames:
            n = min(block, total_frames - done)
            block_end = done + n
            while ev_idx < ev_count and events[ev_idx][0] < block_end:
                at_sample, fn = events[ev_idx]
                ev_idx += 1
                fn(at_sample)
            self.lib.pocki_render(self.eng, buf, n)
            out.extend(buf[: n * 2])
            done += n
        return out

    def render_patch(self, meta, seconds=1.6, bright=0.0):
        patch_idx, reg_oct, release_sec, has_bright, has_loop = meta
        self._reset(120.0)
        total_frames = max(256, int(seconds * SR))
        rel = max(0.02, float(release_sec))
        hold_end = max(1, total_frames - int(rel * SR)) if has_loop else total_frames
        opts = PockiNoteOpts(
            attack_sec=-1.0,
            release_sec=rel,
            glide_from=float("nan"),
            glide_rate=18.0,
            bright=float(bright if has_bright else 0.55),
            move=0.35,
            vibrato=0,
            no_attack=0,
            register_oct=int(reg_oct),
            voice_budget=0,
            decay_mod=1.0,
        )

        events = [
            (0, lambda s: self.lib.pocki_cmd_note_on(
                self.eng, s, 1, 1, int(patch_idx), 0.0, 1.0, ctypes.byref(opts)
            )),
        ]
        if has_loop:
            events.append((hold_end, lambda s: self.lib.pocki_cmd_note_off(self.eng, s, 1, 0.0)))
        return self._render_frames(total_frames, events)

    def render_drum(self, meta):
        drum_idx, dur = meta
        self._reset(120.0)
        total_frames = max(256, int(float(dur) * SR))
        events = [
            (0, lambda s: self.lib.pocki_cmd_drum(
                self.eng, s, 1, int(drum_idx), 0.0, 1.0, 1.0, 0.85
            )),
        ]
        return self._render_frames(total_frames, events)

    def render_hits(self, hits, drum_meta_map, bpm=170.0):
        self._reset(bpm)
        events = []
        end_frame = 256
        for t, sound, vol, semis in hits:
            meta = drum_meta_map.get(sound)
            if not meta:
                continue
            drum_idx, dur = meta
            start = int(float(t) * SR)
            ratio = 2.0 ** (float(semis) / 12.0)
            end_frame = max(end_frame, start + int(float(dur) * SR / max(0.25, ratio)) + 512)
            events.append((
                start,
                lambda s, di=drum_idx, sm=float(semis), v=float(vol):
                    self.lib.pocki_cmd_drum(self.eng, s, 1, int(di), sm, v, 1.0, 0.85),
            ))
        return self._render_frames(end_frame, events)


def compute_stats(data):
    if not data:
        return 0.0, 0.0
    sq = 0.0
    pk = 0.0
    for x in data:
        a = abs(x)
        if a > pk:
            pk = a
        sq += x * x
    return math.sqrt(sq / len(data)), pk


def write_wav(name, data, channels=1, peak_norm=False):
    os.makedirs(OUT, exist_ok=True)
    if peak_norm:
        peak = max((abs(x) for x in data), default=0.0)
        if peak > 0.98:
            scale = 0.98 / peak
            data = [x * scale for x in data]
    rms, peak = compute_stats(data)
    path = os.path.join(OUT, name + ".wav")
    with wave.open(path, "wb") as w:
        w.setnchannels(channels)
        w.setsampwidth(2)
        w.setframerate(SR)
        clamped = [int(max(-1.0, min(1.0, x)) * 32767) for x in data]
        w.writeframes(struct.pack(f"<{len(clamped)}h", *clamped))
    print(f"wrote {os.path.relpath(path, ROOT)}  (rms={rms:.4f}, pk={peak:.3f})")
    return rms, peak


def lua_list(t):
    return [t[i] for i in range(1, len(t) + 1)] if t is not None else None


def load_catalog_via_luajit():
    """Fallback metadata loader when lupa isn't installed (supports --engine=v2)."""
    script = r"""
package.path = "pockimusi/?.lua;pockimusi/?/init.lua;" .. package.path
local C = require("src.synth.catalog")
local B = require("src.breaks")
local function esc(s) return string.format("%q", tostring(s)) end
local parts = {}
local pList = {}
for _, p in ipairs(C.PATCHES) do
  if not p.silent then
    pList[#pList+1] = string.format("[%s,%d,%d,%.4f,%d,%d]",
      esc(p.id), p.index, p.octave or 4, p.release or 0.15, p.hasBright and 1 or 0, p.hasLoop and 1 or 0)
  end
end
parts[#parts+1] = '"patches":[' .. table.concat(pList, ",") .. ']'
local dList = {}
for _, d in ipairs(C.DRUMS) do
  dList[#dList+1] = string.format("[%s,%d,%.4f]", esc(d.id), d.index, d.dur or 0.30)
end
parts[#parts+1] = '"drums":[' .. table.concat(dList, ",") .. ']'
local bList = {}
for _, b in ipairs(B.LIST) do
  bList[#bList+1] = esc(b.id)
end
parts[#parts+1] = '"breaks":[' .. table.concat(bList, ",") .. ']'
io.write("{" .. table.concat(parts, ",") .. "}")
"""
    raw = subprocess.check_output(["luajit", "-e", script], cwd=ROOT, text=True)
    data = json.loads(raw)
    patches = {row[0]: tuple(row[1:]) for row in data["patches"]}
    patch_order = [row[0] for row in data["patches"]]
    drums = {row[0]: tuple(row[1:]) for row in data["drums"]}
    drum_order = [row[0] for row in data["drums"]]
    return patch_order, patches, drum_order, drums, data["breaks"]


def load_hits_via_luajit(kind, ident, kit_name=None, bpm=170):
    kit_expr = f"{json.dumps(kit_name)}" if kit_name else "nil"
    if kind == "break":
        call = f"B.renderHits({json.dumps(ident)}, {kit_expr}, {bpm}, 2)"
    else:
        call = f'B.renderHits("two_step", {json.dumps(ident)}, {bpm}, 2)'
    script = (
        'package.path = "pockimusi/?.lua;pockimusi/?/init.lua;" .. package.path; '
        'local B = require("src.breaks"); '
        f"local hits = {call}; "
        "local out = {}; "
        'for _, h in ipairs(hits) do out[#out+1] = string.format("[%.6f,%q,%.4f,%.4f]", h[1], h[2], h[3], h[4] or 0) end; '
        'io.write("[" .. table.concat(out, ",") .. "]")'
    )
    raw = subprocess.check_output(["luajit", "-e", script], cwd=ROOT, text=True)
    return json.loads(raw)


def mix_hits_v1(g, hits):
    cache = {}
    events = []
    end = 0
    for t, sound, vol, semis in hits:
        if sound not in cache:
            cache[sound] = lua_list(g.drumSamples(sound)) or []
        src = cache[sound]
        ratio = 2.0 ** (semis / 12.0)
        start = int(t * SR)
        length = int(len(src) / ratio)
        events.append((start, src, vol, ratio, length))
        end = max(end, start + length)
    out = [0.0] * (end + 1)
    for start, src, vol, ratio, length in events:
        for j in range(length):
            k = int(j * ratio)
            if k >= len(src):
                break
            out[start + j] += src[k] * vol
    return out


def parse_args(argv):
    engine = "v1"
    out_dir = OUT
    targets = []
    i = 0
    while i < len(argv):
        a = argv[i]
        if a.startswith("--engine="):
            engine = a.split("=", 1)[1].lower()
        elif a == "--engine" and i + 1 < len(argv):
            i += 1
            engine = argv[i].lower()
        elif a.startswith("--out="):
            out_dir = a.split("=", 1)[1]
        elif a == "--out" and i + 1 < len(argv):
            i += 1
            out_dir = argv[i]
        elif a in ("-h", "--help"):
            print(__doc__)
            sys.exit(0)
        else:
            targets.append(a)
        i += 1
    if engine not in ("v1", "v2", "both"):
        sys.exit(f"invalid --engine={engine!r} (expected v1, v2, or both)")
    return engine, out_dir, (targets or ["patches", "drums", "breaks"])


def main():
    global OUT
    os.chdir(ROOT)
    engine, out_dir, args = parse_args(sys.argv[1:])
    OUT = out_dir

    use_v1 = engine in ("v1", "both")
    use_v2 = engine in ("v2", "both")

    g = None
    if use_v1:
        try:
            try:
                from lupa.luajit21 import LuaRuntime
            except ImportError:
                from lupa import LuaRuntime
        except ImportError as exc:
            sys.exit(f"lupa is required for --engine={engine}: {exc}")
        lua = LuaRuntime()
        g = lua.globals()
        g.TEST_EMBEDDED = True
        lua.execute(BOOT)
        patch_order = lua_list(g.patchIds())
        patch_meta = {pid: tuple(lua_list(g.patchMeta(pid))) for pid in patch_order}
        drum_order = lua_list(g.drumIds())
        drum_meta = {did: tuple(lua_list(g.drumMeta(did))) for did in drum_order}
        break_order = lua_list(g.breakIds())
    else:
        patch_order, patch_meta, drum_order, drum_meta, break_order = load_catalog_via_luajit()

    v2 = PockiV2() if use_v2 else None
    comparisons = []

    def get_hits(kind, ident, kit_name=None):
        if g is not None:
            raw = g.breakHits(ident, kit_name, 170, 2) if kind == "break" else g.kitHits(ident, 170)
            return [(raw[i][1], raw[i][2], raw[i][3], raw[i][4] or 0.0) for i in range(1, len(raw) + 1)]
        return load_hits_via_luajit(kind, ident, kit_name, 170)

    def record(label, v1_stat, v2_stat):
        if v1_stat and v2_stat:
            comparisons.append((label, v1_stat[0], v2_stat[0], v1_stat[1], v2_stat[1]))

    def do_patch(pid):
        meta = patch_meta[pid]
        has_bright = bool(meta[3])
        s1 = s2 = None
        if use_v1:
            data = lua_list(g.renderPatch(pid, 1.6, 0))
            if data is not None:
                s1 = write_wav("patch_" + pid, data, channels=1)
        if use_v2:
            data2 = v2.render_patch(meta, 1.6, 0.0)
            s2 = write_wav("patch_" + pid + "_v2", data2, channels=2)
        record("patch:" + pid, s1, s2)
        if has_bright:
            b1 = b2 = None
            if use_v1:
                b1 = write_wav("patch_" + pid + "_bright", lua_list(g.renderPatch(pid, 1.6, 1.0)), channels=1)
            if use_v2:
                b2 = write_wav("patch_" + pid + "_bright_v2", v2.render_patch(meta, 1.6, 1.0), channels=2)
            record("patch:" + pid + ":bright", b1, b2)

    def do_drum(did):
        meta = drum_meta[did]
        s1 = s2 = None
        if use_v1:
            data = lua_list(g.drumSamples(did))
            if data is not None:
                s1 = write_wav("drum_" + did, data, channels=1)
        if use_v2:
            s2 = write_wav("drum_" + did + "_v2", v2.render_drum(meta), channels=2)
        record("drum:" + did, s1, s2)

    def do_break(spec):
        parts = spec.split(":")
        bid = parts[0]
        kit = parts[1] if len(parts) > 1 else None
        hits = get_hits("break", bid, kit)
        base = "break_" + bid + ("_" + kit.replace(" ", "_").lower() if kit else "")
        s1 = s2 = None
        if use_v1:
            s1 = write_wav(base, mix_hits_v1(g, hits), channels=1, peak_norm=True)
        if use_v2:
            s2 = write_wav(base + "_v2", v2.render_hits(hits, drum_meta, 170), channels=2, peak_norm=True)
        record("break:" + spec, s1, s2)

    def do_kit(kit):
        hits = get_hits("kit", kit)
        base = "kit_" + kit.replace(" ", "_").lower()
        s1 = s2 = None
        if use_v1:
            s1 = write_wav(base, mix_hits_v1(g, hits), channels=1, peak_norm=True)
        if use_v2:
            s2 = write_wav(base + "_v2", v2.render_hits(hits, drum_meta, 170), channels=2, peak_norm=True)
        record("kit:" + kit, s1, s2)

    for arg in args:
        if arg == "patches":
            for pid in patch_order:
                do_patch(pid)
        elif arg == "drums":
            for did in drum_order:
                do_drum(did)
        elif arg == "breaks":
            for bid in break_order:
                do_break(bid)
        elif arg.startswith("break:"):
            do_break(arg[len("break:"):])
        elif arg.startswith("kit:"):
            do_kit(arg[len("kit:"):])
        elif arg in patch_meta:
            do_patch(arg)
        elif arg in drum_meta:
            do_drum(arg)
        else:
            sys.exit("unknown sound: " + arg)

    if comparisons:
        print("\n=== V1 vs V2 RMS / Peak Comparison ===")
        print(f"{'SOUND':<26s} {'V1_RMS':>8s} {'V2_RMS':>8s} {'DIFF_dB':>8s} {'V1_PK':>7s} {'V2_PK':>7s}")
        for label, r1, r2, p1, p2 in comparisons:
            db = 20.0 * math.log10(r2 / r1) if (r1 > 1e-6 and r2 > 1e-6) else 0.0
            print(f"{label:<26s} {r1:8.4f} {r2:8.4f} {db:+8.2f} {p1:7.3f} {p2:7.3f}")


if __name__ == "__main__":
    main()
