// Adaptiert aus Poor Man’s Text. Herkunft und WTFPL siehe LICENSE.PoorMansText.txt.

using System.IO;
using System.Runtime.InteropServices;
using Microsoft.Win32;
using static Favenio.Setup.Program;

namespace Favenio.Setup;

internal static class Artifacts
{
    private const string UninstallKey = @"Software\Microsoft\Windows\CurrentVersion\Uninstall\Favenio";
    private const string OwnerValue = "FavenioSetupOwner";
    private const string Product = "Favenio";
    private const string BaseLink = Product + ".lnk";
    private const string QuickLink = Product + " Quick.lnk";
    private static readonly ExplorerVerb[] ExplorerVerbs =
    [
        new(@"Software\Classes\Directory\shell\Favenio.Search", "%1", false),
        new(@"Software\Classes\Directory\shell\Favenio.QuickSearch", "%1", true),
        new(@"Software\Classes\Directory\Background\shell\Favenio.Search", "%V", false),
        new(@"Software\Classes\Directory\Background\shell\Favenio.QuickSearch", "%V", true)
    ];

    private sealed record ExplorerVerb(string Root, string Folder, bool Quick);

    internal static void CheckRegistration(State state)
    {
        using var key = Registry.CurrentUser.OpenSubKey(UninstallKey);
        if (key != null && !HasOwner(key, state))
            throw new IOException(T("A different program already owns the uninstall entry. It was kept.",
                "Der Deinstallationseintrag gehört zu einem anderen Programm. Er wurde erhalten."));
    }

    internal static void CheckInstallLocation(State state)
    {
        using var key = Registry.CurrentUser.OpenSubKey(UninstallKey);
        if (key == null)
            return;

        foreach (string name in new[] { "InstallLocation", "DisplayVersion" })
        {
            object? present = key.GetValue(name, null, RegistryValueOptions.DoNotExpandEnvironmentNames);
            if (present != null && (!state.RegistryValues.TryGetValue(RegistryId(UninstallKey, name), out var expected)
                || !Matches(key, name, present, expected)))
                throw new IOException(T("The Windows installation entry was changed. Setup kept it.",
                    "Der Windows-Installationseintrag wurde geändert. Setup hat ihn erhalten."));
        }
    }

    internal static bool IsRegistered(State state, InstalledVersion application)
    {
        using var key = Registry.CurrentUser.OpenSubKey(UninstallKey);
        return key != null && HasOwner(key, state) &&
            ReadString(key, "DisplayVersion") == application.Version &&
            string.Equals(ReadString(key, "InstallLocation"), Engine.ApplicationDirectory(application), StringComparison.OrdinalIgnoreCase);
    }

    private static string? ReadString(RegistryKey key, string name) =>
        key.GetValue(name, null, RegistryValueOptions.DoNotExpandEnvironmentNames) is string text &&
        key.GetValueKind(name) == RegistryValueKind.String ? text : null;

    internal static void Apply(State state, InstalledVersion application, List<string> warnings)
    {
        var uninstall = new Dictionary<string, SavedRegistryValue>(StringComparer.Ordinal)
        {
            ["DisplayName"] = new(Product, false),
            ["DisplayVersion"] = new(application.Version, false),
            ["InstallLocation"] = new(Engine.ApplicationDirectory(application), false),
            ["DisplayIcon"] = new(Path.Combine(Engine.ApplicationDirectory(application), Engine.GuiName), false),
            ["UninstallString"] = new(Quote(Engine.Manager) + " uninstall", false),
            ["QuietUninstallString"] = new(Quote(Engine.Manager) + " uninstall --silent", false),
            ["NoModify"] = new("1", true),
            ["NoRepair"] = new("1", true),
        };
        ReconcileRegistry(UninstallKey, state, new() { [""] = uninstall }, warnings);
        if (!IsRegistered(state, application))
            throw new IOException(T("Setup could not publish the installation in Windows. Run setup again.",
                "Setup konnte die Installation in Windows nicht eintragen. Starten Sie das Setup erneut."));
        ReconcileOptional(state, warnings);
    }

