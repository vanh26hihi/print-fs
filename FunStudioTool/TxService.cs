using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using System.Threading;

namespace FunStudioTool
{
    public class Outcome
    {
        public bool Ok, Skipped, DuplicateCode, Pending; public string Message = ""; public int Status; public int RawReset;
        public List<string> Notes = new List<string>(); public ApiResult Result;
    }

    public class FileCheck
    {
        public List<string> Missing = new List<string>(), Blocking = new List<string>(), Info = new List<string>();
        public int OutputCount = 1;
    }

    public class Built
    {
        public string Json; public List<string> Notes = new List<string>(); public Row Row;
        public List<Dictionary<string, object>> ListImages = new List<Dictionary<string, object>>();
        public int ThemeDetailId, FrameId;
    }

    public class Diagnosis
    {
        public string Action = "None"; // None, Push, RegenPush, RegenVideo, Blocked
        public bool RenameCode; public VideoInfo Video;
        public string Summary = ""; public List<string> Lines = new List<string>(); public int RawBad;
    }

    public class QueueSummary { public List<Row> Items = new List<Row>(), Failed = new List<Row>(), Stuck = new List<Row>(), Missing = new List<Row>(); }

    // Cùng logic với export-json-v2.ps1 (đối chiếu code BE FunStudio.Service, không sửa BE):
    //  - flip null giữ nguyên (FlipType Horizontal = 0), isVideo theo CaptureMode = 1
    //  - selfbooth: processvideo gửi kèm gói chụp, nếu không BE xoá hết gói chụp local
    //  - sticker trùng chỉ gửi 1 lần, processimage chỉ gửi sticker còn file
    //  - thời gian từng bước = 0 thì gửi 1 (Admin bắt buộc > 0)
    public static partial class Tx
    {
        public static string StatusText(object status)
        {
            if (!V.Has(status)) return "(trống)";
            switch (V.Int(status))
            {
                case 1: return "1 Mới tạo";
                case 2: return "2 Chưa cập nhật";
                case 3: return "3 Đẩy lỗi";
                case 4: return "4 Đã lên Admin";
                default: return V.Str(status);
            }
        }

        // Service FSAsyncTransaction chỉ tự đẩy lại Status 1/3, có FrameId + LayoutId, tạo trong 5 ngày
        public static string AutoRetryHint(Row row)
        {
            int s = V.Int(row["Status"]);
            if (s == 4) return "Đã lên Admin.";
            if (s == 2) return "Status 2: service không tự đẩy lại, cần đẩy bằng tool.";
            if (s != 1 && s != 3) return "Status trống: service không tự đẩy lại.";
            if (!V.Has(row["FrameId"]) || !V.Has(row["LayoutId"])) return "Thiếu FrameId/LayoutId: service không tự đẩy lại.";
            var created = V.Date(row["CreatedTime"]);
            if (created.HasValue && created.Value < DateTime.UtcNow.AddDays(-5)) return "Tạo quá 5 ngày: service không tự đẩy lại.";
            return "Service sẽ tự đẩy lại.";
        }

        public static Row GetRow(string id) => Db.One("SELECT * FROM Transactions WHERE Id = @id LIMIT 1", "@id", id);

        public static List<Row> Packages(string id) =>
            Db.TableExists("TransactionPhotoPackageLayoutThemes")
                ? Db.Query("SELECT PhotoPackageId, LayoutId, ThemeId, NumberOfPrint FROM TransactionPhotoPackageLayoutThemes WHERE TransactionId = @id ORDER BY Id", "@id", id)
                : new List<Row>();

