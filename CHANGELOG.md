# Changelog

Alle nennenswerten Änderungen an der Portable HPE Toolbox. Die Version steht in der Datei `VERSION` und wird in der Start-Übersicht des Live-Systems angezeigt.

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
