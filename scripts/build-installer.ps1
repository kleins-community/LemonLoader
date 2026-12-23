[CmdletBinding()]
param(
    [string]$MelonData = '',
    [string]$Configuration = 'Release',
    [string]$DistDir = '',
    [string]$OutDir = '',
    [string]$AndroidSdkDirectory = '',
    [string]$JavaHome = '',
    [string]$KeystorePath = '',
    [string]$KeystoreAlias = '',
    [string]$KeystorePass = '',
    [string]$KeyPass = ''
)

$ErrorActionPreference = 'Stop'

$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$installer = Join-Path $repo 'installer'
if (-not $DistDir) { $DistDir = Join-Path $repo 'dist' }
if (-not $MelonData) { $MelonData = Join-Path $DistDir 'melon_data.zip' }

if (-not $AndroidSdkDirectory) { $AndroidSdkDirectory = $env:ANDROID_HOME }
if (-not $AndroidSdkDirectory) { $AndroidSdkDirectory = $env:ANDROID_SDK_ROOT }
if (-not $JavaHome) { $JavaHome = $env:JAVA_HOME }

if (-not $KeystorePath) { $KeystorePath = $env:LEMON_KEYSTORE_PATH }
if (-not $KeystoreAlias) { $KeystoreAlias = $env:LEMON_KEYSTORE_ALIAS }
if (-not $KeystorePass) { $KeystorePass = $env:LEMON_KEYSTORE_PASS }
if (-not $KeyPass) { $KeyPass = $env:LEMON_KEY_PASS }
if (-not $KeyPass) { $KeyPass = $KeystorePass }

function Step([string]$Message) {
    Write-Host "`n==> $Message" -ForegroundColor Cyan
}

Step 'Validating inputs'
if (-not (Test-Path $MelonData)) {
    throw "melon_data.zip not found: $MelonData. Run scripts/build-loader.ps1 first."
}
if (-not $AndroidSdkDirectory) { throw 'ANDROID_HOME is not set.' }
if (-not (Test-Path (Join-Path $AndroidSdkDirectory 'platforms'))) {
    throw "Invalid Android SDK directory: $AndroidSdkDirectory"
}
if ($JavaHome) { $env:JAVA_HOME = $JavaHome }
$env:ANDROID_HOME = $AndroidSdkDirectory
$env:ANDROID_SDK_ROOT = $AndroidSdkDirectory

$rawDir = Join-Path $installer 'App\Resources\Raw'
New-Item -ItemType Directory -Force -Path $rawDir | Out-Null
Copy-Item $MelonData (Join-Path $rawDir 'melon_data.zip') -Force
Write-Host "Using melon_data.zip: $MelonData"

Step 'Building installer (net8.0-android)'
$project = Join-Path $installer 'App\MelonLoader.Installer.App.csproj'
$binDir = if ($OutDir) { [IO.Path]::GetFullPath($OutDir) } else { Join-Path $installer "App\bin\$Configuration\net8.0-android" }
$outDirArg = $binDir.TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar) + [IO.Path]::DirectorySeparatorChar
$buildArgs = @(
    $project, '-c', $Configuration, '-f', 'net8.0-android',
    "-p:AndroidSdkDirectory=$AndroidSdkDirectory",
    "-p:JavaSdkDirectory=$JavaHome",
    '-p:AndroidKeyStore=false',
    '-p:AndroidPackageFormat=apk',
    "-p:OutDir=$outDirArg"
)
& dotnet build @buildArgs
if ($LASTEXITCODE -ne 0) { throw 'Installer build failed.' }
$unsigned = Get-ChildItem $binDir -Filter '*.apk' |
    Where-Object { $_.Name -notmatch '-Signed\.apk$' } |
    Sort-Object LastWriteTime |
    Select-Object -Last 1

if (-not $unsigned) { throw "No unsigned APK found in $binDir" }

New-Item -ItemType Directory -Force -Path $DistDir | Out-Null

if (-not $KeystorePath) {
    $outUnsigned = Join-Path $DistDir 'LemonLoaderInstaller-unsigned.apk'
    Copy-Item $unsigned.FullName $outUnsigned -Force
    Write-Host "`nNo keystore provided; wrote unsigned APK: $outUnsigned"
    exit 0
}

Step 'Signing APK'
if (-not (Test-Path $KeystorePath)) { throw "Keystore not found: $KeystorePath" }

$buildToolsRoot = Join-Path $AndroidSdkDirectory 'build-tools'
$buildTools = Get-ChildItem $buildToolsRoot -Directory |
    Sort-Object { try { [version]$_.Name } catch { [version]'0.0.0' } } |
    Select-Object -Last 1
if (-not $buildTools) { throw "No build-tools found under $buildToolsRoot" }

$zipAlign = Join-Path $buildTools.FullName 'zipalign.exe'
$apkSigner = Join-Path $buildTools.FullName 'apksigner.bat'
if (-not (Test-Path $zipAlign)) { throw "zipalign not found: $zipAlign" }
if (-not (Test-Path $apkSigner)) { throw "apksigner not found: $apkSigner" }

$aligned = Join-Path $DistDir 'LemonLoaderInstaller-aligned.apk'
$signed = Join-Path $DistDir 'LemonLoaderInstaller.apk'
if (Test-Path $aligned) { Remove-Item $aligned -Force }
if (Test-Path $signed) { Remove-Item $signed -Force }

& $zipAlign -p -f 4 $unsigned.FullName $aligned
if ($LASTEXITCODE -ne 0) { throw 'zipalign failed.' }

$env:LEMON_KEYSTORE_PASS = $KeystorePass
$env:LEMON_KEY_PASS = $KeyPass

$signArgs = @('sign', '--ks', $KeystorePath, '--ks-pass', 'env:LEMON_KEYSTORE_PASS')
if ($KeystoreAlias) { $signArgs += @('--ks-key-alias', $KeystoreAlias) }
$signArgs += @('--key-pass', 'env:LEMON_KEY_PASS')
$signArgs += @('--out', $signed, $aligned)

& $apkSigner @signArgs
if ($LASTEXITCODE -ne 0) { throw 'apksigner failed.' }

& $apkSigner verify $signed
if ($LASTEXITCODE -ne 0) { throw 'apksigner verify failed.' }

$sha = (Get-FileHash $signed -Algorithm SHA256).Hash
Write-Host "`nSigned APK: $signed"
Write-Host "SHA256: $sha"
