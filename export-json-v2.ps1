# Transactions Viewer v3 - gen lại ảnh / đẩy lại giao dịch lỗi từ DB local (không sửa source BE, chỉ gọi API có sẵn).
# Đối chiếu code BE FunStudio.Service:
#  - isVideo theo CaptureMode (1 = Countdown có video). isSelfBooth, pinCode, pinCodeDownload... lấy từ DB, không gửi giá trị giả.
#  - listImages giữ nguyên flip = null (FlipType Horizontal = 0, đổi null thành 0 làm ảnh gen lại bị lật ngang).
#  - Selfbooth: processvideo gửi kèm gói chụp, nếu không BE xoá hết gói chụp local.
#  - Sticker: bỏ dòng trùng (BE thêm lại mỗi lần processvideo); ProcessImage chỉ gửi sticker còn trên máy.
#  - Thời gian từng bước = 0 thì Admin trả "Validation Errors" -> gửi tối thiểu 1.
#  - Process Video: kiểm tra trước file BE cần, giao dịch video chờ BE gen xong, đọc lại Status thật trong DB.
#  - Print selfbooth: gửi isSelfBooth + gói chụp để in đủ các khung.
#  - Hàng đợi ảnh gốc selfbooth: đẩy lại dòng Failed / kẹt Uploading, báo file không còn trên ổ.
#  - Chạy hàng loạt: gen lại + đẩy lên, chỉ đẩy lại, đẩy ảnh gốc selfbooth cho nhiều giao dịch.
#  - Chẩn đoán từng giao dịch + nút "Tự xử lý": đủ file thì đẩy, thiếu ảnh thì gen rồi đẩy, đẩy lại ảnh gốc selfbooth.
#  - Selfbooth nhiều bộ (commit BE 17/10): kiểm tra gói chụp BE sẽ từ chối, gen đủ 2 bộ khi gói có 2 dòng layout.
#  - Đọc cấu hình theo Web.config của BE (+ biến môi trường đè), DLL SQLite lấy trong bin của BE.

# ========================= STA (WinForms cần STA) =========================
if ([System.Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') {
    Start-Process powershell.exe "-STA -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    exit
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$global:ScriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $PSCommandPath }
$global:SettingsPath = Join-Path $global:ScriptDir 'export-json.settings.json'

# ========================= Cấu hình BE =========================
function Get-SavedSettings {
    try { if (Test-Path $global:SettingsPath) { return Get-Content $global:SettingsPath -Raw | ConvertFrom-Json } } catch { }
    return $null
}

function Save-Settings {
    try {
        [ordered]@{
            DeployDir = $global:DeployDir; BeUrl = $txtBeUrl.Text.Trim(); ExpectedApiUrl = $global:ExpectedApiUrl; ServiceApiUrls = @($global:ServiceApiUrls)
            CameraAppPool = $global:CameraAppPool; CameraPort = $global:CameraPort
        } |
            ConvertTo-Json | Out-File $global:SettingsPath -Encoding utf8
    } catch { }
}

function Find-DeployDir {
    $saved = Get-SavedSettings
    $candidates = @()
    if ($saved -and $saved.DeployDir) { $candidates += $saved.DeployDir }
    $candidates += 'D:\FunStudio\deploy\be-photobooth-deploy'
    foreach ($dir in $candidates) {
        if ($dir -and (Test-Path (Join-Path $dir 'Web.config'))) { return $dir }
    }
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = 'Chọn thư mục BE đang chạy (thư mục có Web.config)'
    if ($dialog.ShowDialog() -eq 'OK' -and (Test-Path (Join-Path $dialog.SelectedPath 'Web.config'))) { return $dialog.SelectedPath }
    return $null
}

# appSettings của BE dùng configBuilders: biến môi trường cùng tên đè lên Web.config
function Get-ConfigValue([xml]$config, [string]$key) {
    $node = $config.configuration.appSettings.add | Where-Object { $_.key -eq $key } | Select-Object -First 1
    if ($null -eq $node) { return $null }
    $env = [Environment]::GetEnvironmentVariable($key, 'Machine')
    if (-not [string]::IsNullOrEmpty($env)) { return $env }
    return $node.value
}

function Get-AsyncServiceApiUrl {
    try {
        $service = Get-CimInstance Win32_Service -Filter "Name='FSAsyncTransaction'" -ErrorAction Stop
        if (-not $service) { return $null }
        $exe = ($service.PathName -replace '"', '').Trim()
        if (-not (Test-Path "$exe.config")) { return $null }
        [xml]$serviceConfig = Get-Content "$exe.config" -Raw
        return Get-ConfigValue $serviceConfig 'ApiUrl'
    } catch { return $null }
}

$global:DeployDir = Find-DeployDir
if (-not $global:DeployDir) {
    [System.Windows.Forms.MessageBox]::Show("Không tìm thấy thư mục BE (Web.config).", "Config Error") | Out-Null
    exit
}

# System.Data.SQLite cần SQLite.Interop.dll đúng kiến trúc. Bản deploy có thể chỉ có bin\x64,
# nên nếu đang chạy PowerShell x86 mà thiếu bản x86 thì mở lại bằng PowerShell x64.
$hasInterop32 = (Test-Path (Join-Path $global:DeployDir 'bin\x86\SQLite.Interop.dll')) -or (Test-Path (Join-Path $global:DeployDir 'bin\SQLite.Interop.dll'))
$hasInterop64 = Test-Path (Join-Path $global:DeployDir 'bin\x64\SQLite.Interop.dll')
if (-not [Environment]::Is64BitProcess -and [Environment]::Is64BitOperatingSystem -and -not $hasInterop32 -and $hasInterop64) {
    $ps64 = Join-Path $env:windir 'sysnative\WindowsPowerShell\v1.0\powershell.exe'
    if (Test-Path $ps64) {
        Start-Process $ps64 "-STA -ExecutionPolicy Bypass -File `"$PSCommandPath`""
        exit
    }
}

[xml]$global:WebConfig = Get-Content (Join-Path $global:DeployDir 'Web.config') -Raw
$global:FolderImage = Get-ConfigValue $global:WebConfig 'FolderImage'
$global:FolderPhotoBooth = Get-ConfigValue $global:WebConfig 'FolderPhotoBooth'
$global:DbPath = Join-Path (Get-ConfigValue $global:WebConfig 'FolderDatabase') (Get-ConfigValue $global:WebConfig 'DatabaseName')
$global:BeApiUrl = Get-ConfigValue $global:WebConfig 'ApiUrl'
$global:BoothCode = Get-ConfigValue $global:WebConfig 'BoothCode'
$printApi = Get-ConfigValue $global:WebConfig 'PrintApi'
$savedSettings = Get-SavedSettings
$global:DefaultBeUrl = if ($savedSettings -and $savedSettings.BeUrl) { $savedSettings.BeUrl } elseif ($printApi) { $printApi } else { 'http://localhost:8066' }
# Địa chỉ Admin đúng. BE và service FSAsyncTransaction phải cùng trỏ về đây; đổi được trong export-json.settings.json
$global:ExpectedApiUrl = if ($savedSettings -and $savedSettings.ExpectedApiUrl) { $savedSettings.ExpectedApiUrl } else { 'https://api.funstudio.vn/' }

function Format-ApiUrl([string]$url) { if (-not $url) { return '' } return $url.Trim().TrimEnd('/').ToLower() }
function Test-ApiUrlCorrect([string]$url) { return (Format-ApiUrl $url) -eq (Format-ApiUrl $global:ExpectedApiUrl) }

# Service FSAsyncTransaction (đẩy ảnh gốc selfbooth) được trỏ Admin đúng hoặc api-v2; đổi được trong export-json.settings.json
$global:ServiceApiUrls = if ($savedSettings -and $savedSettings.ServiceApiUrls) { @($savedSettings.ServiceApiUrls) } else { @($global:ExpectedApiUrl, 'https://api-v2.funstudio.vn/') }

# BE điều khiển máy ảnh Canon chạy app pool riêng; đổi được trong export-json.settings.json
$global:CameraAppPool = if ($savedSettings -and $savedSettings.CameraAppPool) { [string]$savedSettings.CameraAppPool } else { 'FS.BackEnd-Devices' }
$global:CameraPort = if ($savedSettings -and $savedSettings.CameraPort) { [int]$savedSettings.CameraPort } else { 8088 }
function Test-ServiceApiUrlCorrect([string]$url) {
    return @($global:ServiceApiUrls | Where-Object { (Format-ApiUrl $_) -eq (Format-ApiUrl $url) }).Count -gt 0
}

# SQLite: dùng DLL trong bin của BE (không tải từ Internet)
$sqliteDll = @((Join-Path $global:DeployDir 'bin\System.Data.SQLite.dll'), 'D:\Work\PhotoBooth\Data\System.Data.SQLite.dll') |
    Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $sqliteDll) {
    [System.Windows.Forms.MessageBox]::Show("Không thấy System.Data.SQLite.dll trong $global:DeployDir\bin", "DLL Load Error") | Out-Null
    exit
}
[Reflection.Assembly]::UnsafeLoadFrom($sqliteDll) | Out-Null
$global:SQLiteConnection = New-Object System.Data.SQLite.SQLiteConnection("Data Source=$global:DbPath;Version=3;")

# ========================= DB =========================
function Open-SQLiteConnection {
    try { $global:SQLiteConnection.Open() }
    catch {
        [System.Windows.Forms.MessageBox]::Show("Cannot connect to database: $global:DbPath`nError: $($_.Exception.Message)", "Database Error") | Out-Null
        throw
    }
}

function Close-SQLiteConnection {
    if ($global:SQLiteConnection.State -eq 'Open') { $global:SQLiteConnection.Close() }
}

function New-DbCommand([string]$sql, [hashtable]$parameters) {
    $cmd = $global:SQLiteConnection.CreateCommand()
    $cmd.CommandText = $sql
    foreach ($key in $parameters.Keys) {
        $cmd.Parameters.Add((New-Object System.Data.SQLite.SQLiteParameter($key, $parameters[$key]))) | Out-Null
    }
    return $cmd
}

function Invoke-Query([string]$sql, [hashtable]$parameters = @{}) {
    $reader = (New-DbCommand $sql $parameters).ExecuteReader()
    $rows = New-Object System.Collections.ArrayList
    try {
        while ($reader.Read()) {
            $row = [ordered]@{}
            for ($i = 0; $i -lt $reader.FieldCount; $i++) {
                $value = $reader.GetValue($i)
                $row[$reader.GetName($i)] = if ($value -is [DBNull]) { $null } else { $value }
            }
            [void]$rows.Add([pscustomobject]$row)
        }
    } finally { $reader.Close() }
    return ,$rows.ToArray()
}

function Invoke-NonQuery([string]$sql, [hashtable]$parameters = @{}) {
    return (New-DbCommand $sql $parameters).ExecuteNonQuery()
}

$global:TableCache = @{}
function Test-TableExists([string]$name) {
    if (-not $global:TableCache.ContainsKey($name)) {
        $global:TableCache[$name] = (Invoke-Query "SELECT name FROM sqlite_master WHERE type = 'table' AND name = @name" @{ '@name' = $name }).Count -gt 0
    }
    return $global:TableCache[$name]
}

# ========================= Chuyển kiểu giá trị DB =========================
function ConvertTo-Str($value) { if ($null -eq $value) { return '' } return [string]$value }
function ConvertTo-Int($value, [int]$default = 0) {
    if ($null -eq $value -or [string]$value -eq '') { return $default }
    try { return [int]$value } catch { return $default }
}
function ConvertTo-Dec($value) {
    if ($null -eq $value -or [string]$value -eq '') { return [decimal]0 }
    try { return [decimal]$value } catch { return [decimal]0 }
}
function ConvertTo-Bool($value) {
    if ($null -eq $value -or [string]$value -eq '') { return $false }
    if ($value -is [bool]) { return $value }
    $text = ([string]$value).Trim().ToLower()
    return ($text -eq 'true' -or $text -eq '1')
}

# TransactionStatus của BE: 1 Create, 2 SyncCreate, 3 Update (đã cập nhật local, chưa lên), 4 SyncUpdate
function Get-StatusText($status) {
    switch (ConvertTo-Int $status) {
        1 { return '1 Mới tạo (local)' }
        2 { return '2 Chưa cập nhật' }
        3 { return '3 Đẩy lỗi' }
        4 { return '4 Synced' }
        default { if ($null -eq $status) { return '(trống)' } return [string]$status }
    }
}

# Service FSAsyncTransaction chỉ tự đẩy lại giao dịch Status 1/3, có FrameId + LayoutId, tạo trong 5 ngày gần nhất
function Get-AutoRetryHint($row) {
    $status = ConvertTo-Int $row.Status
    if ($status -eq 4) { return 'Đã lên Admin.' }
    if ($status -eq 2) { return 'Status 2: service không tự đẩy lại, cần đẩy lại bằng tool.' }
    if ($status -ne 1 -and $status -ne 3) { return 'Status trống: service không tự đẩy lại.' }
    if ($null -eq $row.FrameId -or $null -eq $row.LayoutId) { return 'Thiếu FrameId/LayoutId: service không tự đẩy lại.' }
    try {
        if ($row.CreatedTime -and ([datetime]$row.CreatedTime) -lt (Get-Date).ToUniversalTime().AddDays(-5)) { return 'Tạo quá 5 ngày: service không tự đẩy lại.' }
    } catch { }
    return 'Service sẽ tự đẩy lại.'
}

# ========================= Log =========================
function Write-ApiLog([string]$message) {
    try {
        $logDir = Join-Path (Split-Path $global:FolderImage -Parent) 'Logs'
        if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }
        Add-Content -Path (Join-Path $logDir 'process-api.log') -Value "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $message" -Encoding UTF8
    } catch { }
}

# Log hiện trên tab "Nhật ký" và ghi file
function Write-UiLog([string]$message) {
    Write-ApiLog "UI $message"
    if ($txtLog) {
        $txtLog.AppendText("$(Get-Date -Format 'HH:mm:ss')  $message`r`n")
        [System.Windows.Forms.Application]::DoEvents()
    }
}

function Show-Output([string]$text) {
    $txtJson.Text = $text
    $txtJson.SelectionStart = 0
    $txtJson.ScrollToCaret()
    $tabs.SelectedTab = $tabDetail
}

function Set-StatusText([string]$text) {
    $lblStatus.Text = $text
    [System.Windows.Forms.Application]::DoEvents()
}

# ========================= Gọi API của BE =========================
function Get-BeUrl([string]$path) { return $txtBeUrl.Text.Trim().TrimEnd('/') + '/' + $path.TrimStart('/') }

function Invoke-BeApi([string]$url, [string]$json) {
    $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
    try {
        $params = @{ Uri = $url; Method = 'POST'; UseBasicParsing = $true; TimeoutSec = 1800 }
        if ($null -ne $json -and $json -ne '') {
            $params.ContentType = 'application/json; charset=utf-8'
            $params.Body = [Text.Encoding]::UTF8.GetBytes($json)
        }
        try {
            $response = Invoke-WebRequest @params
            return @{ Code = [int]$response.StatusCode; Body = $response.Content; Ok = $true }
        }
        catch {
            $code = 'Unknown'; $body = $_.Exception.Message
            if ($_.Exception.Response) {
                $code = [int]$_.Exception.Response.StatusCode
                try {
                    $text = (New-Object IO.StreamReader($_.Exception.Response.GetResponseStream())).ReadToEnd()
                    if (-not [string]::IsNullOrWhiteSpace($text)) { $body = $text }
                } catch { }
            }
            return @{ Code = $code; Body = $body; Ok = $false }
        }
    }
    finally { $form.Cursor = [System.Windows.Forms.Cursors]::Default }
}

# ========================= Dựng JSON từ DB =========================
function Get-TransactionRow([string]$transactionId) {
    $rows = Invoke-Query "SELECT * FROM Transactions WHERE Id = @id LIMIT 1" @{ '@id' = $transactionId }
    if ($rows.Count -eq 0) { return $null }
    return $rows[0]
}

function Get-PackageRows([string]$transactionId) {
    if (-not (Test-TableExists 'TransactionPhotoPackageLayoutThemes')) { return ,@() }
    return Invoke-Query "SELECT PhotoPackageId, LayoutId, ThemeId, NumberOfPrint FROM TransactionPhotoPackageLayoutThemes WHERE TransactionId = @id ORDER BY Id" @{ '@id' = $transactionId }
}

