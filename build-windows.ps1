# Erstellt ein neues, portables Programmverzeichnis. Kein Installationsschritt.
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
$bundle = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)
if (Test-Path -LiteralPath $bundle) { throw "Destination already exists: $bundle" }
$Cache = [IO.Directory]::CreateDirectory($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Cache)).FullName
function Get-Archive([string]$Url,[string]$Sha256) {
    $target = Join-Path $Cache ([IO.Path]::GetFileName($Url))
    if (!(Test-Path -LiteralPath $target)) {
        $temp = "$target.$([guid]::NewGuid()).part"
        try {
            & curl.exe -fsSL --proto '=https' --proto-redir '=https' -o $temp $Url
            if ($LASTEXITCODE -or (Get-FileHash -LiteralPath $temp).Hash -ne $Sha256) { throw "Download failed: $Url" }
            [IO.File]::Move($temp,$target)
        } finally { [IO.File]::Delete($temp) }
    }
    if ((Get-FileHash -LiteralPath $target).Hash -ne $Sha256) { throw "Checksum mismatch: $target" }
    return $target
}
$python = if ($Architecture -eq 'arm64') {
    Get-Archive 'https://www.python.org/ftp/python/3.15.3/python-3.15.3-embed-arm64.zip' '6f31ac98574250e30522ca0e09fce5b1489ac89857b84091c0ec7955afee87d2'
} else {
    Get-Archive 'https://www.python.org/ftp/python/3.15.3/python-3.15.3-embed-amd64.zip' '7a81e95e5d28752c0a22b3eb6511738ce22749c78d58785bcd41678477b1be50'
}
$pdf = (Get-Content -Raw -LiteralPath "$PSScriptRoot/windows/pdfium.json" | ConvertFrom-Json).$Architecture
$archive = Get-Archive $pdf.url $pdf.sha256
$work = "$bundle.$([guid]::NewGuid())"
$stage = "$work/bundle"
try {
    foreach ($dir in 'pdf','bundle/engine','bundle/Licenses/DotNet','bundle/Licenses/PDFium/licenses') {
        [void][IO.Directory]::CreateDirectory("$work/$dir")
    }
    foreach ($project in 'App','Cli','Document') {
        & dotnet publish "$PSScriptRoot/windows/$project" -c Release -r "win-$Architecture" --self-contained true "-p:ProductVersion=$version" -o "$work/$project" --nologo
        if ($LASTEXITCODE) { throw "Cannot publish $project" }
        foreach ($file in (Get-ChildItem "$work/$project" -File -Recurse)) {
            $relative = [IO.Path]::GetRelativePath("$work/$project",$file.FullName)
            $target = Join-Path $stage $relative
            if (Test-Path -LiteralPath $target) {
                if ((Get-FileHash -LiteralPath $target).Hash -ne (Get-FileHash -LiteralPath $file.FullName).Hash) { throw "Runtime conflict: $relative" }
            } else {
                [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
                [IO.File]::Move($file.FullName,$target)
            }
        }
    }
    Copy-Item "$stage/Favenio.exe" "$stage/FavenioQuick.exe"
    Copy-Item "$PSScriptRoot/favenio.py","$PSScriptRoot/favenio_native.py","$PSScriptRoot/windows/engine_actions.py" "$stage/engine"
    Copy-Item "$PSScriptRoot/LICENSE","$PSScriptRoot/windows/THIRD-PARTY-NOTICES.txt" $stage
    Copy-Item "$PSScriptRoot/windows/Setup/LICENSE.PoorMansText.txt" "$stage/Licenses/PoorMansText.txt"
    [IO.Compression.ZipFile]::ExtractToDirectory($python,"$stage/python")
    & tar.exe -xf $archive -C "$work/pdf"
    if ($LASTEXITCODE) { throw 'PDFium extraction failed' }
    $revision = (Get-Content -Raw -LiteralPath "$work/pdf/revinfo.json" | ConvertFrom-Json).pdfium.rev
    if ($revision -cne $pdf.source.Split('/')[-1]) { throw "PDFium source revision mismatch: $Architecture" }
    $expectedLicenses = $pdf.files.PSObject.Properties.Name | Where-Object { $_ -clike 'licenses/*' }
    $actualLicenses = Get-ChildItem -LiteralPath "$work/pdf/licenses" -File -Recurse | ForEach-Object {
        [IO.Path]::GetRelativePath("$work/pdf", $_.FullName).Replace('\', '/')
    }
    if (Compare-Object @($expectedLicenses) @($actualLicenses) -CaseSensitive) {
        throw "PDFium license inventory mismatch: $Architecture"
    }
    foreach ($entry in $pdf.files.PSObject.Properties) {
        Copy-Item -LiteralPath "$work/pdf/$($entry.Name)" -Destination "$stage/$($entry.Value)"
    }
    # Lizenztexte aus genau den verwendeten Laufzeitpaketen übernehmen.
    $deps = Get-Content -Raw -LiteralPath "$stage/Favenio.deps.json" | ConvertFrom-Json
    $runtime = ($deps.libraries.psobject.Properties.Name | Where-Object { $_ -like "runtimepack.Microsoft.NETCore.App.Runtime.win-$Architecture/*" }).Split('/')[1]
    $nuget = if ($env:NUGET_PACKAGES) { $env:NUGET_PACKAGES } else { "$HOME/.nuget/packages" }
    $net = "$nuget/microsoft.netcore.app.runtime.win-$Architecture/$runtime"
    Copy-Item "$net/LICENSE.TXT","$net/THIRD-PARTY-NOTICES.TXT" "$stage/Licenses/DotNet"
    Copy-Item "$nuget/microsoft.windowsdesktop.app.runtime.win-$Architecture/$runtime/LICENSE" "$stage/Licenses/DotNet/Desktop-LICENSE.txt"
    foreach ($name in 'Favenio.exe','FavenioQuick.exe','favenio-cli.exe','Favenio.Document.exe','python/python.exe','pdfium.dll') {
        $reader = [IO.BinaryReader]::new([IO.File]::OpenRead("$stage/$name"))
        try {
            $reader.BaseStream.Position = 60
            $reader.BaseStream.Position = $reader.ReadInt32()
            $machine = if ($Architecture -eq 'arm64') { 0xaa64 } else { 0x8664 }
            if ($reader.ReadUInt32() -ne 0x4550 -or $reader.ReadUInt16() -ne $machine) { throw "Architecture mismatch: $name" }
        } finally { $reader.Dispose() }
    }
    [IO.Directory]::Move($stage,$bundle)
} finally { if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force } }
