# RatOS on NixOS (spike)

A minimal, reproducible NixOS image for Raspberry Pi 5 and Raspberry Pi 4, to
find out whether NixOS is workable on this hardware before any RatOS packaging
is done. One flake, two machines (`pi5`, `pi4`), one shared module.

Status: the Pi 5 image of the spike (Kalico, Moonraker, Mainsail, placeholder
config) boots from a USB drive on a real Pi 5; the Pi 4 image booted under
QEMU only. The RatOS configuration, the Linux host MCU and the configurator
(section "RatOS on top") were run as a container system built from the Pi 4
configuration, **not yet on a board**.

## Build

```bash
nixos/build.sh          # both images
nixos/build.sh pi5      # one image
nixos/build.sh check    # evaluate both machines, build nothing
nixos/build.sh package ratos-configurator   # one package: kalico, ratos-configurator
```

Requirements: Docker running an aarch64 Linux (Colima on an Apple Silicon Mac).
Nix is not installed on the Mac; it runs in the `nixos/nix:2.36.1` container,
natively for aarch64, with its store in the Docker volume `ratos-nixos-store`.

Results go to `nixos/out/` (ignored by git):

| File | Content |
| --- | --- |
| `ratos-nixos-pi5.img`, `ratos-nixos-pi4.img` | raw disk images, write with `dd` or Raspberry Pi Imager |
| `pi5.build-info.txt`, `pi4.build-info.txt` | build time, size, sha256 |

Measured on the Mac (11 CPUs, 8 GB for Colima): the first build of both images
took about 5 minutes including all downloads; a rebuild takes 1–2 minutes per
image. Nothing is compiled locally: the vendor kernel comes from the
`nixos-raspberrypi` binary cache, the rest from `cache.nixos.org`. Each image is
5.4 GiB (1 GiB firmware partition + 4.4 GiB root, of which 3.7 GiB used).

`flake.lock` pins every input, so the same commit builds the same system
(identical store paths). The image file itself is not bit-for-bit repeatable:
two builds from unchanged files gave different checksums, so compare systems by
store path, not by image hash.
Update with `nix flake update` inside the container when wanted.

### Login

User `pi` logs in over SSH with the password `raspberry`, as on the
Raspberry Pi OS image, or with an SSH key; `sudo` asks for no password. The
password is well known and therefore insecure; it is kept as it has been
until logins are reworked. It is set when the user is first created, so a
password changed with `passwd` stays.
`build.sh` reads the public key(s) from the file named by `SSH_PUBKEY_FILE`
(default `~/.ssh/id_ed25519.pub`) and copies it into a staging copy of this
directory inside the build container. The key never enters the working tree.

```bash
SSH_PUBKEY_FILE=~/.ssh/other_key.pub nixos/build.sh
```

Without the script: put the key(s) in `nixos/authorized_keys` (ignored by git)
and build with a `path:` reference, e.g. `nix build path:./nixos#images.pi5`.
A build without a key fails with a message rather than producing an image
nobody can log in to.

### Wi-Fi

NetworkManager and the Broadcom Wi-Fi firmware are in the image; no
credentials for a network of yours are. Three ways onto a network:

- **The setup hotspot**, as on the Raspberry Pi OS image. If the printer has
  joined no Wi-Fi network about 40 seconds after NetworkManager starts
  (`ratos-hotspot.service`), it opens the network `RatOS` with the password
  `raspberry` and is at `http://192.168.50.1/`. The configurator's wizard
  then saves a Wi-Fi network and restarts the printer, which joins it. The
  hotspot also opens when the printer is on Ethernet only. Its name and
  password are well known and therefore insecure; kept as they have been.
  The hotspot reaches the printer only: the printer forwards nothing between
  it and its other networks, and gives the hotspot's devices an address but
  no router and no name server.
  It is on 2.4 GHz, channel 6, with WPA2 only: the Pi's Wi-Fi chip cannot
  serve WPA3 as an access point, and 5 GHz would need a Wi-Fi country, which
  an image cannot assume.
  Checked on a Pi 5 booted from a freshly written SD card: the hotspot opens
  by itself, a Mac joined it with the password, got an address and loaded
  the configurator, and the wizard's scan lists the networks around.
  A drive on one of the Pi's USB 3 ports can block it: with the Pi booted
  from such a drive no device could join on 2.4 GHz, with or without a
  password, while the same hotspot moved to 5 GHz by hand worked. Not
  checked: that a saved network is joined instead of the hotspot opening,
  and logging in with the `pi` password.
