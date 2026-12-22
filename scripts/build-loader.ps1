[CmdletBinding()]
param(
    [string]$Configuration = 'Release',
    [string]$DistDir = '',
    [string]$BaseMelonData = '',
    [switch]$SkipManaged,
    [switch]$SkipRust,
    [switch]$SkipVerify
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem

$repo = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
if (-not $DistDir) { $DistDir = Join-Path $repo 'dist' }

$baseUrl = 'https://github.com/LemonLoader/MelonLoader/releases/download/0.6.5.1/melon_data.zip'
$baseSha256 = '1C8BAB9B0BF7A462F5EFE03E8DC253F0F520357915641669D0910F6A9800F3A6'

$work = Join-Path $repo 'obj\melon_data_build'
$baseZip = if ($BaseMelonData) { $BaseMelonData } else { Join-Path $repo 'obj\melon_data_base.zip' }
$rustOut = if ($env:CARGO_TARGET_DIR) {
    Join-Path $env:CARGO_TARGET_DIR 'aarch64-linux-android\release'
} else {
    Join-Path $repo 'target\aarch64-linux-android\release'
}

function Step([string]$Message) {
    Write-Host "`n==> $Message" -ForegroundColor Cyan
}

function Copy-Overlay([string]$Source, [string]$Destination) {
    if (-not (Test-Path $Source)) { throw "Source directory not found: $Source" }
    $root = (Resolve-Path $Source).Path
    New-Item -ItemType Directory -Force -Path $Destination | Out-Null
    Get-ChildItem $Source -Recurse -File | ForEach-Object {
        $rel = $_.FullName.Substring($root.Length + 1)
        $target = Join-Path $Destination $rel
        New-Item -ItemType Directory -Force -Path (Split-Path $target) | Out-Null
        Copy-Item $_.FullName $target -Force
    }
}

function Publish-MonoRefs([string]$SourceDir, [string]$Tfm, [string[]]$Names) {
    foreach ($name in $Names) {
        $source = Join-Path $SourceDir $name
        if (-not (Test-Path $source)) { continue }

        $proj = $name -replace '\.dll$', ''
        $destDir = Join-Path $repo "External\MonoMod\artifacts\bin\$proj\release_$Tfm"
        New-Item -ItemType Directory -Force -Path $destDir | Out-Null
        Copy-Item $source (Join-Path $destDir $name) -Force
    }
}

# 环境检查
Step 'Checking tools'
foreach ($tool in 'dotnet', 'cargo', 'rustup') {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) {
        throw "Missing required tool: $tool"
    }
}
if (-not $SkipRust) {
    if (-not $env:ANDROID_NDK_HOME) { throw 'ANDROID_NDK_HOME is not set.' }
    if (-not (Test-Path (Join-Path $env:ANDROID_NDK_HOME 'toolchains\llvm'))) {
        throw "Invalid ANDROID_NDK_HOME: $env:ANDROID_NDK_HOME"
    }
    if (-not (Get-Command cargo-ndk -ErrorAction SilentlyContinue)) {
        throw 'cargo-ndk not found. Install with: cargo install cargo-ndk'
    }
}

# 固定版本官方包
Step 'Preparing base melon_data.zip'
if (-not (Test-Path $baseZip)) {
    New-Item -ItemType Directory -Force -Path (Split-Path $baseZip) | Out-Null
    Write-Host "Downloading $baseUrl"
    Invoke-WebRequest -Uri $baseUrl -OutFile $baseZip -UseBasicParsing
}
$baseHash = (Get-FileHash $baseZip -Algorithm SHA256).Hash
if ($baseHash -ne $baseSha256) {
    throw "Base melon_data.zip SHA256 mismatch. Expected $baseSha256, got $baseHash"
}

if (Test-Path $work) { Remove-Item $work -Recurse -Force }
New-Item -ItemType Directory -Force -Path $work | Out-Null
[IO.Compression.ZipFile]::ExtractToDirectory($baseZip, $work)

