#!/bin/bash
# Baut eine Debian-Live-ISO (Trixie) als IT-Werkzeugkasten:
# bootet direkt als root ins Terminal, DHCP, fester Hostname, SSH, viele Server-/RAID-Tools.
# Ausführen auf Debian (auch unter WSL2) als root:  sudo ./build-iso.sh [einstellungen.env]
# Unter Windows einfach ISO-bauen.cmd starten – das ruft dieses Skript automatisch auf.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# Optionale Einstellungsdatei (wird von ISO-bauen.ps1 erzeugt) überschreibt die Standardwerte
# shellcheck source=/dev/null
if [ -n "${1:-}" ] && [ -f "$1" ]; then . "$1"; fi

# ======================= EINSTELLUNGEN (Standardwerte) =======================
: "${HOSTNAME_LIVE:=meinserver}"       # fester Hostname
: "${DISTRIBUTION:=trixie}"            # Debian 13
: "${KEYBOARD:=de}"                    # Tastaturlayout der Konsole
: "${LOCALE:=de_DE.UTF-8}"
: "${TIMEZONE:=Europe/Berlin}"
: "${ROOT_PASSWORD:=}"                 # leer = wird beim Start abgefragt
: "${SSH_PASSWORD_LOGIN:=yes}"         # "no" = nur SSH-Key erlaubt
: "${SHOW_PASSWORD:=yes}"              # Passwort in der Start-Übersicht anzeigen (steht dann im Klartext in der ISO!)
: "${SSH_PUBKEY_FILE:=}"               # z.B. /home/ich/.ssh/id_ed25519.pub (optional)
: "${DNS_SERVER:=}"                    # leer = DNS vom DHCP; sonst z.B. "192.168.1.1"
: "${FALLBACK_IP:=}"                   # feste IP, falls DHCP nicht antwortet, z.B. "192.168.1.250/24" (leer = aus)
: "${FALLBACK_GW:=}"                   # Gateway für die Fallback-IP
: "${FALLBACK_DNS:=}"                  # DNS für die Fallback-IP
: "${FALLBACK_WAIT:=30}"               # Sekunden Wartezeit auf DHCP
: "${NTP_SERVER:=}"                    # eigener Zeitserver (leer = Debian-Pool bzw. per DHCP)
: "${WEBPANEL:=yes}"                   # Web-Panel (HTTPS, Anmeldung mit Root-Passwort) beim Start
: "${WEBPANEL_PORT:=443}"              # Port des Web-Panels
: "${HPE_TOOLS:=yes}"                  # HPE ssacli / ssaducli / hponcfg aus dem HPE-Repo
: "${EXTRA_PACKAGES:=}"                # weitere Debian-Pakete, durch Leerzeichen getrennt
: "${EXTRA_DEBS_DIR:=$SCRIPT_DIR/extra-debs}"  # eigene .deb-Dateien (storcli, perccli, ilorest ...)
: "${OUTPUT_DIR:=}"                    # fertige ISO zusätzlich hierhin kopieren
: "${COPY_TO_WINDOWS:=yes}"            # unter WSL ohne OUTPUT_DIR: ISO nach Windows "Downloads" kopieren
: "${BUILD_DIR:=$(getent passwd "${SUDO_USER:-root}" | cut -d: -f6)/live-iso-build}"
: "${TOOLBOX_VERSION:=$(head -n1 "$SCRIPT_DIR/VERSION" 2>/dev/null || echo dev)}"
# =============================================================================

[ "$(id -u)" -eq 0 ] || { echo "Bitte als root ausführen (sudo)."; exit 1; }

echo ">>> Benötigte Programme installieren ..."
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq live-build openssl curl >/dev/null

# Root-Passwort: aus den Einstellungen oder abfragen (in die ISO kommt nur der Hash)
if [ -n "$ROOT_PASSWORD" ]; then
  PW1="$ROOT_PASSWORD"
else
  read -rsp "Root-Passwort für die ISO: " PW1; echo
  read -rsp "Wiederholen: " PW2; echo
  [ "$PW1" = "$PW2" ] && [ -n "$PW1" ] || { echo "Passwörter leer oder ungleich."; exit 1; }
fi
ROOT_HASH="$(openssl passwd -6 "$PW1")"
ROOT_PW_PLAIN=""; [ "$SHOW_PASSWORD" = "yes" ] && ROOT_PW_PLAIN="$PW1"
unset PW1 PW2 ROOT_PASSWORD

echo ">>> Bauordner vorbereiten: $BUILD_DIR"
mkdir -p "$BUILD_DIR" && cd "$BUILD_DIR"
lb clean --all >/dev/null 2>&1 || true   # Paket-Cache bleibt erhalten -> nächster Bau schneller
rm -rf config ./*.iso
VOLNAME="IT-TOOLS-${HOSTNAME_LIVE^^}"; VOLNAME="${VOLNAME:0:32}"

lb config \
  --distribution "$DISTRIBUTION" \
  --archive-areas "main contrib non-free non-free-firmware" \
  --binary-images iso-hybrid \
  --debian-installer none \
  --memtest memtest86+ \
  --iso-volume "$VOLNAME" \
  --bootappend-live "boot=live components hostname=${HOSTNAME_LIVE} nottyautologin locales=${LOCALE} keyboard-layouts=${KEYBOARD} timezone=${TIMEZONE}"

PL=config/package-lists

# ---------- Pakete (nach Themen, gerne anpassen) ----------
cat > $PL/10-basis.list.chroot <<'EOF'
openssh-server openssh-client systemd-resolved systemd-timesyncd
python3 openssl
locales keyboard-configuration console-setup bash-completion
curl wget ca-certificates gnupg
vim nano less mc tmux screen htop btop ncdu tree jq
zip unzip p7zip-full rsync git
efibootmgr mokutil
EOF

cat > $PL/20-hardware.list.chroot <<'EOF'
pciutils usbutils lshw hwinfo inxi dmidecode
lm-sensors rasdaemon
ipmitool freeipmi-tools
memtester stress-ng
EOF

cat > $PL/30-storage-raid.list.chroot <<'EOF'
smartmontools nvme-cli hdparm sdparm sg3-utils lsscsi ledmon
mdadm lvm2 cryptsetup
parted gdisk fdisk dosfstools e2fsprogs xfsprogs btrfs-progs ntfs-3g exfatprogs
testdisk gddrescue partclone nwipe fio
nfs-common cifs-utils open-iscsi multipath-tools
EOF

cat > $PL/40-netzwerk.list.chroot <<'EOF'
iproute2 ethtool iputils-ping traceroute mtr-tiny bind9-dnsutils whois
tcpdump nmap arp-scan iperf3 netcat-openbsd socat lldpd
lftp minicom
EOF

cat > $PL/50-firmware.list.chroot <<'EOF'
firmware-linux firmware-misc-nonfree
firmware-bnx2 firmware-bnx2x firmware-qlogic firmware-realtek
EOF

if [ -n "$EXTRA_PACKAGES" ]; then echo "$EXTRA_PACKAGES" > $PL/60-zusatz.list.chroot; fi

INC=config/includes.chroot

# ---------- DHCP auf allen Netzwerkkarten ----------
mkdir -p $INC/etc/systemd/network
{
  echo "[Match]"
  echo "Name=en* eth*"
  echo
  echo "[Network]"
  echo "DHCP=yes"
  if [ -n "$DNS_SERVER" ]; then echo "DNS=${DNS_SERVER}"; printf '\n[DHCPv4]\nUseDNS=no\n'; fi
} > $INC/etc/systemd/network/20-dhcp.network

# ---------- Root-Autologin auf tty1 ----------
mkdir -p "$INC/etc/systemd/system/getty@tty1.service.d"
cat > "$INC/etc/systemd/system/getty@tty1.service.d/autologin.conf" <<'EOF'
[Service]
ExecStart=
ExecStart=-/sbin/agetty --autologin root --noclear %I $TERM
EOF

# ---------- SSH ----------
mkdir -p $INC/etc/ssh/sshd_config.d
cat > $INC/etc/ssh/sshd_config.d/10-root.conf <<EOF
PermitRootLogin yes
PasswordAuthentication ${SSH_PASSWORD_LOGIN}
# Nur root darf per SSH rein (der Live-Standardbenutzer "user" nicht)
AllowUsers root
EOF

if [ -n "$SSH_PUBKEY_FILE" ]; then
  mkdir -p $INC/root/.ssh
  cp "$SSH_PUBKEY_FILE" $INC/root/.ssh/authorized_keys
fi

# Neue SSH-Host-Keys bei jedem Start
cat > $INC/etc/systemd/system/ssh-hostkeys.service <<'EOF'
[Unit]
Description=SSH-Host-Keys erzeugen
Before=ssh.service
ConditionPathExists=!/etc/ssh/ssh_host_ed25519_key

[Service]
Type=oneshot
ExecStart=/usr/bin/ssh-keygen -A

[Install]
RequiredBy=ssh.service
EOF

# ---------- Eigene .deb-Dateien (Hersteller-Tools) ----------
mkdir -p "$EXTRA_DEBS_DIR"
if ls "$EXTRA_DEBS_DIR"/*.deb >/dev/null 2>&1; then
  mkdir -p $INC/opt/extra-debs
  cp "$EXTRA_DEBS_DIR"/*.deb $INC/opt/extra-debs/
  echo "Eigene Pakete gefunden: $(ls "$EXTRA_DEBS_DIR"/*.deb | wc -l)"
fi

# ---------- Start-Übersicht ----------
mkdir -p $INC/etc/live-info $INC/usr/local/bin $INC/usr/local/sbin $INC/etc/profile.d
: > $INC/etc/motd
date '+%d.%m.%Y %H:%M' > $INC/etc/live-info/build-date
echo "$TOOLBOX_VERSION" > $INC/etc/live-info/version
{
  printf 'FALLBACK_IP=%q\n'   "$FALLBACK_IP"
  printf 'FALLBACK_GW=%q\n'   "$FALLBACK_GW"
  printf 'FALLBACK_DNS=%q\n'  "$FALLBACK_DNS"
  printf 'FALLBACK_WAIT=%q\n' "$FALLBACK_WAIT"
} > $INC/etc/live-info/fallback.conf
printf 'WEBPANEL=%q\nWEBPANEL_PORT=%q\n' "$WEBPANEL" "$WEBPANEL_PORT" > $INC/etc/live-info/panel.conf

# Zeitsynchronisation (wichtig für Zeitstempel in Lösch- und Testprotokollen)
if [ -n "$NTP_SERVER" ]; then
  mkdir -p $INC/etc/systemd/timesyncd.conf.d
  printf '[Time]\nNTP=%s\n' "$NTP_SERVER" > $INC/etc/systemd/timesyncd.conf.d/toolbox.conf
fi

# Web-Panel
mkdir -p $INC/usr/local/lib/toolbox
cp "$SCRIPT_DIR/live/panel.py" $INC/usr/local/lib/toolbox/panel.py
cat > $INC/etc/systemd/system/toolbox-panel.service <<'EOF'
[Unit]
Description=Portable HPE Toolbox Web-Panel (HTTPS)
After=network.target live-bmc-detect.service

[Service]
ExecStart=/usr/bin/python3 /usr/local/lib/toolbox/panel.py
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
if [ -n "$ROOT_PW_PLAIN" ]; then printf '%s\n' "$ROOT_PW_PLAIN" > $INC/etc/live-info/root-password; fi
unset ROOT_PW_PLAIN

# Befehl "info": die Übersicht
cat > $INC/usr/local/bin/info <<'EOF'
#!/bin/bash
# Übersicht des Live-Systems. Aufruf: info
export LC_ALL=C.UTF-8
W=76
B=$'\e[1;36m'; T=$'\e[1;37m'; L=$'\e[0;37m'; V=$'\e[1;37m'
G=$'\e[1;32m'; Y=$'\e[1;33m'; R=$'\e[1;31m'; D=$'\e[2;37m'; N=$'\e[0m'

rep()     { local s="" i; for ((i=0; i<$2; i++)); do s+="$1"; done; printf '%s' "$s"; }
fit()     { local s="$1" n="$2"; (( ${#s} > n )) && s="${s:0:n-1}…"; printf '%s%*s' "$s" $((n - ${#s})) ''; }
top()     { printf '%s╔%s╗%s\n' "$B" "$(rep ═ $W)" "$N"; }
bottom()  { printf '%s╚%s╝%s\n' "$B" "$(rep ═ $W)" "$N"; }
section() { local t=" $1 "; printf '%s╟─%s%s%s%s╢%s\n' "$B" "$Y" "$t" "$B" "$(rep ─ $((W - 1 - ${#t})))" "$N"; }
center()  { local s="$1" c="${2:-$T}" l r; (( ${#s} > W-2 )) && s="${s:0:W-3}…"
            l=$(( (W - ${#s}) / 2 )); r=$(( W - ${#s} - l ))
            printf '%s║%s%*s%s%s%*s%s║%s\n' "$B" "$N" $l '' "$c" "$s" $r '' "$B" "$N"; }
row()     { printf '%s║%s  %s%s%s%s %s║%s\n' "$B" "$L" "$(fit "$1" 16)" "${3:-$V}" "$(fit "$2" $((W - 19)))" "$N" "$B" "$N"; }
dmi()     { sed 's/ *$//' "/sys/class/dmi/id/$1" 2>/dev/null; }

# Auf DHCP warten, wenn ein Kabel steckt, aber noch keine Route da ist
if ! ip -4 route show default | grep -q . && grep -qs 1 /sys/class/net/*/carrier; then
  printf 'Warte auf Netzwerk (DHCP) '
  for i in $(seq 1 20); do ip -4 route show default | grep -q . && break; printf '.'; sleep 1; done
  printf '\r\e[K'
