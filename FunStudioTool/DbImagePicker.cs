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
    // Chọn ảnh để in từ giao dịch trong DB: ảnh in BE đã gen ({id}.png, {id}_2.png...) và ảnh chụp gốc (cột Images)
    public class DbImagePicker : Form
    {
        public string SelectedPath { get; private set; }
        public long SelectedLayoutId { get; private set; }
        public int SelectedFrameId { get; private set; }

        readonly TextBox txtSearch = new TextBox { Dock = DockStyle.Top, Font = Theme.Font };
        readonly ComboBox cboDate = new ComboBox { Dock = DockStyle.Top, DropDownStyle = ComboBoxStyle.DropDownList, Font = Theme.Font };
        readonly ListBox list = new ListBox { Dock = DockStyle.Fill, Font = Theme.Font, IntegralHeight = false, BorderStyle = BorderStyle.None, ItemHeight = 22 };
        readonly FlowLayoutPanel thumbs = new FlowLayoutPanel { Dock = DockStyle.Fill, AutoScroll = true, BackColor = Color.White, Padding = new Padding(6) };
        readonly Label lblInfo = new Label { Dock = DockStyle.Top, Height = 30, Font = Theme.Bold, ForeColor = Theme.Text, TextAlign = ContentAlignment.MiddleLeft };
        readonly Button btnUse = Theme.Btn("Dùng ảnh này", Theme.Accent);
        List<Row> rows = new List<Row>();
        Panel selectedTile; int loadVersion;

        public DbImagePicker()
        {
            Text = "Chọn ảnh từ giao dịch"; Font = Theme.Font; BackColor = Theme.Bg;
            AutoScaleDimensions = new SizeF(96F, 96F); AutoScaleMode = AutoScaleMode.Dpi;
            ClientSize = new Size(1100, 700); StartPosition = FormStartPosition.CenterParent; MinimizeBox = false;

            var left = new Card { Dock = DockStyle.Left, Width = 360, Padding = new Padding(12) };
            cboDate.Items.AddRange(new object[] { "Hôm nay", "3 ngày", "7 ngày", "30 ngày" });
            cboDate.SelectedIndex = 2;
            var gap1 = new Panel { Dock = DockStyle.Top, Height = 8, BackColor = Theme.Card };
            var gap2 = new Panel { Dock = DockStyle.Top, Height = 8, BackColor = Theme.Card };
            left.Controls.Add(list); left.Controls.Add(gap2); left.Controls.Add(cboDate); left.Controls.Add(gap1); left.Controls.Add(txtSearch);
            left.Controls.Add(new Label { Text = "Giao dịch", Font = Theme.H2, Dock = DockStyle.Top, Height = 30 });

            var right = new Card { Dock = DockStyle.Fill, Padding = new Padding(12) };
            var bottom = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 50, FlowDirection = FlowDirection.RightToLeft, BackColor = Theme.Card, Padding = new Padding(0, 8, 0, 0) };
            var btnCancel = Theme.Btn("Huỷ", null, 100); btnCancel.DialogResult = DialogResult.Cancel;
            bottom.Controls.Add(btnUse); bottom.Controls.Add(btnCancel);
            right.Controls.Add(thumbs); right.Controls.Add(lblInfo); right.Controls.Add(bottom);

            var spacer = new Panel { Dock = DockStyle.Left, Width = 12 };
            var body = new Panel { Dock = DockStyle.Fill, Padding = new Padding(16) };
            body.Controls.Add(right); body.Controls.Add(spacer); body.Controls.Add(left);
            Controls.Add(body);
            CancelButton = btnCancel;
            btnUse.Enabled = false;

            list.DrawMode = DrawMode.OwnerDrawFixed;
            list.DrawItem += (s, e) =>
            {
                if (e.Index < 0) return;
                bool sel = (e.State & DrawItemState.Selected) != 0;
                using (var b = new SolidBrush(sel ? Color.FromArgb(253, 236, 242) : Color.White)) e.Graphics.FillRectangle(b, e.Bounds);
                var r = rows[e.Index]; var d = V.Date(r["RecordAt"]);
                TextRenderer.DrawText(e.Graphics, $"{d?.ToString("dd/MM HH:mm")}   {r["Code"]}   ·  layout {r["LayoutId"]}", Theme.Font, e.Bounds, Theme.Text, TextFormatFlags.VerticalCenter | TextFormatFlags.Left | TextFormatFlags.EndEllipsis);
            };
            txtSearch.KeyDown += async (s, e) => { if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; await LoadList(); } };
            txtSearch.TextChanged += async (s, e) => { if (txtSearch.Text.Length == 0 || txtSearch.Text.Length >= 3) await LoadList(); };
            cboDate.SelectedIndexChanged += async (s, e) => await LoadList();
            list.SelectedIndexChanged += async (s, e) => await LoadThumbs();
            btnUse.Click += (s, e) => { if (SelectedPath != null) { DialogResult = DialogResult.OK; Close(); } };
            Shown += async (s, e) => await LoadList();
        }

        async Task LoadList()
        {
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
                    result = result.Where(r => Directory.Exists(Path.Combine(Cfg.FolderImage, V.Str(r["Id"])))).ToList();
                }
                catch { result = new List<Row>(); }
            });
            rows = result;
            list.BeginUpdate(); list.Items.Clear(); foreach (var r in rows) list.Items.Add(V.Str(r["Code"])); list.EndUpdate();
            if (rows.Count > 0) list.SelectedIndex = 0; else { ClearThumbs(); lblInfo.Text = "Không có giao dịch nào còn thư mục ảnh."; }
        }

        void ClearThumbs()
        {
            foreach (Control c in thumbs.Controls) { foreach (var pb in c.Controls.OfType<PictureBox>()) pb.Image?.Dispose(); c.Dispose(); }
            thumbs.Controls.Clear(); selectedTile = null; SelectedPath = null; btnUse.Enabled = false;
        }

        async Task LoadThumbs()
        {
            if (list.SelectedIndex < 0) return;
            var row = rows[list.SelectedIndex]; var id = V.Str(row["Id"]);
            int version = ++loadVersion;
            ClearThumbs();
            lblInfo.Text = $"{row["Code"]}  ·  đang tải ảnh...";
            var dir = Path.Combine(Cfg.FolderImage, id);
            var printPattern = new Regex("^" + Regex.Escape(id) + @"(_\d+)?(_QR)?\.png$", RegexOptions.IgnoreCase);
            var items = new List<(string Path, string Group)>();
            try
            {
                items.AddRange(Directory.GetFiles(dir, "*.png").Where(f => printPattern.IsMatch(Path.GetFileName(f))).OrderBy(f => f).Select(f => (f, "Ảnh in")));
                if (Json.Parse(V.Str(row["Images"])) is object[] arr)
                    foreach (var img in arr)
                    {
                        var name = V.Str(Json.Get(img, "fileName"));
                        var f = Path.Combine(dir, name);
                        if (name != "" && File.Exists(f)) items.Add((f, "Ảnh chụp"));
                    }
            }
            catch { }
            lblInfo.Text = $"{row["Code"]}  ·  {items.Count(i => i.Group == "Ảnh in")} ảnh in, {items.Count(i => i.Group == "Ảnh chụp")} ảnh chụp  ·  bấm đúp để dùng";
            string lastGroup = null;
            foreach (var it in items)
            {
                if (version != loadVersion) return;
                if (it.Group != lastGroup)
                {
                    lastGroup = it.Group;
                    thumbs.Controls.Add(new Label { Text = it.Group, Font = Theme.H2, AutoSize = false, Width = thumbs.ClientSize.Width - 30, Height = 30, TextAlign = ContentAlignment.BottomLeft });
                    thumbs.SetFlowBreak(thumbs.Controls[thumbs.Controls.Count - 1], true);
                }
                Bitmap small = await Task.Run(() =>
                {
                    try
                    {
                        using (var full = PrintRender.LoadUnlocked(it.Path))
                        {
                            double s = Math.Min(1.0, 220.0 / Math.Max(full.Width, full.Height));
                            return new Bitmap(full, Math.Max(1, (int)(full.Width * s)), Math.Max(1, (int)(full.Height * s)));
                        }
                    }
                    catch { return null; }
                });
                if (version != loadVersion) { small?.Dispose(); return; }
                if (small == null) continue;
                var tile = new Panel { Width = 190, Height = 230, Margin = new Padding(6), BackColor = Color.FromArgb(246, 247, 251), Cursor = Cursors.Hand, Padding = new Padding(6) };
                var pb = new PictureBox { Dock = DockStyle.Fill, SizeMode = PictureBoxSizeMode.Zoom, Image = small, Cursor = Cursors.Hand };
                var cap = new Label { Dock = DockStyle.Bottom, Height = 22, Font = Theme.Small, ForeColor = Theme.Muted, Text = Path.GetFileName(it.Path), AutoEllipsis = true };
                tile.Controls.Add(pb); tile.Controls.Add(cap);
                var path = it.Path;
                void Pick() { PickTile(tile, path, row); }
                pb.Click += (s, e) => Pick(); tile.Click += (s, e) => Pick(); cap.Click += (s, e) => Pick();
                pb.DoubleClick += (s, e) => { Pick(); btnUse.PerformClick(); };
                thumbs.Controls.Add(tile);
            }
        }

        void PickTile(Panel tile, string path, Row row)
        {
            if (selectedTile != null) selectedTile.BackColor = Color.FromArgb(246, 247, 251);
            selectedTile = tile; tile.BackColor = Theme.Accent;
            SelectedPath = path;
            bool isPrintImage = Path.GetFileName(path).StartsWith(V.Str(row["Id"]), StringComparison.OrdinalIgnoreCase);
            SelectedLayoutId = isPrintImage ? V.Long(row["LayoutId"]) : 0;
            SelectedFrameId = isPrintImage ? V.Int(row["FrameId"]) : 0;
            btnUse.Enabled = true;
        }
    }
}
