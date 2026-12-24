// SdmuDesk-Setup.exe — standalone installer (C# 3 / .NET 3.5 WinForms)
// The payload (SdmuDesk.exe + targets\*.ini + VirtViewer) is embedded
// as a zip resource named "SdmuDeskPayload". Run: double-click; if .NET 4.5+ is missing it installs the embedded .NET 4.8, then extracts to
// C:\SdmuDesk and registers HKCU\...\Run autostart. Needs admin (manifest requireAdministrator).
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Text;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

namespace SdmuInstaller
{
    class Entry
    {
        public string Name;
        public int Method;
        public uint CompSize;
        public uint UncompSize;
        public uint LocalOffset;
    }

    class ZipReader
    {
        private readonly byte[] data;
        public readonly List<Entry> Entries = new List<Entry>();

        public ZipReader(byte[] buf)
        {
            data = buf;
            int eocd = -1;
            for (int i = data.Length - 22; i >= 0 && i >= data.Length - 65557; i--)
            {
                if (data[i] == 0x50 && data[i + 1] == 0x4b && data[i + 2] == 0x05 && data[i + 3] == 0x06) { eocd = i; break; }
            }
            if (eocd < 0) throw new Exception("EOCD not found");
            int total = BitConverter.ToUInt16(data, eocd + 10);
            uint cdOff = BitConverter.ToUInt32(data, eocd + 16);
            int p = (int)cdOff;
            for (int n = 0; n < total; n++)
            {
                if (BitConverter.ToUInt32(data, p) != 0x02014b50) throw new Exception("bad central directory");
                Entry e = new Entry();
                e.Method = BitConverter.ToUInt16(data, p + 10);
                e.CompSize = BitConverter.ToUInt32(data, p + 20);
                e.UncompSize = BitConverter.ToUInt32(data, p + 24);
                int nameLen = BitConverter.ToUInt16(data, p + 28);
                int extraLen = BitConverter.ToUInt16(data, p + 30);
                int commentLen = BitConverter.ToUInt16(data, p + 32);
                e.LocalOffset = BitConverter.ToUInt32(data, p + 42);
                e.Name = Encoding.UTF8.GetString(data, p + 46, nameLen);
                Entries.Add(e);
                p += 46 + nameLen + extraLen + commentLen;
            }
        }

        public byte[] Read(Entry e)
        {
            int off = (int)e.LocalOffset;
            if (BitConverter.ToUInt32(data, off) != 0x04034b50) throw new Exception("bad local header: " + e.Name);
            int nameLen = BitConverter.ToUInt16(data, off + 26);
            int extraLen = BitConverter.ToUInt16(data, off + 28);
            int start = off + 30 + nameLen + extraLen;
            if (e.Method == 0)
            {
                byte[] raw = new byte[e.CompSize];
                Buffer.BlockCopy(data, start, raw, 0, (int)e.CompSize);
                return raw;
            }
            if (e.Method != 8) throw new Exception("unsupported zip method " + e.Method + ": " + e.Name);
            using (MemoryStream ms = new MemoryStream(data, start, (int)e.CompSize))
            using (DeflateStream ds = new DeflateStream(ms, CompressionMode.Decompress))
            using (MemoryStream outMs = new MemoryStream((int)e.UncompSize))
            {
                byte[] buf = new byte[65536];
                int r;
                while ((r = ds.Read(buf, 0, buf.Length)) > 0) outMs.Write(buf, 0, r);
                return outMs.ToArray();
            }
        }
    }

    class InstallerForm : Form
    {
        Label lbl;
        ProgressBar bar;
        Button btn;
        static readonly string TargetDir = ResolveTargetDir();

        static string ResolveTargetDir()
        {
            // 允许用环境变量覆盖(测试/自定义); 否则 %LOCALAPPDATA%\SdmuDesk
            string ov = Environment.GetEnvironmentVariable("SDMUDESK_HOME");
            if (!string.IsNullOrEmpty(ov)) return ov;
            return "C:\\SdmuDesk";   // 固定目录(管理员安装) / fixed path
        }

        public InstallerForm()
        {
            Text = "SdmuDesk 安装程序 / Installer";
            ClientSize = new Size(540, 210);
            FormBorderStyle = FormBorderStyle.FixedDialog;
            StartPosition = FormStartPosition.CenterScreen;
            MaximizeBox = false;
            BackColor = Color.FromArgb(43, 51, 49);
            lbl = new Label();
            lbl.Dock = DockStyle.Top;
            lbl.Height = 100;
            lbl.ForeColor = Color.FromArgb(237, 234, 227);
            lbl.Font = new Font("Microsoft YaHei", 11F);
            lbl.TextAlign = ContentAlignment.MiddleLeft;
            lbl.Padding = new Padding(16);
            lbl.Text = "正在安装 SdmuDesk (含 SPICE 客户端) ...\r\nInstalling SdmuDesk with bundled SPICE client ...";
            bar = new ProgressBar();
            bar.Dock = DockStyle.Top;
            bar.Height = 20;
            bar.Style = ProgressBarStyle.Continuous;
            btn = new Button();
            btn.Text = "请稍候 / Please wait ...";
            btn.Dock = DockStyle.Bottom;
            btn.Height = 36;
            btn.Enabled = false;
            btn.Click += delegate { Close(); };
            Controls.Add(btn);
            Controls.Add(bar);
            Controls.Add(lbl);
            Shown += delegate { ThreadPool.QueueUserWorkItem(delegate { DoWork(); }); };
        }

