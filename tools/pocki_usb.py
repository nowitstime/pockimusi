#!/usr/bin/env python3
"""Drive a Pockimusi handheld over its USB cable, from a script or a shell.

Talks to pocki-usbd on the RG35XX Plus appliance image (protocol: the comment
at the top of image/package/pocki-powerd/src/pocki-usbd.c). Needs Python 3.8+
and pyserial (pip install pyserial). Only one program can have the port open,
so disconnect the web updater first.

    python tools/pocki_usb.py info
    python tools/pocki_usb.py shot screen.png
    python tools/pocki_usb.py press A            # also: press L1+A, press START 500
    python tools/pocki_usb.py run "press START; wait 300; shot menu.png"
    python tools/pocki_usb.py watch              # print button presses, Ctrl+C stops
    python tools/pocki_usb.py set-clock
    python tools/pocki_usb.py install pockimusi/Pockimusi.love
    python tools/pocki_usb.py get logs/pockimusi.txt -
    python tools/pocki_usb.py reboot             # or: poweroff

As a library:

    from pocki_usb import Handheld
    with Handheld() as h:
        h.press("START")
        open("menu.png", "wb").write(h.shot())
"""
import argparse
import re
import sys
import time
import zlib

try:
    import serial
    from serial.tools import list_ports
except ImportError:
    sys.exit("pocki_usb needs pyserial: python -m pip install pyserial")

USB_ID = (0x1D6B, 0x0104)   # /sbin/pocki-usb serial


class DeviceError(Exception):
    """The device answered ERR, or didn't answer."""


def find_port():
    ports = [p.device for p in list_ports.comports() if (p.vid, p.pid) == USB_ID]
    if not ports:
        raise DeviceError("no Pockimusi handheld found: is it on, with the game started, "
                          "and plugged in with a data cable?")
    return ports[0]


class Handheld:
    def __init__(self, port=None, timeout=15):
        self.port = port or find_port()
        self.timeout = timeout
        self.events = []        # (button, down, device uptime in ms), see watch()
        self._buf = b""
        self._open()

    def _open(self):
        try:
            self.ser = serial.Serial(self.port, 115200, timeout=0.05, write_timeout=self.timeout)
        except serial.SerialException as e:
            raise DeviceError(f"can't open {self.port} (is the web updater still connected?): {e}")
        try:
            # Whatever a program before us left unread, up to a silent moment
            self.ser.write(b"\n")
            while self.ser.read(4096):
                pass
            self._buf = b""
            self.hello()
            self.command("ABORT")
        except Exception:
            self.ser.close()
            raise

    def close(self):
        self.ser.close()

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()

    # ---- protocol ----
    def _fill(self, deadline):
        got = self.ser.read(max(1, self.ser.in_waiting))
        if got:
            self._buf += got
        elif time.monotonic() > deadline:
            raise DeviceError("the device didn't answer")
        return got

    def _line(self, timeout=None):
        """The next reply line. Button events on the way go to self.events."""
        deadline = time.monotonic() + (timeout or self.timeout)
        while True:
            while b"\n" not in self._buf:
                self._fill(deadline)
            line, self._buf = self._buf.split(b"\n", 1)
            line = line.decode("utf-8", "replace").rstrip("\r")
            if not line.startswith("!"):
                return line
            self._event(line)

    def _event(self, line):
        m = re.match(r"!KEY (\w+) ([01]) (\d+)$", line)
        if m:
            self.events.append((m[1], m[2] == "1", int(m[3])))

    def _bytes(self, n):
        deadline = time.monotonic() + self.timeout
        while len(self._buf) < n:
            if self._fill(deadline):
                deadline = time.monotonic() + self.timeout
        data, self._buf = self._buf[:n], self._buf[n:]
        return data

    def command(self, line, timeout=None):
        """Send one command; returns what follows OK (or READY)."""
        self.ser.write(line.encode() + b"\n")
        reply = self._line(timeout)
        word, _, rest = reply.partition(" ")
        if word not in ("OK", "READY"):
            raise DeviceError(f"{line.split(' ')[0]}: {rest if word == 'ERR' else reply}")
        return rest

    def _data(self, line):
        size, crc = self.command(line).split()
        data = self._bytes(int(size))
        if zlib.crc32(data) != int(crc, 16):
            raise DeviceError(f"{line}: checksum mismatch")
        return data

    # ---- the device ----
    def hello(self):
        """{'love': ..., 'battery': ..., 'features': [...]}. Lets go of held buttons."""
        info = dict(w.split("=", 1) for w in self.command("HELLO", 5).split() if "=" in w)
        info["features"] = [f for f in info.get("features", "").split(",") if f]
        return info

    def shot(self):
        """What's on the screen, as PNG bytes."""
        return self._data("SHOT")

    def press(self, buttons, ms=80):
        """Press and let go: "A", "L1+A"; ms is how long it's held (up to 3000)."""
        self.command(f"PRESS {buttons} {ms}")

    def down(self, buttons):
        """Hold until up(), hello() or 10 s without a command."""
        self.command(f"DOWN {buttons}")

    def up(self, buttons):
        self.command(f"UP {buttons}")

    def watch(self, seconds=None):
        """Yield (button, down, uptime ms) as buttons change on the device."""
        self.command("EVENTS ON")
        end = None if seconds is None else time.monotonic() + seconds
        try:
            while end is None or time.monotonic() < end:
                while self.events:
                    yield self.events.pop(0)
                self._buf += self.ser.read(max(1, self.ser.in_waiting))
                while b"\n" in self._buf:
                    line, self._buf = self._buf.split(b"\n", 1)
                    self._event(line.decode("utf-8", "replace").rstrip("\r"))
            while self.events:
                yield self.events.pop(0)
        finally:
            self.command("EVENTS OFF")

    def clock(self, set_to=None):
        """(device time, RTC time or None), in Unix seconds, after setting it if asked."""
        now, rtc = self.command("TIME" if set_to is None else f"TIME {int(set_to)}").split(" rtc=")
        return int(now), None if rtc == "none" else int(rtc)

    def reboot(self):
        """Save, quit and restart. The port goes away: open a new Handheld later."""
        self.command("REBOOT")
        self.close()

    def poweroff(self):
        self.command("POWEROFF")
        self.close()

    # ---- files on the POCKIMUSI drive ----
    def ls(self, path="."):
        self.command(f"LIST {path}")
        items = []
        while True:
            line = self._line()
            if line == "END":
                return items
            kind, size, mtime, name = line.split(" ", 3)
            items.append({"name": name, "dir": kind == "D", "size": int(size), "mtime": int(mtime)})

    def get(self, path):
        return self._data(f"GET {path}")

    def put(self, path, data):
        """Send a file. It goes into place at commit()."""
        self.command(f"PUT {path} {len(data)} {zlib.crc32(data):08x}")
        for i in range(0, len(data), 16384):
            self.ser.write(data[i:i + 16384])
        reply = self._line(30)
        if not reply.startswith("OK"):
            raise DeviceError(f"PUT {path}: {reply}")

    def delete(self, path):
        """Delete a file or folder at commit()."""
        self.command(f"DEL {path}")

    def commit(self):
        """Quit the game (it saves), do every put() and delete(), start it again."""
        self.command("COMMIT", 45)


