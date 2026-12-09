#!/usr/bin/env python3
"""Portable HPE Toolbox – Web-Panel.

HTTPS-Oberfläche zum Anzeigen und Verwalten des Servers, auf dem die Toolbox läuft:
System, Netzwerk, Laufwerke/SMART, RAID (Smart Array, MR, mdadm), iLO, Aufgaben
(report, belastung, loeschen) und Berichte. Anmeldung mit dem Root-Passwort;
gefährliche Aktionen verlangen das Passwort ein zweites Mal.

Nur Python-Standardbibliothek. Konfiguration: /etc/live-info/panel.conf
"""
import hmac
import json
import os
import re
import secrets
import shutil
import signal
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

KONF_DATEI = "/etc/live-info/panel.conf"
BERICHTE = Path("/root/reports")
STATUS = Path("/run/toolbox-panel")
SITZUNG_DAUER = 8 * 3600
MAX_FEHLVERSUCHE = 5
SPERRZEIT = 60
ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")

SITZUNGEN = {}          # token -> ablaufzeit
FEHLVERSUCHE = {}       # ip -> (anzahl, gesperrt_bis)
AUFGABEN = {}           # id -> dict
SPERRE = threading.Lock()
CACHE = {}              # name -> (zeit, daten)


# ------------------------------------------------------------------ Hilfen
def konf():
    werte = {"WEBPANEL": "yes", "WEBPANEL_PORT": "443"}
    try:
        for zeile in Path(KONF_DATEI).read_text().splitlines():
            if "=" in zeile:
                k, v = zeile.split("=", 1)
                werte[k.strip()] = v.strip().strip("'\"")
    except OSError:
        pass
    return werte


def lies(pfad, standard=""):
    try:
        return Path(pfad).read_text(errors="replace").strip()
    except OSError:
        return standard


def befehl(args, timeout=60, env=None, eingabe=None):
    """Führt einen Befehl aus und liefert (rückgabewert, ausgabe ohne Farbcodes)."""
    try:
        p = subprocess.run(args, capture_output=True, text=True, timeout=timeout,
                           env=env, input=eingabe, errors="replace")
        return p.returncode, ANSI.sub("", p.stdout + p.stderr)
    except FileNotFoundError:
        return 127, f"{args[0]}: nicht installiert"
    except subprocess.TimeoutExpired:
        return 124, "Zeitüberschreitung"


def vorhanden(prog):
    return shutil.which(prog) is not None


def json_befehl(args, timeout=60):
    rc, out = befehl(args, timeout)
    try:
        return json.loads(out)
    except ValueError:
        return None


def zwischengespeichert(name, sekunden, funktion):
    jetzt = time.time()
    with SPERRE:
        eintrag = CACHE.get(name)
        if eintrag and jetzt - eintrag[0] < sekunden:
            return eintrag[1]
    daten = funktion()
    with SPERRE:
        CACHE[name] = (jetzt, daten)
    return daten


# ------------------------------------------------------------------ Anmeldung
def root_hash():
    try:
        for zeile in Path("/etc/shadow").read_text().splitlines():
            if zeile.startswith("root:"):
                return zeile.split(":")[1]
    except OSError:
        pass
    return ""


def passwort_ok(passwort):
    h = root_hash()
    if not h or h[0] in "!*" or not passwort or "\n" in passwort:
        return False
    # crypt() der C-Bibliothek über Perl – kann SHA-512, yescrypt usw.
    # Nur stdout auswerten (Perl-Warnungen landen auf stderr) und Locale fest setzen.
    try:
        p = subprocess.run(["perl", "-e", 'chomp(my $p = <STDIN>); my $c = crypt($p, $ARGV[0]); print defined $c ? $c : ""', h],
                           input=passwort + "\n", capture_output=True, text=True, timeout=10,
                           env=dict(os.environ, LC_ALL="C", LANG="C"))
    except (OSError, subprocess.TimeoutExpired):
        return False
    return p.returncode == 0 and hmac.compare_digest(p.stdout.strip().encode(), h.encode())


def gesperrt(ip):
    with SPERRE:
        anzahl, bis = FEHLVERSUCHE.get(ip, (0, 0))
        return bis > time.time()


def fehlversuch(ip):
    with SPERRE:
        anzahl, _ = FEHLVERSUCHE.get(ip, (0, 0))
        anzahl += 1
        FEHLVERSUCHE[ip] = (0, time.time() + SPERRZEIT) if anzahl >= MAX_FEHLVERSUCHE else (anzahl, 0)
    time.sleep(1)


def neue_sitzung():
    token = secrets.token_urlsafe(32)
    with SPERRE:
        SITZUNGEN[token] = time.time() + SITZUNG_DAUER
    return token


def sitzung_gueltig(token):
    with SPERRE:
        ablauf = SITZUNGEN.get(token or "")
        if ablauf and ablauf > time.time():
            return True
        SITZUNGEN.pop(token or "", None)
        return False


# ------------------------------------------------------------------ Daten
def dmi(name):
    return lies(f"/sys/class/dmi/id/{name}")


def standard_route():
    routen = json_befehl(["ip", "-j", "-4", "route", "show", "default"]) or []
    if routen:
        return routen[0].get("gateway", ""), routen[0].get("dev", "")
    return "", ""


def ipv4_von(dev):
    daten = json_befehl(["ip", "-j", "-4", "addr", "show", "dev", dev]) or []
    for d in daten:
        for a in d.get("addr_info", []):
            return f"{a.get('local')}/{a.get('prefixlen')}"
    return ""


def dns_server():
    for datei in ("/run/systemd/resolve/resolv.conf", "/etc/resolv.conf"):
        text = lies(datei)
        if text:
            return [z.split()[1] for z in text.splitlines() if z.startswith("nameserver") and len(z.split()) > 1]
    return []


def temperaturen():
    daten = json_befehl(["sensors", "-j"], timeout=10) or {}
    werte = []

    def suche(knoten):
        if isinstance(knoten, dict):
            for k, v in knoten.items():
                if isinstance(v, (int, float)) and k.startswith("temp") and k.endswith("_input"):
                    werte.append(float(v))
                else:
                    suche(v)
    suche(daten)
    return max(werte) if werte else None