- **Ethernet.**
- **A file on the card:** after flashing put a NetworkManager keyfile named
  `wifi.nmconnection` on the FAT partition (`FIRMWARE`). It is moved into
  NetworkManager's connection store on boot. This import has not been
  tested.

### After boot

- `ssh pi@ratos-nix-pi5.local` / `ssh pi@ratos-nix-pi4.local` (mDNS via Avahi)
- Mainsail at `http://<hostname>.local/`; Moonraker listens on localhost only,
  behind nginx
- Kalico starts with RatOS's initial setup configuration on the Linux host
  MCU and is `ready`; the configurator is at `http://<hostname>.local/configure`
- printer data is in `/home/pi/printer_data`, as on the Raspberry Pi OS image
- the root partition grows to fill the disk on first boot

## Layout

| Path | Purpose |
| --- | --- |
| `flake.nix` | inputs, the two machines, `images.pi5` / `images.pi4` |
| `modules/common.nix` | image layout, bootloader choice, user, SSH, NetworkManager, mDNS |
| `modules/printer.nix` | Kalico (through the nixpkgs Klipper service), host MCU, RatOS configuration, Moonraker, Mainsail |
| `modules/configurator.nix` | the configurator service and its nginx route |
| `pkgs/klipper-mcu/default.nix` | Klipper's MCU code as a Linux process |
| `pkgs/ratos-configuration/default.nix` | `configuration/` of this repository as a store path |
| `pkgs/ratos-configurator/default.nix` | the configurator app (`src/`), built with pnpm |
| `pkgs/kalico/default.nix` | the Kalico package |
| `pkgs/kalico/ratos-extensions.nix` | which RatOS extensions go into Kalico |
| `pkgs/pygam/default.nix` | pyGAM, needed by a RatOS extension |
| `modules/pi5.nix`, `modules/pi4.nix` | board module, default host name, `config.txt` settings |
| `build.sh` | containerised build |

## Approach for each board, and why