# Sticker của giao dịch.
#  - BE (TransactionService.UpdateTransaction) thêm lại sticker mỗi lần processvideo mà không xoá dòng cũ,
#    nên DB có thể có dòng trùng: chỉ lấy các dòng khác nhau, tránh gửi trùng lên Admin.
#  - ProcessImage: GenImage gọi GetStickerById(...).imageUrl, sticker không còn trên máy là lỗi cả request,
#    nên chỉ gửi sticker có trong bảng Stickers và còn file ảnh.
#  - DB không lưu góc xoay sticker, gửi rotate = 0.
function Get-StickerList([string]$transactionId, [bool]$forProcessImage) {
    $list = @(); $notes = @()
    if (-not (Test-TableExists 'TransactionStickers')) { return @{ List = $list; Notes = $notes } }
    $rows = Invoke-Query "SELECT StickerId, Width, Height, AxisX, AxisY, COUNT(*) AS Total FROM TransactionStickers WHERE TransactionId = @id AND StickerId > 0 GROUP BY StickerId, Width, Height, AxisX, AxisY ORDER BY MIN(Id)" @{ '@id' = $transactionId }
    $duplicates = 0
    foreach ($s in $rows) {
        $duplicates += (ConvertTo-Int $s.Total) - 1
        if ($forProcessImage) {
            if ((ConvertTo-Int $s.Width) -le 0 -or (ConvertTo-Int $s.Height) -le 0) { continue }
            $sticker = Invoke-Query "SELECT ImageUrl FROM Stickers WHERE Id = @sid LIMIT 1" @{ '@sid' = (ConvertTo-Int $s.StickerId) }
            $file = if ($sticker.Count -gt 0 -and $sticker[0].ImageUrl) { "$global:FolderPhotoBooth$($sticker[0].ImageUrl)" } else { $null }
            if (-not $file -or -not (Test-Path $file)) { $notes += "Bỏ sticker $($s.StickerId): không còn trên máy (BE sẽ lỗi nếu gửi)."; continue }
        }
        $list += [ordered]@{
            rotate = 0; stickerId = ConvertTo-Int $s.StickerId
            width = ConvertTo-Int $s.Width; height = ConvertTo-Int $s.Height
            axisX = ConvertTo-Int $s.AxisX; axisY = ConvertTo-Int $s.AxisY
        }
    }
    if ($duplicates -gt 0) { $notes += "TransactionStickers có $duplicates dòng trùng (BE thêm lại mỗi lần processvideo): chỉ gửi $($list.Count) sticker." }
    if ($forProcessImage -and $list.Count -gt 0) { $notes += "DB không lưu góc xoay sticker: ảnh gen lại đặt sticker thẳng (rotate 0)." }
    return @{ List = $list; Notes = $notes }
}

# Kiểm tra file BE cần khi đẩy lên Admin (theo TransactionService.SyncUpdateTransaction).
# Thiếu file thì BE không đẩy, Status thành 3.
function Get-UploadFileCheck($row, $listImages) {
    $id = [string]$row.Id
    $dir = Join-Path $global:FolderImage $id
    $missing = @(); $info = @()
    $outputCount = 0
    $videoWillRegen = $false
    if (ConvertTo-Bool $row.IsSelfBooth) {
        foreach ($p in (Get-PackageRows $id)) {
            if ((ConvertTo-Int $p.NumberOfPrint) -le 0) { continue }
            $layout = Invoke-Query "SELECT FrameId FROM Layouts WHERE Id = @lid LIMIT 1" @{ '@lid' = (ConvertTo-Int $p.LayoutId) }
            # Layout 2x6 (FrameId 1) ra 2 bộ ảnh
            $outputCount += if ($layout.Count -gt 0 -and (ConvertTo-Int $layout[0].FrameId) -eq 1) { 2 } else { 1 }
        }
    }
    if ($outputCount -eq 0) { $outputCount = 1 }

    $required = @("$id.png")
    $isVideo = (ConvertTo-Int $row.CaptureMode) -eq 1
    if ($isVideo) { $required += "$id.mp4" }
    if ($outputCount -gt 1) {
        $required += "${id}_VideoGif.mp4"
        foreach ($n in 2..$outputCount) { $required += "${id}_$n.png"; $required += "${id}_${n}_VideoGif.mp4" }
    }
    foreach ($name in $required) {
        $path = Join-Path $dir $name
        if (-not (Test-Path $path) -or (Get-Item $path).Length -eq 0) { $missing += $name }
    }

    # Video: processvideo gen lại {id}.mp4 từ các file .avi (tên = số trong fileName của ảnh)
    if ($isVideo -and ($missing -contains "$id.mp4")) {
        $avis = @($listImages | ForEach-Object { if ($_.fileName -match '\d+') { "$($Matches[0]).avi" } })
        $missingAvi = @($avis | Where-Object { -not (Test-Path (Join-Path $dir $_)) })
        if ($avis.Count -gt 0 -and $missingAvi.Count -eq 0) {
            $videoWillRegen = $true
            $info += "Thiếu $id.mp4 nhưng có đủ .avi: BE sẽ gen lại video ở nền (vài phút) rồi mới đẩy lên."
        }
        else { $info += "Thiếu $id.mp4 và thiếu $($missingAvi.Count) file .avi: BE không gen được video, giao dịch sẽ không lên." }
    }
    $forceUpload = (ConvertTo-Int $row.NumberOfGenVideo) -gt 4
    if ($forceUpload) { $info += "NumberOfGenVideo > 4: BE vẫn đẩy lên dù thiếu file." }
    # Thiếu file nhưng vẫn đẩy được: chỉ thiếu mp4 mà BE gen lại được, hoặc BE bỏ qua kiểm tra
    $blocking = @($missing | Where-Object { -not ($videoWillRegen -and $_ -eq "$id.mp4") })
    return @{ Missing = $missing; Blocking = $(if ($forceUpload) { @() } else { $blocking }); Info = $info; OutputCount = $outputCount }
}

# Trả về @{ Json; Notes; Row; ListImages; ThemeDetailId; FrameId } - Notes là các cảnh báo khi dựng body
# Lỗi gói chụp selfbooth mà BE (TransactionService.UpdateTransaction) sẽ từ chối:
# một dòng có Id/Layout/Theme/NumberOfPrint <= 0, hoặc trùng (gói, layout, theme).
# Khi đó BE bỏ qua cả lần cập nhật nhưng processvideo vẫn trả Success.
function Get-PackageProblems($packages) {
    $problems = @()
    foreach ($p in $packages) {
        if ((ConvertTo-Int $p.PhotoPackageId) -le 0 -or (ConvertTo-Int $p.LayoutId) -le 0 -or (ConvertTo-Int $p.ThemeId) -le 0 -or (ConvertTo-Int $p.NumberOfPrint) -le 0) {
            $problems += "Dòng gói $($p.PhotoPackageId) / layout $($p.LayoutId) / theme $($p.ThemeId) có giá trị <= 0 (số bản in $($p.NumberOfPrint))."
        }
    }
    $dups = @($packages | Group-Object { "$($_.PhotoPackageId)|$($_.LayoutId)|$($_.ThemeId)" } | Where-Object { $_.Count -gt 1 })
    foreach ($d in $dups) { $problems += "Trùng $($d.Count) dòng gói/layout/theme $($d.Name -replace '\|', ' / ')." }
    return $problems
}

# Gen lại đủ bộ ảnh selfbooth qua processimage: BE chỉ gen nhiều bộ khi có 2 dòng gói (lấy 2 dòng đầu),
# mỗi dòng ra 1 bộ và dùng chung ảnh gốc. Upload lại tính layout 2x6 là 2 bộ, nên chỉ khớp khi
# số dòng gói (in > 0) = số bộ BE cần khi upload.
function Get-SelfboothRegenPlan($row) {
    # Gán ra biến trước: Invoke-Query trả mảng bọc 1 lớp, đưa thẳng vào pipeline sẽ thành 1 phần tử
    $allRows = Get-PackageRows ([string]$row.Id)
    $rows = @($allRows | Where-Object { (ConvertTo-Int $_.NumberOfPrint) -gt 0 })
    $check = Get-UploadFileCheck $row @()
    $plan = @{ Rows = $rows; OutputCount = $check.OutputCount; Possible = $false; Reason = '' }
    if ($check.OutputCount -le 1) { $plan.Possible = $true; $plan.Reason = 'Gói chỉ có 1 bộ ảnh.'; return $plan }
    if ($rows.Count -eq $check.OutputCount -and $rows.Count -eq 2) { $plan.Possible = $true; $plan.Reason = "Gen $($rows.Count) bộ, các khung dùng chung ảnh gốc của giao dịch."; return $plan }
    $plan.Reason = "BE cần $($check.OutputCount) bộ ảnh nhưng processimage chỉ gen được tối đa 2 bộ theo 2 dòng gói ($($rows.Count) dòng; layout 2x6 tính 2 bộ). DB không lưu ảnh riêng từng khung nên không gen lại đủ được."
    return $plan
}

function Get-TransactionJson([string]$transactionId, [string]$apiName = 'Export', [bool]$selfboothAllOutputs = $false) {
    $row = Get-TransactionRow $transactionId
    if ($null -eq $row) { return $null }
    $notes = @()

    $layoutId = ConvertTo-Int $row.LayoutId
    $themeId = ConvertTo-Int $row.ThemeId
    $captureMode = ConvertTo-Int $row.CaptureMode
    $isSelfBooth = ConvertTo-Bool $row.IsSelfBooth

    $frameId = ConvertTo-Int $row.FrameId
    if ($frameId -eq 0) {
        $layout = Invoke-Query "SELECT FrameId FROM Layouts WHERE Id = @layoutId LIMIT 1" @{ '@layoutId' = $layoutId }
        if ($layout.Count -gt 0) { $frameId = ConvertTo-Int $layout[0].FrameId }
    }

    # themeDetailId = LayoutThemes.Id theo ThemeId + LayoutId
    $themeDetailId = 0
    $layoutTheme = Invoke-Query "SELECT Id FROM LayoutThemes WHERE ThemeId = @themeId AND LayoutId = @layoutId LIMIT 1" @{ '@themeId' = $themeId; '@layoutId' = $layoutId }
    if ($layoutTheme.Count -gt 0) { $themeDetailId = ConvertTo-Int $layoutTheme[0].Id }
    elseif ($frameId -ne 9) { $notes += "Không tìm thấy LayoutThemes cho layout $layoutId + theme $themeId (themeDetailId = 0): processimage sẽ lỗi, processvideo ghi ThemeId = null." }

    # listImages lấy từ Transactions.Images.
    # Giữ nguyên null: BE FlipType Horizontal = 0, nên đổi flip null thành 0 sẽ lật ngang ảnh khi gen lại.
    $listImages = @()
    if (-not [string]::IsNullOrWhiteSpace($row.Images)) {
        try {
            # Gán ra biến trước: PowerShell 5 trả nguyên mảng JSON thành 1 object
            $parsedImages = $row.Images | ConvertFrom-Json
            foreach ($img in $parsedImages) {
                if ([string]::IsNullOrWhiteSpace([string]$img.fileName)) { continue }
                $listImages += [ordered]@{
                    fileName = [string]$img.fileName
                    rotate = if ($null -ne $img.rotate -and [string]$img.rotate -ne '') { [decimal]$img.rotate } else { [decimal]0 }
                    flip = if ($null -ne $img.flip -and [string]$img.flip -ne '') { [int]$img.flip } else { $null }
                    isDigitalBackground = if ($null -ne $img.isDigitalBackground) { ConvertTo-Bool $img.isDigitalBackground } else { $null }
                    digitalBackgroundId = if ($null -ne $img.digitalBackgroundId -and [string]$img.digitalBackgroundId -ne '') { [int]$img.digitalBackgroundId } else { $null }
                }
            }
        } catch { $notes += "Không đọc được cột Images: $($_.Exception.Message)" }
    }
    if ($listImages.Count -eq 0) { $notes += "Giao dịch không có listImages." }

    $stickerResult = Get-StickerList $transactionId ($apiName -eq 'ProcessImage')
    $listSticker = $stickerResult.List
    $notes += $stickerResult.Notes

    # Selfbooth: gói chụp. ProcessVideo phải gửi kèm, nếu không BE xoá hết gói chụp local.
    # ProcessImage không gửi: thiếu ảnh riêng từng khung, BE sẽ gen dải 2 bằng ảnh dải 1 và ghi đè {id}_2.
    $packageRows = @()
    if ($isSelfBooth) {
        $packages = Get-PackageRows $transactionId
        if ($apiName -eq 'ProcessImage' -and $selfboothAllOutputs) {
            # BE gen bộ n theo dòng gói thứ n (chỉ dòng in > 0, tối đa 2 dòng)
            foreach ($p in ($packages | Where-Object { (ConvertTo-Int $_.NumberOfPrint) -gt 0 })) {
                $packageRows += [ordered]@{
                    PhotoPackageId = ConvertTo-Int $p.PhotoPackageId; LayoutId = ConvertTo-Int $p.LayoutId
                    ThemeId = ConvertTo-Int $p.ThemeId; NumberOfPrint = ConvertTo-Int $p.NumberOfPrint
                }
            }
            $notes += "Gen lại $($packageRows.Count) bộ ảnh selfbooth, các khung dùng chung ảnh gốc của giao dịch (DB không lưu ảnh riêng từng khung)."
        }
        elseif ($apiName -eq 'ProcessImage') {
            if ($packages.Count -gt 1) { $notes += "Selfbooth $($packages.Count) dòng gói chụp: chỉ gen lại bộ 1 ({id}.png), các bộ {id}_2... giữ nguyên." }
        }
        else {
            foreach ($p in $packages) {
                $packageRows += [ordered]@{
                    PhotoPackageId = ConvertTo-Int $p.PhotoPackageId; LayoutId = ConvertTo-Int $p.LayoutId
                    ThemeId = ConvertTo-Int $p.ThemeId; NumberOfPrint = ConvertTo-Int $p.NumberOfPrint
                }
            }
            if ($packages.Count -eq 0) { $notes += "Selfbooth nhưng không có dòng gói chụp trong DB." }
            foreach ($problem in (Get-PackageProblems $packages)) { $notes += "Gói chụp: $problem BE sẽ bỏ qua cả lần cập nhật." }
        }
    }

    # Admin bắt buộc thời gian từng bước > 0
    $durations = [ordered]@{
        purchaseDuration = ConvertTo-Int $row.PurchaseDuration
        captureDuration = ConvertTo-Int $row.CaptureDuration
        editDuration = ConvertTo-Int $row.EditDuration
    }
    if ($apiName -eq 'ProcessVideo') {
        foreach ($key in @($durations.Keys)) {
            if ($durations[$key] -le 0) { $durations[$key] = 1; $notes += "$key = 0 trong DB, gửi 1 (Admin bắt buộc > 0)." }
        }
    }

    $body = [ordered]@{
        transactionId = [string]$row.Id
        code = ConvertTo-Str $row.Code
        PaymentMethod = ConvertTo-Int $row.PaymentMethod
        frameId = $frameId
        layoutId = $layoutId
        themeId = $themeId
        themeDetailId = $themeDetailId
        backgroundId = ConvertTo-Int $row.BackgroundId
        filterId = ConvertTo-Int $row.FilterId
        captureMode = $captureMode
        # BE: isVideo = true -> CaptureMode Countdown, đòi file {id}.mp4 khi upload
        isVideo = ($captureMode -eq 1)
        isFile = ConvertTo-Bool $row.IsFile
        voucherCode = ConvertTo-Str $row.VoucherCode
        purchaseDuration = $durations.purchaseDuration
        captureDuration = $durations.captureDuration
        editDuration = $durations.editDuration
        printNumber = ConvertTo-Int $row.PrintNumber
        layoutAmount = ConvertTo-Dec $row.LayoutAmount
        printAmount = ConvertTo-Dec $row.PrintAmount
        discount = ConvertTo-Dec $row.Discount
        deposit = ConvertTo-Dec $row.Deposit
        pinCode = ConvertTo-Str $row.Pincode
        refundAmount = ConvertTo-Dec $row.RefundAmount
        refundReason = ConvertTo-Str $row.RefundReason
        isConfirmPolicy = ConvertTo-Bool $row.IsConfirmPolicy
        isSelfBooth = $isSelfBooth
        promptTemplateId = ConvertTo-Int $row.PromptTemplateId
        pinCodeDownload = ConvertTo-Str $row.PinCodeDownload
        isLinkTransactionToZMA = ConvertTo-Bool $row.IsLinkTransactionToZMA
        CustomerPhoneNumber = ConvertTo-Str $row.CustomerPhoneNumber
        listSticker = $listSticker
        listImages = $listImages
        photoPackageLayoutThemes = $packageRows
    }

    return @{ Json = ($body | ConvertTo-Json -Depth 20); Notes = $notes; Row = $row; ListImages = $listImages; ThemeDetailId = $themeDetailId; FrameId = $frameId }
}

