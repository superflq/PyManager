# ==================================================================
#  PyStation.ps1 v2.1.1 - Python 库在线/离线一体化管理工具
#  全功能转写自 PyStation.bat v1.6.0 (cmd -> PowerShell), 中文界面
#  功能等价项:
#    - pip.ini 镜像源管理（查看/切换/恢复/自定义）
#    - 在线安装: 依赖安装 / 单库 / PyTorch / pip 工具链升级
#    - 离线部署: 制作离线包 / 仓库管理 / 清理 / auto 静默模式
#    - 环境诊断: 环境信息 / 库清单 / 查询 / 导出 requirements / 清缓存
#    - 拖拽 python.exe 或 requirements*.txt 到脚本图标上运行
#    - PyStation.ps1 auto               远程静默部署 (自动搜索 requirements*.txt)
#  用法:
#    powershell.exe -ExecutionPolicy Bypass -File PyStation.ps1
#  要求: Windows PowerShell 5.1+, UTF-8 with BOM 编码
# ==================================================================

param(
    [Parameter(Position = 0)][string]$FirstArg = '',
    [Parameter(Position = 1)][string]$SecondArg = ''
)

$script:ErrorActionPreference = 'Stop'
try { $Host.UI.RawUI.WindowTitle = 'PyStation v2.1.1 - Python 库在线/离线一体化管理工具' } catch { }

$script:ScriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }

# ----------------------- 参数解析 -----------------------
$script:AutoMode = $false
$script:ReqTarget = ''
$script:ReqTName = ''
$script:Py = 'python'

$arg1 = ('' + $FirstArg).Trim()
$arg2 = ('' + $SecondArg).Trim()

if ($arg1 -ieq 'auto') {
    $script:AutoMode = $true
    if ($arg2 -ne '') { $script:Py = $arg2 }
} elseif ($arg1 -ne '') {
    if ($arg1 -match '\.txt$') {
        # 拖入 requirements 清单: 直接进入 [在线安装-依赖安装]
        # 拖拽传参可能是 8.3 短文件名 (如 REQUIR~1.TXT), 用 Get-Item 展开为完整长文件名
        if (Test-Path -LiteralPath $arg1) {
            $longPath = (Get-Item -LiteralPath $arg1).FullName
            $script:ReqTarget = $longPath
            $script:ReqTName  = Split-Path $longPath -Leaf
        } else {
            Write-Host "[ERROR] 拖入的清单文件不存在: $arg1" -ForegroundColor Red
            Read-Host '按回车键退出' | Out-Null
            exit 1
        }
        $script:Py = 'python'
    } else {
        # 拖入 python.exe: 同样把短路径展开为完整长路径
        if (Test-Path -LiteralPath $arg1) { $script:Py = (Get-Item -LiteralPath $arg1).FullName } else { $script:Py = $arg1 }
    }
}

$env:PIP_DISABLE_PIP_VERSION_CHECK = '1'

# ----------------------- 镜像源定义 (1-5 公共源, 6-8 内网源) -----------------------
$script:Mirrors = @(
    @{ Name = '清华大学源'; Url = 'https://pypi.tuna.tsinghua.edu.cn/simple/' },
    @{ Name = '阿里云源';   Url = 'https://mirrors.aliyun.com/pypi/simple/' },
    @{ Name = '腾讯云源';   Url = 'https://mirrors.cloud.tencent.com/pypi/simple/' },
    @{ Name = '华为云源';   Url = 'https://repo.huaweicloud.com/repository/pypi/simple/' },
    @{ Name = '中科大源';   Url = 'https://pypi.mirrors.ustc.edu.cn/simple/' },
    @{ Name = '内网节点1';  Url = 'http://192.168.1.10:1616/root/pypi/+simple/' },
    @{ Name = '内网节点2';  Url = 'http://10.10.10.2:1616/root/pypi/+simple/' },
    @{ Name = '内网节点3';  Url = 'http://10.175.180.2:1616/root/pypi/+simple/' }
)
$script:MirrorCount  = $script:Mirrors.Count
$script:OfficialUrl  = 'https://pypi.org/simple'
$script:BasePkgDir   = Join-Path $script:ScriptDir 'packages'
$script:UserPipIni   = Join-Path $env:APPDATA 'pip\pip.ini'
$script:GlobalPipIni = 'C:\ProgramData\pip\pip.ini'
$script:TempSrcArgs  = @()
$script:TempSrcDesc  = ''
# pip 离线包下载平台 (ARM64 机器自动使用 win_arm64)
$script:PipPlatform = if ($env:PROCESSOR_ARCHITEW6432 -eq 'ARM64' -or $env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'win_arm64' } else { 'win_amd64' }

# ======================= 基础工具函数 =======================

# 计算字符串的控制台显示宽度 (CJK 等全角字符按 2 列计, 用于菜单对齐)
function Get-DisplayWidth([string]$s) {
    $w = 0
    foreach ($ch in $s.ToCharArray()) { if ([int]$ch -ge 0x2E80) { $w += 2 } else { $w += 1 } }
    return $w
}

# 读取一行用户输入并去除首尾空白; 输入流结束 (EOF) 时返回 $null
function Read-Input([string]$prompt) {
    try { $v = Read-Host $prompt } catch { return $null }
    if ($null -eq $v) { return $null }
    return $v.Trim()
}

# 循环读取 Y/N 确认; 输入流结束 (EOF) 时返回 "N" 以防误操作
function Read-YesNo([string]$prompt, [string]$default = 'Y') {
    while ($true) {
        $v = Read-Input "$prompt (Y/N, 直接回车=$default)"
        if ($null -eq $v) { return 'N' }
        if ([string]::IsNullOrWhiteSpace($v)) { $v = $default }
        $c = $v.Substring(0, 1).ToUpper()
        if ($c -eq 'Y' -or $c -eq 'N') { return $c }
        Write-Host '请输入 Y 或 N。' -ForegroundColor Red
    }
}

# 暂停 (auto 静默模式下不暂停)
function Wait-Pause {
    if ($script:AutoMode) { return }
    try {
        if ([Environment]::UserInteractive) { Read-Host '按回车键继续...' | Out-Null }
    } catch { }
}

function Invoke-ClearScreen {
    try { Clear-Host } catch { }
}

# 在当前控制台实时运行 pip/python (进度实时显示), 返回退出码
function Invoke-PyLive([string[]]$a) {
    & $script:Py @a
    return $LASTEXITCODE
}

# 运行 python 并捕获输出, 返回 @{ Ok; Output; Error }
function Invoke-PyCapture([string[]]$a) {
    $out = $null
    try {
        $out = & $script:Py @a 2>&1
        $code = $LASTEXITCODE
        $text = (($out | Out-String)).Trim()
        return @{ Ok = ($code -eq 0); Output = $text; Error = '' }
    } catch {
        return @{ Ok = $false; Output = ''; Error = $_.Exception.Message }
    }
}

# TCP 端口连通性探测 (与 bat 的 2000ms 超时一致)
function Test-TcpPort([string]$hostName, [int]$port, [int]$timeoutMs = 2000) {
    try {
        $c = New-Object System.Net.Sockets.TcpClient
        $t = $c.ConnectAsync($hostName, $port)
        if ($t.Wait($timeoutMs) -and $c.Connected) { $c.Close(); return $true }
        try { $c.Close() } catch { }
        return $false
    } catch { return $false }
}

# 自定义源地址解析: IP:端口 简写自动补全 devpi 路径
function Resolve-CustomSourceUrl([string]$inputUrl) {
    $u = $inputUrl.Trim().Trim('"')
    if ($u -notmatch '^https?://') { $u = "http://$u/root/pypi/+simple/" }
    return $u
}

function Get-UrlHost([string]$url) {
    try { return ([Uri]$url).Host } catch { return '' }
}

# pip --trusted-host 取值: 非默认端口时带上端口 (与 bat 版一致, 如 192.168.1.10:1616)
function Get-TrustedHost([string]$url) {
    $h = Get-UrlHost $url
    if (-not $h) { return '' }
    $p = Get-UrlPort $url
    if ($p -gt 0 -and $p -ne 80 -and $p -ne 443) { return "$h`:$p" }
    return $h
}

function Get-UrlPort([string]$url) {
    try {
        $u = [Uri]$url
        if ($u.IsDefaultPort) { if ($u.Scheme -ieq 'https') { return 443 } else { return 80 } }
        return $u.Port
    } catch { return 0 }
}

# 构建临时源附加参数 (不写入 pip.ini)
function Build-SourceArgs([string]$srcUrl, [string]$desc) {
    $a = @('--index-url', $srcUrl, '--timeout', '60')
    if ($srcUrl -match '^http://') { $a += @('--trusted-host', (Get-TrustedHost $srcUrl)) }
    return @{ Args = $a; Desc = $desc }
}

# 源可达性预检 (TCP 探测, 仅提示不阻断)
function Test-SourceReachability([string]$srcUrl) {
    $h = Get-UrlHost $srcUrl
    $p = Get-UrlPort $srcUrl
    if (-not $h -or $p -le 0) { return }
    if (-not (Test-TcpPort $h $p 2000)) {
        Write-Host "[WARN] 源 ${h}:${p} 无法连接 (服务端可能未启动或端口未监听), 安装可能失败!" -ForegroundColor Yellow
    }
}

