# ============================================================================
#  Portable HPE Toolbox – Einstellungen
#
#  Dies ist die VORLAGE. Beim ersten Start von ISO-bauen.cmd wird daraus
#  automatisch "einstellungen.local.ps1" erzeugt. Bearbeite nur diese
#  lokale Datei – sie wird nie ins Git-Repository übernommen.
# ============================================================================

# ---------- Zugang ----------
$Hostname          = "meinserver"        # fester Hostname des Live-Systems
$RootPasswort      = 'BitteAendern!'     # Root-Passwort (Konsole, SSH, Web-Panel) – IMMER in 'einfachen' Anführungszeichen,
                                         # sonst verschluckt PowerShell $-Zeichen. Ein ' im Passwort als '' schreiben.
$PasswortAnzeigen  = $true               # Passwort in der Start-Übersicht zeigen (steht dann im Klartext in der ISO)
$SshPasswortLogin  = $true               # $false = SSH nur mit Key
$SshPublicKey      = ""                  # optional, z.B. "C:\Users\Max\.ssh\id_ed25519.pub"

# ---------- Netzwerk ----------
$DnsServer         = ""                  # leer = DNS vom DHCP, sonst z.B. "192.168.1.1"
$FallbackIP        = ""                  # feste IP, falls kein DHCP antwortet, z.B. "192.168.1.250/24" (leer = aus)
$FallbackGateway   = ""                  # z.B. "192.168.1.1"
$FallbackDns       = ""                  # z.B. "192.168.1.1"
$FallbackWartezeit = 30                  # Sekunden, die auf DHCP gewartet wird
$NtpServer         = ""                  # eigener Zeitserver, z.B. "ntp.firma.local" (leer = Debian-Pool / per DHCP)

# ---------- Web-Panel ----------
$WebPanel          = $true               # Web-Panel (HTTPS, Anmeldung mit Root-Passwort) beim Start
$WebPanelPort      = 443                 # Port, z.B. 8443 wenn 443 nicht gewünscht

# ---------- Inhalt ----------
$HpeTools          = $true               # HPE ssacli / ssaducli / hponcfg einbauen
$ZusatzPakete      = ""                  # weitere Debian-Pakete, z.B. "zfsutils-linux sysstat"

# ---------- Sprache ----------
$Tastatur          = "de"
$Sprache           = "de_DE.UTF-8"
$Zeitzone          = "Europe/Berlin"

# ---------- Build ----------
$WslDistribution   = "Debian"            # WSL-Distribution, in der gebaut wird (wird bei Bedarf installiert)
