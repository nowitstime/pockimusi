-- ============================================================================
-- src/synth/catalog.lua — Backend-Agnostic Audio Catalog & Constants (Phase N0)
--
-- Single source of truth for sound metadata shared across audio backends
-- (backend_love, backend_native, backend_web):
--   • FX_CATALOG / FX_BY_ID / FX_SEND_ORDER / isFilterFx
--   • PUMP_LEVELS / PUMP_FALLBACK_BEATS
--   • CHOKE_GROUP / CHOKEABLE
--   • PATCH_GROUPS / PATCHES / PATCH_BY_ID / PATCH_ORDER  (34 pitched patches)
--   • DRUMS / DRUM_BY_ID / KICK_SOUNDS                    (40 drum sounds)
--
-- Every entry carries a deterministic 1-based `index` matching the order in
-- `native/src/presets.c` (Phase N3). Backends clone entries when attaching
-- runtime buffers so Catalog itself stays immutable across test runs.
-- ============================================================================

local Catalog = {}

-- ----------------------------------------------------------------------------
-- Per-track effects (4 swappable slots on Track page: X, Y, A, B; 16 pedals,
-- 2 musical macro parameters each mapped cleanly onto the 3-param C99 DSP)
-- ----------------------------------------------------------------------------
local ECHO_DIV_LABELS = { "1/8", "DOT 1/8", "1/4", "DOT 1/4", "1/2" }
local GATE_PAT_LABELS = { "1/8", "OFFBEAT", "TRANCE", "HOUSE", "STUTTER" }

local function clamp01(v)
    if not v or v ~= v then return 0.0 end
    if v < 0.0 then return 0.0 elseif v > 1.0 then return 1.0 end
    return v
end
local function fmtPct(v)
    return string.format("%d%%", math.floor((v or 0) * 100 + 0.5))
end
local function fmtHz(hz)
    if hz >= 1000 then return string.format("%.1fkHz", hz / 1000) end
    return string.format("%dHz", math.floor(hz + 0.5))
end
local function fmtToneCut(v) return fmtHz(18000 * (2 ^ (-(v or 0.5) * 6.49))) end
local function fmtHpfCut(v)  return fmtHz(30 * (2 ^ ((v or 0.5) * 7.06))) end
local function fmtRadioHz(v) return fmtHz(350 * (2 ^ ((v or 0.5) * 3.0))) end
local function fmtRingHz(v)  return fmtHz(60 * (2 ^ ((v or 0.5) * 3.91))) end
local function fmtBits(v)    return string.format("%.1f BIT", 14.0 - (v or 0.5) * 11.5) end
local function fmtRate(v)    return string.format("%.1fx", 1.0 + (v or 0.4) * (v or 0.4) * 22.0) end
local function fmtMs(lo, span)
    return function(v) return string.format("%dms", math.floor(lo + (v or 0.5) * span + 0.5)) end
end
local function fmtLfo(lo, span)
    return function(v) return string.format("%.1fHz", lo + (v or 0.5) * span) end
