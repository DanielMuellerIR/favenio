using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Text;

namespace Favenio;

internal static class Runtime
{
    internal static readonly string Root = AppContext.BaseDirectory;
    internal static readonly bool German = Language();
    internal static string T(string de, string en) => German ? de : en;

    private static bool Language()
    {
        var language = Environment.GetEnvironmentVariable("FAVENIO_LANG")?.Trim().Split('-', '_', '.', '@')[0].ToLowerInvariant();
        return language is "de" or "en" ? language == "de" : CultureInfo.CurrentUICulture.TwoLetterISOLanguageName == "de";
    }

    internal static ProcessStartInfo Command(IEnumerable<string> arguments, bool pipe, bool actions = false)
    {
        var interpreter = Path.Combine(Root, "python", "python.exe");
        var engine = Path.Combine(Root, "engine", actions ? "engine_actions.py" : "favenio.py");
        if (!File.Exists(interpreter) || !File.Exists(engine))
            throw new FileNotFoundException(T("Das Suchprogramm fehlt. Bitte Favenio neu installieren.",
                "The search engine is missing. Please reinstall Favenio."));
        var start = new ProcessStartInfo(interpreter) {
            UseShellExecute = false, CreateNoWindow = pipe,
            RedirectStandardInput = pipe, RedirectStandardOutput = pipe, RedirectStandardError = pipe
        };
        start.Environment["FAVENIO_LANG"] = German ? "de" : "en";
        var helper = Path.Combine(Root, "Favenio.Document.exe");
        start.Environment["FAVENIO_OCR_HELPER"] = helper;
        start.Environment["FAVENIO_PDF_HELPER"] = helper;
        // Keine Programmdateien aus dem untersuchten Ordner oder aus PYTHONPATH laden.
        start.Environment["NoDefaultCurrentDirectoryInExePath"] = "1";
        foreach (var arg in new[] { "-I", "-B", "-X", "utf8", "-u" }) start.ArgumentList.Add(arg);
        if (pipe)
        {
            // Der Suchkern kann erst nach Aufnahme in den Windows-Job eigene Helfer starten.
            start.ArgumentList.Add("-c");
            start.ArgumentList.Add("import sys,runpy,json; sys.stdin.buffer.read(1)==b'1' or sys.exit(2); sys.argv.pop(0); sys.argv.extend(json.loads(sys.stdin.buffer.readline())); runpy.run_path(sys.argv[0],run_name='__main__')");
            start.StandardErrorEncoding = Encoding.UTF8;
            start.StandardOutputEncoding = Encoding.UTF8;
            start.StandardInputEncoding = new UTF8Encoding(false);
        }
        start.ArgumentList.Add(engine);
        // Die GUI schickt Suchbereiche und Filter als eine JSON-Zeile über
        // stdin. Der CLI-Wrapper behält den regulären Windows-Argumentvektor.
        if (!pipe) foreach (var arg in arguments) start.ArgumentList.Add(arg);
        return start;
    }
}
