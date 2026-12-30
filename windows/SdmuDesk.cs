// SdmuDesk - Windows thin-client kiosk shell (Windows 7+ / .NET Framework 3.5, C# 3)
// 双击后全屏显示配置好的远程电脑, 点击即用 RDP(mstsc) 连接; 断开后自动回到本页。
// Build: see build.bat (csc.exe from .NET Framework 3.5)
using System;
using System.Collections;
using System.Collections.Generic;
using System.Net;
using System.Net.Security;
using System.Security.Cryptography.X509Certificates;
using System.Text.RegularExpressions;
using System.Web.Script.Serialization;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Text;
using System.Threading;
using System.Windows.Forms;

namespace SdmuDesk
{
    class Target
    {
        public string Name;
        public string Host;
        public string User;
        public string Pass;
        // SPICE (PVE) mode: Kind=="spice", PveIni = target ini path, Vmid = target VM
        public string Kind = "rdp";
        public string PveIni = "";
        public int Vmid = 0;
    }

    static class Program
    {
        [STAThread]
        static void Main()
        {
            bool isNew = false;
            using (Mutex m = new Mutex(true, "SdmuDesk_SingleInstance_Mutex", out isNew))
            {
                if (!isNew) return;   // 已在运行: 第二份直接退出
                // .NET 3.5 默认只开旧 TLS, PVE 9 需要 TLS 1.2+; 用数值 3072 强制开启(SChannel)
                try { ServicePointManager.SecurityProtocol = (SecurityProtocolType)3072; } catch { }
                ServicePointManager.ServerCertificateValidationCallback = delegate { return true; };
                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                Application.Run(new MainForm());
            }
        }
    }

    class MainForm : Form
    {
        private readonly string baseDir;
        private readonly string logPath;
        private readonly List<Target> targets = new List<Target>();
        private FlowLayoutPanel pnlTargets;
        private Label lblTitle;
        private Label lblStatus;
        private Button btnShutdown;
        private Button btnExit;
        // 全局窗口选项来自 targets 里第一个有效 ini 的 [General]
        private bool optKiosk = true;
        private bool optFullscreen = true;

        public MainForm()
        {
            baseDir = AppDomain.CurrentDomain.BaseDirectory;
            logPath = Path.Combine(baseDir, "sdmudesk.log");

            Text = "山东管理学院 实验实训中心 · 教学桌面";
            StartPosition = FormStartPosition.Manual;
            BackColor = Color.FromArgb(43, 51, 49);
            KeyPreview = true;

            LoadTargets();          // 扫描 targets\*.ini，读 [General] 选项与 PVE 参数
            ApplyWindowMode();
            BuildLayout();
            RenderTargets();

            KeyDown += OnKeyDown;
            Log("start, targets=" + targets.Count);
        }

        void ApplyWindowMode()
        {
            if (optKiosk)
            {
                FormBorderStyle = FormBorderStyle.None;
                WindowState = FormWindowState.Maximized;
            }
            else if (optFullscreen)
            {
                FormBorderStyle = FormBorderStyle.Sizable;
                WindowState = FormWindowState.Maximized;
            }
            else
            {
                FormBorderStyle = FormBorderStyle.Sizable;
                WindowState = FormWindowState.Normal;
                Size = new Size(1000, 700);
            }
        }