# ========================= Lõi xử lý (không hiện hộp thoại, dùng chung cho 1 giao dịch và hàng loạt) =========================
function Invoke-ProcessCall([string]$apiName, [string]$json) {
    $url = Get-BeUrl $(if ($apiName -eq 'ProcessImage') { 'api/file/processimage' } else { 'api/file/processvideo' })
    Write-ApiLog "$apiName REQUEST_URL=$url"
    Write-ApiLog "$apiName REQUEST_BODY=$json"
    $result = Invoke-BeApi $url $json
    Write-ApiLog "$apiName RESPONSE_CODE=$($result.Code)"
    Write-ApiLog "$apiName RESPONSE_BODY=$($result.Body)"
    $result.Url = $url
    return $result
}

# Chờ Status = 4. Giao dịch video: BE gen video ở nền rồi mới đẩy lên.
function Wait-TransactionSynced([string]$transactionId, [int]$timeoutSeconds) {
    $row = Get-TransactionRow $transactionId
    $status = ConvertTo-Int $row.Status
    $deadline = (Get-Date).AddSeconds($timeoutSeconds)
    while ($status -ne 4 -and (Get-Date) -lt $deadline -and -not $global:CancelBatch) {
        Set-StatusText "Đang chờ BE gen video và đẩy $transactionId (Status $status, tối đa tới $($deadline.ToString('HH:mm:ss')))..."
        for ($i = 0; $i -lt 30 -and -not $global:CancelBatch; $i++) { Start-Sleep -Milliseconds 100; [System.Windows.Forms.Application]::DoEvents() }
        $row = Get-TransactionRow $transactionId
        $status = ConvertTo-Int $row.Status
    }
    return $row
}

# Đẩy lại 1 giao dịch qua processvideo. Trả về @{ Ok; Skipped; Message; Status }
function Invoke-PushTransaction([string]$transactionId, [bool]$force = $false) {
    $built = Get-TransactionJson $transactionId 'ProcessVideo'
    if (-not $built) { return @{ Ok = $false; Skipped = $true; Message = 'Không tìm thấy giao dịch.' } }
    if ((ConvertTo-Int $built.Row.Status) -eq 4) { return @{ Ok = $true; Skipped = $true; Message = 'Đã Synced, bỏ qua.'; Status = 4 } }
    if ($built.ListImages.Count -eq 0) { return @{ Ok = $false; Skipped = $true; Message = 'Không có listImages, không đẩy được.' } }

    if (ConvertTo-Bool $built.Row.IsSelfBooth) {
        $problems = @(Get-PackageProblems (Get-PackageRows $transactionId))
        if ($problems.Count -gt 0) { return @{ Ok = $false; Skipped = $true; Message = "Gói chụp không hợp lệ, BE sẽ từ chối: $($problems -join ' ')" } }
    }
    $check = Get-UploadFileCheck $built.Row $built.ListImages
    if ($check.Blocking.Count -gt 0 -and -not $force) {
        return @{ Ok = $false; Skipped = $true; Message = "Thiếu file: $($check.Blocking -join ', '). Dùng 'Gen lại ảnh + đẩy'." }
    }

    $result = Invoke-ProcessCall 'ProcessVideo' $built.Json
    if (-not $result.Ok) { return @{ Ok = $false; Skipped = $false; Message = "processvideo lỗi $($result.Code): $($result.Body)"; Result = $result; Json = $built.Json } }

    $after = Get-TransactionRow $transactionId
    if ((ConvertTo-Int $after.Status) -ne 4 -and (ConvertTo-Int $after.CaptureMode) -eq 1) { $after = Wait-TransactionSynced $transactionId 180 }
    $status = ConvertTo-Int $after.Status
    $message = if ($status -eq 4) { 'Đã lên Admin (Status 4).' } else { "Chưa lên Admin ($(Get-StatusText $status)). Xem log BE C:\log\FunStudio\yyyy.MM.dd.log." }
    return @{ Ok = ($status -eq 4); Skipped = $false; Message = $message; Status = $status; Result = $result; Json = $built.Json; Notes = $built.Notes; Check = $check }
}

# Gen lại ảnh 1 giao dịch qua processimage. Trả về @{ Ok; Skipped; Message }
# Selfbooth nhiều bộ: gen đủ bộ nếu được (xem Get-SelfboothRegenPlan), không thì từ chối thay vì gen thiếu.
function Invoke-RegenImage([string]$transactionId) {
    $row = Get-TransactionRow $transactionId
    if (-not $row) { return @{ Ok = $false; Skipped = $true; Message = 'Không tìm thấy giao dịch.' } }
    $allOutputs = $false
    if (ConvertTo-Bool $row.IsSelfBooth) {
        $plan = Get-SelfboothRegenPlan $row
        if (-not $plan.Possible) { return @{ Ok = $false; Skipped = $true; Message = $plan.Reason } }
        $allOutputs = $plan.OutputCount -gt 1
    }
    $built = Get-TransactionJson $transactionId 'ProcessImage' $allOutputs
    if (-not $built) { return @{ Ok = $false; Skipped = $true; Message = 'Không tìm thấy giao dịch.' } }
    if ($built.ListImages.Count -eq 0) { return @{ Ok = $false; Skipped = $true; Message = 'Không có listImages, không gen được.' } }
    if ($built.ThemeDetailId -eq 0 -and $built.FrameId -ne 9) { return @{ Ok = $false; Skipped = $true; Message = 'themeDetailId = 0 (layout + theme không có trong LayoutThemes), processimage sẽ lỗi.' } }
    $result = Invoke-ProcessCall 'ProcessImage' $built.Json
    $message = if ($result.Ok) { 'Gen ảnh xong.' } else { "processimage lỗi $($result.Code): $($result.Body)" }
    return @{ Ok = $result.Ok; Skipped = $false; Message = $message; Result = $result; Json = $built.Json; Notes = $built.Notes }
}

# ========================= Chẩn đoán: giao dịch đang thế nào, cần làm gì =========================
# Action: None (không cần làm), Push (đẩy lên), RegenPush (gen ảnh rồi đẩy), Blocked (tool không xử lý được).
# RawBad: số ảnh gốc selfbooth Failed / kẹt Uploading cần đẩy lại (làm thêm, độc lập với Action).
function Get-Diagnosis([string]$transactionId) {
    $d = @{ Action = 'None'; Summary = ''; Lines = @(); RawBad = 0 }
    $row = Get-TransactionRow $transactionId
    if (-not $row) { $d.Action = 'Blocked'; $d.Summary = 'Không tìm thấy giao dịch.'; return $d }

    $status = ConvertTo-Int $row.Status
    $isSelfBooth = ConvertTo-Bool $row.IsSelfBooth
    $d.Lines += "Giao dịch : $($row.Code)   ($transactionId)"
    $d.Lines += "Trạng thái: $(Get-StatusText $row.Status)  -  $(Get-AutoRetryHint $row)"
    $d.Lines += "Loại      : $(if ($isSelfBooth) { 'Selfbooth' } else { 'Thường' })$(if ((ConvertTo-Int $row.CaptureMode) -eq 1) { ', có video' })   Layout $($row.LayoutId)   Ngày $(try { ([datetime]$row.RecordAt).ToString('yyyy-MM-dd HH:mm') } catch { $row.RecordAt })"

    if ($isSelfBooth) {
        $packages = Get-PackageRows $transactionId
        $d.Lines += ""
        $d.Lines += "Gói chụp ($($packages.Count) dòng):"
        foreach ($p in $packages) {
            $layout = Invoke-Query "SELECT Code, FrameId FROM Layouts WHERE Id = @lid LIMIT 1" @{ '@lid' = (ConvertTo-Int $p.LayoutId) }
            $layoutText = if ($layout.Count -gt 0) { "$($layout[0].Code)$(if ((ConvertTo-Int $layout[0].FrameId) -eq 1) { ' (2x6, 2 bộ)' })" } else { '(không có trên máy)' }
            $d.Lines += "  - Gói $($p.PhotoPackageId)  layout $($p.LayoutId) $layoutText  theme $($p.ThemeId)  in $($p.NumberOfPrint) bản"
        }
    }

    if (Test-TableExists 'UploadTransactionQueues') {
        $q = Get-QueueSummary $transactionId
        if ($q.Items.Count -gt 0) {
            $ok = @($q.Items | Where-Object { (ConvertTo-Int $_.Status) -eq 2 }).Count
            $d.RawBad = $q.Failed.Count + $q.Stuck.Count
            $d.Lines += ""
            $d.Lines += "Ảnh gốc selfbooth: $ok/$($q.Items.Count) đã lên, $($q.Failed.Count) Failed, $($q.Stuck.Count) kẹt Uploading$(if ($q.Missing.Count -gt 0) { ", $($q.Missing.Count) file mất trên ổ" })"
        }
    }

    $built = Get-TransactionJson $transactionId 'ProcessVideo'
    $check = Get-UploadFileCheck $row $built.ListImages
    $d.Lines += ""
    $d.Lines += "File BE cần để đẩy ($($check.OutputCount) bộ ảnh): $(if ($check.Missing.Count -eq 0) { 'đủ' } else { 'thiếu ' + ($check.Missing -join ', ') })"
    $d.Lines += @($check.Info | ForEach-Object { "  $_" })
    $notes = @($built.Notes | Where-Object { $_ -notlike '*= 0 trong DB*' })
    if ($notes.Count -gt 0) { $d.Lines += "Ghi chú:"; $d.Lines += @($notes | ForEach-Object { "  - $_" }) }

    if ($status -eq 4) {
        $d.Summary = if ($d.RawBad -gt 0) { "Đã lên Admin. Còn $($d.RawBad) ảnh gốc selfbooth cần đẩy lại." } else { 'Đã lên Admin, không cần làm gì.' }
        return $d
    }
    if ($built.ListImages.Count -eq 0) { $d.Action = 'Blocked'; $d.Summary = 'Không có danh sách ảnh (Images) trong DB, không gen / đẩy được.'; return $d }
    if ($isSelfBooth) {
        $problems = @(Get-PackageProblems (Get-PackageRows $transactionId))
        if ($problems.Count -gt 0) { $d.Action = 'Blocked'; $d.Summary = "Gói chụp không hợp lệ, BE sẽ từ chối: $($problems -join ' ')"; return $d }
    }
    if ($check.Blocking.Count -eq 0) { $d.Action = 'Push'; $d.Summary = 'Đủ file: chỉ cần đẩy lên Admin.'; return $d }

    # Thiếu file: gen lại được không?
    $missingVideo = @($check.Blocking | Where-Object { $_ -like '*.mp4' -and $_ -notlike '*_VideoGif.mp4' })
    if ($missingVideo.Count -gt 0) { $d.Action = 'Blocked'; $d.Summary = "Thiếu video $($missingVideo -join ', ') và không có đủ .avi để BE gen lại."; return $d }
    if ($built.ThemeDetailId -eq 0 -and $built.FrameId -ne 9) { $d.Action = 'Blocked'; $d.Summary = 'Thiếu ảnh nhưng layout + theme không có trong LayoutThemes, processimage sẽ lỗi.'; return $d }
    if ($isSelfBooth) {
        $plan = Get-SelfboothRegenPlan $row
        if (-not $plan.Possible) { $d.Action = 'Blocked'; $d.Summary = $plan.Reason; return $d }
        $d.Action = 'RegenPush'; $d.Summary = "Thiếu ảnh: gen lại rồi đẩy. $($plan.Reason)"
        return $d
    }
    $d.Action = 'RegenPush'; $d.Summary = 'Thiếu ảnh: gen lại ảnh rồi đẩy lên Admin.'
    return $d
}

# Làm đúng việc chẩn đoán gợi ý. Ảnh gốc selfbooth chỉ đưa về Pending ở đây, người gọi gọi BE đẩy 1 lần.
function Invoke-AutoFix([string]$transactionId) {
    $d = Get-Diagnosis $transactionId
    $result = @{ Ok = $true; Skipped = $false; Message = $d.Summary; RawReset = 0 }
    switch ($d.Action) {
        'None' { $result.Skipped = $true }
        'Blocked' { $result.Ok = $false; $result.Skipped = $true; $result.Message = "Không xử lý được: $($d.Summary)" }
        'Push' { $result = Invoke-PushTransaction $transactionId }
        'RegenPush' {
            $regen = Invoke-RegenImage $transactionId
            $result = if ($regen.Ok) { Invoke-PushTransaction $transactionId } else { $regen }
            $pushMessage = $result.Message
            if ($regen.Ok -and $result.Skipped -and $pushMessage -like 'Thiếu file*') {
                $pushMessage = "processimage trả OK nhưng BE vẫn chưa tạo đủ file ($($pushMessage -replace "^Thiếu file: |\. Dùng.*$", '')). Xem log BE."
            }
            $result.Message = "gen ảnh: $($regen.Message)  ->  $pushMessage"
        }
    }
    if ($d.RawBad -gt 0) {
        $result.RawReset = Reset-QueueItems $transactionId
        $result.Message += "  |  $($result.RawReset) ảnh gốc -> Pending"
    }
    return $result
}

function Show-Diagnosis([string]$transactionId) {
    $d = Get-Diagnosis $transactionId
    $actionText = switch ($d.Action) {
        'None' { if ($d.RawBad -gt 0) { "Bấm 'Tự xử lý' để đẩy lại ảnh gốc." } else { 'Không cần làm gì.' } }
        'Push' { "Bấm 'Tự xử lý' (hoặc 'Đẩy lên')." }
        'RegenPush' { "Bấm 'Tự xử lý' (gen ảnh rồi đẩy)." }
        'Blocked' { 'Tool không tự xử lý được, cần kiểm tra tay.' }
    }
    $lines = @("===== VIỆC CẦN LÀM =====", $d.Summary, $actionText, "") + $d.Lines
    $txtJson.Text = $lines -join "`r`n"
    $txtJson.SelectionStart = 0
    $txtJson.ScrollToCaret()
    $lblAdvice.Text = "$($d.Summary)  ->  $actionText"
    $lblAdvice.ForeColor = switch ($d.Action) {
        'Blocked' { [System.Drawing.Color]::Firebrick }
        'None' { if ($d.RawBad -gt 0) { [System.Drawing.Color]::DarkOrange } else { [System.Drawing.Color]::DarkGreen } }
        default { [System.Drawing.Color]::FromArgb(0, 90, 160) }
    }
}

# ========================= ProcessImage / ProcessVideo (1 giao dịch, có hỏi) =========================
function Format-Result([string]$apiName, [string]$url, [string]$json, $result, [string[]]$notes, [string]$extra = '') {
    $noteText = if ($notes -and $notes.Count -gt 0) { "===== GHI CHÚ =====`r`n" + (($notes | ForEach-Object { "- $_" }) -join "`r`n") + "`r`n`r`n" } else { '' }
    return @"
$noteText$extra===== $apiName REQUEST URL =====
$url

===== $apiName RESPONSE CODE =====
$($result.Code)

===== $apiName RESPONSE BODY =====
$($result.Body)

===== $apiName REQUEST BODY =====
$json
"@
}

# File ảnh BE sẽ dùng cho 1 phần tử listImages: thiếu file thì bỏ hậu tố sau dấu _ cuối
# (giống GenImage: 134228000954836106_f1.png -> 134228000954836106.png)
function Resolve-ImageFile([string]$dir, [string]$fileName) {
    $path = Join-Path $dir $fileName
    if (Test-Path $path) { return $path }
    $name = [IO.Path]::GetFileNameWithoutExtension($fileName)
    $i = $name.LastIndexOf('_')
    if ($i -ge 0) {
        $fallback = Join-Path $dir ($name.Substring(0, $i) + [IO.Path]::GetExtension($fileName))
        if (Test-Path $fallback) { return $fallback }
    }
    return $null
}

