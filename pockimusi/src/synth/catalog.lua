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
-- Per-track effects (4 swappable slots on Track page: X, Y, A, B)
-- ----------------------------------------------------------------------------
Catalog.FX_CATALOG = {
    { id = "tone",   label = "TONE",   full = "TONE - LOW-PASS FILTER",   group = "FILTER", isFilter = true },
    { id = "hpf",    label = "HPF",    full = "HPF - HIGH-PASS FILTER",   group = "FILTER", isFilter = true },
    { id = "radio",  label = "RADIO",  full = "RADIO - BAND-PASS FILTER", group = "FILTER", isFilter = true },
    { id = "drive",  label = "DRIVE",  full = "DRIVE - DISTORTION",       group = "GRIT" },
    { id = "punch",  label = "PUNCH",  full = "PUNCH - COMPRESSOR",       group = "GRIT" },
    { id = "chorus", label = "CHORUS", full = "CHORUS - STEREO DETUNE",   group = "MOD" },
    { id = "flange", label = "FLANGE", full = "FLANGE - JET SWEEP",       group = "MOD" },
    { id = "ring",   label = "RING",   full = "RING - RING MODULATOR",    group = "MOD" },
    { id = "echo",   label = "ECHO",   full = "ECHO - STEREO DELAY",      group = "SPACE" },
    { id = "space",  label = "SPACE",  full = "SPACE - HALL REVERB",      group = "SPACE" },
}
Catalog.FX_BY_ID = {}
for i, def in ipairs(Catalog.FX_CATALOG) do
    def.index = i
    Catalog.FX_BY_ID[def.id] = def
end
Catalog.FX_SEND_ORDER = { "space", "echo", "chorus", "flange", "ring", "punch", "drive" }

function Catalog.isFilterFx(id)
    local def = Catalog.FX_BY_ID[id]
    return def and def.isFilter == true or false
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
-- Pitched Sound Pool (34 patches, SPEC §6)
-- ----------------------------------------------------------------------------
Catalog.PATCH_GROUPS = { "BASS", "LEAD", "PAD", "PLUCK", "ODD" }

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