fi

HOST=$(hostname)
OS=$(. /etc/os-release && echo "$PRETTY_NAME")
GW=$(ip -4 route show default | awk '{print $3; exit}')
GWDEV=$(ip -4 route show default | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')
MAINCIDR=""; [ -n "$GWDEV" ] && MAINCIDR=$(ip -4 -o addr show dev "$GWDEV" | awk '{print $4; exit}')
MAINIP=${MAINCIDR%/*}
RESOLV=/run/systemd/resolve/resolv.conf; [ -r "$RESOLV" ] || RESOLV=/etc/resolv.conf
DNS=$(awk '/^nameserver/{print $2}' "$RESOLV" 2>/dev/null | paste -sd, - | sed 's/,/, /g')
DOMAIN=$(awk '/^(search|domain)/{$1=""; sub(/^ /,""); print; exit}' "$RESOLV" 2>/dev/null)

if [ -r /etc/live-info/root-password ]; then PW=$(cat /etc/live-info/root-password); PWC=$Y
else PW="(nicht hinterlegt – wurde beim Bauen festgelegt)"; PWC=$D; fi

FALLBACK=""; [ -s /run/live-info/fallback-active ] && FALLBACK="  (Fallback, kein DHCP)"

top
center "PORTABLE HPE TOOLBOX  v$(cat /etc/live-info/version 2>/dev/null)"
center "$HOST  ·  $OS  ·  Kernel $(uname -r)" "$D"
section "ZUGANG"
row "Benutzer" "root"
row "Passwort" "$PW" "$PWC"
row "SSH" "ssh root@${MAINIP:-<IP-Adresse>}" "$G"
if systemctl is-active -q toolbox-panel 2>/dev/null; then
  PP=$(. /etc/live-info/panel.conf 2>/dev/null; echo "${WEBPANEL_PORT:-443}"); [ "$PP" = 443 ] && PP="" || PP=":$PP"
  row "Web-Panel" "https://${MAINIP:-<IP-Adresse>}$PP   (Anmeldung: root)" "$G"
fi
[ -s /root/.ssh/authorized_keys ] && row "SSH-Keys" "$(grep -c . /root/.ssh/authorized_keys) Key(s) hinterlegt"

section "NETZWERK"
row "Hostname" "$HOST${DOMAIN:+  (Domain: $DOMAIN)}"
if [ -n "$MAINCIDR" ] && [ -n "$FALLBACK" ]; then row "IP-Adresse" "$MAINCIDR  über $GWDEV$FALLBACK" "$Y"
elif [ -n "$MAINCIDR" ]; then row "IP-Adresse" "$MAINCIDR  über $GWDEV" "$G"
elif [ -n "$FALLBACK" ]; then row "IP-Adresse" "$(cut -d' ' -f2 /run/live-info/fallback-active)  über $(cut -d' ' -f1 /run/live-info/fallback-active)$FALLBACK" "$Y"
else row "IP-Adresse" "keine – kein DHCP-Server oder kein Kabel?" "$R"; fi
row "Gateway" "${GW:--}"
row "DNS-Server" "${DNS:--}"
if [ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" = yes ]; then
  row "Uhrzeit" "$(date '+%d.%m.%Y %H:%M %Z')  (per NTP synchronisiert)" "$G"
else
  row "Uhrzeit" "$(date '+%d.%m.%Y %H:%M %Z')  (nicht synchronisiert – Server-Uhr)" "$Y"
fi
for d in /sys/class/net/*; do
  n=${d##*/}; [ -e "$d/device" ] || continue
  st=$(cat "$d/operstate" 2>/dev/null)
  ip4=$(ip -4 -o addr show dev "$n" 2>/dev/null | awk '{print $4; exit}')
  sp=$(cat "$d/speed" 2>/dev/null)
  if [[ "$sp" =~ ^[0-9]+$ ]] && (( sp > 0 )); then
    if (( sp >= 1000 )); then sp="$((sp/1000)) Gb/s"; else sp="$sp Mb/s"; fi
  else sp="-"; fi
  printf -v v '%-5s %-18s %-8s %s' "${st^^}" "${ip4:--}" "$sp" "$(cat "$d/address")"
  if [ "$st" = up ] && [ -n "$ip4" ]; then c=$G; elif [ "$st" = up ]; then c=$Y; else c=$D; fi
  row "  $n" "$v" "$c"
done

section "HARDWARE"
SYS="$(dmi sys_vendor) $(dmi product_name)"; [ -n "${SYS// /}" ] && row "System" "$SYS"
SN=$(dmi product_serial); [ -n "$SN" ] && row "Seriennummer" "$SN"
CPU=$(awk -F': ' '/^model name/{print $2; exit}' /proc/cpuinfo | sed -E 's/\((R|TM|tm)\)//g; s/ CPU//; s/ @.*//; s/  +/ /g')
SOCK=$(grep '^physical id' /proc/cpuinfo | sort -u | wc -l); (( SOCK < 1 )) && SOCK=1
MEM=$(awk '/MemTotal/{printf "%.0f GB", $2/1048576}' /proc/meminfo)
row "CPU / RAM" "${SOCK}x ${CPU:-?} · $(nproc) Threads · $MEM RAM"
# RAID: bei Smart Array den HPE-Namen und den Zustand von Arrays/Platten, sonst lspci
SSA=""; command -v ssacli >/dev/null && SSA=$(timeout 15 ssacli ctrl all show config 2>/dev/null)
if grep -q 'in Slot' <<< "$SSA"; then
  grep 'in Slot' <<< "$SSA" | sed -E 's/ +\(sn:.*//; s/^ +//; s/ in Slot ([^ ]+).*/ (Slot \1)/' | head -3 | while read -r ctl; do row "RAID-Controller" "$ctl"; done
  LD=$(grep -c 'logicaldrive' <<< "$SSA"); PD=$(grep -c 'physicaldrive' <<< "$SSA")
  LDX=$(grep 'logicaldrive' <<< "$SSA" | grep -vc ', OK)'); PDX=$(grep 'physicaldrive' <<< "$SSA" | grep -vc ', OK)')
  if (( LDX + PDX == 0 )); then row "RAID-Zustand" "$LD logische Laufwerke, $PD Platten – alle OK" "$G"
  else row "RAID-Zustand" "$LDX logische Laufwerke / $PDX Platten NICHT OK  →  ssacli ctrl all show config" "$R"; fi
else
  lspci 2>/dev/null | grep -iE 'raid bus|serial attached scsi|smart array|megaraid' \
    | sed -E 's/^[^ ]+ [^:]+: //; s/ \(rev [0-9a-f]+\)//; s/Hewlett-Packard Company/HPE/' | head -3 | while read -r ctl; do row "RAID/SAS" "$ctl"; done
fi
if [ -s /run/live-info/bmc ]; then row "iLO / BMC" "$(cat /run/live-info/bmc)"; else row "iLO / BMC" "wird ermittelt … (später: info)" "$D"; fi
# shellcheck source=/dev/null
. /usr/local/lib/toolbox/ziel.sh
TB=$( { live_disk; toolbox_disks; } 2>/dev/null | sort -u)
mapfile -t DISKS < <(lsblk -dn -e 1,7,11 -o NAME,SIZE,MODEL 2>/dev/null | grep -v '^zram')
for i in "${!DISKS[@]}"; do
  (( i >= 5 )) && { row "" "+ $(( ${#DISKS[@]} - 5 )) weitere Laufwerke  →  lsblk" "$D"; break; }
  read -r dn ds dm <<< "${DISKS[$i]}"
  if grep -qxF "$dn" <<< "$TB"; then row "Disk $dn" "$(printf '%-8s %s  (Toolbox-Stick)' "$ds" "$dm")" "$D"
  else row "Disk $dn" "$(printf '%-8s %s' "$ds" "$dm")"; fi
done

section "HILFE"
row "Befehle" "info  ·  hilfe  ·  report  ·  belastung  ·  loeschen" "$T"
center "ISO gebaut am $(cat /etc/live-info/build-date 2>/dev/null)" "$D"
bottom
EOF

# Befehl "hilfe": Tool-Übersicht
cat > $INC/usr/local/bin/hilfe <<'EOF'
#!/bin/bash
C=$'\e[1;36m'; Y=$'\e[1;33m'; N=$'\e[0m'
cat <<TXT

${C}  WICHTIGE WERKZEUGE${N}
  ────────────────────────────────────────────────────────────────────────
  ${Y}RAID HPE${N}      ssacli ctrl all show config   ·  ssacli ctrl all show status
                ssaducli -v -f /tmp/diag.zip  ·  hponcfg -w /tmp/ilo.xml
  ${Y}RAID Linux${N}    cat /proc/mdstat  ·  mdadm --detail /dev/md0  ·  lvs / vgs
  ${Y}Platten${N}       lsblk -f  ·  smartctl -a /dev/sda  ·  nvme list  ·  lsscsi
  ${Y}Hardware${N}      inxi -Fxz  ·  lshw -short  ·  dmidecode -t system  ·  sensors
  ${Y}IPMI / iLO${N}    ipmitool lan print 2  ·  ipmitool sel list  ·  ipmitool sdr
  ${Y}Netzwerk${N}      ip -br a  ·  ethtool eno1  ·  lldpcli show neighbors  ·  mtr
                nmap -sn 192.168.1.0/24  ·  iperf3 -s  ·  tcpdump -i eno1
  ${Y}Testen${N}        stress-ng --cpu 0 -t 60  ·  memtester 1G 1  ·  fio
  ${Y}Retten${N}        testdisk  ·  ddrescue  ·  partclone  ·  nwipe (LÖSCHT Platten!)
  ${Y}Sonstiges${N}     mc (Dateimanager)  ·  tmux  ·  htop / btop  ·  ncdu
  ${Y}RAID HPE MR${N}   storcli64 /call show  ·  storcli2 /call show   (MR-Controller, Gen10 Plus/Gen11)

${C}  TOOLBOX-BEFEHLE${N}   (Ziel jeweils: leer = /root/reports, usb = eingesteckter USB-Stick)
  ────────────────────────────────────────────────────────────────────────
  ${Y}report${N}        [usb]          ZIP mit RAID-, SMART-, iLO- und Systemdaten
  ${Y}belastung${N}     [min] [usb]    Belastungstest CPU/RAM/Laufwerke mit Ergebnis (Standard 30 min)
  ${Y}loeschen${N}      [usb]          Laufwerke sicher löschen + PDF-Löschprotokoll (nwipe)
                [--methode zero|prng|dodshort|dod|gutmann]   Details: loeschen --help
  ${Y}ilo${N}           [status]       iLO-IP, Firmware, Benutzer – ohne iLO-Passwort (lokal)
                passwort BENUTZER · benutzer NAME · ip IP/MASKE GATEWAY · dhcp · neustart · log
  ${Y}teilen${N}                       Berichte im Browser abholen (Web-Panel oder einfacher Webserver)
  ${Y}Web-Panel${N}     https://<IP>   System, Netzwerk, Laufwerke, RAID, iLO, Aufgaben, Berichte

TXT
EOF

# Befehl "report": Diagnosedaten als ZIP sammeln
cat > $INC/usr/local/bin/report <<'EOF'
#!/bin/bash
# Sammelt Diagnosedaten (RAID, SMART, iLO/IPMI, Hardware, Netzwerk) in einem ZIP.
# Aufruf:  report            -> /root/reports
#          report usb        -> auf einen eingesteckten USB-Stick (FAT/exFAT/NTFS/ext4)
#          report /ziel/dir  -> in einen beliebigen Ordner
export LC_ALL=C.UTF-8
C=$'\e[1;36m'; G=$'\e[1;32m'; Y=$'\e[1;33m'; N=$'\e[0m'
[ "$(id -u)" = 0 ] || { echo "Bitte als root ausführen."; exit 1; }
# shellcheck source=/dev/null
. /usr/local/lib/toolbox/ziel.sh

HOST=$(hostname); TS=$(date +%Y-%m-%d_%H%M)
SN=$(sed 's/ *$//; s/[^A-Za-z0-9_-]//g' /sys/class/dmi/id/product_serial 2>/dev/null)
NAME="report-${HOST}${SN:+-$SN}-$TS"
WORK=$(mktemp -d); D="$WORK/$NAME"
mkdir -p "$D/system" "$D/storage" "$D/hpe" "$D/ipmi" "$D/netzwerk"
trap 'rm -rf "$WORK"' EXIT

have() { command -v "$1" >/dev/null 2>&1; }
run()  {  # run <datei> <befehl...>
  local f="$1"; shift
  printf '  %-52s' "$f"
  { echo "# $*"; echo "# $(date '+%d.%m.%Y %H:%M:%S')"; echo; timeout 300 "$@"; } > "$D/$f" 2>&1
  local rc=$?
  if [ $rc -eq 0 ]; then echo "${G}ok${N}"; elif [ $rc -eq 124 ]; then echo "${Y}Zeitüberschreitung${N}"; else echo "${Y}rc=$rc${N}"; fi
}

echo; echo "${C}Diagnosebericht wird erstellt: $NAME${N}"; echo

echo "${C}System${N}"
run system/uname.txt            uname -a
run system/os-release.txt       cat /etc/os-release /etc/live-info/version /etc/live-info/build-date
run system/dmidecode.txt        dmidecode
run system/lspci.txt            lspci -nnk
run system/lsusb.txt            lsusb
run system/lshw.txt             lshw
run system/inxi.txt             inxi -Fxxz -c0
run system/cpuinfo.txt          cat /proc/cpuinfo
run system/meminfo.txt          cat /proc/meminfo
run system/sensors.txt          sensors
run system/ras-summary.txt      ras-mc-ctl --summary
run system/ras-errors.txt       ras-mc-ctl --errors
run system/dmesg.txt            dmesg -T
run system/journal.txt          journalctl -b --no-pager

echo "${C}Laufwerke${N}"
run storage/lsblk.txt           lsblk -o NAME,SIZE,TYPE,FSTYPE,MODEL,SERIAL,TRAN,ROTA,MOUNTPOINT
run storage/blkid.txt           blkid
run storage/lsscsi.txt          lsscsi -s
run storage/mdstat.txt          cat /proc/mdstat
run storage/mdadm.txt           mdadm --detail --scan --verbose
run storage/lvm.txt             sh -c 'pvs; echo; vgs; echo; lvs -a'
run storage/smart-scan.txt      smartctl --scan-open
# inkl. physischer Platten hinter Smart-Array-Controllern (cciss,N)
# smartctl-Rückgabewerte sind Bitmasken: nur Bit 0/1 (Aufruf/Öffnen) sind echte Fehler
smart_geraete | while read -r dev typ; do
  [ -n "$dev" ] || continue
  run "storage/smart-$(basename "$dev")-${typ//[^A-Za-z0-9]/_}.txt" \
      sh -c 'smartctl -x "$1" -d "$2"; r=$?; [ $((r & 3)) -eq 0 ]' _ "$dev" "$typ"
done
if have nvme; then
  run storage/nvme-list.txt     nvme list
  for n in /dev/nvme[0-9]; do [ -e "$n" ] && run "storage/nvme-$(basename "$n")-smart.txt" nvme smart-log "$n"; done
fi

echo "${C}HPE${N}"
if have ssacli; then
  run hpe/ssacli-config-detail.txt ssacli ctrl all show config detail
  run hpe/ssacli-status.txt        ssacli ctrl all show status
else echo "  ssacli nicht installiert"; fi
if have ssaducli; then run hpe/ssaducli.txt ssaducli -v -f "$D/hpe/ssaducli-report.zip"; fi
if have hponcfg;  then run hpe/hponcfg.txt  hponcfg -w "$D/hpe/ilo-config.xml"; fi
for s in storcli64 storcli2; do   # HPE MR-Controller (Broadcom)
  if have $s && $s show 2>/dev/null | grep -qiE 'Number of Controllers *= *[1-9]|Ctl'; then
    run "hpe/$s-controller.txt" $s /call show all
    run "hpe/$s-laufwerke.txt"  $s /call/eall/sall show all
    run "hpe/$s-ereignisse.txt" $s /call show events
  fi
done

echo "${C}iLO / IPMI${N}"
modprobe ipmi_devintf 2>/dev/null; timeout 15 modprobe ipmi_si 2>/dev/null
if [ -e /dev/ipmi0 ]; then
  run ipmi/mc-info.txt          ipmitool mc info
  run ipmi/lan-1.txt            ipmitool lan print 1
  run ipmi/lan-2.txt            ipmitool lan print 2
  run ipmi/sel.txt              ipmitool sel elist
  run ipmi/sdr.txt              ipmitool sdr elist
  run ipmi/fru.txt              ipmitool fru
else echo "  kein IPMI-Gerät gefunden"; fi

echo "${C}Netzwerk${N}"
run netzwerk/ip-addr.txt        ip -d addr
run netzwerk/ip-route.txt       ip route
run netzwerk/networkctl.txt     networkctl status --all --no-pager
run netzwerk/dns.txt            resolvectl status --no-pager
run netzwerk/lldp.txt           lldpcli show neighbors details
for d in /sys/class/net/*; do
  [ -e "$d/device" ] || continue; n=${d##*/}
  run "netzwerk/ethtool-$n.txt" sh -c "ethtool $n; echo; ethtool -i $n; echo; ethtool -S $n"