        static List<Dictionary<string, object>> Stickers(string id, bool forProcessImage, List<string> notes)
        {
            var list = new List<Dictionary<string, object>>();
            if (!Db.TableExists("TransactionStickers")) return list;
            var rows = Db.Query("SELECT StickerId, Width, Height, AxisX, AxisY, COUNT(*) AS Total FROM TransactionStickers WHERE TransactionId = @id AND StickerId > 0 GROUP BY StickerId, Width, Height, AxisX, AxisY ORDER BY MIN(Id)", "@id", id);
            int dups = 0;
            foreach (var s in rows)
            {
                dups += V.Int(s["Total"]) - 1;
                if (forProcessImage)
                {
                    if (V.Int(s["Width"]) <= 0 || V.Int(s["Height"]) <= 0) continue;
                    var st = Db.One("SELECT ImageUrl FROM Stickers WHERE Id = @sid LIMIT 1", "@sid", V.Int(s["StickerId"]));
                    var file = st != null && V.Has(st["ImageUrl"]) ? Cfg.FolderPhotoBooth + V.Str(st["ImageUrl"]) : null;
                    if (file == null || !File.Exists(file)) { notes.Add($"Bỏ sticker {s["StickerId"]}: không còn trên máy (BE sẽ lỗi nếu gửi)."); continue; }
                }
                list.Add(new Dictionary<string, object>
                {
                    ["rotate"] = 0, ["stickerId"] = V.Int(s["StickerId"]), ["width"] = V.Int(s["Width"]), ["height"] = V.Int(s["Height"]),
                    ["axisX"] = V.Int(s["AxisX"]), ["axisY"] = V.Int(s["AxisY"])
                });
            }
            if (dups > 0) notes.Add($"TransactionStickers có {dups} dòng trùng: chỉ gửi {list.Count} sticker.");
            if (forProcessImage && list.Count > 0) notes.Add("DB không lưu góc xoay sticker: ảnh gen lại đặt sticker thẳng.");
            return list;
        }

        static int LayoutFrame(int layoutId)
        {
            var l = Db.One("SELECT FrameId FROM Layouts WHERE Id = @lid LIMIT 1", "@lid", layoutId);
            return l == null ? 0 : V.Int(l["FrameId"]);
        }

        // File BE cần khi đẩy lên Admin (TransactionService.SyncUpdateTransaction). Thiếu thì BE không đẩy, Status thành 3.
        public static FileCheck UploadCheck(Row row, List<Dictionary<string, object>> listImages)
        {
            var c = new FileCheck();
            string id = V.Str(row["Id"]);
            string dir = Path.Combine(Cfg.FolderImage, id);
            int outputs = 0;
            if (V.Bool(row["IsSelfBooth"]))
                foreach (var p in Packages(id))
                {
                    if (V.Int(p["NumberOfPrint"]) <= 0) continue;
                    outputs += LayoutFrame(V.Int(p["LayoutId"])) == 1 ? 2 : 1; // layout 2x6 ra 2 bộ
                }
            if (outputs == 0) outputs = 1;
            c.OutputCount = outputs;

            var required = new List<string> { id + ".png" };
            bool isVideo = V.Int(row["CaptureMode"]) == 1;
            if (isVideo) required.Add(id + ".mp4");
            if (outputs > 1)
            {
                required.Add(id + "_VideoGif.mp4");
                for (int n = 2; n <= outputs; n++) { required.Add($"{id}_{n}.png"); required.Add($"{id}_{n}_VideoGif.mp4"); }
            }
            foreach (var name in required)
            {
                var f = new FileInfo(Path.Combine(dir, name));
                if (!f.Exists || f.Length == 0) c.Missing.Add(name);
            }

            bool videoWillRegen = false;
            if (isVideo && c.Missing.Contains(id + ".mp4"))
            {
                var avis = listImages.Select(i => Regex.Match(V.Str(Json.Get(i, "fileName")), @"\d+")).Where(m => m.Success).Select(m => m.Value + ".avi").ToList();
                var missingAvi = avis.Where(a => !File.Exists(Path.Combine(dir, a))).ToList();
                if (avis.Count > 0 && missingAvi.Count == 0) { videoWillRegen = true; c.Info.Add($"Thiếu {id}.mp4 nhưng có đủ .avi: BE sẽ gen lại video ở nền rồi mới đẩy."); }
                else c.Info.Add($"Thiếu {id}.mp4 và thiếu {missingAvi.Count} file .avi: BE không gen được video.");
            }
            bool force = V.Int(row["NumberOfGenVideo"]) > 4;
            if (force) c.Info.Add("NumberOfGenVideo > 4: BE vẫn đẩy lên dù thiếu file.");
            if (!force) c.Blocking = c.Missing.Where(m => !(videoWillRegen && m == id + ".mp4")).ToList();
            return c;
        }

        public static List<string> PackageProblems(List<Row> packages)
        {
            var problems = new List<string>();
            foreach (var p in packages)
                if (V.Int(p["PhotoPackageId"]) <= 0 || V.Int(p["LayoutId"]) <= 0 || V.Int(p["ThemeId"]) <= 0 || V.Int(p["NumberOfPrint"]) <= 0)
                    problems.Add($"Dòng gói {p["PhotoPackageId"]} / layout {p["LayoutId"]} / theme {p["ThemeId"]} có giá trị <= 0 (in {p["NumberOfPrint"]}).");
            foreach (var g in packages.GroupBy(p => $"{p["PhotoPackageId"]} / {p["LayoutId"]} / {p["ThemeId"]}").Where(g => g.Count() > 1))
                problems.Add($"Trùng {g.Count()} dòng gói/layout/theme {g.Key}.");
            return problems;
        }

