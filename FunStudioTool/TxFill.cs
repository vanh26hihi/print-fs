using System;
using System.Collections.Generic;
using System.Linq;

namespace FunStudioTool
{
    // Vá dữ liệu thiếu: giao dịch không lên Admin thường do PurchaseDuration / EditDuration = 0 hoặc null,
    // hoặc cả dòng dữ liệu phiên chụp bị null. Lấy tạm giá trị từ giao dịch bên cạnh (thứ tự dòng trong DB:
    // trên 1 -> dưới 1 -> trên 2, trên 3... -> dưới 2, dưới 3...), rồi đặt Status = 1 để service BE đẩy lại.
    public class FillPlan
    {
        public string Id, Code, Kind;                 // Kind: "Duration" (chỉ thiếu thời lượng) | "AllNull" (null cả dòng)
        public Row Donor;                             // null = không tìm được giao dịch nào để lấy
        public string DonorWhere;                     // "trên 1", "dưới 1", "trên 2"...
        public List<(string Col, object Old, object New)> Changes = new List<(string, object, object)>();
        public string Text => Donor == null
            ? $"{Code}: thiếu {(Kind == "AllNull" ? "toàn bộ dữ liệu" : "PurchaseDuration / EditDuration")} nhưng không tìm được giao dịch bên cạnh có đủ dữ liệu"
            : $"{Code}: lấy từ {V.Str(Donor["Code"])} ({DonorWhere}): " + string.Join(", ", Changes.Select(c => $"{c.Col} {Show(c.Old)} -> {Show(c.New)}")) + ", Status -> 1";
        static string Show(object v) => V.Has(v) ? V.Str(v) : "null";
    }

    public static partial class Tx
    {
        // Các trường phiên chụp BE gửi lên Admin (UpdateTransactionEntity) có thể lấy tạm từ giao dịch khác
        public static readonly string[] FillCols = { "FrameId", "LayoutId", "ThemeId", "FilterId", "PrintNumber", "LayoutAmount", "PrintAmount", "CaptureMode", "PurchaseDuration", "CaptureDuration", "EditDuration" };
        static readonly string[] DurationCols = { "PurchaseDuration", "EditDuration" };
        static HashSet<string> txCols;

        static HashSet<string> TxColumns()
        {
            if (txCols == null) txCols = new HashSet<string>(Db.Query("PRAGMA table_info(Transactions)").Select(r => V.Str(r["name"])), StringComparer.OrdinalIgnoreCase);
            return txCols;
        }

        static bool IsEmpty(object v) => !V.Has(v);
        static bool EmptyOrZero(object v) => !V.Has(v) || V.Dec(v) == 0;
        static bool Bad(string col, object v) => DurationCols.Contains(col) ? EmptyOrZero(v) : IsEmpty(v);

        // SQL lọc giao dịch thiếu dữ liệu (dùng cho bộ lọc ở trang Đẩy lại)
        public static string MissingDataWhere(string alias = "t") =>
            $" AND IFNULL({alias}.Status, 0) <> 4 AND (IFNULL({alias}.PurchaseDuration, 0) = 0 OR IFNULL({alias}.EditDuration, 0) = 0 OR {alias}.LayoutId IS NULL OR {alias}.FrameId IS NULL)";

        public static bool MissingData(Row r) =>
            V.Int(r["Status"]) != 4 && (EmptyOrZero(r["PurchaseDuration"]) || EmptyOrZero(r["EditDuration"]) || IsEmpty(r["LayoutId"]) || IsEmpty(r["FrameId"]));

        public static FillPlan PlanFill(string id)
        {
            var cols = FillCols.Where(TxColumns().Contains).ToArray();
            var row = Db.One("SELECT rowid AS _rid, * FROM Transactions WHERE Id = @id LIMIT 1", "@id", id);
            if (row == null || V.Int(row["Status"]) == 4) return null;
            bool allNull = IsEmpty(row["LayoutId"]) && IsEmpty(row["FrameId"]);
            var need = allNull ? cols.Where(c => Bad(c, row[c])).ToList() : cols.Where(c => DurationCols.Contains(c) && Bad(c, row[c])).ToList();
            if (need.Count == 0) return null;
            var plan = new FillPlan { Id = id, Code = V.Str(row["Code"]), Kind = allNull ? "AllNull" : "Duration" };

            // Giao dịch bên cạnh theo thứ tự dòng trong DB (rowid): trên 1, dưới 1, rồi tiếp lên trên, hết trên thì xuống dưới
            long rid = V.Long(row["_rid"]);
            var above = Db.Query("SELECT rowid AS _rid, * FROM Transactions WHERE rowid < @r ORDER BY rowid DESC LIMIT 200", "@r", rid);
            var below = Db.Query("SELECT rowid AS _rid, * FROM Transactions WHERE rowid > @r ORDER BY rowid ASC LIMIT 200", "@r", rid);
            var order = new List<(Row R, string Where)>();
            if (above.Count > 0) order.Add((above[0], "trên 1"));
            if (below.Count > 0) order.Add((below[0], "dưới 1"));
            for (int i = 1; i < above.Count; i++) order.Add((above[i], "trên " + (i + 1)));
            for (int i = 1; i < below.Count; i++) order.Add((below[i], "dưới " + (i + 1)));

            // Lấy từ 1 giao dịch duy nhất có đủ mọi trường cần (layout / frame / theme đi cùng nhau)
            foreach (var (r, where) in order)
            {
                if (need.Any(c => Bad(c, r[c]))) continue;
                if (allNull && (IsEmpty(r["LayoutId"]) || IsEmpty(r["FrameId"]))) continue;
                plan.Donor = r; plan.DonorWhere = where;
                foreach (var c in need) plan.Changes.Add((c, row[c], r[c]));
                break;
            }
            return plan;
        }

        public static bool ApplyFill(FillPlan plan)
        {
            if (plan?.Donor == null || plan.Changes.Count == 0) return false;
            var sets = plan.Changes.Select((c, i) => $"{c.Col} = @v{i}").ToList();
            var p = new List<object>();
            for (int i = 0; i < plan.Changes.Count; i++) { p.Add("@v" + i); p.Add(plan.Changes[i].New); }
            p.Add("@id"); p.Add(plan.Id);
            int n = Db.Exec($"UPDATE Transactions SET {string.Join(", ", sets)}, Status = 1 WHERE Id = @id AND IFNULL(Status, 0) <> 4", p.ToArray());
            if (n > 0) Log.Ui("Vá dữ liệu " + plan.Text);
            return n > 0;
        }
    }
}