    internal static bool RemoveIntegrations(State state, List<string> warnings)
    {
        RecoverRegistryWrite(state, warnings);
        bool integrationsRemoved = ReconcileOptional(state, warnings);
        if (!integrationsRemoved)
            warnings.Add(T("Some integrations could not be removed. Run the uninstaller again.",
                "Einige Integrationen konnten nicht entfernt werden. Starten Sie die Deinstallation erneut."));
        return integrationsRemoved;
    }

    internal static bool UsesManagerForUninstall(State state)
    {
        using var key = Registry.CurrentUser.OpenSubKey(UninstallKey);
        return key != null && HasOwner(key, state) &&
            ReadString(key, "UninstallString") == Quote(Engine.Manager) + " uninstall" &&
            ReadString(key, "QuietUninstallString") == Quote(Engine.Manager) + " uninstall --silent";
    }

    internal static void RegisterUninstallRecovery(State state, string path, List<string> warnings)
    {
        using var prior = Registry.CurrentUser.OpenSubKey(UninstallKey);
        if (prior == null) return;
        CheckRegistration(state);
        var commands = new Dictionary<string, SavedRegistryValue>(StringComparer.Ordinal)
        {
            ["UninstallString"] = new(Quote(path) + " uninstall", false),
            ["QuietUninstallString"] = new(Quote(path) + " uninstall --silent", false),
        };
        var owned = commands.Where(command =>
        {
            object? present = prior.GetValue(command.Key, null, RegistryValueOptions.DoNotExpandEnvironmentNames);
            return present == null ||
                state.RegistryValues.TryGetValue(RegistryId(UninstallKey, command.Key), out var expected) &&
                Matches(prior, command.Key, present, expected);
        }).ToDictionary(command => command.Key, command => command.Value, StringComparer.Ordinal);
        ReconcileRegistry(UninstallKey, state, new() { [""] = owned }, warnings);
        if (!owned.Any(command => ReadString(prior, command.Key) == command.Value.Data))
            throw new IOException(T("The uninstall recovery command could not be registered.",
                "Der Wiederaufnahmebefehl für die Deinstallation konnte nicht registriert werden."));
        prior.Flush();
    }

    internal static void CompleteUninstall(State state, List<string> warnings)
    {
        foreach (var verb in ExplorerVerbs)
            ReconcileRegistry(verb.Root, state, new(), warnings);
        ReconcileRegistry(UninstallKey, state, new(), warnings);
    }

    private static bool ReconcileOptional(State state, List<string> warnings)
    {
        bool startMenu = TryOptional(() => ReconcileLink("StartMenu", BaseLink, Product,
            "launch-gui", state.Options.StartMenu, state, warnings), warnings);
        bool quickMenu = TryOptional(() => ReconcileLink("StartMenuQuick", QuickLink,
            T("Favenio Quick Search", "Favenio-Schnellsuche"), "launch-quick", state.Options.StartMenu, state, warnings), warnings);
        bool explorer = true;
        foreach (var verb in ExplorerVerbs)
            explorer &= TryOptional(() => ReconcileExplorer(verb, state, warnings), warnings);
        SHChangeNotify(0x08000000, 0, IntPtr.Zero, IntPtr.Zero);
        return startMenu && quickMenu && explorer;
    }

