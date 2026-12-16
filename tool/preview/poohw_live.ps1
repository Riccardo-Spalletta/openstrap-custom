param(
    [ValidateSet("menu", "app", "mirror", "wifi-usb", "wifi-pair", "install")]
    [string]$Mode = "menu",
    [switch]$TurnScreenOff
)

$ErrorActionPreference = "Continue"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

function Resolve-Tool {
    param([string]$Name)

    # Refresh PATH from Machine + User registry so newly installed winget tools work immediately
    $machinePath = [System.Environment]::GetEnvironmentVariable("Path", "Machine")
    $userPath = [System.Environment]::GetEnvironmentVariable("Path", "User")
    $env:Path = "$machinePath;$userPath"

    $cmd = Get-Command $Name -ErrorAction SilentlyContinue
    if ($cmd) {
        return $cmd.Source
    }

    $pkgRoot = Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Packages"
    if (Test-Path $pkgRoot) {
        $found = Get-ChildItem -Path $pkgRoot -Filter "$Name.exe" -Recurse -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -match "scrcpy" } |
            Select-Object -First 1
        if ($found) {
            return $found.FullName
        }
    }

    throw "Impossibile trovare '$Name.exe'. Verifica che scrcpy sia installato (winget install Genymobile.scrcpy)."
}

function Get-AdbDevices {
    param([string]$AdbExe)
    $raw = & $AdbExe devices 2>$null
    $devices = @()
    foreach ($line in $raw) {
        $text = "$line"
        if ($text -match '^(\S+)\s+(device|unauthorized|offline)$') {
            $devices += [PSCustomObject]@{
                Serial = $Matches[1]
                State  = $Matches[2]
            }
        }
    }
    return $devices
}

function Ensure-ReadyDevice {
    param([string]$AdbExe)
    $devices = @(Get-AdbDevices -AdbExe $AdbExe)
    if ($devices.Count -eq 0) {
        Write-Host ""
        Write-Host "[!] Nessun telefono Android rilevato." -ForegroundColor Yellow
        Write-Host "    1. Attiva 'Opzioni sviluppatore' (Impostazioni -> Info sul telefono -> tocca 7 volte 'Numero build')."
        Write-Host "    2. Attiva 'Debug USB' (oppure 'Debug wireless' per il Wi-Fi)."
        Write-Host "    3. Collega il cavo USB al PC e tocca 'Consenti' sul popup del telefono."
        return $null
    }

    $unauth = @($devices | Where-Object { $_.State -eq "unauthorized" })
    if ($unauth.Count -gt 0 -and (@($devices | Where-Object { $_.State -eq "device" })).Count -eq 0) {
        Write-Host ""
        Write-Host "[!] Telefono rilevato ($($unauth[0].Serial)) ma NON autorizzato." -ForegroundColor Yellow
        Write-Host "    Sblocca lo schermo del telefono e tocca 'Consenti sempre da questo computer'."
        return $null
    }

    $ready = @($devices | Where-Object { $_.State -eq "device" })
    if ($ready.Count -eq 0) {
        Write-Host ""
        Write-Host "[!] Telefono offline. Prova a scollegare e ricollegare il cavo USB." -ForegroundColor Yellow
        return $null
    }

    if ($ready.Count -eq 1) {
        return $ready[0].Serial
    }

    Write-Host ""
    Write-Host "Piu dispositivi connessi:" -ForegroundColor Cyan
    for ($i = 0; $i -lt $ready.Count; $i++) {
        Write-Host "  [$($i + 1)] $($ready[$i].Serial)"
    }
    $pick = Read-Host "Scegli numero dispositivo [1]"
    if ([string]::IsNullOrWhiteSpace($pick)) { $pick = "1" }
    $idx = [int]$pick - 1
    if ($idx -lt 0 -or $idx -ge $ready.Count) { $idx = 0 }
    return $ready[$idx].Serial
}

function Find-PoohwPackage {
    param(
        [string]$AdbExe,
        [string]$Serial
    )
    $candidates = @(
        "wtf.openstrap.openstrap_custom",
        "wtf.openstrap.openstrap_edge"
    )
    $installed = (& $AdbExe -s $Serial shell pm list packages 2>$null) -join "`n"
    foreach ($pkg in $candidates) {
        if ($installed -match [regex]::Escape("package:$pkg")) {
            return $pkg
        }
    }
    return $null
}

