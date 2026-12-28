#requires -Version 5.1
param(
    [Parameter(Mandatory = $true)][string]$Bin,
    [Parameter(Mandatory = $true)][string]$WorkingRoot,
    [Parameter(Mandatory = $true)][ValidateSet('de', 'en')][string]$Language,
    [string]$CaptureDirectory,
    [string]$TestScript,
    [ValidateRange(1, 1800)][int]$TimeoutSeconds = 180
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
    throw 'Windows is required.'
}

if (-not ('FavenioTests.IsolatedDesktop' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using Microsoft.Win32.SafeHandles;

namespace FavenioTests
{
    public static class IsolatedDesktop
    {
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        private struct StartupInfo
        {
            public uint Size;
            public IntPtr Reserved;
            public string Desktop;
            public IntPtr Title;
            public uint X, Y, Width, Height, Columns, Rows, Attributes, Flags;
            public ushort Show, ReservedSize;
            public IntPtr ReservedData, Input, Output, Error;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct StartupInfoEx
        {
            public StartupInfo Info;
            public IntPtr Attributes;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct ProcessInfo
        {
            public IntPtr Process, Thread;
            public uint ProcessId, ThreadId;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct JobBasicLimits
        {
            public long ProcessTime, JobTime;
            public uint Flags;
            public UIntPtr MinWorkingSet, MaxWorkingSet;
            public uint ActiveProcesses;
            public UIntPtr Affinity;
            public uint PriorityClass, SchedulingClass;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct JobLimits
        {
            public JobBasicLimits Basic;
            public ulong ReadOps, WriteOps, OtherOps, ReadBytes, WriteBytes, OtherBytes;
            public UIntPtr ProcessMemory, JobMemory, PeakProcessMemory, PeakJobMemory;
        }

        [DllImport("user32.dll", ExactSpelling = true, SetLastError = true)]
        private static extern IntPtr GetProcessWindowStation();

        [DllImport("user32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
        private static extern bool GetUserObjectInformationW(IntPtr handle, int index, StringBuilder value,
            int bytes, out int required);

        [DllImport("user32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
        private static extern IntPtr CreateDesktopW(string name, IntPtr device, IntPtr mode, uint flags,
            uint access, IntPtr security);

        [DllImport("user32.dll", ExactSpelling = true, SetLastError = true)]
        private static extern bool CloseDesktop(IntPtr desktop);

        [DllImport("kernel32.dll", ExactSpelling = true, SetLastError = true)]
        private static extern IntPtr CreateJobObjectW(IntPtr security, IntPtr name);

        [DllImport("kernel32.dll", ExactSpelling = true, SetLastError = true)]
        private static extern bool SetInformationJobObject(IntPtr job, int kind, ref JobLimits limits, int bytes);

        [DllImport("kernel32.dll", ExactSpelling = true, SetLastError = true)]
        private static extern bool TerminateJobObject(IntPtr job, uint exitCode);

        [DllImport("kernel32.dll", ExactSpelling = true, SetLastError = true)]
        private static extern bool CloseHandle(IntPtr handle);

        [DllImport("kernel32.dll", ExactSpelling = true, SetLastError = true)]
        private static extern bool SetHandleInformation(SafeFileHandle handle, uint mask, uint flags);

        [DllImport("kernel32.dll", ExactSpelling = true, SetLastError = true)]
        private static extern bool InitializeProcThreadAttributeList(IntPtr list, int count, uint flags, ref IntPtr bytes);

        [DllImport("kernel32.dll", ExactSpelling = true, SetLastError = true)]
        private static extern bool UpdateProcThreadAttribute(IntPtr list, uint flags, IntPtr attribute, IntPtr value,
            IntPtr bytes, IntPtr previousValue, IntPtr previousSize);

        [DllImport("kernel32.dll", ExactSpelling = true)]
        private static extern void DeleteProcThreadAttributeList(IntPtr list);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
        private static extern bool CreateProcessW(string application, StringBuilder command, IntPtr processSecurity,
            IntPtr threadSecurity, bool inheritHandles, uint flags, IntPtr environment, string workingDirectory,
            ref StartupInfoEx startup, out ProcessInfo process);

        [DllImport("kernel32.dll", ExactSpelling = true, SetLastError = true)]
        private static extern uint WaitForSingleObject(IntPtr handle, uint milliseconds);

        [DllImport("kernel32.dll", ExactSpelling = true, SetLastError = true)]
        private static extern bool GetExitCodeProcess(IntPtr process, out int exitCode);

        private static void Check(bool success, string operation)
        {
            if (success) return;
            int error = Marshal.GetLastWin32Error();
            throw new Win32Exception(error, operation + ": " + new Win32Exception(error).Message);
        }

        private static string Quote(string argument)
        {
            // CreateProcessW uebergibt eine Zeichenkette. Backslashes vor
            // Anfuehrungszeichen und vor dem Schlusszeichen muessen verdoppelt werden.
            var result = new StringBuilder().Append('"');
            int slashes = 0;
            foreach (char character in argument)
            {
                if (character == '\\')
                {
                    slashes++;
                    continue;
                }
                result.Append('\\', character == '"' ? 2 * slashes + 1 : slashes).Append(character);
                slashes = 0;
            }
            return result.Append('\\', 2 * slashes).Append('"').ToString();
        }

        public static int Run(string executable, string[] arguments, string workingDirectory,
            string logs, uint timeoutMilliseconds, out bool timedOut)
        {
            timedOut = false;
            var command = new StringBuilder(Quote(executable));
            foreach (string argument in arguments) command.Append(' ').Append(Quote(argument));
            if (command.Length >= 32767) throw new ArgumentException("The child command line is too long.");

            var station = GetProcessWindowStation();
            Check(station != IntPtr.Zero, "GetProcessWindowStation");
            var stationName = new StringBuilder(260);
            int needed;
            Check(GetUserObjectInformationW(station, 2, stationName, stationName.Capacity * 2, out needed),
                "GetUserObjectInformationW");
            string name = "Favenio-" + Guid.NewGuid().ToString("N");
            IntPtr desktop = IntPtr.Zero;
            int desktopError = 0;
            // CreateDesktop kann den Desktop des aufrufenden Threads aendern.
            // Der PowerShell-Thread behaelt seinen Desktop.
            var creator = new Thread(delegate() {
                const uint desktopAccess = 0x01 | 0x02 | 0x40 | 0x80;
                desktop = CreateDesktopW(name, IntPtr.Zero, IntPtr.Zero, 0, desktopAccess, IntPtr.Zero);
                if (desktop == IntPtr.Zero) desktopError = Marshal.GetLastWin32Error();
            });
            creator.Start();
            creator.Join();
            if (desktop == IntPtr.Zero)
                throw new Win32Exception(desktopError, "CreateDesktopW: " + new Win32Exception(desktopError).Message);
            IntPtr job = IntPtr.Zero;
            try
            {
                job = CreateJobObjectW(IntPtr.Zero, IntPtr.Zero);
                Check(job != IntPtr.Zero, "CreateJobObjectW");
                var limits = new JobLimits();
                limits.Basic.Flags = 0x2000; // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
                Check(SetInformationJobObject(job, 9, ref limits, Marshal.SizeOf(typeof(JobLimits))),
                    "SetInformationJobObject");

                const FileShare sharing = FileShare.Read | FileShare.Delete;
                using (var input = new FileStream(Path.Combine(logs, "stdin"), FileMode.CreateNew, FileAccess.ReadWrite, sharing))
                using (var output = new FileStream(Path.Combine(logs, "stdout"), FileMode.CreateNew, FileAccess.Write, sharing))
                using (var error = new FileStream(Path.Combine(logs, "stderr"), FileMode.CreateNew, FileAccess.Write, sharing))
                {
                    foreach (var handle in new[] { input.SafeFileHandle, output.SafeFileHandle, error.SafeFileHandle })
                        Check(SetHandleInformation(handle, 1, 1), "SetHandleInformation");
                    var startup = new StartupInfoEx();
                    startup.Info.Size = (uint)Marshal.SizeOf(typeof(StartupInfoEx));
                    startup.Info.Desktop = stationName + "\\" + name;
                    startup.Info.Flags = 0x0100 | 0x0080; // STARTF_USESTDHANDLES | STARTF_FORCEOFFFEEDBACK
                    startup.Info.Input = input.SafeFileHandle.DangerousGetHandle();
                    startup.Info.Output = output.SafeFileHandle.DangerousGetHandle();
                    startup.Info.Error = error.SafeFileHandle.DangerousGetHandle();
                    return StartAndWait(executable, command, workingDirectory, job, ref startup, timeoutMilliseconds, out timedOut);
                }
            }
            finally
            {
                if (job != IntPtr.Zero) CloseHandle(job);
                CloseDesktop(desktop);
            }
        }

        private static int StartAndWait(string executable, StringBuilder command, string workingDirectory, IntPtr job,
            ref StartupInfoEx startup, uint timeoutMilliseconds, out bool timedOut)
        {
            timedOut = false;
            const int attributeCount = 2;
            IntPtr bytes = IntPtr.Zero;
            InitializeProcThreadAttributeList(IntPtr.Zero, attributeCount, 0, ref bytes);
            Check(bytes != IntPtr.Zero, "InitializeProcThreadAttributeList (size)");
            startup.Attributes = Marshal.AllocHGlobal(bytes);
            IntPtr handles = IntPtr.Zero, jobs = IntPtr.Zero;
            bool initialized = false;
            var process = new ProcessInfo();
            try
            {
                initialized = InitializeProcThreadAttributeList(startup.Attributes, attributeCount, 0, ref bytes);
                Check(initialized, "InitializeProcThreadAttributeList");
                IntPtr[] standard = { startup.Info.Input, startup.Info.Output, startup.Info.Error };
                int handlesBytes = standard.Length * IntPtr.Size;
                handles = Marshal.AllocHGlobal(handlesBytes);
                Marshal.Copy(standard, 0, handles, standard.Length);
                Check(UpdateProcThreadAttribute(startup.Attributes, 0, new IntPtr(0x00020002),
                    handles, new IntPtr(handlesBytes), IntPtr.Zero, IntPtr.Zero), "Set handle list");

                // Der Prozess und seine Kinder gehoeren ab CreateProcess zum Job.
                jobs = Marshal.AllocHGlobal(IntPtr.Size);
                Marshal.WriteIntPtr(jobs, job);
                Check(UpdateProcThreadAttribute(startup.Attributes, 0, new IntPtr(0x0002000D),
                    jobs, new IntPtr(IntPtr.Size), IntPtr.Zero, IntPtr.Zero), "Set job list");
                const uint extendedStartupInfo = 0x00080000, noConsoleWindow = 0x08000000;
                Check(CreateProcessW(executable, command, IntPtr.Zero, IntPtr.Zero, true, extendedStartupInfo | noConsoleWindow,
                    IntPtr.Zero, workingDirectory, ref startup, out process), "CreateProcessW");
                uint wait = WaitForSingleObject(process.Process, timeoutMilliseconds);
                if (wait == 258) // WAIT_TIMEOUT
                {
                    timedOut = true;
                    Check(TerminateJobObject(job, 124), "TerminateJobObject");
                    uint stopped = WaitForSingleObject(process.Process, 5000);
                    if (stopped == 258) throw new TimeoutException("The terminated test process did not signal within five seconds.");
                    Check(stopped == 0, "Wait for timed-out test to stop");
                    return 124;
                }
                Check(wait == 0, "WaitForSingleObject");
                int exitCode;
                Check(GetExitCodeProcess(process.Process, out exitCode), "GetExitCodeProcess");
                return exitCode;
            }
            finally
            {
                if (process.Thread != IntPtr.Zero) CloseHandle(process.Thread);
                if (process.Process != IntPtr.Zero) CloseHandle(process.Process);
                if (initialized) DeleteProcThreadAttributeList(startup.Attributes);
                Marshal.FreeHGlobal(jobs);
                Marshal.FreeHGlobal(handles);
                Marshal.FreeHGlobal(startup.Attributes);
            }
        }
    }
}
'@
}

$binDirectory = Get-Item -LiteralPath $Bin
$workDirectory = Get-Item -LiteralPath $WorkingRoot
if (!$TestScript) { $TestScript = Join-Path $PSScriptRoot 'Test-Desktop.ps1' }
$testFile = Get-Item -LiteralPath $TestScript
if ($binDirectory -isnot [IO.DirectoryInfo] -or $workDirectory -isnot [IO.DirectoryInfo] -or $testFile -isnot [IO.FileInfo]) {
    throw 'Bin and WorkingRoot must be directories and TestScript must be a file.'
}
$system = [Environment]::GetFolderPath([Environment+SpecialFolder]::System)
if ([Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
    $system = Join-Path $env:SystemRoot 'Sysnative'
}
$powershell = Join-Path $system 'WindowsPowerShell\v1.0\powershell.exe'
if ($PSVersionTable.PSEdition -eq 'Core') { $powershell = Join-Path $PSHOME 'pwsh.exe' }
$testRoot = Join-Path $workDirectory.FullName ('Favenio isolated test ' + [Guid]::NewGuid().ToString('N'))
[string[]]$arguments = @('-STA', '-NoProfile', '-NonInteractive', '-File', $testFile.FullName,
    '-Bin', $binDirectory.FullName, '-WorkingRoot', $testRoot, '-Language', $Language)
if ($CaptureDirectory) {
    $arguments += '-CaptureDirectory', $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($CaptureDirectory)
}

$logs = Join-Path $testRoot 'logs'
[void][IO.Directory]::CreateDirectory($logs)
try {
    $timedOut = $false
    try {
        $code = [FavenioTests.IsolatedDesktop]::Run($powershell, $arguments, $testRoot, $logs,
            [uint32]($TimeoutSeconds * 1000), [ref]$timedOut)
    }
    finally {
        foreach ($name in @('stdout', 'stderr')) {
            $file = Join-Path $logs $name
            if ([IO.File]::Exists($file)) {
                $target = if ($name -eq 'stdout') { [Console]::OpenStandardOutput() } else { [Console]::OpenStandardError() }
                $read = [IO.File]::Open($file, [IO.FileMode]::Open, [IO.FileAccess]::Read,
                    [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)
                try { $read.CopyTo($target); $target.Flush() }
                finally { $read.Dispose() }
            }
        }
    }
    if ($timedOut) { [Console]::Error.WriteLine("Isolated desktop test timed out after $TimeoutSeconds seconds.") }
}
finally {
    [IO.Directory]::Delete($testRoot, $true)
}
exit $code
