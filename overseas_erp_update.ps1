# AlphaCore 海外 ERP 月度数据一键更新
# 放在 D:\FIONA\google AI\ 下，由同目录的「海外ERP一键更新.bat」启动。
# 只做原来手动流程的第 1-6 步：下载 → 放进 data_lake → 跑 4 个 update 脚本 → (确认后) 一键推送。
# 不改仓库代码，不碰服务器；服务器部署 + 巡检命令在最后打印并复制到剪贴板。

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}

$Root     = 'D:\FIONA\google AI'
$Repo     = Join-Path $Root 'quant_dashboard\quant_dashboard'   # 里层目录
$DataLake = Join-Path $Repo 'data_lake'
$Python   = Join-Path $Repo '.venv\Scripts\python.exe'
$PushBat  = Join-Path $Root '一键推送.bat'
$Tmp      = Join-Path $env:TEMP ('alphacore_erp_' + (Get-Date -Format 'yyyyMMdd_HHmmss'))
$UA       = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36'

function Say($msg, $color = 'Gray') { Write-Host $msg -ForegroundColor $color }
function Step($msg) { Write-Host ''; Write-Host "==== $msg ====" -ForegroundColor Cyan }
function Ask($q) { $a = Read-Host "$q [Y/N]"; return ($a -match '^(y|yes|是)$') }

function Get-Page($url) {
    $r = Invoke-WebRequest -Uri $url -UseBasicParsing -UserAgent $UA -TimeoutSec 60
    return $r.Content
}

# 下载并检查文件头，防止把网页错误页当成数据文件
function Get-File($url, $dest, $kind) {
    Invoke-WebRequest -Uri $url -OutFile $dest -UseBasicParsing -UserAgent $UA -TimeoutSec 120
    $bytes = [IO.File]::ReadAllBytes($dest)
    if ($bytes.Length -lt 2048) { throw "文件太小（$($bytes.Length) 字节），可能下载失败：$url" }
    $head = ($bytes[0..3] | ForEach-Object { $_.ToString('X2') }) -join ''
    switch ($kind) {
        'xls'  { if ($head -ne 'D0CF11E0') { throw "下载的不是 xls 文件（文件头 $head）：$url" } }
        'xlsx' { if ($head.Substring(0,4) -ne '504B') { throw "下载的不是 xlsx 文件（文件头 $head）：$url" } }
        'csv'  { if ($head.StartsWith('3C')) { throw "下载到的是网页而不是 csv：$url" } }
    }
}

function Put-InDataLake($src, $name) {
    $dest = Join-Path $DataLake $name
    Copy-Item -LiteralPath $src -Destination $dest -Force
    Say "  已放入 data_lake\$name" 'Green'
}

function Run-Update($script) {
    Say "  运行 $script ..." 'Gray'
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    Push-Location $Repo
    try {
        # 2>&1 合并输出；pandas FutureWarning 会出现在这里，可忽略
        & $Python (Join-Path '_dev_tools' $script) 2>&1 | ForEach-Object {
            $line = "$_"
            if ($line -match 'FutureWarning') { return }
            Write-Host "    $line"
        }
        $code = $LASTEXITCODE
    } finally { Pop-Location; $ErrorActionPreference = $old }
    if ($code -ne 0) { Say "  ✗ $script 失败（退出码 $code）" 'Red'; return $false }
    Say "  ✓ $script 完成" 'Green'; return $true
}

function Get-DownloadsDir {
    try {
        $p = (New-Object -ComObject Shell.Application).NameSpace('shell:Downloads').Self.Path
        if ($p -and (Test-Path $p)) { return $p }
    } catch {}
    return (Join-Path $env:USERPROFILE 'Downloads')
}

# 北京时间部署禁窗（与 SITE_SLIMMING_ROUNDS.md 的部署规则一致；只提示，不拦截）
function Get-DeployWarning {
    $bj = [TimeZoneInfo]::ConvertTimeBySystemTimeZoneId([DateTime]::UtcNow, 'China Standard Time')
    $m = $bj.Hour * 60 + $bj.Minute
    $dow = [int]$bj.DayOfWeek   # 0=周日
    $hit = @()
    if ($dow -ge 1 -and $dow -le 5) {
        if ($m -ge 505 -and $m -le 525) { $hit += '工作日 08:25–08:45' }
        if ($m -ge 930 -and $m -le 1060) { $hit += '工作日 15:30–17:40' }
    }
    if ($dow -eq 5 -and $m -ge 535 -and $m -le 550) { $hit += '周五 08:55–09:10' }
    if ($bj.Day -eq 1 -and $m -ge 115 -and $m -le 210) { $hit += '每月 1 日 01:55–03:30' }
    if ($m -ge 1195 -and $m -le 1210) { $hit += '每天 19:55–20:10' }
    if ($dow -eq 6 -and (($m -ge 380 -and $m -le 400) -or ($m -ge 500 -and $m -le 520))) { $hit += '周六 06:30 / 08:30 任务前后' }
    return @{ Now = $bj.ToString('MM-dd HH:mm'); Hits = $hit }
}

