using System;
using System.Collections.Generic;
using System.Linq;

namespace FunStudioTool
{
    // Vá dữ liệu: giao dịch không lên Admin thường do PurchaseDuration / CaptureDuration / EditDuration = 0 hoặc trống (BE gửi NULL thành 0).
    // Chỉ sửa trường đang bằng 0 / trống thành 1 và đặt Status = 1 để service BE đẩy lại. Không đụng giao dịch đã đồng bộ (Status 4).
    public class FillPlan
    {
        public string Id, Code;
        public List<(string Col, object Old, object New)> Changes = new List<(string, object, object)>();
        public string Text => $"{Code}: " + string.Join(", ", Changes.Select(c => $"{c.Col} {(V.Has(c.Old) ? V.Str(c.Old) : "trống")} -> {c.New}")) + ", Status -> 1";
    }

    public static partial class Tx
    {
        static readonly string[] DurationCols = { "PurchaseDuration", "CaptureDuration", "EditDuration" };

        static bool IsZero(object v) => !V.Has(v) || V.Dec(v) <= 0;

        // SQL lọc giao dịch có Duration = 0 (dùng cho bộ lọc ở trang Đẩy lại)
        public static string MissingDataWhere(string alias = "t") =>
            $" AND IFNULL({alias}.Status, 0) <> 4 AND (IFNULL({alias}.PurchaseDuration, 0) <= 0 OR IFNULL({alias}.CaptureDuration, 0) <= 0 OR IFNULL({alias}.EditDuration, 0) <= 0)";

        public static bool MissingData(Row r) => V.Int(r["Status"]) != 4 && DurationCols.Any(c => IsZero(r[c]));

        public static FillPlan PlanFill(string id)
        {
            var row = Db.One("SELECT Id, Code, Status, PurchaseDuration, CaptureDuration, EditDuration FROM Transactions WHERE Id = @id LIMIT 1", "@id", id);
            if (row == null || V.Int(row["Status"]) == 4) return null;
            var plan = new FillPlan { Id = id, Code = V.Str(row["Code"]) };
            foreach (var c in DurationCols) if (IsZero(row[c])) plan.Changes.Add((c, row[c], 1));
            return plan.Changes.Count == 0 ? null : plan;
        }

        public static bool ApplyFill(FillPlan plan)
        {
            if (plan == null || plan.Changes.Count == 0) return false;
            var sets = string.Join(", ", plan.Changes.Select(c => $"{c.Col} = 1"));
            int n = Db.Exec($"UPDATE Transactions SET {sets}, Status = 1 WHERE Id = @id AND IFNULL(Status, 0) <> 4", "@id", plan.Id);
            if (n > 0) Log.Ui("Vá dữ liệu " + plan.Text);
            return n > 0;
        }
    }
}
