#!/usr/bin/env python3
"""Real screenshots: boot Pockimusi in LÖVE 11.x and save PNGs of scenes.

Uses the scenes in tools/screenshot.py (the same input scripts), but draws
with the real LÖVE renderer, fonts and shaders instead of the Pillow preview.
Needs `love` and an X display (on a headless Linux box: Xvfb :99 &).

    python3 tools/love_screenshot.py                  # every scene -> screenshots/love/
    python3 tools/love_screenshot.py menu mystats-race
    SHOT_SCALE=1 python3 tools/love_screenshot.py     # 640x480 (default 2x)

Each scene boots fresh with an empty save folder, Audio Engine v1 and no
boot screen (a scene can turn it on: C:setMockOpt("BOOT", "ON")).
"""
import ast
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
GAME = os.path.join(ROOT, "pockimusi")
OUT = os.path.join(ROOT, "screenshots", "love")

HARNESS_MAIN = r"""-- Real-LÖVE screenshot harness: boots the game, drives fake keys, saves one PNG
local KEY = { UP = "w", DOWN = "s", LEFT = "a", RIGHT = "d", B = "j", A = "k", Y = "u", X = "i",
    L1 = "q", R1 = "e", L2 = "lshift", R2 = "space", SELECT = "tab", START = "return" }
local keys = {}
love.keyboard.isDown = function(...)
    for i = 1, select("#", ...) do if keys[select(i, ...)] then return true end end
    return false
end
love.joystick.getJoysticks = function() return {} end
require("gamemain")
H = {}
local function frame()
    love.timer.step()
    love.update(1 / 60)
    love.graphics.origin()
    love.graphics.clear(love.graphics.getBackgroundColor())
    love.draw()
    love.graphics.present()
end
function H.play(seconds, buttons)
    for _, b in ipairs(buttons or {}) do keys[KEY[b]] = true end
    local n = math.max(1, math.floor(seconds * 60 + 0.5))
    for _ = 1, n do love.event.pump(); for _ in love.event.poll() do end; frame() end
    for _, b in ipairs(buttons or {}) do keys[KEY[b]] = false end
end
function H.hold(...) for _, b in ipairs({ ... }) do keys[KEY[b]] = true end end
function H.release(...) for _, b in ipairs({ ... }) do keys[KEY[b]] = false end end
function H.tap(...) H.play(0.05, { ... }); H.play(0.05) end
unpack = unpack or table.unpack
function love.run()
    love.load(arg)
    local ok, err = pcall(function()
        H.play(tonumber(os.getenv("SHOT_SETTLE") or "0.5"))
        local f = io.open(os.getenv("SHOT_SCRIPT"), "r"); local src = f:read("*a"); f:close()
        assert(loadstring(src))()
        H.play(0.05)
    end)
    if not ok then io.stderr:write("SCENE ERROR: " .. tostring(err) .. "\n") end
    love.graphics.captureScreenshot(function(img)
        local data = img:encode("png")
        local out = io.open(os.getenv("SHOT_OUT"), "wb"); out:write(data:getString()); out:close()
    end)
    frame()
    return function() return 0 end
end
"""

HARNESS_CONF = r"""require("gameconf")
local realConf = love.conf
function love.conf(t)
    realConf(t)
    local s = tonumber(os.getenv("SHOT_SCALE") or "2")
    t.window.width, t.window.height = 640 * s, 480 * s
    t.window.resizable = false
    t.window.vsync = 0
    t.window.highdpi = false
end
"""


def scenes():
    tree = ast.parse(open(os.path.join(ROOT, "tools", "screenshot.py")).read())
    for node in tree.body:
        if isinstance(node, ast.Assign) and getattr(node.targets[0], "id", "") == "SCENES":
            return ast.literal_eval(node.value)
    return {}


def harness_dir():
    d = tempfile.mkdtemp(prefix="pk_harness_")
    for name in ("src", "assets"):
        os.symlink(os.path.join(GAME, name), os.path.join(d, name))
    os.symlink(os.path.join(GAME, "main.lua"), os.path.join(d, "gamemain.lua"))
    shutil.copy(os.path.join(GAME, "conf.lua"), os.path.join(d, "gameconf.lua"))
    open(os.path.join(d, "main.lua"), "w").write(HARNESS_MAIN)
    open(os.path.join(d, "conf.lua"), "w").write(HARNESS_CONF)
    return d


def main():
    all_scenes = scenes()
    names = sys.argv[1:] or list(all_scenes)
    os.makedirs(OUT, exist_ok=True)
    game = harness_dir()
    failed = 0
    try:
        for name in names:
            if name not in all_scenes:
                print(name, "unknown scene"); failed += 1; continue
            home = tempfile.mkdtemp(prefix="pk_save_")
            save = os.path.join(home, "love", "pockimusi")
            os.makedirs(save)
            open(os.path.join(save, "display.txt"), "w").write("audio_v2=0\nboot=OFF\n")
            script = os.path.join(home, "scene.lua")
            open(script, "w").write(all_scenes[name])
            out = os.path.join(OUT, name + ".png")
            env = dict(os.environ, XDG_DATA_HOME=home, SHOT_SCRIPT=script, SHOT_OUT=out,
                       SDL_AUDIODRIVER="dummy", ALSOFT_DRIVERS="null")
            env.setdefault("DISPLAY", ":99")
            r = subprocess.run(["love", game], env=env, capture_output=True, text=True, timeout=180)
            errs = [l for l in (r.stderr + r.stdout).splitlines() if "ERROR" in l]
            ok = os.path.exists(out) and not errs
            failed += 0 if ok else 1
            print(name, "ok" if ok else "FAILED", *errs[:2])
            shutil.rmtree(home, ignore_errors=True)
    finally:
        shutil.rmtree(game, ignore_errors=True)
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