    private static bool ReconcileExplorer(ExplorerVerb verb, State state, List<string> warnings)
    {
        var desired = new Dictionary<string, Dictionary<string, SavedRegistryValue>>(StringComparer.Ordinal);
        if (state.Options.Explorer)
        {
            string label = verb.Quick ? T("Search with Favenio Quick", "Mit Favenio-Schnellsuche durchsuchen") :
                T("Search with Favenio", "Mit Favenio durchsuchen");
            string launch = verb.Quick ? "launch-quick" : "launch-gui";
            // Der Zusatz \. hält den Pfad auch bei Laufwerkswurzeln korrekt
            // quotiert. Ein abschließender Backslash würde das Anführungszeichen maskieren.
            string folder = Quote(verb.Folder + @"\.");
            desired[""] = new()
            {
                ["MUIVerb"] = new(label, false),
                ["Icon"] = new(Quote(Engine.Manager), false),
                ["MultiSelectModel"] = new("Single", false),
            };
            desired["command"] = new() { [""] = new(Quote(Engine.Manager) + " " + launch + " --directory " + folder, false) };
        }
        ReconcileRegistry(verb.Root, state, desired, warnings, retainOwner: true);
        return true;
    }

    private static bool TryOptional(Func<bool> action, List<string> warnings)
    {
        try { return action(); }
        catch (Exception exception) when (exception is IOException or UnauthorizedAccessException or COMException
            or System.Security.SecurityException)
        {
            warnings.Add(exception.Message);
            return false;
        }
    }

    private static bool ReconcileLink(string id, string name, string description, string command,
        bool requested, State state, List<string> warnings)
    {
        if (!requested && !state.Links.ContainsKey(id))
            return true;
        string directory = Engine.UserFolder(Environment.SpecialFolder.Programs);
        string path = SafePaths.Child(directory, name);
        if (!requested)
        {
            var removal = SafePaths.RemoveOwnedFile(path, state.Links[id]);
            if (removal is Removal.InUse or Removal.Unavailable)
                return false;
            if (removal != Removal.Removed)
                warnings.Add(T("The existing shortcut was kept: ", "Die vorhandene Verknüpfung wurde erhalten: ") + path);
            state.Links.Remove(id);
            Engine.Save(state);
            return true;
        }
        SafePaths.Check(path);
        if (File.Exists(path) || Directory.Exists(path))
        {
            if (!state.Links.TryGetValue(id, out string? hash) || !File.Exists(path) || !SafePaths.HashMatches(path, hash))
                warnings.Add(T("The existing shortcut was kept: ", "Die vorhandene Verknüpfung wurde erhalten: ") + path);
            return true;
        }

        string temporary = Path.Combine(directory, "." + Guid.NewGuid().ToString("N") + ".lnk");
        try
        {
            Type automation = Type.GetTypeFromProgID("WScript.Shell") ?? throw new IOException(
                T("Windows shortcuts are unavailable.", "Windows-Verknüpfungen sind nicht verfügbar."));
            dynamic shell = Activator.CreateInstance(automation)!;
            try
            {
                dynamic link = shell.CreateShortcut(temporary);
                try
                {
                    link.TargetPath = Engine.Manager;
                    link.Arguments = command;
                    link.Description = description;
                    link.WorkingDirectory = Engine.Root;
                    link.Save();
                }
                finally { Marshal.FinalReleaseComObject(link); }
            }
            finally { Marshal.FinalReleaseComObject(shell); }

            state.Links[id] = SafePaths.Hash(temporary);
            Engine.Save(state);
            File.Move(temporary, path);
        }
        finally
        {
            if (File.Exists(temporary))
                File.Delete(temporary);
        }
        return true;
    }

