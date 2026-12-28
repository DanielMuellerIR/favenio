// Adapted from Poor Man's Text, Copyright (C) 2026 Daniel Müller, WTFPL v2.
// https://github.com/DanielMuellerIR/poormans_text/blob/main/LICENSE

using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Net.Http;
using System.Runtime.InteropServices;
using System.Security;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Input;
using System.Windows.Interop;
using Microsoft.Win32;

namespace Favenio;

internal static class UpdateWindow
{
    private const string UninstallKey = @"Software\Microsoft\Windows\CurrentVersion\Uninstall\Favenio";
    private const string PreferencesKey = @"Software\Favenio\Updates";
    private const string AutomaticPreference = "Automatic";
    private const string LastCheckPreference = "LastCheckUtcTicks";
    private const string DeferralPreference = "DeferredVersion";
    private static readonly string InstallRoot = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Favenio");

    internal static void Attach(MainWindow window, MenuItem menu, bool quick, bool german) =>
        new Controller(window, quick, german).Attach(menu);

    // Native Dialoge können ihr Besitzerfenster sperren, ohne WPF IsEnabled zu ändern.
    [DllImport("user32.dll")]
    private static extern bool IsWindowEnabled(IntPtr handle);

    private sealed record Installation(string Executable, string Version);

    private static bool IsUpdateError(Exception error) => error is IOException or InvalidDataException or UnauthorizedAccessException
        or SecurityException or HttpRequestException or OperationCanceledException or Win32Exception;

    private static void CheckLocalDirectory(string directory)
    {
        var path = new DirectoryInfo(directory);
        if (new DriveInfo(path.Root.FullName).DriveType != DriveType.Fixed)
            throw new InvalidDataException("Updates require a local fixed drive.");
        for (var item = path; item != null; item = item.Parent)
        {
            if ((item.Attributes & (FileAttributes.Directory | FileAttributes.ReparsePoint)) != FileAttributes.Directory)
                throw new InvalidDataException("Unexpected update directory.");
        }
    }

    private static bool AutomaticEnabled()
    {
        try
        {
            using var preferences = Registry.CurrentUser.OpenSubKey(PreferencesKey);
            return preferences?.GetValue(AutomaticPreference) is 1;
        }
        catch (Exception error) when (IsUpdateError(error))
        {
            return false;
        }
    }

    private static bool ReserveCheck(bool automatic)
    {
        using var preferences = Registry.CurrentUser.CreateSubKey(PreferencesKey);
        long now = DateTime.UtcNow.Ticks;
        if (automatic && (preferences.GetValue(AutomaticPreference) is not 1 ||
            (preferences.GetValue(LastCheckPreference) is long last && last > now - TimeSpan.TicksPerDay)))
            return false;

        // Beide Programme verwenden dieselbe Datei-Sperre. Der Zeitpunkt wird vor
        // dem Abruf gespeichert, damit auch Fehler keine täglichen Abrufe vervielfachen.
        preferences.SetValue(LastCheckPreference, now, RegistryValueKind.QWord);
        return true;
    }

    private static FileStream? TryAcquireCheckLock(string directory)
    {
        var path = Path.Combine(directory, "check.lock");
        if (File.Exists(path) && File.GetAttributes(path).HasFlag(FileAttributes.ReparsePoint))
            throw new InvalidDataException("Unexpected update lock file.");
        try
        {
            return new FileStream(path, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None);
        }
        catch (IOException error) when ((error.HResult & 0xFFFF) is 32 or 33)
        {
            return null;
        }
    }

    private sealed class Controller(MainWindow window, bool quick, bool german)
    {
        private readonly string executableName = quick ? "FavenioQuick.exe" : "Favenio.exe";
        private CancellationTokenSource? checking;
        private bool manualCheck;

        private string T(string en, string de) => german ? de : en;

