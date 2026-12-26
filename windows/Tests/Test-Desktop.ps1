#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Bin,
    [Parameter(Mandatory = $true)][string]$WorkingRoot,
    [Parameter(Mandatory = $true)][ValidateSet('en', 'de')][string]$Language
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    throw 'Run this test in interactive Windows PowerShell with -STA.'
}
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes

$labels = if ($Language -eq 'de') {
    @{
        Quick = 'Favenio · Schnellsuche'; Search = 'Suchen'; Finished = 'Fertig in '
        Cancelled = 'Suche abgebrochen'; Contents = 'Inhalt'; Name = 'Name'
        Columns = @('Name', 'Art', 'Größe', 'Geändert', 'Pfad')
    }
}
else {
    @{
        Quick = 'Favenio · Quick Search'; Search = 'Search'; Finished = 'Finished in '
        Cancelled = 'Search cancelled'; Contents = 'Contents'; Name = 'Name'
        Columns = @('Name', 'Kind', 'Size', 'Modified', 'Path')
    }
}

function Assert-True([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Get-LocalDirectory([string]$Path) {
    $resolved = Resolve-Path -LiteralPath $Path
    $directory = [IO.DirectoryInfo]::new($resolved.ProviderPath)
    Assert-True ($resolved.Provider.Name -eq 'FileSystem' -and $directory.Exists) "An existing local directory is required: $Path"
    Assert-True ([IO.DriveInfo]::new($directory.Root.FullName).DriveType -eq 'Fixed') "A Windows fixed drive is required: $Path"
    for ($cursor = $directory; $null -ne $cursor; $cursor = $cursor.Parent) {
        Assert-True (-not ($cursor.Attributes -band [IO.FileAttributes]::ReparsePoint)) "A reparse point is not supported: $($cursor.FullName)"
    }
    return $directory.FullName
}

function Wait-Ui([string]$Description, [scriptblock]$Probe, [int]$Milliseconds = 20000, [switch]$Optional) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        try {
            $result = & $Probe
            if ($result) { return $result }
        }
        catch [System.Windows.Automation.ElementNotAvailableException] { }
        Start-Sleep -Milliseconds 35
    } while ($clock.ElapsedMilliseconds -lt $Milliseconds)
    if (-not $Optional) { throw "Timed out waiting for $Description." }
}

function Find-Id($Window, [string]$Id) {
    $condition = [System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::AutomationIdProperty, $Id)
    return $Window.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $condition)
}

function Find-Type($Parent, [System.Windows.Automation.ControlType]$Type) {
    $condition = [System.Windows.Automation.PropertyCondition]::new([System.Windows.Automation.AutomationElement]::ControlTypeProperty, $Type)
    return $Parent.FindAll([System.Windows.Automation.TreeScope]::Descendants, $condition)
}

function Get-Control($Window, [string]$Id) {
    return Wait-Ui "control $Id" { Find-Id $Window $Id }
}

function Get-Text($Element) {
    $pattern = $null
    if ($Element.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$pattern)) {
        return $pattern.Current.Value
    }
    if ($Element.TryGetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern, [ref]$pattern)) {
        return $pattern.DocumentRange.GetText(-1)
    }
    return $Element.Current.Name
}

function Set-Text($Window, [string]$Id, [string]$Text) {
    $control = Get-Control $Window $Id
    $control.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern).SetValue($Text)
}

function Invoke-Control($Window, [string]$Id) {
    (Get-Control $Window $Id).GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
}

function Get-Grid($Window) {
    return (Get-Control $Window 'Results').GetCurrentPattern([System.Windows.Automation.GridPattern]::Pattern)
}

function Get-CellText($Grid, [int]$Row, [int]$Column) {
    $cell = $Grid.GetItem($Row, $Column)
    $pattern = $null
    if ($cell.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$pattern)) {
        $value = $pattern.Current.Value
        if (-not [string]::IsNullOrEmpty($value)) { return $value }
    }
    $text = @(Find-Type $cell ([System.Windows.Automation.ControlType]::Text))
    if ($text.Count -gt 0) { return $text[0].Current.Name }
    return $cell.Current.Name
}

