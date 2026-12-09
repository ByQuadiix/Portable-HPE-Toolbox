# ============================================================================
#  Portable HPE Toolbox – ISO bauen, vollautomatisch über WSL + Debian
#
#  Bedienung:
#    1. ISO-bauen.cmd starten. Beim ersten Mal wird "einstellungen.local.ps1"
#       angelegt und im Editor geöffnet: dort Hostname, Passwort usw. eintragen.
#    2. Eigene .deb-Dateien (storcli, perccli, ilorest ...) in "extra-debs" legen
#    3. ISO-bauen.cmd erneut starten
#  Die fertige ISO liegt danach im Ordner "ausgabe".
#  Diese Datei muss normalerweise nicht bearbeitet werden.
# ============================================================================

$ErrorActionPreference = "Continue"   # Fehler werden unten selbst geprüft
$Root    = $PSScriptRoot
$DebDir  = Join-Path $Root "extra-debs"
$OutDir  = Join-Path $Root "ausgabe"
$BuildSh = Join-Path $Root "build-iso.sh"
$Vorlage = Join-Path $Root "einstellungen.beispiel.ps1"
$Lokal   = Join-Path $Root "einstellungen.local.ps1"
$env:WSL_UTF8 = "1"   # wsl.exe-Ausgaben als UTF-8 statt UTF-16

function Schritt($Text) { Write-Host ""; Write-Host ">>> $Text" -ForegroundColor Cyan }
function Fehler($Text)  { Write-Host ""; Write-Host "FEHLER: $Text" -ForegroundColor Red; exit 1 }
function Q($Wert)       { "'" + ("$Wert" -replace "'", "'\''") + "'" }      # für die Linux-Einstellungsdatei
function JaNein($Bool)  { if ($Bool) { "yes" } else { "no" } }
function Invoke-Wsl     { & wsl.exe -d $WslDistribution -u root --exec @args }   # --exec: ohne Shell, Argumente unverändert
function WslPfad($Pfad) { $r = & wsl.exe -d $WslDistribution -u root --exec wslpath -a ($Pfad -replace '\\', '/'); "$r".Trim() }

$Version = "dev"
if (Test-Path (Join-Path $Root "VERSION")) { $Version = (Get-Content (Join-Path $Root "VERSION") -TotalCount 1).Trim() }

Write-Host "=============================================" -ForegroundColor Cyan
Write-Host "   Portable HPE Toolbox  –  Builder v$Version" -ForegroundColor Cyan
Write-Host "=============================================" -ForegroundColor Cyan

# ---------- Einstellungen laden ----------
if (-not (Test-Path $Lokal)) {
    if (-not (Test-Path $Vorlage)) { Fehler "einstellungen.beispiel.ps1 fehlt im Ordner $Root" }
    Copy-Item $Vorlage $Lokal
    Write-Host ""
    Write-Host "Die Datei einstellungen.local.ps1 wurde angelegt und wird jetzt im Editor geöffnet." -ForegroundColor Yellow
    Write-Host "Trage dort mindestens Hostname und Root-Passwort ein, speichere und starte ISO-bauen.cmd erneut." -ForegroundColor Yellow
    Start-Process notepad.exe $Lokal
    exit 0
}
# Passwort in "doppelten" Anführungszeichen mit $ oder ` würde PowerShell still verändern -> abbrechen
$pwZeile = Select-String -Path $Lokal -Pattern '^\s*\$RootPasswort\s*=\s*"(.*)"' | Select-Object -First 1
if ($pwZeile -and $pwZeile.Matches[0].Groups[1].Value -match '[$`]') {
    Fehler ("In einstellungen.local.ps1 steht das Root-Passwort in doppelten Anführungszeichen und enthält `$ oder ``.`n" +
            "       PowerShell würde diese Zeichen verändern. Bitte einfache Anführungszeichen verwenden:`n" +
            "       `$RootPasswort = 'Dein`$Passwort'")
}
. $Lokal
# Standardwerte für Einstellungen, die in älteren lokalen Dateien noch fehlen
if ($null -eq $FallbackIP)        { $FallbackIP = "" }
if ($null -eq $FallbackGateway)   { $FallbackGateway = "" }
if ($null -eq $FallbackDns)       { $FallbackDns = "" }
if ($null -eq $FallbackWartezeit) { $FallbackWartezeit = 30 }
if ($null -eq $NtpServer)         { $NtpServer = "" }
if ($null -eq $WebPanel)          { $WebPanel = $true }
if ($null -eq $WebPanelPort)      { $WebPanelPort = 443 }

# ---------- Einstellungen prüfen ----------
if (-not (Test-Path $BuildSh)) { Fehler "build-iso.sh fehlt im Ordner $Root" }
if ($RootPasswort -eq 'BitteAendern!' -or -not $RootPasswort) { Fehler "Bitte zuerst in einstellungen.local.ps1 ein eigenes Root-Passwort eintragen." }
if ($Hostname -notmatch '^[A-Za-z0-9][A-Za-z0-9-]{0,62}$') { Fehler "Ungültiger Hostname '$Hostname' (nur Buchstaben, Ziffern und Bindestrich)." }
if ($SshPublicKey -and -not (Test-Path $SshPublicKey)) { Fehler "SSH-Key-Datei nicht gefunden: $SshPublicKey" }
if ($FallbackIP -and $FallbackIP -notmatch '^\d{1,3}(\.\d{1,3}){3}/\d{1,2}$') { Fehler "FallbackIP '$FallbackIP' muss mit Netzmaske angegeben werden, z.B. 192.168.1.250/24" }
if ($FallbackWartezeit -notmatch '^\d+$') { Fehler "FallbackWartezeit muss eine Zahl (Sekunden) sein." }
if ("$WebPanelPort" -notmatch '^\d+$' -or [int]$WebPanelPort -lt 1 -or [int]$WebPanelPort -gt 65535) { Fehler "WebPanelPort muss zwischen 1 und 65535 liegen." }
if (-not (Test-Path (Join-Path $Root "live\panel.py"))) { Fehler "live\panel.py fehlt im Ordner $Root" }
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
$liveWsl = WslPfad (Join-Path $Root "live")
# (keine doppelten Anführungszeichen im Befehl: Windows PowerShell 5.1 würde sie beim Aufruf von wsl.exe entfernen)
Invoke-Wsl bash -c "rm -rf /root/iso-builder && mkdir -p /root/iso-builder && tr -d '\r' < '$shWsl' > /root/iso-builder/build-iso.sh && chmod +x /root/iso-builder/build-iso.sh && mkdir -p /root/iso-builder/live && cp '$liveWsl'/*.py /root/iso-builder/live/ && sed -i 's/\r$//' /root/iso-builder/live/*.py"
if ($LASTEXITCODE -ne 0) { Fehler "build-iso.sh bzw. der Ordner 'live' konnten nicht nach WSL kopiert werden." }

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
    "FALLBACK_IP=$(Q $FallbackIP)"
    "FALLBACK_GW=$(Q $FallbackGateway)"
    "FALLBACK_DNS=$(Q $FallbackDns)"
    "FALLBACK_WAIT=$(Q $FallbackWartezeit)"
    "TOOLBOX_VERSION=$(Q $Version)"
    "NTP_SERVER=$(Q $NtpServer)"
    "WEBPANEL=$(JaNein $WebPanel)"
    "WEBPANEL_PORT=$(Q $WebPanelPort)"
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