        private Installation? ReadInstallation()
        {
            try
            {
                using var registration = Registry.CurrentUser.OpenSubKey(UninstallKey);
                if (registration?.GetValue("InstallLocation") is not string path ||
                    !Path.IsPathFullyQualified(path) || registration.GetValue("DisplayVersion") is not string version)
                    return null;
                _ = WindowsUpdate.ParseVersion(version);
                path = Path.TrimEndingDirectorySeparator(Path.GetFullPath(path));
                var relative = Path.GetRelativePath(InstallRoot, path);
                if (relative is "." or ".." || relative.StartsWith(@"..\", StringComparison.Ordinal) ||
                    Path.IsPathRooted(relative))
                    return null;
                CheckLocalDirectory(path);
                var executable = Path.Combine(path, executableName);
                if ((File.GetAttributes(executable) & (FileAttributes.Directory | FileAttributes.ReparsePoint)) != 0)
                    return null;
                return new(executable, version);
            }
            catch (Exception error) when (IsUpdateError(error) || error is ArgumentException or NotSupportedException)
            {
                return null;
            }
        }

        private Installation? CurrentInstallation()
        {
            var installed = ReadInstallation();
            return string.Equals(installed?.Executable, Environment.ProcessPath, StringComparison.OrdinalIgnoreCase)
                ? installed : null;
        }

        internal void Attach(MenuItem menu)
        {
            if (CurrentInstallation() == null)
                return;

            var check = new MenuItem { Header = T("Check for _Updates…", "Nach _Updates suchen…") };
            AutomationProperties.SetAutomationId(check, "checkUpdates");
            check.Click += async (_, _) => await CheckAsync(false);
            menu.Items.Add(check);

            var automatic = new MenuItem
            {
                Header = T("Check for updates automatically", "Automatisch nach Updates suchen"),
                IsCheckable = true,
                IsChecked = AutomaticEnabled(),
                ToolTip = T("Check GitHub at startup once a day. Installation requires your approval.",
                    "Beim Start einmal täglich auf GitHub suchen. Für die Installation ist eine Bestätigung erforderlich.")
            };
            AutomationProperties.SetAutomationId(automatic, "automaticUpdates");
            menu.SubmenuOpened += (_, _) => automatic.IsChecked = AutomaticEnabled();
            automatic.Click += (_, _) =>
            {
                try
                {
                    using var preferences = Registry.CurrentUser.CreateSubKey(PreferencesKey);
                    preferences.SetValue(AutomaticPreference, automatic.IsChecked ? 1 : 0, RegistryValueKind.DWord);
                    if (!automatic.IsChecked && !manualCheck)
                        checking?.Cancel();
                }
                catch (Exception error) when (IsUpdateError(error))
                {
                    automatic.IsChecked = AutomaticEnabled();
                    ShowError(T("Unable to save the update setting.", "Die Update-Einstellung konnte nicht gespeichert werden."));
                }
            };
            menu.Items.Add(automatic);

            async void CheckOnStartup(object? sender, EventArgs e)
            {
                window.ContentRendered -= CheckOnStartup;
                window.RememberUpdateStartupState();
                await CheckAsync(true);
            }
            window.ContentRendered += CheckOnStartup;
            window.Closed += (_, _) => checking?.Cancel();
        }

        private bool CanPrompt() => window.IsVisible && window.WindowState != WindowState.Minimized &&
            window.OwnedWindows.Count == 0 &&
            IsWindowEnabled(new WindowInteropHelper(window).Handle);

        private void ShowInformation(string message) =>
            MessageBox.Show(window, message, T("Software update", "Softwareupdate"), MessageBoxButton.OK, MessageBoxImage.Information);

        private void ShowError(string message) =>
            MessageBox.Show(window, message, T("Software update", "Softwareupdate"), MessageBoxButton.OK, MessageBoxImage.Error);

        private async Task CheckAsync(bool automatic)
        {
            if (checking != null)
            {
                if (!automatic) manualCheck = true;
                return;
            }
            if (!CanPrompt() || (automatic && !AutomaticEnabled()))
                return;
            if (CurrentInstallation() is not { } current)
            {
                if (!automatic && ReadInstallation() != null)
                    ShowInformation(T("The installation has changed. Open Favenio from the Start menu to use the installed version.",
                        "Die Installation wurde geändert. Öffne Favenio über das Startmenü, um die installierte Version zu verwenden."));
                return;
            }
            if (window.UpdateWorkInProgress)
            {
                if (!automatic)
                    ShowInformation(T("Finish the current operation before checking for updates.",
                        "Schließe den laufenden Vorgang ab, bevor du nach Updates suchst."));
                return;
            }

            using var request = new CancellationTokenSource(TimeSpan.FromSeconds(30));
            checking = request;
            manualCheck = !automatic;
            try
            {
                CheckLocalDirectory(InstallRoot);
                var folder = Directory.CreateDirectory(Path.Combine(InstallRoot, "Updates")).FullName;
                CheckLocalDirectory(folder);
                using var updateLock = TryAcquireCheckLock(folder);
                if (updateLock == null)
                {
                    if (manualCheck)
                        ShowInformation(T("Another Favenio window is already checking for or installing an update.",
                            "Ein anderes Favenio-Fenster sucht bereits nach einem Update oder installiert es."));
                    return;
                }
                if (!ReserveCheck(automatic))
                    return;

                string architecture = RuntimeInformation.ProcessArchitecture.ToString().ToLowerInvariant();
                var update = await WindowsUpdate.CheckAsync(current.Version, architecture, request.Token);
                if (!CanPrompt() || request.IsCancellationRequested || CurrentInstallation() != current ||
                    (!manualCheck && !AutomaticEnabled()))
                    return;
                if (update == null)
                {
                    if (manualCheck)
                        ShowInformation(T($"Version {current.Version} is up to date.", $"Version {current.Version} ist aktuell."));
                    return;
                }

                if (window.UpdateWorkInProgress)
                {
                    if (manualCheck)
                        ShowInformation(T($"Favenio {update.Version} is available. Finish the current operation before installing it.",
                            $"Favenio {update.Version} ist verfügbar. Schließe vor der Installation den laufenden Vorgang ab."));
                    return;
                }

                using var preferences = Registry.CurrentUser.CreateSubKey(PreferencesKey);
                if (update.IsDeferred(preferences.GetValue(DeferralPreference) as string, manualCheck, DateTime.UtcNow))
                    return;
                switch (ConfirmUpdate(update))
                {
                    case UpdateChoice.Install when CanPrompt() && !window.UpdateWorkInProgress:
                        InstallUpdate(update, current, folder);
                        break;
                    case UpdateChoice.Later:
                        SaveDeferral(preferences, update.RemindPreference(DateTime.UtcNow));
                        break;
                    case UpdateChoice.Skip:
                        SaveDeferral(preferences, update.SkipPreference);
                        break;
                }
            }
            catch (Exception error) when (IsUpdateError(error))
            {
                if (manualCheck && CanPrompt())
                    ShowError(T("Unable to retrieve or verify the signed update information.",
                        "Die signierten Updateinformationen konnten nicht abgerufen oder geprüft werden."));
            }
            finally
            {
                checking = null;
            }
        }

        private void SaveDeferral(RegistryKey preferences, string value)
        {
            try
            {
                preferences.SetValue(DeferralPreference, value, RegistryValueKind.String);
            }
            catch (Exception error) when (IsUpdateError(error))
            {
                ShowError(T("Unable to save the update setting.", "Die Update-Einstellung konnte nicht gespeichert werden."));
            }
        }

        private Window CreateDialog(string title, StackPanel panel) => new()
        {
            Owner = window,
            Title = title,
            Content = panel,
            Width = 500,
            FontFamily = window.FontFamily,
            FontSize = window.FontSize,
            SizeToContent = SizeToContent.Height,
            ResizeMode = ResizeMode.NoResize,
            ShowInTaskbar = false,
            WindowStartupLocation = WindowStartupLocation.CenterOwner
        };

        private enum UpdateChoice { Dismiss, Install, Later, Skip }

        private UpdateChoice ConfirmUpdate(WindowsUpdate update)
        {
            string size = (update.Package.Size / 1048576d).ToString("N1", CultureInfo.GetCultureInfo(T("en-US", "de-DE")));
            var label = new TextBlock
            {
                Text = T($"Download Favenio {update.Version} from GitHub ({size} MiB), verify it and install it?",
                    $"Favenio {update.Version} von GitHub laden ({size} MiB), prüfen und installieren?"),
                TextWrapping = TextWrapping.Wrap
            };
            var restart = new TextBlock
            {
                Text = window.CanRestartAfterUpdate
                    ? T("Favenio will restart after installation.", "Favenio startet nach der Installation neu.")
                    : T("This window stays open. Use the updated version the next time you open Favenio.",
                        "Dieses Fenster bleibt geöffnet. Beim nächsten Öffnen von Favenio steht die neue Version bereit."),
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 8, 0, 0)
            };
            var releaseNotes = new Hyperlink(new Run(T("Release notes on GitHub", "Versionshinweise auf GitHub")))
            {
                NavigateUri = update.ReleaseNotesUrl
            };
            AutomationProperties.SetAutomationId(releaseNotes, "updateReleaseNotes");
            var notes = new TextBlock { Margin = new Thickness(0, 12, 0, 0) };
            notes.Inlines.Add(releaseNotes);
            var buttons = new WrapPanel
            {
                HorizontalAlignment = HorizontalAlignment.Right,
                Margin = new Thickness(0, 12, 0, 0)
            };
            var panel = new StackPanel { Margin = new Thickness(20) };
            panel.Children.Add(label);
            panel.Children.Add(restart);
            panel.Children.Add(notes);
            panel.Children.Add(buttons);
            var dialog = CreateDialog(T("Update available", "Update verfügbar"), panel);
            AutomationProperties.SetAutomationId(dialog, "confirmUpdateWindow");
            releaseNotes.RequestNavigate += (_, e) =>
            {
                e.Handled = true;
                try
                {
                    using var browser = Process.Start(new ProcessStartInfo(update.ReleaseNotesUrl.AbsoluteUri)
                    {
                        UseShellExecute = true
                    });
                }
                catch (Exception error) when (IsUpdateError(error))
                {
                    MessageBox.Show(dialog, T("Unable to open the release notes in your browser.",
                        "Die Versionshinweise konnten im Browser nicht geöffnet werden."), dialog.Title,
                        MessageBoxButton.OK, MessageBoxImage.Error);
                }
            };

            var choice = UpdateChoice.Dismiss;
            void AddChoiceButton(string title, string id, UpdateChoice action)
            {
                var button = new Button
                {
                    Content = title,
                    MinHeight = 34,
                    Padding = new Thickness(14, 6, 14, 6),
                    Margin = new Thickness(8, 0, 0, 0),
                    IsDefault = action == UpdateChoice.Later
                };
                AutomationProperties.SetAutomationId(button, id);
                button.Click += (_, _) => { choice = action; dialog.DialogResult = true; };
                buttons.Children.Add(button);
            }
            AddChoiceButton(T("Skip this version", "Version überspringen"), "skipUpdate", UpdateChoice.Skip);
            AddChoiceButton(T("Later", "Später"), "remindUpdateLater", UpdateChoice.Later);
            AddChoiceButton(T("Install update", "Update installieren"), "confirmUpdate", UpdateChoice.Install);
            dialog.PreviewKeyDown += (_, e) =>
            {
                if (e.Key == Key.Escape)
                {
                    e.Handled = true;
                    dialog.Close();
                }
            };
            dialog.ShowDialog();
            return choice;
        }

