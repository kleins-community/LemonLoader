[CmdletBinding()]
param(
    [string]$Configuration = 'Release',
    [switch]$SkipManaged,
    [switch]$SkipRust,
    [switch]$SkipVerify
)

$ErrorActionPreference = 'Stop'

& (Join-Path $PSScriptRoot 'build-loader.ps1') -Configuration $Configuration -SkipManaged:$SkipManaged -SkipRust:$SkipRust -SkipVerify:$SkipVerify
if ($LASTEXITCODE -ne 0) { throw 'build-loader.ps1 failed.' }

& (Join-Path $PSScriptRoot 'build-installer.ps1') -Configuration $Configuration
if ($LASTEXITCODE -ne 0) { throw 'build-installer.ps1 failed.' }
