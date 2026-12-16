using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace FunStudioTool
{
    public class ToolsPage : UserControl
    {
        readonly TextBox txtOut = new TextBox { Dock = DockStyle.Fill, Multiline = true, ReadOnly = true, ScrollBars = ScrollBars.Both, WordWrap = false, Font = Theme.Mono, BackColor = Color.White, BorderStyle = BorderStyle.None };
        readonly TextBox txtBe = new TextBox { Width = 300, Font = Theme.Font };
        readonly TextBox txtDeploy = new TextBox { Width = 300, Font = Theme.Font };
        readonly TextBox txtExpected = new TextBox { Width = 300, Font = Theme.Font };
        readonly Label lblInfo = new Label { AutoSize = true, Font = Theme.Small, ForeColor = Theme.Muted, Margin = new Padding(0, 8, 0, 0) };
        readonly Button btnCam = Theme.Btn("Chạy lại cam", Theme.Accent, 180);
        readonly Button btnIis = Theme.Btn("IIS reset", Theme.Blue, 180);
        readonly Button btnEvent = Theme.Btn("", null, 240);
        readonly Button btnApi = Theme.Btn("Sửa ApiUrl", Theme.Accent, 180);
        readonly Label lblApi = new Label { Font = Theme.Small, Width = 360, Height = 40 };

        void PaintApi()
        {
            var cur = Cfg.BeApiUrl == "" ? "(không đọc được)" : Cfg.BeApiUrl;
            lblApi.Text = Cfg.ApiUrlWrong ? $"⚠ BE đang trỏ {cur}\r\nĐúng là {Cfg.ExpectedApiUrl}" : $"✓ BE đang trỏ {cur} (đúng)";
            lblApi.ForeColor = Cfg.ApiUrlWrong ? Theme.Red : Theme.Green;
        }

        void PaintEvent()
        {
            btnEvent.Text = Cfg.EventMode ? "●  Sự kiện: ĐANG BẬT" : "○  Sự kiện: ĐANG TẮT";
            btnEvent.BackColor = Cfg.EventMode ? Theme.Green : Color.FromArgb(232, 234, 240);
            btnEvent.ForeColor = Cfg.EventMode ? Color.White : Theme.Text;
            btnEvent.FlatAppearance.MouseOverBackColor = Cfg.EventMode ? ControlPaint.Dark(Theme.Green, 0.05f) : Color.FromArgb(222, 225, 233);
        }
        public Action<string> Status = s => { };
        public Action Reloaded = () => { };

        public ToolsPage()
        {
            BackColor = Theme.Bg; Padding = new Padding(24, 20, 24, 20); Font = Theme.Font;
            var header = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 70, FlowDirection = FlowDirection.TopDown, WrapContents = false };
            header.Controls.Add(Theme.Title("Công cụ", Theme.H1));
            header.Controls.Add(Theme.Hint("Chạy lại máy ảnh và khởi động lại IIS khi BE / cam bị treo."));

            var left = new FlowLayoutPanel { Dock = DockStyle.Left, Width = 420, FlowDirection = FlowDirection.TopDown, WrapContents = false, AutoScroll = true, Padding = new Padding(0, 6, 14, 0) };

            var camCard = new Card { Width = 400, Height = 160, Margin = new Padding(0, 0, 0, 14) };
            var camFlow = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.TopDown, WrapContents = false, BackColor = Theme.Card };
            camFlow.Controls.Add(Theme.Title("Máy ảnh"));
            camFlow.Controls.Add(new Label { Text = "Cam treo / không chụp được: đóng phiên cam, dừng BE máy ảnh, rút-cắm lại USB, bật lại rồi kiểm tra BE thấy cam.", Font = Theme.Small, ForeColor = Theme.Muted, Width = 360, Height = 40 });
            camFlow.Controls.Add(btnCam);
            camCard.Controls.Add(camFlow);

            var iisCard = new Card { Width = 400, Height = 160, Margin = new Padding(0, 0, 0, 14) };
            var iisFlow = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.TopDown, WrapContents = false, BackColor = Theme.Card };
            iisFlow.Controls.Add(Theme.Title("IIS"));
            iisFlow.Controls.Add(new Label { Text = "Khởi động lại toàn bộ BE (ảnh + máy ảnh). Khách đang chụp / in sẽ bị ngắt.", Font = Theme.Small, ForeColor = Theme.Muted, Width = 360, Height = 40 });
            iisFlow.Controls.Add(btnIis);
            iisCard.Controls.Add(iisFlow);

            var setCard = new Card { Width = 400, Height = 380, Margin = new Padding(0, 0, 0, 14) };
            var setFlow = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.TopDown, WrapContents = false, BackColor = Theme.Card };
            setFlow.Controls.Add(Theme.Title("Cài đặt"));
            setFlow.Controls.Add(Theme.Hint("Địa chỉ BE")); setFlow.Controls.Add(txtBe);
            setFlow.Controls.Add(Theme.Hint("Thư mục BE (có Web.config)")); setFlow.Controls.Add(txtDeploy);
            setFlow.Controls.Add(Theme.Hint("ApiUrl Admin đúng")); setFlow.Controls.Add(txtExpected);
            var btnSave = Theme.Btn("Lưu && đọc lại", Theme.Text, 160); btnSave.Margin = new Padding(0, 10, 0, 0);
            setFlow.Controls.Add(btnSave);
            setFlow.Controls.Add(lblInfo);
            setCard.Controls.Add(setFlow);

            var logRow = new FlowLayoutPanel { AutoSize = true, WrapContents = false, Margin = new Padding(0) };
            var btnLog = Theme.Btn("Mở log tool"); var btnBeLog = Theme.Btn("Mở log BE");
            logRow.Controls.Add(btnLog); logRow.Controls.Add(btnBeLog);

            var evCard = new Card { Width = 400, Height = 160, Margin = new Padding(0, 0, 0, 14) };
            var evFlow = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.TopDown, WrapContents = false, BackColor = Theme.Card };
            evFlow.Controls.Add(Theme.Title("Sự kiện"));
            evFlow.Controls.Add(new Label { Text = "TẮT: mở app phải nhập mật khẩu.  BẬT: mở app không cần nhập mật khẩu.", Font = Theme.Small, ForeColor = Theme.Muted, Width = 360, Height = 40 });
            btnEvent.TabStop = false;
            btnEvent.Click += (s, e) =>
            {
                if (!Cfg.EventMode && MessageBox.Show(this, "Bật chế độ Sự kiện?\r\n\r\nLần sau mở app sẽ KHÔNG cần nhập mật khẩu.", "Sự kiện", MessageBoxButtons.YesNo, MessageBoxIcon.Question, MessageBoxDefaultButton.Button2) != DialogResult.Yes) return;
                Cfg.EventMode = !Cfg.EventMode; Cfg.Save(); PaintEvent(); Status(Cfg.EventMode ? "Đã BẬT chế độ Sự kiện: mở app không cần mật khẩu." : "Đã TẮT chế độ Sự kiện: mở app phải nhập mật khẩu.");
            };
            evFlow.Controls.Add(btnEvent);
            evCard.Controls.Add(evFlow);
            PaintEvent();

            var apiCard = new Card { Width = 400, Height = 160, Margin = new Padding(0, 0, 0, 14) };
            var apiFlow = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.TopDown, WrapContents = false, BackColor = Theme.Card };
            apiFlow.Controls.Add(Theme.Title("ApiUrl Admin"));
            apiFlow.Controls.Add(lblApi);
            apiFlow.Controls.Add(btnApi);
            apiCard.Controls.Add(apiFlow);
            btnApi.Click += async (s, e) => await ApiUrlAsync();
            PaintApi();

            left.Controls.AddRange(new Control[] { evCard, apiCard, camCard, iisCard, logRow }); // Cài đặt ẩn: lưu trong registry HKCU\Software\Funstudio\InAnhFunstudio

            var outCard = new Card { Dock = DockStyle.Fill, Padding = new Padding(14) };
            outCard.Controls.Add(txtOut);
            outCard.Controls.Add(new Label { Text = "Kết quả", Font = Theme.H2, Dock = DockStyle.Top, Height = 32 });
            var wrap = new Panel { Dock = DockStyle.Fill, Padding = new Padding(0, 6, 0, 0) };
            wrap.Controls.Add(outCard);

            Controls.Add(wrap);
            Controls.Add(left);
            Controls.Add(header);

            btnCam.Click += async (s, e) => await CameraAsync();
            btnIis.Click += async (s, e) => await IisAsync();
            btnSave.Click += (s, e) =>
            {
                Cfg.BeUrl = txtBe.Text.Trim(); Cfg.DeployDir = txtDeploy.Text.Trim(); Cfg.ExpectedApiUrl = txtExpected.Text.Trim();
                Cfg.Save(); Cfg.Load(); Db.Init(); Fill(); Reloaded();
                Status("Đã lưu cài đặt.");
            };
            btnLog.Click += (s, e) => OpenPath(Path.Combine(Cfg.LogDir, "process-api.log"));
            btnBeLog.Click += (s, e) => OpenPath(@"C:\log\FunStudio");
            Fill();
        }

        static void OpenPath(string p)
        {
            if (File.Exists(p) || Directory.Exists(p)) Process.Start("explorer.exe", "\"" + p + "\"");
            else MessageBox.Show("Không thấy " + p, "Mở");
        }

        public void Fill()
        {
            txtBe.Text = Cfg.BeUrl; txtDeploy.Text = Cfg.DeployDir; txtExpected.Text = Cfg.ExpectedApiUrl;
            lblInfo.Text = $"Ảnh: {Cfg.FolderImage}\r\nDB: {Cfg.DbPath}\r\nDB: {(Db.Ready ? "đọc được" : "LỖI - " + Db.Error)}\r\nApiUrl BE: {(Cfg.BeApiUrl == "" ? "(không đọc được)" : Cfg.BeApiUrl)}{(Cfg.ApiUrlWrong ? "  ⚠ SAI" : "")}" +
                           (Cfg.LoadNote != "" ? "\r\n" + Cfg.LoadNote : "");
            lblInfo.MaximumSize = new Size(360, 0);
        }

        void Out(string text) => txtOut.AppendText(text.Replace("\n", "\r\n").Replace("\r\r\n", "\r\n") + "\r\n");

        async Task RunElevated(string title, string script)
        {
            btnCam.Enabled = btnIis.Enabled = false;
            Out($"===== {title} {DateTime.Now:HH:mm:ss} =====");
            Status($"{title}: chờ xác nhận quyền admin (UAC)...");
            var r = await Task.Run(() => Elevated.Run(script));
            Out(r.Output);
            Log.Api($"{title}: {r.Output.Replace("\r\n", " | ")}");
            btnCam.Enabled = btnIis.Enabled = true;
            Status(r.Ran ? $"{title}: xong sau {r.Seconds}s." : $"{title}: không chạy được.");
            var last = r.Output.Split('\n').Select(l => l.Trim()).Where(l => l.StartsWith("=>")).LastOrDefault();
            if (last != null) MessageBox.Show(this, last.TrimStart('=', '>', ' '), title, MessageBoxButtons.OK, last.Contains("THANH CONG") ? MessageBoxIcon.Information : MessageBoxIcon.Warning);
        }

        async Task CameraAsync()
        {
            if (MessageBox.Show(this, $"Chạy lại máy ảnh?\r\n\r\n- Dừng app pool {Cfg.CameraAppPool} (BE máy ảnh, cổng {Cfg.CameraPort}) và các tiến trình EOS/Canon\r\n- Tắt rồi bật lại USB máy ảnh Canon\r\n- Bật lại app pool và kiểm tra BE thấy cam\r\n\r\nKhách đang chụp sẽ bị ngắt. Cần quyền admin (hiện hộp UAC).", "Chạy lại cam", MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2) != DialogResult.Yes) return;
            await RunElevated("Chạy lại cam", Elevated.Camera());
        }

        async Task ApiUrlAsync()
        {
            Cfg.Load(); PaintApi();
            if (!Cfg.ApiUrlWrong && MessageBox.Show(this, $"BE đã trỏ đúng {Cfg.BeApiUrl}.\r\nVẫn chạy kiểm tra / sửa lại?", "Sửa ApiUrl", MessageBoxButtons.YesNo, MessageBoxIcon.Question, MessageBoxDefaultButton.Button2) != DialogResult.Yes) return;
            if (Cfg.ApiUrlWrong && MessageBox.Show(this, $"Sửa ApiUrl của BE?\r\n\r\nĐang là: {Cfg.BeApiUrl}\r\nSửa thành: {Cfg.ExpectedApiUrl}\r\n\r\n- Ghi vào {Path.Combine(Cfg.DeployDir, "Web.config")} (lưu bản sao file cũ cạnh nó)\r\n- Nếu máy có biến môi trường ApiUrl sai thì sửa luôn và chạy iisreset\r\n\r\nBE khởi động lại vài giây, khách đang chụp / in có thể bị ngắt. Cần quyền admin (hiện hộp UAC).", "Sửa ApiUrl", MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2) != DialogResult.Yes) return;
            btnApi.Enabled = false;
            await RunElevated("Sửa ApiUrl", Elevated.ApiUrl(Cfg.DeployDir, Cfg.ExpectedApiUrl));
            btnApi.Enabled = true;
            Cfg.Load(); Fill(); PaintApi(); Reloaded();
        }

        async Task IisAsync()
        {
            if (MessageBox.Show(this, "Chạy iisreset?\r\n\r\nTất cả website IIS (BE ảnh, BE máy ảnh...) dừng vài giây rồi chạy lại. Khách đang chụp / in sẽ bị ngắt. Cần quyền admin (hiện hộp UAC).", "IIS reset", MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2) != DialogResult.Yes) return;
            await RunElevated("IIS reset", "iisreset /restart");
            foreach (var url in new[] { Cfg.BeUrl, "http://localhost:" + Cfg.CameraPort })
            {
                var res = await Task.Run(() =>
                {
                    try { var req = System.Net.WebRequest.Create(url); req.Timeout = 60000; using (var r = (System.Net.HttpWebResponse)req.GetResponse()) return ((int)r.StatusCode).ToString(); }
                    catch (System.Net.WebException ex) when (ex.Response is System.Net.HttpWebResponse hr) { return ((int)hr.StatusCode).ToString() + " (BE đã chạy)"; }
                    catch (Exception ex) { return ex.Message; }
                });
                Out($"  {url} -> {res}");
            }
        }
    }

    public class MainForm : Form
    {
        readonly Panel content = new Panel { Dock = DockStyle.Fill, BackColor = Theme.Bg };
        readonly PrintPage printPage = new PrintPage { Dock = DockStyle.Fill, Visible = false };
        readonly TxPrintPage txPrintPage = new TxPrintPage { Dock = DockStyle.Fill };
        bool externalPrint, txPrintLoaded;
        readonly TxPage txPage = new TxPage { Dock = DockStyle.Fill };
        readonly ToolsPage toolsPage = new ToolsPage { Dock = DockStyle.Fill };
        readonly Label lblStatus = new Label { Dock = DockStyle.Fill, TextAlign = ContentAlignment.MiddleLeft, Font = Theme.Small, ForeColor = Theme.Muted, Padding = new Padding(16, 0, 0, 0) };
        readonly Label lblDb = new Label { Dock = DockStyle.Bottom, Height = 64, Font = Theme.Small, ForeColor = Color.FromArgb(150, 156, 175), Padding = new Padding(20, 0, 10, 10) };
        readonly Button[] nav;
        bool txLoaded;

        public MainForm()
        {
            SuspendLayout();
            AutoScaleDimensions = new SizeF(96F, 96F);
            AutoScaleMode = AutoScaleMode.Dpi;
            Text = "Viett Anh Tools";
            Font = Theme.Font; BackColor = Theme.Bg;
            ClientSize = new Size(1360, 820); MinimumSize = new Size(1100, 680);
            StartPosition = FormStartPosition.CenterScreen;
            KeyPreview = true;
            try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }

            var side = new Panel { Dock = DockStyle.Left, Width = 230, BackColor = Theme.Side };
            var logo = new Panel { Dock = DockStyle.Top, Height = 124, BackColor = Theme.Side };
            var logoPic = new PictureBox { Location = new Point(20, 20), Size = new Size(84, 58), SizeMode = PictureBoxSizeMode.Zoom, BackColor = Theme.Side };
            try { using (var st = typeof(MainForm).Assembly.GetManifestResourceStream("logo.png")) if (st != null) logoPic.Image = Image.FromStream(st); } catch { }
            var logoText = new Label { Location = new Point(18, 84), AutoSize = true, Text = "Funstudio Tools", Font = new Font("Segoe UI Semibold", 15f), ForeColor = Color.White, BackColor = Theme.Side };
            logo.Controls.Add(logoPic); logo.Controls.Add(logoText);
            var sub = new Label { Dock = DockStyle.Top, Height = 40, Text = "Tool in ảnh · đẩy giao dịch", Font = Theme.Small, ForeColor = Color.FromArgb(150, 156, 175), Padding = new Padding(22, 0, 0, 0) };
            var accentBar = new Panel { Dock = DockStyle.Top, Height = 3, BackColor = Theme.Accent };
            nav = new[] { NavButton("🖨   In ảnh"), NavButton("⇪   Đẩy lại giao dịch"), NavButton("⚙   Công cụ") };
            var navPanel = new Panel { Dock = DockStyle.Top, Height = 3 * 52 + 20, Padding = new Padding(12, 16, 12, 0), BackColor = Theme.Side };
            for (int i = nav.Length - 1; i >= 0; i--) navPanel.Controls.Add(nav[i]);
            side.Controls.Add(navPanel);
            side.Controls.Add(sub);
            side.Controls.Add(logo);
            side.Controls.Add(lblDb);

            var statusBar = new Panel { Dock = DockStyle.Bottom, Height = 30, BackColor = Color.White };
            statusBar.Controls.Add(lblStatus);
            statusBar.Paint += (s, e) => e.Graphics.DrawLine(new Pen(Theme.Border), 0, 0, statusBar.Width, 0);

            content.Controls.Add(printPage); content.Controls.Add(txPrintPage); content.Controls.Add(txPage); content.Controls.Add(toolsPage);
            Controls.Add(content);
            Controls.Add(statusBar);
            Controls.Add(side);
            _ = accentBar;

            Action<string> status = s => { if (IsHandleCreated) BeginInvoke((Action)(() => lblStatus.Text = s)); else lblStatus.Text = s; };
            printPage.Status = status; txPrintPage.Status = status; txPage.Status = status;
            txPrintPage.External = () => { externalPrint = true; ShowPage(0); };
            printPage.Back = () => { externalPrint = false; ShowPage(0); }; toolsPage.Status = status;
            toolsPage.Reloaded = () => { UpdateSideInfo(); txPage.UpdateBanner(); if (txPage.Visible) _ = txPage.LoadAsync(); };
            for (int i = 0; i < nav.Length; i++) { int k = i; nav[i].Click += (s, e) => ShowPage(k); }
            ResumeLayout(false);
            PerformLayout();
            ShowPage(0);
            UpdateSideInfo();
            lblStatus.Text = Db.Ready ? "Sẵn sàng" : "Chưa đọc được DB: " + Db.Error;
        }

        Button NavButton(string text)
        {
            var b = new Button
            {
                Text = text, Dock = DockStyle.Top, Height = 48, FlatStyle = FlatStyle.Flat, ForeColor = Color.FromArgb(200, 205, 220), BackColor = Theme.Side,
                Font = new Font("Segoe UI Semibold", 11f), TextAlign = ContentAlignment.MiddleLeft, Padding = new Padding(12, 0, 0, 0), Cursor = Cursors.Hand, UseVisualStyleBackColor = false
            };
            b.FlatAppearance.BorderSize = 0; b.FlatAppearance.MouseOverBackColor = Theme.SideHover; b.FlatAppearance.MouseDownBackColor = Theme.SideHover;
            return b;
        }

        public PrintPage PrintPageForTest => printPage;
        public void ShowPageForTest(int page) { externalPrint = page < 0; ShowPage(Math.Max(0, page)); }
        void ShowPage(int page)
        {
            printPage.Visible = page == 0 && externalPrint; txPrintPage.Visible = page == 0 && !externalPrint; txPage.Visible = page == 1; toolsPage.Visible = page == 2;
            for (int i = 0; i < nav.Length; i++)
            {
                nav[i].BackColor = i == page ? Theme.Accent : Theme.Side;
                nav[i].ForeColor = i == page ? Color.White : Color.FromArgb(200, 205, 220);
                nav[i].FlatAppearance.MouseOverBackColor = i == page ? Theme.Accent : Theme.SideHover;
            }
            if (page == 1 && !txLoaded) { txLoaded = true; BeginInvoke((Action)(async () => await txPage.LoadAsync())); }
            if (page == 2) toolsPage.Fill();
            if (page == 0 && !externalPrint && !txPrintLoaded) { txPrintLoaded = true; Later(async () => await txPrintPage.LoadAsync()); }
        }

        void Later(Action a) { if (IsHandleCreated) BeginInvoke(a); else Shown += (s, e) => BeginInvoke(a); }

        void UpdateSideInfo()
        {
            lblDb.Text = $"BE: {Cfg.BeUrl.Replace("http://", "")}\r\nDB: {(Db.Ready ? "● đọc được" : "● lỗi")}" + (Cfg.ApiUrlWrong ? "\r\n⚠ ApiUrl BE sai" : "");
            lblDb.ForeColor = Db.Ready && !Cfg.ApiUrlWrong ? Color.FromArgb(150, 156, 175) : Color.FromArgb(252, 165, 165);
        }

        protected override bool ProcessCmdKey(ref Message msg, Keys keyData)
        {
            if (keyData == (Keys.Control | Keys.V) && printPage.Visible && externalPrint && !(ActiveControl is TextBoxBase) && !(ActiveControl is NumericUpDown))
            {
                printPage.Paste();
                return true;
            }
            return base.ProcessCmdKey(ref msg, keyData);
        }
    }

    static class Program
    {
        // Kiểm thử: chụp giao diện từng trang ra PNG (FunStudioTool.exe --snap thư_mục [ảnh mẫu...])
        static void Snap(string dir, string[] images)
        {
            var f = new MainForm();
            f.Shown += async (s, e) =>
            {
                if (images.Length > 0) f.PrintPageForTest.AddFiles(images, 0);
                for (int page = -1; page < 3; page++)
                {
                    f.ShowPageForTest(page);
                    await System.Threading.Tasks.Task.Delay(page >= 0 && page <= 1 ? 4000 : 1500);
                    using (var bmp = new Bitmap(f.Width, f.Height)) { f.DrawToBitmap(bmp, new Rectangle(0, 0, f.Width, f.Height)); bmp.Save(System.IO.Path.Combine(dir, page < 0 ? "page0-ext.png" : "page" + page + ".png")); }
                }
                f.Close();
            };
            Application.Run(f);
        }

        [STAThread]
        static void Main(string[] args)
        {
            System.Net.ServicePointManager.SecurityProtocol = System.Net.SecurityProtocolType.Tls12;
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.ThreadException += (s, e) => MessageBox.Show(e.Exception.Message + "\r\n\r\n" + e.Exception.StackTrace, "Lỗi", MessageBoxButtons.OK, MessageBoxIcon.Error);
            Cfg.Load();
            Db.Init();
            if (args.Length >= 3 && args[0] == "--json") { args[1] = V.Str(Db.One("SELECT Id FROM Transactions WHERE Id LIKE @x ORDER BY RecordAt DESC LIMIT 1", "@x", args[1] + "%")?["Id"]); var b = Tx.Build(args[1], "ProcessVideo"); var bi = Tx.Build(args[1], "ProcessImage"); System.IO.File.WriteAllText(args[2], Json.Pretty(b.Json) + "\r\n---- notes\r\n" + string.Join("\r\n", b.Notes) + "\r\n---- processimage\r\n" + Json.Pretty(bi.Json) + "\r\n---- print\r\n" + Json.Pretty(Tx.PrintBody(args[1], 2).Json)); return; }
            if (args.Length >= 2 && args[0] == "--elevtest") { var r = Elevated.Run("Write-Host \"64bit=$([Environment]::Is64BitProcess)\"; Import-Module WebAdministration; Write-Host \"webadmin=$([bool](Get-Module WebAdministration))\"", false); System.IO.File.WriteAllText(args[1], r.Ran + "\r\n" + r.Output); return; }
            if (args.Length >= 3 && args[0] == "--fill")
            {
                Cfg.DbPath = args[1]; Db.Init();
                var sb = new System.Text.StringBuilder();
                var rows = Db.Query("SELECT Id FROM Transactions t WHERE 1=1" + Tx.MissingDataWhere() + " ORDER BY rowid");
                sb.AppendLine("Thieu du lieu: " + rows.Count);
                foreach (var r in rows) { var pl = Tx.PlanFill(V.Str(r["Id"])); if (pl == null) continue; sb.AppendLine(pl.Text); if (args.Length > 3 && args[3] == "apply") sb.AppendLine("  apply=" + Tx.ApplyFill(pl)); }
                System.IO.File.WriteAllText(args[2], sb.ToString()); return;
            }
            if (args.Length >= 2 && args[0] == "--check")
            {
                var sb = new System.Text.StringBuilder();
                var dups = Tx.DuplicateCodes();
                sb.AppendLine("Ma trung: " + dups.Count + "  " + string.Join(", ", dups.Take(10)));
                foreach (var code in dups.Take(5)) foreach (var r in Db.Query("SELECT Id, Code, Status, RecordAt FROM Transactions WHERE Code = @c ORDER BY RecordAt", "@c", code))
                { var full = Tx.GetRow(V.Str(r["Id"])); sb.AppendLine($"  {r["Code"]} {r["Id"]} st={r["Status"]} {r["RecordAt"]} doiMa={Tx.ShouldRenameCode(full, out _)} -> {Tx.NewCode(V.Str(r["Code"]))}"); }
                var cd = Db.Query("SELECT * FROM Transactions WHERE CaptureMode = 1 ORDER BY RecordAt DESC LIMIT 2000");
                var miss = cd.Where(r => Tx.Video(r).Missing).ToList();
                sb.AppendLine($"Dem nguoc: {cd.Count}, thieu mp4: {miss.Count}, gen lai duoc: {miss.Count(r => Tx.Video(r).CanRegen)}");
                foreach (var r in miss.Take(5)) { var v = Tx.Video(r); sb.AppendLine($"  {r["Code"]} st={r["Status"]} avi={v.Avis.Count} thieuAvi={v.MissingAvi.Count} -> {Tx.Diagnose(V.Str(r["Id"])).Action}"); }
                foreach (var c in new[] { "VANHPCVP_20261211_001", "VANHPCVP_20261211_0001", "ABC" }) sb.AppendLine($"NewCode({c}) = {Tx.NewCode(c)}");
                System.IO.File.WriteAllText(args[1], sb.ToString()); return;
            }
            if (args.Length >= 3 && args[0] == "--apiurltest")
            {
                var r = Elevated.Run(Elevated.ApiUrl(args[1], Cfg.ExpectedApiUrl, true), false);
                File.WriteAllText(args[2], r.Output, new System.Text.UTF8Encoding(true)); return;
            }
            if (args.Length >= 2 && args[0] == "--snaplock") { LockForm.SnapTo(args[1]); return; }
            if (args.Length >= 2 && args[0] == "--snap") { Snap(args[1], args.Skip(2).ToArray()); return; }
            // Sự kiện TẮT: phải nhập mật khẩu (vanh / quoc) mới mở được app
            if (!Cfg.EventMode) using (var lockForm = new LockForm()) if (lockForm.ShowDialog() != DialogResult.OK) return;
            Application.Run(new MainForm());
        }
    }
}