# ------------------------------------------------------------------
Say '#############################################' 'Cyan'
Say '#   AlphaCore 海外 ERP 月度数据一键更新     #' 'Cyan'
Say '#############################################' 'Cyan'

foreach ($p in @($Repo, $DataLake, $Python)) {
    if (-not (Test-Path $p)) { Say "找不到：$p`n请确认项目路径没变。" 'Red'; exit 1 }
}
New-Item -ItemType Directory -Path $Tmp -Force | Out-Null
$ok = @{}

# ---------- 1. 美股 Shiller ----------
Step '1/4 美股 Shiller（自动下载 ie_data.xls）'
try {
    $html = (Get-Page 'https://shillerdata.com/') -replace '\\u002F', '/' -replace '\\/', '/'
    $m = [regex]::Match($html, '(?:https:)?//img1\.wsimg\.com/[^"''\s<>]*?ie_data\.xls[^"''\s<>]*')
    if (-not $m.Success) { throw '网页上没找到 ie_data.xls 链接（网站可能改版）' }
    $url = $m.Value; if ($url.StartsWith('//')) { $url = 'https:' + $url }
    $url = $url -replace '&amp;', '&'
    $f = Join-Path $Tmp 'ie_data.xls'
    Get-File $url $f 'xls'
    Put-InDataLake $f 'ie_data.xls'
    $ok.Shiller = Run-Update 'update_shiller_csv.py'
} catch { Say "  ✗ Shiller 自动下载失败：$($_.Exception.Message)" 'Red'; Say '    可改为手动：打开 https://shillerdata.com/ 下载 ie_data (xls) 放进 data_lake 后再运行一次本工具。' 'Yellow'; $ok.Shiller = $false }

# ---------- 2. 日股 JPX ----------
Step '2/4 日股 JPX（自动下载最新 perpbrYYYYMM.xlsx）'
try {
    $html = Get-Page 'https://www.jpx.co.jp/markets/statistics-equities/misc/04.html'
    $ms = [regex]::Matches($html, '/markets/statistics-equities/misc/[A-Za-z0-9]+-att/perpbr(\d{6})\.xlsx')
    if ($ms.Count -eq 0) { throw '网页上没找到 perpbr*.xlsx 链接（网站可能改版）' }
    $best = $ms | Sort-Object { [int]$_.Groups[1].Value } -Descending | Select-Object -First 1
    $ym = $best.Groups[1].Value
    $name = "perpbr$ym.xlsx"
    Say "  JPX 网站最新月份：$ym"
    $f = Join-Path $Tmp $name
    Get-File ('https://www.jpx.co.jp' + $best.Value) $f 'xlsx'
    Put-InDataLake $f $name
    $ok.JPX = Run-Update 'update_jpx_per_csv.py'
} catch { Say "  ✗ JPX 自动下载失败：$($_.Exception.Message)" 'Red'; Say '    可改为手动：打开 https://www.jpx.co.jp/markets/statistics-equities/misc/04.html 下载最新 perpbr 文件。' 'Yellow'; $ok.JPX = $false }

# ---------- 3. 日本国债快照（备用，自动） ----------
Step '3/4 日本国债快照（自动下载 jgbcm_all.csv，仅备用）'
try {
    $f = Join-Path $Tmp 'jgbcm_all.csv'
    Get-File 'https://www.mof.go.jp/jgbs/reference/interest_rate/data/jgbcm_all.csv' $f 'csv'
    Put-InDataLake $f 'jgbcm_all.csv'
    $ok.JGB = Run-Update 'update_jgb_csv.py'
} catch { Say "  ! 国债快照下载失败（只是备用，可忽略）：$($_.Exception.Message)" 'Yellow'; $ok.JGB = $false }

# ---------- 4. 港股理杏仁（需登录，半自动） ----------
Step '4/4 港股理杏仁（需要你在浏览器里导出一次）'
Say '  理杏仁需要登录，没法全自动。请按下面做：' 'Yellow'
Say '    a) 浏览器会打开 lixinger.com（如未登录请先登录）'
Say '    b) 搜索「恒生指数 HSI」→ 选 PE-TTM · 总市值加权'
Say '    c) 点「导出CSV」→「按月——全部时间段」（不要选「10年」）'
Say '    d) 文件下载完成后回到这个窗口按回车'
Say '  （这个月不想更新港股，直接输入 s 回车跳过；超过 60 天不更新才会退回"仅读数"）'
$startedAt = Get-Date
try { Start-Process 'https://www.lixinger.com/' } catch {}
$ans = Read-Host '  导出完成后按回车（跳过输入 s）'
if ($ans -match '^s$') {
    Say '  已跳过港股。' 'Yellow'; $ok.HK = $null
} else {
    $dl = Get-DownloadsDir
    $cand = Get-ChildItem -LiteralPath $dl -Filter '*.csv' -File -ErrorAction SilentlyContinue |
            Where-Object { $_.LastWriteTime -ge $startedAt.AddMinutes(-2) } |
            Sort-Object LastWriteTime -Descending | Select-Object -First 1
    $pick = $null
    if ($cand) {
        Say "  在「下载」文件夹找到刚下载的：$($cand.Name)"
        if (Ask '  就是这个文件吗？') { $pick = $cand.FullName }
    } else {
        Say "  在 $dl 没找到刚下载的 csv。" 'Yellow'
    }
    if (-not $pick) {
        Add-Type -AssemblyName System.Windows.Forms
        $dlg = New-Object System.Windows.Forms.OpenFileDialog
        $dlg.Title = '请选择理杏仁导出的恒生指数 PE-TTM CSV'
        $dlg.Filter = 'CSV 文件 (*.csv)|*.csv'
        $dlg.InitialDirectory = $dl
        if ($dlg.ShowDialog() -eq 'OK') { $pick = $dlg.FileName }
    }
    if ($pick) {
        Put-InDataLake $pick (Split-Path $pick -Leaf)
        $ok.HK = Run-Update 'update_hk_pe_csv.py'
    } else { Say '  没有选文件，港股跳过。' 'Yellow'; $ok.HK = $null }
}