        // processimage chỉ gen nhiều bộ khi có đúng 2 dòng gói
        static (bool Possible, int Outputs, string Reason) RegenPlan(Row row)
        {
            var rows = Packages(V.Str(row["Id"])).Where(p => V.Int(p["NumberOfPrint"]) > 0).ToList();
            var check = UploadCheck(row, new List<Dictionary<string, object>>());
            if (check.OutputCount <= 1) return (true, 1, "Gói chỉ có 1 bộ ảnh.");
            if (rows.Count == check.OutputCount && rows.Count == 2) return (true, 2, "Gen 2 bộ, các khung dùng chung ảnh gốc.");
            return (false, check.OutputCount, $"BE cần {check.OutputCount} bộ ảnh nhưng processimage chỉ gen tối đa 2 bộ theo 2 dòng gói ({rows.Count} dòng). Không gen lại đủ được.");
        }

        public static Built Build(string id, string api, bool selfboothAllOutputs = false)
        {
            var row = GetRow(id);
            if (row == null) return null;
            var b = new Built { Row = row };
            int layoutId = V.Int(row["LayoutId"]), themeId = V.Int(row["ThemeId"]), captureMode = V.Int(row["CaptureMode"]);
            bool isSelfBooth = V.Bool(row["IsSelfBooth"]);
            int frameId = V.Int(row["FrameId"]);
            if (frameId == 0) frameId = LayoutFrame(layoutId);
            b.FrameId = frameId;

            var lt = Db.One("SELECT Id FROM LayoutThemes WHERE ThemeId = @t AND LayoutId = @l LIMIT 1", "@t", themeId, "@l", layoutId);
            if (lt != null) b.ThemeDetailId = V.Int(lt["Id"]);
            else if (frameId != 9) b.Notes.Add($"Không có LayoutThemes cho layout {layoutId} + theme {themeId} (themeDetailId = 0).");

            var images = V.Str(row["Images"]);
            if (images.Trim() != "")
            {
                try
                {
                    if (Json.Parse(images) is object[] arr)
                        foreach (var img in arr)
                        {
                            var fileName = V.Str(Json.Get(img, "fileName"));
                            if (fileName.Trim() == "") continue;
                            var rot = Json.Get(img, "rotate"); var flip = Json.Get(img, "flip");
                            var isDb = Json.Get(img, "isDigitalBackground"); var dbId = Json.Get(img, "digitalBackgroundId");
                            b.ListImages.Add(new Dictionary<string, object>
                            {
                                ["fileName"] = fileName,
                                ["rotate"] = V.Has(rot) ? V.Dec(rot) : 0m,
                                ["flip"] = V.Has(flip) ? (object)V.Int(flip) : null,
                                ["isDigitalBackground"] = isDb != null ? (object)V.Bool(isDb) : null,
                                ["digitalBackgroundId"] = V.Has(dbId) ? (object)V.Int(dbId) : null,
                            });
                        }
                }
                catch (Exception ex) { b.Notes.Add("Không đọc được cột Images: " + ex.Message); }
            }
            if (b.ListImages.Count == 0) b.Notes.Add("Giao dịch không có listImages.");

            var stickers = Stickers(id, api == "ProcessImage", b.Notes);

            var packageRows = new List<Dictionary<string, object>>();
            if (isSelfBooth)
            {
                var packages = Packages(id);
                Dictionary<string, object> P(Row p) => new Dictionary<string, object>
                {
                    ["PhotoPackageId"] = V.Int(p["PhotoPackageId"]), ["LayoutId"] = V.Int(p["LayoutId"]),
                    ["ThemeId"] = V.Int(p["ThemeId"]), ["NumberOfPrint"] = V.Int(p["NumberOfPrint"])
                };
                if (api == "ProcessImage" && selfboothAllOutputs)
                {
                    packageRows.AddRange(packages.Where(p => V.Int(p["NumberOfPrint"]) > 0).Select(P));
                    b.Notes.Add($"Gen lại {packageRows.Count} bộ ảnh selfbooth, các khung dùng chung ảnh gốc.");
                }
                else if (api == "ProcessImage")
                {
                    if (packages.Count > 1) b.Notes.Add($"Selfbooth {packages.Count} dòng gói: chỉ gen lại bộ 1, các bộ khác giữ nguyên.");
                }
                else
                {
                    packageRows.AddRange(packages.Select(P));
                    if (packages.Count == 0) b.Notes.Add("Selfbooth nhưng không có dòng gói chụp trong DB.");
                    foreach (var pr in PackageProblems(packages)) b.Notes.Add("Gói chụp: " + pr + " BE sẽ bỏ qua cả lần cập nhật.");
                }
            }

            int purchase = V.Int(row["PurchaseDuration"]), capture = V.Int(row["CaptureDuration"]), edit = V.Int(row["EditDuration"]);
            if (api == "ProcessVideo")
            {
                if (purchase <= 0) { purchase = 1; b.Notes.Add("purchaseDuration = 0 trong DB, gửi 1."); }
                if (capture <= 0) { capture = 1; b.Notes.Add("captureDuration = 0 trong DB, gửi 1."); }
                if (edit <= 0) { edit = 1; b.Notes.Add("editDuration = 0 trong DB, gửi 1."); }
            }

            var body = new Dictionary<string, object>
            {
                ["transactionId"] = V.Str(row["Id"]),
                ["code"] = V.Str(row["Code"]),
                ["PaymentMethod"] = V.Int(row["PaymentMethod"]),
                ["frameId"] = frameId,
                ["layoutId"] = layoutId,
                ["themeId"] = themeId,
                ["themeDetailId"] = b.ThemeDetailId,
                ["backgroundId"] = V.Int(row["BackgroundId"]),
                ["filterId"] = V.Int(row["FilterId"]),
                ["captureMode"] = captureMode,
                ["isVideo"] = captureMode == 1,
                ["isFile"] = V.Bool(row["IsFile"]),
                ["voucherCode"] = V.Str(row["VoucherCode"]),
                ["purchaseDuration"] = purchase,
                ["captureDuration"] = capture,
                ["editDuration"] = edit,
                ["printNumber"] = V.Int(row["PrintNumber"]),
                ["layoutAmount"] = V.Dec(row["LayoutAmount"]),
                ["printAmount"] = V.Dec(row["PrintAmount"]),
                ["discount"] = V.Dec(row["Discount"]),
                ["deposit"] = V.Dec(row["Deposit"]),
                ["pinCode"] = V.Str(row["Pincode"]),
                ["refundAmount"] = V.Dec(row["RefundAmount"]),
                ["refundReason"] = V.Str(row["RefundReason"]),
                ["isConfirmPolicy"] = V.Bool(row["IsConfirmPolicy"]),
                ["isSelfBooth"] = isSelfBooth,
                ["promptTemplateId"] = V.Int(row["PromptTemplateId"]),
                ["pinCodeDownload"] = V.Str(row["PinCodeDownload"]),
                ["isLinkTransactionToZMA"] = V.Bool(row["IsLinkTransactionToZMA"]),
                ["CustomerPhoneNumber"] = V.Str(row["CustomerPhoneNumber"]),
                ["listSticker"] = stickers,
                ["listImages"] = b.ListImages,
                ["photoPackageLayoutThemes"] = packageRows,
            };
            b.Json = Json.Serialize(body);
            return b;
        }