# Xem trước các ảnh khách đã chọn trước khi gửi processimage.
# Trả về 'Send', 'Edit' (sửa JSON rồi gửi) hoặc 'Cancel'.
function Show-ProcessImagePreview([string]$transactionId, $built) {
    $dir = Join-Path $global:FolderImage $transactionId
    $row = $built.Row
    $body = $built.Json | ConvertFrom-Json

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = "Gen ảnh - xem trước ảnh đã chọn - $($row.Code)"
    $dlg.Size = New-Object System.Drawing.Size(1000, 760)
    $dlg.StartPosition = 'CenterParent'
    $dlg.Font = $global:UiFont
    $dlg.ShowInTaskbar = $false

    $info = New-Object System.Windows.Forms.TextBox
    $info.Dock = 'Top'
    $info.Multiline = $true
    $info.ReadOnly = $true
    $info.ScrollBars = 'Vertical'
    $info.Height = 120
    $info.BackColor = [System.Drawing.Color]::White
    $missingCount = 0

    $grid = New-Object System.Windows.Forms.FlowLayoutPanel
    $grid.Dock = 'Fill'
    $grid.AutoScroll = $true
    $grid.Padding = New-Object System.Windows.Forms.Padding(6)
    $grid.BackColor = [System.Drawing.Color]::FromArgb(245, 245, 245)

    $images = New-Object System.Collections.ArrayList
    $index = 0
    foreach ($img in @($body.listImages)) {
        $index++
        $cell = New-Object System.Windows.Forms.Panel
        $cell.Size = New-Object System.Drawing.Size(220, 250)
        $cell.Margin = New-Object System.Windows.Forms.Padding(6)
        $cell.BackColor = [System.Drawing.Color]::White

        $pic = New-Object System.Windows.Forms.PictureBox
        $pic.Dock = 'Top'
        $pic.Height = 190
        $pic.SizeMode = 'Zoom'
        $pic.BackColor = [System.Drawing.Color]::FromArgb(40, 40, 40)

        $caption = New-Object System.Windows.Forms.Label
        $caption.Dock = 'Fill'
        $caption.Font = New-Object System.Drawing.Font("Segoe UI", 8.5)
        $caption.Padding = New-Object System.Windows.Forms.Padding(4, 2, 4, 0)

        $path = Resolve-ImageFile $dir ([string]$img.fileName)
        $extra = @()
        if ($null -ne $img.flip) { $extra += $(if ([int]$img.flip -eq 0) { 'lật ngang' } else { 'lật dọc' }) }
        if ([double]$img.rotate -ne 0) { $extra += "xoay $($img.rotate)°" }
        if ($img.isDigitalBackground -eq $true) { $extra += "nền số $($img.digitalBackgroundId)" }
        if ($path) {
            try {
                # Đọc qua MemoryStream để không khoá file của BE, thu nhỏ để đỡ tốn RAM
                $bytes = [IO.File]::ReadAllBytes($path)
                $ms = New-Object IO.MemoryStream(, $bytes)
                $full = [System.Drawing.Image]::FromStream($ms)
                $ratio = [Math]::Min(400.0 / $full.Width, 400.0 / $full.Height)
                $thumb = New-Object System.Drawing.Bitmap($full, [int][Math]::Max(1, $full.Width * $ratio), [int][Math]::Max(1, $full.Height * $ratio))
                $full.Dispose(); $ms.Dispose()
                # Xoay / lật giống BE để thấy đúng ảnh sẽ ra
                switch ([int](([double]$img.rotate % 360 + 360) % 360)) {
                    90 { $thumb.RotateFlip('Rotate90FlipNone') }
                    180 { $thumb.RotateFlip('Rotate180FlipNone') }
                    270 { $thumb.RotateFlip('Rotate270FlipNone') }
                }
                if ($null -ne $img.flip) { $thumb.RotateFlip($(if ([int]$img.flip -eq 0) { 'RotateNoneFlipX' } else { 'RotateNoneFlipY' })) }
                $pic.Image = $thumb
                [void]$images.Add($thumb)
                $usedName = [IO.Path]::GetFileName($path)
                $caption.Text = "#$index  $($img.fileName)$(if ($usedName -ne $img.fileName) { "`r`n(dùng $usedName)" })$(if ($extra) { "`r`n" + ($extra -join ', ') })"
                $pic.Tag = $path
                $pic.Cursor = 'Hand'
                $pic.Add_DoubleClick({ Start-Process $this.Tag })
            } catch {
                $caption.Text = "#$index  $($img.fileName)`r`nKhông đọc được ảnh: $($_.Exception.Message)"
                $caption.ForeColor = [System.Drawing.Color]::Firebrick
            }
        }
        else {
            $missingCount++
            $caption.Text = "#$index  $($img.fileName)`r`nKHÔNG CÓ FILE trong thư mục giao dịch"
            $caption.ForeColor = [System.Drawing.Color]::Firebrick
            $cell.BackColor = [System.Drawing.Color]::MistyRose
        }
        $cell.Controls.Add($caption)
        $cell.Controls.Add($pic)
        $grid.Controls.Add($cell)
    }

    $layout = Invoke-Query "SELECT Code, NumberOfPicture FROM Layouts WHERE Id = @lid LIMIT 1" @{ '@lid' = (ConvertTo-Int $row.LayoutId) }
    $slots = if ($layout.Count -gt 0) { ConvertTo-Int $layout[0].NumberOfPicture } else { 0 }
    $lines = @("Giao dịch $($row.Code)  |  layout $($row.LayoutId)$(if ($layout.Count -gt 0) { " ($($layout[0].Code), $slots ô ảnh)" })  |  theme $($row.ThemeId)  |  $(@($body.listImages).Count) ảnh đã chọn  |  $(@($body.listSticker).Count) sticker$(if (@($body.photoPackageLayoutThemes).Count -gt 0) { "  |  gen $(@($body.photoPackageLayoutThemes).Count) bộ selfbooth" })")
    if ($missingCount -gt 0) { $lines += "!!! $missingCount ảnh không có file: BE sẽ lỗi hoặc ra ảnh thiếu." }
    if ($slots -gt 0 -and @($body.listImages).Count -ne $slots) { $lines += "!!! Số ảnh đã chọn ($(@($body.listImages).Count)) khác số ô của layout ($slots)." }
    $lines += @($built.Notes | ForEach-Object { "- $_" })
    $lines += "Bấm đúp vào ảnh để mở file gốc. Gen ảnh sẽ ghi đè {id}.png, {id}_QR.png và video gif của giao dịch."
    $info.Text = $lines -join "`r`n"
    if ($missingCount -gt 0) { $info.ForeColor = [System.Drawing.Color]::Firebrick }

    $bar = New-Object System.Windows.Forms.FlowLayoutPanel
    $bar.Dock = 'Bottom'
    $bar.Height = 50
    $bar.FlowDirection = 'RightToLeft'
    $bar.Padding = New-Object System.Windows.Forms.Padding(6)
    $btnCancel = New-ToolButton 'Huỷ' 100
    $btnSend = New-ToolButton 'Gen ảnh' 130 ([System.Drawing.Color]::FromArgb(0, 120, 215))
    $btnEdit = New-ToolButton 'Sửa JSON rồi gen' 150
    $bar.Controls.AddRange(@($btnCancel, $btnSend, $btnEdit))
    $btnSend.Add_Click({ $dlg.Tag = 'Send'; $dlg.Close() })
    $btnEdit.Add_Click({ $dlg.Tag = 'Edit'; $dlg.Close() })
    $btnCancel.Add_Click({ $dlg.Tag = 'Cancel'; $dlg.Close() })
    $dlg.CancelButton = $btnCancel

    $dlg.Controls.Add($grid)
    $dlg.Controls.Add($info)
    $dlg.Controls.Add($bar)
    $dlg.Tag = 'Cancel'
    # Không để ô chữ nhận focus (sẽ bị bôi đen hết), focus vào nút Gen ảnh
    $info.TabStop = $false
    $dlg.Add_Shown({ $info.SelectionLength = 0; $btnSend.Focus() })
    [void]$dlg.ShowDialog($form)
    foreach ($i in $images) { $i.Dispose() }
    return [string]$dlg.Tag
}

function Send-ToProcessAPI([string]$transactionId, [string]$apiName, [string]$requestJson = '') {
    $notes = @()
    if ([string]::IsNullOrWhiteSpace($requestJson)) {
        $allOutputs = $false
        $row = Get-TransactionRow $transactionId
        if ($apiName -eq 'ProcessImage' -and $row -and (ConvertTo-Bool $row.IsSelfBooth)) {
            $plan = Get-SelfboothRegenPlan $row
            if ($plan.OutputCount -gt 1) {
                if ($plan.Possible) {
                    $answer = [System.Windows.Forms.MessageBox]::Show("Selfbooth cần $($plan.OutputCount) bộ ảnh.`n$($plan.Reason)`n`nYes = gen đủ $($plan.OutputCount) bộ`nNo = chỉ gen bộ 1 ({id}.png)", "Gen ảnh selfbooth", 'YesNoCancel', 'Question')
                    if ($answer -eq 'Cancel') { return }
                    $allOutputs = $answer -eq 'Yes'
                }
                else {
                    $answer = [System.Windows.Forms.MessageBox]::Show("$($plan.Reason)`n`nChỉ gen lại bộ 1 ({id}.png)?", "Gen ảnh selfbooth", 'YesNo', 'Warning')
                    if ($answer -ne 'Yes') { return }
                }
            }
        }
        $built = Get-TransactionJson $transactionId $apiName $allOutputs
        if (-not $built) { [System.Windows.Forms.MessageBox]::Show("Transaction not found!", "Error") | Out-Null; return }
        $json = $built.Json; $notes = @($built.Notes)

        if ($apiName -eq 'ProcessVideo') {
            if ((ConvertTo-Int $built.Row.Status) -eq 4) {
                [System.Windows.Forms.MessageBox]::Show("Giao dịch đã Synced (Status 4). BE sẽ bỏ qua processvideo, không đẩy lại.", "Already synced") | Out-Null
                return
            }
            $check = Get-UploadFileCheck $built.Row $built.ListImages
            if ($check.Missing.Count -gt 0) { $notes += "Thiếu file BE cần để đẩy lên: $($check.Missing -join ', '). Chạy Gen lại ảnh trước nếu thiếu ảnh .png." }
            $notes += $check.Info
        }
        if ($apiName -eq 'ProcessImage') {
            # Luôn cho xem ảnh đã chọn trước khi gen (ghi chú cảnh báo hiện trong cửa sổ xem trước)
            $choice = Show-ProcessImagePreview $transactionId $built
            if ($choice -eq 'Cancel') { return }
            if ($choice -eq 'Edit') { Show-ProcessRetryPopup $transactionId $apiName $json 'Chưa gửi' 'Sửa JSON (listImages, sticker...) rồi bấm "Gửi lại" để gen.'; return }
        }
        elseif ($notes.Count -gt 0) {
            $answer = [System.Windows.Forms.MessageBox]::Show(($notes -join "`r`n`r`n") + "`r`n`r`nVẫn gửi $apiName?", "Kiểm tra", 'YesNo', 'Warning')
            if ($answer -ne 'Yes') { return }
        }
    }
    else {
        try { $null = $requestJson | ConvertFrom-Json -ErrorAction Stop } catch {
            [System.Windows.Forms.MessageBox]::Show("JSON is invalid: $($_.Exception.Message)", "Invalid JSON") | Out-Null; return
        }
        $json = $requestJson
    }
    if ($apiName -eq 'ProcessVideo' -and -not (Confirm-BeApiUrl)) { return }

    Set-StatusText "Đang gửi $apiName cho $transactionId..."
    $result = Invoke-ProcessCall $apiName $json

    # processvideo luôn trả Success: đọc lại Status trong DB để biết đã đẩy lên chưa
    $extra = ''
    $statusLine = ''
    if ($apiName -eq 'ProcessVideo' -and $result.Ok) {
        $after = Get-TransactionRow $transactionId
        if ((ConvertTo-Int $after.Status) -ne 4 -and (ConvertTo-Int $after.CaptureMode) -eq 1) { $after = Wait-TransactionSynced $transactionId 180 }
        $status = ConvertTo-Int $after.Status
        $statusLine = Get-StatusText $status
        $extra = "===== STATUS SAU KHI GỬI =====`r`n$statusLine`r`n"
        if ($status -ne 4) {
            $extra += "Chưa đẩy lên Admin. Xem log BE (C:\log\FunStudio\yyyy.MM.dd.log): 'Validation Errors', 'Value cannot be null'...`r`n"
            if ((ConvertTo-Int $after.CaptureMode) -eq 1) { $extra += "Giao dịch có video: BE cần file {id}.mp4 trong thư mục ảnh.`r`n" }
        }
        $extra += "`r`n"
        Refresh-CurrentPage
    }

    Show-Output (Format-Result $apiName $result.Url $json $result $notes $extra)
    Write-UiLog "$apiName $transactionId -> $($result.Code) $statusLine"
    Set-StatusText "Sẵn sàng"

    if ($result.Ok) {
        $message = if ($apiName -eq 'ProcessVideo') { "Đã gửi processvideo.`n$statusLine" } else { "Gen ảnh xong.`nResponse Code: $($result.Code)" }
        [System.Windows.Forms.MessageBox]::Show($message, "Kết quả") | Out-Null
    }
    else {
        Show-ProcessRetryPopup $transactionId $apiName $json ([string]$result.Code) ([string]$result.Body)
    }
}

function Show-ProcessRetryPopup([string]$transactionId, [string]$apiName, [string]$json, [string]$responseCode, [string]$responseBody) {
    $retryForm = New-Object System.Windows.Forms.Form
    $retryForm.Text = "$apiName lỗi - sửa JSON và gửi lại"
    $retryForm.Size = New-Object System.Drawing.Size(900, 720)
    $retryForm.StartPosition = "CenterParent"
    $retryForm.Font = $global:UiFont
    $retryForm.ShowInTaskbar = $false

    $lblError = New-Object System.Windows.Forms.TextBox
    $lblError.Text = "Response code: $responseCode`r`n$responseBody"
    $lblError.Dock = 'Top'
    $lblError.Height = 90
    $lblError.Multiline = $true
    $lblError.ReadOnly = $true
    $lblError.ScrollBars = 'Vertical'
    $lblError.ForeColor = [System.Drawing.Color]::Firebrick

    $txtRetryJson = New-Object System.Windows.Forms.TextBox
    $txtRetryJson.Dock = 'Fill'
    $txtRetryJson.Multiline = $true
    $txtRetryJson.ScrollBars = "Both"
    $txtRetryJson.WordWrap = $false
    $txtRetryJson.AcceptsTab = $true
    $txtRetryJson.Font = $global:MonoFont
    $txtRetryJson.Text = $json

    $bar = New-Object System.Windows.Forms.FlowLayoutPanel
    $bar.Dock = 'Bottom'
    $bar.Height = 48
    $bar.FlowDirection = 'RightToLeft'
    $bar.Padding = New-Object System.Windows.Forms.Padding(6)

    $btnCloseRetry = New-ToolButton 'Đóng' 110
    $btnRetry = New-ToolButton 'Gửi lại' 110
    $btnRemoveF1 = New-ToolButton 'Bỏ hậu tố _f1' 140
    $bar.Controls.AddRange(@($btnCloseRetry, $btnRetry, $btnRemoveF1))

    $retryForm.Controls.Add($txtRetryJson)
    $retryForm.Controls.Add($lblError)
    $retryForm.Controls.Add($bar)

    $btnRemoveF1.Add_Click({
        try {
            $body = $txtRetryJson.Text | ConvertFrom-Json -ErrorAction Stop
            foreach ($image in @($body.listImages)) {
                if ($null -ne $image.fileName) { $image.fileName = ([string]$image.fileName) -replace '_f1(?=\.[^\\/.]+$)', '' }
            }
            $txtRetryJson.Text = $body | ConvertTo-Json -Depth 20
        } catch {
            [System.Windows.Forms.MessageBox]::Show("JSON is invalid: $($_.Exception.Message)", "Invalid JSON") | Out-Null
        }
    })

    $btnRetry.Add_Click({
        $editedJson = $txtRetryJson.Text
        $retryForm.Close()
        Send-ToProcessAPI $transactionId $apiName $editedJson
    })
    $btnCloseRetry.Add_Click({ $retryForm.Close() })

    [void]$retryForm.ShowDialog($form)
}