function Stop-ExistingScrcpy {
    $running = @(Get-Process -Name "scrcpy" -ErrorAction SilentlyContinue)
    if ($running.Count -gt 0) {
        Write-Host "[i] Chiudo $($running.Count) finestra/e scrcpy gia aperta/e per evitare conflitti di display..." -ForegroundColor DarkGray
        $running | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 400
    }
}

function Get-ScrcpyVirtualDisplayId {
    param([string]$AdbExe, [string]$Serial)
    $dump = (& $AdbExe -s $Serial shell dumpsys display 2>$null) -join "`n"
    if ($dump -match 'DisplayViewport\{type=VIRTUAL,[^}]*displayId=(\d+),[^}]*scrcpy') {
        return $Matches[1]
    }
    if ($dump -match 'DisplayInfo\{"scrcpy",\s*displayId\s+(\d+)') {
        return $Matches[1]
    }
    return $null
}

function Get-DisplayTopActivity {
    param([string]$AdbExe, [string]$Serial, [string]$DisplayId)
    $dump = (& $AdbExe -s $Serial shell dumpsys activity activities 2>$null) -join "`n"
    $pattern = "(?s)Display #$DisplayId\b.*?(?=\r?\nDisplay #|\z)"
    if ($dump -match $pattern) {
        $section = $Matches[0]
        if ($section -match '(?:topResumedActivity|mResumedActivity)=ActivityRecord\{[^\}]+\s+([^\s\}]+)\s+t\d+\}') {
            return $Matches[1]
        }
    }
    return ""
}

