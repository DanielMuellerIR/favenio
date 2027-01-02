// Adaptiert aus Poor Man’s Text. Herkunft und WTFPL siehe LICENSE.PoorMansText.txt.

using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.RegularExpressions;
using static Favenio.Setup.Program;

namespace Favenio.Setup;

internal sealed record Options(bool StartMenu = true, bool Explorer = true);

internal sealed record InstalledVersion(string Directory, string Version, Dictionary<string, string> Files, List<string> Directories);

internal sealed record SavedRegistryValue(string Data, bool IsNumber);

internal sealed record PendingRegistryWrite(string Id, SavedRegistryValue Value, string? CreatedBy = null);

internal sealed record PendingPublication(
    string Id, string? PreviousHash, string NextHash, InstalledVersion Application, Options Options, string? NoticeHash);

internal sealed class TermsRequiredException() : InvalidOperationException(
    T("Reopen setup to review the Windows runtime terms.",
        "Öffnen Sie das Setup erneut, um die Bedingungen für die Windows-Laufzeit zu lesen."));

internal sealed record RuntimeTerms(string Text, string Digest)
{
    internal bool Accepted(string? stored)
    {
        if (string.Equals(stored, Digest, StringComparison.OrdinalIgnoreCase)) return true;
        // Bis 0.76.1 umfasste der Hash auch Links und weitere Lizenzen.
        // Diese beiden Altstände belegen ausschließlich die damaligen Bedingungen.
        return Digest == "3A1BD5EE8BDB22735E6C0D2E1A515A3C583B279895BAE54534A8242EE6E3E9A7" &&
            stored?.ToUpperInvariant() is
                "08AA7A051C0A49E99A5B7C143C79BB8A2772A7767EDF7EC607C77CBB031F10D7" or // 0.75.0–0.76.0
                "6C5D4F9DF53F47F90BBFB9192011889765A9A14BCA806C2A6554BCB486DE01B7";   // 0.76.1
    }
}

internal sealed record UninstallResult(bool Complete, List<string> Warnings);
internal sealed record UninstallRecovery(string Id, string Hash);

internal sealed class State
{
    [JsonRequired]
    public string Format { get; set; } = Engine.StateFormat;
    [JsonRequired]
    public string Owner { get; set; } = Guid.NewGuid().ToString("N");
    public string? ManagerHash { get; set; }
    public PendingPublication? Pending { get; set; }
    public UninstallRecovery? UninstallRecovery { get; set; }
    public Dictionary<string, string> RetiredManagers { get; set; } = new(StringComparer.Ordinal);
    public InstalledVersion? Active { get; set; }
    public bool RegistrationPending { get; set; }
    public string? RegistrationFrom { get; set; }
    public string? NoticeHash { get; set; }
    public List<InstalledVersion> Retired { get; set; } = [];
    public Options Options { get; set; } = new();
    public Dictionary<string, string> Links { get; set; } = new(StringComparer.Ordinal);
    public Dictionary<string, SavedRegistryValue> RegistryValues { get; set; } = new(StringComparer.Ordinal);
    public List<string> RegistryKeys { get; set; } = [];
    public PendingRegistryWrite? RegistryWrite { get; set; }
    public InstalledVersion? PreparedApplication { get; set; }
}

internal static class Engine
{
    internal const string StateFormat = "org.favenio.windows-setup.1";
    internal const string GuiName = "Favenio.exe";
    internal const string QuickName = "FavenioQuick.exe";
    private const string CliName = "favenio-cli.exe";
    private const string Python = "python/python.exe";
    private const string ManagerName = "Favenio.Setup.exe";
    private static readonly string[] RequiredFiles = [GuiName, QuickName, CliName, "engine/favenio.py", "engine/engine_actions.py", Python, "LICENSE",
        "python/LICENSE.txt", "THIRD-PARTY-NOTICES.txt", "pdfium.dll", "Favenio.Document.exe"];
    private static readonly string[] RunningPrograms = [GuiName, QuickName, CliName, Python, "Favenio.Document.exe"];
    internal static readonly string ProductVersion =
        typeof(Engine).Assembly.GetCustomAttribute<AssemblyInformationalVersionAttribute>()!.InformationalVersion;
    internal static readonly string Root = Path.Combine(UserFolder(Environment.SpecialFolder.LocalApplicationData), "Favenio");
    internal static readonly string Applications = Path.Combine(Root, "Application");
    internal static readonly string Control = Path.Combine(Root, "Installer");
    internal static readonly string Manager = Path.Combine(Control, ManagerName);
    private static readonly string StatePath = Path.Combine(Control, "state.json");
    private const int MaximumStateBytes = 16 * 1024 * 1024;
    private static readonly JsonSerializerOptions Json = new() { WriteIndented = true };
    private static readonly Lazy<RuntimeTerms> TermsResource = new(ReadTerms);
    internal static RuntimeTerms Terms => TermsResource.Value;