# ========================= In / xem ảnh =========================
# BE PrintImageController: isSelfBooth = true thì in theo danh sách gói chụp (khung n là {id}_n_QR.png,
# 2 dòng cùng layout 2x6 in chung 1 tờ). Không gửi cờ này thì selfbooth chỉ in được bộ 1.
function Send-ToPrintAPI([string]$transactionId, [int]$numberOfImage) {
    $url = Get-BeUrl 'api/print/printimage'
    $row = Get-TransactionRow $transactionId
    if ($null -eq $row) { [System.Windows.Forms.MessageBox]::Show("Transaction not found!", "Error") | Out-Null; return }
    $isPrintingMatte = ConvertTo-Bool $row.IsPrintingMatte
    # Giống BE FunStudioUpdate PrintingForm: khung 2x6 (layout 1, 12, 13, 14) gửi numberOfImage / 2, không gửi isPrintingMatte
    $layoutNumber = [int64](ConvertTo-Int $row.LayoutId)
    $is2x6 = @(1, 12, 13, 14) -contains $layoutNumber
    $body = [ordered]@{ transactionId = $transactionId; layoutId = $layoutNumber; themeDetailId = 1; filterId = 1; AmountLoaded = 0; numberOfImage = $numberOfImage; index = 0 }

    if (ConvertTo-Bool $row.IsSelfBooth) {
        $items = @(); $index = 0
        foreach ($p in (Get-PackageRows $transactionId)) {
            if ((ConvertTo-Int $p.NumberOfPrint) -le 0) { continue }
            $items += [ordered]@{
                photoPackageId = ConvertTo-Int $p.PhotoPackageId; layoutId = ConvertTo-Int $p.LayoutId; themeId = ConvertTo-Int $p.ThemeId
                numberOfPrint = ConvertTo-Int $p.NumberOfPrint; index = $index; isPrintingMatte = $isPrintingMatte
            }
            $index++
        }
        if ($items.Count -eq 0) { [System.Windows.Forms.MessageBox]::Show("Selfbooth nhưng không có gói chụp trong DB, không in được.", "Error") | Out-Null; return }
        $summary = ($items | ForEach-Object { "- Khung $($_.index + 1): layout $($_.layoutId), $($_.numberOfPrint) bản" }) -join "`r`n"
        $answer = [System.Windows.Forms.MessageBox]::Show("Giao dịch selfbooth: in theo gói chụp trong DB, bỏ qua ô số bản in.`r`n$summary`r`n`r`nIn?", "In selfbooth", 'YesNo', 'Question')
        if ($answer -ne 'Yes') { return }
        $body.isSelfBooth = $true
        $body.photoPackageLayoutThemes = $items
    }
    else {
        if ($is2x6 -and $numberOfImage -eq 1) { [System.Windows.Forms.MessageBox]::Show("Khung 2x6 tối thiểu phải in 2 ảnh", "Error") | Out-Null; return }
        if ($is2x6 -and ($numberOfImage % 2) -ne 0) { [System.Windows.Forms.MessageBox]::Show("Khung 2x6 chỉ in số ảnh chẵn", "Error") | Out-Null; return }
        if ($is2x6) { $body.numberOfImage = [int]($numberOfImage / 2) }
        $answer = [System.Windows.Forms.MessageBox]::Show("In $numberOfImage bản giao dịch $($row.Code)?", "In", 'YesNo', 'Question')
        if ($answer -ne 'Yes') { return }
    }
    $json = $body | ConvertTo-Json -Depth 5
    Set-StatusText "Đang in $transactionId..."
    $result = Invoke-BeApi $url $json
    Write-ApiLog "Print $transactionId RESPONSE_CODE=$($result.Code) BODY=$($result.Body)"
    Write-UiLog "In $transactionId -> $($result.Code)"
    Set-StatusText "Sẵn sàng"
    if ($result.Ok) { [System.Windows.Forms.MessageBox]::Show("Đã gửi lệnh in!", "Success") | Out-Null }
    else { [System.Windows.Forms.MessageBox]::Show("Print error $($result.Code): $($result.Body)", "Error") | Out-Null }
}

function Show-ImagePopup([string]$transactionId) {
    $dir = Join-Path $global:FolderImage $transactionId
    $pattern = '^' + [regex]::Escape($transactionId) + '(_\d+)?(_QR)?\.png$'
    $files = @(Get-ChildItem $dir -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -match $pattern } | Sort-Object Name)
    if ($files.Count -eq 0) { [System.Windows.Forms.MessageBox]::Show("Chưa có ảnh gen trong:`n$dir`n`nDùng 'Gen lại ảnh'.", "Không có ảnh") | Out-Null; return }

    $imgForm = New-Object System.Windows.Forms.Form
    $imgForm.Text = "Xem ảnh - $transactionId"
    $imgForm.Size = New-Object System.Drawing.Size(760, 860)
    $imgForm.StartPosition = "CenterParent"
    $imgForm.Font = $global:UiFont

    $cboFile = New-Object System.Windows.Forms.ComboBox
    $cboFile.Dock = [System.Windows.Forms.DockStyle]::Top
    $cboFile.DropDownStyle = 'DropDownList'
    foreach ($f in $files) { [void]$cboFile.Items.Add($f.Name) }

    $lblInfo = New-Object System.Windows.Forms.Label
    $lblInfo.Dock = 'Bottom'
    $lblInfo.Height = 26
    $lblInfo.TextAlign = 'MiddleLeft'

    $pictureBox = New-Object System.Windows.Forms.PictureBox
    $pictureBox.Dock = [System.Windows.Forms.DockStyle]::Fill
    $pictureBox.SizeMode = [System.Windows.Forms.PictureBoxSizeMode]::Zoom
    $pictureBox.BackColor = [System.Drawing.Color]::FromArgb(40, 40, 40)

    $cboFile.Add_SelectedIndexChanged({
        # Đọc qua MemoryStream để không khoá file của BE
        $path = Join-Path $dir $cboFile.SelectedItem
        $bytes = [IO.File]::ReadAllBytes($path)
        $old = $pictureBox.Image
        $pictureBox.Image = [System.Drawing.Image]::FromStream((New-Object IO.MemoryStream(, $bytes)))
        if ($old) { $old.Dispose() }
        $lblInfo.Text = "  $($pictureBox.Image.Width) x $($pictureBox.Image.Height)  |  $([Math]::Round($bytes.Length / 1KB)) KB  |  sửa lúc $((Get-Item $path).LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'))"
    })

    $imgForm.Controls.Add($pictureBox)
    $imgForm.Controls.Add($cboFile)
    $imgForm.Controls.Add($lblInfo)
    $cboFile.SelectedIndex = 0
    [void]$imgForm.ShowDialog($form)
    if ($pictureBox.Image) { $pictureBox.Image.Dispose() }
}

# ========================= Hàng đợi ảnh gốc selfbooth =========================
$global:QueueStatusNames = @{ 0 = 'Pending'; 1 = 'Uploading'; 2 = 'Success'; 3 = 'Failed (không tự thử lại)' }

function Test-QueueStuck($updatedTime) {
    try { return ([datetime]$updatedTime) -lt (Get-Date).ToUniversalTime().AddMinutes(-10) } catch { return $true }
}

# Số file Failed / kẹt Uploading quá 10 phút / file không còn trên ổ của 1 giao dịch
function Get-QueueSummary([string]$transactionId) {
    $items = Invoke-Query "SELECT Id, FileName, FilePath, Status, RetryCount, ErrorMessage, UpdatedTime FROM UploadTransactionQueues WHERE TransactionId = @id ORDER BY Id" @{ '@id' = $transactionId }
    $failed = @($items | Where-Object { (ConvertTo-Int $_.Status) -eq 3 })
    $stuck = @($items | Where-Object { (ConvertTo-Int $_.Status) -eq 1 -and (Test-QueueStuck $_.UpdatedTime) })
    # BE bỏ qua file không còn trên ổ nhưng vẫn đánh dấu Success nếu request thành công
    $missing = @($items | Where-Object { (ConvertTo-Int $_.Status) -ne 2 -and ([string]::IsNullOrEmpty($_.FilePath) -or -not (Test-Path $_.FilePath)) })
    return @{ Items = $items; Failed = $failed; Stuck = $stuck; Missing = $missing }
}

# Đưa Failed + kẹt Uploading về Pending. Trả về số dòng đã sửa.
function Reset-QueueItems([string]$transactionId) {
    $summary = Get-QueueSummary $transactionId
    $changed = 0
    foreach ($q in @($summary.Failed) + @($summary.Stuck)) {
        $changed += Invoke-NonQuery "UPDATE UploadTransactionQueues SET Status = 0 WHERE Id = @qid AND Status IN (1, 3)" @{ '@qid' = $q.Id }
    }
    if ($changed -gt 0) { Write-ApiLog "Queue $transactionId reset $changed Failed/Uploading -> Pending" }
    return $changed
}

# So ApiUrl của BE và service FSAsyncTransaction với địa chỉ Admin đúng.
# Tool đẩy qua BE nên ApiUrl của BE quyết định giao dịch / ảnh gốc lên server nào.
function Get-ApiUrlWarning {
    $serviceApiUrl = Get-AsyncServiceApiUrl
    $beMark = if (Test-ApiUrlCorrect $global:BeApiUrl) { '  (đúng)' } else { '  <-- SAI' }
    $serviceMark = if (-not $serviceApiUrl) { '' } elseif (Test-ServiceApiUrlCorrect $serviceApiUrl) { '  (đúng)' } else { '  <-- SAI' }
    $lines = @(
        "Admin đúng                : $global:ExpectedApiUrl (service ảnh gốc: $($global:ServiceApiUrls -join ' hoặc '))",
        "ApiUrl BE                 : $global:BeApiUrl$beMark",
        "ApiUrl FSAsyncTransaction : $(if ($serviceApiUrl) { $serviceApiUrl } else { '(không đọc được)' })$serviceMark"
    )
    if (-not (Test-ApiUrlCorrect $global:BeApiUrl)) {
        $lines += "!!! BE đang trỏ $($global:BeApiUrl) : đẩy lại bằng tool (đi qua BE) sẽ lên SAI server."
        $lines += "    Sửa ApiUrl trong $global:DeployDir\Web.config (hoặc biến môi trường ApiUrl) thành $global:ExpectedApiUrl rồi mới đẩy."
    }
    if ($serviceApiUrl -and -not (Test-ServiceApiUrlCorrect $serviceApiUrl)) {
        $lines += "!!! Service FSAsyncTransaction trỏ $($serviceApiUrl) : service tự đẩy ảnh gốc sang server sai -> 418, ảnh luôn Failed."
        $lines += "    Sửa ApiUrl trong file .config của service thành $($global:ServiceApiUrls -join ' hoặc ') và khởi động lại service."
    }
    return $lines
}

# Hỏi lại trước khi đẩy lên Admin nếu BE trỏ sai server. Trả về $true nếu được đẩy.
function Confirm-BeApiUrl {
    if (Test-ApiUrlCorrect $global:BeApiUrl) { return $true }
    $answer = [System.Windows.Forms.MessageBox]::Show(
        "BE đang trỏ ApiUrl = $global:BeApiUrl`nAdmin đúng là $global:ExpectedApiUrl`n`nTool đẩy qua BE nên dữ liệu sẽ lên SAI server.`nNên sửa ApiUrl trong Web.config của BE trước.`n`nVẫn đẩy?",
        "ApiUrl của BE sai", 'YesNo', 'Warning', 'Button2')
    if ($answer -eq 'Yes') { Write-UiLog "Người dùng vẫn đẩy dù BE trỏ $global:BeApiUrl"; return $true }
    return $false
}

