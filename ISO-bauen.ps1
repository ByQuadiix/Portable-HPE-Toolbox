# ============================================================================
#  IT-Tools Live-ISO bauen – vollautomatisch über WSL + Debian
#
#  Bedienung:
#    1. Einstellungen hier unten anpassen und speichern
#    2. Eigene .deb-Dateien (storcli, perccli, ilorest ...) in den Ordner "extra-debs" legen
#    3. ISO-bauen.cmd doppelklicken
#  Die fertige ISO liegt danach im Ordner "ausgabe".
# ============================================================================

# ============================== EINSTELLUNGEN ===============================
$Hostname          = "meinserver"        # fester Hostname des Live-Systems
$RootPasswort      = "BitteAendern!"     # Root-Passwort (Konsole und SSH)
$PasswortAnzeigen  = $true               # Passwort in der Start-Übersicht zeigen (steht dann im Klartext in der ISO)
$SshPasswortLogin  = $true               # $false = SSH nur mit Key
$SshPublicKey      = ""                  # optional, z.B. "C:\Users\Max\.ssh\id_ed25519.pub"
$DnsServer         = ""                  # leer = DNS vom DHCP, sonst z.B. "192.168.1.1"
$HpeTools          = $true               # HPE ssacli / ssaducli / hponcfg einbauen
$ZusatzPakete      = ""                  # weitere Debian-Pakete, z.B. "zfsutils-linux sysstat"
$Tastatur          = "de"
$Sprache           = "de_DE.UTF-8"
$Zeitzone          = "Europe/Berlin"
$WslDistribution   = "Debian"            # WSL-Distribution, in der gebaut wird (wird bei Bedarf installiert)
# ============================================================================

$ErrorActionPreference = "Continue"   # Fehler werden unten selbst geprüft
$Root    = $PSScriptRoot
$DebDir  = Join-Path $Root "extra-debs"
$OutDir  = Join-Path $Root "ausgabe"
$BuildSh = Join-Path $Root "build-iso.sh"
$env:WSL_UTF8 = "1"   # wsl.exe-Ausgaben als UTF-8 statt UTF-16

function Schritt($Text) { Write-Host ""; Write-Host ">>> $Text" -ForegroundColor Cyan }
function Fehler($Text)  { Write-Host ""; Write-Host "FEHLER: $Text" -ForegroundColor Red; exit 1 }
function Q($Wert)       { "'" + ("$Wert" -replace "'", "'\''") + "'" }      # für die Linux-Einstellungsdatei
function JaNein($Bool)  { if ($Bool) { "yes" } else { "no" } }
function Invoke-Wsl           { & wsl.exe -d $WslDistribution -u root --exec @args }   # --exec: ohne Shell, Argumente unverändert
function WslPfad($Pfad) { $r = & wsl.exe -d $WslDistribution -u root --exec wslpath -a ($Pfad -replace '\\', '/'); "$r".Trim() }

Write-Host "=============================================" -ForegroundColor Cyan
Write-Host "      IT-Tools Live-ISO  –  Builder" -ForegroundColor Cyan
Write-Host "=============================================" -ForegroundColor Cyan

# ---------- Einstellungen prüfen ----------
if (-not (Test-Path $BuildSh)) { Fehler "build-iso.sh fehlt im Ordner $Root" }
if ($RootPasswort -eq "BitteAendern!" -or -not $RootPasswort) { Fehler "Bitte zuerst in ISO-bauen.ps1 ein eigenes Root-Passwort eintragen." }
if ($Hostname -notmatch '^[A-Za-z0-9][A-Za-z0-9-]{0,62}$') { Fehler "Ungültiger Hostname '$Hostname' (nur Buchstaben, Ziffern und Bindestrich)." }
if ($SshPublicKey -and -not (Test-Path $SshPublicKey)) { Fehler "SSH-Key-Datei nicht gefunden: $SshPublicKey" }
New-Item -ItemType Directory -Force -Path $DebDir, $OutDir | Out-Null

# ---------- 1. WSL vorhanden? ----------
Schritt "Prüfe WSL ..."
$wslOk = $false
if (Get-Command wsl.exe -ErrorAction SilentlyContinue) {
    & wsl.exe --status *> $null
    if ($LASTEXITCODE -eq 0) { $wslOk = $true }
}
if (-not $wslOk) {
    Write-Host "WSL ist noch nicht installiert. Installation wird gestartet (Administratorrechte nötig) ..." -ForegroundColor Yellow
    Start-Process powershell.exe -Verb RunAs -Wait -ArgumentList '-NoProfile -Command "wsl.exe --install --no-distribution; Write-Host; pause"'
    Write-Host ""
    Write-Host "WSL wurde installiert. Bitte Windows NEU STARTEN und danach ISO-bauen.cmd erneut starten." -ForegroundColor Yellow
    exit 0
}