        static void Log(string s)
        {
            try { File.AppendAllText(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "SdmuDeskSetup.log"), DateTime.Now.ToString("HH:mm:ss") + " " + s + "\r\n"); }
            catch { }
        }

        void DoWork()
        {
            string err = null;
            try { Log("DoWork start target=" + TargetDir); DoInstall(); Log("DoWork done"); }
            catch (Exception ex) { err = ex.Message; Log("EXCEPTION: " + ex.ToString()); }
            try
            {
                BeginInvoke(new MethodInvoker(delegate
                {
                    bar.Value = 100;
                    btn.Enabled = true;
                    if (err == null)
                    {
                        lbl.Text = "安装完成! 已设置开机自启。\r\nDone. Autostart installed.\r\n" + TargetDir;
                        btn.Text = "运行 SdmuDesk / Run";
                        btn.Click += delegate
                        {
                            try { Process.Start(Path.Combine(TargetDir, "SdmuDesk.exe")); }
                            catch (Exception ex2) { MessageBox.Show(ex2.Message); }
                            Close();
                        };
                    }
                    else
                    {
                        lbl.Text = "安装失败 / Install failed:\r\n" + err;
                        btn.Text = "关闭 / Close";
                    }
                }));
            }
            catch { }
        }

        static int GetDotNetRelease()
        {
            try
            {
                using (RegistryKey k = Registry.LocalMachine.OpenSubKey(@"SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full"))
                {
                    if (k == null) return 0;
                    object v = k.GetValue("Release");
                    if (v == null) return 0;
                    return Convert.ToInt32(v);
                }
            }
            catch { return 0; }
        }

        void EnsureDotNet()
        {
            int rel = GetDotNetRelease();
            Log("dotnet4 release=" + rel);
            if (rel >= 378389) return;   // .NET Framework 4.5+ already present
            SetStatus("首次安装: 正在安装 .NET Framework 4.8 (3-5 分钟) / installing .NET Framework 4.8 ...");
            string exe = Path.Combine(Path.GetTempPath(), "ndp48-offline.exe");
            using (Stream s = Assembly.GetExecutingAssembly().GetManifestResourceStream("NDP48"))
            {
                if (s == null) throw new Exception("NDP48 resource missing");
                using (FileStream fs = File.Create(exe))
                {
                    byte[] b = new byte[65536]; int r;
                    while ((r = s.Read(b, 0, b.Length)) > 0) fs.Write(b, 0, r);
                }
            }
            ProcessStartInfo psi = new ProcessStartInfo(exe, "/q /norestart");
            psi.UseShellExecute = true;
            Process p = Process.Start(psi);
            p.WaitForExit();
            Log("ndp48 exit=" + p.ExitCode);
            try { File.Delete(exe); } catch { }
            if (GetDotNetRelease() < 378389) throw new Exception(".NET Framework 4.8 install failed, exit=" + p.ExitCode);
        }

        void SetStatus(string text)
        {
            try { BeginInvoke(new MethodInvoker(delegate { lbl.Text = text; })); } catch { }
        }
        void DoInstall()
        {
            EnsureDotNet();
            byte[] payload;
            using (Stream s = Assembly.GetExecutingAssembly().GetManifestResourceStream("SdmuDeskPayload"))
            {
                if (s == null) throw new Exception("payload resource missing");
                using (MemoryStream ms = new MemoryStream())
                {
                    byte[] b = new byte[65536];
                    int r;
                    while ((r = s.Read(b, 0, b.Length)) > 0) ms.Write(b, 0, r);
                    payload = ms.ToArray();
                }
            }
            Log("payload bytes=" + payload.Length);
            ZipReader zr = new ZipReader(payload);
            Log("zip entries=" + zr.Entries.Count);
            Directory.CreateDirectory(TargetDir);
            int total = zr.Entries.Count;
            int i = 0;
            foreach (Entry e in zr.Entries)
            {
                i++;
                if (e.Name.EndsWith("/")) continue;
                string path = Path.Combine(TargetDir, e.Name.Replace('/', '\\'));
                Directory.CreateDirectory(Path.GetDirectoryName(path));
                File.WriteAllBytes(path, zr.Read(e));
                if (i % 20 == 0 || i == total) UpdateUi(i * 100 / total, i, total);
            }
            try
            {
                using (RegistryKey k = Registry.CurrentUser.CreateSubKey(@"Software\Microsoft\Windows\CurrentVersion\Run"))
                {
                    k.SetValue("SdmuDesk", "\"" + Path.Combine(TargetDir, "SdmuDesk.exe") + "\"");
                }
            }
            catch (Exception ex) { Log("registry autostart failed: " + ex.Message); }
            try
            {
                File.WriteAllText(Path.Combine(TargetDir, "uninstall.bat"),
                    "@echo off\r\nreg delete \"HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Run\" /v SdmuDesk /f\r\n" +
                    "rmdir /s /q \"" + TargetDir + "\"\r\n", Encoding.Default);
            }
            catch { }
        }

        void UpdateUi(int pct, int i, int total)
        {
            try
            {
                BeginInvoke(new MethodInvoker(delegate
                {
                    bar.Value = Math.Min(100, Math.Max(0, pct));
                    lbl.Text = "正在安装 / installing ... " + i + " / " + total;
                }));
            }
            catch { }
        }
    }

    static class Program
    {
        [STAThread]
        static void Main()
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.Run(new InstallerForm());
        }
    }
}
