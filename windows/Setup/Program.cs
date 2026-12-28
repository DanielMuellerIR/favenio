// Adaptiert aus Poor Man’s Text. Herkunft und WTFPL siehe LICENSE.PoorMansText.txt.

using System.Globalization;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Documents;

namespace Favenio.Setup;

internal static class Program
{
    private static bool German { get; set; } = UseGerman();

    private static bool UseGerman()
    {
        string? language = Environment.GetEnvironmentVariable("FAVENIO_LANG")?.Trim().Split('-', '_', '.', '@')[0];
        if (string.Equals(language, "de", StringComparison.OrdinalIgnoreCase))
            return true;
        if (string.Equals(language, "en", StringComparison.OrdinalIgnoreCase))
            return false;
        return CultureInfo.CurrentUICulture.TwoLetterISOLanguageName == "de";
    }
    internal static string T(string english, string german) => German ? german : english;

    [STAThread]
    private static int Main(string[] args)
    {
        if (args is ["launch-gui", ..])
            return Launch(() => Engine.Launch(Engine.GuiName, args.AsSpan(1)));
        if (args is ["launch-quick", ..])
            return Launch(() => Engine.Launch(Engine.QuickName, args.AsSpan(1)));

        bool finishUninstall = args is ["finish-uninstall", _];
        bool silent = finishUninstall || args.Contains("--silent", StringComparer.Ordinal);
        try
        {
            if (finishUninstall)
                return ReportSilent(Engine.Uninstall(args[1]));
            var command = Parse(args);
            if (command.Language != null)
                German = command.Language == "de";
            if (command.Silent)
                return ReportSilent(command.Remove ? Engine.Uninstall() : new UninstallResult(true, Engine.Install(command.Apply, command.UpdateFrom, command.UpdateTo)));

            var app = new Application();
            int exit = app.Run(CreateWindow(command));
            return command.UpdateFrom != null && !command.Completed ? 4 : exit;
        }
        catch (TermsRequiredException exception) when (silent)
        {
            Report(exception.Message, true);
            return 3;
        }
        catch (Exception exception)
        {
            Report(exception.Message, silent);
            return 1;
        }
    }

    private static int ReportSilent(UninstallResult result)
    {
        foreach (string warning in result.Warnings)
            Console.Error.WriteLine(warning);
        return result.Complete ? 0 : 2;
    }

    private static int Launch(Action action)
    {
        try
        {
            action();
            return 0;
        }
        catch (Exception exception)
        {
            Report(exception.Message, false);
            return 1;
        }
    }

    private static void Report(string message, bool silent)
    {
        if (silent)
        {
            try { Console.Error.WriteLine(message); }
            catch (IOException) { }
        }
        else
        {
            MessageBox.Show(message, "Favenio", MessageBoxButton.OK, MessageBoxImage.Error);
        }
    }

    private static Arguments Parse(string[] args)
    {
        var result = new Arguments();
        int start = 0;
        if (args.Length != 0 && args[0] is "install" or "uninstall")
        {
            result.Remove = args[0] == "uninstall";
            start = 1;
        }
        for (int i = start; i < args.Length; ++i)
        {
            string flag = args[i];
            if (flag == "--silent")
                result.Silent = true;
            else if (flag == "--lang" && i + 1 < args.Length && args[i + 1] is "de" or "en")
                result.Language = args[++i];
            else if (!result.Remove && flag == "--update-from" && result.UpdateFrom == null &&
                i + 1 < args.Length && !args[i + 1].StartsWith("--", StringComparison.Ordinal))
                result.UpdateFrom = args[++i];
            else if (!result.Remove && flag == "--update-to" && result.UpdateTo == null &&
                i + 1 < args.Length && !args[i + 1].StartsWith("--", StringComparison.Ordinal))
                result.UpdateTo = args[++i];
            else if (!result.Remove && flag.StartsWith("--", StringComparison.Ordinal))
            {
                string key = flag[2..];
                bool enable = !key.StartsWith("no-", StringComparison.Ordinal);
                if (!enable)
                    key = key[3..];
                if (!Arguments.Switches.Contains(key) || !result.Changes.TryAdd(key, enable))
                    throw new ArgumentException(T("Invalid or repeated option: ", "Ungültige oder wiederholte Option: ") + flag);
            }
            else
                throw new ArgumentException(T("Invalid argument: ", "Ungültiges Argument: ") + flag);
        }
        if (result.UpdateTo != null && result.UpdateFrom == null)
            throw new ArgumentException(T("Use --update-to with --update-from.", "Verwenden Sie --update-to mit --update-from."));
        return result;
    }