def uebersicht():
    gw, dev = standard_route()
    mem = {}
    for zeile in lies("/proc/meminfo").splitlines():
        teile = zeile.split()
        if len(teile) >= 2:
            mem[teile[0].rstrip(":")] = int(teile[1])
    cpuinfo = lies("/proc/cpuinfo")
    modell = next((z.split(":", 1)[1].strip() for z in cpuinfo.splitlines() if z.startswith("model name")), "?")
    modell = re.sub(r"\((R|TM|tm)\)| CPU| @.*", "", modell).strip()
    sockel = len({z for z in cpuinfo.splitlines() if z.startswith("physical id")}) or 1
    uptime = float(lies("/proc/uptime", "0").split()[0])
    rc, ntp = befehl(["timedatectl", "show", "-p", "NTPSynchronized", "--value"], 5)
    controller = []
    raid_zustand = None
    if vorhanden("ssacli"):
        rc, ssa = befehl(["ssacli", "ctrl", "all", "show", "config"], 30)
        controller = [re.sub(r"\s+\(sn:.*|^\s+", "", z) for z in ssa.splitlines() if "in Slot" in z]
        if controller:
            ld = [z for z in ssa.splitlines() if "logicaldrive" in z]
            pd = [z for z in ssa.splitlines() if "physicaldrive" in z]
            schlecht = [z.strip() for z in ld + pd if not z.rstrip().endswith(", OK)")]
            raid_zustand = {"logisch": len(ld), "platten": len(pd), "fehler": schlecht}
    if not controller:
        rc, lspci = befehl(["lspci"], 10)
        controller = [re.sub(r"^\S+ [^:]+: | \(rev \w+\)", "", z).replace("Hewlett-Packard Company", "HPE")
                      for z in lspci.splitlines() if re.search(r"raid bus|serial attached scsi|smart array|megaraid", z, re.I)]
    return {
        "hostname": socket.gethostname(),
        "version": lies("/etc/live-info/version", "?"),
        "gebaut": lies("/etc/live-info/build-date"),
        "os": next((z.split("=", 1)[1].strip('"') for z in lies("/etc/os-release").splitlines() if z.startswith("PRETTY_NAME=")), "Linux"),
        "kernel": os.uname().release,
        "uptime_s": int(uptime),
        "zeit": time.strftime("%d.%m.%Y %H:%M:%S %Z"),
        "ntp": ntp.strip() == "yes",
        "hersteller": dmi("sys_vendor"),
        "modell": dmi("product_name"),
        "seriennummer": dmi("product_serial"),
        "bios": f"{dmi('bios_vendor')} {dmi('bios_version')} ({dmi('bios_date')})".strip(),
        "cpu": f"{sockel}x {modell}",
        "threads": os.cpu_count(),
        "last": [round(x, 2) for x in os.getloadavg()],
        "ram_gesamt_kb": mem.get("MemTotal", 0),
        "ram_frei_kb": mem.get("MemAvailable", 0),
        "temperatur_max": temperaturen(),
        "ip": ipv4_von(dev) if dev else "",
        "schnittstelle": dev,
        "gateway": gw,
        "dns": dns_server(),
        "fallback": lies("/run/live-info/fallback-active"),
        "bmc": lies("/run/live-info/bmc", "wird ermittelt …"),
        "controller": controller,
        "raid_zustand": raid_zustand,
    }


def netzwerk():
    karten = []
    for pfad in sorted(Path("/sys/class/net").iterdir()):
        if not (pfad / "device").exists():
            continue
        name = pfad.name
        speed = lies(pfad / "speed")
        treiber = os.path.basename(os.path.realpath(pfad / "device" / "driver")) if (pfad / "device" / "driver").exists() else ""
        adressen = []
        for d in json_befehl(["ip", "-j", "addr", "show", "dev", name]) or []:
            for a in d.get("addr_info", []):
                adressen.append(f"{a.get('local')}/{a.get('prefixlen')}")
        karten.append({
            "name": name, "mac": lies(pfad / "address"), "status": lies(pfad / "operstate"),
            "kabel": lies(pfad / "carrier") == "1",
            "speed": int(speed) if speed.lstrip("-").isdigit() and int(speed) > 0 else None,
            "treiber": treiber, "adressen": adressen,
        })
    gw, dev = standard_route()
    rc, lldp = befehl(["lldpcli", "show", "neighbors"], 10)
    rc, routen = befehl(["ip", "route"], 5)
    return {"karten": karten, "gateway": gw, "dns": dns_server(), "lldp": lldp, "routen": routen}


def smart_liste():
    """Direkt sichtbare Laufwerke plus physische Platten hinter Smart-Array-Controllern (cciss,N)."""
    scan = json_befehl(["smartctl", "--scan-open", "-j"], 30) or {}
    liste = [(g.get("name"), g.get("type")) for g in scan.get("devices", []) if g.get("name")]
    rc, lsscsi = befehl(["lsscsi", "-g"], 15)
    for zeile in lsscsi.splitlines():
        teile = zeile.split()
        if len(teile) > 2 and teile[1] == "storage" and teile[-1].startswith("/dev/sg"):
            for n in range(128):
                rc, out = befehl(["smartctl", "-i", "-d", f"cciss,{n}", teile[-1]], 20)
                if "No such device" in out:
                    break
                if re.search(r"serial number", out, re.I):
                    liste.append((teile[-1], f"cciss,{n}"))
    return liste


def smart_daten():
    ergebnis = []
    for name, typ in smart_liste():
        d = json_befehl(["smartctl", "-H", "-i", "-A", "-j", "-d", typ, name], 30) or {}
        status = d.get("smart_status", {})
        ergebnis.append({
            "geraet": name, "typ": typ,
            "modell": d.get("model_name") or d.get("scsi_model_name") or "",
            "seriennummer": d.get("serial_number", ""),
            "groesse_gb": round(d.get("user_capacity", {}).get("bytes", 0) / 1e9),
            "ok": status.get("passed") if "passed" in status else None,
            "temperatur": d.get("temperature", {}).get("current") or None,   # 0 = nicht messbar (z.B. logische Laufwerke)
            "stunden": d.get("power_on_time", {}).get("hours"),
        })
    return ergebnis


def loeschbare():
    rc, out = befehl(["bash", "-c", "source /usr/local/lib/toolbox/ziel.sh && laufwerke"], 30)
    liste = []
    for zeile in out.splitlines():
        teile = zeile.split("\t")
        if len(teile) == 6 and teile[0].startswith("/dev/"):
            liste.append(dict(zip(["geraet", "groesse", "typ", "bus", "modell", "seriennummer"], teile)))
    return liste


def laufwerke(neu=False):
    blk = json_befehl(["lsblk", "-J", "-e", "1,7,11", "-o", "NAME,SIZE,TYPE,FSTYPE,MOUNTPOINT,MODEL,SERIAL,TRAN,ROTA"]) or {}
    smart = smart_daten() if neu else zwischengespeichert("smart", 120, smart_daten)
    return {"blockgeraete": blk.get("blockdevices", []), "smart": smart, "loeschbar": loeschbare()}


def abschnitt(titel, args, timeout=120):
    rc, out = befehl(args, timeout)
    return {"titel": titel, "text": out.strip() or "(keine Ausgabe)"}


def storcli_hat_controller(prog):
    rc, out = befehl([prog, "show"], 30)
    m = re.search(r"Number of Controllers\s*=\s*(\d+)", out)
    return bool(m and int(m.group(1)) > 0)


