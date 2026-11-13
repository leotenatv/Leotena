using System;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Windows.Forms;
using Microsoft.Win32;

static class Program
{
    [STAThread]
    static void Main()
    {
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        Application.Run(new SetupForm());
    }

    internal static readonly string InstallDir = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "Leotena");
}

sealed class SetupForm : Form
{
    readonly Button _install = new Button();
    readonly Label _status = new Label();

    public SetupForm()
    {
        Text = "Leotena Setup";
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = false;
        MinimizeBox = false;
        StartPosition = FormStartPosition.CenterScreen;
        ClientSize = new System.Drawing.Size(440, 168);

        var title = new Label
        {
            Text = "Install Leotena",
            Font = new System.Drawing.Font("Segoe UI", 16f, System.Drawing.FontStyle.Bold),
            Left = 24,
            Top = 18,
            AutoSize = true,
        };
        var body = new Label
        {
            Text = "Leotena will be installed for this Windows user, with a Desktop shortcut and a Start menu shortcut.",
            Left = 24,
            Top = 58,
            Width = 392,
            Height = 40,
        };
        _status.Left = 24;
        _status.Top = 108;
        _status.Width = 250;
        _status.Height = 24;
        _install.Text = "Install";
        _install.Left = 314;
        _install.Top = 120;
        _install.Width = 100;
        _install.Height = 32;
        _install.Click += InstallClick;
        AcceptButton = _install;
        Controls.Add(title);
        Controls.Add(body);
        Controls.Add(_status);
        Controls.Add(_install);
    }

    void InstallClick(object sender, EventArgs e)
    {
        _install.Enabled = false;
        _status.Text = "Installing...";
        Application.DoEvents();
        try
        {
            if (Directory.Exists(Program.InstallDir))
            {
                Directory.Delete(Program.InstallDir, true);
            }
            Directory.CreateDirectory(Program.InstallDir);
            using (var stream = Assembly.GetExecutingAssembly().GetManifestResourceStream("Payload"))
            {
                if (stream == null)
                {
                    throw new InvalidOperationException("The installer is missing its files.");
                }
                using (var zip = new ZipArchive(stream))
                {
                    zip.ExtractToDirectory(Program.InstallDir);
                }
            }

            var exe = Path.Combine(Program.InstallDir, "leotena.exe");
            if (!File.Exists(exe))
            {
                throw new InvalidOperationException("leotena.exe was not installed.");
            }

            EnsureWebView2();
            var desktop = Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory);
            var loneExe = Path.Combine(desktop, "leotena.exe");
            if (File.Exists(loneExe) && !File.Exists(Path.Combine(desktop, "flutter_windows.dll")))
            {
                File.Delete(loneExe);
            }
            CreateShortcut(Path.Combine(desktop, "Leotena.lnk"), exe);
            var programs = Environment.GetFolderPath(Environment.SpecialFolder.Programs);
            CreateShortcut(Path.Combine(programs, "Leotena.lnk"), exe);
            Process.Start(new ProcessStartInfo(exe) { WorkingDirectory = Program.InstallDir });
            Close();
        }
        catch (Exception ex)
        {
            _install.Enabled = true;
            _status.Text = "";
            MessageBox.Show(this, ex.Message, "Leotena Setup", MessageBoxButtons.OK, MessageBoxIcon.Error);
        }
    }

    static void EnsureWebView2()
    {
        if (HasWebView2()) return;
        var setup = Path.Combine(Path.GetTempPath(), "MicrosoftEdgeWebview2Setup.exe");
        try
        {
            using (var client = new System.Net.WebClient())
            {
                client.DownloadFile("https://go.microsoft.com/fwlink/p/?LinkId=2124703", setup);
            }
            var webView = Process.Start(new ProcessStartInfo(setup, "/silent /install")
            {
                UseShellExecute = false,
            });
            if (webView != null) webView.WaitForExit();
        }
        catch
        {
            // Playback pages need WebView2. The app can still be installed.
        }
        finally
        {
            if (File.Exists(setup))
            {
                try { File.Delete(setup); } catch { }
            }
        }
    }

    static bool HasWebView2()
    {
        string[] keys =
        {
            @"SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}",
            @"SOFTWARE\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}",
        };
        foreach (var name in keys)
        {
            using (var key = Registry.LocalMachine.OpenSubKey(name))
            {
                if (key == null) continue;
                var version = key.GetValue("pv") as string;
                if (!string.IsNullOrWhiteSpace(version) && version != "0.0.0.0") return true;
            }
        }
        return false;
    }

    static void CreateShortcut(string linkPath, string exe)
    {
        var shellType = Type.GetTypeFromProgID("WScript.Shell");
        var shell = Activator.CreateInstance(shellType);
        var link = shellType.InvokeMember(
            "CreateShortcut",
            BindingFlags.InvokeMethod,
            null,
            shell,
            new object[] { linkPath });
        var linkType = link.GetType();
        linkType.InvokeMember("TargetPath", BindingFlags.SetProperty, null, link, new object[] { exe });
        linkType.InvokeMember(
            "WorkingDirectory",
            BindingFlags.SetProperty,
            null,
            link,
            new object[] { Path.GetDirectoryName(exe) });
        linkType.InvokeMember("IconLocation", BindingFlags.SetProperty, null, link, new object[] { exe + ",0" });
        linkType.InvokeMember("Description", BindingFlags.SetProperty, null, link, new object[] { "Leotena" });
        linkType.InvokeMember("Save", BindingFlags.InvokeMethod, null, link, null);
    }
}
