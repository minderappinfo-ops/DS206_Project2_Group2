# Usage: powershell -ExecutionPolicy Bypass -File docker\start.ps1 [compose args]   (default: up -d)
# Creates sql_server_config.cfg from the template with a random password on first run.
$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$RepoDir   = Split-Path -Parent $ScriptDir
$CfgFile   = if ($env:SQL_SERVER_CONFIG) { $env:SQL_SERVER_CONFIG } else { Join-Path $RepoDir "sql_server_config.cfg" }
$Template  = Join-Path $RepoDir "sql_server_config.cfg.example"

function Get-CfgValue([string]$Key) {
    $inSection = $false
    foreach ($line in Get-Content $CfgFile) {
        if ($line -match '^\s*\[(.+)\]\s*$') { $inSection = ($Matches[1] -eq 'sql_server'); continue }
        if ($inSection -and $line -match "^\s*$Key\s*=\s*(.*)$") { return $Matches[1].Trim() }
    }
    return ""
}

if (-not (Test-Path $CfgFile)) {
    Copy-Item $Template $CfgFile
    Write-Host "Created $CfgFile from the template (git-ignored)."
}

$Password = Get-CfgValue "password"
if ([string]::IsNullOrEmpty($Password) -or $Password -eq "CHANGE_ME") {
    $chars = [char[]]'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789'
    $bytes = New-Object byte[] 20
    [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    $core = -join ($bytes | ForEach-Object { $chars[$_ % $chars.Length] })
    $Password = "Ds206#${core}a9"
    (Get-Content $CfgFile) -replace '^\s*password\s*=.*$', "password = $Password" | Set-Content $CfgFile
    Write-Host "Generated a random SA password and stored it in $CfgFile (never printed, never committed)."
}

$Server = Get-CfgValue "server"
if (-not $env:MSSQL_SA_PASSWORD) { $env:MSSQL_SA_PASSWORD = $Password }
if (-not $env:MSSQL_USER) { $u = Get-CfgValue "username"; $env:MSSQL_USER = if ($u) { $u } else { "sa" } }
if (-not $env:MSSQL_PORT -and $Server -match ',(\d+)$') { $env:MSSQL_PORT = $Matches[1] }

$ComposeArgs = if ($args.Count -eq 0) { @("up", "-d") } else { $args }
docker compose -f (Join-Path $ScriptDir "docker-compose.yml") @ComposeArgs
exit $LASTEXITCODE