def raid(detail=False):
    teile = []
    if vorhanden("ssacli"):
        teile.append(abschnitt("Smart Array – Status", ["ssacli", "ctrl", "all", "show", "status"]))
        teile.append(abschnitt("Smart Array – Konfiguration" + (" (Detail)" if detail else ""),
                               ["ssacli", "ctrl", "all", "show", "config"] + (["detail"] if detail else [])))
    for prog in ("storcli64", "storcli2"):
        if vorhanden(prog) and storcli_hat_controller(prog):
            teile.append(abschnitt(f"MR-Controller ({prog})", [prog, "/call", "show"] + (["all"] if detail else [])))
            if detail:
                teile.append(abschnitt(f"MR-Laufwerke ({prog})", [prog, "/call/eall/sall", "show", "all"]))
    teile.append({"titel": "Linux-Software-RAID (/proc/mdstat)", "text": lies("/proc/mdstat", "nicht vorhanden")})
    return {"abschnitte": teile}


def ilo_kanal():
    m = re.search(r"IPMI-Kanal (\d+)", lies("/run/live-info/bmc"))
    return m.group(1) if m else "2"


def ilo():
    if not Path("/dev/ipmi0").exists():
        befehl(["modprobe", "ipmi_devintf"], 10)
        befehl(["modprobe", "ipmi_si"], 20)
    if not Path("/dev/ipmi0").exists():
        return {"vorhanden": False, "bmc": lies("/run/live-info/bmc"), "abschnitte": [],
                "hponcfg": vorhanden("hponcfg")}
    k = ilo_kanal()
    rc, sel = befehl(["ipmitool", "sel", "elist"], 60)
    sel_zeilen = [z for z in sel.strip().splitlines() if z.strip()]
    return {
        "vorhanden": True, "bmc": lies("/run/live-info/bmc"), "kanal": k, "hponcfg": vorhanden("hponcfg"),
        "abschnitte": [
            abschnitt("Controller", ["ipmitool", "mc", "info"], 30),
            abschnitt(f"Netzwerk (Kanal {k})", ["ipmitool", "lan", "print", k], 30),
            abschnitt("Benutzer", ["ipmitool", "user", "list", k], 30),
            abschnitt("Temperaturen", ["ipmitool", "sdr", "type", "Temperature"], 60),
            abschnitt("Lüfter", ["ipmitool", "sdr", "type", "Fan"], 60),
            {"titel": f"Ereignisprotokoll (neueste zuerst, {len(sel_zeilen)} Einträge)",
             "text": "\n".join(reversed(sel_zeilen[-200:])) or "(leer)"},
        ],
    }


def berichte():
    BERICHTE.mkdir(parents=True, exist_ok=True)
    liste = []
    for p in sorted(BERICHTE.iterdir(), key=lambda x: x.stat().st_mtime, reverse=True):
        if p.name.startswith("."):
            continue
        groesse = sum(f.stat().st_size for f in p.rglob("*") if f.is_file()) if p.is_dir() else p.stat().st_size
        liste.append({"name": p.name, "ordner": p.is_dir(), "groesse": groesse,
                      "zeit": time.strftime("%d.%m.%Y %H:%M", time.localtime(p.stat().st_mtime))})
    return {"berichte": liste}


# ------------------------------------------------------------------ Aufgaben
def aufgaben_liste():
    with SPERRE:
        werte = sorted(AUFGABEN.values(), key=lambda a: a["start"], reverse=True)
    liste = []
    for a in werte:
        try:
            text = Path(a["log"]).read_text(errors="replace")
        except OSError:
            text = ""
        text = ANSI.sub("", text)
        zeilen = []
        for z in text.split("\n"):
            # Fortschrittszeilen (\r) – nur den letzten sichtbaren Stand zeigen
            sichtbar = [t for t in z.split("\r") if t.strip()]
            zeilen.append(sichtbar[-1] if sichtbar else "")
        liste.append({"id": a["id"], "typ": a["typ"], "titel": a["titel"],
                      "start": time.strftime("%d.%m. %H:%M:%S", time.localtime(a["start"])),
                      "laeuft": a["rc"] is None, "rc": a["rc"], "ausgabe": "\n".join(zeilen[-400:])})
    return {"aufgaben": liste}


def starte_aufgabe(typ, titel, args, env=None):
    with SPERRE:
        for a in AUFGABEN.values():
            if a["typ"] == typ and a["rc"] is None:
                raise ValueError(f"Es läuft bereits eine Aufgabe „{a['titel']}“.")
    (STATUS / "aufgaben").mkdir(parents=True, exist_ok=True)
    aid = secrets.token_hex(4)
    log = STATUS / "aufgaben" / f"{aid}.log"
    umgebung = dict(os.environ, TERM="dumb", **(env or {}))
    with open(log, "w") as f:
        proc = subprocess.Popen(args, stdout=f, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                                env=umgebung, start_new_session=True)
    eintrag = {"id": aid, "typ": typ, "titel": titel, "start": time.time(), "log": str(log), "proc": proc, "rc": None}
    with SPERRE:
        AUFGABEN[aid] = eintrag

    def warten():
        rc = proc.wait()
        with SPERRE:
            eintrag["rc"] = rc
    threading.Thread(target=warten, daemon=True).start()
    return aid


def abbrechen(aid):
    with SPERRE:
        a = AUFGABEN.get(aid)
    if not a or a["rc"] is not None:
        raise ValueError("Aufgabe läuft nicht.")
    os.killpg(a["proc"].pid, signal.SIGINT)


# ------------------------------------------------------------------ Aktionen
GEFAEHRLICH = {"loeschen", "ilo_passwort", "ilo_benutzer", "ilo_ip", "ilo_dhcp", "ilo_neustart",
               "system_neustart", "system_aus"}
NAME_RE = re.compile(r"^[A-Za-z0-9._-]{1,39}$")
IP_RE = re.compile(r"^(\d{1,3}\.){3}\d{1,3}$")
CIDR_RE = re.compile(r"^(\d{1,3}\.){3}\d{1,3}/\d{1,2}$")


def ilo_befehl(args, neues_passwort=None):
    env = dict(os.environ)
    if neues_passwort is not None:
        env["ILO_NEUES_PASSWORT"] = neues_passwort
    rc, out = befehl(["ilo"] + args + ["--ja"], 120, env=env)
    return {"ok": rc == 0, "ausgabe": out}