end
local function fmtTremHz(v)  return string.format("%.1fHz", 0.8 * (2 ^ ((v or 0.5) * 4.1))) end
local function fmtEnum(labels)
    return function(v)
        local i = math.floor((v or 0) * (#labels - 0.01)) + 1
        if i < 1 then i = 1 elseif i > #labels then i = #labels end
        return labels[i]
    end
end

Catalog.FX_CATALOG = {
    { id = "tone",    label = "TONE",    full = "LOW-PASS WARMTH FILTER",  scope = "LOW-PASS",    group = "FILTER", isFilter = true,
      cParams = function(p1, p2) return p1, p2, 0.12 end,
      params = {
          { id = "cutoff", label = "CUTOFF", default = 0.50, fmt = fmtToneCut },
          { id = "peak",   label = "PEAK",   default = 0.30, fmt = fmtPct },
      } },
    { id = "hpf",     label = "LOW CUT", full = "HIGH-PASS BASS CLEANER",  scope = "HIGH-PASS",   group = "FILTER", isFilter = true,
      cParams = function(p1, p2) return p1, p2, 0.10 end,
      params = {
          { id = "cutoff", label = "CUTOFF", default = 0.50, fmt = fmtHpfCut },
          { id = "peak",   label = "PEAK",   default = 0.25, fmt = fmtPct },
      } },
    { id = "radio",   label = "RADIO",   full = "LO-FI MEGAPHONE FILTER",  scope = "BAND-PASS",   group = "FILTER", isFilter = true, zeroOff = false,
      cParams = function(p1, p2) return p1, p2, 0.45 end,
      params = {
          { id = "tuning", label = "TUNING", default = 0.50, fmt = fmtRadioHz },
          { id = "grit",   label = "GRIT",   default = 0.50, fmt = fmtPct },
      } },
    { id = "drive",   label = "DRIVE",   full = "WARM OVERDRIVE",          scope = "OVERDRIVE",   group = "GRIT",
      cParams = function(p1, p2) return p1, p2, 1.00 end,
      params = {
          { id = "gain",   label = "GAIN",   default = 0.50, fmt = fmtPct },
          { id = "tone",   label = "TONE",   default = 0.55, fmt = fmtPct },
      } },
    { id = "punch",   label = "PUNCH",   full = "PUNCHY COMPRESSOR",       scope = "COMPRESSOR",  group = "GRIT",
      cParams = function(p1, p2) return p1, p2, 0.45 end,
      params = {
          { id = "squash", label = "SQUASH", default = 0.50, fmt = fmtPct },
          { id = "snap",   label = "SNAP",   default = 0.25, fmt = fmtMs(1, 24) },
      } },
    { id = "chorus",  label = "CHORUS",  full = "WIDE STEREO DETUNE",      scope = "CHORUS",      group = "MOD",
      cParams = function(p1, p2) return p1, p2, 0.65 end,
      params = {
          { id = "depth",  label = "DEPTH",  default = 0.50, fmt = fmtPct },
          { id = "speed",  label = "SPEED",  default = 0.40, fmt = fmtLfo(0.2, 3.4) },
      } },
    { id = "flange",  label = "FLANGE",  full = "JET SWEEP FLANGER",       scope = "JET FLANGE",  group = "MOD",
      cParams = function(p1, p2) return p1, p2, 0.58 end,
      params = {
          { id = "depth",  label = "DEPTH",  default = 0.50, fmt = fmtPct },
          { id = "speed",  label = "SPEED",  default = 0.35, fmt = fmtLfo(0.08, 2.1) },
      } },
    { id = "ring",    label = "RING",    full = "METALLIC RING MOD",       scope = "RING MOD",    group = "MOD", zeroOff = false,
      cParams = function(p1, p2) return p1, 0.65, p2 end,
      params = {
          { id = "pitch",  label = "PITCH",  default = 0.50, fmt = fmtRingHz },
          { id = "mix",    label = "MIX",    default = 0.70, fmt = fmtPct },
      } },
    { id = "echo",    label = "ECHO",    full = "TEMPO STEREO DELAY",      scope = "DELAY TAPS",  group = "SPACE",
      cParams = function(p1, p2) return p1, p2, clamp01(0.42 + p1 * 0.28) end,
      params = {
          { id = "mix",    label = "MIX",    default = 0.40, fmt = fmtPct },
          { id = "timing", label = "TIMING", default = 0.25, fmt = fmtEnum(ECHO_DIV_LABELS), step = 0.25 },
      } },
    { id = "space",   label = "SPACE",   full = "HALL REVERB",             scope = "HALL TAIL",   group = "SPACE",
      cParams = function(p1, p2) return p1, 0.40, p2 end,
      params = {
          { id = "mix",    label = "MIX",    default = 0.50, fmt = fmtPct },
          { id = "size",   label = "SIZE",   default = 0.55, fmt = fmtPct },
      } },
    { id = "crush",   label = "CRUSH",   full = "LO-FI BITCRUSHER",        scope = "BITCRUSH",    group = "GRIT", zeroOff = false,
      cParams = function(p1, p2) return p1, p2, 0.88 end,
      params = {
          { id = "bits",   label = "BITS",   default = 0.50, fmt = fmtBits },
          { id = "grit",   label = "GRIT",   default = 0.40, fmt = fmtRate },
      } },
    { id = "tape",    label = "TAPE",    full = "WARM TAPE & WOBBLE",      scope = "TAPE WARMTH", group = "GRIT",
      cParams = function(p1, p2) return p1, p2, clamp01(0.30 + p1 * 0.35) end,
      params = {
          { id = "warmth", label = "WARMTH", default = 0.50, fmt = fmtPct },
          { id = "wobble", label = "WOBBLE", default = 0.40, fmt = fmtPct },
      } },
    { id = "phaser",  label = "PHASER",  full = "4-STAGE PHASE SWEEP",     scope = "PHASE SWEEP", group = "MOD", zeroOff = false,
      cParams = function(p1, p2) return p1, p2, 0.55 end,
      params = {
          { id = "speed",  label = "SPEED",  default = 0.45, fmt = fmtLfo(0.12, 4.2) },
          { id = "depth",  label = "DEPTH",  default = 0.65, fmt = fmtPct },
      } },
    { id = "trem",    label = "TREMOLO", full = "TREMOLO & AUTO-PAN",      scope = "TREMOLO",     group = "MOD",
      cParams = function(p1, p2) return p1, p2, 0.55 end,
      params = {
          { id = "depth",  label = "DEPTH",  default = 0.60, fmt = fmtPct },
          { id = "speed",  label = "SPEED",  default = 0.50, fmt = fmtTremHz },
      } },
    { id = "gate",    label = "GATE",    full = "RHYTHMIC CHOPPER",        scope = "RHYTHM GATE", group = "MOD",
      cParams = function(p1, p2) return p1, p2, 0.30 end,
      params = {
          { id = "depth",  label = "DEPTH",  default = 0.80, fmt = fmtPct },
          { id = "rhythm", label = "RHYTHM", default = 0.25, fmt = fmtEnum(GATE_PAT_LABELS), step = 0.25 },
      } },
    { id = "shimmer", label = "SHIMMER", full = "OCTAVE HALO REVERB",      scope = "OCTAVE HALO", group = "SPACE",
      cParams = function(p1, p2) return p1, p2, 0.68 end,
      params = {
          { id = "mix",     label = "MIX",     default = 0.50, fmt = fmtPct },
          { id = "sparkle", label = "SPARKLE", default = 0.65, fmt = fmtPct },
      } },
}
Catalog.FX_BY_ID = {}
for i, def in ipairs(Catalog.FX_CATALOG) do
    def.index = i
    Catalog.FX_BY_ID[def.id] = def
end
Catalog.FX_SEND_ORDER = {
    "space", "shimmer", "echo", "chorus", "flange", "phaser",
    "ring", "trem", "gate", "punch", "tape", "crush", "drive",
}

function Catalog.isFilterFx(id)
    local def = Catalog.FX_BY_ID[id]
    return def and def.isFilter == true or false
end

function Catalog.getFxParamDefault(fxId, pIdx)
    local def = Catalog.FX_BY_ID[fxId]
    local ps = def and def.params and def.params[pIdx]
    return ps and ps.default or 0.5
end

function Catalog.formatFxParam(fxId, pIdx, val)
    local def = Catalog.FX_BY_ID[fxId]
    local ps = def and def.params and def.params[pIdx]
    if ps and ps.fmt then return ps.fmt(val) end
    return fmtPct(val)
end

-- Map the 2 musical UI knobs (p1, p2) onto the 3-parameter C99 DSP engine (c0, c1, c2)
function Catalog.resolveFxCParams(fxId, p1, p2)
    local def = Catalog.FX_BY_ID[fxId]
    local v1 = clamp01(p1 ~= nil and p1 or Catalog.getFxParamDefault(fxId, 1))
    local v2 = clamp01(p2 ~= nil and p2 or Catalog.getFxParamDefault(fxId, 2))
    if def and def.cParams then
        return def.cParams(v1, v2)
    end
    return v1, v2, 0.5
end

-- ----------------------------------------------------------------------------
-- Custom Synth Patch (patch index 43): 3 symmetrical 2-dial sections, 6 macros
-- Drives all 13 underlying C99 synth parameters via Catalog.resolveCustomCParams
-- ----------------------------------------------------------------------------
Catalog.CUSTOM_WAVES = { "SAW", "SQUARE", "TRIANGLE", "SINE", "SUPERSAW", "PULSE" }

Catalog.CUSTOM_SECTIONS = {
    { id = "TONE",   label = "TONE",   full = "OSCILLATOR & WIDTH", params = { "wave", "width" } },
    { id = "FILTER", label = "FILTER", full = "BRIGHTNESS & BITE",  params = { "bright", "bite" } },
    { id = "FEEL",   label = "FEEL",   full = "SHAPE & MOTION",     params = { "shape", "motion" } },
}

local function fmtCustomWave(v)
    local i = math.floor((v or 0) + 0.5) + 1
    if i < 1 then i = 1 elseif i > #Catalog.CUSTOM_WAVES then i = #Catalog.CUSTOM_WAVES end
    return Catalog.CUSTOM_WAVES[i]
end
local function fmtCustomBright(v) return fmtHz(90 * (2 ^ ((v or 0.65) * 7.33))) end
local SHAPE_LABELS = { "PLUCK", "SNAPPY", "PUNCH", "HOLD", "BRASS", "SWELL", "PAD" }
local function fmtCustomShape(v)
    local i = math.floor(clamp01(v) * (#SHAPE_LABELS - 0.01)) + 1
    return SHAPE_LABELS[i]
end

Catalog.CUSTOM_PARAMS = {
    { id = "wave",   section = "TONE",   label = "WAVE",   default = 0,    isWave = true, fmt = fmtCustomWave },
    { id = "width",  section = "TONE",   label = "WIDTH",  default = 0.25, fmt = fmtPct },
    { id = "bright", section = "FILTER", label = "BRIGHT", default = 0.65, fmt = fmtCustomBright },
    { id = "bite",   section = "FILTER", label = "BITE",   default = 0.25, fmt = fmtPct },
    { id = "shape",  section = "FEEL",   label = "SHAPE",  default = 0.50, fmt = fmtCustomShape },
    { id = "motion", section = "FEEL",   label = "MOTION", default = 0.00, fmt = fmtPct },
}
Catalog.CUSTOM_PARAM_BY_ID = {}
Catalog.CUSTOM_DEFAULTS = {}
for _, cp in ipairs(Catalog.CUSTOM_PARAMS) do
    Catalog.CUSTOM_PARAM_BY_ID[cp.id] = cp
    Catalog.CUSTOM_DEFAULTS[cp.id] = cp.default
end

Catalog.CUSTOM_TEMPLATES = {
    { label = "INIT SAW", full = "CLASSIC DETUNED SAW",
      vals = { wave = 0, width = 0.25, bright = 0.65, bite = 0.25, shape = 0.50, motion = 0.00 } },
    { label = "ACID 303", full = "SQUELCHY RESONANT ACID",
      vals = { wave = 0, width = 0.05, bright = 0.28, bite = 0.90, shape = 0.20, motion = 0.05 } },
    { label = "REESE",    full = "DARK STEREO REESE BASS",
      vals = { wave = 0, width = 0.80, bright = 0.38, bite = 0.45, shape = 0.55, motion = 0.25 } },
    { label = "WARM PAD", full = "LUSH ANALOG STAR PAD",
      vals = { wave = 4, width = 0.65, bright = 0.48, bite = 0.15, shape = 0.95, motion = 0.35 } },
    { label = "PLUCK",    full = "SNAPPY FILTER PLUCK",
      vals = { wave = 5, width = 0.25, bright = 0.24, bite = 0.55, shape = 0.05, motion = 0.00 } },
    { label = "BRASS",    full = "PUNCHY SYNTH BRASS",
      vals = { wave = 0, width = 0.40, bright = 0.36, bite = 0.40, shape = 0.75, motion = 0.15 } },
    { label = "SUPERSAW", full = "WIDE ANTHEM SUPERSAW",
      vals = { wave = 4, width = 0.95, bright = 0.82, bite = 0.20, shape = 0.55, motion = 0.15 } },
}

-- Piecewise-linear envelope morph for SHAPE (0=PLUCK -> 0.25=PUNCH -> 0.55=HOLD -> 0.78=BRASS -> 1=PAD)
local SHAPE_STOPS = {
    { s = 0.00, a = 0.00, d = 0.18, su = 0.05, r = 0.16 },
    { s = 0.25, a = 0.00, d = 0.30, su = 0.25, r = 0.24 },
    { s = 0.55, a = 0.04, d = 0.40, su = 0.80, r = 0.32 },
    { s = 0.78, a = 0.20, d = 0.48, su = 0.78, r = 0.38 },
    { s = 1.00, a = 0.62, d = 0.68, su = 0.85, r = 0.78 },
}

local function evalShapeEnv(s)
    s = clamp01(s)
    for i = 1, #SHAPE_STOPS - 1 do
        local lo, hi = SHAPE_STOPS[i], SHAPE_STOPS[i + 1]
        if s <= hi.s or i == #SHAPE_STOPS - 1 then
            local t = (hi.s > lo.s) and ((s - lo.s) / (hi.s - lo.s)) or 0
            return lo.a + (hi.a - lo.a) * t,
                   lo.d + (hi.d - lo.d) * t,
                   lo.su + (hi.su - lo.su) * t,
                   lo.r + (hi.r - lo.r) * t
        end
    end
    return 0.04, 0.40, 0.80, 0.32
end

-- Resolve the 6 musical macros into all 13 C99 POCKI_CP_* parameters (0..12)
function Catalog.resolveCustomCParams(custom)
    custom = custom or Catalog.CUSTOM_DEFAULTS
    local wave   = math.max(0, math.min(#Catalog.CUSTOM_WAVES - 1, math.floor((custom.wave or 0) + 0.5)))
    local width  = clamp01(custom.width  ~= nil and custom.width  or Catalog.CUSTOM_DEFAULTS.width)
    local bright = clamp01(custom.bright ~= nil and custom.bright or Catalog.CUSTOM_DEFAULTS.bright)
    local bite   = clamp01(custom.bite   ~= nil and custom.bite   or Catalog.CUSTOM_DEFAULTS.bite)
    local shape  = clamp01(custom.shape  ~= nil and custom.shape  or Catalog.CUSTOM_DEFAULTS.shape)
    local motion = clamp01(custom.motion ~= nil and custom.motion or Catalog.CUSTOM_DEFAULTS.motion)

    local atk, dec, sus, rel = evalShapeEnv(shape)
    local pluckBoost = (shape < 0.30) and ((0.30 - shape) * 0.90) or 0.0
    local envAmt = clamp01(0.18 + bite * 0.68 + pluckBoost)

    return {
        [0]  = wave,                        -- POCKI_CP_WAVE
        [1]  = clamp01(0.10 + width * 0.48),-- POCKI_CP_SUB
        [2]  = clamp01(width * 0.90),       -- POCKI_CP_DETUNE
        [3]  = bright,                      -- POCKI_CP_CUTOFF
        [4]  = clamp01(0.10 + bite * 0.78), -- POCKI_CP_RESO
        [5]  = envAmt,                      -- POCKI_CP_ENV_AMT
        [6]  = atk,                         -- POCKI_CP_ATTACK
        [7]  = dec,                         -- POCKI_CP_DECAY
        [8]  = sus,                         -- POCKI_CP_SUSTAIN
        [9]  = rel,                         -- POCKI_CP_RELEASE
        [10] = clamp01(0.22 + motion * 0.42),-- POCKI_CP_LFO_RATE
        [11] = clamp01(motion * 0.85),      -- POCKI_CP_LFO_DEPTH
        [12] = clamp01(0.06 + bite * 0.64), -- POCKI_CP_DRIVE
    }
end

function Catalog.newCustomPatch(templateIdx)
    local idx = templateIdx or 1
    local tpl = Catalog.CUSTOM_TEMPLATES[idx] or Catalog.CUSTOM_TEMPLATES[1]
    local out = { template = idx }
    for _, cp in ipairs(Catalog.CUSTOM_PARAMS) do
        out[cp.id] = tpl.vals[cp.id] ~= nil and tpl.vals[cp.id] or cp.default
    end
    return out
end

function Catalog.formatCustomParam(id, val)
    local cp = Catalog.CUSTOM_PARAM_BY_ID[id]
    if cp and cp.fmt then return cp.fmt(val) end
    return fmtPct(val)
end

-- ----------------------------------------------------------------------------
-- Sidechain Pump (PHASE_L L3)
-- ----------------------------------------------------------------------------
Catalog.PUMP_LEVELS = {
    { label = "OFF" },
    { label = "LIGHT",  depth = 0.35, recover = 0.16 },
    { label = "MEDIUM", depth = 0.60, recover = 0.24 },
    { label = "HARD",   depth = 0.85, recover = 0.32 },
}
Catalog.PUMP_FALLBACK_BEATS = 2.0

-- ----------------------------------------------------------------------------
-- Drum choke groups & round-robin variant defaults
-- ----------------------------------------------------------------------------
Catalog.CHOKE_GROUP = {
    hat_closed = "hat", hat_tick = "hat", hat_open = "hat",
    hat_acoustic = "hat", hat_half = "hat", hat_pedal = "hat",
}
Catalog.CHOKEABLE = { hat_open = true, hat_half = true }

Catalog.DRUM_VARIANT_COUNT = 3
Catalog.DRUM_VARIANT_CATS = { SNARE = true, HAT = true, CLAP = true }

-- ----------------------------------------------------------------------------
-- Pitched Sound Pool (42 factory patches + 1 CUSTOM synth patch)
-- ----------------------------------------------------------------------------
Catalog.PATCH_GROUPS = { "BASS", "LEAD", "PAD", "PLUCK", "ODD", "CUSTOM" }

Catalog.PATCHES = {
    -- BASS (0 semitones = C3)
    { id = "bass_saw",      label = "SAW",      full = "SAW BASS",            group = "BASS",  octave = 3, core = true,
      sustain = 0.55, xfade = 0.18, release = 0.10, hasLoop = true, v2 = "done" },
    { id = "bass_sub",      label = "SUB",      full = "SUB BASS",            group = "BASS",  octave = 3, core = true,
      sustain = 0.60, xfade = 0.15, release = 0.12, hasLoop = true, v2 = "done" },
    { id = "bass_pluck",    label = "PLUCK",    full = "PLUCK BASS",          group = "BASS",  octave = 3, core = true,
      sustain = 0.25, xfade = 0.10, release = 0.45, overlap = true, hasLoop = true, v2 = "done" },
    { id = "bass_808",      label = "808",      full = "808 SUB",             group = "BASS",  octave = 3,
      sustain = 0.50, xfade = 0.30, release = 0.35, hasLoop = true, v2 = "done" },
    { id = "bass_reese",    label = "REESE",    full = "REESE BASS",          group = "BASS",  octave = 3,
      sustain = 0.50, xfade = 0.05, release = 0.12, hasLoop = true, hasBright = true, v2 = "done" },
    { id = "bass_dnbsub",   label = "DNB SUB",  full = "DNB SUB",             group = "BASS",  octave = 3,
      sustain = 0.62, xfade = 0.05, release = 0.06, hasLoop = true, v2 = "done" },
    { id = "bass_neuro",    label = "NEURO",    full = "NEURO GROWL",         group = "BASS",  octave = 3,
      sustain = 0.60, xfade = 0.02, release = 0.10, hasLoop = true, hasBright = true, v2 = "done" },
    { id = "bass_hoover",   label = "HOOVER",   full = "HOOVER",              group = "BASS",  octave = 3,
      sustain = 0.55, xfade = 0.16, release = 0.18, hasLoop = true, v2 = "done" },
    { id = "bass_acid",     label = "ACID",     full = "TB-303 ACID BASS",    group = "BASS",  octave = 3, index = 35,
      sustain = 0.62, xfade = 0.12, release = 0.07, hasLoop = true, hasBright = true, v2 = "done" },
    { id = "bass_fm",       label = "FM BASS",  full = "DX7 FM BASS",         group = "BASS",  octave = 3, index = 36,
      sustain = 0.48, xfade = 0.10, release = 0.09, hasLoop = true, hasBright = true, v2 = "done" },

    -- LEAD (0 semitones = C4)
    { id = "lead_square",   label = "SQUARE",   full = "SQUARE LEAD",         group = "LEAD",  octave = 4, core = true,
      sustain = 0.50, xfade = 0.012, release = 0.09, hasLoop = true, v2 = "done" },
    { id = "lead_saw",      label = "SAW",      full = "SAW LEAD",            group = "LEAD",  octave = 4, core = true,
      sustain = 0.50, xfade = 0.012, release = 0.10, hasLoop = true, v2 = "done" },
    { id = "lead_pluck",    label = "PLUCK",    full = "PLUCK LEAD",          group = "LEAD",  octave = 4, core = true,
      sustain = 0.22, xfade = 0.08, release = 0.40, overlap = true, hasLoop = true, v2 = "done" },
    { id = "lead_keys",     label = "KEYS",     full = "FM KEYS",             group = "LEAD",  octave = 4,
      sustain = 0.20, xfade = 0.20, release = 0.50, overlap = true, hasLoop = true, v2 = "done" },
    { id = "lead_supersaw", label = "SUPERSAW", full = "SUPERSAW",            group = "LEAD",  octave = 4,
      sustain = 0.50, xfade = 0.012, release = 0.22, hasLoop = true, v2 = "done" },
    { id = "lead_brass",    label = "BRASS",    full = "BRASS HORN",          group = "LEAD",  octave = 4, index = 38,
      sustain = 0.65, xfade = 0.12, release = 0.12, hasLoop = true, hasBright = true, v2 = "done" },
    { id = "lead_muted",    label = "MUTED",    full = "MUTED TRUMPET",       group = "LEAD",  octave = 4, index = 39,
      sustain = 0.62, xfade = 0.10, release = 0.10, hasLoop = true, hasBright = true, v2 = "done" },
    { id = "lead_organ",    label = "ORGAN",    full = "HAMMOND ORGAN",       group = "LEAD",  octave = 4, index = 41,
      sustain = 0.72, xfade = 0.02, release = 0.06, hasLoop = true, hasBright = true, v2 = "done" },
    { id = "lead_flute",    label = "FLUTE",    full = "BREATHY FLUTE",       group = "LEAD",  octave = 4, index = 42,
      sustain = 0.70, xfade = 0.08, release = 0.16, hasLoop = true, hasBright = true, v2 = "done" },

    -- PAD (0 semitones = C4)
    { id = "pad_warm",      label = "WARM",     full = "WARM PAD",            group = "PAD",   octave = 4, core = true,
      sustain = 0.60, xfade = 0.25, release = 0.90, hasLoop = true, hasBright = true, v2 = "done" },
    { id = "pad_bell",      label = "BELL",     full = "GLASS BELL",          group = "PAD",   octave = 4, core = true,
      sustain = 0.60, xfade = 0.25, release = 0.90, hasLoop = true, hasBright = true, v2 = "done" },
    { id = "pad_choir",     label = "CHOIR",    full = "CHOIR",               group = "PAD",   octave = 4, core = true,
      sustain = 0.60, xfade = 0.25, release = 0.90, hasLoop = true, hasBright = true, v2 = "done" },
    { id = "pad_drone",     label = "DRONE",    full = "DARK DRONE",          group = "PAD",   octave = 4, core = true,
      sustain = 0.60, xfade = 0.25, release = 0.90, hasLoop = true, hasBright = true, v2 = "done" },
    { id = "pad_strings",   label = "STRINGS",  full = "STRING ENSEMBLE",     group = "PAD",   octave = 4,
      sustain = 0.60, xfade = 0.25, release = 0.90, hasLoop = true, hasBright = true, v2 = "done" },
    { id = "pad_atmos",     label = "ATMOS",    full = "ATMOSPHERE",          group = "PAD",   octave = 4,
      sustain = 0.60, xfade = 0.25, release = 0.90, hasLoop = true, hasBright = true, v2 = "done" },
    { id = "pad_vox",       label = "VOX",      full = "VOX AH-OH",           group = "PAD",   octave = 4,
      sustain = 0.60, xfade = 0.25, release = 0.90, hasLoop = true, hasBright = true, v2 = "done" },
    { id = "pad_shimmer",   label = "SHIMMER",  full = "SHIMMER AMBIENT",     group = "PAD",   octave = 4, index = 37,
      sustain = 0.65, xfade = 0.30, release = 1.20, hasLoop = true, hasBright = true, v2 = "done" },

    -- PLUCK (0 semitones = C4)
    { id = "harp",          label = "HARP",     full = "STARLIGHT PLUCK",     group = "PLUCK", octave = 4, core = true,
      release = 0.60, v2 = "done" },
    { id = "pluck_nylon",   label = "NYLON",    full = "NYLON STRING",        group = "PLUCK", octave = 4,
      release = 0.50, v2 = "done" },
    { id = "pluck_guitar",  label = "GUITAR",   full = "ELECTRIC GUITAR",     group = "PLUCK", octave = 4, index = 40,
      release = 0.55, v2 = "done" },
    { id = "pluck_rhodes",  label = "RHODES",   full = "RHODES PIANO",        group = "PLUCK", octave = 4,
      sustain = 0.16, xfade = 0.25, release = 0.45, overlap = true, hasLoop = true, v2 = "done" },
    { id = "pluck_kalimba", label = "KALIMBA",  full = "KALIMBA",             group = "PLUCK", octave = 4,
      release = 0.50, v2 = "done" },
    { id = "pluck_stab",    label = "STAB",     full = "RAVE STAB",           group = "PLUCK", octave = 4,
      release = 0.25, v2 = "done" },
    { id = "silent",        label = "SILENT",   full = "SILENT (CHORDS ONLY)", group = "PLUCK", octave = 4,
      silent = true, v2 = "done" },

    -- ODD (0 semitones = C4 unless noted)
    { id = "odd_shepard",   label = "SHEPARD",  full = "SHEPARD OCTAVES",     group = "ODD",   octave = 4,
      sustain = 0.55, xfade = 0.08, release = 0.50, hasLoop = true, hasBright = true, v2 = "done" },
    { id = "odd_just",      label = "JUST",     full = "JUST CHORD",          group = "ODD",   octave = 4,
      sustain = 0.50, xfade = 0.06, release = 0.40, hasLoop = true, hasBright = true, v2 = "done" },
    { id = "odd_throat",    label = "THROAT",   full = "THROAT SINGER",       group = "ODD",   octave = 3,
      sustain = 0.55, xfade = 0.12, release = 0.40, hasLoop = true, hasBright = true, v2 = "done" },
    { id = "odd_wave",      label = "WAVE",     full = "4-BIT WAVE",          group = "ODD",   octave = 4,
      sustain = 0.50, xfade = 0.012, release = 0.08, hasLoop = true, v2 = "done" },
    { id = "odd_gong",      label = "GONG",     full = "GONG",                group = "ODD",   octave = 4,
      release = 1.20, v2 = "done" },
    { id = "odd_reverse",   label = "REVERSE",  full = "REVERSE PLUCK",       group = "ODD",   octave = 4,
      release = 0.15, v2 = "done" },
    { id = "odd_talk",      label = "TALK",     full = "TALKING WAH",         group = "ODD",   octave = 4,
      sustain = 0.50, xfade = 0.35, release = 0.18, hasLoop = true, v2 = "done" },
    { id = "odd_swarm",     label = "SWARM",    full = "SAW SWARM",           group = "ODD",   octave = 4,
      sustain = 0.50, xfade = 0.03, release = 0.25, hasLoop = true, v2 = "done" },

    -- CUSTOM (user-sculpted synth designer patch, index 43)
    { id = "custom_1",      label = "CUSTOM",   full = "CUSTOM SYNTH",        group = "CUSTOM", octave = 4, index = 43,
      sustain = 0.65, xfade = 0.12, release = 0.30, hasLoop = true, hasBright = true, custom = true, v2 = "done" },
}

Catalog.PATCH_BY_ID = {}
Catalog.PATCH_ORDER = {}
local nextDefaultIdx = 1
for i, p in ipairs(Catalog.PATCHES) do
    if not p.index then
        p.index = nextDefaultIdx
        nextDefaultIdx = nextDefaultIdx + 1
    end
    p.rings = (p.overlap or not p.hasLoop) and not p.silent or false
    p.sustains = (p.hasLoop == true) and not p.overlap
    Catalog.PATCH_BY_ID[p.id] = p
    Catalog.PATCH_ORDER[i] = p.id
end

-- Shallow copy of a patch catalog record (so backends can attach runtime fields)
function Catalog.clonePatch(id)
    local src = Catalog.PATCH_BY_ID[id]
    if not src then return nil end
    local copy = {}
    for k, v in pairs(src) do copy[k] = v end
    return copy
end

-- ----------------------------------------------------------------------------
-- Drum & Percussion Pool (40 sounds, sorted by first category appearance)
-- ----------------------------------------------------------------------------
local rawDrums = {
    { id = "kick_808",       cat = "KICK",  short = "808 KICK",   full = "808 SUB KICK",    dur = 0.42, v2 = "done" },
    { id = "kick_909",       cat = "KICK",  short = "909 KICK",   full = "909 PUNCH KCK",   dur = 0.30, v2 = "done" },
    { id = "kick_lofi",      cat = "KICK",  short = "CRUNCH KCK", full = "CRUNCH KICK",     dur = 0.28, v2 = "done" },
    { id = "kick_acoustic",  cat = "KICK",  short = "ACOUST KCK", full = "ACOUSTIC KICK",   dur = 0.24, v2 = "done" },
    { id = "kick_gabber",    cat = "KICK",  short = "GABBER KCK", full = "GABBER DIST",     dur = 0.32, v2 = "done" },
    { id = "snare_analog",   cat = "SNARE", short = "ANA SNARE",  full = "ANALOG SNARE",    dur = 0.25, v2 = "done" },
    { id = "snare_tight",    cat = "SNARE", short = "TIGHT SNR",  full = "TIGHT RIM SNR",   dur = 0.18, v2 = "done" },
    { id = "snare_lofi",     cat = "SNARE", short = "LOFI SNARE", full = "LO-FI BOX SNR",   dur = 0.22, v2 = "done" },
    { id = "snare_gated",    cat = "SNARE", short = "GATED SNR",  full = "FAT GATED SNR",   dur = 0.28, v2 = "done" },
    { id = "snare_brush",    cat = "SNARE", short = "BRUSH SNR",  full = "BRUSH SNARE",     dur = 0.20, v2 = "done" },
    { id = "hat_closed",     cat = "HAT",   short = "CLOSED HAT", full = "CLOSED HI-HAT",   dur = 0.11, v2 = "done" },
    { id = "hat_tick",       cat = "HAT",   short = "TICK HAT",   full = "TIGHT TICK HAT",  dur = 0.06, v2 = "done" },
    { id = "hat_open",       cat = "HAT",   short = "OPEN HAT",   full = "OPEN HI-HAT",     dur = 0.34, v2 = "done" },
    { id = "cym_ride",       cat = "CYM",   short = "RIDE CYM",   full = "RIDE CYMBAL",     dur = 0.45, v2 = "done" },
    { id = "cym_crash",      cat = "CYM",   short = "CRASH CYM",  full = "CRASH SIZZLE",    dur = 0.55, v2 = "done" },
    { id = "clap_studio",    cat = "CLAP",  short = "HAND CLAP",  full = "STUDIO CLAP",     dur = 0.22, v2 = "done" },
    { id = "perc_snap",      cat = "CLAP",  short = "FINGR SNAP", full = "FINGER SNAP",     dur = 0.10, v2 = "done" },
    { id = "perc_shaker",    cat = "PERC",  short = "SHAKER",     full = "SHAKER MARACA",   dur = 0.11, v2 = "done" },
    { id = "perc_wood",      cat = "PERC",  short = "WOOD RIM",   full = "WOOD RIMSHOT",    dur = 0.10, v2 = "done" },
    { id = "perc_tom",       cat = "TOM",   short = "FM TOM",     full = "FM SYNTH TOM",    dur = 0.28, v2 = "done" },
    { id = "perc_conga",     cat = "TOM",   short = "CONGA SLAP", full = "CONGA SLAP",      dur = 0.22, v2 = "done" },
    { id = "perc_cowbell",   cat = "BELL",  short = "COWBELL",    full = "808 COWBELL",     dur = 0.24, v2 = "done" },
    { id = "perc_agogo",     cat = "BELL",  short = "AGOGO BELL", full = "FM AGOGO BELL",   dur = 0.20, v2 = "done" },
    { id = "fx_zap",         cat = "FX",    short = "LASER ZAP",  full = "LASER ZAP",       dur = 0.18, v2 = "done" },
    -- Acoustic break kit (PHASE_L L7)
    { id = "snare_funk",     cat = "SNARE", short = "FUNK SNARE", full = "FUNK SNARE",      dur = 0.40, lazy = true, v2 = "done" },
    { id = "hat_acoustic",   cat = "HAT",   short = "STICK HAT",  full = "STICK HAT",       dur = 0.14, lazy = true, v2 = "done" },
    { id = "hat_half",       cat = "HAT",   short = "HALF HAT",   full = "HALF-OPEN HAT",   dur = 0.32, lazy = true, v2 = "done" },
    { id = "hat_pedal",      cat = "HAT",   short = "HAT PEDAL",  full = "HAT PEDAL",       dur = 0.10, lazy = true, v2 = "done" },
    { id = "cym_ride_ac",    cat = "CYM",   short = "AC RIDE",    full = "ACOUSTIC RIDE",   dur = 1.00, lazy = true, variants = 2, v2 = "done" },
    { id = "cym_bell",       cat = "CYM",   short = "RIDE BELL",  full = "RIDE BELL",       dur = 0.80, lazy = true, v2 = "done" },
    { id = "tom_high",       cat = "TOM",   short = "HIGH TOM",   full = "HIGH TOM",        dur = 0.36, lazy = true, v2 = "done" },
    { id = "tom_low",        cat = "TOM",   short = "LOW TOM",    full = "LOW TOM",         dur = 0.48, lazy = true, v2 = "done" },
    { id = "bongo_high",     cat = "TOM",   short = "HI BONGO",   full = "HIGH BONGO",      dur = 0.16, lazy = true, variants = 2, v2 = "done" },
    { id = "bongo_low",      cat = "TOM",   short = "LO BONGO",   full = "LOW BONGO",       dur = 0.20, lazy = true, variants = 2, v2 = "done" },
    { id = "perc_tamb",      cat = "PERC",  short = "TAMBOURINE", full = "TAMBOURINE",      dur = 0.24, lazy = true, variants = 3, v2 = "done" },
    { id = "perc_sidestick", cat = "PERC",  short = "SIDESTICK",  full = "SIDESTICK",       dur = 0.12, lazy = true, v2 = "done" },
    { id = "cym_crash_ac",   cat = "CYM",   short = "AC CRASH",   full = "ACOUSTIC CRASH",  dur = 1.40, lazy = true, v2 = "done" },
    { id = "fx_revsnare",    cat = "FX",    short = "REV SNARE",  full = "REVERSE SNARE",   dur = 0.50, lazy = true, v2 = "done" },
    { id = "fx_revcym",      cat = "FX",    short = "REV CYMBAL", full = "REVERSE CYMBAL",  dur = 1.10, lazy = true, v2 = "done" },
    { id = "kick_funk",      cat = "KICK",  short = "FUNK KICK",  full = "FUNK KICK",       dur = 0.32, lazy = true, v2 = "done" },
}

local catOrder, rank = {}, {}
for i, item in ipairs(rawDrums) do
    if not catOrder[item.cat] then catOrder[item.cat] = i end
    rank[item] = i
end
table.sort(rawDrums, function(a, b)
    if a.cat ~= b.cat then return catOrder[a.cat] < catOrder[b.cat] end
    return rank[a] < rank[b]
end)

Catalog.DRUMS = rawDrums
Catalog.DRUM_BY_ID = {}
Catalog.KICK_SOUNDS = {}
for i, item in ipairs(Catalog.DRUMS) do
    item.index = i
    item.full = string.format("%02d. %s", i, item.full)
    Catalog.DRUM_BY_ID[item.id] = item
    if item.cat == "KICK" then Catalog.KICK_SOUNDS[item.id] = true end
end

function Catalog.cloneDrums()
    local out = {}
    for i, item in ipairs(Catalog.DRUMS) do
        local copy = {}
        for k, v in pairs(item) do copy[k] = v end
        out[i] = copy
    end
    return out
end

return Catalog
