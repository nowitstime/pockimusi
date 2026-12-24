"""pocki-usbd and tools/pocki_usb.py against each other, over a pty.

    python3 tests/test_usbd.py      # needs gcc, zlib's headers and pyserial

Covers the protocol and files. A computer has no handheld screen, buttons or
pocki-powerd, so for those it only checks that they fail with a clear error.
"""
import os
import pty
import subprocess
import sys
import tempfile
import time
import tty

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "image/package/pocki-powerd/src")
sys.path.insert(0, os.path.join(ROOT, "tools"))
from pocki_usb import DeviceError, Handheld  # noqa: E402


def refused(h, line, why):
    try:
        h.command(line)
    except DeviceError as e:
        assert why in str(e), f"{line}: {e}"
        return
    raise AssertionError(f"{line} was accepted")


def check(h, data):
    info = h.hello()
    assert info["love"] == "builtin", info
    assert info["features"] == ["time", "shot", "press", "events", "power"], info

    blob = os.urandom(200_000)
    h.put("conf/new/blob.bin", blob)
    assert not os.path.exists(f"{data}/conf/new/blob.bin"), "stored before COMMIT"
    h.commit()
    assert h.get("conf/new/blob.bin") == blob
    assert [i["name"] for i in h.ls("conf")] == ["new"]
    h.delete("conf/new")
    h.commit()
    assert h.ls("conf") == []
    refused(h, "GET ../etc/passwd", "bad path")

    now, _ = h.clock()
    assert abs(now - time.time()) < 3
    for line, why in [
        ("TIME 5", "usage"), ("TIME soon", "usage"),
        ("EVENTS maybe", "usage"),
        ("PRESS", "which button"), ("PRESS Q", "unknown button"), ("PRESS A+Q", "unknown button"),
        ("PRESS A 0", "usage"), ("PRESS A 99999", "usage"), ("DOWN A 50", "usage"),
        ("PRESS POWER", "REBOOT or POWEROFF"),
        ("NOPE", "unknown command"),
    ]:
        refused(h, line, why)
    if not os.path.isdir("/dev/dri"):
        refused(h, "SHOT", "nothing on the screen")
    refused(h, "PRESS A", "no input device")
    refused(h, "REBOOT", "pocki-powerd isn't running")
    h.command("EVENTS ON")
    h.command("EVENTS OFF")

    # "!" lines are events, wherever they turn up between replies
    h._buf = b"!KEY A 1 100\n!KEY A 0 180\n"
    h.hello()
    assert h.events == [("A", True, 100), ("A", False, 180)], h.events


def main():
    with tempfile.TemporaryDirectory() as tmp:
        usbd, data = f"{tmp}/pocki-usbd", f"{tmp}/data"
        os.makedirs(f"{data}/conf")
        subprocess.run(["gcc", "-Wall", "-Wextra", "-O2", "-o", usbd, f"{SRC}/pocki-usbd.c",
                        f"{SRC}/shot.c", "-lz"], check=True)
        host, dev = pty.openpty()       # the daemon's end is the pty's other side
        host2, dev2 = pty.openpty()
        for f in (host, dev, host2, dev2):
            tty.setraw(f)
        # Join the two ptys, so that both programs get a real tty by name
        pump = subprocess.Popen([sys.executable, "-c", PUMP, str(host), str(host2)], pass_fds=(host, host2))
        proc = subprocess.Popen([usbd, data], env={**os.environ, "POCKI_USBD_TTY": os.ttyname(dev)})
        try:
            with Handheld(os.ttyname(dev2), timeout=10) as h:
                check(h, data)
        finally:
            proc.kill()
            pump.kill()
    print("test_usbd: ok")


PUMP = """
import os, select, sys
a, b = int(sys.argv[1]), int(sys.argv[2])
while True:
    for f in select.select([a, b], [], [])[0]:
        data = os.read(f, 4096)
        while data:
            data = data[os.write(b if f == a else a, data):]
"""

if __name__ == "__main__":
    main()