# 补齐 MonoMod 编译引用
Step 'Populating MonoMod build references'
$netNames = 'MonoMod.Backports.dll', 'MonoMod.Core.dll', 'MonoMod.ILHelpers.dll',
            'MonoMod.RuntimeDetour.dll', 'MonoMod.Utils.dll', 'MonoMod.Patcher.dll', 'MonoMod.Iced.dll'
$genNames = 'MonoMod.Backports.dll', 'MonoMod.Core.dll', 'MonoMod.ILHelpers.dll',
            'MonoMod.RuntimeDetour.dll', 'MonoMod.Utils.dll'

Publish-MonoRefs (Join-Path $work 'MelonLoader\net8') 'net8.0' $netNames
Publish-MonoRefs (Join-Path $work 'MelonLoader\net35') 'net35' $netNames

$generatorDir = Join-Path $work 'MelonLoader\Dependencies\Il2CppAssemblyGenerator'
Publish-MonoRefs $generatorDir 'netstandard2.0' $genNames
Publish-MonoRefs $generatorDir 'net6.0' $genNames

$baseBackportsHash = (Get-FileHash (Join-Path $work 'MelonLoader\net8\MonoMod.Backports.dll') -Algorithm SHA256).Hash

# 构建
if (-not $SkipManaged) {
    Step 'Building MelonLoader (net8)'
    & dotnet build (Join-Path $repo 'MelonLoader\MelonLoader.csproj') -c $Configuration -f net8
    if ($LASTEXITCODE -ne 0) { throw 'MelonLoader build failed.' }

    Step 'Building MelonLoader.NativeHost (net8)'
    $nativeHostOut = Join-Path $repo 'obj\nativehost_build'
    if (Test-Path $nativeHostOut) { Remove-Item $nativeHostOut -Recurse -Force }
    & dotnet build (Join-Path $repo 'MelonLoader.NativeHost\MelonLoader.NativeHost.csproj') -c $Configuration -f net8 -o $nativeHostOut
    if ($LASTEXITCODE -ne 0) { throw 'MelonLoader.NativeHost build failed.' }
    $melonOutput = Join-Path $repo "MelonLoader\Output\$Configuration\MelonLoader\net8"
    foreach ($file in 'MelonLoader.NativeHost.dll', 'MelonLoader.NativeHost.deps.json', 'MelonLoader.runtimeconfig.json') {
        $source = Join-Path $nativeHostOut $file
        if (-not (Test-Path $source)) { throw "Missing NativeHost build output: $source" }
        Copy-Item $source (Join-Path $melonOutput $file) -Force
    }

    Step 'Building SupportModules/Il2Cpp'
    & dotnet build (Join-Path $repo 'Dependencies\SupportModules\Il2Cpp\Il2Cpp.csproj') -c $Configuration
    if ($LASTEXITCODE -ne 0) { throw 'SupportModules/Il2Cpp build failed.' }

    Step 'Building Il2CppAssemblyGenerator'
    & dotnet build (Join-Path $repo 'Dependencies\Il2CppAssemblyGenerator\Il2CppAssemblyGenerator.csproj') -c $Configuration -f net8
    if ($LASTEXITCODE -ne 0) { throw 'Il2CppAssemblyGenerator build failed.' }
}

if (-not $SkipRust) {
    Step 'Building libmain.so and libBootstrap.so'
    rustup target add aarch64-linux-android --toolchain 1.80.0 | Out-Null
    Push-Location $repo
    try {
        & cargo ndk -t arm64-v8a build --release -p main -p Bootstrap --locked
        if ($LASTEXITCODE -ne 0) { throw 'cargo ndk build failed.' }
    }
    finally { Pop-Location }

    foreach ($lib in 'libmain.so', 'libBootstrap.so') {
        $source = Join-Path $rustOut $lib
        if (-not (Test-Path $source)) { throw "Missing Rust output: $source" }
    }
}

