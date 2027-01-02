# Adaptiert aus Poor Man's Text. Herkunft und WTFPL siehe LICENSE.PoorMansText.txt.
param(
    [Parameter(Mandatory = $true)][string]$Setup,
    [Parameter(Mandatory = $true)][string]$Upgrade,
    [string]$PortableZip,
    [switch]$TestInterruptions
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$Setup = (Resolve-Path -LiteralPath $Setup).ProviderPath
$Upgrade = (Resolve-Path -LiteralPath $Upgrade).ProviderPath
if ($PortableZip) { $PortableZip = (Resolve-Path -LiteralPath $PortableZip).ProviderPath }

$base = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Favenio'
$applications = Join-Path $base 'Application'
$control = Join-Path $base 'Installer'
$state = Join-Path $control 'state.json'
$manager = Join-Path $control 'Favenio.Setup.exe'
$settings = Join-Path $base 'settings.json'
$uninstallKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Favenio'
$selected = 'HKCU:\Software\Classes\Directory\shell'
$background = 'HKCU:\Software\Classes\Directory\Background\shell'
$verbs = @(
    @{ Key = "$selected\Favenio.Search"; Launch = 'launch-gui'; Folder = '%1' },
    @{ Key = "$selected\Favenio.QuickSearch"; Launch = 'launch-quick'; Folder = '%1' },
    @{ Key = "$background\Favenio.Search"; Launch = 'launch-gui'; Folder = '%V' },
    @{ Key = "$background\Favenio.QuickSearch"; Launch = 'launch-quick'; Folder = '%V' }
)
$programs = [Environment]::GetFolderPath('Programs')
$startLink = Join-Path $programs 'Favenio.lnk'
$quickLink = Join-Path $programs 'Favenio Quick.lnk'
$sentinel = 'favenio-setup-test-' + [Guid]::NewGuid().ToString('N')
$settingsText = '{"setupTest":"' + $sentinel + '"}'
$foreignName = 'FavenioTestForeignValue'
$foreignKey = $verbs[0].Key
$oldDirectory = $null
$newDirectory = $null
$changedHash = $null
$changed = $null

function Assert-True([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Invoke-InterruptedSetup([string]$Point, [string[]]$Arguments, [int]$ExpectedExit = 90) {
    $previous = $env:FAVENIO_SETUP_TEST
    try {
        $env:FAVENIO_SETUP_TEST = $Point
        Invoke-Setup $Upgrade $Arguments $ExpectedExit
    }
    finally { $env:FAVENIO_SETUP_TEST = $previous }
}

function Invoke-Setup([string]$Executable, [string[]]$Arguments, [int]$ExpectedExit = 0) {
    $start = [Diagnostics.ProcessStartInfo]::new($Executable, ($Arguments -join ' '))
    $start.UseShellExecute = $false
    $start.RedirectStandardError = $true
    $process = [Diagnostics.Process]::Start($start)
    $errors = $process.StandardError.ReadToEndAsync()
    try {
        Assert-True ($process.WaitForExit(300000)) "Setup did not exit within five minutes: $Executable"
        if ($process.ExitCode -ne $ExpectedExit) {
            throw ('{0} {1} exited with {2}: {3}' -f $Executable, ($Arguments -join ' '), $process.ExitCode,
                $errors.GetAwaiter().GetResult())
        }
    }
    finally { $process.Dispose() }
}

function Assert-Text([string]$Path, [string]$Expected) {
    Assert-True ([IO.File]::ReadAllText($Path) -ceq $Expected) "Unexpected file content at $Path"
}

function Assert-Explorer([string]$MainLabel) {
    foreach ($verb in $verbs) {
        $command = (Get-Item -LiteralPath (Join-Path $verb.Key 'command')).GetValue('')
        $expected = '"{0}" {1} --directory "{2}\."' -f $manager, $verb.Launch, $verb.Folder
        Assert-True ($command -ceq $expected) "Unexpected Explorer command at $($verb.Key): $command"
    }
    Assert-True ((Get-ItemPropertyValue -LiteralPath $verbs[0].Key -Name MUIVerb) -ceq $MainLabel) 'Unexpected Explorer menu language'
}

function Assert-Shortcut([string]$Path, [string]$Launch) {
    $shell = New-Object -ComObject WScript.Shell
    try {
        $shortcut = $shell.CreateShortcut($Path)
        try {
            Assert-True ($shortcut.TargetPath -eq $manager -and $shortcut.Arguments -ceq $Launch) "Unexpected shortcut target: $Path"
        }
        finally { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shortcut) }
    }
    finally { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell) }
}

function Assert-PortableBundle([string]$Directory, [string]$Bundle) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [IO.Compression.ZipFile]::OpenRead($Bundle)
    try {
        $prefix = $Directory.TrimEnd('\') + '\'
        $files = [IO.Directory]::GetFiles($prefix, '*', [IO.SearchOption]::AllDirectories)
        $entries = @($archive.Entries | Where-Object { $_.Name -ne '' })
        Assert-True ($files.Length -eq $entries.Count) 'Installed file count differs from the portable ZIP'
        foreach ($file in $files) {
            $relative = $file.Substring($prefix.Length).Replace('\', '/')
            $entry = $archive.GetEntry($relative)
            Assert-True ($null -ne $entry) "Installed file missing from portable ZIP: $relative"
            $stream = $entry.Open()
            try { $expected = (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash }
            finally { $stream.Dispose() }
            Assert-True ((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -eq $expected) "Installed file differs from portable ZIP: $relative"
        }
        Write-Output "Verified $($files.Length) installed files against the portable ZIP."
    }
    finally { $archive.Dispose() }
}

function Wait-ImageRelease([string]$Path) {
    # Windows hält emulierte EXEs fallweise nach Prozessende im XtaCache.
    $elapsed = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        try {
            $handle = [IO.File]::Open($Path, 'Open', 'Read', 'None')
            $handle.Dispose()
            return
        }
        catch [IO.IOException] {
            if (($_.Exception.GetBaseException().HResult -band 0xffff) -ne 32 -or
                $elapsed.Elapsed.TotalSeconds -ge 120) { throw }
            Start-Sleep -Milliseconds 500
        }
    }
}

function New-PreparedBundle([bool]$Moved) {
    $id = [Guid]::NewGuid().ToString('N')
    $directory = "favenio-1.0.0-$id"
    $location = Join-Path $applications $(if ($Moved) { $directory } else { ".stage-$id" })
    [IO.Directory]::CreateDirectory($location) | Out-Null
    $file = Join-Path $location 'fixture.txt'
    [IO.File]::WriteAllText($file, $sentinel)
    $entry = @{
        Directory = $directory; Version = '1.0.0'
        Files = @{ 'fixture.txt' = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash }; Directories = @()
    }
    $serialized = [IO.File]::ReadAllText($state)
    $empty = '"PreparedApplication": null'
    Assert-True ($serialized.Contains($empty)) 'Fixture needs an idle PreparedApplication journal'
    [IO.File]::WriteAllText($state, $serialized.Replace($empty, '"PreparedApplication": ' + ($entry | ConvertTo-Json -Compress -Depth 10)))
    return $location
}

function Remove-TestFile([string]$Path, [string]$Expected) {
    if ((Test-Path -LiteralPath $Path -PathType Leaf) -and [IO.File]::ReadAllText($Path) -ceq $Expected) {
        [IO.File]::Delete($Path)
    }
}

function Remove-EmptyTestDirectory([string]$Path) {
    if ((Test-Path -LiteralPath $Path -PathType Container) -and -not (Get-ChildItem -LiteralPath $Path -Force | Select-Object -First 1)) {
        [IO.Directory]::Delete($Path, $false)
    }
}

foreach ($path in @($base, $uninstallKey, $startLink, $quickLink) + @($verbs | ForEach-Object Key)) {
    if (Test-Path -LiteralPath $path) {
        throw "Run in a disposable Windows user account. Existing artifact was preserved: $path"
    }
}
$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
$machinePath = [Environment]::GetEnvironmentVariable('Path', 'Machine')
$language = [Environment]::GetEnvironmentVariable('FAVENIO_LANG', 'Process')
$testFailure = $null
$cleanupFailure = $null
$changedRecovery = $null
try {
    [IO.Directory]::CreateDirectory($base) | Out-Null
    [IO.File]::WriteAllText($settings, $settingsText)
    if ($TestInterruptions) {
        $first = @('install', '--silent', '--no-start-menu', '--no-explorer')
        Invoke-InterruptedSetup 'SetValue:DisplayVersion' $first
        Invoke-InterruptedSetup 'SetValue:InstallLocation' $first
        Invoke-Setup $Upgrade $first
        Invoke-Setup $Upgrade @('uninstall', '--silent')
        Assert-True (-not (Test-Path -LiteralPath $uninstallKey)) 'First registration could not be recovered'
    }
    Invoke-Setup $Setup @('install', '--silent', '--lang', 'en', '--no-start-menu', '--no-explorer')
    Assert-True (Test-Path -LiteralPath $manager) 'Setup did not install the local setup manager'
    Assert-True (Test-Path -LiteralPath $uninstallKey) 'The uninstaller is not registered'
    foreach ($optional in @($startLink, $quickLink) + @($verbs | ForEach-Object Key)) {
        Assert-True (-not (Test-Path -LiteralPath $optional)) "Installation enabled an integration that was disabled: $optional"
    }

    [IO.File]::WriteAllText($startLink, $sentinel)
    $env:FAVENIO_LANG = 'de'
    Invoke-Setup $Setup @('install', '--silent', '--start-menu', '--explorer')
    Assert-Text $startLink $sentinel
    Assert-Shortcut $quickLink 'launch-quick'
    Assert-Explorer 'Mit Favenio durchsuchen'
    Remove-TestFile $startLink $sentinel
    Invoke-Setup $Setup @('install', '--silent')
    Assert-Shortcut $startLink 'launch-gui'
    [IO.File]::WriteAllText($startLink, $sentinel)

    New-ItemProperty -LiteralPath $foreignKey -Name $foreignName -Value $sentinel -PropertyType String | Out-Null
    if ($TestInterruptions) {
        Invoke-Setup $Setup @('install', '--silent', '--no-explorer')
    }
    $before = Get-ItemProperty -LiteralPath $uninstallKey
    $oldDirectory = $before.InstallLocation
    Assert-True ($before.UninstallString -ceq ('"' + $manager + '" uninstall')) 'Unexpected registered uninstall command'
    Invoke-Setup $Upgrade @('install', '--silent', '--update-from', '0.0.0') 1
    Invoke-Setup $Upgrade @('install', '--silent', '--update-from', $before.DisplayVersion, '--update-to', '0.0.0') 1
    Assert-True ((Get-ItemPropertyValue -LiteralPath $uninstallKey -Name InstallLocation) -eq $oldDirectory) 'Setup accepted the wrong installed predecessor'
    Set-ItemProperty -LiteralPath $uninstallKey -Name DisplayVersion -Value $sentinel
    Invoke-Setup $Upgrade @('install', '--silent') 1
    Assert-True ((Get-ItemPropertyValue -LiteralPath $uninstallKey -Name DisplayVersion) -eq $sentinel) 'Setup overwrote a changed Windows value'
    Set-ItemProperty -LiteralPath $uninstallKey -Name DisplayVersion -Value $before.DisplayVersion

    $oldSentinel = Join-Path $oldDirectory ($sentinel + '.txt')
    [IO.File]::WriteAllText($oldSentinel, $sentinel)
    $changed = Join-Path $oldDirectory 'favenio-cli.exe'
    [IO.File]::AppendAllText($changed, $sentinel)
    $changedHash = (Get-FileHash -LiteralPath $changed -Algorithm SHA256).Hash
    $stagedBundle = New-PreparedBundle $false
    $heldQuick = [IO.File]::Open((Join-Path $oldDirectory 'FavenioQuick.exe'), 'Open', 'Read', 'Read')
    try {
        $update = @('install', '--silent', '--lang', 'en', '--update-from', $before.DisplayVersion)
        if ($TestInterruptions) {
            $savedState = [IO.File]::ReadAllText($state)
            $unknown = $savedState -replace '("NoticeHash": ")[0-9a-fA-F]{64}', ('${1}' + ('0' * 64))
            Assert-True ($unknown -cne $savedState) 'Missing consent fixture'
            [IO.File]::WriteAllText($state, $unknown)
            Invoke-Setup $Upgrade $update 3
            [IO.File]::WriteAllText($state, $savedState)
            Invoke-InterruptedSetup 'Pending' ($update + '--explorer')
            $pendingHash = (Get-FileHash -LiteralPath $state).Hash
            Invoke-Setup $Upgrade @('install', '--silent', '--update-from', '0.0.0') 1
            Assert-True ((Get-FileHash -LiteralPath $state).Hash -eq $pendingHash) 'Wrong predecessor advanced pending update'
            Invoke-InterruptedSetup 'RegistrationPending' $update
            Invoke-Setup $Upgrade @('install', '--silent', '--update-from', '0.0.0') 1
            Invoke-InterruptedSetup 'SetValue:DisplayVersion' $update
            $partial = Get-ItemProperty -LiteralPath $uninstallKey
            Assert-True ($partial.DisplayVersion -ne $before.DisplayVersion -and $partial.InstallLocation -eq $oldDirectory) 'The test did not interrupt the upgrade between version and location'
            $env:FAVENIO_LANG = 'en'
            Invoke-Setup $manager @('launch-gui', '--setup-recovery-test')
            $repaired = Get-ItemProperty -LiteralPath $uninstallKey
            Assert-True ($repaired.InstallLocation -ne $oldDirectory -and $repaired.DisplayVersion -eq $partial.DisplayVersion) 'Launch did not finish interrupted registration'
            Assert-Explorer 'Search with Favenio'
        } else {
            Invoke-Setup $Upgrade $update
        }
        Assert-True (-not (Test-Path -LiteralPath $stagedBundle)) 'Setup left the interrupted extraction behind'
        Assert-True (Test-Path -LiteralPath (Join-Path $oldDirectory 'engine\favenio.py')) 'Upgrade removed runtime files from a bundle still in use'
    }
    finally { $heldQuick.Dispose() }

    $after = Get-ItemProperty -LiteralPath $uninstallKey
    $newDirectory = $after.InstallLocation
    Assert-True ($after.DisplayVersion -ne $before.DisplayVersion -and $newDirectory -ne $oldDirectory) 'Upgrade did not publish a new version and bundle'
    Assert-True ($newDirectory.StartsWith($applications + '\', [StringComparison]::OrdinalIgnoreCase)) 'InstallLocation did not point to the program directory'
    Assert-True ((Get-FileHash -LiteralPath $manager).Hash -eq (Get-FileHash -LiteralPath $Upgrade).Hash) 'Upgrade did not replace the setup manager'
    foreach ($relative in @('Favenio.exe', 'FavenioQuick.exe', 'favenio-cli.exe', 'engine\favenio.py', 'python\python.exe', 'LICENSE')) {
        Assert-True (Test-Path -LiteralPath (Join-Path $newDirectory $relative) -PathType Leaf) "Missing bundle file: $relative"
    }
    if ($PortableZip) { Assert-PortableBundle $newDirectory $PortableZip }
    Assert-Explorer 'Search with Favenio'
    Assert-Shortcut $quickLink 'launch-quick'
    Assert-Text $startLink $sentinel
    Assert-Text $settings $settingsText
    Assert-Text $oldSentinel $sentinel
    Assert-True ((Get-FileHash -LiteralPath $changed -Algorithm SHA256).Hash -eq $changedHash) 'Upgrade modified a changed executable'
    Invoke-Setup $Setup @('install', '--silent') 1
    Invoke-Setup $Upgrade @('install', '--silent', '--update-from', $after.DisplayVersion) 1

    # Nur die installierte CLI mit den Windows-Systemordnern im PATH starten.
    $pathBefore = $env:Path
    try {
        $env:Path = "$env:SystemRoot\System32;$env:SystemRoot"
        $output = & (Join-Path $newDirectory 'favenio-cli.exe') --json ($sentinel + '.txt') $oldSentinel
        Assert-True ($LASTEXITCODE -eq 0 -and @($output).Count -eq 1) 'The installed CLI could not search a fixture'
        Assert-True (($output | ConvertFrom-Json).path -eq $oldSentinel) 'The installed CLI returned the wrong search path'
    }
    finally { $env:Path = $pathBefore }
    Wait-ImageRelease (Join-Path $newDirectory 'favenio-cli.exe')
    Wait-ImageRelease (Join-Path $newDirectory 'python\python.exe')

    $newSentinel = Join-Path $newDirectory ($sentinel + '.txt')
    [IO.File]::WriteAllText($newSentinel, $sentinel)
    $movedBundle = New-PreparedBundle $true
    $heldShortcut = [IO.File]::Open($quickLink, 'Open', 'Read', 'None')
    try {
        Invoke-Setup $Upgrade @('uninstall', '--silent') 2
        Assert-True (Test-Path -LiteralPath $quickLink) 'The locked shortcut should remain available for retry'
        Assert-True (Test-Path -LiteralPath $state) 'Uninstall lost the state needed for the retry'
        Assert-True (Test-Path -LiteralPath $uninstallKey) 'Uninstall removed the retry entry'
        Assert-True (-not (Test-Path -LiteralPath $movedBundle)) 'Uninstall left the bundle moved before the interruption'
    }
    finally { $heldShortcut.Dispose() }

    $recovery = $manager
    if ($TestInterruptions) {
        # Bei einem fehlenden normalen und einem fremden stillen Befehl
        # muss Setup den freien Namen zur Wiederaufnahme verwenden können.
        Remove-ItemProperty -LiteralPath $uninstallKey -Name UninstallString
        Set-ItemProperty -LiteralPath $uninstallKey -Name QuietUninstallString -Value $sentinel
        Invoke-InterruptedSetup 'RecoveryJournal' @('uninstall', '--silent')
        $journal = (Get-Content -LiteralPath $state -Raw | ConvertFrom-Json).UninstallRecovery
        $copy = Join-Path $control ('.uninstall-copy-' + $journal.Id + '.exe')
        $published = Join-Path $control ('.uninstall-' + $journal.Id + '.exe')
        Assert-True (-not (Test-Path -LiteralPath $copy)) 'Recovery journal was written after the copy began'
        Invoke-InterruptedSetup 'RecoveryPartial' @('uninstall', '--silent')
        Assert-True ((Get-Item -LiteralPath $copy).Length -eq 1) 'Expected a partly written recovery copy'
        Invoke-InterruptedSetup 'RecoveryCopied' @('uninstall', '--silent')
        Assert-True ((Get-FileHash -LiteralPath $copy -Algorithm SHA256).Hash -eq $journal.Hash) 'Recovery copy was not resumed'
        Invoke-InterruptedSetup 'Disposition' @('uninstall', '--silent') 2
        Assert-True (Test-Path -LiteralPath $manager) 'Failed disposition removed the manager'
        $retry = Get-ItemProperty -LiteralPath $uninstallKey
        Assert-True ($retry.UninstallString -match '^"([^"]+)" uninstall$') 'Missing retry command'
        $recovery = $Matches[1]
        Assert-True ($recovery -eq $published -and (Test-Path -LiteralPath $recovery)) 'Uninstall lost its journaled retry copy'
        Assert-True (-not (Test-Path -LiteralPath $copy)) 'Uninstall left the temporary copy behind'
        Assert-True ($retry.QuietUninstallString -ceq $sentinel) 'Uninstall replaced the foreign silent command'
        # Der intakte Manager kann eine inzwischen bearbeitete Kopie ersetzen.
        $changedRecovery = $recovery
        [IO.File]::WriteAllText($changedRecovery, $sentinel)
        Invoke-InterruptedSetup 'Disposition' @('uninstall', '--silent') 2
        Assert-Text $changedRecovery $sentinel
        $retry = Get-ItemProperty -LiteralPath $uninstallKey
        Assert-True ($retry.UninstallString -match '^"([^"]+)" uninstall$') 'Missing replacement retry command'
        $recovery = $Matches[1]
        Assert-True ($recovery -ne $changedRecovery -and (Test-Path -LiteralPath $recovery)) 'Retry still uses the changed copy'
        Invoke-InterruptedSetup 'ManagerMarked' @('uninstall', '--silent')
        Assert-True (-not (Test-Path -LiteralPath $manager)) 'The manager was not removed on interruption after marking'
        Assert-True (Test-Path -LiteralPath $recovery) 'The retry copy did not survive the interruption'
        Assert-True ((Get-ItemPropertyValue -LiteralPath $uninstallKey -Name UninstallString) -ceq $retry.UninstallString) 'The registered command lost its retry copy'

        # Ein fremder Ordner am Managerpfad bleibt erhalten. Ein lesender
        # Prozess kann die letzte Wiederaufnahme-EXE trotz fehlender
        # Löschfreigabe lesbar halten.
        New-Item -ItemType Directory -Path $manager | Out-Null
        [IO.File]::WriteAllText((Join-Path $manager $sentinel), $sentinel)
        $heldRecovery = [IO.File]::Open($recovery, 'Open', 'Read', 'Read')
        try {
            Invoke-Setup $Upgrade @('uninstall', '--silent') 2
            Assert-True ((Get-ItemPropertyValue -LiteralPath $uninstallKey -Name UninstallString) -ceq $retry.UninstallString) 'A locked recovery copy lost its registered retry command'
        }
        finally { $heldRecovery.Dispose() }
    }
    Invoke-Setup $recovery @('uninstall', '--silent') 2
    for ($i = 0; $i -lt 250 -and (Test-Path -LiteralPath $state); ++$i) { Start-Sleep -Milliseconds 200 }
    foreach ($removed in @($state, $quickLink, $recovery, (Join-Path $oldDirectory 'FavenioQuick.exe'),
        (Join-Path $newDirectory 'Favenio.exe'), (Join-Path $newDirectory 'FavenioQuick.exe'))) {
        Assert-True (-not (Test-Path -LiteralPath $removed)) "Uninstall left an owned artifact: $removed"
    }
    if ($TestInterruptions) {
        Assert-Text (Join-Path $manager $sentinel) $sentinel
        Assert-True ((Get-ItemPropertyValue -LiteralPath $uninstallKey -Name QuietUninstallString) -ceq $sentinel) 'Uninstall removed the foreign silent command'
        Assert-True ('UninstallString' -notin (Get-Item -LiteralPath $uninstallKey).GetValueNames()) 'Uninstall left the owned retry command'
    }
    else {
        Assert-True (-not (Test-Path -LiteralPath $uninstallKey)) 'Uninstall left the uninstall key'
        Assert-True (-not (Test-Path -LiteralPath $manager)) 'Uninstall left the manager'
    }
    foreach ($verb in $verbs) {
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $verb.Key 'command'))) "Uninstall left the Explorer command at $($verb.Key)"
    }
    Assert-True ((Get-ItemPropertyValue -LiteralPath $foreignKey -Name $foreignName) -eq $sentinel) 'Uninstall removed an unrelated Registry value'
    Assert-True ('FavenioSetupOwner' -notin (Get-Item -LiteralPath $foreignKey).GetValueNames()) 'Uninstall left the Explorer owner marker'
    Assert-Text $startLink $sentinel
    Assert-Text $settings $settingsText
    Assert-Text $oldSentinel $sentinel
    Assert-Text $newSentinel $sentinel
    Assert-True ([Environment]::GetEnvironmentVariable('Path', 'User') -ceq $userPath) 'Setup changed the user PATH'
    Assert-True ([Environment]::GetEnvironmentVariable('Path', 'Machine') -ceq $machinePath) 'Setup changed the machine PATH'
    'SETUP TEST OK'
}
catch {
    $testFailure = $_
    throw
}
finally {
    [Environment]::SetEnvironmentVariable('FAVENIO_LANG', $language, 'Process')
    if (Test-Path -LiteralPath $state) {
        try { Invoke-Setup $Upgrade @('uninstall', '--silent') }
        catch {
            $cleanupFailure = $_
            if ($null -ne $testFailure) { Write-Warning "Cleanup also failed: $($_.Exception.Message)" }
        }
    }
    if (Test-Path -LiteralPath $foreignKey) {
        $key = Get-Item -LiteralPath $foreignKey
        if ($key.GetValue($foreignName) -eq $sentinel) { Remove-ItemProperty -LiteralPath $foreignKey -Name $foreignName }
        $key = Get-Item -LiteralPath $foreignKey
        if ($key.ValueCount -eq 0 -and $key.SubKeyCount -eq 0) { Remove-Item -LiteralPath $foreignKey }
    }
    if ($TestInterruptions) {
        if (Test-Path -LiteralPath $uninstallKey) {
            $key = Get-Item -LiteralPath $uninstallKey
            if ($key.GetValue('QuietUninstallString') -ceq $sentinel) {
                Remove-ItemProperty -LiteralPath $uninstallKey -Name QuietUninstallString
                if ($key.ValueCount -eq 0 -and $key.SubKeyCount -eq 0) { Remove-Item -LiteralPath $uninstallKey }
            }
        }
        if ($null -ne $changedRecovery) { Remove-TestFile $changedRecovery $sentinel }
        Remove-TestFile (Join-Path $manager $sentinel) $sentinel
        Remove-EmptyTestDirectory $manager
    }
    Remove-TestFile $startLink $sentinel
    Remove-TestFile $settings $settingsText
    if ($null -ne $changedHash -and (Test-Path -LiteralPath $changed -PathType Leaf) -and
        (Get-FileHash -LiteralPath $changed -Algorithm SHA256).Hash -eq $changedHash) {
        [IO.File]::Delete($changed)
    }
    foreach ($directory in @($oldDirectory, $newDirectory)) {
        if ($null -eq $directory) { continue }
        Remove-TestFile (Join-Path $directory ($sentinel + '.txt')) $sentinel
        Remove-EmptyTestDirectory $directory
    }
    if (-not (Test-Path -LiteralPath $state)) {
        $lock = Join-Path $control 'setup.lock'
        if ((Test-Path -LiteralPath $lock -PathType Leaf) -and (Get-Item -LiteralPath $lock).Length -eq 0) {
            [IO.File]::Delete($lock)
        }
        foreach ($directory in @($applications, $control, $base)) { Remove-EmptyTestDirectory $directory }
    }
    if ($null -eq $testFailure -and $null -ne $cleanupFailure) { throw $cleanupFailure }
}