def aktion(daten):
    art = daten.get("aktion", "")
    if art == "report":
        return {"ok": True, "aufgabe": starte_aufgabe("report", "Diagnosebericht", ["report"])}
    if art == "belastung":
        minuten = int(daten.get("minuten", 30))
        if not 1 <= minuten <= 1440:
            raise ValueError("Dauer: 1 bis 1440 Minuten.")
        return {"ok": True, "aufgabe": starte_aufgabe("belastung", f"Belastungstest {minuten} min",
                                                         ["belastung", str(minuten)])}
    if art == "abbrechen":
        abbrechen(str(daten.get("id", "")))
        return {"ok": True}
    if art == "loeschen":
        erlaubt = {l["geraet"] for l in loeschbare()}
        geraete = daten.get("geraete") or []
        if not geraete or any(g not in erlaubt for g in geraete):
            raise ValueError("Ungültige Laufwerksauswahl.")
        if daten.get("bestaetigung") != "LOESCHEN":
            raise ValueError("Zur Bestätigung LOESCHEN eingeben.")
        methode = daten.get("methode", "prng")
        if methode not in {"prng", "zero", "dodshort", "dod", "gutmann", "ops2", "is5enh"}:
            raise ValueError("Unbekannte Methode.")
        return {"ok": True, "aufgabe": starte_aufgabe("loeschen", f"Löschen: {', '.join(geraete)}",
                                                         ["loeschen", "--geraete", ",".join(geraete),
                                                          "--methode", methode, "--ja"])}
    if art in ("ilo_passwort", "ilo_benutzer"):
        name = daten.get("benutzer", "")
        neu = daten.get("neues_passwort", "")
        if not NAME_RE.match(name):
            raise ValueError("Ungültiger Benutzername.")
        if len(neu) < 8 or "\n" in neu:
            raise ValueError("Das iLO-Passwort braucht mindestens 8 Zeichen.")
        return ilo_befehl(["passwort" if art == "ilo_passwort" else "benutzer", name], neu)
    if art == "ilo_ip":
        cidr, gw, dns = daten.get("cidr", ""), daten.get("gateway", ""), daten.get("dns", "")
        if not CIDR_RE.match(cidr) or not IP_RE.match(gw) or (dns and not IP_RE.match(dns)):
            raise ValueError("Bitte IP/Maske (z.B. 192.168.1.20/24), Gateway und optional DNS angeben.")
        return ilo_befehl(["ip", cidr, gw] + ([dns] if dns else []))
    if art == "ilo_dhcp":
        return ilo_befehl(["dhcp"])
    if art == "ilo_neustart":
        return ilo_befehl(["neustart"])
    if art in ("system_neustart", "system_aus"):
        ziel = "reboot" if art == "system_neustart" else "poweroff"
        threading.Timer(2, lambda: befehl(["systemctl", ziel], 30)).start()
        return {"ok": True, "ausgabe": "Wird in 2 Sekunden ausgeführt."}
    raise ValueError("Unbekannte Aktion.")


# ------------------------------------------------------------------ HTTP
API = {
    "uebersicht": lambda q: uebersicht(),
    "netzwerk": lambda q: netzwerk(),
    "laufwerke": lambda q: laufwerke(neu=q.get("neu") == ["1"]),
    "raid": lambda q: raid(detail=q.get("detail") == ["1"]),
    "ilo": lambda q: ilo(),
    "aufgaben": lambda q: aufgaben_liste(),
    "berichte": lambda q: berichte(),
}


