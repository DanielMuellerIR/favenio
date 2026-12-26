using System.Diagnostics;
using Favenio;

try
{
    // Kind und Aufrufer teilen die Konsole. Python bearbeitet Strg+C selbst.
    Console.CancelKeyPress += (_, e) => e.Cancel = true;
    using var child = Process.Start(Runtime.Command(args, false)) ?? throw new IOException();
    child.WaitForExit();
    return child.ExitCode;
}
catch (Exception error)
{
    Console.Error.WriteLine(Runtime.T("favenio: fehler: ", "favenio: error: ") + error.Message);
    return 2;
}