        static ApiResult Call(string api, string json) =>
            Be.Post(api == "ProcessImage" ? "api/file/processimage" : "api/file/processvideo", json, api);

        // Giao dịch video: BE gen video ở nền rồi mới đẩy lên, chờ Status 4
        public static Row WaitSynced(string id, int seconds, CancellationToken ct, Action<string> status)
        {
            var row = GetRow(id);
            var deadline = DateTime.Now.AddSeconds(seconds);
            while (row != null && V.Int(row["Status"]) != 4 && DateTime.Now < deadline && !ct.IsCancellationRequested)
            {
                status?.Invoke($"Đang chờ BE gen video và đẩy {id} (tối đa tới {deadline:HH:mm:ss})...");
                ct.WaitHandle.WaitOne(3000);
                row = GetRow(id);
            }
            return row;
        }

        public static Outcome Push(string id, CancellationToken ct, Action<string> status = null, bool waitVideo = true)
        {
            var b = Build(id, "ProcessVideo");
            if (b == null) return new Outcome { Skipped = true, Message = "Không tìm thấy giao dịch." };
            if (V.Int(b.Row["Status"]) == 4) return new Outcome { Ok = true, Skipped = true, Message = "Đã lên Admin, bỏ qua.", Status = 4 };
            if (b.ListImages.Count == 0) return new Outcome { Skipped = true, Message = "Không có listImages, không đẩy được." };
            if (V.Bool(b.Row["IsSelfBooth"]))
            {
                var problems = PackageProblems(Packages(id));
                if (problems.Count > 0) return new Outcome { Skipped = true, Message = "Gói chụp không hợp lệ, BE sẽ từ chối: " + string.Join(" ", problems) };
            }
            var check = UploadCheck(b.Row, b.ListImages);
            if (check.Blocking.Count > 0) return new Outcome { Skipped = true, Message = "Thiếu file: " + string.Join(", ", check.Blocking) + ". Dùng 'Gen lại + đẩy'." };

            long logOff = BeLogSize();
            var res = Call("ProcessVideo", b.Json);
            if (!res.Ok) return new Outcome { Message = $"processvideo lỗi {res.Code}: {res.Body}", Result = res, Notes = b.Notes };
            var after = GetRow(id);
            // Video: BE gen video ở nền rồi mới đẩy. Chạy cả loạt thì không chờ từng cái, người gọi chờ chung cuối lượt.
            if (!waitVideo && after != null && V.Int(after["Status"]) != 4 && V.Int(after["CaptureMode"]) == 1)
                return new Outcome { Ok = true, Pending = true, Status = V.Int(after["Status"]), Result = res, Notes = b.Notes, Message = "Đã gửi, BE đang gen video ở nền." };
            if (after != null && V.Int(after["Status"]) != 4 && V.Int(after["CaptureMode"]) == 1) after = WaitSynced(id, 180, ct, status);
            int st = after == null ? 0 : V.Int(after["Status"]);
            var newLog = st == 4 ? "" : BeLogSince(logOff);
            var errors = ErrorLines(newLog);
            return new Outcome
            {
                Ok = st == 4, Status = st, Result = res, Notes = b.Notes, DuplicateCode = st != 4 && LooksLikeDuplicateCode(newLog),
                Message = st == 4 ? "Đã lên Admin." : $"Chưa lên Admin ({StatusText(st)})." + (errors != "" ? "  Log BE: " + errors : $" Xem log BE {BeLogPath}")
            };
        }