done

# ---------- Packen ----------
(cd "$WORK" && zip -qr "$NAME.zip" "$NAME")
ZIP="$WORK/$NAME.zip"

# ---------- Ziel ----------
ziel_oeffnen "${1:-}" || exit 1
cp "$ZIP" "$ZIEL/"
echo
echo "${G}Fertig:${N} $ZIEL/$NAME.zip  ($(du -h "$ZIEL/$NAME.zip" | cut -f1))"
ziel_abholhinweis "$ZIEL/$NAME.zip"
ziel_schliessen
EOF

# Gemeinsame Funktionen für report, loeschen und belastung
mkdir -p $INC/usr/local/lib/toolbox
cat > $INC/usr/local/lib/toolbox/ziel.sh <<'EOF'
#!/bin/bash
# Gemeinsame Hilfsfunktionen der Toolbox-Befehle (wird per "source" geladen).
#   live_disk          Laufwerk, von dem das Live-System läuft (z.B. sdb)
#   ziel_oeffnen ARG   setzt ZIEL: ""=/root/reports, "usb"=erster USB-Stick, sonst Ordner
#   ziel_disk          Laufwerk, auf dem ZIEL liegt (leer, wenn im RAM)
#   ziel_abholhinweis  zeigt den scp-Befehl zum Abholen
#   ziel_schliessen    sync und ggf. USB-Stick aushängen