        private void InstallUpdate(WindowsUpdate update, Installation current, string folder)
        {
            using var cancel = new CancellationTokenSource(TimeSpan.FromMinutes(15));
            var label = new TextBlock
            {
                Text = T("Downloading update…", "Update wird geladen…"),
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 0, 0, 12)
            };
            var bar = new ProgressBar { Height = 8, Maximum = 100 };
            var stop = new Button
            {
                Content = T("Cancel", "Abbrechen"),
                HorizontalAlignment = HorizontalAlignment.Right,
                MinWidth = 100,
                Margin = new Thickness(0, 14, 0, 0)
            };
            AutomationProperties.SetAutomationId(stop, "cancelUpdate");
            var panel = new StackPanel { Margin = new Thickness(20) };
            panel.Children.Add(label);
            panel.Children.Add(bar);
            panel.Children.Add(stop);
            var dialog = CreateDialog(T("Software update", "Softwareupdate"), panel);
            AutomationProperties.SetAutomationId(dialog, "updateWindow");

            bool userCancelled = false, installing = false, done = false;
            void Cancel()
            {
                userCancelled = true;
                cancel.Cancel();
            }
            stop.Click += (_, _) => Cancel();
            dialog.Closing += (_, e) =>
            {
                if (done) return;
                e.Cancel = true;
                if (!installing) Cancel();
            };

