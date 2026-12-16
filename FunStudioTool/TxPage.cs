using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace FunStudioTool
{
    public class TxPage : UserControl
    {
        static readonly (string Name, string Where)[] StatusFilters =
        {
            ("Chưa lên Admin", " AND IFNULL(t.Status, 0) <> 4"),
            ("Tất cả trạng thái", ""),
            ("3 · Đẩy lỗi", " AND t.Status = 3"),
            ("2 · Chưa cập nhật", " AND t.Status = 2"),
            ("1 · Mới tạo", " AND t.Status = 1"),
            ("4 · Đã lên Admin", " AND t.Status = 4"),
            ("Selfbooth", " AND t.IsSelfBooth = 1"),
            ("Đếm ngược thiếu video", " AND t.CaptureMode = 1"),
            ("Trùng mã giao dịch", " AND t.Code IN (SELECT Code FROM Transactions WHERE IFNULL(Code, '') <> '' GROUP BY Code HAVING COUNT(*) > 1)"),
            ("Ảnh gốc selfbooth lỗi", " AND EXISTS (SELECT 1 FROM UploadTransactionQueues q WHERE q.TransactionId = t.Id AND q.Status IN (1, 3))"),
        };
        static readonly (string Name, int? Days)[] DateFilters = { ("7 ngày", 6), ("Hôm nay", 0), ("3 ngày", 2), ("30 ngày", 29), ("Mọi ngày", null) };

        readonly TextBox txtSearch = new TextBox { Width = 220, Font = Theme.Font, Margin = new Padding(0, 4, 8, 0) };
        readonly ComboBox cboStatus = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Width = 200, Font = Theme.Font, Margin = new Padding(0, 4, 8, 0) };
        readonly ComboBox cboDate = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Width = 110, Font = Theme.Font, Margin = new Padding(0, 4, 8, 0) };
        readonly DataGridView grid = new DataGridView();
        readonly Label lblCount = new Label { AutoSize = true, Font = Theme.Small, ForeColor = Theme.Muted, Margin = new Padding(8, 12, 0, 0) };
        readonly Label lblBanner = new Label { Dock = DockStyle.Top, Height = 0, BackColor = Color.FromArgb(254, 226, 226), ForeColor = Theme.Red, Font = Theme.Bold, Padding = new Padding(12, 0, 12, 0), TextAlign = ContentAlignment.MiddleLeft };
        readonly PictureBox thumb = new PictureBox { Dock = DockStyle.Top, Height = 240, SizeMode = PictureBoxSizeMode.Zoom, BackColor = Color.FromArgb(46, 50, 62), Cursor = Cursors.Hand };
        readonly Label lblAdvice = new Label { Dock = DockStyle.Top, Height = 64, Font = Theme.Bold, Padding = new Padding(0, 8, 0, 4) };
        readonly TextBox txtDetail = new TextBox { Dock = DockStyle.Fill, Multiline = true, ReadOnly = true, ScrollBars = ScrollBars.Both, WordWrap = false, Font = Theme.Mono, BackColor = Color.White, BorderStyle = BorderStyle.None };
        readonly TextBox txtLog = new TextBox { Dock = DockStyle.Fill, Multiline = true, ReadOnly = true, ScrollBars = ScrollBars.Both, WordWrap = false, Font = Theme.Mono, BackColor = Color.White, BorderStyle = BorderStyle.None };
        readonly TabControl tabs = new TabControl { Dock = DockStyle.Fill, Font = Theme.Font };
        readonly TabPage tabDetail = new TabPage("Chi tiết"), tabLog = new TabPage("Nhật ký");
        readonly ProgressBar progress = new ProgressBar { Width = 220, Height = 20, Margin = new Padding(8, 10, 8, 0), Visible = false };
        readonly Button btnAuto = Theme.Btn("✦ Tự xử lý", Theme.Accent);
        readonly Button btnPush = Theme.Btn("Chỉ đẩy lại", Theme.Blue);
        readonly Button btnRegen = Theme.Btn("Gen lại + đẩy");
        readonly Button btnRaw = Theme.Btn("Đẩy ảnh gốc selfbooth");
        readonly Button btnVideo = Theme.Btn("Gen lại video");
        readonly Button btnCode = Theme.Btn("Sửa mã trùng");
        readonly Button btnPrint = Theme.Btn("In lại");
        readonly Button btnFolder = Theme.Btn("Mở thư mục");
        readonly Button btnStop = Theme.Btn("Dừng", Theme.Red);
        CancellationTokenSource cts;
        bool busy, loading;
        int detailVersion;
        public Action<string> Status = s => { };

        public TxPage()
        {
            BackColor = Theme.Bg; Padding = new Padding(24, 20, 24, 20); Font = Theme.Font;

            var header = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 70, FlowDirection = FlowDirection.TopDown, WrapContents = false };
            header.Controls.Add(Theme.Title("Đẩy lại giao dịch", Theme.H1));
            header.Controls.Add(Theme.Hint("Tick các giao dịch (hoặc chọn 1 dòng) rồi bấm Tự xử lý: đủ file thì đẩy lên Admin, thiếu ảnh thì gen lại rồi đẩy, ảnh gốc selfbooth lỗi được đẩy lại."));

            // Thanh lọc
            var filter = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 48, WrapContents = false, Padding = new Padding(0, 4, 0, 0) };
            SetCue(txtSearch, "Tìm mã / Id giao dịch...");
            foreach (var f in StatusFilters) cboStatus.Items.Add(f.Name);
            foreach (var f in DateFilters) cboDate.Items.Add(f.Name);
            cboStatus.SelectedIndex = 0; cboDate.SelectedIndex = 0;
            var btnReload = Theme.Btn("⟳ Làm mới"); btnReload.AutoSize = false; btnReload.Width = 120; btnReload.Height = 32; btnReload.Margin = new Padding(0, 2, 8, 0);
            filter.Controls.AddRange(new Control[] { txtSearch, cboStatus, cboDate, btnReload, lblCount });

            // Thanh hành động
            var actions = new FlowLayoutPanel { Dock = DockStyle.Top, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, WrapContents = true, Padding = new Padding(0, 6, 0, 2) };
            btnStop.Visible = false;
            actions.Controls.AddRange(new Control[] { btnAuto, btnPush, btnRegen, btnVideo, btnCode, btnRaw, btnPrint, btnFolder, progress, btnStop });

            // Bảng giao dịch
            SetupGrid();
            var gridCard = new Card { Dock = DockStyle.Fill, Padding = new Padding(10), Margin = new Padding(0) };
            gridCard.Controls.Add(grid);

            // Bên phải: ảnh + chẩn đoán + nhật ký
            var right = new Card { Dock = DockStyle.Right, Width = 470, Padding = new Padding(14) };
            var spacer = new Panel { Dock = DockStyle.Right, Width = 14 };
            tabDetail.BackColor = Color.White; tabLog.BackColor = Color.White;
            tabDetail.Padding = new Padding(6); tabLog.Padding = new Padding(6);
            tabDetail.Controls.Add(txtDetail); tabLog.Controls.Add(txtLog);
            tabs.TabPages.Add(tabDetail); tabs.TabPages.Add(tabLog);
            right.Controls.Add(tabs);
            right.Controls.Add(lblAdvice);
            right.Controls.Add(thumb);

            var body = new Panel { Dock = DockStyle.Fill };
            body.Controls.Add(gridCard);
            body.Controls.Add(spacer);
            body.Controls.Add(right);

            Controls.Add(body);
            Controls.Add(actions);
            Controls.Add(filter);
            Controls.Add(lblBanner);
            Controls.Add(header);

            var tip = new ToolTip();
            tip.SetToolTip(btnAuto, "Cho từng giao dịch đã tick (hoặc dòng đang chọn): đủ file thì đẩy, thiếu ảnh thì gen lại rồi đẩy, đẩy lại ảnh gốc selfbooth lỗi.");
            tip.SetToolTip(btnPush, "Chỉ gọi processvideo để đẩy lên Admin. Thiếu ảnh .png thì bỏ qua.");
            tip.SetToolTip(btnRegen, "Gen lại ảnh (processimage) rồi đẩy lên Admin.");
            tip.SetToolTip(btnRaw, "Đưa ảnh gốc selfbooth lỗi / kẹt về chờ đẩy và gọi BE đẩy lại. Không tick gì = mọi giao dịch có ảnh gốc lỗi.");
            tip.SetToolTip(btnVideo, "Giao dịch chụp đếm ngược chưa có video: BE ghép lại {id}.mp4 từ các file .avi (cần đủ .avi).");
            tip.SetToolTip(btnCode, "Đổi mã giao dịch bị trùng thành nhiều số 0 hơn (001 -> 0001) để Admin nhận. Chỉ đổi giao dịch chưa lên Admin.");
            tip.SetToolTip(btnPrint, "In lại giao dịch đang chọn qua BE.");

            btnReload.Click += async (s, e) => await LoadAsync();
            cboStatus.SelectedIndexChanged += async (s, e) => await LoadAsync();
            cboDate.SelectedIndexChanged += async (s, e) => await LoadAsync();
            txtSearch.KeyDown += async (s, e) => { if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; await LoadAsync(); } };
            grid.SelectionChanged += async (s, e) => await ShowDetailAsync();
            grid.CellContentClick += (s, e) => { if (e.ColumnIndex == 0) grid.CommitEdit(DataGridViewDataErrorContexts.Commit); };
            grid.CellValueChanged += (s, e) => { if (e.ColumnIndex == 0) UpdateCount(); };
            grid.CellDoubleClick += (s, e) => OpenFolder();
            btnAuto.Click += async (s, e) => await BatchAsync("Auto");
            btnPush.Click += async (s, e) => await BatchAsync("Push");
            btnRegen.Click += async (s, e) => await BatchAsync("Regen");
            btnRaw.Click += async (s, e) => await RawAsync();
            btnVideo.Click += async (s, e) => await BatchAsync("Video");
            btnCode.Click += async (s, e) => await RenameAsync();
            btnPrint.Click += async (s, e) => await PrintAsync();
            btnFolder.Click += (s, e) => OpenFolder();
            btnStop.Click += (s, e) => { cts?.Cancel(); btnStop.Enabled = false; Log.Ui("Đang dừng sau giao dịch hiện tại..."); };
            thumb.Click += (s, e) => OpenFolder();
            Log.Line += line => { if (IsHandleCreated) BeginInvoke((Action)(() => txtLog.AppendText(line + "\r\n"))); };
        }

        void SetupGrid()
        {
            grid.Dock = DockStyle.Fill; grid.BackgroundColor = Color.White; grid.BorderStyle = BorderStyle.None;
            grid.AllowUserToAddRows = false; grid.AllowUserToDeleteRows = false; grid.AllowUserToResizeRows = false;
            grid.RowHeadersVisible = false; grid.SelectionMode = DataGridViewSelectionMode.FullRowSelect; grid.MultiSelect = false;
            grid.AutoSizeColumnsMode = DataGridViewAutoSizeColumnsMode.Fill; grid.CellBorderStyle = DataGridViewCellBorderStyle.SingleHorizontal;
            grid.GridColor = Theme.Border; grid.EnableHeadersVisualStyles = false; grid.ColumnHeadersBorderStyle = DataGridViewHeaderBorderStyle.None;
            grid.ColumnHeadersHeight = 38; grid.ColumnHeadersHeightSizeMode = DataGridViewColumnHeadersHeightSizeMode.DisableResizing;
            grid.ColumnHeadersDefaultCellStyle = new DataGridViewCellStyle { BackColor = Color.White, ForeColor = Theme.Muted, Font = Theme.Bold, SelectionBackColor = Color.White, Padding = new Padding(4, 0, 0, 0) };
            grid.DefaultCellStyle = new DataGridViewCellStyle { Font = Theme.Font, ForeColor = Theme.Text, SelectionBackColor = Color.FromArgb(253, 236, 242), SelectionForeColor = Theme.Text, Padding = new Padding(4, 0, 0, 0) };
            grid.RowTemplate.Height = 36;
            typeof(DataGridView).GetProperty("DoubleBuffered", System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic)?.SetValue(grid, true);
            grid.Columns.Add(new DataGridViewCheckBoxColumn { Name = "chk", HeaderText = "", FillWeight = 12, MinimumWidth = 36 });
            void Col(string name, string header, float weight) => grid.Columns.Add(new DataGridViewTextBoxColumn { Name = name, HeaderText = header, FillWeight = weight, ReadOnly = true, SortMode = DataGridViewColumnSortMode.Automatic });
            Col("code", "Mã", 75); Col("date", "Ngày", 60); Col("layout", "Layout", 32); Col("status", "Trạng thái", 70); Col("type", "Loại", 50); Col("raw", "Ảnh gốc", 45); Col("id", "Id", 60);
            var chkHeader = new CheckBox { Size = new Size(16, 16), BackColor = Color.White };
            grid.Controls.Add(chkHeader);
            grid.ColumnWidthChanged += (s, e) => PlaceHeaderCheck(chkHeader);
            grid.SizeChanged += (s, e) => PlaceHeaderCheck(chkHeader);
            grid.HandleCreated += (s, e) => BeginInvoke((Action)(() => PlaceHeaderCheck(chkHeader)));
            chkHeader.CheckedChanged += (s, e) =>
            {
                grid.EndEdit();
                foreach (DataGridViewRow r in grid.Rows) r.Cells[0].Value = chkHeader.Checked;
                UpdateCount();
            };
            grid.CellFormatting += (s, e) =>
            {
                if (e.RowIndex < 0 || grid.Columns[e.ColumnIndex].Name != "status") return;
                var st = grid.Rows[e.RowIndex].Tag is Row r ? V.Int(r["Status"]) : 0;
                e.CellStyle.ForeColor = st == 4 ? Theme.Green : st == 3 ? Theme.Red : st == 2 ? Theme.Orange : Theme.Muted;
                e.CellStyle.Font = Theme.Bold;
            };
            grid.CellPainting += (s, e) =>
            {
                if (e.RowIndex < 0 || grid.Columns[e.ColumnIndex].Name != "raw") return;
                var text = V.Str(e.Value);
                if (text.Contains("lỗi")) { e.CellStyle.ForeColor = Theme.Red; e.CellStyle.SelectionForeColor = Theme.Red; }
            };
        }

        void PlaceHeaderCheck(CheckBox c)
        {
            if (grid.Columns.Count == 0) return;
            var rect = grid.GetCellDisplayRectangle(0, -1, true);
            c.Location = new Point(rect.X + (rect.Width - c.Width) / 2, rect.Y + (rect.Height - c.Height) / 2);
        }

        [System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
        static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, string lParam);
        static void SetCue(TextBox t, string cue) => t.HandleCreated += (s, e) => SendMessage(t.Handle, 0x1501, (IntPtr)1, cue);

        public void UpdateBanner()
        {
            if (Cfg.ApiUrlWrong)
            {
                lblBanner.Text = $"⚠  BE đang trỏ ApiUrl = {Cfg.BeApiUrl} (đúng là {Cfg.ExpectedApiUrl}). Đẩy lại qua BE sẽ lên SAI server. Sửa Web.config của BE trước.";
                lblBanner.Height = 40;
            }
            else lblBanner.Height = 0;
        }

        List<string> TargetIds()
        {
            grid.EndEdit();
            var ids = grid.Rows.Cast<DataGridViewRow>().Where(r => r.Cells[0].Value is bool b && b).Select(r => V.Str(r.Cells["id"].Value)).ToList();
            if (ids.Count == 0 && grid.CurrentRow != null) ids.Add(V.Str(grid.CurrentRow.Cells["id"].Value));
            return ids;
        }

        string SelectedId => grid.CurrentRow == null ? null : V.Str(grid.CurrentRow.Cells["id"].Value);

        void UpdateCount()
        {
            int n = grid.Rows.Cast<DataGridViewRow>().Count(r => r.Cells[0].Value is bool b && b);
            lblCount.Text = $"{grid.Rows.Count} giao dịch" + (n > 0 ? $"  ·  đã tick {n}" : "");
        }

        public async Task LoadAsync()
        {
            if (loading || !Db.Ready) { if (!Db.Ready) lblCount.Text = "Chưa đọc được DB: " + Db.Error; return; }
            loading = true;
            UpdateBanner();
            var keep = SelectedId;
            string where = " WHERE 1=1"; var p = new List<object>();
            var search = txtSearch.Text.Trim();
            if (search != "") { where += " AND (t.Id LIKE @s OR t.Code LIKE @s)"; p.Add("@s"); p.Add("%" + search + "%"); }
            var sf = StatusFilters[Math.Max(0, cboStatus.SelectedIndex)];
            if (sf.Where.Contains("UploadTransactionQueues") && !Db.TableExists("UploadTransactionQueues")) { } else where += sf.Where;
            var days = DateFilters[Math.Max(0, cboDate.SelectedIndex)].Days;
            if (days.HasValue) { where += " AND t.RecordAt >= @from"; p.Add("@from"); p.Add(DateTime.Today.AddDays(-days.Value).ToString("yyyy-MM-dd")); }
            List<Row> rows = null; string error = null; HashSet<string> dups = new HashSet<string>();
            bool onlyMissingVideo = sf.Name == "Đếm ngược thiếu video";
            Status("Đang tải danh sách giao dịch...");
            await Task.Run(() =>
            {
                try
                {
                    var raw = Db.TableExists("UploadTransactionQueues")
                        ? ", (SELECT COUNT(*) FROM UploadTransactionQueues q WHERE q.TransactionId = t.Id) AS RawTotal, (SELECT COUNT(*) FROM UploadTransactionQueues q WHERE q.TransactionId = t.Id AND q.Status IN (1, 3)) AS RawBad"
                        : ", 0 AS RawTotal, 0 AS RawBad";
                    rows = Db.Query($"SELECT t.Id, t.Code, t.RecordAt, t.LayoutId, t.FrameId, t.Status, t.IsSelfBooth, t.CaptureMode, t.CreatedTime{raw} FROM Transactions t{where} ORDER BY t.RecordAt DESC LIMIT {(onlyMissingVideo ? 5000 : 1000)}", p.ToArray());
                    foreach (var r in rows) r["Mp4Missing"] = V.Int(r["CaptureMode"]) == 1 && Tx.Mp4Missing(V.Str(r["Id"]));
                    if (onlyMissingVideo) rows = rows.Where(r => (bool)r["Mp4Missing"]).Take(1000).ToList();
                    dups = Tx.DuplicateCodes();
                }
                catch (Exception ex) { error = ex.Message; }
            });
            loading = false;
            if (error != null) { Status("Lỗi đọc DB: " + error); lblCount.Text = "Lỗi đọc DB: " + error; return; }
            grid.SuspendLayout();
            grid.Rows.Clear();
            foreach (var r in rows)
            {
                var date = V.Date(r["RecordAt"]);
                var type = new List<string>();
                if (V.Bool(r["IsSelfBooth"])) type.Add("Selfbooth");
                if (V.Int(r["CaptureMode"]) == 1) type.Add((bool)r["Mp4Missing"] ? "Video ⚠ thiếu mp4" : "Video");
                bool dup = dups.Contains(V.Str(r["Code"]));
                int rawTotal = V.Int(r["RawTotal"]), rawBad = V.Int(r["RawBad"]);
                int i = grid.Rows.Add(false, V.Str(r["Code"]) + (dup ? "  ⚠ trùng" : ""), date?.ToString("dd/MM HH:mm") ?? V.Str(r["RecordAt"]), V.Str(r["LayoutId"]), Tx.StatusText(r["Status"]),
                    type.Count == 0 ? "Thường" : string.Join(", ", type), rawTotal == 0 ? "" : rawBad > 0 ? $"{rawBad} lỗi / {rawTotal}" : $"OK {rawTotal}", V.Str(r["Id"]));
                grid.Rows[i].Tag = r;
                grid.Rows[i].Cells["status"].ToolTipText = Tx.AutoRetryHint(r);
                if (dup) { grid.Rows[i].Cells["code"].Style.ForeColor = Theme.Red; grid.Rows[i].Cells["code"].Style.SelectionForeColor = Theme.Red; grid.Rows[i].Cells["code"].ToolTipText = "Mã giao dịch bị trùng với giao dịch khác trên máy"; }
                if ((bool)r["Mp4Missing"]) { grid.Rows[i].Cells["type"].Style.ForeColor = Theme.Orange; grid.Rows[i].Cells["type"].Style.SelectionForeColor = Theme.Orange; }
            }
            grid.ResumeLayout();
            foreach (var c in grid.Controls.OfType<CheckBox>()) { PlaceHeaderCheck(c); c.BringToFront(); }
            var again = grid.Rows.Cast<DataGridViewRow>().FirstOrDefault(r => V.Str(r.Cells["id"].Value) == keep);
            if (again != null) grid.CurrentCell = again.Cells[1];
            UpdateCount();
            Status(rows.Count >= 1000 ? "Hiện 1000 giao dịch mới nhất, lọc thêm để thu hẹp." : "Sẵn sàng");
            await ShowDetailAsync();
        }

        async Task ShowDetailAsync()
        {
            var id = SelectedId;
            int version = ++detailVersion;
            if (id == null) { txtDetail.Text = ""; lblAdvice.Text = ""; SetThumb(null); return; }
            Diagnosis d = null; Bitmap img = null; string error = null;
            await Task.Run(() =>
            {
                try
                {
                    d = Tx.Diagnose(id);
                    var file = Path.Combine(Cfg.FolderImage, id, id + ".png");
                    if (File.Exists(file))
                    {
                        using (var full = PrintRender.LoadUnlocked(file))
                        {
                            double s = Math.Min(1.0, 600.0 / Math.Max(full.Width, full.Height));
                            img = new Bitmap(full, Math.Max(1, (int)(full.Width * s)), Math.Max(1, (int)(full.Height * s)));
                        }
                    }
                }
                catch (Exception ex) { error = ex.Message; }
            });
            if (version != detailVersion) { img?.Dispose(); return; }
            SetThumb(img);
            if (error != null) { txtDetail.Text = "Lỗi: " + error; lblAdvice.Text = ""; return; }
            var action = d.Action == "RegenVideo" ? "Bấm Tự xử lý (hoặc Gen lại video)." : d.Action == "Push" ? "Bấm Tự xử lý (hoặc Chỉ đẩy lại)." : d.Action == "RegenPush" ? "Bấm Tự xử lý (gen ảnh rồi đẩy)." :
                         d.Action == "Blocked" ? "Tool không tự xử lý được, cần kiểm tra tay." : d.RawBad > 0 ? "Bấm Tự xử lý để đẩy lại ảnh gốc." : "Không cần làm gì.";
            lblAdvice.Text = d.Summary + "\r\n→ " + action;
            lblAdvice.ForeColor = d.Action == "Blocked" ? Theme.Red : d.Action == "None" ? (d.RawBad > 0 ? Theme.Orange : Theme.Green) : Theme.Blue;
            txtDetail.Text = string.Join("\r\n", d.Lines);
        }

        void SetThumb(Bitmap img) { var old = thumb.Image; thumb.Image = img; old?.Dispose(); }

        void OpenFolder()
        {
            var id = SelectedId; if (id == null) return;
            var dir = Path.Combine(Cfg.FolderImage, id);
            if (Directory.Exists(dir)) Process.Start("explorer.exe", "\"" + dir + "\"");
            else MessageBox.Show(this, "Không có thư mục ảnh:\r\n" + dir, "Mở thư mục");
        }

        bool ConfirmApiUrl()
        {
            if (!Cfg.ApiUrlWrong) return true;
            var a = MessageBox.Show(this, $"BE đang trỏ ApiUrl = {Cfg.BeApiUrl}\r\nAdmin đúng là {Cfg.ExpectedApiUrl}\r\n\r\nĐẩy qua BE thì dữ liệu sẽ lên SAI server. Nên sửa Web.config của BE trước.\r\n\r\nVẫn đẩy?", "Sai server", MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2);
            if (a == DialogResult.Yes) Log.Ui("Người dùng vẫn đẩy dù BE trỏ " + Cfg.BeApiUrl);
            return a == DialogResult.Yes;
        }

        void SetBusy(bool on, int max = 0)
        {
            busy = on;
            foreach (var b in new[] { btnAuto, btnPush, btnRegen, btnVideo, btnCode, btnRaw, btnPrint }) b.Enabled = !on;
            progress.Visible = on; btnStop.Visible = on; btnStop.Enabled = on;
            if (on) { progress.Maximum = Math.Max(1, max); progress.Value = 0; tabs.SelectedTab = tabLog; }
        }

        async Task BatchAsync(string mode)
        {
            if (busy) return;
            var ids = TargetIds();
            if (ids.Count == 0) { MessageBox.Show(this, "Tick hoặc chọn ít nhất 1 giao dịch.", "Chưa chọn"); return; }
            var title = mode == "Auto" ? "Tự xử lý" : mode == "Push" ? "Chỉ đẩy lại lên Admin" : mode == "Video" ? "Gen lại video đếm ngược" : "Gen lại ảnh + đẩy lên Admin";
            var extra = mode == "Auto" ? "\r\n- Đủ file thì đẩy, thiếu ảnh thì gen lại rồi đẩy, không xử lý được thì bỏ qua và ghi lý do.\r\n- Selfbooth: ảnh gốc lỗi / kẹt được đẩy lại." : "";
            if (mode == "Auto") extra += "\r\n- Mã giao dịch trùng: đổi thành nhiều số 0 hơn (001 -> 0001) rồi mới đẩy.\r\n- Chụp đếm ngược thiếu video: gen lại video.";
            if (mode == "Video") extra = "\r\n- Chỉ làm giao dịch chụp đếm ngược chưa có {id}.mp4 và còn đủ file .avi.\r\n- Mỗi video BE gen ở nền, chờ tối đa 5 phút.";
            else extra += "\r\n- Bỏ qua giao dịch đã lên Admin.\r\n- Giao dịch video chờ BE gen video tối đa 3 phút.";
            if (mode == "Push") extra += "\r\n- Thiếu ảnh .png thì bỏ qua (dùng Gen lại + đẩy).";
            if (MessageBox.Show(this, $"{title} cho {ids.Count} giao dịch?{extra}", title, MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            if (!ConfirmApiUrl()) return;

            cts = new CancellationTokenSource(); var ct = cts.Token;
            SetBusy(true, ids.Count);
            Log.Ui($"===== {title}: {ids.Count} giao dịch =====");
            int ok = 0, fail = 0, skip = 0, raw = 0;
            await Task.Run(() =>
            {
                for (int i = 0; i < ids.Count; i++)
                {
                    if (ct.IsCancellationRequested) { Log.Ui("Đã dừng theo yêu cầu."); break; }
                    var id = ids[i]; int n = i + 1;
                    Ui(() => Status($"[{n}/{ids.Count}] {title}: {id}"));
                    try
                    {
                        Outcome o;
                        if (mode == "Auto") { o = Tx.AutoFix(id, ct, s => Ui(() => Status(s))); raw += o.RawReset; }
                        else if (mode == "Push") o = Tx.Push(id, ct, s => Ui(() => Status(s)));
                        else if (mode == "Video")
                        {
                            var row = Tx.GetRow(id);
                            o = row != null && Tx.Video(row).HasMp4 ? new Outcome { Ok = true, Skipped = true, Message = "Đã có video, bỏ qua." } : Tx.RegenVideo(id, ct, s => Ui(() => Status(s)));
                        }
                        else
                        {
                            var row = Tx.GetRow(id);
                            if (row != null && V.Int(row["Status"]) == 4) o = new Outcome { Ok = true, Skipped = true, Message = "Đã lên Admin, bỏ qua." };
                            else
                            {
                                o = Tx.Regen(id);
                                Log.Ui($"  [{n}] {id} gen ảnh: {o.Message}");
                                if (o.Ok) o = Tx.Push(id, ct, s => Ui(() => Status(s)));
                            }
                        }
                        Log.Ui($"  [{n}] {id}: {o.Message}");
                        if (o.Skipped) skip++; else if (o.Ok) ok++; else fail++;
                    }
                    catch (Exception ex) { fail++; Log.Ui($"  [{n}] {id} LỖI: {ex.Message}"); }
                    Ui(() => progress.Value = Math.Min(progress.Maximum, n));
                }
                if (raw > 0) { var up = Tx.UploadQueue(); Log.Ui($"  Đẩy {raw} ảnh gốc selfbooth: upload-image -> {up.Code}"); }
            });
            Log.Ui($"===== Xong: {ok} thành công, {fail} lỗi, {skip} bỏ qua / không cần làm =====");
            SetBusy(false);
            Status($"{title}: {ok} thành công, {fail} lỗi, {skip} bỏ qua.");
            await LoadAsync();
            MessageBox.Show(this, $"{title}\r\n\r\nThành công: {ok}\r\nLỗi: {fail}\r\nBỏ qua / không cần làm: {skip}" + (raw > 0 ? $"\r\nẢnh gốc selfbooth đẩy lại: {raw} file" : "") + "\r\n\r\nChi tiết ở tab Nhật ký.", "Xong", MessageBoxButtons.OK, fail > 0 ? MessageBoxIcon.Warning : MessageBoxIcon.Information);
        }

        async Task RawAsync()
        {
            if (busy) return;
            if (!Db.TableExists("UploadTransactionQueues")) { MessageBox.Show(this, "Bản BE trên máy chưa có bảng UploadTransactionQueues.", "Ảnh gốc"); return; }
            grid.EndEdit();
            var ids = grid.Rows.Cast<DataGridViewRow>().Where(r => r.Cells[0].Value is bool b && b).Select(r => V.Str(r.Cells["id"].Value)).ToList();
            bool all = ids.Count == 0;
            List<string> plan = new List<string>(); int failed = 0, stuck = 0, missing = 0;
            await Task.Run(() =>
            {
                if (all) ids = Db.Query("SELECT DISTINCT TransactionId FROM UploadTransactionQueues WHERE Status IN (1, 3)").Select(r => V.Str(r["TransactionId"])).ToList();
                foreach (var id in ids)
                {
                    var q = Tx.Queue(id);
                    if (q.Failed.Count + q.Stuck.Count == 0) continue;
                    plan.Add(id); failed += q.Failed.Count; stuck += q.Stuck.Count; missing += q.Missing.Count;
                }
            });
            if (plan.Count == 0) { MessageBox.Show(this, all ? "Không có ảnh gốc selfbooth nào lỗi / kẹt." : "Các giao dịch đã tick không có ảnh gốc lỗi / kẹt.", "Ảnh gốc"); return; }
            var scope = all ? $"toàn bộ {plan.Count} giao dịch có ảnh gốc lỗi" : $"{plan.Count} giao dịch đã tick";
            if (MessageBox.Show(this, $"Đẩy lại ảnh gốc selfbooth cho {scope}:\r\n{failed} file lỗi, {stuck} file kẹt đang đẩy." + (missing > 0 ? $"\r\n{missing} file không còn trên ổ (BE sẽ bỏ qua)." : "") + "\r\n\r\n(Sửa DB local, ảnh gốc của khách sẽ được đẩy lên Admin) Tiếp tục?", "Đẩy lại ảnh gốc", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            if (!ConfirmApiUrl()) return;
            SetBusy(true, plan.Count);
            int changed = 0, okCount = 0, still = 0;
            await Task.Run(() =>
            {
                Log.Ui($"===== Đẩy lại ảnh gốc selfbooth: {plan.Count} giao dịch =====");
                foreach (var id in plan) { var c = Tx.ResetQueue(id); changed += c; Log.Ui($"  {id}: {c} file -> chờ đẩy"); }
                Ui(() => Status("BE đang đẩy ảnh gốc lên Admin..."));
                var res = Tx.UploadQueue();
                Log.Ui($"  upload-image -> {res.Code} {res.Body}");
                foreach (var id in plan)
                {
                    var q = Tx.Queue(id);
                    still += q.Failed.Count; if (q.Failed.Count == 0) okCount++;
                    Log.Ui($"  {id}: {q.Items.Count(i => V.Int(i["Status"]) == 2)}/{q.Items.Count} đã lên, {q.Failed.Count} lỗi");
                }
            });
            Log.Ui($"===== Xong: {changed} file đã đẩy lại, {okCount} giao dịch hết lỗi, còn {still} file lỗi =====");
            SetBusy(false);
            await LoadAsync();
            MessageBox.Show(this, $"Đã đẩy lại {changed} file.\r\n{okCount}/{plan.Count} giao dịch hết lỗi, còn {still} file lỗi.", "Xong");
        }

        async Task RenameAsync()
        {
            if (busy) return;
            var ids = TargetIds();
            if (ids.Count == 0) { MessageBox.Show(this, "Tick hoặc chọn ít nhất 1 giao dịch.", "Sửa mã"); return; }
            var plan = new List<(string Id, string Old, string New, string Note)>(); var skipped = new List<string>();
            await Task.Run(() =>
            {
                var taken = new HashSet<string>();
                foreach (var id in ids)
                {
                    var row = Tx.GetRow(id); if (row == null) continue;
                    var code = V.Str(row["Code"]);
                    if (V.Int(row["Status"]) == 4) { skipped.Add($"{code}: đã lên Admin, không đổi"); continue; }
                    var same = Tx.SameCode(row);
                    var next = Tx.NewCode(code);
                    while (taken.Contains(next)) next = Tx.NewCode(next);
                    taken.Add(next);
                    plan.Add((id, code, next, same.Count > 0 ? $"trùng {same.Count} giao dịch trên máy" : "không trùng trên máy (có thể trùng trên Admin)"));
                }
            });
            if (plan.Count == 0) { MessageBox.Show(this, "Không có giao dịch nào đổi được mã.\r\n" + string.Join("\r\n", skipped), "Sửa mã"); return; }
            var text = string.Join("\r\n", plan.Take(15).Select(x => $"{x.Old}  ->  {x.New}   ({x.Note})")) + (plan.Count > 15 ? $"\r\n... và {plan.Count - 15} giao dịch nữa" : "");
            if (skipped.Count > 0) text += "\r\n\r\nBỏ qua:\r\n" + string.Join("\r\n", skipped.Take(5));
            if (MessageBox.Show(this, $"Đổi mã {plan.Count} giao dịch (sửa DB local)?\r\n\r\n{text}\r\n\r\nSau đó bấm Tự xử lý / Chỉ đẩy lại để đẩy lên Admin với mã mới.", "Sửa mã giao dịch", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            int ok = 0;
            await Task.Run(() =>
            {
                foreach (var x in plan)
                {
                    try { Db.Exec("UPDATE Transactions SET Code = @c WHERE Id = @id AND IFNULL(Status, 0) <> 4", "@c", x.New, "@id", x.Id); ok++; Log.Ui($"Đổi mã giao dịch {x.Id}: {x.Old} -> {x.New}"); }
                    catch (Exception ex) { Log.Ui($"Đổi mã {x.Id} lỗi: {ex.Message}"); }
                }
            });
            Status($"Đã đổi mã {ok} giao dịch.");
            await LoadAsync();
            MessageBox.Show(this, $"Đã đổi mã {ok}/{plan.Count} giao dịch.\r\nBấm Tự xử lý (hoặc Chỉ đẩy lại) để đẩy lên Admin.", "Sửa mã");
        }

        async Task PrintAsync()
        {
            var id = SelectedId; if (id == null) { MessageBox.Show(this, "Chọn 1 giao dịch.", "In lại"); return; }
            string copiesText = Prompt("In lại giao dịch", "Số bản in:", "1");
            if (copiesText == null) return;
            if (!int.TryParse(copiesText, out var copies) || copies < 1 || copies > 30) { MessageBox.Show(this, "Số bản 1 - 30.", "In lại"); return; }
            (string Json, string Summary) body;
            try { body = Tx.PrintBody(id, copies); } catch (Exception ex) { MessageBox.Show(this, ex.Message, "In lại"); return; }
            if (MessageBox.Show(this, body.Summary + "\r\n\r\nIn?", "In lại", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            Status("Đang gửi lệnh in " + id + "...");
            var res = await Task.Run(() => Be.Post("api/print/printimage", body.Json, "Print", 300));
            Log.Ui($"In lại {id} x{copies} -> {res.Code}");
            Status(res.Ok ? "Đã gửi lệnh in." : "In lỗi " + res.Code);
            if (res.Ok) MessageBox.Show(this, "Đã gửi lệnh in!", "In lại", MessageBoxButtons.OK, MessageBoxIcon.Information);
            else MessageBox.Show(this, $"In lỗi {res.Code}:\r\n{res.Body}", "In lại", MessageBoxButtons.OK, MessageBoxIcon.Error);
        }

        string Prompt(string title, string label, string value)
        {
            using (var f = new Form { Text = title, FormBorderStyle = FormBorderStyle.FixedDialog, StartPosition = FormStartPosition.CenterParent, MinimizeBox = false, MaximizeBox = false, ClientSize = new Size(320, 130), Font = Theme.Font, BackColor = Color.White })
            {
                var l = new Label { Text = label, Location = new Point(16, 16), AutoSize = true };
                var t = new NumericUpDown { Location = new Point(16, 42), Width = 120, Minimum = 1, Maximum = 30, Value = int.Parse(value), Font = Theme.H2 };
                var ok = Theme.Btn("In", Theme.Accent, 90); ok.Location = new Point(124, 84); ok.DialogResult = DialogResult.OK;
                var cancel = Theme.Btn("Huỷ", null, 90); cancel.Location = new Point(220, 84); cancel.DialogResult = DialogResult.Cancel;
                f.Controls.AddRange(new Control[] { l, t, ok, cancel });
                f.AcceptButton = ok; f.CancelButton = cancel;
                return f.ShowDialog(this) == DialogResult.OK ? t.Value.ToString() : null;
            }
        }

        void Ui(Action a) { if (IsHandleCreated) BeginInvoke(a); }
    }
}