# Physisches Laufwerk (z.B. sdb) zu einem Gerät, auch durch Partition und Device-Mapper hindurch.
# Ventoy versteckt /dev/mapper/ventoy vor lsblk – dann über dmsetup die darunterliegenden Geräte suchen.
disk_von() {
  local d dep
  case "$1" in /dev/*) ;; *) return 0 ;; esac
  d=$(lsblk -snro NAME,TYPE "$1" 2>/dev/null | awk '$2 == "disk" {print $1; exit}')
  if [ -n "$d" ]; then echo "$d"; return 0; fi
  case "$1" in
    /dev/mapper/*|/dev/dm-*)
      for dep in $(dmsetup deps -o devname "$(basename "$1")" 2>/dev/null | grep -o '([^)]*)' | tr -d '()'); do
        disk_von "/dev/$dep"
      done ;;
  esac
}

# Sicherheitsnetz: Laufwerke mit Toolbox- oder Ventoy-Partition (anhand des Labels).
# blkid liest das Label direkt vom Datenträger (lsblk kennt es unter Ventoy nicht).
toolbox_disks() {
  local p b l
  for p in /sys/class/block/*; do
    b=${p##*/}
    case "$b" in loop*|ram*|zram*|dm-*|sr*) continue ;; esac
    l=$(blkid -s LABEL -o value "/dev/$b" 2>/dev/null)
    case "$l" in
      IT-TOOLS-*|Ventoy|VTOYEFI)
        # Partition -> übergeordnetes Laufwerk direkt aus sysfs (lsblk kennt es unter Ventoy nicht)
        if [ -e "$p/partition" ]; then basename "$(dirname "$(readlink -f "$p")")"; else echo "$b"; fi ;;
    esac
  done | sort -u
}

# Laufwerke, deren SMART-Werte lesbar sind: "GERÄT TYP" je Zeile.
# Neben den direkt sichtbaren Laufwerken auch die physischen Platten hinter
# HPE-Smart-Array-Controllern (smartpqi/hpsa) über "-d cciss,N" am Controller-Gerät.
smart_geraete() {
  local sg n out
  smartctl --scan-open 2>/dev/null | awk '$1 ~ /^\/dev\// && $2 == "-d" {print $1, $3}'
  for sg in $(lsscsi -g 2>/dev/null | awk '$2 == "storage" {print $NF}'); do
    for n in $(seq 0 127); do
      out=$(timeout 20 smartctl -i -d "cciss,$n" "$sg" 2>&1)
      grep -q 'No such device' <<< "$out" && break
      grep -qi 'Serial Number' <<< "$out" && echo "$sg cciss,$n"
    done
  done
}

# Alle Laufwerke, von denen das Live-System läuft (normal, per findiso oder unter Ventoy)
live_disk() {
  local m
  for m in /run/live/medium /run/live/findiso; do
    disk_von "$(findmnt -no SOURCE "$m" 2>/dev/null)"
  done | sort -u
}

ziel_oeffnen() {
  ZIEL="${1:-/root/reports}"; ZIEL_UMOUNT=""
  if [ "$ZIEL" = usb ]; then
    local livedisk part="" disk tran mp
    livedisk=$(live_disk)
    while read -r disk tran; do
      [ "$tran" = usb ] || continue
      grep -qxF "$(basename "$disk")" <<< "$livedisk" && continue
      part=$(lsblk -rpno NAME,FSTYPE "$disk" | awk '$2 ~ /^(vfat|exfat|ntfs|ext4)$/ {print $1; exit}')
      [ -n "$part" ] && break
    done < <(lsblk -dpno NAME,TRAN)
    if [ -z "$part" ]; then
      echo "Kein beschreibbarer USB-Stick gefunden – verwende stattdessen /root/reports." >&2
      ZIEL=/root/reports
    else
      mp=$(findmnt -no TARGET "$part" 2>/dev/null | head -n1)
      if [ -z "$mp" ]; then
        mp=/mnt/toolbox-usb; mkdir -p "$mp"
        mount "$part" "$mp" || { echo "USB-Stick $part ließ sich nicht einbinden." >&2; return 1; }
        ZIEL_UMOUNT=$mp
      fi
      ZIEL=$mp
    fi
  fi
  mkdir -p "$ZIEL"
}

ziel_disk() {
  [ -n "${ZIEL:-}" ] || return 0
  disk_von "$(findmnt -no SOURCE --target "$ZIEL" 2>/dev/null)"
}

ziel_abholhinweis() {
  local ip
  [ -z "$ZIEL_UMOUNT" ] || return 0
  ip=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}')
  if [ -n "$ip" ]; then
    echo "Abholen per SCP (z.B. aus Windows-PowerShell):"
    echo "  scp -r root@$ip:$1 ."
  fi
}

ziel_schliessen() {
  sync
  if [ -n "$ZIEL_UMOUNT" ]; then
    umount "$ZIEL_UMOUNT" && echo "Der USB-Stick wurde ausgehängt und kann abgezogen werden."
  fi
}

# Laufwerksliste als TSV: name size rota tran model serial (ohne Live-Medium, zram, Ziel-Stick)
laufwerke() {
  local ausser
  ausser=$( { live_disk; ziel_disk; toolbox_disks; } 2>/dev/null | sed '/^$/d' | sort -u)
  lsblk -dpJ -e 1,7,11 -o NAME,SIZE,TYPE,ROTA,TRAN,MODEL,SERIAL 2>/dev/null \
    | jq -r '.blockdevices[] | select(.type=="disk") | [.name, .size, (if .rota then "HDD" else "SSD" end), (.tran // "-"), (.model // "-"), (.serial // "-")] | @tsv' \
    | while IFS=$'\t' read -r n s r t m sn; do
        b=$(basename "$n")
        case "$b" in zram*) continue ;; esac
        [ -n "$ausser" ] && grep -qxF "$b" <<< "$ausser" && continue
        printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$n" "$s" "$r" "$t" "$m" "$sn"
      done
}
EOF

# Befehl "loeschen": Laufwerke mit nwipe löschen, PDF-Löschprotokoll speichern
cat > $INC/usr/local/bin/loeschen <<'EOF'
#!/bin/bash
# Löscht ausgewählte Laufwerke mit nwipe und speichert die PDF-Löschprotokolle.
# Aufruf: loeschen [usb|/ordner] [--methode prng|zero|dodshort|dod|gutmann|ops2|is5enh] [--runden N]
export LC_ALL=C.UTF-8
C=$'\e[1;36m'; G=$'\e[1;32m'; Y=$'\e[1;33m'; R=$'\e[1;31m'; N=$'\e[0m'
[ "$(id -u)" = 0 ] || { echo "Bitte als root ausführen."; exit 1; }
# shellcheck source=/dev/null
. /usr/local/lib/toolbox/ziel.sh

hilfe() {
  cat <<TXT
Aufruf: loeschen [usb|/ordner] [--methode M] [--runden N]

  Ziel der Protokolle:  (leer) = /root/reports   usb = eingesteckter USB-Stick
  --methode  prng      1x Zufallsdaten + Prüfung + Nullen (Standard, NIST 800-88 "Clear")
             zero      1x Nullen + Prüfung (schnell)
             dodshort  3 Durchgänge (DoD 5220.22-M kurz)
             dod       7 Durchgänge (DoD 5220.22-M)
             gutmann   35 Durchgänge
             ops2, is5enh
  --runden   Wiederholungen der Methode (Standard 1)
TXT
}

ZIELARG=""; METHODE=prng; RUNDEN=1; GERAETE=""; JA=""
while [ $# -gt 0 ]; do
  case "$1" in
    --methode) METHODE="${2:-}"; shift 2 ;;
    --runden)  RUNDEN="${2:-}"; shift 2 ;;
    --geraete) GERAETE="${2:-}"; shift 2 ;;   # z.B. /dev/sda,/dev/sdb (für das Web-Panel)
    --ja)      JA=1; shift ;;                 # keine Rückfrage (nur zusammen mit --geraete)
    -h|--help) hilfe; exit 0 ;;
    *) ZIELARG="$1"; shift ;;
  esac
done
case "$METHODE" in prng|zero|dodshort|dod|gutmann|ops2|is5enh) ;; *) echo "Unbekannte Methode: $METHODE"; hilfe; exit 1 ;; esac
[[ "$RUNDEN" =~ ^[1-9][0-9]?$ ]] || { echo "--runden muss 1 bis 99 sein."; exit 1; }