# 解析 Python 完整版本号 (如 3.12.16)
function Get-PythonFullVersion {
    $r = Invoke-PyCapture @('-c', "import sys; print('.'.join(map(str, sys.version_info[:3])))")
    if ($r.Ok -and $r.Output -match '^[0-9]+\.[0-9]+\.[0-9]+$') { return $r.Output }
    $r2 = Invoke-PyCapture @('--version')
    if ($r2.Output -match '([0-9]+\.[0-9]+\.[0-9]+)') { return $Matches[1] }
    return ''
}

# 读取当前 pip 配置源 (pip config list)
function Get-CurrentPipSource {
    $r = Invoke-PyCapture @('-m', 'pip', 'config', 'list')
    if (-not $r.Ok) { return '' }
    foreach ($line in @($r.Output -split "`r?`n")) {
        if ($line -match '(?i)index-url\s*=\s*(.+)$') {
            return $Matches[1].Trim().Trim("'").Trim('"')
        }
    }
    return ''
}

# ======================= 共用: pip.ini 配置源 =======================

# 将选定源写入用户级 pip.ini (同时删除全局 pip.ini, 与 bat 策略一致)
function Apply-PipSource([string]$targetUrl) {
    Write-Host ''
    Write-Host '正在应用配置...'
    if (Test-Path $script:GlobalPipIni) { Remove-Item $script:GlobalPipIni -Force -ErrorAction SilentlyContinue }
    $pipDir = Join-Path $env:APPDATA 'pip'
    if (-not (Test-Path $pipDir)) { New-Item -ItemType Directory -Path $pipDir -Force | Out-Null }
    $hostName = Get-UrlHost $targetUrl
    $content  = "[global]`r`nindex-url = $targetUrl`r`ntrusted-host = $hostName`r`ntimeout = 60`r`n"
    [System.IO.File]::WriteAllText($script:UserPipIni, $content, [System.Text.Encoding]::ASCII)
    Write-Host '[成功] 已切换 pip 源！当前生效配置如下:' -ForegroundColor Green
    $r = Invoke-PyCapture @('-m', 'pip', 'config', 'list')
    if ($r.Output) { Show-SourceListOutput $r.Output }
}

function Show-SourceListOutput([string]$txt) {
    foreach ($line in @($txt -split "`r?`n")) {
        if ($line -match ':env:' -or [string]::IsNullOrWhiteSpace($line)) { continue }
        Write-Host "  $line"
    }
}

# 恢复 PyPI 官方默认源: 删除用户级与全局 pip.ini
function Reset-PipSource {
    Write-Host ''
    Write-Host '正在恢复 PyPI 官方默认源...'
    if (Test-Path $script:UserPipIni)   { Remove-Item $script:UserPipIni   -Force -ErrorAction SilentlyContinue }
    if (Test-Path $script:GlobalPipIni) { Remove-Item $script:GlobalPipIni -Force -ErrorAction SilentlyContinue }
    Write-Host "[成功] 已清除本地配置, 恢复为官方默认源 - $($script:OfficialUrl)/" -ForegroundColor Green
}

# ======================= 共用: 离线包目录辅助 =======================

function Get-MinorTag([string]$fullVer) {
    if ($fullVer -match '^([0-9]+\.[0-9]+)') { return $Matches[1] }
    return ''
}

# 运行 `pip install -r` 并返回退出码
# 注意: 必须捕获输出后经 Write-Host 回显 —— 若直接让 pip 输出走函数返回流,
#       调用方的 "$code = ..." 赋值会把 pip 的全部 stdout 吞进变量 (控制台看不到
#       "Looking in indexes"/"Requirement already satisfied" 等信息), 退出码也被污染
function Invoke-PipInstallReq([string[]]$offArgs, [string]$reqPath) {
    Write-Host ''
    # 局部关闭 EAP=Stop: pip 的 stderr 输出 (ERROR/WARNING) 不应触发终止错误, 由退出码统一判定
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        if ($script:UseUv) {
            $uvArgs = Convert-ArgsForUv (@($offArgs) + @('-r', $reqPath))
            $uvRc = 0
            try {
                $out = & uv pip install --python $script:Py @uvArgs 2>&1
                $uvRc = $LASTEXITCODE
            } catch {
                $uvRc = 1
                $out = @($_.Exception.Message)
            }
            if ($uvRc -ne 0) {
                Write-Host ''
                Write-Host "[WARN] uv 引擎安装失败 (退出码 $uvRc), 自动回退 pip 重试..." -ForegroundColor Yellow
                $out = & $script:Py -m pip install @offArgs -r $reqPath 2>&1
            }
        } else {
            $out = & $script:Py -m pip install @offArgs -r $reqPath 2>&1
        }
    } finally {
        $ErrorActionPreference = $prevEap
    }
    $out | ForEach-Object { Write-Host $_ }
    return $LASTEXITCODE
}

# ======================= 1. 校验 Python 可用性 =======================
function Test-PythonAvailable {
    $r = Invoke-PyCapture @('-c', "import sys, platform; print('[INFO] Python ' + platform.python_version() + ' -> ' + sys.executable)")
    if ($r.Ok -and $r.Output) { Write-Host $r.Output; return $true }
    return $false
}

# ======================= 子程序: 扫描并列选 requirements*.txt =======================
function Select-RequirementsFile {
    $files = @(Get-ChildItem -Path $script:ScriptDir -Filter 'requirements*.txt' -File -ErrorAction SilentlyContinue |
        Sort-Object Name)
    if ($files.Count -eq 0) {
        Write-Host '[WARN] 在脚本目录下未找到任何 requirements*.txt 文件:' -ForegroundColor Yellow
        Write-Host (Join-Path $script:ScriptDir 'requirements*.txt')
        return $null
    }
    Write-Host ("  [检测到 {0} 个依赖清单文件]" -f $files.Count)
    for ($i = 0; $i -lt $files.Count; $i++) {
        Write-Host ("    {0}. {1}  ->  {2}" -f ($i + 1), $files[$i].Name, $files[$i].FullName)
    }
    Write-Host '    0. 返回'
    Write-Host '----------------------------------------------------------'
    while ($true) {
        $sel = Read-Input '请选择文件编号'
        if ($null -eq $sel) { return $null }
        if ($sel -eq '') { continue }
        if ($sel -eq '0') { return $null }
        if ($sel -match '^\d+$') {
            $idx = [int]$sel
            if ($idx -ge 1 -and $idx -le $files.Count) {
                Write-Host "[已选择] $($files[$idx - 1].Name)"
                return @{ Path = $files[$idx - 1].FullName; Name = $files[$idx - 1].Name }
            }
        }
        Write-Host '[错误] 无效的选项！' -ForegroundColor Red
    }
}

# ======================= 子程序: 临时源选择 (用于本次安装/下载, 不写入 pip.ini) =======================
function Choose-Source {
    # 本次运行已设置临时源时直接复用, 不再逐次询问
    if ($script:TempSrcArgs.Count -gt 0) {
        return @{ Args = $script:TempSrcArgs; Desc = "$($script:TempSrcDesc) (本次临时源)" }
    }
    Write-Host ''
    Write-Host '----------------------------------------------------------'
    Write-Host '  请选择【本次操作】使用的源:'
    $curSrc = Get-CurrentPipSource
    if ($curSrc) { Write-Host "    0. 使用当前配置源：$curSrc" }
    else { Write-Host '    0. 使用当前配置源：PyPI 官方默认源 (未配置 pip.ini)' }
    Write-Host '  [公共镜像源]'
    for ($i = 0; $i -lt 5; $i++) {
        Write-Host ("    {0}. {1} : {2}  (临时)" -f ($i + 1), $script:Mirrors[$i].Name, $script:Mirrors[$i].Url)
    }
    Write-Host '  [内网专用源]'
    for ($i = 5; $i -lt $script:MirrorCount; $i++) {
        Write-Host ("    {0}. {1} : {2}  (临时)" -f ($i + 1), $script:Mirrors[$i].Name, $script:Mirrors[$i].Url)
    }
    Write-Host ("    9. PyPI 官方源 : $($script:OfficialUrl)  (临时)")
    Write-Host '    C. 自定义源    : 手动输入 IP:端口 或完整 URL  (临时)'
    while ($true) {
        $sel = Read-Input '输入编号 (直接回车选 0)'
        if ($null -eq $sel) { return @{ Args = @(); Desc = '当前配置源' } }
        if ($sel -eq '')   { return @{ Args = @(); Desc = '当前配置源' } }
        if ($sel -eq '0')  { return @{ Args = @(); Desc = '当前配置源' } }
        if ($sel -ieq '9') { return (Build-SourceArgs $script:OfficialUrl 'PyPI 官方源 (临时)') }
        if ($sel -ieq 'C') {
            Write-Host ''
            Write-Host '  示例 1 - devpi 简写 : 192.168.1.20:1616'
            Write-Host '  示例 2 - 完整地址   : http://192.168.1.20:1616/root/pypi/+simple/'
            $custom = Read-Input '请输入自定义地址或 IP:端口'
            if ([string]::IsNullOrWhiteSpace($custom)) { continue }
            $url = Resolve-CustomSourceUrl $custom
            Test-SourceReachability $url
            return (Build-SourceArgs $url '自定义源 (临时)')
        }
        if ($sel -match '^[1-9]\d*$') {
            $idx = [int]$sel
            if ($idx -ge 1 -and $idx -le $script:MirrorCount) {
                $m = $script:Mirrors[$idx - 1]
                Test-SourceReachability $m.Url
                return (Build-SourceArgs $m.Url "$($m.Name) (临时)")
            }
        }
        Write-Host '[错误] 无效的选项, 请重新选择！' -ForegroundColor Red
    }
}

