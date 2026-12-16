using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace FunStudioTool
{
    // Trạng thái giao dịch: chữ + màu giống form Sync Transaction của BE (FunStudioUpdate)
    public static class TxStatus
    {
        public static string Text(int s) => s == 1 ? "Tạo mới" : s == 2 ? "Tạo mới đã đồng bộ" : s == 3 ? "Cập nhật" : s == 4 ? "Đã đồng bộ" : "Chưa rõ";
        public static Color Back(int s) => s == 1 ? Color.SteelBlue : s == 2 ? Color.MediumSeaGreen : s == 3 ? Color.Khaki : s == 4 ? Color.SeaGreen : Color.Gainsboro;
        public static Color Fore(int s) => s == 3 || s == 0 ? Color.Black : Color.White;

        public static void DrawPill(Graphics g, Rectangle r, int status, Font font)
        {
            var text = Text(status);
            var size = TextRenderer.MeasureText(text, font);
            var pill = new Rectangle(r.X, r.Y + (r.Height - 24) / 2, Math.Min(r.Width, size.Width + 16), 24);
            g.SmoothingMode = SmoothingMode.AntiAlias;
            using (var path = Theme.Round(pill, 11)) using (var b = new SolidBrush(Back(status))) g.FillPath(b, path);
            TextRenderer.DrawText(g, text, font, pill, Fore(status), TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis);
        }
    }

    // In lại ảnh của giao dịch trong DB (giống form Printing của BE): chọn giao dịch, xem ảnh in, chọn số lượng, In.
    public class TxPrintPage : UserControl
    {
        readonly TextBox txtSearch = new TextBox { Font = Theme.Font, Dock = DockStyle.Fill, Margin = new Padding(0, 0, 8, 0) };
        readonly ComboBox cboDate = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Font = Theme.Font, Width = 104, Margin = new Padding(0) };
        readonly ListBox list = new ListBox { Dock = DockStyle.Fill, Font = Theme.Font, IntegralHeight = false, BorderStyle = BorderStyle.None, ItemHeight = 56, DrawMode = DrawMode.OwnerDrawFixed };
        readonly Label lblListInfo = new Label { Dock = DockStyle.Bottom, Height = 26, Font = Theme.Small, ForeColor = Theme.Muted, TextAlign = ContentAlignment.BottomLeft };
        readonly PictureBox preview = new PictureBox { Dock = DockStyle.Fill, SizeMode = PictureBoxSizeMode.Zoom, BackColor = Color.FromArgb(241, 243, 247) };
        readonly Label lblPvTitle = new Label { Dock = DockStyle.Top, Height = 34, Font = Theme.H2, AutoEllipsis = true };
        readonly Label lblPvInfo = new Label { Dock = DockStyle.Bottom, Height = 28, Font = Theme.Small, ForeColor = Theme.Muted, TextAlign = ContentAlignment.BottomLeft, AutoEllipsis = true };
        readonly Label lblCount = new Label { Font = new Font("Segoe UI Semibold", 26f), TextAlign = ContentAlignment.MiddleCenter, Size = new Size(110, 56), Margin = new Padding(0), BackColor = Color.White };
        readonly Button btnMinus = Theme.Btn("−", null, 56), btnPlus = Theme.Btn("+", null, 56);
        readonly Label lblUnit = new Label { AutoSize = true, Font = Theme.Small, ForeColor = Theme.Muted, Margin = new Padding(0, 6, 0, 0) };
        readonly Label lblRule = new Label { AutoSize = false, Width = 290, Height = 60, Font = Theme.Small, ForeColor = Theme.Muted, Margin = new Padding(0, 4, 0, 10) };
        readonly CheckBox chkMatte = new CheckBox { Text = "In mờ (matte)", AutoSize = true, Font = Theme.Font, Margin = new Padding(0, 0, 0, 10) };
        readonly Label lblPackages = new Label { AutoSize = false, Width = 290, Height = 0, Font = Theme.Small, ForeColor = Theme.Blue, Margin = new Padding(0, 0, 0, 8) };
        readonly Button btnPrint = new Button { Text = "IN", Dock = DockStyle.Bottom, Height = 64, FlatStyle = FlatStyle.Flat, BackColor = Theme.Accent, ForeColor = Color.White, Font = new Font("Segoe UI Semibold", 14f), Cursor = Cursors.Hand, UseVisualStyleBackColor = false };
        readonly Label lblResult = new Label { Dock = DockStyle.Bottom, Height = 52, Font = Theme.Small, TextAlign = ContentAlignment.MiddleLeft };
        List<Row> rows = new List<Row>();
        Row current; int count = 1; int version; bool busy;
        public Action<string> Status = s => { };
        public Action External;

        // Chia đôi giống form BE: chỉ layout 1, 12, 13, 14
        bool Is2x6 => current != null && Tx.HalvesCopies(current["LayoutId"]);
        // Khổ giấy theo Layouts.FrameId (enum Frame của BE). Chỉ 2x6 (FrameId 1) mới chia đôi số bản như form in BE;
        // layout 16/17/18 là 620 (6x20), gửi đúng số bản. Layout không có trên máy thì theo danh sách chia đôi của form BE (1, 12, 13, 14).
        static readonly string[] PaperNames = { "?", "2x6", "4x6", "6x20 (620)", "Thẻ", "4x8", "8x32", "AI", "Mini", "Ảnh thẻ", "Sticker", "6x8" };
        static string Paper(Row r)
        {
            int f = V.Int(r["PaperFrame"]);
            if (f > 0 && f < PaperNames.Length) return PaperNames[f];
            return new long[] { 1, 12, 13, 14 }.Contains(V.Long(r["LayoutId"])) ? "2x6" : "4x6";
        }
        bool IsSelfBooth => current != null && V.Bool(current["IsSelfBooth"]);

        public TxPrintPage()
        {
            BackColor = Theme.Bg; Padding = new Padding(24, 20, 24, 20); Font = Theme.Font;

            var header = new Panel { Dock = DockStyle.Top, Height = 72 };
            var htext = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.TopDown, WrapContents = false };
            htext.Controls.Add(Theme.Title("In lại ảnh giao dịch", Theme.H1));
            htext.Controls.Add(Theme.Hint("Chọn giao dịch bên trái, kiểm tra ảnh, chọn số lượng rồi bấm In. BE in đúng layout / máy in của giao dịch."));
            var btnExt = Theme.Btn("In ảnh ngoài  →", null); btnExt.Dock = DockStyle.Right; btnExt.AutoSize = false; btnExt.Width = 170; btnExt.Margin = new Padding(0);
            btnExt.Click += (s, e) => External?.Invoke();
            var extWrap = new Panel { Dock = DockStyle.Right, Width = 170, Padding = new Padding(0, 6, 0, 22) };
            extWrap.Controls.Add(btnExt);
            header.Controls.Add(htext); header.Controls.Add(extWrap);

            var grid = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 3, RowCount = 1, Padding = new Padding(0, 6, 0, 0) };
            grid.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 360));
            grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            grid.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 340));

            // Cột 1: danh sách giao dịch
            var listCard = new Card { Dock = DockStyle.Fill, Margin = new Padding(0, 0, 14, 0) };
            cboDate.Items.AddRange(new object[] { "Hôm nay", "3 ngày", "7 ngày", "30 ngày", "Mọi ngày" });
            cboDate.SelectedIndex = 4;
            var top = new TableLayoutPanel { Dock = DockStyle.Top, Height = 36, ColumnCount = 2, BackColor = Theme.Card };
            top.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100)); top.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            top.Controls.Add(txtSearch, 0, 0); top.Controls.Add(cboDate, 1, 0);
            var listWrap = new Panel { Dock = DockStyle.Fill, Padding = new Padding(1), BackColor = Theme.Border };
            listWrap.Controls.Add(list);
            var gap = new Panel { Dock = DockStyle.Top, Height = 8, BackColor = Theme.Card };
            listCard.Controls.Add(listWrap); listCard.Controls.Add(gap); listCard.Controls.Add(top);
            listCard.Controls.Add(lblListInfo);
            listCard.Controls.Add(new Label { Text = "1 · Giao dịch", Font = Theme.H2, Dock = DockStyle.Top, Height = 34 });

            // Cột 2: ảnh in
            var pvCard = new Card { Dock = DockStyle.Fill, Margin = new Padding(0, 0, 14, 0) };
            var pvWrap = new Panel { Dock = DockStyle.Fill, BackColor = Color.FromArgb(241, 243, 247), Padding = new Padding(16) };
            pvWrap.Controls.Add(preview);
            pvCard.Controls.Add(pvWrap); pvCard.Controls.Add(lblPvInfo); pvCard.Controls.Add(lblPvTitle);
            lblPvTitle.Text = "Ảnh in";

            // Cột 3: số lượng + in
            var optCard = new Card { Dock = DockStyle.Fill, Margin = new Padding(0) };
            var opts = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.TopDown, WrapContents = false, BackColor = Theme.Card };
            opts.Controls.Add(new Label { Text = "2 · Số lượng in", Font = Theme.H2, AutoSize = true, Margin = new Padding(0, 0, 0, 14) });
            var counter = new FlowLayoutPanel { AutoSize = true, WrapContents = false, Margin = new Padding(0, 0, 0, 4), BackColor = Theme.Card };
            foreach (var b in new[] { btnMinus, btnPlus }) { b.Height = 56; b.Font = new Font("Segoe UI Semibold", 18f); b.Margin = new Padding(0); }
            counter.Controls.Add(btnMinus); counter.Controls.Add(lblCount); counter.Controls.Add(btnPlus);
            opts.Controls.Add(counter);
            opts.Controls.Add(lblUnit);
            opts.Controls.Add(lblRule);
            opts.Controls.Add(lblPackages);
            opts.Controls.Add(chkMatte);
            optCard.Controls.Add(opts);
            optCard.Controls.Add(lblResult);
            optCard.Controls.Add(btnPrint);
            btnPrint.FlatAppearance.BorderSize = 0;
            btnPrint.FlatAppearance.MouseOverBackColor = Theme.AccentDark;

            grid.Controls.Add(listCard, 0, 0); grid.Controls.Add(pvCard, 1, 0); grid.Controls.Add(optCard, 2, 0);
            Controls.Add(grid);
            Controls.Add(header);

            txtSearch.HandleCreated += (s, e) => SendMessage(txtSearch.Handle, 0x1501, (IntPtr)1, "Tìm mã / Id giao dịch...");
            list.DrawItem += DrawItem;
            txtSearch.KeyDown += async (s, e) => { if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; await LoadAsync(); } };
            txtSearch.TextChanged += async (s, e) => { if (txtSearch.Text.Length == 0 || txtSearch.Text.Length >= 3) await LoadAsync(); };
            cboDate.SelectedIndexChanged += async (s, e) => await LoadAsync();
            list.SelectedIndexChanged += async (s, e) => await SelectAsync();
            btnMinus.Click += (s, e) => SetCount(count - Step);
            btnPlus.Click += (s, e) => SetCount(count + Step);
            btnPrint.Click += async (s, e) => await PrintAsync();
            preview.DoubleClick += (s, e) => { if (current != null) { var dir = Path.Combine(Cfg.FolderImage, V.Str(current["Id"])); if (Directory.Exists(dir)) System.Diagnostics.Process.Start("explorer.exe", "\"" + dir + "\""); } };
            SetCount(1);
        }

        [System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
        static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, string lParam);

        int Step => Is2x6 ? 2 : 1;
        const int Max = 10;

        void DrawItem(object sender, DrawItemEventArgs e)
        {
            if (e.Index < 0 || e.Index >= rows.Count) return;
            var g = e.Graphics; var r = rows[e.Index];
            bool sel = (e.State & DrawItemState.Selected) != 0;
            using (var b = new SolidBrush(sel ? Color.FromArgb(253, 236, 242) : Color.White)) g.FillRectangle(b, e.Bounds);
            if (sel) using (var b = new SolidBrush(Theme.Accent)) g.FillRectangle(b, e.Bounds.X, e.Bounds.Y, 4, e.Bounds.Height);
            using (var pen = new Pen(Color.FromArgb(238, 240, 245))) g.DrawLine(pen, e.Bounds.X, e.Bounds.Bottom - 1, e.Bounds.Right, e.Bounds.Bottom - 1);
            var d = V.Local(r["RecordAt"]);
            int x = e.Bounds.X + 14, w = e.Bounds.Width - 24;
            TextRenderer.DrawText(g, V.Str(r["Code"]), Theme.Bold, new Rectangle(x, e.Bounds.Y + 5, w, 26), Theme.Text, TextFormatFlags.Left | TextFormatFlags.EndEllipsis);
            var kind = Paper(r) + "  ·  layout " + r["LayoutId"];
            if (V.Bool(r["IsSelfBooth"])) kind += " · Selfbooth";
            TextRenderer.DrawText(g, $"{d?.ToString("dd/MM/yyyy HH:mm")}  ·  {kind}", Theme.Small, new Rectangle(x, e.Bounds.Y + 30, w, 24), Theme.Muted, TextFormatFlags.Left | TextFormatFlags.EndEllipsis);
        }

        public async Task LoadAsync()
        {
            if (!Db.Ready) { lblListInfo.Text = "Chưa đọc được DB: " + Db.Error; return; }
            int days = new[] { 0, 2, 6, 29, -1 }[Math.Max(0, cboDate.SelectedIndex)];
            var search = txtSearch.Text.Trim();
            List<Row> result = null;
            await Task.Run(() =>
            {
                try
                {
                    string where = "WHERE IFNULL(t.LayoutId, 0) > 0"; var p = new List<object>();
                    if (search != "") { where += " AND (t.Id LIKE @s OR t.Code LIKE @s)"; p.Add("@s"); p.Add("%" + search + "%"); }
                    else if (days >= 0) { where += " AND t.RecordAt >= @f"; p.Add("@f"); p.Add(V.UtcSql(DateTime.Today.AddDays(-days))); }
                    result = Db.Query($"SELECT t.Id, t.Code, t.RecordAt, t.LayoutId, t.FrameId, t.Status, t.IsSelfBooth, t.IsPrintingMatte, (SELECT l.FrameId FROM Layouts l WHERE l.Id = t.LayoutId) AS PaperFrame FROM Transactions t {where} ORDER BY t.RecordAt DESC LIMIT 500", p.ToArray());
                    result = result.Where(r => File.Exists(ImagePath(r))).ToList();
                }
                catch { result = new List<Row>(); }
            });
            // Không có giao dịch trong khoảng ngày: tự mở rộng
            var keep = current == null ? null : V.Str(current["Id"]);
            rows = result;
            list.BeginUpdate(); list.Items.Clear(); foreach (var r in rows) list.Items.Add(V.Str(r["Code"])); list.EndUpdate();
            lblListInfo.Text = rows.Count == 0 ? "Không có giao dịch nào còn ảnh in." : $"{rows.Count} giao dịch có ảnh in" + (rows.Count >= 500 ? " (500 mới nhất)" : "");
            int idx = keep == null ? -1 : rows.FindIndex(r => V.Str(r["Id"]) == keep);
            if (rows.Count > 0) list.SelectedIndex = Math.Max(0, idx);
            else { current = null; SetPreview(null); UpdateUi(); }
        }

        static string ImagePath(Row r) => Path.Combine(Cfg.FolderImage, V.Str(r["Id"]), V.Str(r["Id"]) + ".png");

        async Task SelectAsync()
        {
            if (list.SelectedIndex < 0 || list.SelectedIndex >= rows.Count) return;
            current = rows[list.SelectedIndex];
            int v = ++version;
            chkMatte.Checked = false;   // form BE luôn in bóng
            SetCount(Is2x6 ? 2 : 1);
            lblResult.Text = "";
            lblPvTitle.Text = V.Str(current["Code"]);
            string packages = null; Bitmap img = null; Size full = Size.Empty;
            var row = current;
            await Task.Run(() =>
            {
                try
                {
                    using (var f = PrintRender.LoadUnlocked(ImagePath(row)))
                    {
                        full = f.Size;
                        double s = Math.Min(1.0, 1400.0 / Math.Max(f.Width, f.Height));
                        img = new Bitmap(f, Math.Max(1, (int)(f.Width * s)), Math.Max(1, (int)(f.Height * s)));
                    }
                }
                catch { }
                if (V.Bool(row["IsSelfBooth"]))
                    try { packages = string.Join("\r\n", Tx.Packages(V.Str(row["Id"])).Where(p => V.Int(p["NumberOfPrint"]) > 0).Select((p, i) => $"Khung {i + 1}: layout {p["LayoutId"]}, {p["NumberOfPrint"]} bản")); } catch { }
            });
            if (v != version) { img?.Dispose(); return; }
            SetPreview(img);
            var kind = "Khổ " + Paper(row);
            lblPvInfo.Text = $"{kind}  ·  layout {row["LayoutId"]}  ·  {full.Width}x{full.Height}  ·  {V.Local(row["RecordAt"])?.ToString("dd/MM/yyyy HH:mm")}  ·  {TxStatus.Text(V.Int(row["Status"]))}";
            lblPackages.Text = packages == null ? "" : "Selfbooth: BE in theo gói chụp đã lưu:\r\n" + (packages == "" ? "(không có gói chụp, không in được)" : packages);
            lblPackages.Height = packages == null ? 0 : 20 + 18 * Math.Max(1, packages.Split('\n').Length);
            UpdateUi();
        }

        void SetPreview(Bitmap img) { var old = preview.Image; preview.Image = img; old?.Dispose(); }

        void SetCount(int n)
        {
            int min = Step;
            count = Math.Max(min, Math.Min(Max, n));
            if (Is2x6 && count % 2 != 0) count++;
            UpdateUi();
        }

        void UpdateUi()
        {
            lblCount.Text = count.ToString();
            btnMinus.Enabled = !IsSelfBooth && count > Step;
            btnPlus.Enabled = !IsSelfBooth && count < Max;
            lblUnit.Text = Is2x6 ? "dải ảnh 2x6" : "tờ ảnh";
            lblRule.Text = current == null ? "" : IsSelfBooth ? "Giao dịch selfbooth: số lượng theo gói chụp, không chỉnh ở đây."
                : Is2x6 ? $"Khung 2x6: 1 tờ in ra 2 dải, nên chỉ in số chẵn (tối thiểu 2, tối đa {Max}). Sẽ in {count / 2} tờ."
                : $"Tối đa {Max} tờ mỗi lần in.";
            btnPrint.Enabled = current != null && !busy;
            btnPrint.BackColor = btnPrint.Enabled ? Theme.Accent : Color.FromArgb(230, 200, 210);
            btnPrint.Text = current == null ? "Chọn giao dịch để in" : busy ? "Đang gửi lệnh in..." : IsSelfBooth ? "IN THEO GÓI CHỤP" : Is2x6 ? $"IN {count} DẢI ẢNH  ({count / 2} tờ)" : $"IN {count} TỜ ẢNH";
        }

        async Task PrintAsync()
        {
            if (current == null || busy) return;
            var id = V.Str(current["Id"]);
            (string Json, string Summary) body;
            try { body = Tx.PrintBody(id, count, chkMatte.Checked); }
            catch (Exception ex) { lblResult.ForeColor = Theme.Red; lblResult.Text = ex.Message; return; }
            busy = true; UpdateUi();
            lblResult.ForeColor = Theme.Muted; lblResult.Text = "Đang gửi lệnh in tới BE...";
            Status("Đang in " + current["Code"] + "...");
            var res = await Task.Run(() => Be.Post("api/print/printimage", body.Json, "Print", 300));
            Log.Ui($"In lại {id} ({body.Summary.Split('\r')[0]}) -> {res.Code}");
            busy = false; UpdateUi();
            lblResult.ForeColor = res.Ok ? Theme.Green : Theme.Red;
            lblResult.Text = res.Ok ? "✓ Đã gửi lệnh in. Đợi máy in ra ảnh." : $"In lỗi {res.Code}: {Short(res.Body)}";
            Status(res.Ok ? "Đã gửi lệnh in." : "In lỗi " + res.Code);
        }

        static string Short(string s) { s = (s ?? "").Replace("\r", " ").Replace("\n", " "); return s.Length > 140 ? s.Substring(0, 140) + "..." : s; }
    }
}
