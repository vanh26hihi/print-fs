using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Linq;
using System.Windows.Forms;

namespace FunStudioTool
{
    public static class Theme
    {
        public static readonly Color Bg = Color.FromArgb(244, 245, 249);
        public static readonly Color Card = Color.White;
        public static readonly Color Border = Color.FromArgb(226, 229, 238);
        public static readonly Color Side = Color.FromArgb(22, 26, 38);
        public static readonly Color SideHover = Color.FromArgb(38, 44, 62);
        public static readonly Color Accent = Color.FromArgb(236, 72, 112);
        public static readonly Color AccentDark = Color.FromArgb(206, 52, 92);
        public static readonly Color Blue = Color.FromArgb(59, 110, 230);
        public static readonly Color Green = Color.FromArgb(22, 163, 74);
        public static readonly Color Orange = Color.FromArgb(234, 120, 20);
        public static readonly Color Red = Color.FromArgb(220, 38, 38);
        public static readonly Color Text = Color.FromArgb(30, 34, 45);
        public static readonly Color Muted = Color.FromArgb(110, 116, 132);
        public static readonly Font Font = new Font("Segoe UI", 10f);
        public static readonly Font Small = new Font("Segoe UI", 9f);
        public static readonly Font Bold = new Font("Segoe UI Semibold", 10f);
        public static readonly Font H1 = new Font("Segoe UI Semibold", 16f);
        public static readonly Font H2 = new Font("Segoe UI Semibold", 11.5f);
        public static readonly Font Mono = new Font("Consolas", 9.5f);

        public static Button Btn(string text, Color? color = null, int width = 0)
        {
            var c = color ?? Color.White;
            bool light = c.GetBrightness() > 0.8f;
            var b = new Button
            {
                Text = text, FlatStyle = FlatStyle.Flat, BackColor = c, ForeColor = light ? Text : Color.White,
                Font = Bold, Height = 36, Cursor = Cursors.Hand, AutoSize = width == 0, Padding = new Padding(10, 0, 10, 0),
                Margin = new Padding(0, 0, 8, 8), UseVisualStyleBackColor = false
            };
            if (width > 0) b.Width = width;
            b.FlatAppearance.BorderSize = light ? 1 : 0;
            b.FlatAppearance.BorderColor = Border;
            b.FlatAppearance.MouseOverBackColor = light ? Color.FromArgb(240, 242, 248) : ControlPaint.Dark(c, 0.05f);
            b.FlatAppearance.MouseDownBackColor = light ? Color.FromArgb(228, 231, 240) : ControlPaint.Dark(c, 0.15f);
            return b;
        }

        public static Label Title(string text, Font font = null, Color? color = null) =>
            new Label { Text = text, Font = font ?? H2, ForeColor = color ?? Text, AutoSize = true, Margin = new Padding(0, 4, 0, 6) };

        public static Label Hint(string text) =>
            new Label { Text = text, Font = Small, ForeColor = Muted, AutoSize = true, Margin = new Padding(0, 0, 0, 8) };

