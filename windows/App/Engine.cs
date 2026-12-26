using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;
using static Favenio.Runtime;

namespace Favenio;

internal sealed class ProcessJob : IDisposable
{
    [StructLayout(LayoutKind.Sequential)]
    struct BasicLimits
    {
        public long ProcessTime, JobTime;
        public uint Flags;
        public nuint MinimumWorkingSet, MaximumWorkingSet;
        public uint ActiveProcesses;
        public nuint Affinity;
        public uint PriorityClass, SchedulingClass;
    }
    [StructLayout(LayoutKind.Sequential)]
    struct Limits
    {
        public BasicLimits Basic;
        public ulong ReadOps, WriteOps, OtherOps, ReadBytes, WriteBytes, OtherBytes;
        public nuint ProcessMemory, JobMemory, PeakProcessMemory, PeakJobMemory;
    }
    [DllImport("kernel32", SetLastError = true)]
    private static extern SafeFileHandle CreateJobObjectW(IntPtr attributes, IntPtr name);
    [DllImport("kernel32", SetLastError = true)]
    private static extern bool SetInformationJobObject(SafeFileHandle job, int type, ref Limits info, int length);
    [DllImport("kernel32", SetLastError = true)]
    private static extern bool AssignProcessToJobObject(SafeFileHandle job, SafeProcessHandle process);
    private readonly SafeFileHandle handle = CreateJobObjectW(0, 0);
    public ProcessJob()
    {
        var limits = new Limits { Basic = new BasicLimits { Flags = 0x2000 } }; // KILL_ON_JOB_CLOSE
        if (handle.IsInvalid || !SetInformationJobObject(handle, 9, ref limits, Marshal.SizeOf<Limits>()))
        {
            var failure = new Win32Exception();
            handle.Dispose();
            throw failure;
        }
    }
    public void Add(Process process)
    {
        if (!AssignProcessToJobObject(handle, process.SafeHandle)) throw new Win32Exception();
    }
    public void Dispose() => handle.Dispose();
}

internal sealed record Outcome(int Code, string Diagnostics);

internal static class Engine
{
    // Ein kaputtes JSONL-Objekt darf weder unbegrenzt Speicher belegen noch
    // eine erfolgreich abgeschlossene Teilsuche vortäuschen.
    private static async Task ReadLines(Stream stream, int maximum, Func<string, Task> receive, CancellationToken token)
    {
        var bytes = new byte[65536];
        using var line = new MemoryStream();
        var utf8 = new UTF8Encoding(false, true);
        while (true)
        {
            var length = await stream.ReadAsync(bytes, token).ConfigureAwait(false);
            if (length == 0) break;
            for (int pos = 0; pos < length;)
            {
                int end = Array.IndexOf(bytes, (byte)10, pos, length - pos);
                var count = (end < 0 ? length : end) - pos;
                if (line.Length + count > maximum)
                    throw new InvalidDataException(T("Zu große Antwort des Suchkerns.", "Search engine response too large."));
                line.Write(bytes, pos, count);
                if (end < 0) break;
                token.ThrowIfCancellationRequested();
                await receive(utf8.GetString(line.GetBuffer(), 0, (int)line.Length).TrimEnd('\r')).ConfigureAwait(false);
                line.SetLength(0);
                pos = end + 1;
            }
        }
        if (line.Length != 0) throw new InvalidDataException(T("Unvollständige Ausgabe.", "Incomplete output."));
    }

    internal static async Task<Outcome> Run(IEnumerable<string> args, Func<string, Task> receive,
        CancellationToken token, string? input = null, int maximum = 4 * 1024 * 1024, bool actions = false)
    {
        token.ThrowIfCancellationRequested();
        using var job = new ProcessJob();
        using var child = Process.Start(Command(args, true, actions)) ?? throw new IOException();
        try
        {
            job.Add(child);
            using var cancel = token.Register(job.Dispose);
            var diagnostics = new StringBuilder();
            async Task Drain(Stream stream, int limit, Func<string, Task> callback)
            {
                try { await ReadLines(stream, limit, callback, token).ConfigureAwait(false); }
                catch { job.Dispose(); throw; }
            }
            var output = Drain(child.StandardOutput.BaseStream, maximum, receive);
            var errors = Drain(child.StandardError.BaseStream, 1024 * 1024, line => {
                if (diagnostics.Length < 32768) diagnostics.AppendLine(line[..Math.Min(line.Length, 32768 - diagnostics.Length)]);
                return Task.CompletedTask;
            });
            async Task Write()
            {
                try
                {
                    await child.StandardInput.WriteAsync("1".AsMemory(), token).ConfigureAwait(false);
                    if (input != null) await child.StandardInput.WriteAsync(input.AsMemory(), token).ConfigureAwait(false);
                }
                finally { child.StandardInput.Close(); }
            }
            await Task.WhenAll(output, errors, Write(), child.WaitForExitAsync()).ConfigureAwait(false);
            token.ThrowIfCancellationRequested();
            return new(child.ExitCode, diagnostics.ToString().Trim());
        }
        finally
        {
            job.Dispose();
            if (!child.HasExited)
            {
                try { child.Kill(entireProcessTree: true); } catch (InvalidOperationException) { }
                await child.WaitForExitAsync().ConfigureAwait(false);
            }
        }
    }
}