class Handler(BaseHTTPRequestHandler):
    server_version = "Toolbox"
    sys_version = ""

    def log_message(self, fmt, *args):
        sys.stderr.write("%s %s\n" % (self.client_address[0], fmt % args))

    # --- Antworten
    def sicherheitskopf(self, nonce=None):
        csp = "default-src 'none'; connect-src 'self'; img-src 'self' data:; style-src 'unsafe-inline'; " \
              "form-action 'self'; frame-ancestors 'none'; base-uri 'none'"
        if nonce:
            csp += f"; script-src 'nonce-{nonce}'"
        self.send_header("Content-Security-Policy", csp)
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("Cache-Control", "no-store")

    def sende(self, code, inhalt, typ="text/html; charset=utf-8", kopf=None, nonce=None):
        daten = inhalt.encode() if isinstance(inhalt, str) else inhalt
        self.send_response(code)
        self.send_header("Content-Type", typ)
        self.send_header("Content-Length", str(len(daten)))
        self.sicherheitskopf(nonce)
        for k, v in (kopf or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(daten)

    def sende_json(self, code, obj):
        self.sende(code, json.dumps(obj, ensure_ascii=False), "application/json; charset=utf-8")

    def umleiten(self, ziel, kopf=None):
        self.send_response(303)
        self.send_header("Location", ziel)
        self.send_header("Content-Length", "0")
        for k, v in (kopf or {}).items():
            self.send_header(k, v)
        self.end_headers()

    # --- Sitzung
    def token(self):
        for teil in self.headers.get("Cookie", "").split(";"):
            k, _, v = teil.strip().partition("=")
            if k == "tb_sitzung":
                return v
        return ""

    def angemeldet(self):
        return sitzung_gueltig(self.token())

    def lies_body(self, max_bytes=65536):
        laenge = int(self.headers.get("Content-Length", "0") or 0)
        if laenge > max_bytes:
            raise ValueError("Anfrage zu groß.")
        return self.rfile.read(laenge).decode(errors="replace")

    # --- GET
    def do_GET(self):
        url = urllib.parse.urlparse(self.path)
        if url.path == "/logout":
            with SPERRE:
                SITZUNGEN.pop(self.token(), None)
            return self.umleiten("/", {"Set-Cookie": "tb_sitzung=; Max-Age=0; Path=/; Secure; HttpOnly; SameSite=Strict"})
        if not self.angemeldet():
            if url.path.startswith("/api/") or url.path == "/download":
                return self.sende_json(401, {"fehler": "Nicht angemeldet."})
            fehler = "fehler" in urllib.parse.parse_qs(url.query)
            gesperrt_hinweis = gesperrt(self.client_address[0])
            return self.sende(200, anmeldeseite(fehler, gesperrt_hinweis))
        if url.path == "/":
            nonce = secrets.token_urlsafe(16)
            return self.sende(200, HAUPTSEITE.replace("__NONCE__", nonce), nonce=nonce)
        if url.path.startswith("/api/"):
            name = url.path[5:]
            if name not in API:
                return self.sende_json(404, {"fehler": "Unbekannt."})
            try:
                return self.sende_json(200, API[name](urllib.parse.parse_qs(url.query)))
            except Exception as e:  # noqa: BLE001 – Fehler an die Oberfläche geben
                return self.sende_json(500, {"fehler": str(e)})
        if url.path == "/download":
            return self.download(urllib.parse.parse_qs(url.query).get("name", [""])[0])
        self.sende(404, "Nicht gefunden", "text/plain; charset=utf-8")

    def download(self, name):
        erlaubt = {p.name for p in BERICHTE.iterdir()} if BERICHTE.exists() else set()
        if not name or "/" in name or name.startswith(".") or name not in erlaubt:
            return self.sende(404, "Nicht gefunden", "text/plain; charset=utf-8")
        pfad = BERICHTE / name
        tmp = None
        if pfad.is_dir():
            tmp = tempfile.mkdtemp()
            datei = Path(shutil.make_archive(os.path.join(tmp, name), "zip", BERICHTE, name))
            name = name + ".zip"
        else:
            datei = pfad
        try:
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Length", str(datei.stat().st_size))
            self.send_header("Content-Disposition", f"attachment; filename=\"{name}\"")
            self.sicherheitskopf()
            self.end_headers()
            with open(datei, "rb") as f:
                shutil.copyfileobj(f, self.wfile)
        finally:
            if tmp:
                shutil.rmtree(tmp, ignore_errors=True)

    # --- POST
    def do_POST(self):
        url = urllib.parse.urlparse(self.path)
        ip = self.client_address[0]
        if url.path == "/login":
            if gesperrt(ip):
                return self.umleiten("/?fehler=1")
            felder = urllib.parse.parse_qs(self.lies_body())
            if passwort_ok(felder.get("passwort", [""])[0]):
                with SPERRE:
                    FEHLVERSUCHE.pop(ip, None)
                token = neue_sitzung()
                return self.umleiten("/", {"Set-Cookie": f"tb_sitzung={token}; Max-Age={SITZUNG_DAUER}; Path=/; Secure; HttpOnly; SameSite=Strict"})
            fehlversuch(ip)
            return self.umleiten("/?fehler=1")
        if url.path == "/api/aktion":
            # Schutz gegen Cross-Site-Anfragen: Sitzung + eigener Header (nur per fetch vom Panel möglich)
            if not self.angemeldet() or self.headers.get("X-Toolbox") != "1":
                return self.sende_json(401, {"fehler": "Nicht angemeldet."})
            try:
                daten = json.loads(self.lies_body() or "{}")
                if daten.get("aktion") in GEFAEHRLICH:
                    if gesperrt(ip):
                        raise ValueError("Zu viele Fehlversuche – bitte eine Minute warten.")
                    if not passwort_ok(daten.get("root_passwort", "")):
                        fehlversuch(ip)
                        raise ValueError("Root-Passwort falsch.")
                return self.sende_json(200, aktion(daten))
            except (ValueError, TypeError) as e:
                return self.sende_json(400, {"fehler": str(e)})
            except Exception as e:  # noqa: BLE001
                return self.sende_json(500, {"fehler": str(e)})
        self.sende_json(404, {"fehler": "Unbekannt."})


# ------------------------------------------------------------------ Seiten
STIL = """
:root{--bg:#0f172a;--karte:#1e293b;--rand:#334155;--text:#e2e8f0;--leise:#94a3b8;--akzent:#38bdf8;
--gut:#22c55e;--warn:#f59e0b;--schlecht:#ef4444}
*{box-sizing:border-box}body{margin:0;font:14px/1.5 system-ui,-apple-system,Segoe UI,Roboto,sans-serif;background:var(--bg);color:var(--text)}
header{display:flex;align-items:center;gap:16px;padding:12px 20px;background:#020617;border-bottom:1px solid var(--rand);flex-wrap:wrap}
header h1{font-size:17px;margin:0;color:var(--akzent)}header .info{color:var(--leise);font-size:13px}
header a{margin-left:auto;color:var(--leise)}
nav{display:flex;gap:4px;padding:8px 20px;background:#0b1222;border-bottom:1px solid var(--rand);flex-wrap:wrap}
nav button{background:none;border:0;color:var(--leise);padding:8px 12px;border-radius:6px;cursor:pointer;font-size:14px}
nav button.aktiv,nav button:hover{background:var(--karte);color:var(--text)}
main{padding:20px;max-width:1300px;margin:auto}
.raster{display:grid;grid-template-columns:repeat(auto-fit,minmax(300px,1fr));gap:16px}
.karte{background:var(--karte);border:1px solid var(--rand);border-radius:10px;padding:16px;margin-bottom:16px}
.karte h2{font-size:15px;margin:0 0 10px;color:var(--akzent)}
table{width:100%;border-collapse:collapse}td,th{text-align:left;padding:5px 8px;border-bottom:1px solid var(--rand);vertical-align:top}
th{color:var(--leise);font-weight:600}td.k{color:var(--leise);width:38%}
pre{background:#020617;border:1px solid var(--rand);border-radius:6px;padding:10px;overflow:auto;max-height:480px;font-size:12px;white-space:pre}
.gut{color:var(--gut)}.warn{color:var(--warn)}.schlecht{color:var(--schlecht)}.leise{color:var(--leise)}
button.knopf{background:var(--akzent);color:#020617;border:0;border-radius:6px;padding:7px 14px;font-weight:600;cursor:pointer}
button.knopf.gefahr{background:var(--schlecht);color:#fff}button.knopf.zweit{background:var(--rand);color:var(--text)}
input,select{background:#020617;border:1px solid var(--rand);color:var(--text);border-radius:6px;padding:7px 9px;font-size:14px}
label{display:block;margin:8px 0 3px;color:var(--leise)}.zeile{display:flex;gap:8px;flex-wrap:wrap;align-items:end}
.hinweis{background:#422006;border:1px solid #92400e;border-radius:8px;padding:10px;margin:10px 0}
dialog{background:var(--karte);color:var(--text);border:1px solid var(--rand);border-radius:10px;max-width:460px;width:92%}
dialog::backdrop{background:#000a}.balken{height:8px;background:var(--rand);border-radius:4px;overflow:hidden}
.balken div{height:100%;background:var(--akzent)}
"""


def anmeldeseite(fehler, gesperrt_hinweis):
    meldung = ""
    if gesperrt_hinweis:
        meldung = '<p class="schlecht">Zu viele Fehlversuche – bitte eine Minute warten.</p>'
    elif fehler:
        meldung = '<p class="schlecht">Passwort falsch.</p>'
    name = socket.gethostname()
    return f"""<!DOCTYPE html><html lang="de"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Anmeldung – {name}</title><style>{STIL}
.box{{max-width:360px;margin:12vh auto;background:var(--karte);border:1px solid var(--rand);border-radius:12px;padding:28px}}
.box input{{width:100%}}.box button{{width:100%;margin-top:14px}}</style></head><body>
<form class="box" method="post" action="/login"><h1 style="color:var(--akzent);font-size:20px;margin:0 0 4px">Portable HPE Toolbox</h1>
<p class="leise" style="margin:0 0 16px">{name} · Anmeldung als root</p>{meldung}
<label for="pw">Root-Passwort</label><input id="pw" name="passwort" type="password" autocomplete="current-password" autofocus required>
<button class="knopf" type="submit">Anmelden</button></form></body></html>"""


HAUPTSEITE = """<!DOCTYPE html><html lang="de"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Portable HPE Toolbox</title><style>""" + STIL + """</style></head><body>
<header><h1>Portable HPE Toolbox</h1><span class="info" id="kopf">…</span><a href="/logout">Abmelden</a></header>
<nav id="nav"></nav><main id="inhalt"><p class="leise">Lade …</p></main>
<dialog id="dlg"><form method="dialog" id="dlgform"><h2 id="dlgtitel" style="margin-top:0"></h2><div id="dlgtext"></div>
<label for="dlgpw">Root-Passwort zur Bestätigung</label><input id="dlgpw" type="password" autocomplete="current-password" style="width:100%">
<p class="schlecht" id="dlgfehler"></p><div class="zeile" style="flex-direction:row-reverse;margin-top:10px">
<button class="knopf gefahr" value="ja" id="dlgok" type="submit">Ausführen</button><button class="knopf zweit" value="nein" type="submit">Abbrechen</button></div></form></dialog>
<script nonce="__NONCE__">
"use strict";
const SEITEN=[["uebersicht","Übersicht"],["netzwerk","Netzwerk"],["laufwerke","Laufwerke"],["raid","RAID"],["ilo","iLO"],
["aufgaben","Aufgaben"],["loeschen","Löschen"],["berichte","Berichte"],["system","System"]];
let aktiv="uebersicht",timer=null;
const $=(s)=>document.querySelector(s);
function el(tag,attr,...kinder){const e=document.createElement(tag);for(const[k,v]of Object.entries(attr||{})){
 if(k==="class")e.className=v;else if(k.startsWith("on"))e.addEventListener(k.slice(2),v);else e.setAttribute(k,v);}
 for(const k of kinder.flat()){if(k==null)continue;e.append(k instanceof Node?k:document.createTextNode(String(k)));}return e;}
function karte(titel,...inhalt){return el("div",{class:"karte"},el("h2",{},titel),...inhalt);}
function tabelle(paare){return el("table",{},paare.filter(p=>p).map(([k,v,c])=>el("tr",{},el("td",{class:"k"},k),el("td",{class:c||""},v))));}
function pre(t){return el("pre",{},t);}
function gib(b){if(b==null)return"–";const e=["B","KB","MB","GB","TB"];let i=0;while(b>=1024&&i<4){b/=1024;i++;}return b.toFixed(i?1:0)+" "+e[i];}
function dauer(s){const t=Math.floor(s/86400),h=Math.floor(s%86400/3600),m=Math.floor(s%3600/60);return(t?t+" T ":"")+h+" h "+m+" min";}
async function api(name){const r=await fetch("/api/"+name,{credentials:"same-origin"});if(r.status===401){location.href="/";throw new Error("abgemeldet");}
 const j=await r.json();if(!r.ok)throw new Error(j.fehler||r.status);return j;}
async function aktion(daten){const r=await fetch("/api/aktion",{method:"POST",credentials:"same-origin",
 headers:{"Content-Type":"application/json","X-Toolbox":"1"},body:JSON.stringify(daten)});const j=await r.json();
 if(!r.ok)throw new Error(j.fehler||r.status);return j;}
function gefahr(titel,text,daten,danach){$("#dlgtitel").textContent=titel;const t=$("#dlgtext");t.replaceChildren(text instanceof Node?text:el("p",{},text));
 $("#dlgpw").value="";$("#dlgfehler").textContent="";const d=$("#dlg");d.showModal();
 d.onclose=async()=>{if(d.returnValue!=="ja")return;try{const r=await aktion({...daten,root_passwort:$("#dlgpw").value});danach&&danach(r);}
 catch(e){alert("Fehler: "+e.message);}};}
function ausgabe(r){alert((r.ok?"Erledigt.":"Fehlgeschlagen.")+"\\n\\n"+(r.ausgabe||""));}
function nav(){$("#nav").replaceChildren(...SEITEN.map(([id,t])=>el("button",{class:id===aktiv?"aktiv":"",onclick:()=>zeige(id)},t)));}
async function zeige(id){aktiv=id;location.hash=id;nav();clearInterval(timer);const m=$("#inhalt");m.replaceChildren(el("p",{class:"leise"},"Lade …"));
 try{await RENDER[id](m);}catch(e){m.replaceChildren(el("p",{class:"schlecht"},"Fehler: "+e.message));}}
function wiederhole(fn,ms){timer=setInterval(()=>{fn().catch(()=>{});},ms);}

const RENDER={
async uebersicht(m){const zeichne=async()=>{const d=await api("uebersicht");
 $("#kopf").textContent=d.hostname+" · v"+d.version+" · "+d.zeit;
 const ram=d.ram_gesamt_kb?1-d.ram_frei_kb/d.ram_gesamt_kb:0;
 m.replaceChildren(el("div",{class:"raster"},
 karte("System",tabelle([["Hersteller / Modell",(d.hersteller+" "+d.modell).trim()||"–"],["Seriennummer",d.seriennummer||"–"],["BIOS",d.bios],
  ["CPU",d.cpu+" · "+d.threads+" Threads"],["Last (1/5/15 min)",d.last.join(" / ")],
  ["RAM",gib((d.ram_gesamt_kb-d.ram_frei_kb)*1024)+" von "+gib(d.ram_gesamt_kb*1024)+" belegt"],
  ["Temperatur max.",d.temperatur_max==null?"nicht messbar":d.temperatur_max+" °C",d.temperatur_max>=90?"schlecht":d.temperatur_max>=75?"warn":"gut"],
  ["Laufzeit",dauer(d.uptime_s)]]),el("div",{class:"balken",title:"RAM"},el("div",{style:"width:"+Math.round(ram*100)+"%"}))),
 karte("Netzwerk",tabelle([["IP-Adresse",d.ip?(d.ip+" über "+d.schnittstelle+(d.fallback?" (Fallback)":"")):"keine",d.ip?(d.fallback?"warn":"gut"):"schlecht"],
  ["Gateway",d.gateway||"–"],["DNS",d.dns.join(", ")||"–"],["iLO / BMC",d.bmc],
  ["Uhrzeit",d.zeit+(d.ntp?" (NTP)":" (nicht synchronisiert)"),d.ntp?"gut":"warn"]])),
 karte("Software",tabelle([["Hostname",d.hostname],["Toolbox",d.version+" (gebaut "+d.gebaut+")"],["System",d.os],["Kernel",d.kernel],
  ["RAID-Controller",d.controller.join("\\n")||"keiner erkannt"],
  d.raid_zustand?["RAID-Zustand",d.raid_zustand.fehler.length?d.raid_zustand.fehler.join("\\n"):
   d.raid_zustand.logisch+" logische Laufwerke, "+d.raid_zustand.platten+" Platten – alle OK",d.raid_zustand.fehler.length?"schlecht":"gut"]:null]))));};
 await zeichne();wiederhole(zeichne,10000);},

async netzwerk(m){const d=await api("netzwerk");
 m.replaceChildren(karte("Netzwerkkarten",el("table",{},el("tr",{},["Name","Status","Geschw.","Adressen","MAC","Treiber"].map(h=>el("th",{},h))),
  d.karten.map(k=>el("tr",{},el("td",{},k.name),el("td",{class:k.status==="up"?"gut":"leise"},k.status+(k.kabel?"":" (kein Kabel)")),
   el("td",{},k.speed?(k.speed>=1000?k.speed/1000+" Gb/s":k.speed+" Mb/s"):"–"),el("td",{},k.adressen.join("\\n")||"–"),el("td",{},k.mac),el("td",{},k.treiber))))),
 karte("Routen",pre(d.routen)),karte("LLDP-Nachbarn (Switch und Port)",pre(d.lldp||"keine")));},

async laufwerke(m){const zeichne=async(neu)=>{const d=await api("laufwerke"+(neu?"?neu=1":""));
 m.replaceChildren(karte("SMART-Zustand (auch hinter RAID-Controllern)",
  el("div",{class:"zeile",style:"margin-bottom:8px"},el("button",{class:"knopf zweit",onclick:()=>zeichne(true)},"SMART neu einlesen")),
  d.smart.length?el("table",{},el("tr",{},["Gerät","Modell","Seriennummer","Größe","Zustand","Temp.","Betriebsstunden"].map(h=>el("th",{},h))),
  d.smart.map(s=>el("tr",{},el("td",{},s.geraet+(s.typ&&s.typ!=="scsi"&&s.typ!=="sat"&&s.typ!=="nvme"?" ["+s.typ+"]":"")),el("td",{},s.modell),el("td",{},s.seriennummer),
   el("td",{},s.groesse_gb?s.groesse_gb+" GB":"–"),el("td",{class:s.ok===true?"gut":s.ok===false?"schlecht":"leise"},s.ok===true?"OK":s.ok===false?"FEHLER":"unbekannt"),
   el("td",{},s.temperatur!=null?s.temperatur+" °C":"–"),el("td",{},s.stunden!=null?s.stunden:"–")))):el("p",{class:"leise"},"Keine SMART-fähigen Laufwerke gefunden.")),
 karte("Blockgeräte",pre(baum(d.blockgeraete))));};
 await zeichne(false);},

async raid(m){const zeichne=async(detail)=>{const d=await api("raid"+(detail?"?detail=1":""));
 m.replaceChildren(el("div",{class:"zeile",style:"margin-bottom:12px"},el("button",{class:"knopf zweit",onclick:()=>zeichne(!detail)},detail?"Kurzansicht":"Details anzeigen")),
  ...d.abschnitte.map(a=>karte(a.titel,pre(a.text))));};await zeichne(false);},

async ilo(m){const d=await api("ilo");
 if(!d.vorhanden){m.replaceChildren(karte("iLO / BMC",el("p",{},"Keine IPMI-Schnittstelle gefunden: "+(d.bmc||"kein iLO vorhanden"))));return;}
 const f=(id,t,typ)=>[el("label",{for:id},t),el("input",{id,type:typ||"text"})];
 const verwalten=karte("iLO verwalten (lokal, ohne iLO-Passwort)",
  d.hponcfg?"":el("div",{class:"hinweis"},"hponcfg ist nicht installiert – Änderungen nicht möglich."),
  el("div",{class:"raster"},
  el("div",{},el("h3",{},"Passwort setzen / Benutzer anlegen"),...f("iu","Benutzer (z.B. Administrator)"),...f("ip1","Neues iLO-Passwort (mind. 8 Zeichen)","password"),
   el("div",{class:"zeile",style:"margin-top:10px"},
   el("button",{class:"knopf",onclick:()=>gefahr("iLO-Passwort setzen","Passwort für „"+$("#iu").value+"“ wird geändert.",{aktion:"ilo_passwort",benutzer:$("#iu").value,neues_passwort:$("#ip1").value},ausgabe)},"Passwort setzen"),
   el("button",{class:"knopf zweit",onclick:()=>gefahr("iLO-Benutzer anlegen","„"+$("#iu").value+"“ wird mit Administratorrechten angelegt.",{aktion:"ilo_benutzer",benutzer:$("#iu").value,neues_passwort:$("#ip1").value},ausgabe)},"Als neuen Benutzer anlegen"))),
  el("div",{},el("h3",{},"Netzwerk"),...f("icidr","IP/Maske, z.B. 192.168.1.20/24"),...f("igw","Gateway"),...f("idns","DNS (optional)"),
   el("div",{class:"zeile",style:"margin-top:10px"},
   el("button",{class:"knopf",onclick:()=>gefahr("Feste iLO-IP setzen","Das iLO startet dabei neu.",{aktion:"ilo_ip",cidr:$("#icidr").value,gateway:$("#igw").value,dns:$("#idns").value},ausgabe)},"Feste IP setzen"),
   el("button",{class:"knopf zweit",onclick:()=>gefahr("iLO auf DHCP","Das iLO startet dabei neu.",{aktion:"ilo_dhcp"},ausgabe)},"DHCP"),
   el("button",{class:"knopf gefahr",onclick:()=>gefahr("iLO neu starten","Das iLO wird neu gestartet, der Server läuft weiter.",{aktion:"ilo_neustart"},ausgabe)},"iLO neu starten")))));
 m.replaceChildren(karte("iLO / BMC",tabelle([["Adresse",d.bmc],["IPMI-Kanal",d.kanal]])),verwalten,...d.abschnitte.map(a=>karte(a.titel,pre(a.text))));},

async aufgaben(m){const zeichne=async()=>{const d=await api("aufgaben");
 m.replaceChildren(karte("Neue Aufgabe",el("div",{class:"zeile"},
  el("button",{class:"knopf",onclick:async()=>{try{await aktion({aktion:"report"});zeichne();}catch(e){alert(e.message);}}},"Diagnosebericht erstellen"),
  el("span",{},el("label",{for:"bmin"},"Belastungstest (Minuten)"),el("input",{id:"bmin",type:"number",min:"1",max:"1440",value:"30",style:"width:110px"})),
  el("button",{class:"knopf",onclick:async()=>{try{await aktion({aktion:"belastung",minuten:+$("#bmin").value});zeichne();}catch(e){alert(e.message);}}},"Belastungstest starten")),
  el("p",{class:"leise"},"Ergebnisse landen in /root/reports und erscheinen unter „Berichte“.")),
 ...(d.aufgaben.length?d.aufgaben.map(a=>karte(a.titel+" · "+a.start,el("p",{class:a.laeuft?"warn":a.rc===0?"gut":"schlecht"},a.laeuft?"läuft …":a.rc===0?"fertig":"beendet mit Fehler "+a.rc),
  a.laeuft?el("button",{class:"knopf zweit",onclick:async()=>{if(confirm("Aufgabe abbrechen?")){await aktion({aktion:"abbrechen",id:a.id});zeichne();}}},"Abbrechen"):"",
  pre(a.ausgabe||"(noch keine Ausgabe)"))):[el("p",{class:"leise"},"Noch keine Aufgaben.")]));};
 await zeichne();wiederhole(zeichne,4000);},

async loeschen(m){const d=await api("laufwerke");
 if(!d.loeschbar.length){m.replaceChildren(karte("Laufwerke löschen",el("p",{},"Keine löschbaren Laufwerke gefunden.")));return;}
 const boxen=d.loeschbar.map(l=>el("tr",{},el("td",{},el("input",{type:"checkbox",value:l.geraet,class:"lw"})),el("td",{},l.geraet),el("td",{},l.groesse),
  el("td",{},l.typ),el("td",{},l.bus),el("td",{},l.modell),el("td",{},l.seriennummer)));
 m.replaceChildren(karte("Laufwerke löschen (nwipe, mit PDF-Löschprotokoll)",
  el("div",{class:"hinweis"},"Löschen ist UNWIDERRUFLICH. Das Live-Medium wird nie angeboten. Hinter RAID-Controllern sind das logische Laufwerke; bei SSDs ist Überschreiben kein garantiert vollständiges Löschen."),
  el("table",{},el("tr",{},["","Gerät","Größe","Typ","Bus","Modell","Seriennummer"].map(h=>el("th",{},h))),boxen),
  el("label",{for:"meth"},"Methode"),el("select",{id:"meth"},[["prng","prng – 1x Zufall + Prüfung + Nullen (Standard)"],["zero","zero – 1x Nullen (schnell)"],
   ["dodshort","dodshort – 3 Durchgänge"],["dod","dod – 7 Durchgänge"],["gutmann","gutmann – 35 Durchgänge"]].map(([v,t])=>el("option",{value:v},t))),
  el("label",{for:"best"},"Zur Bestätigung LOESCHEN eingeben"),el("input",{id:"best"}),
  el("div",{style:"margin-top:12px"},el("button",{class:"knopf gefahr",onclick:()=>{
   const g=[...document.querySelectorAll(".lw:checked")].map(x=>x.value);if(!g.length){alert("Bitte Laufwerke auswählen.");return;}
   gefahr("Laufwerke UNWIDERRUFLICH löschen",el("p",{},"Gelöscht werden: "+g.join(", ")),{aktion:"loeschen",geraete:g,methode:$("#meth").value,bestaetigung:$("#best").value},
    ()=>zeige("aufgaben"));}},"Löschen starten"))));},

async berichte(m){const d=await api("berichte");
 m.replaceChildren(karte("Berichte und Protokolle (/root/reports)",d.berichte.length?el("table",{},el("tr",{},["Name","Größe","Datum",""].map(h=>el("th",{},h))),
  d.berichte.map(b=>el("tr",{},el("td",{},(b.ordner?"📁 ":"📄 ")+b.name),el("td",{},gib(b.groesse)),el("td",{},b.zeit),
   el("td",{},el("a",{href:"/download?name="+encodeURIComponent(b.name),style:"color:var(--akzent)"},b.ordner?"als ZIP herunterladen":"herunterladen"))))):
  el("p",{class:"leise"},"Noch keine Berichte. Unter „Aufgaben“ einen Diagnosebericht oder Belastungstest starten.")));},

async system(m){m.replaceChildren(karte("Live-System",el("p",{},"Neustart oder Herunterfahren des Servers, auf dem die Toolbox läuft."),
 el("div",{class:"zeile"},el("button",{class:"knopf zweit",onclick:()=>gefahr("Server neu starten","Der Server wird neu gestartet.",{aktion:"system_neustart"},ausgabe)},"Neu starten"),
 el("button",{class:"knopf gefahr",onclick:()=>gefahr("Server ausschalten","Der Server wird heruntergefahren.",{aktion:"system_aus"},ausgabe)},"Ausschalten"))));}
};
function baum(geraete,tiefe=0){return geraete.map(g=>"  ".repeat(tiefe)+[g.name,g.size,g.type,g.fstype||"",g.mountpoint||"",g.model||"",g.serial||"",g.tran||""]
 .filter(x=>x!=="").join("  ")+"\\n"+(g.children?baum(g.children,tiefe+1):"")).join("");}
const start=(location.hash||"").slice(1);zeige(SEITEN.some(s=>s[0]===start)?start:"uebersicht");
</script></body></html>"""


# ------------------------------------------------------------------ Start
def zertifikat():
    STATUS.mkdir(parents=True, exist_ok=True)
    os.chmod(STATUS, 0o700)
    cert, key = STATUS / "cert.pem", STATUS / "key.pem"
    if not cert.exists() or not key.exists():
        name = socket.gethostname()
        rc, out = befehl(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "3650",
                          "-subj", f"/CN={name}/O=Portable HPE Toolbox", "-addext", f"subjectAltName=DNS:{name}",
                          "-keyout", str(key), "-out", str(cert)], 60)
        if rc != 0:
            sys.exit("Zertifikat konnte nicht erzeugt werden:\n" + out)
        os.chmod(key, 0o600)
    return cert, key