# ======================= 子程序: 设置本次运行的临时源 (不写入 pip.ini) =======================
function Set-TempSourceInteractive {
    while ($true) {
        Invoke-ClearScreen
        Write-Host '=========================================================='
        Write-Host '      [临时指定源] 仅本次运行生效, 不写入 pip.ini'
        Write-Host '=========================================================='
        if ($script:TempSrcDesc) {
            Write-Host " 当前临时源: $($script:TempSrcDesc)"
            Write-Host '   X. 清除临时源 : 恢复跟随 pip.ini 配置源'
        } else {
            Write-Host ' 当前未设置临时源, 各安装操作会逐次询问。'
        }
        Write-Host '----------------------------------------------------------'
        Write-Host ' [公共镜像源]'
        for ($i = 0; $i -lt 5; $i++) {
            Write-Host ("    {0}. {1} : {2}" -f ($i + 1), $script:Mirrors[$i].Name, $script:Mirrors[$i].Url)
        }
        Write-Host ' [内网专用源]'
        for ($i = 5; $i -lt $script:MirrorCount; $i++) {
            Write-Host ("    {0}. {1} : {2}" -f ($i + 1), $script:Mirrors[$i].Name, $script:Mirrors[$i].Url)
        }
        Write-Host ("    9. PyPI 官方源 : $($script:OfficialUrl)")
        Write-Host '    C. 自定义源    : 手动输入 IP:端口 或完整 URL'
        Write-Host '    0. 返回上级菜单'
        Write-Host '=========================================================='
        $sel = Read-Input '请输入选项编号'
        if ($null -eq $sel -or $sel -eq '') { continue }
        if ($sel -eq '0') { return }
        if ($sel -ieq 'X') {
            $script:TempSrcArgs = @()
            $script:TempSrcDesc = ''
            Write-Host '[DONE] 已清除临时源, 恢复跟随 pip.ini 配置源。' -ForegroundColor Green
            Wait-Pause
            continue
        }
        $url = $null; $desc = ''
        if ($sel -ieq '9') { $url = $script:OfficialUrl; $desc = 'PyPI 官方源' }
        elseif ($sel -ieq 'C') {
            Write-Host ''
            Write-Host ' 示例 1 - devpi 简写 : 192.168.1.20:1616'
            Write-Host ' 示例 2 - 完整地址   : http://192.168.1.20:1616/root/pypi/+simple/'
            $custom = Read-Input '请输入自定义地址或 IP:端口 (直接回车返回)'
            if ([string]::IsNullOrWhiteSpace($custom)) { continue }
            $url  = Resolve-CustomSourceUrl $custom
            $desc = '自定义源'
        }
        elseif ($sel -match '^[1-9]\d*$') {
            $idx = [int]$sel
            if ($idx -ge 1 -and $idx -le $script:MirrorCount) {
                $url  = $script:Mirrors[$idx - 1].Url
                $desc = $script:Mirrors[$idx - 1].Name
            }
        }
        if (-not $url) { Write-Host '[错误] 无效的选项！' -ForegroundColor Red; continue }
        Test-SourceReachability $url
        $argsBuilt = @('--index-url', $url)
        if ($url -match '^http://') { $argsBuilt += @('--trusted-host', (Get-TrustedHost $url)) }
        $script:TempSrcArgs = $argsBuilt
        $script:TempSrcDesc = $desc
        Write-Host ''
        Write-Host "[DONE] 本次运行的安装源已设为: $($script:TempSrcDesc)" -ForegroundColor Green
        Write-Host '       后续所有安装/下载操作将直接使用该源, 不再逐次询问。'
        Wait-Pause
    }
}

# ======================= 在线 1: 依赖安装 (Requirements 批量, 在线+离线包智能合并) =======================
function Start-ReqInstall([bool]$fromDrag = $false) {
    if (-not $fromDrag) { Invoke-ClearScreen }
    Write-Host '=========================================================='
    Write-Host '   [依赖安装] Requirements 批量 (在线 + 离线包智能合并)'
    Write-Host '=========================================================='

    if ($script:ReqTarget -and $fromDrag) {
        Write-Host " [已选择] $($script:ReqTarget) (外部传入)"
    } else {
        $pick = Select-RequirementsFile
        if ($null -eq $pick) { Wait-Pause; Show-OnlineMenu; return }
        $script:ReqTarget = $pick.Path
        $script:ReqTName  = $pick.Name
    }
    $reqPath = $script:ReqTarget

    # 检测当前 Python 版本, 并检查对应离线包仓库
    $fullVer = Get-PythonFullVersion
    $curVer  = ''
    if ($fullVer -match '^([0-9]+\.[0-9]+)') { $curVer = $Matches[1] }
    if (-not $curVer) {
        Write-Host '[ERROR] 未检测到 Python 环境！' -ForegroundColor Red
        Wait-Pause; Show-OnlineMenu; return
    }

    $pkgDir  = "$($script:BasePkgDir)_$curVer"
    $hasPkg  = Test-Path $pkgDir
    $offMode = 2
    $offArgs = @()

    if (-not $hasPkg) {
        Write-Host ''
        Write-Host "[INFO] 本机 Python $curVer 暂无离线包目录 packages_$curVer, 将直接在线安装。" -ForegroundColor Yellow
    } else {
        Write-Host ''
        Write-Host " 检测到本机离线包仓库: packages_$curVer, 请选择安装模式:"
        Write-Host '   1. 智能安装 (直接回车) : 本地包优先, 缺的在线补齐, 有新版自动升级'
        Write-Host '   2. 锁定本地版本        : 本地已有包不升级, 仅在线补装缺少的库'
        Write-Host '   3. 纯离线安装          : 严格脱网, 只用本地包, 缺库直接报错'
        Write-Host '   0. 返回上级菜单'
        while ($true) {
            $m = Read-Input '请输入模式编号 (直接回车=1)'
            if ($null -eq $m) { Show-OnlineMenu; return }
            if ($m -eq '') { $m = '1' }
            if ($m -eq '0') { Show-OnlineMenu; return }
            if ($m -eq '1') {
                $offMode = 2
                $offArgs = @('--upgrade', "--find-links=$pkgDir")
                break
            }
            if ($m -eq '2') {
                $offMode = 3
                # 从本地 wheel 文件名 (包名-版本-...) 生成本地版本约束文件
                $constFile = Join-Path $pkgDir '_constraints.txt'
                $lines = @()
                Get-ChildItem -Path $pkgDir -Filter '*.whl' -File -ErrorAction SilentlyContinue | ForEach-Object {
                    if ($_.BaseName -match '^([^-]+)-([^-]+)') {
                        $lines += "$($Matches[1])==$($Matches[2])"
                    }
                }
                Set-Content -Path $constFile -Value $lines -Encoding ASCII
                $offArgs = @("--find-links=$pkgDir", '-c', $constFile)
                break
            }
            if ($m -eq '3') {
                $offMode = 1
                $offArgs = @('--no-index', "--find-links=$pkgDir")
                break
            }
            Write-Host '[错误] 无效的选项！' -ForegroundColor Red
        }
    }

    # 纯离线模式不询问源 (严格脱网), 其余模式选择本次安装使用的源
    $srcArgs = @(); $srcDesc = ''
    if ($offMode -ne 1) {
        Write-Host ''
        Write-Host ' 请选择本次安装使用的源:'
        $c = Choose-Source
        $srcArgs = $c.Args; $srcDesc = $c.Desc
    }

    Write-Host ''
    Write-Host '----------------------------------------------------------'
    Write-Host ' 安装计划:'
    Write-Host "   清单   : $reqPath"
    if ($hasPkg) { Write-Host "   本地包 : $pkgDir" }
    if ($offMode -eq 2) { Write-Host '   模式   : 智能安装 (本地优先 + 在线补齐/升级)' }
    if ($offMode -eq 3) { Write-Host '   模式   : 锁定本地版本' }
    if ($offMode -ne 1) {
        Write-Host "   在线源 : $srcDesc"
        if ($srcArgs.Count -gt 0) { Write-Host "   参数   : $($srcArgs -join ' ')" }
    }
    Pick-InstallEngine
    Write-Host "   引擎   : $(if ($script:UseUv) { 'uv (加速)' } else { 'pip' })"
    Write-Host '----------------------------------------------------------'
    if ((Read-YesNo '确认开始安装' 'Y') -eq 'N') { Show-OnlineMenu; return }

    if ($offMode -eq 1) {
        Write-Host "[INFO] 正在为 Python $fullVer 纯离线安装依赖 (目录: packages_$curVer)..." -ForegroundColor Cyan
    } elseif ($offMode -eq 2) {
        Write-Host "[INFO] 正在为 Python $fullVer 安装依赖 (智能混合, 自动选用更新版本)..." -ForegroundColor Cyan
    } else {
        Write-Host "[INFO] 正在为 Python $fullVer 安装依赖 (锁定本地版本, 仅补装缺少的库)..." -ForegroundColor Cyan
    }
    $code = Invoke-PipInstallReq (@($offArgs) + @($srcArgs)) $reqPath
    if ($script:AutoMode) {
        if ($code -eq 0) { Write-Host '[DONE] 离线安装成功' -ForegroundColor Green }
        else { Write-Host "[ERROR] 离线安装失败, 错误码 $code" -ForegroundColor Red }
        exit $code
    }
    if ($code -eq 0) { Write-Host "[DONE] Python $curVer 所有依赖安装完毕！" -ForegroundColor Green }
    else { Write-Host '[WARN] 部分依赖安装异常, 请查看上方报错信息。' -ForegroundColor Yellow }
    Write-Host ''
    Wait-Pause
    Show-OnlineMenu
}