        public static GraphicsPath Round(RectangleF r, float radius)
        {
            var p = new GraphicsPath(); float d = radius * 2;
            p.AddArc(r.X, r.Y, d, d, 180, 90); p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
            p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90); p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
            p.CloseFigure(); return p;
        }
    }

    // Thẻ trắng bo góc
    public class Card : Panel
    {
        public Card() { DoubleBuffered = true; BackColor = Theme.Card; Padding = new Padding(16); ResizeRedraw = true; }
        protected override void OnPaint(PaintEventArgs e)
        {
            e.Graphics.Clear(Parent?.BackColor ?? Theme.Bg);
            e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            using (var path = Theme.Round(new RectangleF(0.5f, 0.5f, Width - 1.5f, Height - 1.5f), 10))
            using (var b = new SolidBrush(Theme.Card))
            using (var pen = new Pen(Theme.Border))
            { e.Graphics.FillPath(b, path); e.Graphics.DrawPath(pen, path); }
        }
    }

    // Nút chọn 1 trong nhiều (2x6 | 4x6)
    public class Segmented : FlowLayoutPanel
    {
        public event EventHandler Changed;
        public int Selected { get; private set; }
        readonly Button[] buttons;
        public Segmented(params string[] items)
        {
            AutoSize = true; WrapContents = false; Margin = new Padding(0, 0, 0, 10); BackColor = Color.Transparent;
            buttons = items.Select((t, i) =>
            {
                var b = new Button { Text = t, FlatStyle = FlatStyle.Flat, Font = Theme.Bold, Height = 36, Width = 120, Margin = new Padding(0), Cursor = Cursors.Hand, UseVisualStyleBackColor = false };
                b.FlatAppearance.BorderColor = Theme.Border;
                b.Click += (s, e) => SetSelected(i);
                return b;
            }).ToArray();
            Controls.AddRange(buttons);
            Repaint(0);
        }
        public void SetWidth(int w) { foreach (var b in buttons) b.Width = w; }
        public void SetSelected(int i) { if (i == Selected) return; Selected = i; Repaint(i); Changed?.Invoke(this, EventArgs.Empty); }
        void Repaint(int sel)
        {
            for (int i = 0; i < buttons.Length; i++)
            {
                buttons[i].BackColor = i == sel ? Theme.Text : Color.White;
                buttons[i].ForeColor = i == sel ? Color.White : Theme.Text;
                buttons[i].FlatAppearance.MouseOverBackColor = i == sel ? Theme.Text : Color.FromArgb(240, 242, 248);
            }
        }
    }

    // Ô thả ảnh: bấm để chọn file, kéo thả file vào, hiện ảnh thu nhỏ khi đã có ảnh
    public class DropZone : Control
    {
        public string Caption = "Ảnh";
        public bool Compact;
        public Bitmap Image { get; private set; }
        public string FileName = "";
        public event Action<string[]> FilesDropped;
        public event Action Cleared;
        bool hover, dragging;
        readonly Rectangle closeRect = new Rectangle(0, 0, 28, 28);

        public DropZone()
        {
            DoubleBuffered = true; ResizeRedraw = true; AllowDrop = true; Cursor = Cursors.Hand; Font = Theme.Font;
            SetStyle(ControlStyles.SupportsTransparentBackColor | ControlStyles.OptimizedDoubleBuffer | ControlStyles.AllPaintingInWmPaint | ControlStyles.UserPaint, true);
            BackColor = Theme.Card;
        }

        public void SetImage(Bitmap img, string name)
        {
            var old = Image; Image = img; FileName = name ?? ""; old?.Dispose(); Invalidate();
        }

        Rectangle CloseBox => new Rectangle(Width - 38, 10, 28, 28);

        protected override void OnMouseEnter(EventArgs e) { hover = true; Invalidate(); base.OnMouseEnter(e); }
        protected override void OnMouseLeave(EventArgs e) { hover = false; Invalidate(); base.OnMouseLeave(e); }
        protected override void OnMouseClick(MouseEventArgs e)
        {
            if (Image != null && CloseBox.Contains(e.Location)) { SetImage(null, ""); Cleared?.Invoke(); return; }
            using (var dlg = new OpenFileDialog { Filter = "Ảnh|*.jpg;*.jpeg;*.png;*.bmp;*.gif;*.tif;*.tiff;*.webp|Tất cả|*.*", Title = "Chọn ảnh để in" })
                if (dlg.ShowDialog(FindForm()) == DialogResult.OK) FilesDropped?.Invoke(new[] { dlg.FileName });
        }
        protected override void OnDragEnter(DragEventArgs e)
        {
            if (e.Data.GetDataPresent(DataFormats.FileDrop)) { e.Effect = DragDropEffects.Copy; dragging = true; Invalidate(); }
        }
        protected override void OnDragLeave(EventArgs e) { dragging = false; Invalidate(); }
        protected override void OnDragDrop(DragEventArgs e)
        {
            dragging = false; Invalidate();
            if (e.Data.GetData(DataFormats.FileDrop) is string[] files) FilesDropped?.Invoke(files);
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            var g = e.Graphics; g.SmoothingMode = SmoothingMode.AntiAlias; g.InterpolationMode = InterpolationMode.HighQualityBicubic;
            g.Clear(Parent?.BackColor ?? Theme.Card);
            var r = new RectangleF(1, 1, Width - 3, Height - 3);
            var fill = dragging ? Color.FromArgb(253, 232, 239) : hover ? Color.FromArgb(248, 249, 253) : Color.FromArgb(250, 251, 254);
            using (var path = Theme.Round(r, 12))
            using (var b = new SolidBrush(fill))
            using (var pen = new Pen(dragging ? Theme.Accent : Color.FromArgb(196, 202, 218), dragging ? 2f : 1.5f) { DashStyle = Image == null ? DashStyle.Dash : DashStyle.Solid })
            {
                g.FillPath(b, path); g.DrawPath(pen, path);
            }
            using (var cap = new SolidBrush(Theme.Muted))
                g.DrawString(Caption, Theme.Bold, cap, 14, 12);

            bool compact = Compact;
            if (Image == null && compact)
            {
                var sfc = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center };
                using (var t = new SolidBrush(Theme.Muted)) g.DrawString("Bấm ảnh giao dịch ở trên\r\nhoặc kéo thả / bấm để chọn file", Theme.Small, t, new RectangleF(8, 34, Width - 16, Height - 44), sfc);
                return;
            }
            if (Image == null)
            {
                var c = new PointF(Width / 2f, Height / 2f - 18);
                using (var circle = new SolidBrush(Color.FromArgb(253, 232, 239)))
                    g.FillEllipse(circle, c.X - 26, c.Y - 26, 52, 52);
                using (var pen = new Pen(Theme.Accent, 3f) { StartCap = LineCap.Round, EndCap = LineCap.Round })
                { g.DrawLine(pen, c.X, c.Y - 11, c.X, c.Y + 11); g.DrawLine(pen, c.X - 11, c.Y, c.X + 11, c.Y); }
                var sf = new StringFormat { Alignment = StringAlignment.Center };
                using (var t = new SolidBrush(Theme.Text)) g.DrawString("Kéo thả ảnh vào đây", Theme.Bold, t, new RectangleF(8, c.Y + 36, Width - 16, 24), sf);
                using (var t = new SolidBrush(Theme.Muted)) g.DrawString("hoặc bấm để chọn · Ctrl+V để dán", Theme.Small, t, new RectangleF(8, c.Y + 60, Width - 16, 22), sf);
                return;
            }
            var area = compact ? new RectangleF(10, 36, Width - 20, Height - 64) : new RectangleF(14, 40, Width - 28, Height - 78);
            float scale = Math.Min(area.Width / Image.Width, area.Height / Image.Height);
            var w = Image.Width * scale; var h = Image.Height * scale;
            g.DrawImage(Image, area.X + (area.Width - w) / 2, area.Y + (area.Height - h) / 2, w, h);
            using (var t = new SolidBrush(Theme.Muted))
                g.DrawString(compact ? $"{Image.Width}x{Image.Height}" : $"{Path.GetFileName(FileName)}  ·  {Image.Width}x{Image.Height}", Theme.Small, t, new RectangleF(compact ? 10 : 14, Height - (compact ? 26 : 32), Width - 28, 22), new StringFormat { Trimming = StringTrimming.EllipsisPath, FormatFlags = StringFormatFlags.NoWrap });
            var cb = CloseBox;
            using (var bg = new SolidBrush(Color.FromArgb(220, 30, 34, 45))) g.FillEllipse(bg, cb);
            using (var pen = new Pen(Color.White, 2f)) { g.DrawLine(pen, cb.X + 9, cb.Y + 9, cb.Right - 9, cb.Bottom - 9); g.DrawLine(pen, cb.Right - 9, cb.Y + 9, cb.X + 9, cb.Bottom - 9); }
        }

        protected override void Dispose(bool disposing) { if (disposing) Image?.Dispose(); base.Dispose(disposing); }
    }
}
