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
    // Đẩy lại giao dịch, bố cục giống form Sync Transaction của BE (FunStudioUpdate/UploadTransactionForm):
    // lọc trạng thái / từ ngày / tìm Id, bảng có tick + trạng thái tô màu, phân trang 50, Upload + Huỷ + tiến trình.
    public class TxPage : UserControl
    {
        static readonly (string Name, string Where)[] StatusFilters =
        {
            ("Chưa đồng bộ (cần đẩy)", " AND IFNULL(t.Status, 0) <> 4"),
            ("Tất cả", ""),
            ("Tạo mới", " AND t.Status = 1"),
            ("Tạo mới đã đồng bộ", " AND t.Status = 2"),
            ("Cập nhật (đẩy lỗi)", " AND t.Status = 3"),
            ("Đã đồng bộ", " AND t.Status = 4"),
            ("Selfbooth", " AND t.IsSelfBooth = 1"),
            ("Đếm ngược thiếu video", " AND t.CaptureMode = 1"),
            ("Duration = 0 / trống", "MISSING"),
            ("Trùng mã giao dịch", " AND t.Code IN (SELECT Code FROM Transactions WHERE IFNULL(Code, '') <> '' GROUP BY Code HAVING COUNT(*) > 1)"),
            ("Ảnh gốc selfbooth lỗi", " AND EXISTS (SELECT 1 FROM UploadTransactionQueues q WHERE q.TransactionId = t.Id AND q.Status IN (1, 3))"),
        };
        const int PageSize = 50;

        readonly ComboBox cboStatus = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Width = 210, Font = Theme.Font, Margin = new Padding(0, 4, 12, 0) };
        readonly Button btnDate = Theme.Btn("", null, 150);
        bool dateOn = false;   // TẮT (mặc định) = mọi ngày
        readonly DateTimePicker dtTo = new DateTimePicker { Width = 170, Font = Theme.Font, Format = DateTimePickerFormat.Custom, CustomFormat = "dd/MM/yyyy", Margin = new Padding(0, 4, 12, 0) };
        readonly DateTimePicker dtFrom = new DateTimePicker { Width = 170, Font = Theme.Font, Format = DateTimePickerFormat.Custom, CustomFormat = "dd/MM/yyyy", Margin = new Padding(0, 4, 12, 0) };
        readonly TextBox txtSearch = new TextBox { Width = 200, Font = Theme.Font, Margin = new Padding(0, 4, 12, 0) };
        readonly DataGridView grid = new DataGridView();
        readonly CheckBox chkAll = new CheckBox { Size = new Size(16, 16), BackColor = Color.White };
        readonly Label lblCount = new Label { AutoSize = true, Font = Theme.Small, ForeColor = Theme.Muted, Margin = new Padding(4, 10, 0, 0) };
        readonly Label lblBanner = new Label { Dock = DockStyle.Top, Height = 0, BackColor = Color.FromArgb(254, 226, 226), ForeColor = Theme.Red, Font = Theme.Bold, Padding = new Padding(12, 0, 12, 0), TextAlign = ContentAlignment.MiddleLeft };
        readonly Button btnFirst = PagerBtn("«"), btnPrev = PagerBtn("‹"), btnNext = PagerBtn("›"), btnLast = PagerBtn("»");
        readonly Label lblPage = new Label { AutoSize = false, Size = new Size(110, 32), TextAlign = ContentAlignment.MiddleCenter, Font = Theme.Bold, Margin = new Padding(4, 0, 4, 0) };
        readonly ProgressBar progress = new ProgressBar { Dock = DockStyle.Top, Height = 10, Visible = false };
        readonly Label lblStatus = new Label { Dock = DockStyle.Fill, Font = new Font("Segoe UI", 10f, FontStyle.Italic), ForeColor = Theme.Muted, TextAlign = ContentAlignment.MiddleLeft, Text = "-" };
        readonly Button btnUpload = Theme.Btn("Upload", Color.MediumSeaGreen, 170);
        readonly Button btnCancel = Theme.Btn("Huỷ", Color.Crimson, 120);
        readonly Button btnMore = Theme.Btn("Thêm  ▾", null, 120);
        readonly TextBox txtLog = new TextBox { Dock = DockStyle.Fill, Multiline = true, ReadOnly = true, ScrollBars = ScrollBars.Both, WordWrap = false, Font = Theme.Mono, BackColor = Color.White, BorderStyle = BorderStyle.None };
        readonly HashSet<string> checkedIds = new HashSet<string>();
        List<Row> allRows = new List<Row>();
        HashSet<string> dups = new HashSet<string>();
        int page = 1;
        CancellationTokenSource cts;
        bool busy, loading, filling, reloadPending;
        public Action<string> Status = s => { };

        static Button PagerBtn(string t) { var b = Theme.Btn(t, null, 40); b.Height = 32; b.Margin = new Padding(0, 0, 4, 0); b.Font = new Font("Segoe UI Semibold", 12f); b.Padding = new Padding(0); return b; }

        public TxPage()
        {
            BackColor = Theme.Bg; Padding = new Padding(24, 20, 24, 20); Font = Theme.Font;

            var header = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 70, FlowDirection = FlowDirection.TopDown, WrapContents = false };
            header.Controls.Add(Theme.Title("Đẩy lại giao dịch", Theme.H1));
            header.Controls.Add(Theme.Hint("Tick các giao dịch rồi bấm Upload. Tool tự xử lý: đủ file thì đẩy lên Admin, thiếu ảnh thì gen lại, mã trùng thì đổi mã, thiếu video thì gen lại video."));

            // Thanh lọc (giống BE: trạng thái · từ ngày · tìm Id)
            var filter = new FlowLayoutPanel { Dock = DockStyle.Top, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, MinimumSize = new Size(0, 46), WrapContents = true, Padding = new Padding(0, 0, 0, 6) };
            foreach (var f in StatusFilters) cboStatus.Items.Add(f.Name);
            cboStatus.SelectedIndex = 0;
            dtFrom.Value = DateTime.Today.AddDays(-6); dtTo.Value = DateTime.Today;
            btnDate.Height = 32; btnDate.Margin = new Padding(0, 3, 12, 0); btnDate.TabStop = false;
            PaintDate();
            SetCue(txtSearch, "Tìm mã / Id giao dịch...");
            var btnReload = Theme.Btn("⟳  Làm mới", null, 120); btnReload.Height = 32; btnReload.Margin = new Padding(0, 3, 12, 0);
            filter.Controls.AddRange(new Control[] { Lbl("Trạng thái"), cboStatus, btnDate, Lbl("Từ ngày"), dtFrom, Lbl("Đến ngày"), dtTo, txtSearch, btnReload, lblCount });

            // Bảng
            SetupGrid();
            var gridCard = new Card { Dock = DockStyle.Fill, Padding = new Padding(12, 10, 12, 8) };
            var pager = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 42, WrapContents = false, FlowDirection = FlowDirection.RightToLeft, Padding = new Padding(0, 8, 0, 0), BackColor = Theme.Card };
            pager.Controls.AddRange(new Control[] { btnLast, btnNext, lblPage, btnPrev, btnFirst });
            gridCard.Controls.Add(grid); gridCard.Controls.Add(pager);

            // Thanh dưới: tiến trình + trạng thái | Thêm · Huỷ · Upload
            var bottom = new Card { Dock = DockStyle.Bottom, Height = 76, Padding = new Padding(16, 10, 16, 10) };
            var btns = new FlowLayoutPanel { Dock = DockStyle.Right, Width = 440, WrapContents = false, FlowDirection = FlowDirection.RightToLeft, BackColor = Theme.Card, Padding = new Padding(0, 2, 0, 0) };
            foreach (var b in new[] { btnUpload, btnCancel, btnMore }) { b.Height = 46; b.Margin = new Padding(10, 0, 0, 0); }
            btnUpload.Font = new Font("Segoe UI Semibold", 12f);
            btns.Controls.AddRange(new Control[] { btnUpload, btnCancel, btnMore });
            var statusWrap = new Panel { Dock = DockStyle.Fill, BackColor = Theme.Card, Padding = new Padding(0, 4, 16, 4) };
            statusWrap.Controls.Add(lblStatus); statusWrap.Controls.Add(progress);
            bottom.Controls.Add(statusWrap); bottom.Controls.Add(btns);
            var gap = new Panel { Dock = DockStyle.Bottom, Height = 12 };

            Controls.Add(gridCard);
            Controls.Add(gap);
            Controls.Add(bottom);
            Controls.Add(filter);
            Controls.Add(lblBanner);
            Controls.Add(header);

            // Menu Thêm
            var menu = new ContextMenuStrip { Font = Theme.Font, ShowImageMargin = false };
            menu.Items.Add("Chỉ đẩy lại (không gen ảnh)", null, async (s, e) => await BatchAsync("Push"));
            menu.Items.Add("Gen lại ảnh + đẩy", null, async (s, e) => await BatchAsync("Regen"));
            menu.Items.Add("Gen lại video đếm ngược", null, async (s, e) => await BatchAsync("Video"));
            menu.Items.Add("Sửa mã giao dịch trùng (001 → 0001)", null, async (s, e) => await RenameAsync());
            menu.Items.Add("Sửa Duration = 0 / trống thành 1", null, async (s, e) => await FillAsync());
            menu.Items.Add("Đẩy lại ảnh gốc selfbooth", null, async (s, e) => await RawAsync());
            menu.Items.Add(new ToolStripSeparator());
            menu.Items.Add("In lại giao dịch đang chọn", null, async (s, e) => await PrintAsync());
            menu.Items.Add("Mở thư mục ảnh", null, (s, e) => OpenFolder());
            menu.Items.Add("Xem chi tiết / chẩn đoán", null, async (s, e) => await ShowDetailAsync());
            menu.Items.Add("Xem nhật ký", null, (s, e) => ShowLog());
            btnMore.Click += (s, e) => menu.Show(btnMore, new Point(0, -menu.PreferredSize.Height));
            grid.ContextMenuStrip = menu;

            var tip = new ToolTip();
            tip.SetToolTip(btnUpload, "Đẩy các giao dịch đã tick (hoặc dòng đang chọn) lên Admin, tự gen lại ảnh / video / đổi mã trùng khi cần.");
            tip.SetToolTip(btnDate, "Bấm để bật / tắt lọc ngày. TẮT = hiện tất cả các ngày");
            tip.SetToolTip(dtTo, "Chọn Từ ngày = Đến ngày để xem đúng 1 ngày");
            btnDate.Click += async (s, e) => { dateOn = !dateOn; PaintDate(); await LoadAsync(); };
            btnCancel.Enabled = false; btnCancel.BackColor = Color.FromArgb(232, 234, 240);

            btnReload.Click += async (s, e) => await LoadAsync();
            cboStatus.SelectedIndexChanged += async (s, e) => await LoadAsync();
            // Ô ngày: không tải lại theo từng bước (đổi tháng trong lịch, gõ từng phần ngày) vì làm ngày bị nhảy;
            // đóng lịch thì tải ngay, gõ tay thì chờ ngừng gõ 700 ms
            var dateTimer = new System.Windows.Forms.Timer { Interval = 700 };
            bool calendarOpen = false;
            dateTimer.Tick += async (s, e) => { dateTimer.Stop(); await LoadAsync(); };
            foreach (var dt in new[] { dtFrom, dtTo })
            {
                dt.DropDown += (s, e) => { calendarOpen = true; dateTimer.Stop(); };
                dt.CloseUp += async (s, e) => { calendarOpen = false; dateTimer.Stop(); await LoadAsync(); };
                dt.ValueChanged += (s, e) => { if (calendarOpen) return; dateTimer.Stop(); dateTimer.Start(); };
            }
            txtSearch.KeyDown += async (s, e) => { if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; await LoadAsync(); } };
            txtSearch.TextChanged += async (s, e) => { if (txtSearch.Text.Length == 0 || txtSearch.Text.Length >= 3) await LoadAsync(); };
            btnFirst.Click += (s, e) => ShowRows(1);
            btnPrev.Click += (s, e) => ShowRows(page - 1);
            btnNext.Click += (s, e) => ShowRows(page + 1);
            btnLast.Click += (s, e) => ShowRows(int.MaxValue);
            btnUpload.Click += async (s, e) => await BatchAsync("Auto");
            btnCancel.Click += (s, e) => { cts?.Cancel(); btnCancel.Enabled = false; lblStatus.Text = "Đang huỷ quá trình upload..."; Log.Ui("Đang dừng sau giao dịch hiện tại..."); };
            grid.CellDoubleClick += async (s, e) => { if (e.RowIndex >= 0) await ShowDetailAsync(); };
            Log.Line += line => { if (IsHandleCreated) BeginInvoke((Action)(() => txtLog.AppendText(line + "\r\n"))); };
        }

        void PaintDate()
        {
            btnDate.Text = dateOn ? "Lọc ngày: BẬT" : "Lọc ngày: TẮT";
            btnDate.BackColor = dateOn ? Theme.Blue : Color.FromArgb(232, 234, 240);
            btnDate.ForeColor = dateOn ? Color.White : Theme.Text;
            btnDate.FlatAppearance.MouseOverBackColor = dateOn ? ControlPaint.Dark(Theme.Blue, 0.05f) : Color.FromArgb(222, 225, 233);
            dtFrom.Enabled = dtTo.Enabled = dateOn;
        }

        static Label Lbl(string t) => new Label { Text = t, AutoSize = true, Font = Theme.Small, ForeColor = Theme.Muted, Margin = new Padding(0, 10, 6, 0) };

        void SetupGrid()
        {
            grid.Dock = DockStyle.Fill; grid.BackgroundColor = Color.White; grid.BorderStyle = BorderStyle.None;
            grid.AllowUserToAddRows = false; grid.AllowUserToDeleteRows = false; grid.AllowUserToResizeRows = false;
            grid.RowHeadersVisible = false; grid.SelectionMode = DataGridViewSelectionMode.FullRowSelect; grid.MultiSelect = false;
            grid.AutoSizeColumnsMode = DataGridViewAutoSizeColumnsMode.Fill; grid.CellBorderStyle = DataGridViewCellBorderStyle.SingleHorizontal;
            grid.GridColor = Color.FromArgb(238, 240, 245); grid.EnableHeadersVisualStyles = false; grid.ColumnHeadersBorderStyle = DataGridViewHeaderBorderStyle.None;
            grid.ColumnHeadersHeight = 40; grid.ColumnHeadersHeightSizeMode = DataGridViewColumnHeadersHeightSizeMode.DisableResizing;
            grid.ColumnHeadersDefaultCellStyle = new DataGridViewCellStyle { BackColor = Color.FromArgb(248, 249, 252), ForeColor = Theme.Muted, Font = Theme.Bold, SelectionBackColor = Color.FromArgb(248, 249, 252), Padding = new Padding(6, 0, 0, 0) };
            grid.DefaultCellStyle = new DataGridViewCellStyle { Font = Theme.Font, ForeColor = Theme.Text, SelectionBackColor = Color.FromArgb(253, 236, 242), SelectionForeColor = Theme.Text, Padding = new Padding(6, 0, 0, 0) };
            grid.RowTemplate.Height = 40;
            typeof(DataGridView).GetProperty("DoubleBuffered", System.Reflection.BindingFlags.Instance | System.Reflection.BindingFlags.NonPublic)?.SetValue(grid, true);
            grid.Columns.Add(new DataGridViewCheckBoxColumn { Name = "chk", HeaderText = "", FillWeight = 8, MinimumWidth = 40 });
            void Col(string name, string header, float weight) => grid.Columns.Add(new DataGridViewTextBoxColumn { Name = name, HeaderText = header, FillWeight = weight, ReadOnly = true, SortMode = DataGridViewColumnSortMode.NotSortable });
            Col("code", "Mã giao dịch", 60); Col("date", "Giờ giao dịch", 40); Col("status", "Trạng thái", 45); Col("note", "Ghi chú", 55); Col("id", "ID", 70);
            grid.Columns["id"].DefaultCellStyle.ForeColor = Theme.Muted; grid.Columns["id"].DefaultCellStyle.Font = Theme.Small;
            grid.Controls.Add(chkAll);
            grid.ColumnWidthChanged += (s, e) => PlaceHeaderCheck();
            grid.SizeChanged += (s, e) => PlaceHeaderCheck();
            grid.HandleCreated += (s, e) => BeginInvoke((Action)PlaceHeaderCheck);
            chkAll.CheckedChanged += (s, e) =>
            {
                if (filling) return;
                grid.EndEdit();
                foreach (DataGridViewRow r in grid.Rows) r.Cells[0].Value = chkAll.Checked;
            };
            grid.CurrentCellDirtyStateChanged += (s, e) => { if (grid.CurrentCell is DataGridViewCheckBoxCell && grid.IsCurrentCellDirty) grid.CommitEdit(DataGridViewDataErrorContexts.Commit); };
            grid.CellValueChanged += (s, e) =>
            {
                if (e.RowIndex < 0 || e.ColumnIndex != 0 || filling) return;
                var id = V.Str(grid.Rows[e.RowIndex].Cells["id"].Value);
                if (grid.Rows[e.RowIndex].Cells[0].Value is bool b && b) checkedIds.Add(id); else checkedIds.Remove(id);
                UpdateCount();
            };
            // Trạng thái: viên màu giống BE (Tạo mới xanh thép, Tạo mới đã đồng bộ xanh lá, Cập nhật vàng, Đã đồng bộ xanh đậm)
            grid.CellPainting += (s, e) =>
            {
                if (e.RowIndex < 0 || grid.Columns[e.ColumnIndex].Name != "status") return;
                e.PaintBackground(e.CellBounds, (e.State & DataGridViewElementStates.Selected) != 0);
                var st = grid.Rows[e.RowIndex].Tag is Row r ? V.Int(r["Status"]) : 0;
                TxStatus.DrawPill(e.Graphics, new Rectangle(e.CellBounds.X + 6, e.CellBounds.Y, e.CellBounds.Width - 12, e.CellBounds.Height), st, Theme.Small);
                e.Handled = true;
            };
        }

        void PlaceHeaderCheck()
        {
            if (grid.Columns.Count == 0) return;
            var rect = grid.GetCellDisplayRectangle(0, -1, true);
            chkAll.Location = new Point(rect.X + (rect.Width - chkAll.Width) / 2, rect.Y + (rect.Height - chkAll.Height) / 2);
            chkAll.BackColor = grid.ColumnHeadersDefaultCellStyle.BackColor;
            chkAll.BringToFront();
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
            var visible = new HashSet<string>(allRows.Select(r => V.Str(r["Id"])));
            var ids = allRows.Select(r => V.Str(r["Id"])).Where(checkedIds.Contains).ToList();
            if (ids.Count == 0 && SelectedId != null) ids.Add(SelectedId);
            return ids;
        }

        string SelectedId => grid.CurrentRow == null ? null : V.Str(grid.CurrentRow.Cells["id"].Value);

        void UpdateCount()
        {
            int n = allRows.Count(r => checkedIds.Contains(V.Str(r["Id"])));
            lblCount.Text = $"{allRows.Count} giao dịch" + (n > 0 ? $"  ·  đã tick {n}" : "");
            btnUpload.Text = n > 0 ? $"Upload ({n})" : "Upload";
        }

        public async Task LoadAsync()
        {
            if (!Db.Ready) { lblCount.Text = "Chưa đọc được DB: " + Db.Error; return; }
            if (loading) { reloadPending = true; return; }   // đang tải: tải lại sau với bộ lọc mới nhất
            reloadPending = false;
            loading = true;
            UpdateBanner();
            var keep = SelectedId;
            string where = " WHERE 1=1"; var p = new List<object>();
            var search = txtSearch.Text.Trim();
            if (search != "") { where += " AND (t.Id LIKE @s OR t.Code LIKE @s)"; p.Add("@s"); p.Add("%" + search + "%"); }
            var sf = StatusFilters[Math.Max(0, cboStatus.SelectedIndex)];
            if (sf.Where == "MISSING") where += Tx.MissingDataWhere();
            else if (sf.Where.Contains("UploadTransactionQueues") && !Db.TableExists("UploadTransactionQueues")) { } else where += sf.Where;
            // Ngày chọn là giờ VN, RecordAt lưu UTC: lọc [Từ ngày 00:00, Đến ngày + 1 ngày 00:00) giờ VN
            var dFrom = dtFrom.Value.Date; var dTo = dtTo.Value.Date;
            if (dTo < dFrom) { var tmp = dFrom; dFrom = dTo; dTo = tmp; }
            if (dateOn && search == "") { where += " AND t.RecordAt >= @from"; p.Add("@from"); p.Add(V.UtcSql(dFrom)); }
            if (dateOn && search == "") { where += " AND t.RecordAt < @to"; p.Add("@to"); p.Add(V.UtcSql(dTo.AddDays(1))); }
            List<Row> rows = null; string error = null; HashSet<string> d = new HashSet<string>();
            bool onlyMissingVideo = sf.Name == "Đếm ngược thiếu video";
            Status("Đang tải danh sách giao dịch...");
            await Task.Run(() =>
            {
                try
                {
                    var raw = Db.TableExists("UploadTransactionQueues")
                        ? ", (SELECT COUNT(*) FROM UploadTransactionQueues q WHERE q.TransactionId = t.Id) AS RawTotal, (SELECT COUNT(*) FROM UploadTransactionQueues q WHERE q.TransactionId = t.Id AND q.Status IN (1, 3)) AS RawBad"
                        : ", 0 AS RawTotal, 0 AS RawBad";
                    rows = Db.Query($"SELECT t.Id, t.Code, t.RecordAt, t.LayoutId, t.FrameId, t.Status, t.IsSelfBooth, t.CaptureMode, t.CreatedTime, t.PurchaseDuration, t.CaptureDuration, t.EditDuration{raw} FROM Transactions t{where} ORDER BY t.RecordAt DESC LIMIT 5000", p.ToArray());
                    foreach (var r in rows) r["Mp4Missing"] = V.Int(r["CaptureMode"]) == 1 && Tx.Mp4Missing(V.Str(r["Id"]));
                    if (onlyMissingVideo) rows = rows.Where(r => (bool)r["Mp4Missing"]).ToList();
                    d = Tx.DuplicateCodes();
                }
                catch (Exception ex) { error = ex.Message; }
            });
            loading = false;
            if (reloadPending) { await LoadAsync(); return; }
            if (error != null) { Status("Lỗi đọc DB: " + error); lblCount.Text = "Lỗi đọc DB: " + error; return; }
            allRows = rows; dups = d;
            int idx = keep == null ? -1 : allRows.FindIndex(r => V.Str(r["Id"]) == keep);
            ShowRows(idx >= 0 ? idx / PageSize + 1 : 1, keep);
            Status(allRows.Count >= 5000 ? "Hiện 5000 giao dịch mới nhất, lọc thêm để thu hẹp." : "Sẵn sàng");
        }

        int TotalPages => Math.Max(1, (allRows.Count + PageSize - 1) / PageSize);

        void ShowRows(int p, string keep = null)
        {
            grid.EndEdit();
            page = Math.Max(1, Math.Min(TotalPages, p));
            filling = true;
            grid.SuspendLayout();
            grid.Rows.Clear();
            foreach (var r in allRows.Skip((page - 1) * PageSize).Take(PageSize))
            {
                var id = V.Str(r["Id"]);
                var date = V.Local(r["RecordAt"]);
                var note = new List<string>();
                bool dup = dups.Contains(V.Str(r["Code"]));
                if (dup) note.Add("⚠ Trùng mã");
                if (Tx.MissingData(r)) note.Add("⚠ Duration = 0 / trống");
                if (V.Bool(r["IsSelfBooth"])) note.Add("Selfbooth");
                if (V.Int(r["CaptureMode"]) == 1) note.Add((bool)r["Mp4Missing"] ? "⚠ Thiếu video" : "Video");
                int rawTotal = V.Int(r["RawTotal"]), rawBad = V.Int(r["RawBad"]);
                if (rawBad > 0) note.Add($"⚠ Ảnh gốc lỗi {rawBad}/{rawTotal}");
                int i = grid.Rows.Add(checkedIds.Contains(id), V.Str(r["Code"]), date?.ToString("dd/MM/yyyy HH:mm") ?? V.Str(r["RecordAt"]), "", string.Join(" · ", note), id);
                grid.Rows[i].Tag = r;
                grid.Rows[i].Cells["status"].ToolTipText = Tx.AutoRetryHint(r);
                if (note.Any(n => n.StartsWith("⚠"))) { grid.Rows[i].Cells["note"].Style.ForeColor = Theme.Orange; grid.Rows[i].Cells["note"].Style.SelectionForeColor = Theme.Orange; }
                if (dup) { grid.Rows[i].Cells["code"].Style.ForeColor = Theme.Red; grid.Rows[i].Cells["code"].Style.SelectionForeColor = Theme.Red; }
            }
            grid.ResumeLayout();
            chkAll.Checked = grid.Rows.Count > 0 && grid.Rows.Cast<DataGridViewRow>().All(x => x.Cells[0].Value is bool b && b);
            filling = false;
            PlaceHeaderCheck();
            var again = keep == null ? null : grid.Rows.Cast<DataGridViewRow>().FirstOrDefault(x => V.Str(x.Cells["id"].Value) == keep);
            if (again != null) grid.CurrentCell = again.Cells[1];
            lblPage.Text = $"Trang {page} / {TotalPages}";
            btnFirst.Enabled = btnPrev.Enabled = page > 1;
            btnNext.Enabled = btnLast.Enabled = page < TotalPages;
            UpdateCount();
        }

        async Task ShowDetailAsync()
        {
            var id = SelectedId;
            if (id == null) return;
            Diagnosis d = null; Bitmap img = null; string error = null;
            await Task.Run(() =>
            {
                try
                {
                    d = Tx.Diagnose(id);
                    var file = Path.Combine(Cfg.FolderImage, id, id + ".png");
                    if (File.Exists(file))
                        using (var full = PrintRender.LoadUnlocked(file))
                        {
                            double s = Math.Min(1.0, 700.0 / Math.Max(full.Width, full.Height));
                            img = new Bitmap(full, Math.Max(1, (int)(full.Width * s)), Math.Max(1, (int)(full.Height * s)));
                        }
                }
                catch (Exception ex) { error = ex.Message; }
            });
            using (var f = new Form { Text = "Chi tiết giao dịch " + id, StartPosition = FormStartPosition.CenterParent, ClientSize = new Size(1000, 640), Font = Theme.Font, BackColor = Theme.Bg, MinimizeBox = false })
            {
                var pic = new PictureBox { Dock = DockStyle.Left, Width = 340, SizeMode = PictureBoxSizeMode.Zoom, Image = img, BackColor = Color.FromArgb(241, 243, 247) };
                var advice = new Label { Dock = DockStyle.Top, Height = 70, Font = Theme.Bold, Padding = new Padding(14, 10, 14, 4) };
                var txt = new TextBox { Dock = DockStyle.Fill, Multiline = true, ReadOnly = true, ScrollBars = ScrollBars.Both, WordWrap = false, Font = Theme.Mono, BackColor = Color.White, BorderStyle = BorderStyle.None };
                if (error != null) { advice.Text = "Lỗi: " + error; advice.ForeColor = Theme.Red; }
                else
                {
                    var action = d.Action == "RegenVideo" ? "Bấm Upload (tool sẽ gen lại video)." : d.Action == "Push" ? "Bấm Upload." : d.Action == "RegenPush" ? "Bấm Upload (tool gen ảnh rồi đẩy)." :
                                 d.Action == "Blocked" ? "Tool không tự xử lý được, cần kiểm tra tay." : d.RawBad > 0 ? "Bấm Upload để đẩy lại ảnh gốc." : "Không cần làm gì.";
                    advice.Text = d.Summary + "\r\n→ " + action;
                    advice.ForeColor = d.Action == "Blocked" ? Theme.Red : d.Action == "None" ? (d.RawBad > 0 ? Theme.Orange : Theme.Green) : Theme.Blue;
                    txt.Text = string.Join("\r\n", d.Lines);
                }
                var right = new Panel { Dock = DockStyle.Fill, Padding = new Padding(12, 0, 0, 0) };
                right.Controls.Add(txt); right.Controls.Add(advice);
                f.Controls.Add(right); f.Controls.Add(pic);
                f.ShowDialog(this);
                img?.Dispose();
            }
        }

        void ShowLog()
        {
            using (var f = new Form { Text = "Nhật ký đẩy lại", StartPosition = FormStartPosition.CenterParent, ClientSize = new Size(1000, 600), Font = Theme.Font, BackColor = Color.White, MinimizeBox = false })
            {
                f.Controls.Add(txtLog);
                f.ShowDialog(this);
                f.Controls.Remove(txtLog);
            }
        }

        void OpenFolder()
        {
            var id = SelectedId; if (id == null) return;
            var dir = Path.Combine(Cfg.FolderImage, id);
            if (Directory.Exists(dir)) Process.Start("explorer.exe", "\"" + dir + "\"");
            else MessageBox.Show(this, "Không có thư mục ảnh:\r\n" + dir, "Mở thư mục");
        }

        void SetBusy(bool on, int max = 0)
        {
            busy = on;
            btnUpload.Enabled = btnMore.Enabled = !on;
            btnCancel.Enabled = on; btnCancel.BackColor = on ? Color.Crimson : Color.FromArgb(232, 234, 240);
            progress.Visible = on;
            if (on) { progress.Maximum = Math.Max(1, max); progress.Value = 0; lblStatus.Text = $"Đang xử lý 0/{max}..."; }
        }

        bool ConfirmApiUrl()
        {
            if (!Cfg.ApiUrlWrong) return true;
            var a = MessageBox.Show(this, $"BE đang trỏ ApiUrl = {Cfg.BeApiUrl}\r\nAdmin đúng là {Cfg.ExpectedApiUrl}\r\n\r\nĐẩy qua BE thì dữ liệu sẽ lên SAI server. Nên sửa Web.config của BE trước.\r\n\r\nVẫn đẩy?", "Sai server", MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2);
            if (a == DialogResult.Yes) Log.Ui("Người dùng vẫn đẩy dù BE trỏ " + Cfg.BeApiUrl);
            return a == DialogResult.Yes;
        }

        async Task BatchAsync(string mode)
        {
            if (busy) return;
            var ids = TargetIds();
            if (ids.Count == 0) { MessageBox.Show(this, "Tick hoặc chọn ít nhất 1 giao dịch.", "Chưa chọn"); return; }
            var title = mode == "Auto" ? "Tự xử lý" : mode == "Push" ? "Chỉ đẩy lại lên Admin" : mode == "Video" ? "Gen lại video đếm ngược" : "Gen lại ảnh + đẩy lên Admin";
            var extra = mode == "Auto" ? "\r\n- Đủ file thì đẩy, thiếu ảnh thì gen lại rồi đẩy, không xử lý được thì bỏ qua và ghi lý do.\r\n- Selfbooth: ảnh gốc lỗi / kẹt được đẩy lại." : "";
            if (mode == "Auto") extra += "\r\n- Duration = 0 / trống: sửa cả loạt thành 1 trước rồi mới đẩy.\r\n- Mã giao dịch trùng: đổi thành nhiều số 0 hơn (001 -> 0001) rồi mới đẩy.\r\n- Chụp đếm ngược thiếu video: gen lại video.";
            if (mode == "Video") extra = "\r\n- Chỉ làm giao dịch chụp đếm ngược chưa có {id}.mp4 và còn đủ file .avi.\r\n- Mỗi video BE gen ở nền, chờ tối đa 5 phút.";
            else extra += "\r\n- Bỏ qua giao dịch đã lên Admin.\r\n- Giao dịch video: gửi lệnh rồi đi tiếp, cuối lượt chờ chung BE gen video tối đa 3 phút.";
            if (mode == "Push") extra += "\r\n- Thiếu ảnh .png thì bỏ qua (dùng Gen lại + đẩy).";
            if (MessageBox.Show(this, $"{title} cho {ids.Count} giao dịch?{extra}", title, MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            if (!ConfirmApiUrl()) return;

            cts = new CancellationTokenSource(); var ct = cts.Token;
            SetBusy(true, ids.Count);
            Log.Ui($"===== {title}: {ids.Count} giao dịch =====");
            int ok = 0, fail = 0, skip = 0, raw = 0;
            var pending = new List<string>(); var filledIds = new HashSet<string>();
            await Task.Run(() =>
            {
                // Sửa Duration = 0 / trống cho cả loạt trước (chỉ sửa DB local), rồi mới đẩy
                if (mode == "Auto")
                {
                    int filled = 0;
                    Ui(() => Status($"Đang sửa Duration = 0 / trống cho {ids.Count} giao dịch..."));
                    foreach (var fid in ids)
                    {
                        try { var fp = Tx.PlanFill(fid); if (fp != null && Tx.ApplyFill(fp)) { filled++; filledIds.Add(fid); } }
                        catch (Exception ex) { Log.Ui($"  Sửa Duration {fid} lỗi: {ex.Message}"); }
                    }
                    Log.Ui($"  Đã sửa Duration cho {filled} giao dịch.");
                }
                for (int i = 0; i < ids.Count; i++)
                {
                    if (ct.IsCancellationRequested) { Log.Ui("Đã dừng theo yêu cầu."); break; }
                    var id = ids[i]; int n = i + 1;
                    Ui(() => Status($"[{n}/{ids.Count}] {title}: {id}"));
                    try
                    {
                        Outcome o;
                        if (mode == "Auto") { o = Tx.AutoFix(id, ct, s => Ui(() => Status(s)), false, false, filledIds.Contains(id)); raw += o.RawReset; }
                        else if (mode == "Push") o = Tx.Push(id, ct, s => Ui(() => Status(s)), false);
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
                                if (o.Ok) o = Tx.Push(id, ct, s => Ui(() => Status(s)), false);
                            }
                        }
                        Log.Ui($"  [{n}] {id}: {o.Message}");
                        if (o.Pending) pending.Add(id); else if (o.Skipped) skip++; else if (o.Ok) ok++; else fail++;
                    }
                    catch (Exception ex) { fail++; Log.Ui($"  [{n}] {id} LỖI: {ex.Message}"); }
                    int done = n; Ui(() => { progress.Value = Math.Min(progress.Maximum, done); lblStatus.Text = $"Đã xử lý giao dịch {done}/{ids.Count}  ·  {ok} thành công, {fail} lỗi, {skip} bỏ qua"; });
                }
                // Chờ chung các giao dịch video BE đang gen ở nền (tối đa 3 phút cho cả loạt)
                if (pending.Count > 0)
                {
                    var deadline = DateTime.Now.AddMinutes(3);
                    var left = new List<string>(pending);
                    while (left.Count > 0 && DateTime.Now < deadline && !ct.IsCancellationRequested)
                    {
                        foreach (var pid in left.ToList())
                        {
                            var pr = Tx.GetRow(pid);
                            if (pr != null && V.Int(pr["Status"]) == 4) { left.Remove(pid); ok++; Log.Ui($"  {pid}: video đã gen xong, đã lên Admin."); }
                        }
                        int l = left.Count;
                        Ui(() => { lblStatus.Text = $"Đang chờ BE gen video và đẩy: còn {l}/{pending.Count} (tối đa tới {deadline:HH:mm:ss})  ·  {ok} thành công, {fail} lỗi, {skip} bỏ qua"; });
                        if (left.Count > 0) ct.WaitHandle.WaitOne(3000);
                    }
                    foreach (var pid in left) { fail++; Log.Ui($"  {pid}: BE chưa gen xong video / chưa lên Admin sau 3 phút. Bấm Upload lại sau."); }
                }
                if (raw > 0) { var up = Tx.UploadQueue(); Log.Ui($"  Đẩy {raw} ảnh gốc selfbooth: upload-image -> {up.Code}"); }
            });
            Log.Ui($"===== Xong: {ok} thành công, {fail} lỗi, {skip} bỏ qua / không cần làm =====");
            bool cancelled = ct.IsCancellationRequested;
            SetBusy(false);
            lblStatus.Text = (cancelled ? "ĐÃ HUỶ" : "XONG") + $" ({ok + fail + skip}/{ids.Count})  ·  {ok} thành công, {fail} lỗi, {skip} bỏ qua";
            Status($"{title}: {ok} thành công, {fail} lỗi, {skip} bỏ qua.");
            await LoadAsync();
            MessageBox.Show(this, $"{title}\r\n\r\nThành công: {ok}\r\nLỗi: {fail}\r\nBỏ qua / không cần làm: {skip}" + (raw > 0 ? $"\r\nẢnh gốc selfbooth đẩy lại: {raw} file" : "") + "\r\n\r\nChi tiết: Thêm → Xem nhật ký.", "Xong", MessageBoxButtons.OK, fail > 0 ? MessageBoxIcon.Warning : MessageBoxIcon.Information);
        }

        async Task RawAsync()
        {
            if (busy) return;
            if (!Db.TableExists("UploadTransactionQueues")) { MessageBox.Show(this, "Bản BE trên máy chưa có bảng UploadTransactionQueues.", "Ảnh gốc"); return; }
            grid.EndEdit();
            var ids = allRows.Select(r => V.Str(r["Id"])).Where(checkedIds.Contains).ToList();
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

        async Task FillAsync()
        {
            if (busy) return;
            var ids = TargetIds();
            if (ids.Count == 0) { MessageBox.Show(this, "Tick hoặc chọn ít nhất 1 giao dịch.", "Vá dữ liệu"); return; }
            var plans = new List<FillPlan>();
            await Task.Run(() => { foreach (var id in ids) { var pl = Tx.PlanFill(id); if (pl != null) plans.Add(pl); } });
            var ok = plans;
            if (ok.Count == 0) { MessageBox.Show(this, "Các giao dịch đã chọn không có Purchase / Capture / EditDuration = 0 hoặc trống (hoặc đã đồng bộ).", "Sửa Duration"); return; }
            var text = string.Join("\r\n", ok.Take(15).Select(x => x.Text)) + (ok.Count > 15 ? $"\r\n... và {ok.Count - 15} giao dịch nữa" : "");
            if (MessageBox.Show(this, $"Sửa {ok.Count} giao dịch (sửa DB local: Duration 0 -> 1, Status = 1 để service BE đẩy lại)?\r\n\r\n{text}", "Sửa Duration = 0", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            int done = 0;
            await Task.Run(() => { foreach (var x in ok) { try { if (Tx.ApplyFill(x)) done++; } catch (Exception ex) { Log.Ui($"Vá {x.Code} lỗi: {ex.Message}"); } } });
            Status($"Đã sửa {done} giao dịch.");
            await LoadAsync();
            MessageBox.Show(this, $"Đã sửa {done}/{ok.Count} giao dịch, Status -> 1.\r\nService BE sẽ tự đẩy lại các giao dịch tạo trong 5 ngày gần nhất; giao dịch cũ hơn thì bấm Upload.", "Vá dữ liệu");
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