# BE upload-image đẩy toàn bộ dòng Pending của mọi giao dịch
# ========================= Máy: chạy lại cam / IIS reset (cần quyền admin) =========================
# Chạy script trong PowerShell admin (hiện hộp UAC), chờ xong mà không treo giao diện,
# rồi đưa toàn bộ output vào tab Nhật ký. Trả về $true nếu script chạy xong.
function Invoke-Elevated([string]$title, [string]$script) {
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $scriptPath = Join-Path $env:TEMP "fs-tool-$stamp.ps1"
    $logPath = Join-Path $env:TEMP "fs-tool-$stamp.log"
    # *>&1: gom cả Write-Host (stream 6) và lỗi vào file log
    $wrapped = "& {`r`n`$ErrorActionPreference = 'Continue'`r`n$script`r`n} *>&1 | Out-File -FilePath '$logPath' -Encoding utf8"
    [IO.File]::WriteAllText($scriptPath, $wrapped, (New-Object Text.UTF8Encoding($true)))

    Write-UiLog "===== $title ====="
    Set-StatusText "$title : chờ xác nhận quyền admin (UAC)..."
    try {
        # Host x86 (ISE x86): gọi PowerShell 64-bit, WebAdministration không chạy được ở 32-bit
        $psExe = Join-Path $env:windir 'sysnative\WindowsPowerShell\v1.0\powershell.exe'
        if (-not (Test-Path $psExe)) { $psExe = 'powershell.exe' }
        $proc = Start-Process $psExe -Verb RunAs -WindowStyle Hidden -PassThru -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$scriptPath`""
    }
    catch {
        Write-UiLog "  Không chạy được (UAC bị huỷ hoặc không có quyền admin): $($_.Exception.Message)"
        Remove-Item $scriptPath -ErrorAction SilentlyContinue
        Set-StatusText 'Sẵn sàng'
        return $false
    }
    $started = Get-Date
    while (-not $proc.HasExited) {
        Set-StatusText "$title : đang chạy... $([int]((Get-Date) - $started).TotalSeconds)s"
        for ($i = 0; $i -lt 5; $i++) { Start-Sleep -Milliseconds 100; [System.Windows.Forms.Application]::DoEvents() }
    }
    if (Test-Path $logPath) {
        foreach ($line in (Get-Content $logPath -Encoding UTF8)) { if ($line.Trim()) { Write-UiLog "  $line" } }
    }
    Write-UiLog "  Xong sau $([int]((Get-Date) - $started).TotalSeconds)s (exit $($proc.ExitCode))"
    Remove-Item $scriptPath, $logPath -ErrorAction SilentlyContinue
    Set-StatusText 'Sẵn sàng'
    return $true
}

# Chạy lại máy ảnh Canon: đóng phiên cam trên BE devices, dừng app pool + w3wp của nó,
# tắt các tiến trình EOS/Canon, rút-cắm lại USB máy ảnh, bật lại app pool rồi hỏi BE danh sách cam.
function Restart-Camera {
    $pool = $global:CameraAppPool; $port = $global:CameraPort
    $answer = [System.Windows.Forms.MessageBox]::Show(
        "Chạy lại máy ảnh?`n`n- Dừng app pool $pool (BE máy ảnh, cổng $port) và các tiến trình EOS/Canon`n- Tắt rồi bật lại USB máy ảnh Canon`n- Bật lại app pool và kiểm tra BE thấy cam`n`nKhách đang chụp sẽ bị ngắt. Cần quyền admin (hiện hộp UAC).",
        'Chạy lại cam', 'YesNo', 'Warning', 'Button2')
    if ($answer -ne 'Yes') { return }
    $script = @"
Import-Module WebAdministration
`$pool = '$pool'; `$p = $port
foreach (`$a in 'stopliveview', 'closesession') { try { Invoke-RestMethod "http://localhost:`$p/api/canon/`$a" -TimeoutSec 5 | Out-Null; Write-Host "Dong phien cam (`${a}): OK" } catch { `$m = `$_.Exception.Message; if (`$m -match '\(400\)') { `$body = if (`$_.ErrorDetails -and `$_.ErrorDetails.Message) { [string]`$_.ErrorDetails.Message } else { '' }; `$detail = `$body; try { `$j = `$body | ConvertFrom-Json; foreach (`$k in 'message', 'Message', 'msg') { if (`$j.`$k) { `$detail = [string]`$j.`$k; break } } } catch { }; if (`$body -match 'Not found camera') { Write-Host "Dong phien cam (`${a}): BE chua mo cam nao (danh sach cam trong) - bo qua" } else { Write-Host "Dong phien cam (`${a}): CAM DANG LOI - BE bao: `$detail - bo qua, se reset USB" } } elseif (`$m -match 'timed out|time.?out') { Write-Host "Dong phien cam (`${a}): BE may anh khong tra loi - bo qua, binh thuong" } else { Write-Host "Dong phien cam (`${a}): bo qua (`$m)" } } }
Stop-WebAppPool -Name `$pool -ErrorAction SilentlyContinue
Write-Host "Da dung app pool `$pool"
Start-Sleep 3
Get-CimInstance Win32_Process -Filter "Name='w3wp.exe'" | Where-Object { `$_.CommandLine -match "-ap ```"`$pool```"" } | ForEach-Object { Stop-Process -Id `$_.ProcessId -Force; Write-Host "Kill w3wp `$(`$_.ProcessId)" }
Get-Process | Where-Object { `$_.Name -match 'EOS|Canon' } | ForEach-Object { Stop-Process -Id `$_.Id -Force -ErrorAction SilentlyContinue; Write-Host "Kill `$(`$_.Name)" }
`$devices = @(Get-PnpDevice -PresentOnly | Where-Object { `$_.FriendlyName -match 'Canon|EOS' })
if (`$devices.Count -eq 0) { Write-Host 'Khong thay thiet bi USB Canon/EOS nao (cam chua cam hoac chua bat?)' }
foreach (`$d in `$devices) {
    Disable-PnpDevice -InstanceId `$d.InstanceId -Confirm:`$false -ErrorAction SilentlyContinue
    Start-Sleep 2
    Enable-PnpDevice -InstanceId `$d.InstanceId -Confirm:`$false -ErrorAction SilentlyContinue
    Write-Host "Reset USB: `$(`$d.FriendlyName)"
}
Start-Sleep 3
Start-WebAppPool -Name `$pool
Write-Host "Da bat lai app pool `$pool"
Start-Sleep 2
try { `$r = Invoke-RestMethod "http://localhost:`$p/api/canon/getlist" -TimeoutSec 20; `$name = @(`$r.response.data)[0].DeviceName; if (`$name) { Write-Host "=> THANH CONG: BE da nhan camera `$name" } else { Write-Host "=> CHUA XONG: BE khong thay camera nao. Kiem tra cam da bat nguon, cam cap USB roi bam Chay lai cam lan nua." } }
catch { Write-Host "=> LOI: BE may anh chua chay lai (`$(`$_.Exception.Message)). Thu IIS reset roi bam Chay lai cam lan nua." }
"@
    [void](Invoke-Elevated 'Chạy lại cam' $script)
    $tabs.SelectedTab = $tabLog
}

# iisreset: khởi động lại toàn bộ IIS (BE ảnh + BE máy ảnh), rồi gọi thử BE để nạp lại.
function Restart-Iis {
    $answer = [System.Windows.Forms.MessageBox]::Show(
        "Chạy iisreset?`n`nTất cả website IIS (BE $($txtBeUrl.Text), BE máy ảnh cổng $global:CameraPort...) dừng vài giây rồi chạy lại. Khách đang chụp / in sẽ bị ngắt. Cần quyền admin (hiện hộp UAC).",
        'IIS reset', 'YesNo', 'Warning', 'Button2')
    if ($answer -ne 'Yes') { return }
    $ok = Invoke-Elevated 'IIS reset' 'iisreset /restart'
    if ($ok) {
        Set-StatusText 'Đang gọi thử BE sau iisreset...'
        foreach ($url in @($txtBeUrl.Text.Trim(), "http://localhost:$global:CameraPort")) {
            try { $r = Invoke-WebRequest $url -UseBasicParsing -TimeoutSec 60; Write-UiLog "  $url -> $($r.StatusCode)" }
            catch { Write-UiLog "  $url -> $($_.Exception.Message)" }
        }
        Set-StatusText 'Sẵn sàng'
    }
    $tabs.SelectedTab = $tabLog
}

function Invoke-QueueUpload {
    Set-StatusText "BE đang đẩy ảnh gốc lên Admin..."
    $result = Invoke-BeApi (Get-BeUrl 'api/transaction/upload-image') $null
    Write-ApiLog "Queue upload-image RESPONSE_CODE=$($result.Code) BODY=$($result.Body)"
    return $result
}

function Show-SelfboothQueue([string]$transactionId) {
    if (-not (Test-TableExists 'UploadTransactionQueues')) {
        [System.Windows.Forms.MessageBox]::Show("Bản BE trên máy chưa có bảng UploadTransactionQueues.", "Ảnh gốc") | Out-Null; return
    }
    $summary = Get-QueueSummary $transactionId
    $lines = @("===== ẢNH GỐC SELFBOOTH: $transactionId =====")
    if ($summary.Items.Count -eq 0) { $lines += "Không có file nào trong hàng đợi." }
    foreach ($g in ($summary.Items | Group-Object { ConvertTo-Int $_.Status } | Sort-Object Name)) {
        $last = ($g.Group | ForEach-Object { $_.UpdatedTime } | Sort-Object | Select-Object -Last 1)
        $lines += "Status $($g.Name) $($global:QueueStatusNames[[int]$g.Name]): $($g.Count) file, cập nhật $last"
    }
    foreach ($e in ($summary.Failed | Select-Object -First 5)) {
        $lines += "  $($e.FileName) retry $($e.RetryCount): " + $(if ([string]::IsNullOrEmpty($e.ErrorMessage)) { '(ErrorMessage trống: server trả lỗi không nội dung, thường là 418)' } else { $e.ErrorMessage })
    }
    if ($summary.Stuck.Count -gt 0) { $lines += "!!! $($summary.Stuck.Count) file kẹt ở Uploading quá 10 phút (BE bị dừng giữa chừng)." }
    if ($summary.Missing.Count -gt 0) {
        $lines += "!!! $($summary.Missing.Count) file không còn trên ổ, BE sẽ bỏ qua (vẫn báo Success): $((@($summary.Missing | Select-Object -First 3 | ForEach-Object { $_.FilePath })) -join ', ')"
    }
    $lines += ""
    $lines += Get-ApiUrlWarning
    Show-Output ($lines -join "`r`n")

    $toReset = $summary.Failed.Count + $summary.Stuck.Count
    if ($toReset -gt 0) {
        $answer = [System.Windows.Forms.MessageBox]::Show("Có $($summary.Failed.Count) file Failed, $($summary.Stuck.Count) file kẹt Uploading. Đưa về Pending và gọi BE đẩy lại ngay?`n(Sửa DB local, ảnh gốc của khách sẽ được đẩy lên Admin)", "Đẩy lại ảnh gốc", 'YesNo', 'Question')
        if ($answer -eq 'Yes' -and (Confirm-BeApiUrl)) {
            $changed = Reset-QueueItems $transactionId
            Write-UiLog "Ảnh gốc $transactionId : $changed file -> Pending"
            $result = Invoke-QueueUpload
            Write-UiLog "upload-image -> $($result.Code)"
            Set-StatusText "Sẵn sàng"
            Show-SelfboothQueue $transactionId
            Refresh-CurrentPage
        }
    }
}

# ========================= Chạy hàng loạt =========================
$global:CancelBatch = $false
$global:BatchRunning = $false

function Get-TargetIds {
    $ids = @($listView.CheckedItems | ForEach-Object { $_.Text })
    if ($ids.Count -eq 0) { $ids = @($listView.SelectedItems | ForEach-Object { $_.Text }) }
    return $ids
}

function Set-Busy([bool]$busy) {
    $global:BatchRunning = $busy
    foreach ($b in $global:ActionButtons) { $b.Enabled = -not $busy }
    $btnStop.Enabled = $busy
    $progress.Visible = $busy
    if (-not $busy) { Set-StatusText "Sẵn sàng" }
}

# mode: Regen (gen ảnh rồi đẩy), Push (chỉ đẩy), Image (chỉ gen ảnh)
function Start-TransactionBatch([string]$mode) {
    $ids = Get-TargetIds
    if ($ids.Count -eq 0) { [System.Windows.Forms.MessageBox]::Show("Tick hoặc chọn ít nhất 1 giao dịch.", "Chưa chọn") | Out-Null; return }
    $title = @{ Auto = 'Tự xử lý'; Regen = 'Gen lại ảnh + đẩy lên Admin'; Push = 'Đẩy lại lên Admin (processvideo)'; Image = 'Chỉ gen lại ảnh (processimage)' }[$mode]
    $extra = if ($mode -ne 'Image') { "`r`n- Bỏ qua giao dịch đã Synced.`r`n- Giao dịch video chờ BE gen video tối đa 3 phút." } else { '' }
    if ($mode -eq 'Auto') { $extra = "`r`n- Mỗi giao dịch: đủ file thì đẩy, thiếu ảnh thì gen lại rồi đẩy, không xử lý được thì bỏ qua và ghi lý do.`r`n- Selfbooth: đẩy kèm gói chụp, ảnh gốc Failed / kẹt được đẩy lại.$extra" }
    if ($mode -eq 'Push') { $extra += "`r`n- Thiếu ảnh .png thì bỏ qua (dùng Gen lại + đẩy)." }
    $answer = [System.Windows.Forms.MessageBox]::Show("$title cho $($ids.Count) giao dịch?$extra", "Chạy hàng loạt", 'YesNo', 'Question')
    if ($answer -ne 'Yes') { return }
    if ($mode -ne 'Image' -and -not (Confirm-BeApiUrl)) { return }

    $global:CancelBatch = $false
    Set-Busy $true
    $progress.Maximum = $ids.Count
    $progress.Value = 0
    $tabs.SelectedTab = $tabLog
    Write-UiLog "===== $title : $($ids.Count) giao dịch ====="
    $stats = @{ Ok = 0; Fail = 0; Skip = 0; Raw = 0 }
    try {
        foreach ($id in $ids) {
            if ($global:CancelBatch) { Write-UiLog "Đã dừng theo yêu cầu."; break }
            $n = $progress.Value + 1
            Set-StatusText "[$n/$($ids.Count)] $title : $id"
            try {
                $outcome = $null
                if ($mode -eq 'Auto') {
                    $outcome = Invoke-AutoFix $id
                    $stats.Raw += [int]$outcome.RawReset
                }
                elseif ($mode -ne 'Push') {
                    $row = Get-TransactionRow $id
                    if ($mode -eq 'Regen' -and $row -and (ConvertTo-Int $row.Status) -eq 4) {
                        $outcome = @{ Ok = $true; Skipped = $true; Message = 'Đã Synced, bỏ qua.' }
                    }
                    else {
                        $outcome = Invoke-RegenImage $id
                        Write-UiLog "  [$n] $id gen ảnh: $($outcome.Message)"
                        if ($outcome.Notes) { $outcome.Notes | ForEach-Object { Write-UiLog "        - $_" } }
                        if ($mode -eq 'Regen' -and $outcome.Ok) { $outcome = Invoke-PushTransaction $id }
                    }
                }
                else { $outcome = Invoke-PushTransaction $id }

                if ($mode -ne 'Image' -or $outcome.Skipped) { Write-UiLog "  [$n] $id : $($outcome.Message)" }
                if ($outcome.Skipped -and -not $outcome.Ok) { $stats.Skip++ } elseif ($outcome.Skipped) { $stats.Skip++ } elseif ($outcome.Ok) { $stats.Ok++ } else { $stats.Fail++ }
            }
            catch {
                $stats.Fail++
                Write-UiLog "  [$n] $id LỖI: $($_.Exception.Message)"
            }
            $progress.Value = $n
            [System.Windows.Forms.Application]::DoEvents()
        }
    }
    finally {
        # Ảnh gốc selfbooth đã đưa về Pending: BE đẩy toàn bộ trong 1 lần gọi
        if ($stats.Raw -gt 0) {
            $upload = Invoke-QueueUpload
            Write-UiLog "  Đẩy $($stats.Raw) ảnh gốc selfbooth: upload-image -> $($upload.Code)"
        }
        Write-UiLog "===== Xong: $($stats.Ok) thành công, $($stats.Fail) lỗi, $($stats.Skip) bỏ qua / không cần làm ====="
        Set-Busy $false
        Refresh-CurrentPage
    }
    $rawText = if ($stats.Raw -gt 0) { "`nẢnh gốc selfbooth đẩy lại: $($stats.Raw) file" } else { '' }
    [System.Windows.Forms.MessageBox]::Show("$title`n`nThành công: $($stats.Ok)`nLỗi: $($stats.Fail)`nBỏ qua / không cần làm: $($stats.Skip)$rawText`n`nChi tiết ở tab Nhật ký.", "Xong") | Out-Null
}

function Start-QueueBatch {
    if (-not (Test-TableExists 'UploadTransactionQueues')) {
        [System.Windows.Forms.MessageBox]::Show("Bản BE trên máy chưa có bảng UploadTransactionQueues.", "Ảnh gốc") | Out-Null; return
    }
    $ids = Get-TargetIds
    $allMode = $ids.Count -eq 0
    if ($allMode) {
        # Không chọn gì: lấy mọi giao dịch có ảnh gốc Failed / kẹt Uploading
        $queueRows = Invoke-Query "SELECT DISTINCT TransactionId FROM UploadTransactionQueues WHERE Status IN (1, 3)"
        $ids = @($queueRows | ForEach-Object { [string]$_.TransactionId })
        if ($ids.Count -eq 0) { [System.Windows.Forms.MessageBox]::Show("Không có ảnh gốc selfbooth nào Failed / Uploading.", "Ảnh gốc") | Out-Null; return }
    }
    $plan = @(); $totalFailed = 0; $totalStuck = 0; $totalMissing = 0; $orphans = 0
    foreach ($id in $ids) {
        $s = Get-QueueSummary $id
        if ($s.Failed.Count + $s.Stuck.Count -eq 0) { continue }
        $plan += $id; $totalFailed += $s.Failed.Count; $totalStuck += $s.Stuck.Count; $totalMissing += $s.Missing.Count
        if (-not (Get-TransactionRow $id)) { $orphans++ }
    }
    if ($plan.Count -eq 0) { [System.Windows.Forms.MessageBox]::Show("Các giao dịch đã chọn không có ảnh gốc Failed / kẹt Uploading.", "Ảnh gốc") | Out-Null; return }

    $warn = (Get-ApiUrlWarning) -join "`r`n"
    $scope = if ($allMode) { "toàn bộ $($plan.Count) giao dịch có ảnh gốc lỗi" } else { "$($plan.Count) giao dịch đã chọn" }
    $missingText = if ($totalMissing -gt 0) { "`r`n$totalMissing file không còn trên ổ (BE sẽ bỏ qua)." } else { '' }
    # BE dọn bảng Transactions nhưng không dọn hàng đợi: ảnh gốc vẫn đẩy được theo TransactionId
    if ($orphans -gt 0) { $missingText += "`r`n$orphans giao dịch không còn trong bảng Transactions (đã bị dọn), không hiện trong danh sách." }
    $answer = [System.Windows.Forms.MessageBox]::Show("Đẩy lại ảnh gốc selfbooth cho $scope :`r`n$totalFailed file Failed, $totalStuck file kẹt Uploading.$missingText`r`n`r`n$warn`r`n`r`n(Sửa DB local, ảnh gốc của khách sẽ được đẩy lên Admin) Tiếp tục?", "Đẩy lại ảnh gốc", 'YesNo', 'Question')
    if ($answer -ne 'Yes') { return }
    if (-not (Confirm-BeApiUrl)) { return }

    Set-Busy $true
    $tabs.SelectedTab = $tabLog
    try {
        Write-UiLog "===== Đẩy lại ảnh gốc selfbooth: $($plan.Count) giao dịch ====="
        $changed = 0
        foreach ($id in $plan) { $c = Reset-QueueItems $id; $changed += $c; Write-UiLog "  $id : $c file -> Pending" }
        $result = Invoke-QueueUpload
        Write-UiLog "  upload-image -> $($result.Code) $($result.Body)"
        $ok = 0; $stillFailed = 0
        foreach ($id in $plan) {
            $s = Get-QueueSummary $id
            $done = @($s.Items | Where-Object { (ConvertTo-Int $_.Status) -eq 2 }).Count
            $stillFailed += $s.Failed.Count
            if ($s.Failed.Count -eq 0) { $ok++ }
            Write-UiLog "  $id : $done/$($s.Items.Count) Success, $($s.Failed.Count) Failed"
        }
        Write-UiLog "===== Xong: $changed file đã đẩy lại, $ok giao dịch hết lỗi, còn $stillFailed file Failed ====="
        [System.Windows.Forms.MessageBox]::Show("Đã đẩy lại $changed file.`n$ok/$($plan.Count) giao dịch hết lỗi, còn $stillFailed file Failed.`n`nChi tiết ở tab Nhật ký.", "Xong") | Out-Null
    }
    finally {
        Set-Busy $false
        Refresh-CurrentPage
    }
}

# ========================= Danh sách giao dịch =========================
$global:StatusFilters = [ordered]@{
    'Tất cả trạng thái'          = ''
    'Chưa lên Admin (≠ 4)'       = " AND IFNULL(t.Status, 0) <> 4"
    '3 Đẩy lỗi'                  = " AND t.Status = 3"
    '2 Chưa cập nhật'            = " AND t.Status = 2"
    '1 Mới tạo'                  = " AND t.Status = 1"
    '4 Synced'                   = " AND t.Status = 4"
    'Selfbooth'                  = " AND t.IsSelfBooth = 1"
    'Ảnh gốc selfbooth lỗi'      = " AND EXISTS (SELECT 1 FROM UploadTransactionQueues q WHERE q.TransactionId = t.Id AND q.Status IN (1, 3))"
}
$global:DateFilters = [ordered]@{ 'Mọi ngày' = $null; 'Hôm nay' = 0; '3 ngày' = 2; '7 ngày' = 6; '30 ngày' = 29 }

function Get-ListWhere {
    $where = " WHERE 1=1"
    $parameters = @{}
    $search = $txtSearch.Text.Trim()
    if ($search) { $where += " AND (t.Id LIKE @search OR t.Code LIKE @search)"; $parameters['@search'] = "%$search%" }
    $layout = [string]$cboLayoutFilter.SelectedItem
    if ($layout -and $layout -ne 'Mọi layout') { $where += " AND t.LayoutId = @layout"; $parameters['@layout'] = $layout }
    $statusKey = [string]$cboStatusFilter.SelectedItem
    if ($statusKey -and $global:StatusFilters[$statusKey]) {
        if ($statusKey -ne 'Ảnh gốc selfbooth lỗi' -or (Test-TableExists 'UploadTransactionQueues')) { $where += $global:StatusFilters[$statusKey] }
    }
    $days = $global:DateFilters[[string]$cboDateFilter.SelectedItem]
    if ($null -ne $days) { $where += " AND t.RecordAt >= @from"; $parameters['@from'] = (Get-Date).Date.AddDays(-$days).ToString('yyyy-MM-dd') }
    return @{ Where = $where; Parameters = $parameters }
}

function Load-Transactions([int]$page = 1, [bool]$refreshCount = $true) {
    $filter = Get-ListWhere
    $parameters = $filter.Parameters
    if ($refreshCount -or $global:TotalPages -lt 1) {
        $global:TotalRows = [int64](Invoke-Query "SELECT COUNT(*) AS Total FROM Transactions t$($filter.Where)" $parameters)[0].Total
        $global:TotalPages = [Math]::Max(1, [int][Math]::Ceiling($global:TotalRows / [double]$global:PageSize))
    }
    $page = [Math]::Min([Math]::Max(1, $page), $global:TotalPages)
    $global:CurrentPage = $page
    $parameters['@limit'] = $global:PageSize
    $parameters['@offset'] = ($page - 1) * $global:PageSize

    $rawColumns = if (Test-TableExists 'UploadTransactionQueues') {
        ", (SELECT COUNT(*) FROM UploadTransactionQueues q WHERE q.TransactionId = t.Id) AS RawTotal, (SELECT COUNT(*) FROM UploadTransactionQueues q WHERE q.TransactionId = t.Id AND q.Status IN (1, 3)) AS RawBad"
    } else { ", 0 AS RawTotal, 0 AS RawBad" }
    $rows = Invoke-Query "SELECT t.Id, t.Code, t.RecordAt, t.LayoutId, t.FrameId, t.Status, t.IsSelfBooth, t.CaptureMode, t.CreatedTime, t.PaymentMethod$rawColumns FROM Transactions t$($filter.Where) ORDER BY t.RecordAt DESC LIMIT @limit OFFSET @offset" $parameters

    $listView.BeginUpdate()
    $listView.Items.Clear()
    foreach ($row in $rows) {
        $item = New-Object System.Windows.Forms.ListViewItem([string]$row.Id)
        [void]$item.SubItems.Add([string]$row.Code)
        [void]$item.SubItems.Add($(try { ([datetime]$row.RecordAt).ToString('yyyy-MM-dd HH:mm') } catch { [string]$row.RecordAt }))
        [void]$item.SubItems.Add([string]$row.LayoutId)
        [void]$item.SubItems.Add((Get-StatusText $row.Status))
        $type = @()
        if (ConvertTo-Bool $row.IsSelfBooth) { $type += 'Selfbooth' }
        if ((ConvertTo-Int $row.CaptureMode) -eq 1) { $type += 'Video' }
        [void]$item.SubItems.Add(($type -join ', '))
        $rawTotal = ConvertTo-Int $row.RawTotal; $rawBad = ConvertTo-Int $row.RawBad
        [void]$item.SubItems.Add($(if ($rawTotal -eq 0) { '' } elseif ($rawBad -gt 0) { "$rawBad lỗi / $rawTotal" } else { "OK $rawTotal" }))
        $item.Tag = Get-AutoRetryHint $row
        $item.ToolTipText = $item.Tag
        switch (ConvertTo-Int $row.Status) {
            3 { $item.ForeColor = [System.Drawing.Color]::Firebrick }
            2 { $item.ForeColor = [System.Drawing.Color]::DarkOrange }
            4 { $item.ForeColor = [System.Drawing.Color]::DarkGreen }
        }
        if ($rawBad -gt 0) {
            # Tô riêng cột Ảnh gốc: phải tự giữ màu trạng thái cho các cột còn lại
            $item.UseItemStyleForSubItems = $false
            foreach ($sub in $item.SubItems) { $sub.ForeColor = $item.ForeColor }
            $item.SubItems[6].ForeColor = [System.Drawing.Color]::Firebrick
        }
        [void]$listView.Items.Add($item)
    }
    $listView.EndUpdate()

    $lblPage.Text = "Trang $global:CurrentPage / $global:TotalPages  ($global:TotalRows giao dịch)"
    $numPage.Maximum = [decimal]$global:TotalPages
    $numPage.Value = [decimal]$global:CurrentPage
    $btnPrevious.Enabled = $global:CurrentPage -gt 1
    $btnNext.Enabled = $global:CurrentPage -lt $global:TotalPages
    $chkAll.Checked = $false
    Update-SelectionInfo
}

function Refresh-CurrentPage { Load-Transactions $global:CurrentPage $true }

function Load-LayoutFilter {
    $global:IsLoadingFilters = $true
    $cboLayoutFilter.Items.Clear()
    [void]$cboLayoutFilter.Items.Add('Mọi layout')
    foreach ($row in (Invoke-Query "SELECT DISTINCT LayoutId FROM Transactions WHERE LayoutId IS NOT NULL ORDER BY LayoutId")) {
        [void]$cboLayoutFilter.Items.Add([string]$row.LayoutId)
    }
    $cboLayoutFilter.SelectedIndex = 0
    $global:IsLoadingFilters = $false
}

function Get-SelectedTransactionId {
    if ($listView.SelectedItems.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show("Chọn 1 giao dịch trước!", "Chưa chọn") | Out-Null
        return $null
    }
    return $listView.SelectedItems[0].Text
}

function Update-SelectionInfo {
    $checked = $listView.CheckedItems.Count
    $text = if ($listView.SelectedItems.Count -gt 0) {
        $s = $listView.SelectedItems[0]
        "Đang chọn: $($s.SubItems[1].Text)$(if ($listView.SelectedItems.Count -gt 1) { "  (+$($listView.SelectedItems.Count - 1) dòng)" })"
    } else { 'Chưa chọn giao dịch' }
    if ($checked -gt 0) { $text += "     |     Đã tick $checked giao dịch" }
    $lblSelected.Text = $text
}

# ========================= Đăng nhập (giữ như bản cũ) =========================
function Show-LoginForm {
    $correctPasswords = @("funstud!o", "kien", "quoc", "vanh")

    $loginForm = New-Object System.Windows.Forms.Form
    $loginForm.Text = "Login"
    $loginForm.Size = New-Object System.Drawing.Size(400, 220)
    $loginForm.StartPosition = "CenterScreen"
    $loginForm.TopMost = $true
    $loginForm.FormBorderStyle = 'FixedDialog'
    $loginForm.MaximizeBox = $false
    $loginForm.Font = New-Object System.Drawing.Font("Segoe UI", 12)

    $label = New-Object System.Windows.Forms.Label
    $label.Text = "Enter password:"
    $label.Location = New-Object System.Drawing.Point(20, 20)
    $label.Size = New-Object System.Drawing.Size(350, 30)
    $loginForm.Controls.Add($label)

    $textbox = New-Object System.Windows.Forms.TextBox
    $textbox.Location = New-Object System.Drawing.Point(20, 60)
    $textbox.Size = New-Object System.Drawing.Size(340, 30)
    $textbox.UseSystemPasswordChar = $true
    $loginForm.Controls.Add($textbox)

    $okButton = New-Object System.Windows.Forms.Button
    $okButton.Text = "OK"
    $okButton.Location = New-Object System.Drawing.Point(70, 110)
    $okButton.Size = New-Object System.Drawing.Size(100, 40)
    $loginForm.Controls.Add($okButton)

    $cancelButton = New-Object System.Windows.Forms.Button
    $cancelButton.Text = "Exit"
    $cancelButton.Location = New-Object System.Drawing.Point(200, 110)
    $cancelButton.Size = New-Object System.Drawing.Size(100, 40)
    $loginForm.Controls.Add($cancelButton)

    $okButton.Add_Click({
        if ($correctPasswords -contains $textbox.Text) { $loginForm.Tag = $true; $loginForm.Close() }
        else { [System.Windows.Forms.MessageBox]::Show("Wrong password!", "Error") | Out-Null; $textbox.Clear() }
    })
    $cancelButton.Add_Click({ $loginForm.Tag = $false; $loginForm.Close() })

    $loginForm.AcceptButton = $okButton
    $loginForm.CancelButton = $cancelButton
    [void]$loginForm.ShowDialog()
    return $loginForm.Tag -eq $true
}

# ========================= Giao diện =========================
$global:UiFont = New-Object System.Drawing.Font("Segoe UI", 10)
$global:MonoFont = New-Object System.Drawing.Font("Consolas", 10)
$global:PageSize = 50
$global:CurrentPage = 1
$global:TotalPages = 0
$global:TotalRows = 0
$global:IsLoadingFilters = $false

function New-ToolButton([string]$text, [int]$width = 120, [System.Drawing.Color]$color = [System.Drawing.Color]::Empty) {
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $text
    $b.AutoSize = $false
    $b.Size = New-Object System.Drawing.Size($width, 34)
    $b.Margin = New-Object System.Windows.Forms.Padding(3)
    if (-not $color.IsEmpty) {
        $b.FlatStyle = 'Flat'
        $b.BackColor = $color
        $b.ForeColor = [System.Drawing.Color]::White
        $b.FlatAppearance.BorderSize = 0
    }
    return $b
}

function New-Flow([int]$height) {
    $p = New-Object System.Windows.Forms.FlowLayoutPanel
    $p.Dock = 'Top'
    $p.Height = $height
    $p.WrapContents = $false
    $p.Padding = New-Object System.Windows.Forms.Padding(6, 4, 6, 0)
    return $p
}

function New-FlowLabel([string]$text) {
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $text
    $l.AutoSize = $true
    $l.Margin = New-Object System.Windows.Forms.Padding(3, 10, 3, 3)
    return $l
}

$form = New-Object System.Windows.Forms.Form
$form.Text = "Transactions Viewer v3 - $global:BoothCode"
$form.Size = New-Object System.Drawing.Size(1320, 920)
$form.MinimumSize = New-Object System.Drawing.Size(1000, 650)
$form.StartPosition = "CenterScreen"
$form.Font = $global:UiFont

# --- Hàng 1: cấu hình ---
$rowConfig = New-Flow 40
$txtBeUrl = New-Object System.Windows.Forms.TextBox
$txtBeUrl.Width = 220
$txtBeUrl.Margin = New-Object System.Windows.Forms.Padding(3, 6, 3, 3)
$txtBeUrl.Text = $global:DefaultBeUrl
$lblConfig = New-FlowLabel "ApiUrl BE: $global:BeApiUrl   |   DB: $global:DbPath   |   Ảnh: $global:FolderImage"
$lblConfig.ForeColor = [System.Drawing.Color]::DimGray
if (-not (Test-ApiUrlCorrect $global:BeApiUrl)) {
    $lblConfig.Text = "ApiUrl BE: $global:BeApiUrl  (SAI, Admin đúng: $global:ExpectedApiUrl)   |   DB: $global:DbPath"
    $lblConfig.ForeColor = [System.Drawing.Color]::Firebrick
    $lblConfig.Font = New-Object System.Drawing.Font("Segoe UI", 10, [System.Drawing.FontStyle]::Bold)
}
$btnCamera = New-ToolButton 'Chạy lại cam' 110 ([System.Drawing.Color]::FromArgb(96, 94, 92))
$btnIisReset = New-ToolButton 'IIS reset' 90 ([System.Drawing.Color]::FromArgb(96, 94, 92))
$btnCamera.Margin = New-Object System.Windows.Forms.Padding(8, 2, 3, 3)
$btnIisReset.Margin = New-Object System.Windows.Forms.Padding(3, 2, 8, 3)
$rowConfig.Controls.AddRange(@((New-FlowLabel 'BE URL:'), $txtBeUrl, $btnCamera, $btnIisReset, $lblConfig))

# --- Hàng 2: lọc ---
$rowFilter = New-Flow 44
$txtSearch = New-Object System.Windows.Forms.TextBox
$txtSearch.Width = 230
$txtSearch.Margin = New-Object System.Windows.Forms.Padding(3, 7, 3, 3)
$cboStatusFilter = New-Object System.Windows.Forms.ComboBox
$cboStatusFilter.DropDownStyle = 'DropDownList'
$cboStatusFilter.Width = 210
$cboStatusFilter.Margin = New-Object System.Windows.Forms.Padding(3, 7, 3, 3)
foreach ($k in $global:StatusFilters.Keys) { [void]$cboStatusFilter.Items.Add($k) }
$cboStatusFilter.SelectedIndex = 1
$cboDateFilter = New-Object System.Windows.Forms.ComboBox
$cboDateFilter.DropDownStyle = 'DropDownList'
$cboDateFilter.Width = 100
$cboDateFilter.Margin = New-Object System.Windows.Forms.Padding(3, 7, 3, 3)
foreach ($k in $global:DateFilters.Keys) { [void]$cboDateFilter.Items.Add($k) }
$cboDateFilter.SelectedIndex = 0
$cboLayoutFilter = New-Object System.Windows.Forms.ComboBox
$cboLayoutFilter.DropDownStyle = 'DropDownList'
$cboLayoutFilter.Width = 110
$cboLayoutFilter.Margin = New-Object System.Windows.Forms.Padding(3, 7, 3, 3)
$btnSearch = New-ToolButton 'Tìm' 80
$btnRefresh = New-ToolButton 'Làm mới' 90
$rowFilter.Controls.AddRange(@((New-FlowLabel 'Tìm Id / Code:'), $txtSearch, $btnSearch, (New-FlowLabel 'Trạng thái:'), $cboStatusFilter, (New-FlowLabel 'Ngày:'), $cboDateFilter, (New-FlowLabel 'Layout:'), $cboLayoutFilter, $btnRefresh))

# --- Hàng 3: hướng dẫn ---
$rowHelp = New-Flow 30
$lblHelp = New-FlowLabel "Cách dùng:  1. Lọc 'Chưa lên Admin'   2. Tick các giao dịch (hoặc chọn 1 dòng)   3. Bấm 'Tự xử lý'.   Bấm vào 1 dòng để xem tool chẩn đoán.   F5 làm mới, Enter xem ảnh, chuột phải để có thêm lệnh."
$lblHelp.Margin = New-Object System.Windows.Forms.Padding(3, 4, 3, 3)
$lblHelp.ForeColor = [System.Drawing.Color]::FromArgb(70, 70, 70)
$rowHelp.Controls.Add($lblHelp)

# --- Hàng 4: thao tác ---
$rowActions = New-Object System.Windows.Forms.FlowLayoutPanel
$rowActions.Dock = 'Top'
$rowActions.Height = 80
$rowActions.WrapContents = $false
$rowActions.Padding = New-Object System.Windows.Forms.Padding(6, 0, 6, 0)

function New-ActionGroup([string]$text, [int]$width, $buttons) {
    $g = New-Object System.Windows.Forms.GroupBox
    $g.Text = $text
    $g.Size = New-Object System.Drawing.Size($width, 74)
    $f = New-Object System.Windows.Forms.FlowLayoutPanel
    $f.Dock = 'Fill'
    $f.WrapContents = $false
    $f.Controls.AddRange(@($buttons))
    $g.Controls.Add($f)
    return $g
}

$btnAuto = New-ToolButton 'Tự xử lý' 150 ([System.Drawing.Color]::FromArgb(0, 120, 215))
$btnAuto.Font = New-Object System.Drawing.Font("Segoe UI", 11, [System.Drawing.FontStyle]::Bold)
$btnStop = New-ToolButton 'Dừng' 70 ([System.Drawing.Color]::FromArgb(196, 43, 28))
$btnStop.Enabled = $false
$grpAuto = New-ActionGroup 'Khuyên dùng' 250 @($btnAuto, $btnStop)

$btnViewImage = New-ToolButton 'Xem ảnh' 80
$btnProcessImage = New-ToolButton 'Gen ảnh' 78
$btnProcessVideo = New-ToolButton 'Đẩy lên' 75
$btnQueue = New-ToolButton 'Ảnh gốc' 75
$numPrint = New-Object System.Windows.Forms.NumericUpDown
$numPrint.Minimum = 1; $numPrint.Maximum = 20; $numPrint.Value = 1; $numPrint.Width = 46
$numPrint.Margin = New-Object System.Windows.Forms.Padding(6, 8, 0, 3)
$btnPrint = New-ToolButton 'In' 45
$btnCopyJson = New-ToolButton 'Copy JSON' 92
$grpOne = New-ActionGroup '1 giao dịch đang chọn' 570 @($btnViewImage, $btnProcessImage, $btnProcessVideo, $btnQueue, $numPrint, $btnPrint, $btnCopyJson)

$btnBatchRegen = New-ToolButton 'Gen lại + đẩy' 120
$btnBatchPush = New-ToolButton 'Chỉ đẩy lại' 100
$btnBatchQueue = New-ToolButton 'Đẩy ảnh gốc selfbooth' 170 ([System.Drawing.Color]::FromArgb(202, 80, 16))
$grpBatch = New-ActionGroup 'Thủ công cho các dòng đã tick' 415 @($btnBatchRegen, $btnBatchPush, $btnBatchQueue)
$rowActions.Controls.AddRange(@($grpAuto, $grpOne, $grpBatch))

$global:ActionButtons = @($btnCamera, $btnIisReset, $btnAuto,$btnViewImage, $btnCopyJson, $btnPrint, $btnProcessImage, $btnProcessVideo, $btnQueue, $btnBatchRegen, $btnBatchPush, $btnBatchQueue, $btnSearch, $btnRefresh)

$tip = New-Object System.Windows.Forms.ToolTip
$tip.SetToolTip($btnAuto, 'Cho từng giao dịch đã tick (hoặc dòng đang chọn): đủ file thì đẩy, thiếu ảnh thì gen lại rồi đẩy, đẩy lại ảnh gốc selfbooth lỗi. Không xử lý được thì bỏ qua và ghi lý do.')
$tip.SetToolTip($btnCamera, "Đóng phiên cam, dừng app pool $global:CameraAppPool, tắt/bật lại USB máy ảnh Canon, bật lại app pool và kiểm tra BE thấy cam (cần admin)")
$tip.SetToolTip($btnIisReset, 'iisreset /restart: khởi động lại toàn bộ IIS rồi gọi thử BE (cần admin)')
$tip.SetToolTip($btnProcessImage, 'processimage: gen lại {id}.png, _QR, video gif từ ảnh gốc (selfbooth: hỏi gen đủ bộ)')
$tip.SetToolTip($btnProcessVideo, 'processvideo: cập nhật giao dịch và đẩy lên Admin (kiểm tra file và gói chụp trước)')
$tip.SetToolTip($btnQueue, 'Xem / đẩy lại hàng đợi ảnh gốc selfbooth của giao dịch')
$tip.SetToolTip($btnBatchRegen, 'Mỗi giao dịch: gen lại ảnh, xong thì đẩy lên Admin. Bỏ qua giao dịch đã Synced.')
$tip.SetToolTip($btnBatchPush, 'Mỗi giao dịch: chỉ đẩy lên Admin. Thiếu ảnh .png thì bỏ qua.')

# --- Danh sách ---
$listView = New-Object System.Windows.Forms.ListView
$listView.Dock = 'Fill'
$listView.View = [System.Windows.Forms.View]::Details
$listView.FullRowSelect = $true
$listView.GridLines = $true
$listView.HideSelection = $false
$listView.CheckBoxes = $true
$listView.MultiSelect = $true
$listView.ShowItemToolTips = $true
foreach ($col in @(@('TransactionId', 320), @('Code', 170), @('Ngày', 140), @('Layout', 70), @('Trạng thái', 140), @('Loại', 120), @('Ảnh gốc', 110))) {
    [void]$listView.Columns.Add($col[0], $col[1])
}

$rowPager = New-Object System.Windows.Forms.FlowLayoutPanel
$rowPager.Dock = 'Bottom'
$rowPager.Height = 42
$rowPager.WrapContents = $false
$rowPager.Padding = New-Object System.Windows.Forms.Padding(2, 2, 2, 0)
$chkAll = New-Object System.Windows.Forms.CheckBox
$chkAll.Text = 'Tick cả trang'
$chkAll.AutoSize = $true
$chkAll.Margin = New-Object System.Windows.Forms.Padding(3, 10, 12, 3)
$btnPrevious = New-ToolButton '< Trước' 80
$btnNext = New-ToolButton 'Sau >' 70
$lblPage = New-FlowLabel 'Trang 1 / 1'
$numPage = New-Object System.Windows.Forms.NumericUpDown
$numPage.Minimum = 1; $numPage.Maximum = 1; $numPage.Width = 65
$numPage.Margin = New-Object System.Windows.Forms.Padding(3, 8, 3, 3)
$btnGoPage = New-ToolButton 'Đi' 50
$lblSelected = New-FlowLabel 'Chưa chọn giao dịch'
$lblSelected.ForeColor = [System.Drawing.Color]::FromArgb(0, 90, 160)
$rowPager.Controls.AddRange(@($chkAll, $btnPrevious, $lblPage, $btnNext, $numPage, $btnGoPage, $lblSelected))

$panelList = New-Object System.Windows.Forms.Panel
$panelList.Dock = 'Fill'
$panelList.Padding = New-Object System.Windows.Forms.Padding(8, 4, 8, 0)
$lblAdvice = New-Object System.Windows.Forms.Label
$lblAdvice.Dock = 'Top'
$lblAdvice.Height = 28
$lblAdvice.TextAlign = 'MiddleLeft'
$lblAdvice.AutoEllipsis = $true
$lblAdvice.Font = New-Object System.Drawing.Font("Segoe UI", 10, [System.Drawing.FontStyle]::Bold)
$lblAdvice.Text = 'Chọn 1 giao dịch để xem tool chẩn đoán và gợi ý việc cần làm.'
$lblAdvice.ForeColor = [System.Drawing.Color]::DimGray

# Menu chuột phải trên danh sách
$menu = New-Object System.Windows.Forms.ContextMenuStrip
$menuItems = [ordered]@{
    'Tự xử lý'                     = { $btnAuto.PerformClick() }
    'Xem chẩn đoán'                = { $id = Get-SelectedTransactionId; if ($id) { Show-Diagnosis $id; $tabs.SelectedTab = $tabDetail } }
    '-1'                           = $null
    'Xem ảnh'                      = { $btnViewImage.PerformClick() }
    'Gen ảnh'                      = { $btnProcessImage.PerformClick() }
    'Đẩy lên'                      = { $btnProcessVideo.PerformClick() }
    'Ảnh gốc selfbooth'            = { $btnQueue.PerformClick() }
    'In'                           = { $btnPrint.PerformClick() }
    '-2'                           = $null
    'Copy Id'                      = { if ($listView.SelectedItems.Count -gt 0) { [System.Windows.Forms.Clipboard]::SetText((@($listView.SelectedItems | ForEach-Object { $_.Text }) -join "`r`n")) } }
    'Copy JSON'                    = { $btnCopyJson.PerformClick() }
    'Mở thư mục ảnh'               = { $id = Get-SelectedTransactionId; if ($id) { $dir = Join-Path $global:FolderImage $id; if (Test-Path $dir) { Start-Process explorer.exe $dir } else { [System.Windows.Forms.MessageBox]::Show("Không có thư mục:`n$dir", "Thư mục ảnh") | Out-Null } } }
    '-3'                           = $null
    'Tick các dòng đang chọn'      = { foreach ($i in $listView.SelectedItems) { $i.Checked = $true } }
    'Bỏ tick tất cả'               = { foreach ($i in $listView.Items) { $i.Checked = $false } }
}
foreach ($name in $menuItems.Keys) {
    if ($name -like '-*') { [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator)); continue }
    $mi = New-Object System.Windows.Forms.ToolStripMenuItem($name)
    $mi.Tag = $menuItems[$name]
    $mi.Add_Click({ Invoke-Safe $this.Tag })
    [void]$menu.Items.Add($mi)
}
$menu.Items[0].Font = New-Object System.Drawing.Font("Segoe UI", 10, [System.Drawing.FontStyle]::Bold)
$listView.ContextMenuStrip = $menu

$panelList.Controls.Add($listView)
$panelList.Controls.Add($lblAdvice)
$panelList.Controls.Add($rowPager)

# --- Tab chi tiết / nhật ký ---
$tabs = New-Object System.Windows.Forms.TabControl
$tabs.Dock = 'Fill'
$tabDetail = New-Object System.Windows.Forms.TabPage
$tabDetail.Text = 'Chi tiết / JSON'
$tabLog = New-Object System.Windows.Forms.TabPage
$tabLog.Text = 'Nhật ký'

$txtJson = New-Object System.Windows.Forms.TextBox
$txtJson.Dock = 'Fill'
$txtJson.Multiline = $true
$txtJson.ScrollBars = "Both"
$txtJson.WordWrap = $false
$txtJson.ReadOnly = $true
$txtJson.BackColor = [System.Drawing.Color]::White
$txtJson.Font = $global:MonoFont
$tabDetail.Controls.Add($txtJson)

$txtLog = New-Object System.Windows.Forms.TextBox
$txtLog.Dock = 'Fill'
$txtLog.Multiline = $true
$txtLog.ScrollBars = "Both"
$txtLog.WordWrap = $false
$txtLog.ReadOnly = $true
$txtLog.BackColor = [System.Drawing.Color]::White
$txtLog.Font = $global:MonoFont
$tabLog.Controls.Add($txtLog)
$tabs.TabPages.AddRange(@($tabDetail, $tabLog))

$split = New-Object System.Windows.Forms.SplitContainer
$split.Dock = 'Fill'
$split.Orientation = 'Horizontal'
$split.Panel1.Controls.Add($panelList)
$panelTabs = New-Object System.Windows.Forms.Panel
$panelTabs.Dock = 'Fill'
$panelTabs.Padding = New-Object System.Windows.Forms.Padding(8, 0, 8, 4)
$panelTabs.Controls.Add($tabs)
$split.Panel2.Controls.Add($panelTabs)

# --- Thanh trạng thái ---
$statusStrip = New-Object System.Windows.Forms.StatusStrip
$lblStatus = New-Object System.Windows.Forms.ToolStripStatusLabel
$lblStatus.Spring = $true
$lblStatus.TextAlign = 'MiddleLeft'
$lblStatus.Text = 'Sẵn sàng'
$progress = New-Object System.Windows.Forms.ToolStripProgressBar
$progress.Size = New-Object System.Drawing.Size(250, 18)
$progress.Visible = $false
[void]$statusStrip.Items.Add($lblStatus)
[void]$statusStrip.Items.Add($progress)

# Thứ tự Dock: Fill thêm trước, các thanh Top thêm sau (thêm sau nằm trên cùng)
$form.Controls.Add($split)
$form.Controls.Add($rowActions)
$form.Controls.Add($rowHelp)
$form.Controls.Add($rowFilter)
$form.Controls.Add($rowConfig)
$form.Controls.Add($statusStrip)

# ========================= Sự kiện =========================
# Bọc mọi thao tác để lỗi không làm đóng tool
function Invoke-Safe([scriptblock]$action) {
    if ($global:BatchRunning) { return }
    try { & $action } catch {
        Write-ApiLog "UI ERROR: $($_.Exception.Message)"
        Set-StatusText "Lỗi: $($_.Exception.Message)"
        [System.Windows.Forms.MessageBox]::Show("Error: $($_.Exception.Message)", "Error") | Out-Null
    }
}

$btnViewImage.Add_Click({ Invoke-Safe { $id = Get-SelectedTransactionId; if ($id) { Show-ImagePopup $id } } })
$btnProcessImage.Add_Click({ Invoke-Safe { $id = Get-SelectedTransactionId; if ($id) { Send-ToProcessAPI $id 'ProcessImage' } } })
$btnProcessVideo.Add_Click({ Invoke-Safe { $id = Get-SelectedTransactionId; if ($id) { Send-ToProcessAPI $id 'ProcessVideo' } } })
$btnQueue.Add_Click({ Invoke-Safe { $id = Get-SelectedTransactionId; if ($id) { Show-SelfboothQueue $id } } })
$btnPrint.Add_Click({ Invoke-Safe { $id = Get-SelectedTransactionId; if ($id) { Send-ToPrintAPI $id ([int]$numPrint.Value) } } })

$btnCopyJson.Add_Click({
    Invoke-Safe {
        $id = Get-SelectedTransactionId
        if (-not $id) { return }
        $built = Get-TransactionJson $id 'ProcessVideo'
        if (-not $built) { [System.Windows.Forms.MessageBox]::Show("Transaction not found!", "Error") | Out-Null; return }
        $notes = if ($built.Notes.Count -gt 0) { "// " + ($built.Notes -join "`r`n// ") + "`r`n" } else { '' }
        Show-Output ($notes + $built.Json)
        [System.Windows.Forms.Clipboard]::SetText($built.Json)
        Set-StatusText "Đã copy JSON processvideo của $id"
    }
})

$btnAuto.Add_Click({ Invoke-Safe { Start-TransactionBatch 'Auto' } })
# Khoá các nút trong lúc chạy để không bấm chồng lệnh khác
function Invoke-Locked([scriptblock]$action) {
    $global:BatchRunning = $true
    foreach ($b in $global:ActionButtons) { $b.Enabled = $false }
    try { & $action }
    finally {
        $global:BatchRunning = $false
        foreach ($b in $global:ActionButtons) { $b.Enabled = $true }
    }
}
$btnCamera.Add_Click({ Invoke-Safe { Invoke-Locked { Restart-Camera } } })
$btnIisReset.Add_Click({ Invoke-Safe { Invoke-Locked { Restart-Iis } } })
$btnBatchRegen.Add_Click({ Invoke-Safe { Start-TransactionBatch 'Regen' } })
$btnBatchPush.Add_Click({ Invoke-Safe { Start-TransactionBatch 'Push' } })
$btnBatchQueue.Add_Click({ Invoke-Safe { Start-QueueBatch } })
$btnStop.Add_Click({ $global:CancelBatch = $true; Set-StatusText 'Đang dừng sau giao dịch hiện tại...' })

# Chẩn đoán dòng đang chọn: chờ 300ms sau lần chọn cuối để lướt bằng phím mũi tên không bị chậm
$diagTimer = New-Object System.Windows.Forms.Timer
$diagTimer.Interval = 300
$diagTimer.Add_Tick({
    $diagTimer.Stop()
    if ($global:BatchRunning -or $listView.SelectedItems.Count -ne 1) { return }
    try { Show-Diagnosis $listView.SelectedItems[0].Text }
    catch { $lblAdvice.Text = "Không chẩn đoán được: $($_.Exception.Message)"; $lblAdvice.ForeColor = [System.Drawing.Color]::Firebrick }
})
$listView.Add_SelectedIndexChanged({ Update-SelectionInfo; $diagTimer.Stop(); $diagTimer.Start() })
$listView.Add_ItemChecked({ if (-not $global:IsCheckingAll) { Update-SelectionInfo } })
$listView.Add_DoubleClick({ Invoke-Safe { $id = Get-SelectedTransactionId; if ($id) { Show-ImagePopup $id } } })
$listView.Add_KeyDown({
    param($sender, $e)
    if ($e.Control -and $e.KeyCode -eq [System.Windows.Forms.Keys]::C -and $listView.SelectedItems.Count -gt 0) {
        [System.Windows.Forms.Clipboard]::SetText((@($listView.SelectedItems | ForEach-Object { $_.Text }) -join "`r`n"))
        Set-StatusText "Đã copy Id"
    }
    elseif ($e.KeyCode -eq [System.Windows.Forms.Keys]::Enter) { $e.SuppressKeyPress = $true; $btnViewImage.PerformClick() }
    elseif ($e.KeyCode -eq [System.Windows.Forms.Keys]::Space -and $listView.SelectedItems.Count -gt 1) {
        # Space: tick / bỏ tick cả nhóm dòng đang chọn
        $e.SuppressKeyPress = $true
        $state = -not $listView.SelectedItems[0].Checked
        foreach ($i in $listView.SelectedItems) { $i.Checked = $state }
    }
})
$form.KeyPreview = $true
$form.Add_KeyDown({
    param($sender, $e)
    if ($e.KeyCode -eq [System.Windows.Forms.Keys]::F5) { $e.Handled = $true; $btnRefresh.PerformClick() }
})

$global:IsCheckingAll = $false
$chkAll.Add_Click({
    $global:IsCheckingAll = $true
    $listView.BeginUpdate()
    foreach ($item in $listView.Items) { $item.Checked = $chkAll.Checked }
    $listView.EndUpdate()
    $global:IsCheckingAll = $false
    Update-SelectionInfo
})

$btnSearch.Add_Click({ Invoke-Safe { Load-Transactions 1 $true } })
$btnRefresh.Add_Click({ Invoke-Safe { Refresh-CurrentPage } })
$txtSearch.Add_KeyDown({
    param($sender, $e)
    if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Enter) { $e.SuppressKeyPress = $true; $btnSearch.PerformClick() }
})
foreach ($combo in @($cboLayoutFilter, $cboStatusFilter, $cboDateFilter)) {
    $combo.Add_SelectedIndexChanged({ if (-not $global:IsLoadingFilters) { Invoke-Safe { Load-Transactions 1 $true } } })
}
$btnPrevious.Add_Click({ Invoke-Safe { Load-Transactions ($global:CurrentPage - 1) $false } })
$btnNext.Add_Click({ Invoke-Safe { Load-Transactions ($global:CurrentPage + 1) $false } })
$btnGoPage.Add_Click({ Invoke-Safe { Load-Transactions ([int]$numPage.Value) $false } })
$form.Add_Shown({ $split.SplitterDistance = [int]($split.Height * 0.6) })
$form.Add_FormClosing({
    param($sender, $e)
    if ($global:BatchRunning) {
        $answer = [System.Windows.Forms.MessageBox]::Show("Đang chạy hàng loạt. Dừng và thoát?", "Thoát", 'YesNo', 'Warning')
        if ($answer -ne 'Yes') { $e.Cancel = $true; return }
        $global:CancelBatch = $true
    }
    Save-Settings
})

if (Show-LoginForm) {
    Open-SQLiteConnection
    $global:IsLoadingFilters = $true
    Load-LayoutFilter
    $global:IsLoadingFilters = $false
    Load-Transactions 1 $true
    Write-UiLog "Mở tool. BE: $($txtBeUrl.Text)  DB: $global:DbPath"
    foreach ($line in (Get-ApiUrlWarning)) { Write-UiLog $line }
    [void]$form.ShowDialog()
    Close-SQLiteConnection
}
else {
    [System.Windows.Forms.MessageBox]::Show("You exited or entered the wrong password!", "Exit") | Out-Null
}
