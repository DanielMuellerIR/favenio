using System.IO;
using System.Windows;
using System.Windows.Controls;
using static Favenio.Runtime;

namespace Favenio;

internal static class Program
{
    [STAThread]
    public static int Main(string[] args)
    {
        var quick = string.Equals(Path.GetFileName(Environment.ProcessPath), "FavenioQuick.exe", StringComparison.OrdinalIgnoreCase);
        var roots = new List<string>();
#pragma warning disable WPF0001 // Die Fluent-Systemdarstellung ist in .NET 10 noch experimentell.
        var app = new Application { ThemeMode = ThemeMode.System };
#pragma warning restore WPF0001
        try
        {
            foreach (var arg in args)
            {
                if (arg == "--quick") quick = true;
                else if (arg != "--directory")
                {
                    if (!Directory.Exists(arg)) throw new DirectoryNotFoundException(arg);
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