            dialog.Loaded += async (_, _) =>
            {
                string? download = null;
                bool success = false;
                try
                {
                    CheckLocalDirectory(folder);
                    var candidate = Path.Combine(folder, $"setup-{Guid.NewGuid():N}.exe");
                    using (var output = new FileStream(candidate, FileMode.CreateNew, FileAccess.Write, FileShare.None, 81920, true))
                    {
                        download = candidate;
                        await update.DownloadAsync(output, new Progress<int>(p => bar.Value = p), cancel.Token);
                    }

                    label.Text = T("Verifying download…", "Download wird geprüft…");
                    CheckLocalDirectory(folder);
                    if (File.GetAttributes(download).HasFlag(FileAttributes.ReparsePoint))
                        throw new InvalidDataException("Unexpected update download file.");

                    // Das geprüfte Handle schützt die Datei vor Austausch bis zum Setup-Ende.
                    using var file = new FileStream(download, FileMode.Open, FileAccess.Read, FileShare.Read, 81920, true);
                    await update.VerifyFileAsync(file, cancel.Token);
                    cancel.Token.ThrowIfCancellationRequested();
                    if (CurrentInstallation() != current)
                        throw new IOException("The installation has changed.");
                    if (window.UpdateWorkInProgress)
                    {
                        MessageBox.Show(dialog, T("Finish the current operation before installing the update.",
                            "Schließe vor der Installation den laufenden Vorgang ab."), dialog.Title,
                            MessageBoxButton.OK, MessageBoxImage.Information);
                        return;
                    }
                    installing = true;
                    stop.IsEnabled = false;
                    bar.IsIndeterminate = true;
                    label.Text = T("Installing update…", "Update wird installiert…");
                    var start = new ProcessStartInfo(download)
                    {
                        WorkingDirectory = folder,
                        UseShellExecute = false,
                        CreateNoWindow = true,
                        ArgumentList =
                        {
                            "install", "--silent", "--update-from", current.Version, "--update-to", update.Version,
                            "--lang", T("en", "de")
                        }
                    };
                    async Task<int> RunSetup()
                    {
                        using var setup = Process.Start(start) ?? throw new IOException("Unable to start update setup.");
                        await setup.WaitForExitAsync();
                        return setup.ExitCode;
                    }
                    int exit = await RunSetup();
                    if (exit == 3)
                    {
                        // Dasselbe geprüfte Paket bleibt bis zum Dialogende gesperrt.
                        label.Text = T("Review the terms in setup.", "Bitte prüfe die Bedingungen im Setup.");
                        start.ArgumentList.Remove("--silent");
                        exit = await RunSetup();
                        if (exit == 4) return;
                    }
                    if (exit != 0)
                        throw new IOException("Update setup failed.");
                    success = true;
                }
                catch (Exception error) when (IsUpdateError(error))
                {
                    if (!userCancelled || installing)
                        MessageBox.Show(dialog,
                            installing
                                ? T("The installer could not complete the update.", "Das Installationsprogramm konnte das Update nicht abschließen.")
                                : T("Unable to download or verify the update.", "Das Update konnte nicht geladen oder geprüft werden."),
                            T("Software update", "Softwareupdate"), MessageBoxButton.OK, MessageBoxImage.Error);
                }
                finally
                {
                    if (download != null)
                    {
                        try { File.Delete(download); }
                        catch (Exception error) when (IsUpdateError(error)) { }
                    }
                    done = true;
                    dialog.DialogResult = success;
                }
            };

            if (dialog.ShowDialog() != true)
                return;

            try
            {
                if (ReadInstallation() is not { } next || next.Version != update.Version ||
                    string.Equals(next.Executable, current.Executable, StringComparison.OrdinalIgnoreCase))
                    throw new IOException("The updated installation could not be located.");
                if (!window.CanRestartAfterUpdate)
                {
                    ShowInformation(T("Update installed. This window stays open. Open Favenio again to use the new version.",
                        "Update installiert. Dieses Fenster bleibt geöffnet. Öffne Favenio erneut, um die neue Version zu verwenden."));
                    return;
                }
                var start = new ProcessStartInfo(next.Executable)
                {
                    WorkingDirectory = Path.GetDirectoryName(next.Executable)!,
                    UseShellExecute = false
                };
                window.SetUpdateRestartArguments(start);
                using var process = Process.Start(start) ?? throw new IOException("Unable to restart Favenio.");
                window.Close();
            }
            catch (Exception error) when (IsUpdateError(error))
            {
                ShowError(T("Update installed. Please reopen Favenio to use the new version.",
                    "Update installiert. Bitte öffne Favenio erneut, um die neue Version zu verwenden."));
            }
        }
    }
}