Step 'Assembling melon_data payload'
if (-not $SkipRust) {
    Copy-Item (Join-Path $rustOut 'libmain.so') (Join-Path $work 'native\libmain.so') -Force
    Copy-Item (Join-Path $rustOut 'libBootstrap.so') (Join-Path $work 'native\libBootstrap.so') -Force
}

if (-not $SkipManaged) {
    Copy-Overlay (Join-Path $repo "MelonLoader\Output\$Configuration\MelonLoader\net8") `
                 (Join-Path $work 'MelonLoader\net8')
    Copy-Overlay (Join-Path $repo "Dependencies\SupportModules\Il2Cpp\Output\$Configuration\MelonLoader\Dependencies\SupportModules") `
                 (Join-Path $work 'MelonLoader\Dependencies\SupportModules')
    Copy-Overlay (Join-Path $repo "Dependencies\Il2CppAssemblyGenerator\Output\$Configuration\MelonLoader\Dependencies\Il2CppAssemblyGenerator") `
                 (Join-Path $work 'MelonLoader\Dependencies\Il2CppAssemblyGenerator')
}

if (-not $SkipVerify) {
    Step 'Verifying payload versions'
    $csproj = Get-Content (Join-Path $repo 'MelonLoader\MelonLoader.csproj') -Raw
    if ($csproj -match '<Version>([^<]+)</Version>') {
        $expected = $Matches[1]
        $expectedVersion = [version]$expected
    } else {
        throw 'Could not determine MelonLoader version from csproj.'
    }

    foreach ($rel in @(
        'MelonLoader\net8\MelonLoader.dll',
        'MelonLoader\Dependencies\SupportModules\Il2Cpp.dll',
        'MelonLoader\Dependencies\Il2CppAssemblyGenerator\Il2CppAssemblyGenerator.dll'
    )) {
        $path = Join-Path $work $rel
        if (-not (Test-Path $path)) { throw "Missing payload file: $rel" }
        $version = [Reflection.AssemblyName]::GetAssemblyName($path).Version
        if ($version.Major -ne $expectedVersion.Major -or
            $version.Minor -ne $expectedVersion.Minor -or
            $version.Build -ne $expectedVersion.Build) {
            throw "Version mismatch for ${rel}: $version (expected $expectedVersion)"
        }
        Write-Host "  $rel -> $version"
    }

    $backportsPath = Join-Path $work 'MelonLoader\net8\MonoMod.Backports.dll'
    $backportsHash = (Get-FileHash $backportsPath -Algorithm SHA256).Hash
    if ($backportsHash -ne $baseBackportsHash) {
        throw "MonoMod.Backports variant mismatch: expected the base net8 build ($baseBackportsHash), got $backportsHash"
    }
    Write-Host '  MonoMod.Backports -> base net8 build'

    $nativeHostDepsPath = Join-Path $work 'MelonLoader\net8\MelonLoader.NativeHost.deps.json'
    $nativeHostDeps = Get-Content $nativeHostDepsPath -Raw
    if ($nativeHostDeps -notmatch 'Il2CppInterop\.HarmonySupport') {
        throw 'MelonLoader.NativeHost.deps.json does not include Il2CppInterop.HarmonySupport'
    }
    Write-Host '  MelonLoader.NativeHost.deps.json -> includes Il2CppInterop.HarmonySupport'
}

# 打包
Step 'Packaging melon_data.zip'
New-Item -ItemType Directory -Force -Path $DistDir | Out-Null
$outZip = Join-Path $DistDir 'melon_data.zip'
if (Test-Path $outZip) { Remove-Item $outZip -Force }
[IO.Compression.ZipFile]::CreateFromDirectory($work, $outZip, [IO.Compression.CompressionLevel]::Optimal, $false)

$sha = (Get-FileHash $outZip -Algorithm SHA256).Hash
Write-Host "`nmelon_data.zip: $outZip ($((Get-Item $outZip).Length) bytes)"
Write-Host "SHA256: $sha"
