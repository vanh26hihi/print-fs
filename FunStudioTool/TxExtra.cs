using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

namespace FunStudioTool
{
    public class VideoInfo
    {
        public bool IsCountdown, HasMp4; public List<string> Avis = new List<string>(), MissingAvi = new List<string>();
        public bool Missing => IsCountdown && !HasMp4;
        public bool CanRegen => Missing && Avis.Count > 0 && MissingAvi.Count == 0;
    }

    public static partial class Tx
    {
        // ===== Video chế độ đếm ngược (CaptureMode 1) =====
        // BE processvideo (isVideo = true) ghép lại {id}.mp4 từ các file {số}.avi của từng lần chụp, chạy ở nền.
        // Chỉ gen được khi đủ .avi và số ảnh = số ô ảnh của layout.
        public static VideoInfo Video(Row row)
        {
            var v = new VideoInfo { IsCountdown = V.Int(row["CaptureMode"]) == 1 };
            if (!v.IsCountdown) return v;
            string id = V.Str(row["Id"]), dir = Path.Combine(Cfg.FolderImage, id);
            var mp4 = new FileInfo(Path.Combine(dir, id + ".mp4"));
            v.HasMp4 = mp4.Exists && mp4.Length > 0;
            try
            {
                if (Json.Parse(V.Str(row["Images"])) is object[] arr)
                    foreach (var img in arr)
                    {
                        var m = Regex.Match(V.Str(Json.Get(img, "fileName")), @"\d+");
                        if (m.Success) v.Avis.Add(m.Value + ".avi");
                    }
            }
            catch { }
            v.MissingAvi = v.Avis.Where(a => !File.Exists(Path.Combine(dir, a))).ToList();
            return v;
        }

        public static bool Mp4Missing(string id) => !File.Exists(Path.Combine(Cfg.FolderImage, id, id + ".mp4"));

        public static Outcome RegenVideo(string id, CancellationToken ct, Action<string> status)
        {
            var row = GetRow(id);
            if (row == null) return new Outcome { Skipped = true, Message = "Không tìm thấy giao dịch." };
            var v = Video(row);
            if (!v.IsCountdown) return new Outcome { Skipped = true, Message = "Không phải chế độ chụp đếm ngược, không có video." };
            if (v.Avis.Count == 0) return new Outcome { Skipped = true, Message = "Không có danh sách ảnh trong DB, không biết file .avi nào." };
            if (v.MissingAvi.Count > 0) return new Outcome { Skipped = true, Message = $"Thiếu {v.MissingAvi.Count}/{v.Avis.Count} file .avi ({string.Join(", ", v.MissingAvi.Take(4))}): BE không gen lại được video." };

            var b = Build(id, "ProcessVideo");
            string mp4 = Path.Combine(Cfg.FolderImage, id, id + ".mp4");
            var before = File.Exists(mp4) ? File.GetLastWriteTime(mp4) : DateTime.MinValue;
            var started = DateTime.Now; var logOff = BeLogSize();
            var res = Call("ProcessVideo", b.Json);
            if (!res.Ok) return new Outcome { Message = $"processvideo lỗi {res.Code}: {res.Body}", Result = res };

            // Chờ BE ghi xong mp4 (file có và kích thước đứng yên), tối đa 5 phút
            var deadline = DateTime.Now.AddMinutes(5); long lastSize = -1;
            while (DateTime.Now < deadline && !ct.IsCancellationRequested)
            {
                var f = new FileInfo(mp4);
                if (f.Exists && f.LastWriteTime > before && f.Length > 0)
                {
                    if (f.Length == lastSize) break;
                    lastSize = f.Length;
                }
                status?.Invoke($"Đang chờ BE gen video {id} ({(int)(DateTime.Now - started).TotalSeconds}s, tối đa 5 phút)...");
                ct.WaitHandle.WaitOne(3000);
            }
            var done = new FileInfo(mp4);
            if (!(done.Exists && done.LastWriteTime > before && done.Length > 0))
                return new Outcome { Result = res, Message = "BE nhận lệnh nhưng chưa tạo được video sau 5 phút." + LogTail(logOff) };

            var after = GetRow(id);
            if (after != null && V.Int(after["Status"]) != 4) after = WaitSynced(id, 60, ct, status);
            int st = after == null ? 0 : V.Int(after["Status"]);
            var msg = $"Đã gen lại video ({done.Length / 1024 / 1024.0:0.0} MB).";
            msg += st == 4 ? (V.Int(row["Status"]) == 4 ? " Giao dịch đã lên Admin từ trước nên BE không đẩy lại video." : " Đã lên Admin.") : $" Chưa lên Admin ({StatusText(st)}).";
            return new Outcome { Ok = true, Status = st, Result = res, Message = msg };
        }