class Server(ThreadingHTTPServer):
    daemon_threads = True
    kontext = None

    def finish_request(self, request, client_address):
        # TLS-Handshake im Verbindungs-Thread, damit ein langsamer Client niemanden blockiert
        request.settimeout(30)
        tls = self.kontext.wrap_socket(request, server_side=True)
        try:
            super().finish_request(tls, client_address)
        finally:
            try:
                tls.close()
            except OSError:
                pass

    def handle_error(self, request, client_address):
        fehler = sys.exc_info()[1]
        if isinstance(fehler, (ssl.SSLError, ConnectionError, TimeoutError)):
            return  # z.B. Browser lehnt das selbstsignierte Zertifikat ab
        super().handle_error(request, client_address)


def main():
    k = konf()
    if k.get("WEBPANEL", "yes") != "yes":
        print("Web-Panel ist abgeschaltet (WEBPANEL in /etc/live-info/panel.conf).")
        return
    port = int(os.environ.get("TOOLBOX_PANEL_PORT", k.get("WEBPANEL_PORT", "443")))
    cert, key = zertifikat()
    kontext = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    kontext.minimum_version = ssl.TLSVersion.TLSv1_2
    kontext.load_cert_chain(cert, key)
    Server.kontext = kontext
    server = Server(("0.0.0.0", port), Handler)
    print(f"Web-Panel läuft auf https://0.0.0.0:{port}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
