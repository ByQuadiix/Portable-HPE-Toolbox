# Portable HPE Toolbox

[![Skripte prüfen](https://github.com/ByQuadiix/Portable-HPE-Toolbox/actions/workflows/pruefen.yml/badge.svg)](https://github.com/ByQuadiix/Portable-HPE-Toolbox/actions/workflows/pruefen.yml)
![Version](https://img.shields.io/badge/version-1.2.0-blue)
![Lizenz](https://img.shields.io/badge/lizenz-MIT-green)

**Deutsch** · [English](README.en.md)

**IT-Tools Live-ISO Builder**

Baut per Doppelklick unter Windows eine **Debian-13-Live-ISO** als Werkzeugkasten für Server und RAID-Controller. Gebaut wird über WSL 2. Das gebootete System:

- startet ohne grafische Oberfläche direkt in ein **Root-Terminal** (Autologin),
- holt sich auf allen Netzwerkkarten automatisch eine Adresse per **DHCP** und hat einen **festen Hostnamen**. Antwortet kein DHCP-Server, kann es auf eine **feste Fallback-IP** ausweichen,
- bietet **SSH mit Root-Login** (Passwort und/oder SSH-Key),
- zeigt beim Start eine **Übersicht**: Zugangsdaten, IP, Gateway, DNS, Netzwerkkarten, Hardware, RAID-Controller, iLO/BMC-IP und Laufwerke,
- bringt eigene Befehle für den Alltag mit:
  - **`report`** sammelt alle Diagnosedaten in einer ZIP-Datei,
  - **`belastung`** führt einen Belastungstest mit Ergebnis BESTANDEN/FEHLER durch,
  - **`loeschen`** löscht Laufwerke und erzeugt ein **PDF-Löschprotokoll**,
- enthält rund 100 **IT-Tools**, darunter die HPE-Tools `ssacli`, `ssaducli`, `hponcfg` sowie `storcli64`/`storcli2` für **HPE-MR-Controller** (Gen10 Plus/Gen11).

```
╔════════════════════════════════════════════════════════════════════════════╗
║                        PORTABLE HPE TOOLBOX  v1.2.0                        ║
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
╟─ HILFE ────────────────────────────────────────────────────────────────────╢
║  Befehle         info  ·  hilfe  ·  report  ·  belastung  ·  loeschen      ║
╚════════════════════════════════════════════════════════════════════════════╝
```

## Schnellstart

1. **`ISO-bauen.cmd`** doppelklicken. Beim ersten Mal wird **`einstellungen.local.ps1`** angelegt und im Editor geöffnet.
2. Dort mindestens **Hostname** und **Root-Passwort** eintragen und speichern.
3. Optional eigene `.deb`-Pakete in **`extra-debs/`** legen (siehe unten).
4. **`ISO-bauen.cmd`** erneut doppelklicken.

Die fertige ISO landet in **`ausgabe/`**, z. B. `it-tools-meinserver-2026-12-05.iso` mit etwa 1,1 GB. Auf einen USB-Stick schreibst du sie z. B. mit [Rufus](https://rufus.ie) im DD-Modus, oder du nutzt [Ventoy](#ventoy) bzw. startest sie direkt in einer VM.

**Beim allerersten Mal** wird WSL bzw. Debian automatisch eingerichtet. Fehlt WSL ganz, erscheint eine Administrator-Abfrage, danach ist ein Neustart nötig. Anschließend `ISO-bauen.cmd` einfach erneut starten.

Der erste Bau dauert etwa 25 Minuten. Danach geht es schneller, weil der Paket-Cache in WSL erhalten bleibt.

## Einstellungen (`einstellungen.local.ps1`)

Deine Einstellungen stehen in `einstellungen.local.ps1`. Die Datei wird aus der Vorlage `einstellungen.beispiel.ps1` erzeugt und ist per `.gitignore` vom Repository ausgeschlossen. **Dein Passwort landet so nie auf GitHub.**

| Einstellung | Bedeutung |
|---|---|
| `$Hostname` | Fester Hostname des Live-Systems |
| `$RootPasswort` | Root-Passwort für Konsole und SSH |
| `$PasswortAnzeigen` | Passwort in der Start-Übersicht anzeigen |
| `$SshPasswortLogin` | `$false` = SSH nur mit Key |
| `$SshPublicKey` | Pfad zu einer `.pub`-Datei, die als `authorized_keys` für root eingebaut wird |
| `$DnsServer` | Fester DNS-Server; leer = DNS vom DHCP |
| `$FallbackIP` | Feste IP mit Netzmaske (z. B. `192.168.1.250/24`), falls kein DHCP antwortet; leer = aus |
| `$FallbackGateway`, `$FallbackDns` | Gateway und DNS für die Fallback-IP |
| `$FallbackWartezeit` | Sekunden, die vorher auf DHCP gewartet wird (Standard 30) |
| `$HpeTools` | HPE `ssacli`, `ssaducli`, `hponcfg`, `storcli`, `storcli2` aus dem offiziellen HPE-Repository |
| `$ZusatzPakete` | Weitere Debian-Pakete, durch Leerzeichen getrennt |
| `$Tastatur`, `$Sprache`, `$Zeitzone` | Standardmäßig Deutsch, Europe/Berlin |
| `$WslDistribution` | WSL-Distribution, in der gebaut wird (Standard `Debian`) |

## Toolbox-Befehle im Live-System

Bei allen Befehlen bestimmt das letzte Argument, wohin das Ergebnis geschrieben wird:

| Ziel | Bedeutung |
|---|---|
| *(leer)* | `/root/reports/`. Die Ausgabe zeigt den passenden `scp`-Befehl zum Abholen. |
| `usb` | Erster eingesteckter USB-Stick (FAT, exFAT, NTFS oder ext4). Er wird danach automatisch ausgehängt. Der Stick, von dem die Toolbox läuft, wird nie verwendet. |
| `/pfad` | Ein beliebiger Ordner |

### `report` – Diagnosebericht

Sammelt alles, was man für die Fehlersuche oder den HPE-Support braucht, in einer ZIP-Datei. Der Dateiname enthält Hostname, Seriennummer und Zeitpunkt.

- **HPE Smart Array:** `ssacli ctrl all show config detail` und `status`, ADU-Report (`ssaducli`), iLO-Konfiguration (`hponcfg`)
- **HPE MR-Controller:** `storcli64` / `storcli2`: Controller, Laufwerke, Ereignisprotokoll
- **Laufwerke:** SMART (`smartctl -x`, auch hinter RAID-Controllern), NVMe-SMART, `lsblk`, mdadm, LVM
- **iLO/IPMI:** `mc info`, LAN-Konfiguration, Ereignisprotokoll (SEL), Sensoren (SDR), FRU
- **System:** `dmidecode`, `lspci`, `lshw`, `inxi`, Sensoren, RAS-Speicherfehler, `dmesg`, Journal
- **Netzwerk:** Adressen, Routen, DNS, LLDP-Nachbarn, `ethtool` pro Netzwerkkarte

### `belastung` – Belastungstest

```
belastung            # 30 Minuten, Protokoll nach /root/reports
belastung 120 usb    # 2 Stunden, Protokoll auf USB-Stick
```

- **CPU und RAM** werden mit `stress-ng` belastet. Der Arbeitsspeicher wird dabei auf Fehler geprüft (`--verify`).
- **Laufwerke** werden mit `fio` **nur gelesen**. Es werden keine Daten verändert.
- **Überwacht** werden CPU- und Server-Temperaturen (alle 15 s, auch als CSV), Speicherfehler (EDAC), neue Einträge im iLO-Ereignisprotokoll und Hardware-Meldungen im Kernel-Log.
- Am Ende steht **BESTANDEN** oder **FEHLER** mit Begründung. Korrigierbare Speicherfehler, neue iLO-Ereignisse und Temperaturen ab 95 °C erscheinen als Warnung.

### `loeschen` – Laufwerke löschen mit PDF-Protokoll

```
loeschen                       # Standardmethode, Protokolle nach /root/reports
loeschen usb                   # Protokolle direkt auf USB-Stick
loeschen --methode dodshort    # andere Methode
loeschen --help
```

- Zeigt alle Laufwerke mit Größe, Typ, Modell und Seriennummer. Du wählst per Nummer oder `alle` und bestätigst mit der Eingabe **`LOESCHEN`**.
- Gelöscht wird mit `nwipe`. Die **Standardmethode `prng`** schreibt einmal Zufallsdaten, prüft sie und überschreibt zum Schluss mit Nullen (entspricht NIST 800-88 „Clear“). Alternativen: `zero`, `dodshort` (3 Durchgänge), `dod` (7), `gutmann` (35), `ops2`, `is5enh`.
- `nwipe` erzeugt pro Laufwerk ein **PDF-Löschprotokoll** mit Seriennummer, Methode, Ergebnis und Zeitpunkt.
- Das Live-Medium und der Ziel-Stick werden nie angeboten. Eingebundene Laufwerke werden abgelehnt.
- **Hinweise:** Hinter einem RAID-Controller werden logische Laufwerke gelöscht. Für ein Protokoll pro physischer Platte den Controller vorher in den HBA-Modus schalten bzw. die Arrays auflösen. Bei SSDs/NVMe ist Überschreiben wegen Wear-Leveling kein garantiert vollständiges Löschen, zusätzlich empfiehlt sich `nvme format -s1` bzw. ATA Secure Erase. Per SSH am besten in `tmux` starten, damit ein Verbindungsabbruch das Löschen nicht abbricht.

## Ventoy

Statt die ISO mit Rufus auf einen eigenen Stick zu schreiben, kannst du sie auf einen [Ventoy](https://www.ventoy.net)-Stick kopieren, zusammen mit anderen ISOs (z. B. HPE SPP oder Windows-Installer).

- Die ISO ist ein Standard-Debian-Live-Image (`live-build`, Bootloader GRUB/ISOLINUX), das Ventoy im **normalen Modus** unterstützt.
- Startet sie nicht, im Ventoy-Menü mit **Strg+R** in den **GRUB2-Modus** wechseln und die ISO erneut wählen.
- Der Ventoy-Stick gilt als Live-Medium. Er wird von `loeschen` nie angeboten und nicht als Ziel für `report usb`, `belastung … usb` oder `loeschen usb` verwendet. Nimm dafür einen zweiten Stick oder `scp`.

> Der Ventoy-Betrieb ist bisher nicht auf echter Hardware getestet. Rückmeldungen gern als Issue.

## Eigene Hersteller-Tools (`extra-debs/`)

Tools, die nicht frei verteilt werden dürfen, lädst du beim Hersteller herunter. Lege die `.deb`-Dateien (amd64) in `extra-debs/`, sie werden automatisch eingebaut. Beispiele:

- Dell **PERC CLI**
- HPE **iLOrest**

`.deb`-Dateien werden per `.gitignore` nicht ins Repository übernommen.

## Enthaltene Tools (Auswahl)

| Bereich | Tools |
|---|---|
| RAID / Storage | `ssacli`, `ssaducli`, `storcli64`, `storcli2`, `mdadm`, `lvm2`, `smartctl`, `nvme`, `hdparm`, `sg3-utils`, `lsscsi`, `ledmon`, `multipath-tools`, `open-iscsi` |
| Retten / Klonen / Löschen | `testdisk`, `ddrescue`, `partclone`, `nwipe`, `parted`, `gdisk`, NTFS, XFS, Btrfs, exFAT |
| Hardware | `inxi`, `lshw`, `hwinfo`, `dmidecode`, `sensors`, `ipmitool`, `hponcfg`, `stress-ng`, `memtester`, `fio`, Memtest86+ im Bootmenü |
| Netzwerk | `ethtool`, `tcpdump`, `nmap`, `mtr`, `iperf3`, `arp-scan`, `lldpd`, `dig`, `socat` |
| Firmware | Broadcom-, QLogic-, Intel- und Realtek-NICs (`firmware-*`) |

Im Live-System zeigt `info` die Übersicht erneut, `hilfe` zeigt die wichtigsten Befehle.

## Dateien

| Datei | Zweck |
|---|---|
| `ISO-bauen.cmd` | Starter (Doppelklick) |
| `einstellungen.beispiel.ps1` | Vorlage für die Einstellungen |
| `einstellungen.local.ps1` | Deine Einstellungen (wird automatisch angelegt, nicht im Repository) |
| `ISO-bauen.ps1` | Windows-Teil: WSL/Debian einrichten, Bau starten, ISO kopieren |
| `build-iso.sh` | Linux-Teil mit `live-build`; läuft auch eigenständig auf Debian: `sudo ./build-iso.sh` |
| `VERSION`, `CHANGELOG.md` | Versionsnummer und Änderungen |

## Entwicklung

Bei jedem Push prüft eine GitHub Action (`.github/workflows/pruefen.yml`):
- die Syntax von `build-iso.sh` und aller daraus erzeugten Skripte (`info`, `report`, `belastung`, `loeschen` usw.) und lässt ShellCheck darüber laufen,
- die PowerShell-Dateien mit Parser und PSScriptAnalyzer,
- dass keine `einstellungen.local.ps1` eingecheckt ist und die Vorlage nur das Platzhalter-Passwort enthält.

Für eine neue Version: `VERSION` erhöhen und einen Eintrag in `CHANGELOG.md` ergänzen.

## Sicherheit

- Ist `$PasswortAnzeigen` aktiv, steht das Root-Passwort **im Klartext in der ISO**. Wer die ISO oder den Stick hat, kann es lesen.
- SSH erlaubt ausschließlich `root`. Der Live-Standardbenutzer `user` ist für SSH gesperrt.
- SSH-Host-Keys werden bei jedem Start neu erzeugt.
- Diagnoseberichte enthalten Seriennummern, MAC-Adressen und die iLO-Konfiguration. Gib sie nur an vertrauenswürdige Empfänger weiter.
- `loeschen` vernichtet Daten unwiderruflich. Prüfe die Seriennummern in der Auswahl.

## Lizenz

Die Skripte in diesem Repository stehen unter der [MIT-Lizenz](LICENSE).

Die gebaute ISO enthält Software mit eigenen Lizenzen: Debian-Pakete (darunter `non-free-firmware`), HPE-Tools aus dem HPE-Repository und alles, was du über `extra-debs/` hinzufügst. Für diese Bestandteile gelten jeweils deren Lizenzbedingungen. Wer eine gebaute ISO weitergibt, sollte das berücksichtigen.