    private static void ReconcileRegistry(string root, State state,
        Dictionary<string, Dictionary<string, SavedRegistryValue>> desired, List<string> warnings, bool retainOwner = false)
    {
        using var prior = Registry.CurrentUser.OpenSubKey(root);
        if (prior != null && !HasOwner(prior, state))
        {
            if (desired.Count != 0)
                warnings.Add(T("An existing Windows registration was kept: ", "Eine vorhandene Windows-Registrierung wurde erhalten: ") + root);
            return;
        }

        if (desired.Count != 0)
        {
            using var registration = Registry.CurrentUser.CreateSubKey(root);
            if (prior == null)
            {
                if (registration.ValueCount != 0 || registration.SubKeyCount != 0)
                    throw new IOException(T("An existing Windows registration was kept: ", "Eine vorhandene Windows-Registrierung wurde erhalten: ") + root);
                registration.SetValue(OwnerValue, state.Owner, RegistryValueKind.String);
            }
            if (!state.RegistryKeys.Contains(root, StringComparer.OrdinalIgnoreCase))
                state.RegistryKeys.Add(root);
            Engine.Save(state);
            foreach (var group in desired)
            {
                string keyPath = group.Key.Length == 0 ? root : root + "\\" + group.Key;
                EnsureSubKeys(state, root, keyPath);
                using var key = Registry.CurrentUser.OpenSubKey(keyPath, writable: true)
                    ?? throw new IOException(T("Windows registration is unavailable: ", "Die Windows-Registrierung ist nicht verfügbar: ") + keyPath);
                foreach (var value in group.Value)
                {
                    string id = RegistryId(keyPath, value.Key);
                    object? present = key.GetValue(value.Key, null, RegistryValueOptions.DoNotExpandEnvironmentNames);
                    if (present == null ? key.GetValueNames().Contains(value.Key, StringComparer.OrdinalIgnoreCase) :
                        !state.RegistryValues.TryGetValue(id, out var existing) || !Matches(key, value.Key, present, existing))
                    {
                        warnings.Add(T("A changed Windows value was kept: ", "Ein geänderter Windows-Wert wurde erhalten: ") + keyPath + " " + value.Key);
                        continue;
                    }
                    if (present != null && Matches(key, value.Key, present, value.Value))
                        continue;
                    // Bei einem Abbruch nach SetValue belegt das Journal,
                    // welchen neuen Inhalt Setup an dieser Stelle erwartet.
                    state.RegistryWrite = new PendingRegistryWrite(id, value.Value, present == null ? state.Owner : null);
                    Engine.Save(state);
                    if (value.Value.IsNumber)
                        key.SetValue(value.Key, int.Parse(value.Value.Data), RegistryValueKind.DWord);
                    else
                        key.SetValue(value.Key, value.Value.Data, RegistryValueKind.String);
#if SETUP_TEST
                    Engine.InterruptTest("SetValue:" + value.Key);
#endif
                    state.RegistryValues[id] = value.Value;
                    state.RegistryWrite = null;
                    Engine.Save(state);
                }
            }
            return;
        }

        if (prior == null)
            return;
        foreach (var item in state.RegistryValues.ToArray())
        {
            int separator = item.Key.IndexOf('\0');
            if (separator <= 0)
                continue;
            string path = item.Key[..separator];
            if (!IsInTree(path, root))
                continue;
            string value = item.Key[(separator + 1)..];
            if (value == OwnerValue)
                continue;
            using var key = Registry.CurrentUser.OpenSubKey(path, writable: true);
            object? present = key?.GetValue(value, null, RegistryValueOptions.DoNotExpandEnvironmentNames);
            if (present != null && Matches(key!, value, present, item.Value))
                key!.DeleteValue(value, throwOnMissingValue: false);
            state.RegistryValues.Remove(item.Key);
        }

        foreach (string path in state.RegistryKeys.Where(path => IsInTree(path, root)).OrderByDescending(path => path.Length).ToArray())
        {
            using var key = Registry.CurrentUser.OpenSubKey(path, writable: true);
            if (path.Equals(root, StringComparison.OrdinalIgnoreCase) && key != null && HasOwner(key, state))
            {
                // Solange Setup installiert ist, braucht es den Marker nur,
                // wenn fremde Inhalte den Schlüssel beim Ausschalten erhalten.
                if (retainOwner && (key.ValueCount > 1 || key.SubKeyCount != 0))
                    continue;
                key.DeleteValue(OwnerValue, throwOnMissingValue: false);
            }
            if (key?.SubKeyCount == 0 && key.ValueCount == 0)
                Registry.CurrentUser.DeleteSubKey(path, throwOnMissingSubKey: false);
            state.RegistryKeys.Remove(path);
        }
        Engine.Save(state);
    }