# ======================= uv 加速引擎 (可选, 不影响 pip 既有流程) =======================
# uv 不读取 pip.ini / PIP_INDEX_URL; PyStation 安装时以命令行参数透传当前镜像源

$script:UseUv = $null   # $null=本会话未询问; $true=用 uv; $false=用 pip

function Test-UvAvailable {
    if (-not (Get-Command 'uv' -ErrorAction SilentlyContinue)) { return '' }
    $v = (& uv --version) 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $v) { return '' }
    return ($v -join ' ')
}

# pip 参数 -> uv 参数: 剔除 --timeout N (uv 不支持), 转为 UV_HTTP_TIMEOUT 环境变量
function Convert-ArgsForUv([string[]]$srcArgs) {
    $out = @(); $i = 0
    while ($i -lt $srcArgs.Count) {
        if ($srcArgs[$i] -eq '--timeout' -and $i + 1 -lt $srcArgs.Count) {
            $env:UV_HTTP_TIMEOUT = $srcArgs[$i + 1]; $i += 2; continue
        }
        if ($srcArgs[$i] -like '--timeout=*') {
            $env:UV_HTTP_TIMEOUT = $srcArgs[$i].Substring(10); $i += 1; continue
        }
        $out += $srcArgs[$i]; $i += 1
    }
    return , $out
}

# 引擎选择: uv 可用且本会话未询问时询问一次, 结果会话级记忆 (uv 不可用静默走 pip)
function Pick-InstallEngine {
    if ($null -ne $script:UseUv) { return }
    $ver = Test-UvAvailable
    if (-not $ver) { $script:UseUv = $false; return }
    Write-Host ''
    Write-Host " [uv] 检测到 uv 加速引擎: $ver" -ForegroundColor Cyan
    Write-Host '      安装速度比 pip 快 10-100 倍, 镜像源自动透传 (uv 不读取 pip.ini)'
    if ((Read-YesNo '本次安装是否使用 uv 引擎' 'N') -eq 'Y') { $script:UseUv = $true }
    else { $script:UseUv = $false }
}

# 统一安装入口: 按引擎选择执行 uv pip install -p <解释器> 或 python -m pip install
# 输出经 2>&1 捕获后 Write-Host 透传, 避免混入函数返回流污染退出码判断
function Invoke-PipEngineInstall([string[]]$pipArgs) {
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        if ($script:UseUv) {
            $uvArgs = Convert-ArgsForUv $pipArgs
            $uvRc = 0
            try {
                $out = & uv pip install --python $script:Py @uvArgs 2>&1
                $uvRc = $LASTEXITCODE
            } catch {
                $uvRc = 1
                $out = @($_.Exception.Message)
            }
            if ($uvRc -ne 0) {
                Write-Host ''
                Write-Host "[WARN] uv 引擎安装失败 (退出码 $uvRc), 自动回退 pip 重试..." -ForegroundColor Yellow
                $out = & $script:Py -m pip install @pipArgs 2>&1
            }
        } else {
            $out = & $script:Py -m pip install @pipArgs 2>&1
        }
    } finally {
        $ErrorActionPreference = $prevEap
    }
    $out | ForEach-Object { Write-Host $_ }
    return $LASTEXITCODE
}

# ======================= [5] uv 工具链菜单 =======================
function Invoke-UvMenu {
    Invoke-ClearScreen
    Write-Host '=========================================================='
    Write-Host '                [uv 工具链] 包安装加速引擎'
    Write-Host '=========================================================='
    $ver = Test-UvAvailable
    if ($ver) {
        Write-Host " uv 状态  : $ver" -ForegroundColor Green
    } else {
        Write-Host ' uv 状态  : 未安装' -ForegroundColor Yellow
        Write-Host '          : uv 由 Astral 以 Rust 实现, 单二进制约 30MB,'
        Write-Host '            安装依赖比 pip 快 10-100 倍, 命令与 pip 兼容'
    }
    Write-Host '----------------------------------------------------------'
    Write-Host '   1. 查看详情       : 版本 / 路径 / 缓存目录 / 托管 Python'
    Write-Host '   2. 安装 uv        : 官方脚本一键安装 (用户级 PATH)'
    Write-Host '   3. 升级 uv        : uv self update'
    Write-Host '   0. 返回主菜单'
    Write-Host '=========================================================='
    while ($true) {
        $sel = Read-Input '请输入选项编号'
        if ($null -eq $sel -or $sel -eq '') { continue }
        if ($sel -eq '0') { return }
        if ($sel -eq '1') {
            Write-Host ''
            $ver = Test-UvAvailable
            if ($ver) {
                Write-Host " 版本     : $ver"
                Write-Host " 路径     : $((Get-Command 'uv').Source)"
                $cacheDir = (& uv cache dir) 2>$null
                if ($cacheDir) { Write-Host " 缓存目录 : $cacheDir" }
                $pyList = @(& uv python list --only-installed 2>$null) | Select-Object -First 5
                if ($pyList) {
                    Write-Host ' 托管 Py  :'
                    $pyList | ForEach-Object { Write-Host "   $_" }
                } else {
                    Write-Host ' 托管 Py  : (无, uv 按需自动下载)'
                }
            } else {
                Write-Host '[提示] uv 未安装, 请先使用选项 2 安装。' -ForegroundColor Yellow
            }
            Write-Host ''
            Wait-Pause
            Invoke-UvMenu; return
        }
        if ($sel -eq '2') {
            Write-Host ''
            Write-Host '[INFO] 通过官方脚本安装 uv (需要网络)...'
            try {
                $resp = Invoke-WebRequest -Uri 'https://astral.sh/uv/install.ps1' -UseBasicParsing -TimeoutSec 120
                $file = Join-Path $env:TEMP 'uv_install.ps1'
                [IO.File]::WriteAllText($file, $resp.Content)
                & powershell -NoProfile -ExecutionPolicy Bypass -File $file
                $localBin = Join-Path $env:USERPROFILE '.local\bin'
                if (Test-Path (Join-Path $localBin 'uv.exe')) {
                    $env:Path = "$localBin;$env:Path"
                    Write-Host "[DONE] 安装完成! 已将 $localBin 加入本次会话 PATH。" -ForegroundColor Green
                    Write-Host '       新开的终端如无法直接使用 uv, 请确认该目录在用户 PATH 中。'
                } else {
                    Write-Host '[WARN] 未见 uv.exe, 请检查上方安装日志。' -ForegroundColor Yellow
                }
            } catch {
                Write-Host "[WARN] 安装失败: $($_.Exception.Message)" -ForegroundColor Yellow
                Write-Host '       可参考 https://docs.astral.sh/uv/ 手动安装。'
            }
            Write-Host ''
            Wait-Pause
            Invoke-UvMenu; return
        }
        if ($sel -eq '3') {
            Write-Host ''
            if (Test-UvAvailable) {
                & uv self update
                if ($LASTEXITCODE -ne 0) { Write-Host '[WARN] 升级失败 (仅独立安装版支持 self update)。' -ForegroundColor Yellow }
            } else {
                Write-Host '[提示] uv 未安装, 请先使用选项 2 安装。' -ForegroundColor Yellow
            }
            Write-Host ''
            Wait-Pause
            Invoke-UvMenu; return
        }
        Write-Host '[错误] 无效的选项！' -ForegroundColor Red
    }
}

