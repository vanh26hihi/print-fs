using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Linq;

namespace FunStudioTool
{
    public class LayoutInfo
    {
        public long Id; public string Code = ""; public int Width, Height;
        public bool Landscape => Width > Height;
        public override string ToString() =>
            $"{Code}  ·  id {Id}  ·  {(Width > 0 ? $"{Width}x{Height} {(Landscape ? "ngang" : "dọc")}" : "chưa có kích thước")}";
    }

    // In ảnh ngoài qua BE: lưu {FolderImage}\ext-print-<giờ>\ext-print-<giờ>_QR.png rồi gọi api/print/printimage.
    // BE chọn khổ giấy / máy in theo layout (FrameId 1 = 2x6, 2 = 4x6).
    public static class PrintRender
    {
        public static List<LayoutInfo> Layouts(int frameId) =>
            Db.Query("SELECT Id, IFNULL(Code, '') AS Code, IFNULL(Width, 0) AS Width, IFNULL(Height, 0) AS Height FROM Layouts WHERE FrameId = @f ORDER BY Code, Id", "@f", frameId)
              .Select(r => new LayoutInfo { Id = V.Long(r["Id"]), Code = V.Str(r["Code"]), Width = V.Int(r["Width"]), Height = V.Int(r["Height"]) })
              .ToList();

        public static Bitmap LoadUnlocked(string path)
        {
            var bytes = File.ReadAllBytes(path);
            using (var ms = new MemoryStream(bytes))
            using (var img = Image.FromStream(ms))
            {
                // Ảnh chụp điện thoại: xoay theo EXIF để không bị nằm ngang
                if (img.PropertyIdList.Contains(0x0112))
                {
                    int o = img.GetPropertyItem(0x0112).Value[0];
                    var flip = o == 3 ? RotateFlipType.Rotate180FlipNone : o == 6 ? RotateFlipType.Rotate90FlipNone : o == 8 ? RotateFlipType.Rotate270FlipNone : RotateFlipType.RotateNoneFlipNone;
                    if (flip != RotateFlipType.RotateNoneFlipNone) img.RotateFlip(flip);
                }
                return new Bitmap(img);
            }
        }

        public static Size CanvasSize(LayoutInfo layout, bool is2x6, bool landscape)
        {
            if (layout != null && layout.Width > 0 && layout.Height > 0) return new Size(layout.Width, layout.Height);
            if (is2x6) return landscape ? new Size(1800, 600) : new Size(600, 1800);
            return landscape ? new Size(1800, 1200) : new Size(1200, 1800);
        }

        // crop: cắt cho vừa khổ / fit: giữ cả ảnh, viền trắng. zoom > 1 phóng to cắt mép, zoom < 1 thu nhỏ chừa lề trắng.
        public static Bitmap Render(Bitmap source, int width, int height, bool crop, bool autoRotate, double zoom)
        {
            double shrink = 1.0;
            if (zoom < 1.0) { shrink = Math.Max(0.5, zoom); zoom = 1.0; }
            using (var photo = new Bitmap(source))
            {
                if (autoRotate && (photo.Width > photo.Height) != (width > height) && photo.Width != photo.Height)
                    photo.RotateFlip(RotateFlipType.Rotate90FlipNone);
                var canvas = new Bitmap(width, height);
                canvas.SetResolution(300, 300);
                using (var g = Graphics.FromImage(canvas))
                using (var attr = new ImageAttributes())
                {
                    g.Clear(Color.White);
                    g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                    g.PixelOffsetMode = PixelOffsetMode.HighQuality;
                    g.SmoothingMode = SmoothingMode.HighQuality;
                    double dstRatio = width / (double)height, srcRatio = photo.Width / (double)photo.Height;
                    RectangleF src, dst;
                    if (crop)
                    {
                        double sw, sh;
                        if (srcRatio > dstRatio) { sh = photo.Height; sw = sh * dstRatio; } else { sw = photo.Width; sh = sw / dstRatio; }
                        sw /= zoom; sh /= zoom;
                        src = new RectangleF((float)((photo.Width - sw) / 2), (float)((photo.Height - sh) / 2), (float)sw, (float)sh);
                        dst = new RectangleF(0, 0, width, height);
                    }
                    else
                    {
                        double dw, dh;
                        if (srcRatio > dstRatio) { dw = width; dh = width / srcRatio; } else { dh = height; dw = height * srcRatio; }
                        dw *= zoom; dh *= zoom;
                        src = new RectangleF(0, 0, photo.Width, photo.Height);
                        dst = new RectangleF((float)((width - dw) / 2), (float)((height - dh) / 2), (float)dw, (float)dh);
                    }
                    if (shrink < 1.0)
                    {
                        float sw = (float)(dst.Width * shrink), sh = (float)(dst.Height * shrink);
                        dst = new RectangleF(dst.X + (dst.Width - sw) / 2, dst.Y + (dst.Height - sh) / 2, sw, sh);
                    }
                    attr.SetWrapMode(WrapMode.TileFlipXY); // không có đường viền sáng ở mép khi scale
                    var d = Rectangle.Round(dst);
                    g.DrawImage(photo, d, src.X, src.Y, src.Width, src.Height, GraphicsUnit.Pixel, attr);
                }
                return canvas;
            }
        }

        public static void CleanOld()
        {
            try
            {
                foreach (var dir in new DirectoryInfo(Cfg.FolderImage).GetDirectories("ext-print-*"))
                    if (dir.LastWriteTime < DateTime.Now.AddDays(-3)) { try { dir.Delete(true); } catch { } }
            }
            catch { }
        }
    }
}