    internal static void RecoverRegistryWrite(State state, List<string> warnings)
    {
        if (state.RegistryWrite is not { } pending)
            return;
        int separator = pending.Id.IndexOf('\0');
        if (separator <= 0)
            throw new InvalidDataException(T("Invalid Windows registration journal.", "Ungültiges Journal der Windows-Registrierung."));
        string path = pending.Id[..separator];
        string name = pending.Id[(separator + 1)..];
        string? root = IsInTree(path, UninstallKey) ? UninstallKey :
            ExplorerVerbs.FirstOrDefault(verb => IsInTree(path, verb.Root))?.Root;
        if (root == null || name.Equals(OwnerValue, StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException(T("Invalid Windows registration journal.", "Ungültiges Journal der Windows-Registrierung."));

        using var registration = Registry.CurrentUser.OpenSubKey(root);
        if (registration != null && HasOwner(registration, state))
        {
            using var key = Registry.CurrentUser.OpenSubKey(path);
            object? present = key?.GetValue(name, null, RegistryValueOptions.DoNotExpandEnvironmentNames);
            if (present != null && Matches(key!, name, present, pending.Value))
            {
                // Bei Neuanlage müssen der belegte leere Vorzustand, der
                // Besitzer des Schlüssels und der typisierte Wert zusammenpassen.
                // Alte Journale ohne diesen Beleg bleiben konservativ.
                if (state.RegistryValues.ContainsKey(pending.Id) ||
                    pending.CreatedBy == state.Owner && state.RegistryKeys.Contains(path, StringComparer.OrdinalIgnoreCase))
                    state.RegistryValues[pending.Id] = pending.Value;
                else
                    warnings.Add(T("An unconfirmed Windows value was kept: ",
                        "Ein unbestätigter Windows-Wert wurde erhalten: ") + path + " " + name);
            }
        }

        // Der bisherige Sollwert bleibt für einen erneuten Schreibversuch
        // gespeichert. Abweichende Inhalte bleiben fremd.
        state.RegistryWrite = null;
        Engine.Save(state);
    }

    private static void EnsureSubKeys(State state, string root, string path)
    {
        if (path == root)
            return;
        string cursor = root;
        foreach (string part in path[(root.Length + 1)..].Split('\\'))
        {
            cursor += "\\" + part;
            using var existing = Registry.CurrentUser.OpenSubKey(cursor);
            if (existing != null)
                continue;
            using var child = Registry.CurrentUser.CreateSubKey(cursor);
            state.RegistryKeys.Add(cursor);
        }
    }

    private static bool HasOwner(RegistryKey key, State state) =>
        string.Equals(key.GetValue(OwnerValue) as string, state.Owner, StringComparison.Ordinal);

    private static bool Matches(RegistryKey key, string name, object value, SavedRegistryValue expected)
    {
        RegistryValueKind kind = key.GetValueKind(name);
        return expected.IsNumber ? kind == RegistryValueKind.DWord && value is int number &&
            number.ToString(System.Globalization.CultureInfo.InvariantCulture) == expected.Data :
            kind == RegistryValueKind.String && value is string text && text == expected.Data;
    }

    private static bool IsInTree(string path, string root) =>
        path.Equals(root, StringComparison.OrdinalIgnoreCase) || path.StartsWith(root + "\\", StringComparison.OrdinalIgnoreCase);

    private static string RegistryId(string key, string name) => key + "\0" + name;
    private static string Quote(string path) => "\"" + path + "\"";

    [DllImport("shell32.dll")]
    private static extern void SHChangeNotify(uint eventId, uint flags, IntPtr item1, IntPtr item2);
}
