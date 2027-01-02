#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Bin,
    [Parameter(Mandatory = $true)][string]$WorkingRoot,
    [Parameter(Mandatory = $true)][ValidateSet('en', 'de')][string]$Language,
    [string]$CaptureDirectory
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ([Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    throw 'Run this test in interactive Windows PowerShell with -STA.'
}
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
# Bei einem eigenen Testdesktop kann Process.MainWindowHandle in einer
# nichtinteraktiven Sitzung leer bleiben. Nur eigene Testprozesse zulassen.
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class FavenioWindows {
    private delegate bool Each(IntPtr handle, IntPtr context);
    [DllImport("user32.dll")] private static extern bool EnumThreadWindows(int threadId, Each visitor, IntPtr data);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetWindowTextLength(IntPtr handle);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr handle);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr handle, out uint processId);
    [DllImport("user32.dll", EntryPoint = "PostMessageW")] private static extern bool PostMessage(IntPtr handle, uint message, IntPtr wParam, IntPtr lParam);
    public static void Close(int processId) {
        IntPtr handle = Find(processId);
        uint owner;
        if (handle != IntPtr.Zero && GetWindowThreadProcessId(handle, out owner) != 0 && owner == processId)
            PostMessage(handle, 0x0010, IntPtr.Zero, IntPtr.Zero); // WM_CLOSE
    }
    public static IntPtr Find(int processId) {
        IntPtr found = IntPtr.Zero;
        using (var process = System.Diagnostics.Process.GetProcessById(processId)) {
            foreach (System.Diagnostics.ProcessThread thread in process.Threads) {
                EnumThreadWindows(thread.Id, delegate(IntPtr handle, IntPtr context) {
                    if (!IsWindowVisible(handle) || GetWindowTextLength(handle) == 0) return true;
                    found = handle;
                    return false;
                }, IntPtr.Zero);
                if (found != IntPtr.Zero) break;
            }
        }
        return found;
    }
}
'@

$labels = if ($Language -eq 'de') {
    @{
        Quick = 'Favenio · Schnellsuche'; Search = 'Suchen'; Finished = 'Fertig in '
        Cancelled = 'Suche abgebrochen'; Contents = 'Inhalt'; Name = 'Name'
        Columns = @('Name', 'Größe', 'Pfad', 'Typ', 'Änderungsdatum', 'Erstellungsdatum', 'Fundstelle', 'Maße')
    }
}
else {
    @{
        Quick = 'Favenio · Quick Search'; Search = 'Search'; Finished = 'Finished in '
        Cancelled = 'Search cancelled'; Contents = 'Contents'; Name = 'Name'
        Columns = @('Name', 'Size', 'Path', 'Type', 'Date Modified', 'Date Created', 'Match', 'Dimensions')
    }
}