def step(h, words):
    """One command of the shell interface; run() takes several."""
    cmd, args = words[0], words[1:]
    out = print
    if cmd == "info":
        for k, v in h.hello().items():
            out(f"{k}: {', '.join(v) if isinstance(v, list) else v}")
        now, rtc = h.clock()
        out(f"clock: {time.strftime('%Y-%m-%d %H:%M:%S', time.localtime(now))}, "
            f"{now - time.time():+.0f} s from this computer's; "
            f"{'kept' if rtc is not None else 'NOT kept'} while the device is off")
    elif cmd == "shot":
        path = args[0] if args else time.strftime("pockimusi-%Y%m%d-%H%M%S.png")
        data = h.shot()
        with open(path, "wb") as f:
            f.write(data)
        out(f"{path} ({len(data)} bytes)")
    elif cmd == "press" and args:
        h.press(args[0], int(args[1]) if len(args) > 1 else 80)
    elif cmd == "down" and args:
        h.down(args[0])
    elif cmd == "up" and args:
        h.up(args[0])
    elif cmd == "wait" and args:
        time.sleep(float(args[0]) / 1000)
    elif cmd == "watch":
        for name, down, ms in h.watch(float(args[0]) if args else None):
            print(f"{ms / 1000:10.3f}  {name} {'down' if down else 'up'}", flush=True)
    elif cmd == "set-clock":
        # The device takes whole seconds: send one just as it starts
        time.sleep(1 - time.time() % 1)
        _, rtc = h.clock(round(time.time()))
        out("clock set" if rtc is not None
            else "clock set, but the device couldn't store it: it's lost at power-off")
    elif cmd == "ls":
        for i in h.ls(args[0] if args else "."):
            out(f"{'<dir>' if i['dir'] else i['size']:>10}  "
                f"{time.strftime('%Y-%m-%d %H:%M', time.localtime(i['mtime']))}  {i['name']}")
    elif cmd == "get" and args:
        data = h.get(args[0])
        path = args[1] if len(args) > 1 else args[0].rsplit("/", 1)[-1]
        if path == "-":
            sys.stdout.buffer.write(data)
            sys.stdout.flush()
        else:
            with open(path, "wb") as f:
                f.write(data)
            out(f"{path} ({len(data)} bytes)")
    elif cmd == "put" and len(args) == 2:
        with open(args[0], "rb") as f:
            h.put(args[1], f.read())
        h.commit()
        out("stored; the game restarted")
    elif cmd == "install" and args:
        with open(args[0], "rb") as f:
            data = f.read()
        if data[:2] != b"PK":
            raise DeviceError(f"{args[0]} isn't a .love file")
        h.put("Pockimusi.love", data)
        h.commit()
        out("installed; the game restarted")
    elif cmd == "restart-game":
        h.commit()
    elif cmd == "reboot":
        h.reboot()
    elif cmd == "poweroff":
        h.poweroff()
    elif cmd == "run" and args:
        for part in re.split(r"[;\n]", " ".join(args)):
            if part.split():
                step(h, part.split())
    else:
        raise DeviceError(f"don't know how to: {' '.join(words)} (see --help)")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--port", help="serial port, e.g. COM5 (default: find the handheld)")
    ap.add_argument("command", nargs="+", help="info, shot, press, down, up, wait, watch, set-clock, "
                    "ls, get, put, install, restart-game, reboot, poweroff or run")
    a = ap.parse_args()
    try:
        with Handheld(a.port) as h:
            step(h, a.command)
    except KeyboardInterrupt:
        pass
    except (DeviceError, OSError, ValueError) as e:
        sys.exit(f"pocki_usb: {e}")


if __name__ == "__main__":
    main()