# ======================= 在线 2: 单个库安装 =======================
function Start-SingleInstall {
    Invoke-ClearScreen
    Write-Host '=========================================================='
    Write-Host '                [在线安装] 单个库安装'
    Write-Host '=========================================================='
    Write-Host ' 示例: numpy    requests==2.31.0    含比较符请加英文引号 "torch>=2.0"'
    Write-Host '----------------------------------------------------------'
    $pkg = Read-Input '请输入库名 (直接回车返回)'
    if ([string]::IsNullOrWhiteSpace($pkg)) { Show-OnlineMenu; return }
    $c = Choose-Source
    Pick-InstallEngine
    Write-Host ''
    Write-Host '----------------------------------------------------------'
    Write-Host ' 安装计划:'
    Write-Host "   库     : $pkg"
    Write-Host "   源     : $($c.Desc)"
    if ($c.Args.Count -gt 0) { Write-Host "   参数   : $($c.Args -join ' ')" }
    Write-Host "   引擎   : $(if ($script:UseUv) { 'uv (加速)' } else { 'pip' })"
    Write-Host '----------------------------------------------------------'
    if ((Read-YesNo '确认开始安装' 'Y') -eq 'N') { Start-SingleInstall; return }
    Write-Host ''
    $code = Invoke-PipEngineInstall (@($pkg) + @($c.Args))
    if ($code -ne 0) { Write-Host '[WARN] 安装异常, 请检查上方报错信息。' -ForegroundColor Yellow }
    else { Write-Host '[DONE] 安装完成！可用 [环境诊断-查询指定库] 验证。' -ForegroundColor Green }
    Write-Host ''
    Wait-Pause
    Show-OnlineMenu
}

# ======================= 在线 3: PyTorch 安装 (独立模块) =======================
# 从 PyTorch 官方 wheel 索引获取最新 CUDA 版本标签 (如 cu136), 失败返回空串
function Get-LatestCudaTag {
    try {
        $resp = Invoke-WebRequest -Uri 'https://download.pytorch.org/whl/' -UseBasicParsing -TimeoutSec 8
        $nums = @([regex]::Matches($resp.Content, '"cu(\d+)/"') | ForEach-Object { [int]$_.Groups[1].Value } | Sort-Object -Unique)
        if ($nums.Count -gt 0) { return 'cu' + $nums[-1] }
    } catch { }
    return ''
}

function Start-TorchInstall {
    Invoke-ClearScreen
    Write-Host '=========================================================='
    Write-Host '                 [PyTorch 安装] 独立模块'
    Write-Host '=========================================================='
    $nvidia = Get-Command 'nvidia-smi' -ErrorAction SilentlyContinue
    $latestTag = 'cu135'
    $latestNote = ' (官网获取失败, 已回退)'
    if ($nvidia) {
        $t = Get-LatestCudaTag
        if ($t) { $latestTag = $t; $latestNote = ' (官网实时获取)' }
        $gpuInfo = '检测到 NVIDIA GPU'; $suggest = "$latestTag$latestNote"
    }
    else         { $gpuInfo = '未检测到 NVIDIA GPU'; $suggest = 'CPU' }
    Write-Host " [GPU 检测] $gpuInfo  ->  推荐版本: $suggest"
    Write-Host '----------------------------------------------------------'
    Write-Host ' 说明: CUDA 版本需使用 PyTorch 官方源下载'
    Write-Host '       (国内镜像不含 CUDA 版 wheel 包), CPU 版可走镜像源。'
    Write-Host '----------------------------------------------------------'
    Write-Host '   1. 自动检测安装 (直接回车) : GPU -> 官网最新 CUDA / 无 GPU -> CPU'
    Write-Host '   2. CUDA 13.5   (cu135)'
    Write-Host '   3. CUDA 13.2   (cu132)'
    Write-Host '   4. CUDA 12.6   (cu126)'
    Write-Host '   5. CUDA 12.1   (cu121)'
    Write-Host '   6. 自定义 CUDA 版本 (输入如 cu130 / 130, 自动验证存在性)'
    Write-Host '   7. CPU 版本    (可选择镜像源加速)'
    Write-Host '   0. 返回上级菜单'
    Write-Host '=========================================================='
    while ($true) {
        $sel = Read-Input '请输入选项编号 (直接回车=1)'
        if ($null -eq $sel) { return }
        if ($sel -eq '') { $sel = '1' }
        if ($sel -eq '0') { Show-OnlineMenu; return }
        if ($sel -eq '1') { if ($nvidia) { Invoke-TorchCuda "https://download.pytorch.org/whl/$latestTag" } else { Invoke-TorchCpu } ; return }
        if ($sel -eq '2') { Invoke-TorchCuda 'https://download.pytorch.org/whl/cu135'; return }
        if ($sel -eq '3') { Invoke-TorchCuda 'https://download.pytorch.org/whl/cu132'; return }
        if ($sel -eq '4') { Invoke-TorchCuda 'https://download.pytorch.org/whl/cu126'; return }
        if ($sel -eq '5') { Invoke-TorchCuda 'https://download.pytorch.org/whl/cu121'; return }
        if ($sel -eq '6') {
            $cus = Read-Input '请输入 CUDA 版本号 (如 cu130 或 130)'
            if ($null -eq $cus) { return }
            if ($cus.Length -ge 2 -and $cus.Substring(0, 2).ToLower() -eq 'cu') { $cus = $cus.Substring(2) }
            if ($cus -notmatch '^\d+$') {
                Write-Host '[错误] 无效的 CUDA 版本号 (示例: cu130 或 130)！' -ForegroundColor Red
                Wait-Pause; Start-TorchInstall; return
            }
            try {
                $code = [int](Invoke-WebRequest -Uri "https://download.pytorch.org/whl/cu$cus/" -UseBasicParsing -TimeoutSec 8 -Method Head).StatusCode
            } catch {
                $code = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 }
            }
            if ($code -eq 403 -or $code -eq 404) {
                Write-Host "[错误] CUDA 版本 cu$cus 在官方索引不存在 ($code)！" -ForegroundColor Red
                Wait-Pause; Start-TorchInstall; return
            }
            if ($code -ne 200) { Write-Host "[警告] 无法在线验证 cu$cus 存在性 (网络受限), 按输入继续..." -ForegroundColor Yellow }
            Invoke-TorchCuda "https://download.pytorch.org/whl/cu$cus"; return
        }
        if ($sel -eq '7') { Invoke-TorchCpu; return }
        Write-Host '[错误] 无效的选项！' -ForegroundColor Red
    }
}

function Invoke-TorchCuda([string]$idx) {
    Write-Host ''
    Write-Host '[INFO] 即将安装 CUDA 版 torch/torchvision:'
    Write-Host "       索引源: $idx"
    Pick-InstallEngine
    if ((Read-YesNo '确认开始安装' 'Y') -eq 'N') { Start-TorchInstall; return }
    Write-Host ''
    $code = Invoke-PipEngineInstall @('-U', 'torch', 'torchvision', '--index-url', $idx)
    if ($code -ne 0) { Write-Host '[WARN] PyTorch (CUDA) 安装异常, 请检查上方报错信息。' -ForegroundColor Yellow }
    else { Write-Host '[DONE] PyTorch (CUDA) 安装完成！' -ForegroundColor Green }
    Invoke-TorchVerify
}

function Invoke-TorchCpu {
    $c = Choose-Source
    Pick-InstallEngine
    Write-Host ''
    Write-Host '[INFO] 即将安装 CPU 版 torch/torchvision:'
    Write-Host "       源: $($c.Desc)"
    if ($c.Args.Count -gt 0) { Write-Host "       参数: $($c.Args -join ' ')" }
    if ((Read-YesNo '确认开始安装' 'Y') -eq 'N') { Start-TorchInstall; return }
    Write-Host ''
    $code = Invoke-PipEngineInstall (@('-U', 'torch', 'torchvision') + @($c.Args))
    if ($code -ne 0) { Write-Host '[WARN] PyTorch (CPU) 安装异常, 请检查上方报错信息。' -ForegroundColor Yellow }
    else { Write-Host '[DONE] PyTorch (CPU) 安装完成！' -ForegroundColor Green }
    Invoke-TorchVerify
}

function Invoke-TorchVerify {
    Write-Host ''
    Write-Host '[INFO] 正在验证安装结果...'
    $r = Invoke-PyCapture @('-c', "import torch; print('[INFO] torch ' + torch.__version__ + ', CUDA available: ' + str(torch.cuda.is_available()))")
    if ($r.Ok -and $r.Output) { Write-Host $r.Output }
    else { Write-Host '[WARN] torch 导入失败, 请检查安装日志。' -ForegroundColor Yellow }
    Write-Host ''
    Wait-Pause
    Show-OnlineMenu
}

# ======================= 在线 4: 升级 pip 工具链 =======================
function Start-UpgradePip {
    Invoke-ClearScreen
    Write-Host '=========================================================='
    Write-Host '              [在线安装] 升级 pip 工具链'
    Write-Host '=========================================================='
    $c = Choose-Source
    Write-Host ''
    if ((Read-YesNo '确认升级 pip / setuptools / wheel' 'Y') -eq 'N') { Show-OnlineMenu; return }
    Write-Host ''
    & $script:Py -m pip install -U pip setuptools wheel @($c.Args)
    if ($LASTEXITCODE -ne 0) { Write-Host '[WARN] 升级异常, 请检查上方报错信息。' -ForegroundColor Yellow }
    else { Write-Host '[DONE] 升级完成！' -ForegroundColor Green }
    Write-Host ''
    Wait-Pause
    Show-OnlineMenu
}

