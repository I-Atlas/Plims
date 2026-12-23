#Requires -Version 7.0
$ErrorActionPreference = 'Stop'
if (!$IsWindows -or [Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture -ne 'X64') {
    throw 'Run this script in native x64 PowerShell on Windows 11.'
}
$os = Get-CimInstance Win32_OperatingSystem
$cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
if ($os.ProductType -ne 1 -or [int]$os.BuildNumber -lt 22000 -or $cpu.Architecture -ne 9) {
    throw 'Expected a Windows 11 x64 workstation.'
}
Write-Output "$($os.Caption) build $($os.BuildNumber), $($cpu.Name)"

function Invoke-Cargo {
    & cargo @args
    if ($LASTEXITCODE -ne 0) { throw "Cargo failed ($LASTEXITCODE)" }
}

function Assert-X64Binary([string]$Path) {
    $reader = [IO.BinaryReader]::new([IO.File]::OpenRead($Path))
    try {
        $reader.BaseStream.Position = 0x3c
        $reader.BaseStream.Position = $reader.ReadUInt32()
        if ($reader.ReadUInt32() -ne 0x4550 -or $reader.ReadUInt16() -ne 0x8664) {
            throw "Expected an x64 PE binary at $Path"
        }
        Write-Output "x64 $Path"
    } finally { $reader.Dispose() }
}

Push-Location (Join-Path $PSScriptRoot '..')
$work = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
try {
    $rust = & rustc -vV
    $rust
    $target = 'x86_64-pc-windows-msvc'
    $pin = (Select-String '^channel = "(.+)"' rust-toolchain.toml).Matches.Groups[1].Value
    if ($rust -notcontains "host: $target" -or $rust -notcontains "release: $pin") {
        throw 'Rust host or version mismatch.'
    }
    $locked = (Get-FileHash Cargo.lock).Hash
    Invoke-Cargo --version
    Invoke-Cargo 'fmt' '--all' '--' '--check'
    Invoke-Cargo 'clippy' '--workspace' '--all-targets' '--locked' '--features' 'plims-windows/native-host' '--' '-D' 'warnings'
    Invoke-Cargo test --workspace --locked --features plims-windows/native-host
    Invoke-Cargo build --workspace --locked --target $target --features plims-windows/native-host
    $targetDir = (Invoke-Cargo metadata --locked --format-version 1 --no-deps | ConvertFrom-Json).target_directory
    New-Item -ItemType Directory -Path $work | Out-Null
    foreach ($name in 'corners.png', 'corrupt.png') {
        Copy-Item "specs/fixtures/$name" $work
    }
    foreach ($name in 'plims-windows', 'plims') {
        $exe = Join-Path $targetDir "$target/debug/$name.exe"
        Assert-X64Binary $exe
        $prefix = @()
        if ($name -eq 'plims') { $prefix += 'inspect' }
        $info = & $exe @prefix "$work/corners.png"
        if ($LASTEXITCODE -ne 0 -or $info -ne 'image/png 3x2 (94 bytes, transparency: true)') {
            throw "$name dimensions mismatch"
        }
        $info
        $errorOutput = & $exe @prefix "$work/corrupt.png" 2>&1
        if ($LASTEXITCODE -ne 3 -or "$errorOutput" -notmatch '^corrupt_media') {
            throw "$name corrupt input mismatch"
        }
        "$errorOutput"
    }
    foreach ($name in 'corners.png', 'corrupt.png') {
        if ((Get-FileHash "$work/$name").Hash -ne (Get-FileHash "specs/fixtures/$name").Hash) {
            throw 'Probe changed a source.'
        }
    }
    if ($locked -ne (Get-FileHash Cargo.lock).Hash) { throw 'Cargo.lock changed.' }
} finally {
    if (Test-Path $work) { Remove-Item -LiteralPath $work -Recurse -Force }
    Pop-Location
}