    private static Window CreateWindow(Arguments command)
    {
        var state = Engine.ReadState();
        string title = command.Remove
            ? T("Uninstall Favenio", "Favenio deinstallieren")
            : state?.Active is null
                ? T("Install Favenio", "Favenio installieren")
                : T("Update Favenio", "Favenio aktualisieren");
        var window = new Window
        {
            Title = title, Width = 560, MinWidth = 460, SizeToContent = SizeToContent.Height,
            WindowStartupLocation = WindowStartupLocation.CenterScreen, ResizeMode = ResizeMode.CanMinimize
        };
        var body = new StackPanel { Margin = new Thickness(28) };
        window.Content = body;
        body.Children.Add(new TextBlock
        {
            Text = title, FontSize = 23, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 0, 0, 12)
        });
        body.Children.Add(new TextBlock
        {
            Text = command.Remove
                ? T("Removes installed program files and integrations. Your documents, settings, and files you changed or added are kept.",
                    "Entfernt installierte Programmdateien und Integrationen. Ihre Dokumente, Einstellungen sowie geänderte oder hinzugefügte Dateien bleiben erhalten.")
                : T("Installs version " + Engine.ProductVersion + " for your Windows account. Choose the shortcuts and Explorer integrations you want.",
                    "Installiert Version " + Engine.ProductVersion + " für Ihr Windows-Konto. Wählen Sie die gewünschten Verknüpfungen und Explorer-Integrationen."),
            TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 12)
        });

        if (!command.Remove)
            body.Children.Add(new TextBlock
            {
                Text = Engine.Applications, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 12)
            });
        Options choices = command.Apply(state?.Pending?.Options ?? state?.Options ?? new());
        CheckBox startMenu = AddOption(T("Start menu shortcuts for Favenio and Quick Search",
            "Startmenü-Verknüpfungen für Favenio und die Schnellsuche"), choices.StartMenu);
        CheckBox explorer = AddOption(T("Search folders from the Explorer context menu",
            "Ordner über das Explorer-Kontextmenü durchsuchen"), choices.Explorer);
        CheckBox? acceptTerms = null;
        if (!command.Remove && (state?.Active == null || !Engine.Terms.Accepted(state.NoticeHash)))
        {
            var terms = new TextBlock { TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 14, 0, 6) };
            var link = new Hyperlink(new Run(T("Read the Windows runtime terms", "Bedingungen für die Windows-Laufzeit lesen")));
            link.Click += (_, _) => ShowRuntimeTerms(window);
            terms.Inlines.Add(link);
            body.Children.Add(terms);
            acceptTerms = AddOption(T("I accept the terms for use and redistribution of the Windows runtime.",
                "Ich akzeptiere die Bedingungen zur Nutzung und Weitergabe der Windows-Laufzeit."), false);
        }
        var status = new TextBlock { TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 16, 0, 0) };
        body.Children.Add(status);

        var actions = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        body.Children.Add(actions);
        var cancel = new Button { Content = T("Cancel", "Abbrechen"), IsCancel = true, MinWidth = 90, Margin = new Thickness(0, 14, 8, 0) };
        actions.Children.Add(cancel);
        var apply = new Button
        {
            Content = command.Remove ? T("Uninstall", "Deinstallieren") :
                state?.Active is null ? T("Install", "Installieren") : T("Update", "Aktualisieren"),
            IsDefault = true, MinWidth = 106, Margin = new Thickness(0, 14, 0, 0)
        };
        actions.Children.Add(apply);
        cancel.Click += (_, _) => window.Close();

        bool working = false;
        if (acceptTerms != null)
        {
            apply.IsEnabled = false;
            acceptTerms.Checked += (_, _) => apply.IsEnabled = !working;
            acceptTerms.Unchecked += (_, _) => apply.IsEnabled = false;
        }
        window.Closing += (_, e) => { if (working) e.Cancel = true; };
        apply.Click += async (_, _) =>
        {
            var options = new Options(startMenu.IsChecked == true, explorer.IsChecked == true);
            bool termsAccepted = acceptTerms?.IsChecked == true;
            working = true;
            startMenu.IsEnabled = false;
            explorer.IsEnabled = false;
            if (acceptTerms != null)
                acceptTerms.IsEnabled = false;
            apply.IsEnabled = false;
            cancel.IsEnabled = false;
            status.Text = T("Working…", "Bitte warten …");
            try
            {
                var result = await RunOperation(() => command.Remove ? Engine.Uninstall() :
                    new UninstallResult(true, Engine.Install(_ => options, command.UpdateFrom, command.UpdateTo, termsAccepted)));
                command.Completed = result.Complete;
                string summary = result.Complete ? T("Completed.", "Abgeschlossen.") :
                    T("Uninstallation is incomplete.", "Die Deinstallation ist noch nicht abgeschlossen.");
                status.Text = string.Join(Environment.NewLine, result.Warnings.Prepend(summary));
                cancel.Content = T("Close", "Schließen");
                apply.IsEnabled = !result.Complete;
            }
            catch (Exception exception)
            {
                status.Text = exception.Message;
                apply.IsEnabled = true;
            }
            finally
            {
                working = false;
                cancel.IsEnabled = true;
                startMenu.IsEnabled = apply.IsEnabled;
                explorer.IsEnabled = apply.IsEnabled;
                if (acceptTerms != null)
                    acceptTerms.IsEnabled = apply.IsEnabled;
            }
        };
        return window;

        CheckBox AddOption(string name, bool enabled)
        {
            var control = new CheckBox
            {
                Content = new TextBlock { Text = name, TextWrapping = TextWrapping.Wrap },
                IsChecked = enabled, Margin = new Thickness(0, 5, 0, 5)
            };
            if (!command.Remove)
                body.Children.Add(control);
            return control;
        }
    }

    private static void ShowRuntimeTerms(Window owner)
    {
        string title = T("Windows runtime terms", "Bedingungen für die Windows-Laufzeit");
        var content = new DockPanel { Margin = new Thickness(20) };
        var close = new Button
        {
            Content = T("Close", "Schließen"), IsCancel = true, MinWidth = 90,
            HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 12, 0, 0)
        };
        DockPanel.SetDock(close, Dock.Bottom);
        content.Children.Add(close);
        content.Children.Add(new TextBox
        {
            Text = Engine.Terms.Text, IsReadOnly = true, TextWrapping = TextWrapping.Wrap,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Padding = new Thickness(8)
        });
        var dialog = new Window
        {
            Owner = owner, Title = title, Content = content, Width = 680, Height = 520,
            MinWidth = 460, MinHeight = 320, WindowStartupLocation = WindowStartupLocation.CenterOwner
        };
        close.Click += (_, _) => dialog.Close();
        dialog.ShowDialog();
    }

    private static Task<TValue> RunOperation<TValue>(Func<TValue> action)
    {
        var completion = new TaskCompletionSource<TValue>(TaskCreationOptions.RunContinuationsAsynchronously);
        // Der Windows-Shell-COM-Server für .lnk-Dateien läuft im STA.
        var worker = new Thread(() =>
        {
            try { completion.SetResult(action()); }
            catch (Exception exception) { completion.SetException(exception); }
        });
        worker.SetApartmentState(ApartmentState.STA);
        worker.Start();
        return completion.Task;
    }

    private sealed class Arguments
    {
        internal static readonly string[] Switches = ["start-menu", "explorer"];
        internal bool Completed { get; set; }
        internal bool Remove { get; set; }
        internal bool Silent { get; set; }
        internal string? Language { get; set; }
        internal string? UpdateFrom { get; set; }
        internal string? UpdateTo { get; set; }
        internal Dictionary<string, bool> Changes { get; } = new(StringComparer.Ordinal);

        internal Options Apply(Options existing) => new(
            Changes.GetValueOrDefault("start-menu", existing.StartMenu),
            Changes.GetValueOrDefault("explorer", existing.Explorer));
    }
}
