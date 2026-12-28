<#
.SYNOPSIS
  Windows setup script for avtloadly-patch (originally bitxeno/atvloadly).
  Automatically starts avtloadly-patch (:5533, container name: atvloadly) AND the local self-hosted Appleseum Anisette v3 server (:6969).

.EXAMPLE
  .\setup.ps1
  .\setup.ps1 -PrivateAnisette
  .\setup.ps1 -DataDir "C:\atvloadly\data" -ResetAnisette
  .\setup.ps1 -NativeBuild
  .\setup.ps1 -Doctor -TestApple
  .\setup.ps1 -AutoUpdate
#>
param(
    [switch]$PrivateAnisette,
    [switch]$Build,
    [switch]$NativeBuild,
    [switch]$Doctor,
    [switch]$TestApple,
    [switch]$AutoUpdate,
    [string]$DataDir = "./data",
    [int]$Port = 5533,
    [int]$AnisettePort = 6969,
    [switch]$ResetAnisette
)

$ErrorActionPreference = "Stop"

if ($TestApple) { $Doctor = $true }

if ($Doctor) {
    $fail = 0
    function Write-Ok($msg)   { Write-Host "  [ OK ] $msg" }
    function Write-Fail($msg) { Write-Host "  [FAIL] $msg"; $script:fail++ }

    $envFile = Join-Path $PSScriptRoot ".env"
    $webPort = $Port
    $aniPort = $AnisettePort
    $aniContainerPort = $AnisettePort
    $externalAniUrl = ""
    $expose = if ($PrivateAnisette) { "false" } else { "true" }
    if (Test-Path $envFile) {
        foreach ($line in (Get-Content $envFile)) {
            if ($line -match '^([^#=]+)=(.*)$') {
                $k = $Matches[1].Trim()
                $v = $Matches[2].Trim().Trim('"').Trim("'")
                if ($k -eq "ATVLOADLY_PORT" -and -not $PSBoundParameters.ContainsKey("Port")) { $webPort = [int]$v }
                if ($k -eq "ANISETTE_HOST_PORT" -and -not $PSBoundParameters.ContainsKey("AnisettePort")) { $aniPort = [int]$v }
                if ($k -eq "ANISETTE_PORT" -and -not $PSBoundParameters.ContainsKey("AnisettePort")) { $aniContainerPort = [int]$v }
                if ($k -eq "EXPOSE_ANISETTE" -and -not $PSBoundParameters.ContainsKey("PrivateAnisette")) { $expose = $v }
                if ($k -eq "ANISETTE_URL") { $externalAniUrl = $v }
            }
        }
    }

    Write-Host "==> avtloadly-patch self-test (-Doctor)"
    $prevPref = $ErrorActionPreference
    $ErrorActionPreference = "Continue"

    if ((Get-Command docker -ErrorAction SilentlyContinue) -and (docker info *> $null; $LASTEXITCODE -eq 0)) {
        Write-Ok "Docker engine is running"
    } else {
        Write-Fail "Docker engine is not reachable (start Docker Desktop first)"
    }

    if ((Get-Command docker -ErrorAction SilentlyContinue) -and (docker compose version *> $null; $LASTEXITCODE -eq 0)) {
        Write-Ok "Docker Compose is available"
    } else {
        Write-Fail "Docker Compose is not available"
    }

    Write-Host "  [SKIP] Avahi/mDNS is not used with Docker Desktop (add Apple TV by IP)"

    $running = (docker ps --format "{{.Names}}" 2>$null) -contains "atvloadly"
    if ($running) {
        Write-Ok "Container 'atvloadly' is running"
    } else {
        Write-Fail "Container 'atvloadly' is not running (run .\setup.ps1)"
    }

    try {
        Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:${webPort}/api/version" -TimeoutSec 3 | Out-Null
        Write-Ok "Web UI port $webPort answers /api/version"
    } catch {
        Write-Fail "Web UI on port $webPort does not answer /api/version"
    }

    $healthBody = $null
    if ($externalAniUrl) {
        $healthLabel = "Anisette /health (external URL: $externalAniUrl)"
        try {
            $healthBody = (Invoke-WebRequest -UseBasicParsing -Uri "$($externalAniUrl.TrimEnd('/'))/health" -TimeoutSec 3).Content
        } catch { }
    } elseif ($expose -eq "false") {
        $healthLabel = "Anisette /health (private loopback :$aniContainerPort)"
        $healthBody = (docker exec atvloadly sh -c "curl -sf http://127.0.0.1:${aniContainerPort}/health 2>/dev/null || wget -qO- http://127.0.0.1:${aniContainerPort}/health 2>/dev/null" 2>$null) -join ""
    } else {
        $healthLabel = "Anisette /health on port $aniPort"
        try {
            $healthBody = (Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:${aniPort}/health" -TimeoutSec 3).Content
        } catch { }
    }
    if ($healthBody) {
        Write-Ok "${healthLabel}: $($healthBody.Trim())"
        if ($healthBody -match '"rinfo"\s*:\s*"(\d+)"') {
            Write-Ok "Live rinfo: $($Matches[1])"
        } else {
            Write-Fail "No live rinfo value in the /health response"
        }
    } else {
        Write-Fail "$healthLabel does not answer"
    }

    if ($TestApple) {
        $appleBody = $null
        if ($externalAniUrl) {
            try {
                $appleBody = (Invoke-WebRequest -UseBasicParsing -Uri "$($externalAniUrl.TrimEnd('/'))/v3/self_test" -TimeoutSec 20).Content
            } catch { }
        } elseif ($expose -eq "false") {
            $appleBody = (docker exec atvloadly sh -c "curl -sf --max-time 20 http://127.0.0.1:${aniContainerPort}/v3/self_test 2>/dev/null || wget -qO- -T 20 http://127.0.0.1:${aniContainerPort}/v3/self_test 2>/dev/null" 2>$null) -join ""
        } else {
            try {
                $appleBody = (Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:${aniPort}/v3/self_test" -TimeoutSec 20).Content
            } catch { }
        }
        if ($appleBody -and ($appleBody -match '"status"\s*:\s*"ok"')) {
            Write-Ok "Live Apple provisioning handshake succeeded: $($appleBody.Trim())"
        } else {
            Write-Fail "Live Apple provisioning handshake failed ($(if ($appleBody) { $appleBody.Trim() } else { 'no response' }))"
        }
    }

    $logs = docker exec atvloadly sh -c "tail -n 200 /data/appleseum-adi.log 2>/dev/null" 2>$null
    if (-not $logs) { $logs = docker logs --tail 200 atvloadly 2>&1 }
    $errs = $logs | Select-String -Pattern '-29004|-20209|-22406|-20970|-36607|not retrying|exited \(code' | Select-Object -Last 5
    if ($errs) {
        Write-Host "  [WARN] Recent error log lines:"
        foreach ($e in $errs) { Write-Host "         $($e.Line)" }
    } else {
        Write-Ok "No recent login or Anisette errors in the last 200 log lines"
    }

    $ErrorActionPreference = $prevPref
    Write-Host ""
    if ($fail -eq 0) {
        Write-Host "Self-test passed."
        exit 0
    }
    Write-Host "Self-test failed: $fail problem(s) found."
    exit 1
}

# Detect LAN IPv4 address for the startup banner
$hostIp = "127.0.0.1"
try {
    $ipObj = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
        Where-Object { $_.IPAddress -notlike "127.*" -and $_.IPAddress -notlike "169.254.*" -and $_.PrefixOrigin -ne "WellKnown" } |
        Select-Object -First 1
    if ($ipObj -and $ipObj.IPAddress) { $hostIp = $ipObj.IPAddress }
} catch {}

if ($NativeBuild) {
    $outDir = Join-Path $PSScriptRoot "dist-windows"
    New-Item -ItemType Directory -Force -Path $outDir | Out-Null

    # Prebuilt binaries from GitHub Releases (no Go or Rust needed).
    $prebuiltOk = $false
    $releaseBase = if ($env:ATVLOADLY_PATCH_RELEASE_URL) { $env:ATVLOADLY_PATCH_RELEASE_URL.TrimEnd("/") } else { "https://github.com/wiizzz786/avtloadly-patch/releases/latest/download" }
    $zip = Join-Path ([System.IO.Path]::GetTempPath()) ("atvloadly-native-" + [System.Guid]::NewGuid().ToString("N") + ".zip")
    try {
        Write-Host "==> Downloading prebuilt Windows binaries from GitHub Releases..."
        try {
            Invoke-WebRequest -UseBasicParsing -Uri "$releaseBase/native-windows-x64.zip" -OutFile $zip -TimeoutSec 120
            Expand-Archive -Path $zip -DestinationPath $outDir -Force
            if ((Test-Path "$outDir\appleseum-anisette.exe") -and (Test-Path "$outDir\plumesign.exe") -and (Test-Path "$outDir\plumesign.real.exe")) {
                $prebuiltOk = $true
            }
        } catch { }
    } finally {
        Remove-Item -Force $zip -ErrorAction SilentlyContinue
    }

    if (-not $prebuiltOk) {
        foreach ($tool in @("git", "go", "cargo", "python")) {
            if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) {
                throw "Required tool '$tool' not found in PATH for -NativeBuild (prebuilt binaries also unavailable)."
            }
        }
    }

    $work = Join-Path ([System.IO.Path]::GetTempPath()) ("atvloadly-patch-" + [System.Guid]::NewGuid().ToString("N"))
    if (-not $prebuiltOk) { New-Item -ItemType Directory -Force -Path $work | Out-Null }
    try {
        if (-not $prebuiltOk) {
        Write-Host "==> Prebuilt binaries unavailable — building from source (Go + Rust)..."
        Write-Host "==> Building native Windows appleseum-anisette.exe + plumesign.exe..."
        $appleDir = Join-Path $work "appleseum"
        git init $appleDir | Out-Null
        git -C $appleDir remote add origin https://github.com/hyperion-cs/appleseum.git
        git -C $appleDir fetch --depth 1 origin c5d2c8456046107ef96c3994c0e83f667aa6f47c
        git -C $appleDir checkout --detach FETCH_HEAD | Out-Null
        New-Item -ItemType Directory -Force -Path "$appleDir\applekit\cmd\anisette-v3", "$appleDir\applekit\cmd\plumesign-wrapper" | Out-Null
        Copy-Item "$PSScriptRoot\appleseum-anisette\main.go" "$appleDir\applekit\cmd\anisette-v3\main.go"
        Copy-Item "$PSScriptRoot\plumesign-wrapper\main.go" "$appleDir\applekit\cmd\plumesign-wrapper\main.go"
        Push-Location "$appleDir\applekit"
        $env:CGO_ENABLED = "0"
        go build -trimpath -ldflags="-s -w" -o "$outDir\appleseum-anisette.exe" ./cmd/anisette-v3
        go build -trimpath -ldflags="-s -w" -o "$outDir\plumesign.exe" ./cmd/plumesign-wrapper
        Pop-Location

        Write-Host "==> Building patched native Windows plumesign.real.exe..."
        $plumeDir = Join-Path $work "plume"
        git clone --depth 1 --branch v2.7.1-patch.24 https://github.com/bitxeno/PlumeImpactor $plumeDir
        python "$PSScriptRoot\apply-v4.py" $plumeDir
        Push-Location $plumeDir
        cargo build -p plumesign --release
        Copy-Item "target\release\plumesign.exe" "$outDir\plumesign.real.exe"
        Pop-Location
        }

        Write-Host ""
        Write-Host "=================================================================="
        Write-Host "  Native Windows binaries ready in: $outDir"
        Write-Host "  1. Start: $outDir\appleseum-anisette.exe"
        Write-Host "  2. Copy plumesign.exe + plumesign.real.exe into your atvloadly folder"
        Write-Host "  3. Use this Anisette URL in atvloadly: http://127.0.0.1:$AnisettePort"
        Write-Host "=================================================================="
    } finally {
        Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
    }
    exit 0
}

# Docker Desktop mode (Windows)
if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    throw "Docker Desktop is not installed or not in PATH. Install Docker Desktop or use -NativeBuild."
}

