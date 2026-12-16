using System;
using System.Collections.Generic;
using System.Drawing;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace FunStudioTool
{
    // Danh sách giao dịch trong DB + ảnh in BE đã gen ({id}.png, {id}_2.png...). Ảnh chụp gốc chỉ hiện khi tick.
    public class DbImageBrowser : UserControl
    {
        // path, layoutId, frameId (0 = ảnh chụp gốc, không gắn layout)
        public event Action<string, long, int> ImagePicked;

        readonly TextBox txtSearch = new TextBox { Font = Theme.Font, Dock = DockStyle.Fill, Margin = new Padding(0, 0, 8, 0) };
        readonly ComboBox cboDate = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Font = Theme.Font, Width = 100, Margin = new Padding(0) };
        readonly ListBox list = new ListBox { Dock = DockStyle.Top, Height = 160, Font = Theme.Font, IntegralHeight = false, BorderStyle = BorderStyle.FixedSingle, ItemHeight = 28, DrawMode = DrawMode.OwnerDrawFixed };
        readonly CheckBox chkRaw = new CheckBox { Text = "Hiện cả ảnh chụp gốc", AutoSize = true, Font = Theme.Small, ForeColor = Theme.Muted, Dock = DockStyle.Right };
        readonly Label lblInfo = new Label { Dock = DockStyle.Fill, Font = Theme.Small, ForeColor = Theme.Muted, TextAlign = ContentAlignment.MiddleLeft, AutoEllipsis = true };
        readonly FlowLayoutPanel thumbs = new FlowLayoutPanel { Dock = DockStyle.Fill, AutoScroll = true, BackColor = Color.FromArgb(248, 249, 252), Padding = new Padding(4) };
        List<Row> rows = new List<Row>();
        Panel selectedTile; int loadVersion; bool loaded;

        public DbImageBrowser()
        {
            BackColor = Theme.Card; Font = Theme.Font;
            cboDate.Items.AddRange(new object[] { "Hôm nay", "3 ngày", "7 ngày", "30 ngày" });
            cboDate.SelectedIndex = 2;
            var top = new TableLayoutPanel { Dock = DockStyle.Top, Height = 34, ColumnCount = 2, BackColor = Theme.Card };
            top.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100)); top.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
            top.Controls.Add(txtSearch, 0, 0); top.Controls.Add(cboDate, 1, 0);
            var infoRow = new Panel { Dock = DockStyle.Top, Height = 30, BackColor = Theme.Card };
            infoRow.Controls.Add(lblInfo); infoRow.Controls.Add(chkRaw);
            var gap = new Panel { Dock = DockStyle.Top, Height = 6, BackColor = Theme.Card };
            Controls.Add(thumbs); Controls.Add(infoRow); Controls.Add(list); Controls.Add(gap); Controls.Add(top);

            txtSearch.HandleCreated += (s, e) => SendMessage(txtSearch.Handle, 0x1501, (IntPtr)1, "Tìm mã / Id giao dịch...");
            list.DrawItem += (s, e) =>
            {
                if (e.Index < 0 || e.Index >= rows.Count) return;
                bool sel = (e.State & DrawItemState.Selected) != 0;
                using (var b = new SolidBrush(sel ? Color.FromArgb(253, 236, 242) : Color.White)) e.Graphics.FillRectangle(b, e.Bounds);
                var r = rows[e.Index]; var d = V.Date(r["RecordAt"]);
                var rect = new Rectangle(e.Bounds.X + 6, e.Bounds.Y, e.Bounds.Width - 8, e.Bounds.Height);
                TextRenderer.DrawText(e.Graphics, $"{d?.ToString("dd/MM HH:mm")}   {r["Code"]}", Theme.Font, rect, Theme.Text, TextFormatFlags.VerticalCenter | TextFormatFlags.Left | TextFormatFlags.EndEllipsis);
            };
            txtSearch.KeyDown += async (s, e) => { if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; await LoadList(); } };
            txtSearch.TextChanged += async (s, e) => { if (txtSearch.Text.Length == 0 || txtSearch.Text.Length >= 3) await LoadList(); };
            cboDate.SelectedIndexChanged += async (s, e) => { if (loaded) await LoadList(); };
            list.SelectedIndexChanged += async (s, e) => await LoadThumbs();
            chkRaw.CheckedChanged += async (s, e) => await LoadThumbs();
        }

        [System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
        static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, string lParam);

        public async Task LoadList()
        {
            if (!Db.Ready) { lblInfo.Text = "Chưa đọc được DB: " + Db.Error; return; }
            loaded = true;
            int days = new[] { 0, 2, 6, 29 }[Math.Max(0, cboDate.SelectedIndex)];
            var search = txtSearch.Text.Trim();
            var from = DateTime.Today.AddDays(-days).ToString("yyyy-MM-dd");
            List<Row> result = null;
            await Task.Run(() =>
            {
                try
                {
                    result = search == ""
                        ? Db.Query("SELECT Id, Code, RecordAt, LayoutId, FrameId, Images FROM Transactions WHERE RecordAt >= @f ORDER BY RecordAt DESC LIMIT 500", "@f", from)
                        : Db.Query("SELECT Id, Code, RecordAt, LayoutId, FrameId, Images FROM Transactions WHERE Id LIKE @s OR Code LIKE @s ORDER BY RecordAt DESC LIMIT 500", "@s", "%" + search + "%");
                    // Chỉ giao dịch còn ảnh in trên máy
                    result = result.Where(r => File.Exists(Path.Combine(Cfg.FolderImage, V.Str(r["Id"]), V.Str(r["Id"]) + ".png"))).ToList();
                }
                catch { result = new List<Row>(); }
            });
            // Không có giao dịch trong khoảng ngày đang chọn: tự mở rộng (7 -> 30 ngày)
            if (result.Count == 0 && search == "" && cboDate.SelectedIndex < 3) { cboDate.SelectedIndex++; return; }
            rows = result;
            list.BeginUpdate(); list.Items.Clear(); foreach (var r in rows) list.Items.Add(V.Str(r["Code"])); list.EndUpdate();
            if (rows.Count > 0) list.SelectedIndex = 0;
            else { ClearThumbs(); lblInfo.Text = "Không có giao dịch nào còn ảnh in trong khoảng ngày này."; }
        }

        void ClearThumbs()
        {
            foreach (Control c in thumbs.Controls.Cast<Control>().ToList()) { foreach (var pb in c.Controls.OfType<PictureBox>()) pb.Image?.Dispose(); c.Dispose(); }
            thumbs.Controls.Clear(); selectedTile = null;
        }

        async Task LoadThumbs()
        {
            if (list.SelectedIndex < 0 || list.SelectedIndex >= rows.Count) return;
            var row = rows[list.SelectedIndex]; var id = V.Str(row["Id"]);
            int version = ++loadVersion;
            ClearThumbs();
            var dir = Path.Combine(Cfg.FolderImage, id);
            var printPattern = new Regex("^" + Regex.Escape(id) + @"(_\d+)?\.png$", RegexOptions.IgnoreCase);
            var items = new List<(string Path, bool Print)>();
            try
            {
                items.AddRange(Directory.GetFiles(dir, "*.png").Where(f => printPattern.IsMatch(Path.GetFileName(f))).OrderBy(f => f.Length).ThenBy(f => f).Select(f => (f, true)));
                if (chkRaw.Checked && Json.Parse(V.Str(row["Images"])) is object[] arr)
                    foreach (var img in arr)
                    {
                        var name = V.Str(Json.Get(img, "fileName"));
                        var f = Path.Combine(dir, name);
                        if (name != "" && File.Exists(f)) items.Add((f, false));
                    }
            }
            catch { }
            lblInfo.Text = $"{items.Count(i => i.Print)} ảnh in · layout {row["LayoutId"]} · bấm ảnh để chọn";
            foreach (var it in items)
            {
                if (version != loadVersion) return;
                Bitmap small = await Task.Run(() =>
                {
                    try
                    {
                        using (var full = PrintRender.LoadUnlocked(it.Path))
                        {
                            double s = Math.Min(1.0, 260.0 / Math.Max(full.Width, full.Height));
                            return new Bitmap(full, Math.Max(1, (int)(full.Width * s)), Math.Max(1, (int)(full.Height * s)));
                        }
                    }
                    catch { return null; }
                });
                if (version != loadVersion) { small?.Dispose(); return; }
                if (small == null) continue;
                var tile = new Panel { Width = 150, Height = 210, Margin = new Padding(4), BackColor = Color.White, Cursor = Cursors.Hand, Padding = new Padding(5) };
                var pb = new PictureBox { Dock = DockStyle.Fill, SizeMode = PictureBoxSizeMode.Zoom, Image = small, Cursor = Cursors.Hand };
                var cap = new Label { Dock = DockStyle.Bottom, Height = 20, Font = Theme.Small, ForeColor = Theme.Muted, AutoEllipsis = true, TextAlign = ContentAlignment.MiddleCenter,
                                      Text = it.Print ? Path.GetFileNameWithoutExtension(it.Path).Replace(id, "Ảnh in").Replace("_", " ") : "Ảnh chụp" };
                tile.Controls.Add(pb); tile.Controls.Add(cap);
                var path = it.Path; bool print = it.Print;
                void Pick()
                {
                    if (selectedTile != null && !selectedTile.IsDisposed) selectedTile.BackColor = Color.White;
                    selectedTile = tile; tile.BackColor = Theme.Accent;
                    ImagePicked?.Invoke(path, print ? V.Long(row["LayoutId"]) : 0, print ? V.Int(row["FrameId"]) : 0);
                }
                pb.Click += (s, e) => Pick(); tile.Click += (s, e) => Pick(); cap.Click += (s, e) => Pick();
                thumbs.Controls.Add(tile);
            }
        }
    }
}
