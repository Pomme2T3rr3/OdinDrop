using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Windows;

namespace OdinDrop
{
    /// <summary>
    /// Point d'entree de l'application WPF. L'interface reste le script PowerShell
    /// (odin-rom-manager.ps1) : on l'extrait des ressources embarquees vers
    /// %LOCALAPPDATA%\OdinDrop\app et on le lance avec powershell.exe.
    /// Une instance par utilisateur : une deuxieme execution remet la fenetre au premier plan.
    /// </summary>
    public static class Program
    {
        [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
        [DllImport("user32.dll")] static extern bool ShowWindowAsync(IntPtr h, int cmd);
        [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);

        static readonly string[] Scripts = {
            "odin-rom-manager.ps1",
            "odin-push-rom.ps1",
            "odin-bench.ps1",
            "odin-adb-wifi.ps1"
        };

        [STAThread]
        public static int Main(string[] args)
        {
            try
            {
                string appDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "OdinDrop", "app");
                Directory.CreateDirectory(Path.Combine(appDir, "scripts"));

                bool fresh = ExtractScripts(appDir);
                string script = Path.Combine(appDir, "scripts", "odin-rom-manager.ps1");

                // Re-ajoute les arguments transmis (ex: -ListOnly, -Roots ...)
                string extra = args.Length > 0 ? " " + string.Join(" ", args) : "";
                string ps = Path.Combine(Environment.SystemDirectory, "WindowsPowerShell", "v1.0", "powershell.exe");
                if (!File.Exists(ps)) ps = "powershell.exe";

                var psi = new ProcessStartInfo
                {
                    FileName = ps,
                    Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" + script + "\"" + extra,
                    UseShellExecute = false,
                    CreateNoWindow = true,
                    WorkingDirectory = appDir
                };
                Process.Start(psi);
                return 0;
            }
            catch (Exception ex)
            {
                MessageBox.Show("OdinDrop n'a pas pu demarrer :\n\n" + ex.Message,
                    "OdinDrop", MessageBoxButton.OK, MessageBoxImage.Error);
                return 1;
            }
        }

        // Extrait les scripts si absents ou differents (empreinte SHA-256 par fichier).
        static bool ExtractScripts(string appDir)
        {
            bool changed = false;
            var asm = Assembly.GetExecutingAssembly();
            foreach (var name in Scripts)
            {
                string res = "OdinDrop.app.scripts." + name;
                using (Stream s = asm.GetManifestResourceStream(res))
                {
                    if (s == null) continue;
                    byte[] data = new byte[s.Length];
                    int off = 0, read;
                    while (off < data.Length && (read = s.Read(data, off, data.Length - off)) > 0) off += read;

                    string dest = Path.Combine(appDir, "scripts", name);
                    if (!File.Exists(dest) || !SameHash(dest, data))
                    {
                        File.WriteAllBytes(dest, data);
                        changed = true;
                    }
                }
            }
            // marqueur de fin d'extraction (evite de relire tout au prochain demarrage)
            string marker = Path.Combine(appDir, "version.txt");
            string ver = Assembly.GetExecutingAssembly().GetName().Version.ToString();
            if (!File.Exists(marker) || File.ReadAllText(marker).Trim() != ver)
            {
                File.WriteAllText(marker, ver);
                changed = true;
            }
            return changed;
        }

        static bool SameHash(string path, byte[] data)
        {
            try
            {
                using (var sha = SHA256.Create())
                {
                    byte[] existing = File.ReadAllBytes(path);
                    if (existing.Length != data.Length) return false;
                    return Convert.ToBase64String(sha.ComputeHash(existing)) == Convert.ToBase64String(sha.ComputeHash(data));
                }
            }
            catch { return false; }
        }
    }
}