Both boards use [`nvmd/nixos-raspberrypi`](https://github.com/nvmd/nixos-raspberrypi)
(branch `main`, locked to the 2026-12-22 revision) on nixpkgs `nixos-26.05`:
Raspberry Pi's own kernel (6.18.65) with the matching firmware release, a
declarative `config.txt`, and the Raspberry Pi firmware loading the kernel and
initrd directly from the FAT partition, without U-Boot.

Options considered (NixOS wiki pages for Raspberry Pi, Pi 4 and Pi 5, as edited
between July and November 2026, and the projects' own sources):

| Option | Kernel | Boot chain | Verdict |
| --- | --- | --- | --- |
| nixpkgs generic aarch64 SD image | mainline | firmware → U-Boot → extlinux | Pi 5 boot files exist only on `nixos-unstable`, not in 26.05. Mainline kernel lacks the vendor camera, overlay and RP1 support a printer needs. |
| nixpkgs image + `nixos-hardware` profile | vendor (pinned) | firmware → U-Boot → extlinux | Official-adjacent, but the wiki states U-Boot 2026.07 cannot continue a Pi 5 boot from NVMe and says nothing about USB mass storage. A boot path that depends on U-Boot reading the boot device is the wrong bet for a Pi 5 that boots from USB. |
| `nix-community/raspberry-pi-nix` | vendor | firmware → kernel | Archived in March 2025. |
| **`nvmd/nixos-raspberrypi`** | vendor, cached | firmware → kernel | Chosen. Only the EEPROM bootloader has to read the boot device, which is the same path Raspberry Pi OS uses for SD, USB and NVMe. Has a binary cache, so no kernel build. |

**Pi 5.** Bootloader mode `kernel` (the project's default for Pi 5 images):
`config.txt` sets `os_prefix=nixos/default/`, and each NixOS generation gets its
own directory with kernel, initrd, `cmdline.txt`, device trees and overlays.
Up to four older generations are kept for rollback (select one by editing
`os_prefix`). Kernel is the BCM2712 build with 16K pages. The drivers on the
USB boot path (RP1, xHCI, USB storage, UAS) are built into the kernel, so the
initrd does not have to load anything to find the root filesystem. Root is
mounted by label (`NIXOS_SD`), so the same image works from SD or USB.

**Pi 4.** Same flake, same mode. The project's default for Pi 4 is U-Boot; it
is overridden to `kernel` so both boards share one boot path and one rollback
mechanism. The mode is not board-specific in the project's code, but Pi 4 with
`kernel` is less travelled than Pi 4 with U-Boot. If it misbehaves on hardware,
remove the `mkForce "kernel"` line in `common.nix` for Pi 4 to fall back.

## What was verified

- The flake evaluates for both machines (`build.sh check`).
- Both images build.
- Image inspection, both boards: MBR table; partition 1 FAT32 `FIRMWARE`, 1 GiB,
  holding `config.txt`, Pi 4 `start*.elf`/`fixup*.dat`, and
  `nixos/default/{kernel.img,initrd,cmdline.txt,*.dtb,overlays/}`; partition 2
  ext4 `NIXOS_SD`, bootable flag, store paths registered (inspected before Kalico was added; not repeated after). `kernel.img` is
  an ARM64 Image with 16K pages (Pi 5) or 4K pages (Pi 4). `config.txt` carries
  `dtparam=spi=on`, `dtparam=i2c_arm=on`, and on Pi 5 `usb_max_current_enable=1`.
- QEMU (`-M raspi4b`, software emulation) booting the Pi 4 image's own kernel,
  initrd and device tree from a fresh copy of the image: system state `running`,
  no failed units, 46 to 50 s to boot; root partition grown to 7 G on an
  8 G card; `sshd`, NetworkManager, Avahi, Kalico, Moonraker, nginx active;
  sshd reports password and keyboard-interactive login off, root login off;
  Mainsail answers HTTP 200; Moonraker reports app `Kalico`, version
  `20261228-gca40231-NixOS`, connected and in the expected `Unable to connect`
  MCU error, with no restarts and no compile attempt in `klippy.log`; Moonraker
  lists Kalico's `config_examples` and `docs` folders; the `ratos` object from
  RatOS's extension is among the printer objects Moonraker reports; Wi-Fi firmware files present.

Not verified, because it needs hardware: the firmware stage (EEPROM →
`config.txt` → kernel), anything on Pi 5 (QEMU has no Pi 5 machine), USB boot,
Wi-Fi association, Ethernet, mDNS on a real network, `/dev/spidev*` and
`/dev/i2c-*` (created from `config.txt`, which QEMU does not read), and the
Wi-Fi keyfile import.

## Kalico

nixpkgs has stock Klipper only (0.13.0-unstable-2026-03-21). The images run
Kalico instead, from `pkgs/kalico/default.nix`, set as
`services.klipper.package` in `modules/printer.nix`.

- **Source.** `matti125/kalico`, branch `ratos/kalico`, as the flake input
  `kalico`. `flake.lock` pins the commit (`ca402319` at the time of writing).
  To take a newer commit, run `nix flake update kalico` in a Nix container, or
  delete the `kalico` entry from `flake.lock` and build. Nothing moves it
  silently.
- **Why not an override of the nixpkgs `klipper` package.** That package
  installs the contents of `klippy/` flat and compiles the C helper there.
  Kalico's `klippy.py` imports `klippy` as a package from the parent directory,
  so an override builds but then tries to run `gcc` at start-up. The Kalico
  package keeps the upstream tree shape under `lib/kalico/`.
- **C helper.** Compiled at build time with the Nix compiler. Kalico's
  `-march=native -mtune=native` is removed: the build machine is not the Pi.
  The build fails if the installed copy would still try to compile.
- **Python.** Python 3.13 and library versions come from nixpkgs, not from the
  pins in Kalico's `pyproject.toml` (numpy, greenlet, cffi, pyserial and
  markupsafe differ). `matplotlib` and `scipy` are included because resonance
  testing, load cell and INDX modules import them. The package with its
  dependencies is 739 MiB.
- **Version.** Kalico reports `<commit date>-g<short commit>-NixOS`, written to
  `klippy/.version`; there is no git checkout at run time, so branch and
  remote show as `?`.
- **RatOS extensions.** The store is read-only, so nothing can be symlinked
  into the Kalico checkout on the printer the way `ratos extensions register`
  does on the Raspberry Pi OS image. The extensions are copied into
  `klippy/extras` and `klippy/kinematics` when the package is built. The list
  is in `pkgs/kalico/ratos-extensions.nix` and mirrors
  `verify_registered_extensions` in `configuration/scripts/ratos-common.sh`:
  - from `configuration/klippy` of this repository: `ratos`, `ratos_homing`,
    `ratos_dual_carriage_extras`, `linear_movement_vibrations`,
    `z_offset_probe`, `resonance_generator`, `fastconfig`, `named_offsets`,
    `beacon_mesh`, `beacon_true_zero_correction`, `beacon_user_z_offset`,
    `beacon_adaptive_heat_soak` with its training data, and the
    `ratos_hybrid_corexy` kinematics;
  - `beacon.py` from `beacon3d/beacon_klipper`, flake input `beacon`, pinned
    in `flake.lock`;
  - not `gcode_shell_command.py` (Kalico ships its own, as on the Raspberry Pi
    OS image) and not `vaoc_led.py` (not registered there either).

  An extension with the name of a module Kalico already ships fails the
  build, and so does one that does not import. Changing an extension means
  rebuilding the system, not editing a file on the printer.
- **pyGAM.** `beacon_adaptive_heat_soak` needs `pygam`, which nixpkgs does not
  have; it is packaged in `pkgs/pygam`. pyGAM 0.12.0 declares scipy < 1.17 and
  nixpkgs has 1.17.1, so that limit is lifted. Fitting RatOS's heat soak model
  with this combination works. Compared on 2026-12-31 against the Raspberry
  Pi OS versions (Python 3.11.2, numpy 2.2.2, scipy 1.16.3): scipy 1.16.3 and
  1.17.1 give bit-identical fits with everything else equal, and the whole
  NixOS environment differs from the Raspberry Pi OS one by at most
  1.2e-11 nm/s in the soak threshold over every case the soak command can
  request, from numpy and BLAS. No soak decision changes. The reference ran
  in a container, not on a Pi running Raspberry Pi OS.

Not done for Kalico:

- **MCU firmware.** `services.klipper.firmwares` and `klipper-genconf` pass
  this package to nixpkgs' `klipper-firmware`, which builds from its `src`.
  That path was not built or tried.
- **Linux host MCU**: built and running, see "RatOS on top". Not tried with
  real GPIO, SPI or I2C devices.
- **`hub-ctrl`.** Kalico compiles this helper at run time with `gcc` when a
  config asks it to power-cycle a USB hub. That will fail on this image.
- **Cross compilation** is not handled; the package builds natively for
  aarch64 only.
- **Beacon firmware update**: `ratos-beacon-update.service` runs
  `update_firmware.py` from the Beacon repository; the configurator starts
  it. Not tried with a Beacon connected.
- **Timelapse**: the moonraker-timelapse component is part of Moonraker and
  switched on, and `timelapse.cfg` is linked into the config directory for
  `printer.cfg` to include. Moonraker loads it; no timelapse was recorded.
- **No run against a real MCU.** Tested only up to the point where Kalico
  starts, loads its config and fails to open the placeholder serial port. In
  the build container a config with `ratos_hybrid_corexy` kinematics and the
  sections `ratos`, `ratos_homing`, `fastconfig`, `named_offsets`,
  `resonance_generator` and `gcode_shell_command` got that far. The Beacon
  modules, `z_offset_probe`, `linear_movement_vibrations` and
  `ratos_dual_carriage_extras` were only imported, not configured: they need
  hardware sections.

## RatOS on top

What turns the image from "Kalico with a placeholder" into a RatOS system.
Verified in a container system built from the Pi 4 configuration (no boot
loader, no Wi-Fi, no Avahi), not on a board.

- **Layout.** Printer data is in `/home/pi/printer_data` (`config`, `logs`,
  `gcodes`, `comms`, `ratos`) and Kalico, Moonraker and the configurator run
  as `pi`, as on the Raspberry Pi OS image. RatOS's configuration, scripts
  and documentation name these paths, so nothing in `configuration/` is
  patched.
- **RatOS configuration.** `configuration/` is a package, linked at
  `printer_data/config/RatOS`. It is read-only and changes with the system.
  Script shebangs are rewritten, because NixOS has no `/bin/bash`.
  `/home/pi/.ratos.env.system` tells the scripts where Kalico is. The scripts
  themselves were not run (shaper graphs and so on).
- **First start.** `printer.cfg` is created once as
  `[include RatOS/printers/initial-setup.cfg]`; after that it is the user's.
- **Linux host MCU.** `klipper_mcu` is built from the Kalico source and runs
  as root before Kalico, on `/tmp/klipper_host_mcu`. Kalico reaches `ready`
  with the initial configuration. Its version string contains the build
  time, so the package is not reproducible.
- **Moonraker.** RatOS's settings without the `update_manager` sections;
  nginx no longer cuts API requests after 60 s.
- **Configurator.** Built with pnpm 9 and Node.js 22 (the Raspberry Pi OS
  image uses Node.js 18) from `src/`; `pkgs/ratos-configurator/pnpm-deps.hash`
  must be updated when `src/pnpm-lock.yaml` changes (a build with the wrong
  value prints the right one). Served at `/configure`. Saving a configuration
  through its API wrote `RatOS.cfg`, `printer.cfg` and `ratos-printer.json`
  and restarted Kalico. The wizard was not clicked through in a browser.
  - The build downloads a font (`next/font/google`), so it needs the network
    and works only because the build container runs without the Nix sandbox.
  - nixpkgs marks pnpm 9 as insecure (end of life). It is allowed for this
    build because the lock file needs it; it is not installed on the printer.
  - The package is the whole app directory with all of `node_modules`,
    development dependencies included.
  - The configurator does not use `sudo` here. Everything that needs more
    than its own user may do goes through a platform layer
    (`src/server/platform`), chosen by `RATOS_PLATFORM=nixos` in the service's
    environment; without that variable it runs the sudo scripts as on the
    Raspberry Pi OS image. On NixOS: Wi-Fi scan and saving a network through
    `nmcli` (user `pi` is in group `networkmanager`), the host name through
    `hostnamectl` (a polkit rule in `modules/configurator.nix`), reboot
    through `systemctl reboot` (Moonraker's polkit rule). Extensions are part
    of the Kalico package, so registering them does nothing.
  - The host name is state in `/etc/hostname`, not part of the system
    definition, because the wizard lets the user change it.
    `ratos.defaultHostName` is what a new image starts with.
  - Versions come from the build: `build.sh` records `git describe` of the
    repository, shown as the RatOS version and in `/etc/ratos-release`.
  - RatOS's udev rules (`/dev/RatOS/<serial>`, the per-board names) are
    installed with the script path pointing into the store.
  - The `ratos` command line tool is built into the package and is on the
    PATH with the service's environment (there is no `.env` file); Kalico
    runs `ratos postprocess` on every print file. `ratos doctor` and the
    commands that switch branches or frontends repair or replace software in
    place, which this system does not allow; they say so and stop.
  - The debug archive takes the kernel log and the warnings of this boot
    from the journal, since there are no log files under `/var/log`.
  - The CPU governor is `performance`, as RatOS expects.
- **MCU firmware** (`pkgs/mcu-firmware`): firmware for every board in
  `configuration/boards`, built from the same Kalico source as the host
  software, from each board's `firmware.config`. Nothing is compiled on the
  printer and there is no compiler on it. One directory per USB serial number
  a board can have: the board id, and for toolboards also `<id>-t0` and
  `<id>-t1`, because the serial number is compiled in and a toolboard gets the
  serial number of its toolhead. 72 firmwares, 5 MB together.
  - The configurator's "compile" hands out the prebuilt file
    (`RATOS_FIRMWARE_DIR`), so downloading firmware for flashing by SD card
    works as before.
  - Flashing over USB and in DFU mode goes through `ratos-flash@.service`
    (`pkgs/ratos-flash`), which runs as root and is started by the
    configurator; the request is the unit's instance name and the result is
    read from the journal. It follows `configuration/scripts/flash-path.sh`.
    Tested on a Pi 5 with an Octopus Pro H723 V1.1 that came with Marlin:
    flashed in DFU mode, then again over its USB path, both through the
    configurator; the board came back as Klipper under `/dev/RatOS/` each
    time and reports the same version as the host software. No other board
    and no toolboard has been flashed with it.
  - Left out, with the reason recorded in `flake.nix`: `ay-caramba` and
    `ldo-orbitool-o2` (the firmware does not fit in the STM32F042's 32 KB with
    this Kalico), `mellow-fly-sht-36-v3` (its `firmware.config` no longer
    selects the RP2040), and `prusa-einsy` (AVR, no compiler set up). Whether
    the first three build on the Raspberry Pi OS image with Kalico was not
    checked. The three boards flashed through an SD card in the board
    (`btt-skr-14`, `btt-skr-14-turbo`, `btt-skr-pro-12`) have firmware but
    cannot be flashed from the configurator.
  - The compiler is `gcc-arm-embedded-13`, the oldest in nixpkgs; the
    Raspberry Pi OS image has GCC 12. The firmware version string contains the
    build time, so the firmware is not reproducible bit for bit.
- **Release images**: `build.sh release` builds both images and compresses
  them to `out/release/ratos-nixos-<board>-<version>.img.zst` with a
  `.sha256` next to each. About 1.9 GB each (9 GB raw), under the 2 GiB
  that GitHub Releases takes; the system is 4.8 GB,
  of which the configurator with its `node_modules` is 1 GB and
  `linux-firmware` 0.8 GB.
- **Binary cache** (`build.sh cache [pi5 pi4]`): copies each system with
  everything it needs into `out/cache`, signed with the key in
  `NIX_CACHE_KEY_FILE`, and writes `out/cache/system-<board>` naming the
  system. The directory is static files for any web server (2.1 GB for one
  board). A printer uses it when `nixos/binary-cache.json` (`{ "url": …,
  "publicKey": … }`) exists at build time; it sets `ratos.binaryCache`.
  The file names whoever publishes the builds: the one in git points at
  `https://cache.secium.fi`, so printers built from this repository take
  updates from there and accept only that key. Someone publishing their own
  builds replaces it with their own address and public key. Neither value
  is secret; the secret key stays with the publisher, outside the
  repository. A path signed with another key is refused.
- **Publishing** (`publish.sh`): the cache goes to Cloudflare R2, the images
  to GitHub Releases.
  - `publish.sh cache` uploads `out/cache` to the bucket named in
    `R2_BUCKET`, with an R2 API token as `AWS_ACCESS_KEY_ID` and
    `AWS_SECRET_ACCESS_KEY` in the environment. It deletes nothing and
    uploads in an order that never offers a printer something that is not
    there yet: archives, then their descriptions, last `system-<board>`.
    Tested against a local S3 server (2013 files, a second run uploads
    nothing, Nix fetched the system back over HTTP), not against R2.
  - `publish.sh images TAG` uploads `out/release` as a draft GitHub release.
    GitHub takes files under 2 GiB; it stops if an image is larger.
  - To set up, once: make an R2 bucket and give it a public address (a
    custom domain or its r2.dev address); make an API token that may write
    to that bucket; make the signing key with `nix key generate-secret
    --key-name NAME > FILE` and keep the file off the repository. Then put
    the public address and the public key (`build.sh cache` prints it) into
    `nixos/binary-cache.json` and build images from that.
- **Updates and rollback** (`pkgs/ratos-update`): `ratos-update apply`
  reads `system-<board>` from the cache, fetches that system (only the paths
  the printer lacks) and makes it the one that boots next; `ratos-update
  rollback` makes the previous generation the next one; `status`, `check`
  and `list` need no root. The configurator has the same as
  `systemUpdateStatus`, `systemUpdateApply` and `systemUpdateRollback` in
  its API, through `ratos-update@.service`; there is no page for it yet. An
  update takes effect on reboot, never under a running print.
  - Tested on the Pi 5 through the configurator's API: update offered,
    applied (14 paths fetched), rebooted into the updated system, rolled
    back, rebooted into the previous one. Kalico was ready after each boot.
  - `system-<board>` is not signed, so whoever controls the cache host
    could point it at an older signed system. Each system records when its
    source is from (the commit's time; the build time for uncommitted
    changes), and `apply` refuses one older than the system it would
    replace unless called with `--allow-older`. Tested on the Pi 5: refused
    through the configurator, taken with the option.
  - After an update the three newest generations are kept and what only
    older ones needed is removed (on the Pi 5: seven generations and 11 GB
    became three and 5.4 GB). The running system is never removed.
  - Moonraker's update manager is left out on NixOS: nothing in it can be
    updated, and Mainsail hides its update panel without it. Instead a
    Moonraker component (`pkgs/moonraker/ratos_system.py`) asks
    `ratos-update check` every six hours and raises an announcement,
    "RatOS update available", that links to the configurator's System page;
    `ratos-update` has it look again after every change, so the notice goes
    away once the update is installed. Mainsail's sidebar gets a "System
    Updates" link to the same page (`.theme/navi.json` in the config folder,
    copied only if there is none). Tested on the Pi 5 with a local cache:
    the announcement appeared when the cache offered a system and was gone
    after the update, Moonraker serves the link file and has no warnings.
    Not looked at in Mainsail itself.
  - The configurator has a "System" page (`/configure/system`, only on
    NixOS): the kept systems with the running one and the one that starts
    on restart marked, and buttons to install an update, go back to any
    kept system (`ratos-update select-N`) and restart. It stays reachable
    on a printer that is not set up. Tested on the Pi 5: selected an
    earlier system, restarted into it from the page, then returned to the
    newest one; installed an offered system through the page's API and
    restarted into it.
  - Run by the printer's user, `ratos-update apply` and `rollback` start
    their service and print its output, so neither needs `sudo`.
- **Copying a system by hand**, without a cache: `build.sh system pi5` builds
  the system; its store paths are copied with `nix-store --export` /
  `--import` over SSH and activated with `switch-to-configuration`.

## Known gaps and risks

### What makes Pi 5 support fragile

- **Not booted on hardware.** Everything about the firmware stage on Pi 5 is
  from reading sources and inspecting the image.
- **Community dependency.** Pi 5 support with the vendor kernel rests on one
  community flake and its Cachix cache. It is active (kernel and firmware
  bumped within the last weeks), but it is not part of nixpkgs. If the cache
  disappears, the kernel has to be compiled (not timed; expect an hour or
  more on this Mac, far longer on a Pi). `flake.lock` protects against upstream changes, not against
  the cache being garbage-collected.
- **Bootloader mode in flux upstream.** The older `kernelboot` mode is
  deprecated in favour of `kernel`; the module warns that defaults will change.
  The mode is set explicitly here for that reason.
- **Kernel and firmware must match.** The project ships them as bundles; an
  update that takes one without the other can break boot. Update only through
  the flake input.
- **16K pages on Pi 5.** Some prebuilt software assumes 4K pages. Nothing in
  this image is affected, but it is a known source of surprises (the project
  offers a `page-size-16k` module for jemalloc users).
- **FAT partition holds every generation.** Roughly 65 MB per generation;
  1 GiB is reserved, four generations kept. Updates write kernels to FAT, so a
  power cut during `nixos-rebuild switch` is a risk the Raspberry Pi OS image
  has in the same form during `apt` kernel upgrades.
- **USB power.** `usb_max_current_enable=1` is in `config.txt` as on the
  Raspberry Pi OS image, but on the test Pi 5 that setting alone was not
  enough when booting from a USB drive; the EEPROM setting
  `PSU_MAX_CURRENT=5000` does the work there. The image does not and cannot
  set EEPROM values. A proper 27 W supply makes both unnecessary.

### Differences from the Raspberry Pi OS image

- **Camera stack.** crowsnest (its current Python version) runs the streamers
  named in `crowsnest.conf`, which is written once and then belongs to the
  user and the configurator. `ustreamer` comes from nixpkgs; `camera-streamer`
  (needed for the VAOC view, which uses WebRTC) is built here
  (`pkgs/camera-streamer`). nginx serves them at `/webcam/` to `/webcam4/`.
  Checked on a Pi 5 with a USB camera and `ustreamer`: a snapshot is served
  at `/webcam/`. Not checked: `camera-streamer` with a camera (crowsnest
  refuses that mode on a Pi 5, which has no hardware encoder; it needs a
  Pi 4), and CSI cameras, which crowsnest detects with `rpicam-hello`, not
  installed here.
- **Touchscreen.** KlipperScreen (0.4.5 from nixpkgs) runs alone on the
  display in the `cage` kiosk compositor, where the Raspberry Pi OS image
  uses an X server. `KlipperScreen.service` starts only when a display is
  connected at that moment; after plugging one in, restart the service.
  Checked on a Pi 5 with a display connected: it starts and reaches its main
  menu according to its log. The picture and touch input were not looked at.
- **Device tree settings.** SPI and I2C are enabled as on Raspberry Pi OS, and
  `i2c-dev` is loaded. Differences: the Raspberry Pi OS image applies
  `dtoverlay=disable-bt` to free the primary UART for an MCU and removes the
  serial console from the kernel command line; this image keeps Bluetooth's
  claim on the UART and keeps `console=serial0` (useful while debugging boot,
  wrong for a printer with a UART-connected MCU). The Raspberry Pi OS image
  uses `vc4-fkms-v3d` on Pi 4 for BTT touch screens and sets `gpu_mem`; this
  image uses full KMS and no `gpu_mem`. No CM4/CM5-specific handling was
  reviewed.
- **GPIO.** Groups `gpio`, `i2c`, `spi` and the Raspberry Pi udev rules are
  present and `pi` is a member. Klipper's Linux host MCU process
  (`klipper_mcu`) runs as root.
- **Image size.** 5.4 GiB. `linux-firmware` alone is 840 MiB because all
  redistributable firmware is enabled; restricting it to the Raspberry Pi
  wireless firmware is the obvious first cut.
- **Wi-Fi regulatory domain** is not set (Raspberry Pi OS sets it at first
  boot). 5 GHz channels may be unavailable until it is.
- **Read-only system.** `/etc` and the software are generated from this flake;
  changes made by hand on the printer are lost or impossible. That is the point
  of the exercise, and also the main thing the configurator's update path
  (Moonraker pulling a deployment branch, scripts editing system files) will
  have to be redesigned around. Moonraker's update manager is not configured.
- **Not present at all:** the `ratos` CLI and update hooks, log rotation as RatOS sets it up, swap.
- **Test-rig settings** that must be revisited before anything is released:
  the well-known `pi` password and hotspot password, passwordless `sudo`,
  serial console enabled.

### Build environment

- The Nix store volume grows with each build; `build.sh` deletes the store
  copies of the images after exporting them. To reclaim everything:
  `docker volume rm ratos-nixos-store` (the next build downloads again).
- Builds run with the Nix sandbox off (the `nixos/nix` container default).
  Enabling it needs a privileged container.
