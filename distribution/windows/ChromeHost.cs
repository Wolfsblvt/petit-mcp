using System;
using System.Diagnostics;
using System.IO;
using System.Text.RegularExpressions;
using System.Threading;

// Chrome launches this GUI-subsystem executable with binary native-message pipes.
// Python remains the sole implementation of the journal and message protocol.
internal static class ChromeHost
{
    private static void CopyInput(Process child)
    {
        try
        {
            Copy(Console.OpenStandardInput(), child.StandardInput.BaseStream);
        }
        catch (IOException) { /* Chrome or the one-message host closed its pipe. */ }
        finally { child.StandardInput.Close(); }
    }

    private static void Copy(Stream source, Stream destination)
    {
        byte[] buffer = new byte[8192];
        int count;
        while ((count = source.Read(buffer, 0, buffer.Length)) != 0)
        {
            destination.Write(buffer, 0, count);
            destination.Flush();
        }
    }

    private static void CopyDiagnostics(Process child)
    {
        try { Copy(child.StandardError.BaseStream, Console.OpenStandardError()); }
        catch (IOException) { Copy(child.StandardError.BaseStream, Stream.Null); }
    }

    private static int Main(string[] args)
    {
        if (args.Length == 0 || !Regex.IsMatch(args[0], @"\Achrome-extension://[a-p]{32}/\z"))
            return 1;

        string root = AppDomain.CurrentDomain.BaseDirectory;
        var start = new ProcessStartInfo
        {
            // Both the launcher and the embedded interpreter use the GUI
            // subsystem. Pythonw still receives binary stdio via these pipes.
            FileName = Path.Combine(root, "Runtime", "pythonw.exe"),
            Arguments = "\"" + Path.Combine(root, "companion.py") + "\" chrome-native " + args[0],
            WorkingDirectory = root,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true
        };

        using (var child = Process.Start(start))
        {
            var input = new Thread(() => CopyInput(child)) { IsBackground = true };
            input.Start();
            var diagnostics = new Thread(() => CopyDiagnostics(child)) { IsBackground = true };
            diagnostics.Start();
            try
            {
                Copy(child.StandardOutput.BaseStream, Console.OpenStandardOutput());
                child.WaitForExit();
                diagnostics.Join();
                return child.ExitCode;
            }
            catch (IOException)
            {
                if (!child.HasExited) child.Kill();
                child.WaitForExit();
                diagnostics.Join();
                return 1;
            }
        }
    }
}
