# Erstellt ZIP, Offline-Setup und Prüfsummen. Veröffentlichung und Signatur sind getrennt.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('x64','arm64')][string]$Architecture,
    [Parameter(Mandatory)][string]$Destination,
    [string]$Cache = (Join-Path $env:LOCALAPPDATA 'FavenioBuildCache')
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$version = [regex]::Match([IO.File]::ReadAllText("$PSScriptRoot/favenio.py"), '(?m)^__version__ = "(\d+\.\d+\.\d+)"').Groups[1].Value
if (!$version) { throw 'Missing version' }
$dir = [IO.Directory]::CreateDirectory($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)).FullName
$base = "Favenio-$version-windows-$Architecture"
$names = @("$base.zip","$base-Setup.exe","$base.sha256")
foreach ($name in $names) { if (Test-Path -LiteralPath "$dir/$name") { throw "Already exists: $name" } }
$temp = "$dir/.build-$([guid]::NewGuid())"
try {
    & "$PSScriptRoot/build-windows.ps1" -Architecture $Architecture -Destination "$temp/app" -Cache $Cache
    [IO.Compression.ZipFile]::CreateFromDirectory("$temp/app","$temp/$base.zip")
    & dotnet publish "$PSScriptRoot/windows/Setup" -c Release -r "win-$Architecture" --self-contained true "-p:ProductVersion=$version" "-p:PayloadZip=$temp/$base.zip" -o "$temp/setup" --nologo
    if ($LASTEXITCODE) { throw 'Setup build failed' }
    [IO.File]::Move("$temp/setup/Favenio.Setup.exe","$temp/$base-Setup.exe")
    $lines = foreach ($name in $names[0,1]) {
        (Get-FileHash -LiteralPath "$temp/$name").Hash.ToLowerInvariant() + '  ' + $name
    }
    [IO.File]::WriteAllText("$temp/$base.sha256",($lines -join "`n") + "`n",[Text.Encoding]::ASCII)
    foreach ($name in $names) { [IO.File]::Move("$temp/$name","$dir/$name") }
} finally { if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Recurse -Force } }