# ======================= 离线部署: 安装执行体 (auto 静默 + 交互共用) =======================
function Invoke-OfflineRun([string]$reqPath, [string[]]$offArgs, [string]$fullVer, [string]$curVer, [int]$offMode) {
    if ($offMode -eq 1)      { Write-Host "[INFO] 正在为 Python $fullVer 纯离线安装依赖 (目录: packages_$curVer)..." -ForegroundColor Cyan }
    elseif ($offMode -eq 2)  { Write-Host "[INFO] 正在为 Python $fullVer 安装依赖 (智能混合, 自动选用更新版本)..." -ForegroundColor Cyan }
    else                     { Write-Host "[INFO] 正在为 Python $fullVer 安装依赖 (锁定本地版本, 仅补装缺少的库)..." -ForegroundColor Cyan }
    $code = Invoke-PipInstallReq @($offArgs) $reqPath
    if ($script:AutoMode) {
        if ($code -eq 0) { Write-Host '[DONE] 离线安装成功' -ForegroundColor Green }
        else { Write-Host "[ERROR] 离线安装失败, 错误码 $code" -ForegroundColor Red }
        exit $code
    }
    if ($code -eq 0) { Write-Host "[DONE] Python $curVer 所有依赖离线安装完毕！" -ForegroundColor Green }
    else { Write-Host '[WARN] 部分依赖安装异常, 请查看上方报错信息。' -ForegroundColor Yellow }
    Write-Host ''
    Wait-Pause
    Show-OnlineMenu
}

# auto 静默模式: 自动搜索脚本目录下第一个 requirements*.txt (多个时取名称排序最前) + packages_版本 目录, 纯离线安装
function Start-AutoOfflineInstall {
    $fullVer = Get-PythonFullVersion
    $curVer  = Get-MinorTag $fullVer
    if (-not $curVer) { Write-Host '[ERROR] 未检测到 Python 环境！' -ForegroundColor Red; exit 1 }
    $reqs = @(Get-ChildItem -LiteralPath $script:ScriptDir -Filter 'requirements*.txt' -File -ErrorAction SilentlyContinue | Sort-Object Name)
    if ($reqs.Count -eq 0) {
        Write-Host '[ERROR] 脚本目录下未找到任何 requirements*.txt 依赖清单' -ForegroundColor Red
        Write-Host "        搜索目录: $script:ScriptDir" -ForegroundColor Red
        exit 1
    }
    $reqFile = $reqs[0].FullName
    if ($reqs.Count -gt 1) {
        Write-Host "[INFO] 检测到 $($reqs.Count) 个清单文件, 自动选用第一个: $($reqs[0].Name)" -ForegroundColor Cyan
    } else {
        Write-Host "[INFO] 已自动选择清单: $($reqs[0].Name)" -ForegroundColor Cyan
    }
    Invoke-OfflineRun $reqFile @('--no-index', "--find-links=$($script:BasePkgDir)_$curVer") $fullVer $curVer 1
    exit $LASTEXITCODE
}

# ======================= 一级菜单: 离线部署 =======================
function Show-OfflineMenu {
    Invoke-ClearScreen
    Write-Host '=========================================================='
    Write-Host '              [离线部署] 无网络环境适用'
    Write-Host '=========================================================='
    Write-Host ' 离线包仓库: packages_目标Python版本  (如 packages_3.11)'
    Write-Host '----------------------------------------------------------'
    Write-Host '   1. 制作离线包   : 在【有网机器】下载依赖到 packages_X.Y'
    Write-Host '   2. 查看离线包仓库'
    Write-Host '   3. 清理离线包目录'
    Write-Host '   4. auto 静默模式说明 (供 Setup-PIP 远程调用)'
    Write-Host '   0. 返回主菜单'
    Write-Host '=========================================================='
    while ($true) {
        $sel = Read-Input '请输入选项编号'
        if ($null -eq $sel -or $sel -eq '') { continue }
        if ($sel -eq '0') { Show-MainMenu; return }
        if ($sel -eq '1') { Start-OfflineMake; return }
        if ($sel -eq '2') { Start-OfflineView; return }
        if ($sel -eq '3') { Start-OfflineClean; return }
        if ($sel -eq '4') { Start-AutoHelp; return }
        Write-Host '[错误] 无效的选项！' -ForegroundColor Red
    }
}

