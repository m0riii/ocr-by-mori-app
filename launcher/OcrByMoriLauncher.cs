// OCR by Mori launcher (v1.0.1 packaging, Option 2).
//
// The single visible "OCR by Mori.exe" at the root of the extracted
// folder starts the real Flutter app that lives in the "app_files"
// subfolder next to it. On every launch it marks that folder with the
// Windows hidden attribute, so after the first run the folder shows
// only one launcher icon (Windows Explorer does not reliably keep the
// hidden flag when extracting a plain .zip).
//
// Built as a tiny WinExe (no console window) with the app icon by the
// GitHub Actions workflow using the .NET Framework csc.exe.
using System;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Windows.Forms;

static class Program
{
    private const string AppFolderName = "app_files";
    private const string AppExeName = "OCR by Mori.exe";
    private const uint FILE_ATTRIBUTE_HIDDEN = 0x2;
    private const uint FILE_ATTRIBUTE_DIRECTORY = 0x10;
    private const uint INVALID_FILE_ATTRIBUTES = 0xFFFFFFFF;

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern uint GetFileAttributesW(string lpFileName);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool SetFileAttributesW(string lpFileName, uint dwFileAttributes);

    private static string Quote(string arg)
    {
        if (arg == null || arg.Length == 0) return "\"\"";
        bool needsQuotes = false;
        for (int i = 0; i < arg.Length; i++)
        {
            char c = arg[i];
            if (c == ' ' || c == '\t' || c == '"') { needsQuotes = true; break; }
        }
        if (!needsQuotes) return arg;
        StringBuilder sb = new StringBuilder();
        sb.Append('"');
        int backslashes = 0;
        for (int i = 0; i < arg.Length; i++)
        {
            char c = arg[i];
            if (c == '\\')
            {
                backslashes++;
            }
            else if (c == '"')
            {
                sb.Append('\\', backslashes * 2 + 1);
                sb.Append('"');
                backslashes = 0;
            }
            else
            {
                sb.Append('\\', backslashes);
                sb.Append(c);
                backslashes = 0;
            }
        }
        sb.Append('\\', backslashes * 2);
        sb.Append('"');
        return sb.ToString();
    }

    private static void HideAppFolder(string folder)
    {
        try
        {
            uint attrs = GetFileAttributesW(folder);
            if (attrs == INVALID_FILE_ATTRIBUTES) return;
            SetFileAttributesW(folder, attrs | FILE_ATTRIBUTE_HIDDEN | FILE_ATTRIBUTE_DIRECTORY);
        }
        catch
        {
            // Hiding the folder is cosmetic: never block the app launch.
        }
    }

    [STAThread]
    static int Main(string[] args)
    {
        string baseDir = AppDomain.CurrentDomain.BaseDirectory;
        string appDir = Path.Combine(baseDir, AppFolderName);
        string realExe = Path.Combine(appDir, AppExeName);
        HideAppFolder(appDir);
        if (!File.Exists(realExe))
        {
            MessageBox.Show(
                "Application files were not found.\n\nPlease extract the whole zip archive first, then run OCR by Mori.exe again.",
                "OCR by Mori",
                MessageBoxButtons.OK,
                MessageBoxIcon.Error);
            return 1;
        }
        try
        {
            ProcessStartInfo psi = new ProcessStartInfo();
            psi.FileName = realExe;
            psi.WorkingDirectory = appDir;
            psi.UseShellExecute = false;
            if (args != null && args.Length > 0)
            {
                StringBuilder sb = new StringBuilder();
                for (int i = 0; i < args.Length; i++)
                {
                    if (i > 0) sb.Append(' ');
                    sb.Append(Quote(args[i]));
                }
                psi.Arguments = sb.ToString();
            }
            Process.Start(psi);
            return 0;
        }
        catch (Exception ex)
        {
            MessageBox.Show(
                "Could not start OCR by Mori:\n\n" + ex.Message,
                "OCR by Mori",
                MessageBoxButtons.OK,
                MessageBoxIcon.Error);
            return 1;
        }
    }
}