# ---------- 2. Debian in WSL vorhanden? ----------
Schritt "Prüfe $WslDistribution in WSL ..."
function Get-Distros { (& wsl.exe --list --quiet) -replace "`0", "" | ForEach-Object { $_.Trim() } | Where-Object { $_ } }
if ((Get-Distros) -notcontains $WslDistribution) {
    Schritt "Installiere $WslDistribution (einmalig, dauert ein paar Minuten) ..."
    & wsl.exe --install -d $WslDistribution --no-launch
    if ($LASTEXITCODE -ne 0) { Fehler "Installation von $WslDistribution fehlgeschlagen." }
    if ((Get-Distros) -notcontains $WslDistribution) {
        # ältere Store-Variante: Distribution erst über den Starter registrieren (ohne Benutzerabfrage)
        $starter = Get-Command "$($WslDistribution.ToLower()).exe" -ErrorAction SilentlyContinue
        if ($starter) { & $starter.Source install --root }
    }
}
$who = "$(Invoke-Wsl whoami)".Trim()
if ($who -ne "root") { Fehler "$WslDistribution lässt sich nicht starten. Einmal manuell 'wsl -d $WslDistribution' ausführen und erneut versuchen." }

# WSL 1 kann keine ISOs bauen -> auf WSL 2 umstellen
$zeile = (& wsl.exe --list --verbose) -replace "`0", "" | Where-Object { $_ -match "^\s*\*?\s*$([regex]::Escape($WslDistribution))\s" }
if ($zeile -match '\s1\s*$') {
    Schritt "Stelle $WslDistribution auf WSL 2 um ..."
    & wsl.exe --set-version $WslDistribution 2
}

# ---------- 3. Dateien vorbereiten ----------
Schritt "Bereite Build vor ..."
$debs = @(Get-ChildItem -Path $DebDir -Filter *.deb -ErrorAction SilentlyContinue)
Write-Host ("    Eigene .deb-Dateien: {0}" -f $debs.Count)
$debs | ForEach-Object { Write-Host "      - $($_.Name)" }

# build-iso.sh ins Linux-Dateisystem kopieren (Windows-Zeilenumbrüche entfernen)
$shWsl = WslPfad $BuildSh
Invoke-Wsl bash -c "mkdir -p /root/iso-builder && tr -d '\r' < '$shWsl' > /root/iso-builder/build-iso.sh && chmod +x /root/iso-builder/build-iso.sh"
if ($LASTEXITCODE -ne 0) { Fehler "build-iso.sh konnte nicht nach WSL kopiert werden." }

$keyWsl = ""
if ($SshPublicKey) { $keyWsl = WslPfad (Resolve-Path $SshPublicKey).Path }

$einstellungen = @(
    "HOSTNAME_LIVE=$(Q $Hostname)"
    "ROOT_PASSWORD=$(Q $RootPasswort)"
    "SHOW_PASSWORD=$(JaNein $PasswortAnzeigen)"
    "SSH_PASSWORD_LOGIN=$(JaNein $SshPasswortLogin)"
    "SSH_PUBKEY_FILE=$(Q $keyWsl)"
    "DNS_SERVER=$(Q $DnsServer)"
    "HPE_TOOLS=$(JaNein $HpeTools)"
    "EXTRA_PACKAGES=$(Q $ZusatzPakete)"
    "KEYBOARD=$(Q $Tastatur)"
    "LOCALE=$(Q $Sprache)"
    "TIMEZONE=$(Q $Zeitzone)"
    "EXTRA_DEBS_DIR=$(Q (WslPfad $DebDir))"
    "OUTPUT_DIR=$(Q (WslPfad $OutDir))"
    "COPY_TO_WINDOWS=no"
    "BUILD_DIR=/root/live-iso-build"
)
$envDatei = Join-Path $env:TEMP "iso-builder-einstellungen.env"
[IO.File]::WriteAllText($envDatei, (($einstellungen -join "`n") + "`n"), (New-Object Text.UTF8Encoding $false))
$envWsl = WslPfad $envDatei

# ---------- 4. Bauen ----------
Schritt "Starte den Bau in $WslDistribution (20-40 Minuten, beim ersten Mal länger) ..."
$start = Get-Date
try {
    Invoke-Wsl bash /root/iso-builder/build-iso.sh "$envWsl"
    $code = $LASTEXITCODE
} finally {
    Remove-Item $envDatei -Force -ErrorAction SilentlyContinue   # enthält das Passwort
}
$dauer = (Get-Date) - $start

if ($code -ne 0) { Fehler "Der Bau ist fehlgeschlagen (Log in WSL: /root/live-iso-build/build.log)." }

$iso = Get-ChildItem -Path $OutDir -Filter "it-tools-$Hostname-*.iso" | Sort-Object LastWriteTime -Descending | Select-Object -First 1
Write-Host ""
Write-Host "=============================================" -ForegroundColor Green
Write-Host " FERTIG nach $([int]$dauer.TotalMinutes) Minuten" -ForegroundColor Green
if ($iso) { Write-Host (" {0}  ({1:N1} GB)" -f $iso.FullName, ($iso.Length / 1GB)) -ForegroundColor Green }
Write-Host "=============================================" -ForegroundColor Green
Start-Process explorer.exe $OutDir
