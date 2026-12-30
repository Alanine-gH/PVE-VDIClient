// SdmuDesk 安装核心 — compiled with csc v4.0.30319 (.NET 4.x WinForms) into
// SdmuDeskSetupCore.exe and embedded in the native Win32 bootstrapper SetupLauncher.cpp
// (SdmuDesk-Setup.exe). The bootstrapper installs .NET Framework 4.8 first when missing
// (so this core can also run on a bare Windows 7), then launches this core which:
//   - extracts the payload (SdmuDesk.exe + targets\*.ini + VirtViewer, resource "SdmuDeskPayload")
//     to C:\SdmuDesk
//   - installs the embedded UsbDk MSI (resources UsbDkX64 / UsbDkX86) when missing
//   - writes HKCU\...\Run autostart, creates uninstall.bat, runs the environment self-check
// Needs admin (manifest requireAdministrator).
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
using System.Management;
using System.ServiceProcess;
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
        string diagSummary = "";
        bool installSucceeded = false;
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
            Text = "SdmuDesk 安装程序";
            ClientSize = new Size(640, 330);
            FormBorderStyle = FormBorderStyle.FixedDialog;
            StartPosition = FormStartPosition.CenterScreen;
            MaximizeBox = false;
            BackColor = Color.FromArgb(43, 51, 49);
            lbl = new Label();
            lbl.Dock = DockStyle.Top;
            lbl.Height = 230;
            lbl.ForeColor = Color.FromArgb(237, 234, 227);
            lbl.Font = new Font("Microsoft YaHei", 11F);
            lbl.TextAlign = ContentAlignment.MiddleLeft;
            lbl.Padding = new Padding(16);
            lbl.Text = "正在安装 SdmuDesk（含 SPICE 客户端）...";
            bar = new ProgressBar();
            bar.Dock = DockStyle.Top;
            bar.Height = 20;
            bar.Style = ProgressBarStyle.Continuous;
            btn = new Button();
            btn.Text = "请稍候...";
            btn.Dock = DockStyle.Bottom;
            btn.Height = 36;
            btn.Enabled = false;
            btn.Click += delegate
            {
                if (installSucceeded)
                {
                    try { Process.Start(Path.Combine(TargetDir, "SdmuDesk.exe")); }
                    catch (Exception ex2) { MessageBox.Show(ex2.Message); }
                }
                Close();
            };
            Controls.Add(btn);
            Controls.Add(bar);
            Controls.Add(lbl);
            Shown += delegate { ThreadPool.QueueUserWorkItem(delegate { DoWork(); }); };
        }

        static void Log(string s)
        {
            try
            {
                Directory.CreateDirectory(TargetDir);
                File.AppendAllText(Path.Combine(TargetDir, "SdmuDeskSetup.log"), DateTime.Now.ToString("HH:mm:ss") + " " + s + "\r\n");
            }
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
                        installSucceeded = true;
                        lbl.Text = "安装完成！已设置开机自启。\r\n" + diagSummary + "\r\n" + TargetDir;
                        btn.Text = "运行 SdmuDesk";
                    }
                    else
                    {
                        lbl.Text = "安装失败：\r\n" + err;
                        btn.Text = "关闭";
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
            SetStatus("首次安装：正在安装 .NET Framework 4.8（3-5 分钟）...");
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

        static bool Is64BitOs()
        {
            string a = Environment.GetEnvironmentVariable("PROCESSOR_ARCHITECTURE") ?? "";
            string b = Environment.GetEnvironmentVariable("PROCESSOR_ARCHITEW6432") ?? "";
            return a == "AMD64" || a == "IA64" || b == "AMD64" || b == "IA64";
        }

        static bool IsUsbDkInstalled()
        {
            try
            {
                using (RegistryKey k = Registry.LocalMachine.OpenSubKey(@"SYSTEM\CurrentControlSet\Services\UsbDk"))
                {
                    if (k != null) return true;
                }
            }
            catch { }
            return false;
        }

        // USB 重定向(remote-viewer) 在 Windows 上依赖 UsbDk 驱动: 没有它 libusb 打不开设备, 会报
        // "Operation not supported or unimplemented on this platform [-12]"。安装包内嵌官方 UsbDk 1.0.22 MSI。
        void EnsureUsbDk()
        {
            if (IsUsbDkInstalled()) { Log("usbdk already installed"); return; }
            bool x64 = Is64BitOs();
            string res = x64 ? "UsbDkX64" : "UsbDkX86";
            string name = x64 ? "UsbDk_1.0.22_x64.msi" : "UsbDk_1.0.22_x86.msi";
            string msi = Path.Combine(Path.GetTempPath(), name);
            using (Stream s = Assembly.GetExecutingAssembly().GetManifestResourceStream(res))
            {
                if (s == null) { Log("usbdk resource missing: " + res); return; }
                using (FileStream fs = File.Create(msi))
                {
                    byte[] b = new byte[65536]; int r;
                    while ((r = s.Read(b, 0, b.Length)) > 0) fs.Write(b, 0, r);
                }
            }
            SetStatus("首次安装：正在安装 USB 重定向驱动 UsbDk（1-2 分钟）...");
            ProcessStartInfo psi = new ProcessStartInfo("msiexec.exe", "/i \"" + msi + "\" /qn /norestart");
            psi.UseShellExecute = false;
            Process p = Process.Start(psi);
            p.WaitForExit();
            Log("usbdk msiexec exit=" + p.ExitCode + " (" + res + ")");
            try { File.Delete(msi); } catch { }
            bool ok = IsUsbDkInstalled();
            Log("usbdk installed after msiexec=" + ok);
            if (!ok && p.ExitCode != 0 && p.ExitCode != 3010) Log("usbdk install failed, exit=" + p.ExitCode);
        }

        void SetStatus(string text)        {
            try { BeginInvoke(new MethodInvoker(delegate { lbl.Text = text; })); } catch { }
        }
        void DoInstall()
        {
            EnsureDotNet();
            EnsureUsbDk();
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
                bool isTargetIni = e.Name.StartsWith("targets/", StringComparison.OrdinalIgnoreCase)
                    && e.Name.EndsWith(".ini", StringComparison.OrdinalIgnoreCase);
                if (isTargetIni && File.Exists(path))
                {
                    Log("kept existing target: " + e.Name);
                }
                else
                {
                    File.WriteAllBytes(path, zr.Read(e));
                }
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
            // 安装后自检: .NET / 音频输出设备 / Windows Audio 服务 / GStreamer 音频插件 / 驱动异常设备
            try { diagSummary = CheckEnvironment(); }
            catch (Exception ex) { Log("check error: " + ex.Message); }
        }

        static int CountAudioEndpoints(out int active)
        {
            int total = 0; active = 0;
            try
            {
                using (RegistryKey k = Registry.LocalMachine.OpenSubKey(@"SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Render"))
                {
                    if (k != null)
                    {
                        foreach (string n in k.GetSubKeyNames())
                        {
                            total++;
                            try
                            {
                                using (RegistryKey sk = k.OpenSubKey(n))
                                {
                                    if (sk == null) continue;
                                    object st = sk.GetValue("State");
                                    if (st != null && Convert.ToInt32(st) == 1) active++;
                                }
                            }
                            catch { }
                        }
                    }
                }
            }
            catch { }
            return total;
        }

        static string EnsureAudioService()
        {
            try
            {
                using (ServiceController sc = new ServiceController("Audiosrv"))
                {
                    if (sc.Status == ServiceControllerStatus.Running) return "Running";
                    try
                    {
                        sc.Start();
                        sc.WaitForStatus(ServiceControllerStatus.Running, TimeSpan.FromSeconds(10));
                        return "Started";
                    }
                    catch (Exception ex) { return "not running: " + ex.Message; }
                }
            }
            catch (Exception ex) { return "unknown: " + ex.Message; }
        }

        static int CountGstPlugins(out string missing)
        {
            string[] need = new string[] { "libgstcoreelements.dll", "libgstaudioconvert.dll", "libgstaudioresample.dll", "libgstaudiorate.dll", "libgstautodetect.dll", "libgstapp.dll", "libgstdirectsound.dll", "libgstdirectsoundsrc.dll" };
            // 实际路径: <TargetDir>\VirtViewer v11.0-256\lib\gstreamer-1.0（自动找 VirtViewer* 目录）
            string dir = Path.Combine(TargetDir, "lib");
            try
            {
                string[] vv = Directory.GetDirectories(TargetDir, "VirtViewer*");
                if (vv.Length > 0) dir = Path.Combine(vv[0], "lib");
            }
            catch { }
            dir = Path.Combine(dir, "gstreamer-1.0");
            int found = 0;
            StringBuilder miss = new StringBuilder();
            foreach (string f in need)
            {
                if (File.Exists(Path.Combine(dir, f))) found++;
                else { if (miss.Length > 0) miss.Append(", "); miss.Append(f); }
            }
            missing = miss.ToString();
            return found;
        }

        static int FindProblemDevices(out string names)
        {
            int count = 0;
            StringBuilder sb = new StringBuilder();
            try
            {
                using (ManagementObjectSearcher s = new ManagementObjectSearcher("SELECT Name, ConfigManagerErrorCode, PNPDeviceID FROM Win32_PnPEntity WHERE ConfigManagerErrorCode <> 0"))
                {
                    foreach (ManagementBaseObject mo in s.Get())
                    {
                        count++;
                        if (sb.Length > 0) sb.Append("; ");
                        object nm = mo["Name"];
                        object pid = mo["PNPDeviceID"];
                        sb.Append(nm == null ? "(未命名设备)" : nm.ToString());
                        if (pid != null) sb.Append(" [").Append(pid.ToString()).Append("]");
                        mo.Dispose();
                    }
                }
            }
            catch (Exception ex) { sb.Append("WMI 查询失败: " + ex.Message); }
            names = sb.ToString();
            return count;
        }

        string CheckEnvironment()
        {
            StringBuilder sb = new StringBuilder();
            int rel = GetDotNetRelease();
            Log("check dotnet4 release=" + rel);
            sb.Append(".NET 4.5+: " + (rel >= 378389 ? "已安装(" + rel + ")" : "缺失"));

            bool usbdk = IsUsbDkInstalled();
            Log("check usbdk installed=" + usbdk);
            sb.Append("；USB 重定向驱动 UsbDk: " + (usbdk ? "已安装" : "未安装"));

            int active;
            int total = CountAudioEndpoints(out active);
            Log("check audio endpoints total=" + total + " active=" + active);
            if (active > 0) sb.Append("；音频输出设备: 正常(" + active + " 个)");
            else sb.Append("；音频输出设备: 未检测到（需安装声卡驱动，否则无声音）");

            string svc = EnsureAudioService();
            Log("check Audiosrv=" + svc);
            if (svc != "Running" && svc != "Started") sb.Append("；Windows Audio 服务: " + svc);

            string missing;
            int gst = CountGstPlugins(out missing);
            Log("check gstreamer plugins found=" + gst + "/8 missing=[" + missing + "]");
            if (missing.Length == 0) sb.Append("；GStreamer 音频插件: 齐全");
            else sb.Append("；GStreamer 插件缺失: " + missing);

            string names;
            int bad = FindProblemDevices(out names);
            Log("check pnp problem devices=" + bad + " [" + names + "]");
            if (bad > 0) sb.Append("；驱动异常设备 " + bad + " 个(详见 SdmuDeskSetup.log)");
            else sb.Append("；未发现驱动异常设备");

            return sb.ToString();
        }

        void UpdateUi(int pct, int i, int total)        {
            try
            {
                BeginInvoke(new MethodInvoker(delegate
                {
                    bar.Value = Math.Min(100, Math.Max(0, pct));
                    lbl.Text = "正在安装 ... " + i + " / " + total;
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
