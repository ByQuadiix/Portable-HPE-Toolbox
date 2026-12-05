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
openssh-server openssh-client systemd-resolved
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
[ -s /root/.ssh/authorized_keys ] && row "SSH-Keys" "$(grep -c . /root/.ssh/authorized_keys) Key(s) hinterlegt"

section "NETZWERK"
row "Hostname" "$HOST${DOMAIN:+  (Domain: $DOMAIN)}"
if [ -n "$MAINCIDR" ] && [ -n "$FALLBACK" ]; then row "IP-Adresse" "$MAINCIDR  über $GWDEV$FALLBACK" "$Y"
elif [ -n "$MAINCIDR" ]; then row "IP-Adresse" "$MAINCIDR  über $GWDEV" "$G"
elif [ -n "$FALLBACK" ]; then row "IP-Adresse" "$(cut -d' ' -f2 /run/live-info/fallback-active)  über $(cut -d' ' -f1 /run/live-info/fallback-active)$FALLBACK" "$Y"
else row "IP-Adresse" "keine – kein DHCP-Server oder kein Kabel?" "$R"; fi
row "Gateway" "${GW:--}"
row "DNS-Server" "${DNS:--}"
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
lspci 2>/dev/null | grep -iE 'raid bus|serial attached scsi|smart array|megaraid' \
  | sed -E 's/^[^ ]+ [^:]+: //; s/ \(rev [0-9a-f]+\)//; s/Hewlett-Packard Company/HPE/' | head -3 | while read -r ctl; do row "RAID/SAS" "$ctl"; done
if [ -s /run/live-info/bmc ]; then row "iLO / BMC" "$(cat /run/live-info/bmc)"; else row "iLO / BMC" "wird ermittelt … (später: info)" "$D"; fi
mapfile -t DISKS < <(lsblk -dn -e 1,7,11 -o NAME,SIZE,MODEL 2>/dev/null | grep -v '^zram')
for i in "${!DISKS[@]}"; do
  (( i >= 4 )) && { row "" "+ $(( ${#DISKS[@]} - 4 )) weitere Laufwerke  →  lsblk" "$D"; break; }
  read -r dn ds dm <<< "${DISKS[$i]}"
  row "Disk $dn" "$(printf '%-8s %s' "$ds" "$dm")"
done

section "HILFE"
row "Befehle" "info = Übersicht  ·  hilfe = Tools  ·  report = Diagnose" "$T"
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
  ${Y}Diagnose${N}      report        ZIP mit RAID-, SMART-, iLO- und Systemdaten nach /root/reports
                report usb    dasselbe direkt auf einen eingesteckten USB-Stick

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
C=$'\e[1;36m'; G=$'\e[1;32m'; Y=$'\e[1;33m'; R=$'\e[1;31m'; N=$'\e[0m'
[ "$(id -u)" = 0 ] || { echo "Bitte als root ausführen."; exit 1; }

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
smartctl --scan-open 2>/dev/null | while read -r dev _ typ _; do
  [ -n "$dev" ] || continue
  run "storage/smart-$(basename "$dev")-${typ//[^A-Za-z0-9]/_}.txt" smartctl -x "$dev" -d "$typ"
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
ZIEL="${1:-/root/reports}"; UMOUNT=""
if [ "$ZIEL" = "usb" ]; then
  LIVE=$(findmnt -no SOURCE /run/live/medium 2>/dev/null); LIVEDISK=""
  [ -n "$LIVE" ] && LIVEDISK=$(lsblk -no PKNAME "$LIVE" 2>/dev/null | head -1)
  [ -z "$LIVEDISK" ] && [ -n "$LIVE" ] && LIVEDISK=$(basename "$LIVE")
  PART=""
  while read -r disk tran; do
    [ "$tran" = usb ] || continue
    [ "$(basename "$disk")" = "$LIVEDISK" ] && continue
    PART=$(lsblk -rpno NAME,FSTYPE "$disk" | awk '$2 ~ /^(vfat|exfat|ntfs|ext4)$/ {print $1; exit}')
    [ -n "$PART" ] && break
  done < <(lsblk -dpno NAME,TRAN)
  [ -n "$PART" ] || { echo; echo "${R}Kein beschreibbarer USB-Stick gefunden.${N} Bericht wird stattdessen in /root/reports gespeichert."; ZIEL=/root/reports; }
  if [ -n "$PART" ]; then
    MP=$(findmnt -no TARGET "$PART" 2>/dev/null | head -1)
    if [ -z "$MP" ]; then
      MP=/mnt/report-usb; mkdir -p "$MP"
      mount "$PART" "$MP" || { echo "${R}USB-Stick $PART ließ sich nicht einbinden.${N}"; exit 1; }
      UMOUNT=$MP
    fi
    ZIEL="$MP"
  fi
fi
mkdir -p "$ZIEL" && cp "$ZIP" "$ZIEL/" && sync
GROESSE=$(du -h "$ZIEL/$NAME.zip" | cut -f1)
[ -n "$UMOUNT" ] && umount "$UMOUNT"

echo
echo "${G}Fertig:${N} $ZIEL/$NAME.zip  ($GROESSE)"
[ -n "$UMOUNT" ] && echo "Der USB-Stick wurde ausgehängt und kann abgezogen werden."
IP=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}')
if [ -z "$UMOUNT" ] && [ -n "$IP" ]; then
  echo "Abholen per SCP (z.B. aus Windows-PowerShell):"
  echo "  scp root@$IP:$ZIEL/$NAME.zip ."
fi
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
chmod 755 /usr/local/bin/info /usr/local/bin/hilfe /usr/local/bin/report /usr/local/sbin/live-bmc-detect /usr/local/sbin/live-fallback-ip
if [ -f /etc/live-info/root-password ]; then chmod 600 /etc/live-info/root-password; fi
rm -f /etc/update-motd.d/10-uname
systemctl enable systemd-networkd systemd-resolved ssh ssh-hostkeys lldpd live-bmc-detect live-fallback-ip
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
