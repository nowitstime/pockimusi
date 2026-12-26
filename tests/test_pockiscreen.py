"""The game on pockiscreen (image/package/pocki-powerd/src/screen), without LÖVE.

    python3 tests/test_pockiscreen.py    # needs gcc, luajit, FreeType's headers

Runs the packed Pockimusi.love with no display: buttons come through a pipe,
and the last picture lands in a file. Putting the picture on a real screen
(screen.c) isn't covered here.
"""
import os
import signal
import struct
import subprocess
import tempfile
import time
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "image/package/pocki-powerd/src/screen")
START = 315


def build(out):
    flags = subprocess.check_output(["pkg-config", "--cflags", "--libs", "freetype2"], text=True).split()
    subprocess.check_call(["gcc", "-O2", "-Wall", "-Wextra", "-Werror", "-shared", "-fPIC", "-fvisibility=hidden",
                           "-o", out] + [os.path.join(SRC, f) for f in ("draw.c", "screen.c", "system.c")]
                          + flags + ["-lm", "-lpthread"])


class Run:
    def __init__(self, tmp, name, lib, game, display=""):
        self.home = os.path.join(tmp, name)
        self.save = os.path.join(self.home, "love/pockimusi")
        os.makedirs(self.save)
        with open(os.path.join(self.save, "display.txt"), "w") as f:
            f.write(display)
        self.shot, self.logname = os.path.join(self.home, "shot"), os.path.join(self.home, "log")
        pipe = os.path.join(self.home, "pad")
        os.mkfifo(pipe)
        self.pad = os.open(pipe, os.O_RDWR)
        env = dict(os.environ, HOME=self.home, XDG_DATA_HOME=self.home, POCKISCREEN_LIB=lib,
                   POCKISCREEN_HEADLESS="1", POCKISCREEN_PAD=pipe, POCKISCREEN_SHOT=self.shot)
        with open(self.logname, "wb") as log:
            self.p = subprocess.Popen(["luajit", os.path.join(SRC, "host.lua"), game], cwd=game, env=env,
                                      stdout=log, stderr=subprocess.STDOUT)

    def log(self):
        with open(self.logname, errors="replace") as f:
            return f.read()

    def wait_for(self, text, timeout=30):
        end = time.time() + timeout
        while text not in self.log():
            assert self.p.poll() is None and time.time() < end, f"no {text!r} in the log:\n{self.log()}"
            time.sleep(0.05)

    def press(self, code):
        for down in (1, 0):
            os.write(self.pad, struct.pack("qqHHi", 0, 0, 1, code, down) + struct.pack("qqHHi", 0, 0, 0, 0, 0))
            time.sleep(0.1)

    def exit_code(self):
        try:
            return self.p.wait(30)
        finally:
            self.p.kill()


def main():
    with tempfile.TemporaryDirectory() as tmp:
        lib, game = os.path.join(tmp, "libpockiscreen.so"), os.path.join(tmp, "game")
        build(lib)
        with zipfile.ZipFile(os.path.join(ROOT, "pockimusi/Pockimusi.love")) as z:
            z.extractall(game)

        # Play, press a button, get told to quit: it saves and leaves a picture
        for jit in ("", "lua_jit=1\n"):
            r = Run(tmp, "play" + str(len(jit)), lib, game, jit)
            r.wait_for("loaded in")
            with open(f"/proc/{r.p.pid}/comm") as f:
                assert f.read() == "love\n", "pocki-powerd finds the game by this name"
            time.sleep(0.5)
            r.press(START)
            r.wait_for("skipped with START")
            time.sleep(1)
            r.p.send_signal(signal.SIGTERM)
            assert r.exit_code() == 0, r.log()
            with open(os.path.join(r.save, "session_a.txt")) as f:
                assert f.read(), "the session is saved"
            with open(r.shot, "rb") as f:
                px = f.read()
            colours = {px[i:i + 3] for i in range(0, len(px), 4)}
            assert len(px) == 640 * 480 * 4 and len(colours) > 200, f"a picture, not {len(colours)} colours"

        # Settings only LÖVE can do: say so, for pocki-init to start LÖVE
        assert Run(tmp, "v1", lib, game, "audio_v2=0\n").exit_code() == 75

        # An error in the game: in the log, and not a clean exit
        os.remove(os.path.join(game, "bc/src/osd.lua"))
        with open(os.path.join(game, "src/osd.lua"), "w") as f:
            f.write('error("broken on purpose")')
        r = Run(tmp, "broken", lib, game)
        assert r.exit_code() == 1 and "broken on purpose" in r.log(), r.log()
    print("test_pockiscreen: ok")


if __name__ == "__main__":
    main()