        // ===== Mã giao dịch trùng =====
        // BE sinh mã {BoothCode}_{yyyyMMdd}_{stt 3 số} với stt = số giao dịch trong ngày + 1, nên khi dòng cũ bị dọn
        // thì mã bị cấp lại. Sửa thành nhiều số 0 hơn (001 -> 0001) để không bao giờ trùng mã BE sinh sau này.
        public static HashSet<string> DuplicateCodes() =>
            new HashSet<string>(Db.Query("SELECT Code FROM Transactions WHERE IFNULL(Code, '') <> '' GROUP BY Code HAVING COUNT(*) > 1").Select(r => V.Str(r["Code"])));

        public static List<Row> SameCode(Row row) =>
            Db.Query("SELECT Id, Code, Status, RecordAt FROM Transactions WHERE Code = @c AND Id <> @id ORDER BY RecordAt", "@c", V.Str(row["Code"]), "@id", V.Str(row["Id"]));

        public static string NewCode(string code)
        {
            var m = Regex.Match(code ?? "", @"^(.*?)(\d+)$");
            string prefix = m.Success ? m.Groups[1].Value : (code ?? "") + "_", digits = m.Success ? m.Groups[2].Value : "1";
            for (int zeros = 1; zeros < 10; zeros++)
            {
                var candidate = prefix + new string('0', zeros) + digits;
                if (Db.One("SELECT Id FROM Transactions WHERE Code = @c LIMIT 1", "@c", candidate) == null) return candidate;
            }
            return prefix + digits + "_" + DateTime.Now.ToString("HHmmss");
        }

        // Giao dịch này có nên đổi mã không: trùng với dòng khác, chưa lên Admin, và dòng kia đã lên hoặc cũ hơn
        public static bool ShouldRenameCode(Row row, out List<Row> others)
        {
            others = SameCode(row);
            if (others.Count == 0 || V.Int(row["Status"]) == 4) return false;
            var rec = V.Date(row["RecordAt"]) ?? DateTime.MaxValue;
            return others.Any(o => V.Int(o["Status"]) == 4 || (V.Date(o["RecordAt"]) ?? DateTime.MaxValue) <= rec);
        }

        public static string RenameCode(string id)
        {
            var row = GetRow(id);
            if (row == null) throw new Exception("Không tìm thấy giao dịch " + id);
            if (V.Int(row["Status"]) == 4) throw new Exception("Giao dịch đã lên Admin, không đổi mã.");
            var old = V.Str(row["Code"]);
            var code = NewCode(old);
            Db.Exec("UPDATE Transactions SET Code = @c WHERE Id = @id AND IFNULL(Status, 0) <> 4", "@c", code, "@id", id);
            Log.Ui($"Đổi mã giao dịch {id}: {old} -> {code}");
            return code;
        }

        // ===== Log BE: lấy dòng lỗi mới ghi sau thời điểm gọi API (Admin trả lỗi gì) =====
        public static string BeLogPath => $@"C:\log\FunStudio\{DateTime.Now:yyyy.MM.dd}.log";

        public static long BeLogSize() { try { var f = new FileInfo(BeLogPath); return f.Exists ? f.Length : 0; } catch { return 0; } }

        public static string BeLogSince(long offset)
        {
            try
            {
                using (var fs = new FileStream(BeLogPath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
                {
                    if (offset > fs.Length) offset = 0;
                    fs.Seek(offset, SeekOrigin.Begin);
                    var len = (int)Math.Min(fs.Length - offset, 256 * 1024);
                    var buf = new byte[len]; int read = 0;
                    while (read < len) { int n = fs.Read(buf, read, len - read); if (n <= 0) break; read += n; }
                    return Encoding.UTF8.GetString(buf, 0, read);
                }
            }
            catch { return ""; }
        }

        public static string LogTail(long offset) { var e = ErrorLines(BeLogSince(offset)); return e == "" ? "" : "  Log BE: " + e; }

        public static string ErrorLines(string log) =>
            string.Join(" | ", log.Split('\n').Select(l => l.Trim()).Where(l => Regex.IsMatch(l, "(?i)error|lỗi|exception|fail|validation|exist|tồn tại|trùng|duplicate")).Take(3).Select(l => l.Length > 300 ? l.Substring(0, 300) + "..." : l));

        public static bool LooksLikeDuplicateCode(string text) =>
            Regex.IsMatch(text ?? "", @"(?i)(code|mã)[^\r\n]{0,80}(exist|tồn tại|trùng|duplicate|already)|(exist|tồn tại|trùng|duplicate|already)[^\r\n]{0,80}(code|mã giao dịch)");
    }
}
