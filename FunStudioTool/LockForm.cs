using System;
using System.Drawing;
using System.Linq;
using System.Windows.Forms;

namespace FunStudioTool
{
    // Màn nhập mật khẩu khi mở app (chế độ Sự kiện đang TẮT). Có bàn phím ảo để nhập trên màn cảm ứng.
    public class LockForm : Form
    {
        static readonly string[] Passwords = { "vanh", "quoc" };
        readonly TextBox txtPass = new TextBox { Font = new Font("Segoe UI", 20f), UseSystemPasswordChar = true, Width = 520, TextAlign = HorizontalAlignment.Center, BorderStyle = BorderStyle.FixedSingle };
        readonly Label lblMsg = new Label { AutoSize = false, Width = 520, Height = 30, TextAlign = ContentAlignment.MiddleCenter, Font = Theme.Bold, ForeColor = Theme.Red };

        public LockForm()
        {
            AutoScaleDimensions = new SizeF(96F, 96F); AutoScaleMode = AutoScaleMode.Dpi;
            Text = "In Ảnh Funstudio"; Font = Theme.Font; BackColor = Theme.Side;
            FormBorderStyle = FormBorderStyle.FixedSingle; MaximizeBox = false; MinimizeBox = false;
            StartPosition = FormStartPosition.CenterScreen; ClientSize = new Size(900, 640); KeyPreview = true;
            try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }

            // 1 cột, mỗi dòng tự co theo nội dung, control Anchor = None nên nằm giữa
            var root = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, Padding = new Padding(0, 22, 0, 0), BackColor = Theme.Side };
            root.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            var logo = new PictureBox { Size = new Size(110, 76), SizeMode = PictureBoxSizeMode.Zoom, BackColor = Theme.Side };
            try { using (var st = typeof(LockForm).Assembly.GetManifestResourceStream("logo.png")) if (st != null) logo.Image = Image.FromStream(st); } catch { }
            var title = new Label { Text = "In Ảnh Funstudio", AutoSize = true, Font = new Font("Segoe UI Semibold", 18f), ForeColor = Color.White };
            var hint = new Label { Text = "Nhập mật khẩu để mở (bật chế độ Sự kiện trong Công cụ thì không cần nhập)", AutoSize = true, Font = Theme.Small, ForeColor = Color.FromArgb(150, 156, 175), Margin = new Padding(0, 2, 0, 14) };
            var items = new Control[] { logo, title, hint, txtPass, lblMsg, BuildKeyboard() };
            root.RowCount = items.Length + 1;
            for (int i = 0; i < items.Length; i++) { root.RowStyles.Add(new RowStyle(SizeType.AutoSize)); items[i].Anchor = AnchorStyles.None; root.Controls.Add(items[i], 0, i); }
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            Controls.Add(root);
            Shown += (s, e) => txtPass.Focus();
            txtPass.KeyDown += (s, e) => { if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; TryOpen(); } };
        }


        Control BuildKeyboard()
        {
            var rows = new[] { "1234567890", "qwertyuiop", "asdfghjkl", "zxcvbnm" };
            var kb = new FlowLayoutPanel { FlowDirection = FlowDirection.TopDown, WrapContents = false, AutoSize = true, BackColor = Theme.Side, Margin = new Padding(0, 6, 0, 0) };
            const int key = 70;
            foreach (var row in rows)
            {
                var line = new FlowLayoutPanel { AutoSize = true, WrapContents = false, BackColor = Theme.Side, Margin = new Padding((10 - row.Length) * (key + 6) / 2, 0, 0, 6), Anchor = AnchorStyles.Left };
                foreach (var ch in row) line.Controls.Add(Key(ch.ToString(), key, () => Type(ch.ToString())));
                kb.Controls.Add(line);
            }
            var last = new FlowLayoutPanel { AutoSize = true, WrapContents = false, BackColor = Theme.Side, Margin = new Padding(0) };
            last.Controls.Add(Key("Xoá hết", 170, () => { txtPass.Clear(); lblMsg.Text = ""; }));
            last.Controls.Add(Key("⌫  Xoá", 170, () => { if (txtPass.Text.Length > 0) txtPass.Text = txtPass.Text.Substring(0, txtPass.Text.Length - 1); }));
            var open = Key("Mở", 400, TryOpen); open.BackColor = Theme.Accent; open.ForeColor = Color.White; open.FlatAppearance.MouseOverBackColor = Theme.AccentDark; open.FlatAppearance.BorderSize = 0;
            last.Controls.Add(open);
            kb.Controls.Add(last);
            return kb;
        }

        Button Key(string text, int width, Action click)
        {
            var b = new Button
            {
                Text = text, Width = width, Height = 60, FlatStyle = FlatStyle.Flat, BackColor = Color.FromArgb(44, 50, 68), ForeColor = Color.White,
                Font = new Font("Segoe UI Semibold", 15f), Margin = new Padding(0, 0, 6, 0), Cursor = Cursors.Hand, UseVisualStyleBackColor = false, TabStop = false
            };
            b.FlatAppearance.BorderSize = 0; b.FlatAppearance.MouseOverBackColor = Color.FromArgb(60, 68, 90); b.FlatAppearance.MouseDownBackColor = Theme.Accent;
            b.Click += (s, e) => { click(); txtPass.Focus(); txtPass.SelectionStart = txtPass.Text.Length; };
            return b;
        }

        void Type(string s) { txtPass.Text += s; lblMsg.Text = ""; }

        void TryOpen()
        {
            if (Passwords.Contains(txtPass.Text.Trim().ToLowerInvariant())) { Log.Ui("Mở app bằng mật khẩu"); DialogResult = DialogResult.OK; Close(); return; }
            lblMsg.Text = txtPass.Text.Length == 0 ? "Chưa nhập mật khẩu" : "Sai mật khẩu, nhập lại";
            txtPass.Clear();
        }

        // Kiểm thử: chụp màn khoá ra PNG
        public static void SnapTo(string file)
        {
            var f = new LockForm();
            f.Shown += (s, e) =>
            {
                var t = new Timer { Interval = 800 };
                t.Tick += (s2, e2) => { t.Stop(); using (var bmp = new Bitmap(f.Width, f.Height)) { f.DrawToBitmap(bmp, new Rectangle(0, 0, f.Width, f.Height)); bmp.Save(file); } f.Close(); };
                t.Start();
            };
            Application.Run(f);
        }
    }
}
