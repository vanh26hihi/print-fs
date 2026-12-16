using System;
using System.Collections.Generic;
using System.Data.Common;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net;
using System.Reflection;
using System.Text;
using System.Web.Script.Serialization;
using System.Xml;

namespace FunStudioTool
{
    // Cấu hình đọc từ Web.config của BE (biến môi trường cùng tên đè lên), lưu thêm vài giá trị vào registry (HKCU\Software\Funstudio\InAnhFunstudio)
    public static class Cfg
    {
        public static string DeployDir = @"D:\FunStudio\deploy\be-photobooth-deploy";
        public static string FolderImage = @"D:\Work\PhotoBooth\Image";
        public static string FolderPhotoBooth = @"D:\Work\PhotoBooth";
        public static string DbPath = @"D:\Work\PhotoBooth\Data\Funstudio.db";
        public static string BeUrl = "http://localhost:8088";
        public static string BeApiUrl = "";
        public static string ExpectedApiUrl = "https://api.funstudio.vn/";
        public static string CameraAppPool = "FS.BackEnd-Devices";
        public static int CameraPort = 8088;
        public static string LoadNote = "";
        public static bool EventMode = false;   // Sự kiện: TẮT (mặc định) thì mở app phải nhập mật khẩu

        public static string SettingsPath => Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "FunStudioTool.settings.json");

        public static void Load()
        {
            var saved = ReadSettings();
            if (saved.TryGetValue("DeployDir", out var d) && d is string ds && ds != "") DeployDir = ds;
            var webConfig = Path.Combine(DeployDir, "Web.config");
            if (File.Exists(webConfig))
            {
                try
                {
                    var xml = new XmlDocument();
                    xml.Load(webConfig);
                    string Get(string key)
                    {
                        var node = xml.SelectSingleNode($"/configuration/appSettings/add[@key='{key}']") as XmlElement;
                        if (node == null) return null;
                        var env = Environment.GetEnvironmentVariable(key, EnvironmentVariableTarget.Machine);
                        return string.IsNullOrEmpty(env) ? node.GetAttribute("value") : env;
                    }
                    FolderImage = NotEmpty(Get("FolderImage"), FolderImage).Replace('/', '\\');
                    FolderPhotoBooth = NotEmpty(Get("FolderPhotoBooth"), FolderPhotoBooth);
                    var folderDb = Get("FolderDatabase"); var dbName = Get("DatabaseName");
                    if (!string.IsNullOrEmpty(folderDb) && !string.IsNullOrEmpty(dbName)) DbPath = Path.Combine(folderDb, dbName);
                    BeApiUrl = Get("ApiUrl") ?? "";
                }
                catch (Exception ex) { LoadNote = "Không đọc được Web.config: " + ex.Message; }
            }
            else LoadNote = "Không thấy " + webConfig + ", dùng đường dẫn mặc định.";

            if (saved.TryGetValue("BeUrl", out var b) && b is string bs && bs != "") BeUrl = bs;
            if (saved.TryGetValue("ExpectedApiUrl", out var e) && e is string es && es != "") ExpectedApiUrl = es;
            if (saved.TryGetValue("CameraAppPool", out var c) && c is string cs && cs != "") CameraAppPool = cs;
            if (saved.TryGetValue("CameraPort", out var p) && p != null) { try { CameraPort = Convert.ToInt32(p); } catch { } }
            EventMode = saved.TryGetValue("EventMode", out var ev) && ev is bool evb && evb;
            FinishMigration();
        }

        // Cài đặt lưu trong registry của user (HKCU\Software\Funstudio\InAnhFunstudio), không tạo file cạnh exe.
        const string RegPath = @"Software\Funstudio\InAnhFunstudio";

        public static void Save()
        {
            try
            {
                using (var k = Microsoft.Win32.Registry.CurrentUser.CreateSubKey(RegPath))
                {
                    k.SetValue("DeployDir", DeployDir ?? ""); k.SetValue("BeUrl", BeUrl ?? ""); k.SetValue("ExpectedApiUrl", ExpectedApiUrl ?? "");
                    k.SetValue("CameraAppPool", CameraAppPool ?? ""); k.SetValue("CameraPort", CameraPort, Microsoft.Win32.RegistryValueKind.DWord);
                    k.SetValue("EventMode", EventMode ? 1 : 0, Microsoft.Win32.RegistryValueKind.DWord);
                }
            }
            catch { }
        }

