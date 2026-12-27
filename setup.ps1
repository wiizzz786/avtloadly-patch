<#
.SYNOPSIS
  Windows setup script for atvloadly-appleseum-patch (Docker Desktop or native Windows build).

.EXAMPLE
  .\setup.ps1
  .\setup.ps1 -SelfHostedAnisette
  .\setup.ps1 -DataDir "C:\atvloadly\data" -ResetAnisette
  .\setup.ps1 -NativeBuild
#>
param(
    [switch]$SelfHostedAnisette,
    [switch]$NativeBuild,
    [string]$DataDir = "./data",
    [int]$Port = 5533,
    [int]$AnisettePort = 6969,
    [switch]$ResetAnisette
)

$ErrorActionPreference = "Stop"

if ($NativeBuild) {
    foreach ($tool in @("git", "go", "cargo", "python")) {
        if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) {
            throw "Required tool '$tool' not found in PATH for -NativeBuild."
        }
    }
    $outDir = Join-Path $PSScriptRoot "dist-windows"
    $work = Join-Path ([System.IO.Path]::GetTempPath()) ("atvloadly-patch-" + [System.Guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Force -Path $outDir, $work | Out-Null
    try {
        Write-Host "==> Building native Windows appleseum-anisette.exe + plumesign-wrapper.exe..."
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
        git clone --depth 1 --branch v2.7.1-patch.23 https://github.com/bitxeno/PlumeImpactor $plumeDir
        python "$PSScriptRoot\apply-v4.py" $plumeDir
        Push-Location $plumeDir
        cargo build -p plumesign --release
        Copy-Item "target\release\plumesign.exe" "$outDir\plumesign.real.exe"
        Pop-Location

        Write-Host ""
        Write-Host "Done! Native Windows binaries built in: $outDir"
        Write-Host "  1. Start: $outDir\appleseum-anisette.exe  (listens on 127.0.0.1:6969)"
        Write-Host "  2. In your atvloadly Windows install folder, back up the stock plumesign.exe and copy BOTH:"
        Write-Host "       $outDir\plumesign.exe       -> <atvloadly>\...\plumesign.exe"
        Write-Host "       $outDir\plumesign.real.exe  -> <atvloadly>\...\plumesign.real.exe"
        Write-Host "  3. Open atvloadly, set Anisette Server to http://127.0.0.1:6969, reset old Anisette data, and log in."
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
$envLines = @(
    "COMPOSE_FILE=$composeFile",
    "ATVLOADLY_PORT=$Port",
    "ANISETTE_HOST_PORT=$AnisettePort",
    "ATVLOADLY_DATA_DIR=$DataDir"
)

if ($SelfHostedAnisette) {
    $envLines += "ANISETTE_URL=http://appleseum-anisette:6969"
    $envLines += "COMPOSE_PROFILES=selfhosted-anisette"
} else {
    $envLines += "ANISETTE_URL="
    $envLines += "COMPOSE_PROFILES="
}

$envLines | Set-Content -Encoding ASCII (Join-Path $PSScriptRoot ".env")

Push-Location $PSScriptRoot
try {
    if ($SelfHostedAnisette) {
        Write-Host "==> Building & starting atvloadly + dedicated self-hosted Appleseum Anisette v3 container..."
        docker compose -f $composeFile --profile selfhosted-anisette up -d --build --force-recreate
    } else {
        Write-Host "==> Building & starting single self-contained atvloadly container (embedded loopback Anisette)..."
        docker compose -f $composeFile up -d --build --remove-orphans --force-recreate
    }

    if ($ResetAnisette) {
        Write-Host "==> Clearing old cached Anisette state..."
        docker exec atvloadly sh -c "rm -rf /data/PlumeImpactor/anisette/*"
    }
} finally {
    Pop-Location
}

Write-Host ""
Write-Host "Done!"
Write-Host "  atvloadly Web UI: http://127.0.0.1:$Port"
if ($SelfHostedAnisette) {
    Write-Host "  Self-hosted Anisette v3 URL (LAN/other apps): http://127.0.0.1:$AnisettePort"
    Write-Host "  atvloadly Anisette URL: http://appleseum-anisette:6969 (auto-configured)"
} else {
    Write-Host "  Anisette mode: embedded loopback inside atvloadly (http://127.0.0.1:6969)"
}
Write-Host "  Note: On Windows Docker Desktop, add your Apple TV by its LAN IP in the atvloadly UI."
