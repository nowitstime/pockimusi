# image/: the Pockimusi appliance image

Work in progress. The plan is [docs/APPLIANCE_IMAGE.md](../docs/APPLIANCE_IMAGE.md).
For now this folder only holds the Step 1 measuring tools. The Buildroot tree comes in Step 2.

## Step 1: measure the boot and take stock of the device (under muOS)

### A. Time the boot (stopwatch, 3 runs)

Use a Pockimusi build from `main` that has the boot timing lines (any build after this folder was added).
Set muOS to start Pockimusi without menus if you can (muOS can auto-launch a content item at boot). If not, go through the menus as fast as you can, and say so in the notes.

For each run, from fully off:

1. Start the stopwatch when you press power.
2. Write down the time when the first logo appears, when the muOS menu appears, and when Pockimusi's screen appears.
3. Open `ports/pockimusi/log.txt` and note the two lines:
   - `uptime at launch: N`: seconds from kernel start to the launcher starting
   - `uptime at first frame: N`: seconds from kernel start to Pockimusi's first frame
   (`log.txt` is overwritten on every launch, so read it after each run.)

The stopwatch time to Pockimusi minus `uptime at first frame` is roughly what the boot ROM and boot loader take.

### B. Take stock of the hardware (over SSH, ~1 minute)

Copy `image/tools/inventory.sh` to the device (for example into the SD card's root or `/tmp`), then:

```sh
sh inventory.sh        # parts list, live device tree, boot timing, first 16 MiB of the card
sh inventory.sh keys   # then press every button when asked (20 s per input device)
```

Each run writes `inventory-<date>.tar.gz` next to the script. Copy both off the device (scp, or read the card on a PC) and share them with the stopwatch notes.
The script only reads: it changes nothing on the device.