        public static Outcome Regen(string id)
        {
            var row = GetRow(id);
            if (row == null) return new Outcome { Skipped = true, Message = "Không tìm thấy giao dịch." };
            bool all = false;
            if (V.Bool(row["IsSelfBooth"]))
            {
                var plan = RegenPlan(row);
                if (!plan.Possible) return new Outcome { Skipped = true, Message = plan.Reason };
                all = plan.Outputs > 1;
            }
            var b = Build(id, "ProcessImage", all);
            if (b.ListImages.Count == 0) return new Outcome { Skipped = true, Message = "Không có listImages, không gen được." };
            if (b.ThemeDetailId == 0 && b.FrameId != 9) return new Outcome { Skipped = true, Message = "themeDetailId = 0 (layout + theme không có trong LayoutThemes), processimage sẽ lỗi." };
            var res = Call("ProcessImage", b.Json);
            return new Outcome { Ok = res.Ok, Result = res, Notes = b.Notes, Message = res.Ok ? "Gen ảnh xong." : $"processimage lỗi {res.Code}: {res.Body}" };
        }

        public static Diagnosis Diagnose(string id)
        {
            var d = new Diagnosis();
            var row = GetRow(id);
            if (row == null) { d.Action = "Blocked"; d.Summary = "Không tìm thấy giao dịch."; return d; }
            int status = V.Int(row["Status"]);
            bool self = V.Bool(row["IsSelfBooth"]);
            var rec = V.Local(row["RecordAt"]);
            d.Lines.Add($"Giao dịch : {row["Code"]}   ({id})");
            d.Lines.Add($"Trạng thái: {StatusText(row["Status"])}  -  {AutoRetryHint(row)}");
            d.Lines.Add($"Loại      : {(self ? "Selfbooth" : "Thường")}{(V.Int(row["CaptureMode"]) == 1 ? ", có video" : "")}   Layout {row["LayoutId"]}   Ngày {(rec.HasValue ? rec.Value.ToString("yyyy-MM-dd HH:mm") : V.Str(row["RecordAt"]))}");

            if (self)
            {
                var packages = Packages(id);
                d.Lines.Add("");
                d.Lines.Add($"Gói chụp ({packages.Count} dòng):");
                foreach (var p in packages)
                {
                    var l = Db.One("SELECT Code, FrameId FROM Layouts WHERE Id = @lid LIMIT 1", "@lid", V.Int(p["LayoutId"]));
                    var lt = l != null ? V.Str(l["Code"]) + (V.Int(l["FrameId"]) == 1 ? " (2x6, 2 bộ)" : "") : "(không có trên máy)";
                    d.Lines.Add($"  - Gói {p["PhotoPackageId"]}  layout {p["LayoutId"]} {lt}  theme {p["ThemeId"]}  in {p["NumberOfPrint"]} bản");
                }
            }

            if (Db.TableExists("UploadTransactionQueues"))
            {
                var q = Queue(id);
                if (q.Items.Count > 0)
                {
                    int ok = q.Items.Count(i => V.Int(i["Status"]) == 2);
                    d.RawBad = q.Failed.Count + q.Stuck.Count;
                    d.Lines.Add("");
                    d.Lines.Add($"Ảnh gốc selfbooth: {ok}/{q.Items.Count} đã lên, {q.Failed.Count} lỗi, {q.Stuck.Count} kẹt{(q.Missing.Count > 0 ? $", {q.Missing.Count} file mất trên ổ" : "")}");
                }
            }

            if (V.Str(row["Code"]) != "")
            {
                d.RenameCode = ShouldRenameCode(row, out var same);
                if (same.Count > 0)
                {
                    d.Lines.Add("");
                    d.Lines.Add($"MÃ TRÙNG: {row["Code"]} cũng là mã của {same.Count} giao dịch khác: " + string.Join(", ", same.Select(o => $"{o["Id"]} ({StatusText(o["Status"])})")));
                    d.Lines.Add(d.RenameCode ? $"  -> Sẽ đổi mã giao dịch này thành {NewCode(V.Str(row["Code"]))} rồi mới đẩy." : "  -> Giao dịch này giữ mã (đã lên Admin hoặc là dòng cũ hơn).");
                }
            }
            var fill = PlanFill(id);
            if (fill != null)
            {
                d.Lines.Add("");
                d.Lines.Add("DURATION = 0 (thường là lý do không lên Admin), sẽ sửa: " + fill.Text);
            }
            d.Video = Video(row);
            if (d.Video.Missing)
            {
                d.Lines.Add("");
                d.Lines.Add(d.Video.CanRegen ? $"VIDEO: chụp đếm ngược nhưng chưa có {id}.mp4, có đủ {d.Video.Avis.Count} file .avi -> gen lại được."
                                             : $"VIDEO: chụp đếm ngược nhưng chưa có {id}.mp4 và thiếu {d.Video.MissingAvi.Count}/{d.Video.Avis.Count} file .avi -> không gen lại được.");
            }

            var b = Build(id, "ProcessVideo");
            var check = UploadCheck(row, b.ListImages);
            d.Lines.Add("");
            d.Lines.Add($"File BE cần để đẩy ({check.OutputCount} bộ ảnh): {(check.Missing.Count == 0 ? "đủ" : "thiếu " + string.Join(", ", check.Missing))}");
            d.Lines.AddRange(check.Info.Select(i => "  " + i));
            var notes = b.Notes.Where(n => !n.Contains("= 0 trong DB")).ToList();
            if (notes.Count > 0) { d.Lines.Add("Ghi chú:"); d.Lines.AddRange(notes.Select(n => "  - " + n)); }

            if (status == 4 && d.Video.CanRegen) { d.Action = "RegenVideo"; d.Summary = "Đã lên Admin nhưng thiếu video đếm ngược: gen lại video."; return d; }
            if (status == 4) { d.Summary = d.RawBad > 0 ? $"Đã lên Admin. Còn {d.RawBad} ảnh gốc selfbooth cần đẩy lại." : "Đã lên Admin, không cần làm gì."; return d; }
            if (b.ListImages.Count == 0) { d.Action = "Blocked"; d.Summary = "Không có danh sách ảnh trong DB, không gen / đẩy được."; return d; }
            if (self)
            {
                var problems = PackageProblems(Packages(id));
                if (problems.Count > 0) { d.Action = "Blocked"; d.Summary = "Gói chụp không hợp lệ, BE sẽ từ chối: " + string.Join(" ", problems); return d; }
            }
            if (check.Blocking.Count == 0)
            {
                d.Action = "Push";
                d.Summary = d.Video.CanRegen ? "Thiếu video đếm ngược: đẩy lại, BE gen video rồi mới lên Admin." : "Đủ file: chỉ cần đẩy lên Admin.";
                if (d.RenameCode) d.Summary = "Mã trùng: đổi mã rồi đẩy. " + d.Summary;
                return d;
            }
            var missingVideo = check.Blocking.Where(m => m.EndsWith(".mp4") && !m.EndsWith("_VideoGif.mp4")).ToList();
            if (missingVideo.Count > 0) { d.Action = "Blocked"; d.Summary = $"Thiếu video {string.Join(", ", missingVideo)} và không đủ .avi để BE gen lại."; return d; }
            if (b.ThemeDetailId == 0 && b.FrameId != 9) { d.Action = "Blocked"; d.Summary = "Thiếu ảnh nhưng layout + theme không có trong LayoutThemes, processimage sẽ lỗi."; return d; }
            if (self)
            {
                var plan = RegenPlan(row);
                if (!plan.Possible) { d.Action = "Blocked"; d.Summary = plan.Reason; return d; }
                d.Action = "RegenPush"; d.Summary = "Thiếu ảnh: gen lại rồi đẩy. " + plan.Reason; return d;
            }
            d.Action = "RegenPush"; d.Summary = "Thiếu ảnh: gen lại ảnh rồi đẩy lên Admin.";
            return d;
        }