        // ---------- 界面 / layout ----------
        void BuildLayout()
        {
            TableLayoutPanel root = new TableLayoutPanel();
            root.Dock = DockStyle.Fill;
            root.ColumnCount = 1;
            root.RowCount = 3;
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 20F));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 66F));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 14F));
            root.BackColor = BackColor;

            // 标题区: 第一行 学校+中心 (大字), 第二行 教学桌面+操作提示 (小字)
            TableLayoutPanel header = new TableLayoutPanel();
            header.Dock = DockStyle.Fill;
            header.ColumnCount = 1;
            header.RowCount = 2;
            header.RowStyles.Add(new RowStyle(SizeType.Percent, 62F));
            header.RowStyles.Add(new RowStyle(SizeType.Percent, 38F));
            header.Padding = new Padding(0, 14, 0, 0);
            header.BackColor = BackColor;

            Label lblOrg = new Label();
            lblOrg.Dock = DockStyle.Fill;
            lblOrg.TextAlign = ContentAlignment.MiddleCenter;
            lblOrg.ForeColor = Color.FromArgb(237, 234, 227);
            lblOrg.Font = new Font("Microsoft YaHei", 34F, FontStyle.Bold);
            lblOrg.Text = "山东管理学院  实验实训中心";
            header.Controls.Add(lblOrg, 0, 0);

            lblTitle = new Label();
            lblTitle.Dock = DockStyle.Fill;
            lblTitle.TextAlign = ContentAlignment.MiddleCenter;
            lblTitle.ForeColor = Color.FromArgb(168, 181, 176);
            lblTitle.Font = new Font("Microsoft YaHei", 20F);
            lblTitle.Text = "教学桌面 · 点击电脑开始远程";
            header.Controls.Add(lblTitle, 0, 1);

            root.Controls.Add(header, 0, 0);

            pnlTargets = new FlowLayoutPanel();
            pnlTargets.Dock = DockStyle.Fill;
            pnlTargets.AutoScroll = true;
            pnlTargets.WrapContents = true;
            pnlTargets.FlowDirection = FlowDirection.LeftToRight;
            pnlTargets.Padding = new Padding(30, 16, 30, 16);
            pnlTargets.BackColor = BackColor;
            root.Controls.Add(pnlTargets, 0, 1);

            TableLayoutPanel bottom = new TableLayoutPanel();
            bottom.Dock = DockStyle.Fill;
            bottom.ColumnCount = 3;
            bottom.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 55F));
            bottom.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 22F));
            bottom.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 23F));
            bottom.BackColor = BackColor;
            bottom.Padding = new Padding(30, 0, 30, 8);

            lblStatus = new Label();
            lblStatus.Dock = DockStyle.Fill;
            lblStatus.TextAlign = ContentAlignment.MiddleLeft;
            lblStatus.ForeColor = Color.FromArgb(168, 181, 176);
            lblStatus.Font = new Font("Microsoft YaHei", 11F);
            lblStatus.Text = "就绪";
            bottom.Controls.Add(lblStatus, 0, 0);

            btnShutdown = MakeFooterButton("关闭电脑", Color.FromArgb(166, 94, 94));
            btnShutdown.Click += delegate { Shutdown(); };
            bottom.Controls.Add(btnShutdown, 1, 0);

            btnExit = MakeFooterButton("退出", Color.FromArgb(70, 84, 82));
            btnExit.Click += delegate { ExitKiosk(); };
            bottom.Controls.Add(btnExit, 2, 0);

            root.Controls.Add(bottom, 0, 2);
            Controls.Add(root);
        }

        Button MakeFooterButton(string text, Color back)
        {
            Button b = new Button();
            b.Dock = DockStyle.Fill;
            b.Margin = new Padding(8, 6, 8, 6);
            b.FlatStyle = FlatStyle.Flat;
            b.FlatAppearance.BorderColor = Color.FromArgb(120, 136, 131);
            b.FlatAppearance.BorderSize = 1;
            b.BackColor = back;
            b.ForeColor = Color.FromArgb(237, 234, 227);
            b.Font = new Font("Microsoft YaHei", 12F, FontStyle.Bold);
            b.Text = text;
            b.Cursor = Cursors.Hand;
            return b;
        }

        Button MakeTargetButton(Target t)
        {
            Button b = new Button();
            b.Width = 340;
            b.Height = 190;
            b.Margin = new Padding(18);
            b.FlatStyle = FlatStyle.Flat;
            b.FlatAppearance.BorderColor = Color.FromArgb(127, 168, 143);
            b.FlatAppearance.BorderSize = 2;
            b.FlatAppearance.MouseOverBackColor = Color.FromArgb(78, 95, 93);
            b.FlatAppearance.MouseDownBackColor = Color.FromArgb(90, 110, 107);
            b.BackColor = Color.FromArgb(62, 76, 75);
            b.ForeColor = Color.FromArgb(237, 234, 227);
            b.Font = new Font("Microsoft YaHei", 14F, FontStyle.Bold);
            b.Text = t.Name + "\r\n\r\n" + t.Host;
            b.Cursor = Cursors.Hand;
            b.Tag = t;
            b.Click += delegate { ConnectTo((Target)b.Tag); };
            return b;
        }

        void RenderTargets()
        {
            pnlTargets.Controls.Clear();
            if (targets.Count == 0)
            {
                Label hint = new Label();
                hint.AutoSize = true;
                hint.ForeColor = Color.FromArgb(237, 234, 227);
                hint.Font = new Font("Microsoft YaHei", 13F);
                hint.Text = "还没有配置远程电脑\r\n" +
                            "请把 PVE 配置 ini 放进 targets 文件夹：" + Path.Combine(baseDir, "targets") + "\r\n" +
                            "每个 ini 是一台电脑，文件名就是卡片上显示的名字；放好后按 F5 刷新";
                pnlTargets.Controls.Add(hint);
                lblStatus.Text = "未配置";
                return;
            }
            foreach (Target t in targets)
            {
                pnlTargets.Controls.Add(MakeTargetButton(t));
            }
            lblStatus.Text = "共 " + targets.Count + " 台电脑 — 就绪";
        }

        // ---------- 配置 / config ----------
        void LoadTargets()
        {
            targets.Clear();
            // 扫描 targets\*.ini：每个 ini 一个可连接项，文件名(去 .ini) = 卡片显示名。
            // 每个 ini 都是完整配置：[General] 选项 + [Hosts.PVE] + [SpiceProxyRedirect]。
            // 窗口模式 kiosk/fullscreen 取第一个有效 ini 的 [General]；
            // viewer_kiosk / inidebug 按所点目标的 ini 的 [General] 生效。
            string tdir = Path.Combine(baseDir, "targets");
            try { if (!Directory.Exists(tdir)) Directory.CreateDirectory(tdir); } catch { }
            try
            {
                string[] files = Directory.GetFiles(tdir, "*.ini");
                Array.Sort(files, StringComparer.OrdinalIgnoreCase);
                foreach (string f in files)
                {
                    try
                    {
                        PveCfg c = LoadPve(f);
                        if (string.IsNullOrEmpty(c.Host)) { Log("skip (no hostpool): " + f); continue; }
                        if (targets.Count == 0)
                        {
                            optKiosk = c.OptKiosk;
                            optFullscreen = c.OptFullscreen;
                        }
                        Target t = new Target();
                        t.Kind = "spice";
                        t.Name = Path.GetFileNameWithoutExtension(f);
                        t.PveIni = f;
                        t.Vmid = c.AutoVmid;
                        t.Host = (t.Vmid > 0) ? ("VM " + t.Vmid) : c.Host;
                        targets.Add(t);
                    }
                    catch (Exception ex) { Log("skip " + f + ": " + ex.Message); }
                }
            }
            catch (Exception ex) { Log("scan targets error: " + ex.Message); }
            Log("targets found: " + targets.Count + " in " + tdir);
        }
        // ---------- 动作 / actions ----------
        void ConnectTo(Target t)
        {
            if (t.Kind == "spice") { ConnectSpice(t); return; }
            try
            {
                // 用 mstsc.exe /v:主机 /f 直接全屏连接.
                // 不写 .rdp 文件: Windows 打开 .rdp 会弹"正在打开远程桌面连接"安全确认, kiosk 下无人点它.
                // 需要免密时把密码写在 ini 第 4 列(cmdkey 会写入凭据管理器), 否则 RDP 自己弹登录框.
                if (t.Pass.Length > 0 && t.User.Length > 0)
                {
                    // 预存凭据, 让 RDP 免密登录 (凭据写入 Windows 凭据管理器)
                    RunHidden("cmdkey.exe", "/generic:TERMSRV/" + t.Host + " /user:" + t.User + " /pass:" + t.Pass);
                }

                lblStatus.Text = "正在连接：" + t.Name + " (" + t.Host + ") ...";
                Log("connect " + t.Name + " " + t.Host);
                Hide();
                Application.DoEvents();

                ProcessStartInfo psi = new ProcessStartInfo("mstsc.exe", "/v:" + t.Host + " /f");
                psi.UseShellExecute = false;
                Process p = Process.Start(psi);
                p.WaitForExit();
                int rc = p.ExitCode;

                Show();
                ApplyWindowMode();
                Activate();
                lblStatus.Text = "已断开：" + t.Name + "  （再次点击即可重连）";
                Log("disconnected " + t.Host + " rc=" + rc);
            }
            catch (Exception ex)
            {
                Show();
                ApplyWindowMode();
                Log("connect error: " + ex.Message);
                MessageBox.Show(
                    "无法启动远程桌面\r\n" + ex.Message,
                    "错误", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }

        static string SafeName(string s)
        {
            StringBuilder sb = new StringBuilder();
            foreach (char c in s)
            {
                if (char.IsLetterOrDigit(c) || c == '.' || c == '_' || c == '-') sb.Append(c);
                else sb.Append('_');
            }
            return sb.ToString();
        }

        // ---------- PVE SPICE mode ----------
        class PveCfg
        {
            public string Host;
            public int Port = 8006;
            public string User = "root";
            public string Backend = "pam";
            public string TokenName = "";
            public string TokenValue = "";
            public int AutoVmid = 0;
            public bool OptKiosk = true;
            public bool OptFullscreen = true;
            public bool OptViewerKiosk = false;
            public bool OptIniDebug = false;
            public Dictionary<string, string> Redirect = new Dictionary<string, string>();
            public Dictionary<string, string> Additional = new Dictionary<string, string>();
        }

        PveCfg LoadPve(string path)
        {
            PveCfg c = new PveCfg();
            string text = File.ReadAllText(path, Encoding.UTF8);
            string[] lines = text.Split('\n');
            string section = "";
            foreach (string raw in lines)
            {
                string line = raw.Trim();
                if (line.Length == 0 || line.StartsWith("#") || line.StartsWith(";")) continue;
                if (line.StartsWith("[")) { section = line; continue; }
                int eq = line.IndexOf('=');
                if (eq < 0) continue;
                string k = line.Substring(0, eq).Trim();
                string v = line.Substring(eq + 1).Trim();
                if (section == "[General]")
                {
                    string lv = v.ToLower();
                    bool b = (lv == "true" || lv == "1" || lv == "yes" || lv == "on");
                    if (k == "kiosk") c.OptKiosk = b;
                    else if (k == "fullscreen") c.OptFullscreen = b;
                    else if (k == "viewer_kiosk") c.OptViewerKiosk = b;
                    else if (k == "inidebug") c.OptIniDebug = b;
                }
                else if (section == "[Hosts.PVE]")
                {
                    if (k == "user") c.User = v;
                    else if (k == "auth_backend") c.Backend = v;
                    else if (k == "token_name") c.TokenName = v;
                    else if (k == "token_value") c.TokenValue = v;
                    else if (k == "auto_vmid") { int vm; if (int.TryParse(v, out vm)) c.AutoVmid = vm; }
                }
                else if (section == "[AdditionalParameters]")
                {
                    // 额外 .vv 参数（与 Linux SdmuDesk 同格式）: true/false -> 1/0
                    string lv = v.ToLower();
                    if (lv == "true" || lv == "yes" || lv == "on") v = "1";
                    else if (lv == "false" || lv == "no" || lv == "off") v = "0";
                    c.Additional[k.ToLower()] = v;
                }
                else if (section == "[SpiceProxyRedirect]")
                {
                    c.Redirect[k.ToLower()] = v;
                }
            }
            Match m = Regex.Match(text, "\"([0-9A-Za-z\\.\\-]+)\"\\s*:\\s*(\\d{2,5})");
            if (m.Success) { c.Host = m.Groups[1].Value; c.Port = int.Parse(m.Groups[2].Value); }
            return c;
        }

        string PveApi(string baseUrl, string auth, string path, bool post)
        {
            HttpWebRequest req = (HttpWebRequest)WebRequest.Create(baseUrl + path);
            req.Headers["Authorization"] = auth;
            req.Timeout = 15000;
            req.Method = post ? "POST" : "GET";
            if (post) { req.ContentType = "application/x-www-form-urlencoded"; req.ContentLength = 0; }
            using (HttpWebResponse resp = (HttpWebResponse)req.GetResponse())
            using (StreamReader sr = new StreamReader(resp.GetResponseStream(), Encoding.UTF8))
                return sr.ReadToEnd();
        }

        void ConnectSpice(Target t)
        {
            try
            {
                PveCfg cfg = null;
                if (File.Exists(t.PveIni)) cfg = LoadPve(t.PveIni);   // targets\*.ini 完整路径
                if (cfg == null || string.IsNullOrEmpty(cfg.Host))
                {
                    MessageBox.Show("找不到 PVE 配置或缺少 hostpool：" + t.PveIni, "错误", MessageBoxButtons.OK, MessageBoxIcon.Error);
                    return;
                }
                if (cfg.TokenName.Length == 0 || cfg.TokenValue.Length == 0)
                {
                    MessageBox.Show("PVE 配置不完整(hostpool/token)：" + t.PveIni, "错误", MessageBoxButtons.OK, MessageBoxIcon.Error);
                    return;
                }
                string baseUrl = "https://" + cfg.Host + ":" + cfg.Port;
                string auth = "PVEAPIToken=" + cfg.User + "@" + cfg.Backend + "!" + cfg.TokenName + "=" + cfg.TokenValue;
                ServicePointManager.ServerCertificateValidationCallback = delegate(object s, X509Certificate cert, X509Chain chain, SslPolicyErrors errs) { return true; };

                lblStatus.Text = "正在连接 PVE：" + cfg.Host + " ...";
                Application.DoEvents();

                JavaScriptSerializer js = new JavaScriptSerializer();
                Dictionary<string, object> nodesResp = (Dictionary<string, object>)js.DeserializeObject(PveApi(baseUrl, auth, "/api2/json/nodes", false));
                object[] nodes = (object[])nodesResp["data"];
                string nodeName = null;
                foreach (object o in nodes)
                {
                    string nn = Convert.ToString(((Dictionary<string, object>)o)["node"]);
                    try
                    {
                        Dictionary<string, object> q = (Dictionary<string, object>)js.DeserializeObject(PveApi(baseUrl, auth, "/api2/json/nodes/" + Uri.EscapeDataString(nn) + "/qemu", false));
                        foreach (object vmo in (object[])q["data"])
                        {
                            object id = ((Dictionary<string, object>)vmo)["vmid"];
                            if (Convert.ToInt32(id) == t.Vmid) { nodeName = nn; break; }
                        }
                    }
                    catch { }
                    if (nodeName != null) break;
                }
                if (nodeName == null)
                {
                    MessageBox.Show("PVE 上找不到 VMID " + t.Vmid, "错误", MessageBoxButtons.OK, MessageBoxIcon.Error);
                    return;
                }
                Dictionary<string, object> sp = (Dictionary<string, object>)js.DeserializeObject(
                    PveApi(baseUrl, auth, "/api2/json/nodes/" + Uri.EscapeDataString(nodeName) + "/qemu/" + t.Vmid + "/spiceproxy", true));
                Dictionary<string, object> data = (Dictionary<string, object>)sp["data"];

                // .vv 键值: 先放 PVE spiceproxy 返回的键, 再合并 targets ini [AdditionalParameters]
                // (disable-effects / color-depth / enable-usbredir 等, 与 Linux SdmuDesk 同格式)
                Dictionary<string, string> vvKeys = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                foreach (KeyValuePair<string, object> kv in data)
                {
                    string k = kv.Key;
                    string v = Convert.ToString(kv.Value);
                    if (k == "proxy") v = RewriteProxy(v, cfg);
                    vvKeys[k] = v;
                }
                // 默认不做 USB 重定向: Windows 上 libusb 打不开设备会弹“USB 重新定向错误 ... -12”;
                // 键盘鼠标走 SPICE 输入通道, 不依赖 USB 重定向。ini [AdditionalParameters] 可覆盖。
                if (!vvKeys.ContainsKey("enable-usbredir")) vvKeys["enable-usbredir"] = "0";
                foreach (KeyValuePair<string, string> kv in cfg.Additional) vvKeys[kv.Key] = kv.Value;
                StringBuilder sb = new StringBuilder();
                sb.AppendLine("[virt-viewer]");
                sb.AppendLine("type=spice");
                foreach (KeyValuePair<string, string> kv in vvKeys) sb.AppendLine(kv.Key + "=" + kv.Value);
                string vv = Path.Combine(Path.GetTempPath(), "sdmudesk_" + t.Vmid + "_" + Guid.NewGuid().ToString("N") + ".vv");
                try
                {
                    File.WriteAllText(vv, sb.ToString(), new UTF8Encoding(false));
                    if (cfg.OptIniDebug) MessageBox.Show("SPICE 连接参数 (" + vv + "):\r\n\r\n" + sb.ToString(), "调试信息", MessageBoxButtons.OK, MessageBoxIcon.Information);

                    string rv = EnsureRemoteViewer();
                    if (rv == null)
                    {
                        MessageBox.Show("未找到 remote-viewer.exe\r\n请安装 virt-viewer for Windows，或把 remote-viewer.exe 放到本目录",
                            "错误", MessageBoxButtons.OK, MessageBoxIcon.Error);
                        return;
                    }
                    lblStatus.Text = "正在连接：" + t.Name + " (VM " + t.Vmid + ") ...";
                    Log("spice connect " + t.Name + " vmid=" + t.Vmid + " node=" + nodeName);
                    Hide();
                    Application.DoEvents();
                    string rvMode = cfg.OptViewerKiosk ? "--kiosk --kiosk-quit on-disconnect" : "--full-screen";   // viewer_kiosk=True 无菜单且断开自动退出; False 顶部菜单可断开
                    using (Process p = Process.Start(new ProcessStartInfo(rv, rvMode + " \"" + vv + "\"")))
                    {
                        p.WaitForExit();
                        Log("spice disconnected vmid=" + t.Vmid + " rc=" + p.ExitCode);
                    }
                    Show();
                    ApplyWindowMode();
                    Activate();
                    lblStatus.Text = "已断开：" + t.Name + "  （再次点击即可重连）";
                }
                finally
                {
                    try { if (File.Exists(vv)) File.Delete(vv); } catch { }
                }
            }
            catch (Exception ex)
            {
                Show();
                ApplyWindowMode();
                Log("spice error: " + ex.Message);
                MessageBox.Show("SPICE 连接失败\r\n" + ex.Message, "错误", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }

        string RewriteProxy(string proxyVal, PveCfg cfg)
        {
            string v = (proxyVal ?? "").Trim();
            bool http = v.StartsWith("http://", StringComparison.OrdinalIgnoreCase);
            if (http) v = v.Substring(7);
            string bare = v.TrimEnd('/');
            string key = bare.ToLower();
            string mapped;
            if (cfg.Redirect.TryGetValue(key, out mapped))
            {
                return (http ? "http://" : "") + mapped;
            }
            int colon = bare.IndexOf(':');
            string host = colon >= 0 ? bare.Substring(0, colon) : bare;
            int port = 3128;
            if (colon >= 0)
            {
                int p;
                if (int.TryParse(bare.Substring(colon + 1), out p) && p > 0) port = p;
            }
            IPAddress ip;
            if (!IPAddress.TryParse(host, out ip) && !string.IsNullOrEmpty(cfg.Host))
            {
                return "http://" + cfg.Host + ":" + port;
            }
            return proxyVal;
        }

        string FindRemoteViewer()
        {
            string p = FindInPath("remote-viewer.exe");
            if (p != null) return p;
            string[] roots = new string[] {
                Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles),
                (Environment.GetEnvironmentVariable("ProgramFiles(x86)") ?? "")
            };
            foreach (string root in roots)
            {
                if (root.Length == 0) continue;
                try
                {
                    foreach (string dir in Directory.GetDirectories(root, "VirtViewer*"))
                    {
                        string exe = Path.Combine(Path.Combine(dir, "bin"), "remote-viewer.exe");
                        if (File.Exists(exe)) return exe;
                    }
                }
                catch { }
            }
            string local = Path.Combine(baseDir, "remote-viewer.exe");
            if (File.Exists(local)) return local;
            // 本地解包目录 (程序首次运行 msiexec /a 解出的 VirtViewer*) / local extracted copies
            foreach (string root in new string[] { Path.Combine(baseDir, "rv"), baseDir })
            {
                if (!Directory.Exists(root)) continue;
                try
                {
                    foreach (string dir in Directory.GetDirectories(root, "VirtViewer*"))
                    {
                        string exe = Path.Combine(Path.Combine(dir, "bin"), "remote-viewer.exe");
                        if (File.Exists(exe)) return exe;
                    }
                }
                catch { }
            }
            return null;
        }

        // 找不到 remote-viewer 时: 用随包的 virt-viewer MSI 做一次行政解包(msiexec /a, 不需要管理员)
        string EnsureRemoteViewer()
        {
            string rv = FindRemoteViewer();
            if (rv != null) return rv;
            string[] names = new string[] { "virt-viewer-x86-11.0-1.0.msi", "virt-viewer-x64-11.0-1.0.msi" };
            string prefer = (IntPtr.Size == 8) ? names[1] : names[0];
            string other = (IntPtr.Size == 8) ? names[0] : names[1];
            string msi = null;
            foreach (string n in new string[] { prefer, other })
            {
                string c = Path.Combine(baseDir, n);
                if (File.Exists(c)) { msi = c; break; }
            }
            if (msi == null) return null;
            string target = Path.Combine(baseDir, "rv");
            try { Directory.CreateDirectory(target); }
            catch (Exception ex) { Log("mkdir rv failed: " + ex.Message); return null; }
            lblStatus.Text = "首次运行：正在解压 SPICE 客户端（约 1 分钟，只需一次）...";
            Application.DoEvents();
            try
            {
                ProcessStartInfo psi = new ProcessStartInfo("msiexec.exe",
                    "/a \"" + msi + "\" /qn TARGETDIR=\"" + target + "\"");
                psi.UseShellExecute = true;   // msiexec 需经 ShellExecute(否则 1601)
                psi.WindowStyle = ProcessWindowStyle.Hidden;
                Process mp = Process.Start(psi);
                mp.WaitForExit();
                Log("msiexec /a " + Path.GetFileName(msi) + " rc=" + mp.ExitCode);
            }
            catch (Exception ex) { Log("msiexec /a failed: " + ex.Message); return null; }
            return FindRemoteViewer();
        }

        string FindInPath(string exeName)
        {
            try
            {
                string path = Environment.GetEnvironmentVariable("PATH") ?? "";
                foreach (string d in path.Split(';'))
                {
                    if (d.Trim().Length == 0) continue;
                    try
                    {
                        string f = Path.Combine(d.Trim(), exeName);
                        if (File.Exists(f)) return f;
                    }
                    catch { }
                }
            }
            catch { }
            return null;
        }
        void RunHidden(string exe, string args)
        {
            try
            {
                ProcessStartInfo psi = new ProcessStartInfo(exe, args);
                psi.CreateNoWindow = true;
                psi.UseShellExecute = false;
                psi.WindowStyle = ProcessWindowStyle.Hidden;
                Process p = Process.Start(psi);
                p.WaitForExit(5000);
            }
            catch (Exception ex) { Log("runhidden error: " + ex.Message); }
        }

        void Shutdown()
        {
            DialogResult r = MessageBox.Show(
                "确定关闭这台瘦客户机吗？",
                "关闭电脑", MessageBoxButtons.YesNo, MessageBoxIcon.Warning);
            if (r != DialogResult.Yes) return;
            Log("shutdown requested");
            try { Process.Start("shutdown.exe", "/s /t 0 /f"); }
            catch (Exception ex) { Log("shutdown error: " + ex.Message); }
        }

        void ExitKiosk()
        {
            DialogResult r = MessageBox.Show(
                "退出本程序？",
                "退出", MessageBoxButtons.YesNo, MessageBoxIcon.Question);
            if (r == DialogResult.Yes)
            {
                Log("exit requested");
                Application.Exit();
            }
        }

        void OnKeyDown(object sender, KeyEventArgs e)
        {
            if (e.KeyCode == Keys.F5)
            {
                LoadTargets();
                RenderTargets();
                lblStatus.Text = "配置已重新加载";
                e.Handled = true;
            }
            else if (e.Control && e.Alt && e.KeyCode == Keys.Q)
            {
                ExitKiosk();
                e.Handled = true;
            }
        }

        void Log(string msg)
        {
            try
            {
                File.AppendAllText(logPath, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + " " + msg + "\r\n", Encoding.UTF8);
            }
            catch { }
        }
    }
}