        static Dictionary<string, object> ReadSettings()
        {
            var d = new Dictionary<string, object>();
            try
            {
                using (var k = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(RegPath))
                    if (k != null)
                    {
                        foreach (var name in new[] { "DeployDir", "BeUrl", "ExpectedApiUrl", "CameraAppPool" }) if (k.GetValue(name) is string s) d[name] = s;
                        if (k.GetValue("CameraPort") is int port) d["CameraPort"] = port;
                        if (k.GetValue("EventMode") is int ev) d["EventMode"] = ev == 1;
                        return d;
                    }
                // Bản cũ lưu FunStudioTool.settings.json cạnh exe: đọc 1 lần, chuyển sang registry rồi xoá file
                if (File.Exists(SettingsPath) && Json.Parse(File.ReadAllText(SettingsPath)) is Dictionary<string, object> old)
                {
                    d = old;
                    MigrateOld = true;
                }
            }
            catch { }
            return d;
        }

        static bool MigrateOld;

        static void FinishMigration()
        {
            if (!MigrateOld) return;
            MigrateOld = false;
            Save();
            try { File.Delete(SettingsPath); } catch { }
        }
        static string NotEmpty(string v, string def) => string.IsNullOrWhiteSpace(v) ? def : v;

        public static string Norm(string url) => (url ?? "").Trim().TrimEnd('/').ToLowerInvariant();
        public static bool ApiUrlWrong => BeApiUrl != "" && Norm(BeApiUrl) != Norm(ExpectedApiUrl);
        public static string Be(string path) => BeUrl.Trim().TrimEnd('/') + "/" + path.TrimStart('/');
        public static string LogDir => Path.Combine(Path.GetDirectoryName(FolderImage.TrimEnd('\\')) ?? @"D:\Work\PhotoBooth", "Logs");
    }

    public static class Json
    {
        static JavaScriptSerializer New() => new JavaScriptSerializer { MaxJsonLength = int.MaxValue, RecursionLimit = 200 };
        public static string Serialize(object o) => New().Serialize(o);
        public static object Parse(string s) => New().DeserializeObject(s);

        // Thụt lề cho dễ đọc khi hiện ra màn hình / ghi log
        public static string Pretty(string json)
        {
            var sb = new StringBuilder(); int indent = 0; bool inStr = false;
            for (int i = 0; i < json.Length; i++)
            {
                char ch = json[i];
                if (ch == '"' && (i == 0 || json[i - 1] != '\\')) inStr = !inStr;
                if (inStr) { sb.Append(ch); continue; }
                switch (ch)
                {
                    case '{': case '[':
                        if (i + 1 < json.Length && (json[i + 1] == '}' || json[i + 1] == ']')) { sb.Append(ch).Append(json[i + 1]); i++; break; }
                        sb.Append(ch).Append("\r\n").Append(new string(' ', ++indent * 2)); break;
                    case '}': case ']': sb.Append("\r\n").Append(new string(' ', --indent * 2)).Append(ch); break;
                    case ',': sb.Append(ch).Append("\r\n").Append(new string(' ', indent * 2)); break;
                    case ':': sb.Append(": "); break;
                    default: sb.Append(ch); break;
                }
            }
            return sb.ToString();
        }

        public static object Get(object dict, string key)
        {
            if (dict is IDictionary<string, object> d)
                foreach (var kv in d) if (string.Equals(kv.Key, key, StringComparison.OrdinalIgnoreCase)) return kv.Value;
            return null;
        }
    }

    // Đổi kiểu giá trị đọc từ DB / JSON
    public static class V
    {
        public static string Str(object v) => v == null || v is DBNull ? "" : Convert.ToString(v, CultureInfo.InvariantCulture);
        public static int Int(object v, int def = 0)
        {
            if (v == null || v is DBNull) return def;
            try { return Convert.ToInt32(v, CultureInfo.InvariantCulture); } catch { }
            return int.TryParse(Str(v).Trim(), NumberStyles.Any, CultureInfo.InvariantCulture, out var r) ? r : def;
        }
        public static long Long(object v) { try { return Convert.ToInt64(v, CultureInfo.InvariantCulture); } catch { return 0; } }
        public static decimal Dec(object v)
        {
            if (v == null || v is DBNull || Str(v) == "") return 0m;
            try { return Convert.ToDecimal(v, CultureInfo.InvariantCulture); } catch { return 0m; }
        }
        public static bool Bool(object v)
        {
            if (v == null || v is DBNull) return false;
            if (v is bool b) return b;
            var t = Str(v).Trim().ToLowerInvariant();
            return t == "true" || t == "1";
        }
        public static DateTime? Date(object v)
        {
            if (v == null || v is DBNull) return null;
            if (v is DateTime dt) return dt;
            return DateTime.TryParse(Str(v), CultureInfo.InvariantCulture, DateTimeStyles.None, out var r) ? r : (DateTime?)null;
        }
        // BE lưu RecordAt / CreatedTime theo giờ UTC (DateTime.UtcNow): đổi sang giờ máy để hiển thị, và ngược lại khi lọc
        public static DateTime? Local(object v) { var d = Date(v); return d.HasValue ? DateTime.SpecifyKind(d.Value, DateTimeKind.Utc).ToLocalTime() : (DateTime?)null; }
        public static string UtcSql(DateTime local) => DateTime.SpecifyKind(local, DateTimeKind.Local).ToUniversalTime().ToString("yyyy-MM-dd HH:mm:ss");
        public static bool Has(object v) => v != null && !(v is DBNull) && Str(v) != "";
    }

    public static class Log
    {
        public static event Action<string> Line;
        public static void Api(string msg)
        {
            try
            {
                Directory.CreateDirectory(Cfg.LogDir);
                File.AppendAllText(Path.Combine(Cfg.LogDir, "process-api.log"), DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + " " + msg + "\r\n", Encoding.UTF8);
            }
            catch { }
        }
        public static void Ui(string msg) { Api("APP " + msg); Line?.Invoke(DateTime.Now.ToString("HH:mm:ss") + "  " + msg); }
    }

    public class Row : Dictionary<string, object>
    {
        public Row() : base(StringComparer.OrdinalIgnoreCase) { }
        public new object this[string key] { get => TryGetValue(key, out var v) ? v : null; set => base[key] = value; }
    }

    // SQLite của BE: nạp System.Data.SQLite.dll có sẵn trên máy (không đóng gói kèm exe)
    public static class Db
    {
        static Type connType;
        static readonly Dictionary<string, bool> tables = new Dictionary<string, bool>();
        public static string Error = "";

        public static bool Init()
        {
            var candidates = new[]
            {
                Path.Combine(Path.GetDirectoryName(Cfg.DbPath) ?? "", "System.Data.SQLite.dll"),
                @"D:\Work\PhotoBooth\Data\System.Data.SQLite.dll",
                Path.Combine(Cfg.DeployDir, "bin", "System.Data.SQLite.dll"),
                Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "System.Data.SQLite.dll"),
            };
            foreach (var dll in candidates.Where(File.Exists))
            {
                try
                {
                    var asm = Assembly.UnsafeLoadFrom(dll);
                    connType = asm.GetType("System.Data.SQLite.SQLiteConnection", true);
                    using (Open()) { }
                    Error = "";
                    return true;
                }
                catch (Exception ex) { Error = dll + ": " + (ex.InnerException?.Message ?? ex.Message); connType = null; }
            }
            if (Error == "") Error = "Không thấy System.Data.SQLite.dll (đã tìm: " + string.Join(", ", candidates) + ")";
            return false;
        }

        public static bool Ready => connType != null;

        public static DbConnection Open()
        {
            if (!File.Exists(Cfg.DbPath)) throw new FileNotFoundException("Không thấy DB: " + Cfg.DbPath);
            var c = (DbConnection)Activator.CreateInstance(connType, "Data Source=" + Cfg.DbPath + ";Version=3;Default Timeout=30;");
            c.Open();
            return c;
        }

        static DbCommand Cmd(DbConnection c, string sql, object[] p)
        {
            var cmd = c.CreateCommand();
            cmd.CommandText = sql;
            for (int i = 0; i + 1 < p.Length; i += 2)
            {
                var prm = cmd.CreateParameter();
                prm.ParameterName = (string)p[i];
                prm.Value = p[i + 1] ?? DBNull.Value;
                cmd.Parameters.Add(prm);
            }
            return cmd;
        }

        // p: "@ten", giá trị, "@ten2", giá trị2...
        public static List<Row> Query(string sql, params object[] p)
        {
            var list = new List<Row>();
            using (var c = Open())
            using (var cmd = Cmd(c, sql, p))
            using (var r = cmd.ExecuteReader())
            {
                while (r.Read())
                {
                    var row = new Row();
                    for (int i = 0; i < r.FieldCount; i++)
                    {
                        object v;
                        try { v = r.GetValue(i); } catch { v = r.IsDBNull(i) ? null : r.GetString(i); }
                        row[r.GetName(i)] = v is DBNull ? null : v;
                    }
                    list.Add(row);
                }
            }
            return list;
        }

        public static Row One(string sql, params object[] p) => Query(sql, p).FirstOrDefault();

        public static int Exec(string sql, params object[] p)
        {
            using (var c = Open())
            using (var cmd = Cmd(c, sql, p)) return cmd.ExecuteNonQuery();
        }

        public static bool TableExists(string name)
        {
            lock (tables)
            {
                if (!tables.TryGetValue(name, out var ok))
                    tables[name] = ok = One("SELECT name FROM sqlite_master WHERE type = 'table' AND name = @n", "@n", name) != null;
                return ok;
            }
        }
    }

    public class ApiResult
    {
        public bool Ok; public string Code = ""; public string Body = ""; public string Url = ""; public string Request = "";
        public override string ToString() => $"POST {Url}\r\n{Request}\r\n\r\n===== RESPONSE {Code} =====\r\n{Body}";
    }

    public static class Be
    {
        public static ApiResult Post(string path, string json, string logName, int timeoutSec = 1800)
        {
            var url = path.StartsWith("http") ? path : Cfg.Be(path);
            var res = new ApiResult { Url = url, Request = json == null ? "" : Json.Pretty(json) };
            Log.Api($"{logName} REQUEST_URL={url}");
            if (json != null) Log.Api($"{logName} REQUEST_BODY={json}");
            try
            {
                var req = (HttpWebRequest)WebRequest.Create(url);
                req.Method = "POST";
                req.Timeout = req.ReadWriteTimeout = timeoutSec * 1000;
                var bytes = json == null ? new byte[0] : Encoding.UTF8.GetBytes(json);
                if (json != null) req.ContentType = "application/json; charset=utf-8";
                req.ContentLength = bytes.Length;
                if (bytes.Length > 0) using (var s = req.GetRequestStream()) s.Write(bytes, 0, bytes.Length);
                using (var resp = (HttpWebResponse)req.GetResponse())
                using (var sr = new StreamReader(resp.GetResponseStream()))
                {
                    res.Code = ((int)resp.StatusCode).ToString(); res.Body = sr.ReadToEnd(); res.Ok = true;
                }
            }
            catch (WebException ex) when (ex.Response is HttpWebResponse r)
            {
                res.Code = ((int)r.StatusCode).ToString();
                try { using (var sr = new StreamReader(r.GetResponseStream())) res.Body = sr.ReadToEnd(); } catch { }
                if (string.IsNullOrWhiteSpace(res.Body)) res.Body = ex.Message;
            }
            catch (Exception ex) { res.Code = "Lỗi"; res.Body = ex.Message; }
            Log.Api($"{logName} RESPONSE_CODE={res.Code}");
            Log.Api($"{logName} RESPONSE_BODY={res.Body}");
            return res;
        }
    }
}