        // Làm đúng việc chẩn đoán gợi ý. Ảnh gốc chỉ đưa về Pending, người gọi gọi BE upload-image 1 lần.
        public static Outcome AutoFix(string id, CancellationToken ct, Action<string> status, bool waitVideo = true, bool fill = true, bool wasFilled = false)
        {
            // Purchase / Capture / EditDuration = 0 hoặc trống: sửa thành 1, Status -> 1
            string filled = "";
            var fp = fill ? PlanFill(id) : null;
            if (wasFilled) filled = "đã sửa Duration, Status -> 1  |  ";
            if (fp != null && ApplyFill(fp)) filled = $"sửa {string.Join(", ", fp.Changes.Select(c => c.Col + " " + (V.Has(c.Old) ? V.Str(c.Old) : "trống") + " -> 1"))}, Status -> 1  |  ";
            var d = Diagnose(id);
            var r = new Outcome { Ok = true, Message = d.Summary };
            string renamed = "";
            if (d.RenameCode && d.Action != "Blocked") renamed = $"đổi mã -> {RenameCode(id)}  |  ";
            switch (d.Action)
            {
                case "RegenVideo": r = RegenVideo(id, ct, status); break;
                case "None": r.Skipped = true; break;
                case "Blocked":
                    if (filled != "") { r.Ok = true; r.Message = "Service BE sẽ tự đẩy lại (giao dịch tạo trong 5 ngày gần nhất). Chưa đẩy ảnh được: " + d.Summary; }
                    else { r.Ok = false; r.Skipped = true; r.Message = "Không xử lý được: " + d.Summary; }
                    break;
                case "Push": r = Push(id, ct, status, waitVideo); break;
                case "RegenPush":
                    var regen = Regen(id);
                    r = regen.Ok ? Push(id, ct, status, waitVideo) : regen;
                    var pm = r.Message;
                    if (regen.Ok && r.Skipped && pm.StartsWith("Thiếu file")) pm = "processimage trả OK nhưng BE vẫn chưa tạo đủ file. Xem log BE.";
                    r.Message = $"gen ảnh: {regen.Message}  ->  {pm}";
                    break;
            }
            if (r.Pending) { r.Message = filled + renamed + r.Message; return r; }
            if (r.DuplicateCode && renamed == "")
            {
                var code = RenameCode(id);
                r.Message += $"  |  Admin báo trùng mã: đã đổi mã thành {code}. Service FSAsyncTransaction sẽ tạo lại giao dịch trên Admin ở lượt sau (vài phút), hoặc bấm Tự xử lý lần nữa.";
            }
            r.Message = filled + renamed + r.Message;
            if (d.RawBad > 0) { r.RawReset = ResetQueue(id); r.Message += $"  |  {r.RawReset} ảnh gốc -> chờ đẩy"; }
            return r;
        }

