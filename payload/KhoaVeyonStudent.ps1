﻿﻿﻿﻿﻿﻿﻿﻿# KhoaVeyonStudent.ps1: trợ lý nhỏ trên máy học sinh (giơ tay, nộp bài, nhận tin nhắn của giáo viên).
# Dịch vụ KhoaVeyonAutoLog chạy tệp này ẩn trong phiên của học sinh, mỗi phiên một bản. Không ghi phím, không chụp màn hình.
# Dữ liệu trao đổi nằm ở %ProgramData%\KhoaVeyon:  inbox\ (giáo viên gửi tới), outbox\ (gửi về giáo viên), submit\ (bài nộp).
# Muốn tắt trợ lý trên máy này: tạo tệp %ProgramData%\KhoaVeyon\tray.off. Nhật ký lỗi: %ProgramData%\KhoaVeyon\student.log
$ErrorActionPreference = 'Stop'
$Root   = Join-Path $env:ProgramData 'KhoaVeyon'
$Inbox  = Join-Path $Root 'inbox'
$Outbox = Join-Path $Root 'outbox'
$Submit = Join-Path $Root 'submit'
$LogFile = Join-Path $Root 'student.log'
function Log([string]$m) { try { Add-Content -LiteralPath $LogFile -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss') + '  ' + $m) -Encoding UTF8 } catch {} }

try {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()

    $created = $false
    $mutex = New-Object System.Threading.Mutex($true, 'Local\KhoaVeyonStudentHelper', [ref]$created)
    if (-not $created) { exit }
    foreach ($d in @($Root, $Inbox, $Outbox, $Submit)) { if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null } }

    $sid = [System.Diagnostics.Process]::GetCurrentProcess().SessionId
    $Heartbeat = Join-Path $Root ("tray-{0}.alive" -f $sid)
    $ScriptPath = $MyInvocation.MyCommand.Path
    $script:StartStamp = (Get-Item -LiteralPath $ScriptPath).LastWriteTimeUtc.Ticks
    $script:raised = $false
    $script:blockForms = @()
    $script:blockClocks = @()
    $script:allowClose = $false
    $script:lastBeat = [DateTime]::MinValue
    $utf8 = New-Object System.Text.UTF8Encoding($false)

    # ---------- gửi sự kiện về giáo viên (dịch vụ đọc outbox rồi gửi trong vài giây) ----------
    function Send-Event($obj) {
        $json = $obj | ConvertTo-Json -Compress
        $name = ([DateTime]::UtcNow.Ticks).ToString() + '-' + (Get-Random -Maximum 99999)
        $tmp = Join-Path $Outbox ($name + '.tmp')
        [System.IO.File]::WriteAllText($tmp, $json, $utf8)
        Move-Item -LiteralPath $tmp -Destination (Join-Path $Outbox ($name + '.json')) -Force
    }

    # ---------- báo lại cho giáo viên khi tác vụ có mã kiểm tra (tid): thành công hoặc lỗi cụ thể ----------
    $script:ackInfo = ''
    function Send-Ack($msg, [bool]$ok, [string]$err, [string]$info) {
        try {
            if (-not $err) { $err = '' }; if (-not $info) { $info = '' }
            Send-Event @{ t = 'ack'; tid = [string]$msg.tid; step = [string]$msg.step; ok = $ok; err = $err.Substring(0, [Math]::Min(180, $err.Length)); info = $info.Substring(0, [Math]::Min(180, $info.Length)) }
        } catch { }
    }
    function Get-SelfInfo {
        $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
        return ('người dùng ' + $env:USERNAME + ' · PowerShell ' + $PSVersionTable.PSVersion.ToString() + ' · màn hình ' + $b.Width + 'x' + $b.Height)
    }

    # ---------- hộp thông báo của giáo viên ----------
    function Show-Message([string]$title, [string]$text, [int]$seconds) {
        $f = New-Object System.Windows.Forms.Form
        $f.Text = 'Thông báo từ giáo viên'
        $f.TopMost = $true
        $f.StartPosition = 'CenterScreen'
        $f.FormBorderStyle = 'FixedDialog'
        $f.MinimizeBox = $false; $f.MaximizeBox = $false
        $f.ClientSize = New-Object System.Drawing.Size(560, 270)
        $f.BackColor = [System.Drawing.Color]::White
        $lt = New-Object System.Windows.Forms.Label
        $lt.Text = $title
        $lt.Font = New-Object System.Drawing.Font('Segoe UI', 16, [System.Drawing.FontStyle]::Bold)
        $lt.ForeColor = [System.Drawing.Color]::FromArgb(30, 64, 175)
        $lt.SetBounds(20, 16, 520, 38)
        $lm = New-Object System.Windows.Forms.Label
        $lm.Text = $text
        $lm.Font = New-Object System.Drawing.Font('Segoe UI', 13)
        $lm.SetBounds(20, 62, 520, 144)
        $b = New-Object System.Windows.Forms.Button
        $b.Text = 'Đã hiểu'
        $b.Font = New-Object System.Drawing.Font('Segoe UI', 11)
        $b.SetBounds(220, 216, 120, 38)
        $b.Add_Click({ $f.Close() }.GetNewClosure())
        $f.AcceptButton = $b
        $f.Controls.AddRange(@($lt, $lm, $b))
        if ($seconds -gt 0) {
            $t = New-Object System.Windows.Forms.Timer
            $t.Interval = [Math]::Max(1000, $seconds * 1000)
            $t.Add_Tick({ $t.Stop(); $f.Close() }.GetNewClosure())
            $t.Start()
        }
        try { [System.Media.SystemSounds]::Asterisk.Play() } catch {}
        $f.Show()
        $f.Activate()
    }

    # ---------- câu đố nhanh ----------
    $script:quizForm = $null; $script:quizId = ''; $script:quizTimer = $null
    function Close-Quiz {
        if ($script:quizTimer) { try { $script:quizTimer.Stop(); $script:quizTimer.Dispose() } catch {}; $script:quizTimer = $null }
        if ($script:quizForm) { try { $script:quizForm.Close() } catch {}; $script:quizForm = $null }
    }
    function Show-Quiz($msg) {
        Close-Quiz
        $script:quizId = [string]$msg.id
        $opts = @($msg.opts)
        $f = New-Object System.Windows.Forms.Form
        $f.Text = 'Câu đố nhanh'
        $f.TopMost = $true; $f.StartPosition = 'CenterScreen'; $f.FormBorderStyle = 'FixedDialog'
        $f.MinimizeBox = $false; $f.MaximizeBox = $false; $f.ControlBox = $false
        $f.BackColor = [System.Drawing.Color]::White
        $h = 120 + 56 * $opts.Count + 40
        $f.ClientSize = New-Object System.Drawing.Size(600, $h)
        $lq = New-Object System.Windows.Forms.Label
        $lq.Text = [string]$msg.q
        $lq.Font = New-Object System.Drawing.Font('Segoe UI', 15, [System.Drawing.FontStyle]::Bold)
        $lq.ForeColor = [System.Drawing.Color]::FromArgb(30, 64, 175)
        $lq.SetBounds(20, 14, 560, 96)
        $f.Controls.Add($lq)
        $ls = New-Object System.Windows.Forms.Label
        $ls.Font = New-Object System.Drawing.Font('Segoe UI', 11)
        $ls.ForeColor = [System.Drawing.Color]::FromArgb(100, 100, 100)
        $ls.SetBounds(20, ($h - 36), 560, 26)
        $f.Controls.Add($ls)
        $btns = @()
        for ($i = 0; $i -lt $opts.Count; $i++) {
            $b = New-Object System.Windows.Forms.Button
            $b.Text = ([string][char](65 + $i)) + '.  ' + [string]$opts[$i]
            $b.Font = New-Object System.Drawing.Font('Segoe UI', 13)
            $b.TextAlign = 'MiddleLeft'
            $b.FlatStyle = 'Flat'
            $b.BackColor = [System.Drawing.Color]::FromArgb(239, 246, 255)
            $b.SetBounds(20, (116 + 56 * $i), 560, 48)
            $b.Tag = $i
            $b.Add_Click({ param($s, $e)
                $idx = [int]$s.Tag
                Send-Event @{ t = 'quiz'; id = $script:quizId; a = $idx }
                foreach ($x in $script:quizBtns) { $x.BackColor = [System.Drawing.Color]::FromArgb(239, 246, 255) }
                $s.BackColor = [System.Drawing.Color]::FromArgb(187, 247, 208)
                $script:quizLbl.Text = 'Đã gửi đáp án. Bạn có thể đổi đáp án đến khi hết giờ.'
            })
            $f.Controls.Add($b); $btns += $b
        }
        $script:quizBtns = $btns; $script:quizLbl = $ls
        $secs = [int]$msg.secs
        if ($secs -gt 0) {
            $script:quizEnd = [DateTime]::Now.AddSeconds($secs)
            $script:quizTimer = New-Object System.Windows.Forms.Timer
            $script:quizTimer.Interval = 500
            $script:quizTimer.Add_Tick({
                $left = [int][Math]::Ceiling(($script:quizEnd - [DateTime]::Now).TotalSeconds)
                if ($left -le 0) { Close-Quiz } else { if ($script:quizLbl.Text -notlike 'Đã gửi*') { $script:quizLbl.Text = 'Còn ' + $left + ' giây' } }
            })
            $script:quizTimer.Start()
        } else { $ls.Text = 'Chọn một đáp án' }
        $script:quizForm = $f
        try { [System.Media.SystemSounds]::Asterisk.Play() } catch {}
        $f.Show(); $f.Activate()
    }
    function End-Quiz($msg) {
        if ([string]$msg.id -ne $script:quizId) { return }
        Close-Quiz
        if ($msg.reveal -eq $true -and [int]$msg.correct -ge 0) {
            $mine = [int]$msg.mine
            if ($mine -lt 0) { Show-Message 'Kết quả câu đố' ('Đáp án đúng: ' + [string][char](65 + [int]$msg.correct)) 8 }
            elseif ($mine -eq [int]$msg.correct) { Show-Message 'Chính xác!' ('Đáp án ' + [string][char](65 + $mine) + ' là đúng.') 6 }
            else { Show-Message 'Chưa đúng' ('Đáp án đúng là ' + [string][char](65 + [int]$msg.correct) + '.') 8 }
        }
    }

    # ---------- chiếu bài của một học sinh cho cả lớp ----------
    $script:showForm = $null; $script:showTimer = $null; $script:showAllow = $false
    function Close-Show {
        if ($script:showTimer) { try { $script:showTimer.Stop(); $script:showTimer.Dispose() } catch {}; $script:showTimer = $null }
        if ($script:showForm) { $script:showAllow = $true; try { $script:showForm.Close() } catch {}; $script:showForm = $null; $script:showAllow = $false }
    }
    function Snap-Screen($msg) {
        $id = [string]$msg.id
        if ($id -notmatch '^[0-9a-f]{8}$') { return }
        $dir = Join-Path $Root 'share'
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        Get-ChildItem -LiteralPath $dir -Filter '*.jpg' -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -lt (Get-Date).AddHours(-2) } | Remove-Item -Force -ErrorAction SilentlyContinue
        $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
        $full = New-Object System.Drawing.Bitmap($b.Width, $b.Height)
        $g = [System.Drawing.Graphics]::FromImage($full)
        try { $g.CopyFromScreen($b.Left, $b.Top, 0, 0, $full.Size) } finally { $g.Dispose() }
        $tw = [Math]::Min(1600, $b.Width); $th = [int]($tw * $b.Height / [Math]::Max(1, $b.Width))
        $small = New-Object System.Drawing.Bitmap($tw, $th)
        $g2 = [System.Drawing.Graphics]::FromImage($small)
        try { $g2.InterpolationMode = 'HighQualityBicubic'; $g2.DrawImage($full, 0, 0, $tw, $th) } finally { $g2.Dispose(); $full.Dispose() }
        try {
            $ep = New-Object System.Drawing.Imaging.EncoderParameters(1)
            $ep.Param[0] = New-Object System.Drawing.Imaging.EncoderParameter([System.Drawing.Imaging.Encoder]::Quality, [long]72)
            $tmp = Join-Path $dir ($id + '.tmp')
            $small.Save($tmp, $jpgCodec, $ep)
            Move-Item -LiteralPath $tmp -Destination (Join-Path $dir ($id + '.jpg')) -Force
        } finally { $small.Dispose() }
        Send-Event @{ t = 'snap'; id = $id }
    }
    function Show-Shared($msg) {
        $id = [string]$msg.id
        if ($id -notmatch '^[0-9a-f]{8}$') { return }
        $p = Join-Path (Join-Path $Root 'show') ($id + '.jpg')
        if (-not (Test-Path -LiteralPath $p)) { return }
        Close-Show
        $bytes = [System.IO.File]::ReadAllBytes($p)
        $ms = New-Object System.IO.MemoryStream(, $bytes)
        $img = [System.Drawing.Image]::FromStream($ms)
        $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
        $f = New-Object System.Windows.Forms.Form
        $f.FormBorderStyle = 'None'; $f.StartPosition = 'Manual'; $f.Bounds = $b
        $f.TopMost = $true; $f.ShowInTaskbar = $false; $f.BackColor = [System.Drawing.Color]::Black
        $pb = New-Object System.Windows.Forms.PictureBox
        $pb.Dock = 'Fill'; $pb.SizeMode = 'Zoom'; $pb.Image = $img
        $cap = New-Object System.Windows.Forms.Label
        $cap.Text = ([string]$msg.cap) + '   (cả lớp cùng xem, thầy/cô sẽ tắt sau)'
        $cap.Dock = 'Top'; $cap.Height = 38; $cap.TextAlign = 'MiddleCenter'
        $cap.Font = New-Object System.Drawing.Font('Segoe UI', 13, [System.Drawing.FontStyle]::Bold)
        $cap.ForeColor = [System.Drawing.Color]::White; $cap.BackColor = [System.Drawing.Color]::FromArgb(30, 64, 175)
        $f.Controls.Add($pb); $f.Controls.Add($cap)
        $f.Add_FormClosing({ param($s, $e) if (-not $script:showAllow) { $e.Cancel = $true } })
        $script:showForm = $f
        $secs = [int]$msg.secs
        if ($secs -gt 0) {
            $script:showTimer = New-Object System.Windows.Forms.Timer
            $script:showTimer.Interval = $secs * 1000
            $script:showTimer.Add_Tick({ Close-Show })
            $script:showTimer.Start()
        }
        $f.Show(); $f.Activate()
    }

    # ---------- hướng dẫn thao tác (ảnh động + các bước), xem lại được từ menu nút nổi ----------
    $script:guideForm = $null; $script:guideMs = $null; $script:guideTimer = $null
    function Close-Guide {
        try { if ($script:speaker) { $script:speaker.SpeakAsyncCancelAll() } } catch {}
        if ($script:guideTimer) { try { $script:guideTimer.Stop(); $script:guideTimer.Dispose() } catch {}; $script:guideTimer = $null }
        if ($script:guideForm) { try { $script:guideForm.Close() } catch {}; $script:guideForm = $null }
        if ($script:guideMs) { try { $script:guideMs.Dispose() } catch {}; $script:guideMs = $null }
    }
    # ---------- đọc to nội dung (chỉ hiện nút nếu máy có giọng tiếng Việt) ----------
    $script:viVoice = $null; $script:viChecked = $false; $script:speaker = $null
    function Get-ViVoice {
        if ($script:viChecked) { return $script:viVoice }
        $script:viChecked = $true
        try {
            Add-Type -AssemblyName System.Speech
            $script:speaker = New-Object System.Speech.Synthesis.SpeechSynthesizer
            $v = $script:speaker.GetInstalledVoices() | Where-Object { $_.Enabled -and $_.VoiceInfo.Culture.Name -like 'vi*' } | Select-Object -First 1
            if ($v) { $script:viVoice = $v.VoiceInfo.Name }
        } catch { }
        return $script:viVoice
    }
    function Speak-Text([string]$text, [string]$voice) {
        try { $script:speaker.SpeakAsyncCancelAll(); $script:speaker.SelectVoice($voice); $script:speaker.Rate = -1; [void]$script:speaker.SpeakAsync($text) } catch { Log ('speak: ' + $_.Exception.Message) }
    }
    function New-Round([System.Windows.Forms.Control]$c, [int]$r) {
        $gp = New-Object System.Drawing.Drawing2D.GraphicsPath
        $d = $r * 2
        $gp.AddArc(0, 0, $d, $d, 180, 90); $gp.AddArc($c.Width - $d, 0, $d, $d, 270, 90)
        $gp.AddArc($c.Width - $d, $c.Height - $d, $d, $d, 0, 90); $gp.AddArc(0, $c.Height - $d, $d, $d, 90, 90)
        $gp.CloseFigure(); $c.Region = New-Object System.Drawing.Region($gp)
    }
    function Style-Button([System.Windows.Forms.Button]$b, [bool]$primary) {
        $b.FlatStyle = 'Flat'; $b.FlatAppearance.BorderSize = 0; $b.Cursor = [System.Windows.Forms.Cursors]::Hand
        $b.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 11)
        if ($primary) { $b.BackColor = [System.Drawing.Color]::FromArgb(37, 99, 235); $b.ForeColor = [System.Drawing.Color]::White; $b.FlatAppearance.MouseOverBackColor = [System.Drawing.Color]::FromArgb(29, 78, 216) }
        else { $b.BackColor = [System.Drawing.Color]::FromArgb(226, 232, 240); $b.ForeColor = [System.Drawing.Color]::FromArgb(15, 23, 42); $b.FlatAppearance.MouseOverBackColor = [System.Drawing.Color]::FromArgb(203, 213, 225) }
        New-Round $b 10
    }
    function Show-Guide($msg, [bool]$save = $true) {
        $gid = [string]$msg.gid
        if ($gid -notmatch '^[a-z0-9]{2,16}$') { return }
        $gdir = Join-Path $Root 'guide'
        if (-not (Test-Path -LiteralPath $gdir)) { New-Item -ItemType Directory -Path $gdir -Force | Out-Null }
        if ($save) { try { [System.IO.File]::WriteAllText((Join-Path $gdir ($gid + '.json')), ($msg | ConvertTo-Json -Compress -Depth 5), $utf8) } catch {} }
        Close-Guide
        $K = ($msg.kid -eq $true)      # bản cho học sinh lớp nhỏ: chữ to, nút to
        $blue = [System.Drawing.Color]::FromArgb(37, 99, 235)
        $f = New-Object System.Windows.Forms.Form
        $f.Text = 'Hướng dẫn thao tác'
        $f.TopMost = $true; $f.StartPosition = 'CenterScreen'; $f.FormBorderStyle = 'FixedDialog'; $f.ShowIcon = $false
        $f.MinimizeBox = $false; $f.MaximizeBox = $false
        $f.BackColor = $(if ($K) { [System.Drawing.Color]::FromArgb(255, 251, 235) } else { [System.Drawing.Color]::FromArgb(248, 250, 252) })
        $CW = 700
        $tSz = $(if ($K) { 24 } else { 17 }); $hH = $(if ($K) { 96 } else { 78 }); $kSz = $(if ($K) { 17 } else { 12 }); $kH = $(if ($K) { 50 } else { 38 })
        $sSz = $(if ($K) { 18 } else { 12 }); $bD = $(if ($K) { 42 } else { 30 }); $tpSz = $(if ($K) { 14 } else { 11 })
        # --- thanh tiêu đề màu xanh
        $hd = New-Object System.Windows.Forms.Panel
        $hd.SetBounds(0, 0, $CW, $hH); $hd.BackColor = $blue
        $l0 = New-Object System.Windows.Forms.Label
        $l0.Text = $(if ($K) { 'CÙNG HỌC NÀO!' } else { 'HƯỚNG DẪN THAO TÁC' }); $l0.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 9)
        $l0.ForeColor = [System.Drawing.Color]::FromArgb(191, 219, 254); $l0.BackColor = $blue; $l0.SetBounds(24, 10, 640, 20)
        $lt = New-Object System.Windows.Forms.Label
        $lt.Text = [string]$msg.title; $lt.Font = New-Object System.Drawing.Font('Segoe UI', $tSz, [System.Drawing.FontStyle]::Bold)
        $lt.ForeColor = [System.Drawing.Color]::White; $lt.BackColor = $blue; $lt.SetBounds(24, 30, 650, ($hH - 36))
        $hd.Controls.AddRange(@($l0, $lt)); $f.Controls.Add($hd)
        $y = $hH + 18
        # --- các phím bấm hiện như phím thật
        $keys = [string]$msg.keys
        if ($keys) {
            $x = 28
            foreach ($tok in ($keys -split '\s*(\+|,)\s*')) {
                if (-not $tok) { continue }
                $lc = New-Object System.Windows.Forms.Label
                if ($tok -eq '+' -or $tok -eq ',') {
                    $lc.Text = $(if ($tok -eq '+') { '+' } else { 'hoặc' }); $lc.ForeColor = [System.Drawing.Color]::FromArgb(100, 116, 139)
                    $lc.Font = New-Object System.Drawing.Font('Segoe UI', $kSz, [System.Drawing.FontStyle]::Bold); $lc.TextAlign = 'MiddleCenter'
                    $w = $(if ($tok -eq '+') { 28 } else { 56 }); $lc.SetBounds($x, $y, $w, $kH)
                } else {
                    $lc.Text = $tok; $lc.Font = New-Object System.Drawing.Font('Segoe UI Semibold', $kSz); $lc.TextAlign = 'MiddleCenter'
                    $lc.BackColor = [System.Drawing.Color]::White; $lc.BorderStyle = 'FixedSingle'; $lc.ForeColor = [System.Drawing.Color]::FromArgb(15, 23, 42)
                    $w = [Math]::Max(56, [System.Windows.Forms.TextRenderer]::MeasureText($tok, $lc.Font).Width + 28); $lc.SetBounds($x, $y, $w, $kH)
                }
                $f.Controls.Add($lc); $x += $w + 4
            }
            $y += $kH + 12
        }
        # --- ảnh động trong khung viền
        $imgName = [string]$msg.img
        if ($imgName -match '^[a-z0-9]{2,16}\.(gif|png|jpg)$') {
            $ip = Join-Path $gdir $imgName
            if (Test-Path -LiteralPath $ip) {
                try {
                    $bytes = [System.IO.File]::ReadAllBytes($ip)
                    $script:guideMs = New-Object System.IO.MemoryStream(, $bytes)
                    $fr = New-Object System.Windows.Forms.Panel
                    $fr.SetBounds(28, $y, 644, 364); $fr.BackColor = [System.Drawing.Color]::FromArgb(203, 213, 225)
                    $pb = New-Object System.Windows.Forms.PictureBox
                    $pb.Image = [System.Drawing.Image]::FromStream($script:guideMs)
                    $pb.SizeMode = 'Zoom'; $pb.BackColor = [System.Drawing.Color]::White
                    $pb.SetBounds(2, 2, 640, 360); $fr.Controls.Add($pb); $f.Controls.Add($fr); $y += 380
                } catch { Log ('guide img: ' + $_.Exception.Message) }
            }
        }
        # --- các bước, đánh số trong vòng tròn
        $stepFont = New-Object System.Drawing.Font('Segoe UI', $sSz)
        $n = 1
        foreach ($s in @($msg.steps)) {
            $st = [string]$s
            if (-not $st) { continue }
            $th = [System.Windows.Forms.TextRenderer]::MeasureText($st, $stepFont, (New-Object System.Drawing.Size((600 - $bD + 30), 3000)), [System.Windows.Forms.TextFormatFlags]::WordBreak).Height
            $nb = New-Object System.Windows.Forms.Label
            $nb.Text = [string]$n; $nb.Font = New-Object System.Drawing.Font('Segoe UI', $(if ($K) { 16 } else { 11 }), [System.Drawing.FontStyle]::Bold)
            $nb.TextAlign = 'MiddleCenter'; $nb.BackColor = $(if ($K) { [System.Drawing.Color]::FromArgb(234, 88, 12) } else { $blue }); $nb.ForeColor = [System.Drawing.Color]::White; $nb.SetBounds(30, $y, $bD, $bD)
            $gp = New-Object System.Drawing.Drawing2D.GraphicsPath; $gp.AddEllipse(0, 0, $bD, $bD); $nb.Region = New-Object System.Drawing.Region($gp)
            $lb = New-Object System.Windows.Forms.Label
            $lb.Text = $st; $lb.Font = $stepFont; $lb.ForeColor = [System.Drawing.Color]::FromArgb(15, 23, 42)
            $lb.SetBounds((40 + $bD), $y + 3, (672 - 40 - $bD), $th + 4)
            $f.Controls.Add($nb); $f.Controls.Add($lb)
            $y += [Math]::Max(($bD + 10), $th + 18); $n++
        }
        # --- mẹo
        if ([string]$msg.tip) {
            $y += 4
            $lp = New-Object System.Windows.Forms.Label
            $lp.Text = [string][char]0x2728 + '  Mẹo: ' + [string]$msg.tip
            $lp.Font = New-Object System.Drawing.Font('Segoe UI', $tpSz); $lp.ForeColor = [System.Drawing.Color]::FromArgb(21, 128, 61)
            $lp.BackColor = [System.Drawing.Color]::FromArgb(220, 252, 231); $lp.TextAlign = 'MiddleLeft'
            $th2 = [System.Windows.Forms.TextRenderer]::MeasureText($lp.Text, $lp.Font, (New-Object System.Drawing.Size(620, 3000)), [System.Windows.Forms.TextFormatFlags]::WordBreak).Height
            $lp.SetBounds(28, $y, 644, [Math]::Max(40, $th2 + 16)); New-Round $lp 10
            $f.Controls.Add($lp); $y += $lp.Height + 14
        }
        $b = New-Object System.Windows.Forms.Button
        $b.Text = $(if ($K) { 'Em hiểu rồi!' } else { 'Đã hiểu' }); $bw = $(if ($K) { 210 } else { 160 }); $bh = $(if ($K) { 58 } else { 44 })
        $voice = Get-ViVoice
        if ($voice) {
            $bs = New-Object System.Windows.Forms.Button
            $bs.Text = [string][char]0x1F50A + ' Đọc cho em nghe'; $bs.SetBounds((350 - $bw - 10), $y, $bw, $bh); Style-Button $bs $false
            $b.SetBounds(350 + 10, $y, $bw, $bh)
            $speakText = ([string]$msg.title + '. ' + ((@($msg.steps) | Where-Object { $_ }) -join '. ') + '. ' + [string]$msg.tip)
            $bs.Add_Click({ Speak-Text $speakText $voice }.GetNewClosure())
            $f.Controls.Add($bs)
        } else { $b.SetBounds((350 - [int]($bw / 2)), $y, $bw, $bh) }
        Style-Button $b $true
        if ($K) { $b.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 14) }
        $f.Controls.Add($b); $y += $bh + 20
        $b.Add_Click({ Close-Guide })
        $f.AcceptButton = $b
        $maxH = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea.Height - 40
        $f.ClientSize = New-Object System.Drawing.Size($CW, [Math]::Min($y, $maxH))
        if ($y -gt $maxH) { $f.AutoScroll = $true; $f.AutoScrollMinSize = New-Object System.Drawing.Size(($CW - 20), $y); $hd.Width = $CW - 20 }
        $script:guideForm = $f
        $secs = 0; try { $secs = [int]$msg.secs } catch { }
        if ($secs -gt 0) {
            $script:guideTimer = New-Object System.Windows.Forms.Timer
            $script:guideTimer.Interval = $secs * 1000
            $script:guideTimer.Add_Tick({ Close-Guide })
            $script:guideTimer.Start()
        }
        $f.Show(); $f.Activate()
    }
    function Open-GuideList {
        $gdir = Join-Path $Root 'guide'
        $items = @()
        if (Test-Path -LiteralPath $gdir) {
            foreach ($jf in (Get-ChildItem -LiteralPath $gdir -Filter '*.json' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)) {
                try { $g = Get-Content -LiteralPath $jf.FullName -Raw -Encoding UTF8 | ConvertFrom-Json; if ($g.title) { $items += $g } } catch { }
            }
        }
        if ($items.Count -eq 0) { Show-Message 'Hướng dẫn thao tác' 'Thầy/cô chưa gửi hướng dẫn nào. Khi có, em sẽ xem lại được ở đây.' 0; return }
        $blue = [System.Drawing.Color]::FromArgb(37, 99, 235)
        $f = New-Object System.Windows.Forms.Form
        $f.Text = 'Hướng dẫn thao tác'; $f.TopMost = $true; $f.StartPosition = 'CenterScreen'; $f.FormBorderStyle = 'FixedDialog'; $f.ShowIcon = $false
        $f.MinimizeBox = $false; $f.MaximizeBox = $false; $f.ClientSize = New-Object System.Drawing.Size(480, 400); $f.BackColor = [System.Drawing.Color]::FromArgb(248, 250, 252)
        $hd = New-Object System.Windows.Forms.Label
        $hd.Text = 'Hướng dẫn thầy/cô đã gửi'; $hd.Font = New-Object System.Drawing.Font('Segoe UI', 14, [System.Drawing.FontStyle]::Bold)
        $hd.ForeColor = [System.Drawing.Color]::White; $hd.BackColor = $blue; $hd.TextAlign = 'MiddleLeft'; $hd.Padding = New-Object System.Windows.Forms.Padding(20, 0, 0, 0); $hd.SetBounds(0, 0, 480, 56)
        $lb = New-Object System.Windows.Forms.ListBox
        $lb.Font = New-Object System.Drawing.Font('Segoe UI', 12); $lb.SetBounds(20, 72, 440, 250); $lb.BorderStyle = 'None'; $lb.ItemHeight = 28; $lb.DrawMode = 'OwnerDrawFixed'
        $lb.Add_DrawItem({ param($s, $e)
            if ($e.Index -lt 0) { return }
            $sel = (($e.State -band [System.Windows.Forms.DrawItemState]::Selected) -ne 0)
            $bg = $(if ($sel) { [System.Drawing.Color]::FromArgb(219, 234, 254) } else { [System.Drawing.Color]::White })
            $br = New-Object System.Drawing.SolidBrush($bg); $e.Graphics.FillRectangle($br, $e.Bounds); $br.Dispose()
            [System.Windows.Forms.TextRenderer]::DrawText($e.Graphics, ([string][char]0x25B6 + '  ' + [string]$s.Items[$e.Index]), $s.Font, (New-Object System.Drawing.Point(($e.Bounds.X + 8), ($e.Bounds.Y + 3))), [System.Drawing.Color]::FromArgb(15, 23, 42))
        })
        foreach ($g in $items) { [void]$lb.Items.Add([string]$g.title) }
        $lb.SelectedIndex = 0
        $bo = New-Object System.Windows.Forms.Button
        $bo.Text = 'Xem'; $bo.SetBounds(130, 340, 100, 42); Style-Button $bo $true
        $bc = New-Object System.Windows.Forms.Button
        $bc.Text = 'Đóng'; $bc.SetBounds(250, 340, 100, 42); Style-Button $bc $false
        $f.Controls.AddRange(@($hd, $lb, $bo, $bc))
        $open = { if ($lb.SelectedIndex -ge 0) { Show-Guide $items[$lb.SelectedIndex] $false } }.GetNewClosure()
        $bo.Add_Click($open); $lb.Add_DoubleClick($open); $bc.Add_Click({ $f.Close() }.GetNewClosure())
        $f.AcceptButton = $bo
        $f.Show(); $f.Activate()
    }

    # ---------- mở trang web / nhận tài liệu ----------
    function Open-Url($msg) {
        $u = [string]$msg.url
        if ($u -notmatch '^https?://[^\s<>"'']{3,500}$') { return }
        Start-Process $u
    }
    function Receive-Handout($msg) {
        $id = [string]$msg.id
        if ($id -notmatch '^[0-9a-f]{10,24}$') { return }
        $src = Join-Path (Join-Path $Root 'handout') $id
        if (-not (Test-Path -LiteralPath $src)) { return }
        $label = ([string]$msg.label) -replace '[\\/:*?"<>|]', ' '
        if (-not $label.Trim()) { $label = 'Tai lieu cua thay co' }
        $dst = Join-Path ([Environment]::GetFolderPath('Desktop')) $label.Trim()
        if (-not (Test-Path -LiteralPath $dst)) { New-Item -ItemType Directory -Path $dst -Force | Out-Null }
        $first = $null
        foreach ($n in @($msg.files)) {
            $n = [System.IO.Path]::GetFileName([string]$n)
            if (-not $n) { continue }
            $p = Join-Path $src $n
            if (Test-Path -LiteralPath $p) { Copy-Item -LiteralPath $p -Destination (Join-Path $dst $n) -Force; if (-not $first) { $first = Join-Path $dst $n } }
        }
        Show-Message 'Giáo viên gửi tài liệu' ('Đã chép vào thư mục "' + $label.Trim() + '" trên màn hình nền.') 8
        if ($msg.open -eq 'first' -and $first) { Start-Process -FilePath $first }
        elseif ($msg.open -ne 'none') { Start-Process -FilePath 'explorer.exe' -ArgumentList ('"' + $dst + '"') }
    }

    # ---------- khóa màn hình kèm lời nhắn (mềm: chỉ che màn hình, giáo viên gửi lệnh mở để tắt) ----------
    function Show-Block($msg) {
        Close-Block
        $forms = @(); $clocks = @()
        $text = [string]$msg.text
        $styled = ([string]$msg.c1) -ne ''
        $white = [System.Drawing.Color]::White
        foreach ($s in [System.Windows.Forms.Screen]::AllScreens) {
            $f = New-Object System.Windows.Forms.Form
            $f.FormBorderStyle = 'None'
            $f.StartPosition = 'Manual'
            $f.Bounds = $s.Bounds
            $f.TopMost = $true
            $f.ShowInTaskbar = $false
            $f.BackColor = [System.Drawing.Color]::FromArgb(15, 23, 42)
            $W = $s.Bounds.Width; $H = $s.Bounds.Height
            $u = [Math]::Max(1.0, $H / 1080.0)
            if ($styled) {
                # nền (ảnh hoặc màu chuyển sắc) vẽ sẵn, chữ là các nhãn trong suốt phía trên
                $bmp = New-Object System.Drawing.Bitmap([Math]::Max(1, [int]($W / 2)), [Math]::Max(1, [int]($H / 2)))
                $g = [System.Drawing.Graphics]::FromImage($bmp)
                try {
                    $rect = New-Object System.Drawing.Rectangle(0, 0, $bmp.Width, $bmp.Height)
                    $bgFile = ''
                    if ([string]$msg.bg -match '^[0-9a-f]{16}$') { $bgFile = Join-Path (Join-Path $Root 'wall') ([string]$msg.bg + '.jpg') }
                    if ($bgFile -and (Test-Path -LiteralPath $bgFile)) {
                        $img = [System.Drawing.Image]::FromFile($bgFile)
                        try {
                            $sc = [Math]::Max($bmp.Width / $img.Width, $bmp.Height / $img.Height)
                            $iw = $img.Width * $sc; $ih = $img.Height * $sc
                            $g.DrawImage($img, [single](($bmp.Width - $iw) / 2), [single](($bmp.Height - $ih) / 2), [single]$iw, [single]$ih)
                        } finally { $img.Dispose() }
                        $a = [int]([Math]::Min(80, [Math]::Max(0, [int]$msg.dim)) * 255 / 100)
                        $ov = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb($a, 0, 0, 0))
                        $g.FillRectangle($ov, $rect); $ov.Dispose()
                    } else {
                        $lg = New-Object System.Drawing.Drawing2D.LinearGradientBrush($rect, (Get-Color ([string]$msg.c1) '#0f172a'), (Get-Color ([string]$msg.c2) '#1e293b'), 45.0)
                        $g.FillRectangle($lg, $rect); $lg.Dispose()
                    }
                } finally { $g.Dispose() }
                $f.BackgroundImage = $bmp
                $f.BackgroundImageLayout = 'Stretch'
            }
            $mk = {
                param($txt, $size, $bold, $x, $y, $w, $h)
                $l = New-Object System.Windows.Forms.Label
                $l.Text = $txt; $l.ForeColor = $white; $l.BackColor = [System.Drawing.Color]::Transparent
                $l.Font = New-Object System.Drawing.Font('Segoe UI', [single]($size * $u), $(if ($bold) { [System.Drawing.FontStyle]::Bold } else { [System.Drawing.FontStyle]::Regular }), [System.Drawing.GraphicsUnit]::Pixel)
                $l.TextAlign = 'MiddleCenter'
                $l.SetBounds([int]$x, [int]$y, [int]$w, [int]$h)
                $f.Controls.Add($l)
                return $l
            }
            if ($styled) {
                $t = ([string]$msg.icon + ' ' + [string]$msg.title).Trim()
                [void](& $mk $t 64 $true 0 ($H * 0.16) $W (110 * $u))
                [void](& $mk $text 44 $false ($W * 0.1) ($H * 0.34) ($W * 0.8) ($H * 0.34))
                if ([string]$msg.name -or [int]$msg.no -gt 0) {
                    $nm = [string]$msg.name; if ([int]$msg.no -gt 0) { $nm = ($nm + '  ·  Máy số ' + [int]$msg.no).Trim(' ', '·') }
                    [void](& $mk $nm 36 $true 0 ($H * 0.76) $W (70 * $u))
                }
                if ($msg.clock -eq $true) {
                    $c = & $mk ([DateTime]::Now.ToString('HH:mm')) 48 $true ($W - 260 * $u) (30 * $u) (230 * $u) (80 * $u)
                    $clocks += $c
                }
            } else {
                $l = New-Object System.Windows.Forms.Label
                $l.Text = $text; $l.ForeColor = $white
                $l.Font = New-Object System.Drawing.Font('Segoe UI', 32, [System.Drawing.FontStyle]::Bold)
                $l.TextAlign = 'MiddleCenter'; $l.Dock = 'Fill'
                $f.Controls.Add($l)
            }
            $f.Add_FormClosing({ param($sender, $e) if (-not $script:allowClose) { $e.Cancel = $true } })
            $f.Show()
            $forms += $f
        }
        $script:blockForms = $forms
        $script:blockClocks = $clocks
    }
    function Close-Block {
        $script:allowClose = $true
        foreach ($f in $script:blockForms) { try { $f.Close() } catch {} }
        $script:blockForms = @()
        $script:allowClose = $false
    }

    # ---------- nộp bài ----------
    $MaxFiles = 200; $MaxBytes = 200MB; $MaxOne = 24MB
    function Submit-Items($items) {
        # items: danh sách @{src=...; rel=...}
        if ($items.Count -eq 0) { return }
        $tot = 0L
        foreach ($i in $items) { $tot += (Get-Item -LiteralPath $i.src).Length }
        $big = @($items | Where-Object { (Get-Item -LiteralPath $_.src).Length -gt $MaxOne })
        if ($items.Count -gt $MaxFiles -or $tot -gt $MaxBytes -or $big.Count -gt 0) {
            [void][System.Windows.Forms.MessageBox]::Show("Bài nộp quá lớn (tối đa 200 tệp, 200 MB, mỗi tệp tối đa 24 MB). Hãy nén lại hoặc chọn ít tệp hơn.", 'Nộp bài', 'OK', 'Warning')
            return
        }
        $id = Get-Date -Format 'yyyyMMdd-HHmmss'
        $dest = Join-Path $Submit $id
        New-Item -ItemType Directory -Path $dest -Force | Out-Null
        foreach ($i in $items) {
            $to = Join-Path $dest $i.rel
            $dir = Split-Path -Parent $to
            if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
            Copy-Item -LiteralPath $i.src -Destination $to -Force
        }
        Send-Event @{ t = 'submit'; id = $id; files = $items.Count; bytes = $tot }
        [void][System.Windows.Forms.MessageBox]::Show(("Đã nộp {0} tệp cho giáo viên." -f $items.Count), 'Nộp bài', 'OK', 'Information')
    }
    function Submit-Files {
        $dlg = New-Object System.Windows.Forms.OpenFileDialog
        $dlg.Multiselect = $true
        $dlg.Title = 'Chọn các tệp cần nộp'
        if ($dlg.ShowDialog($script:float) -ne 'OK') { return }
        $items = @()
        foreach ($p in $dlg.FileNames) { $items += @{ src = $p; rel = (Split-Path -Leaf $p) } }
        Submit-Items $items
    }
    function Submit-Folder {
        $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
        $dlg.Description = 'Chọn thư mục bài làm cần nộp'
        if ($dlg.ShowDialog($script:float) -ne 'OK') { return }
        $root = $dlg.SelectedPath.TrimEnd('\')
        $name = Split-Path -Leaf $root
        $items = @()
        foreach ($f in (Get-ChildItem -LiteralPath $root -Recurse -File -ErrorAction SilentlyContinue)) {
            $items += @{ src = $f.FullName; rel = (Join-Path $name $f.FullName.Substring($root.Length).TrimStart('\')) }
        }
        Submit-Items $items
    }

    # ---------- giơ tay ----------
    # cài đặt do giáo viên gửi (hiện chỉ có: cho phép giơ tay hay không), nhớ lại qua lần khởi động
    $CfgFile = Join-Path $Root 'student.cfg.json'
    $script:handOn = $true
    $script:actOn = $true
    $script:barOn = $true
    $script:liveUntil = [DateTime]::MinValue; $script:liveSec = 5; $script:lastThumb = [DateTime]::MinValue
    try { if (Test-Path -LiteralPath $CfgFile) { $c0 = Get-Content -LiteralPath $CfgFile -Raw -Encoding UTF8 | ConvertFrom-Json; if ($c0.hand -eq $false) { $script:handOn = $false }; if ($c0.act -eq $false) { $script:actOn = $false }; if ($c0.bar -eq $false) { $script:barOn = $false } } } catch { }
    function Update-Pill {
        $eye = if ($script:liveUntil -gt [DateTime]::Now) { [string][char]0x25CF + ' ' } else { '' }   # chấm tròn báo "giáo viên đang xem màn hình"
        if (-not $script:handOn) { $script:float.BackColor = [System.Drawing.Color]::FromArgb(37, 99, 235); $script:pill.Text = $eye + 'Nộp bài'; return }
        if ($script:raised) { $script:float.BackColor = [System.Drawing.Color]::FromArgb(234, 88, 12); $script:pill.Text = $eye + [string][char]0x270B + ' Đang giơ tay' }
        else { $script:float.BackColor = [System.Drawing.Color]::FromArgb(37, 99, 235); $script:pill.Text = $eye + [string][char]0x270B + ' Giơ tay' }
    }
    # ẩn/hiện nút nổi (thanh hỗ trợ). Ẩn chỉ là Hide(): trợ lý vẫn chạy, các cửa sổ khác (tin nhắn, khóa, bài kiểm tra) vẫn hiện bình thường
    function Apply-Bar {
        try {
            if ($script:barOn) { $script:float.Show(); $script:float.TopMost = $true } else { $script:float.Hide() }
        } catch { Log ('bar: ' + $_.Exception.Message) }
    }
    function Toggle-Hand {
        if (-not $script:handOn) { return }
        $script:raised = -not $script:raised
        Send-Event @{ t = 'hand'; on = $script:raised }
        Update-Pill
    }

    # ---------- nút nổi nhỏ ở góc màn hình + menu ----------
    $script:float = New-Object System.Windows.Forms.Form
    $script:float.FormBorderStyle = 'None'
    $script:float.ShowInTaskbar = $false
    $script:float.TopMost = $true
    $script:float.StartPosition = 'Manual'
    $script:float.Size = New-Object System.Drawing.Size(118, 32)
    $wa = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    $script:float.Location = New-Object System.Drawing.Point(($wa.Right - 132), ($wa.Bottom - 46))
    $script:float.Opacity = 0.88
    $script:pill = New-Object System.Windows.Forms.Label
    $script:pill.Dock = 'Fill'
    $script:pill.TextAlign = 'MiddleCenter'
    $script:pill.ForeColor = [System.Drawing.Color]::White
    $script:pill.Font = New-Object System.Drawing.Font('Segoe UI', 10, [System.Drawing.FontStyle]::Bold)
    $script:pill.Cursor = [System.Windows.Forms.Cursors]::Hand
    $script:float.Controls.Add($script:pill)
    $script:float.Add_Shown({ if (-not $script:barOn) { Apply-Bar } })   # Application.Run luôn hiện form lần đầu, nên ẩn lại ngay nếu đang tắt
    Update-Pill

    $menu = New-Object System.Windows.Forms.ContextMenuStrip
    $miHand = $menu.Items.Add('Giơ tay hỏi thầy/cô')
    $miOk = $menu.Items.Add('Em hiểu rồi')
    $miLost = $menu.Items.Add('Em chưa hiểu')
    $script:react = ''
    function Set-React([string]$v) {
        $script:react = $v
        $miOk.Text = $(if ($v -eq 'ok') { [string][char]0x2714 + ' Em hiểu rồi' } else { 'Em hiểu rồi' })
        $miLost.Text = $(if ($v -eq 'lost') { [string][char]0x2714 + ' Em chưa hiểu' } else { 'Em chưa hiểu' })
    }
    $miOk.Add_Click({ try { Set-React 'ok'; Send-Event @{ t = 'react'; v = 'ok' } } catch { Log ('react: ' + $_.Exception.Message) } })
    $miLost.Add_Click({ try { Set-React 'lost'; Send-Event @{ t = 'react'; v = 'lost' } } catch { Log ('react: ' + $_.Exception.Message) } })
    $miGuide = $menu.Items.Add('Hướng dẫn thao tác...')
    $miGuide.Add_Click({ try { Open-GuideList } catch { Log ('guide list: ' + $_.Exception.Message) } })
    $miFiles = $menu.Items.Add('Nộp tệp...')
    $miFolder = $menu.Items.Add('Nộp thư mục...')
    $miHand.Visible = $script:handOn
    $miHand.Add_Click({ try { Toggle-Hand } catch { Log ('hand: ' + $_.Exception.Message) } })
    $miFiles.Add_Click({ try { Submit-Files } catch { Log ('submit files: ' + $_.Exception.Message) } })
    $miFolder.Add_Click({ try { Submit-Folder } catch { Log ('submit folder: ' + $_.Exception.Message) } })

    # bấm = mở menu, kéo = di chuyển nút
    $script:drag = $null
    $script:moved = $false
    $script:pill.Add_MouseDown({ param($s, $e) if ($e.Button -eq 'Left') { $script:drag = [System.Windows.Forms.Cursor]::Position; $script:moved = $false } })
    $script:pill.Add_MouseMove({ param($s, $e)
        if ($script:drag -ne $null -and $e.Button -eq 'Left') {
            $p = [System.Windows.Forms.Cursor]::Position
            $dx = $p.X - $script:drag.X; $dy = $p.Y - $script:drag.Y
            if ([Math]::Abs($dx) + [Math]::Abs($dy) -gt 5) {
                $script:moved = $true
                $script:float.Location = New-Object System.Drawing.Point(($script:float.Location.X + $dx), ($script:float.Location.Y + $dy))
                $script:drag = $p
            }
        } })
    $script:pill.Add_MouseUp({ param($s, $e)
        if ($e.Button -eq 'Left' -and -not $script:moved) {
            $miHand.Text = if ($script:raised) { 'Hạ tay xuống' } else { 'Giơ tay hỏi thầy/cô' }
            $menu.Show([System.Windows.Forms.Cursor]::Position)
        }
        $script:drag = $null })

    # ---------- hình nền theo tiết (vẽ ngay trên máy, kèm số máy và tên em ngồi) ----------
    Add-Type -Namespace KV -Name Wp -MemberDefinition '[System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)] public static extern int SystemParametersInfo(int a, int b, string c, int d);'
    $WallDir  = Join-Path $env:LOCALAPPDATA 'KhoaVeyon'
    $WallOrig = Join-Path $WallDir 'wall-orig.txt'
    $WallLast = Join-Path $WallDir 'wall-last.json'
    $WallPol  = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Policies\ActiveDesktop'
    function Set-WallLock([bool]$on) {
        try {
            if ($on) {
                if (-not (Test-Path $WallPol)) { New-Item -Path $WallPol -Force | Out-Null }
                Set-ItemProperty -Path $WallPol -Name NoChangingWallPaper -Value 1 -Type DWord
            } elseif (Test-Path $WallPol) { Remove-ItemProperty -Path $WallPol -Name NoChangingWallPaper -ErrorAction SilentlyContinue }
        } catch { Log ('wall lock: ' + $_.Exception.Message) }
    }
    function Set-Wall([string]$path) {
        $k = 'HKCU:\Control Panel\Desktop'
        Set-ItemProperty -Path $k -Name WallpaperStyle -Value '10'
        Set-ItemProperty -Path $k -Name TileWallpaper -Value '0'
        [KV.Wp]::SystemParametersInfo(20, 0, $path, 3) | Out-Null
    }
    function Get-Color([string]$hex, [string]$fallback) {
        try { return [System.Drawing.ColorTranslator]::FromHtml($hex) } catch { return [System.Drawing.ColorTranslator]::FromHtml($fallback) }
    }
    function Show-Wallpaper($msg) {
        if (-not (Test-Path -LiteralPath $WallDir)) { New-Item -ItemType Directory -Path $WallDir -Force | Out-Null }
        if (-not (Test-Path -LiteralPath $WallOrig)) {   # nhớ hình nền gốc của em một lần duy nhất
            $cur = (Get-ItemProperty 'HKCU:\Control Panel\Desktop').WallPaper
            [System.IO.File]::WriteAllText($WallOrig, [string]$cur, $utf8)
        }
        Set-WallLock $false
        $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
        $W = [Math]::Max(800, $b.Width); $H = [Math]::Max(600, $b.Height)
        $bmp = New-Object System.Drawing.Bitmap($W, $H)
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        try {
            $g.SmoothingMode = 'AntiAlias'; $g.TextRenderingHint = 'AntiAliasGridFit'
            $rect = New-Object System.Drawing.Rectangle(0, 0, $W, $H)
            $bgFile = ''
            if ([string]$msg.bg -match '^[0-9a-f]{16}$') { $bgFile = Join-Path (Join-Path $Root 'wall') ([string]$msg.bg + '.jpg') }
            if ($bgFile -and (Test-Path -LiteralPath $bgFile)) {
                $img = [System.Drawing.Image]::FromFile($bgFile)
                try {
                    $sc = [Math]::Max($W / $img.Width, $H / $img.Height)
                    $iw = $img.Width * $sc; $ih = $img.Height * $sc
                    $g.DrawImage($img, [single](($W - $iw) / 2), [single](($H - $ih) / 2), [single]$iw, [single]$ih)
                } finally { $img.Dispose() }
                $a = [int]([Math]::Min(80, [Math]::Max(0, [int]$msg.dim)) * 255 / 100)
                $ov = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb($a, 0, 0, 0))
                $g.FillRectangle($ov, $rect); $ov.Dispose()
            } else {
                $lg = New-Object System.Drawing.Drawing2D.LinearGradientBrush($rect, (Get-Color ([string]$msg.c1) '#1d4ed8'), (Get-Color ([string]$msg.c2) '#0ea5e9'), 45.0)
                $g.FillRectangle($lg, $rect); $lg.Dispose()
            }
            $white = [System.Drawing.Brushes]::White
            $sf = New-Object System.Drawing.StringFormat
            $sf.Alignment = 'Center'; $sf.LineAlignment = 'Center'
            $unit = [Math]::Max(1, $H / 1080.0)
            $fT = New-Object System.Drawing.Font('Segoe UI', [single](60 * $unit), [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
            $fS = New-Object System.Drawing.Font('Segoe UI', [single](34 * $unit), [System.Drawing.FontStyle]::Regular, [System.Drawing.GraphicsUnit]::Pixel)
            $cy = $H * 0.30
            if ([string]$msg.title) { $g.DrawString([string]$msg.title, $fT, $white, (New-Object System.Drawing.RectangleF(0, [single]($cy - 70 * $unit), $W, [single](140 * $unit))), $sf) }
            if ([string]$msg.sub) { $g.DrawString([string]$msg.sub, $fS, $white, (New-Object System.Drawing.RectangleF(0, [single]($cy + 70 * $unit), $W, [single](70 * $unit))), $sf) }
            if ([int]$msg.no -gt 0 -or [string]$msg.name) {   # thẻ tên: góc dưới bên phải, không che biểu tượng bên trái
                $fN = New-Object System.Drawing.Font('Segoe UI', [single](46 * $unit), [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Pixel)
                $fM = New-Object System.Drawing.Font('Segoe UI', [single](28 * $unit), [System.Drawing.FontStyle]::Regular, [System.Drawing.GraphicsUnit]::Pixel)
                $cw = 520 * $unit; $ch = 150 * $unit
                $cx = $W - $cw - 60 * $unit; $cyy = $H - $ch - 110 * $unit
                $card = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(150, 0, 0, 0))
                $g.FillRectangle($card, [single]$cx, [single]$cyy, [single]$cw, [single]$ch); $card.Dispose()
                if ([string]$msg.name) { $g.DrawString([string]$msg.name, $fN, $white, (New-Object System.Drawing.RectangleF([single]$cx, [single]$cyy, [single]$cw, [single]($ch * 0.62))), $sf) }
                if ([int]$msg.no -gt 0) { $g.DrawString(('Máy số ' + [int]$msg.no), $fM, $white, (New-Object System.Drawing.RectangleF([single]$cx, [single]($cyy + $ch * 0.58), [single]$cw, [single]($ch * 0.38))), $sf) }
            }
        } finally { $g.Dispose() }
        $out = Join-Path $WallDir 'wall.png'
        $tmp = Join-Path $WallDir 'wall.tmp.png'
        $bmp.Save($tmp, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
        Move-Item -LiteralPath $tmp -Destination $out -Force
        Set-Wall $out
        if ($msg.lock -eq $true) { Set-WallLock $true }
        try { [System.IO.File]::WriteAllText($WallLast, ($msg | ConvertTo-Json -Compress), $utf8) } catch { }   # nhớ để tự vẽ lại nếu máy khởi động lại mà mất hình nền
    }
    # Dat lai chuot, co chu, bo loc mau, kinh lup, tuong phan cao (va ti le man hinh neu duoc yeu cau) ve mac dinh khi hoc sinh nghich cai dat
    function Reset-UiSettings($msg) {
        # Moi nhom buoc chay trong try rieng: mot buoc loi khong lam bo qua cac buoc sau (truoc day loi o buoc dau thi nut "dat lai" khong lam gi ca)
        $fails = @()
        $ak = 'HKCU:\Software\Microsoft\Accessibility'
        try {   # co chu, kich co con tro, mau con tro (Windows 11: trang / den / dao mau / tuy chinh)
            if (-not (Test-Path $ak)) { New-Item -Path $ak -Force | Out-Null }
            Set-ItemProperty -Path $ak -Name TextScaleFactor -Value 100 -Type DWord
            Set-ItemProperty -Path $ak -Name CursorSize -Value 1 -Type DWord
            Set-ItemProperty -Path $ak -Name CursorType -Value 0 -Type DWord   # 0 = con tro trang (mac dinh)
            Remove-ItemProperty -Path $ak -Name CursorColor -ErrorAction SilentlyContinue   # bo mau con tro tuy chinh
        } catch { $fails += ('co chu/mau con tro: ' + $_.Exception.Message) }
        try {   # bo con tro chuot ve "Windows Default" (hoc sinh hay chon bo Windows Black, con tro lon, con tro khac mau...)
            $ck = 'HKCU:\Control Panel\Cursors'
            if (-not (Test-Path $ck)) { New-Item -Path $ck -Force | Out-Null }
            $cd = Join-Path $env:SystemRoot 'cursors'
            $map = [ordered]@{ AppStarting = 'aero_working.ani'; Arrow = 'aero_arrow.cur'; Hand = 'aero_link.cur'; Help = 'aero_helpsel.cur'; No = 'aero_unavail.cur'; NWPen = 'aero_pen.cur'; SizeAll = 'aero_move.cur'; SizeNESW = 'aero_nesw.cur'; SizeNS = 'aero_ns.cur'; SizeNWSE = 'aero_nwse.cur'; SizeWE = 'aero_ew.cur'; UpArrow = 'aero_up.cur'; Wait = 'aero_busy.ani' }
            foreach ($k in $map.Keys) { Set-ItemProperty -Path $ck -Name $k -Value (Join-Path $cd $map[$k]) -Type String }
            Set-ItemProperty -Path $ck -Name Crosshair -Value '' -Type String
            Set-ItemProperty -Path $ck -Name IBeam -Value '' -Type String
            Set-ItemProperty -Path $ck -Name '(Default)' -Value 'Windows Default' -Type String
            Set-ItemProperty -Path $ck -Name 'Scheme Source' -Value 2 -Type DWord
            Set-ItemProperty -Path $ck -Name CursorBaseSize -Value 32 -Type DWord
        } catch { $fails += ('bo con tro: ' + $_.Exception.Message) }
        try {   # bo loc mau, kinh lup
            $cf = 'HKCU:\Software\Microsoft\ColorFiltering'
            if (Test-Path $cf) { Set-ItemProperty -Path $cf -Name Active -Value 0 -Type DWord }
            Get-Process -Name Magnify -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        } catch { $fails += ('bo loc mau/kinh lup: ' + $_.Exception.Message) }
        try {   # toc do chuot, nut chuot, tuong phan cao va nap lai con tro (phai chay SAU khi da ghi registry o tren)
            if (-not ('KV.UiReset' -as [type])) {
                Add-Type -Namespace KV -Name UiReset -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll", EntryPoint = "SystemParametersInfoW")] static extern bool SpiI(uint a, uint b, System.IntPtr c, uint d);
[System.Runtime.InteropServices.DllImport("user32.dll", EntryPoint = "SystemParametersInfoW")] static extern bool SpiM(uint a, uint b, int[] c, uint d);
[System.Runtime.InteropServices.DllImport("user32.dll", EntryPoint = "SystemParametersInfoW")] static extern bool SpiH(uint a, uint b, ref HC c, uint d);
[System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)] static extern System.IntPtr SendMessageTimeout(System.IntPtr h, uint m, System.IntPtr w, string l, uint f, uint t, out System.IntPtr r);
[System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)] struct HC { public uint cb; public uint flags; public System.IntPtr scheme; }
public static void Run() {
    SpiI(0x71, 0, (System.IntPtr)10, 3);          // toc do con tro 10/20
    SpiI(0x21, 0, System.IntPtr.Zero, 3);         // khong doi nut trai phai
    SpiI(0x20, 500, System.IntPtr.Zero, 3);       // thoi gian nhap doi 500 ms
    SpiI(0x5D, 0, System.IntPtr.Zero, 3);         // khong de vet con tro
    SpiI(0x69, 3, System.IntPtr.Zero, 3);         // con lan: 3 dong
    SpiM(0x4, 0, new int[] { 6, 10, 1 }, 3);      // tang toc con tro mac dinh
    HC h = new HC(); h.cb = (uint)System.Runtime.InteropServices.Marshal.SizeOf(typeof(HC)); h.flags = 0; SpiH(0x43, h.cb, ref h, 3);   // tat tuong phan cao
    SpiI(0x57, 0, System.IntPtr.Zero, 0);         // nap lai con tro
    System.IntPtr r; SendMessageTimeout(new System.IntPtr(0xFFFF), 0x1A, System.IntPtr.Zero, "TextScaleFactor", 2, 1500, out r);
}
'@
            }
            [KV.UiReset]::Run()
        } catch { $fails += ('chuot/tuong phan cao: ' + $_.Exception.Message) }
        try {
            if ($msg.dpi -eq $true) {
                Set-ItemProperty -Path 'HKCU:\Control Panel\Desktop' -Name LogPixels -Value 96 -Type DWord
                Set-ItemProperty -Path 'HKCU:\Control Panel\Desktop' -Name Win8DpiScaling -Value 0 -Type DWord
                $wm = 'HKCU:\Control Panel\Desktop\WindowMetrics'
                if (Test-Path $wm) { Set-ItemProperty -Path $wm -Name AppliedDPI -Value 96 -Type DWord }
            }
        } catch { $fails += ('ti le man hinh: ' + $_.Exception.Message) }
        if ($fails.Count -gt 0) { Log ('ui reset: LOI ' + ($fails -join ' | ')) }
        else { Log ('ui reset: da dat lai chuot, mau con tro, co chu, bo loc mau, kinh lup' + $(if ($msg.dpi -eq $true) { ', ti le man hinh 100% (co hieu luc sau khi dang xuat)' } else { '' })) }
    }
    # Cho phan mem (vi du UniKey) chay khong hoi UAC: dat lop tuong thich RUNASINVOKER cho tung nguoi dung (HKCU, khong can quyen quan tri). on=false thi go lai.
    $UacFile = Join-Path $WallDir 'uacfix.json'
    function Set-UacFix($msg) {
        $lk = 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\Layers'
        $mine = @()
        try { if (Test-Path -LiteralPath $UacFile) { $mine = @((Get-Content -LiteralPath $UacFile -Raw -Encoding UTF8 | ConvertFrom-Json).paths) } } catch { }
        if ($msg.on -eq $false) {
            foreach ($p in $mine) { try { Remove-ItemProperty -Path $lk -Name ([string]$p) -ErrorAction SilentlyContinue } catch { } }
            Remove-Item -LiteralPath $UacFile -Force -ErrorAction SilentlyContinue
            Log ('uac fix: da go ' + $mine.Count + ' muc')
            return
        }
        $names = @(@($msg.names) | ForEach-Object { [string]$_ } | Where-Object { $_ -match '^[A-Za-z0-9._ -]{1,60}\.exe$' })
        if ($names.Count -eq 0) { Log 'uac fix: khong co ten .exe hop le'; return }
        $roots = @($env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramData, (Join-Path $env:USERPROFILE 'Desktop'), (Join-Path $env:USERPROFILE 'Downloads'), (Join-Path $env:USERPROFILE 'Documents'), (Join-Path $env:PUBLIC 'Desktop'), 'C:\cmd', 'C:\') | Where-Object { $_ -and (Test-Path -LiteralPath $_) }
        $found = New-Object System.Collections.Generic.List[string]
        foreach ($r in $roots) {
            $depth = if ($r -eq 'C:\') { 2 } else { 3 }
            foreach ($n in $names) {
                try { foreach ($f in @(Get-ChildItem -LiteralPath $r -Filter $n -Recurse -Depth $depth -File -ErrorAction SilentlyContinue)) { if (-not $found.Contains($f.FullName)) { $found.Add($f.FullName) } } } catch { }
            }
        }
        if (-not (Test-Path $lk)) { New-Item -Path $lk -Force | Out-Null }
        foreach ($p in $found) { Set-ItemProperty -Path $lk -Name $p -Value '~ RUNASINVOKER' -Type String }
        $all = @($mine) + @($found) | Select-Object -Unique
        [System.IO.File]::WriteAllText($UacFile, (@{ paths = @($all) } | ConvertTo-Json -Compress), $utf8)
        Log ('uac fix: tim thay ' + $found.Count + ' tep (' + ($names -join ', ') + ')')
    }
    function Restore-Wallpaper {
        Remove-Item -LiteralPath $WallLast -Force -ErrorAction SilentlyContinue
        Set-WallLock $false
        if (Test-Path -LiteralPath $WallOrig) {
            $o = [System.IO.File]::ReadAllText($WallOrig, $utf8).Trim()
            Set-Wall $o   # chuỗi rỗng nghĩa là nền trơn như ban đầu
            Remove-Item -LiteralPath $WallOrig -Force -ErrorAction SilentlyContinue
        }
    }

    # ---------- tự phục hồi hình nền theo tiết sau khi khởi động lại (Windows/hồ sơ người dùng có thể đặt lại nền lúc đăng nhập) ----------
    $script:wallHealAt = @([DateTime]::Now.AddSeconds(20), [DateTime]::Now.AddSeconds(75), [DateTime]::Now.AddMinutes(4))
    $script:wallHealLast = [DateTime]::Now
    function Wall-Heal {
        if (-not (Test-Path -LiteralPath $WallLast)) { return }
        $now = [DateTime]::Now
        $boot = $false
        if ($script:wallHealAt.Count -gt 0 -and $now -ge $script:wallHealAt[0]) { $boot = $true; $script:wallHealAt = @($script:wallHealAt | Select-Object -Skip 1) }
        $msg = $null
        try { $msg = Get-Content -LiteralPath $WallLast -Raw -Encoding UTF8 | ConvertFrom-Json } catch { return }
        if ($msg -eq $null) { return }
        $png = Join-Path $WallDir 'wall.png'
        $keep = ($msg.lock -eq $true)   # có khóa thì giữ liên tục; không khóa thì chỉ khôi phục lúc vừa khởi động để học sinh vẫn tự đổi được
        if (-not $boot -and -not ($keep -and ($now - $script:wallHealLast).TotalSeconds -ge 60)) { return }
        $script:wallHealLast = $now
        $cur = ''
        try { $cur = [string](Get-ItemProperty 'HKCU:\Control Panel\Desktop').WallPaper } catch { }
        if ((Test-Path -LiteralPath $png) -and $cur -ieq $png) { return }
        if (-not $boot -and -not $keep) { return }
        Log ('wall heal: hình nền hiện tại "' + $cur + '" khác hình nền theo tiết, vẽ lại')
        Show-Wallpaper $msg
    }

    # ---------- báo cửa sổ đang ở trước cho trang Monitor (chỉ khi đổi, tối thiểu 10 giây một lần; máy giáo viên không phải hỏi) ----------
    Add-Type -Namespace KV -Name Fg -MemberDefinition '[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern System.IntPtr GetForegroundWindow(); [System.Runtime.InteropServices.DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(System.IntPtr h, out uint pid); [System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)] public static extern int GetWindowText(System.IntPtr h, System.Text.StringBuilder s, int n);'
    $script:lastAct = ''; $script:lastActAt = [DateTime]::MinValue
    function Report-Activity {
        if (-not $script:actOn) { return }
        $now = [DateTime]::Now
        if (($now - $script:lastActAt).TotalSeconds -lt 10) { return }
        $h = [KV.Fg]::GetForegroundWindow()
        $sb = New-Object System.Text.StringBuilder 256
        [void][KV.Fg]::GetWindowText($h, $sb, 256)
        $procId = 0
        [void][KV.Fg]::GetWindowThreadProcessId($h, [ref]$procId)
        $pn = ''
        try { $pn = (Get-Process -Id $procId -ErrorAction Stop).ProcessName.ToLower() } catch { }
        if (-not $pn -or $pn -eq 'idle') { return }
        $w = $sb.ToString(); if ($w.Length -gt 100) { $w = $w.Substring(0, 100) }
        $key = $pn + '|' + $w
        if ($key -ne $script:lastAct -or ($now - $script:lastActAt).TotalSeconds -ge 90) {
            Send-Event @{ t = 'act'; p = $pn; w = $w }
            $script:lastAct = $key; $script:lastActAt = $now
        }
    }

    # ---------- ảnh màn hình thu nhỏ cho trang Monitor (chụp và nén ngay trên máy học sinh, chỉ khi giáo viên bật xem) ----------
    $jpgCodec = [System.Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object { $_.MimeType -eq 'image/jpeg' } | Select-Object -First 1
    function Send-Thumb {
        $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
        $full = New-Object System.Drawing.Bitmap($b.Width, $b.Height)
        $g = [System.Drawing.Graphics]::FromImage($full)
        try { $g.CopyFromScreen($b.Left, $b.Top, 0, 0, $full.Size) } finally { $g.Dispose() }
        $tw = 384; $th = [int]($tw * $b.Height / [Math]::Max(1, $b.Width))
        $small = New-Object System.Drawing.Bitmap($tw, $th)
        $g2 = [System.Drawing.Graphics]::FromImage($small)
        try { $g2.InterpolationMode = 'HighQualityBicubic'; $g2.DrawImage($full, 0, 0, $tw, $th) } finally { $g2.Dispose(); $full.Dispose() }
        $b64 = ''
        try {
            foreach ($q in 55, 42, 32, 24) {
                $ms = New-Object System.IO.MemoryStream
                $ep = New-Object System.Drawing.Imaging.EncoderParameters(1)
                $ep.Param[0] = New-Object System.Drawing.Imaging.EncoderParameter([System.Drawing.Imaging.Encoder]::Quality, [long]$q)
                $small.Save($ms, $jpgCodec, $ep)
                $b64 = [Convert]::ToBase64String($ms.ToArray()); $ms.Dispose()
                if ($b64.Length -le 13500) { break }   # tệp sự kiện tối đa 16 KB
            }
        } finally { $small.Dispose() }
        if ($b64.Length -gt 0 -and $b64.Length -le 14500) { Send-Event @{ t = 'thumb'; d = $b64 } }
    }

    # ---------- đồng hồ đếm ngược toàn lớp (góc trên giữa màn hình, nhỏ, luôn nổi) ----------
    $script:timerForm = $null; $script:timerEnd = [DateTime]::MinValue; $script:timerLabel = ''
    function Stop-Timer { if ($script:timerForm) { try { $script:timerForm.Close() } catch { }; $script:timerForm = $null }; $script:timerEnd = [DateTime]::MinValue }
    function Start-Timer([int]$secs, [string]$label) {
        Stop-Timer
        $f = New-Object System.Windows.Forms.Form
        $f.FormBorderStyle = 'None'; $f.TopMost = $true; $f.ShowInTaskbar = $false; $f.StartPosition = 'Manual'
        $f.BackColor = [System.Drawing.Color]::FromArgb(30, 64, 175); $f.Opacity = 0.92
        $f.Size = New-Object System.Drawing.Size(220, 64)
        $wa = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
        $f.Location = New-Object System.Drawing.Point(($wa.Left + [int](($wa.Width - 220) / 2)), ($wa.Top + 8))
        $l = New-Object System.Windows.Forms.Label
        $l.Dock = 'Fill'; $l.TextAlign = 'MiddleCenter'; $l.ForeColor = [System.Drawing.Color]::White
        $l.Font = New-Object System.Drawing.Font('Segoe UI', 22, [System.Drawing.FontStyle]::Bold)
        $f.Controls.Add($l)
        $f.Tag = $l
        $f.Show()
        $script:timerForm = $f; $script:timerLabel = $label
        $script:timerEnd = [DateTime]::Now.AddSeconds([Math]::Max(5, [Math]::Min(10800, $secs)))
    }
    function Tick-Timer {
        if ($script:timerEnd -eq [DateTime]::MinValue -or -not $script:timerForm) { return }
        $left = [int][Math]::Ceiling(($script:timerEnd - [DateTime]::Now).TotalSeconds)
        $lb = $script:timerForm.Tag
        if ($left -le 0) {
            $lab = $script:timerLabel
            Stop-Timer
            Show-Message ([string][char]0x23F0 + ' Hết giờ!') $(if ($lab) { $lab } else { 'Đã hết thời gian.' }) 15
            return
        }
        $lb.Text = ('{0:00}:{1:00}' -f [int][Math]::Floor($left / 60), ($left % 60))
        if ($left -le 60) { $script:timerForm.BackColor = [System.Drawing.Color]::FromArgb(185, 28, 28) }
        $script:timerForm.TopMost = $true
    }

    $clockTimer = New-Object System.Windows.Forms.Timer
    $clockTimer.Interval = 500
    $clockTimer.Add_Tick({ try { Tick-Timer } catch { } })
    $clockTimer.Start()

    # ---------- khóa khi mất mạng (cấu hình do giáo viên gửi: netlock.json, mật khẩu chỉ có muối + băm SHA-256) ----------
    $NlFile = Join-Path $Root 'netlock.json'
    $script:nl = @{ on = $false; salt = ''; hash = ''; grace = 120; apps = @('winword', 'excel', 'powerpnt', 'notepad', 'calc', 'mspaint', 'explorer'); until = 'shutdown' }
    $script:nlState = 'normal'            # normal | locked | exempt (đã mở khóa, chạy hạn chế)
    $script:nlArmed = $false              # chỉ khóa sau khi đã kết nối được ít nhất một lần kể từ lúc mở máy
    $script:nlLastOk = [DateTime]::Now
    $script:nlNextCheck = [DateTime]::Now.AddSeconds(5)
    $script:nlJit = Get-Random -Minimum 0 -Maximum 20
    $script:nlLastLink = [DateTime]::MinValue
    $script:nlCheck = $null
    $script:nlForms = @(); $script:nlAllow = $false; $script:nlPw = $null; $script:nlMsg = $null
    $script:nlWrong = 0; $script:nlBan = [DateTime]::MinValue
    $script:nlExemptEnd = [DateTime]::MaxValue; $script:nlBadApp = 0; $script:nlFailEth = 0

    function Load-NlCfg {
        try {
            if (Test-Path -LiteralPath $NlFile) {
                $c = Get-Content -LiteralPath $NlFile -Raw -Encoding UTF8 | ConvertFrom-Json
                $script:nl.on = ($c.on -eq $true); $script:nl.salt = [string]$c.salt; $script:nl.hash = [string]$c.hash
                if ($c.grace) { $script:nl.grace = [Math]::Max(60, [Math]::Min(900, [int]$c.grace)) }
                if ($c.apps -ne $null) { $script:nl.apps = @($c.apps | ForEach-Object { ([string]$_).ToLower() }) }
                if ($c.until) { $script:nl.until = [string]$c.until }
            }
        } catch { Log ('netlock cfg: ' + $_.Exception.Message) }
    }
    Load-NlCfg

    function Send-Nl([string]$why, [string]$detail) {
        try { Send-Event @{ t = 'netlock'; why = $why; detail = $detail; at = [int64][DateTimeOffset]::UtcNow.ToUnixTimeSeconds() } } catch { }
    }
    function Get-NlEndpoint {
        try {
            $f = Join-Path $env:ProgramFiles 'KhoaVeyon\agent.cfg'
            foreach ($ln in (Get-Content -LiteralPath $f -ErrorAction Stop)) {
                if ($ln -match '^\s*url\s*=\s*(\S+)') { $u = [Uri]$Matches[1]; return @{ h = $u.Host; p = $u.Port } }
            }
        } catch { }
        return $null
    }
    # các mạng thật đang bật (bỏ ảo hóa, loopback, đường hầm): kiểu + có cổng ra ngoài hay không
    function Get-NlNets {
        $out = @()
        try {
            foreach ($n in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
                if ($n.OperationalStatus -ne 'Up') { continue }
                if ($n.NetworkInterfaceType -in 'Loopback', 'Tunnel') { continue }
                if ($n.Description -match 'virtual|vmware|hyper-v|vbox|loopback|bluetooth|tap-|pseudo|wan miniport') { continue }
                $gw = $false
                try { foreach ($g in $n.GetIPProperties().GatewayAddresses) { if ($g.Address.AddressFamily -eq 'InterNetwork' -and $g.Address.ToString() -ne '0.0.0.0') { $gw = $true } } } catch { }
                $out += @{ type = [string]$n.NetworkInterfaceType; gw = $gw; name = $n.Name }
            }
        } catch { }
        return $out
    }
    function Nl-StartCheck {
        $ep = Get-NlEndpoint
        if (-not $ep) { $script:nlCheck = @{ none = $true }; return }
        try { $c = New-Object System.Net.Sockets.TcpClient; $script:nlCheck = @{ c = $c; ar = $c.BeginConnect($ep.h, $ep.p, $null, $null); at = [DateTime]::Now } } catch { $script:nlCheck = @{ done = $false } }
    }
    # $null = chưa xong; $true/$false = kết quả (không biết địa chỉ giáo viên thì coi như ổn để không khóa nhầm)
    function Nl-PollCheck {
        $k = $script:nlCheck
        if (-not $k) { return $null }
        if ($k.none) { $script:nlCheck = $null; return $true }
        if ($k.ContainsKey('done')) { $script:nlCheck = $null; return $false }
        if ($k.ar.IsCompleted) { $ok = $false; try { $k.c.EndConnect($k.ar); $ok = $k.c.Connected } catch { }; try { $k.c.Close() } catch { }; $script:nlCheck = $null; return $ok }
        if (([DateTime]::Now - $k.at).TotalSeconds -gt 3) { try { $k.c.Close() } catch { }; $script:nlCheck = $null; return $false }
        return $null
    }
    function Close-NlForms {
        $script:nlAllow = $true
        foreach ($f in $script:nlForms) { try { $f.Close() } catch { } }
        $script:nlForms = @(); $script:nlPw = $null; $script:nlMsg = $null
        $script:nlAllow = $false
    }
    function Nl-Verify([string]$pw) {
        if ([DateTime]::Now -lt $script:nlBan) { $script:nlMsg.Text = 'Nhập sai quá nhiều lần. Thử lại sau ' + [int]($script:nlBan - [DateTime]::Now).TotalSeconds + ' giây.'; return }
        $sha = [System.Security.Cryptography.SHA256]::Create()
        $h = ([BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($script:nl.salt + $pw))) -replace '-', '').ToLower()
        if ($script:nl.hash -and $h -eq $script:nl.hash) {
            $script:nlWrong = 0
            Close-NlForms
            $script:nlState = 'exempt'; $script:nlBadApp = 0; $script:nlFailEth = 0
            $script:nlExemptEnd = switch ($script:nl.until) { 'lesson' { [DateTime]::Now.AddMinutes(45) } 'day' { [DateTime]::Today.AddDays(1) } default { [DateTime]::MaxValue } }
            Send-Nl 'unlock' ''
        } else {
            $script:nlWrong++
            if ($script:nlWrong -ge 5) { $script:nlWrong = 0; $script:nlBan = [DateTime]::Now.AddMinutes(5); Send-Nl 'wrongpw' ''; $script:nlMsg.Text = 'Nhập sai 5 lần. Khóa nhập mật khẩu 5 phút.' }
            else { $script:nlMsg.Text = 'Mật khẩu chưa đúng.' }
            $script:nlPw.Text = ''
        }
    }
    function Show-NlLock([string]$text) {
        Close-NlForms
        $forms = @(); $first = $true
        foreach ($s in [System.Windows.Forms.Screen]::AllScreens) {
            $f = New-Object System.Windows.Forms.Form
            $f.FormBorderStyle = 'None'; $f.StartPosition = 'Manual'; $f.Bounds = $s.Bounds; $f.TopMost = $true; $f.ShowInTaskbar = $false
            $f.BackColor = [System.Drawing.Color]::FromArgb(15, 23, 42)
            $W = $s.Bounds.Width; $H = $s.Bounds.Height
            $l = New-Object System.Windows.Forms.Label
            $l.Text = ('🔌 Máy đã mất kết nối mạng' + [Environment]::NewLine + $text); $l.ForeColor = [System.Drawing.Color]::White
            $l.Font = New-Object System.Drawing.Font('Segoe UI', 30, [System.Drawing.FontStyle]::Bold); $l.TextAlign = 'MiddleCenter'
            $l.SetBounds(0, [int]($H * 0.15), $W, [int]($H * 0.3)); $f.Controls.Add($l)
            if ($first) {
                $first = $false
                $t = New-Object System.Windows.Forms.TextBox
                $t.UseSystemPasswordChar = $true; $t.Font = New-Object System.Drawing.Font('Segoe UI', 20); $t.TextAlign = 'Center'
                $t.SetBounds([int]($W / 2 - 160), [int]($H * 0.55), 320, 44); $f.Controls.Add($t)
                $m = New-Object System.Windows.Forms.Label
                $m.ForeColor = [System.Drawing.Color]::FromArgb(252, 165, 165); $m.Font = New-Object System.Drawing.Font('Segoe UI', 14); $m.TextAlign = 'MiddleCenter'
                $m.Text = 'Giáo viên nhập mật khẩu để dùng tiếp (chỉ các ứng dụng được phép).'; $m.SetBounds(0, [int]($H * 0.55 + 56), $W, 36); $f.Controls.Add($m)
                $b = New-Object System.Windows.Forms.Button
                $b.Text = 'Mở khóa'; $b.Font = New-Object System.Drawing.Font('Segoe UI', 14); $b.SetBounds([int]($W / 2 - 80), [int]($H * 0.55 + 100), 160, 42)
                $b.Add_Click({ Nl-Verify $script:nlPw.Text }); $f.Controls.Add($b); $f.AcceptButton = $b
                $script:nlPw = $t; $script:nlMsg = $m
            }
            $f.Add_FormClosing({ param($sender, $e) if (-not $script:nlAllow) { $e.Cancel = $true } })
            $f.Show(); $forms += $f
        }
        $script:nlForms = $forms
        try { $script:nlPw.Focus() } catch { }
    }
    function Nl-Lock([string]$why, [string]$detail, [string]$text) {
        $script:nlState = 'locked'
        Show-NlLock $text
        Send-Nl $why $detail
    }
    function Nl-Back {
        Close-NlForms
        if ($script:nlState -ne 'normal') { Send-Nl 'back' '' }
        $script:nlState = 'normal'; $script:nlBadApp = 0; $script:nlFailEth = 0
    }
    $nlSys = @('explorer', 'searchhost', 'searchapp', 'startmenuexperiencehost', 'shellexperiencehost', 'applicationframehost', 'textinputhost', 'lockapp', 'idle', 'ctfmon', 'sihost', 'taskmgr')
    function Nl-Tick {
        if (-not $script:nl.on -or -not $script:nl.hash) { if ($script:nlState -ne 'normal') { Nl-Back }; return }
        $now = [DateTime]::Now
        foreach ($f in $script:nlForms) { try { $f.TopMost = $true } catch { } }
        # 1) kết quả kiểm tra máy giáo viên (không chặn giao diện)
        $r = Nl-PollCheck
        if ($r -eq $true) {
            $script:nlLastOk = $now; $script:nlArmed = $true; $script:nlFailEth = 0
            if ($script:nlState -ne 'normal') { Nl-Back }
        } elseif ($r -eq $false -and $script:nlState -eq 'exempt') { $script:nlFailEth++ }
        # 2) tới giờ kiểm tra tiếp (60 giây một lần, lệch ngẫu nhiên để 50 máy không cùng lúc)
        if ($now -ge $script:nlNextCheck -and -not $script:nlCheck) {
            $script:nlNextCheck = $now.AddSeconds(60 + $script:nlJit)
            if ((Get-NlNets).Count -gt 0) { Nl-StartCheck } else { $script:nlCheck = @{ done = $false } }   # rút dây, không có mạng nào: coi như thất bại ngay
        }
        # 3) quá hạn mất mạng thì khóa
        if ($script:nlState -eq 'normal' -and $script:nlArmed -and ($now - $script:nlLastOk).TotalSeconds -ge $script:nl.grace) {
            Nl-Lock 'offline' ('mất kết nối từ ' + $script:nlLastOk.ToString('HH:mm:ss')) 'Hãy báo giáo viên để được mở khóa.'
            return
        }
        # 4) đang chạy hạn chế: nối mạng khác hoặc mở ứng dụng ngoài danh sách thì khóa lại
        if ($script:nlState -eq 'exempt' -and ($now - $script:nlLastLink).TotalSeconds -ge 5) {
            $script:nlLastLink = $now
            if ($now -ge $script:nlExemptEnd) { Nl-Lock 'offline' 'hết thời hạn ngoại tuyến' 'Hết thời gian cho phép dùng ngoại tuyến.'; return }
            $other = @(Get-NlNets | Where-Object { $_.type -ne 'Ethernet' -and $_.gw })
            if ($other.Count -gt 0 -or $script:nlFailEth -ge 2 -and @(Get-NlNets | Where-Object { $_.gw }).Count -gt 0) {
                $d = if ($other.Count -gt 0) { 'mạng ' + $other[0].type + ' (' + $other[0].name + ')' } else { 'có mạng nhưng không tới được máy giáo viên' }
                Nl-Lock 'other_net' $d 'Phát hiện kết nối mạng khác. Hãy báo giáo viên.'; return
            }
            try {
                $h = [KV.Fg]::GetForegroundWindow(); $procId = 0
                [void][KV.Fg]::GetWindowThreadProcessId($h, [ref]$procId)
                if ($procId -ne 0 -and $procId -ne $PID) {
                    $pn = (Get-Process -Id $procId -ErrorAction Stop).ProcessName.ToLower()
                    if ($nlSys -notcontains $pn -and $script:nl.apps -notcontains $pn) { $script:nlBadApp++ } else { $script:nlBadApp = 0 }
                    if ($script:nlBadApp -ge 2) { $script:nlBadApp = 0; Nl-Lock 'bad_app' $pn 'Đã mở ứng dụng không được phép khi ngoại tuyến.'; return }
                }
            } catch { }
        }
    }

    # ---------- đọc hộp thư đến mỗi 1,5 giây ----------
    function Read-Inbox {
        foreach ($f in (Get-ChildItem -LiteralPath $Inbox -Filter '*.json' -ErrorAction SilentlyContinue | Sort-Object Name)) {
            $msg = $null
            try { $msg = Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json } catch { }
            if ($msg -eq $null) {
                if (([DateTime]::Now - $f.LastWriteTime).TotalSeconds -gt 5) { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue }
                continue
            }
            Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue
            try {
                switch ([string]$msg.type) {
                    'msg'      { Show-Message ([string]$msg.title) ([string]$msg.text) ([int]$msg.seconds) }
                    'block'    { Show-Block $msg }
                    'config'   {
                        if ($msg.act -ne $null) { $script:actOn = ($msg.act -eq $true) }
                        if ($msg.live -ne $null) {   # xem màn hình thu nhỏ: chỉ chạy khi giáo viên đang mở trang Monitor, tự dừng sau ttl giây nếu không được gia hạn
                            $ls = [int]$msg.live
                            if ($ls -gt 0) { $script:liveSec = [Math]::Max(2, [Math]::Min(60, $ls)); $script:liveUntil = [DateTime]::Now.AddSeconds([Math]::Max(30, [Math]::Min(300, [int]$msg.ttl))) }
                            else { $script:liveUntil = [DateTime]::MinValue }
                            Update-Pill
                        }
                        if ($msg.hand -ne $null -or $msg.act -ne $null -or $msg.bar -ne $null) {
                            if ($msg.hand -ne $null) { $script:handOn = ($msg.hand -eq $true) }
                            if ($msg.bar -ne $null) { $script:barOn = ($msg.bar -eq $true) }
                            [System.IO.File]::WriteAllText($CfgFile, (@{ hand = $script:handOn; act = $script:actOn; bar = $script:barOn } | ConvertTo-Json -Compress), $utf8)
                            Apply-Bar
                            $miHand.Visible = $script:handOn
                            if (-not $script:handOn -and $script:raised) { $script:raised = $false; Send-Event @{ t = 'hand'; on = $false } }
                            Update-Pill
                        }
                    }
                    'clear'    { Close-Block }
                    'netlock'  { [System.IO.File]::WriteAllText($NlFile, ($msg | ConvertTo-Json -Compress), $utf8); Load-NlCfg }
                    'uacfix'   { Set-UacFix $msg }
                    'uireset'  { Reset-UiSettings $msg }
                    'wallpaper' { if ($msg.restore -eq $true) { Restore-Wallpaper } else { Show-Wallpaper $msg } }
                    'timer'    { if ($msg.cancel -eq $true) { Stop-Timer } else { Start-Timer ([int]$msg.secs) ([string]$msg.label) } }
                    'reactclear' { Set-React '' }
                    'selftest' { $script:ackInfo = Get-SelfInfo }
                    'quiz'     { Show-Quiz $msg }
                    'guide'    { Show-Guide $msg $true }
                    'snap'     { Snap-Screen $msg }
                    'show'     { Show-Shared $msg }
                    'showclear' { Close-Show }
                    'quizend'  { End-Quiz $msg }
                    'open'     { Open-Url $msg }
                    'handout'  { Receive-Handout $msg }
                    'handclear' { $script:raised = $false; Update-Pill }
                    'collect'  { Show-Message 'Giáo viên yêu cầu nộp bài' ([string]$msg.text) 0; Submit-Files }
                }
                if ($msg.tid) { Send-Ack $msg $true '' ([string]$script:ackInfo); $script:ackInfo = '' }
            } catch { Log ('inbox ' + $msg.type + ': ' + $_.Exception.Message); if ($msg.tid) { Send-Ack $msg $false $_.Exception.Message '' } }
        }
    }
    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = 1500
    $timer.Add_Tick({
        try {
            $now = [DateTime]::Now
            if (($now - $script:lastBeat).TotalSeconds -ge 10) {
                [System.IO.File]::WriteAllText($Heartbeat, $now.ToString('s'))
                $script:lastBeat = $now
                # tệp này vừa được cập nhật (bản mới từ máy giáo viên): thoát, dịch vụ sẽ chạy lại bản mới trong ít giây
                if ((Get-Item -LiteralPath $ScriptPath).LastWriteTimeUtc.Ticks -ne $script:StartStamp) { [System.Windows.Forms.Application]::Exit(); return }
            }
            Read-Inbox
            try { Report-Activity } catch { }
            try { Nl-Tick } catch { Log ('netlock: ' + $_.Exception.Message) }
            try { Wall-Heal } catch { Log ('wall heal: ' + $_.Exception.Message) }
            if ($script:liveUntil -gt $now -and ($now - $script:lastThumb).TotalSeconds -ge $script:liveSec) { $script:lastThumb = $now; try { Send-Thumb } catch { Log ('thumb: ' + $_.Exception.Message) } }
            elseif ($script:liveUntil -ne [DateTime]::MinValue -and $script:liveUntil -le $now) { $script:liveUntil = [DateTime]::MinValue; Update-Pill }
            foreach ($f in $script:blockForms) { try { $f.TopMost = $true; $f.Activate() } catch {} }
            foreach ($c in $script:blockClocks) { try { $c.Text = $now.ToString('HH:mm') } catch {} }
        } catch { Log ('tick: ' + $_.Exception.Message) }
    })
    $timer.Start()
    Log ('started, session ' + $sid)
    [System.Windows.Forms.Application]::Run($script:float)
}
catch {
    Log ('fatal: ' + $_.Exception.Message)
}