ziel_oeffnen "$ZIELARG" || exit 1
HOST=$(hostname); TS=$(date +%Y-%m-%d_%H%M)
SN=$(sed 's/ *$//; s/[^A-Za-z0-9_-]//g' /sys/class/dmi/id/product_serial 2>/dev/null)
PROT="$ZIEL/loeschprotokoll-${HOST}${SN:+-$SN}-$TS"

mapfile -t LISTE < <(laufwerke)
if [ ${#LISTE[@]} -eq 0 ]; then echo "Keine löschbaren Laufwerke gefunden."; ziel_schliessen; exit 1; fi

echo
echo "${C}LAUFWERKE LÖSCHEN${N}  –  Methode: ${Y}$METHODE${N}, Runden: $RUNDEN, Protokolle nach: $ZIEL"
echo "(Live-System-Stick und Ziel-Stick sind ausgeblendet.)"
echo
echo "   Nr  Gerät              Größe  Typ  Bus   Modell                         Seriennummer"
for i in "${!LISTE[@]}"; do
  IFS=$'\t' read -r n s r t m sn <<< "${LISTE[$i]}"
  printf '   %-3s %-14s %8s  %-4s %-5s %-30.30s %s\n' "$((i+1)))" "$n" "$s" "$r" "$t" "$m" "$sn"
done
echo
if lspci 2>/dev/null | grep -qiE 'smart array|megaraid|raid bus'; then
  echo "${Y}Hinweis:${N} Hinter einem RAID-Controller sind das logische Laufwerke. Gelöscht wird deren Inhalt,"
  echo "         das PDF nennt dann die Seriennummer des logischen Laufwerks. Für ein Protokoll pro"
  echo "         physischer Platte den Controller vorher in den HBA-Modus schalten bzw. Arrays auflösen."
  echo
fi
if [ -n "$GERAETE" ]; then
  # Geräte vorgegeben: in Nummern der angebotenen Liste umsetzen (nicht angebotene werden abgelehnt)
  AUSWAHL=""
  for g in ${GERAETE//,/ }; do
    nr=""
    for i in "${!LISTE[@]}"; do [ "${LISTE[$i]%%$'\t'*}" = "$g" ] && nr=$((i+1)); done
    [ -n "$nr" ] || { echo "${R}$g ist nicht löschbar oder unbekannt.${N}"; ziel_schliessen; exit 1; }
    AUSWAHL="$AUSWAHL $nr"
  done
  echo "Ausgewählt: $GERAETE"
else
  [ -z "$JA" ] || { echo "--ja geht nur zusammen mit --geraete."; ziel_schliessen; exit 1; }
  read -rp "Nummern der zu löschenden Laufwerke (z.B. \"1 3\" oder \"alle\", leer = Abbruch): " AUSWAHL
fi
[ -n "$AUSWAHL" ] || { echo "Abgebrochen."; ziel_schliessen; exit 0; }
DEVS=(); SSD=""
if [ "$AUSWAHL" = alle ]; then AUSWAHL=$(seq 1 ${#LISTE[@]} | tr '\n' ' '); fi
for nr in $AUSWAHL; do
  [[ "$nr" =~ ^[0-9]+$ ]] && (( nr >= 1 && nr <= ${#LISTE[@]} )) || { echo "Ungültige Nummer: $nr"; ziel_schliessen; exit 1; }
  IFS=$'\t' read -r n _ r _ <<< "${LISTE[$((nr-1))]}"
  DEVS+=("$n"); [ "$r" = SSD ] && SSD=1
done
mapfile -t DEVS < <(printf '%s\n' "${DEVS[@]}" | sort -u)

for d in "${DEVS[@]}"; do
  if lsblk -no MOUNTPOINT "$d" | grep -q .; then
    echo "${R}$d (oder eine Partition davon) ist eingebunden.${N} Bitte erst aushängen (umount)."; ziel_schliessen; exit 1
  fi
done

echo
echo "${R}ACHTUNG: Folgende Laufwerke werden UNWIDERRUFLICH gelöscht:${N}"
for d in "${DEVS[@]}"; do echo "   $d  $(lsblk -dno SIZE,MODEL,SERIAL "$d")"; done
if [ -n "$SSD" ]; then
  echo
  echo "${Y}Hinweis zu SSDs/NVMe:${N} Wegen Wear-Leveling ist Überschreiben bei SSDs kein garantiert vollständiges"
  echo "Löschen. Zusätzlich empfohlen: NVMe  'nvme format -s1 /dev/nvmeXn1'  bzw. SATA-SSD  Secure Erase (hdparm)."
fi
if [ -n "${SSH_CONNECTION:-}" ] && [ -z "${TMUX:-}" ]; then
  echo
  echo "${Y}Hinweis:${N} Du bist per SSH verbunden. Bricht die Verbindung ab, bricht auch das Löschen ab."
  echo "Sicherer: erst 'tmux' starten und dann 'loeschen' darin ausführen."
fi
echo
if [ -n "$JA" ]; then
  echo "Bestätigung liegt vor (--ja)."
else
  read -rp "Zum Bestätigen LOESCHEN eingeben: " OK
  [ "$OK" = LOESCHEN ] || { echo "Abgebrochen."; ziel_schliessen; exit 0; }
fi

mkdir -p "$PROT"
echo
echo "${C}Löschen läuft …${N}  Fortschritt wird jede Minute angezeigt. Protokoll: $PROT"
nwipe --autonuke --nogui --method="$METHODE" --rounds="$RUNDEN" --verify=last \
      --PDFreportpath="$PROT" "${DEVS[@]}" > "$PROT/nwipe.log" 2>&1 &
NPID=$!
tail -n +1 -f --pid=$NPID "$PROT/nwipe.log" &
TPID=$!
while kill -0 $NPID 2>/dev/null; do
  sleep 60
  kill -USR1 $NPID 2>/dev/null   # nwipe schreibt dann den aktuellen Stand ins Log
done
wait $NPID; RC=$?
sleep 1; kill $TPID 2>/dev/null

echo
if [ $RC -eq 0 ]; then echo "${G}Löschen erfolgreich abgeschlossen.${N}"
else echo "${R}nwipe meldet Fehler (Rückgabewert $RC) – siehe $PROT/nwipe.log${N}"; fi
echo "Löschprotokolle:"
if compgen -G "$PROT/*.pdf" > /dev/null; then ls -1 "$PROT"/*.pdf | sed 's/^/   /'; else echo "   (keine PDF erzeugt)"; fi
ziel_abholhinweis "$PROT"
ziel_schliessen
exit $RC
EOF

# Befehl "belastung": Belastungstest mit Überwachung
cat > $INC/usr/local/bin/belastung <<'EOF'
#!/bin/bash
# Belastungstest: CPU + RAM (stress-ng mit Prüfung) und Laufwerke (nur lesend, fio),
# dabei Temperaturen, Speicherfehler (EDAC), iLO-Ereignisse (SEL) und Kernel-Meldungen überwachen.
# Aufruf: belastung [minuten] [usb|/ordner]      Standard: 30 Minuten, Protokoll nach /root/reports
export LC_ALL=C.UTF-8
C=$'\e[1;36m'; G=$'\e[1;32m'; Y=$'\e[1;33m'; R=$'\e[1;31m'; N=$'\e[0m'
[ "$(id -u)" = 0 ] || { echo "Bitte als root ausführen."; exit 1; }
# shellcheck source=/dev/null
. /usr/local/lib/toolbox/ziel.sh

MIN=30; ZIELARG=""
for a in "$@"; do
  case "$a" in
    -h|--help) echo "Aufruf: belastung [minuten] [usb|/ordner]   (Standard: 30 Minuten)"; exit 0 ;;
    *) if [[ "$a" =~ ^[0-9]+$ ]]; then MIN=$a; else ZIELARG=$a; fi ;;
  esac
done
(( MIN >= 1 )) || MIN=1
SEK=$((MIN * 60))

HOST=$(hostname); TS=$(date +%Y-%m-%d_%H%M)
SN=$(sed 's/ *$//; s/[^A-Za-z0-9_-]//g' /sys/class/dmi/id/product_serial 2>/dev/null)
NAME="belastung-${HOST}${SN:+-$SN}-$TS"
WORK=$(mktemp -d); LOG="$WORK/$NAME"; mkdir -p "$LOG"

modprobe ipmi_devintf 2>/dev/null; timeout 15 modprobe ipmi_si 2>/dev/null
IPMI=""; [ -e /dev/ipmi0 ] && command -v ipmitool >/dev/null && IPMI=1

edac_sum()  { local f s=0; for f in /sys/devices/system/edac/mc/mc*/"$1"; do [ -r "$f" ] && s=$((s + $(cat "$f"))); done; echo $s; }
sel_count() { if [ -n "$IPMI" ]; then ipmitool sel elist 2>/dev/null | wc -l; else echo 0; fi; }
cpu_temp()  { sensors -u 2>/dev/null | awk '/temp[0-9]+_input/ {v=$2+0; if (v>m) m=v} END {printf "%d", m}'; }
srv_temp()  { [ -n "$IPMI" ] || { echo 0; return; }
              ipmitool sdr type Temperature 2>/dev/null | awk -F'|' '/degrees C/ {gsub(/[^0-9.]/, "", $5); v=$5+0; if (v>m) m=v} END {printf "%d", m}'; }
luefter()   { [ -n "$IPMI" ] || { echo 0; return; }   # höchste Lüfterleistung in Prozent (iLO "DutyCycle")
              ipmitool sdr type Fan 2>/dev/null | awk -F'|' '/DutyCycle/ {x=$5; gsub(/,/, ".", x); gsub(/[^0-9.]/, "", x); v=x+0; if (v>m) m=v} END {printf "%d", m}'; }
drossel()   { cat /sys/devices/system/cpu/cpu*/thermal_throttle/*_throttle_count 2>/dev/null | awk '{s+=$1} END {print s+0}'; }
mmss()      { printf '%02d:%02d' $(($1 / 60)) $(($1 % 60)); }

# ---------- Ausgangswerte ----------
CE0=$(edac_sum ce_count); UE0=$(edac_sum ue_count); SEL0=$(sel_count); DM0=$(dmesg | wc -l)
mapfile -t LISTE < <(laufwerke)
NPROC=$(nproc); VMW=$(( NPROC / 8 )); (( VMW < 1 )) && VMW=1; (( VMW > 4 )) && VMW=4

echo
echo "${C}BELASTUNGSTEST${N}  –  Dauer: $MIN Minuten  ·  $NPROC Threads  ·  ${#LISTE[@]} Laufwerk(e) lesend"
echo "Abbrechen mit Strg+C. Laufwerke werden nur gelesen, es werden keine Daten verändert."
echo

PIDS=()
ABGEBROCHEN=""
aufraeumen() { ABGEBROCHEN=1; for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null; done; }
trap aufraeumen INT TERM

stress-ng --cpu 0 --vm "$VMW" --vm-bytes "$((50 / VMW))%" --verify --timeout "${SEK}s" \
          --metrics-brief --log-file "$LOG/stress-ng.txt" > /dev/null 2>&1 &
SPID=$!; PIDS+=("$SPID")
declare -A FIOPID
for z in "${LISTE[@]}"; do
  dev=${z%%$'\t'*}
  fio --name=lesetest --filename="$dev" --readonly --rw=randread --bs=64k --iodepth=16 \
      --ioengine=libaio --direct=1 --time_based --runtime="$SEK" \
      --output="$LOG/fio-$(basename "$dev").txt" > /dev/null 2>&1 &
  FIOPID[$dev]=$!; PIDS+=("$!")
done

# ---------- Überwachen ----------
echo "zeit;cpu_max_c;server_max_c;luefter_max_prozent" > "$LOG/temperaturen.csv"
MAXC=0; MAXS=0; MAXL=0; DR0=$(drossel); START=$(date +%s)
while kill -0 "$SPID" 2>/dev/null; do
  T=$(( $(date +%s) - START ))
  c=$(cpu_temp); s=$(srv_temp); l=$(luefter)
  (( c > MAXC )) && MAXC=$c; (( s > MAXS )) && MAXS=$s; (( l > MAXL )) && MAXL=$l
  echo "$(mmss $T);$c;$s;$l" >> "$LOG/temperaturen.csv"
  printf '\r  %s / %s   CPU %3d°C (max %3d°C)   Server %3d°C (max %3d°C)   Lüfter %3d%%   ' \
         "$(mmss $T)" "$(mmss $SEK)" "$c" "$MAXC" "$s" "$MAXS" "$l"
  sleep 15 & wait $! 2>/dev/null   # so unterbricht Strg+C sofort
  [ -n "$ABGEBROCHEN" ] && break
done
echo

wait "$SPID"; SRC=$?
FIOFEHLER=()
for dev in "${!FIOPID[@]}"; do
  wait "${FIOPID[$dev]}"; rc=$?
  if [ -z "$ABGEBROCHEN" ] && { [ $rc -ne 0 ] || grep -qE 'err= *[1-9]' "$LOG/fio-$(basename "$dev").txt"; }; then FIOFEHLER+=("$dev"); fi
done
trap - INT TERM

# ---------- Auswerten ----------
CE=$(( $(edac_sum ce_count) - CE0 )); UE=$(( $(edac_sum ue_count) - UE0 ))
SELNEU=$(( $(sel_count) - SEL0 ))
[ -n "$IPMI" ] && [ "$SELNEU" -gt 0 ] && ipmitool sel elist 2>/dev/null | tail -n "$SELNEU" > "$LOG/ilo-ereignisse-neu.txt"
dmesg | tail -n +"$((DM0 + 1))" | grep -iE 'mce|machine check|hardware error|edac|i/o error|blk_update_request|critical temperature|thermal|throttl' > "$LOG/kernel-meldungen.txt"

FEHLER=(); WARN=()
[ -n "$ABGEBROCHEN" ] && FEHLER+=("Test wurde abgebrochen")
[ -z "$ABGEBROCHEN" ] && [ "$SRC" -ne 0 ] && FEHLER+=("stress-ng meldet Fehler (Rückgabewert $SRC, siehe stress-ng.txt)")
for d in "${FIOFEHLER[@]}"; do FEHLER+=("Lesefehler auf $d (siehe fio-$(basename "$d").txt)"); done
(( UE > 0 )) && FEHLER+=("$UE nicht korrigierbare Speicherfehler (EDAC)")
(( CE > 0 )) && WARN+=("$CE korrigierbare Speicherfehler (EDAC) – RAM-Modul beobachten")
grep -qiE 'mce|machine check|hardware error|i/o error|blk_update_request' "$LOG/kernel-meldungen.txt" && FEHLER+=("Hardware-Fehler im Kernel-Log (siehe kernel-meldungen.txt)")
grep -qiE 'critical temperature|throttl' "$LOG/kernel-meldungen.txt" && WARN+=("Überhitzung/Drosselung im Kernel-Log")
(( SELNEU > 0 )) && WARN+=("$SELNEU neue Einträge im iLO-Ereignisprotokoll (siehe ilo-ereignisse-neu.txt)")
(( MAXC >= 95 )) && WARN+=("CPU-Temperatur erreichte $MAXC °C – Lüfter, Kühlkörper und Luftführung prüfen")
DR=$(( $(drossel) - DR0 ))
(( DR > 0 )) && WARN+=("CPU wurde $DR-mal wegen Temperatur gedrosselt")
if [ -n "$IPMI" ]; then
  # Lüfter-Ereignisse der letzten 24 Stunden aus dem iLO-Protokoll (auch vor dem Test)
  ipmitool sel elist 2>/dev/null | grep -i 'fan' | tail -n 50 > "$LOG/ilo-luefter-ereignisse.txt"
  # Datum je nach Locale als TT.MM.JJJJ, MM/TT/JJJJ oder MM/TT/JJ
  TAGE=""
  for t in today yesterday; do for fmt in %d.%m.%Y %m/%d/%Y %m/%d/%y; do TAGE="$TAGE|$(date -d "$t" +"$fmt")"; done; done
  LF=$(grep -E "\| *(${TAGE#|}) *\|" "$LOG/ilo-luefter-ereignisse.txt" | grep -ciE 'non-recoverable|critical|redundancy lost|failed')
  (( LF > 0 )) && WARN+=("$LF Lüfter-Störungen im iLO-Protokoll (heute/gestern) – siehe ilo-luefter-ereignisse.txt")
fi

{
  echo "Belastungstest $NAME"
  echo "Dauer: $MIN Minuten · Threads: $NPROC · Laufwerke (lesend): ${#LISTE[@]}"
  grad() { if [ "$1" -gt 0 ]; then echo "$1 °C"; else echo "nicht messbar"; fi; }
  echo "Max. Temperatur CPU: $(grad "$MAXC") · Server-Sensoren: $(grad "$MAXS")$( (( MAXL > 0 )) && echo " · Lüfter max. $MAXL %")"
  echo "Speicherfehler korrigierbar: $CE · nicht korrigierbar: $UE · neue iLO-Ereignisse: $SELNEU"
  echo
  if [ ${#FEHLER[@]} -eq 0 ]; then echo "ERGEBNIS: BESTANDEN"; else echo "ERGEBNIS: FEHLER"; fi
  for f in "${FEHLER[@]}"; do echo "  FEHLER:   $f"; done
  for w in "${WARN[@]}";   do echo "  WARNUNG:  $w"; done
} > "$LOG/zusammenfassung.txt"

echo
if [ ${#FEHLER[@]} -eq 0 ]; then
  echo "${G}╔══════════════════════════════╗${N}"
  echo "${G}║   ERGEBNIS:  BESTANDEN       ║${N}"
  echo "${G}╚══════════════════════════════╝${N}"
else
  echo "${R}╔══════════════════════════════╗${N}"
  echo "${R}║   ERGEBNIS:  FEHLER          ║${N}"
  echo "${R}╚══════════════════════════════╝${N}"
fi
tail -n +3 "$LOG/zusammenfassung.txt" | grep -v '^ERGEBNIS' | sed -e "s/FEHLER:/${R}FEHLER:${N}/" -e "s/WARNUNG:/${Y}WARNUNG:${N}/"

ziel_oeffnen "$ZIELARG" || exit 1
cp -r "$LOG" "$ZIEL/"
echo
echo "Protokoll: $ZIEL/$NAME/"
ziel_abholhinweis "$ZIEL/$NAME"
ziel_schliessen
rm -rf "$WORK"
[ ${#FEHLER[@]} -eq 0 ]
EOF

# Befehl "ilo": iLO lokal verwalten – ohne iLO-Passwort (hponcfg/ipmitool über die Host-Schnittstelle)
cat > $INC/usr/local/bin/ilo <<'EOF'
#!/bin/bash
# iLO lokal verwalten. Lokal über hponcfg wird KEIN iLO-Passwort benötigt (root auf dem Server genügt).
# Aufruf: ilo [status|passwort BENUTZER|benutzer NAME|ip IP/MASKE GATEWAY [DNS]|dhcp|neustart|log [N]] [--ja]
# Neue Passwörter: Abfrage oder Umgebungsvariable ILO_NEUES_PASSWORT (für das Web-Panel).
export LC_ALL=C.UTF-8
C=$'\e[1;36m'; G=$'\e[1;32m'; R=$'\e[1;31m'; N=$'\e[0m'
[ "$(id -u)" = 0 ] || { echo "Bitte als root ausführen."; exit 1; }

JA=""; ARGS=()
for a in "$@"; do if [ "$a" = --ja ]; then JA=1; else ARGS+=("$a"); fi; done
set -- "${ARGS[@]}"

hilfe() {
  cat <<TXT
Aufruf: ilo [Befehl] [--ja]

  status                       iLO-Firmware, Netzwerk und Benutzer anzeigen (Standard)
  passwort BENUTZER            Passwort eines iLO-Benutzers neu setzen (z.B. Administrator)
  benutzer NAME                neuen iLO-Benutzer mit Administratorrechten anlegen
  ip IP/MASKE GATEWAY [DNS]    feste iLO-IP setzen, z.B.: ilo ip 192.168.1.20/24 192.168.1.1
  dhcp                         iLO-IP per DHCP beziehen
  neustart                     iLO neu starten (der Server läuft weiter)
  log [N]                      die letzten N Einträge des Ereignisprotokolls (Standard 30)

  --ja                         ohne Rückfrage ausführen
Änderungen laufen lokal über hponcfg und brauchen kein iLO-Passwort.
TXT
}

ipmi_laden() { modprobe ipmi_devintf 2>/dev/null; timeout 15 modprobe ipmi_si 2>/dev/null; [ -e /dev/ipmi0 ]; }
kanal() { local k; k=$(grep -o 'IPMI-Kanal [0-9]*' /run/live-info/bmc 2>/dev/null | grep -o '[0-9]*$'); echo "${k:-2}"; }
xml() { local s="$1"; s=${s//&/&amp;}; s=${s//</&lt;}; s=${s//>/&gt;}; s=${s//\"/&quot;}; printf '%s' "$s"; }
ribcl() {
  command -v hponcfg >/dev/null || { echo "${R}hponcfg ist nicht installiert (kein HPE-Server oder HPE-Tools abgeschaltet).${N}"; return 1; }
  local f rc; f=$(mktemp); chmod 600 "$f"
  printf '<RIBCL VERSION="2.0">\n<LOGIN USER_LOGIN="lokal" PASSWORD="lokal">\n%s\n</LOGIN>\n</RIBCL>\n' "$1" > "$f"
  hponcfg -f "$f"; rc=$?
  rm -f "$f"; return $rc
}
bestaetigen() { [ -n "$JA" ] && return 0; local a; read -rp "$1 Fortfahren? [j/N] " a; [[ "$a" =~ ^[jJyY]$ ]]; }
passwort_holen() {
  if [ -n "${ILO_NEUES_PASSWORT:-}" ]; then PW=$ILO_NEUES_PASSWORT
  else
    local pw2; read -rsp "Neues iLO-Passwort: " PW; echo; read -rsp "Wiederholen: " pw2; echo
    [ "$PW" = "$pw2" ] || { echo "Passwörter sind ungleich."; exit 1; }
  fi
  [ ${#PW} -ge 8 ] || { echo "Das iLO-Passwort muss mindestens 8 Zeichen haben."; exit 1; }
}
maske() { local b=$1 m="" i; for i in 1 2 3 4; do if (( b >= 8 )); then m+="255"; b=$((b - 8)); else m+="$((256 - 2 ** (8 - b)))"; b=0; fi; [ $i -lt 4 ] && m+="."; done; echo "$m"; }
ip_ok() { [[ "$1" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; }
name_ok() { [[ "$1" =~ ^[A-Za-z0-9._-]{1,39}$ ]] || { echo "Ungültiger Benutzername (erlaubt: A-Z a-z 0-9 . _ -, max. 39 Zeichen)."; exit 1; }; }

case "${1:-status}" in
  status)
    echo; echo "${C}iLO-STATUS${N}"
    if ! ipmi_laden; then echo "Keine IPMI-Schnittstelle gefunden – vermutlich kein iLO/BMC vorhanden."; exit 1; fi
    K=$(kanal)
    ipmitool mc info 2>/dev/null | grep -E 'Manufacturer Name|Product Name|Firmware Revision' | sed 's/^/  /'
    echo; echo "${C}Netzwerk (IPMI-Kanal $K)${N}"
    ipmitool lan print "$K" 2>/dev/null | grep -E '^(IP Address Source|IP Address|Subnet Mask|MAC Address|Default Gateway IP)' | sed 's/^/  /'
    echo; echo "${C}Benutzer${N}"
    ipmitool user list "$K" 2>/dev/null | awk 'NR==1 || $2 != "" && $2 !~ /^(true|false)$/' | sed 's/^/  /'
    echo; echo "Ändern: ilo passwort BENUTZER · ilo benutzer NAME · ilo ip … · ilo dhcp · ilo neustart  (ilo --help)"
    ;;
  passwort)
    U="${2:-}"; [ -n "$U" ] || { echo "Aufruf: ilo passwort BENUTZER"; exit 1; }; name_ok "$U"
    passwort_holen
    bestaetigen "Das Passwort des iLO-Benutzers '$U' wird geändert." || { echo "Abgebrochen."; exit 0; }
    ribcl "<USER_INFO MODE=\"write\"><MOD_USER USER_LOGIN=\"$(xml "$U")\"><PASSWORD value=\"$(xml "$PW")\"/></MOD_USER></USER_INFO>" \
      && echo "${G}Passwort für '$U' gesetzt.${N}"
    ;;
  benutzer)
    U="${2:-}"; [ -n "$U" ] || { echo "Aufruf: ilo benutzer NAME"; exit 1; }; name_ok "$U"
    passwort_holen
    bestaetigen "Neuer iLO-Benutzer '$U' mit Administratorrechten wird angelegt." || { echo "Abgebrochen."; exit 0; }
    ribcl "<USER_INFO MODE=\"write\"><ADD_USER USER_NAME=\"$(xml "$U")\" USER_LOGIN=\"$(xml "$U")\" PASSWORD=\"$(xml "$PW")\"><ADMIN_PRIV value=\"Y\"/><REMOTE_CONS_PRIV value=\"Y\"/><RESET_SERVER_PRIV value=\"Y\"/><VIRTUAL_MEDIA_PRIV value=\"Y\"/><CONFIG_ILO_PRIV value=\"Y\"/></ADD_USER></USER_INFO>" \
      && echo "${G}Benutzer '$U' angelegt.${N}"
    ;;
  ip)
    CIDR="${2:-}"; GW="${3:-}"; DNS="${4:-}"
    [[ "$CIDR" =~ ^(([0-9]{1,3}\.){3}[0-9]{1,3})/([0-9]{1,2})$ ]] && ip_ok "$GW" || { echo "Aufruf: ilo ip IP/MASKE GATEWAY [DNS]   z.B. ilo ip 192.168.1.20/24 192.168.1.1"; exit 1; }
    IP=${BASH_REMATCH[1]}; MASKE=$(maske "${BASH_REMATCH[3]}")
    [ -z "$DNS" ] || ip_ok "$DNS" || { echo "Ungültiger DNS-Server: $DNS"; exit 1; }
    bestaetigen "iLO bekommt die feste IP $IP / $MASKE, Gateway $GW${DNS:+, DNS $DNS}. Das iLO startet dabei neu." || { echo "Abgebrochen."; exit 0; }
    D=""; [ -n "$DNS" ] && D="<PRIM_DNS_SERVER value=\"$DNS\"/>"
    ribcl "<RIB_INFO MODE=\"write\"><MOD_NETWORK_SETTINGS><DHCP_ENABLE value=\"N\"/><DHCP_GATEWAY value=\"N\"/><DHCP_DNS_SERVER value=\"N\"/><DHCP_STATIC_ROUTE value=\"N\"/><DHCP_WINS_SERVER value=\"N\"/><IP_ADDRESS value=\"$IP\"/><SUBNET_MASK value=\"$MASKE\"/><GATEWAY_IP_ADDRESS value=\"$GW\"/>$D</MOD_NETWORK_SETTINGS></RIB_INFO>" \
      && echo "${G}iLO-Netzwerk gesetzt. Das iLO ist in etwa einer Minute unter https://$IP erreichbar.${N}"
    rm -f /run/live-info/bmc; systemctl restart live-bmc-detect 2>/dev/null &
    ;;
  dhcp)
    bestaetigen "iLO bezieht seine IP künftig per DHCP. Das iLO startet dabei neu." || { echo "Abgebrochen."; exit 0; }
    ribcl "<RIB_INFO MODE=\"write\"><MOD_NETWORK_SETTINGS><DHCP_ENABLE value=\"Y\"/><DHCP_GATEWAY value=\"Y\"/><DHCP_DNS_SERVER value=\"Y\"/></MOD_NETWORK_SETTINGS></RIB_INFO>" \
      && echo "${G}iLO auf DHCP umgestellt.${N} Die neue Adresse zeigt 'ilo' in etwa einer Minute."
    rm -f /run/live-info/bmc; systemctl restart live-bmc-detect 2>/dev/null &
    ;;
  neustart)
    bestaetigen "Das iLO wird neu gestartet (der Server selbst läuft weiter)." || { echo "Abgebrochen."; exit 0; }
    ribcl '<RIB_INFO MODE="write"><RESET_RIB/></RIB_INFO>' && echo "${G}iLO-Neustart ausgelöst.${N}"
    ;;
  log)
    ipmi_laden || { echo "Keine IPMI-Schnittstelle gefunden."; exit 1; }
    ipmitool sel elist 2>/dev/null | tail -n "${2:-30}"
    ;;
  -h|--help|hilfe) hilfe ;;
  *) echo "Unbekannter Befehl: $1"; hilfe; exit 1 ;;
esac
EOF

# Befehl "teilen": Berichte im Browser abholen
cat > $INC/usr/local/bin/teilen <<'EOF'
#!/bin/bash
# Berichte aus /root/reports im Browser bereitstellen.
# Läuft das Web-Panel, steht dort der Reiter "Berichte" (mit Anmeldung).
# Sonst startet ein einfacher Webserver ohne Anmeldung, bis Strg+C gedrückt wird.
export LC_ALL=C.UTF-8
Y=$'\e[1;33m'; G=$'\e[1;32m'; N=$'\e[0m'
IP=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}')
IP=${IP:-<IP-Adresse>}
mkdir -p /root/reports
if systemctl is-active -q toolbox-panel 2>/dev/null; then
  PP=$(. /etc/live-info/panel.conf 2>/dev/null; echo "${WEBPANEL_PORT:-443}"); [ "$PP" = 443 ] && PP="" || PP=":$PP"
  echo "${G}Das Web-Panel läuft:${N} https://$IP$PP  → Reiter 'Berichte' (Anmeldung als root)"
  exit 0
fi
PORT=${1:-8080}
echo "${Y}Achtung:${N} /root/reports ist jetzt OHNE Anmeldung und unverschlüsselt erreichbar:"
echo "   http://$IP:$PORT"
echo "Beenden mit Strg+C."
exec python3 -m http.server "$PORT" --directory /root/reports
EOF

# Fallback: feste IP setzen, wenn DHCP nicht antwortet
cat > $INC/usr/local/sbin/live-fallback-ip <<'EOF'
#!/bin/bash
. /etc/live-info/fallback.conf 2>/dev/null || exit 0
[ -n "$FALLBACK_IP" ] || exit 0
has_ip() { ip -4 -o addr show scope global | grep -q .; }
for ((i = 0; i < ${FALLBACK_WAIT:-30}; i++)); do has_ip && exit 0; sleep 1; done
has_ip && exit 0
# bevorzugt die erste Karte mit Kabel, sonst die erste physische Karte
IF=""
for d in /sys/class/net/*; do
  [ -e "$d/device" ] || continue
  n=${d##*/}; [ -z "$IF" ] && IF=$n
  if [ "$(cat "$d/carrier" 2>/dev/null)" = 1 ]; then IF=$n; break; fi
done
[ -n "$IF" ] || exit 0
mkdir -p /run/systemd/network /run/live-info
{
  echo "[Match]"
  echo "Name=$IF"
  echo
  echo "[Network]"
  echo "DHCP=yes"
  echo "Address=$FALLBACK_IP"
  if [ -n "$FALLBACK_GW" ];  then echo "Gateway=$FALLBACK_GW"; fi
  if [ -n "$FALLBACK_DNS" ]; then echo "DNS=$FALLBACK_DNS"; fi
} > /run/systemd/network/10-fallback.network
networkctl reload
networkctl reconfigure "$IF"
echo "$IF $FALLBACK_IP" > /run/live-info/fallback-active
EOF

cat > $INC/etc/systemd/system/live-fallback-ip.service <<'EOF'
[Unit]
Description=Feste Fallback-IP setzen, wenn DHCP nicht antwortet
After=systemd-networkd.service
Wants=systemd-networkd.service

[Service]
Type=simple
ExecStart=/usr/local/sbin/live-fallback-ip

[Install]
WantedBy=multi-user.target
EOF

# iLO/BMC-Adresse einmal beim Start ermitteln (läuft im Hintergrund)
cat > $INC/usr/local/sbin/live-bmc-detect <<'EOF'
#!/bin/sh
mkdir -p /run/live-info
modprobe ipmi_devintf 2>/dev/null
timeout 15 modprobe ipmi_si 2>/dev/null
if [ ! -e /dev/ipmi0 ]; then echo "nicht vorhanden" > /run/live-info/bmc; exit 0; fi
for ch in 1 2 3 8; do
  ip=$(timeout 5 ipmitool lan print $ch 2>/dev/null | awk -F' *: ' '$1=="IP Address"{print $2}')
  if [ -n "$ip" ] && [ "$ip" != "0.0.0.0" ]; then echo "$ip  (IPMI-Kanal $ch)" > /run/live-info/bmc; exit 0; fi
done
echo "vorhanden, aber keine IP konfiguriert" > /run/live-info/bmc
EOF

cat > $INC/etc/systemd/system/live-bmc-detect.service <<'EOF'
[Unit]
Description=iLO/BMC-Adresse ermitteln

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/live-bmc-detect

[Install]
WantedBy=multi-user.target
EOF

# Übersicht automatisch beim Login zeigen (Konsole und SSH)
cat > $INC/etc/profile.d/zz-live-info.sh <<'EOF'
case $- in *i*) ;; *) return 0 ;; esac
if [ "$(id -u)" = 0 ] && [ -z "$LIVE_INFO_SHOWN" ]; then
  export LIVE_INFO_SHOWN=1
  [ "$(tty)" = /dev/tty1 ] && clear
  /usr/local/bin/info
fi
EOF

# Login-Hinweis auf den anderen Konsolen (Alt+F2 ... F6)
cat > $INC/etc/issue <<'EOF'

  Portable HPE Toolbox  ·  \n  ·  IP: \4
  Login: root

EOF

# ---------- Hook 1: Passwort, Dienste ----------
cat > config/hooks/live/0100-setup.hook.chroot <<EOF
#!/bin/sh
set -e
echo 'root:${ROOT_HASH}' | chpasswd -e
if [ -f /root/.ssh/authorized_keys ]; then chmod 700 /root/.ssh; chmod 600 /root/.ssh/authorized_keys; fi
rm -f /etc/ssh/ssh_host_*
chmod 755 /usr/local/bin/* /usr/local/sbin/*
chmod 644 /usr/local/lib/toolbox/*
if [ -f /etc/live-info/root-password ]; then chmod 600 /etc/live-info/root-password; fi
rm -f /etc/update-motd.d/10-uname
systemctl enable systemd-networkd systemd-resolved systemd-timesyncd ssh ssh-hostkeys lldpd live-bmc-detect live-fallback-ip
if [ "${WEBPANEL}" = yes ]; then systemctl enable toolbox-panel; fi
systemctl disable networking 2>/dev/null || true   # DHCP macht systemd-networkd
EOF

# ---------- Hook 2: HPE-Tools (Fehler brechen den Bau nicht ab) ----------
cat > config/hooks/live/0200-hpe.hook.chroot <<EOF
#!/bin/sh
[ "${HPE_TOOLS}" = "yes" ] || exit 0
BASE=https://downloads.linux.hpe.com/SDR
REPO=\$BASE/repo/mcp
DIST=""
for d in ${DISTRIBUTION} bookworm; do
  if curl -fsI "\$REPO/dists/\$d/current/Release" >/dev/null 2>&1; then DIST=\$d; break; fi
done
if [ -z "\$DIST" ]; then echo "WARNUNG: HPE-Repo nicht erreichbar, HPE-Tools übersprungen."; exit 0; fi
TMP=\$(mktemp -d)
for k in hpePublicKey2048_key1.pub hpePublicKey2048_key2.pub hpPublicKey2048_key1.pub; do
  curl -fsSL "\$BASE/\$k" -o "\$TMP/\$k" 2>/dev/null && gpg --dearmor < "\$TMP/\$k" >> /usr/share/keyrings/hpe-mcp.gpg || true
done
rm -rf "\$TMP"
echo "deb [signed-by=/usr/share/keyrings/hpe-mcp.gpg] \$REPO \$DIST/current non-free" > /etc/apt/sources.list.d/hpe-mcp.list
apt-get update || true
for p in ssacli ssaducli hponcfg; do
  apt-get install -y \$p || echo "WARNUNG: HPE-Paket \$p nicht installiert."
done
# storcli/storcli2: Das Installationsskript der HPE-Pakete ist fehlerhaft (rm ohne -f bricht ab).
# Die Pakete enthalten nur fertige Programme unter /opt/MegaRAID – daher direkt entpacken.
DL=\$(mktemp -d)
for p in storcli storcli2; do
  if (cd "\$DL" && apt-get download \$p) && dpkg-deb -x "\$DL"/\${p}_*.deb /; then
    echo "HPE-Paket \$p entpackt."
  else
    echo "WARNUNG: HPE-Paket \$p nicht installiert."
  fi
done
rm -rf "\$DL"
# Falls ein HPE-Paket trotzdem halb installiert ist: entfernen, damit der weitere Bau nicht scheitert
for p in \$(dpkg -l | awk '/^.[^i] / && \$2 ~ /^(ssacli|ssaducli|hponcfg|storcli2?)\$/ {print \$2}'); do
  echo "WARNUNG: entferne halb installiertes Paket \$p"
  dpkg --remove --force-remove-reinstreq \$p || true
done
# StorCLI (HPE MR-Controller) in den Suchpfad legen
[ -x /opt/MegaRAID/storcli/storcli64 ] && ln -sf /opt/MegaRAID/storcli/storcli64 /usr/local/sbin/storcli64
[ -x /opt/MegaRAID/storcli2/storcli2 ] && ln -sf /opt/MegaRAID/storcli2/storcli2 /usr/local/sbin/storcli2
# Repo wieder entfernen, damit apt im Live-System nicht hängt, falls offline
rm -f /etc/apt/sources.list.d/hpe-mcp.list
apt-get update || true
exit 0
EOF

# ---------- Hook 3: eigene .deb-Dateien ----------
cat > config/hooks/live/0300-extra-debs.hook.chroot <<'EOF'
#!/bin/sh
[ -d /opt/extra-debs ] || exit 0
for f in /opt/extra-debs/*.deb; do
  apt-get install -y "$f" || echo "WARNUNG: $f nicht installiert."
done
rm -rf /opt/extra-debs
exit 0
EOF

chmod +x config/hooks/live/*.hook.chroot

# ---------- Bauen ----------
echo ">>> ISO wird gebaut (dauert 20–40 Minuten) ..."
if ! lb build 2>&1 | tee build.log; then
  echo; echo "FEHLER beim Bauen – die letzten Zeilen:"; tail -n 25 build.log; exit 1
fi

LBISO="$(ls -1 "$BUILD_DIR"/*.iso 2>/dev/null | head -n1 || true)"
[ -n "$LBISO" ] || { echo; echo "Kein ISO erzeugt – siehe $BUILD_DIR/build.log"; tail -n 25 build.log; exit 1; }
ISO="$BUILD_DIR/it-tools-${HOSTNAME_LIVE}-$(date +%Y-%m-%d).iso"
mv "$LBISO" "$ISO"
chmod 644 "$ISO"
echo; echo "Fertig: $ISO ($(du -h "$ISO" | cut -f1))"
grep -h "WARNUNG:" build.log | sort -u || true

# ---------- Fertige ISO kopieren ----------
if [ -n "$OUTPUT_DIR" ]; then
  mkdir -p "$OUTPUT_DIR"
  cp "$ISO" "$OUTPUT_DIR/" && echo "Kopiert nach: $OUTPUT_DIR/$(basename "$ISO")"
elif [ "$COPY_TO_WINDOWS" = "yes" ] && grep -qi microsoft /proc/version; then
  WINPROFILE="$(cd /mnt/c && /mnt/c/Windows/System32/cmd.exe /c 'echo %USERPROFILE%' 2>/dev/null | tr -d '\r' || true)"
  if [ -n "$WINPROFILE" ] && TARGET="$(wslpath -u "$WINPROFILE")/Downloads" && [ -d "$TARGET" ]; then
    cp "$ISO" "$TARGET/" && echo "Kopiert nach Windows: $WINPROFILE\\Downloads\\$(basename "$ISO")"
  else
    echo "Automatisches Kopieren nicht möglich. Im Windows-Explorer öffnen:"
    echo "  \\\\wsl.localhost\\${WSL_DISTRO_NAME:-Debian}$(echo "$BUILD_DIR" | tr '/' '\\')"
  fi
fi
