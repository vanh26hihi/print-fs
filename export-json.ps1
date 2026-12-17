Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# Load SQLite DLL manually from local file
$sqliteDllPath = "D:\Work\PhotoBooth\Data\System.Data.SQLite.dll"
if (-not (Test-Path $sqliteDllPath)) {
    try {
        Invoke-WebRequest -Uri "https://github.com/trankien27/print-fs/raw/refs/heads/main/System.Data.SQLite.dll" `
            -OutFile $sqliteDllPath -UseBasicParsing
    } catch {
        [System.Windows.Forms.MessageBox]::Show("Cannot download SQLite DLL. Check internet connection or update URL.", "DLL Load Error")
        exit
    }
}
Add-Type -Path $sqliteDllPath

if (![System.Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') {
    Start-Process powershell.exe "-STA -WindowStyle Normal -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    exit
}

# SQLite Connection
$global:DbPath = "D:\Work\PhotoBooth\Data\Funstudio.db"
$connectionString = "Data Source=$global:DbPath;Version=3;"
$global:SQLiteConnection = New-Object -TypeName System.Data.SQLite.SQLiteConnection -ArgumentList $connectionString

function Open-SQLiteConnection {
    try {
        $global:SQLiteConnection.Open()
    } catch {
        $msg = "Cannot connect to database: $global:DbPath`nError: $($_.Exception.Message)"
        [System.Windows.Forms.MessageBox]::Show($msg, "Database Error")
        throw
    }
}

function Close-SQLiteConnection {
    if ($global:SQLiteConnection.State -eq 'Open') {
        $global:SQLiteConnection.Close()
    }
}

function Show-LoginForm {
    $correctPasswords = @("funstud!o", "kien", "quoc", "vanh")

    $loginForm = New-Object System.Windows.Forms.Form
    $loginForm.Text = "Login"
    $loginForm.Size = New-Object System.Drawing.Size(400, 220)
    $loginForm.StartPosition = "CenterScreen"
    $loginForm.TopMost = $true
    $loginForm.Font = New-Object System.Drawing.Font("Segoe UI", 12, [System.Drawing.FontStyle]::Regular)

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
        if ($correctPasswords -contains $textbox.Text) {
            $loginForm.Tag = $true
            $loginForm.Close()
        } else {
            [System.Windows.Forms.MessageBox]::Show("Wrong password!", "Error")
            $textbox.Clear()
        }
    })

    $cancelButton.Add_Click({
        $loginForm.Tag = $false
        $loginForm.Close()
    })

    $loginForm.AcceptButton = $okButton
    $loginForm.CancelButton = $cancelButton

    [void]$loginForm.ShowDialog()
    return $loginForm.Tag -eq $true
}

function Write-ApiLog {
    param(
        [string]$message
    )

    try {
        $logDir = "D:\Work\PhotoBooth\Logs"
        if (-not (Test-Path $logDir)) {
            New-Item -ItemType Directory -Path $logDir -Force | Out-Null
        }

        $logPath = Join-Path $logDir "process-api.log"
        $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $message"
        Add-Content -Path $logPath -Value $line -Encoding UTF8
    } catch {
    }
}

function Show-WaitForm {
    param(
        [string]$text
    )

    # The API call blocks the UI thread, so show a small window before sending
    $waitForm = New-Object System.Windows.Forms.Form
    $waitForm.Text = "Please wait"
    $waitForm.Size = New-Object System.Drawing.Size(460, 150)
    $waitForm.StartPosition = "CenterScreen"
    $waitForm.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $waitForm.ControlBox = $false
    $waitForm.TopMost = $true
    $waitForm.ShowInTaskbar = $false
    $waitForm.Font = New-Object System.Drawing.Font("Segoe UI", 11)

    $lblWait = New-Object System.Windows.Forms.Label
    $lblWait.Text = $text
    $lblWait.Dock = [System.Windows.Forms.DockStyle]::Fill
    $lblWait.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $waitForm.Controls.Add($lblWait)

    $waitForm.Show()
    $waitForm.Refresh()
    [System.Windows.Forms.Cursor]::Current = [System.Windows.Forms.Cursors]::WaitCursor
    [System.Windows.Forms.Application]::DoEvents()
    return $waitForm
}

function Close-WaitForm {
    param(
        $waitForm
    )

    [System.Windows.Forms.Cursor]::Current = [System.Windows.Forms.Cursors]::Default
    if ($null -ne $waitForm) {
        $waitForm.Close()
        $waitForm.Dispose()
    }
}

function Send-ToPrintAPI {
    param (
        [string]$transactionId,
        [string]$layoutId,
        [int]$numberOfImage = 1,
        [string]$apiUrl = "http://localhost:8088/api/print/printimage"
    )

    try {
        # Same body as BE FunStudioUpdate PrintingForm: 2x6 layouts (1, 12, 13, 14) send numberOfImage / 2
        $layoutNumber = [int]$layoutId
        $is2x6 = @(1, 12, 13, 14) -contains $layoutNumber
        if ($is2x6 -and $numberOfImage -eq 1) {
            [System.Windows.Forms.MessageBox]::Show("Khung 2x6 toi thieu phai in 2 anh", "Error") | Out-Null
            return
        }
        if ($is2x6 -and ($numberOfImage % 2) -ne 0) {
            [System.Windows.Forms.MessageBox]::Show("Khung 2x6 chi in so anh chan", "Error") | Out-Null
            return
        }
        $sendNumber = if ($is2x6) { [int]($numberOfImage / 2) } else { $numberOfImage }
        $json = "{""transactionId"":""$transactionId"",""layoutId"":$layoutNumber,""themeDetailId"":1,""filterId"":1,""AmountLoaded"":0,""numberOfImage"":$sendNumber,""index"":0}"
        $waitForm = Show-WaitForm -text "Sending to printer...`r`nPlease wait."
        try {
            $null = Invoke-RestMethod -Uri $apiUrl -Method POST -Body $json -ContentType "application/json"
        } finally {
            Close-WaitForm -waitForm $waitForm
        }
        [System.Windows.Forms.MessageBox]::Show("Print successfully!", "Success")
    } catch {
        [System.Windows.Forms.MessageBox]::Show("Send error: $($_.Exception.Message)", "Error")
    }
}

# =========================
# Print an outside image (2x6 / 4x6) through BE (api/print/printimage)
# BE only prints {FolderImage}/{transactionId}/{transactionId}_QR.png (strip 2 of a 2x6 sheet: {id}_2_QR.png)
# and picks paper + printer from the layout (FrameId 1 = 2x6 cut in 2, FrameId 2 = 4x6, Code = portrait / landscape).
# So the tool draws the image to the layout size, saves it as ext-print-{time}\ext-print-{time}_QR.png
# (no DB row, BE print does not touch the DB) and sends that id.
# =========================
$global:ExtPrintRoot = "D:\Work\PhotoBooth\Image"

function Get-PrintLayouts {
    param([int]$frameId)

    $layouts = @()
    $cmd = $global:SQLiteConnection.CreateCommand()
    $cmd.CommandText = "SELECT Id, IFNULL(Code, '') AS Code, IFNULL(Width, 0) AS Width, IFNULL(Height, 0) AS Height FROM Layouts WHERE FrameId = @frameId ORDER BY Code, Id"
    $cmd.Parameters.Add((New-Object System.Data.SQLite.SQLiteParameter("@frameId", $frameId))) | Out-Null
    $reader = $cmd.ExecuteReader()
    while ($reader.Read()) {
        $layouts += [pscustomobject]@{
            Id = [int64]$reader["Id"]
            Code = [string]$reader["Code"]
            Width = [int]$reader["Width"]
            Height = [int]$reader["Height"]
        }
    }
    $reader.Close()
    return $layouts
}

function Get-ImageFromFileUnlocked {
    param([string]$path)

    $bytes = [System.IO.File]::ReadAllBytes($path)
    $stream = New-Object System.IO.MemoryStream(, $bytes)
    $img = [System.Drawing.Image]::FromStream($stream)
    $bitmap = New-Object System.Drawing.Bitmap($img)
    $img.Dispose()
    $stream.Dispose()
    return $bitmap
}

# Size of the print file for a layout; layouts without size: 300 dpi 2x6 / 4x6
function Get-ExtPrintCanvasSize {
    param($layout, [bool]$is2x6, [bool]$landscape)

    if ($null -ne $layout -and $layout.Width -gt 0 -and $layout.Height -gt 0) {
        return @($layout.Width, $layout.Height)
    }
    if ($is2x6) {
        if ($landscape) { return @(1800, 600) } else { return @(600, 1800) }
    }
    if ($landscape) { return @(1800, 1200) } else { return @(1200, 1800) }
}

# Draw the photo on a canvas of the print size: crop to fill, or fit with white border; rotate 90 when the
# photo and the canvas have different orientations (autoRotate).
function New-ExtPrintBitmap {
    param(
        $source,
        [int]$width,
        [int]$height,
        [bool]$crop,
        [bool]$autoRotate,
        [double]$zoom = 1.0
    )

    # zoom > 1: enlarge around the center and cut the edges (removes white / thin borders of the photo)
    # zoom < 1: shrink the whole result to the center with a white margin (safe margin when the printer cuts edges)
    $shrink = 1.0
    if ($zoom -lt 1.0) { $shrink = [Math]::Max(0.5, $zoom); $zoom = 1.0 }
    $photo = New-Object System.Drawing.Bitmap($source)
    if ($autoRotate -and (($photo.Width -gt $photo.Height) -ne ($width -gt $height)) -and $photo.Width -ne $photo.Height) {
        $photo.RotateFlip([System.Drawing.RotateFlipType]::Rotate90FlipNone)
    }

    $canvas = New-Object System.Drawing.Bitmap($width, $height)
    $canvas.SetResolution(300, 300)
    $g = [System.Drawing.Graphics]::FromImage($canvas)
    $g.Clear([System.Drawing.Color]::White)
    $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality

    $dstRatio = $width / [double]$height
    $srcRatio = $photo.Width / [double]$photo.Height
    if ($crop) {
        if ($srcRatio -gt $dstRatio) {
            $srcH = $photo.Height; $srcW = $srcH * $dstRatio
        } else {
            $srcW = $photo.Width; $srcH = $srcW / $dstRatio
        }
        $srcW = $srcW / $zoom; $srcH = $srcH / $zoom
        $srcRect = New-Object System.Drawing.RectangleF((($photo.Width - $srcW) / 2), (($photo.Height - $srcH) / 2), $srcW, $srcH)
        $dstRect = New-Object System.Drawing.RectangleF(0, 0, $width, $height)
    } else {
        if ($srcRatio -gt $dstRatio) {
            $dstW = $width; $dstH = $width / $srcRatio
        } else {
            $dstH = $height; $dstW = $height * $srcRatio
        }
        $dstW = $dstW * $zoom; $dstH = $dstH * $zoom
        $srcRect = New-Object System.Drawing.RectangleF(0, 0, $photo.Width, $photo.Height)
        $dstRect = New-Object System.Drawing.RectangleF((($width - $dstW) / 2), (($height - $dstH) / 2), $dstW, $dstH)
    }
    if ($shrink -lt 1.0) {
        $sw = $dstRect.Width * $shrink; $sh = $dstRect.Height * $shrink
        $dstRect = New-Object System.Drawing.RectangleF(($dstRect.X + ($dstRect.Width - $sw) / 2), ($dstRect.Y + ($dstRect.Height - $sh) / 2), $sw, $sh)
    }
    # TileFlipXY: no light half-pixel line at the edges when scaling (bicubic samples outside the photo otherwise)
    $attributes = New-Object System.Drawing.Imaging.ImageAttributes
    $attributes.SetWrapMode([System.Drawing.Drawing2D.WrapMode]::TileFlipXY)
    $dst = New-Object System.Drawing.Rectangle([int][Math]::Round($dstRect.X), [int][Math]::Round($dstRect.Y), [int][Math]::Round($dstRect.Width), [int][Math]::Round($dstRect.Height))
    $g.DrawImage($photo, $dst, [float]$srcRect.X, [float]$srcRect.Y, [float]$srcRect.Width, [float]$srcRect.Height, [System.Drawing.GraphicsUnit]::Pixel, $attributes)
    $attributes.Dispose()
    $g.Dispose()
    $photo.Dispose()
    return $canvas
}

# Remove ext-print folders older than 3 days (only the ones this tool created)
function Clear-OldExtPrints {
    try {
        Get-ChildItem -Path $global:ExtPrintRoot -Directory -Filter "ext-print-*" -ErrorAction Stop |
            Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-3) } |
            ForEach-Object { Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }
    } catch {
    }
}

function Show-ExternalPrintDialog {
    param([int]$defaultCopies = 1)

    $imageExt = @(".jpg", ".jpeg", ".png", ".bmp", ".gif", ".tif", ".tiff")
    $state = @{
        Slots = @($null, $null)     # @{ Path; Image } for left (or 4x6) and right strip
        Layouts = @()
        Updating = $false
    }

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = "In anh ngoai 2x6 / 4x6 qua BE"
    $dlg.Size = New-Object System.Drawing.Size(1000, 700)
    $dlg.StartPosition = "CenterParent"
    $dlg.Font = New-Object System.Drawing.Font("Segoe UI", 10)
    $dlg.FormBorderStyle = "FixedDialog"
    $dlg.MaximizeBox = $false
    $dlg.ShowInTaskbar = $false
    $dlg.KeyPreview = $true
    $dlg.AllowDrop = $true

    $preview = New-Object System.Windows.Forms.PictureBox
    $preview.Location = New-Object System.Drawing.Point(15, 15)
    $preview.Size = New-Object System.Drawing.Size(400, 590)
    $preview.SizeMode = [System.Windows.Forms.PictureBoxSizeMode]::Zoom
    $preview.BackColor = [System.Drawing.Color]::FromArgb(210, 210, 210)
    $preview.BorderStyle = "FixedSingle"
    $preview.AllowDrop = $true
    $dlg.Controls.Add($preview)

    $lblPreview = New-Object System.Windows.Forms.Label
    $lblPreview.Location = New-Object System.Drawing.Point(15, 610)
    $lblPreview.Size = New-Object System.Drawing.Size(400, 40)
    $lblPreview.ForeColor = [System.Drawing.Color]::DimGray
    $dlg.Controls.Add($lblPreview)

    $x = 435
    $lblSize = New-Object System.Windows.Forms.Label
    $lblSize.Text = "Kho in:"
    $lblSize.Location = New-Object System.Drawing.Point($x, 18)
    $lblSize.AutoSize = $true
    $dlg.Controls.Add($lblSize)

    # Each radio group in its own panel (radios with the same parent are one group)
    $pnlSize = New-Object System.Windows.Forms.Panel
    $pnlSize.Location = New-Object System.Drawing.Point(($x + 70), 13)
    $pnlSize.Size = New-Object System.Drawing.Size(380, 30)
    $dlg.Controls.Add($pnlSize)

    $rb2x6 = New-Object System.Windows.Forms.RadioButton
    $rb2x6.Text = "2x6 (2 dai / to, cat doi)"
    $rb2x6.Location = New-Object System.Drawing.Point(0, 2)
    $rb2x6.Size = New-Object System.Drawing.Size(210, 26)
    $pnlSize.Controls.Add($rb2x6)

    $rb4x6 = New-Object System.Windows.Forms.RadioButton
    $rb4x6.Text = "4x6"
    $rb4x6.Location = New-Object System.Drawing.Point(220, 2)
    $rb4x6.Size = New-Object System.Drawing.Size(80, 26)
    $pnlSize.Controls.Add($rb4x6)

    # Drop zones: slot 0 = photo (4x6) / left strip (2x6), slot 1 = right strip (2x6)
    $zones = @()
    $zoneButtons = @()
    for ($s = 0; $s -lt 2; $s++) {
        $zone = New-Object System.Windows.Forms.Label
        $zone.Location = New-Object System.Drawing.Point($x, (55 + 95 * $s))
        $zone.Size = New-Object System.Drawing.Size(390, 85)
        $zone.BorderStyle = "FixedSingle"
        $zone.BackColor = [System.Drawing.Color]::FromArgb(245, 248, 255)
        $zone.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
        $zone.AllowDrop = $true
        $zone.Tag = $s
        $zone.Cursor = [System.Windows.Forms.Cursors]::Hand
        $dlg.Controls.Add($zone)
        $zones += $zone

        $btnPick = New-Object System.Windows.Forms.Button
        $btnPick.Text = "Chon anh..."
        $btnPick.Location = New-Object System.Drawing.Point(($x + 400), (55 + 95 * $s))
        $btnPick.Size = New-Object System.Drawing.Size(130, 40)
        $btnPick.Tag = $s
        $dlg.Controls.Add($btnPick)

        $btnClear = New-Object System.Windows.Forms.Button
        $btnClear.Text = "Bo anh"
        $btnClear.Location = New-Object System.Drawing.Point(($x + 400), (100 + 95 * $s))
        $btnClear.Size = New-Object System.Drawing.Size(130, 40)
        $btnClear.Tag = $s
        $dlg.Controls.Add($btnClear)
        $zoneButtons += ,@($btnPick, $btnClear)
    }

    $lblLayout = New-Object System.Windows.Forms.Label
    $lblLayout.Text = "Layout gui cho BE (quyet dinh kho giay, doc / ngang):"
    $lblLayout.Location = New-Object System.Drawing.Point($x, 252)
    $lblLayout.AutoSize = $true
    $dlg.Controls.Add($lblLayout)

    $cboLayout = New-Object System.Windows.Forms.ComboBox
    $cboLayout.DropDownStyle = "DropDownList"
    $cboLayout.Location = New-Object System.Drawing.Point($x, 276)
    $cboLayout.Size = New-Object System.Drawing.Size(530, 28)
    $dlg.Controls.Add($cboLayout)

    $lblFit = New-Object System.Windows.Forms.Label
    $lblFit.Text = "Dat anh:"
    $lblFit.Location = New-Object System.Drawing.Point($x, 322)
    $lblFit.AutoSize = $true
    $dlg.Controls.Add($lblFit)

    $pnlFit = New-Object System.Windows.Forms.Panel
    $pnlFit.Location = New-Object System.Drawing.Point(($x + 70), 317)
    $pnlFit.Size = New-Object System.Drawing.Size(400, 30)
    $dlg.Controls.Add($pnlFit)

    $rbCrop = New-Object System.Windows.Forms.RadioButton
    $rbCrop.Text = "Cat cho vua kho"
    $rbCrop.Location = New-Object System.Drawing.Point(0, 2)
    $rbCrop.Size = New-Object System.Drawing.Size(150, 26)
    $rbCrop.Checked = $true
    $pnlFit.Controls.Add($rbCrop)

    $rbFit = New-Object System.Windows.Forms.RadioButton
    $rbFit.Text = "Giu ca anh (vien trang)"
    $rbFit.Location = New-Object System.Drawing.Point(155, 2)
    $rbFit.Size = New-Object System.Drawing.Size(200, 26)
    $pnlFit.Controls.Add($rbFit)

    $chkRotate = New-Object System.Windows.Forms.CheckBox
    $chkRotate.Text = "Tu xoay anh cho cung chieu layout"
    $chkRotate.Location = New-Object System.Drawing.Point($x, 352)
    $chkRotate.Size = New-Object System.Drawing.Size(270, 26)
    $chkRotate.Checked = $true
    $dlg.Controls.Add($chkRotate)

    $lblZoom = New-Object System.Windows.Forms.Label
    $lblZoom.Text = "Phong to:"
    $lblZoom.Location = New-Object System.Drawing.Point(($x + 285), 355)
    $lblZoom.AutoSize = $true
    $dlg.Controls.Add($lblZoom)

    $numZoom = New-Object System.Windows.Forms.NumericUpDown
    $numZoom.Location = New-Object System.Drawing.Point(($x + 360), 352)
    $numZoom.Size = New-Object System.Drawing.Size(60, 28)
    $numZoom.Minimum = 90
    $numZoom.Maximum = 130
    $numZoom.Increment = 1
    $numZoom.Value = 100
    $dlg.Controls.Add($numZoom)

    $lblZoomPct = New-Object System.Windows.Forms.Label
    $lblZoomPct.Text = "%"
    $lblZoomPct.Location = New-Object System.Drawing.Point(($x + 422), 355)
    $lblZoomPct.AutoSize = $true
    $dlg.Controls.Add($lblZoomPct)

    $toolTipExt = New-Object System.Windows.Forms.ToolTip
    $toolTipExt.SetToolTip($numZoom, "Tren 100%: phong to tu tam, cat mat vien trang / vien mong o mep anh.`nDuoi 100%: thu nho vao giua, chua le trang (khi may in cat lem mep).`nLuu y: BE luon thu them con 97% khi in (khong doi duoc tu tool).")

    $lblCopies = New-Object System.Windows.Forms.Label
    $lblCopies.Text = "So ban in:"
    $lblCopies.Location = New-Object System.Drawing.Point($x, 392)
    $lblCopies.AutoSize = $true
    $dlg.Controls.Add($lblCopies)

    $numCopies = New-Object System.Windows.Forms.NumericUpDown
    $numCopies.Location = New-Object System.Drawing.Point(($x + 90), 389)
    $numCopies.Size = New-Object System.Drawing.Size(70, 28)
    $numCopies.Minimum = 1
    $numCopies.Maximum = 50
    $numCopies.Value = [decimal][Math]::Min(50, [Math]::Max(1, $defaultCopies))
    $dlg.Controls.Add($numCopies)

    $chkMatte = New-Object System.Windows.Forms.CheckBox
    $chkMatte.Text = "In mo (matte, chi may DS-RX1)"
    $chkMatte.Location = New-Object System.Drawing.Point(($x + 190), 390)
    $chkMatte.Size = New-Object System.Drawing.Size(300, 26)
    $dlg.Controls.Add($chkMatte)

    $txtInfo = New-Object System.Windows.Forms.TextBox
    $txtInfo.Location = New-Object System.Drawing.Point($x, 430)
    $txtInfo.Size = New-Object System.Drawing.Size(530, 165)
    $txtInfo.Multiline = $true
    $txtInfo.ReadOnly = $true
    $txtInfo.ScrollBars = "Vertical"
    $txtInfo.TabStop = $false
    $txtInfo.Font = New-Object System.Drawing.Font("Consolas", 9)
    $dlg.Controls.Add($txtInfo)

    $btnSend = New-Object System.Windows.Forms.Button
    $btnSend.Text = "In qua BE"
    $btnSend.Location = New-Object System.Drawing.Point(($x + 250), 608)
    $btnSend.Size = New-Object System.Drawing.Size(140, 40)
    $dlg.Controls.Add($btnSend)

    $btnClose = New-Object System.Windows.Forms.Button
    $btnClose.Text = "Dong"
    $btnClose.Location = New-Object System.Drawing.Point(($x + 400), 608)
    $btnClose.Size = New-Object System.Drawing.Size(130, 40)
    $btnClose.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $dlg.Controls.Add($btnClose)
    $dlg.CancelButton = $btnClose

    function Get-ExtLayout {
        if ($cboLayout.SelectedIndex -ge 0 -and $cboLayout.SelectedIndex -lt $state.Layouts.Count) {
            return $state.Layouts[$cboLayout.SelectedIndex]
        }
        return $null
    }

    function Get-ExtCanvasSize {
        $layout = Get-ExtLayout
        $first = $state.Slots[0]
        $landscape = if ($null -ne $layout -and $layout.Width -gt 0) { $layout.Width -gt $layout.Height } elseif ($null -ne $first) { $first.Image.Width -gt $first.Image.Height } else { $false }
        return Get-ExtPrintCanvasSize -layout $layout -is2x6 $rb2x6.Checked -landscape $landscape
    }

    # Strips / photo that will be printed (right strip empty = same as left)
    function Get-ExtPrintBitmaps {
        $size = Get-ExtCanvasSize
        $result = @()
        $count = if ($rb2x6.Checked) { 2 } else { 1 }
        for ($s = 0; $s -lt $count; $s++) {
            $slot = $state.Slots[$s]
            if ($null -eq $slot) {
                $result += $null
                continue
            }
            $result += New-ExtPrintBitmap -source $slot.Image -width $size[0] -height $size[1] -crop $rbCrop.Checked -autoRotate $chkRotate.Checked -zoom ([double]$numZoom.Value / 100.0)
        }
        return ,$result
    }

    function Update-ExtPreview {
        $old = $preview.Image
        $preview.Image = $null
        if ($null -ne $old) { $old.Dispose() }
        if ($null -eq $state.Slots[0]) {
            $lblPreview.Text = "Chua co anh."
            return
        }

        $bitmaps = Get-ExtPrintBitmaps
        $left = $bitmaps[0]
        if ($rb2x6.Checked) {
            # Sheet like BE: left strip + right strip (or the same strip twice), side by side
            $right = if ($bitmaps.Count -gt 1 -and $null -ne $bitmaps[1]) { $bitmaps[1] } else { $left }
            $vertical = $left.Height -ge $left.Width
            $scale = [Math]::Min(1.0, 900.0 / [Math]::Max($left.Width, $left.Height))
            $w = [int]($left.Width * $scale); $h = [int]($left.Height * $scale)
            $gap = 6
            $sheet = if ($vertical) { New-Object System.Drawing.Bitmap((2 * $w + $gap), $h) } else { New-Object System.Drawing.Bitmap($w, (2 * $h + $gap)) }
            $g = [System.Drawing.Graphics]::FromImage($sheet)
            $g.Clear([System.Drawing.Color]::FromArgb(120, 120, 120))
            $g.DrawImage($left, 0, 0, $w, $h)
            if ($vertical) { $g.DrawImage($right, ($w + $gap), 0, $w, $h) } else { $g.DrawImage($right, 0, ($h + $gap), $w, $h) }
            $g.Dispose()
            $preview.Image = $sheet
            $lblPreview.Text = "To 2x6: dai trai + dai phai, cat doi o giua. File $($left.Width)x$($left.Height) moi dai."
        } else {
            $scale = [Math]::Min(1.0, 1000.0 / [Math]::Max($left.Width, $left.Height))
            $preview.Image = New-Object System.Drawing.Bitmap($left, [int]($left.Width * $scale), [int]($left.Height * $scale))
            $lblPreview.Text = "To 4x6. File $($left.Width)x$($left.Height)."
        }
        foreach ($b in $bitmaps) { if ($null -ne $b) { $b.Dispose() } }
    }

    function Get-ExtRequest {
        param([string]$printId)

        $layout = Get-ExtLayout
        $body = [ordered]@{
            transactionId = $printId
            layoutId = if ($null -ne $layout) { $layout.Id } else { $null }
            numberOfImage = [int]$numCopies.Value
            outputIndex = 1
            isPrintingMatte = [bool]$chkMatte.Checked
            isSelfBooth = $false
        }
        if ($rb2x6.Checked -and $null -ne $state.Slots[1]) {
            $body.pairOutputIndex = 2
        }
        return $body
    }

    function Update-ExtInfo {
        for ($s = 0; $s -lt 2; $s++) {
            $slot = $state.Slots[$s]
            $title = if ($s -eq 0) { if ($rb2x6.Checked) { "Dai trai" } else { "Anh in" } } else { "Dai phai (de trong = giong dai trai)" }
            $zones[$s].Text = if ($null -eq $slot) { "$title`r`nTha anh vao day, bam de chon, hoac Ctrl+V" } else { "$title`r`n$([IO.Path]::GetFileName($slot.Path)) ($($slot.Image.Width)x$($slot.Image.Height))" }
            $zones[$s].BackColor = if ($null -eq $slot) { [System.Drawing.Color]::FromArgb(245, 248, 255) } else { [System.Drawing.Color]::FromArgb(225, 245, 228) }
        }
        $show2 = $rb2x6.Checked
        $zones[1].Visible = $show2
        $zoneButtons[1][0].Visible = $show2
        $zoneButtons[1][1].Visible = $show2

        $layout = Get-ExtLayout
        $size = Get-ExtCanvasSize
        $lines = @()
        $lines += "Kho      : $(if ($rb2x6.Checked) { '2x6' } else { '4x6' })"
        $lines += "Layout   : $(if ($null -ne $layout) { "$($layout.Code) (id $($layout.Id))" } else { 'CHUA CO layout cho kho nay trong DB' })"
        $lines += "Phong to : $([int]$numZoom.Value)%$(if ($numZoom.Value -gt 100) { ' (mep anh bi cat bot)' } elseif ($numZoom.Value -lt 100) { ' (thu nho, chua le trang)' })"
        $lines += "Luu y    : BE luon ve anh vao khung 97% to giay (4x6 doc, 2x6), tool khong doi duoc"
        $lines += "File in  : $($size[0])x$($size[1]) -> $global:ExtPrintRoot\ext-print-<gio>\ext-print-<gio>_QR.png"
        $lines += ""
        $lines += "POST http://localhost:8088/api/print/printimage"
        $lines += ((Get-ExtRequest -printId "ext-print-<gio>") | ConvertTo-Json -Depth 5)
        $txtInfo.Text = $lines -join "`r`n"
        $btnSend.Enabled = ($null -ne $state.Slots[0] -and $null -ne $layout)
    }

    function Update-ExtLayouts {
        $frameId = if ($rb2x6.Checked) { 1 } else { 2 }
        $first = $state.Slots[0]
        $landscape = if ($null -ne $first) { $first.Image.Width -gt $first.Image.Height } else { $false }
        $keepId = if ($null -ne (Get-ExtLayout)) { (Get-ExtLayout).Id } else { -1 }
        # Same orientation as the photo first (no rotation needed), then the usual codes
        $state.Layouts = @(Get-PrintLayouts -frameId $frameId | Sort-Object `
            @{ Expression = { if ($_.Width -gt 0 -and (($_.Width -gt $_.Height) -eq $landscape)) { 0 } else { 1 } } },
            Code, Id)
        $state.Updating = $true
        $cboLayout.Items.Clear()
        $select = 0
        for ($i = 0; $i -lt $state.Layouts.Count; $i++) {
            $l = $state.Layouts[$i]
            $orient = if ($l.Width -gt $l.Height) { "ngang" } elseif ($l.Width -gt 0) { "doc" } else { "?" }
            [void]$cboLayout.Items.Add("$($l.Code) - id $($l.Id) - $($l.Width)x$($l.Height) $orient")
            if ($l.Id -eq $keepId) { $select = $i }
        }
        if ($cboLayout.Items.Count -gt 0) { $cboLayout.SelectedIndex = $select }
        $state.Updating = $false
        Update-ExtInfo
        Update-ExtPreview
    }

    function Set-ExtSlot {
        param([int]$slot, [string]$path, $image)

        $old = $state.Slots[$slot]
        if ($null -ne $old -and $null -ne $old.Image) { $old.Image.Dispose() }
        if ($null -eq $image) {
            $state.Slots[$slot] = $null
        } else {
            $state.Slots[$slot] = @{ Path = $path; Image = $image }
        }
    }

    # Files from a drop / the clipboard: first goes to the target slot, the next one to the right strip (2x6)
    function Add-ExtFiles {
        param([string[]]$paths, [int]$target)

        $files = @($paths | Where-Object { $imageExt -contains ([IO.Path]::GetExtension($_).ToLower()) })
        if ($files.Count -eq 0) {
            [System.Windows.Forms.MessageBox]::Show("Chi nhan file anh (jpg, png, bmp...).", "In anh ngoai") | Out-Null
            return
        }
        $slot = $target
        $hadPhoto = $null -ne $state.Slots[0]
        foreach ($file in $files) {
            if ($slot -gt 1 -or ($slot -eq 1 -and -not $rb2x6.Checked)) { break }
            try {
                Set-ExtSlot -slot $slot -path $file -image (Get-ImageFromFileUnlocked -path $file)
            } catch {
                [System.Windows.Forms.MessageBox]::Show("Khong doc duoc anh:`n$file`n$($_.Exception.Message)", "In anh ngoai") | Out-Null
                return
            }
            $slot++
        }
        if (-not $hadPhoto -or $target -eq 0) { Update-ExtLayouts } else { Update-ExtInfo; Update-ExtPreview }
    }

    function Select-ExtFile {
        param([int]$slot)

        $ofd = New-Object System.Windows.Forms.OpenFileDialog
        $ofd.Title = "Chon anh de in"
        $ofd.Filter = "Anh (*.jpg;*.jpeg;*.png;*.bmp;*.gif;*.tif;*.tiff)|*.jpg;*.jpeg;*.png;*.bmp;*.gif;*.tif;*.tiff|Tat ca (*.*)|*.*"
        $ofd.Multiselect = $true
        if ($ofd.ShowDialog($dlg) -eq [System.Windows.Forms.DialogResult]::OK) {
            Add-ExtFiles -paths $ofd.FileNames -target $slot
        }
        $ofd.Dispose()
    }

    # Drag & drop (the dialog, the preview and both zones)
    $dragEnter = {
        param($sender, $e)
        if ($e.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) {
            $e.Effect = [System.Windows.Forms.DragDropEffects]::Copy
        } else {
            $e.Effect = [System.Windows.Forms.DragDropEffects]::None
        }
    }
    $dragDrop = {
        param($sender, $e)
        $paths = [string[]]$e.Data.GetData([System.Windows.Forms.DataFormats]::FileDrop)
        $target = if ($sender -is [System.Windows.Forms.Label] -and $null -ne $sender.Tag) { [int]$sender.Tag } elseif ($rb2x6.Checked -and $null -ne $state.Slots[0] -and $null -eq $state.Slots[1] -and @($paths).Count -eq 1) { 1 } else { 0 }
        Add-ExtFiles -paths $paths -target $target
    }
    foreach ($control in @($dlg, $preview) + $zones) {
        $control.Add_DragEnter($dragEnter)
        $control.Add_DragDrop($dragDrop)
    }
    foreach ($zone in $zones) {
        $zone.Add_Click({ Select-ExtFile -slot ([int]$this.Tag) })
    }
    foreach ($pair in $zoneButtons) {
        $pair[0].Add_Click({ Select-ExtFile -slot ([int]$this.Tag) })
        $pair[1].Add_Click({
            $s = [int]$this.Tag
            Set-ExtSlot -slot $s -path $null -image $null
            if ($s -eq 0 -and $null -ne $state.Slots[1]) {
                # Right strip becomes the photo
                $state.Slots[0] = $state.Slots[1]
                $state.Slots[1] = $null
            }
            Update-ExtInfo
            Update-ExtPreview
        })
    }

    # Ctrl+V: image files copied in Explorer, or an image copied from another app
    $dlg.Add_KeyDown({
        param($sender, $e)
        if ($e.Control -and $e.KeyCode -eq [System.Windows.Forms.Keys]::V) {
            $e.SuppressKeyPress = $true
            $target = if ($rb2x6.Checked -and $null -ne $state.Slots[0] -and $null -eq $state.Slots[1]) { 1 } else { 0 }
            if ([System.Windows.Forms.Clipboard]::ContainsFileDropList()) {
                Add-ExtFiles -paths ([string[]]@([System.Windows.Forms.Clipboard]::GetFileDropList())) -target $target
            } elseif ([System.Windows.Forms.Clipboard]::ContainsImage()) {
                $clip = [System.Windows.Forms.Clipboard]::GetImage()
                Set-ExtSlot -slot $target -path "clipboard.png" -image (New-Object System.Drawing.Bitmap($clip))
                $clip.Dispose()
                if ($target -eq 0) { Update-ExtLayouts } else { Update-ExtInfo; Update-ExtPreview }
            }
        }
    })

    $rb2x6.Add_CheckedChanged({ if ($rb2x6.Checked) { Update-ExtLayouts } })
    $rb4x6.Add_CheckedChanged({ if ($rb4x6.Checked) { Update-ExtLayouts } })
    $cboLayout.Add_SelectedIndexChanged({ if (-not $state.Updating) { Update-ExtInfo; Update-ExtPreview } })
    $rbCrop.Add_CheckedChanged({ if ($rbCrop.Checked) { Update-ExtPreview } })
    $rbFit.Add_CheckedChanged({ if ($rbFit.Checked) { Update-ExtPreview } })
    $chkRotate.Add_CheckedChanged({ Update-ExtPreview })
    $numZoom.Add_ValueChanged({ Update-ExtPreview; Update-ExtInfo })
    $numCopies.Add_ValueChanged({ Update-ExtInfo })
    $chkMatte.Add_CheckedChanged({ Update-ExtInfo })

    $btnSend.Add_Click({
        $layout = Get-ExtLayout
        if ($null -eq $state.Slots[0] -or $null -eq $layout) { return }
        $size = if ($rb2x6.Checked) { "2x6" } else { "4x6" }
        $answer = [System.Windows.Forms.MessageBox]::Show("In $([int]$numCopies.Value) ban kho ${size}?`n`nLayout: $($layout.Code) (id $($layout.Id))", "In anh ngoai", "YesNo", "Question")
        if ($answer -ne "Yes") { return }

        # Save the print files where BE looks for them
        $printId = "ext-print-" + (Get-Date -Format "yyyyMMdd-HHmmss-fff")
        $folder = Join-Path $global:ExtPrintRoot $printId
        try {
            Clear-OldExtPrints
            New-Item -ItemType Directory -Path $folder -Force | Out-Null
            $bitmaps = Get-ExtPrintBitmaps
            $bitmaps[0].Save((Join-Path $folder "${printId}_QR.png"), [System.Drawing.Imaging.ImageFormat]::Png)
            if ($bitmaps.Count -gt 1 -and $null -ne $bitmaps[1]) {
                $bitmaps[1].Save((Join-Path $folder "${printId}_2_QR.png"), [System.Drawing.Imaging.ImageFormat]::Png)
            }
            foreach ($b in $bitmaps) { if ($null -ne $b) { $b.Dispose() } }
        } catch {
            [System.Windows.Forms.MessageBox]::Show("Khong luu duoc file in vao $folder`n$($_.Exception.Message)", "In anh ngoai") | Out-Null
            return
        }

        $body = Get-ExtRequest -printId $printId
        $json = $body | ConvertTo-Json -Depth 5
        $apiUrl = "http://localhost:8088/api/print/printimage"
        Write-ApiLog "ExtPrint REQUEST_URL=$apiUrl"
        Write-ApiLog "ExtPrint REQUEST_BODY=$json"
        $waitForm = Show-WaitForm -text "Dang gui lenh in $size...`r`nVui long cho."
        $ok = $false
        try {
            $response = Invoke-WebRequest -Uri $apiUrl -Method POST -Body $json -ContentType "application/json" -UseBasicParsing
            $code = [int]$response.StatusCode
            $resBody = $response.Content
            $ok = $true
        } catch {
            $code = "Unknown"
            $resBody = $_.Exception.Message
            try {
                if ($null -ne $_.Exception.Response) {
                    $code = [int]$_.Exception.Response.StatusCode
                    $reader = New-Object System.IO.StreamReader($_.Exception.Response.GetResponseStream())
                    $text = $reader.ReadToEnd(); $reader.Close()
                    if ($text) { $resBody = $text }
                }
            } catch {
            }
        } finally {
            Close-WaitForm -waitForm $waitForm
        }
        Write-ApiLog "ExtPrint RESPONSE_CODE=$code"
        Write-ApiLog "ExtPrint RESPONSE_BODY=$resBody"
        $txtInfo.Text = "===== DA GUI =====`r`nFile: $folder`r`nPOST $apiUrl`r`n$json`r`n`r`n===== RESPONSE $code =====`r`n$resBody"
        $txtJson.Text = "===== ExtPrint REQUEST =====`r`n$apiUrl`r`n$json`r`n`r`n===== RESPONSE $code =====`r`n$resBody"
        if ($ok) {
            [System.Windows.Forms.MessageBox]::Show("Da gui lenh in $size.`nResponse: $code", "In anh ngoai") | Out-Null
        } else {
            # PrintApi (8066) error detail is not passed back by 8088, see the BE log
            [System.Windows.Forms.MessageBox]::Show("In loi ($code):`n$resBody`n`nXem them log BE / log PrintApi.", "In anh ngoai") | Out-Null
        }
    })

    $rb4x6.Checked = $true
    [void]$dlg.ShowDialog($form)

    for ($s = 0; $s -lt 2; $s++) { Set-ExtSlot -slot $s -path $null -image $null }
    if ($null -ne $preview.Image) { $preview.Image.Dispose() }
    $dlg.Dispose()
}

