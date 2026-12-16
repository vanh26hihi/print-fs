using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace FunStudioTool
{
    public class PrintPage : UserControl
    {
        static readonly string[] ImageExt = { ".jpg", ".jpeg", ".png", ".bmp", ".gif", ".tif", ".tiff", ".webp" };
        readonly DropZone[] zones = { new DropZone(), new DropZone() };
        readonly Segmented segSize = new Segmented("2x6", "4x6");
        readonly Segmented segFit = new Segmented("Cắt cho vừa", "Giữ cả ảnh");
        readonly ComboBox cboLayout = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Font = Theme.Font, Width = 320, Margin = new Padding(0, 0, 0, 12) };
        readonly CheckBox chkRotate = new CheckBox { Text = "Tự xoay ảnh theo khổ giấy", Checked = true, AutoSize = true, Font = Theme.Font, Margin = new Padding(0, 0, 0, 12) };
        readonly TrackBar trkZoom = new TrackBar { Minimum = 90, Maximum = 130, Value = 100, TickFrequency = 5, Width = 230, AutoSize = false, Height = 32, Margin = new Padding(0) };
        readonly Label lblZoom = new Label { Text = "100%", Font = Theme.H2, AutoSize = true, Margin = new Padding(6, 4, 0, 0) };
        readonly NumericUpDown numCopies = new NumericUpDown { Minimum = 1, Maximum = 30, Value = 1, Width = 90, Font = Theme.H2, TextAlign = HorizontalAlignment.Center, Margin = new Padding(0, 0, 0, 12) };
        readonly CheckBox chkMatte = new CheckBox { Text = "In mờ (matte)", AutoSize = true, Font = Theme.Font, Margin = new Padding(0, 0, 0, 12) };
        readonly PictureBox preview = new PictureBox { Dock = DockStyle.Fill, SizeMode = PictureBoxSizeMode.Zoom, BackColor = Color.FromArgb(46, 50, 62) };
        readonly Label lblPreview = new Label { Dock = DockStyle.Bottom, Height = 30, ForeColor = Theme.Muted, Font = Theme.Small, TextAlign = ContentAlignment.MiddleLeft };
        readonly Button btnPrint = Theme.Btn("IN NGAY", Theme.Accent);
        readonly Label lblResult = new Label { AutoSize = false, Width = 320, Height = 60, Font = Theme.Small, ForeColor = Theme.Muted, Margin = new Padding(0, 8, 0, 0) };
        readonly TableLayoutPanel zoneTable = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 2, BackColor = Theme.Card };
        readonly Timer debounce = new Timer { Interval = 120 };
        List<LayoutInfo> layouts = new List<LayoutInfo>();
        bool updating, busy;
        public Action<string> Status = s => { };

        public PrintPage()
        {
            BackColor = Theme.Bg; Padding = new Padding(24, 20, 24, 20); Font = Theme.Font;

            var header = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 70, FlowDirection = FlowDirection.TopDown, WrapContents = false };
            header.Controls.Add(Theme.Title("In ảnh ngoài", Theme.H1));
            header.Controls.Add(Theme.Hint("Chọn, kéo thả hoặc dán ảnh (Ctrl+V), chọn khổ giấy rồi bấm In. Ảnh đi qua BE như một bản in bình thường."));

            var grid = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 3, RowCount = 1, Padding = new Padding(0, 6, 0, 0) };
            grid.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 320));
            grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            grid.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 380));

            // Cột 1: ảnh nguồn
            var srcCard = new Card { Dock = DockStyle.Fill, Margin = new Padding(0, 0, 14, 0) };
            zoneTable.RowStyles.Add(new RowStyle(SizeType.Percent, 50));
            zoneTable.RowStyles.Add(new RowStyle(SizeType.Percent, 50));
            for (int i = 0; i < 2; i++)
            {
                int slot = i;
                zones[i].Dock = DockStyle.Fill; zones[i].Margin = new Padding(0, 0, 0, 10);
                zones[i].FilesDropped += files => AddFiles(files, slot);
                zones[i].Cleared += () => { if (slot == 0) MoveRightToLeft(); RefreshAll(slot == 0); };
                zoneTable.Controls.Add(zones[i], 0, i);
            }
            var srcTitle = new Label { Text = "1 · Ảnh cần in", Font = Theme.H2, Dock = DockStyle.Top, Height = 32 };
            var btnFromDb = Theme.Btn("🗂  Lấy ảnh từ giao dịch...", null);
            btnFromDb.Dock = DockStyle.Bottom; btnFromDb.AutoSize = false; btnFromDb.Height = 40;
            btnFromDb.Click += (s, e) => PickFromDb();
            srcCard.Controls.Add(zoneTable);
            srcCard.Controls.Add(btnFromDb);
            srcCard.Controls.Add(srcTitle);

            // Cột 2: xem trước
            var pvCard = new Card { Dock = DockStyle.Fill, Margin = new Padding(0, 0, 14, 0) };
            var pvTitle = new Label { Text = "Xem trước bản in", Font = Theme.H2, Dock = DockStyle.Top, Height = 32 };
            var pvWrap = new Panel { Dock = DockStyle.Fill, Padding = new Padding(0, 0, 0, 4), BackColor = Theme.Card };
            pvWrap.Controls.Add(preview);
            pvCard.Controls.Add(pvWrap);
            pvCard.Controls.Add(lblPreview);
            pvCard.Controls.Add(pvTitle);
            preview.AllowDrop = true;
            preview.DragEnter += (s, e) => { if (e.Data.GetDataPresent(DataFormats.FileDrop)) e.Effect = DragDropEffects.Copy; };
            preview.DragDrop += (s, e) => { if (e.Data.GetData(DataFormats.FileDrop) is string[] f) AddFiles(f, 0); };

            // Cột 3: tuỳ chọn
            var optCard = new Card { Dock = DockStyle.Fill, Margin = new Padding(0) };
            var opts = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.TopDown, WrapContents = false, AutoScroll = true, BackColor = Theme.Card };
            opts.Controls.Add(new Label { Text = "2 · Tuỳ chọn in", Font = Theme.H2, AutoSize = true, Margin = new Padding(0, 0, 0, 12) });
            opts.Controls.Add(Field("Khổ giấy"));
            segSize.SetWidth(160); opts.Controls.Add(segSize);
            opts.Controls.Add(Field("Layout (BE chọn máy in / giấy theo layout)"));
            opts.Controls.Add(cboLayout);
            opts.Controls.Add(Field("Cách đặt ảnh"));
            segFit.SetWidth(160); opts.Controls.Add(segFit);
            opts.Controls.Add(chkRotate);
            opts.Controls.Add(Field("Phóng to / thu nhỏ"));
            var zoomRow = new FlowLayoutPanel { AutoSize = true, WrapContents = false, Margin = new Padding(0), BackColor = Theme.Card };
            zoomRow.Controls.Add(trkZoom); zoomRow.Controls.Add(lblZoom);
            opts.Controls.Add(zoomRow);
            var quick = new FlowLayoutPanel { AutoSize = true, WrapContents = false, Margin = new Padding(0, 0, 0, 4), BackColor = Theme.Card };
            foreach (var z in new[] { 97, 100, 103, 105 })
            {
                var b = Theme.Btn(z + "%", null, 66); b.Height = 30; b.Font = Theme.Small; b.Margin = new Padding(0, 0, 6, 0);
                b.Click += (s, e) => trkZoom.Value = z;
                quick.Controls.Add(b);
            }
            opts.Controls.Add(quick);
            var zoomHint = Theme.Hint("Ảnh bị viền trắng: tăng lên 103%.\r\nMuốn thấy đủ viền khung: 97–100%.\r\nLưu ý: BE luôn thu ảnh còn 97% khổ giấy (4x6 dọc, 2x6).");
            zoomHint.Margin = new Padding(0, 4, 0, 12);
            opts.Controls.Add(zoomHint);
            var copyRow = new FlowLayoutPanel { AutoSize = true, WrapContents = false, Margin = new Padding(0), BackColor = Theme.Card };
            var copyLabel = Field("Số bản"); copyLabel.Margin = new Padding(0, 6, 12, 0);
            copyRow.Controls.Add(copyLabel); copyRow.Controls.Add(numCopies);
            opts.Controls.Add(copyRow);
            opts.Controls.Add(chkMatte);

            var printBar = new Panel { Dock = DockStyle.Bottom, Height = 120, BackColor = Theme.Card, Padding = new Padding(0, 8, 0, 0) };
            btnPrint.Dock = DockStyle.Top; btnPrint.Height = 52; btnPrint.AutoSize = false; btnPrint.Font = new Font("Segoe UI Semibold", 13f);
            lblResult.Dock = DockStyle.Fill;
            printBar.Controls.Add(lblResult); printBar.Controls.Add(btnPrint);
            optCard.Controls.Add(opts);
            optCard.Controls.Add(printBar);

            grid.Controls.Add(srcCard, 0, 0);
            grid.Controls.Add(pvCard, 1, 0);
            grid.Controls.Add(optCard, 2, 0);
            Controls.Add(grid);
            Controls.Add(header);

            segSize.SetSelected(1);
            segSize.Changed += (s, e) => RefreshAll(true);
            numCopies.ValueChanged += (s, e) => UpdateButton();
            segFit.Changed += (s, e) => Schedule();
            cboLayout.SelectedIndexChanged += (s, e) => { if (!updating) Schedule(); };
            chkRotate.CheckedChanged += (s, e) => Schedule();
            trkZoom.ValueChanged += (s, e) => { lblZoom.Text = trkZoom.Value + "%"; lblZoom.ForeColor = trkZoom.Value == 100 ? Theme.Text : Theme.Accent; Schedule(); };
            debounce.Tick += (s, e) => { debounce.Stop(); UpdatePreview(); };
            btnPrint.Click += async (s, e) => await PrintAsync();
            AllowDrop = true;
            DragEnter += (s, e) => { if (e.Data.GetDataPresent(DataFormats.FileDrop)) e.Effect = DragDropEffects.Copy; };
            DragDrop += (s, e) => { if (e.Data.GetData(DataFormats.FileDrop) is string[] f) AddFiles(f, 0); };
            Load += (s, e) => RefreshAll(true);
        }

        static Label Field(string text) => new Label { Text = text, Font = Theme.Small, ForeColor = Theme.Muted, AutoSize = true, Margin = new Padding(0, 0, 0, 4) };

        bool Is2x6 => segSize.Selected == 0;
        LayoutInfo CurrentLayout => cboLayout.SelectedIndex >= 0 && cboLayout.SelectedIndex < layouts.Count ? layouts[cboLayout.SelectedIndex] : null;

        public void AddFiles(string[] files, int target)
        {
            var imgs = files.Where(f => ImageExt.Contains(Path.GetExtension(f).ToLowerInvariant())).ToList();
            if (imgs.Count == 0) { MessageBox.Show(this, "Chỉ nhận file ảnh (jpg, png, bmp, gif, tif).", "In ảnh", MessageBoxButtons.OK, MessageBoxIcon.Information); return; }
            if (imgs.Count > 1 && !Is2x6) imgs = imgs.Take(1).ToList();
            if (imgs.Count > 1) target = 0;
            for (int i = 0; i < imgs.Count && target + i < 2; i++)
            {
                try { zones[target + i].SetImage(PrintRender.LoadUnlocked(imgs[i]), imgs[i]); }
                catch (Exception ex) { MessageBox.Show(this, "Không mở được ảnh " + imgs[i] + "\r\n" + ex.Message, "In ảnh"); }
            }
            RefreshAll(target == 0);
        }

        void PickFromDb()
        {
            if (!Db.Ready) { MessageBox.Show(this, "Chưa đọc được DB của BE: " + Db.Error, "Lấy ảnh"); return; }
            using (var dlg = new DbImagePicker())
            {
                if (dlg.ShowDialog(FindForm()) != DialogResult.OK || dlg.SelectedPath == null) return;
                // Ảnh in của giao dịch: chọn sẵn khổ + layout của giao dịch (FrameId 1 = 2x6, 2 = 4x6)
                if (dlg.SelectedFrameId == 1 || dlg.SelectedFrameId == 2) segSize.SetSelected(dlg.SelectedFrameId == 1 ? 0 : 1);
                int target = Is2x6 && zones[0].Image != null && zones[1].Image == null ? 1 : 0;
                AddFiles(new[] { dlg.SelectedPath }, target);
                if (dlg.SelectedLayoutId > 0)
                {
                    int idx = layouts.FindIndex(l => l.Id == dlg.SelectedLayoutId);
                    if (idx >= 0) cboLayout.SelectedIndex = idx;
                }
            }
        }

        public void Paste()
        {
            int target = Is2x6 && zones[0].Image != null && zones[1].Image == null ? 1 : 0;
            if (Clipboard.ContainsFileDropList()) AddFiles(Clipboard.GetFileDropList().Cast<string>().ToArray(), target);
            else if (Clipboard.ContainsImage())
            {
                using (var clip = Clipboard.GetImage()) zones[target].SetImage(new Bitmap(clip), "clipboard.png");
                RefreshAll(target == 0);
            }
        }

        void MoveRightToLeft()
        {
            if (zones[1].Image == null) return;
            zones[0].SetImage(new Bitmap(zones[1].Image), zones[1].FileName);
            zones[1].SetImage(null, "");
        }

        // reloadLayouts: đổi khổ hoặc đổi ảnh chính (hướng ảnh quyết định layout gợi ý)
        void RefreshAll(bool reloadLayouts)
        {
            zones[0].Caption = Is2x6 ? "Dải trái" : "Ảnh in";
            zones[1].Caption = "Dải phải (để trống = giống dải trái)";
            zones[1].Visible = Is2x6;
            zoneTable.RowStyles[0].Height = Is2x6 ? 50 : 100;
            zoneTable.RowStyles[1].Height = Is2x6 ? 50 : 0;
            zones[0].Invalidate();
            if (reloadLayouts) LoadLayouts();
            Schedule();
        }

        void LoadLayouts()
        {
            var keep = CurrentLayout?.Id ?? -1;
            bool landscape = zones[0].Image != null && zones[0].Image.Width > zones[0].Image.Height;
            try { layouts = Db.Ready ? PrintRender.Layouts(Is2x6 ? 1 : 2) : new List<LayoutInfo>(); }
            catch (Exception ex) { layouts = new List<LayoutInfo>(); Status("Không đọc được layout: " + ex.Message); }
            // Layout cùng hướng với ảnh lên đầu (không phải xoay ảnh)
            layouts = layouts.OrderBy(l => l.Width > 0 && l.Landscape == landscape ? 0 : 1).ThenBy(l => l.Code).ThenBy(l => l.Id).ToList();
            updating = true;
            cboLayout.Items.Clear();
            int sel = 0;
            for (int i = 0; i < layouts.Count; i++) { cboLayout.Items.Add(layouts[i].ToString()); if (layouts[i].Id == keep) sel = i; }
            if (layouts.Count > 0) cboLayout.SelectedIndex = sel;
            updating = false;
        }

        void Schedule() { debounce.Stop(); debounce.Start(); UpdateButton(); }

        void UpdateButton()
        {
            btnPrint.Enabled = !busy && zones[0].Image != null && CurrentLayout != null;
            btnPrint.BackColor = btnPrint.Enabled ? Theme.Accent : Color.FromArgb(230, 200, 210);
            btnPrint.Text = busy ? "Đang gửi lệnh in..." : $"IN {numCopies.Value} BẢN {(Is2x6 ? "2x6" : "4x6")}";
            if (!Db.Ready) lblResult.Text = "Chưa đọc được DB của BE nên chưa có layout. Xem tab Công cụ.";
            else if (CurrentLayout == null) lblResult.Text = $"DB chưa có layout khổ {(Is2x6 ? "2x6" : "4x6")}.";
        }

        Size CanvasSize()
        {
            var l = CurrentLayout;
            bool landscape = l != null && l.Width > 0 ? l.Landscape : zones[0].Image != null && zones[0].Image.Width > zones[0].Image.Height;
            return PrintRender.CanvasSize(l, Is2x6, landscape);
        }

        List<Bitmap> RenderAll(double scale)
        {
            var size = CanvasSize();
            int w = Math.Max(1, (int)(size.Width * scale)), h = Math.Max(1, (int)(size.Height * scale));
            var list = new List<Bitmap>();
            for (int i = 0; i < (Is2x6 ? 2 : 1); i++)
                list.Add(zones[i].Image == null ? null : PrintRender.Render(zones[i].Image, w, h, segFit.Selected == 0, chkRotate.Checked, trkZoom.Value / 100.0));
            return list;
        }

        void UpdatePreview()
        {
            var old = preview.Image; preview.Image = null; old?.Dispose();
            UpdateButton();
            if (zones[0].Image == null) { lblPreview.Text = "Chưa có ảnh."; return; }
            var size = CanvasSize();
            double scale = Math.Min(1.0, 900.0 / Math.Max(size.Width, size.Height));
            var bmps = RenderAll(scale);
            var left = bmps[0];
            if (Is2x6)
            {
                // Giống BE: dải trái + dải phải (hoặc 2 lần dải trái) trên 1 tờ
                var right = bmps.Count > 1 && bmps[1] != null ? bmps[1] : left;
                bool vertical = left.Height >= left.Width; int gap = 8;
                var sheet = vertical ? new Bitmap(left.Width * 2 + gap, left.Height) : new Bitmap(left.Width, left.Height * 2 + gap);
                using (var g = Graphics.FromImage(sheet))
                {
                    g.Clear(Color.FromArgb(46, 50, 62));
                    g.DrawImage(left, 0, 0, left.Width, left.Height);
                    if (vertical) g.DrawImage(right, left.Width + gap, 0, left.Width, left.Height); else g.DrawImage(right, 0, left.Height + gap, left.Width, left.Height);
                }
                preview.Image = sheet;
                lblPreview.Text = $"Tờ 2x6: dải trái + dải phải, cắt đôi ở giữa  ·  file {size.Width}x{size.Height} mỗi dải  ·  layout {CurrentLayout?.Code}";
            }
            else
            {
                preview.Image = new Bitmap(left);
                lblPreview.Text = $"Tờ 4x6  ·  file {size.Width}x{size.Height}  ·  layout {CurrentLayout?.Code}";
            }
            foreach (var b in bmps) b?.Dispose();
        }

        async Task PrintAsync()
        {
            var layout = CurrentLayout;
            if (zones[0].Image == null || layout == null) return;
            string size = Is2x6 ? "2x6" : "4x6";
            int copies = (int)numCopies.Value;
            if (MessageBox.Show(this, $"In {copies} bản khổ {size}?\r\n\r\nLayout: {layout.Code} (id {layout.Id})", "In ảnh", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;

            var printId = "ext-print-" + DateTime.Now.ToString("yyyyMMdd-HHmmss-fff");
            var folder = Path.Combine(Cfg.FolderImage, printId);
            List<Bitmap> bmps;
            try { bmps = RenderAll(1.0); }
            catch (Exception ex) { MessageBox.Show(this, "Không dựng được ảnh in: " + ex.Message, "In ảnh"); return; }
            bool pair = Is2x6 && bmps.Count > 1 && bmps[1] != null;
            var body = new Dictionary<string, object>
            {
                ["transactionId"] = printId, ["layoutId"] = layout.Id, ["numberOfImage"] = copies, ["outputIndex"] = 1,
                ["isPrintingMatte"] = chkMatte.Checked, ["isSelfBooth"] = false
            };
            if (pair) body["pairOutputIndex"] = 2;

            busy = true; UpdateButton(); Status($"Đang gửi lệnh in {size}...");
            ApiResult res = null; string error = null;
            await Task.Run(() =>
            {
                try
                {
                    PrintRender.CleanOld();
                    Directory.CreateDirectory(folder);
                    bmps[0].Save(Path.Combine(folder, printId + "_QR.png"), ImageFormat.Png);
                    if (pair) bmps[1].Save(Path.Combine(folder, printId + "_2_QR.png"), ImageFormat.Png);
                    res = Be.Post("api/print/printimage", Json.Serialize(body), "ExtPrint", 300);
                }
                catch (Exception ex) { error = ex.Message; }
                finally { foreach (var b in bmps) b?.Dispose(); }
            });
            busy = false; UpdateButton();
            if (error != null) { Status("In lỗi"); MessageBox.Show(this, "Không lưu được file in vào " + folder + "\r\n" + error, "In ảnh", MessageBoxButtons.OK, MessageBoxIcon.Error); return; }
            Log.Ui($"In ảnh ngoài {size} x{copies} layout {layout.Code} -> {res.Code}");
            if (res.Ok)
            {
                Status($"Đã gửi lệnh in {copies} bản {size}.");
                lblResult.ForeColor = Theme.Green;
                lblResult.Text = $"✓ Đã gửi lệnh in {copies} bản {size} lúc {DateTime.Now:HH:mm:ss}.";
            }
            else
            {
                Status("In lỗi " + res.Code);
                lblResult.ForeColor = Theme.Red;
                lblResult.Text = $"In lỗi ({res.Code}). Xem log BE / PrintApi.";
                MessageBox.Show(this, $"In lỗi ({res.Code}):\r\n{res.Body}\r\n\r\nBE (8088) không trả chi tiết lỗi của PrintApi, xem thêm log BE.", "In ảnh", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }
    }
}
