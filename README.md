# Portable HPE Toolbox

**IT-Tools Live-ISO Builder**

Baut per Doppelklick unter Windows eine **Debian-13-Live-ISO** als Werkzeugkasten für Server und RAID-Controller. Gebaut wird über WSL 2. Das gebootete System:

- startet ohne grafische Oberfläche direkt in ein **Root-Terminal** (Autologin),
- holt sich auf allen Netzwerkkarten automatisch eine Adresse per **DHCP** und hat einen **festen Hostnamen**,
- bietet **SSH mit Root-Login** (Passwort und/oder SSH-Key),
- zeigt beim Start eine **Übersicht**: Zugangsdaten, IP, Gateway, DNS, Netzwerkkarten, Hardware, RAID-Controller, iLO/BMC-IP und Laufwerke,
- enthält rund 100 **IT-Tools**, darunter die HPE-Tools `ssacli`, `ssaducli` und `hponcfg`.

```
╔════════════════════════════════════════════════════════════════════════════╗
║                           IT-TOOLS  LIVE-SYSTEM                            ║
╟─ ZUGANG ───────────────────────────────────────────────────────────────────╢
║  Benutzer        root                                                      ║
║  Passwort        ********                                                  ║
║  SSH             ssh root@192.168.10.57                                    ║
╟─ NETZWERK ─────────────────────────────────────────────────────────────────╢
║  IP-Adresse      192.168.10.57/24  über eno1                               ║
║  Gateway         192.168.10.1                                              ║
║  DNS-Server      192.168.10.1                                              ║
╟─ HARDWARE ─────────────────────────────────────────────────────────────────╢
║  System          HPE ProLiant DL380 Gen10                                  ║
║  RAID/SAS        HPE Smart Array Gen10 Controllers                         ║
║  iLO / BMC       10.0.0.20  (IPMI-Kanal 2)                                 ║
╚════════════════════════════════════════════════════════════════════════════╝
```

## Schnellstart

1. **`ISO-bauen.ps1`** mit Rechtsklick → **Bearbeiten** öffnen und oben im Abschnitt `EINSTELLUNGEN` mindestens **Hostname** und **Root-Passwort** eintragen.
2. Optional eigene `.deb`-Pakete in **`extra-debs/`** legen (siehe unten).
3. **`ISO-bauen.cmd`** doppelklicken.

Die fertige ISO landet in **`ausgabe/`**, z. B. `it-tools-meinserver-2026-12-05.iso` mit etwa 1,1 GB. Auf einen USB-Stick schreibst du sie z. B. mit [Rufus](https://rufus.ie) im DD-Modus, oder du startest sie direkt in einer VM.

**Beim allerersten Mal** wird WSL bzw. Debian automatisch eingerichtet. Fehlt WSL ganz, erscheint eine Administrator-Abfrage, danach ist ein Neustart nötig. Anschließend `ISO-bauen.cmd` einfach erneut starten.

Der erste Bau dauert etwa 25 Minuten. Danach geht es schneller, weil der Paket-Cache in WSL erhalten bleibt.

## Einstellungen (`ISO-bauen.ps1`)

| Einstellung | Bedeutung |
|---|---|
| `$Hostname` | Fester Hostname des Live-Systems |
| `$RootPasswort` | Root-Passwort für Konsole und SSH |
| `$PasswortAnzeigen` | Passwort in der Start-Übersicht anzeigen |
| `$SshPasswortLogin` | `$false` = SSH nur mit Key |
| `$SshPublicKey` | Pfad zu einer `.pub`-Datei, die als `authorized_keys` für root eingebaut wird |
| `$DnsServer` | Fester DNS-Server; leer = DNS vom DHCP |
| `$HpeTools` | HPE `ssacli` / `ssaducli` / `hponcfg` aus dem offiziellen HPE-Repository |
| `$ZusatzPakete` | Weitere Debian-Pakete, durch Leerzeichen getrennt |
| `$Tastatur`, `$Sprache`, `$Zeitzone` | Standardmäßig Deutsch, Europe/Berlin |
| `$WslDistribution` | WSL-Distribution, in der gebaut wird (Standard `Debian`) |

## Eigene Hersteller-Tools (`extra-debs/`)

Tools, die nicht frei verteilt werden dürfen, lädst du beim Hersteller herunter. Lege die `.deb`-Dateien (amd64) in `extra-debs/`, sie werden automatisch eingebaut. Beispiele:

- Broadcom **StorCLI** (LSI/MegaRAID, HPE MR-Controller)
- Dell **PERC CLI**
- HPE **iLOrest**

`.deb`-Dateien werden per `.gitignore` nicht ins Repository übernommen.

## Enthaltene Tools (Auswahl)

| Bereich | Tools |
|---|---|
| RAID / Storage | `ssacli`, `ssaducli`, `mdadm`, `lvm2`, `smartctl`, `nvme`, `hdparm`, `sg3-utils`, `lsscsi`, `ledmon`, `multipath-tools`, `open-iscsi` |
| Retten / Klonen / Löschen | `testdisk`, `ddrescue`, `partclone`, `nwipe`, `parted`, `gdisk`, NTFS, XFS, Btrfs, exFAT |
| Hardware | `inxi`, `lshw`, `hwinfo`, `dmidecode`, `sensors`, `ipmitool`, `hponcfg`, `stress-ng`, `memtester`, `fio`, Memtest86+ im Bootmenü |
| Netzwerk | `ethtool`, `tcpdump`, `nmap`, `mtr`, `iperf3`, `arp-scan`, `lldpd`, `dig`, `socat` |
| Firmware | Broadcom-, QLogic-, Intel- und Realtek-NICs (`firmware-*`) |

Im Live-System zeigt `info` die Übersicht erneut, `hilfe` zeigt die wichtigsten Befehle.

## Dateien

| Datei | Zweck |
|---|---|
| `ISO-bauen.cmd` | Starter (Doppelklick) |
| `ISO-bauen.ps1` | Einstellungen und Windows-Teil: WSL/Debian einrichten, Bau starten, ISO kopieren |
| `build-iso.sh` | Linux-Teil mit `live-build`; läuft auch eigenständig auf Debian: `sudo ./build-iso.sh` |

## Sicherheit

- Ist `$PasswortAnzeigen` aktiv, steht das Root-Passwort **im Klartext in der ISO**. Wer die ISO oder den Stick hat, kann es lesen.
- SSH erlaubt ausschließlich `root`. Der Live-Standardbenutzer `user` ist für SSH gesperrt.
- SSH-Host-Keys werden bei jedem Start neu erzeugt.
- Trage dein echtes Passwort nicht in eine Version von `ISO-bauen.ps1` ein, die du ins Repository committest.

## Lizenz

Die Skripte in diesem Repository stehen unter der [MIT-Lizenz](LICENSE).

Die gebaute ISO enthält Software mit eigenen Lizenzen: Debian-Pakete (darunter `non-free-firmware`), HPE-Tools aus dem HPE-Repository und alles, was du über `extra-debs/` hinzufügst. Für diese Bestandteile gelten jeweils deren Lizenzbedingungen. Wer eine gebaute ISO weitergibt, sollte das berücksichtigen.