function Wait-Search($Window, [int]$Count) {
    [void](Wait-Ui "search to finish with $Count result(s)" {
        $stop = Find-Id $Window 'Stop'
        $status = Find-Id $Window 'Status'
        if ($null -ne $status -and $null -ne $stop -and -not $stop.Current.IsEnabled) {
            if ($status.Current.Name.StartsWith($labels.Finished, [StringComparison]::Ordinal)) {
                return (Get-Grid $Window).Current.RowCount -eq $Count
            }
            if ($status.Current.Name -in @('Search failed', 'Suche fehlgeschlagen')) {
                throw "The application reported a search failure: $($status.Current.Name)"
            }
        }
        return $false
    })
}

function Get-AppWindow($Process, [string]$Title) {
    return Wait-Ui "Favenio window '$Title' for PID $($Process.Id)" {
        $Process.Refresh()
        if ($Process.HasExited) { throw "Favenio exited with status $($Process.ExitCode) before opening '$Title'." }
        $handle = $Process.MainWindowHandle
        if ($handle -ne [IntPtr]::Zero) {
            $window = [System.Windows.Automation.AutomationElement]::FromHandle($handle)
            if ($window.Current.ProcessId -eq $Process.Id -and $window.Current.Name -ceq $Title -and
                $null -ne (Find-Id $window 'Query')) { return $window }
        }
    }
}

function Start-App([string]$Name) {
    $file = Join-Path $Bin $Name
    $start = [Diagnostics.ProcessStartInfo]::new($file)
    $start.UseShellExecute = $false
    $start.WorkingDirectory = $Bin
    $start.Arguments = '--directory "' + $scope + '"'
    $start.EnvironmentVariables['FAVENIO_LANG'] = $Language
    $start.EnvironmentVariables['TEMP'] = $scratch
    $start.EnvironmentVariables['TMP'] = $scratch
    $start.EnvironmentVariables['DOTNET_BUNDLE_EXTRACT_BASE_DIR'] = $scratch
    return [Diagnostics.Process]::Start($start)
}

function Assert-Scope($Window) {
    Assert-True ((Get-Text (Get-Control $Window 'Where')) -eq $scope) 'The search scope differs from the own fixture directory.'
    Assert-True ((Get-Control $Window 'Search').Current.Name -ceq $labels.Search) 'The UI did not use the requested language.'
}

function Select-Result($Window) {
    $results = Get-Control $Window 'Results'
    $row = Wait-Ui 'a realized result row' {
        $rows = @(Find-Type $results ([System.Windows.Automation.ControlType]::DataItem))
        if ($rows.Count -eq 1) { return $rows[0] }
    }
    $selection = $row.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern)
    $selection.Select()
    [void](Wait-Ui 'the result row to become selected' { $selection.Current.IsSelected })
}

function Set-Mode($Window, [string]$Name) {
    $combo = Get-Control $Window 'Mode'
    $expand = $combo.GetCurrentPattern([System.Windows.Automation.ExpandCollapsePattern]::Pattern)
    $expand.Expand()
    try {
        $entry = Wait-Ui "search mode '$Name'" {
            foreach ($item in (Find-Type $combo ([System.Windows.Automation.ControlType]::ListItem))) {
                if ($item.Current.Name -ceq $Name) { return $item }
            }
        }
        $entry.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select()
    }
    finally {
        if ($expand.Current.ExpandCollapseState -ne [System.Windows.Automation.ExpandCollapseState]::Collapsed) { $expand.Collapse() }
    }
}

function Stop-App($Process) {
    if ($null -eq $Process) { return }
    try {
        $Process.Refresh()
        if (-not $Process.HasExited -and $Process.MainWindowHandle -ne [IntPtr]::Zero) {
            try {
                $window = [System.Windows.Automation.AutomationElement]::FromHandle($Process.MainWindowHandle)
                if ($window.Current.ProcessId -eq $Process.Id) {
                    $window.GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern).Close()
                }
            }
            catch [InvalidOperationException] { }
            catch [System.Windows.Automation.ElementNotAvailableException] { }
        }
        if (-not $Process.HasExited -and -not $Process.WaitForExit(4000)) {
            $Process.Kill()
            Assert-True ($Process.WaitForExit(5000)) "The test process remains active: $($Process.Id)"
        }
    }
    finally { $Process.Dispose() }
}