        // ===== Hàng đợi ảnh gốc selfbooth: 0 Pending, 1 Uploading, 2 Success, 3 Failed =====
        public static QueueSummary Queue(string id)
        {
            var q = new QueueSummary();
            if (!Db.TableExists("UploadTransactionQueues")) return q;
            q.Items = Db.Query("SELECT Id, FileName, FilePath, Status, RetryCount, ErrorMessage, UpdatedTime FROM UploadTransactionQueues WHERE TransactionId = @id ORDER BY Id", "@id", id);
            foreach (var i in q.Items)
            {
                int s = V.Int(i["Status"]);
                if (s == 3) q.Failed.Add(i);
                if (s == 1) { var u = V.Date(i["UpdatedTime"]); if (!u.HasValue || u.Value < DateTime.UtcNow.AddMinutes(-10)) q.Stuck.Add(i); }
                var path = V.Str(i["FilePath"]);
                if (s != 2 && (path == "" || !File.Exists(path))) q.Missing.Add(i);
            }
            return q;
        }

        public static int ResetQueue(string id)
        {
            var q = Queue(id);
            int changed = 0;
            foreach (var i in q.Failed.Concat(q.Stuck))
                changed += Db.Exec("UPDATE UploadTransactionQueues SET Status = 0 WHERE Id = @qid AND Status IN (1, 3)", "@qid", i["Id"]);
            if (changed > 0) Log.Api($"Queue {id} reset {changed} Failed/Uploading -> Pending");
            return changed;
        }