    private static RuntimeTerms ReadTerms()
    {
        using var resource = typeof(Engine).Assembly.GetManifestResourceStream("Favenio.Setup.RuntimeTerms.txt")
            ?? throw new InvalidDataException(T("Setup contains no runtime terms.", "Das Setup enthält keine Bedingungen für die Windows-Laufzeit."));
        using var reader = new StreamReader(resource, Encoding.UTF8);
        string text = reader.ReadToEnd().ReplaceLineEndings("\n");
        // Der zweisprachige Zustimmungstext steht vor dem Lizenzverzeichnis.
        // Bei einer geänderten Gliederung keine Zustimmung ableiten.
        int end = text.IndexOf("\n\nLizenzen / Licenses\n", StringComparison.Ordinal);
        if (end <= 0) throw InvalidState();
        return new RuntimeTerms(text, Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(text[..end]))));
    }

    internal static string UserFolder(Environment.SpecialFolder folder)
    {
        string path = Environment.GetFolderPath(folder);
        if (string.IsNullOrEmpty(path) || !Path.IsPathFullyQualified(path))
            throw new IOException(T("The Windows user folder is unavailable: ", "Der Windows-Benutzerordner ist nicht verfügbar: ") + folder);
        return path;
    }

    internal static State? ReadState()
    {
        SafePaths.Check(StatePath);
        if (!File.Exists(StatePath))
            return null;
        using var file = new FileStream(StatePath, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete);
        if (file.Length > MaximumStateBytes)
            throw InvalidState();
        var state = JsonSerializer.Deserialize<State>(file) ?? throw InvalidState();
        if (state.Format != StateFormat || !Guid.TryParseExact(state.Owner, "N", out _) ||
            state.ManagerHash != null && !SafePaths.IsHash(state.ManagerHash) ||
            state.NoticeHash != null && !SafePaths.IsHash(state.NoticeHash) ||
            state.UninstallRecovery is { } recovery &&
                (!Guid.TryParseExact(recovery.Id, "N", out _) || !SafePaths.IsHash(recovery.Hash)))
            throw InvalidState();
        return state;
    }

    internal static void Save(State state)
    {
        string temporary = Path.Combine(Control, Guid.NewGuid().ToString("N") + ".json");
        try
        {
            using (var file = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                JsonSerializer.Serialize(file, state, Json);
                if (file.Position > MaximumStateBytes)
                    throw InvalidState();
                file.Flush(flushToDisk: true);
            }
            State? prior = ReadState();
            if (prior != null && prior.Owner != state.Owner)
                throw InvalidState();
            File.Move(temporary, StatePath, overwrite: prior != null);
        }
        finally
        {
            if (File.Exists(temporary))
                File.Delete(temporary);
        }
    }

    internal static List<string> Install(Func<Options, Options> chooseOptions, string? updateFrom = null,
        string? updateTo = null, bool? acceptedTerms = null)
    {
        ValidationOfVersion(ProductVersion);
        if (updateTo != null && ProductVersion != updateTo)
            throw new InvalidOperationException(T("The setup version does not match the requested update.",
                "Die Setup-Version entspricht nicht dem angeforderten Update."));
        if (updateFrom != null)
            ValidationOfVersion(updateFrom);
        SafePaths.CreateDirectory(Control);
        SafePaths.CreateDirectory(Applications);
        using var installationLock = Lock();
        State state = ReadState() ?? new();
        var warnings = new List<string>();
        Artifacts.CheckRegistration(state);
        Artifacts.RecoverRegistryWrite(state, warnings);
        Artifacts.CheckInstallLocation(state);
        string executable = Environment.ProcessPath ?? throw new IOException(T("The setup executable is unavailable.", "Die Setup-Datei ist nicht verfügbar."));
        string executableHash = SafePaths.Hash(executable);
        bool continuing = false;
        if (updateFrom != null)
        {
            // Zwischen dem Managerwechsel und der letzten Registry-Schreiboperation
            // ist Active bereits das Ziel. Der Vorgänger bleibt im Journal erhalten.
            bool publishing = state.RegistrationPending && state.RegistrationFrom == updateFrom &&
                state.Active?.Version == ProductVersion && SameHash(state.ManagerHash, executableHash) &&
                SameHash(ReadFileHash(Manager), executableHash) && Terms.Accepted(state.NoticeHash) &&
                state.Options == chooseOptions(state.Options);
            bool predecessor = state.Active is { } active && active.Version == updateFrom &&
                Artifacts.IsRegistered(state, active);
            bool staged = state.Pending is { } pending && predecessor &&
                pending.Application.Version == ProductVersion && SameHash(pending.NextHash, executableHash) &&
                Terms.Accepted(pending.NoticeHash) && pending.Options == chooseOptions(pending.Options);
            if (CompareVersions(ProductVersion, updateFrom) <= 0 ||
                (state.Pending != null ? !staged : !publishing && !predecessor))
                throw new InvalidOperationException(T("The installed version no longer matches the expected version for this update.",
                    "Die installierte Version entspricht nicht mehr der für dieses Update erwarteten Version."));
            continuing = staged || publishing;
        }
        ResumePublication(state);
        PublishRegistration(state, warnings);
        if (!CleanPreparedApplication(state, warnings))
            throw new IOException(warnings[0]);
        if (continuing)
        {
            CleanRetired(state, warnings);
            return warnings;
        }
        if (state.Active != null && CompareVersions(ProductVersion, state.Active.Version) < 0)
            throw new InvalidOperationException(T("A newer version is already installed.", "Eine neuere Version ist bereits installiert."));

        string? managerHash = ReadFileHash(Manager);
        if (managerHash != null && !SameHash(managerHash, state.ManagerHash))
            throw new IOException(T("The setup manager belongs to a different installation: ", "Der Setup-Manager gehört zu einer anderen Installation: ") + Manager);

        string noticeHash = Terms.Digest;
        // Manuelle unbeaufsichtigte Installationen behalten ihren bisherigen Vertrag.
        bool consentGranted = acceptedTerms ?? (updateFrom == null);
        if (!consentGranted && (state.Active == null || !Terms.Accepted(state.NoticeHash)))
            throw new TermsRequiredException();
        Options options = chooseOptions(state.Options);
        var application = Extract(state);
        state.PreparedApplication = null;
        string? staging = null;
        bool saved = false;
        try
        {
            if (SameHash(managerHash, executableHash))
            {
                CommitApplication(state, application, options, noticeHash);
                Save(state);
                saved = true;
            }
            else
            {
                string id = Guid.NewGuid().ToString("N");
                staging = ManagerTransactionPath("next", id);
                // Erst das Ersatzprogramm abschließen, dann seine Identität
                // und das entpackte Bundle vor jedem Namenswechsel sichern.
                using (var source = File.OpenRead(executable))
                using (var target = new FileStream(staging, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                {
                    source.CopyTo(target);
                    target.Flush(flushToDisk: true);
                }
                string stagedHash = SafePaths.Hash(staging);
                if (!SameHash(executableHash, stagedHash))
                    throw InvalidState();
                state.Pending = new PendingPublication(id, managerHash, stagedHash, application, options, noticeHash);
                Save(state);
                saved = true;
#if SETUP_TEST
                InterruptTest("Pending");
#endif
                ResumePublication(state);
            }
        }
        finally
        {
            if (!saved)
            {
                _ = RemoveInstalledFiles(application, []);
                if (staging != null)
                    _ = SafePaths.RemoveOwnedFile(staging, executableHash);
            }
        }

        PublishRegistration(state, warnings);
        CleanRetired(state, warnings);
        return warnings;
    }

#if SETUP_TEST
    internal static void InterruptTest(string point)
    {
        if (Environment.GetEnvironmentVariable("FAVENIO_SETUP_TEST") == point)
            Environment.Exit(90);
    }
#endif

    private static void ResumePublication(State state, bool cancelUnpublished = false)
    {
        if (state.Pending is not { } pending)
            return;
        if (!SafePaths.IsHash(pending.NextHash) ||
            pending.NoticeHash != null && !SafePaths.IsHash(pending.NoticeHash) ||
            pending.PreviousHash is { } oldHash && (!SafePaths.IsHash(oldHash) || !SameHash(oldHash, state.ManagerHash)) ||
            SameHash(pending.NextHash, pending.PreviousHash))
            throw InvalidState();

        string staged = ManagerTransactionPath("next", pending.Id);
        string backup = ManagerTransactionPath("previous", pending.Id);
        string? currentHash = ReadFileHash(Manager);
        string? backupHash = ReadFileHash(backup);
        if (backupHash != null && !SameHash(backupHash, pending.PreviousHash))
            throw InvalidState();

        if (cancelUnpublished && !SameHash(currentHash, pending.NextHash))
        {
            // Der registrierte Deinstaller kann selbst der alte Manager sein.
            // Beim Deinstallieren muss die noch unveröffentlichte EXE diese
            // laufende Instanz nicht ersetzen.
            if (currentHash != null && !SameHash(currentHash, pending.PreviousHash))
                throw InvalidState();
            if (currentHash == null && pending.PreviousHash != null)
            {
                if (backupHash == null)
                    throw InvalidState();
                File.Move(backup, Manager);
            }
            RememberRetiredManagers(state, pending, staged, backup);
            state.Retired.Add(pending.Application);
            state.Pending = null;
            Save(state);
            return;
        }

        string directory = ApplicationDirectory(pending.Application);
        var applicationFiles = new Dictionary<string, string>(pending.Application.Files, StringComparer.OrdinalIgnoreCase);
        if (RequiredFiles.Any(name => !applicationFiles.TryGetValue(name, out string? hash) ||
            !SameHash(ReadFileHash(SafePaths.Child(directory, name)), hash)))
            throw InvalidState();

        if (!SameHash(currentHash, pending.NextHash))
        {
            if (!SameHash(ReadFileHash(staged), pending.NextHash))
                throw InvalidState();
            if (currentHash != null)
            {
                if (!SameHash(currentHash, pending.PreviousHash) || backupHash != null)
                    throw InvalidState();
                File.Replace(staged, Manager, backup);
            }
            else
            {
                // Der alte Name kann nach einem unterbrochenen Austausch
                // bereits im Sicherungspfad liegen.
                if (pending.PreviousHash != null && backupHash == null)
                    throw InvalidState();
                File.Move(staged, Manager);
            }
            if (!SameHash(ReadFileHash(Manager), pending.NextHash))
                throw InvalidState();
        }

        RememberRetiredManagers(state, pending, staged, backup);
        state.ManagerHash = pending.NextHash;
        state.Pending = null;
        CommitApplication(state, pending.Application, pending.Options, pending.NoticeHash);
        Save(state);
    }

    private static void RememberRetiredManagers(State state, PendingPublication pending, string staged, string backup)
    {
        if (pending.PreviousHash != null)
            state.RetiredManagers[Path.GetFileName(backup)] = pending.PreviousHash;
        state.RetiredManagers[Path.GetFileName(staged)] = pending.NextHash;
    }

    private static string ManagerTransactionPath(string kind, string id)
    {
        if (!Guid.TryParseExact(id, "N", out _))
            throw InvalidState();
        return SafePaths.Child(Control, "." + kind + "-" + id + ".exe");
    }

    private static string? ReadFileHash(string path)
    {
        SafePaths.Check(path);
        if (Directory.Exists(path))
            throw InvalidState();
        return File.Exists(path) ? SafePaths.Hash(path) : null;
    }

    private static bool SameHash(string? left, string? right) =>
        left != null && string.Equals(left, right, StringComparison.OrdinalIgnoreCase);

    private static void CommitApplication(State state, InstalledVersion application, Options options, string? noticeHash)
    {
        state.RegistrationFrom = state.Active?.Version;
        if (state.Active != null)
            state.Retired.Add(state.Active);
        state.Active = application;
        state.Options = options;
        state.RegistrationPending = true;
        state.NoticeHash = noticeHash;
    }

    private static void PublishRegistration(State state, List<string> warnings)
    {
        if (!state.RegistrationPending)
            return;
#if SETUP_TEST
        InterruptTest("RegistrationPending");
#endif
        Artifacts.Apply(state, state.Active ?? throw InvalidState(), warnings);
        if (state.UninstallRecovery != null && Artifacts.UsesManagerForUninstall(state))
            CleanUninstallRecovery(state, warnings);
        state.RegistrationPending = false;
        state.RegistrationFrom = null;
        Save(state);
    }

    private static string RecoveryPath(UninstallRecovery recovery) => ManagerTransactionPath("uninstall", recovery.Id);

    private static string RecoveryStaging(UninstallRecovery recovery) =>
        ManagerTransactionPath("uninstall-copy", recovery.Id);

    private static bool IsCopyPrefix(Stream source, Stream staged)
    {
        if (staged.Length > source.Length) return false;
        source.Position = 0;
        var expected = new byte[65536];
        var actual = new byte[65536];
        while (staged.Position < staged.Length)
        {
            int count = (int)Math.Min(actual.Length, staged.Length - staged.Position);
            staged.ReadExactly(actual.AsSpan(0, count));
            source.ReadExactly(expected.AsSpan(0, count));
            if (!actual.AsSpan(0, count).SequenceEqual(expected.AsSpan(0, count)))
                return false;
        }
        return true;
    }

    private static string PrepareUninstallRecovery(State state, FileStream source, string hash)
    {
        var recovery = state.UninstallRecovery;
        if (recovery != null)
        {
            using var verified = SafePaths.OpenOwnedFile(RecoveryPath(recovery), hash, out var status);
            if (verified != null) return RecoveryPath(recovery);
            if (!SameHash(recovery.Hash, hash) || status is Removal.InUse or Removal.Unavailable)
                throw InvalidState();
            // Fremde Kopie erhalten. Der geprüfte Manager kann eine neue
            // Kopie veröffentlichen, bevor die Registry umgestellt wird.
            if (status == Removal.Changed) recovery = null;
        }
        if (recovery == null)
        {
            recovery = new UninstallRecovery(Guid.NewGuid().ToString("N"), hash);
            state.UninstallRecovery = recovery;
            Save(state);
        }
#if SETUP_TEST
        InterruptTest("RecoveryJournal");
#endif
        string stagedPath = RecoveryStaging(recovery);
        string path = RecoveryPath(recovery);
        string? partialHash = null;
        bool complete = false;
        using (var staged = SafePaths.OpenRegularFileForRead(stagedPath, out var status))
        {
            if (staged != null)
            {
                if (!IsCopyPrefix(source, staged)) throw InvalidState();
                complete = staged.Length == source.Length;
                if (!complete)
                {
                    staged.Position = 0;
                    partialHash = Convert.ToHexString(SHA256.HashData(staged));
                }
            }
            else if (status != Removal.Removed)
                throw InvalidState();
        }
        if (!complete)
        {
            if (partialHash != null && SafePaths.RemoveOwnedFile(stagedPath, partialHash) != Removal.Removed)
                throw InvalidState();
            // Der Zustand erfasst schon ID und Sollhash. Abgebrochene
            // Teilkopien können anhand dieser ID und der Quellbytes zugeordnet werden.
            source.Position = 0;
            using (var target = new FileStream(stagedPath, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
#if SETUP_TEST
                if (Environment.GetEnvironmentVariable("FAVENIO_SETUP_TEST") == "RecoveryPartial")
                {
                    target.WriteByte((byte)source.ReadByte());
                    target.Flush(flushToDisk: true);
                    InterruptTest("RecoveryPartial");
                }
#endif
                source.CopyTo(target);
                target.Flush(flushToDisk: true);
            }
#if SETUP_TEST
            InterruptTest("RecoveryCopied");
#endif
        }
        using (var verified = SafePaths.OpenOwnedFile(stagedPath, hash, out _))
        {
            if (verified == null) throw InvalidState();
        }
        File.Move(stagedPath, path);
        return path;
    }

    private static bool CleanUninstallRecovery(State state, List<string> warnings, Action? unregister = null)
    {
        if (state.UninstallRecovery is not { } recovery) return true;
        string staged = RecoveryStaging(recovery);
        var stagingRemoval = SafePaths.RemoveOwnedFile(staged, recovery.Hash);
        if (stagingRemoval is Removal.InUse or Removal.Unavailable)
        {
            warnings.Add(T("The staged uninstall copy could not be removed: ",
                "Die temporäre Deinstallationskopie konnte nicht entfernt werden: ") + staged);
            return false;
        }
        if (stagingRemoval == Removal.Changed)
            warnings.Add(T("The changed staged uninstall copy was kept: ",
                "Die geänderte temporäre Deinstallationskopie wurde erhalten: ") + staged);
        string path = RecoveryPath(recovery);
        var removal = SafePaths.RemoveOwnedFile(path, recovery.Hash, unregister);
        if (removal is Removal.InUse or Removal.Unavailable)
        {
            warnings.Add(T("The uninstall recovery copy could not be removed: ",
                "Die Deinstallationskopie konnte nicht entfernt werden: ") + path);
            return false;
        }
        if (removal == Removal.Changed)
            warnings.Add(T("The changed uninstall recovery copy was kept: ",
                "Die geänderte Deinstallationskopie wurde erhalten: ") + path);
        state.UninstallRecovery = null;
        return true;
    }

    internal static UninstallResult Uninstall(string? expectedStateHash = null)
    {
        if (ReadState() == null)
            return new(true, []);
        using var installationLock = Lock(wait: expectedStateHash != null);
        State? state = ReadState();
        if (state == null || expectedStateHash != null && !SafePaths.HashMatches(StatePath, expectedStateHash))
            return new(true, []);
        if (state.UninstallRecovery is { } recovery &&
            string.Equals(Environment.ProcessPath, RecoveryPath(recovery), StringComparison.OrdinalIgnoreCase))
        {
            if (state.Active != null) return new(true, []);
            if (!SafePaths.HashMatches(RecoveryPath(recovery), recovery.Hash)) throw InvalidState();
            ScheduleManagerRemoval(RecoveryPath(recovery), recovery.Hash, SafePaths.Hash(StatePath));
            return new(false, [T("Uninstallation will continue after this process exits.",
                "Die Deinstallation wird nach Ende dieses Prozesses fortgesetzt.")]);
        }
        ResumePublication(state, cancelUnpublished: true);
        if (state.Active != null)
            state.Retired.Add(state.Active);
        state.Active = null;
        state.RegistrationPending = false;
        state.RegistrationFrom = null;
        state.Options = new(StartMenu: false, Explorer: false);
        Save(state);

        var warnings = new List<string>();
        bool preparedRemoved = CleanPreparedApplication(state, warnings);
        CleanRetired(state, warnings);
        bool hasRetiredFiles = !preparedRemoved || state.Retired.Count != 0 || state.RetiredManagers.Count != 0;
        bool integrationsRemoved = Artifacts.RemoveIntegrations(state, warnings);
        if (hasRetiredFiles || !integrationsRemoved)
            return new(false, warnings);

        bool unregistered = false;
        void Unregister()
        {
            if (unregistered) return;
            Artifacts.CompleteUninstall(state, warnings);
            unregistered = true;
        }

        if (state.ManagerHash != null)
        {
            if (string.Equals(Environment.ProcessPath, Manager, StringComparison.OrdinalIgnoreCase))
            {
                ScheduleManagerRemoval(Manager, state.ManagerHash, SafePaths.Hash(StatePath));
                warnings.Add(T("The setup manager will be removed after this process exits. If it is still in use, run the uninstaller again.",
                    "Der Setup-Manager wird nach Ende dieses Prozesses entfernt. Falls er weiter verwendet wird, starten Sie die Deinstallation erneut."));
                return new(false, warnings);
            }

            string? recoveryPath;
            using (var source = SafePaths.OpenOwnedFile(Manager, state.ManagerHash, out var managerStatus))
            {
                if (source == null && managerStatus is Removal.InUse or Removal.Unavailable)
                {
                    warnings.Add(T("The setup manager could not be opened. Close it and run the uninstaller again.",
                        "Der Setup-Manager konnte nicht geöffnet werden. Schließen Sie ihn und starten Sie die Deinstallation erneut."));
                    return new(false, warnings);
                }
                recoveryPath = source == null ? null : PrepareUninstallRecovery(state, source, state.ManagerHash);
            }
            // Die geprüfte Kopie bleibt bis zum Abschluss der Löschmarkierung
            // gegen gleichzeitige Schreib- und Namensänderungen geöffnet.
            using var recoveryGuard = recoveryPath == null ? null :
                SafePaths.OpenOwnedFile(recoveryPath, state.ManagerHash, out _) ?? throw InvalidState();
            if (recoveryPath != null)
                Artifacts.RegisterUninstallRecovery(state, recoveryPath, warnings);
            var removal = SafePaths.RemoveOwnedFile(Manager, state.ManagerHash, manager: true);
            if (expectedStateHash != null)
            {
                // Der Loader kann die EXE unter Emulation nach dem Prozessende
                // noch kurz sperren. Der Installationszustand bleibt gesperrt.
                for (int attempt = 0; attempt < 40 && removal == Removal.InUse; ++attempt)
                {
                    Thread.Sleep(250);
                    removal = SafePaths.RemoveOwnedFile(Manager, state.ManagerHash, manager: true);
                }
            }
            if (removal is Removal.InUse or Removal.Unavailable)
            {
                warnings.Add(T("The setup manager could not be removed. Close it and run the uninstaller again.",
                    "Der Setup-Manager konnte nicht entfernt werden. Schließen Sie ihn und starten Sie die Deinstallation erneut."));
                return new(false, warnings);
            }
            if (removal == Removal.Changed)
                warnings.Add(T("The setup manager was kept: ", "Der Setup-Manager wurde erhalten: ") + Manager);
        }

        if (!CleanUninstallRecovery(state, warnings, Unregister)) return new(false, warnings);
        // Bei einer fehlenden oder fremden Kopie gibt es keine Löschmarkierung.
        Unregister();
        SafePaths.Check(StatePath);
        File.Delete(StatePath);
        RemoveEmpty(Applications);
        return new(true, warnings);
    }

    private static FileStream Lock(bool wait = false)
    {
        string path = Path.Combine(Control, "setup.lock");
        SafePaths.Check(path);
        long deadline = Environment.TickCount64 + 10_000;
        while (true)
        {
            try { return new FileStream(path, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None); }
            catch (IOException exception) when (wait && (exception.HResult & 0xffff) is 32 or 33 &&
                Environment.TickCount64 < deadline)
            {
                Thread.Sleep(50);
            }
            catch (IOException exception)
            {
                throw new IOException(T("Setup is already in use.", "Das Setup wird bereits verwendet."), exception);
            }
        }
    }

    private static InvalidDataException InvalidState() => new(T(
        "An unrecognized installer state already exists. It was kept.",
        "Ein unbekannter Installationszustand ist bereits vorhanden. Er wurde erhalten."));

    private static int CompareVersions(string left, string right)
    {
        ValidationOfVersion(left);
        ValidationOfVersion(right);
        var a = left.Split('-', 2);
        var b = right.Split('-', 2);
        int result = Version.Parse(a[0]).CompareTo(Version.Parse(b[0]));
        if (result != 0)
            return result;
        string? prereleaseA = left.Contains('-') ? a[1] : null;
        string? prereleaseB = right.Contains('-') ? b[1] : null;
        if (prereleaseA == prereleaseB)
            return 0;
        if (prereleaseA == null || prereleaseB == null)
            return prereleaseA == null ? 1 : -1;
        string[] labelsA = prereleaseA.Split('.');
        string[] labelsB = prereleaseB.Split('.');
        for (int i = 0; i < Math.Min(labelsA.Length, labelsB.Length); ++i)
        {
            bool numericA = long.TryParse(labelsA[i], out long valueA);
            bool numericB = long.TryParse(labelsB[i], out long valueB);
            int order = numericA && numericB ? valueA.CompareTo(valueB) :
                numericA != numericB ? numericA ? -1 : 1 : string.CompareOrdinal(labelsA[i], labelsB[i]);
            if (order != 0)
                return order;
        }
        return labelsA.Length.CompareTo(labelsB.Length);
    }

    private static void ValidationOfVersion(string version)
    {
        if (!Regex.IsMatch(version, @"\A[0-9]+\.[0-9]+\.[0-9]+(?:\.[0-9]+)?(?:-[a-zA-Z0-9.-]+)?\z") ||
            version.Length > 64 || !Version.TryParse(version.Split('-')[0], out _))
            throw new InvalidDataException(T("Invalid setup version.", "Ungültige Setup-Version."));
    }

    private static InstalledVersion Extract(State state)
    {
        const long maxFileSize = 1024L * 1024 * 1024;
        const long maxAllFiles = 6 * maxFileSize;
        using var resource = typeof(Engine).Assembly.GetManifestResourceStream("Favenio.Setup.Payload.zip")
            ?? throw new InvalidDataException(T("Setup contains no application bundle.", "Das Setup enthält kein Programmpaket."));
        using var archive = new ZipArchive(resource, ZipArchiveMode.Read);
        if (archive.Entries.Count > 20_000)
            throw new InvalidDataException(T("The application bundle has too many entries.", "Das Programmpaket enthält zu viele Einträge."));

        string id = Guid.NewGuid().ToString("N");
        string stage = Path.Combine(Applications, ".stage-" + id);
        string versionDirectory = "favenio-" + ProductVersion + "-" + id;
        var entries = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var directories = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var sources = new Dictionary<string, ZipArchiveEntry>(StringComparer.OrdinalIgnoreCase);
        long total = 0;
        foreach (var entry in archive.Entries)
        {
            string name = entry.FullName.Replace('\\', '/');
            bool isDirectory = name.EndsWith('/');
            string relative = isDirectory ? name[..^1] : name;
            _ = SafePaths.Child(stage, relative);
            if (!entries.Add(relative) || ((entry.ExternalAttributes >> 16) & 0xF000) == 0xA000 ||
                (entry.ExternalAttributes & (int)FileAttributes.ReparsePoint) != 0 ||
                entry.Length < 0 || entry.Length > maxFileSize || entry.Length > maxAllFiles - total ||
                isDirectory && entry.Length != 0)
                throw new InvalidDataException(T("Invalid entry in the application bundle: ", "Ungültiger Eintrag im Programmpaket: ") + relative);

            for (string? part = isDirectory ? relative : Parent(relative); part != null; part = Parent(part))
                directories.Add(part);
            if (!isDirectory)
                sources.Add(relative, entry);
            total += entry.Length;
        }
        if (RequiredFiles.Any(name => !sources.ContainsKey(name)) || directories.Overlaps(sources.Keys))
            throw new InvalidDataException(T("The application bundle is incomplete or contains conflicting paths.",
                "Das Programmpaket ist unvollständig oder enthält widersprüchliche Pfade."));

        var files = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        var application = new InstalledVersion(versionDirectory, ProductVersion, files, directories.ToList());
        SafePaths.CreateNewDirectory(stage);
        var buffer = new byte[128 * 1024];
        bool journaled = false;
        try
        {
            foreach (string directory in application.Directories.OrderBy(name => name.Length))
                SafePaths.CreateDirectory(SafePaths.Child(stage, directory));
            foreach (var entry in sources)
            {
                string destination = SafePaths.Child(stage, entry.Key);
                SafePaths.Check(destination);
                using var input = entry.Value.Open();
                using var output = new FileStream(destination, FileMode.CreateNew, FileAccess.ReadWrite, FileShare.None);
                using var digest = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
                long actual = 0;
                try
                {
                    for (int length; (length = input.Read(buffer)) != 0;)
                    {
                        actual += length;
                        if (actual > entry.Value.Length)
                            throw new InvalidDataException(T("A bundle entry exceeded its declared length.", "Ein Paketeintrag überschreitet seine angegebene Länge."));
                        output.Write(buffer, 0, length);
                        digest.AppendData(buffer, 0, length);
                    }
                    if (actual != entry.Value.Length)
                        throw new InvalidDataException(T("An application bundle entry is incomplete.", "Ein Eintrag des Programmpakets ist unvollständig."));
                    files.Add(entry.Key, Convert.ToHexString(digest.GetHashAndReset()));
                }
                catch
                {
                    // Auch eine unvollständige Datei nur entfernen, wenn ihr
                    // Inhalt über das selbst erstellte Handle noch belegbar ist.
                    try
                    {
                        output.Position = 0;
                        files.Add(entry.Key, Convert.ToHexString(SHA256.HashData(output)));
                    }
                    catch (IOException) { }
                    throw;
                }
            }

            // Vor dem Umbenennen beide möglichen Ablageorte durch ihre
            // gemeinsame ID und das Dateiverzeichnis im Journal festhalten.
            state.PreparedApplication = application;
            Save(state);
            journaled = true;
            Directory.Move(stage, ApplicationDirectory(application));
            return application;
        }
        catch (Exception exception) when (!journaled)
        {
            var warnings = new List<string>();
            if (RemoveInstalledFiles(application, stage, warnings) || warnings.Count != 0)
                throw new IOException(exception.Message + Environment.NewLine +
                    T("Files left in ", "Dateien verblieben unter ") + stage, exception);
            throw;
        }

        static string? Parent(string path)
        {
            int index = path.LastIndexOf('/');
            return index < 0 ? null : path[..index];
        }
    }

    internal static string ApplicationDirectory(InstalledVersion version)
    {
        if (!Regex.IsMatch(version.Directory, @"\Afavenio-[a-zA-Z0-9.-]+-[a-f0-9]{32}\z"))
            throw InvalidState();
        return SafePaths.Child(Applications, version.Directory);
    }

    private static bool CleanPreparedApplication(State state, List<string> warnings)
    {
        if (state.PreparedApplication is not { } application)
            return true;
        string published = ApplicationDirectory(application);
        string stage = SafePaths.Child(Applications, ".stage-" + application.Directory[^32..]);
        SafePaths.Check(stage);
        // Solange der Quellordner existiert, ist das Umbenennen unterblieben.
        // Ein zufällig bereits belegter Zielordner gehört in diesem Fall nicht uns.
        if (RemoveInstalledFiles(application, Directory.Exists(stage) ? stage : published, warnings))
        {
            warnings.Add(T("The interrupted installation could not be removed. Close the app and run setup again.",
                "Die unterbrochene Installation konnte nicht entfernt werden. Schließen Sie die App und starten Sie das Setup erneut."));
            return false;
        }
        state.PreparedApplication = null;
        Save(state);
        return true;
    }

    private static bool RemoveInstalledFiles(InstalledVersion version, List<string> warnings) =>
        RemoveInstalledFiles(version, ApplicationDirectory(version), warnings);

    private static bool RemoveInstalledFiles(InstalledVersion version, string directory, List<string> warnings)
    {
        if (RunningPrograms.Any(name => SafePaths.IsInUse(SafePaths.Child(directory, name))))
            return true;
        bool pending = false;
        foreach (var item in version.Files)
        {
            string path = SafePaths.Child(directory, item.Key);
            var outcome = SafePaths.RemoveOwnedFile(path, item.Value);
            pending |= outcome is Removal.InUse or Removal.Unavailable;
            if (outcome == Removal.Changed)
                warnings.Add(T("A changed file was kept: ", "Eine geänderte Datei wurde erhalten: ") + path);
        }
        foreach (string item in version.Directories.OrderByDescending(name => name.Length))
            RemoveEmpty(SafePaths.Child(directory, item));
        if (!RemoveEmpty(directory) && !pending)
            warnings.Add(T("Files left in ", "Dateien verblieben unter ") + directory);
        return pending;
    }

    private static void CleanRetired(State state, List<string> warnings)
    {
        state.Retired = state.Retired.Where(version => RemoveInstalledFiles(version, warnings)).ToList();
        foreach (var item in state.RetiredManagers.ToArray())
        {
            if (!Regex.IsMatch(item.Key, @"\A\.(?:next|previous)-[a-fA-F0-9]{32}\.exe\z"))
                throw InvalidState();
            string path = SafePaths.Child(Control, item.Key);
            var outcome = SafePaths.RemoveOwnedFile(path, item.Value);
            if (outcome is not (Removal.InUse or Removal.Unavailable))
                state.RetiredManagers.Remove(item.Key);
            if (outcome == Removal.Changed)
                warnings.Add(T("The old setup manager was kept: ", "Der bisherige Setup-Manager wurde erhalten: ") + path);
        }

        if (state.Retired.Count != 0 || state.RetiredManagers.Count != 0)
            warnings.Add(T("Some program files are in use. Close the app and run setup again to remove them.",
                "Einige Programmdateien werden verwendet. Schließen Sie die App und starten Sie das Setup erneut, um sie zu entfernen."));
        Save(state);
    }

    private static bool RemoveEmpty(string path)
    {
        try
        {
            SafePaths.Check(path);
            if (Directory.Exists(path))
                Directory.Delete(path, recursive: false);
            return true;
        }
        catch (IOException) { return false; }
        catch (UnauthorizedAccessException) { return false; }
    }

    internal static void Launch(string application, ReadOnlySpan<string> arguments)
    {
        if (!Directory.Exists(Control))
            throw NotInstalled();
        // Das alte Bundle darf erst nach der Prozesserzeugung bereinigt
        // werden. Ab dann hält der Windows-Loader die EXE geöffnet.
        using var installationLock = Lock(wait: true);
        State state = ReadState() ?? throw NotInstalled();
        var active = state.Active ?? throw NotInstalled();
        if (state.RegistrationPending)
        {
            if (!string.Equals(Environment.ProcessPath, Manager, StringComparison.OrdinalIgnoreCase) ||
                !SameHash(ReadFileHash(Manager), state.ManagerHash))
                throw InvalidState();
            var warnings = new List<string>();
            Artifacts.CheckRegistration(state);
            Artifacts.RecoverRegistryWrite(state, warnings);
            Artifacts.CheckInstallLocation(state);
            PublishRegistration(state, warnings);
            foreach (string warning in warnings)
                Console.Error.WriteLine(warning);
        }
#if SETUP_TEST
        if (arguments.Length == 1 && arguments[0] == "--setup-recovery-test")
            return;
#endif
        string directory = ApplicationDirectory(active);
        string exe = SafePaths.Child(directory, application);
        SafePaths.Check(exe);
        var start = new ProcessStartInfo(exe) { WorkingDirectory = directory, UseShellExecute = false };
        foreach (string argument in arguments)
            start.ArgumentList.Add(argument);
        Process.Start(start)?.Dispose();
    }

    private static IOException NotInstalled() =>
        new(T("Favenio is not installed.", "Favenio ist nicht installiert."));

    private static void ScheduleManagerRemoval(string sourcePath, string digest, string stateHash)
    {
        // Nach Prozessende führt eine geprüfte Kopie denselben Deinstaller aus.
        // Der Zustands-Hash verhindert, dass sie eine neue Installation entfernt.
        string script = $$"""
            Wait-Process -Id {{Environment.ProcessId}} -ErrorAction SilentlyContinue
            $ErrorActionPreference = 'Stop'
            $source = {{QuotePowerShell(sourcePath)}}
            $digest = {{QuotePowerShell(digest)}}
            $tempRoot = [IO.Path]::GetTempPath().TrimEnd('\')
            $folder = [IO.Path]::Combine($tempRoot, 'favenio-' + [Guid]::NewGuid().ToString('N'))
            $temp = [IO.Path]::Combine($folder, {{QuotePowerShell(ManagerName)}})
            $createdFolder = $false
            $createdFile = $false
            try {
                foreach ($entry in @($source, $tempRoot)) {
                    for ($path = $entry; $path; $path = [IO.Path]::GetDirectoryName($path)) {
                        if ([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint) { exit 1 }
                    }
                }
                $inputFile = [IO.File]::Open($source, 'Open', 'Read', 'Read')
                try {
                    if ((Get-FileHash -InputStream $inputFile -Algorithm SHA256).Hash -ne $digest) { exit 1 }
                    $inputFile.Position = 0
                    New-Item -ItemType Directory -Path $folder | Out-Null
                    $createdFolder = $true
                    $outputFile = [IO.File]::Open($temp, 'CreateNew', 'Write', 'None')
                    try { $inputFile.CopyTo($outputFile) }
                    finally { $outputFile.Dispose() }
                    $createdFile = $true
                } finally { $inputFile.Dispose() }
                $guard = [IO.File]::Open($temp, 'Open', 'Read', 'Read')
                try {
                    if ((Get-FileHash -InputStream $guard -Algorithm SHA256).Hash -ne $digest) { exit 1 }
                    $worker = Start-Process -FilePath $temp -ArgumentList 'finish-uninstall', {{QuotePowerShell(stateHash)}} -Wait -PassThru
                    exit $worker.ExitCode
                } finally { $guard.Dispose() }
            } finally {
                if ($createdFolder -and [IO.Directory]::Exists($folder) -and
                    -not ([IO.File]::GetAttributes($folder) -band [IO.FileAttributes]::ReparsePoint)) {
                    for ($attempt = 0; $createdFile -and [IO.File]::Exists($temp) -and $attempt -lt 40; $attempt++) {
                        try {
                            if ([IO.File]::GetAttributes($temp) -band [IO.FileAttributes]::ReparsePoint) { break }
                            if ((Get-FileHash -LiteralPath $temp -Algorithm SHA256).Hash -ne $digest) { break }
                            [IO.File]::Delete($temp)
                        } catch { Start-Sleep -Milliseconds 250 }
                    }
                    if (-not [IO.Directory]::EnumerateFileSystemEntries($folder).GetEnumerator().MoveNext()) {
                        [IO.Directory]::Delete($folder)
                    }
                }
            }
            """;
        PowerShell(script);
    }

    private static string QuotePowerShell(string value) => "'" + value.Replace("'", "''") + "'";

    private static void PowerShell(string script)
    {
        string system = UserFolder(Environment.SpecialFolder.System);
        string exe = Path.Combine(system, "WindowsPowerShell", "v1.0", "powershell.exe");
        var launch = new ProcessStartInfo(exe) { UseShellExecute = false, CreateNoWindow = true };
        // PowerShell 7 vererbt inkompatible Module an Windows PowerShell.
        // Der Deinstaller benötigt nur die Systemmodule, etwa für Get-FileHash.
        launch.Environment["PSModulePath"] = Path.Combine(Path.GetDirectoryName(exe)!, "Modules");
        launch.ArgumentList.Add("-NoProfile");
        launch.ArgumentList.Add("-NoLogo");
        launch.ArgumentList.Add("-NonInteractive");
        launch.ArgumentList.Add("-EncodedCommand");
        launch.ArgumentList.Add(Convert.ToBase64String(Encoding.Unicode.GetBytes(script)));
        Process.Start(launch)?.Dispose();
    }
}