# Der separate Testbuild rendert seinen eigenen WPF-Baum. PrintWindow
# liefert auf einem unsichtbaren Desktop nur einen leeren Fensterrahmen.
function Save-AppWindow($Process, [string]$Name) {
    if (!$CaptureDirectory) { return }
    $output = Join-Path $CaptureDirectory "$Language-$Name.png"
    $request = Join-Path $scratch ("capture-" + $Process.Id)
    [IO.File]::WriteAllText("$request.tmp", $output)
    [IO.File]::Move("$request.tmp", $request)
    [void](Wait-Ui 'WPF capture (build with -p:VisualTest=true)' { -not [IO.File]::Exists($request) } 25000)
    if ([IO.File]::Exists("$request.error")) { throw [IO.File]::ReadAllText("$request.error") }
    Assert-True ([IO.File]::Exists($output)) 'Missing WPF capture.'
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
    $script:lastWindow = 'no handle'
    return Wait-Ui "Favenio window '$Title' for PID $($Process.Id)" {
        $Process.Refresh()
        if ($Process.HasExited) { throw "Favenio exited with status $($Process.ExitCode) before opening '$Title'." }
        $handshake = Join-Path $scratch ("capture-" + $Process.Id + ".hwnd")
        $handle = if ([IO.File]::Exists($handshake)) {
            [IntPtr][long][IO.File]::ReadAllText($handshake)
        } else { [FavenioWindows]::Find($Process.Id) }
        if ($handle -ne [IntPtr]::Zero) {
            $window = [System.Windows.Automation.AutomationElement]::FromHandle($handle)
            $info = "$handle $($window.Current.ClassName) $($window.Current.Name)"
            if ($info -ne $script:lastWindow) { [Console]::WriteLine($info); $script:lastWindow = $info }
            if ($window.Current.ClassName -eq '#32770') {
                $message = @(Find-Type $window ([System.Windows.Automation.ControlType]::Text) | ForEach-Object { $_.Current.Name })
                throw "Favenio dialog while starting: $message"
            }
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
    $start.EnvironmentVariables['FAVENIO_TEST_WORKSPACE'] = '1'
    $start.EnvironmentVariables['FAVENIO_TEST_REGISTRY_ID'] = $tag
    $start.EnvironmentVariables['TEMP'] = $scratch
    $start.EnvironmentVariables['TMP'] = $scratch
    $start.EnvironmentVariables['DOTNET_BUNDLE_EXTRACT_BASE_DIR'] = $scratch
    return [Diagnostics.Process]::Start($start)
}

function Assert-Scope($Window) {
    Assert-True ((Get-Control $Window 'Where').Current.HelpText -eq $scope) 'The search scope differs from the own fixture directory.'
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
    if ($Window.Current.Name -ceq $labels.Quick) {
        $id = if ($Name -ceq $labels.Contents) { 'QuickContents' } else { 'QuickName' }
        (Get-Control $Window $id).GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select()
        return
    }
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
        # Der UIA-Schließaufruf kann auf dem unsichtbaren Desktop blockieren.
        # WM_CLOSE wird nur an das zuvor geprüfte Fenster des Testprozesses gestellt.
        if (-not $Process.HasExited) { [FavenioWindows]::Close($Process.Id) }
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
if ($CaptureDirectory) { $CaptureDirectory = Get-LocalDirectory $CaptureDirectory }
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
    [IO.File]::WriteAllText($target, "Rechnung $content`nWeitere Rechnung $content`nEnde des Beispiels")
    [IO.File]::WriteAllText((Join-Path $scope 'Café-Bericht.txt'), "Rechnung München`nWeitere Rechnung München")
    [IO.File]::WriteAllText((Join-Path $other $otherName), 'Independent fixture')

    $process = Start-App 'Favenio.exe'
    if ($CaptureDirectory) {
        foreach ($kind in @('main', 'quick')) {
            if ($kind -eq 'main') { $app = $process; $title = 'Favenio' }
            else { $quickProcess = Start-App 'FavenioQuick.exe'; $app = $quickProcess; $title = $labels.Quick }
            $window = Get-AppWindow $app $title
            Save-AppWindow $app "$kind-empty"
            Set-Mode $window $labels.Contents
            Set-Text $window 'Query' 'München'
            if ($kind -eq 'main') { Invoke-Control $window 'Search' }
            Wait-Search $window 1
            Select-Result $window
            [void](Wait-Ui 'reference excerpt' { (Get-Text (Get-Control $window 'Preview')).Contains('Rechnung München') })
            Save-AppWindow $app "$kind-selected"
        }
        'VISUAL TEST OK'
        return
    }
    $window = Get-AppWindow $process 'Favenio'
    Assert-Scope $window
    Set-Text $window 'Query' $term
    Invoke-Control $window 'Search'
    Wait-Search $window 2
    $results = Get-Control $window 'Results'
    # Nach dem letzten JSONL-Ereignis kann der Layoutdurchlauf noch ausstehen.
    $columns = @(Wait-Ui 'six name-search column headers' {
        $items = @(Find-Type $results ([System.Windows.Automation.ControlType]::HeaderItem))
        if ($items.Count -eq 6) { $items | ForEach-Object { $_.Current.Name } }
    })
    Assert-True (($columns -join '|') -ceq ($labels.Columns[0..5] -join '|')) "Unexpected localized columns: $($columns -join ', ')"
    $grid = Get-Grid $window
    $names = @((Get-CellText $grid 0 0), (Get-CellText $grid 1 0))
    Assert-True ($fileName -cin $names -and $otherName -cin $names) "Unexpected search result names: $($names -join ', ')"

    Set-Text $window 'Narrow' ([IO.Path]::GetFileName($folder))
    [void](Wait-Ui 'the local path filter to retain one row' { (Get-Grid $window).Current.RowCount -eq 1 })
    $path = Get-CellText (Get-Grid $window) 0 2
    Assert-True ($path -eq [IO.Path]::GetFileName($folder)) "The path filter retained the wrong fixture: $path"
    Select-Result $window
    [void](Wait-Ui 'the selected path to appear in preview' {
        $text = (Get-Text (Get-Control $window 'Preview')).Replace('/', '\')
        return $text.IndexOf($target, [StringComparison]::OrdinalIgnoreCase) -ge 0
    })
    Invoke-Control $window 'ClearNarrow'
    [void](Wait-Ui 'both rows to reappear after clearing the filter' { (Get-Grid $window).Current.RowCount -eq 2 })

    Set-Mode $window $labels.Contents
    Set-Text $window 'Query' $content
    Invoke-Control $window 'Search'
    Wait-Search $window 1
    [void](Wait-Ui 'match column beside the name' {
        $items = @(Find-Type $results ([System.Windows.Automation.ControlType]::HeaderItem) |
            Sort-Object { $_.Current.BoundingRectangle.Left })
        if ($items.Count -eq 6 -and $items[1].Current.Name -eq $labels.Columns[6]) { $items }
    })
    Select-Result $window
    [void](Wait-Ui 'the matched content snippet to appear in preview' { (Get-Text (Get-Control $window 'Preview')).Contains($content) })
    Invoke-Control $window 'NextMatch'
    [void](Wait-Ui 'second match from the same file' { (Get-Text (Get-Control $window 'Preview')).Contains('Weitere Rechnung') })
    Invoke-Control $window 'MoreContext'
    [void](Wait-Ui 'context after the second match' { (Get-Text (Get-Control $window 'Preview')).Contains('Ende des Beispiels') })
    Invoke-Control $window 'PreviousMatch'
    [void](Wait-Ui 'first match available again' { -not (Get-Control $window 'PreviousMatch').Current.IsEnabled })
    Set-Text $window 'Query' 'München'
    Invoke-Control $window 'Search'
    Wait-Search $window 1
    Select-Result $window
    [void](Wait-Ui 'main reference result' { (Get-Text (Get-Control $window 'Preview')).Contains('Rechnung München') })
    Set-Mode $window $labels.Name
    'Main window search, localized columns, selection, filter, and content preview passed.'

    $quickProcess = Start-App 'FavenioQuick.exe'
    $quick = Get-AppWindow $quickProcess $labels.Quick
    Assert-Scope $quick
    Assert-True ((Get-Grid $quick).Current.ColumnCount -eq 2) 'Quick Search should show Name and Path only.'
    Assert-True ((Get-Control $quick 'Archives').GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern).Current.ToggleState -eq [System.Windows.Automation.ToggleState]::Off) 'Quick archive search must start disabled.'
    $nameButton = Get-Control $quick 'QuickName'
    $contentButton = Get-Control $quick 'QuickContents'
    Assert-True ($nameButton.Current.BoundingRectangle.Right -le $contentButton.Current.BoundingRectangle.Left) `
        'Name and Contents must remain adjacent choices.'
    Set-Mode $quick $labels.Contents
    Set-Text $quick 'Query' 'München'
    Wait-Search $quick 1
    Select-Result $quick
    [void](Wait-Ui 'quick reference result' { (Get-Text (Get-Control $quick 'Preview')).Contains('Rechnung München') })
    Set-Mode $quick $labels.Name
    Set-Text $quick 'Query' $term
    Wait-Search $quick 2
    Set-Text $quick 'Query' ''
    [void](Wait-Ui 'Quick Search to clear the results' { (Get-Grid $quick).Current.RowCount -eq 0 })
    Start-Sleep -Milliseconds 750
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
    Stop-App $quickProcess
    $quickProcess = $null

    $bulk = Join-Path $scope 'Abbruchdateien'
    [IO.Directory]::CreateDirectory($bulk) | Out-Null
    # Der Inhaltssuchlauf liest jede Datei. Eine reine Namenssuche kann schon
    # vor der nächsten Abfrage durch den UIA-Client abgeschlossen sein.
    Set-Mode $window $labels.Contents
    $count = 0
    $cancelled = $false
    # Vor dem Lauf auflösen. Eine erneute UIA-Baumsuche zwischen Start und
    # Stopp kann auf schnellen Hosts länger dauern als der ganze Suchlauf.
    $stop = Get-Control $window 'Stop'
    $stopAction = $stop.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern)
    $startAction = (Get-Control $window 'Search').GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern)
    foreach ($limit in @(4096, 12000)) {
        for (; $count -lt $limit; ++$count) {
            [IO.File]::WriteAllText((Join-Path $bulk ('Abbruchprobe-{0:D5}.txt' -f $count)), 'Abbruchprobe-')
        }
        Write-Output "Prepared $count files for cancellation."
        Set-Text $window 'Query' 'Abbruchprobe-'
        $startAction.Invoke()
        if (!(Wait-Ui 'an enabled Stop button' { $stop.Current.IsEnabled } 2500 -Optional)) {
            Write-Output "Stop was not enabled at $count files. $((Get-Control $window 'Status').Current.Name)"
            continue
        }
        try { $stopAction.Invoke() }
        catch [System.Windows.Automation.ElementNotEnabledException] { continue }
        $status = Wait-Ui 'the stop request to finish' {
            if (-not $stop.Current.IsEnabled) { return (Get-Control $window 'Status').Current.Name }
        }
        if ($status -ceq $labels.Cancelled) { $cancelled = $true; break }
        Write-Output "Unexpected status after Stop at $count files. $status"
    }
    Assert-True $cancelled "The Stop button did not cancel the search of $count fixture files."
    Set-Mode $window $labels.Name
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
    try {
        [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree("Software\FavenioTestFixture\$tag", $false)
    }
    catch { $cleanupErrors += $_ }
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