$composeFile = "docker-compose.desktop.yml"
$expose = if ($PrivateAnisette) { "false" } else { "true" }
$envPath = Join-Path $PSScriptRoot ".env"
$managedKeys = @("COMPOSE_FILE", "HOST_IP", "ATVLOADLY_PORT", "ANISETTE_PORT", "ANISETTE_HOST_PORT", "EXPOSE_ANISETTE", "ATVLOADLY_DATA_DIR")
$extraEnv = @()
if (Test-Path $envPath) {
    foreach ($line in (Get-Content $envPath)) {
        if ($line -match '^\s*#') { $extraEnv += $line; continue }
        if ($line -match '^\s*([^#=\s]+)\s*=') {
            if ($managedKeys -notcontains $Matches[1]) { $extraEnv += $line }
        }
    }
}
@(
    "COMPOSE_FILE=$composeFile",
    "HOST_IP=$hostIp",
    "ATVLOADLY_PORT=$Port",
    "ANISETTE_PORT=$AnisettePort",
    "ANISETTE_HOST_PORT=$AnisettePort",
    "EXPOSE_ANISETTE=$expose",
    "ATVLOADLY_DATA_DIR=`"$DataDir`""
) + $extraEnv | Set-Content -Encoding ASCII $envPath

Push-Location $PSScriptRoot
try {
    $profileArgs = @()
    if ($AutoUpdate) {
        $profileArgs = @("--profile", "auto-update")
        Write-Host "==> Auto-updates enabled (Watchtower label-scoped daily check)."
    }
    if ($Build) {
        Write-Host "==> Building & starting avtloadly-patch + local Appleseum Anisette v3 server from source..."
        docker compose -f $composeFile @profileArgs up -d --build --remove-orphans --force-recreate
    } else {
        Write-Host "==> Pulling prebuilt multi-arch image (falling back to local build if unavailable)..."
        $prevPref = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        docker compose -f $composeFile @profileArgs pull atvloadly
        $pullOk = ($LASTEXITCODE -eq 0)
        if ($pullOk -and $AutoUpdate) {
            docker compose -f $composeFile @profileArgs pull watchtower
        }
        $ErrorActionPreference = $prevPref
        if ($pullOk) {
            docker compose -f $composeFile @profileArgs up -d --no-build --remove-orphans --force-recreate
        } else {
            Write-Host "==> Prebuilt image unavailable — building locally from source..."
            docker compose -f $composeFile @profileArgs up -d --build --remove-orphans --force-recreate
        }
    }

    if ($ResetAnisette) {
        Write-Host "==> Clearing old cached Anisette state..."
        docker exec atvloadly sh -c "rm -rf /data/PlumeImpactor/anisette/*"
    }
} finally {
    Pop-Location
}

Write-Host ""
Write-Host "=================================================================="
Write-Host "  avtloadly-patch + Appleseum Anisette v3 is running!"
Write-Host "  (Originally based on bitxeno/atvloadly)"
Write-Host "  avtloadly-patch Web UI: http://${hostIp}:${Port}"
if (-not $PrivateAnisette) {
    Write-Host "  Use this Anisette URL:  http://${hostIp}:${AnisettePort}"
    Write-Host "  (Inside container, auto-set to: http://127.0.0.1:$AnisettePort)"
} else {
    Write-Host "  Anisette (private):     http://127.0.0.1:$AnisettePort (loopback only)"
}
Write-Host "=================================================================="
Write-Host "Note: On Windows Docker Desktop, add your Apple TV by its LAN IP in the avtloadly-patch UI."
