using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Text;

namespace FunStudioTool
{
    // Chạy lệnh cần quyền admin (UAC) bằng PowerShell 64-bit: exe là x86, WebAdministration không chạy ở 32-bit
    public static class Elevated
    {
        public const string CameraScript = @"Import-Module WebAdministration
$pool = '{POOL}'; $p = {PORT}
$noSession = $false
foreach ($a in 'stopliveview', 'closesession') {
    if ($noSession) { break }
    try { Invoke-RestMethod ""http://localhost:$p/api/canon/$a"" -TimeoutSec 5 | Out-Null; Write-Host ""Dong phien cam (${a}): OK"" }
    catch {
        $m = $_.Exception.Message
        if ($m -match '\(400\)') {
            $body = if ($_.ErrorDetails -and $_.ErrorDetails.Message) { [string]$_.ErrorDetails.Message } else { '' }
            $detail = $body
            try { $j = $body | ConvertFrom-Json; foreach ($k in 'message', 'Message', 'msg') { if ($j.$k) { $detail = [string]$j.$k; break } } } catch { }
            if ($body -match 'Not found camera') { Write-Host ""Dong phien cam: BE chua mo phien cam nao - khong can dong""; $noSession = $true }
            elseif ($body -match 'Object reference') { Write-Host ""Dong phien cam: BE chua mo phien cam nao - khong can dong"" }
            else { Write-Host ""Dong phien cam (${a}): CAM DANG LOI - BE bao: $detail - bo qua, se reset USB"" }
        }
        elseif ($m -match 'timed out|time.?out') { Write-Host ""Dong phien cam (${a}): BE may anh khong tra loi - bo qua, binh thuong"" }
        else { Write-Host ""Dong phien cam (${a}): bo qua ($m)"" }
    }
}
Stop-WebAppPool -Name $pool -ErrorAction SilentlyContinue
Write-Host ""Da dung app pool $pool""
Start-Sleep 3
Get-CimInstance Win32_Process -Filter ""Name='w3wp.exe'"" | Where-Object { $_.CommandLine -match ""-ap `""$pool`"""" } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force; Write-Host ""Kill w3wp $($_.ProcessId)"" }
Get-Process | Where-Object { $_.Name -match 'EOS|Canon' } | ForEach-Object { Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue; Write-Host ""Kill $($_.Name)"" }
$devices = @(Get-PnpDevice -PresentOnly | Where-Object { $_.FriendlyName -match 'Canon|EOS' })
if ($devices.Count -eq 0) { Write-Host 'Khong thay thiet bi USB Canon/EOS nao (cam chua cam hoac chua bat?)' }
foreach ($d in $devices) {
    Disable-PnpDevice -InstanceId $d.InstanceId -Confirm:$false -ErrorAction SilentlyContinue
    Start-Sleep 2
    Enable-PnpDevice -InstanceId $d.InstanceId -Confirm:$false -ErrorAction SilentlyContinue
    Write-Host ""Reset USB: $($d.FriendlyName)""
}
Start-Sleep 3
Start-WebAppPool -Name $pool
Write-Host ""Da bat lai app pool $pool""
Start-Sleep 2
try {
    $r = Invoke-RestMethod ""http://localhost:$p/api/canon/getlist"" -TimeoutSec 20
    $name = @($r.response.data)[0].DeviceName
    if ($name) { Write-Host ""=> THANH CONG: BE da nhan camera $name"" }
    else { Write-Host ""=> CHUA XONG: BE khong thay camera nao. Kiem tra cam da bat nguon, cam cap USB roi bam Chay lai cam lan nua."" }
}
catch { Write-Host ""=> LOI: BE may anh chua chay lai ($($_.Exception.Message)). Thu IIS reset roi bam Chay lai cam lan nua."" }";

        // Sửa ApiUrl của BE: Web.config (lưu bản sao trước) + biến môi trường máy ApiUrl nếu có (biến này đè Web.config)
        public const string ApiUrlScript = @"$dir = '{DIR}'; $url = '{URL}'; $test = {TEST}
$cfg = Join-Path $dir 'Web.config'
if (-not (Test-Path $cfg)) { Write-Host ""=> LOI: khong thay $cfg""; return }
function Norm($u) { if (-not $u) { return '' } return $u.Trim().TrimEnd('/').ToLower() }
$xml = New-Object System.Xml.XmlDocument; $xml.PreserveWhitespace = $true; $xml.Load($cfg)
$node = $xml.SelectSingleNode(""/configuration/appSettings/add[@key='ApiUrl']"")
$changed = $false
if ($null -eq $node) { Write-Host ""Web.config khong co ApiUrl, them moi""; $as = $xml.SelectSingleNode('/configuration/appSettings'); $node = $xml.CreateElement('add'); $node.SetAttribute('key', 'ApiUrl'); $node.SetAttribute('value', ''); [void]$as.AppendChild($node) }
$old = $node.GetAttribute('value')
Write-Host ""ApiUrl trong Web.config: $old""
if ((Norm $old) -ne (Norm $url)) {
    $bak = ""$cfg.bak-"" + (Get-Date -Format 'yyyyMMdd-HHmmss')
    Copy-Item $cfg $bak -Force; Write-Host ""Da luu ban sao: $bak""
    $node.SetAttribute('value', $url); $xml.Save($cfg); $changed = $true
    Write-Host ""Da sua Web.config: $old -> $url""
} else { Write-Host 'Web.config da dung, khong sua' }
$envOld = [Environment]::GetEnvironmentVariable('ApiUrl', 'Machine')
$envChanged = $false
if ($envOld -and (Norm $envOld) -ne (Norm $url)) {
    if ($test) { Write-Host ""(thu) bien moi truong ApiUrl = $envOld se duoc sua"" }
    else { [Environment]::SetEnvironmentVariable('ApiUrl', $url, 'Machine'); $envChanged = $true; Write-Host ""Da sua bien moi truong may ApiUrl: $envOld -> $url"" }
} elseif ($envOld) { Write-Host ""Bien moi truong ApiUrl da dung: $envOld"" }
if ($envChanged -and -not $test) { Write-Host 'Bien moi truong doi nen chay iisreset...'; iisreset /restart | Out-Null; Write-Host 'Da iisreset' }
elseif ($changed) { Write-Host 'BE tu khoi dong lai khi Web.config doi (khong can iisreset)' }
$xml2 = New-Object System.Xml.XmlDocument; $xml2.Load($cfg)
$now = $xml2.SelectSingleNode(""/configuration/appSettings/add[@key='ApiUrl']"").GetAttribute('value')
$envNow = [Environment]::GetEnvironmentVariable('ApiUrl', 'Machine')
$eff = if ($envNow) { $envNow } else { $now }
if ((Norm $eff) -eq (Norm $url)) { Write-Host ""=> THANH CONG: BE dang tro ApiUrl = $eff"" }
else { Write-Host ""=> LOI: BE van tro $eff (dung la $url)"" }";

        public static string ApiUrl(string dir, string url, bool test = false) =>
            ApiUrlScript.Replace("{DIR}", dir.Replace("'", "''")).Replace("{URL}", url.Replace("'", "''")).Replace("{TEST}", test ? "$true" : "$false");

        public static string Camera() => CameraScript.Replace("{POOL}", Cfg.CameraAppPool.Replace("'", "''")).Replace("{PORT}", Cfg.CameraPort.ToString());

        // Trả về (đã chạy?, output, giây). Gọi ở luồng nền: chờ tới khi xong.
        // elevate = false chỉ dùng để kiểm thử (không hỏi UAC).
        public static (bool Ran, string Output, int Seconds) Run(string script, bool elevate = true)
        {
            var stamp = DateTime.Now.ToString("yyyyMMdd-HHmmss-fff");
            var tmp = Path.GetTempPath();
            var innerPath = Path.Combine(tmp, $"fs-tool-{stamp}.ps1");
            var outerPath = Path.Combine(tmp, $"fs-tool-{stamp}-run.ps1");
            var logPath = Path.Combine(tmp, $"fs-tool-{stamp}.log");
            File.WriteAllText(innerPath, "& {\r\n$ErrorActionPreference = 'Continue'\r\n" + script + "\r\n} *>&1 | Out-File -FilePath '" + logPath + "' -Encoding utf8", new UTF8Encoding(true));
            // Exe là x86: không đưa đường dẫn sysnative cho UAC (dịch vụ nâng quyền 64-bit không thấy sysnative -> "cannot find the path").
            // Mở PowerShell thường với quyền admin, script này tự chuyển sang PowerShell 64-bit nếu đang chạy 32-bit (WebAdministration cần 64-bit).
            File.WriteAllText(outerPath,
                "$inner = '" + innerPath + "'\r\n" +
                "$ps64 = Join-Path $env:windir 'sysnative\\WindowsPowerShell\\v1.0\\powershell.exe'\r\n" +
                "if (-not [Environment]::Is64BitProcess -and (Test-Path $ps64)) { & $ps64 -NoProfile -ExecutionPolicy Bypass -File $inner; exit $LASTEXITCODE }\r\n" +
                "& $inner\r\n", new UTF8Encoding(true));
            var ps = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), @"System32\WindowsPowerShell\v1.0\powershell.exe");
            if (!File.Exists(ps)) ps = "powershell.exe";
            var started = DateTime.Now;
            try
            {
                var psi = new ProcessStartInfo(ps, $"-NoProfile -ExecutionPolicy Bypass -File \"{outerPath}\"")
                { UseShellExecute = elevate, WindowStyle = ProcessWindowStyle.Hidden, CreateNoWindow = !elevate, WorkingDirectory = tmp };
                if (elevate) psi.Verb = "runas";
                using (var proc = Process.Start(psi))
                {
                    proc.WaitForExit();
                    var output = File.Exists(logPath) ? File.ReadAllText(logPath, Encoding.UTF8) : "(không có output)";
                    output += $"\r\nXong sau {(int)(DateTime.Now - started).TotalSeconds}s (exit {proc.ExitCode})";
                    return (true, output.Trim(), (int)(DateTime.Now - started).TotalSeconds);
                }
            }
            catch (Win32Exception ex)
            {
                var msg = ex.NativeErrorCode == 1223 ? "Đã huỷ ở hộp hỏi quyền admin (UAC)." : $"Không chạy được PowerShell với quyền admin: {ex.Message} ({ps})";
                return (false, msg, 0);
            }
            finally { foreach (var f in new[] { innerPath, outerPath, logPath }) { try { File.Delete(f); } catch { } } }
        }
    }
}