function Remove-Fixture([IO.DirectoryInfo]$Directory) {
    Assert-True (-not ($Directory.Attributes -band [IO.FileAttributes]::ReparsePoint)) "Fixture cleanup found an unexpected reparse point: $($Directory.FullName)"
    foreach ($entry in $Directory.EnumerateFileSystemInfos()) {
        Assert-True (-not ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) "Fixture cleanup found an unexpected reparse point: $($entry.FullName)"
        if ($entry -is [IO.DirectoryInfo]) { Remove-Fixture $entry }
        else { $entry.Delete() }
    }
    $Directory.Delete($false)
}

$Bin = Get-LocalDirectory $Bin
$WorkingRoot = Get-LocalDirectory $WorkingRoot
$installedRoot = (Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Favenio').TrimEnd('\')
foreach ($path in @($Bin, $WorkingRoot)) {
    Assert-True ($path -ne $installedRoot -and -not $path.StartsWith($installedRoot + '\', [StringComparison]::OrdinalIgnoreCase)) `
        'Use an unpacked portable bundle and a separate test directory outside the installed Favenio folders.'
}
[void](Get-LocalDirectory (Join-Path $Bin 'engine'))
[void](Get-LocalDirectory (Join-Path $Bin 'python'))
foreach ($relative in @('Favenio.exe', 'FavenioQuick.exe', 'engine\favenio.py', 'python\python.exe')) {
    $file = Get-Item -LiteralPath (Join-Path $Bin $relative)
    Assert-True ($file -is [IO.FileInfo] -and -not ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) "Invalid program file: $relative"
}

$tag = [Guid]::NewGuid().ToString('N')
$test = Join-Path $WorkingRoot ("Favenio Desktop Test $tag")
$scope = Join-Path $test 'Suchwurzél'
$scratch = Join-Path $test 'Temp'
$folder = Join-Path $scope 'Unterordner Grün'
$other = Join-Path $scope 'Vergleich'
$term = "Prüfgröße $tag"
$fileName = "$term.txt"
$otherName = "$term Kopie.txt"
$target = Join-Path $folder $fileName
$content = "Vorschauzeile-$tag"
$process = $null
$quickProcess = $null
$failure = $null
Assert-True (-not (Test-Path -LiteralPath $test)) "The generated fixture directory is already in use: $test"
[IO.Directory]::CreateDirectory($test) | Out-Null
try {
    foreach ($directory in @($folder, $other, $scratch)) { [IO.Directory]::CreateDirectory($directory) | Out-Null }
    [IO.File]::WriteAllText($target, $content)
    [IO.File]::WriteAllText((Join-Path $other $otherName), 'Independent fixture')

    $process = Start-App 'Favenio.exe'
    $window = Get-AppWindow $process 'Favenio'
    Assert-Scope $window
    Set-Text $window 'Query' $term
    Invoke-Control $window 'Search'
    Wait-Search $window 2
    $results = Get-Control $window 'Results'
    # Nach dem letzten JSONL-Ereignis kann der Layoutdurchlauf noch ausstehen.
    $columns = @(Wait-Ui 'five column headers' {
        $items = @(Find-Type $results ([System.Windows.Automation.ControlType]::HeaderItem))
        if ($items.Count -eq 5) { $items | ForEach-Object { $_.Current.Name } }
    })
    Assert-True (($columns -join '|') -ceq ($labels.Columns -join '|')) "Unexpected localized columns: $($columns -join ', ')"
    $grid = Get-Grid $window
    $names = @((Get-CellText $grid 0 0), (Get-CellText $grid 1 0))
    Assert-True ($fileName -cin $names -and $otherName -cin $names) "Unexpected search result names: $($names -join ', ')"

    Set-Text $window 'Narrow' ([IO.Path]::GetFileName($folder))
    [void](Wait-Ui 'the local path filter to retain one row' { (Get-Grid $window).Current.RowCount -eq 1 })
    $path = Get-CellText (Get-Grid $window) 0 4
    Assert-True ($path.Replace('/', '\') -eq $target) "The path filter retained the wrong fixture: $path"
    Select-Result $window
    [void](Wait-Ui 'the selected path to appear in preview' {
        $text = (Get-Text (Get-Control $window 'Preview')).Replace('/', '\')
        return $text.IndexOf($target, [StringComparison]::OrdinalIgnoreCase) -ge 0
    })
    Set-Text $window 'Narrow' ''
    [void](Wait-Ui 'both rows to reappear after clearing the filter' { (Get-Grid $window).Current.RowCount -eq 2 })

    Set-Mode $window $labels.Contents
    Set-Text $window 'Query' $content
    Invoke-Control $window 'Search'
    Wait-Search $window 1
    Select-Result $window
    [void](Wait-Ui 'the matched content snippet to appear in preview' { (Get-Text (Get-Control $window 'Preview')).Contains($content) })
    Set-Mode $window $labels.Name
    'Main window search, localized columns, selection, filter, and content preview passed.'

    $quickProcess = Start-App 'FavenioQuick.exe'
    $quick = Get-AppWindow $quickProcess $labels.Quick
    Assert-Scope $quick
    Set-Text $quick 'Query' $term
    Wait-Search $quick 2
    Set-Text $quick 'Query' ''
    [void](Wait-Ui 'Quick Search to clear the results' { (Get-Grid $quick).Current.RowCount -eq 0 })
    Start-Sleep -Milliseconds 400
    Assert-True ((Get-Grid $quick).Current.RowCount -eq 0) 'Quick Search restored stale results after clearing.'
    Set-Text $quick 'Query' $term
    Wait-Search $quick 2
    Invoke-Control $quick 'Expand'
    $expanded = Get-AppWindow $quickProcess 'Favenio'
    Assert-Scope $expanded
    Assert-True ((Get-Text (Get-Control $expanded 'Query')) -ceq $term) 'Opening the main window lost the Quick Search query.'
    Assert-True ((Get-Grid $expanded).Current.RowCount -eq 2) 'Opening the main window lost the Quick Search results.'
    [void](Get-Control $expanded 'Filters')
    'Quick Search cleared stale results, repeated the search, and opened the main window.'

    $bulk = Join-Path $scope 'Abbruchdateien'
    [IO.Directory]::CreateDirectory($bulk) | Out-Null
    $count = 0
    $cancelled = $false
    foreach ($limit in @(4096, 12000)) {
        for (; $count -lt $limit; ++$count) {
            [IO.File]::WriteAllText((Join-Path $bulk ('Abbruchprobe-{0:D5}.txt' -f $count)), 'Cancellation fixture')
        }
        Set-Text $window 'Query' 'Abbruchprobe-'
        Invoke-Control $window 'Search'
        $stop = Wait-Ui 'an enabled Stop button' {
            $control = Find-Id $window 'Stop'
            if ($null -ne $control -and $control.Current.IsEnabled) { return $control }
        } 2500 -Optional
        if ($null -eq $stop) { continue }
        try { $stop.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke() }
        catch [System.Windows.Automation.ElementNotEnabledException] { continue }
        $status = Wait-Ui 'the stop request to finish' {
            if (-not (Get-Control $window 'Stop').Current.IsEnabled) { return (Get-Control $window 'Status').Current.Name }
        }
        if ($status -ceq $labels.Cancelled) { $cancelled = $true; break }
    }
    Assert-True $cancelled "The Stop button did not cancel the search of $count fixture files."
    Set-Text $window 'Query' $term
    Invoke-Control $window 'Search'
    Wait-Search $window 2
    Write-Output "The app cancelled a search over $count fixture files and successfully searched again."
}
catch {
    $failure = $_
    throw
}
finally {
    $cleanupErrors = @()
    foreach ($app in @($quickProcess, $process)) {
        try { Stop-App $app }
        catch { $cleanupErrors += $_ }
    }
    if ($cleanupErrors.Count -eq 0) {
        # Der Windows-Loader kann extrahierte Bibliotheken kurz weiter offen halten.
        for ($attempt = 0; $attempt -lt 20; ++$attempt) {
            try {
                Remove-Fixture ([IO.DirectoryInfo]::new($test))
                break
            }
            catch {
                if ($_.Exception.GetBaseException() -is [IO.IOException] -and $attempt -lt 19) {
                    Start-Sleep -Milliseconds 250
                }
                else {
                    $cleanupErrors += $_
                    break
                }
            }
        }
    }
    if ($cleanupErrors.Count -gt 0) {
        $cleanup = ($cleanupErrors | ForEach-Object { $_.Exception.Message }) -join ' | '
        if ($null -eq $failure) { throw "Test cleanup failed: $cleanup" }
        Write-Warning "Test cleanup also failed: $cleanup"
    }
}
'DESKTOP TEST OK'