# 离线 1: 制作离线包 (在有网机器上运行)
function Start-OfflineMake {
    Invoke-ClearScreen
    Write-Host '=========================================================='
    Write-Host '        [离线部署] 制作离线包 (在有网机器上运行)'
    Write-Host '=========================================================='
    $pick = Select-RequirementsFile
    if ($null -eq $pick) { Wait-Pause; Show-OfflineMenu; return }
    Write-Host ''
    Write-Host ' 请选择【目标机器】的 Python 版本:'
    Write-Host '   1. Python 3.10      2. Python 3.11'
    Write-Host '   3. Python 3.12      4. Python 3.13'
    Write-Host '   5. 手动输入其他版本 (如 3.9)'
    Write-Host '   0. 返回上级菜单'
    while ($true) {
        $v = Read-Input '请输入版本选项'
        if ($null -eq $v) { Show-OfflineMenu; return }
        if ($v -eq '') { continue }
        if ($v -eq '0') { Show-OfflineMenu; return }
        if ($v -eq '1') { $tgtVer = '3.10'; break }
        if ($v -eq '2') { $tgtVer = '3.11'; break }
        if ($v -eq '3') { $tgtVer = '3.12'; break }
        if ($v -eq '4') { $tgtVer = '3.13'; break }
        if ($v -eq '5') {
            # 手动输入其他目标版本 (如 3.9), 与 bat 行为一致
            $tgtVer = $null
            while ($true) {
                $m = Read-Input '请输入目标 Python 主次版本号 (例如 3.9)'
                if ($null -eq $m) { Show-OfflineMenu; return }
                if ($m -match '^[0-9]+\.[0-9]+$') { $tgtVer = $m; break }
                Write-Host '[错误] 版本号格式无效, 请输入类似 3.9 的格式！' -ForegroundColor Red
            }
            break
        }
        Write-Host '[错误] 无效的选项！' -ForegroundColor Red
    }
    $pkgDir = "$($script:BasePkgDir)_$tgtVer"
    Write-Host ''
    Write-Host ' 请选择【下载离线包】使用的源:'
    $c = Choose-Source
    Write-Host ''
    Write-Host '----------------------------------------------------------'
    Write-Host ' 下载计划:'
    Write-Host "   清单    : $($pick.Path)"
    Write-Host "   目标版本: Python $tgtVer ($($script:PipPlatform), 仅二进制 wheel)"
    Write-Host "   保存至  : $pkgDir"
    Write-Host "   源      : $($c.Desc)"
    if ($c.Args.Count -gt 0) { Write-Host "   参数    : $($c.Args -join ' ')" }
    Write-Host '----------------------------------------------------------'
    if ((Read-YesNo '确认开始下载' 'Y') -eq 'N') { Show-OfflineMenu; return }
    if (-not (Test-Path $pkgDir)) { New-Item -ItemType Directory -Path $pkgDir -Force | Out-Null }
    Write-Host ''
    Write-Host '[INFO] 正在下载离线包...' -ForegroundColor Cyan
    & $script:Py -m pip download -d $pkgDir -r $pick.Path --python-version $tgtVer --only-binary=:all: --platform $script:PipPlatform @($c.Args)
    if ($LASTEXITCODE -ne 0) { Write-Host '[WARN] 部分依赖下载可能失败, 请检查上方报错信息。' -ForegroundColor Yellow }
    else { Write-Host "[DONE] Python $tgtVer 离线包已全部下载至 `"$pkgDir`"" -ForegroundColor Green }
    Write-Host ''
    Wait-Pause
    Show-OfflineMenu
}

# 离线 2: 查看离线包仓库
function Start-OfflineView {
    Invoke-ClearScreen
    Write-Host '=========================================================='
    Write-Host '              [离线部署] 离线包仓库一览'
    Write-Host '=========================================================='
    $dirs = @(Get-ChildItem -Path $script:ScriptDir -Filter 'packages_*' -Directory -ErrorAction SilentlyContinue)
    if ($dirs.Count -eq 0) {
        Write-Host '   (空) 未发现任何 packages_* 离线包目录' -ForegroundColor Yellow
    } else {
        $i = 0
        foreach ($d in ($dirs | Sort-Object Name)) {
            $i++
            $cnt = @(Get-ChildItem -Path $d.FullName -File -ErrorAction SilentlyContinue).Count
            Write-Host "   [$i] $($d.Name)  -  $cnt 个包文件"
        }
    }
    Write-Host '----------------------------------------------------------'
    Write-Host "   仓库根路径: $script:ScriptDir"
    Write-Host ''
    Wait-Pause
    Show-OfflineMenu
}

# 离线 3: 清理离线包目录
function Start-OfflineClean {
    Invoke-ClearScreen
    Write-Host '=========================================================='
    Write-Host '            [离线部署] 清理离线包目录'
    Write-Host '=========================================================='
    $dirs = @(Get-ChildItem -Path $script:ScriptDir -Filter 'packages_*' -Directory -ErrorAction SilentlyContinue | Sort-Object Name)
    if ($dirs.Count -eq 0) {
        Write-Host '   (空) 未发现任何离线包目录, 无需清理。' -ForegroundColor Yellow
        Wait-Pause; Show-OfflineMenu; return
    }
    $i = 0
    foreach ($d in $dirs) { $i++; Write-Host "   [$i] $($d.Name)" }
    Write-Host '   A. 清空以上全部目录'
    Write-Host '   0. 返回上级菜单'
    Write-Host '----------------------------------------------------------'
    Write-Host ' [注意] 删除后需重新联网制作离线包, 请确认目录不再需要！' -ForegroundColor Red
    while ($true) {
        $sel = Read-Input '请输入要删除的目录编号 (A=全部, 0=返回)'
        if ($null -eq $sel -or $sel -eq '') { continue }
        if ($sel -eq '0') { Show-OfflineMenu; return }
        if ($sel -ieq 'A') { $targets = $dirs; break }
        if ($sel -match '^\d+$') {
            $idx = [int]$sel
            if ($idx -ge 1 -and $idx -le $dirs.Count) { $targets = @($dirs[$idx - 1]); break }
        }
        Write-Host '[错误] 无效的选项！' -ForegroundColor Red
    }
    Write-Host ''
    if (@($targets).Count -eq $dirs.Count) {
        Write-Host " 即将删除以上全部 $($dirs.Count) 个离线包目录。"
    } else {
        $names = @($targets | ForEach-Object { $_.FullName }) -join ', '
        Write-Host " 即将删除: $names"
    }
    # 删除为不可恢复操作, 必须显式输入 Y (直接回车视为取消, 与 bat 一致)
    if ((Read-YesNo '确认删除' 'N') -ne 'Y') { Start-OfflineClean; return }
    foreach ($t in $targets) {
        try {
            Remove-Item -LiteralPath $t.FullName -Recurse -Force -ErrorAction Stop
            Write-Host "[DONE] 已删除: $($t.Name)" -ForegroundColor Green
        } catch {
            Write-Host "[WARN] 删除失败: $($t.FullName) - $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }
    Write-Host ''
    Wait-Pause
    Show-OfflineMenu
}

# 离线 4: auto 静默模式说明
function Start-AutoHelp {
    Invoke-ClearScreen
    Write-Host '=========================================================='
    Write-Host '            [离线部署] auto 静默模式说明'
    Write-Host '=========================================================='
    Write-Host ' 用法: PyStation.ps1 auto'
    Write-Host ' 行为: 自动检测当前 Python 版本, 自动搜索脚本目录下'
    Write-Host '       第一个 requirements*.txt 清单 (多个时取名称排序'
    Write-Host '       最前), 从 packages_版本 目录静默离线安装, 不显示'
    Write-Host '       菜单、不暂停, 结束后返回状态码。'
    Write-Host ' 退出码: 0 = 成功, 非 0 = 失败 (供 Setup-PIP 等远程调用)'
    Write-Host '=========================================================='
    Wait-Pause
    Show-OfflineMenu
}

# ======================= 一级菜单: 配置源 (pip.ini 管理) =======================
function Show-SourceMenu {
    Invoke-ClearScreen
    Write-Host '=========================================================='
    Write-Host '                  [配置源] pip.ini 管理'
    Write-Host '=========================================================='
    Write-Host ' [当前生效配置]'
    $r = Invoke-PyCapture @('-m', 'pip', 'config', 'list')
    $hasCfg = $false
    if ($r.Output) {
        Show-SourceListOutput $r.Output
        $hasCfg = $true
    }
    if (-not $hasCfg) {
        Write-Host '   当前为 PyPI 官方默认源 - 无本地 pip.ini 配置文件'
    }
    $curSrc = Get-CurrentPipSource
    if ($curSrc) { Write-Host "   当前生效源: $curSrc" -ForegroundColor Cyan }
    else { Write-Host '   当前生效源: PyPI 官方源 https://pypi.org/simple' -ForegroundColor Cyan }
    Write-Host '----------------------------------------------------------'
    Write-Host ' [公共镜像源] - 选择后写入 pip.ini 作为全局默认'
    for ($i = 0; $i -lt 5; $i++) {
        Write-Host ("    {0}. {1} : {2}" -f ($i + 1), $script:Mirrors[$i].Name, $script:Mirrors[$i].Url)
    }
    Write-Host '----------------------------------------------------------'
    Write-Host ' [内网专用源] - 仅内网环境可达'
    for ($i = 5; $i -lt $script:MirrorCount; $i++) {
        Write-Host ("    {0}. {1} : {2}" -f ($i + 1), $script:Mirrors[$i].Name, $script:Mirrors[$i].Url)
    }
    Write-Host '----------------------------------------------------------'
    Write-Host '   9. 自定义源   : 手动输入 IP:端口 或完整 URL'
    Write-Host '   R. 恢复官方源 : 删除本地 pip.ini 配置文件'
    Write-Host "   D. 打开配置目录: $env:APPDATA\pip"
    Write-Host '   0. 返回主菜单'
    Write-Host '=========================================================='
    while ($true) {
        $sel = Read-Input '请输入选项编号并按回车'
        if ($null -eq $sel -or $sel -eq '') { continue }
        if ($sel -eq '0') { Show-MainMenu; return }
        if ($sel -ieq 'R') { Reset-PipSource; Wait-Pause; Show-SourceMenu; return }
        if ($sel -ieq 'D') {
            $pipDir = Join-Path $env:APPDATA 'pip'
            if (-not (Test-Path $pipDir)) { New-Item -ItemType Directory -Path $pipDir -Force | Out-Null }
            Start-Process explorer.exe $pipDir
            Show-SourceMenu
            return
        }
        if ($sel -ieq '9') {
            Write-Host ''
            Write-Host ' 示例 1 - devpi 简写 : 192.168.1.20:1616'
            Write-Host ' 示例 2 - 完整地址   : http://192.168.1.20:1616/root/pypi/+simple/'
            $custom = Read-Input '请输入自定义地址或 IP:端口 (直接回车返回)'
            if ([string]::IsNullOrWhiteSpace($custom)) { Show-SourceMenu; return }
            Apply-PipSource (Resolve-CustomSourceUrl $custom)
            Wait-Pause
            Show-SourceMenu
            return
        }
        if ($sel -match '^[1-9]\d*$' -and [int]$sel -le $script:MirrorCount) {
            Apply-PipSource $script:Mirrors[[int]$sel - 1].Url
            Wait-Pause
            Show-SourceMenu
            return
        }
        Write-Host '[错误] 无效的选项, 请重新输入！' -ForegroundColor Red
    }
}

# ======================= 一级菜单: 环境诊断 =======================
function Show-DiagMenu {
    Invoke-ClearScreen
    Write-Host '=========================================================='
    Write-Host '              [环境诊断] 当前 Python 环境'
    Write-Host '=========================================================='
    Write-Host '   1. 环境信息     : Python/pip 版本与路径'
    Write-Host '   2. 已装库列表   : pip list'
    Write-Host '   3. 查询指定库   : pip show 库名'
    Write-Host '   4. 导出环境清单 : pip freeze -> requirements-exported.txt'
    Write-Host '   5. pip 缓存管理 : 查看占用 / 清理缓存'
    Write-Host '   0. 返回主菜单'
    Write-Host '=========================================================='
    while ($true) {
        $sel = Read-Input '请输入选项编号'
        if ($null -eq $sel -or $sel -eq '') { continue }
        if ($sel -eq '0') { Show-MainMenu; return }
        if ($sel -eq '1') { Start-DiagInfo; return }
        if ($sel -eq '2') { Start-DiagList; return }
        if ($sel -eq '3') { Start-DiagShow; return }
        if ($sel -eq '4') { Start-DiagFreeze; return }
        if ($sel -eq '5') { Start-DiagCache; return }
        Write-Host '[错误] 无效的选项！' -ForegroundColor Red
    }
}

function Start-DiagInfo {
    Invoke-ClearScreen
    Write-Host '=========================================================='
    Write-Host '                [环境诊断] 环境信息'
    Write-Host '=========================================================='
    $r = Invoke-PyCapture @('-c', "import sys, platform; print('Python version : ' + platform.python_version()); print('Interpreter    : ' + sys.executable); print('OS             : ' + platform.platform())")
    if ($r.Ok -and $r.Output) { Write-Host $r.Output }
    else { Write-Host '[WARN] Python 环境异常。' -ForegroundColor Yellow }
    $r2 = Invoke-PyCapture @('-m', 'pip', '--version')
    if ($r2.Ok) { Write-Host $r2.Output }
    Write-Host "缓存目录       : $script:PipCacheDir"
    Write-Host ''
    Wait-Pause
    Show-DiagMenu
}

function Start-DiagList {
    Invoke-ClearScreen
    Write-Host '=========================================================='
    Write-Host '              [环境诊断] 已安装库列表 (pip list)'
    Write-Host '=========================================================='
    & $script:Py -m pip list
    Write-Host ''
    Wait-Pause
    Show-DiagMenu
}

function Start-DiagShow {
    Invoke-ClearScreen
    Write-Host '=========================================================='
    Write-Host '              [环境诊断] 查询指定库 (pip show)'
    Write-Host '=========================================================='
    $name = Read-Input '请输入要查询的库名 (直接回车返回)'
    if ([string]::IsNullOrWhiteSpace($name)) { Show-DiagMenu; return }
    Write-Host ''
    & $script:Py -m pip show $name
    if ($LASTEXITCODE -ne 0) { Write-Host '[WARN] 未安装该库或查询失败。' -ForegroundColor Yellow }
    Write-Host ''
    Wait-Pause
    Show-DiagMenu
}

function Start-DiagFreeze {
    Invoke-ClearScreen
    Write-Host '=========================================================='
    Write-Host '          [环境诊断] 导出当前环境依赖清单'
    Write-Host '=========================================================='
    $exportFile = Join-Path $script:ScriptDir 'requirements-exported.txt'
    $r = Invoke-PyCapture @('-m', 'pip', 'freeze')
    if ($r.Ok) {
        $lines = @($r.Output -split "`r?`n" | Where-Object { $_ -ne '' })
        Set-Content -Path $exportFile -Value $lines -Encoding UTF8
        Write-Host "[DONE] 已导出 $($lines.Count) 个依赖至:"
        Write-Host "       $exportFile"
        Write-Host ' 提示: 可将其重命名为 requirements-xxx.txt, 用于'
        Write-Host '       [在线安装] 或 [离线部署-制作离线包]。'
    } else {
        Write-Host '[WARN] 导出失败。' -ForegroundColor Yellow
    }
    Write-Host ''
    Wait-Pause
    Show-DiagMenu
}

function Start-DiagCache {
    Invoke-ClearScreen
    Write-Host '=========================================================='
    Write-Host '              [环境诊断] pip 缓存管理'
    Write-Host '=========================================================='
    Write-Host " 当前缓存目录: $script:PipCacheDir"
    Write-Host ''
    & $script:Py -m pip cache info
    Write-Host '----------------------------------------------------------'
    if ((Read-YesNo '是否清理全部 pip 下载缓存' 'N') -eq 'Y') {
        & $script:Py -m pip cache purge
        Write-Host '[DONE] 缓存已清理。' -ForegroundColor Green
    }
    Write-Host ''
    Wait-Pause
    Show-DiagMenu
}

# ======================= 一级菜单: 在线安装 =======================
function Show-OnlineMenu {
    Invoke-ClearScreen
    Write-Host '=========================================================='
    Write-Host '                [在线安装] 需要网络连接'
    Write-Host '=========================================================='
    $curSrc = Get-CurrentPipSource
    if ($curSrc) { Write-Host " 当前源    : $curSrc" }
    else { Write-Host ' 当前源    : PyPI 官方默认源 (未配置 pip.ini)' }
    if ($script:TempSrcDesc) {
        Write-Host " 本次临时源: $($script:TempSrcDesc)  (在 [5] 设置, 仅本次运行生效)"
    }
    $uvVer = Test-UvAvailable
    if ($uvVer) { Write-Host " uv 引擎  : $uvVer  (安装时可选用加速)" -ForegroundColor DarkGray }
    else { Write-Host ' uv 引擎  : 未安装 (主菜单 [5] 可安装, 包安装提速 10-100 倍)' -ForegroundColor DarkGray }
    Write-Host '----------------------------------------------------------'
    Write-Host '   1. 依赖安装       : Requirements 批量, 离线包优先+在线补齐'
    Write-Host '   2. 单个库安装     : 输入库名或 版本 规格'
    Write-Host '   3. PyTorch 安装   : 自动检测 GPU / CUDA 版本 / CPU'
    Write-Host '   4. 升级 pip 工具链: 更新 pip / setuptools / wheel'
    Write-Host '   5. 临时指定源     : 为本次运行的安装统一指定源'
    Write-Host '   0. 返回主菜单'
    Write-Host '=========================================================='
    while ($true) {
        $sel = Read-Input '请输入选项编号'
        if ($null -eq $sel -or $sel -eq '') { continue }
        if ($sel -eq '0') { Show-MainMenu; return }
        if ($sel -eq '1') {
            $script:ReqTarget = ''; $script:ReqTName = ''
            Start-ReqInstall $false
            return
        }
        if ($sel -eq '2') { Start-SingleInstall; return }
        if ($sel -eq '3') { Start-TorchInstall; return }
        if ($sel -eq '4') { Start-UpgradePip; return }
        if ($sel -eq '5') { Set-TempSourceInteractive; return }
        Write-Host '[错误] 无效的选项！' -ForegroundColor Red
    }
}

# ======================= 主菜单 =======================
function Show-MainMenu {
    Invoke-ClearScreen
    Write-Host '=========================================================='
    Write-Host '        PyStation v2.1.1 - Python 库一体化管理工作站'
    Write-Host '=========================================================='
    Write-Host ' [环境信息]'
    Write-Host "  Python  : $script:PyDesc"
    $curSrc = Get-CurrentPipSource
    if ($curSrc) { Write-Host "  当前源  : $curSrc" }
    else { Write-Host '  当前源  : PyPI 官方默认源 (未配置 pip.ini)' }
    Write-Host '----------------------------------------------------------'
    Write-Host ' [功能菜单]'
    Write-Host '   1. 配置源     : 查看/切换/恢复/自定义 pip.ini 镜像源'
    Write-Host '   2. 在线安装   : 依赖安装 / 单库 / PyTorch / 升级 pip'
    Write-Host '   3. 离线部署   : 制作离线包 / 仓库管理 / auto 静默模式'
    Write-Host '   4. 环境诊断   : 库清单 / 查询 / 导出 requirements / 清缓存'
    Write-Host '   5. uv 工具链  : 安装 / 升级 / 检测 uv, 包安装提速'
    Write-Host '   Q. 退出程序'
    Write-Host '=========================================================='
    while ($true) {
        $sel = Read-Input '请输入选项编号并按回车'
        if ($null -eq $sel) { return $true }   # 输入流结束 (EOF), 退出
        if ($sel -eq '') { continue }
        if ($sel -ieq 'Q') { return $true }
        if ($sel -eq '1') { Show-SourceMenu; return $false }
        if ($sel -eq '2') { Show-OnlineMenu; return $false }
        if ($sel -eq '3') { Show-OfflineMenu; return $false }
        if ($sel -eq '4') { Show-DiagMenu; return $false }
        if ($sel -eq '5') { Invoke-UvMenu; return $false }
        Write-Host '[错误] 无效的选项, 请重新输入！' -ForegroundColor Red
    }
}

# ======================= 启动流程 (与 bat 顺序一致) =======================

# 1. 校验 Python 可用性 (无效解释器立即报错退出, 与 bat 行为一致)
if (-not (Test-PythonAvailable)) {
    Write-Host "[ERROR] 未找到有效的 Python 解释器: '$script:Py'" -ForegroundColor Red
    if ($script:AutoMode) { exit 1 }
    Write-Host '        可将 python.exe 直接拖到本脚本图标上运行。'
    Read-Host '按回车键退出' | Out-Null
    exit 1
}

# 1b. 解析 Python 实际版本与解释器路径 (界面显示用)
$script:PyDesc = $script:Py
$r = Invoke-PyCapture @('-c', "import sys, platform; print(platform.python_version() + '  -  ' + sys.executable)")
if ($r.Ok -and $r.Output) { $script:PyDesc = $r.Output }

# 2. 缓存目录自适应: 脚本目录有 pip_cache 则优先, 否则用用户级 pip 缓存
$script:PipCacheDir = if (Test-Path (Join-Path $script:ScriptDir 'pip_cache')) {
    Join-Path $script:ScriptDir 'pip_cache'
} else {
    Join-Path $env:LOCALAPPDATA 'pip\Cache'
}
Write-Host "[INFO] 缓存路径: $script:PipCacheDir"

# 3. auto 静默模式: 直接纯离线安装, 不进菜单
if ($script:AutoMode) {
    Start-AutoOfflineInstall
    exit $LASTEXITCODE
}

# 4. 当前配置源连通性预检 (仅检测源可达性, 代理不在本脚本管理范畴)
$src0 = Get-CurrentPipSource
if ($src0) { Test-SourceReachability $src0 }

# 拖拽清单模式: 直接进入 [在线安装-依赖安装]
if ($script:ReqTarget) {
    Start-ReqInstall $true
    exit $LASTEXITCODE
}

# 交互主菜单循环 (Q 或 EOF 退出)
while ($true) {
    $exitFlag = Show-MainMenu
    if ($exitFlag) { break }
}