# =========================
# Chinh vi tri QR + Ngay cua layout (LayoutQRs, LayoutDates)
# Chi doc DB, khong ghi. Ve giong FileController: QR ve vao dung khung (X, Y, W, H), dai trang cao 25px duoi QR,
# ngay "dd/MM/yyyy" Arial Bold dat goc tren-trai tai (X, Y). Chinh xong copy SQL de dien vao DB may test / server.
# =========================

# Panel nhan duoc focus + phim mui ten (Panel thuong khong nhan), ve khong nhay
if (-not ("FsQrCanvas" -as [type])) {
    Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -WarningAction SilentlyContinue -TypeDefinition @"
using System.Windows.Forms;
public class FsQrCanvas : Panel {
    public FsQrCanvas() {
        SetStyle(ControlStyles.Selectable | ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        TabStop = true;
    }
    protected override bool IsInputKey(Keys keyData) {
        Keys k = keyData & Keys.KeyCode;
        if (k == Keys.Left || k == Keys.Right || k == Keys.Up || k == Keys.Down || k == Keys.Tab) return true;
        return base.IsInputKey(keyData);
    }
    protected override void OnMouseDown(MouseEventArgs e) { Focus(); base.OnMouseDown(e); }
}
"@
}

# Font ngay giong switch(layoutId) trong FileController
function Get-LayoutDateFontSize {
    param([int64]$layoutId)
    if (@(24, 25, 26, 36, 49, 50, 51, 53, 54, 55, 56) -contains $layoutId) { return 20 }
    if ($layoutId -eq 41) { return 50 }
    return 25
}

# QR mau 49 o (41 + vien trang 4 o moi ben) giong link tai anh that, de nhin duoc do day / do net
function New-SampleQrBitmap {
    $module = 10
    $n = 41
    $bmp = New-Object System.Drawing.Bitmap((49 * $module), (49 * $module))
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.Clear([System.Drawing.Color]::White)
    $rnd = New-Object System.Random(7)
    $on = New-Object 'bool[,]' $n, $n
    for ($y = 0; $y -lt $n; $y++) { for ($x = 0; $x -lt $n; $x++) { $on[$x, $y] = ($rnd.Next(2) -eq 1) } }
    foreach ($f in @(@(0, 0), @(($n - 7), 0), @(0, ($n - 7)))) {
        for ($y = -1; $y -lt 8; $y++) {
            for ($x = -1; $x -lt 8; $x++) {
                $px = $f[0] + $x; $py = $f[1] + $y
                if ($px -lt 0 -or $py -lt 0 -or $px -ge $n -or $py -ge $n) { continue }
                $inside = ($x -ge 0 -and $x -lt 7 -and $y -ge 0 -and $y -lt 7)
                $ring = ($x -eq 0 -or $x -eq 6 -or $y -eq 0 -or $y -eq 6)
                $core = ($x -ge 2 -and $x -le 4 -and $y -ge 2 -and $y -le 4)
                $on[$px, $py] = ($inside -and ($ring -or $core))
            }
        }
    }
    $black = [System.Drawing.Brushes]::Black
    for ($y = 0; $y -lt $n; $y++) {
        for ($x = 0; $x -lt $n; $x++) {
            if ($on[$x, $y]) { $g.FillRectangle($black, (($x + 4) * $module), (($y + 4) * $module), $module, $module) }
        }
    }
    $g.Dispose()
    return $bmp
}

function Get-QrDateLayouts {
    $layouts = @()
    $cmd = $global:SQLiteConnection.CreateCommand()
    $cmd.CommandText = @"
SELECT l.Id, IFNULL(l.Code, '') AS Code, IFNULL(l.Name, '') AS Name, IFNULL(l.Width, 0) AS Width, IFNULL(l.Height, 0) AS Height,
       (SELECT COUNT(*) FROM LayoutThemes t WHERE t.LayoutId = l.Id) AS ThemeCount,
       (SELECT COUNT(*) FROM LayoutQRs q WHERE q.LayoutId = l.Id) AS QrCount,
       (SELECT COUNT(*) FROM LayoutDates d WHERE d.LayoutId = l.Id) AS DateCount
FROM Layouts l
ORDER BY l.Id
"@
    $reader = $cmd.ExecuteReader()
    while ($reader.Read()) {
        $layouts += [pscustomobject]@{
            Id = [int64]$reader["Id"]
            Code = [string]$reader["Code"]
            Name = [string]$reader["Name"]
            Width = [int]$reader["Width"]
            Height = [int]$reader["Height"]
            ThemeCount = [int]$reader["ThemeCount"]
            QrCount = [int]$reader["QrCount"]
            DateCount = [int]$reader["DateCount"]
        }
    }
    $reader.Close()
    return $layouts
}

function Get-QrDateLayoutData {
    param([int64]$layoutId)

    $data = @{ Themes = @(); Qr = $null; Date = $null; Pictures = @() }

    $cmd = $global:SQLiteConnection.CreateCommand()
    $cmd.CommandText = @"
SELECT lt.Id, lt.ThemeId, IFNULL(lt.ImageUrl, '') AS ImageUrl, IFNULL(th.Name, '') AS ThemeName
FROM LayoutThemes lt
LEFT JOIN Themes th ON th.Id = lt.ThemeId
WHERE lt.LayoutId = @layoutId
ORDER BY lt.OrderNo, lt.Id
"@
    $cmd.Parameters.Add((New-Object System.Data.SQLite.SQLiteParameter("@layoutId", $layoutId))) | Out-Null
    $reader = $cmd.ExecuteReader()
    $root = Split-Path (Split-Path $global:DbPath -Parent) -Parent
    while ($reader.Read()) {
        $url = [string]$reader["ImageUrl"]
        $path = if ($url) { Join-Path $root ($url.TrimStart('/', '\').Replace('/', '\')) } else { "" }
        $data.Themes += [pscustomobject]@{
            Id = [int64]$reader["Id"]
            ThemeId = [int64]$reader["ThemeId"]
            ThemeName = [string]$reader["ThemeName"]
            Path = $path
            Exists = ($path -ne "" -and (Test-Path -LiteralPath $path))
        }
    }
    $reader.Close()

    foreach ($table in @("LayoutQRs", "LayoutDates")) {
        $cmd = $global:SQLiteConnection.CreateCommand()
        $cmd.CommandText = "SELECT IFNULL(AxisX, 0) AS AxisX, IFNULL(AxisY, 0) AS AxisY, IFNULL(Width, 0) AS Width, IFNULL(Height, 0) AS Height FROM $table WHERE LayoutId = @layoutId ORDER BY Id LIMIT 1"
        $cmd.Parameters.Add((New-Object System.Data.SQLite.SQLiteParameter("@layoutId", $layoutId))) | Out-Null
        $reader = $cmd.ExecuteReader()
        if ($reader.Read()) {
            $row = @{ X = [int]$reader["AxisX"]; Y = [int]$reader["AxisY"]; W = [int]$reader["Width"]; H = [int]$reader["Height"] }
            if ($table -eq "LayoutQRs") { $data.Qr = $row } else { $data.Date = $row }
        }
        $reader.Close()
    }

    $cmd = $global:SQLiteConnection.CreateCommand()
    $cmd.CommandText = "SELECT IFNULL(AxisX, 0) AS AxisX, IFNULL(AxisY, 0) AS AxisY, IFNULL(Width, 0) AS Width, IFNULL(Height, 0) AS Height FROM LayoutPictures WHERE LayoutId = @layoutId AND Width > 0 AND Height > 0"
    $cmd.Parameters.Add((New-Object System.Data.SQLite.SQLiteParameter("@layoutId", $layoutId))) | Out-Null
    $reader = $cmd.ExecuteReader()
    while ($reader.Read()) {
        $data.Pictures += ,(New-Object System.Drawing.Rectangle([int]$reader["AxisX"], [int]$reader["AxisY"], [int]$reader["Width"], [int]$reader["Height"]))
    }
    $reader.Close()
    return $data
}

function Show-LayoutQrDateDialog {
    $state = @{
        Layouts = @()
        Layout = $null
        Data = $null
        ThemeIdx = 0
        Base = $null            # anh frame dang chinh (full size)
        Thumbs = @()            # @{ Base; Box }
        Qr = $null              # @{ X; Y; W; H }
        Date = $null            # @{ X; Y }
        Orig = $null
        Sel = "qr"
        Zoom = 0.2
        OX = 10.0
        OY = 10.0
        Drag = $null
        Updating = $false
        QrBitmap = (New-SampleQrBitmap)
        Font = $null
        DateText = (Get-Date -Format "dd/MM/yyyy")
        Measure = (New-Object System.Drawing.Bitmap(1, 1))
        Dpi = 1.0
    }

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = "Chinh QR / Ngay cua layout (LayoutQRs, LayoutDates)"
    $dlg.Size = New-Object System.Drawing.Size(1360, 880)
    $dlg.StartPosition = "CenterParent"
    $dlg.Font = New-Object System.Drawing.Font("Segoe UI", 10)
    $dlg.ShowInTaskbar = $false

    # ----- trai: layout + cac frame -----
    $lblLayout = New-Object System.Windows.Forms.Label
    $lblLayout.Text = "Layout (go Id / code roi Enter):"
    $lblLayout.Location = New-Object System.Drawing.Point(10, 12)
    $lblLayout.AutoSize = $true
    $dlg.Controls.Add($lblLayout)

    $cboLayout = New-Object System.Windows.Forms.ComboBox
    # Cho go phim: go Id (vd 64) hoac code (vd 460A) roi Enter, hoac chon trong goi y
    $cboLayout.DropDownStyle = "DropDown"
    $cboLayout.AutoCompleteMode = "SuggestAppend"
    $cboLayout.AutoCompleteSource = "ListItems"
    $cboLayout.Location = New-Object System.Drawing.Point(10, 35)
    $cboLayout.Size = New-Object System.Drawing.Size(230, 28)
    $cboLayout.DropDownWidth = 480
    $dlg.Controls.Add($cboLayout)

    $chkPics = New-Object System.Windows.Forms.CheckBox
    $chkPics.Text = "Hien o anh (LayoutPictures)"
    $chkPics.Location = New-Object System.Drawing.Point(10, 68)
    $chkPics.Size = New-Object System.Drawing.Size(230, 24)
    $chkPics.Checked = $true
    $dlg.Controls.Add($chkPics)

    $flowThumbs = New-Object System.Windows.Forms.FlowLayoutPanel
    $flowThumbs.Location = New-Object System.Drawing.Point(10, 98)
    $flowThumbs.Size = New-Object System.Drawing.Size(230, 730)
    $flowThumbs.Anchor = "Top,Bottom,Left"
    $flowThumbs.AutoScroll = $true
    $flowThumbs.FlowDirection = "TopDown"
    $flowThumbs.WrapContents = $false
    $flowThumbs.BorderStyle = "FixedSingle"
    $dlg.Controls.Add($flowThumbs)

    # ----- giua: khung chinh -----
    $canvas = New-Object FsQrCanvas
    $canvas.Location = New-Object System.Drawing.Point(250, 10)
    $canvas.Size = New-Object System.Drawing.Size(720, 780)
    $canvas.Anchor = "Top,Bottom,Left,Right"
    $canvas.BackColor = [System.Drawing.Color]::FromArgb(70, 72, 78)
    $dlg.Controls.Add($canvas)

    $pnlZoom = New-Object System.Windows.Forms.FlowLayoutPanel
    $pnlZoom.Location = New-Object System.Drawing.Point(250, 795)
    $pnlZoom.Size = New-Object System.Drawing.Size(720, 36)
    $pnlZoom.Anchor = "Bottom,Left,Right"
    $dlg.Controls.Add($pnlZoom)

    $zoomButtons = @{}
    foreach ($name in @("Vua khung", "Zoom vao QR", "-", "+")) {
        $b = New-Object System.Windows.Forms.Button
        $b.Text = $name
        $b.Size = New-Object System.Drawing.Size(($(if ($name.Length -le 1) { 40 } else { 110 })), 30)
        $pnlZoom.Controls.Add($b)
        $zoomButtons[$name] = $b
    }
    $lblStatus = New-Object System.Windows.Forms.Label
    $lblStatus.AutoSize = $true
    $lblStatus.Margin = New-Object System.Windows.Forms.Padding(10, 8, 0, 0)
    $lblStatus.ForeColor = [System.Drawing.Color]::DimGray
    $pnlZoom.Controls.Add($lblStatus)

    # ----- phai: thong so + SQL -----
    $right = New-Object System.Windows.Forms.Panel
    $right.Location = New-Object System.Drawing.Point(980, 10)
    $right.Size = New-Object System.Drawing.Size(355, 820)
    $right.Anchor = "Top,Bottom,Right"
    $right.AutoScroll = $true
    $dlg.Controls.Add($right)

    function New-QrNum {
        param([int]$x, [int]$y, [string]$label, $parent)
        $l = New-Object System.Windows.Forms.Label
        $l.Text = $label
        $l.Location = New-Object System.Drawing.Point($x, ($y + 3))
        $l.Size = New-Object System.Drawing.Size(55, 22)
        $parent.Controls.Add($l)
        $n = New-Object System.Windows.Forms.NumericUpDown
        $n.Location = New-Object System.Drawing.Point(($x + 55), $y)
        $n.Size = New-Object System.Drawing.Size(85, 26)
        $n.Minimum = -5000
        $n.Maximum = 20000
        $parent.Controls.Add($n)
        return $n
    }

    $grpQr = New-Object System.Windows.Forms.GroupBox
    $grpQr.Text = "QR (LayoutQRs)"
    $grpQr.Location = New-Object System.Drawing.Point(0, 0)
    $grpQr.Size = New-Object System.Drawing.Size(335, 210)
    $right.Controls.Add($grpQr)

    $numQrX = New-QrNum -x 10 -y 25 -label "AxisX" -parent $grpQr
    $numQrY = New-QrNum -x 170 -y 25 -label "AxisY" -parent $grpQr
    $numQrW = New-QrNum -x 10 -y 58 -label "Width" -parent $grpQr
    $numQrH = New-QrNum -x 170 -y 58 -label "Height" -parent $grpQr
    $numQrW.Minimum = 10
    $numQrH.Minimum = 10

    $chkRatio = New-Object System.Windows.Forms.CheckBox
    $chkRatio.Text = "Giu nguyen ti le (doi rong thi cao doi theo)"
    $chkRatio.Location = New-Object System.Drawing.Point(10, 90)
    $chkRatio.Size = New-Object System.Drawing.Size(320, 24)
    $chkRatio.Checked = $true
    $grpQr.Controls.Add($chkRatio)

    $lblQrInfo = New-Object System.Windows.Forms.Label
    $lblQrInfo.Location = New-Object System.Drawing.Point(10, 116)
    $lblQrInfo.Size = New-Object System.Drawing.Size(320, 44)
    $lblQrInfo.ForeColor = [System.Drawing.Color]::DimGray
    $grpQr.Controls.Add($lblQrInfo)

    $btnSnap49 = New-Object System.Windows.Forms.Button
    $btnSnap49.Text = "Lam tron canh QR ve boi 49 (net nhat)"
    $btnSnap49.Location = New-Object System.Drawing.Point(10, 165)
    $btnSnap49.Size = New-Object System.Drawing.Size(315, 32)
    $grpQr.Controls.Add($btnSnap49)

    $grpDate = New-Object System.Windows.Forms.GroupBox
    $grpDate.Text = "Ngay (LayoutDates)"
    $grpDate.Location = New-Object System.Drawing.Point(0, 215)
    $grpDate.Size = New-Object System.Drawing.Size(335, 205)
    $right.Controls.Add($grpDate)

    $numDateX = New-QrNum -x 10 -y 25 -label "AxisX" -parent $grpDate
    $numDateY = New-QrNum -x 170 -y 25 -label "AxisY" -parent $grpDate
    $numDateW = New-QrNum -x 10 -y 58 -label "Width" -parent $grpDate
    $numDateH = New-QrNum -x 170 -y 58 -label "Height" -parent $grpDate
    $numDateW.Minimum = 0
    $numDateH.Minimum = 0

    $chkDateRatio = New-Object System.Windows.Forms.CheckBox
    $chkDateRatio.Text = "Giu nguyen ti le (doi rong thi cao doi theo)"
    $chkDateRatio.Location = New-Object System.Drawing.Point(10, 90)
    $chkDateRatio.Size = New-Object System.Drawing.Size(320, 24)
    $chkDateRatio.Checked = $true
    $grpDate.Controls.Add($chkDateRatio)

    $lblDateInfo = New-Object System.Windows.Forms.Label
    $lblDateInfo.Location = New-Object System.Drawing.Point(10, 116)
    $lblDateInfo.Size = New-Object System.Drawing.Size(320, 44)
    $lblDateInfo.ForeColor = [System.Drawing.Color]::DimGray
    $grpDate.Controls.Add($lblDateInfo)

    $btnCenterDate = New-Object System.Windows.Forms.Button
    $btnCenterDate.Text = "Can giua ngay ngay duoi QR"
    $btnCenterDate.Location = New-Object System.Drawing.Point(10, 163)
    $btnCenterDate.Size = New-Object System.Drawing.Size(315, 32)
    $grpDate.Controls.Add($btnCenterDate)

    $btnReset = New-Object System.Windows.Forms.Button
    $btnReset.Text = "Ve lai gia tri trong DB"
    $btnReset.Location = New-Object System.Drawing.Point(0, 427)
    $btnReset.Size = New-Object System.Drawing.Size(335, 32)
    $right.Controls.Add($btnReset)

    $lblSqlLite = New-Object System.Windows.Forms.Label
    $lblSqlLite.Text = "SQL may test (SQLite Funstudio.db):"
    $lblSqlLite.Location = New-Object System.Drawing.Point(0, 467)
    $lblSqlLite.AutoSize = $true
    $right.Controls.Add($lblSqlLite)

    $txtSqlLite = New-Object System.Windows.Forms.TextBox
    $txtSqlLite.Location = New-Object System.Drawing.Point(0, 489)
    $txtSqlLite.Size = New-Object System.Drawing.Size(335, 90)
    $txtSqlLite.Multiline = $true
    $txtSqlLite.ReadOnly = $true
    $txtSqlLite.ScrollBars = "Vertical"
    $txtSqlLite.Font = New-Object System.Drawing.Font("Consolas", 9)
    $right.Controls.Add($txtSqlLite)

    $btnCopyLite = New-Object System.Windows.Forms.Button
    $btnCopyLite.Text = "Copy SQL SQLite"
    $btnCopyLite.Location = New-Object System.Drawing.Point(0, 583)
    $btnCopyLite.Size = New-Object System.Drawing.Size(160, 30)
    $right.Controls.Add($btnCopyLite)

    $lblSqlPg = New-Object System.Windows.Forms.Label
    $lblSqlPg.Text = "SQL server (Postgres DEV / PRD):"
    $lblSqlPg.Location = New-Object System.Drawing.Point(0, 621)
    $lblSqlPg.AutoSize = $true
    $right.Controls.Add($lblSqlPg)

    $txtSqlPg = New-Object System.Windows.Forms.TextBox
    $txtSqlPg.Location = New-Object System.Drawing.Point(0, 643)
    $txtSqlPg.Size = New-Object System.Drawing.Size(335, 110)
    $txtSqlPg.Multiline = $true
    $txtSqlPg.ReadOnly = $true
    $txtSqlPg.ScrollBars = "Vertical"
    $txtSqlPg.Font = New-Object System.Drawing.Font("Consolas", 9)
    $right.Controls.Add($txtSqlPg)

    $btnCopyPg = New-Object System.Windows.Forms.Button
    $btnCopyPg.Text = "Copy SQL Postgres"
    $btnCopyPg.Location = New-Object System.Drawing.Point(0, 757)
    $btnCopyPg.Size = New-Object System.Drawing.Size(160, 30)
    $right.Controls.Add($btnCopyPg)

    $lblHelp = New-Object System.Windows.Forms.Label
    $lblHelp.Location = New-Object System.Drawing.Point(0, 795)
    $lblHelp.Size = New-Object System.Drawing.Size(335, 110)
    $lblHelp.ForeColor = [System.Drawing.Color]::DimGray
    $lblHelp.Text = "Keo QR / ngay de di chuyen, keo o vuong xanh o goc QR / khung ngay de doi kich thuoc. Tab: doi QR <-> ngay. " +
        "Mui ten: dich 1px, Shift+mui ten: 10px. Ctrl (hoac Alt)+trai/phai: rong -/+, Ctrl+len/xuong: cao -/+. " +
        "Lan chuot: zoom, keo nen: di chuyen khung nhin. Chu ngay ve bang GDI+ giong BE."
    $right.Controls.Add($lblHelp)

    # ----- ham noi bo -----
    function Get-QrDateRect {
        # o chu ngay theo toa do anh (MeasureString giong BE)
        if ($null -eq $state.Date -or $null -eq $state.Font) { return $null }
        $g = [System.Drawing.Graphics]::FromImage($state.Measure)
        $size = $g.MeasureString($state.DateText, $state.Font)
        $g.Dispose()
        return New-Object System.Drawing.RectangleF($state.Date.X, $state.Date.Y, $size.Width, $size.Height)
    }

    # Khung ngay (Width, Height cua LayoutDates); chua co (0) thi lay bang kich thuoc chu
    function Get-QrDateBox {
        $r = Get-QrDateRect
        if ($null -eq $r) { return $null }
        $w = if ($state.Date.W -gt 0) { $state.Date.W } else { [int][Math]::Ceiling($r.Width) }
        $h = if ($state.Date.H -gt 0) { $state.Date.H } else { [int][Math]::Ceiling($r.Height) }
        return New-Object System.Drawing.RectangleF($state.Date.X, $state.Date.Y, $w, $h)
    }

    function Draw-QrDateScene {
        param($g, [bool]$fast)
        $layout = $state.Layout
        $g.InterpolationMode = if ($fast) { [System.Drawing.Drawing2D.InterpolationMode]::Low } else { [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBilinear }
        if ($null -ne $state.DrawBase) {
            $g.DrawImage($state.DrawBase, 0, 0, $layout.Width, $layout.Height)
        } else {
            $g.FillRectangle([System.Drawing.Brushes]::White, 0, 0, $layout.Width, $layout.Height)
        }
        if ($chkPics.Checked) {
            $pen = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(160, 255, 0, 200), 4)
            $pen.DashStyle = [System.Drawing.Drawing2D.DashStyle]::Dash
            foreach ($r in $state.Data.Pictures) { $g.DrawRectangle($pen, $r) }
            $pen.Dispose()
        }
        if ($null -ne $state.Qr) {
            $q = $state.Qr
            # BE: GetGraphic roi DrawImage vao khung, mac dinh bilinear (khung khong phai boi 49 thi nhoe)
            $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::Bilinear
            $g.DrawImage($state.QrBitmap, (New-Object System.Drawing.Rectangle($q.X, $q.Y, $q.W, $q.H)))
            $g.FillRectangle([System.Drawing.Brushes]::White, $q.X, ($q.Y + $q.H), $q.W, 25)
        }
        if ($null -ne $state.Date -and $null -ne $state.Font) {
            $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAlias
            $g.DrawString($state.DateText, $state.Font, [System.Drawing.Brushes]::Black, [float]$state.Date.X, [float]$state.Date.Y)
        }
    }

    function Update-QrDateThumbs {
        foreach ($t in $state.Thumbs) {
            $scale = $t.Base.Width / [double]$state.Layout.Width
            $bmp = New-Object System.Drawing.Bitmap($t.Base.Width, $t.Base.Height)
            $g = [System.Drawing.Graphics]::FromImage($bmp)
            $g.ScaleTransform([float]$scale, [float]$scale)
            $state.DrawBase = $t.Base
            Draw-QrDateScene -g $g -fast $false
            $g.Dispose()
            $old = $t.Box.Image
            $t.Box.Image = $bmp
            if ($null -ne $old) { $old.Dispose() }
        }
        $state.DrawBase = $state.Base
    }

    function Update-QrDateUi {
        param([bool]$thumbs = $true)
        $state.Updating = $true
        $hasQr = ($null -ne $state.Qr)
        $hasDate = ($null -ne $state.Date)
        foreach ($n in @($numQrX, $numQrY, $numQrW, $numQrH, $chkRatio, $btnSnap49)) { $n.Enabled = $hasQr }
        foreach ($n in @($numDateX, $numDateY, $numDateW, $numDateH, $chkDateRatio, $btnCenterDate)) { $n.Enabled = $hasDate }
        if ($hasQr) {
            $numQrX.Value = $state.Qr.X; $numQrY.Value = $state.Qr.Y
            $numQrW.Value = [Math]::Max(10, $state.Qr.W); $numQrH.Value = [Math]::Max(10, $state.Qr.H)
            $q = $state.Qr
            $sharp = if (($q.W % 49) -eq 0 -and ($q.H % 49) -eq 0) { "net (boi 49)" } else { "khong phai boi 49 -> hoi nhoe" }
            $lblQrInfo.Text = ("{0:0.00} px/o, {1}`r`nPhai: {2}, Duoi: {3} (+25 dai trang = {4})" -f ($q.W / 49.0), $sharp, ($q.X + $q.W), ($q.Y + $q.H), ($q.Y + $q.H + 25))
        } else {
            $lblQrInfo.Text = "Layout chua co dong LayoutQRs."
        }
        if ($hasDate) {
            $numDateX.Value = $state.Date.X; $numDateY.Value = $state.Date.Y
            $numDateW.Value = [Math]::Max(0, $state.Date.W); $numDateH.Value = [Math]::Max(0, $state.Date.H)
            $r = Get-QrDateRect
            # BE chi dung AxisX, AxisY cua LayoutDates; co chu theo layoutId trong code, Width / Height chi luu DB
            $lblDateInfo.Text = "Arial Bold $($state.Font.Size)px, chu ~$([int]$r.Width)x$([int]$r.Height)px`r`nBE ve chu tai (X, Y); W/H chi luu DB"
        } else {
            $lblDateInfo.Text = "Layout chua co dong LayoutDates."
        }
        $grpQr.ForeColor = if ($state.Sel -eq "qr") { [System.Drawing.Color]::RoyalBlue } else { [System.Drawing.SystemColors]::ControlText }
        $grpDate.ForeColor = if ($state.Sel -eq "date") { [System.Drawing.Color]::RoyalBlue } else { [System.Drawing.SystemColors]::ControlText }
        $state.Updating = $false

        $id = $state.Layout.Id
        $lite = @(); $pg = @()
        if ($hasQr) {
            $q = $state.Qr
            $lite += "UPDATE LayoutQRs SET Width = $($q.W), Height = $($q.H), AxisX = $($q.X), AxisY = $($q.Y) WHERE LayoutId = $id;"
            $pg += "UPDATE `"LayoutQRs`" SET `"Width`" = $($q.W), `"Height`" = $($q.H), `"AxisX`" = $($q.X), `"AxisY`" = $($q.Y) WHERE `"LayoutId`" = $id;"
        }
        if ($hasDate) {
            $d = $state.Date
            $lite += "UPDATE LayoutDates SET Width = $($d.W), Height = $($d.H), AxisX = $($d.X), AxisY = $($d.Y) WHERE LayoutId = $id;"
            $pg += "UPDATE `"LayoutDates`" SET `"Width`" = $($d.W), `"Height`" = $($d.H), `"AxisX`" = $($d.X), `"AxisY`" = $($d.Y) WHERE `"LayoutId`" = $id;"
        }
        $pg += "UPDATE `"Layouts`" SET `"LastUpdatedTime`" = NOW() WHERE `"Id`" = $id;"
        $txtSqlLite.Text = $lite -join "`r`n"
        $txtSqlPg.Text = $pg -join "`r`n"

        $changed = $false
        if ($hasQr -and ($state.Qr.X -ne $state.Orig.Qr.X -or $state.Qr.Y -ne $state.Orig.Qr.Y -or $state.Qr.W -ne $state.Orig.Qr.W -or $state.Qr.H -ne $state.Orig.Qr.H)) { $changed = $true }
        if ($hasDate -and ($state.Date.X -ne $state.Orig.Date.X -or $state.Date.Y -ne $state.Orig.Date.Y -or $state.Date.W -ne $state.Orig.Date.W -or $state.Date.H -ne $state.Orig.Date.H)) { $changed = $true }
        $lblStatus.Text = "Zoom $([int]($state.Zoom * 100))%  |  Layout $id ($($state.Layout.Width)x$($state.Layout.Height))  |  " + $(if ($changed) { "DA DOI so voi DB" } else { "giong DB" })

        $canvas.Invalidate()
        if ($thumbs) { Update-QrDateThumbs }
    }

    # Doi kich thuoc QR / khung ngay; giu ti le: doi rong thi cao doi theo cung ti le (va nguoc lai)
    function Set-QrSize {
        param([int]$w, [int]$h, [string]$from, [string]$target = "qr")
        if ($target -eq "date") {
            $o = $state.Date
            $lock = $chkDateRatio.Checked
            $min = 1
            # khung ngay chua co (0): lay kich thuoc chu lam goc
            $box = Get-QrDateBox
            $bw = [int]$box.Width; $bh = [int]$box.Height
        } else {
            $o = $state.Qr
            $lock = $chkRatio.Checked
            $min = 10
            $bw = $o.W; $bh = $o.H
        }
        if ($lock -and $bw -gt 0 -and $bh -gt 0) {
            if ($from -eq "w") { $h = [int][Math]::Round($w * $bh / [double]$bw) }
            else { $w = [int][Math]::Round($h * $bw / [double]$bh) }
        }
        $o.W = [Math]::Max($min, $w)
        $o.H = [Math]::Max($min, $h)
    }

    function Set-QrDateZoomFit {
        if ($null -eq $state.Layout -or $state.Layout.Width -le 0) { return }
        $cw = $canvas.ClientSize.Width; $ch = $canvas.ClientSize.Height
        $state.Zoom = [Math]::Min(($cw - 20) / [double]$state.Layout.Width, ($ch - 20) / [double]$state.Layout.Height)
        $state.OX = ($cw - $state.Layout.Width * $state.Zoom) / 2
        $state.OY = ($ch - $state.Layout.Height * $state.Zoom) / 2
    }

    function Set-QrDateZoomAt {
        param([double]$factor, [double]$cx, [double]$cy)
        $nz = [Math]::Min(4.0, [Math]::Max(0.05, $state.Zoom * $factor))
        $state.OX = $cx - ($cx - $state.OX) * $nz / $state.Zoom
        $state.OY = $cy - ($cy - $state.OY) * $nz / $state.Zoom
        $state.Zoom = $nz
    }

    function Select-QrDateTheme {
        param([int]$idx)
        $state.ThemeIdx = $idx
        if ($null -ne $state.Base) { $state.Base.Dispose(); $state.Base = $null }
        $theme = if ($state.Data.Themes.Count -gt $idx) { $state.Data.Themes[$idx] } else { $null }
        if ($null -ne $theme -and $theme.Exists) {
            $img = Get-ImageFromFileUnlocked -path $theme.Path
            # PArgb ve nhanh hon khi keo
            $state.Base = $img.Clone((New-Object System.Drawing.Rectangle(0, 0, $img.Width, $img.Height)), [System.Drawing.Imaging.PixelFormat]::Format32bppPArgb)
            $img.Dispose()
        }
        $state.DrawBase = $state.Base
        for ($i = 0; $i -lt $state.Thumbs.Count; $i++) {
            $state.Thumbs[$i].Panel.BackColor = if ($i -eq $idx) { [System.Drawing.Color]::RoyalBlue } else { [System.Drawing.SystemColors]::Control }
        }
        $canvas.Invalidate()
    }

    function Open-QrDateLayout {
        param($layout)
        $state.Layout = $layout
        $state.Data = Get-QrDateLayoutData -layoutId $layout.Id
        $state.Qr = if ($null -ne $state.Data.Qr) { @{ X = $state.Data.Qr.X; Y = $state.Data.Qr.Y; W = [Math]::Max(10, $state.Data.Qr.W); H = [Math]::Max(10, $state.Data.Qr.H) } } else { $null }
        $state.Date = if ($null -ne $state.Data.Date) { @{ X = $state.Data.Date.X; Y = $state.Data.Date.Y; W = $state.Data.Date.W; H = $state.Data.Date.H } } else { $null }
        $state.Orig = @{
            Qr = if ($null -ne $state.Qr) { $state.Qr.Clone() } else { $null }
            Date = if ($null -ne $state.Date) { $state.Date.Clone() } else { $null }
        }
        $state.Sel = if ($null -ne $state.Qr) { "qr" } else { "date" }
        if ($null -ne $state.Font) { $state.Font.Dispose() }
        $state.Font = New-Object System.Drawing.Font("Arial", (Get-LayoutDateFontSize -layoutId $layout.Id), [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)

        # thumbnail moi frame
        foreach ($t in $state.Thumbs) { if ($null -ne $t.Box.Image) { $t.Box.Image.Dispose() }; $t.Base.Dispose() }
        $flowThumbs.Controls.Clear()
        $state.Thumbs = @()
        # thumbnail tao sau khi form da scale: tu nhan ti le DPI
        $s = $state.Dpi
        $tw = [int](190 * $s)
        $th = [int]($tw * $layout.Height / [double][Math]::Max(1, $layout.Width))
        $themes = @($state.Data.Themes)
        if ($themes.Count -eq 0) { $themes = @($null) }
        for ($i = 0; $i -lt $themes.Count; $i++) {
            $t = $themes[$i]
            $small = New-Object System.Drawing.Bitmap($tw, $th)
            $g = [System.Drawing.Graphics]::FromImage($small)
            $g.Clear([System.Drawing.Color]::White)
            if ($null -ne $t -and $t.Exists) {
                try {
                    $img = Get-ImageFromFileUnlocked -path $t.Path
                    $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                    $g.DrawImage($img, 0, 0, $tw, $th)
                    $img.Dispose()
                } catch {
                }
            }
            $g.Dispose()

            $pnl = New-Object System.Windows.Forms.Panel
            $pnl.Size = New-Object System.Drawing.Size(($tw + 8), ($th + [int](34 * $s)))
            $pnl.Padding = New-Object System.Windows.Forms.Padding(3)
            $box = New-Object System.Windows.Forms.PictureBox
            $box.Location = New-Object System.Drawing.Point(4, 4)
            $box.Size = New-Object System.Drawing.Size($tw, $th)
            $box.Cursor = [System.Windows.Forms.Cursors]::Hand
            $box.Tag = $i
            $cap = New-Object System.Windows.Forms.Label
            $cap.Location = New-Object System.Drawing.Point(4, ($th + 6))
            $cap.Size = New-Object System.Drawing.Size($tw, [int](26 * $s))
            $cap.Font = New-Object System.Drawing.Font("Segoe UI", 8)
            $cap.Text = if ($null -ne $t) { "#$($t.Id) Theme $($t.ThemeId) $($t.ThemeName)" + $(if ($t.Exists) { "" } else { " (thieu anh)" }) } else { "Layout chua co frame" }
            $pnl.Controls.Add($box)
            $pnl.Controls.Add($cap)
            $box.Add_Click({
                param($sender, $e)
                Select-QrDateTheme -idx ([int]$sender.Tag)
                $canvas.Focus()
            })
            $flowThumbs.Controls.Add($pnl)
            $state.Thumbs += @{ Base = $small; Box = $box; Panel = $pnl }
        }

        Select-QrDateTheme -idx 0
        Set-QrDateZoomFit
        Update-QrDateUi
    }

    # ----- ve + chuot + phim -----
    $canvas.Add_Paint({
        param($sender, $e)
        if ($null -eq $state.Layout) { return }
        $g = $e.Graphics
        $g.TranslateTransform([float]$state.OX, [float]$state.OY)
        $g.ScaleTransform([float]$state.Zoom, [float]$state.Zoom)
        Draw-QrDateScene -g $g -fast ($null -ne $state.Drag)
        $g.ResetTransform()

        # khung chon (toa do man hinh)
        $z = $state.Zoom
        $pen = New-Object System.Drawing.Pen([System.Drawing.Color]::DodgerBlue, 2)
        if ($state.Sel -eq "qr" -and $null -ne $state.Qr) {
            $q = $state.Qr
            $sx = [float]($state.OX + $q.X * $z); $sy = [float]($state.OY + $q.Y * $z)
            $g.DrawRectangle($pen, $sx, $sy, [float]($q.W * $z), [float]($q.H * $z))
            $hx = [float]($sx + $q.W * $z - 6); $hy = [float]($sy + $q.H * $z - 6)
            $g.FillRectangle([System.Drawing.Brushes]::DodgerBlue, $hx, $hy, [float]12, [float]12)
            $g.DrawRectangle([System.Drawing.Pens]::White, $hx, $hy, [float]12, [float]12)
        }
        if ($null -ne $state.Date) {
            $b = Get-QrDateBox
            $bx = [float]($state.OX + $b.X * $z); $by = [float]($state.OY + $b.Y * $z)
            if ($state.Sel -eq "date") {
                $g.DrawRectangle($pen, $bx, $by, [float]($b.Width * $z), [float]($b.Height * $z))
                $hx = [float]($bx + $b.Width * $z - 6); $hy = [float]($by + $b.Height * $z - 6)
                $g.FillRectangle([System.Drawing.Brushes]::DodgerBlue, $hx, $hy, [float]12, [float]12)
                $g.DrawRectangle([System.Drawing.Pens]::White, $hx, $hy, [float]12, [float]12)
            } elseif ($state.Date.W -gt 0 -and $state.Date.H -gt 0) {
                # khung Width x Height cua LayoutDates (khong in ra)
                $dash = New-Object System.Drawing.Pen([System.Drawing.Color]::Gray, 1)
                $dash.DashStyle = [System.Drawing.Drawing2D.DashStyle]::Dash
                $g.DrawRectangle($dash, $bx, $by, [float]($b.Width * $z), [float]($b.Height * $z))
                $dash.Dispose()
            }
        }
        $pen.Dispose()
    })

    $canvas.Add_MouseDown({
        param($sender, $e)
        if ($null -eq $state.Layout) { return }
        $z = $state.Zoom
        $ix = ($e.X - $state.OX) / $z; $iy = ($e.Y - $state.OY) / $z
        $mode = "pan"
        if ($null -ne $state.Qr) {
            $q = $state.Qr
            $hx = $state.OX + ($q.X + $q.W) * $z; $hy = $state.OY + ($q.Y + $q.H) * $z
            if ($state.Sel -eq "qr" -and [Math]::Abs($e.X - $hx) -le 9 -and [Math]::Abs($e.Y - $hy) -le 9) { $mode = "resize" }
            elseif ($ix -ge $q.X -and $ix -le ($q.X + $q.W) -and $iy -ge $q.Y -and $iy -le ($q.Y + $q.H)) { $mode = "qr" }
        }
        $dateBox = $null
        if ($null -ne $state.Date) {
            $dateBox = Get-QrDateBox
            $dhx = $state.OX + ($dateBox.X + $dateBox.Width) * $z; $dhy = $state.OY + ($dateBox.Y + $dateBox.Height) * $z
            if ($state.Sel -eq "date" -and [Math]::Abs($e.X - $dhx) -le 9 -and [Math]::Abs($e.Y - $dhy) -le 9) { $mode = "dresize" }
            elseif ($mode -eq "pan") {
                $r = Get-QrDateRect
                if ($r.Contains([float]$ix, [float]$iy) -or $dateBox.Contains([float]$ix, [float]$iy)) { $mode = "date" }
            }
        }
        if ($mode -eq "qr" -or $mode -eq "resize") { $state.Sel = "qr" }
        if ($mode -eq "date" -or $mode -eq "dresize") { $state.Sel = "date" }
        $state.Drag = @{
            Mode = $mode; SX = $e.X; SY = $e.Y; OX = $state.OX; OY = $state.OY
            Qr = if ($null -ne $state.Qr) { $state.Qr.Clone() } else { $null }
            Date = if ($null -ne $state.Date) { $state.Date.Clone() } else { $null }
            DateBox = $dateBox
        }
        Update-QrDateUi -thumbs $false
    })

    $canvas.Add_MouseMove({
        param($sender, $e)
        $d = $state.Drag
        if ($null -eq $d) {
            # con tro doi kieu khi o tren o keo
            $cursor = [System.Windows.Forms.Cursors]::Default
            if ($null -ne $state.Qr -and $state.Sel -eq "qr") {
                $q = $state.Qr
                $hx = $state.OX + ($q.X + $q.W) * $state.Zoom; $hy = $state.OY + ($q.Y + $q.H) * $state.Zoom
                if ([Math]::Abs($e.X - $hx) -le 9 -and [Math]::Abs($e.Y - $hy) -le 9) { $cursor = [System.Windows.Forms.Cursors]::SizeNWSE }
            }
            if ($null -ne $state.Date -and $state.Sel -eq "date") {
                $b = Get-QrDateBox
                $hx = $state.OX + ($b.X + $b.Width) * $state.Zoom; $hy = $state.OY + ($b.Y + $b.Height) * $state.Zoom
                if ([Math]::Abs($e.X - $hx) -le 9 -and [Math]::Abs($e.Y - $hy) -le 9) { $cursor = [System.Windows.Forms.Cursors]::SizeNWSE }
            }
            $canvas.Cursor = $cursor
            return
        }
        $dx = [int][Math]::Round(($e.X - $d.SX) / $state.Zoom)
        $dy = [int][Math]::Round(($e.Y - $d.SY) / $state.Zoom)
        switch ($d.Mode) {
            "pan" { $state.OX = $d.OX + ($e.X - $d.SX); $state.OY = $d.OY + ($e.Y - $d.SY) }
            "qr" { $state.Qr.X = $d.Qr.X + $dx; $state.Qr.Y = $d.Qr.Y + $dy }
            "date" { $state.Date.X = $d.Date.X + $dx; $state.Date.Y = $d.Date.Y + $dy }
            "resize" {
                $bw = $d.Qr.W; $bh = $d.Qr.H
                if ($chkRatio.Checked) {
                    $f = [Math]::Max(($bw + $dx) / [double]$bw, ($bh + $dy) / [double]$bh)
                    $state.Qr.W = [Math]::Max(10, [int][Math]::Round($bw * $f))
                    $state.Qr.H = [Math]::Max(10, [int][Math]::Round($bh * $f))
                } else {
                    $state.Qr.W = [Math]::Max(10, $bw + $dx)
                    $state.Qr.H = [Math]::Max(10, $bh + $dy)
                }
            }
            "dresize" {
                $bw = [int]$d.DateBox.Width; $bh = [int]$d.DateBox.Height
                if ($chkDateRatio.Checked) {
                    $f = [Math]::Max(($bw + $dx) / [double]$bw, ($bh + $dy) / [double]$bh)
                    $state.Date.W = [Math]::Max(1, [int][Math]::Round($bw * $f))
                    $state.Date.H = [Math]::Max(1, [int][Math]::Round($bh * $f))
                } else {
                    $state.Date.W = [Math]::Max(1, $bw + $dx)
                    $state.Date.H = [Math]::Max(1, $bh + $dy)
                }
            }
        }
        if ($d.Mode -eq "pan") { $canvas.Invalidate() } else { Update-QrDateUi -thumbs $false }
    })

    $canvas.Add_MouseUp({
        param($sender, $e)
        if ($null -eq $state.Drag) { return }
        $mode = $state.Drag.Mode
        $state.Drag = $null
        Update-QrDateUi -thumbs ($mode -ne "pan")
    })

    $canvas.Add_MouseWheel({
        param($sender, $e)
        if ($null -eq $state.Layout) { return }
        $factor = if ($e.Delta -gt 0) { 1.15 } else { 1 / 1.15 }
        Set-QrDateZoomAt -factor $factor -cx $e.X -cy $e.Y
        Update-QrDateUi -thumbs $false
    })

    $canvas.Add_KeyDown({
        param($sender, $e)
        if ($null -eq $state.Layout) { return }
        if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Tab) {
            if ($null -ne $state.Qr -and $null -ne $state.Date) { $state.Sel = if ($state.Sel -eq "qr") { "date" } else { "qr" } }
            $e.SuppressKeyPress = $true
            Update-QrDateUi -thumbs $false
            return
        }
        $dx = 0; $dy = 0
        switch ($e.KeyCode) {
            ([System.Windows.Forms.Keys]::Left) { $dx = -1 }
            ([System.Windows.Forms.Keys]::Right) { $dx = 1 }
            ([System.Windows.Forms.Keys]::Up) { $dy = -1 }
            ([System.Windows.Forms.Keys]::Down) { $dy = 1 }
            default { return }
        }
        $e.SuppressKeyPress = $true
        $e.Handled = $true
        $step = if ($e.Shift) { 10 } else { 1 }
        if (($e.Control -or $e.Alt) -and $state.Sel -eq "qr" -and $null -ne $state.Qr) {
            if ($dx -ne 0) { Set-QrSize -w ($state.Qr.W + $dx * $step) -h $state.Qr.H -from "w" }
            else { Set-QrSize -w $state.Qr.W -h ($state.Qr.H + $dy * $step) -from "h" }
        } elseif (($e.Control -or $e.Alt) -and $state.Sel -eq "date" -and $null -ne $state.Date) {
            $b = Get-QrDateBox
            if ($dx -ne 0) { Set-QrSize -w ([int]$b.Width + $dx * $step) -h ([int]$b.Height) -from "w" -target "date" }
            else { Set-QrSize -w ([int]$b.Width) -h ([int]$b.Height + $dy * $step) -from "h" -target "date" }
        } elseif ($state.Sel -eq "qr" -and $null -ne $state.Qr) {
            $state.Qr.X += $dx * $step; $state.Qr.Y += $dy * $step
        } elseif ($state.Sel -eq "date" -and $null -ne $state.Date) {
            $state.Date.X += $dx * $step; $state.Date.Y += $dy * $step
        } else {
            return
        }
        Update-QrDateUi -thumbs $false
    })
    # nha phim moi ve lai thumbnail (giu phim van muot)
    $canvas.Add_KeyUp({ if ($null -ne $state.Layout) { Update-QrDateThumbs } })

    # ----- o so -----
    $numQrX.Add_ValueChanged({ if (-not $state.Updating -and $null -ne $state.Qr) { $state.Sel = "qr"; $state.Qr.X = [int]$numQrX.Value; Update-QrDateUi } })
    $numQrY.Add_ValueChanged({ if (-not $state.Updating -and $null -ne $state.Qr) { $state.Sel = "qr"; $state.Qr.Y = [int]$numQrY.Value; Update-QrDateUi } })
    $numQrW.Add_ValueChanged({ if (-not $state.Updating -and $null -ne $state.Qr) { $state.Sel = "qr"; Set-QrSize -w ([int]$numQrW.Value) -h $state.Qr.H -from "w"; Update-QrDateUi } })
    $numQrH.Add_ValueChanged({ if (-not $state.Updating -and $null -ne $state.Qr) { $state.Sel = "qr"; Set-QrSize -w $state.Qr.W -h ([int]$numQrH.Value) -from "h"; Update-QrDateUi } })
    $numDateX.Add_ValueChanged({ if (-not $state.Updating -and $null -ne $state.Date) { $state.Sel = "date"; $state.Date.X = [int]$numDateX.Value; Update-QrDateUi } })
    $numDateY.Add_ValueChanged({ if (-not $state.Updating -and $null -ne $state.Date) { $state.Sel = "date"; $state.Date.Y = [int]$numDateY.Value; Update-QrDateUi } })
    $numDateW.Add_ValueChanged({ if (-not $state.Updating -and $null -ne $state.Date) { $state.Sel = "date"; Set-QrSize -w ([int]$numDateW.Value) -h ([int](Get-QrDateBox).Height) -from "w" -target "date"; Update-QrDateUi } })
    $numDateH.Add_ValueChanged({ if (-not $state.Updating -and $null -ne $state.Date) { $state.Sel = "date"; Set-QrSize -w ([int](Get-QrDateBox).Width) -h ([int]$numDateH.Value) -from "h" -target "date"; Update-QrDateUi } })
    $chkPics.Add_CheckedChanged({ if ($null -ne $state.Layout) { Update-QrDateUi } })

    $btnSnap49.Add_Click({
        if ($null -eq $state.Qr) { return }
        $q = $state.Qr
        $cx = $q.X + $q.W / 2.0; $cy = $q.Y + $q.H / 2.0
        $w = [Math]::Max(49, [int][Math]::Round($q.W / 49.0) * 49)
        $h = [Math]::Max(49, [int][Math]::Round($q.H / 49.0) * 49)
        $q.W = $w; $q.H = $h
        $q.X = [int][Math]::Round($cx - $w / 2.0); $q.Y = [int][Math]::Round($cy - $h / 2.0)
        Update-QrDateUi
    })

    $btnCenterDate.Add_Click({
        if ($null -eq $state.Qr -or $null -eq $state.Date) { return }
        $r = Get-QrDateRect
        $state.Date.X = [int][Math]::Round($state.Qr.X + $state.Qr.W / 2.0 - $r.Width / 2.0)
        $state.Date.Y = $state.Qr.Y + $state.Qr.H
        $state.Sel = "date"
        Update-QrDateUi
    })

    $btnReset.Add_Click({
        if ($null -eq $state.Layout) { return }
        $state.Qr = if ($null -ne $state.Orig.Qr) { $state.Orig.Qr.Clone() } else { $null }
        $state.Date = if ($null -ne $state.Orig.Date) { $state.Orig.Date.Clone() } else { $null }
        Update-QrDateUi
    })

    $btnCopyLite.Add_Click({ if ($txtSqlLite.Text) { [System.Windows.Forms.Clipboard]::SetText($txtSqlLite.Text); $btnCopyLite.Text = "Da copy" } })
    $btnCopyPg.Add_Click({ if ($txtSqlPg.Text) { [System.Windows.Forms.Clipboard]::SetText($txtSqlPg.Text); $btnCopyPg.Text = "Da copy" } })

    $zoomButtons["Vua khung"].Add_Click({ Set-QrDateZoomFit; Update-QrDateUi -thumbs $false; $canvas.Focus() })
    $zoomButtons["+"].Add_Click({ Set-QrDateZoomAt -factor 1.25 -cx ($canvas.ClientSize.Width / 2) -cy ($canvas.ClientSize.Height / 2); Update-QrDateUi -thumbs $false; $canvas.Focus() })
    $zoomButtons["-"].Add_Click({ Set-QrDateZoomAt -factor 0.8 -cx ($canvas.ClientSize.Width / 2) -cy ($canvas.ClientSize.Height / 2); Update-QrDateUi -thumbs $false; $canvas.Focus() })
    $zoomButtons["Zoom vao QR"].Add_Click({
        $o = if ($null -ne $state.Qr) { $state.Qr } else { $state.Date }
        if ($null -eq $o) { return }
        $size = if ($null -ne $state.Qr) { [Math]::Max($state.Qr.W, $state.Qr.H) } else { 200 }
        $cw = $canvas.ClientSize.Width; $ch = $canvas.ClientSize.Height
        $state.Zoom = [Math]::Min(4.0, [Math]::Min($cw, $ch) / ($size * 3.0))
        $cx = if ($null -ne $state.Qr) { $state.Qr.X + $state.Qr.W / 2.0 } else { $state.Date.X }
        $cy = if ($null -ne $state.Qr) { $state.Qr.Y + $state.Qr.H / 2.0 + 20 } else { $state.Date.Y }
        $state.OX = $cw / 2.0 - $cx * $state.Zoom
        $state.OY = $ch / 2.0 - $cy * $state.Zoom
        Update-QrDateUi -thumbs $false
        $canvas.Focus()
    })

    $cboLayout.Add_SelectedIndexChanged({
        if ($cboLayout.SelectedIndex -lt 0) { return }
        $layout = $state.Layouts[$cboLayout.SelectedIndex]
        $btnCopyLite.Text = "Copy SQL SQLite"; $btnCopyPg.Text = "Copy SQL Postgres"
        $dlg.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
        try {
            Open-QrDateLayout -layout $layout
        } catch {
            [System.Windows.Forms.MessageBox]::Show("Khong mo duoc layout $($layout.Id):`n$($_.Exception.Message)", "Chinh QR / Ngay") | Out-Null
        } finally {
            $dlg.Cursor = [System.Windows.Forms.Cursors]::Default
        }
        $canvas.Focus()
    })

    # Go Id (64) hoac code (460A) / mot phan ten roi Enter
    $cboLayout.Add_KeyDown({
        param($sender, $e)
        if ($e.KeyCode -ne [System.Windows.Forms.Keys]::Enter) { return }
        $e.SuppressKeyPress = $true
        $text = $cboLayout.Text.Trim()
        if ($text -eq "") { return }
        $key = ($text -split ' - ')[0].Trim()
        $idx = -1
        for ($i = 0; $i -lt $state.Layouts.Count; $i++) { if ([string]$state.Layouts[$i].Id -eq $key) { $idx = $i; break } }
        if ($idx -lt 0) { for ($i = 0; $i -lt $state.Layouts.Count; $i++) { if ($state.Layouts[$i].Code -ieq $key) { $idx = $i; break } } }
        if ($idx -lt 0) { for ($i = 0; $i -lt $cboLayout.Items.Count; $i++) { if ([string]$cboLayout.Items[$i] -like "*$text*") { $idx = $i; break } } }
        if ($idx -lt 0) {
            [System.Windows.Forms.MessageBox]::Show("Khong tim thay layout `"$text`".", "Chinh QR / Ngay") | Out-Null
            return
        }
        if ($cboLayout.SelectedIndex -eq $idx) { $cboLayout.Text = [string]$cboLayout.Items[$idx]; $canvas.Focus(); return }
        $cboLayout.SelectedIndex = $idx
    })

    $dlg.Add_Shown({
        $gd = $dlg.CreateGraphics()
        $state.Dpi = $gd.DpiX / 96.0
        $gd.Dispose()
        # sau khi scale ma lon hon man hinh thi phong to toan man hinh
        $wa = [System.Windows.Forms.Screen]::FromControl($dlg).WorkingArea
        if ($dlg.Width -gt $wa.Width -or $dlg.Height -gt $wa.Height) { $dlg.WindowState = "Maximized" }
        $state.Layouts = @(Get-QrDateLayouts)
        foreach ($l in $state.Layouts) {
            $extra = if ($l.QrCount -eq 0 -and $l.DateCount -eq 0) { ", chua co QR/ngay" } else { "" }
            [void]$cboLayout.Items.Add("$($l.Id) - $($l.Code) - $($l.Name) ($($l.Width)x$($l.Height), $($l.ThemeCount) frame$extra)")
        }
        # mo san layout dau tien co QR
        $first = 0
        for ($i = 0; $i -lt $state.Layouts.Count; $i++) { if ($state.Layouts[$i].QrCount -gt 0) { $first = $i; break } }
        if ($state.Layouts.Count -gt 0) { $cboLayout.SelectedIndex = $first }
    })
    $dlg.Add_Resize({ if ($null -ne $state.Layout) { $canvas.Invalidate() } })

    # Man hinh scale 125% / 150%: phong to vi tri / kich thuoc moi control theo DPI de chu khong bi cat
    # (dat sau khi da them het control thi moi scale ca control con)
    $dlg.AutoScaleDimensions = New-Object System.Drawing.SizeF(96, 96)
    $dlg.AutoScaleMode = [System.Windows.Forms.AutoScaleMode]::Dpi

    [void]$dlg.ShowDialog($form)

    foreach ($t in $state.Thumbs) { if ($null -ne $t.Box.Image) { $t.Box.Image.Dispose() }; $t.Base.Dispose() }
    if ($null -ne $state.Base) { $state.Base.Dispose() }
    if ($null -ne $state.Font) { $state.Font.Dispose() }
    $state.QrBitmap.Dispose()
    $state.Measure.Dispose()
    $state.DrawBase = $null
    $dlg.Dispose()
}

function Send-ToProcessAPI {
    param (
        [string]$transactionId,
        [string]$apiUrl,
        [string]$apiName,
        [string]$requestJson = ""
    )

    $json = $null

    try {
        if ([string]::IsNullOrWhiteSpace($requestJson)) {
            $json = Get-TransactionJson -transactionId $transactionId -apiName $apiName
        } else {
            # Edited retry JSON is sent directly and is never written to SQLite.
            $null = $requestJson | ConvertFrom-Json -ErrorAction Stop
            $json = $requestJson
        }

        if (-not $json) {
            [System.Windows.Forms.MessageBox]::Show("Transaction not found for $apiName!", "Error")
            return
        }

        $txtJson.Text = @"
===== $apiName REQUEST URL =====
$apiUrl

===== $apiName REQUEST BODY =====
$json

Sending API $apiName...
"@

        Write-ApiLog "$apiName REQUEST_URL=$apiUrl"
        Write-ApiLog "$apiName REQUEST_BODY=$json"

        $txtJson.Refresh()
        $requestStart = Get-Date
        $waitForm = Show-WaitForm -text "Sending $apiName...`r`nBE is generating, this can take a while. Please wait."
        $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            $response = Invoke-WebRequest `
                -Uri $apiUrl `
                -Method POST `
                -Body $json `
                -ContentType "application/json" `
                -UseBasicParsing
        } finally {
            $stopwatch.Stop()
            Close-WaitForm -waitForm $waitForm
            Write-ApiLog "$apiName DURATION=$([int]$stopwatch.Elapsed.TotalSeconds)s"
        }

        $responseCode = [int]$response.StatusCode
        $responseBody = $response.Content

        if ([string]::IsNullOrWhiteSpace($responseBody)) {
            $responseBody = "Empty response"
        }

        $logText = @"
===== $apiName REQUEST URL =====
$apiUrl

===== $apiName REQUEST BODY =====
$json

===== $apiName RESPONSE CODE =====
$responseCode

===== $apiName RESPONSE BODY =====
$responseBody
"@

        $txtJson.Text = $logText

        Write-ApiLog "$apiName RESPONSE_CODE=$responseCode"
        Write-ApiLog "$apiName RESPONSE_BODY=$responseBody"

        [System.Windows.Forms.MessageBox]::Show("$apiName completed successfully!`nResponse Code: $responseCode`nTime: $([int]$stopwatch.Elapsed.TotalSeconds)s", "Success")
    }
    catch {
        $responseCode = "Unknown"
        $responseBody = $_.Exception.Message

        if ($_.ErrorDetails -and $_.ErrorDetails.Message) {
            $responseBody = $_.ErrorDetails.Message
        }

        try {
            if ($_.Exception.Response -ne $null) {
                $responseCode = [int]$_.Exception.Response.StatusCode

                $stream = $_.Exception.Response.GetResponseStream()
                if ($stream -ne $null) {
                    $reader = New-Object System.IO.StreamReader($stream)
                    $body = $reader.ReadToEnd()

                    if (-not [string]::IsNullOrWhiteSpace($body)) {
                        $responseBody = $body
                    }

                    $reader.Close()
                }
            }
        } catch {
        }

        $logText = @"
===== $apiName REQUEST URL =====
$apiUrl

===== $apiName REQUEST BODY =====
$json

===== $apiName RESPONSE CODE =====
$responseCode

===== $apiName RESPONSE BODY =====
$responseBody
"@

        $txtJson.Text = $logText

        Write-ApiLog "$apiName ERROR_REQUEST_URL=$apiUrl"
        Write-ApiLog "$apiName ERROR_REQUEST_BODY=$json"
        Write-ApiLog "$apiName ERROR_RESPONSE_CODE=$responseCode"
        Write-ApiLog "$apiName ERROR_RESPONSE_BODY=$responseBody"

        # Detail of the error from the BE log (BE only returns a short message)
        if ($null -ne $requestStart) {
            $beLog = Get-BeErrorLog -since $requestStart
            $responseBody = "$responseBody`r`n`r`nBE log:`r`n$beLog"
            $txtJson.Text = "$logText`r`n`r`n===== BE LOG =====`r`n$beLog"
        }

        Show-ProcessRetryPopup `
            -transactionId $transactionId `
            -apiUrl $apiUrl `
            -apiName $apiName `
            -json $json `
            -responseCode $responseCode `
            -responseBody $responseBody
    }
}

function Remove-ImageFilterSuffix {
    param(
        [string]$json
    )

    # Use the original photo: drop everything after the first "_" (134393938321887466_f35.png -> 134393938321887466.png)
    $pattern = '_[^\\/]*(?=\.[^\\/.]+$)'

    try {
        $body = $json | ConvertFrom-Json -ErrorAction Stop

        if ($null -ne $body.listImages) {
            foreach ($image in @($body.listImages)) {
                if ($null -ne $image -and $null -ne $image.fileName) {
                    $image.fileName = ([string]$image.fileName) -replace $pattern, ''
                }
            }
        }

        # Selfbooth: listImages of each frame in photoPackageDetails
        if ($null -ne $body.photoPackageDetails) {
            foreach ($detail in @($body.photoPackageDetails)) {
                foreach ($image in @($detail.listImages)) {
                    if ($null -ne $image -and $null -ne $image.fileName) {
                        $image.fileName = ([string]$image.fileName) -replace $pattern, ''
                    }
                }
            }
        }

        return ($body | ConvertTo-Json -Depth 20)
    } catch {
        [System.Windows.Forms.MessageBox]::Show(
            "JSON is invalid: $($_.Exception.Message)",
            "Invalid JSON"
        )
        return $json
    }
}

function Show-ProcessRetryPopup {
    param(
        [string]$transactionId,
        [string]$apiUrl,
        [string]$apiName,
        [string]$json,
        [string]$responseCode,
        [string]$responseBody
    )

    $retryForm = New-Object System.Windows.Forms.Form
    $retryForm.Text = "$apiName failed - Edit JSON and retry"
    $retryForm.Size = New-Object System.Drawing.Size(900, 720)
    $retryForm.StartPosition = "CenterParent"
    $retryForm.Font = New-Object System.Drawing.Font("Segoe UI", 10)
    $retryForm.TopMost = $false
    $retryForm.ShowInTaskbar = $false

    $lblError = New-Object System.Windows.Forms.Label
    $lblError.Text = "Response code: $responseCode`r`n$responseBody"
    $lblError.Location = New-Object System.Drawing.Point(15, 15)
    $lblError.Size = New-Object System.Drawing.Size(850, 85)
    $lblError.AutoEllipsis = $true
    $retryForm.Controls.Add($lblError)

    $txtRetryJson = New-Object System.Windows.Forms.TextBox
    $txtRetryJson.Location = New-Object System.Drawing.Point(15, 110)
    $txtRetryJson.Size = New-Object System.Drawing.Size(850, 500)
    $txtRetryJson.Multiline = $true
    $txtRetryJson.ScrollBars = "Both"
    $txtRetryJson.WordWrap = $false
    $txtRetryJson.AcceptsTab = $true
    $txtRetryJson.Font = New-Object System.Drawing.Font("Consolas", 10)
    $txtRetryJson.Text = $json
    $retryForm.Controls.Add($txtRetryJson)

    $btnRemoveF1 = New-Object System.Windows.Forms.Button
    $btnRemoveF1.Text = "Remove filter"
    $btnRemoveF1.Location = New-Object System.Drawing.Point(15, 625)
    $btnRemoveF1.Size = New-Object System.Drawing.Size(140, 38)
    $retryForm.Controls.Add($btnRemoveF1)

    $btnRetry = New-Object System.Windows.Forms.Button
    $btnRetry.Text = "Send again"
    $btnRetry.Location = New-Object System.Drawing.Point(575, 625)
    $btnRetry.Size = New-Object System.Drawing.Size(140, 38)
    $retryForm.Controls.Add($btnRetry)

    $btnCloseRetry = New-Object System.Windows.Forms.Button
    $btnCloseRetry.Text = "Close"
    $btnCloseRetry.Location = New-Object System.Drawing.Point(725, 625)
    $btnCloseRetry.Size = New-Object System.Drawing.Size(140, 38)
    $retryForm.Controls.Add($btnCloseRetry)

    $btnRemoveF1.Add_Click({
        $txtRetryJson.Text = Remove-ImageFilterSuffix -json $txtRetryJson.Text
    })

    $btnRetry.Add_Click({
        try {
            $null = $txtRetryJson.Text | ConvertFrom-Json -ErrorAction Stop
        } catch {
            [System.Windows.Forms.MessageBox]::Show(
                "JSON is invalid: $($_.Exception.Message)",
                "Invalid JSON"
            )
            return
        }

        $editedJson = $txtRetryJson.Text
        $retryForm.Close()
        Send-ToProcessAPI `
            -transactionId $transactionId `
            -apiUrl $apiUrl `
            -apiName $apiName `
            -requestJson $editedJson
    })

    $btnCloseRetry.Add_Click({
        $retryForm.Close()
    })

    [void]$retryForm.ShowDialog($form)
}

function Send-ToProcessImageAPI {
    param(
        [string]$transactionId
    )

    Send-ToProcessAPI `
        -transactionId $transactionId `
        -apiUrl "http://localhost:8088/api/file/processimage" `
        -apiName "ProcessImage"
}

# Normal (non-selfbooth) transaction: show the photos chosen for the frame first (same picker as
# selfbooth, 1 frame), let the user check / change / rotate / flip, then send ProcessImage.
function Start-ProcessImageWithPreview {
    param(
        [string]$transactionId
    )

    $json = Get-TransactionJson -transactionId $transactionId -apiName "ProcessImage"
    if (-not $json) {
        [System.Windows.Forms.MessageBox]::Show("Transaction not found for ProcessImage!", "Error")
        return
    }

    $body = $json | ConvertFrom-Json
    $detail = [pscustomobject]@{
        frameId = $body.frameId
        LayoutId = $body.layoutId
        themeDetailId = $body.themeDetailId
        listImages = @($body.listImages)
    }
    $pickerBody = [pscustomobject]@{
        listImages = @($body.listImages)
        photoPackageDetails = @($detail)
    }

    $picked = Show-PhotoPickerPopup -transactionId $transactionId -json ($pickerBody | ConvertTo-Json -Depth 20) -applyText "T$([char]0x1EA1)o $([char]0x1EA3)nh"
    if (-not $picked) {
        return
    }

    $body.listImages = @(($picked | ConvertFrom-Json).listImages)
    Send-ToProcessAPI `
        -transactionId $transactionId `
        -apiUrl "http://localhost:8088/api/file/processimage" `
        -apiName "ProcessImage" `
        -requestJson ($body | ConvertTo-Json -Depth 20)
}

function Send-ToProcessVideoAPI {
    param(
        [string]$transactionId
    )

    Send-ToProcessAPI `
        -transactionId $transactionId `
        -apiUrl "http://localhost:8088/api/file/processvideo" `
        -apiName "ProcessVideo"
}

function Show-ImagePopup {
    param(
        [string]$transactionId
    )

    # Frame 1 = {id}.png, selfbooth frame n = {id}_n.png
    $folder = "D:\Work\PhotoBooth\Image\$transactionId"
    $imagePaths = @()
    if (Test-Path $folder) {
        $pattern = "^" + [regex]::Escape($transactionId) + "(?:_(\d+))?\.png$"
        $imagePaths = @(Get-ChildItem -Path $folder -Filter "*.png" -File |
            Where-Object { $_.Name -match $pattern } |
            Sort-Object { if ($_.Name -match $pattern -and $Matches[1]) { [int]$Matches[1] } else { 1 } } |
            ForEach-Object { $_.FullName })
    }

    if ($imagePaths.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show("Image not found:`n$folder\$transactionId.png", "Error")
        return
    }

    $imgForm = New-Object System.Windows.Forms.Form
    $imgForm.Text = "Preview - $transactionId ($($imagePaths.Count) image)"
    $imgForm.Size = New-Object System.Drawing.Size([Math]::Min(1400, 120 + 420 * $imagePaths.Count), 700)
    $imgForm.StartPosition = "CenterParent"
    $imgForm.TopMost = $true

    $panel = New-Object System.Windows.Forms.FlowLayoutPanel
    $panel.Dock = [System.Windows.Forms.DockStyle]::Fill
    $panel.AutoScroll = $true
    $imgForm.Controls.Add($panel)

    foreach ($imagePath in $imagePaths) {
        $box = New-Object System.Windows.Forms.Panel
        $box.Size = New-Object System.Drawing.Size(400, 620)

        $pictureBox = New-Object System.Windows.Forms.PictureBox
        $pictureBox.Location = New-Object System.Drawing.Point(0, 0)
        $pictureBox.Size = New-Object System.Drawing.Size(400, 585)
        $pictureBox.SizeMode = [System.Windows.Forms.PictureBoxSizeMode]::Zoom

        # Load a copy so the file is not locked while the popup is open
        $stream = [System.IO.File]::OpenRead($imagePath)
        try {
            $img = [System.Drawing.Image]::FromStream($stream)
            $pictureBox.Image = New-Object System.Drawing.Bitmap($img)
            $img.Dispose()
        } finally {
            $stream.Close()
        }
        $box.Controls.Add($pictureBox)

        $lblName = New-Object System.Windows.Forms.Label
        $lblName.Text = [System.IO.Path]::GetFileName($imagePath)
        $lblName.Location = New-Object System.Drawing.Point(0, 590)
        $lblName.Size = New-Object System.Drawing.Size(400, 25)
        $lblName.Font = New-Object System.Drawing.Font("Segoe UI", 9)
        $box.Controls.Add($lblName)

        $panel.Controls.Add($box)
    }

    [void]$imgForm.ShowDialog()
}

function Get-TransactionJson {
    param(
        [string]$transactionId,
        [string]$apiName = "Export"
    )

    function Get-DbValue {
        param($reader, [string]$name, $defaultValue = $null)

        try {
            $index = $reader.GetOrdinal($name)
            $value = $reader.GetValue($index)

            if ($value -is [DBNull] -or $null -eq $value) {
                return $defaultValue
            }

            return $value
        } catch {
            return $defaultValue
        }
    }

    function Get-DbInt {
        param($reader, [string]$name, [int]$defaultValue = 0)

        $value = Get-DbValue -reader $reader -name $name -defaultValue $defaultValue

        try {
            if ($null -eq $value -or $value -eq '') {
                return $defaultValue
            }

            return [int]$value
        } catch {
            return $defaultValue
        }
    }

    function Get-DbDecimal {
        param($reader, [string]$name, [decimal]$defaultValue = 0)

        $value = Get-DbValue -reader $reader -name $name -defaultValue $defaultValue

        try {
            if ($null -eq $value -or $value -eq '') {
                return $defaultValue
            }

            return [decimal]$value
        } catch {
            return $defaultValue
        }
    }

    function Get-DbStringOrEmpty {
        param($reader, [string]$name)

        $value = Get-DbValue -reader $reader -name $name -defaultValue ""

        if ($null -eq $value -or $value -is [DBNull]) {
            return ""
        }

        return [string]$value
    }

    function Get-DbStringOrString {
        param($reader, [string]$name)

        $value = Get-DbValue -reader $reader -name $name -defaultValue "string"

        if ($null -eq $value -or $value -is [DBNull]) {
            return "string"
        }

        $text = [string]$value

        if ([string]::IsNullOrWhiteSpace($text)) {
            return "string"
        }

        return $text
    }

    function Get-DbBool {
        param($reader, [string]$name, [bool]$defaultValue = $false)

        $value = Get-DbValue -reader $reader -name $name -defaultValue $defaultValue

        if ($null -eq $value -or $value -is [DBNull] -or ($value -is [string] -and $value -eq '')) {
            return $defaultValue
        }

        try {
            if ($value -is [bool]) {
                return $value
            }

            if ($value -is [string]) {
                $v = $value.ToLower().Trim()
                return ($v -eq 'true' -or $v -eq '1')
            }

            return ([int]$value -eq 1)
        } catch {
            return $defaultValue
        }
    }

    $cmd = $global:SQLiteConnection.CreateCommand()
    $cmd.CommandText = "SELECT * FROM Transactions WHERE Id = @id LIMIT 1"
    $cmd.Parameters.Add((New-Object System.Data.SQLite.SQLiteParameter("@id", $transactionId))) | Out-Null

    $reader = $cmd.ExecuteReader()

    if (-not $reader.Read()) {
        $reader.Close()
        return $null
    }

    $themeId = Get-DbInt -reader $reader -name "ThemeId" -defaultValue 0
    $layoutId = Get-DbInt -reader $reader -name "LayoutId" -defaultValue 0

    # themeDetailId = LayoutThemes.Id theo ThemeId + LayoutId
    $themeDetailId = 0
    try {
        $themeDetailCmd = $global:SQLiteConnection.CreateCommand()
        $themeDetailCmd.CommandText = @"
SELECT Id
FROM LayoutThemes
WHERE ThemeId = @themeId
  AND LayoutId = @layoutId
LIMIT 1
"@

        $themeDetailCmd.Parameters.Add((New-Object System.Data.SQLite.SQLiteParameter("@themeId", $themeId))) | Out-Null
        $themeDetailCmd.Parameters.Add((New-Object System.Data.SQLite.SQLiteParameter("@layoutId", $layoutId))) | Out-Null

        $themeDetailValue = $themeDetailCmd.ExecuteScalar()

        if ($null -ne $themeDetailValue -and $themeDetailValue -ne [DBNull]::Value) {
            $themeDetailId = [int]$themeDetailValue
        }
    } catch {
        $themeDetailId = 0
    }

    # listImages comes from Transactions.Images
    $listImages = @()
    $imagesRaw = Get-DbStringOrEmpty -reader $reader -name "Images"

    if (-not [string]::IsNullOrWhiteSpace($imagesRaw)) {
        try {
            $parsedImages = $imagesRaw | ConvertFrom-Json

            if ($null -ne $parsedImages) {
                foreach ($img in @($parsedImages)) {
                    # flip null = no flip; BE FlipType: 0 = Horizontal (mirror), 1 = Vertical
                    $flipValue = $null
                    if ($img.PSObject.Properties.Name -contains "flip") {
                        if ($null -ne $img.flip -and $img.flip -ne '') {
                            $flipValue = [int]$img.flip
                        }
                    }

                    $listImages += [ordered]@{
                        fileName = if ($null -ne $img.fileName -and -not [string]::IsNullOrWhiteSpace([string]$img.fileName)) { [string]$img.fileName } else { "string" }
                        rotate = if ($null -ne $img.rotate -and $img.rotate -ne '') { [decimal]$img.rotate } else { 0.0 }
                        flip = $flipValue
                        isDigitalBackground = if ($null -ne $img.isDigitalBackground) { [bool]$img.isDigitalBackground } else { $false }
                        digitalBackgroundId = if ($null -ne $img.digitalBackgroundId -and $img.digitalBackgroundId -ne '') { [int]$img.digitalBackgroundId } else { 0 }
                    }
                }
            }
        } catch {
            $listImages = @()
        }
    }

    # listSticker:
    # - ProcessImage: always [] to avoid StickerMapper null when stickerId = 0
    # - ProcessVideo / Export: use real stickers only; do not add stickerId = 0
    $listSticker = @()

    if ($apiName -ne "ProcessImage") {
        try {
            $stickerCmd = $global:SQLiteConnection.CreateCommand()
            $stickerCmd.CommandText = @"
SELECT StickerId, Width, Height, AxisX, AxisY
FROM TransactionStickers
WHERE TransactionId = @id
"@
            $stickerCmd.Parameters.Add((New-Object System.Data.SQLite.SQLiteParameter("@id", $transactionId))) | Out-Null

            $stickerReader = $stickerCmd.ExecuteReader()

            while ($stickerReader.Read()) {
                $stickerId = Get-DbInt -reader $stickerReader -name "StickerId" -defaultValue 0

                if ($stickerId -gt 0) {
                    $listSticker += [ordered]@{
                        rotate = 0
                        stickerId = $stickerId
                        width = Get-DbInt -reader $stickerReader -name "Width" -defaultValue 0
                        height = Get-DbInt -reader $stickerReader -name "Height" -defaultValue 0
                        axisX = Get-DbInt -reader $stickerReader -name "AxisX" -defaultValue 0
                        axisY = Get-DbInt -reader $stickerReader -name "AxisY" -defaultValue 0
                    }
                }
            }

            $stickerReader.Close()
        } catch {
            $listSticker = @()
        }
    }

    $result = [ordered]@{
        code = Get-DbStringOrString -reader $reader -name "Code"
        PaymentMethod = Get-DbInt -reader $reader -name "PaymentMethod" -defaultValue 0
        frameId = Get-DbInt -reader $reader -name "FrameId" -defaultValue 0
        layoutId = $layoutId
        themeId = $themeId
        backgroundId = Get-DbInt -reader $reader -name "BackgroundId" -defaultValue 0
        filterId = Get-DbInt -reader $reader -name "FilterId" -defaultValue 0
        transactionId = Get-DbStringOrEmpty -reader $reader -name "Id"
        themeDetailId = $themeDetailId
        captureMode = Get-DbInt -reader $reader -name "CaptureMode" -defaultValue 0

        # SQLite may return INTEGER columns as Int64; normalize numerically.
        isFile = ((Get-DbInt -reader $reader -name "IsFile" -defaultValue 0) -ne 0)

        # 1 = Countdown c?? video
        isVideo = ((Get-DbInt -reader $reader -name "CaptureMode" -defaultValue 0) -eq 1)

        # Use an empty string when missing.
        voucherCode = Get-DbStringOrEmpty -reader $reader -name "VoucherCode"

        purchaseDuration = Get-DbInt -reader $reader -name "PurchaseDuration" -defaultValue 0
        captureDuration = Get-DbInt -reader $reader -name "CaptureDuration" -defaultValue 0
        editDuration = Get-DbInt -reader $reader -name "EditDuration" -defaultValue 0
        printNumber = Get-DbInt -reader $reader -name "PrintNumber" -defaultValue 0
        layoutAmount = Get-DbDecimal -reader $reader -name "LayoutAmount" -defaultValue 0
        printAmount = Get-DbDecimal -reader $reader -name "PrintAmount" -defaultValue 0
        discount = Get-DbDecimal -reader $reader -name "Discount" -defaultValue 0
        deposit = Get-DbDecimal -reader $reader -name "Deposit" -defaultValue 0

        pinCode = Get-DbStringOrEmpty -reader $reader -name "Pincode"

        refundAmount = Get-DbDecimal -reader $reader -name "RefundAmount" -defaultValue 0

        refundReason = Get-DbStringOrEmpty -reader $reader -name "RefundReason"

        # IsConfirmPolicy = 1 means true.
        isConfirmPolicy = Get-DbBool -reader $reader -name "IsConfirmPolicy" -defaultValue $false

        isSelfBooth = Get-DbBool -reader $reader -name "IsSelfBooth" -defaultValue $false

        listSticker = $listSticker
        listImages = $listImages

        promptTemplateId = Get-DbInt -reader $reader -name "PromptTemplateId" -defaultValue 0
        pinCodeDownload = Get-DbStringOrEmpty -reader $reader -name "PinCodeDownload"
        isLinkTransactionToZMA = Get-DbBool -reader $reader -name "IsLinkTransactionToZMA" -defaultValue $false
        CustomerPhoneNumber = Get-DbStringOrEmpty -reader $reader -name "CustomerPhoneNumber"
    }

    $reader.Close()

    return ($result | ConvertTo-Json -Depth 20)
}

# =========================
# Selfbooth (photo package flow)
# =========================
function Test-SQLiteTable {
    param(
        [string]$tableName
    )

    $cmd = $global:SQLiteConnection.CreateCommand()
    $cmd.CommandText = "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = @name"
    $cmd.Parameters.Add((New-Object System.Data.SQLite.SQLiteParameter("@name", $tableName))) | Out-Null
    return ([int64]$cmd.ExecuteScalar() -gt 0)
}

function Test-SelfBoothTransaction {
    param(
        [string]$transactionId
    )

    if (-not $global:HasPackageTable) {
        return $false
    }

    $cmd = $global:SQLiteConnection.CreateCommand()
    $cmd.CommandText = "SELECT COUNT(*) FROM TransactionPhotoPackageLayoutThemes WHERE TransactionId = @id"
    $cmd.Parameters.Add((New-Object System.Data.SQLite.SQLiteParameter("@id", $transactionId))) | Out-Null
    return ([int64]$cmd.ExecuteScalar() -gt 0)
}

function Get-SelfBoothFrames {
    param(
        [string]$transactionId
    )

    # 1 row per layout (BE groups 2 strips of the same 2x6 layout into 1 row, NumberOfPrint = total)
    $rows = @()
    $cmd = $global:SQLiteConnection.CreateCommand()
    $cmd.CommandText = @"
SELECT IFNULL(p.PhotoPackageId, 0) AS PhotoPackageId, IFNULL(p.LayoutId, 0) AS LayoutId,
       IFNULL(p.ThemeId, 0) AS ThemeId, IFNULL(p.NumberOfPrint, 0) AS NumberOfPrint,
       IFNULL(l.FrameId, 0) AS FrameId, IFNULL(l.Code, '') AS Code,
       IFNULL(l.Width, 0) AS Width, IFNULL(l.Height, 0) AS Height,
       (SELECT lt.Id FROM LayoutThemes lt WHERE lt.LayoutId = p.LayoutId AND lt.ThemeId = p.ThemeId LIMIT 1) AS ThemeDetailId,
       (SELECT COUNT(*) FROM LayoutPictures lp WHERE lp.LayoutId = p.LayoutId) AS PictureCount
FROM TransactionPhotoPackageLayoutThemes p
LEFT JOIN Layouts l ON l.Id = p.LayoutId
WHERE p.TransactionId = @id
ORDER BY p.Id
"@
    $cmd.Parameters.Add((New-Object System.Data.SQLite.SQLiteParameter("@id", $transactionId))) | Out-Null
    $reader = $cmd.ExecuteReader()
    while ($reader.Read()) {
        $width = [int]$reader["Width"]
        $height = [int]$reader["Height"]
        $rows += [pscustomobject]@{
            PhotoPackageId = [int]$reader["PhotoPackageId"]
            LayoutId = [int]$reader["LayoutId"]
            ThemeId = [int]$reader["ThemeId"]
            NumberOfPrint = [int]$reader["NumberOfPrint"]
            FrameId = [int]$reader["FrameId"]
            Code = [string]$reader["Code"]
            Width = $width
            Height = $height
            ThemeDetailId = if ($reader["ThemeDetailId"] -ne [DBNull]::Value) { [int]$reader["ThemeDetailId"] } else { 0 }
            PictureCount = [int]$reader["PictureCount"]
            Is2x6 = ([int]$reader["FrameId"] -eq 1)
            Landscape = ($width -gt $height)
            Files = New-Object System.Collections.ArrayList
        }
    }
    $reader.Close()

    if ($rows.Count -eq 0) {
        return @()
    }

    # Output files already generated by BE: {id}_QR.png = frame 1, {id}_n_QR.png = frame n
    $files = @()
    $folder = "D:\Work\PhotoBooth\Image\$transactionId"
    if (Test-Path $folder) {
        $pattern = "^" + [regex]::Escape($transactionId) + "(?:_(\d+))?_QR\.png$"
        foreach ($file in Get-ChildItem -Path $folder -Filter "*_QR.png" -File) {
            $match = [regex]::Match($file.Name, $pattern, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
            if (-not $match.Success) {
                continue
            }

            $outputIndex = if ($match.Groups[1].Success) { [int]$match.Groups[1].Value } else { 1 }
            $stream = [System.IO.File]::OpenRead($file.FullName)
            try {
                $img = [System.Drawing.Image]::FromStream($stream, $false, $false)
                $w = $img.Width
                $h = $img.Height
                $img.Dispose()
            } finally {
                $stream.Close()
            }

            $files += [pscustomobject]@{
                OutputIndex = $outputIndex
                Name = $file.Name
                Width = $w
                Height = $h
                Is2x6 = (([Math]::Min($w, $h) / [double][Math]::Max($w, $h)) -lt 0.45)
                Landscape = ($w -gt $h)
            }
        }
    }

    # Match each file to the layout with the same frame type / orientation and the closest size
    $frames = @()
    foreach ($file in @($files | Sort-Object OutputIndex)) {
        $candidates = @($rows | Where-Object { $_.Is2x6 -eq $file.Is2x6 -and ($_.Width -eq 0 -or $_.Landscape -eq $file.Landscape) })
        if ($candidates.Count -eq 0) {
            $candidates = @($rows | Where-Object { $_.Is2x6 -eq $file.Is2x6 })
        }
        if ($candidates.Count -eq 0) {
            continue
        }

        $row = $candidates | Sort-Object { [Math]::Abs($_.Width - $file.Width) + [Math]::Abs($_.Height - $file.Height) } | Select-Object -First 1
        $frame = [pscustomobject]@{
            Index = $file.OutputIndex - 1
            FileName = $file.Name
            Row = $row
            NumberOfPrint = 0
        }
        [void]$row.Files.Add($frame)
        $frames += $frame
    }

    # Number of frames per frame type, same as BE (TransactionService.SyncUpdateTransaction):
    # NumberOfLayout of PhotoPackageLayouts x (2x6 = 2 strips); no config = 1 layout per row.
    # The customer can pick the same layout twice (1 row in DB), so split the frames over the rows of that type.
    $hasPackageLayouts = Test-SQLiteTable -tableName "PhotoPackageLayouts"
    foreach ($group in @($rows | Group-Object FrameId)) {
        $groupRows = @($group.Group)
        $strips = if ($groupRows[0].Is2x6) { 2 } else { 1 }
        $numberOfLayout = 0
        if ($hasPackageLayouts) {
            # Old DB without NumberOfLayout column: same as BE, 1 layout per row
            try {
                $cmd = $global:SQLiteConnection.CreateCommand()
                $cmd.CommandText = "SELECT IFNULL(NumberOfLayout, 0) FROM PhotoPackageLayouts WHERE PhotoPackageId = @packageId AND FrameId = @frameId ORDER BY Id LIMIT 1"
                $cmd.Parameters.Add((New-Object System.Data.SQLite.SQLiteParameter("@packageId", $groupRows[0].PhotoPackageId))) | Out-Null
                $cmd.Parameters.Add((New-Object System.Data.SQLite.SQLiteParameter("@frameId", $groupRows[0].FrameId))) | Out-Null
                $value = $cmd.ExecuteScalar()
                if ($null -ne $value -and $value -ne [DBNull]::Value) {
                    $numberOfLayout = [int]$value
                }
            } catch {
                $numberOfLayout = 0
            }
        }

        $total = if ($numberOfLayout -gt 0) { $numberOfLayout * $strips } else { $groupRows.Count * $strips }
        $total = [Math]::Max($total, $groupRows.Count)
        $each = [int][Math]::Floor($total / $groupRows.Count)
        $remain = $total % $groupRows.Count
        for ($i = 0; $i -lt $groupRows.Count; $i++) {
            $groupRows[$i] | Add-Member -NotePropertyName Expected -NotePropertyValue ($each + $(if ($i -lt $remain) { 1 } else { 0 })) -Force
        }
    }

    # Frames not generated yet (missing {id}_n_QR.png)
    $nextIndex = if ($frames.Count -gt 0) { ($frames | Measure-Object -Property Index -Maximum).Maximum + 1 } else { 0 }
    foreach ($row in $rows) {
        $count = $row.Expected - $row.Files.Count
        for ($i = 0; $i -lt $count; $i++) {
            $frame = [pscustomobject]@{
                Index = $nextIndex
                FileName = ""
                Row = $row
                NumberOfPrint = 0
            }
            [void]$row.Files.Add($frame)
            $frames += $frame
            $nextIndex++
        }
    }

    # Split NumberOfPrint of each layout over its frames (each 2x6 strip = 1 print)
    foreach ($row in $rows) {
        $count = $row.Files.Count
        if ($count -eq 0) {
            continue
        }

        $each = [int][Math]::Floor($row.NumberOfPrint / $count)
        $remain = $row.NumberOfPrint % $count
        for ($i = 0; $i -lt $count; $i++) {
            $row.Files[$i].NumberOfPrint = $each + $(if ($i -lt $remain) { 1 } else { 0 })
        }
    }

    return @($frames | Sort-Object Index)
}

function Get-SelfBoothFramesText {
    param(
        [string]$transactionId,
        $frames
    )

    $lines = @("Frames (from TransactionPhotoPackageLayoutThemes + generated files):")
    foreach ($frame in $frames) {
        $type = if ($frame.Row.Is2x6) { "2x6" } else { "4x6" }
        $file = if ($frame.FileName) { $frame.FileName } else { "(not generated yet)" }
        $lines += "#$($frame.Index + 1) index=$($frame.Index) | $type | layout $($frame.Row.LayoutId) $($frame.Row.Code) | $($frame.Row.PictureCount) photos | theme $($frame.Row.ThemeId) | print $($frame.NumberOfPrint) | $file"
    }

    $lines += ""
    $lines += "Raw photos in transaction folder:"
    $folder = "D:\Work\PhotoBooth\Image\$transactionId"
    if (Test-Path $folder) {
        Get-ChildItem -Path $folder -File |
            Where-Object { $_.Extension -match '^\.(png|jpg|jpeg)$' -and -not $_.Name.StartsWith($transactionId) } |
            Sort-Object Name |
            ForEach-Object { $lines += $_.Name }
    }

    return ($lines -join "`r`n")
}

function Get-SelfBoothProcessJson {
    param(
        [string]$transactionId,
        [string]$apiName,
        $frames
    )

    $baseJson = Get-TransactionJson -transactionId $transactionId -apiName $apiName
    if (-not $baseJson) {
        return $null
    }

    $body = $baseJson | ConvertFrom-Json
    $listImages = @($body.listImages)
    $listSticker = @($body.listSticker)

    # DB only keeps listImages of frame 1 (Transactions.Images).
    # Other frames: fill up to the number of photos of the layout with raw photos not used yet,
    # then repeat the photos of frame 1. Check / edit listImages of each frame before sending.
    $folder = "D:\Work\PhotoBooth\Image\$transactionId"
    $filterSuffix = ""
    if ($listImages.Count -gt 0 -and [string]$listImages[0].fileName -match '^[^_\\/]+(_[^\\/]*)\.[^\\/.]+$') {
        $filterSuffix = $Matches[1]
    }

    $usedPhotos = New-Object System.Collections.Generic.HashSet[string]
    foreach ($image in $listImages) {
        [void]$usedPhotos.Add((([string]$image.fileName) -replace '_[^\\/]*(?=\.[^\\/.]+$)', ''))
    }

    $rawPhotos = @()
    if (Test-Path $folder) {
        $rawPhotos = @(Get-ChildItem -Path $folder -File |
            Where-Object { $_.Name -match '^\d+\.(png|jpg|jpeg)$' } |
            Sort-Object Name |
            ForEach-Object { $_.Name })
    }

    $details = @()
    $first = $true
    foreach ($frame in $frames) {
        if ($frame.NumberOfPrint -le 0) {
            continue
        }

        $need = $frame.Row.PictureCount
        if ($need -le 0) {
            $need = $listImages.Count
        }

        $frameImages = @()
        if ($first) {
            $frameImages = @($listImages)
        } else {
            foreach ($photo in $rawPhotos) {
                if ($frameImages.Count -ge $need) {
                    break
                }
                if ($usedPhotos.Contains($photo)) {
                    continue
                }

                [void]$usedPhotos.Add($photo)
                $fileName = $photo
                if ($filterSuffix) {
                    $filtered = [System.IO.Path]::GetFileNameWithoutExtension($photo) + $filterSuffix + [System.IO.Path]::GetExtension($photo)
                    if (Test-Path (Join-Path $folder $filtered)) {
                        $fileName = $filtered
                    }
                }

                $frameImages += [ordered]@{
                    fileName = $fileName
                    rotate = 0.0
                    flip = $null
                    isDigitalBackground = $false
                    digitalBackgroundId = 0
                }
            }
        }

        # Not enough photos: repeat the photos of frame 1
        $i = 0
        while ($frameImages.Count -lt $need -and $listImages.Count -gt 0) {
            $frameImages += $listImages[$i % $listImages.Count]
            $i++
        }

        # Stickers are only stored for frame 1; ProcessImage always sends [] (same as the old flow)
        $detailStickers = @()
        if ($apiName -eq "ProcessVideo" -and $first) {
            $detailStickers = $listSticker
        }

        $details += [ordered]@{
            PhotoPackageId = $frame.Row.PhotoPackageId
            frameId = $frame.Row.FrameId
            LayoutId = $frame.Row.LayoutId
            ThemeId = $frame.Row.ThemeId
            NumberOfPrint = $frame.NumberOfPrint
            themeDetailId = $frame.Row.ThemeDetailId
            filterId = $body.filterId
            listImages = $frameImages
            listSticker = $detailStickers
        }
        $first = $false
    }

    if ($details.Count -gt 0) {
        $body.frameId = $details[0].frameId
        $body.layoutId = $details[0].LayoutId
        $body.themeId = $details[0].ThemeId
        $body.themeDetailId = $details[0].themeDetailId
    }

    # BE sums NumberOfPrint of photoPackageDetails when printNumber = 0
    $body.printNumber = 0
    $body.isSelfBooth = $true
    $body | Add-Member -NotePropertyName photoPackageDetails -NotePropertyValue $details -Force

    return ($body | ConvertTo-Json -Depth 20)
}

function Get-SelfBoothPrintJson {
    param(
        [string]$transactionId,
        $frames
    )

    $isPrintingMatte = $false
    try {
        $cmd = $global:SQLiteConnection.CreateCommand()
        $cmd.CommandText = "SELECT IFNULL(IsPrintingMatte, 0) FROM Transactions WHERE Id = @id LIMIT 1"
        $cmd.Parameters.Add((New-Object System.Data.SQLite.SQLiteParameter("@id", $transactionId))) | Out-Null
        $value = $cmd.ExecuteScalar()
        $isPrintingMatte = ($null -ne $value -and $value -ne [DBNull]::Value -and [string]$value -match '^(1|true)$')
    } catch {
        $isPrintingMatte = $false
    }

    # BE prints 2 strips of the same 2x6 layout on 1 sheet; numberOfPrint of the first strip = number of sheets
    $items = @()
    foreach ($frame in $frames) {
        if ($frame.NumberOfPrint -le 0) {
            continue
        }

        $items += [ordered]@{
            photoPackageId = $frame.Row.PhotoPackageId
            layoutId = $frame.Row.LayoutId
            themeId = $frame.Row.ThemeId
            numberOfPrint = $frame.NumberOfPrint
            index = $frame.Index
            isPrintingMatte = $isPrintingMatte
        }
    }

    $body = [ordered]@{
        transactionId = $transactionId
        layoutId = if ($items.Count -gt 0) { $items[0].layoutId } else { 0 }
        numberOfImage = 1
        isSelfBooth = $true
        photoPackageLayoutThemes = $items
    }

    return ($body | ConvertTo-Json -Depth 20)
}

function Send-ToSelfBoothPrintAPI {
    param(
        [string]$requestJson,
        [string]$apiUrl = "http://localhost:8088/api/print/printimage"
    )

    try {
        $null = $requestJson | ConvertFrom-Json -ErrorAction Stop
        Write-ApiLog "SelfBoothPrint REQUEST_BODY=$requestJson"

        $waitForm = Show-WaitForm -text "Sending to printer...`r`nPlease wait."
        try {
            $response = Invoke-WebRequest `
                -Uri $apiUrl `
                -Method POST `
                -Body ([System.Text.Encoding]::UTF8.GetBytes($requestJson)) `
                -ContentType "application/json" `
                -UseBasicParsing
        } finally {
            Close-WaitForm -waitForm $waitForm
        }

        Write-ApiLog "SelfBoothPrint RESPONSE_CODE=$([int]$response.StatusCode)"
        $txtJson.Text = "===== SelfBoothPrint REQUEST BODY =====`r`n$requestJson`r`n`r`n===== RESPONSE =====`r`n$($response.Content)"
        [System.Windows.Forms.MessageBox]::Show("Print successfully!", "Success")
    } catch {
        $responseBody = $_.Exception.Message
        if ($_.ErrorDetails -and $_.ErrorDetails.Message) {
            $responseBody = $_.ErrorDetails.Message
        }

        Write-ApiLog "SelfBoothPrint ERROR=$responseBody"
        $txtJson.Text = "===== SelfBoothPrint REQUEST BODY =====`r`n$requestJson`r`n`r`n===== ERROR =====`r`n$responseBody"
        [System.Windows.Forms.MessageBox]::Show("Send error: $responseBody", "Error")
    }
}

function Get-LayoutPictureCount {
    param(
        [int]$layoutId
    )

    $cmd = $global:SQLiteConnection.CreateCommand()
    $cmd.CommandText = "SELECT COUNT(*) FROM LayoutPictures WHERE LayoutId = @layoutId"
    $cmd.Parameters.Add((New-Object System.Data.SQLite.SQLiteParameter("@layoutId", $layoutId))) | Out-Null
    return [int]$cmd.ExecuteScalar()
}

function Get-LayoutPreviewInfo {
    param(
        [int]$layoutId,
        [int]$themeDetailId
    )

    $info = @{
        Width = 0
        Height = 0
        Pictures = @()
        ThemePath = ""
    }

    $cmd = $global:SQLiteConnection.CreateCommand()
    $cmd.CommandText = "SELECT IFNULL(Width, 0), IFNULL(Height, 0) FROM Layouts WHERE Id = @layoutId LIMIT 1"
    $cmd.Parameters.Add((New-Object System.Data.SQLite.SQLiteParameter("@layoutId", $layoutId))) | Out-Null
    $reader = $cmd.ExecuteReader()
    if ($reader.Read()) {
        $info.Width = [int]$reader.GetValue(0)
        $info.Height = [int]$reader.GetValue(1)
    }
    $reader.Close()

    # Same order as BE (LayoutPictures ORDER BY OrderNo)
    $cmd = $global:SQLiteConnection.CreateCommand()
    $cmd.CommandText = "SELECT IFNULL(AxisX, 0), IFNULL(AxisY, 0), IFNULL(Width, 0), IFNULL(Height, 0) FROM LayoutPictures WHERE LayoutId = @layoutId ORDER BY OrderNo, Id"
    $cmd.Parameters.Add((New-Object System.Data.SQLite.SQLiteParameter("@layoutId", $layoutId))) | Out-Null
    $reader = $cmd.ExecuteReader()
    $pictures = @()
    while ($reader.Read()) {
        $pictures += ,@([int]$reader.GetValue(0), [int]$reader.GetValue(1), [int]$reader.GetValue(2), [int]$reader.GetValue(3))
    }
    $reader.Close()
    $info.Pictures = $pictures

    # Theme frame = FolderPhotoBooth + LayoutThemes.ImageUrl
    $cmd = $global:SQLiteConnection.CreateCommand()
    $cmd.CommandText = "SELECT ImageUrl FROM LayoutThemes WHERE Id = @id LIMIT 1"
    $cmd.Parameters.Add((New-Object System.Data.SQLite.SQLiteParameter("@id", $themeDetailId))) | Out-Null
    $imageUrl = $cmd.ExecuteScalar()
    if ($null -ne $imageUrl -and $imageUrl -ne [DBNull]::Value -and -not [string]::IsNullOrWhiteSpace([string]$imageUrl)) {
        $info.ThemePath = "D:\Work\PhotoBooth" + ([string]$imageUrl -replace '/', '\')
    }

    return $info
}

function Get-PhotoBaseName {
    param(
        [string]$fileName
    )

    # 134393938321887466_f35.png -> 134393938321887466.png
    return ($fileName -replace '_[^\\/]*(?=\.[^\\/.]+$)', '')
}

function Get-RotatedBitmap {
    param(
        $source,
        [int]$rotate,
        $flip
    )

    # Same order as BE GetAndRotateImage: rotate, then flip (0 = Horizontal, 1 = Vertical, null = none)
    $bitmap = New-Object System.Drawing.Bitmap($source)
    switch ((($rotate % 360) + 360) % 360) {
        90 { $bitmap.RotateFlip([System.Drawing.RotateFlipType]::Rotate90FlipNone) }
        180 { $bitmap.RotateFlip([System.Drawing.RotateFlipType]::Rotate180FlipNone) }
        270 { $bitmap.RotateFlip([System.Drawing.RotateFlipType]::Rotate270FlipNone) }
    }
    if ($null -ne $flip -and "$flip" -ne "") {
        if ([int]$flip -eq 1) {
            $bitmap.RotateFlip([System.Drawing.RotateFlipType]::RotateNoneFlipY)
        } else {
            $bitmap.RotateFlip([System.Drawing.RotateFlipType]::RotateNoneFlipX)
        }
    }
    return $bitmap
}

function Get-ScaledBitmapFromFile {
    param(
        [string]$path,
        [int]$maxSize
    )

    if (-not (Test-Path $path)) {
        return $null
    }

    # Read through a stream so the file is not locked
    $stream = [System.IO.File]::OpenRead($path)
    try {
        $img = [System.Drawing.Image]::FromStream($stream, $false, $false)
        $ratio = [Math]::Min(1.0, $maxSize / [double][Math]::Max($img.Width, $img.Height))
        $bitmap = New-Object System.Drawing.Bitmap($img, [int][Math]::Max(1, $img.Width * $ratio), [int][Math]::Max(1, $img.Height * $ratio))
        $img.Dispose()
        return $bitmap
    } catch {
        return $null
    } finally {
        $stream.Close()
    }
}

function Set-RoundedRegion {
    param(
        $control,
        [int]$radius
    )

    # Rounded corners for WinForms controls (no CSS in WinForms)
    $diameter = [Math]::Min($radius * 2, [Math]::Min($control.Width, $control.Height))
    $path = New-Object System.Drawing.Drawing2D.GraphicsPath
    $path.AddArc(0, 0, $diameter, $diameter, 180, 90)
    $path.AddArc($control.Width - $diameter, 0, $diameter, $diameter, 270, 90)
    $path.AddArc($control.Width - $diameter, $control.Height - $diameter, $diameter, $diameter, 0, 90)
    $path.AddArc(0, $control.Height - $diameter, $diameter, $diameter, 90, 90)
    $path.CloseFigure()
    $control.Region = New-Object System.Drawing.Region($path)
    $path.Dispose()
}

function New-FlatButton {
    param(
        [string]$text,
        [int]$x,
        [int]$y,
        [int]$width,
        [int]$height,
        $backColor,
        $foreColor,
        [float]$fontSize = 10,
        [int]$radius = 12
    )

    $button = New-Object System.Windows.Forms.Button
    $button.Text = $text
    $button.Location = New-Object System.Drawing.Point($x, $y)
    $button.Size = New-Object System.Drawing.Size($width, $height)
    $button.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $button.FlatAppearance.BorderSize = 0
    $button.BackColor = $backColor
    $button.ForeColor = $foreColor
    $button.Font = New-Object System.Drawing.Font("Segoe UI", $fontSize, [System.Drawing.FontStyle]::Bold)
    $button.Cursor = [System.Windows.Forms.Cursors]::Hand
    Set-RoundedRegion -control $button -radius $radius
    return $button
}

function Show-PhotoPickerPopup {
    param(
        [string]$transactionId,
        [string]$json,
        [string]$applyText = ""
    )

    $body = $json | ConvertFrom-Json
    $details = @($body.photoPackageDetails)
    if ($details.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show("JSON kh$([char]0x00F4)ng c$([char]0x00F3) photoPackageDetails!", "L$([char]0x1ED7)i")
        return $null
    }

    $folder = "D:\Work\PhotoBooth\Image\$transactionId"
    if (-not (Test-Path $folder)) {
        [System.Windows.Forms.MessageBox]::Show("Kh$([char]0x00F4)ng th$([char]0x1EA5)y th$([char]0x01B0) m$([char]0x1EE5)c:`n$folder", "L$([char]0x1ED7)i")
        return $null
    }

    # Photos of the transaction, same naming as BE: {n}.png original, {n}_f1.png smooth, {n}_f{filterId}.png filter
    $allFiles = @(Get-ChildItem -Path $folder -File | Sort-Object Name | ForEach-Object { $_.Name })
    $originalFiles = @($allFiles | Where-Object { $_ -match '^\d+\.(png|jpg|jpeg)$' })
    $smoothFiles = @($allFiles | Where-Object { $_ -match '^\d+_f1\.(png|jpg|jpeg)$' })
    $filterFiles = @($allFiles | Where-Object { $_ -match '^\d+_f[^\\/]+\.(png|jpg|jpeg)$' -and $_ -notmatch '^\d+_f1\.(png|jpg|jpeg)$' })

    # Photo info already in the JSON (by original photo, any version)
    $imageInfo = @{}
    foreach ($image in @($body.listImages) + @($details | ForEach-Object { @($_.listImages) })) {
        if ($null -ne $image -and $null -ne $image.fileName) {
            $key = Get-PhotoBaseName -fileName ([string]$image.fileName)
            if (-not $imageInfo.ContainsKey($key)) {
                $imageInfo[$key] = $image
            }
        }
    }

    $state = @{
        Frames = New-Object System.Collections.ArrayList
        Frame = 0
        Slot = 0
        Result = $null
        Edits = @{}
        Photos = @{}
        Thumbs = New-Object System.Collections.ArrayList
        PreviewScale = 1.0
        Updating = $false
    }

    # Rotate / flip are kept per original photo (like the FE)
    foreach ($key in @($imageInfo.Keys)) {
        $old = $imageInfo[$key]
        $state.Edits[$key] = @{
            Rotate = if ($null -ne $old.rotate) { [int]$old.rotate } else { 0 }
            Flip = if ($null -ne $old.flip -and "$($old.flip)" -ne "") { [int]$old.flip } else { $null }
        }
    }

    $number = 1
    foreach ($detail in $details) {
        $preview = Get-LayoutPreviewInfo -layoutId ([int]$detail.LayoutId) -themeDetailId ([int]$detail.themeDetailId)
        $current = @(@($detail.listImages) | Where-Object { $null -ne $_ } | ForEach-Object { [string]$_.fileName })
        $need = @($preview.Pictures).Count
        if ($need -le 0) {
            $need = [Math]::Max(1, $current.Count)
        }

        $slots = New-Object System.Collections.ArrayList
        for ($i = 0; $i -lt $need; $i++) {
            [void]$slots.Add($(if ($i -lt $current.Count) { $current[$i] } else { "" }))
        }

        $type = if ([int]$detail.frameId -eq 1) { "2x6" } else { "4x6" }
        [void]$state.Frames.Add(@{
            Label = "Khung $number - $type - layout $($detail.LayoutId)"
            Slots = $slots
            Preview = $preview
            Theme = $null
        })
        $number++
    }

    # Colors like the FE screen
    $pink = [System.Drawing.Color]::FromArgb(240, 128, 150)
    $darkPink = [System.Drawing.Color]::FromArgb(150, 45, 80)
    $darkBg = [System.Drawing.Color]::FromArgb(36, 29, 35)
    $cardBg = [System.Drawing.Color]::FromArgb(58, 49, 56)
    $pillBg = [System.Drawing.Color]::FromArgb(70, 70, 70)
    $pillActive = [System.Drawing.Color]::FromArgb(15, 15, 15)
    $softText = [System.Drawing.Color]::FromArgb(200, 190, 198)
    $white = [System.Drawing.Color]::White

    $pickerForm = New-Object System.Windows.Forms.Form
    $pickerForm.Text = "Ch$([char]0x1ECD)n $([char]0x1EA3)nh - $transactionId"
    $pickerForm.Size = New-Object System.Drawing.Size(1400, 930)
    $pickerForm.StartPosition = "CenterParent"
    $pickerForm.Font = New-Object System.Drawing.Font("Segoe UI", 10)
    $pickerForm.BackColor = $darkBg
    $pickerForm.ForeColor = $white
    $pickerForm.ShowInTaskbar = $false

    $lblTitle = New-Object System.Windows.Forms.Label
    $lblTitle.Text = "CH$([char]0x1ECC)N $([char]0x1EA2)NH"
    $lblTitle.Font = New-Object System.Drawing.Font("Segoe UI", 26, [System.Drawing.FontStyle]::Bold)
    $lblTitle.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $lblTitle.Location = New-Object System.Drawing.Point(0, 5)
    $lblTitle.Size = New-Object System.Drawing.Size(1385, 55)
    $pickerForm.Controls.Add($lblTitle)

    $cboFrames = New-Object System.Windows.Forms.ComboBox
    $cboFrames.DropDownStyle = "DropDownList"
    $cboFrames.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $cboFrames.BackColor = $cardBg
    $cboFrames.ForeColor = $white
    $cboFrames.Location = New-Object System.Drawing.Point(20, 70)
    $cboFrames.Size = New-Object System.Drawing.Size(420, 32)
    $cboFrames.Font = New-Object System.Drawing.Font("Segoe UI", 11, [System.Drawing.FontStyle]::Bold)
    $pickerForm.Controls.Add($cboFrames)

    $previewBox = New-Object System.Windows.Forms.PictureBox
    $previewBox.Location = New-Object System.Drawing.Point(20, 112)
    $previewBox.Size = New-Object System.Drawing.Size(420, 640)
    $previewBox.SizeMode = [System.Windows.Forms.PictureBoxSizeMode]::Zoom
    $previewBox.BackColor = $darkBg
    $previewBox.Cursor = [System.Windows.Forms.Cursors]::Hand
    $pickerForm.Controls.Add($previewBox)

    $lblSlotInfo = New-Object System.Windows.Forms.Label
    $lblSlotInfo.Location = New-Object System.Drawing.Point(20, 760)
    $lblSlotInfo.Size = New-Object System.Drawing.Size(420, 25)
    $lblSlotInfo.ForeColor = $softText
    $pickerForm.Controls.Add($lblSlotInfo)

    $btnClearSlot = New-FlatButton -text "Xo$([char]0x00E1) $([char]0x00F4)" -x 20 -y 795 -width 130 -height 40 -backColor $cardBg -foreColor $white
    $pickerForm.Controls.Add($btnClearSlot)

    $btnClearFrame = New-FlatButton -text "Xo$([char]0x00E1) c$([char]0x1EA3) khung" -x 160 -y 795 -width 150 -height 40 -backColor $cardBg -foreColor $white
    $pickerForm.Controls.Add($btnClearFrame)

    # Pill tab bar like the FE: Anh filter / Anh min da / Anh goc
    $tabBar = New-Object System.Windows.Forms.Panel
    $tabBar.Location = New-Object System.Drawing.Point(685, 70)
    $tabBar.Size = New-Object System.Drawing.Size(480, 46)
    $tabBar.BackColor = $pillBg
    Set-RoundedRegion -control $tabBar -radius 22
    $pickerForm.Controls.Add($tabBar)

    $photoArea = New-Object System.Windows.Forms.Panel
    $photoArea.Location = New-Object System.Drawing.Point(465, 130)
    $photoArea.Size = New-Object System.Drawing.Size(910, 620)
    $photoArea.BackColor = $darkBg
    $pickerForm.Controls.Add($photoArea)

    # Same order as the FE
    $tabDefs = @(
        @{ Title = "$([char]0x1EA2)nh filter ($($filterFiles.Count))"; Files = $filterFiles },
        @{ Title = "$([char]0x1EA2)nh m$([char]0x1ECB)n da ($($smoothFiles.Count))"; Files = $smoothFiles },
        @{ Title = "$([char]0x1EA2)nh g$([char]0x1ED1)c ($($originalFiles.Count))"; Files = $originalFiles }
    )
    $photoPanels = @()
    $tabButtons = @()
    for ($t = 0; $t -lt $tabDefs.Count; $t++) {
        $flow = New-Object System.Windows.Forms.FlowLayoutPanel
        $flow.Dock = [System.Windows.Forms.DockStyle]::Fill
        $flow.AutoScroll = $true
        $flow.BackColor = $darkBg
        $flow.Visible = $false
        $flow.Tag = @{ Files = $tabDefs[$t].Files; Loaded = $false }
        $photoArea.Controls.Add($flow)
        $photoPanels += $flow

        $tabButton = New-FlatButton -text $tabDefs[$t].Title -x (4 + 158 * $t) -y 4 -width 154 -height 38 -backColor $pillBg -foreColor $white -fontSize 10.5 -radius 19
        $tabButton.Tag = $t
        $tabButton.FlatAppearance.MouseOverBackColor = $pillActive
        $tabButton.Add_Click({ Show-PickerTab -index ([int]$this.Tag) })
        $tabBar.Controls.Add($tabButton)
        $tabButtons += $tabButton
    }

    $btnFlipAll = New-FlatButton -text "L$([char]0x1EAD)t to$([char]0x00E0)n b$([char]0x1ED9) $([char]0x1EA3)nh" -x 465 -y 760 -width 220 -height 42 -backColor $darkBg -foreColor $white -fontSize 13
    $btnFlipAll.FlatAppearance.MouseOverBackColor = $cardBg
    $pickerForm.Controls.Add($btnFlipAll)

    $lblHelp = New-Object System.Windows.Forms.Label
    $lblHelp.Text = "B$([char]0x1EA5)m $([char]0x1EA3)nh $([char]0x0111)$([char]0x1EC3) g$([char]0x1EAF)n v$([char]0x00E0)o $([char]0x00F4) $([char]0x0111)ang ch$([char]0x1ECD)n, b$([char]0x1EA5)m l$([char]0x1EA1)i $([char]0x0111)$([char]0x1EC3) b$([char]0x1ECF). B$([char]0x1EA5)m v$([char]0x00E0)o $([char]0x00F4) tr$([char]0x00EA)n khung $([char]0x0111)$([char]0x1EC3) ch$([char]0x1ECD)n $([char]0x00F4)."
    $lblHelp.Location = New-Object System.Drawing.Point(700, 772)
    $lblHelp.Size = New-Object System.Drawing.Size(675, 25)
    $lblHelp.ForeColor = $softText
    $pickerForm.Controls.Add($lblHelp)

    $btnApply = New-FlatButton -text "$([char]0x00C1)p d$([char]0x1EE5)ng" -x 1060 -y 820 -width 150 -height 46 -backColor $white -foreColor ([System.Drawing.Color]::Black) -fontSize 13 -radius 14
    if ($applyText) {
        $btnApply.Text = $applyText
    }
    $pickerForm.Controls.Add($btnApply)

    $btnCancelPicker = New-FlatButton -text "Hu$([char]0x1EF7)" -x 1225 -y 820 -width 150 -height 46 -backColor $cardBg -foreColor $white -fontSize 13 -radius 14
    $pickerForm.Controls.Add($btnCancelPicker)

    $toolTip = New-Object System.Windows.Forms.ToolTip

    function Get-PhotoEdit {
        param([string]$fileName)

        $key = Get-PhotoBaseName -fileName $fileName
        if (-not $state.Edits.ContainsKey($key)) {
            $state.Edits[$key] = @{ Rotate = 0; Flip = $null }
        }
        return $state.Edits[$key]
    }

    function Get-PreviewPhoto {
        param([string]$fileName)

        if (-not $state.Photos.ContainsKey($fileName)) {
            $state.Photos[$fileName] = Get-ScaledBitmapFromFile -path (Join-Path $folder $fileName) -maxSize 900
        }
        return $state.Photos[$fileName]
    }

    function Update-ThumbImage {
        param($thumb)

        $edit = Get-PhotoEdit -fileName $thumb.FileName
        $old = $thumb.Picture.Image
        $thumb.Picture.Image = Get-RotatedBitmap -source $thumb.Thumb -rotate $edit.Rotate -flip $edit.Flip
        if ($null -ne $old) {
            $old.Dispose()
        }
    }

    function Add-PickerThumbnails {
        param($panel)

        $panel.SuspendLayout()
        foreach ($fileName in $panel.Tag.Files) {
            # Rounded card like the FE; pink background = photo used in the current frame
            $box = New-Object System.Windows.Forms.Panel
            $box.Size = New-Object System.Drawing.Size(214, 196)
            $box.Margin = New-Object System.Windows.Forms.Padding(8)
            $box.BackColor = $cardBg
            $box.Tag = $fileName
            $box.Cursor = [System.Windows.Forms.Cursors]::Hand
            Set-RoundedRegion -control $box -radius 16

            $pictureBox = New-Object System.Windows.Forms.PictureBox
            $pictureBox.Location = New-Object System.Drawing.Point(7, 7)
            $pictureBox.Size = New-Object System.Drawing.Size(200, 140)
            $pictureBox.SizeMode = [System.Windows.Forms.PictureBoxSizeMode]::Zoom
            $pictureBox.BackColor = $cardBg
            $pictureBox.Tag = $fileName
            $box.Controls.Add($pictureBox)

            # Slot number(s) of the photo in the current frame, round pink badge like the FE
            $badge = New-Object System.Windows.Forms.Label
            $badge.Location = New-Object System.Drawing.Point(6, 6)
            $badge.Size = New-Object System.Drawing.Size(30, 30)
            $badge.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
            $badge.BackColor = $pink
            $badge.ForeColor = $white
            $badge.Font = New-Object System.Drawing.Font("Segoe UI", 11, [System.Drawing.FontStyle]::Bold)
            $badge.Visible = $false
            $badge.Tag = $fileName
            $pictureBox.Controls.Add($badge)

            # Round pink rotate / flip buttons under the photo
            $btnRotate = New-FlatButton -text ([string][char]0x21BB) -x 66 -y 152 -width 36 -height 36 -backColor $pink -foreColor $white -fontSize 14 -radius 18
            $btnRotate.Font = New-Object System.Drawing.Font("Segoe UI Symbol", 14, [System.Drawing.FontStyle]::Bold)
            $btnRotate.Tag = $fileName
            $box.Controls.Add($btnRotate)
            $toolTip.SetToolTip($btnRotate, "Xoay 90 $([char]0x0111)$([char]0x1ED9)")

            $btnFlip = New-FlatButton -text ([string][char]0x21C6) -x 112 -y 152 -width 36 -height 36 -backColor $pink -foreColor $white -fontSize 14 -radius 18
            $btnFlip.Font = New-Object System.Drawing.Font("Segoe UI Symbol", 14, [System.Drawing.FontStyle]::Bold)
            $btnFlip.Tag = $fileName
            $box.Controls.Add($btnFlip)
            $toolTip.SetToolTip($btnFlip, "L$([char]0x1EAD)t $([char]0x1EA3)nh")

            $toolTip.SetToolTip($pictureBox, $fileName)

            foreach ($control in @($box, $pictureBox, $badge)) {
                $control.Add_Click({ Select-PickerPhoto -fileName ([string]$this.Tag) })
            }
            $btnRotate.Add_Click({ Set-PickerPhotoEdit -fileName ([string]$this.Tag) -rotate })
            $btnFlip.Add_Click({ Set-PickerPhotoEdit -fileName ([string]$this.Tag) -flip })

            $thumb = @{
                FileName = $fileName
                Box = $box
                Picture = $pictureBox
                Badge = $badge
                Buttons = @($btnRotate, $btnFlip)
                Thumb = Get-ScaledBitmapFromFile -path (Join-Path $folder $fileName) -maxSize 220
            }
            if ($null -ne $thumb.Thumb) {
                Update-ThumbImage -thumb $thumb
            }
            [void]$state.Thumbs.Add($thumb)
            $panel.Controls.Add($box)
        }
        $panel.ResumeLayout()
    }

    function Update-PickerPreview {
        $frame = $state.Frames[$state.Frame]
        $info = $frame.Preview
        $old = $previewBox.Image
        $previewBox.Image = $null
        if ($null -ne $old) {
            $old.Dispose()
        }

        if ($info.Width -le 0 -or $info.Height -le 0) {
            return
        }

        $scale = [Math]::Min(1.0, 900.0 / [Math]::Max($info.Width, $info.Height))
        $state.PreviewScale = $scale
        $canvasWidth = [int]($info.Width * $scale)
        $canvasHeight = [int]($info.Height * $scale)
        $canvas = New-Object System.Drawing.Bitmap($canvasWidth, $canvasHeight)
        $graphics = [System.Drawing.Graphics]::FromImage($canvas)
        $graphics.Clear([System.Drawing.Color]::White)
        $graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBilinear
        $graphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias

        $pictures = @($info.Pictures)
        for ($i = 0; $i -lt $pictures.Count; $i++) {
            $p = $pictures[$i]
            $rect = New-Object System.Drawing.RectangleF(($p[0] * $scale), ($p[1] * $scale), ($p[2] * $scale), ($p[3] * $scale))
            $fileName = if ($i -lt $frame.Slots.Count) { $frame.Slots[$i] } else { "" }
            $source = if ($fileName) { Get-PreviewPhoto -fileName $fileName } else { $null }

            if ($null -ne $source) {
                $edit = Get-PhotoEdit -fileName $fileName
                $photo = Get-RotatedBitmap -source $source -rotate $edit.Rotate -flip $edit.Flip
                # Fill the slot and crop the center (preview only, BE crops by layout ratio)
                $dstRatio = $rect.Width / $rect.Height
                $srcRatio = $photo.Width / [double]$photo.Height
                if ($srcRatio -gt $dstRatio) {
                    $srcHeight = $photo.Height
                    $srcWidth = $srcHeight * $dstRatio
                } else {
                    $srcWidth = $photo.Width
                    $srcHeight = $srcWidth / $dstRatio
                }
                $srcRect = New-Object System.Drawing.RectangleF((($photo.Width - $srcWidth) / 2), (($photo.Height - $srcHeight) / 2), $srcWidth, $srcHeight)
                $graphics.DrawImage($photo, $rect, $srcRect, [System.Drawing.GraphicsUnit]::Pixel)
                $photo.Dispose()
            } else {
                $graphics.FillRectangle([System.Drawing.Brushes]::Gainsboro, $rect)
            }
        }

        # Theme frame on top
        if ($null -eq $frame.Theme -and $info.ThemePath) {
            $themeSource = Get-ScaledBitmapFromFile -path $info.ThemePath -maxSize 1200
            if ($null -ne $themeSource) {
                $frame.Theme = New-Object System.Drawing.Bitmap($themeSource, $canvasWidth, $canvasHeight)
                $themeSource.Dispose()
            }
        }
        if ($null -ne $frame.Theme) {
            $graphics.DrawImage($frame.Theme, 0, 0, $canvasWidth, $canvasHeight)
        }

        # Slot numbers and selected slot
        $badgeSize = [Math]::Max(22, [int]($canvasWidth / 14))
        $badgeFont = New-Object System.Drawing.Font("Segoe UI", [float]($badgeSize * 0.45), [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
        $badgeBrush = New-Object System.Drawing.SolidBrush($pink)
        $format = New-Object System.Drawing.StringFormat
        $format.Alignment = [System.Drawing.StringAlignment]::Center
        $format.LineAlignment = [System.Drawing.StringAlignment]::Center
        for ($i = 0; $i -lt $pictures.Count; $i++) {
            $p = $pictures[$i]
            $x = [float]($p[0] * $scale + 8)
            $y = [float]($p[1] * $scale + 8)
            $graphics.FillEllipse($badgeBrush, $x, $y, [float]$badgeSize, [float]$badgeSize)
            $graphics.DrawString([string]($i + 1), $badgeFont, [System.Drawing.Brushes]::White, (New-Object System.Drawing.RectangleF($x, $y, $badgeSize, $badgeSize)), $format)

            if ($i -eq $state.Slot) {
                $pen = New-Object System.Drawing.Pen([System.Drawing.Color]::Red, [float][Math]::Max(3, $canvasWidth / 120))
                $graphics.DrawRectangle($pen, [float]($p[0] * $scale), [float]($p[1] * $scale), [float]($p[2] * $scale), [float]($p[3] * $scale))
                $pen.Dispose()
            }
        }
        $format.Dispose()
        $badgeFont.Dispose()
        $badgeBrush.Dispose()
        $graphics.Dispose()

        $previewBox.Image = $canvas
    }

    function Update-Picker {
        $state.Updating = $true
        for ($f = 0; $f -lt $state.Frames.Count; $f++) {
            $frame = $state.Frames[$f]
            $filled = @($frame.Slots | Where-Object { $_ }).Count
            $text = "$($frame.Label) ($filled/$($frame.Slots.Count) $([char]0x1EA3)nh)"
            if ($cboFrames.Items.Count -le $f) {
                [void]$cboFrames.Items.Add($text)
            } elseif ([string]$cboFrames.Items[$f] -ne $text) {
                $cboFrames.Items[$f] = $text
            }
        }
        if ($cboFrames.SelectedIndex -ne $state.Frame) {
            $cboFrames.SelectedIndex = $state.Frame
        }
        $state.Updating = $false

        $frame = $state.Frames[$state.Frame]
        $current = if ($frame.Slots[$state.Slot]) { $frame.Slots[$state.Slot] } else { "(tr$([char]0x1ED1)ng)" }
        $lblSlotInfo.Text = "$([char]0x00D4) $([char]0x0111)ang ch$([char]0x1ECD)n: $($state.Slot + 1) / $($frame.Slots.Count) - $current"

        # Slot numbers on the photos of the current frame
        foreach ($thumb in $state.Thumbs) {
            $numbers = @()
            for ($i = 0; $i -lt $frame.Slots.Count; $i++) {
                if ($frame.Slots[$i] -eq $thumb.FileName) {
                    $numbers += ($i + 1)
                }
            }
            $text = $numbers -join ","
            if ($thumb.Badge.Text -ne $text) {
                $thumb.Badge.Text = $text
                $thumb.Badge.Width = [Math]::Max(30, 14 + 10 * $text.Length)
                Set-RoundedRegion -control $thumb.Badge -radius 15
            }
            $thumb.Badge.Visible = $numbers.Count -gt 0
            # Selected card: pink frame, dark pink buttons so they stay visible
            $selected = $numbers.Count -gt 0
            $thumb.Box.BackColor = if ($selected) { $pink } else { $cardBg }
            foreach ($button in $thumb.Buttons) {
                $button.BackColor = if ($selected) { $darkPink } else { $pink }
            }
        }

        Update-PickerPreview
    }

    function Select-PickerPhoto {
        param([string]$fileName)

        $frame = $state.Frames[$state.Frame]
        if ($frame.Slots.Count -eq 0) {
            return
        }

        $index = $frame.Slots.IndexOf($fileName)
        if ($index -ge 0) {
            # Click again = remove the photo, like the FE
            $frame.Slots[$index] = ""
            $state.Slot = $index
        } else {
            $frame.Slots[$state.Slot] = $fileName
            # Go to the next empty slot
            for ($step = 1; $step -le $frame.Slots.Count; $step++) {
                $next = ($state.Slot + $step) % $frame.Slots.Count
                if (-not $frame.Slots[$next]) {
                    $state.Slot = $next
                    break
                }
            }
        }

        Update-Picker
    }

    function Set-PickerPhotoEdit {
        param(
            [string]$fileName,
            [switch]$rotate,
            [switch]$flip
        )

        $edit = Get-PhotoEdit -fileName $fileName
        if ($rotate) {
            $edit.Rotate = ($edit.Rotate + 90) % 360
        }
        if ($flip) {
            $edit.Flip = if ($null -eq $edit.Flip) { 0 } else { $null }
        }

        # Every version (original / filter / smooth) of the same photo
        $key = Get-PhotoBaseName -fileName $fileName
        foreach ($thumb in $state.Thumbs) {
            if ((Get-PhotoBaseName -fileName $thumb.FileName) -eq $key -and $null -ne $thumb.Thumb) {
                Update-ThumbImage -thumb $thumb
            }
        }
        Update-PickerPreview
    }

    function Show-PickerTab {
        param([int]$index)

        for ($t = 0; $t -lt $photoPanels.Count; $t++) {
            $active = $t -eq $index
            $photoPanels[$t].Visible = $active
            $tabButtons[$t].BackColor = if ($active) { $pillActive } else { $pillBg }
        }

        $flow = $photoPanels[$index]
        if (-not $flow.Tag.Loaded) {
            $pickerForm.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
            Add-PickerThumbnails -panel $flow
            $flow.Tag.Loaded = $true
            $pickerForm.Cursor = [System.Windows.Forms.Cursors]::Default
            Update-Picker
        }
    }

    $cboFrames.Add_SelectedIndexChanged({
        if (-not $state.Updating -and $cboFrames.SelectedIndex -ge 0 -and $cboFrames.SelectedIndex -ne $state.Frame) {
            $state.Frame = $cboFrames.SelectedIndex
            $state.Slot = [Math]::Max(0, $state.Frames[$state.Frame].Slots.IndexOf(""))
            Update-Picker
        }
    })

    # Click a slot on the frame preview to select it
    $previewBox.Add_MouseClick({
        param($sender, $e)

        $img = $previewBox.Image
        if ($null -eq $img) {
            return
        }

        $ratio = [Math]::Min($previewBox.ClientSize.Width / [double]$img.Width, $previewBox.ClientSize.Height / [double]$img.Height)
        $offsetX = ($previewBox.ClientSize.Width - $img.Width * $ratio) / 2
        $offsetY = ($previewBox.ClientSize.Height - $img.Height * $ratio) / 2
        $x = ($e.X - $offsetX) / $ratio / $state.PreviewScale
        $y = ($e.Y - $offsetY) / $ratio / $state.PreviewScale

        $pictures = @($state.Frames[$state.Frame].Preview.Pictures)
        for ($i = 0; $i -lt $pictures.Count; $i++) {
            $p = $pictures[$i]
            if ($x -ge $p[0] -and $x -le ($p[0] + $p[2]) -and $y -ge $p[1] -and $y -le ($p[1] + $p[3])) {
                $state.Slot = $i
                Update-Picker
                break
            }
        }
    })

    $btnClearSlot.Add_Click({
        $state.Frames[$state.Frame].Slots[$state.Slot] = ""
        Update-Picker
    })

    $btnClearFrame.Add_Click({
        $frame = $state.Frames[$state.Frame]
        for ($i = 0; $i -lt $frame.Slots.Count; $i++) {
            $frame.Slots[$i] = ""
        }
        $state.Slot = 0
        Update-Picker
    })

    # Flip all photos: if any photo is not flipped, flip all; otherwise un-flip all
    $btnFlipAll.Add_Click({
        $bases = @(@($state.Thumbs | ForEach-Object { Get-PhotoBaseName -fileName $_.FileName }) +
            @($state.Frames | ForEach-Object { @($_.Slots | Where-Object { $_ } | ForEach-Object { Get-PhotoBaseName -fileName $_ }) }) | Select-Object -Unique)
        $anyNotFlipped = @($bases | Where-Object { $null -eq (Get-PhotoEdit -fileName $_).Flip }).Count -gt 0
        foreach ($key in $bases) {
            (Get-PhotoEdit -fileName $key).Flip = if ($anyNotFlipped) { 0 } else { $null }
        }
        foreach ($thumb in $state.Thumbs) {
            if ($null -ne $thumb.Thumb) {
                Update-ThumbImage -thumb $thumb
            }
        }
        Update-PickerPreview
    })

    $btnApply.Add_Click({
        $missing = @($state.Frames | Where-Object { @($_.Slots | Where-Object { -not $_ }).Count -gt 0 } | ForEach-Object { $_.Label })
        if ($missing.Count -gt 0) {
            $answer = [System.Windows.Forms.MessageBox]::Show(
                "C$([char]0x00E1)c khung c$([char]0x00F2)n $([char]0x00F4) tr$([char]0x1ED1)ng:`n$($missing -join "`n")`n`n$([char]0x00D4) tr$([char]0x1ED1)ng s$([char]0x1EBD) $([char]0x0111)$([char]0x1EC3) tr$([char]0x1EAF)ng tr$([char]0x00EA)n $([char]0x1EA3)nh. V$([char]0x1EAB)n $([char]0x00E1)p d$([char]0x1EE5)ng?",
                "C$([char]0x00F2)n $([char]0x00F4) tr$([char]0x1ED1)ng",
                [System.Windows.Forms.MessageBoxButtons]::YesNo)
            if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) {
                return
            }
        }

        for ($f = 0; $f -lt $details.Count; $f++) {
            $images = @()
            foreach ($fileName in @($state.Frames[$f].Slots | Where-Object { $_ })) {
                $edit = Get-PhotoEdit -fileName $fileName
                $old = $imageInfo[(Get-PhotoBaseName -fileName $fileName)]
                $images += [ordered]@{
                    fileName = $fileName
                    rotate = [decimal]$edit.Rotate
                    flip = $edit.Flip
                    isDigitalBackground = if ($null -ne $old -and $null -ne $old.isDigitalBackground) { [bool]$old.isDigitalBackground } else { $false }
                    digitalBackgroundId = if ($null -ne $old -and $null -ne $old.digitalBackgroundId) { [int]$old.digitalBackgroundId } else { 0 }
                }
            }
            $details[$f].listImages = $images
        }

        # Transaction photos = photos of frame 1 (same as the FE)
        $body.listImages = $details[0].listImages
        $body.photoPackageDetails = $details
        $state.Result = $body | ConvertTo-Json -Depth 20
        $pickerForm.Close()
    })

    $btnCancelPicker.Add_Click({
        $pickerForm.Close()
    })

    $pickerForm.Add_Shown({
        $state.Slot = [Math]::Max(0, $state.Frames[0].Slots.IndexOf(""))
        Update-Picker
        Show-PickerTab -index 0
        $pickerForm.ActiveControl = $previewBox
    })

    [void]$pickerForm.ShowDialog()

    # Release bitmaps
    foreach ($thumb in $state.Thumbs) {
        if ($null -ne $thumb.Thumb) { $thumb.Thumb.Dispose() }
        if ($null -ne $thumb.Picture.Image) { $thumb.Picture.Image.Dispose() }
    }
    foreach ($bitmap in @($state.Photos.Values)) {
        if ($null -ne $bitmap) { $bitmap.Dispose() }
    }
    foreach ($frame in $state.Frames) {
        if ($null -ne $frame.Theme) { $frame.Theme.Dispose() }
    }
    if ($null -ne $previewBox.Image) { $previewBox.Image.Dispose() }
    $pickerForm.Dispose()

    return $state.Result
}

function Show-SelfBoothJsonPopup {
    param(
        [string]$transactionId,
        [string]$mode,
        [string]$json,
        [string]$infoText
    )

    $sbForm = New-Object System.Windows.Forms.Form
    $sbForm.Text = "Selfbooth $mode - $transactionId"
    $sbForm.Size = New-Object System.Drawing.Size(1250, 760)
    $sbForm.StartPosition = "CenterParent"
    $sbForm.Font = New-Object System.Drawing.Font("Segoe UI", 10)
    $sbForm.ShowInTaskbar = $false

    $lblHint = New-Object System.Windows.Forms.Label
    $lblHint.Location = New-Object System.Drawing.Point(15, 10)
    $lblHint.Size = New-Object System.Drawing.Size(1200, 45)
    if ($mode -eq "Print") {
        $lblHint.Text = "Check numberOfPrint of each frame. 2 strips of the same 2x6 layout are printed on 1 sheet (numberOfPrint of the first strip = number of sheets)."
    } else {
        $lblHint.Text = "DB only stores the photos of frame 1. Other frames are filled with unused raw photos, then the photos of frame 1, up to the number of photos of the layout. Edit listImages of each frame if needed (raw photos are listed on the right)."
    }
    $sbForm.Controls.Add($lblHint)

    $txtSbJson = New-Object System.Windows.Forms.TextBox
    $txtSbJson.Location = New-Object System.Drawing.Point(15, 60)
    $txtSbJson.Size = New-Object System.Drawing.Size(760, 590)
    $txtSbJson.Multiline = $true
    $txtSbJson.ScrollBars = "Both"
    $txtSbJson.WordWrap = $false
    $txtSbJson.AcceptsTab = $true
    $txtSbJson.Font = New-Object System.Drawing.Font("Consolas", 10)
    $txtSbJson.Text = $json
    $sbForm.Controls.Add($txtSbJson)

    $txtSbInfo = New-Object System.Windows.Forms.TextBox
    $txtSbInfo.Location = New-Object System.Drawing.Point(785, 60)
    $txtSbInfo.Size = New-Object System.Drawing.Size(435, 590)
    $txtSbInfo.Multiline = $true
    $txtSbInfo.ScrollBars = "Both"
    $txtSbInfo.WordWrap = $false
    $txtSbInfo.ReadOnly = $true
    $txtSbInfo.Font = New-Object System.Drawing.Font("Consolas", 9)
    $txtSbInfo.Text = $infoText
    $sbForm.Controls.Add($txtSbInfo)

    if ($mode -ne "Print") {
        $btnSbRemoveFilter = New-Object System.Windows.Forms.Button
        $btnSbRemoveFilter.Text = "Remove filter"
        $btnSbRemoveFilter.Location = New-Object System.Drawing.Point(15, 665)
        $btnSbRemoveFilter.Size = New-Object System.Drawing.Size(140, 38)
        $sbForm.Controls.Add($btnSbRemoveFilter)

        $btnSbRemoveFilter.Add_Click({
            $txtSbJson.Text = Remove-ImageFilterSuffix -json $txtSbJson.Text
        })

        $btnSbChoosePhotos = New-Object System.Windows.Forms.Button
        $btnSbChoosePhotos.Text = "Choose photos"
        $btnSbChoosePhotos.Location = New-Object System.Drawing.Point(165, 665)
        $btnSbChoosePhotos.Size = New-Object System.Drawing.Size(160, 38)
        $sbForm.Controls.Add($btnSbChoosePhotos)

        $btnSbChoosePhotos.Add_Click({
            try {
                $null = $txtSbJson.Text | ConvertFrom-Json -ErrorAction Stop
            } catch {
                [System.Windows.Forms.MessageBox]::Show("JSON is invalid: $($_.Exception.Message)", "Invalid JSON")
                return
            }

            $newJson = Show-PhotoPickerPopup -transactionId $transactionId -json $txtSbJson.Text
            if ($newJson) {
                $txtSbJson.Text = $newJson
            }
        })
    }

    $btnSbSend = New-Object System.Windows.Forms.Button
    $btnSbSend.Text = "Send"
    $btnSbSend.Location = New-Object System.Drawing.Point(925, 665)
    $btnSbSend.Size = New-Object System.Drawing.Size(140, 38)
    $sbForm.Controls.Add($btnSbSend)

    $btnSbClose = New-Object System.Windows.Forms.Button
    $btnSbClose.Text = "Close"
    $btnSbClose.Location = New-Object System.Drawing.Point(1080, 665)
    $btnSbClose.Size = New-Object System.Drawing.Size(140, 38)
    $sbForm.Controls.Add($btnSbClose)

    $btnSbSend.Add_Click({
        try {
            $null = $txtSbJson.Text | ConvertFrom-Json -ErrorAction Stop
        } catch {
            [System.Windows.Forms.MessageBox]::Show(
                "JSON is invalid: $($_.Exception.Message)",
                "Invalid JSON"
            )
            return
        }

        $editedJson = $txtSbJson.Text
        $sbForm.Close()

        switch ($mode) {
            "ProcessImage" {
                Send-ToProcessAPI `
                    -transactionId $transactionId `
                    -apiUrl "http://localhost:8088/api/file/processimage" `
                    -apiName "ProcessImage" `
                    -requestJson $editedJson
            }
            "ProcessVideo" {
                Send-ToProcessAPI `
                    -transactionId $transactionId `
                    -apiUrl "http://localhost:8088/api/file/processvideo" `
                    -apiName "ProcessVideo" `
                    -requestJson $editedJson
            }
            "Print" {
                Send-ToSelfBoothPrintAPI -requestJson $editedJson
            }
        }
    })

    $btnSbClose.Add_Click({
        $sbForm.Close()
    })

    [void]$sbForm.ShowDialog($form)
}

function Get-BeErrorLog {
    param(
        [datetime]$since
    )

    # BE log4net file (Web.config): C:\log\FunStudio\yyyy.MM.dd.log
    $path = "C:\log\FunStudio\$($since.ToString('yyyy.MM.dd')).log"
    if (-not (Test-Path $path)) {
        return "(Kh$([char]0x00F4)ng th$([char]0x1EA5)y file log BE: $path)"
    }

    try {
        # BE keeps the file open, so open it with ReadWrite sharing
        $stream = [System.IO.File]::Open($path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::UTF8)
        $content = $reader.ReadToEnd()
        $reader.Close()
    } catch {
        return "(Kh$([char]0x00F4)ng $([char]0x0111)$([char]0x1ECD)c $([char]0x0111)$([char]0x01B0)$([char]0x1EE3)c log BE: $($_.Exception.Message))"
    }

    # ERROR entries written since the request started (+ their stack trace lines)
    $lines = New-Object System.Collections.ArrayList
    $take = $false
    foreach ($line in ($content -split "`r?`n")) {
        if ($line -match '^(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})') {
            $time = [datetime]::ParseExact($Matches[1], 'yyyy-MM-dd HH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture)
            $take = ($time -ge $since.AddSeconds(-2)) -and ($line -match ' ERROR ')
        }
        if ($take) {
            [void]$lines.Add($line)
        }
    }

    if ($lines.Count -eq 0) {
        return "(Log BE kh$([char]0x00F4)ng c$([char]0x00F3) d$([char]0x00F2)ng ERROR t$([char]0x1EEB) $($since.ToString('HH:mm:ss')))"
    }
    return (($lines | Select-Object -Last 60) -join "`r`n")
}

function Invoke-BeApi {
    param(
        [string]$apiName,
        [string]$apiUrl,
        [string]$json,
        [string]$waitText
    )

    $result = @{
        Ok = $false
        Code = "Unknown"
        Body = ""
        Seconds = 0
        BeLog = ""
    }

    $start = Get-Date
    Write-ApiLog "$apiName REQUEST_URL=$apiUrl"
    Write-ApiLog "$apiName REQUEST_BODY=$json"

    $waitForm = Show-WaitForm -text $waitText
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $response = Invoke-WebRequest `
            -Uri $apiUrl `
            -Method POST `
            -Body ([System.Text.Encoding]::UTF8.GetBytes($json)) `
            -ContentType "application/json; charset=utf-8" `
            -UseBasicParsing
        $result.Ok = $true
        $result.Code = [string][int]$response.StatusCode
        $result.Body = $response.Content
    } catch {
        $result.Body = $_.Exception.Message
        if ($_.ErrorDetails -and $_.ErrorDetails.Message) {
            $result.Body = $_.ErrorDetails.Message
        }
        try {
            if ($null -ne $_.Exception.Response) {
                $result.Code = [string][int]$_.Exception.Response.StatusCode
                $stream = $_.Exception.Response.GetResponseStream()
                if ($null -ne $stream) {
                    $reader = New-Object System.IO.StreamReader($stream)
                    $body = $reader.ReadToEnd()
                    $reader.Close()
                    if (-not [string]::IsNullOrWhiteSpace($body)) {
                        $result.Body = $body
                    }
                }
            }
        } catch {
        }
    } finally {
        $stopwatch.Stop()
        Close-WaitForm -waitForm $waitForm
    }

    $result.Seconds = [int]$stopwatch.Elapsed.TotalSeconds
    Write-ApiLog "$apiName RESPONSE_CODE=$($result.Code) DURATION=$($result.Seconds)s"
    Write-ApiLog "$apiName RESPONSE_BODY=$($result.Body)"

    if (-not $result.Ok) {
        $result.BeLog = Get-BeErrorLog -since $start
        Write-ApiLog "$apiName BE_LOG=$($result.BeLog)"
    }

    $txtJson.Text = @"
===== $apiName REQUEST URL =====
$apiUrl

===== $apiName REQUEST BODY =====
$json

===== $apiName RESPONSE ($($result.Code), $($result.Seconds)s) =====
$($result.Body)

===== BE LOG =====
$($result.BeLog)
"@
    return $result
}

function Show-ErrorDetail {
    param(
        [string]$title,
        $result,
        [switch]$allowEdit
    )

    $state = @{ Choice = "close" }

    $errForm = New-Object System.Windows.Forms.Form
    $errForm.Text = $title
    $errForm.Size = New-Object System.Drawing.Size(1000, 640)
    $errForm.StartPosition = "CenterParent"
    $errForm.Font = New-Object System.Drawing.Font("Segoe UI", 10)
    $errForm.BackColor = [System.Drawing.Color]::FromArgb(36, 29, 35)
    $errForm.ForeColor = [System.Drawing.Color]::White
    $errForm.ShowInTaskbar = $false

    $lblTitle = New-Object System.Windows.Forms.Label
    $lblTitle.Text = "$title - BE tr$([char]0x1EA3) v$([char]0x1EC1) m$([char]0x00E3) $($result.Code) sau $($result.Seconds)s"
    $lblTitle.Font = New-Object System.Drawing.Font("Segoe UI", 14, [System.Drawing.FontStyle]::Bold)
    $lblTitle.ForeColor = [System.Drawing.Color]::FromArgb(240, 128, 150)
    $lblTitle.Location = New-Object System.Drawing.Point(15, 10)
    $lblTitle.Size = New-Object System.Drawing.Size(955, 35)
    $errForm.Controls.Add($lblTitle)

    $txtDetail = New-Object System.Windows.Forms.TextBox
    $txtDetail.Location = New-Object System.Drawing.Point(15, 50)
    $txtDetail.Size = New-Object System.Drawing.Size(955, 480)
    $txtDetail.Multiline = $true
    $txtDetail.ReadOnly = $true
    $txtDetail.ScrollBars = "Both"
    $txtDetail.WordWrap = $false
    $txtDetail.BackColor = [System.Drawing.Color]::FromArgb(25, 20, 24)
    $txtDetail.ForeColor = [System.Drawing.Color]::White
    $txtDetail.Font = New-Object System.Drawing.Font("Consolas", 9.5)
    $txtDetail.Text = @"
BE tr$([char]0x1EA3) v$([char]0x1EC1):
$($result.Body)

L$([char]0x1ED7)i chi ti$([char]0x1EBF)t trong log BE:
$($result.BeLog)
"@
    $errForm.Controls.Add($txtDetail)

    $x = 15
    if ($allowEdit) {
        $btnEdit = New-FlatButton -text "S$([char]0x1EED)a l$([char]0x1EA1)i" -x $x -y 545 -width 150 -height 42 -backColor ([System.Drawing.Color]::White) -foreColor ([System.Drawing.Color]::Black) -fontSize 11
        $btnEdit.Add_Click({ $state.Choice = "edit"; $errForm.Close() })
        $errForm.Controls.Add($btnEdit)
        $x += 165
    }

    $btnCopy = New-FlatButton -text "Copy l$([char]0x1ED7)i" -x $x -y 545 -width 150 -height 42 -backColor ([System.Drawing.Color]::FromArgb(58, 49, 56)) -foreColor ([System.Drawing.Color]::White) -fontSize 11
    $btnCopy.Add_Click({ [System.Windows.Forms.Clipboard]::SetText($txtDetail.Text) })
    $errForm.Controls.Add($btnCopy)

    $btnClose = New-FlatButton -text "$([char]0x0110)$([char]0x00F3)ng" -x 820 -y 545 -width 150 -height 42 -backColor ([System.Drawing.Color]::FromArgb(58, 49, 56)) -foreColor ([System.Drawing.Color]::White) -fontSize 11
    $btnClose.Add_Click({ $state.Choice = "close"; $errForm.Close() })
    $errForm.Controls.Add($btnClose)

    $errForm.Add_Shown({ $txtDetail.SelectionStart = 0; $txtDetail.SelectionLength = 0; $errForm.ActiveControl = $btnClose })
    [void]$errForm.ShowDialog()
    $errForm.Dispose()
    return $state.Choice
}

function Show-GenResult {
    param(
        [string]$transactionId,
        [int]$outputCount,
        [string]$message
    )

    $state = @{ Choice = "close" }
    $pink = [System.Drawing.Color]::FromArgb(240, 128, 150)
    $darkBg = [System.Drawing.Color]::FromArgb(36, 29, 35)
    $cardBg = [System.Drawing.Color]::FromArgb(58, 49, 56)
    $white = [System.Drawing.Color]::White

    $resultForm = New-Object System.Windows.Forms.Form
    $resultForm.Text = "K$([char]0x1EBF)t qu$([char]0x1EA3) - $transactionId"
    $resultForm.Size = New-Object System.Drawing.Size(1400, 900)
    $resultForm.StartPosition = "CenterParent"
    $resultForm.Font = New-Object System.Drawing.Font("Segoe UI", 10)
    $resultForm.BackColor = $darkBg
    $resultForm.ForeColor = $white
    $resultForm.ShowInTaskbar = $false

    $lblTitle = New-Object System.Windows.Forms.Label
    $lblTitle.Text = "KI$([char]0x1EC2)M TRA $([char]0x1EA2)NH"
    $lblTitle.Font = New-Object System.Drawing.Font("Segoe UI", 24, [System.Drawing.FontStyle]::Bold)
    $lblTitle.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $lblTitle.Location = New-Object System.Drawing.Point(0, 5)
    $lblTitle.Size = New-Object System.Drawing.Size(1385, 50)
    $resultForm.Controls.Add($lblTitle)

    $lblMessage = New-Object System.Windows.Forms.Label
    $lblMessage.Text = $message
    $lblMessage.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $lblMessage.ForeColor = [System.Drawing.Color]::FromArgb(200, 190, 198)
    $lblMessage.Location = New-Object System.Drawing.Point(0, 55)
    $lblMessage.Size = New-Object System.Drawing.Size(1385, 25)
    $resultForm.Controls.Add($lblMessage)

    $flow = New-Object System.Windows.Forms.FlowLayoutPanel
    $flow.Location = New-Object System.Drawing.Point(20, 90)
    $flow.Size = New-Object System.Drawing.Size(1345, 690)
    $flow.AutoScroll = $true
    $flow.BackColor = $darkBg
    $resultForm.Controls.Add($flow)

    # Generated images: frame 1 = {id}.png, frame n = {id}_n.png
    $folder = "D:\Work\PhotoBooth\Image\$transactionId"
    $bitmaps = @()
    for ($n = 1; $n -le $outputCount; $n++) {
        $name = if ($n -eq 1) { "$transactionId.png" } else { "${transactionId}_$n.png" }
        $card = New-Object System.Windows.Forms.Panel
        $card.Size = New-Object System.Drawing.Size(320, 660)
        $card.Margin = New-Object System.Windows.Forms.Padding(8)
        $card.BackColor = $cardBg
        Set-RoundedRegion -control $card -radius 16

        $pictureBox = New-Object System.Windows.Forms.PictureBox
        $pictureBox.Location = New-Object System.Drawing.Point(10, 10)
        $pictureBox.Size = New-Object System.Drawing.Size(300, 600)
        $pictureBox.SizeMode = [System.Windows.Forms.PictureBoxSizeMode]::Zoom
        $bitmap = Get-ScaledBitmapFromFile -path (Join-Path $folder $name) -maxSize 1000
        if ($null -ne $bitmap) {
            $pictureBox.Image = $bitmap
            $bitmaps += $bitmap
        }
        $card.Controls.Add($pictureBox)

        $lblName = New-Object System.Windows.Forms.Label
        $lblName.Text = if ($null -ne $bitmap) { "Khung $n" } else { "Khung $n - KH$([char]0x00D4)NG C$([char]0x00D3) $([char]0x1EA2)NH" }
        $lblName.ForeColor = if ($null -ne $bitmap) { $white } else { $pink }
        $lblName.Font = New-Object System.Drawing.Font("Segoe UI", 11, [System.Drawing.FontStyle]::Bold)
        $lblName.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
        $lblName.Location = New-Object System.Drawing.Point(10, 618)
        $lblName.Size = New-Object System.Drawing.Size(300, 30)
        $card.Controls.Add($lblName)

        $flow.Controls.Add($card)
    }

    $btnPrint = New-FlatButton -text "In $([char]0x1EA3)nh" -x 20 -y 795 -width 170 -height 48 -backColor $white -foreColor ([System.Drawing.Color]::Black) -fontSize 13 -radius 14
    $btnPrint.Add_Click({ $state.Choice = "print"; $resultForm.Close() })
    $resultForm.Controls.Add($btnPrint)

    $btnVideo = New-FlatButton -text "T$([char]0x1EA1)o video + $([char]0x0111)$([char]0x1ED3)ng b$([char]0x1ED9)" -x 205 -y 795 -width 240 -height 48 -backColor $pink -foreColor $white -fontSize 12 -radius 14
    $btnVideo.Add_Click({ $state.Choice = "video"; $resultForm.Close() })
    $resultForm.Controls.Add($btnVideo)

    $btnEdit = New-FlatButton -text "S$([char]0x1EED)a l$([char]0x1EA1)i $([char]0x1EA3)nh" -x 460 -y 795 -width 170 -height 48 -backColor $cardBg -foreColor $white -fontSize 12 -radius 14
    $btnEdit.Add_Click({ $state.Choice = "edit"; $resultForm.Close() })
    $resultForm.Controls.Add($btnEdit)

    $btnClose = New-FlatButton -text "$([char]0x0110)$([char]0x00F3)ng" -x 1195 -y 795 -width 170 -height 48 -backColor $cardBg -foreColor $white -fontSize 12 -radius 14
    $btnClose.Add_Click({ $state.Choice = "close"; $resultForm.Close() })
    $resultForm.Controls.Add($btnClose)

    [void]$resultForm.ShowDialog()
    foreach ($bitmap in $bitmaps) {
        $bitmap.Dispose()
    }
    $resultForm.Dispose()
    return $state.Choice
}

function Show-SelfBoothPrintDialog {
    param(
        [string]$transactionId
    )

    while ($true) {
        $frames = Get-SelfBoothFrames -transactionId $transactionId
        if ($frames.Count -eq 0) {
            [System.Windows.Forms.MessageBox]::Show("Giao d$([char]0x1ECB)ch kh$([char]0x00F4)ng c$([char]0x00F3) d$([char]0x00F2)ng g$([char]0x00F3)i ch$([char]0x1EE5)p!", "L$([char]0x1ED7)i")
            return
        }

        $state = @{ Send = $false }
        $darkBg = [System.Drawing.Color]::FromArgb(36, 29, 35)
        $cardBg = [System.Drawing.Color]::FromArgb(58, 49, 56)
        $white = [System.Drawing.Color]::White

        $printForm = New-Object System.Windows.Forms.Form
        $printForm.Text = "In $([char]0x1EA3)nh - $transactionId"
        $printForm.Size = New-Object System.Drawing.Size(900, 760)
        $printForm.StartPosition = "CenterParent"
        $printForm.Font = New-Object System.Drawing.Font("Segoe UI", 10)
        $printForm.BackColor = $darkBg
        $printForm.ForeColor = $white
        $printForm.ShowInTaskbar = $false

        $lblTitle = New-Object System.Windows.Forms.Label
        $lblTitle.Text = "S$([char]0x1ED0) L$([char]0x01AF)$([char]0x1EE2)NG IN"
        $lblTitle.Font = New-Object System.Drawing.Font("Segoe UI", 22, [System.Drawing.FontStyle]::Bold)
        $lblTitle.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
        $lblTitle.Location = New-Object System.Drawing.Point(0, 5)
        $lblTitle.Size = New-Object System.Drawing.Size(885, 45)
        $printForm.Controls.Add($lblTitle)

        $lblHint = New-Object System.Windows.Forms.Label
        $lblHint.Text = "2 d$([char]0x1EA3)i c$([char]0x00F9)ng layout 2x6 in chung 1 t$([char]0x1EDD): s$([char]0x1ED1) l$([char]0x01B0)$([char]0x1EE3)ng c$([char]0x1EE7)a d$([char]0x1EA3)i $([char]0x0111)$([char]0x1EA7)u = s$([char]0x1ED1) t$([char]0x1EDD). $([char]0x0110)$([char]0x1EB7)t 0 $([char]0x0111)$([char]0x1EC3) b$([char]0x1ECF) kh$([char]0x00F4)ng in khung $([char]0x0111)$([char]0x00F3)."
        $lblHint.ForeColor = [System.Drawing.Color]::FromArgb(200, 190, 198)
        $lblHint.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
        $lblHint.Location = New-Object System.Drawing.Point(0, 50)
        $lblHint.Size = New-Object System.Drawing.Size(885, 25)
        $printForm.Controls.Add($lblHint)

        $flow = New-Object System.Windows.Forms.FlowLayoutPanel
        $flow.Location = New-Object System.Drawing.Point(20, 85)
        $flow.Size = New-Object System.Drawing.Size(845, 540)
        $flow.AutoScroll = $true
        $flow.FlowDirection = [System.Windows.Forms.FlowDirection]::TopDown
        $flow.WrapContents = $false
        $flow.BackColor = $darkBg
        $printForm.Controls.Add($flow)

        $folder = "D:\Work\PhotoBooth\Image\$transactionId"
        $inputs = @()
        $bitmaps = @()
        foreach ($frame in $frames) {
            $row = New-Object System.Windows.Forms.Panel
            $row.Size = New-Object System.Drawing.Size(815, 120)
            $row.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, 8)
            $row.BackColor = $cardBg
            Set-RoundedRegion -control $row -radius 12

            $pictureBox = New-Object System.Windows.Forms.PictureBox
            $pictureBox.Location = New-Object System.Drawing.Point(10, 10)
            $pictureBox.Size = New-Object System.Drawing.Size(150, 100)
            $pictureBox.SizeMode = [System.Windows.Forms.PictureBoxSizeMode]::Zoom
            if ($frame.FileName) {
                $bitmap = Get-ScaledBitmapFromFile -path (Join-Path $folder $frame.FileName) -maxSize 300
                if ($null -ne $bitmap) {
                    $pictureBox.Image = $bitmap
                    $bitmaps += $bitmap
                }
            }
            $row.Controls.Add($pictureBox)

            $type = if ($frame.Row.Is2x6) { "2x6" } else { "4x6" }
            $lblFrame = New-Object System.Windows.Forms.Label
            $lblFrame.Text = "Khung $($frame.Index + 1) - $type - layout $($frame.Row.LayoutId) $($frame.Row.Code)`r`n" + $(if ($frame.FileName) { $frame.FileName } else { "Ch$([char]0x01B0)a c$([char]0x00F3) $([char]0x1EA3)nh, c$([char]0x1EA7)n t$([char]0x1EA1)o $([char]0x1EA3)nh tr$([char]0x01B0)$([char]0x1EDB)c" })
            $lblFrame.Location = New-Object System.Drawing.Point(175, 25)
            $lblFrame.Size = New-Object System.Drawing.Size(470, 70)
            $row.Controls.Add($lblFrame)

            $numCopies = New-Object System.Windows.Forms.NumericUpDown
            $numCopies.Location = New-Object System.Drawing.Point(670, 40)
            $numCopies.Size = New-Object System.Drawing.Size(120, 40)
            $numCopies.Font = New-Object System.Drawing.Font("Segoe UI", 16, [System.Drawing.FontStyle]::Bold)
            $numCopies.Minimum = 0
            $numCopies.Maximum = 50
            $numCopies.Value = [Math]::Min(50, [Math]::Max(0, $frame.NumberOfPrint))
            $numCopies.TextAlign = [System.Windows.Forms.HorizontalAlignment]::Center
            $row.Controls.Add($numCopies)

            $inputs += @{ Frame = $frame; Input = $numCopies }
            $flow.Controls.Add($row)
        }

        $btnSend = New-FlatButton -text "In" -x 20 -y 645 -width 170 -height 48 -backColor $white -foreColor ([System.Drawing.Color]::Black) -fontSize 13 -radius 14
        $btnSend.Add_Click({ $state.Send = $true; $printForm.Close() })
        $printForm.Controls.Add($btnSend)

        $btnCancel = New-FlatButton -text "Hu$([char]0x1EF7)" -x 695 -y 645 -width 170 -height 48 -backColor $cardBg -foreColor $white -fontSize 12 -radius 14
        $btnCancel.Add_Click({ $printForm.Close() })
        $printForm.Controls.Add($btnCancel)

        [void]$printForm.ShowDialog()
        foreach ($item in $inputs) {
            $item.Frame.NumberOfPrint = [int]$item.Input.Value
        }
        foreach ($bitmap in $bitmaps) {
            $bitmap.Dispose()
        }
        $printForm.Dispose()

        if (-not $state.Send) {
            return
        }

        $printFrames = @($frames | Where-Object { $_.NumberOfPrint -gt 0 })
        if ($printFrames.Count -eq 0) {
            [System.Windows.Forms.MessageBox]::Show("Ch$([char]0x01B0)a c$([char]0x00F3) khung n$([char]0x00E0)o c$([char]0x00F3) s$([char]0x1ED1) l$([char]0x01B0)$([char]0x1EE3)ng in!", "In $([char]0x1EA3)nh")
            continue
        }

        $json = Get-SelfBoothPrintJson -transactionId $transactionId -frames $printFrames
        $result = Invoke-BeApi -apiName "SelfBoothPrint" -apiUrl "http://localhost:8088/api/print/printimage" -json $json -waitText "$([char]0x0110)ang g$([char]0x1EED)i l$([char]0x1EC7)nh in...`r`nVui l$([char]0x00F2)ng ch$([char]0x1EDD)."
        if ($result.Ok) {
            [System.Windows.Forms.MessageBox]::Show("$([char]0x0110)$([char]0x00E3) g$([char]0x1EED)i l$([char]0x1EC7)nh in ($($result.Seconds)s).", "In $([char]0x1EA3)nh")
            return
        }

        $choice = Show-ErrorDetail -title "In $([char]0x1EA3)nh l$([char]0x1ED7)i" -result $result -allowEdit
        if ($choice -ne "edit") {
            return
        }
    }
}

function Start-SelfBoothGenFlow {
    param(
        [string]$transactionId
    )

    $frames = Get-SelfBoothFrames -transactionId $transactionId
    if ($frames.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show("Giao d$([char]0x1ECB)ch kh$([char]0x00F4)ng c$([char]0x00F3) d$([char]0x00F2)ng g$([char]0x00F3)i ch$([char]0x1EE5)p!", "L$([char]0x1ED7)i")
        return
    }

    $json = Get-SelfBoothProcessJson -transactionId $transactionId -apiName "ProcessImage" -frames $frames
    if (-not $json) {
        [System.Windows.Forms.MessageBox]::Show("Kh$([char]0x00F4)ng th$([char]0x1EA5)y giao d$([char]0x1ECB)ch!", "L$([char]0x1ED7)i")
        return
    }

    :genLoop while ($true) {
        # 1. Choose photos of each frame
        $picked = Show-PhotoPickerPopup -transactionId $transactionId -json $json -applyText "T$([char]0x1EA1)o $([char]0x1EA3)nh"
        if (-not $picked) {
            return
        }
        $json = $picked
        $outputCount = @(($json | ConvertFrom-Json).photoPackageDetails).Count

        # 2. Generate images
        $result = Invoke-BeApi -apiName "ProcessImage" -apiUrl "http://localhost:8088/api/file/processimage" -json $json -waitText "$([char]0x0110)ang t$([char]0x1EA1)o $([char]0x1EA3)nh...`r`nBE $([char]0x0111)ang gh$([char]0x00E9)p $([char]0x1EA3)nh, c$([char]0x00F3) th$([char]0x1EC3) m$([char]0x1EA5)t m$([char]0x1ED9)t l$([char]0x00FA)c."
        if (-not $result.Ok) {
            $choice = Show-ErrorDetail -title "T$([char]0x1EA1)o $([char]0x1EA3)nh l$([char]0x1ED7)i" -result $result -allowEdit
            if ($choice -eq "edit") {
                continue genLoop
            }
            return
        }

        # 3. Check the result: print / video / edit again
        $message = "T$([char]0x1EA1)o $([char]0x1EA3)nh xong sau $($result.Seconds)s. Ki$([char]0x1EC3)m tra $([char]0x1EA3)nh r$([char]0x1ED3)i ch$([char]0x1ECD)n b$([char]0x01B0)$([char]0x1EDB)c ti$([char]0x1EBF)p theo."
        while ($true) {
            $choice = Show-GenResult -transactionId $transactionId -outputCount $outputCount -message $message
            switch ($choice) {
                "print" {
                    Show-SelfBoothPrintDialog -transactionId $transactionId
                    $message = "Ki$([char]0x1EC3)m tra $([char]0x1EA3)nh r$([char]0x1ED3)i ch$([char]0x1ECD)n b$([char]0x01B0)$([char]0x1EDB)c ti$([char]0x1EBF)p theo."
                }
                "video" {
                    # Same photos as the images; ProcessVideo also keeps the stickers of frame 1
                    $videoBody = (Get-SelfBoothProcessJson -transactionId $transactionId -apiName "ProcessVideo" -frames $frames) | ConvertFrom-Json
                    $imageBody = $json | ConvertFrom-Json
                    $videoDetails = @($imageBody.photoPackageDetails)
                    if (@($videoBody.photoPackageDetails).Count -gt 0) {
                        $videoDetails[0].listSticker = @($videoBody.photoPackageDetails)[0].listSticker
                    }
                    $videoBody.listImages = $imageBody.listImages
                    $videoBody.photoPackageDetails = $videoDetails
                    $videoJson = $videoBody | ConvertTo-Json -Depth 20

                    $videoResult = Invoke-BeApi -apiName "ProcessVideo" -apiUrl "http://localhost:8088/api/file/processvideo" -json $videoJson -waitText "$([char]0x0110)ang t$([char]0x1EA1)o video v$([char]0x00E0) $([char]0x0111)$([char]0x1ED3)ng b$([char]0x1ED9)...`r`nVui l$([char]0x00F2)ng ch$([char]0x1EDD)."
                    if ($videoResult.Ok) {
                        $message = "T$([char]0x1EA1)o video v$([char]0x00E0) $([char]0x0111)$([char]0x1ED3)ng b$([char]0x1ED9) xong sau $($videoResult.Seconds)s."
                    } else {
                        $choice = Show-ErrorDetail -title "T$([char]0x1EA1)o video l$([char]0x1ED7)i" -result $videoResult -allowEdit
                        if ($choice -eq "edit") {
                            continue genLoop
                        }
                        $message = "T$([char]0x1EA1)o video l$([char]0x1ED7)i, xem log ph$([char]0x00ED)a d$([char]0x01B0)$([char]0x1EDB)i c$([char]0x1EED)a s$([char]0x1ED5) ch$([char]0x00ED)nh."
                    }
                }
                "edit" {
                    continue genLoop
                }
                default {
                    return
                }
            }
        }
    }
}

function Start-SelfBoothAction {
    param(
        [string]$transactionId,
        [string]$mode
    )

    $frames = Get-SelfBoothFrames -transactionId $transactionId
    if ($frames.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show("No photo package rows for this transaction!", "Error")
        return
    }

    if ($mode -eq "Print") {
        $json = Get-SelfBoothPrintJson -transactionId $transactionId -frames $frames
    } else {
        $json = Get-SelfBoothProcessJson -transactionId $transactionId -apiName $mode -frames $frames
    }

    if (-not $json) {
        [System.Windows.Forms.MessageBox]::Show("Transaction not found!", "Error")
        return
    }

    $infoText = Get-SelfBoothFramesText -transactionId $transactionId -frames $frames
    Show-SelfBoothJsonPopup -transactionId $transactionId -mode $mode -json $json -infoText $infoText
}

function Load-Transactions {
    param (
        [string]$searchText = "",
        [string]$layoutFilter = "",
        [int]$page = 1,
        [bool]$refreshCount = $false
    )

    if ($refreshCount -or $global:TotalPages -lt 1) {
        $countCmd = $global:SQLiteConnection.CreateCommand()
        $countQuery = "SELECT COUNT(*) FROM Transactions WHERE 1=1"

        if ($searchText) {
            $countQuery += " AND Id LIKE @search"
            $countCmd.Parameters.Add((New-Object System.Data.SQLite.SQLiteParameter("@search", "%$searchText%"))) | Out-Null
        }

        if ($layoutFilter -and $layoutFilter -ne "<All>") {
            $countQuery += " AND LayoutId = @layout"
            $countCmd.Parameters.Add((New-Object System.Data.SQLite.SQLiteParameter("@layout", $layoutFilter))) | Out-Null
        }

        $countCmd.CommandText = $countQuery
        $global:TotalRows = [int64]$countCmd.ExecuteScalar()
        $global:TotalPages = [Math]::Max(
            1,
            [int][Math]::Ceiling($global:TotalRows / [double]$global:PageSize)
        )
    }

    if ($page -lt 1) {
        $page = 1
    }
    if ($page -gt $global:TotalPages) {
        $page = $global:TotalPages
    }

    $global:LoadedSearchText = $searchText
    $global:LoadedLayoutFilter = $layoutFilter
    $offset = ($page - 1) * $global:PageSize
    $cmd = $global:SQLiteConnection.CreateCommand()
    $packageColumn = if ($global:HasPackageTable) {
        "(SELECT COUNT(*) FROM TransactionPhotoPackageLayoutThemes p WHERE p.TransactionId = Transactions.Id)"
    } else {
        "0"
    }
    $query = "SELECT Id, RecordAt, LayoutId, $packageColumn AS PackageRows FROM Transactions WHERE 1=1"

    if ($searchText) {
        $query += " AND Id LIKE @search"
        $cmd.Parameters.Add((New-Object System.Data.SQLite.SQLiteParameter("@search", "%$searchText%"))) | Out-Null
    }

    if ($layoutFilter -and $layoutFilter -ne "<All>") {
        $query += " AND LayoutId = @layout"
        $cmd.Parameters.Add((New-Object System.Data.SQLite.SQLiteParameter("@layout", $layoutFilter))) | Out-Null
    }

    $query += " ORDER BY RecordAt DESC LIMIT @limit OFFSET @offset"
    $cmd.Parameters.Add((New-Object System.Data.SQLite.SQLiteParameter("@limit", ($global:PageSize + 1)))) | Out-Null
    $cmd.Parameters.Add((New-Object System.Data.SQLite.SQLiteParameter("@offset", $offset))) | Out-Null
    $cmd.CommandText = $query

    $rows = @()
    $reader = $cmd.ExecuteReader()
    while ($reader.Read()) {
        $rows += ,@(
            [string]$reader["Id"],
            ([datetime]$reader["RecordAt"]).ToString("yyyy-MM-dd HH:mm"),
            [string]$reader["LayoutId"],
            $(if ([int64]$reader["PackageRows"] -gt 0) { "Selfbooth ($($reader["PackageRows"]) layout)" } else { "" })
        )
    }
    $reader.Close()

    $global:HasNextPage = $page -lt $global:TotalPages
    $global:CurrentPage = $page

    $listView.BeginUpdate()
    $listView.Items.Clear()
    foreach ($row in @($rows | Select-Object -First $global:PageSize)) {
        $item = New-Object System.Windows.Forms.ListViewItem($row[0])
        [void]$item.SubItems.Add($row[1])
        [void]$item.SubItems.Add($row[2])
        [void]$item.SubItems.Add($row[3])
        $listView.Items.Add($item) | Out-Null
    }
    $listView.EndUpdate()

    $lblPage.Text = "Page $global:CurrentPage / $global:TotalPages"
    $numPage.Maximum = [decimal]$global:TotalPages
    $numPage.Value = [decimal]$global:CurrentPage
    $btnPrevious.Enabled = $global:CurrentPage -gt 1
    $btnNext.Enabled = $global:HasNextPage
    $btnGoPage.Enabled = $global:TotalPages -gt 1
}

function Load-LayoutFilter {
    $cboLayoutFilter.Items.Clear()
    $cboLayoutFilter.Items.Add("<All>")

    $cmd = $global:SQLiteConnection.CreateCommand()
    $cmd.CommandText = "SELECT DISTINCT LayoutId FROM Transactions ORDER BY LayoutId"

    $reader = $cmd.ExecuteReader()
    while ($reader.Read()) {
        $cboLayoutFilter.Items.Add($reader["LayoutId"])
    }
    $reader.Close()

    $global:IsLoadingLayoutFilter = $true
    $cboLayoutFilter.SelectedIndex = 0
    $global:IsLoadingLayoutFilter = $false
}

# =========================
# Main form
# =========================
$global:PageSize = 20
$global:CurrentPage = 1
$global:HasNextPage = $false
$global:IsLoadingLayoutFilter = $false
$global:LoadedSearchText = ""
$global:LoadedLayoutFilter = "<All>"
$global:TotalRows = 0
$global:TotalPages = 0
$global:HasPackageTable = $false

$form = New-Object System.Windows.Forms.Form
$form.Text = "Transactions Viewer"
$form.Size = New-Object System.Drawing.Size(1050, 820)
$form.StartPosition = "CenterScreen"
$form.Font = New-Object System.Drawing.Font("Segoe UI", 12, [System.Drawing.FontStyle]::Regular)

$listView = New-Object System.Windows.Forms.ListView
$listView.Location = New-Object System.Drawing.Point(20, 44)
$listView.Size = New-Object System.Drawing.Size(990, 376)
$listView.View = [System.Windows.Forms.View]::Details
$listView.FullRowSelect = $true
$listView.GridLines = $true
$listView.Columns.Add("TransactionId", 400)
$listView.Columns.Add("Date", 190)
$listView.Columns.Add("LayoutId", 100)
$listView.Columns.Add("Flow", 270)
$form.Controls.Add($listView)

$lblSelected = New-Object System.Windows.Forms.Label
$lblSelected.Text = "Selected TransactionId:"
$lblSelected.Location = New-Object System.Drawing.Point(500, 440)
$lblSelected.Size = New-Object System.Drawing.Size(510, 30)
$form.Controls.Add($lblSelected)

$btnPrevious = New-Object System.Windows.Forms.Button
$btnPrevious.Text = "Previous"
$btnPrevious.Location = New-Object System.Drawing.Point(20, 435)
$btnPrevious.Size = New-Object System.Drawing.Size(90, 35)
$btnPrevious.Enabled = $false
$form.Controls.Add($btnPrevious)

$lblPage = New-Object System.Windows.Forms.Label
$lblPage.Text = "Page 1 / 1"
$lblPage.Location = New-Object System.Drawing.Point(115, 440)
$lblPage.Size = New-Object System.Drawing.Size(120, 30)
$lblPage.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
$form.Controls.Add($lblPage)

$btnNext = New-Object System.Windows.Forms.Button
$btnNext.Text = "Next"
$btnNext.Location = New-Object System.Drawing.Point(240, 435)
$btnNext.Size = New-Object System.Drawing.Size(75, 35)
$btnNext.Enabled = $false
$form.Controls.Add($btnNext)

$numPage = New-Object System.Windows.Forms.NumericUpDown
$numPage.Location = New-Object System.Drawing.Point(325, 437)
$numPage.Size = New-Object System.Drawing.Size(70, 35)
$numPage.Minimum = 1
$numPage.Maximum = 1
$numPage.Value = 1
$numPage.TextAlign = [System.Windows.Forms.HorizontalAlignment]::Center
$form.Controls.Add($numPage)

$btnGoPage = New-Object System.Windows.Forms.Button
$btnGoPage.Text = "Go"
$btnGoPage.Location = New-Object System.Drawing.Point(405, 435)
$btnGoPage.Size = New-Object System.Drawing.Size(65, 35)
$btnGoPage.Enabled = $false
$form.Controls.Add($btnGoPage)

$txtNumPrint = New-Object System.Windows.Forms.TextBox
$txtNumPrint.Location = New-Object System.Drawing.Point(20, 480)
$txtNumPrint.Size = New-Object System.Drawing.Size(80, 35)
$txtNumPrint.Text = "1"
$form.Controls.Add($txtNumPrint)

$btnPrintNow = New-Object System.Windows.Forms.Button
$btnPrintNow.Text = "Print"
$btnPrintNow.Location = New-Object System.Drawing.Point(110, 480)
$btnPrintNow.Size = New-Object System.Drawing.Size(100, 40)
$form.Controls.Add($btnPrintNow)

$btnViewImage = New-Object System.Windows.Forms.Button
$btnViewImage.Text = "View Image"
$btnViewImage.Location = New-Object System.Drawing.Point(220, 480)
$btnViewImage.Size = New-Object System.Drawing.Size(120, 40)
$form.Controls.Add($btnViewImage)

$btnCopyJson = New-Object System.Windows.Forms.Button
$btnCopyJson.Text = "Copy JSON"
$btnCopyJson.Location = New-Object System.Drawing.Point(350, 480)
$btnCopyJson.Size = New-Object System.Drawing.Size(120, 40)
$form.Controls.Add($btnCopyJson)

$btnProcessImage = New-Object System.Windows.Forms.Button
$btnProcessImage.Text = "Process Image"
$btnProcessImage.Location = New-Object System.Drawing.Point(480, 480)
$btnProcessImage.Size = New-Object System.Drawing.Size(170, 40)
$form.Controls.Add($btnProcessImage)

$btnProcessVideo = New-Object System.Windows.Forms.Button
$btnProcessVideo.Text = "Process Video"
$btnProcessVideo.Location = New-Object System.Drawing.Point(660, 480)
$btnProcessVideo.Size = New-Object System.Drawing.Size(170, 40)
$form.Controls.Add($btnProcessVideo)

$btnPrintSize = New-Object System.Windows.Forms.Button
$btnPrintSize.Text = "In anh ngoai"
$btnPrintSize.Location = New-Object System.Drawing.Point(840, 480)
$btnPrintSize.Size = New-Object System.Drawing.Size(170, 40)
$form.Controls.Add($btnPrintSize)

$btnPrintSize.Add_Click({
    # Outside image: no transaction needed
    $num = 1
    [void][int]::TryParse($txtNumPrint.Text, [ref]$num)
    Show-ExternalPrintDialog -defaultCopies $num
})

$txtSearch = New-Object System.Windows.Forms.TextBox
$txtSearch.Location = New-Object System.Drawing.Point(20, 535)
$txtSearch.Size = New-Object System.Drawing.Size(300, 35)
$form.Controls.Add($txtSearch)

$btnSearch = New-Object System.Windows.Forms.Button
$btnSearch.Text = "Search"
$btnSearch.Location = New-Object System.Drawing.Point(340, 535)
$btnSearch.Size = New-Object System.Drawing.Size(100, 35)
$form.Controls.Add($btnSearch)

$cboLayoutFilter = New-Object System.Windows.Forms.ComboBox
$cboLayoutFilter.Location = New-Object System.Drawing.Point(460, 535)
$cboLayoutFilter.Size = New-Object System.Drawing.Size(200, 35)
$cboLayoutFilter.DropDownStyle = "DropDownList"
$form.Controls.Add($cboLayoutFilter)

# Nut nho goc tren, ngay duoi thanh tieu de
$btnQrDate = New-Object System.Windows.Forms.Button
$btnQrDate.Text = "Edit QR / Ngay"
$btnQrDate.Font = New-Object System.Drawing.Font("Segoe UI", 9)
$btnQrDate.Location = New-Object System.Drawing.Point(20, 6)
$btnQrDate.Size = New-Object System.Drawing.Size(150, 32)
$form.Controls.Add($btnQrDate)

$btnQrDate.Add_Click({
    # Chi doc DB: xem / chinh LayoutQRs, LayoutDates roi copy SQL
    Show-LayoutQrDateDialog
})

$txtJson = New-Object System.Windows.Forms.TextBox
$txtJson.Location = New-Object System.Drawing.Point(20, 590)
$txtJson.Size = New-Object System.Drawing.Size(990, 180)
$txtJson.Multiline = $true
$txtJson.ScrollBars = "Both"
$txtJson.WordWrap = $false
$txtJson.Font = New-Object System.Drawing.Font("Consolas", 10, [System.Drawing.FontStyle]::Regular)
$form.Controls.Add($txtJson)

# =========================
# Restart camera / IIS reset (need admin, UAC prompt)
# =========================
$global:CameraAppPool = "FS.BackEnd-Devices"
$global:CameraPort = 8088

$btnRestartCamera = New-Object System.Windows.Forms.Button
$btnRestartCamera.Text = "Chay lai cam"
$btnRestartCamera.Location = New-Object System.Drawing.Point(680, 535)
$btnRestartCamera.Size = New-Object System.Drawing.Size(160, 35)
$form.Controls.Add($btnRestartCamera)

$btnIisReset = New-Object System.Windows.Forms.Button
$btnIisReset.Text = "IIS reset"
$btnIisReset.Location = New-Object System.Drawing.Point(850, 535)
$btnIisReset.Size = New-Object System.Drawing.Size(160, 35)
$form.Controls.Add($btnIisReset)

# Runs $script as admin in a hidden window, waits (UI stays responsive), returns the output lines.
function Invoke-Elevated {
    param([string]$title, [string]$script)
    $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
    $scriptPath = Join-Path $env:TEMP "fs-tool-$stamp.ps1"
    $logPath = Join-Path $env:TEMP "fs-tool-$stamp.log"
    $wrapped = "& {`r`n`$ErrorActionPreference = 'Continue'`r`n$script`r`n} *>&1 | Out-File -FilePath '$logPath' -Encoding utf8"
    [IO.File]::WriteAllText($scriptPath, $wrapped, (New-Object Text.UTF8Encoding($true)))

    $oldTitle = $form.Text
    $btnRestartCamera.Enabled = $false
    $btnIisReset.Enabled = $false
    try {
        try {
            # x86 host (ISE x86): use 64-bit PowerShell, WebAdministration does not work in 32-bit
            $psExe = Join-Path $env:windir "sysnative\WindowsPowerShell\v1.0\powershell.exe"
            if (-not (Test-Path $psExe)) { $psExe = "powershell.exe" }
            $proc = Start-Process $psExe -Verb RunAs -WindowStyle Hidden -PassThru -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$scriptPath`""
        } catch {
            return @("Khong chay duoc (UAC bi huy hoac khong co quyen admin): $($_.Exception.Message)")
        }
        $started = Get-Date
        while (-not $proc.HasExited) {
            $form.Text = "Transactions Viewer - $title dang chay... $([int]((Get-Date) - $started).TotalSeconds)s"
            for ($i = 0; $i -lt 5; $i++) { Start-Sleep -Milliseconds 100; [System.Windows.Forms.Application]::DoEvents() }
        }
        $lines = @()
        if (Test-Path $logPath) { $lines = @(Get-Content $logPath -Encoding UTF8 | Where-Object { $_.Trim() }) }
        $lines += "Xong sau $([int]((Get-Date) - $started).TotalSeconds)s (exit $($proc.ExitCode))"
        return $lines
    } finally {
        Remove-Item $scriptPath, $logPath -ErrorAction SilentlyContinue
        $form.Text = $oldTitle
        $btnRestartCamera.Enabled = $true
        $btnIisReset.Enabled = $true
    }
}

function Show-ElevatedResult {
    param([string]$title, [string[]]$lines)
    $text = "===== $title $(Get-Date -Format 'HH:mm:ss') =====`r`n" + ($lines -join "`r`n")
    $txtJson.Text = $text
    Write-ApiLog $text
    [System.Windows.Forms.MessageBox]::Show(($lines | Select-Object -Last 12) -join "`n", $title) | Out-Null
}

$btnRestartCamera.Add_Click({
    $pool = $global:CameraAppPool; $port = $global:CameraPort
    $answer = [System.Windows.Forms.MessageBox]::Show(
        "Chay lai may anh?`n`n- Dung app pool $pool (BE may anh, cong $port) va cac tien trinh EOS/Canon`n- Tat roi bat lai USB may anh Canon`n- Bat lai app pool va kiem tra BE thay cam`n`nKhach dang chup se bi ngat. Can quyen admin (hien hop UAC).",
        "Chay lai cam", "YesNo", "Warning", "Button2")
    if ($answer -ne "Yes") { return }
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
    $lines = Invoke-Elevated -title "Chay lai cam" -script $script
    Show-ElevatedResult -title "Chay lai cam" -lines $lines
})

$btnIisReset.Add_Click({
    $answer = [System.Windows.Forms.MessageBox]::Show(
        "Chay iisreset?`n`nTat ca website IIS (BE anh, BE may anh cong $global:CameraPort...) dung vai giay roi chay lai. Khach dang chup / in se bi ngat. Can quyen admin (hien hop UAC).",
        "IIS reset", "YesNo", "Warning", "Button2")
    if ($answer -ne "Yes") { return }
    $lines = @(Invoke-Elevated -title "IIS reset" -script "iisreset /restart")
    $form.Text = "Transactions Viewer - dang goi thu BE sau iisreset..."
    [System.Windows.Forms.Application]::DoEvents()
    try { $r = Invoke-WebRequest "http://localhost:$global:CameraPort" -UseBasicParsing -TimeoutSec 60; $lines += "localhost:$global:CameraPort -> $($r.StatusCode)" }
    catch { $lines += "localhost:$global:CameraPort -> $($_.Exception.Message)" }
    $form.Text = "Transactions Viewer"
    Show-ElevatedResult -title "IIS reset" -lines $lines
})

$btnViewImage.Add_Click({
    if ($listView.SelectedItems.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show("Please select a transaction first!", "Missing data")
        return
    }

    $transactionId = $listView.SelectedItems[0].Text
    Show-ImagePopup -transactionId $transactionId
})

$btnPrintNow.Add_Click({
    if ($listView.SelectedItems.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show("Please select a transaction!", "Missing data")
        return
    }

    $num = 1
    if ([int]::TryParse($txtNumPrint.Text, [ref]$num) -eq $false -or $num -le 0) {
        [System.Windows.Forms.MessageBox]::Show("Invalid number of prints", "Error")
        return
    }

    $selected = $listView.SelectedItems[0]
    $transactionId = $selected.Text
    $layoutId = $selected.SubItems[2].Text

    # Selfbooth: print every frame of the photo package (number of prints is edited in the popup)
    if (Test-SelfBoothTransaction -transactionId $transactionId) {
        Show-SelfBoothPrintDialog -transactionId $transactionId
        return
    }

    Send-ToPrintAPI -transactionId $transactionId -layoutId $layoutId -numberOfImage $num
})

$btnCopyJson.Add_Click({
    if ($listView.SelectedItems.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show("Please select a transaction first!", "Missing data")
        return
    }

    $transactionId = $listView.SelectedItems[0].Text
    $json = Get-TransactionJson -transactionId $transactionId -apiName "Export"

    if (-not $json) {
        [System.Windows.Forms.MessageBox]::Show("Transaction not found!", "Error")
        return
    }

    $txtJson.Text = $json
    [System.Windows.Forms.Clipboard]::SetText($json)
    [System.Windows.Forms.MessageBox]::Show("JSON copied!", "Success")
})

$btnProcessImage.Add_Click({
    if ($listView.SelectedItems.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show("Please select a transaction first!", "Missing data")
        return
    }

    $transactionId = $listView.SelectedItems[0].Text
    if (Test-SelfBoothTransaction -transactionId $transactionId) {
        Start-SelfBoothGenFlow -transactionId $transactionId
        return
    }

    Start-ProcessImageWithPreview -transactionId $transactionId
})

$btnProcessVideo.Add_Click({
    if ($listView.SelectedItems.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show("Please select a transaction first!", "Missing data")
        return
    }

    $transactionId = $listView.SelectedItems[0].Text
    if (Test-SelfBoothTransaction -transactionId $transactionId) {
        Start-SelfBoothAction -transactionId $transactionId -mode "ProcessVideo"
        return
    }

    Send-ToProcessVideoAPI -transactionId $transactionId
})

$listView.Add_SelectedIndexChanged({
    if ($listView.SelectedItems.Count -gt 0) {
        $selected = $listView.SelectedItems[0]
        $lblSelected.Text = "Selected TransactionId: " + $selected.Text
    }
})

$btnSearch.Add_Click({
    $searchText = $txtSearch.Text.Trim()

    Load-Transactions `
        -searchText $searchText `
        -layoutFilter $cboLayoutFilter.SelectedItem `
        -page 1 `
        -refreshCount $true
})

$txtSearch.Add_KeyDown({
    param($sender, $e)
    if ($e.KeyCode -eq [System.Windows.Forms.Keys]::Enter) {
        $e.SuppressKeyPress = $true
        $btnSearch.PerformClick()
    }
})

$cboLayoutFilter.Add_SelectedIndexChanged({
    if (-not $global:IsLoadingLayoutFilter) {
        Load-Transactions `
            -searchText $global:LoadedSearchText `
            -layoutFilter $cboLayoutFilter.SelectedItem `
            -page 1 `
            -refreshCount $true
    }
})

$btnPrevious.Add_Click({
    if ($global:CurrentPage -gt 1) {
        Load-Transactions `
            -searchText $global:LoadedSearchText `
            -layoutFilter $global:LoadedLayoutFilter `
            -page ($global:CurrentPage - 1)
    }
})

$btnNext.Add_Click({
    if ($global:HasNextPage) {
        Load-Transactions `
            -searchText $global:LoadedSearchText `
            -layoutFilter $global:LoadedLayoutFilter `
            -page ($global:CurrentPage + 1)
    }
})

$btnGoPage.Add_Click({
    $targetPage = [int]$numPage.Value
    if ($targetPage -ne $global:CurrentPage) {
        Load-Transactions `
            -searchText $global:LoadedSearchText `
            -layoutFilter $global:LoadedLayoutFilter `
            -page $targetPage
    }
})

if (Show-LoginForm) {
    Open-SQLiteConnection
    $global:HasPackageTable = Test-SQLiteTable -tableName "TransactionPhotoPackageLayoutThemes"
    Load-LayoutFilter
    Load-Transactions -page 1 -refreshCount $true
    $form.TopMost = $false
    [void]$form.ShowDialog()
    Close-SQLiteConnection
} else {
    [System.Windows.Forms.MessageBox]::Show("You exited or entered the wrong password!", "Exit")
}
