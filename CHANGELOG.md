# Changelog

Alle nennenswerten Änderungen an der Portable HPE Toolbox. Die Version steht in der Datei `VERSION` und wird in der Start-Übersicht des Live-Systems angezeigt.

## [1.4.0] – 2026-12-09

Getestet auf einem HPE ProLiant DL360 Gen10 (Smart Array E208i-a, iLO 5), gestartet über Ventoy.

### Behoben
- **Sicherheitsfehler unter Ventoy:** Der Boot-Stick wurde nicht als Live-Medium erkannt (Ventoy versteckt `/dev/mapper/ventoy` vor `lsblk`) und wäre von `loeschen` angeboten worden. Die Erkennung läuft jetzt über `dmsetup`. Zusätzlich gibt es ein unabhängiges Sicherheitsnetz: Laufwerke mit einer Partition `IT-TOOLS-*`, `Ventoy` oder `VTOYEFI` (Label per `blkid`, Zuordnung über sysfs) werden nie angeboten.
- **SMART hinter Smart-Array-Controllern** wird jetzt wirklich gelesen: physische Platten über `-d cciss,N` am Controller-Gerät (smartpqi/hpsa), in `report` und im Web-Panel.
- `smartctl`-Hinweisbits (z.B. Rückgabewert 4) erscheinen in `report` nicht mehr als Fehler.
- Logische Laufwerke zeigen im Web-Panel „–“ statt „0 °C“.

### Neu
- Übersicht und Web-Panel zeigen den **HPE-Controller-Namen** (z.B. „Smart Array E208i-a SR Gen10“) und den **RAID-Zustand** („3 logische Laufwerke, 8 Platten – alle OK“ bzw. die fehlerhaften Einträge).
- Der Toolbox-Stick ist in der Übersicht als „(Toolbox-Stick)“ markiert.
- `belastung` zeichnet die **Lüfterleistung** auf, erkennt **CPU-Drosselung** und warnt bei **Lüfter-Störungen im iLO-Protokoll** der letzten 24 Stunden.

## [1.3.1] – 2026-12-09

### Behoben
- **`$` im Root-Passwort ging verloren:** In `"doppelten"` Anführungszeichen ersetzt PowerShell `$name` durch eine (leere) Variable. Die Vorlage nutzt jetzt `'einfache'` Anführungszeichen. Der Builder bricht ab, wenn das Passwort in doppelten Anführungszeichen `$` oder `` ` `` enthält, statt still ein falsches Passwort einzubauen.

## [1.3.0] – 2026-12-08

### Neu
- **Web-Panel** (`live/panel.py`): HTTPS-Oberfläche mit Anmeldung über das Root-Passwort. Reiter Übersicht, Netzwerk, Laufwerke/SMART, RAID, iLO, Aufgaben, Löschen, Berichte und System. Gefährliche Aktionen verlangen das Passwort erneut. Startet automatisch (abschaltbar mit `$WebPanel`, Port über `$WebPanelPort`).
- **Befehl `ilo`:** iLO lokal ohne iLO-Passwort verwalten: Status, Passwort setzen, Admin-Benutzer anlegen, feste IP bzw. DHCP, iLO-Neustart, Ereignisprotokoll.
- **Befehl `teilen`:** Berichte im Browser abholen (über das Web-Panel oder einen einfachen Webserver).
- **Zeitsynchronisation** mit `systemd-timesyncd`, optional eigener Zeitserver (`$NtpServer`). Die Übersicht zeigt Uhrzeit und Sync-Status.
- `loeschen --geraete … --ja` für den Aufruf ohne Rückfrage (vom Web-Panel genutzt).

### Geändert
- Der Windows-Builder kopiert zusätzlich den Ordner `live/` nach WSL.
- Die GitHub Action prüft das Web-Panel (Syntax, Pyflakes, Starttest: Anmeldeseite erreichbar, API ohne Anmeldung gesperrt).

## [1.2.0] – 2026-12-05

### Neu
- **HPE-MR-Controller (Gen10 Plus/Gen11):** `storcli` und `storcli2` werden aus dem HPE-Repository eingebaut und liegen als `storcli64`/`storcli2` im Suchpfad. `report` sammelt deren Controller-, Laufwerks- und Ereignisdaten.
- **Befehl `loeschen`:** Laufwerke mit `nwipe` löschen, mit Auswahl per Nummer, Bestätigung durch Eingabe von „LOESCHEN“ und **PDF-Löschprotokoll** pro Laufwerk. Die Standardmethode `prng` entspricht NIST 800-88 „Clear“. Live-Medium und Ziel-Stick werden nie angeboten.
- **Befehl `belastung`:** Belastungstest für CPU und RAM (stress-ng mit Prüfung) und lesender Laufwerkstest (fio). Überwacht werden Temperaturen, EDAC-Speicherfehler, iLO-Ereignisprotokoll und Kernel-Meldungen. Ergebnis: BESTANDEN oder FEHLER.
- **Englisches README** (`README.en.md`).
- **Ventoy-Abschnitt** in der Dokumentation. Das Live-Medium wird jetzt auch unter Ventoy und `findiso` erkannt.
- **Workaround für HPE `storcli`-Paket:** Dessen Installationsskript bricht ab. StorCLI wird deshalb direkt entpackt, und halb installierte HPE-Pakete werden entfernt, damit der Bau nie daran scheitert.

### Geändert
- `report`, `loeschen` und `belastung` nutzen gemeinsame Funktionen (`/usr/local/lib/toolbox/ziel.sh`) für Ziel, USB-Stick und Laufwerkserkennung.
- Die GitHub Action prüft auch die gemeinsame Bibliothek.

## [1.1.0] – 2026-12-05

### Neu
- **Befehl `report`:** sammelt RAID-Konfiguration (`ssacli`), ADU-Diagnose (`ssaducli`), iLO-Konfiguration, SMART- und NVMe-Werte, IPMI-Ereignisprotokoll, Hardware- und Netzwerkdaten in einer ZIP-Datei. Mit `report usb` landet sie direkt auf einem eingesteckten USB-Stick.
- **Feste IP als Fallback:** Antwortet kein DHCP-Server innerhalb der Wartezeit, wird die eingestellte IP mit Gateway und DNS gesetzt. Die Übersicht zeigt das an.
- **Versionsnummer** in der Start-Übersicht, auf dem Builder-Banner und in diesem Changelog.
- **GitHub Action** prüft bei jedem Push die Syntax von `build-iso.sh`, der darin erzeugten Skripte und der PowerShell-Dateien.

### Geändert
- Die Einstellungen stehen jetzt in `einstellungen.local.ps1`. Diese Datei wird beim ersten Start aus `einstellungen.beispiel.ps1` erzeugt und ist per `.gitignore` vom Repository ausgeschlossen, damit das Passwort nicht versehentlich auf GitHub landet.
- Die Übersicht heißt jetzt „Portable HPE Toolbox“.

## [1.0.0] – 2026-12-05

- Erste Version: Windows-Builder über WSL, Debian-13-Live-ISO mit Root-Autologin, DHCP, festem Hostnamen, SSH, Start-Übersicht, HPE-Tools und rund 100 IT-Tools.
