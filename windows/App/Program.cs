using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using static Favenio.Runtime;

namespace Favenio;

internal static class Program
{
    internal static readonly FontFamily InterfaceFont = new(new Uri("pack://application:,,,/"), "./Fonts/#Geist, Segoe UI");
    internal static readonly FontFamily CodeFont = new(new Uri("pack://application:,,,/"), "./Fonts/#Geist Mono, Consolas");

    [STAThread]
    public static int Main(string[] args)
    {
        var quick = string.Equals(Path.GetFileName(Environment.ProcessPath), "FavenioQuick.exe", StringComparison.OrdinalIgnoreCase);
        var roots = new List<string>();
#pragma warning disable WPF0001 // Die Fluent-Systemdarstellung ist in .NET 10 noch experimentell.
        var app = new Application { ThemeMode = ThemeMode.System };
#pragma warning restore WPF0001
        app.Resources["InterfaceFont"] = InterfaceFont;
        app.Resources["CodeFont"] = CodeFont;
        var dialogs = new Style(typeof(Window), app.TryFindResource(typeof(Window)) as Style);
        dialogs.Setters.Add(new Setter(Control.FontFamilyProperty, InterfaceFont));
        dialogs.Setters.Add(new Setter(Control.ForegroundProperty, new DynamicResourceExtension("TextFillColorPrimaryBrush")));
        app.Resources[typeof(Window)] = dialogs;
        try
        {
            foreach (var arg in args)
            {
                if (arg == "--quick") quick = true;
                else if (arg != "--directory")
                {
                    if (!Directory.Exists(arg) && !File.Exists(arg)) throw new FileNotFoundException(arg);
                    roots.Add(Path.GetFullPath(arg));
                }
            }
            return app.Run(new MainWindow(quick, roots));
        }
        catch (Exception error)
        {
            MessageBox.Show(error.Message, "Favenio", MessageBoxButton.OK, MessageBoxImage.Error);
            return 2;
        }
    }
}
