using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Windows;

namespace OdinDrop
{
    /// <summary>
    /// Point d'entree de l'application WPF. L'interface reste le script PowerShell
    /// (odin-rom-manager.ps1) : on l'extrait des ressources embarquees vers
    /// %LOCALAPPDATA%\OdinDrop\app et on le lance avec powershell.exe.
    /// Modes :
    ///   OdinDrop.exe              -> interface graphique (WPF)
    ///   OdinDrop.exe --server     -> serveur bibliotheque PC (odin-pc-server.py, port 8787)
    ///   OdinDrop.exe --install    -> installe le raccourci dans le menu Demarrer (recherche Windows)
    ///   OdinDrop.exe --uninstall  -> retire le raccourci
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
            "odin-adb-wifi.ps1",
            "odin-pc-server.py"
        };

        static string AppDir()
        {
            return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "OdinDrop", "app");
        }

        static string StartMenuLink()
        {
            // Bureau\Programmes et Menu Demarrer\Programmes : les deux apparaissent dans la recherche Windows
            string startMenu = Environment.GetFolderPath(Environment.SpecialFolder.StartMenu);
            return Path.Combine(startMenu, "Programs", "OdinDrop.lnk");
        }

        [STAThread]
        public static int Main(string[] args)
        {
            string mode = "";
            var rest = new System.Collections.Generic.List<string>();
            foreach (var a in args)
            {
                if (a == "--server" || a == "--install" || a == "--uninstall" || a == "--no-server") mode = a;
                else rest.Add(a);
            }

            try
            {
                string appDir = AppDir();
                Directory.CreateDirectory(Path.Combine(appDir, "scripts"));
                ExtractScripts(appDir);

                if (mode == "--install") { InstallShortcut(); return 0; }
                if (mode == "--uninstall") { UninstallShortcut(); return 0; }
                if (mode == "--server") { return RunPcServer(appDir, rest); }

                string script = Path.Combine(appDir, "scripts", "odin-rom-manager.ps1");
                string extra = rest.Count > 0 ? " " + string.Join(" ", rest) : "";

                // demarre le serveur bibliotheque PC en arriere-plan (l'app console le decouvre)
                if (mode != "--no-server")
                {
                    try { StartPcServerBackground(appDir); } catch { }
                }

                var psi = new ProcessStartInfo
                {
                    FileName = PowerShellPath(),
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

        static string PowerShellPath()
        {
            string ps = Path.Combine(Environment.SystemDirectory, "WindowsPowerShell", "v1.0", "powershell.exe");
            return File.Exists(ps) ? ps : "powershell.exe";
        }

        static string PythonPath()
        {
            foreach (var name in new[] { "pythonw.exe", "python.exe" })
            {
                string p = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs", "Python", "Python312", name);
                if (File.Exists(p)) return p;
            }
            return "pythonw.exe";
        }

        // Serveur PC en console visible (pour --server / raccourci "OdinDrop PC Server").
        static int RunPcServer(string appDir, System.Collections.Generic.List<string> extra)
        {
            string script = Path.Combine(appDir, "scripts", "odin-pc-server.py");
            var psi = new ProcessStartInfo
            {
                FileName = PythonPath(),
                Arguments = "-u \"" + script + "\"" + (extra.Count > 0 ? " " + string.Join(" ", extra) : ""),
                UseShellExecute = false,
                WorkingDirectory = appDir
            };
            try
            {
                var p = Process.Start(psi);
                p.WaitForExit();
                return p.ExitCode;
            }
            catch (Exception ex)
            {
                Console.Error.WriteLine("OdinDrop serveur : " + ex.Message);
                return 1;
            }
        }

        static void StartPcServerBackground(string appDir)
        {
            // deja lance ? on ne fait rien
            try
            {
                using (var s = new System.Net.Sockets.TcpClient())
                {
                    var ar = s.BeginConnect("127.0.0.1", 8787, null, null);
                    bool ok = ar.AsyncWaitHandle.WaitOne(200) && s.Connected;
                    if (ok) return;
                }
            }
            catch { }
            string script = Path.Combine(appDir, "scripts", "odin-pc-server.py");
            if (!File.Exists(script)) return;
            var psi = new ProcessStartInfo
            {
                FileName = PythonPath(),
                Arguments = "-u \"" + script + "\"",
                UseShellExecute = false,
                CreateNoWindow = true,
                WindowStyle = ProcessWindowStyle.Hidden,
                WorkingDirectory = appDir
            };
            try { Process.Start(psi); } catch { }
        }

        // ---------------------------------------------------------------- raccourci menu Demarrer

        [ComImport, Guid("00021401-0000-0000-C000-000000000046")]
        class ShellLink { }

        [ComImport, InterfaceType(ComInterfaceType.InterfaceIsIUnknown), Guid("000214F9-0000-0000-C000-000000000046")]
        interface IShellLinkW
        {
            void GetPath([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszFile, int cchMaxPath, IntPtr pfd, int fFlags);
            void GetIDList(out IntPtr ppidl);
            void SetIDList(IntPtr pidl);
            void GetDescription([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszName, int cchMaxName);
            void SetDescription([MarshalAs(UnmanagedType.LPWStr)] string pszName);
            void GetWorkingDirectory([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszDir, int cchMaxPath);
            void SetWorkingDirectory([MarshalAs(UnmanagedType.LPWStr)] string pszDir);
            void GetArguments([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszArgs, int cchMaxPath);
            void SetArguments([MarshalAs(UnmanagedType.LPWStr)] string pszArgs);
            void GetHotkey(out short pwHotkey);
            void SetHotkey(short wHotkey);
            void GetShowCmd(out int piShowCmd);
            void SetShowCmd(int iShowCmd);
            void GetIconLocation([Out, MarshalAs(UnmanagedType.LPWStr)] StringBuilder pszIconPath, int cchIconPath, out int piIcon);
            void SetIconLocation([MarshalAs(UnmanagedType.LPWStr)] string pszIconPath, int iIcon);
            void SetRelativePath([MarshalAs(UnmanagedType.LPWStr)] string pszPathRel, int dwReserved);
            void Resolve(IntPtr hwnd, int fFlags);
            void SetPath([MarshalAs(UnmanagedType.LPWStr)] string pszFile);
        }

        static void InstallShortcut()
        {
            // on copie l'exe dans %LOCALAPPDATA%\OdinDrop\OdinDrop.exe : le raccourci reste valide meme si le zip est supprime
            string src = Process.GetCurrentProcess().MainModule.FileName;
            string dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "OdinDrop");
            Directory.CreateDirectory(dir);
            string exe = Path.Combine(dir, "OdinDrop.exe");
            if (!string.Equals(Path.GetFullPath(src), Path.GetFullPath(exe), StringComparison.OrdinalIgnoreCase))
            {
                File.Copy(src, exe, true);
            }
            string link = StartMenuLink();
            Directory.CreateDirectory(Path.GetDirectoryName(link));
            var shell = (IShellLinkW)new ShellLink();
            shell.SetPath(exe);
            shell.SetWorkingDirectory(dir);
            shell.SetDescription("OdinDrop - transfert de ROMs vers la console portable");
            shell.SetIconLocation(exe, 0);
            var file = (System.Runtime.InteropServices.ComTypes.IPersistFile)shell;
            file.Save(link, false);
            // raccourci du serveur PC (icone dans le menu Demarrer -> recherche "OdinDrop")
            MessageBox.Show("OdinDrop est installe.\n\nTape \"OdinDrop\" dans la recherche Windows pour le lancer.",
                "OdinDrop", MessageBoxButton.OK, MessageBoxImage.Information);
        }

        static void UninstallShortcut()
        {
            string link = StartMenuLink();
            if (File.Exists(link)) File.Delete(link);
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