# ---------- 汇总 ----------
Step '汇总'
function Mark($v) { if ($v -eq $true) { '✓ 已更新' } elseif ($v -eq $false) { '✗ 失败' } else { '- 跳过' } }
Say ("  美股 Shiller : " + (Mark $ok.Shiller))
Say ("  日股 JPX     : " + (Mark $ok.JPX))
Say ("  港股理杏仁   : " + (Mark $ok.HK))
Say ("  日本国债快照 : " + (Mark $ok.JGB) + "（备用）")
Say '  请看上面各脚本打印的最新 EPS / PER / PE 月份：和上个月一样说明对方还没更新，过几天再跑一次即可。' 'Yellow'

$anyOk = ($ok.Shiller -eq $true) -or ($ok.JPX -eq $true) -or ($ok.HK -eq $true) -or ($ok.JGB -eq $true)
if (-not $anyOk) { Say '没有任何数据更新成功，不推送。' 'Red'; Read-Host '按回车关闭'; exit 1 }

# ---------- 推送 ----------
Step '推送到 GitHub'
if (Ask '  现在推送吗？（等于运行 一键推送.bat，备注「data: 海外ERP月度数据更新」）') {
    $env:ALPHACORE_COMMIT_MSG = 'data: 海外ERP月度数据更新'
    try { & cmd.exe /c "`"$PushBat`"" } finally { Remove-Item Env:ALPHACORE_COMMIT_MSG -ErrorAction SilentlyContinue }
    if ($LASTEXITCODE -ne 0) { Say "  ✗ 推送脚本返回 $LASTEXITCODE，请看上面的输出。" 'Red' } else { Say '  ✓ 推送完成' 'Green' }
} else { Say '  未推送。之后想推送，可再运行一次本工具，或手动运行 一键推送.bat。' 'Yellow' }

# ---------- 服务器命令（复制到剪贴板） ----------
Step '服务器部署 + 数据质量巡检'
$w = Get-DeployWarning
if ($w.Hits.Count -gt 0) {
    Say "  ⚠ 现在是北京时间 $($w.Now)，处在部署禁窗：$($w.Hits -join '、')。请过了这个时段再部署。" 'Red'
} else { Say "  北京时间 $($w.Now)，不在部署禁窗内。" 'Green' }

$server = @'
cd /root/quant_dashboard/quant_dashboard && bash update.sh && echo '--- 等 60 秒让服务启动 ---' && sleep 60
KEY=$(docker exec quant_dashboard_app printenv API_SECRET_KEY)
curl -s -H "X-API-Key: $KEY" http://127.0.0.1:8000/api/v1/aiae_global/report | python3 -c "import sys,json;d=json.load(sys.stdin);print('海外AIAE锁定:',d['global_comparison'].get('locked_regions'));[print(k,(d.get(k) or {}).get('data_quality_score')) for k in ('us','jp','hk')]"
docker exec quant_dashboard_app python -c "import engines.dividend_trend_engine as d;r=d.get_ttm_dividends();[print(c,v,'保底' if d.ttm_dividend_is_fallback(c) else '实时') for c,v in r.items()]"
'@
try { Set-Clipboard -Value $server; Say '  下面这段服务器命令已复制到剪贴板，SSH 登录服务器后直接粘贴回车：' 'Green' } catch { Say '  请复制下面这段到服务器运行：' 'Yellow' }
Write-Host $server
Say '  正常结果：锁定列表为空、质量分都是 100；红利只有 512890 / 159201 显示「保底」。其他情况把输出发给 Claude。' 'Yellow'
Say '  若报 KeyError: global_comparison，多半是没带 Key（返回 401）或服务还没启动完，等一会儿重跑后两行。' 'Yellow'

Remove-Item -LiteralPath $Tmp -Recurse -Force -ErrorAction SilentlyContinue
Write-Host ''
Read-Host '全部完成，按回车关闭'
