# Portable HPE Toolbox

[![Check scripts](https://github.com/ByQuadiix/Portable-HPE-Toolbox/actions/workflows/pruefen.yml/badge.svg)](https://github.com/ByQuadiix/Portable-HPE-Toolbox/actions/workflows/pruefen.yml)
![Version](https://img.shields.io/badge/version-1.4.0-blue)
![License](https://img.shields.io/badge/license-MIT-green)

[Deutsch](README.md) · **English**

**IT tools live ISO builder**

Builds a **Debian 13 live ISO** on Windows with a double-click, as a toolkit for servers and RAID controllers. The build runs in WSL 2. The booted system:

- starts straight into a **root terminal** (autologin, no GUI),
- gets an address on every network card via **DHCP** and uses a **fixed hostname**. If no DHCP server answers, it can fall back to a **static IP**,
- offers **SSH with root login** (password and/or SSH key),
- shows an **overview** at startup: credentials, IP, gateway, DNS, time, network cards, hardware, RAID controllers, iLO/BMC IP and drives,
- offers a **web panel** (HTTPS, login with the root password) to manage the server in a browser: system, network, drives/SMART, RAID, iLO, tasks, wiping and reports,
- manages the **iLO directly from the server without the iLO password** (`ilo`): reset passwords, add users, set the IP,
- ships its own commands:
  - **`report`** collects all diagnostic data into one ZIP file,
  - **`belastung`** (*stress test*) runs a burn-in test ending in PASSED or FAILED,
  - **`loeschen`** (*wipe*) erases drives and creates a **PDF erasure certificate**,
- contains about 100 **IT tools**, including the HPE tools `ssacli`, `ssaducli`, `hponcfg` and `storcli64`/`storcli2` for **HPE MR controllers** (Gen10 Plus/Gen11).

> The tool's user interface (overview, commands, messages) is in **German**. Command names stay German on purpose, so the table below gives the English meaning.

## Quick start

1. Double-click **`ISO-bauen.cmd`** (*build ISO*). The first run creates **`einstellungen.local.ps1`** (*local settings*) and opens it in Notepad.
2. Enter at least the **hostname** (`$Hostname`) and the **root password** (`$RootPasswort`) there, then save.
3. Optionally put your own `.deb` packages into **`extra-debs/`**.
4. Double-click **`ISO-bauen.cmd`** again.

The finished ISO is placed in **`ausgabe/`** (*output*), e.g. `it-tools-myserver-2026-12-05.iso`, about 1.1 GB. Write it to a USB stick with [Rufus](https://rufus.ie) in DD mode, use [Ventoy](#ventoy), or boot it in a VM.

**On the very first run**, WSL and Debian are set up automatically. If WSL is missing completely, an administrator prompt appears and a reboot is required. Afterwards just run `ISO-bauen.cmd` again.

The first build takes about 25 minutes. Later builds are faster because the package cache stays in WSL.

## Settings (`einstellungen.local.ps1`)

Your settings live in `einstellungen.local.ps1`. It is created from the template `einstellungen.beispiel.ps1` and excluded via `.gitignore`, so **your password never ends up on GitHub.**

| Setting | Meaning |
|---|---|
| `$Hostname` | Fixed hostname of the live system |
| `$RootPasswort` | Root password for console, SSH and web panel. **Always use single quotes**: `'My$Password'`. With `"…"` PowerShell would swallow `$` characters (the builder then stops with a hint). Write a `'` inside the password as `''`. |
| `$PasswortAnzeigen` | Show the password in the startup overview |
| `$SshPasswortLogin` | `$false` = SSH with key only |
| `$SshPublicKey` | Path to a `.pub` file installed as root's `authorized_keys` |
| `$DnsServer` | Fixed DNS server; empty = DNS from DHCP |
| `$FallbackIP` | Static IP with prefix (e.g. `192.168.1.250/24`) used if DHCP does not answer; empty = off |
| `$FallbackGateway`, `$FallbackDns` | Gateway and DNS for the fallback IP |
| `$FallbackWartezeit` | Seconds to wait for DHCP first (default 30) |
| `$NtpServer` | Own time server, e.g. `ntp.company.local`; empty = Debian pool or via DHCP |
| `$WebPanel` | Start the web panel at boot (default `$true`) |
| `$WebPanelPort` | Web panel port (default 443) |
| `$HpeTools` | HPE `ssacli`, `ssaducli`, `hponcfg`, `storcli`, `storcli2` from the official HPE repository |
| `$ZusatzPakete` | Additional Debian packages, separated by spaces |
| `$Tastatur`, `$Sprache`, `$Zeitzone` | Keyboard, locale, time zone (default German, Europe/Berlin) |
| `$WslDistribution` | WSL distribution used for building (default `Debian`) |

## Web panel

After boot, open **`https://<IP>`** (also shown in the overview) and log in with the **root password**. The browser warns about the self-signed certificate on first access; accept it to continue.

Tabs: overview (model, serial, BIOS, CPU, RAM, temperature, network, iLO, time), network (NICs, routes, LLDP), drives (SMART status, temperature and power-on hours, also behind RAID controllers), RAID (Smart Array, MR, mdadm), iLO (firmware, network, users, sensors, event log, **set password, add user, IP/DHCP, iLO reset**), tasks (start report and stress test, live output), wipe (select drives, PDF certificates), reports (download, folders as ZIP) and system (reboot, power off).

**Protection:** HTTPS only (TLS 1.2+), login required, 8-hour sessions, a one-minute lockout after 5 wrong passwords. **Dangerous actions** (wipe, all iLO changes, reboot, power off) require the root password **again**, and wiping additionally requires typing `LOESCHEN`. SameSite cookies, a custom request header and a Content Security Policy protect against cross-site attacks. Disable the panel with `$WebPanel = $false`.

## Toolbox commands in the live system

| Command | Meaning |
|---|---|
| `info` | Show the overview again |
| `hilfe` | *Help*: list of the most important tools |
| `report` | Diagnostic report as ZIP |
| `belastung [minutes]` | Stress test (default 30 minutes) |
| `loeschen` | Wipe drives with PDF certificate |
| `ilo` | Manage the iLO locally **without the iLO password**: `ilo` (status), `ilo passwort USER`, `ilo benutzer NAME`, `ilo ip IP/PREFIX GATEWAY [DNS]`, `ilo dhcp`, `ilo neustart` (restart iLO), `ilo log [N]` |
| `teilen` | *Share*: get reports in a browser (via the web panel, or a simple web server without login on port 8080) |

For `report`, `belastung` and `loeschen`, the last argument sets where results are written: *(empty)* = `/root/reports/` (the output shows the matching `scp` command), `usb` = first plugged-in USB stick (FAT, exFAT, NTFS or ext4, unmounted afterwards; the stick the toolbox boots from is never used), or any `/path`.

### `report` – diagnostic report

- **HPE Smart Array:** `ssacli ctrl all show config detail` and `status`, ADU report (`ssaducli`), iLO configuration (`hponcfg`)
- **HPE MR controllers:** `storcli64` / `storcli2`: controller, drives, event log
- **Drives:** SMART (`smartctl -x`, also behind RAID controllers), NVMe SMART, `lsblk`, mdadm, LVM
- **iLO/IPMI:** `mc info`, LAN configuration, system event log (SEL), sensors (SDR), FRU
- **System:** `dmidecode`, `lspci`, `lshw`, `inxi`, sensors, RAS memory errors, `dmesg`, journal
- **Network:** addresses, routes, DNS, LLDP neighbours, `ethtool` per NIC

### `belastung` – stress test

`belastung` runs for 30 minutes; `belastung 120 usb` runs for two hours and writes the log to a USB stick.

- **CPU and RAM** are loaded with `stress-ng`, and memory is verified (`--verify`).
- **Drives** are tested with `fio`, **read-only**. No data is changed.
- **Monitored:** CPU and server temperatures and fan duty (every 15 s, also as CSV), memory errors (EDAC), CPU throttling, new iLO event log entries, fan faults of the last 24 hours and hardware messages in the kernel log.
- The result is **BESTANDEN** (*passed*) or **FEHLER** (*failed*) with reasons. Correctable memory errors, new iLO events and temperatures of 95 °C or more are shown as warnings.

### `loeschen` – wipe drives with PDF certificate

`loeschen` uses the default method and writes certificates to `/root/reports`; `loeschen usb` writes them to a USB stick; `loeschen --methode dodshort` picks another method; `loeschen --help` lists all options.

- Lists all drives with size, type, model and serial number. You choose by number or `alle` (*all*) and confirm by typing **`LOESCHEN`**.
- Wiping is done with `nwipe`. The **default method `prng`** writes one pass of random data, verifies it and finally blanks with zeros (NIST 800-88 “Clear”). Alternatives: `zero`, `dodshort` (3 passes), `dod` (7), `gutmann` (35), `ops2`, `is5enh`.
- `nwipe` creates a **PDF certificate** per drive with serial number, method, result and timestamp.
- The live medium and the target stick are never offered. Mounted drives are refused.
- **Notes:** Behind a RAID controller, logical drives are wiped. For one certificate per physical disk, switch the controller to HBA mode or delete the arrays first. On SSDs/NVMe, overwriting is not guaranteed to be complete because of wear levelling; add `nvme format -s1` or ATA Secure Erase. Over SSH, start it inside `tmux` so a dropped connection does not abort the wipe.

## Ventoy

Instead of writing the ISO to its own stick with Rufus, you can copy it to a [Ventoy](https://www.ventoy.net) stick next to other ISOs (e.g. HPE SPP or Windows installers).

- The ISO is a standard Debian live image (`live-build`, GRUB/ISOLINUX), which Ventoy supports in **normal mode**.
- If it does not boot, press **Ctrl+R** in the Ventoy menu to switch to **GRUB2 mode** and select the ISO again.
- The Ventoy stick counts as the live medium. `loeschen` never offers it, and it is not used as the target of `report usb`, `belastung … usb` or `loeschen usb`. Use a second stick or `scp` instead.

> Tested on an HPE ProLiant DL360 Gen10 with Ventoy: boot, stick detection (it is never offered for wiping), web panel, `report` and `belastung`.

## Own vendor tools (`extra-debs/`)

Download tools that may not be redistributed from the vendor and put the `.deb` files (amd64) into `extra-debs/`; they are included automatically. Examples: Dell **PERC CLI**, HPE **iLOrest**. `.deb` files are excluded from the repository via `.gitignore`.

## Included tools (selection)

| Area | Tools |
|---|---|
| RAID / storage | `ssacli`, `ssaducli`, `storcli64`, `storcli2`, `mdadm`, `lvm2`, `smartctl`, `nvme`, `hdparm`, `sg3-utils`, `lsscsi`, `ledmon`, `multipath-tools`, `open-iscsi` |
| Recovery / cloning / wiping | `testdisk`, `ddrescue`, `partclone`, `nwipe`, `parted`, `gdisk`, NTFS, XFS, Btrfs, exFAT |
| Hardware | `inxi`, `lshw`, `hwinfo`, `dmidecode`, `sensors`, `ipmitool`, `hponcfg`, `stress-ng`, `memtester`, `fio`, Memtest86+ in the boot menu |
| Network | `ethtool`, `tcpdump`, `nmap`, `mtr`, `iperf3`, `arp-scan`, `lldpd`, `dig`, `socat` |
| Firmware | Broadcom, QLogic, Intel and Realtek NICs (`firmware-*`) |

## Files

| File | Purpose |
|---|---|
| `ISO-bauen.cmd` | Launcher (double-click) |
| `einstellungen.beispiel.ps1` | Settings template |
| `einstellungen.local.ps1` | Your settings (created automatically, not in the repository) |
| `ISO-bauen.ps1` | Windows part: set up WSL/Debian, start the build, copy the ISO |
| `build-iso.sh` | Linux part using `live-build`; also runs standalone on Debian: `sudo ./build-iso.sh` |
| `live/panel.py` | Web panel (Python, standard library only) |
| `VERSION`, `CHANGELOG.md` | Version number and changes |

## Development

A GitHub Action (`.github/workflows/pruefen.yml`) checks on every push:
- the syntax of `build-iso.sh` and of every script it generates (`info`, `report`, `belastung`, `loeschen`, …), plus ShellCheck,
- the PowerShell files with the parser and PSScriptAnalyzer,
- that no `einstellungen.local.ps1` is committed and the template only contains the placeholder password.

For a new release, bump `VERSION` and add an entry to `CHANGELOG.md`.

## Security

- If `$PasswortAnzeigen` is enabled, the root password is stored **in plain text inside the ISO**. Anyone with the ISO or the stick can read it.
- SSH only allows `root`. The default live user `user` is blocked for SSH.
- SSH host keys are regenerated on every boot.
- Diagnostic reports contain serial numbers, MAC addresses and the iLO configuration. Only share them with trusted recipients.
- `loeschen` destroys data irreversibly. Check the serial numbers in the selection.
- The web panel gives full control over the server. Only run the toolbox on trusted networks and use a strong root password.
- `ilo` can set iLO passwords without knowing the old one. This is intended, but requires root access to the server.

## License

The scripts in this repository are licensed under the [MIT License](LICENSE).

The built ISO contains software under its own licenses: Debian packages (including `non-free-firmware`), HPE tools from the HPE repository and anything you add via `extra-debs/`. Their respective license terms apply. Keep this in mind when you pass on a built ISO.