function Start-AppVirtualDisplay {
    param([string]$ScrcpyExe, [string]$AdbExe)
    $serial = Ensure-ReadyDevice -AdbExe $AdbExe
    if (-not $serial) { return }

    $pkg = Find-PoohwPackage -AdbExe $AdbExe -Serial $serial
    if (-not $pkg) {
        Write-Host "[!] App Poohw non trovata sul telefono: avvio mirroring normale dello schermo." -ForegroundColor Yellow
        Start-FullMirror -ScrcpyExe $ScrcpyExe -AdbExe $AdbExe -Serial $serial
        return
    }

    Stop-ExistingScrcpy
    Write-Host ""
    Write-Host "[OK] Avvio finestra dedicata Poohw ($pkg) su $serial..." -ForegroundColor Green
    Write-Host "     (Watchdog attivo: se il display virtuale torna sulla home vuota, Poohw viene riaperta in automatico)" -ForegroundColor DarkGray

    $activityCmp = "$pkg/wtf.openstrap.openstrap_edge.MainActivity"
    $argsList = @(
        "-s", $serial,
        "--new-display=1080x2340/420",
        "--no-vd-destroy-content",
        "--start-app=+$pkg",
        "--no-audio",
        "--window-title=`"Poohw Live`""
    )

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $proc = Start-Process -FilePath $ScrcpyExe -ArgumentList $argsList -PassThru -WindowStyle Hidden

    # Wait briefly for the virtual display to register, then keep Poohw pinned if One UI drops back to the empty launcher
    Start-Sleep -Seconds 3
    $vdId = $null
    while (-not $proc.HasExited) {
        if (-not $vdId) {
            $vdId = Get-ScrcpyVirtualDisplayId -AdbExe $AdbExe -Serial $serial
        }
        if ($vdId) {
            $top = Get-DisplayTopActivity -AdbExe $AdbExe -Serial $serial -DisplayId $vdId
            $isEmptyOrHome = [string]::IsNullOrWhiteSpace($top) -or (
                ($top -notmatch [regex]::Escape($pkg)) -and
                ($top -match 'launcher|FallbackHome|SecondaryHome|HomeActivity|recents')
            )
            if ($isEmptyOrHome) {
                & $AdbExe -s $serial shell am start --display $vdId -n $activityCmp *> $null
            }
        }
        Start-Sleep -Seconds 2
    }

    $sw.Stop()
    if ($proc.ExitCode -ne 0 -and $sw.Elapsed.TotalSeconds -lt 4) {
        Write-Host ""
        Write-Host "[!] Il display virtuale non e supportato da questo dispositivo/ROM. Passo al mirroring classico..." -ForegroundColor Yellow
        Start-FullMirror -ScrcpyExe $ScrcpyExe -AdbExe $AdbExe -Serial $serial
    }
}

function Start-FullMirror {
    param([string]$ScrcpyExe, [string]$AdbExe, [string]$Serial = $null)
    if (-not $Serial) {
        $Serial = Ensure-ReadyDevice -AdbExe $AdbExe
        if (-not $Serial) { return }
    }

    Stop-ExistingScrcpy
    $pkg = Find-PoohwPackage -AdbExe $AdbExe -Serial $Serial
    $argsList = @(
        "-s", $Serial,
        "-m", "1080",
        "--stay-awake",
        "--no-audio",
        "--window-title=Poohw Live"
    )
    if ($TurnScreenOff) {
        $argsList += "--turn-screen-off"
    }
    if ($pkg) {
        $argsList += "--start-app=$pkg"
        Write-Host "[OK] Avvio mirroring live + apertura Poohw ($pkg) su $Serial..." -ForegroundColor Green
    } else {
        Write-Host "[OK] Avvio mirroring live su $Serial..." -ForegroundColor Green
    }

    & $ScrcpyExe @argsList
}

function Start-WifiFromUsb {
    param([string]$ScrcpyExe, [string]$AdbExe)
    $serial = Ensure-ReadyDevice -AdbExe $AdbExe
    if (-not $serial) { return }

    $pkg = Find-PoohwPackage -AdbExe $AdbExe -Serial $serial
    Write-Host ""
    Write-Host "[OK] Passo automaticamente il telefono in modalita Wi-Fi (--tcpip)..." -ForegroundColor Green
    Write-Host "     Appena si apre la finestra puoi staccare il cavo USB (stessa rete Wi-Fi del PC)." -ForegroundColor Cyan

    $argsList = @(
        "--tcpip",
        "-m", "1080",
        "--stay-awake",
        "--no-audio",
        "--window-title=Poohw Live (Wi-Fi)"
    )
    if ($pkg) {
        $argsList += "--start-app=$pkg"
    }
    & $ScrcpyExe @argsList
}

function Start-WifiWirelessDebug {
    param([string]$ScrcpyExe, [string]$AdbExe)
    Write-Host ""
    Write-Host "=== Connessione Wi-Fi senza cavo (Android 11+ Debug Wireless) ===" -ForegroundColor Cyan
    Write-Host "Sul telefono vai in: Impostazioni -> Opzioni sviluppatore -> Debug wireless (attivalo)."
    Write-Host ""

    $needPair = Read-Host "E la prima volta che abbini questo PC? (s/N)"
    if ($needPair -match '^[sSyY]') {
        Write-Host "Sul telefono tocca 'Accoppia dispositivo con codice di accoppiamento'." -ForegroundColor Yellow
        $pairAddr = Read-Host "Inserisci IP:PORTA di accoppiamento (es. 192.168.1.42:37123)"
        $pairCode = Read-Host "Inserisci codice a 6 cifre"
        if ([string]::IsNullOrWhiteSpace($pairAddr) -or [string]::IsNullOrWhiteSpace($pairCode)) {
            Write-Host "[!] Dati mancanti, operazione annullata." -ForegroundColor Yellow
            return
        }
        & $AdbExe pair $pairAddr $pairCode
        if ($LASTEXITCODE -ne 0) {
            Write-Host "[!] Accoppiamento fallito. Controlla IP, porta e codice." -ForegroundColor Red
            return
        }
    }

    Write-Host ""
    Write-Host "Guarda l'IP e la porta principale nella schermata 'Debug wireless' (NON quella di accoppiamento)." -ForegroundColor Yellow
    $connAddr = Read-Host "Inserisci IP:PORTA di connessione (es. 192.168.1.42:41234)"
    if ([string]::IsNullOrWhiteSpace($connAddr)) {
        Write-Host "[!] Indirizzo mancante, operazione annullata." -ForegroundColor Yellow
        return
    }

    & $AdbExe connect $connAddr
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[!] Connessione fallita." -ForegroundColor Red
        return
    }

    $launchChoice = Read-Host "Aprire solo la finestra Poohw (1) o mirroring schermo intero (2)? [1]"
    if ($launchChoice -eq "2") {
        Start-FullMirror -ScrcpyExe $ScrcpyExe -AdbExe $AdbExe -Serial $connAddr
    } else {
        Start-AppVirtualDisplay -ScrcpyExe $ScrcpyExe -AdbExe $AdbExe
    }
}

function Install-LocalApk {
    param([string]$AdbExe)
    $repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
    $apkPath = Join-Path $repoRoot "poohw-arm64.apk"
    if (-not (Test-Path $apkPath)) {
        $fallback = Join-Path $repoRoot "openstrap-custom-arm64.apk"
        if (Test-Path $fallback) {
            $apkPath = $fallback
        } else {
            Write-Host "[!] APK non trovato in: $apkPath" -ForegroundColor Red
            return
        }
    }

    $serial = Ensure-ReadyDevice -AdbExe $AdbExe
    if (-not $serial) { return }

    $apkName = Split-Path -Leaf $apkPath
    Write-Host "[OK] Installazione / aggiornamento di $apkName su $serial..." -ForegroundColor Green
    & $AdbExe -s $serial install -r $apkPath
}

try {
    $scrcpyExe = Resolve-Tool -Name "scrcpy"
    $adbExe = Resolve-Tool -Name "adb"

    switch ($Mode) {
        "app"       { Start-AppVirtualDisplay -ScrcpyExe $scrcpyExe -AdbExe $adbExe; exit 0 }
        "mirror"    { Start-FullMirror -ScrcpyExe $scrcpyExe -AdbExe $adbExe; exit 0 }
        "wifi-usb"  { Start-WifiFromUsb -ScrcpyExe $scrcpyExe -AdbExe $adbExe; exit 0 }
        "wifi-pair" { Start-WifiWirelessDebug -ScrcpyExe $scrcpyExe -AdbExe $adbExe; exit 0 }
        "install"   { Install-LocalApk -AdbExe $adbExe; exit 0 }
    }

    Write-Host "==================================================" -ForegroundColor Cyan
    Write-Host "        Poohw Live Preview su PC (scrcpy)         " -ForegroundColor Cyan
    Write-Host "==================================================" -ForegroundColor Cyan
    $devs = @(Get-AdbDevices -AdbExe $adbExe)
    if ($devs.Count -gt 0) {
        $summary = ($devs | ForEach-Object { "$($_.Serial) ($($_.State))" }) -join ", "
        Write-Host "Dispositivi rilevati: $summary" -ForegroundColor Green
    } else {
        Write-Host "Dispositivi rilevati: nessuno (collega USB o usa Wi-Fi)" -ForegroundColor Yellow
    }
    Write-Host ""
    Write-Host "  [1] Solo finestra Poohw (display virtuale, telefono libero)"
    Write-Host "  [2] Mirroring schermo intero del telefono (USB o Wi-Fi attivo)"
    Write-Host "  [3] Passa da USB a Wi-Fi (colleghi 1 volta via cavo, poi lo stacchi)"
    Write-Host "  [4] Connetti 100% Wi-Fi senza cavo (Android 11+ Debug Wireless)"
    Write-Host "  [5] Installa/Aggiorna poohw-arm64.apk sul telefono"
    Write-Host "  [Q] Esci"
    Write-Host ""

    $choice = Read-Host "Scegli un'opzione [1]"
    if ([string]::IsNullOrWhiteSpace($choice)) { $choice = "1" }

    switch ($choice.ToUpperInvariant()) {
        "1" { Start-AppVirtualDisplay -ScrcpyExe $scrcpyExe -AdbExe $adbExe }
        "2" { Start-FullMirror -ScrcpyExe $scrcpyExe -AdbExe $adbExe }
        "3" { Start-WifiFromUsb -ScrcpyExe $scrcpyExe -AdbExe $adbExe }
        "4" { Start-WifiWirelessDebug -ScrcpyExe $scrcpyExe -AdbExe $adbExe }
        "5" { Install-LocalApk -AdbExe $adbExe }
        "Q" { exit 0 }
        default { Write-Host "Scelta non valida." -ForegroundColor Yellow }
    }

    Write-Host ""
    Read-Host "Premi INVIO per chiudere"
}
catch {
    Write-Host ""
    Write-Host "[ERRORE] $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