        public static ApiResult UploadQueue() => Be.Post("api/transaction/upload-image", null, "UploadImage");

        // ===== In lại giao dịch =====
        // Giống hệt form In ảnh của BE (FunStudioUpdate/PrintingForm): layout 1, 12, 13, 14 gửi numberOfImage = số bản / 2, layout khác gửi nguyên số bản
        public static readonly long[] HalfLayouts = { 1, 12, 13, 14 };
        public static bool HalvesCopies(object layoutId) => HalfLayouts.Contains(V.Long(layoutId));

        // numberPrint = số nhập như ô số lượng của form BE. matte = true thì thêm isPrintingMatte (form BE không gửi = in bóng)
        public static (string Json, string Summary) PrintBody(string id, int numberPrint, bool matte = false)
        {
            var row = GetRow(id);
            if (row == null) throw new Exception("Không tìm thấy giao dịch " + id);
            long layoutId = V.Long(row["LayoutId"]);
            int numberOfImage = HalvesCopies(layoutId) ? numberPrint / 2 : numberPrint;
            var body = new Dictionary<string, object>
            {
                ["transactionId"] = id, ["layoutId"] = layoutId, ["themeDetailId"] = 1, ["filterId"] = 1, ["AmountLoaded"] = 0, ["numberOfImage"] = numberOfImage, ["index"] = 0
            };
            if (matte) body["isPrintingMatte"] = true;
            string summary = $"In giao dịch {row["Code"]} (layout {layoutId}): numberOfImage = {numberOfImage}" + (HalvesCopies(layoutId) ? $" ({numberPrint} / 2 như form BE)" : "") + (matte ? ", in mờ" : "") + ".";
            if (V.Bool(row["IsSelfBooth"]))
            {
                var items = new List<Dictionary<string, object>>(); int index = 0;
                foreach (var p in Packages(id))
                {
                    if (V.Int(p["NumberOfPrint"]) <= 0) continue;
                    items.Add(new Dictionary<string, object>
                    {
                        ["photoPackageId"] = V.Int(p["PhotoPackageId"]), ["layoutId"] = V.Int(p["LayoutId"]), ["themeId"] = V.Int(p["ThemeId"]),
                        ["numberOfPrint"] = V.Int(p["NumberOfPrint"]), ["index"] = index++, ["isPrintingMatte"] = matte
                    });
                }
                if (items.Count == 0) throw new Exception("Selfbooth nhưng không có gói chụp trong DB, không in được.");
                body["isSelfBooth"] = true;
                body["photoPackageLayoutThemes"] = items;
                summary = "Giao dịch selfbooth: in theo gói chụp trong DB (bỏ qua số bản):\r\n" +
                          string.Join("\r\n", items.Select(i => $"- Khung {V.Int(i["index"]) + 1}: layout {i["layoutId"]}, {i["numberOfPrint"]} bản"));
            }
            return (Json.Serialize(body), summary);
        }
    }
}
