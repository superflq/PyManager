# =========================================================
#  PyManager  v3.3.1
#  Python 环境一体化管理工作站 (解释器管理 + 库管理)
#  由 PyVersions.ps1 v1.10.0 与 PyStation.ps1 v2.0.5 融合而来
#  下载源: astral-sh/python-build-standalone (持续更新)
#
#  主菜单 (扁平化, 直接呈现二级功能):
#    [1] 部署 Python - 本地离线包 + 在线下载 融合入口:
#        编号 / 精确版本 / 大版本 / o [版本] 自动选择来源;
#        解压自检通过才安装 (缺陷构建自动回退次新构建);
#        目录已存在时可选择 覆盖安装 / 修复注册表与 PATH / 跳过 / 更换目录
#        (修复选项: 重装系统后免重新解压恢复注册表/关联/PATH);
#        自动创建 Scripts\pip*.bat, 自动导入注册表与 PATH, 目录图标美化
#    [2] 清理 / 卸载指定版本 - 仅清理注册表/关联/PATH, 或连同安装目录删除
#    [3] 查看本机已注册版本 - 可切换主用 (PATH 置前 + .py 关联指向)
#    [4] 配置 pip 镜像源 - 查看 / 切换 / 恢复 / 自定义 (公共源 + 内网源)
#    [5] 在线安装 - requirements 依赖 / 单库 / PyTorch (CUDA 适配) / 升级 pip
#    [6] 离线部署 - 制作离线包 / 仓库管理 / auto 纯离线静默部署
#    [7] 环境诊断 - 环境信息 / 库清单 / 查询 / 导出 requirements / 清缓存
#
#  运行方式: powershell.exe -ExecutionPolicy Bypass -File PyManager.ps1 [参数]
#  启动参数: PyManager.ps1 3.12               直接部署 3.12 系列
#            PyManager.ps1 3.12.16            直接部署精确版本
#            PyManager.ps1 <离线包.tar.gz>    部署指定本地离线包
#            PyManager.ps1 <python.exe 路径>  以指定解释器进入库管理
#            PyManager.ps1 requirements.txt   直接按清单依赖安装
#            PyManager.ps1 auto              库纯离线静默部署 (自动搜索 requirements*.txt)
#            PyManager.ps1 -h|--help          显示帮助
#  退出码:   0 = 成功, 1 = 失败或参数无效
#  系统要求: Windows 10 (1803+) / Windows 11 / Windows Server 2019/2022/2025
#
#  注意: 本文件必须以 UTF-8 with BOM 编码保存,
#        否则中文在 Windows PowerShell 5.1 下会乱码
# =========================================================

param(
    [Parameter(Position = 0)][string]$FirstArg = '',
    [Parameter(Position = 1)][string]$SecondArg = '',
    [switch]$Help
)


$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

trap {
    Write-Host ""
    Write-Host "[致命错误] $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "出错位置: 第 $($_.InvocationInfo.ScriptLineNumber) 行: $($_.InvocationInfo.Line.Trim())" -ForegroundColor DarkGray
    if (-not $script:AutoMode) { Read-Host "按回车键退出" }
    exit 1
}

if ($PSScriptRoot) { Set-Location -Path $PSScriptRoot }

# ----------------------- 配置区 -----------------------
# 资源仓库 (数组形式便于日后扩展备用源; 当前仅使用单一源)
$RepoSlugs        = @("astral-sh/python-build-standalone")
$ExtractParentDir = "D:\Python"                                   # 安装/解压父目录 (压缩包内含 python\ 顶层目录)
# 目标资源后缀 (自动检测当前机器架构)
# 三种官方 Windows 架构: x86_64-pc-windows-msvc (Intel/AMD 64位)
#                        aarch64-pc-windows-msvc (ARM64, 如骁龙笔记本)
#                        i686-pc-windows-msvc    (Intel 32位)
# 注意: $env:PROCESSOR_ARCHITECTURE 反映的是当前进程架构, 32位进程跑在64位
# 系统上时其值为 x86, 需借助 $env:PROCESSOR_ARCHITEW6432 识别真实硬件架构
$script:TargetArch =
    if ($env:PROCESSOR_ARCHITEW6432) {
        # 32位进程运行在 64位系统: WOW64 会把真实硬件架构写入 PROCESSOR_ARCHITEW6432
        switch ($env:PROCESSOR_ARCHITEW6432) {
            "AMD64"  { "x86_64-pc-windows-msvc-install_only.tar.gz" }
            "ARM64"  { "aarch64-pc-windows-msvc-install_only.tar.gz" }
            default  { "i686-pc-windows-msvc-install_only.tar.gz" }
        }
    }
    else {
        # 64位进程 (或 32位系统上的32位进程): 直接按进程架构判断
        switch ($env:PROCESSOR_ARCHITECTURE) {
            "AMD64"  { "x86_64-pc-windows-msvc-install_only.tar.gz" }
            "ARM64"  { "aarch64-pc-windows-msvc-install_only.tar.gz" }
            "x86"    { "i686-pc-windows-msvc-install_only.tar.gz" }
            default  { "x86_64-pc-windows-msvc-install_only.tar.gz" } # 未知架构时回退最常见值
        }
    }
$DefaultVersion   = "3.12"                                        # 直接回车时使用的默认版本
# 安装目录备选根 (对应官方 Python 安装器路径惯例, 安装目录 = 备选根\Python<XY>, 如 Python312)
$AllUsersRoot     = if ($env:ProgramW6432) { $env:ProgramW6432 } else { $env:ProgramFiles } # All Users 安装 (需管理员); ProgramW6432 避开 32 位进程的 WOW64 重定向
$UserRoot         = Join-Path $env:LOCALAPPDATA "Programs\Python" # 当前用户安装 (无需管理员)
# 下载加速线路 (按顺序尝试; 留空字符串表示 GitHub 直连。镜像失效会自动换下一线路)
# 镜像列表在此集中调整: 直接增删 URL 即可, 无需改动下载函数
$DownloadMirrors  = @(
    "",                          # GitHub 原始直链 (第一线路, 代理生效时 = 代理 + 直链)
    "https://gh-proxy.com/",     # 镜像 1
    "https://ghproxy.net/",      # 镜像 2
    "https://gh.llkk.cc/",       # 镜像 3
    "https://ghfast.top/"        # 镜像 4
)
# 局域网代理加速 (优先于系统代理; 逐个 TCP 探测, 200ms 内连通即启用)
$GlobalProxyUrls     = @(
    "http://localhost:56666",
    "http://192.168.1.10:56666",
    "http://192.168.1.88:56666",
    "http://10.175.167.167:56666"
)
# 探测超时(毫秒): 与 .sh 的 timeout 0.2s 对齐 = 200ms; 注意单位是毫秒, 勿误填 0.2 (那是 0.2ms 恒失败)
$ProxyProbeTimeoutMs = 200
# -------------------------------------------------------

$SevenZipExe = "C:\Program Files\7-Zip\7z.exe"
$TarExe      = Join-Path $env:SystemRoot "System32\tar.exe"




try { $Host.UI.RawUI.WindowTitle = 'PyManager v3.3.1 - Python 环境一体化管理工作站' } catch { }
$script:ScriptDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }

# ----------------------- 启动参数解析 (兼容 PyVersions 与 PyStation 两种语义) -----------------------
# 分类规则: auto -> 库静默模式 | 版本号 / *.tar.gz -> 解释器部署 | *.txt -> 依赖安装 | 其他 -> 解释器
$script:AutoMode  = $false
$script:ReqTarget = ''
$script:ReqTName  = ''
$script:Py        = 'python'
$DeployVersion    = ''

$arg1 = ('' + $FirstArg).Trim()
$arg2 = ('' + $SecondArg).Trim()

if ($arg1 -ieq 'auto') {
    $script:AutoMode = $true
    if ($arg2 -ne '') { $script:Py = $arg2 }
} elseif ($arg1 -ne '' -and $arg1 -notmatch '^(?i:-{1,2}h)' -and -not $Help) {
    if ($arg1 -match '^[0-9]+\.[0-9]+(\.[0-9]+)?$') {
        $DeployVersion = $arg1
    } elseif ($arg1 -like '*.tar.gz') {
        if (Test-Path $arg1) {
            if ($arg1 -match 'cpython-([0-9]+\.[0-9]+\.[0-9]+)\+') { $DeployVersion = $Matches[1] }
            else { $DeployVersion = $DefaultVersion }
        } else {
            Write-Host "[ERROR] 离线包不存在: $arg1" -ForegroundColor Red
            Read-Host '按回车键退出' | Out-Null
            exit 1
        }
    } elseif ($arg1 -match '\.txt$') {
        if (Test-Path $arg1) {
            $script:ReqTarget = (Resolve-Path $arg1).Path
            $script:ReqTName  = Split-Path $arg1 -Leaf
        } else {
            Write-Host "[ERROR] 拖入的清单文件不存在: $arg1" -ForegroundColor Red
            Read-Host '按回车键退出' | Out-Null
            exit 1
        }
    } else {
        $script:Py = $arg1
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

function Write-Banner([string]$text, [string]$color = "Cyan") {
    Write-Host "=========================================" -ForegroundColor $color
    Write-Host $text -ForegroundColor $color
    Write-Host "=========================================" -ForegroundColor $color
}

# 计算字符串的控制台显示宽度 (CJK 等全角字符按 2 列计, 用于菜单项对齐)
function Get-DisplayWidth([string]$s) {
    $w = 0
    foreach ($ch in $s.ToCharArray()) {
        if ([int]$ch -ge 0x2E80) { $w += 2 } else { $w += 1 }
    }
    return $w
}

# 读取一行用户输入并去除首尾空白; 输入流结束 (EOF) 时返回 $null
function Read-Input([string]$prompt) {
    $v = Read-Host $prompt
    if ($null -eq $v) { return $null }
    return $v.Trim()
}

# 循环读取 Y/N 确认; 输入流结束 (EOF) 时返回 "N" 以防误操作
function Read-YesNo([string]$prompt, [string]$default = "Y") {
    while ($true) {
        $v = Read-Input "$prompt (Y/N) [默认: $default]"
        if ($null -eq $v) { return "N" }
        if ([string]::IsNullOrWhiteSpace($v)) { $v = $default }
        $v = $v.Substring(0, 1).ToUpper()
        if ($v -eq "Y" -or $v -eq "N") { return $v }
        Write-Host "请输入 Y 或 N。" -ForegroundColor Red
    }
}

function Test-IsAdmin {
    return ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# 广播环境变量变更 (WM_SETTINGCHANGE), 让新开终端立即识别, 无需注销/重启
function Invoke-EnvBroadcast {
    try {
        if (-not ('Win32.Win32Broadcast' -as [type])) {
            $sig = '[DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Auto)] public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, UIntPtr wParam, string lParam, uint fuFlags, uint uTimeout, out UIntPtr lpdwResult);'
            Add-Type -MemberDefinition $sig -Name "Win32Broadcast" -Namespace "Win32" | Out-Null
        }
        $broadcast = 'Win32.Win32Broadcast' -as [type]
        [UIntPtr]$result = [UIntPtr]::Zero
        $null = $broadcast::SendMessageTimeout([IntPtr]0xffff, 0x001A, [UIntPtr]::Zero, "Environment", 2, 5000, [ref]$result)
        Write-Host "[成功] 已广播环境变量变更, 新开的终端即刻生效 (已开着的终端需重开)。" -ForegroundColor Green
    } catch {
        Write-Host "[提示] 环境变量变更广播失败 (不影响写入), 重新打开终端即可生效。" -ForegroundColor DarkYellow
    }
}

# 获取单个资源压缩包: 本地已有同名文件(>1MB)则直接复用不重复下载,
# 否则按 直连/镜像 依次尝试下载。成功返回本地路径, 失败返回 $null
function Invoke-AssetDownload([string]$assetName, [string]$assetUrl) {
    $pa = $script:CurlProxyArgs   # 按次传入代理 (-x), 不依赖/不改写环境变量
    if (Test-Path $assetName) {
        $localItem = Get-Item $assetName -ErrorAction SilentlyContinue
        if ($localItem -and $localItem.Length -gt 1MB) {
            $localPath = (Resolve-Path $assetName).Path
            Write-Host "发现本地已有同名压缩包, 跳过下载: $localPath" -ForegroundColor Green
            return $localPath
        }
        # 本地文件过小 (下载残留/损坏), 删除后重新下载
        Remove-Item $assetName -Force -ErrorAction SilentlyContinue
    }

    # curl.exe 前置检查: Windows 10 1803+ / Server 2019+ 系统自带, 更早版本系统请升级后再使用
    if (-not (Get-Command curl.exe -ErrorAction SilentlyContinue)) {
        Write-Host "[错误] 未找到 curl.exe, 无法下载。" -ForegroundColor Red
        Write-Host "       本工具要求 Windows 10 (1803+) / Windows 11 / Server 2019 及以上系统 (自带 curl)。" -ForegroundColor Red
        return $null
    }

    foreach ($mirror in $DownloadMirrors) {
        $tryUrl = "$mirror$assetUrl"
        if ($mirror) { Write-Host "正在通过加速镜像下载: $mirror" -ForegroundColor Cyan }
        else         { Write-Host "正在通过 GitHub 直连下载..." -ForegroundColor Cyan }

        & curl.exe @pa -f -L --retry 3 --retry-delay 2 --connect-timeout 20 --ssl-no-revoke -o "$assetName" "$tryUrl"
        if ($LASTEXITCODE -eq 0 -and (Test-Path $assetName) -and ((Get-Item $assetName).Length -gt 1MB)) {
            $okPath = (Resolve-Path $assetName).Path
            Write-Host "下载完成: $okPath" -ForegroundColor Green
            return $okPath
        }
        Write-Host "该线路下载失败, 尝试下一线路..." -ForegroundColor Yellow
        if (Test-Path $assetName) { Remove-Item $assetName -Force -ErrorAction SilentlyContinue }
    }
    return $null
}

# ======================= 注册表扫描 =======================

# 扫描注册表 (HKLM / HKLM 32位视图 / HKCU) 中已注册的 Python (PEP 514 PythonCore)
function Get-RegisteredPythons {
    $result = @()
    $hives = @(
        @{ Root = "HKLM:\SOFTWARE\Python\PythonCore";             Label = "HKLM" },
        @{ Root = "HKLM:\SOFTWARE\WOW6432Node\Python\PythonCore"; Label = "HKLM(32)" },
        @{ Root = "HKCU:\Software\Python\PythonCore";             Label = "HKCU" }
    )
    foreach ($h in $hives) {
        if (-not (Test-Path $h.Root)) { continue }
        foreach ($tagKey in @(Get-ChildItem -Path $h.Root -ErrorAction SilentlyContinue)) {
            $p     = Get-ItemProperty -Path $tagKey.PSPath -ErrorAction SilentlyContinue
            $ipKey = Join-Path $tagKey.PSPath "InstallPath"
            $installPath = ""
            if (Test-Path $ipKey) {
                $installPath = ([string]((Get-Item -Path $ipKey).GetValue("")))
                if ($installPath -match '[\r\n"]') {
                    # 清洗历史残缺值: 形如 "路径" /f 或含换行的损坏注册, 取引号内/首个路径段
                    $installPath = (($installPath -split '\r?\n')[0] -split '"\s+')[0].Trim().Trim('"').Trim()
                }
                $installPath = $installPath.TrimEnd("\")
            }
            $result += [PSCustomObject]@{
                Hive        = $h.Label
                Tag         = $tagKey.PSChildName
                DisplayName = [string]$p.DisplayName
                Version     = [string]$p.Version
                SysVersion  = [string]$p.SysVersion
                InstallPath = $installPath
                KeyPath     = $tagKey.PSPath
            }
        }
    }
    return ,$result
}

# 按 "3.12" (tag / SysVersion) 或 "3.12.16" (完整版本号) 匹配已注册 Python
function Get-MatchedRegistrations([string]$inputVer) {
    # 注意: 必须先赋值再过滤。直接写 Get-RegisteredPythons | Where-Object 会让
    # 整个数组作为单个 $_ 进入管道, 成员枚举导致所有注册都被错误匹配
    $esc        = [regex]::Escape($inputVer)
    $registered = Get-RegisteredPythons
    return @($registered | Where-Object {
        ($_.Tag -eq $inputVer) -or
        ($_.Version -eq $inputVer) -or
        ($_.SysVersion -eq $inputVer) -or
        ($inputVer -match '^[0-9]+\.[0-9]+$' -and $_.Tag -match "^${esc}(\.|-|$)")
    })
}

# 判断 PATH 条目是否位于 root 之下 (root 本身 / root\Scripts / root 的子目录段, 大小写不敏感)
function Test-PathUnder([string]$entry, [string]$root) {
    $e = $entry.TrimEnd("\"); $r = $root.TrimEnd("\")
    if (-not $r) { return $false }
    return ($e -ieq $r -or $e -match ("^" + [regex]::Escape($r) + "(\\.+)?$"))
}

# 展示已注册 Python 列表与 PATH 中的 Python 相关条目 (功能 3 / 清理前预览)
function Show-RegisteredPythons {
    $registered = Get-RegisteredPythons
    if ($registered.Count -eq 0) {
        Write-Host "注册表中未发现任何 PythonCore 注册信息 (HKLM/HKCU 均无)。" -ForegroundColor Yellow
    } else {
        Write-Host "注册表中的 Python (PEP 514 PythonCore, 共 $($registered.Count) 个):" -ForegroundColor White
        foreach ($r in $registered) {
            $ver = if ($r.Version) { $r.Version } else { "(版本未知)" }
            $ip  = if ($r.InstallPath) { $r.InstallPath } else { "(InstallPath 缺失, 疑似残留残键)" }
            Write-Host ("  [{0,-7}] {1,-8} 版本 {2,-12} 安装目录: {3}" -f $r.Hive, $r.Tag, $ver, $ip)
        }
    }

    Write-Host ""
    Write-Host "PATH 中的 Python 相关条目:" -ForegroundColor White
    $foundAny = $false
    foreach ($target in @([EnvironmentVariableTarget]::Machine, [EnvironmentVariableTarget]::User)) {
        $raw = [Environment]::GetEnvironmentVariable("Path", $target)
        if (-not $raw) { continue }
        foreach ($e in @($raw -split ";")) {
            if ($e -and $e -match "(?i)python") {
                Write-Host ("  [{0}] {1}" -f $target, $e)
                $foundAny = $true
            }
        }
    }
    if (-not $foundAny) { Write-Host "  (无)" }
}

# ====== 下载代理解析 (局域网代理优先 -> 系统代理 -> 直连) ======

# 探测局域网代理: 逐个 TCP 连通性测试, 返回第一个可用地址 (无则 $null)
function Get-AvailableProxy {
    foreach ($proxy in $GlobalProxyUrls) {
        $tcpClient = $null
        try {
            $uri = [Uri]$proxy
            $tcpClient = [System.Net.Sockets.TcpClient]::new()
            $connectTask = $tcpClient.ConnectAsync($uri.Host, $uri.Port)
            if ($connectTask.Wait($ProxyProbeTimeoutMs) -and $tcpClient.Connected) {
                return $proxy
            }
        } catch {
        } finally {
            if ($null -ne $tcpClient) {
                try { $tcpClient.Close() } catch { }
                try { $tcpClient.Dispose() } catch { }
            }
        }
    }
    return $null
}

# 每次进入在线流程前调用: 解析下载代理。结果按次传给 curl (-x) / Invoke-RestMethod (-Proxy),
# 不改写 http_proxy/https_proxy 环境变量, 也不改动系统代理配置 (局域网代理只是"拿来用", 不是"替换")
function Set-DownloadProxy {
    $script:ActiveProxy   = ""
    $script:CurlProxyArgs = @()
    # 1. 用户预设的代理环境变量: 直接沿用 (优先级最高, 不做任何改动)
    #    (Windows 环境变量名不区分大小写, $env:http_proxy 已涵盖 HTTP_PROXY/HTTPS_PROXY)
    if ($env:http_proxy -or $env:https_proxy) {
        $srcVar = if ($env:http_proxy) { "http_proxy" } else { "https_proxy" }
        $script:ActiveProxy   = if ($env:http_proxy) { $env:http_proxy } else { $env:https_proxy }
        $script:CurlProxyArgs = @("-x", $script:ActiveProxy)
        Write-Host "使用预设代理环境变量 ($srcVar): $script:ActiveProxy (不改动任何配置)" -ForegroundColor DarkGray
        return
    }
    # 2. 局域网代理探测: 连通即用于本次下载
    $lanProxy = Get-AvailableProxy
    if ($lanProxy) {
        $script:ActiveProxy   = $lanProxy
        $script:CurlProxyArgs = @("-x", $lanProxy)
        Write-Host "已启用局域网代理加速: $lanProxy (仅用于本次下载, 不改动系统代理配置)" -ForegroundColor Green
        return
    }
    Write-Host "未发现可用的局域网代理, 尝试系统代理..." -ForegroundColor DarkGray
    # 3. 系统代理 (WinINET): 读取后同样按次使用, 不写回任何配置
    $regProxy = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction SilentlyContinue
    if ($regProxy.ProxyEnable -eq 1 -and $regProxy.ProxyServer) {
        $rawProxy = ($regProxy.ProxyServer -split ';')[0]
        $sysProxy = if ($rawProxy -match '=') { ($rawProxy -split '=')[1] } else { $rawProxy }
        if ($sysProxy -notmatch '^https?://') { $sysProxy = "http://$sysProxy" }
        $script:ActiveProxy   = $sysProxy
        $script:CurlProxyArgs = @("-x", $sysProxy)
        Write-Host "已检测到系统代理并按次应用: $sysProxy (不改动其配置)" -ForegroundColor Green
    } else {
        Write-Host "未启用任何代理, 将使用直连/TUN 模式。" -ForegroundColor Yellow
    }
}

# ====== 上游构建发现 (零 API 优先, 参考 PyManager.sh 统一策略) ======

# 获取指定 Release tag 的 SHA256SUMS 清单 (%TEMP%\PyVersions_sums 缓存复用, 仅几十 KB); 失败返回 $null
function Get-SumsFile([string]$tag) {
    $pa = $script:CurlProxyArgs
    $sumsDir = Join-Path $env:TEMP "PyVersions_sums"
    if (-not (Test-Path $sumsDir)) {
        New-Item -ItemType Directory -Path $sumsDir -Force -ErrorAction SilentlyContinue | Out-Null
    }
    $cached = Join-Path $sumsDir "SHA256SUMS-$tag"
    if (Test-Path $cached) { return $cached }
    $sumsUrl = "https://github.com/astral-sh/python-build-standalone/releases/download/$tag/SHA256SUMS"
    foreach ($mirror in $DownloadMirrors) {
        $tmp = "$cached.part"
        & curl.exe @pa -fsSL --retry 2 --connect-timeout 12 "${mirror}${sumsUrl}" -o "$tmp" 2>$null
        if ($LASTEXITCODE -eq 0 -and (Test-Path $tmp) -and (Get-Item $tmp).Length -gt 0) {
            Move-Item -Path $tmp -Destination $cached -Force
            return $cached
        }
        Remove-Item $tmp -Force -ErrorAction SilentlyContinue
    }
    return $null
}

# 轻量上游发现 (零 API, 不受限流影响):
# releases/latest 302 重定向取最新 tag + releases.atom 取次新 tag -> SHA256SUMS 文件名精确匹配。
# 失败细节写入 $script:NetworkErrors / $script:AnyRepoOk / $script:SampleNames 供报错展示。
function Get-UpstreamCandidatesLight([string]$inputVer) {
    $script:SampleNames = @(); $script:NetworkErrors = @(); $script:AnyRepoOk = $false
    $ownerRepo = "astral-sh/python-build-standalone"
    $tags      = @()
    $pa = $script:CurlProxyArgs   # 按次传入代理 (-x), 不依赖/不改写环境变量

    # 1) releases/latest 302 重定向取最新 tag
    $headOut = (& curl.exe @pa -sI --connect-timeout 10 "https://github.com/$ownerRepo/releases/latest" 2>$null | Out-String)
    if ($headOut -match 'location:\s*\S*?tag/([0-9]{8})') { $tags += $Matches[1] }

    # 2) releases.atom 取最近 3 个 tag (多线路, 兼作次新构建回退来源)
    foreach ($mirror in $DownloadMirrors) {
        $atom = (& curl.exe @pa -fsSL --connect-timeout 10 "${mirror}https://github.com/$ownerRepo/releases.atom" 2>$null | Out-String)
        if ($atom) {
            $atomTags = @([regex]::Matches($atom, 'releases/tag/([0-9]{8})') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
            foreach ($t in $atomTags) {
                if ($tags -inotcontains $t) { $tags += $t }
                if ($tags.Count -ge 3) { break }
            }
            if ($tags.Count -ge 2) { break }
        }
    }
    if ($tags.Count -eq 0) {
        $script:NetworkErrors += "轻量发现: 未能获取任何 Release 标签 (网络不通或镜像不可用)"
        return @()
    }
    $script:AnyRepoOk = $true

    # 3) 逐 tag 检索 SHA256SUMS, 按文件名精确匹配 (大版本匹配 x.y.* / 精确版本锁定)
    $escapedVer = [regex]::Escape($inputVer)
    $escapedArch = [regex]::Escape($TargetArch)
    if ($inputVer -match '^[0-9]+\.[0-9]+$') {
        $pat = "^c?python-${escapedVer}\.[0-9]+\+"
    } else {
        $pat = "^c?python-${escapedVer}\+"
    }
    $candidates = @()
    foreach ($t in $tags) {
        $sumsFile = Get-SumsFile $t
        if (-not $sumsFile) { continue }
        foreach ($line in @(Get-Content $sumsFile -ErrorAction SilentlyContinue)) {
            # SHA256SUMS 行格式: <sha256><空白><空格或*>文件名
            if ($line -match '^([0-9a-fA-F]{64})\s+\*?(.+)$') {
                $fname = $Matches[2].Trim()
                if ($fname -notmatch ($pat + $t + "-" + $escapedArch + "$")) { continue }
                if ($fname -notmatch '^c?python-([0-9]+\.[0-9]+\.[0-9]+)\+') { continue }
                $candidates += [PSCustomObject]@{
                    Name      = $fname
                    Url       = "https://github.com/$ownerRepo/releases/download/$t/$fname"
                    PyVer     = [version]$Matches[1]
                    BuildDate = [int64]($t + "000000")
                    Tag       = $t
                    Repo      = $ownerRepo
                }
            }
        }
        if ($candidates.Count -ge 2) { break }   # 最新 tag 已命中, 无需更多
    }
    return @($candidates |
        Sort-Object -Property @{ Expression = "PyVer"; Descending = $true }, @{ Expression = "BuildDate"; Descending = $true })
}

# GitHub API 发现 (回退线路: 轻量发现无结果时使用, 覆盖 atom 时效外的历史版本)
# 失败细节写入 $script:NetworkErrors / $script:AnyRepoOk / $script:SampleNames
function Get-UpstreamCandidatesViaApi([string]$inputVer) {
    $script:SampleNames = @(); $script:NetworkErrors = @(); $script:AnyRepoOk = $false
    $escapedVer  = [regex]::Escape($inputVer)
    $escapedArch = [regex]::Escape($TargetArch)
    # 版本号后必须紧跟 + 或 -, 以排除 3.16.0a1 / 3.14.0rc1 等预发布版
    if ($inputVer -match '^[0-9]+\.[0-9]+$') {
        $namePattern = "^c?python-${escapedVer}\.[0-9]+[\+\-].*${escapedArch}$"
    } else {
        $namePattern = "^c?python-${escapedVer}[\+\-].*${escapedArch}$"
    }

    $candidates = @()
    $headers = @{
        "User-Agent" = "Mozilla/5.0 (Windows NT 10.0; Win64; x64)"
        "Accept"     = "application/vnd.github+json"
    }

    foreach ($slug in $RepoSlugs) {
        Write-Host "正在查询仓库: $slug ..." -ForegroundColor Cyan
        $apiBase    = "https://api.github.com/repos/$slug/releases"
        $repoFailed = $false

        for ($page = 1; $page -le 3; $page++) {
            $uri      = "${apiBase}?per_page=15&page=$page"
            $releases = $null
            $lastErr  = $null

            # 每次请求自动重试 3 次, 应对网络波动 / 网关超时
            for ($attempt = 1; $attempt -le 3; $attempt++) {
                try {
                    $irmArgs = @{ Uri = $uri; Headers = $headers; TimeoutSec = 40 }
                    if ($script:ActiveProxy) { $irmArgs["Proxy"] = $script:ActiveProxy }   # 按次传入代理, .NET 管线同样生效
                    $releases = Invoke-RestMethod @irmArgs
                    $lastErr  = $null
                    break
                } catch {
                    $lastErr = $_.Exception.Message
                    if ($attempt -lt 3) {
                        Write-Host "  查询失败 (第 $attempt/3 次): $lastErr" -ForegroundColor DarkYellow
                        Write-Host "  3 秒后自动重试..." -ForegroundColor DarkYellow
                        Start-Sleep -Seconds 3
                    }
                }
            }

            if ($null -ne $releases) {
                foreach ($rel in @($releases)) {
                    if ($rel.draft) { continue }
                    $relDate = [int64]0
                    try {
                        $relDate = [int64]([DateTimeOffset]::Parse($rel.published_at, [Globalization.CultureInfo]::InvariantCulture).UtcDateTime.ToString("yyyyMMddHHmmss"))
                    } catch {}

                    foreach ($asset in @($rel.assets)) {
                        if ($script:SampleNames.Count -lt 3 -and $asset.name -like "*.tar.gz") { $script:SampleNames += $asset.name }
                        if ($asset.name -notmatch $namePattern) { continue }

                        $pyVerStr = $null
                        if ($asset.name -match "^c?python-([0-9]+\.[0-9]+\.[0-9]+)[\+\-]") { $pyVerStr = $Matches[1] }
                        if (-not $pyVerStr) { continue }

                        $buildDate = $relDate
                        if ($asset.name -match "[\+\-]([0-9]{8})[\+\-]") { $buildDate = [int64]($Matches[1] + "000000") }

                        $candidates += [PSCustomObject]@{
                            Name      = $asset.name
                            Url       = $asset.browser_download_url
                            PyVer     = [version]$pyVerStr
                            BuildDate = $buildDate
                            Tag       = $rel.tag_name
                            Repo      = $slug
                        }
                    }
                }
            } elseif ($lastErr) {
                # 该仓库查询彻底失败 (已重试), 记录错误详情
                $repoFailed = $true
                break
            } else {
                # 分页已取完
                break
            }

            if ($candidates.Count -gt 0) { break }
        }

        if ($repoFailed) {
            $script:NetworkErrors += "${slug}: $lastErr"
            Write-Host "仓库 $slug 查询失败。" -ForegroundColor Yellow
        } else {
            $script:AnyRepoOk = $true
        }
        if ($candidates.Count -gt 0) { break }
    }
    return $candidates
}

# ====== 完整性校验与缓存治理 ======

# SHA256 完整性校验: SHA256SUMS 有对应清单项时强制校验; 清单不可得时放行 (部署自检仍会兜底)。
# 返回 $true = 通过 (或无法校验); $false = 校验失败 (坏包已删除, 调用方可回退下一候选)
function Test-ArchiveSha256([string]$archiveFilePath, [object]$cand) {
    $sumsFile = Get-SumsFile $cand.Tag
    if (-not $sumsFile) {
        Write-Host "[提示] 未能获取 SHA256SUMS, 跳过完整性校验 (部署自检仍会执行)。" -ForegroundColor DarkYellow
        return $true
    }
    $expected = $null
    foreach ($line in @(Get-Content $sumsFile -ErrorAction SilentlyContinue)) {
        if ($line -match '^([0-9a-fA-F]{64})\s+\*?(.+)$') {
            if ($Matches[2].Trim() -eq $cand.Name) { $expected = $Matches[1].ToLower(); break }
        }
    }
    if (-not $expected) { return $true }   # 清单中无此项, 放行
    $actual = (Get-FileHash -Path $archiveFilePath -Algorithm SHA256).Hash.ToLower()
    if ($actual -ne $expected) {
        Write-Host "[警告] SHA256 校验失败: $($cand.Name)" -ForegroundColor Red
        Write-Host "  期望: $expected" -ForegroundColor Red
        Write-Host "  实际: $actual" -ForegroundColor Red
        Remove-Item $archiveFilePath -Force -ErrorAction SilentlyContinue
        return $false
    }
    Write-Host "SHA256 校验通过" -ForegroundColor Green
    return $true
}

# 缓存治理: 部署成功后清理同精确版本的旧日期缓存包 (仅保留本次使用的最新包)
function Remove-StaleCaches([string]$pyFullVer, [string]$keepName) {
    $filter = "cpython-$pyFullVer+*-$TargetArch"
    Get-ChildItem -Path $PSScriptRoot -Filter $filter -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -ne $keepName } |
        ForEach-Object {
            Write-Host "清理同版本旧日期缓存: $($_.Name)" -ForegroundColor DarkYellow
            Remove-Item -Path $_.FullName -Force -ErrorAction SilentlyContinue
        }
}

# 启动清理: 同版本+架构存在多个构建日期的离线包时仅保留最新, 旧日期包直接删除
# (仅处理 cpython-<版本>+<日期>-<架构>-pc-windows-msvc-install_only.tar.gz 严格命名的文件, 其余一律不动)
function Remove-DuplicateArchives {
    $byKey = @{}
    foreach ($f in @(Get-ChildItem -Path $PSScriptRoot -Filter "cpython-*-pc-windows-msvc-install_only.tar.gz" -File -ErrorAction SilentlyContinue)) {
        if ($f.Name -notmatch '^cpython-([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]{8})-(x86_64|aarch64|i686)-pc-windows-msvc') { continue }
        $key = "$($Matches[1])|$($Matches[3])"
        if (-not $byKey.ContainsKey($key)) { $byKey[$key] = @() }
        $byKey[$key] += [PSCustomObject]@{ Name = $f.Name; Path = $f.FullName; Date = $Matches[2] }
    }
    foreach ($group in @($byKey.Values)) {
        $sorted = @($group | Sort-Object Date -Descending)
        for ($i = 1; $i -lt $sorted.Count; $i++) {
            Write-Host "启动清理: 删除同版本旧日期离线包 $($sorted[$i].Name)" -ForegroundColor DarkYellow
            Remove-Item -Path $sorted[$i].Path -Force -ErrorAction SilentlyContinue
        }
    }
}

# ============ 功能 1 内部: 在线部署执行体 (供统一部署流程调用) ============

# 在线部署执行体: 代理检测 -> 选版本 -> 查询 GitHub -> 下载/缓存 -> 部署。
# 返回 $true = 版本已部署 (或保留现有安装); $false = 未完成部署 (统一部署流程可据此降级本地)
function Invoke-InstallFlow([string]$presetVersion = "") {
    # ---------- 1. 下载代理解析 (局域网代理优先 -> 系统代理 -> 直连) ----------
    Write-Banner "1. 正在解析下载代理..."
    Set-DownloadProxy
    Write-Host ""

    # ---------- 2. 选择 Python 版本 ----------
    Write-Banner "2. 选择 Python 版本"
    Write-Host "提示:"
    Write-Host "  - 输入 大版本.小版本 (如 3.12)   -> 自动选择 3.12.x 中补丁号最高、构建日期最新的包"
    Write-Host "  - 输入 完整版本号 (如 3.12.13)  -> 下载 3.12.13 中构建日期最新的包"
    Write-Host "  - 直接回车                     -> 默认使用 $DefaultVersion"
    Write-Host ""

    $inputVer = $null
    # 支持从其他流程 (如离线部署失败转在线) 预置版本号, 跳过手动输入
    if ($presetVersion -match '^[0-9]+\.[0-9]+(\.[0-9]+)?$') {
        $inputVer = $presetVersion
        Write-Host "使用指定版本: $inputVer" -ForegroundColor Cyan
    }
    while ($null -eq $inputVer) {
        $inputVer = Read-Input "请输入 Python 版本 [默认: $DefaultVersion]"
        if ($null -eq $inputVer) {
            Write-Host "输入已结束, 返回主菜单。" -ForegroundColor Yellow
            return $false
        }
        if ([string]::IsNullOrWhiteSpace($inputVer)) { $inputVer = $DefaultVersion }
        if ($inputVer -match '^[0-9]+\.[0-9]+(\.[0-9]+)?$') { break }
        Write-Host "版本号格式无效: [$inputVer], 请输入类似 3.12 或 3.12.13 的格式。" -ForegroundColor Red
        $inputVer = $null
    }
    Write-Host ""

    # ---------- 3. 查询上游构建 (零 API 优先, GitHub API 回退) ----------
    Write-Banner "3. 正在查询上游构建 [$inputVer] ..."

    $candidates = @(Get-UpstreamCandidatesLight $inputVer)
    if ($candidates.Count -gt 0) {
        Write-Host "轻量发现命中 $($candidates.Count) 个候选构建 (零 API, 不受限流影响)。" -ForegroundColor Green
    } else {
        Write-Host "轻量发现无结果, 回退 GitHub API 查询..." -ForegroundColor Yellow
        $candidates = @(Get-UpstreamCandidatesViaApi $inputVer)
    }

    $bestMatch = $candidates |
        Sort-Object -Property @{ Expression = "PyVer"; Descending = $true }, @{ Expression = "BuildDate"; Descending = $true } |
        Select-Object -First 1

    if (-not $bestMatch) {
        Write-Host ""
        if (-not $script:AnyRepoOk) {
            Write-Host "[错误] 上游检索失败 (轻量 + API 均未成功):" -ForegroundColor Red
            $script:NetworkErrors | ForEach-Object { Write-Host "  - $_" -ForegroundColor Red }
            Write-Host "可能原因: 网络不稳定 / 代理未生效。" -ForegroundColor Yellow
        } else {
            Write-Host "[错误] 仓库中未找到匹配 [$inputVer] 且后缀为 [$TargetArch] 的资源。" -ForegroundColor Red
            if ($script:SampleNames.Count -gt 0) {
                Write-Host "源中部分 .tar.gz 资源名示例:" -ForegroundColor Yellow
                $script:SampleNames | ForEach-Object { Write-Host "  - $_" -ForegroundColor Yellow }
            } else {
                Write-Host "未获取到任何 .tar.gz 资源, 请检查网络后重试。" -ForegroundColor Yellow
            }
        }
        return $false
    }

    Write-Host ""
    Write-Host "匹配成功!" -ForegroundColor Green
    Write-Host "来源仓库    : $($bestMatch.Repo)"
    Write-Host "Release 标签: $($bestMatch.Tag)"
    Write-Host "目标文件    : $($bestMatch.Name)"
    Write-Host ""

    # ---------- 4. 获取压缩包 (本地已有则复用) ----------
    Write-Banner "4. 获取压缩包 (本地已有则跳过下载)"

    $archiveFilePath = Invoke-AssetDownload $bestMatch.Name $bestMatch.Url
    if (-not $archiveFilePath) {
        # 首选构建获取失败不再直接中止, 交由候选队列尝试次新构建
        Write-Host "[警告] 首选构建获取失败, 将尝试次新候选构建..." -ForegroundColor Yellow
    }
    Write-Host ""

    # ---------- 5. 部署 (SHA256 校验 + 解压自检, 缺陷构建自动回退) ----------
    Write-Banner "5. 部署 Python"
    Write-Host "将安装: $($bestMatch.Name)"

    # 安装目录: 默认 D:\Python\python<tag> (如 python3.12), 支持多版本共存, 可自定义
    $pyTagInput = $inputVer
    if ($inputVer -match '^([0-9]+\.[0-9]+)') { $pyTagInput = $Matches[1] }

    $sel = Get-InstallDestDir $pyTagInput
    if ($null -eq $sel) { return $false }
    if ($sel.Skip) {
        if ($sel.Repair) {
            Write-Host "注册表与 PATH 修复流程已执行, 跳过部署。压缩包保留在: $archiveFilePath" -ForegroundColor Green
        } else {
            Write-Host "已保留现有安装, 跳过部署。压缩包保留在: $archiveFilePath" -ForegroundColor Yellow
        }
        return $true
    }
    $destDir = $sel.Dir

    # 候选构建队列: 最优匹配在前, 最多尝试 3 个构建 (应对个别构建自检不通过)
    $deployQueue = @($bestMatch) + @($candidates | Where-Object { $_.Name -ne $bestMatch.Name } | Select-Object -First 2)

    $installedName = $null
    foreach ($cand in $deployQueue) {
        if ($cand.Name -ne $bestMatch.Name) {
            Write-Host ""
            Write-Host "自动回退, 尝试次新构建: $($cand.Name)" -ForegroundColor Cyan
            if (Test-Path $archiveFilePath) { Remove-Item $archiveFilePath -Force -ErrorAction SilentlyContinue }
            $archiveFilePath = Invoke-AssetDownload $cand.Name $cand.Url
            if (-not $archiveFilePath) {
                Write-Host "[警告] 回退构建获取失败, 尝试下一个..." -ForegroundColor Yellow
                continue
            }
        }
        if ($null -eq $archiveFilePath) { continue }
        # SHA256 完整性校验 (坏包自动删除, 回退下一候选)
        if (-not (Test-ArchiveSha256 $archiveFilePath $cand)) { continue }
        if (Invoke-DeployPipeline $archiveFilePath $destDir) { $installedName = $cand.Name; break }
    }

    if (-not $installedName) {
        Write-Host "[错误] 所有候选构建均部署失败 (下载失败或自检未通过), 请稍后重试。" -ForegroundColor Red
        return $false
    }
    if ($installedName -ne $bestMatch.Name) {
        Write-Host "[提示] 最新构建 $($bestMatch.Name) 未通过自检, 已自动回退安装: $($installedName)" -ForegroundColor Yellow
    }
    # 缓存治理: 清理同版本旧日期缓存包, 仅保留本次使用的最新包
    if ($installedName -match '^c?python-([0-9]+\.[0-9]+\.[0-9]+)\+') {
        Remove-StaleCaches $Matches[1] $installedName
    }
    Write-Host ""
    return $true
}

# 注册表信息与 PATH 导入 (PEP 514 PythonCore + .py/.pyc/.pyw 文件关联 + PATH 去重置前)。
# 供部署管线第 7 步与「目标目录已存在 -> [R] 修复」共用: 重装系统后注册表与 PATH 清空,
# 安装目录 (如 D:\Python\python3.12) 文件仍在时选 [R] 即可免重新解压, 直接恢复注册信息。
# 返回 "Y" = 已导入; "N" = 跳过 (用户拒绝或版本号无法识别)
function Invoke-RegisterImport([string]$destDir, [string]$pyFullVer, [string]$pyTag) {
    $targetPythonExe = Join-Path $destDir "python.exe"
    $scriptsDir      = Join-Path $destDir "Scripts"

    $IsAdmin = Test-IsAdmin
    if ($IsAdmin) {
        Write-Host "当前权限: 管理员 -> 将写入系统级注册表 (HKLM/HKCR) 与系统 PATH" -ForegroundColor Cyan
    } else {
        Write-Host "当前权限: 普通用户 -> 将写入当前用户注册表 (HKCU, PEP 514 标准) 与用户 PATH" -ForegroundColor Cyan
    }

    $doRegister = Read-YesNo "是否自动导入注册表信息 (含 .py 文件关联) 并加入 PATH"

    if ($doRegister -eq "N") {
        Write-Host "已跳过注册表与 PATH 导入。" -ForegroundColor Yellow
    } elseif ([string]::IsNullOrWhiteSpace($pyTag)) {
        Write-Host "[警告] 无法获取 Python 版本号, 已跳过注册表与 PATH 导入。" -ForegroundColor Yellow
    } else {

        # ---- 7.1 写入 PythonCore 注册表 (PEP 514, 供 py 启动器/VS Code 等识别) ----
        # 仅写入有实际消费者的字段; 不写 PythonPath / Idle / InstalledFeatures 等无消费者的遗留项
        $regRoot = if ($IsAdmin) { "HKLM:\SOFTWARE\Python\PythonCore" } else { "HKCU:\Software\Python\PythonCore" }
        $tagKey  = "$regRoot\$pyTag"
        if (Test-Path $tagKey) { Remove-Item -Path $tagKey -Recurse -Force }   # 清理旧注册, 防止残留

        New-Item -Path $tagKey -Force | Out-Null
        Set-ItemProperty -Path $tagKey -Name "DisplayName"     -Value "Python $pyTag (64-bit)"
        Set-ItemProperty -Path $tagKey -Name "SupportUrl"      -Value "https://www.python.org/"
        Set-ItemProperty -Path $tagKey -Name "Version"         -Value $pyFullVer
        Set-ItemProperty -Path $tagKey -Name "SysVersion"      -Value $pyTag
        Set-ItemProperty -Path $tagKey -Name "SysArchitecture" -Value "64bit"

        $installPathKey = "$tagKey\InstallPath"
        New-Item -Path $installPathKey -Force | Out-Null
        Set-Item -Path $installPathKey -Value "$destDir\"
        Set-ItemProperty -Path $installPathKey -Name "ExecutablePath" -Value $targetPythonExe
        $pythonwExe = Join-Path $destDir "pythonw.exe"
        if (Test-Path $pythonwExe) {
            Set-ItemProperty -Path $installPathKey -Name "WindowedExecutablePath" -Value $pythonwExe
        }
        Write-Host "[成功] PythonCore 注册表已写入: $tagKey (版本 $pyFullVer)" -ForegroundColor Green

        # ---- 7.2 文件关联 (.py / .pyw / .pyc) ----
        $classRoot = if ($IsAdmin) { "Registry::HKEY_CLASSES_ROOT" } else { "HKCU:\Software\Classes" }
        $pyIco     = Join-Path $destDir "DLLs\py.ico"
        $pycIco    = Join-Path $destDir "DLLs\pyc.ico"

        # .py -> Python.File
        New-Item -Path "$classRoot\.py" -Force | Out-Null
        Set-Item -Path "$classRoot\.py" -Value "Python.File"
        Set-ItemProperty -Path "$classRoot\.py" -Name "Content Type" -Value "text/plain"

        if (Test-Path "$classRoot\Python.File") { Remove-Item -Path "$classRoot\Python.File" -Recurse -Force }
        New-Item -Path "$classRoot\Python.File" -Force | Out-Null
        Set-Item -Path "$classRoot\Python.File" -Value "Python File"
        if (Test-Path $pyIco) {
            New-Item -Path "$classRoot\Python.File\DefaultIcon" -Force | Out-Null
            Set-Item -Path "$classRoot\Python.File\DefaultIcon" -Value $pyIco
        }
        New-Item -Path "$classRoot\Python.File\shell\open\command" -Force | Out-Null
        Set-Item -Path "$classRoot\Python.File\shell\open\command" -Value "`"$targetPythonExe`" `"%1`" %*"
        New-Item -Path "$classRoot\Python.File\shellex\DropHandler" -Force | Out-Null
        Set-Item -Path "$classRoot\Python.File\shellex\DropHandler" -Value "{60254CA5-953B-11CF-8C96-00AA00B8708C}"

        # .pyc -> Python.CompiledFile
        New-Item -Path "$classRoot\.pyc" -Force | Out-Null
        Set-Item -Path "$classRoot\.pyc" -Value "Python.CompiledFile"
        if (Test-Path "$classRoot\Python.CompiledFile") { Remove-Item -Path "$classRoot\Python.CompiledFile" -Recurse -Force }
        New-Item -Path "$classRoot\Python.CompiledFile" -Force | Out-Null
        Set-Item -Path "$classRoot\Python.CompiledFile" -Value "Compiled Python File"
        if (Test-Path $pycIco) {
            New-Item -Path "$classRoot\Python.CompiledFile\DefaultIcon" -Force | Out-Null
            Set-Item -Path "$classRoot\Python.CompiledFile\DefaultIcon" -Value $pycIco
        }
        New-Item -Path "$classRoot\Python.CompiledFile\shell\open\command" -Force | Out-Null
        Set-Item -Path "$classRoot\Python.CompiledFile\shell\open\command" -Value "`"$targetPythonExe`" `"%1`" %*"
        New-Item -Path "$classRoot\Python.CompiledFile\shellex\DropHandler" -Force | Out-Null
        Set-Item -Path "$classRoot\Python.CompiledFile\shellex\DropHandler" -Value "{60254CA5-953B-11CF-8C96-00AA00B8708C}"

        # .pyw -> Python.NoConFile
        New-Item -Path "$classRoot\.pyw" -Force | Out-Null
        Set-Item -Path "$classRoot\.pyw" -Value "Python.NoConFile"
        Set-ItemProperty -Path "$classRoot\.pyw" -Name "Content Type" -Value "text/plain"
        if (Test-Path "$classRoot\Python.NoConFile") { Remove-Item -Path "$classRoot\Python.NoConFile" -Recurse -Force }
        New-Item -Path "$classRoot\Python.NoConFile" -Force | Out-Null
        Set-Item -Path "$classRoot\Python.NoConFile" -Value "Python File (no console)"
        if (Test-Path $pyIco) {
            New-Item -Path "$classRoot\Python.NoConFile\DefaultIcon" -Force | Out-Null
            Set-Item -Path "$classRoot\Python.NoConFile\DefaultIcon" -Value $pyIco
        }
        New-Item -Path "$classRoot\Python.NoConFile\shell\open\command" -Force | Out-Null
        Set-Item -Path "$classRoot\Python.NoConFile\shell\open\command" -Value "`"$pythonwExe`" `"%1`" %*"
        New-Item -Path "$classRoot\Python.NoConFile\shellex\DropHandler" -Force | Out-Null
        Set-Item -Path "$classRoot\Python.NoConFile\shellex\DropHandler" -Value "{60254CA5-953B-11CF-8C96-00AA00B8708C}"

        Write-Host "[成功] .py / .pyc / .pyw 文件关联已写入 ($classRoot)" -ForegroundColor Green

        # ---- 7.3 加入 PATH 环境变量 (去重后置前, 参考 @Python_Env 脚本逻辑) ----
        $envTarget = if ($IsAdmin) { [EnvironmentVariableTarget]::Machine } else { [EnvironmentVariableTarget]::User }
        $rawPath   = [Environment]::GetEnvironmentVariable("Path", $envTarget)
        if (-not $rawPath) { $rawPath = "" }
        $entries    = @($rawPath -split ";" | Where-Object { $_ -ne "" })
        $normalized = @($entries | ForEach-Object { $_.TrimEnd("\").ToLower() })
        $toAdd      = @()
        if ($normalized -notcontains $destDir.ToLower()) { $toAdd += $destDir }
        if ($normalized -notcontains $scriptsDir.ToLower())    { $toAdd += $scriptsDir }

        if ($toAdd.Count -gt 0) {
            $newPath = (@($toAdd) + @($entries)) -join ";"
            [Environment]::SetEnvironmentVariable("Path", $newPath, $envTarget)
            Write-Host "[成功] 已将以下路径写入 PATH ($envTarget): $($toAdd -join '; ')" -ForegroundColor Green
        } else {
            Write-Host "[跳过] PATH 中已存在该 Python 路径, 无需重复添加。" -ForegroundColor Yellow
        }

        Invoke-EnvBroadcast
    }
    return $doRegister
}

# ============== 部署共用: 安装目录交互 + 部署管线 (本地 / 在线统一使用) ===============

# 询问安装目录 (默认 D:\Python\python<tag>; 已存在时 O/K/N 交互)。
# 返回 @{ Dir = 安装目录; Skip = 是否保留现有跳过部署 }; 输入流结束 (EOF) 返回 $null
function Get-InstallDestDir([string]$pyTagInput) {
    $tagCompact  = $pyTagInput -replace '\.', ''     # 3.12 -> 312
    $defaultDest = Join-Path $ExtractParentDir "python$pyTagInput"
    # 备选目录: 本工具默认 + 官方 Python 安装器惯例路径 (All Users / 当前用户)
    $allUsersNote = "(官方惯例, All Users)"
    if (-not (Test-IsAdmin)) { $allUsersNote = "(官方惯例, All Users - 需管理员权限)" }
    $options = @(
        @{ Dir = $defaultDest;                                Note = "(本工具默认)" },
        @{ Dir = Join-Path $AllUsersRoot "Python$tagCompact"; Note = $allUsersNote },
        @{ Dir = Join-Path $UserRoot "Python$tagCompact";     Note = "(官方惯例, 当前用户)" }
    )
    while ($true) {
        Write-Host ""
        Write-Host "请选择安装目录 [直接回车 = 1]:" -ForegroundColor White
        for ($i = 0; $i -lt $options.Count; $i++) {
            Write-Host ("  [{0}] {1}  {2}" -f ($i + 1), $options[$i].Dir, $options[$i].Note) -ForegroundColor DarkGray
        }
        Write-Host "  或直接输入自定义路径" -ForegroundColor DarkGray
        $dirInput = Read-Input "请输入编号或路径"
        if ($null -eq $dirInput) { return $null }
        if ([string]::IsNullOrWhiteSpace($dirInput)) {
            $destDir = $defaultDest
        } elseif ($dirInput -match '^[0-9]+$' -and [int]$dirInput -ge 1 -and [int]$dirInput -le $options.Count) {
            $destDir = $options[[int]$dirInput - 1].Dir
        } elseif ([System.IO.Path]::IsPathRooted($dirInput)) {
            $destDir = $dirInput.TrimEnd("\")
        } else {
            $destDir = (Join-Path $ExtractParentDir $dirInput).TrimEnd("\")
        }
        # 目录合法性检查 (排除非法字符, 盘符冒号除外)
        $checkPart = $destDir -replace '^[A-Za-z]:', ''
        if ($checkPart.IndexOfAny([System.IO.Path]::GetInvalidPathChars()) -ge 0 -or $checkPart -match '[<>:"|?*]') {
            Write-Host "目录路径含非法字符: [$destDir], 请重新输入。" -ForegroundColor Red
            continue
        }

        # 目标位置可达性检查: 本地盘符必须已挂载 / UNC 共享前两级必须可达
        # (提前拦截, 避免解压自检全部通过后才在移动阶段失败)
        $checkRoot = $null
        if ($destDir -match '^([A-Za-z]:)')            { $checkRoot = $Matches[1] + "\" }
        elseif ($destDir -match '^\\\\[^\\]+\\[^\\]+') { $checkRoot = $Matches[0] }
        if ($checkRoot -and -not (Test-Path -LiteralPath $checkRoot)) {
            Write-Host "目标位置不可达 (磁盘不存在或共享不可用): $checkRoot, 请重新输入。" -ForegroundColor Red
            continue
        }

        # 拒绝盘根 / 裸盘符 / UNC 共享根作为安装目录 (覆盖模式会清空整个目标, 防灾难性误删)
        if ($destDir -match '^[A-Za-z]:$' -or $destDir -match '^\\\\[^\\]+\\[^\\]+$') {
            Write-Host "不能把安装目录设在根目录: [$destDir], 请指定一个子目录 (如 ${destDir}\Python\python$pyTagInput)。" -ForegroundColor Red
            continue
        }

        if (Test-Path $destDir) {
            Write-Host ""
            Write-Host "目标目录已存在: $destDir" -ForegroundColor Yellow
            Write-Host "  [O] 覆盖安装 (清理后全新安装, pip 已装的第三方包不保留)"
            Write-Host "  [R] 修复注册表与 PATH (不动现有文件, 重装系统后恢复注册/关联/PATH)"
            Write-Host "  [K] 保留现有安装, 跳过部署 [默认]"
            Write-Host "  [N] 更换安装目录"
            $act = Read-Input "请选择"
            if ($null -eq $act) { return $null }
            if ([string]::IsNullOrWhiteSpace($act)) { $act = "K" }
            $act = $act.Substring(0, 1).ToUpper()
            if ($act -eq "K") { return @{ Dir = $destDir; Skip = $true } }
            if ($act -eq "R") {
                # 修复模式 (v1.10.0 新增): 不解压不覆盖, 对现有目录重新执行
                # PythonCore 注册表 + .py/.pyc/.pyw 文件关联 + PATH 导入 (重装系统后恢复用)
                $repPyExe = Join-Path $destDir "python.exe"
                if (-not (Test-Path $repPyExe)) {
                    Write-Host "[错误] 该目录下未找到 python.exe: $repPyExe, 无法修复。" -ForegroundColor Red
                    continue   # 回到安装目录选择
                }
                $repFullVer = ""
                try { $repFullVer = (& $repPyExe -c "import sys; print('.'.join(map(str, sys.version_info[:3])))").Trim() } catch {}
                if ([string]::IsNullOrWhiteSpace($repFullVer)) {
                    try { $repFullVer = (& $repPyExe --version) -replace '^Python\s+', '' } catch { $repFullVer = "" }
                }
                $repTag = ""
                if ($repFullVer -match '^([0-9]+\.[0-9]+)') { $repTag = $Matches[1] }
                Write-Host ""
                Write-Banner "修复注册表与 PATH ($destDir)"
                $null = Invoke-RegisterImport $destDir $repFullVer $repTag
                Write-Host ""
                Write-Host "修复流程结束。" -ForegroundColor Green
                Read-Input "按回车键继续" | Out-Null
                return @{ Dir = $destDir; Skip = $true; Repair = $true }
            }
            if ($act -eq "N") { continue }   # 重新输入目录
            # O -> 清理后覆盖安装
        }
        return @{ Dir = $destDir; Skip = $false }
    }
}

# 部署管线 (本地 / 在线统一使用): 解压自检 -> 整体替换 -> pip 脚本 -> 注册表/PATH -> 完成汇总。
# 返回 $true = 部署成功; $false = 解压/自检失败 (已清理现场, 调用方可换下一个包重试)
function Invoke-DeployPipeline([string]$archiveFilePath, [string]$destDir) {
    # 临时文件自动清理: 先清掉历史遗留的临时解压目录 (上次运行异常中断时可能残留)
    Get-ChildItem -Path $ExtractParentDir -Filter ".py_deploy_*" -Directory -Force -ErrorAction SilentlyContinue |
        Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
    # 迁移清扫: v1.8.1 及之前 SHA256SUMS 清单缓存在脚本目录, 现统一存至 %TEMP%\PyVersions_sums
    Get-ChildItem -Path $PSScriptRoot -Filter "SHA256SUMS-*" -File -Force -ErrorAction SilentlyContinue |
        Remove-Item -Force -ErrorAction SilentlyContinue

    # 解压到临时目录 (不直接覆盖旧目录, 自检通过后再整体替换)
    $tempExtract = Join-Path $ExtractParentDir (".py_deploy_" + [guid]::NewGuid().ToString("N").Substring(0, 8))
    New-Item -ItemType Directory -Path $tempExtract -Force | Out-Null
    Write-Host "正在解压并自检构建 ..."

    try {
        if (Test-Path $TarExe) {
            # Windows 10/11 自带 tar.exe, 可直接解压 .tar.gz
            & $TarExe -xzf "$archiveFilePath" -C "$tempExtract"
            if ($LASTEXITCODE -ne 0) { throw "tar.exe 解压失败, 退出码 $LASTEXITCODE。" }
        } elseif (Test-Path $SevenZipExe) {
            & $SevenZipExe x "$archiveFilePath" "-o$tempExtract" -y | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "7-Zip 第一阶段 (.gz) 解压失败, 退出码 $LASTEXITCODE。" }
            $tarFile = Get-ChildItem -Path $tempExtract -Filter "*.tar" | Select-Object -First 1
            if (-not $tarFile) { throw "压缩包内未找到 .tar 文件。" }
            & $SevenZipExe x "$($tarFile.FullName)" "-o$tempExtract" -aoa | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "7-Zip 第二阶段 (.tar) 解压失败, 退出码 $LASTEXITCODE。" }
        } else {
            throw "未找到 tar.exe 和 7-Zip ($SevenZipExe), 无法解压。"
        }

        $tmpPyExe = Join-Path $tempExtract "python\python.exe"
        if (-not (Test-Path $tmpPyExe)) { throw "解压后未找到 python.exe。" }

        # 构建自检: 标准库 glob/pathlib 必须可导入, 且 sitecustomize 无报错
        # (20261110 构建曾在 pip 依赖的 pathlib -> glob 链路上存在缺陷)
        $prevEap = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            $healthOut  = (& $tmpPyExe -c "import glob, pathlib, pip; print('HEALTH_OK')" 2>&1 | Out-String)
            $healthCode = $LASTEXITCODE
        } finally {
            $ErrorActionPreference = $prevEap
        }

        if ($healthCode -ne 0 -or $healthOut -notmatch 'HEALTH_OK' -or $healthOut -match 'Error in sitecustomize' -or $healthOut -match 'ImportError') {
            throw "构建自检未通过 (标准库/pip 导入异常), 该构建可能存在缺陷。"
        }
        Write-Host "构建自检通过!" -ForegroundColor Green
    } catch {
        Write-Host "[警告] $($_.Exception.Message)" -ForegroundColor Yellow
        Remove-Item -Path $tempExtract -Recurse -Force -ErrorAction SilentlyContinue
        # 压缩包解压/自检失败: 删除本地文件 (可能是损坏的缓存包), 避免下次继续复用坏包
        if (Test-Path $archiveFilePath) { Remove-Item $archiveFilePath -Force -ErrorAction SilentlyContinue }
        return $false
    }

    # 自检通过: 停止占用旧目录的进程 -> 整体替换
    $targetPythonExe = Join-Path $destDir "python.exe"
    Get-Process -Name "python", "pythonw" -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -eq $targetPythonExe } |
        ForEach-Object {
            Write-Host "正在停止占用该目录的 Python 进程 (PID: $($_.Id))..." -ForegroundColor Yellow
            Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue
        }

    # 目标目录的父级链逐层创建 (New-Item -Force 递归补齐缺失层级;
    # Move-Item 本身不会创建缺失的父级目录, 不补齐会部署失败)
    $destParent = Split-Path -Path $destDir -Parent
    if ($destParent -and -not (Test-Path -LiteralPath $destParent)) {
        Write-Host "安装目录不存在, 正在逐层创建: $destParent ..."
        New-Item -ItemType Directory -Path $destParent -Force | Out-Null
    }

    if (Test-Path $destDir) {
        Write-Host "正在清理旧安装 (覆盖模式) ..."
        Remove-Item -Path $destDir -Recurse -Force
    } else {
        Write-Host "正在安装 ..."
    }
    Move-Item -Path (Join-Path $tempExtract "python") -Destination $destDir
    Remove-Item -Path $tempExtract -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host "部署完成: $destDir\" -ForegroundColor Green
    Write-Host ""

    # ---------- 5.5 安装父目录自定义图标 (desktop.ini) ----------
    # 仅当安装目录的上一级目录名为 Python 时触发 (如 D:\Python\python3.12 -> D:\Python):
    #   1. 图标数据解压为 <上级>\Python.ico
    #   2. 更新 <上级>\desktop.ini 的 IconResource 指向该图标 (相对路径 .\Python.ico)
    #      已有 desktop.ini 时只替换/追加 IconResource 行, 其余原有内容原样保留
    #   3. 设置属性让资源管理器真正显示目录图标:
    #      desktop.ini -> 隐藏+系统;  Python.ico -> 隐藏;  Python 目录 -> 追加系统属性
    # 图标来源: 仅脚本内嵌 Base64 ($EmbeddedPyIcoB64, 数据区在脚本末尾),
    # 不读取任何外置文件, 保证单文件分发时图标功能开箱即用
    $parentDir = Split-Path -Path $destDir -Parent
    if ($parentDir -and ((Split-Path -Path $parentDir -Leaf) -ieq "Python")) {
        try {
            $icoBytes = $null
            # 解码内嵌 Base64 为图标字节 (去除空白字符后转换)
            if (-not [string]::IsNullOrWhiteSpace($EmbeddedPyIcoB64)) {
                $icoBytes = [Convert]::FromBase64String(($EmbeddedPyIcoB64 -replace "\s", ""))
            }
            if ($icoBytes) {
                # 1) 图标文件 (覆盖模式: 卸载不清理父目录, 旧文件带隐藏/系统属性时
                #    WriteAllBytes 会"拒绝访问", 先剥离属性再写入, 保证每次部署都强制覆盖)
                $parentIcoPath = Join-Path $parentDir "Python.ico"
                $iniPath = Join-Path $parentDir "desktop.ini"
                foreach ($staleTarget in @($parentIcoPath, $iniPath)) {
                    if (Test-Path -LiteralPath $staleTarget) {
                        $staleItem = Get-Item -LiteralPath $staleTarget -Force
                        $staleItem.Attributes = [System.IO.FileAttributes]::Archive
                    }
                }
                [System.IO.File]::WriteAllBytes($parentIcoPath, $icoBytes)
                # 2) desktop.ini: 已存在则只更新 IconResource 行 (保留原有内容), 不存在则新建
                #    (Unicode 编码兼容含中文内容; CRLF 行尾; 相对路径随目录整体移动仍有效)
                $iniLine = "IconResource=.\Python.ico"
                $iniLines = @()
                if (Test-Path -LiteralPath $iniPath) {
                    $iniLines = @(Get-Content -LiteralPath $iniPath -Force -ErrorAction SilentlyContinue)
                }
                if ($iniLines.Count -gt 0 -and @($iniLines | Where-Object { "$_" -match '^\s*IconResource\s*=' }).Count -gt 0) {
                    # 已有 IconResource 行 -> 原位替换
                    $iniLines = @($iniLines | ForEach-Object { if ("$_" -match '^\s*IconResource\s*=') { $iniLine } else { $_ } })
                } elseif ($iniLines.Count -gt 0) {
                    # 无 IconResource 行 -> 追加到 [.ShellClassInfo] 节内 (节不存在则新建节)
                    $secIdx = -1
                    for ($i = 0; $i -lt $iniLines.Count; $i++) {
                        if ("$($iniLines[$i])".Trim() -eq "[.ShellClassInfo]") { $secIdx = $i; break }
                    }
                    if ($secIdx -ge 0) {
                        $before = @($iniLines[0..$secIdx])
                        $after  = @()
                        if ($secIdx -lt $iniLines.Count - 1) { $after = @($iniLines[($secIdx + 1)..($iniLines.Count - 1)]) }
                        $iniLines = @($before + $iniLine + $after)
                    } else {
                        $iniLines = @($iniLines + "[.ShellClassInfo]" + $iniLine)
                    }
                } else {
                    # 文件不存在 (或为空) -> 全新写入
                    $iniLines = @("[.ShellClassInfo]", $iniLine)
                }
                Set-Content -LiteralPath $iniPath -Value (($iniLines -join "`r`n") + "`r`n") -Encoding Unicode -Force
                # 3) 属性: desktop.ini 隐藏+系统, 图标隐藏, 目录追加系统属性 (desktop.ini 生效的前提)
                $iniItem = Get-Item -LiteralPath $iniPath -Force
                $iniItem.Attributes = $iniItem.Attributes -bor [System.IO.FileAttributes]::Hidden -bor [System.IO.FileAttributes]::System
                $icoItem = Get-Item -LiteralPath $parentIcoPath -Force
                $icoItem.Attributes = $icoItem.Attributes -bor [System.IO.FileAttributes]::Hidden
                $dirItem = Get-Item -LiteralPath $parentDir -Force
                $dirItem.Attributes = $dirItem.Attributes -bor [System.IO.FileAttributes]::System
                # 4) 通知资源管理器刷新该目录 (SHCNE_UPDATEDIR + SHCNF_PATHW)
                if (-not ('Win32.ShellNotify' -as [type])) {
                    $sigNotify = '[DllImport("shell32.dll")] public static extern void SHChangeNotify(uint wEventId, uint uFlags, string dwItem1, string dwItem2);'
                    Add-Type -MemberDefinition $sigNotify -Name "ShellNotify" -Namespace "Win32" | Out-Null
                }
                $notifyType = 'Win32.ShellNotify' -as [type]
                $notifyType::SHChangeNotify(0x08000000, 0x0005, $parentDir, $null)
                Write-Host "[成功] 父目录图标已配置: $parentDir (desktop.ini + Python.ico, 属性已设置)" -ForegroundColor Green
            }
        } catch {
            Write-Host "[警告] 父目录图标配置失败, 不影响 Python 本体: $($_.Exception.Message)" -ForegroundColor DarkYellow
        }
    }

    # 检测已安装的 Python 版本 (供注册表导入与汇总展示使用)
    $pyFullVer = ""
    try {
        $pyFullVer = (& $targetPythonExe -c "import sys; print('.'.join(map(str, sys.version_info[:3])))").Trim()
    } catch {}
    if ([string]::IsNullOrWhiteSpace($pyFullVer)) {
        try { $pyFullVer = (& $targetPythonExe --version) -replace '^Python\s+', '' } catch { $pyFullVer = "" }
    }
    $pyTag = ""
    if ($pyFullVer -match '^([0-9]+\.[0-9]+)') { $pyTag = $Matches[1] }

    # ---------- 6. 创建 Scripts\pip 启动脚本 ----------
    Write-Banner "6. 正在创建 Scripts\pip 启动脚本 ..."

    $scriptsDir = Join-Path $destDir "Scripts"
    if (-not (Test-Path $scriptsDir)) {
        New-Item -ItemType Directory -Path $scriptsDir -Force | Out-Null
    }

    # pip.bat: 通用入口; pip3.<minor>.bat (如 pip3.13.bat): 多版本共存时精确指定本版本的 pip (不受 PATH 顺序影响)
    $pipBatContent = "@echo off`r`n`"%~dp0..\python.exe`" -m pip %*`r`n"
    $batNames = @("pip.bat")
    if ($pyTag) { $batNames += "pip$pyTag.bat" }
    $batFailed = $false
    foreach ($n in $batNames) {
        $batPath = Join-Path $scriptsDir $n
        Set-Content -Path $batPath -Value $pipBatContent -Encoding Ascii
        if (Test-Path $batPath) {
            Write-Host "创建成功: $batPath" -ForegroundColor Green
        } else {
            Write-Host "[错误] $n 创建失败!" -ForegroundColor Red
            $batFailed = $true
        }
    }
    if ($batFailed) { return $true }
    Write-Host ""

    # ---------- 7. 注册表信息与 PATH 环境变量 ----------
    Write-Banner "7. 注册表信息与 PATH 环境变量"

    $doRegister = Invoke-RegisterImport $destDir $pyFullVer $pyTag
    Write-Host ""
    Write-Host ""

    # ---------- 完成 ----------
    Write-Banner "部署完成!" "Green"
    Write-Host "Python 版本 : $pyFullVer"
    Write-Host "构建包      : $(Split-Path $archiveFilePath -Leaf)"
    Write-Host "Python 目录 : $destDir\"
    Write-Host "pip 脚本    : $scriptsDir\pip*.bat"
    Write-Host "压缩包位置  : $archiveFilePath"
    Write-Host ""
    if ($doRegister -eq "Y") {
        Write-Host "已自动导入注册表信息并配置 PATH, 新开终端即可在任意位置使用 python / pip。" -ForegroundColor DarkCyan
    } else {
        Write-Host "小提示: 可将以下目录加入 PATH 环境变量, 即可在任意位置使用 python 和 pip:" -ForegroundColor DarkCyan
        Write-Host "  $destDir" -ForegroundColor DarkCyan
        Write-Host "  $scriptsDir" -ForegroundColor DarkCyan
    }
    Write-Host ""
    Read-Input "按回车键返回主菜单" | Out-Null
    return $true
}

# ============ 离线包扫描 (统一部署流程使用) ============

# 扫描脚本目录中的离线压缩包 (任何 *-pc-windows-msvc-install_only.tar.gz, 覆盖 x86_64/aarch64/i686),
# 从文件名宽松提取版本号与构建日期; 同一版本多个构建日期仅保留最新的
function Get-OfflineArchives {
    $found = @()
    foreach ($f in @(Get-ChildItem -Path $PSScriptRoot -Filter "*-pc-windows-msvc-install_only.tar.gz" -File -ErrorAction SilentlyContinue)) {
        $name = $f.Name
        $pyVer = $null
        if ($name -match '(?:^|[+\-_])v?([0-9]+\.[0-9]+\.[0-9]+)(?:[+\-_]|$)') { $pyVer = [version]$Matches[1] }
        if (-not $pyVer) { continue }   # 文件名中无法识别版本号的包不参与匹配
        $dateStr = ""
        if ($name -match '(?:^|[+\-_])([0-9]{8})(?:[+\-_]|$)') { $dateStr = $Matches[1] }
        $buildDate   = [int64]0
        $dateDisplay = "未知日期"
        if ($dateStr) {
            $buildDate   = [int64]($dateStr + "000000")
            $dateDisplay = "$($dateStr.Substring(0,4))-$($dateStr.Substring(4,2))-$($dateStr.Substring(6,2))"
        }
        $found += [PSCustomObject]@{
            Name      = $name
            Path      = $f.FullName
            PyVer     = $pyVer
            BuildDate = $buildDate
            DateStr   = $dateDisplay
        }
    }
    # 同一版本多个构建日期: 仅保留最新的一个
    $dedup = @()
    foreach ($a in @($found | Sort-Object PyVer, BuildDate -Descending)) {
        $dup = $false
        foreach ($b in $dedup) { if ($b.PyVer -eq $a.PyVer) { $dup = $true; break } }
        if (-not $dup) { $dedup += $a }
    }
    # 注意: 不用 ",$dedup" 包裹 —— 调用处已用 @(Get-OfflineArchives) 收集,
    # 逗号包裹会让 @() 再套一层导致嵌套数组 (元素全变成 System.Object[])
    return $dedup
}

# ============ 本地离线包部署 (统一部署流程的本地分支) ============

# 本地离线包部署: 选目录 -> 按候选队列逐个部署 (自检失败自动回退次新包)。
# 返回 $true = 部署成功 (或保留现有安装); $false = 未完成部署
function Invoke-LocalDeploy([object]$best, [object[]]$queue, [string]$pyTagInput) {
    Write-Host ""
    Write-Host "匹配成功!" -ForegroundColor Green
    Write-Host "将优先使用: $($best.Name) (构建日期 $($best.DateStr))"
    if ($queue.Count -gt 1) {
        Write-Host "另有 $($queue.Count - 1) 个次新包, 自检失败时自动回退。" -ForegroundColor DarkCyan
    }
    Write-Host ""

    $sel = Get-InstallDestDir $pyTagInput
    if ($null -eq $sel) { return $false }
    if ($sel.Skip) {
        if ($sel.Repair) {
            Write-Host "注册表与 PATH 修复流程已执行, 跳过部署。压缩包保留在: $($best.Path)" -ForegroundColor Green
        } else {
            Write-Host "已保留现有安装, 跳过部署。压缩包保留在: $($best.Path)" -ForegroundColor Yellow
        }
        return $true
    }

    $installedName = $null
    foreach ($cand in $queue) {
        if ($cand.Name -ne $best.Name) {
            Write-Host ""
            Write-Host "自动回退, 尝试次新离线包: $($cand.Name)" -ForegroundColor Cyan
        }
        if (Invoke-DeployPipeline $cand.Path $sel.Dir) { $installedName = $cand.Name; break }
    }

    if (-not $installedName) {
        Write-Host "[错误] 所有离线压缩包均部署失败 (自检未通过), 请检查压缩包完整性。" -ForegroundColor Red
        return $false
    }
    if ($installedName -ne $best.Name) {
        Write-Host "[提示] 最新离线包 $($best.Name) 未通过自检, 已自动回退安装: $($installedName)" -ForegroundColor Yellow
    }
    # 缓存治理: 清理同精确版本的旧日期离线包, 仅保留本次使用的最新包
    if ($installedName -match '^c?python-([0-9]+\.[0-9]+\.[0-9]+)\+') {
        Remove-StaleCaches $Matches[1] $installedName
    }
    Write-Host ""
    return $true
}

# 功能 1: 统一部署 —— 本地离线包 + 在线下载 融合入口
# 输入语义:
#   编号 (如 1)            -> 强制使用对应离线包
#   精确版本 (如 3.12.16)  -> 本地优先, 本地无则在线查找同一版本
#   大版本 (如 3.12)       -> 在线优先获取最新构建 (本地缓存命中免下载), 失败降级本地
#   o [版本] (如 o 3.13)   -> 强制在线 (忽略本地包); 裸 o 等价 o 3.12
#   直接回车               -> 等价输入大版本 $DefaultVersion
function Invoke-DeployFlow([string]$PresetVersion = "") {
    Write-Banner "部署 Python (离线包优先, 支持在线)"
    Write-Host "本功能将:"
    Write-Host "  - 自动扫描脚本目录内所有 *-pc-windows-msvc-install_only.tar.gz 离线包并罗列 (x86_64/aarch64/i686)"
    Write-Host "  - 同一版本存在多个构建日期时, 仅显示最新的一个"
    Write-Host "  - 按输入自动选择 本地离线包 或 在线下载, 后续部署流程完全一致"
    Write-Host ""

    # 启动清理: 同版本旧日期离线包仅保留最新 (使罗列结果与磁盘一致, 获取新版本后历史包自动清除)
    Remove-DuplicateArchives

    $archives = @(Get-OfflineArchives)
    if ($archives.Count -eq 0) {
        # 无本地包: 直接进入在线模式 (本地无可降级对象, 无需二次确认)
        Write-Host "[提示] 脚本目录未发现任何离线压缩包, 将直接进入在线模式。" -ForegroundColor Yellow
        Write-Host "  (在线下载的压缩包会保留在脚本目录, 下次即可作为离线包复用)" -ForegroundColor Yellow
        Write-Host ""
        return (Invoke-InstallFlow)
    }

    # 罗列本地可选包 (已按版本降序, 同版本多日期仅保留最新)
    Write-Host "发现 $($archives.Count) 个可用的离线压缩包:" -ForegroundColor White
    for ($i = 0; $i -lt $archives.Count; $i++) {
        $a = $archives[$i]
        Write-Host ("  [{0}] {1}  ({2}, 约 {3} MB)" -f ($i + 1), $a.Name, $a.DateStr, [math]::Round((Get-Item $a.Path).Length / 1MB, 1))
    }
    Write-Host ""
    if ([string]::IsNullOrWhiteSpace($PresetVersion)) {
        Write-Host "输入说明:" -ForegroundColor White
        Write-Host "  - 编号 (如 1)           -> 使用对应离线包部署 (强制本地)"
        Write-Host "  - 完整版本 (如 3.12.16) -> 优先使用本地同版本包, 本地没有则在线查找"
        Write-Host "  - 大版本 (如 3.12)      -> 在线获取该系列最新构建 (本地命中缓存则免下载), 失败自动降级本地"
        Write-Host "  - o [版本] (如 o 3.13)  -> 强制在线 (忽略本地包)"
        Write-Host "  - 直接回车              -> 等价输入 $DefaultVersion"
        Write-Host ""
        $pick = Read-Input "请输入编号 / 版本号 / o [版本] (直接回车 = $DefaultVersion)"
    } else {
        Write-Host "启动参数指定版本: $PresetVersion" -ForegroundColor Cyan
        $pick = $PresetVersion
    }
    if ($null -eq $pick) {
        Write-Host "输入已结束, 部署未完成。" -ForegroundColor Yellow
        return $false
    }
    if ([string]::IsNullOrWhiteSpace($pick)) { $pick = $DefaultVersion }

    # ---- 输入 1: 编号 -> 强制本地指定包 ----
    if ($pick -match '^[0-9]+$') {
        $idx = 0
        if (-not [int]::TryParse($pick, [ref]$idx)) {
            Write-Host "编号无效: [$pick]" -ForegroundColor Red
            return $false
        }
        if ($idx -lt 1 -or $idx -gt $archives.Count) {
            Write-Host "编号超出范围: [$pick], 请输入 1-$($archives.Count)。" -ForegroundColor Red
            return $false
        }
        $best       = $archives[$idx - 1]
        $pyTagInput = "$($best.PyVer.Major).$($best.PyVer.Minor)"
        # 回退候选: 同 小版本 的其他离线包 (降序, 最多 2 个)
        $queue = @($best) + @($archives |
            Where-Object { $_.Name -ne $best.Name -and $_.PyVer.ToString().StartsWith("$pyTagInput.") } |
            Select-Object -First 2)
        $ok = Invoke-LocalDeploy $best $queue $pyTagInput
        if (-not $ok) {
            # 坏包已被部署管线删除; 转在线可从 GitHub 获取更多历史构建, 绕过缺陷构建
            if ((Read-YesNo "是否转在线方式重新下载安装 $pyTagInput (需要网络)" "Y") -eq "Y") {
                Write-Host ""
                $ok = Invoke-InstallFlow $pyTagInput
            }
        }
        return $ok
    }

    # ---- 输入 2: o [版本] -> 强制在线 ----
    if ($pick -match '^(?i:o)(\s+([0-9]+\.[0-9]+(\.[0-9]+)?))?\s*$') {
        $oVer = $Matches[2]
        if ([string]::IsNullOrEmpty($oVer)) {
            return (Invoke-InstallFlow $DefaultVersion)   # 裸 o -> 强制在线, 默认大版本
        } else {
            return (Invoke-InstallFlow $oVer)             # o 3.13 / o 3.13.18
        }
    }

    # ---- 输入 3: 版本号 ----
    if ($pick -notmatch '^[0-9]+\.[0-9]+(\.[0-9]+)?$') {
        Write-Host "无效输入: [$pick] (应为编号 / 版本号 / o [版本])。" -ForegroundColor Red
        return $false
    }
    $pyTagInput = $pick
    if ($pick -match '^([0-9]+\.[0-9]+)') { $pyTagInput = $Matches[1] }
    $isMajor = ($pick -match '^[0-9]+\.[0-9]+$')

    if (-not $isMajor) {
        # ---- 精确版本 (如 3.12.16): 本地优先, 本地无则在线查找同一版本 ----
        $matched = @($archives | Where-Object { $_.PyVer -eq [version]$pick })
        if ($matched.Count -gt 0) {
            $best  = $matched[0]   # $archives 已按 版本/日期 降序, 匹配结果天然有序
            $queue = @($matched | Select-Object -First 3)
            $ok = Invoke-LocalDeploy $best $queue $pyTagInput
            if (-not $ok) {
                if ((Read-YesNo "是否转在线方式重新下载安装 $pyTagInput (需要网络)" "Y") -eq "Y") {
                    Write-Host ""
                    $ok = Invoke-InstallFlow $pyTagInput
                }
            }
            return $ok
        } else {
            Write-Host "[提示] 本地没有精确版本 [$pick] 的离线包, 转在线查找。" -ForegroundColor Yellow
            Write-Host ""
            return (Invoke-InstallFlow $pick)
        }
    }

    # ---- 大版本 (如 3.12): 在线优先 (最新构建, 本地缓存命中则免下载), 失败降级本地 ----
    Write-Host ""
    Write-Host "大版本 [$pick]: 优先在线获取该系列最新构建 (本地已有相同压缩包时免下载)..." -ForegroundColor Cyan
    Write-Host ""
    if (Invoke-InstallFlow $pick) { return $true }

    Write-Host ""
    Write-Host "在线部署未完成, 自动降级: 尝试本地离线包 [$pick.x] ..." -ForegroundColor Yellow
    $matched = @($archives | Where-Object { $_.PyVer.ToString().StartsWith("$pick.") })
    if ($matched.Count -eq 0) {
        Write-Host "[错误] 本地也没有匹配 [$pick] 的离线压缩包。" -ForegroundColor Red
        $avail = @()
        foreach ($a in $archives) { if ($avail -notcontains $a.PyVer.ToString()) { $avail += $a.PyVer.ToString() } }
        Write-Host "  当前可用的离线包版本: $($avail -join ', ')" -ForegroundColor Yellow
        return $false
    }
    $best  = $matched[0]
    $queue = @($matched | Select-Object -First 3)
    # 注: 此分支在线已失败过, 不再重复提示转在线
    return (Invoke-LocalDeploy $best $queue $pyTagInput)
}

# ============== 清理/卸载共用: 识别与执行 ==============

# 生成清理/卸载计划: 识别注册表键、文件关联、PATH 条目 (双通道: 注册表驱动 + 孤儿)
function Get-CleanupPlan([string]$inputVer) {
    # 强制数组化: 函数匹配到单个对象时返回值不是数组, 其 .Count 为 $null 会误判为空
    $matched = @(Get-MatchedRegistrations $inputVer)   # 可能为空 (此时仍会继续扫描孤儿 PATH 条目)
    $removableAssoc = @()
    $pathRemovals   = @()

    # ---- 共享目录保护: 被其他未清理版本引用的安装目录, 其文件关联与 PATH 均不动 ----
    $matchedKeys = @($matched | ForEach-Object { $_.KeyPath })
    $allRegs     = Get-RegisteredPythons
    $otherPaths  = @($allRegs |
        Where-Object { $_.InstallPath -and ($matchedKeys -notcontains $_.KeyPath) } |
        ForEach-Object { $_.InstallPath } | Select-Object -Unique)
    $matchedPaths  = @($matched | Where-Object { $_.InstallPath } | ForEach-Object { $_.InstallPath } | Select-Object -Unique)
    $sharedOverlap = @($otherPaths | Where-Object { $matchedPaths -icontains $_ })

    # ---- 关联重定向目标: Python.File 等类键是全局共享的 (后装版本覆盖), 清理/卸载时
    #      若直接删除会使剩余版本丢失 .py 关联, 应重定向到剩余版本中版本号最高者
    #      (仅考虑安装目录仍有效的版本, 避免把关联重定向到已被删除的 exe) ----
    $redirectTarget = $null
    $otherRegs = @($allRegs | Where-Object {
        $_.InstallPath -and ($matchedKeys -notcontains $_.KeyPath) -and
        (Test-Path (Join-Path $_.InstallPath "python.exe"))
    })
    if ($otherRegs.Count -gt 0) {
        $redirectTarget = $otherRegs | Sort-Object -Property @{ Expression = {
            $v = [version]"0.0"
            [void][version]::TryParse($_.Tag, [ref]$v)
            $v
        } } -Descending | Select-Object -First 1
    }

    # ---- 文件关联检查: 仅列出 open 命令指向该版本安装目录的关联 ----
    foreach ($m in $matched) {
        if (-not $m.InstallPath) { continue }
        if ($sharedOverlap -icontains $m.InstallPath) {
            Write-Host "跳过 [$($m.Hive)] $($m.Tag) 的文件关联清理: 其安装目录 $($m.InstallPath) 同时被其他版本引用。" -ForegroundColor DarkYellow
            continue
        }
        foreach ($hive in @("Registry::HKEY_CLASSES_ROOT", "HKCU:\Software\Classes")) {
            $pairs = @(
                @{ Ext = ".py";  Cls = "Python.File" },
                @{ Ext = ".pyc"; Cls = "Python.CompiledFile" },
                @{ Ext = ".pyw"; Cls = "Python.NoConFile" }
            )
            foreach ($pair in $pairs) {
                $cmdKey = "$($hive)\$($pair.Cls)\shell\open\command"
                if (-not (Test-Path $cmdKey)) { continue }
                $cmd = [string]((Get-Item -Path $cmdKey).GetValue(""))
                if ($cmd -and $cmd.ToLower().Contains($m.InstallPath.ToLower())) {
                    $removableAssoc += [PSCustomObject]@{ Hive = $hive; Ext = $pair.Ext; Cls = $pair.Cls }
                }
            }
        }
    }

    # ---- PATH 条目识别 (双通道) ----
    #   1) 注册表驱动: 条目位于本次清理版本的安装目录段内 (目录本身 / Scripts / 任意子目录)
    #   2) 孤儿条目:   路径含版本号模式但已无任何注册表引用
    #                  (覆盖"有 PATH 没注册表"场景: 换目录安装留下的旧路径、手动删注册残留等)
    $maj = ''; $min = ''
    if ($inputVer -match '^([0-9]+)\.([0-9]+)') { $maj = $Matches[1]; $min = $Matches[2] }
    # 匹配 python3.12 / python_3_12 / python-3-12 / Python312 等命名; 前后非数字, 避免误匹配 13.12 / 3.121
    $verPattern = "(?<![0-9])$maj[._\-]?$min(?![0-9])"

    foreach ($target in @([EnvironmentVariableTarget]::Machine, [EnvironmentVariableTarget]::User)) {
        $raw = [Environment]::GetEnvironmentVariable("Path", $target)
        if (-not $raw) { continue }
        $toRemove    = @()
        $marked      = @()   # 已标记条目 (TrimEnd 后)
        $orphanRoots = @()   # 实测版本命中的孤儿根目录 (其 Scripts 等子条目需跟随标记)
        foreach ($e in @($raw -split ";")) {
            if (-not $e) { continue }
            $en = $e.TrimEnd("\")
            $source = $null

            # 通道 1: 注册表驱动 (被其他版本共享的条目自动跳过)
            foreach ($m in $matched) {
                if (-not $m.InstallPath) { continue }
                if (Test-PathUnder $en $m.InstallPath) {
                    $shared = $false
                    foreach ($op in $otherPaths) {
                        if (Test-PathUnder $en $op) { $shared = $true; break }
                    }
                    if (-not $shared) { $source = "注册表关联" }
                    break
                }
            }

            # 通道 2: 孤儿条目 —— 无任何注册表引用, 且满足其一:
            #   a) 路径含版本号模式 (python3.12 / Python312 / python_3_12 等命名)
            #   b) 条目下 python.exe 实测版本与清理版本吻合 (路径无版本号特征的旧目录)
            if (-not $source) {
                $hit    = ($en -match $verPattern)
                $verHit = $null
                if (-not $hit) {
                    $pyExe = Join-Path $en "python.exe"
                    if (Test-Path $pyExe) {
                        $prevEap = $ErrorActionPreference
                        $ErrorActionPreference = 'Continue'
                        try { $vout = (& $pyExe -V 2>$null) } catch { $vout = $null }
                        $ErrorActionPreference = $prevEap
                        if ($LASTEXITCODE -eq 0 -and $vout) {
                            $vreal = (($vout | Out-String) -replace '^Python\s+', '').Trim()
                            if ($vreal -match ("^" + [regex]::Escape($inputVer))) { $hit = $true; $verHit = $vreal }
                        }
                    }
                }
                if ($hit) {
                    $underAnyReg = $false
                    foreach ($r in @($allRegs | Where-Object { $_.InstallPath })) {
                        if (Test-PathUnder $en $r.InstallPath) { $underAnyReg = $true; break }
                    }
                    if (-not $underAnyReg) {
                        if ($verHit) { $source = "孤儿: 实测版本 $verHit"; $orphanRoots += $en }
                        else         { $source = "孤儿: 无注册表引用" }
                    }
                }
            }

            if ($source) {
                $toRemove += [PSCustomObject]@{ Entry = $e; Source = $source }
                $marked   += $en
            }
        }

        # 跟随标记: 孤儿根目录 (实测版本命中) 的 Scripts 等其他子条目一并清理
        if ($orphanRoots.Count -gt 0) {
            foreach ($e in @($raw -split ";")) {
                if (-not $e) { continue }
                $en = $e.TrimEnd("\")
                if ($marked -icontains $en) { continue }
                foreach ($orr in $orphanRoots) {
                    if (Test-PathUnder $en $orr) {
                        $toRemove += [PSCustomObject]@{ Entry = $e; Source = "孤儿: 隶属实测版本目录" }
                        $marked   += $en
                        break
                    }
                }
            }
        }

        if ($toRemove.Count -gt 0) {
            $pathRemovals += [PSCustomObject]@{ Target = $target; Items = $toRemove }
        }
    }

    # ---- 残缺注册 (缺 InstallPath): 只删注册表键本身 ----
    $broken = @($matched | Where-Object { -not $_.InstallPath })

    return @{
        Matched        = $matched
        RemovableAssoc = $removableAssoc
        PathRemovals   = $pathRemovals
        Broken         = $broken
        SharedOverlap  = $sharedOverlap
        RedirectTarget = $redirectTarget
        AllRegs        = $allRegs
    }
}

# 展示清理/卸载计划; 返回 $true 表示存在可处理内容
function Show-CleanupPlan($plan, [string]$inputVer) {
    if ($plan.Matched.Count -eq 0 -and $plan.RemovableAssoc.Count -eq 0 -and $plan.PathRemovals.Count -eq 0) {
        Write-Host "未找到与 [$inputVer] 相关的注册表键 / 文件关联 / PATH 条目, 无需处理。" -ForegroundColor Yellow
        return $false
    }

    Write-Host ""
    if ($plan.Matched.Count -gt 0) {
        Write-Host "以下注册表键将被删除:" -ForegroundColor Yellow
        foreach ($m in $plan.Matched) {
            Write-Host "  [$($m.Hive)] $($m.Tag)  版本 $($m.Version)  $($m.KeyPath)"
        }
    } else {
        Write-Host "注册表中无 [$inputVer] 的注册键 (可能已删除或从未注册), 仅清理下方识别到的 PATH 残留。" -ForegroundColor DarkYellow
    }

    if ($plan.RemovableAssoc.Count -gt 0) {
        if ($null -ne $plan.RedirectTarget) {
            Write-Host "以下文件关联指向该版本, 将重定向到剩余最新版本 $($plan.RedirectTarget.Tag) (无剩余版本时才删除):" -ForegroundColor Yellow
        } else {
            Write-Host "以下文件关联指向该版本, 将一并删除:" -ForegroundColor Yellow
        }
        foreach ($a in $plan.RemovableAssoc) {
            Write-Host "  [$($a.Hive)] $($a.Ext) -> $($a.Cls)"
        }
    }

    if ($plan.PathRemovals.Count -gt 0) {
        Write-Host "以下 PATH 条目将被移除:" -ForegroundColor Yellow
        foreach ($pr in $plan.PathRemovals) {
            foreach ($it in $pr.Items) {
                Write-Host "  [$($pr.Target)] [$($it.Source)] $($it.Entry)"
            }
        }
    }

    if ($plan.Broken.Count -gt 0) {
        Write-Host "注意: 以下注册缺少 InstallPath (残留残键), 仅删除注册表键本身:" -ForegroundColor DarkYellow
        foreach ($b in $plan.Broken) { Write-Host "  [$($b.Hive)] $($b.Tag)" }
    }

    if ($plan.SharedOverlap.Count -gt 0) {
        Write-Host "注意: 以下安装目录同时被其他未清理的版本引用, 其文件关联与 PATH 条目将保留:" -ForegroundColor DarkYellow
        foreach ($s in $plan.SharedOverlap) { Write-Host "  $s" -ForegroundColor DarkYellow }
    }
    return $true
}

# 执行清理: 删除注册表键 / 文件关联 / PATH 条目 (PATH 变更时广播); 返回统计
function Invoke-CleanupExecution($plan) {
    $stat = @{ RegKeys = 0; Assoc = 0; PathEntries = 0 }

    # ---- 执行: 删除注册表键 ----
    foreach ($m in $plan.Matched) {
        try {
            Remove-Item -Path $m.KeyPath -Recurse -Force -ErrorAction Stop
            Write-Host "[成功] 已删除注册表键: [$($m.Hive)] $($m.Tag)" -ForegroundColor Green
            $stat.RegKeys++
        } catch {
            Write-Host "[失败] 删除 [$($m.Hive)] $($m.Tag): $($_.Exception.Message)" -ForegroundColor Red
        }
    }

    # ---- 执行: 文件关联 (存在剩余版本时重定向 open command, 无剩余版本才删除) ----
    foreach ($a in $plan.RemovableAssoc) {
        $redir = $plan.RedirectTarget
        if ($null -ne $redir) {
            $exeName = "python.exe"
            if ($a.Cls -eq "Python.NoConFile") { $exeName = "pythonw.exe" }
            $newExe = Join-Path $redir.InstallPath $exeName
            if (Test-Path $newExe) {
                try {
                    # 类键 open command 重定向 (格式与部署管线写入一致)
                    $cmdKey = "$($a.Hive)\$($a.Cls)\shell\open\command"
                    New-Item -Path $cmdKey -Force | Out-Null
                    Set-Item -Path $cmdKey -Value "`"$newExe`" `"%1`" %*"
                    # DefaultIcon 同步重定向 (原图标在被删目录时失效)
                    $icoName = "py.ico"
                    if ($a.Cls -eq "Python.CompiledFile") { $icoName = "pyc.ico" }
                    $newIco = Join-Path $redir.InstallPath "DLLs\$icoName"
                    if (Test-Path $newIco) {
                        $iconKey = "$($a.Hive)\$($a.Cls)\DefaultIcon"
                        New-Item -Path $iconKey -Force | Out-Null
                        Set-Item -Path $iconKey -Value $newIco
                    }
                    # 扩展键 (.py 等) 必须存在且指向类名
                    $extKey = "$($a.Hive)\$($a.Ext)"
                    if (-not (Test-Path $extKey) -or ([string]((Get-Item -Path $extKey).GetValue(""))) -ne $a.Cls) {
                        New-Item -Path $extKey -Force | Out-Null
                        Set-Item -Path $extKey -Value $a.Cls
                    }
                    Write-Host "[成功] 文件关联已重定向到剩余版本 $($redir.Tag): [$($a.Hive)] $($a.Cls)" -ForegroundColor Green
                    $stat.Assoc++
                    continue
                } catch {
                    Write-Host "[失败] 重定向 $($a.Cls) ($($a.Hive)): $($_.Exception.Message), 转为删除。" -ForegroundColor Red
                }
            }
        }
        try {
            Remove-Item -Path "$($a.Hive)\$($a.Cls)" -Recurse -Force -ErrorAction Stop
            Write-Host "[成功] 已删除文件关联类: [$($a.Hive)] $($a.Cls)" -ForegroundColor Green
            $stat.Assoc++
        } catch {
            Write-Host "[失败] 删除 $($a.Cls) ($($a.Hive)): $($_.Exception.Message)" -ForegroundColor Red
            continue
        }
        $extKey = "$($a.Hive)\$($a.Ext)"
        try {
            if (Test-Path $extKey) {
                $extCls = [string]((Get-Item -Path $extKey).GetValue(""))
                if ($extCls -eq $a.Cls) {
                    Remove-Item -Path $extKey -Recurse -Force -ErrorAction Stop
                    Write-Host "[成功] 已删除扩展名关联: [$($a.Hive)] $($a.Ext)" -ForegroundColor Green
                }
            }
        } catch {
            Write-Host "[失败] 删除 $($a.Ext) ($($a.Hive)): $($_.Exception.Message)" -ForegroundColor Red
        }
    }

    # ---- 执行: 清理 PATH ----
    $pathChanged = $false
    foreach ($pr in $plan.PathRemovals) {
        $raw     = [Environment]::GetEnvironmentVariable("Path", $pr.Target)
        $removal = @($pr.Items | ForEach-Object { $_.Entry.TrimEnd("\") })
        $keep    = @(@($raw -split ";") | Where-Object {
            if (-not $_) { return $false }
            -not ($removal -icontains $_.TrimEnd("\"))
        })
        try {
            [Environment]::SetEnvironmentVariable("Path", ($keep -join ";"), $pr.Target)
            Write-Host "[成功] 已从 PATH ($($pr.Target)) 移除 $($pr.Items.Count) 个条目" -ForegroundColor Green
            $stat.PathEntries += $pr.Items.Count
            $pathChanged = $true
        } catch {
            Write-Host "[失败] 修改 PATH ($($pr.Target)) 失败 (可能权限不足): $($_.Exception.Message)" -ForegroundColor Red
        }
    }

    if ($pathChanged) { Invoke-EnvBroadcast }
    return $stat
}

# ======================= 功能 3: 清理 / 卸载指定版本 =======================

# 清理与卸载合并入口: 罗列两种模式供选择, 共用识别与执行引擎
function Invoke-CleanOrUninstallFlow {
    Write-Banner "清理 / 卸载指定版本的 Python"
    Write-Host "两种模式:"
    Write-Host "  [1] 仅清理 - 删除注册表键 / .py 等文件关联 / PATH 条目 (不删除文件)"
    Write-Host "      同时识别孤儿条目: 路径含该版本号但已无注册表引用的残留"
    Write-Host "  [2] 卸载   - 在清理的基础上同时删除安装目录 (所有文件, 不可恢复!)"
    Write-Host ""

    Show-RegisteredPythons
    Write-Host ""

    $inputVer = Read-Input "请输入要处理的版本 (如 3.12 或 3.12.16, 直接回车取消)"
    if ($null -eq $inputVer -or [string]::IsNullOrWhiteSpace($inputVer)) {
        Write-Host "已取消。" -ForegroundColor Yellow
        return
    }
    if ($inputVer -notmatch '^[0-9]+\.[0-9]+(\.[0-9]+)?$') {
        Write-Host "版本号格式无效: [$inputVer]" -ForegroundColor Red
        return
    }

    $mode = Read-Input "请选择模式 [1=仅清理 / 2=卸载, 默认 1]"
    if ($null -eq $mode) {
        Write-Host "已取消。" -ForegroundColor Yellow
        return
    }
    if ([string]::IsNullOrWhiteSpace($mode)) { $mode = "1" }
    $mode = $mode.Substring(0, 1).ToUpper()
    if ($mode -ne "1" -and $mode -ne "2") {
        Write-Host "无效模式: [$mode], 请输入 1 或 2。" -ForegroundColor Red
        return
    }

    $plan = Get-CleanupPlan $inputVer
    if (-not (Show-CleanupPlan $plan $inputVer)) { return }

    $dirs     = @($plan.Matched | Where-Object { $_.InstallPath } | ForEach-Object { $_.InstallPath } | Select-Object -Unique)
    # 防灾难性误删: 根目录形态的 InstallPath (盘根 "D:" / UNC 共享根) 绝不进入文件删除清单
    # (仅在注册表 InstallPath 被外部改坏时可能出现; 注册表/关联/PATH 照常处理)
    $rootLike = @($dirs | Where-Object { $_ -match '^[A-Za-z]:$' -or $_ -match '^\\\\[^\\]+\\[^\\]+$' })
    $dirs     = @($dirs | Where-Object { $rootLike -inotcontains $_ })
    foreach ($rl in $rootLike) {
        Write-Host "[安全拦截] 注册表 InstallPath 指向根目录 ($rl), 已从文件删除清单排除。" -ForegroundColor Red
    }
    # 共享目录保护同样适用于文件删除: 被其他未清理版本引用的目录绝不删除 (否则会连带删掉别的版本)
    $existing = @($dirs | Where-Object { (Test-Path $_) -and ($plan.SharedOverlap -inotcontains $_) })
    $sharedDirs = @($dirs | Where-Object { (Test-Path $_) -and ($plan.SharedOverlap -icontains $_) })
    $removedFiles = 0

    if ($mode -eq "2") {
        # ---- 卸载: 文件删除清单 + 高危确认 (输入版本号, 防止误删) ----
        if ($existing.Count -gt 0) {
            Write-Host ""
            Write-Host "以下安装目录将被整个删除 (不可恢复):" -ForegroundColor Red
            foreach ($d in $existing) {
                $sizeMB = 0
                try {
                    $sum = (Get-ChildItem -Path $d -Recurse -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
                    if ($sum) { $sizeMB = [math]::Round($sum / 1MB, 1) }
                } catch {}
                Write-Host ("  {0}  (约 {1} MB)" -f $d, $sizeMB) -ForegroundColor Red
            }
            Write-Host "[警告] 目录中的所有文件 (含 pip 已装的第三方包) 将一并删除!" -ForegroundColor Red
        } else {
            Write-Host ""
            Write-Host "[提示] 未发现该版本独占的安装目录 (可能已被手动删除, 或被其他版本共用), 将只清理注册表 / PATH / 关联。" -ForegroundColor DarkYellow
        }
        if ($sharedDirs.Count -gt 0) {
            Write-Host "以下安装目录被其他版本共用, 文件将保留 (仅清理注册表 / PATH / 关联):" -ForegroundColor DarkYellow
            foreach ($d in $sharedDirs) { Write-Host "  $d" -ForegroundColor DarkYellow }
        }
        Write-Host ""
        $confirmVer = Read-Input "确认卸载请完整输入版本号 ($inputVer), 直接回车或输入其他内容取消"
        if ($null -eq $confirmVer -or $confirmVer -ne $inputVer) {
            Write-Host "已取消, 未做任何更改。" -ForegroundColor Yellow
            return
        }
    } else {
        # ---- 仅清理: 普通确认 ----
        Write-Host ""
        $confirm = Read-YesNo "确认执行清理" "N"
        if ($confirm -ne "Y") {
            Write-Host "已取消, 未做任何更改。" -ForegroundColor Yellow
            return
        }
    }

    if ($mode -eq "2") {
        # ---- 停止占用该目录的 Python 进程 -> 删除安装目录 ----
        foreach ($d in $existing) {
            Get-Process -Name "python", "pythonw" -ErrorAction SilentlyContinue |
                Where-Object { $_.Path -and ($_.Path.TrimEnd("\") -ieq $d.TrimEnd("\")) } |
                ForEach-Object {
                    Write-Host "正在停止占用该目录的 Python 进程 (PID: $($_.Id))..." -ForegroundColor Yellow
                    Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue
                }
        }
        foreach ($d in $existing) {
            try {
                Remove-Item -Path $d -Recurse -Force -ErrorAction Stop
                Write-Host "[成功] 已删除安装目录: $d" -ForegroundColor Green
                $removedFiles++
            } catch {
                Write-Host "[失败] 删除安装目录 $d : $($_.Exception.Message)" -ForegroundColor Red
            }
        }
    }

    # ---- 注册表 / 关联 / PATH (两种模式共用) ----
    $stat = Invoke-CleanupExecution $plan

    # ---- 汇总 ----
    Write-Host ""
    if ($mode -eq "2") {
        Write-Host "卸载完成: 安装目录 $($removedFiles)/$($existing.Count), 注册表键 $($stat.RegKeys), 文件关联 $($stat.Assoc), PATH 条目 $($stat.PathEntries)。" -ForegroundColor Green
    } else {
        foreach ($d in $dirs) {
            if (Test-Path $d) {
                Write-Host "[提示] 安装目录仍存在 (未删除, 可重新运行本功能选择模式 2 卸载): $d" -ForegroundColor DarkYellow
            }
        }
        Write-Host "清理完成。" -ForegroundColor Green
    }
    Write-Host ""
    Read-Input "按回车键返回主菜单" | Out-Null
}

# ======================= 功能 4: 查看已注册版本 =======================

# 切换主用版本: 目标版本的 PATH 条目在 Machine/User 两层中置前, .py/.pyc/.pyw 关联改指向该版本
function Invoke-SwitchDefaultVersion($r) {
    $IsAdmin = Test-IsAdmin   # 管理员需同时写系统级关联 (HKCR), 此前误用未定义变量导致恒走用户级分支
    $destDir = $r.InstallPath.TrimEnd("\")
    $pyExe   = Join-Path $destDir "python.exe"
    $pywExe  = Join-Path $destDir "pythonw.exe"
    if (-not (Test-Path $pyExe)) {
        Write-Host "[错误] 该版本的 python.exe 不存在: $pyExe, 无法切换。" -ForegroundColor Red
        return
    }

    # ---- 1. PATH: 目标版本的条目在两层 PATH 中分别移到最前 (保持 主目录 -> Scripts 顺序) ----
    $changed = $false
    foreach ($target in @([EnvironmentVariableTarget]::Machine, [EnvironmentVariableTarget]::User)) {
        $raw = [Environment]::GetEnvironmentVariable("Path", $target)
        if (-not $raw) { continue }
        $entries = @($raw -split ";" | Where-Object { $_ -ne "" })
        $mine    = @($entries | Where-Object { Test-PathUnder $_ $destDir })
        if ($mine.Count -eq 0) { continue }
        $others  = @($entries | Where-Object { -not (Test-PathUnder $_ $destDir) })
        $ordered = @($mine | Sort-Object -Property @{ Expression = { if ($_ -ieq $destDir) { 0 } else { 1 } } })
        $newPath = (@($ordered) + @($others)) -join ";"
        [Environment]::SetEnvironmentVariable("Path", $newPath, $target)
        Write-Host "[成功] PATH ($target) 已置前: $($mine -join '; ')" -ForegroundColor Green
        $changed = $true
    }
    if (-not $changed) {
        Write-Host "[提示] PATH 中未发现该版本的条目 (重新部署该版本可写入 PATH)。" -ForegroundColor DarkYellow
    }

    # ---- 2. 文件关联: .py/.pyc/.pyw 的打开方式指向该版本 ----
    # 关联可能存在于两个层级: 系统级 (HKCR, 需管理员) 与 用户级 (HKCU\Software\Classes, 优先级更高)。
    # 管理员两层都写保证一致; 普通用户仅能写用户级。
    $hives = @()
    if ($IsAdmin) {
        $hives += "Registry::HKEY_CLASSES_ROOT"
    } else {
        Write-Host "[提示] 当前为普通用户权限, 仅修改用户级关联 (HKCU); 系统级关联需以管理员运行。" -ForegroundColor DarkYellow
    }
    $hives += "HKCU:\Software\Classes"
    $pairs = @(
        @{ Ext = ".py";  Cls = "Python.File";         Exe = $pyExe;  Ico = "py.ico" },
        @{ Ext = ".pyc"; Cls = "Python.CompiledFile"; Exe = $pyExe;  Ico = "pyc.ico" },
        @{ Ext = ".pyw"; Cls = "Python.NoConFile";    Exe = $pywExe; Ico = "py.ico" }
    )
    foreach ($cr in $hives) {
        foreach ($p in $pairs) {
            if (-not (Test-Path $p.Exe)) { continue }   # pythonw.exe 缺失时跳过对应关联
            try {
                $cmdKey = "$cr\$($p.Cls)\shell\open\command"
                New-Item -Path $cmdKey -Force | Out-Null
                Set-Item -Path $cmdKey -Value "`"$($p.Exe)`" `"%1`" %*"
                $extKey = "$cr\$($p.Ext)"
                if (-not (Test-Path $extKey) -or ([string]((Get-Item -Path $extKey).GetValue(""))) -ne $p.Cls) {
                    New-Item -Path $extKey -Force | Out-Null
                    Set-Item -Path $extKey -Value $p.Cls
                }
                $ico = Join-Path $destDir "DLLs\$($p.Ico)"
                if (Test-Path $ico) {
                    $iconKey = "$cr\$($p.Cls)\DefaultIcon"
                    New-Item -Path $iconKey -Force | Out-Null
                    Set-Item -Path $iconKey -Value $ico
                }
            } catch {
                Write-Host "[失败] 写入关联 $($p.Ext) ($cr): $($_.Exception.Message)" -ForegroundColor Red
            }
        }
        Write-Host "[成功] .py / .pyc / .pyw 打开方式已指向 $($r.Tag) ($cr)" -ForegroundColor Green
    }

    Invoke-EnvBroadcast
}

# 识别当前主用版本: 信号1 = .py 文件关联指向的 python.exe (双击 .py 实际使用的解释器);
# 信号2 = PATH 中首个 Python 条目 (命令行 python 的实际来源, Machine 层在前 User 层在后)。
# 返回匹配的 Tag; 无法判定返回 ""
function Get-CurrentPrimaryTag([object[]]$usable) {
    if ($usable.Count -eq 0) { return "" }
    $primaryTag = ""

    # 信号 1: .py 文件关联 (Python.File\shell\open\command)
    $cmd = ""
    try {
        $cmd = [string](Get-Item -Path "Registry::HKEY_CLASSES_ROOT\Python.File\shell\open\command" -ErrorAction Stop).GetValue("")
    } catch { }
    if ($cmd) {
        $exe = $null
        if ($cmd -match '^"([^"]+)"')     { $exe = $Matches[1] }
        elseif ($cmd -match '^([^\s"]+)') { $exe = $Matches[1] }
        if ($exe -and (Test-Path $exe)) {
            $assocDir = (Split-Path -Path $exe -Parent).TrimEnd("\")
            foreach ($r in $usable) {
                if ($r.InstallPath -and ($assocDir -ieq $r.InstallPath.TrimEnd("\"))) { $primaryTag = $r.Tag; break }
            }
        }
    }

    # 信号 2: PATH 首个 Python 相关条目
    if (-not $primaryTag) {
        foreach ($scope in @("Machine", "User")) {
            $entries = @([Environment]::GetEnvironmentVariable("Path", $scope) -split ";" |
                Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
            foreach ($e in $entries) {
                foreach ($r in $usable) {
                    if ($r.InstallPath -and (Test-PathUnder $e $r.InstallPath)) { $primaryTag = $r.Tag; break }
                }
                if ($primaryTag) { break }
            }
            if ($primaryTag) { break }
        }
    }
    return $primaryTag
}

function Invoke-ShowFlow {
    Write-Banner "查看本机已注册的 Python 版本"
    Show-RegisteredPythons

    # ---- 切换主用版本 (仅列出安装目录仍有效的版本) ----
    $usable = @()
    foreach ($r in (Get-RegisteredPythons)) {
        if ($r.InstallPath -and (Test-Path (Join-Path $r.InstallPath "python.exe"))) { $usable += $r }
    }
    if ($usable.Count -ge 2) {
        Write-Host ""
        $primaryTag = Get-CurrentPrimaryTag $usable
        Write-Host "可切换为主用的版本 (调整 PATH 顺序 + .py 打开方式):" -ForegroundColor White
        for ($i = 0; $i -lt $usable.Count; $i++) {
            if ($usable[$i].Tag -eq $primaryTag) {
                # 当前主用: *** 前缀 + 绿色标注 ("*** " + 4位tag 恰好与 8 列 tag 对齐)
                Write-Host ("  [{0}] " -f ($i + 1)) -NoNewline
                Write-Host ("*** {0,-4} {1}" -f $usable[$i].Tag, $usable[$i].InstallPath) -ForegroundColor Green -NoNewline
                Write-Host "  (当前主用)" -ForegroundColor Green
            } else {
                Write-Host ("  [{0}] {1,-8} {2}" -f ($i + 1), $usable[$i].Tag, $usable[$i].InstallPath)
            }
        }
        $prompt = "输入编号将对应版本设为主用 (直接回车跳过)"
        if ($primaryTag) { $prompt = "输入编号将对应版本设为主用 (当前主用: $primaryTag, 直接回车跳过)" }
        $pick = Read-Input $prompt
        if ($null -eq $pick) { return }   # EOF
        if (-not [string]::IsNullOrWhiteSpace($pick)) {
            $idx = 0
            if ([int]::TryParse($pick, [ref]$idx) -and $idx -ge 1 -and $idx -le $usable.Count) {
                $sel = $usable[$idx - 1]
                Write-Host ""
                Write-Host ("将把 {0} ({1}) 设为主用版本:" -f $sel.Tag, $sel.InstallPath)
                Write-Host "  - PATH 中该版本的条目移动到最前 (python 目录与 Scripts)"
                Write-Host "  - .py / .pyc / .pyw 文件关联改为指向该版本"
                if ((Read-YesNo "确认切换" "Y") -eq "Y") {
                    Write-Host ""
                    Invoke-SwitchDefaultVersion $sel
                } else {
                    Write-Host "已取消。" -ForegroundColor Yellow
                }
            } else {
                Write-Host "无效编号: [$pick], 已跳过切换。" -ForegroundColor Red
            }
        }
    } elseif ($usable.Count -eq 1) {
        Write-Host ""
        Write-Host "[提示] 当前仅有一个可用版本 ($($usable[0].Tag)), 无需切换主用。" -ForegroundColor DarkGray
    }

    Write-Host ""
    Read-Input "按回车键返回主菜单" | Out-Null
}

# ======================= 内嵌图标数据区 (Base64, 数据较大单独置底) =======================
# 内嵌自定义图标 (由外部 Python.ico 转换而来, 单行不超过 256 字符)
# 用途: 安装目录上一级名为 Python 时, 解码写入 <上级>\Python.ico 并创建 desktop.ini,
#       使资源管理器显示自定义目录图标 (见 Invoke-DeployPipeline 的 5.5 段)
# 重新生成: certutil -encode Python.ico py.b64  (或 [Convert]::ToBase64String)
# 注意: 本块位于主菜单循环之前即可, 脚本自上而下执行, 进入菜单时变量已完成赋值
$EmbeddedPyIcoB64 = @'
AAABAAsAQEAAAAEACAAoFgAAtgAAADAwAAABAAgAqA4AAN4WAAAgIAAAAQAIAKgIAACGJQAAGBgAAAEACADIBgAALi4AABAQAAABAAgAaAUAAPY0AAAAAAAAAQAgAC41AABeOgAAQEAAAAEAIAAoQgAAjG8AADAwAAABACAAqCUAALSxAAAgIAAAAQAgAKgQAABc1wAAGBgAAAEAIACICQAABOgAABAQAAABACAAaAQAAIzxAAAoAAAAQAAAAIAA
AAABAAgAAAAAAAASAAAAAAAAAAAAAAABAAAAAAAAAAAAAJZqNgCYazYAmmw2AJ1uNgCWbDkAn3A3AJ5xOwChcDcApHI3AKZ0NwCpdTcArHc3AK14NwChcjkApHM4AKN0OwCndTgAoXM8AKN0PACldj0AqnY5AKt4OgCueTgArXo9ALB5OACxezwAsXw9AJpxQACedUQAonZBAKR3QQCgdkUApnhBAKJ4RQCleUUAqHhAAKp8RgCtf0cAoXpKAKN8
TgClfU4Aq31IAK1+SACof04AsH9DAK6ASACqgE4ArYBMALaBQwCygUYAtIJGALaERwCxgkgAtINIALKESwC1hEoAs4ZOALiHTQC6iU8AqYZcALKGUQC1h1EAuIlQALmMVgC3jVkAuo5YALmPXAC8kFoAvpJdALWOYAC1kWUAuJJlALqWawC+l2kAu6B/AMGVYQDBl2UAwJxxAMWecADAn3gAxqByAMKjfgA5yv4APMr9ADvM/wA9zf4AP9D/AEHL
/gBCzf0ARc3+AE3O/gBRz/4AQdH+AETS/gBF1f4ASNP+AE7R/gBI1v4ATNf+AEnY/wBM2v4ATdz/AFHR/gBW0v4AVdb9AFzT/gBb1f4AXdT+AFDa/gBW2f4AUN3+AFXe/gBY2f4AX9j+AFrc/gBc3v4AYdX+AGTV/gBq1v4Abdf+AGLZ/gBk2v4Aadj+AGvd/gBt3v4Adtn9AHXc/gB52v4Afd7+AF/g/gBm4v4Ae+b+AH7m/gDGqIQAyaqEAM+t
hQDApogAwaiLAMqsiQDErJAAz7KQAM60lgDStJEAg939AIXd/gCB5/4AieH+AI/i/gCN5P4AkeH+AJDl/gCZ5/4AnOb+AP+dUQD/r3EA/8GRAP/SsQD/5dEA////AAAAAAAvAwAAUAQAAHAGAACQCQAAsAoAAM8MAADwDgAA/yASAP8+MQD/XFEA/3pxAP+XkQD/trEA/9TRAP///wAAAAAALwAOAFAAFwBwACEAkAArALAANgDPAEAA8ABJAP8R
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
CwsKCgoKCQkPUAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAOhkZGRkXDRcMDAwLCwsLCwoKCgkkhgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACIOxoZFw0NDQwMFQsVCwsLESZOAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAj1FFPzgzMjI1
OUFKhwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAD/////////////////////////////////////////////
////////////4AP///////4AAH//////+AAAH//////wAAAP//////AAAwf/////4AAHh//////gAAfH/////+AAB8f/////4AADh//////gAAAH/////+AAAAf/////4AAAB//////gAP///////+AA///////AYAAAAAf//wBgAAAAAf//AGAAAAAA//4AYAAAAAB//ABgAAAAAH/8AGAAAAAAP/wAYAAAAAA/+ABgAAAAAD/4AHAAAAAAH/gA
MAAAAAAf+AA4AAAAAB/4AB4AAAAAH/gAD///gAAf+AAD///wAB/4AAAAAHgAH/gAAAAAHAAf+AAAAAAMAB/4AAAAAAwAH/gAAAAABgAf/AAAAAAGAD/8AAAAAAYAP/4AAAAABgA//gAAAAAGAH//AAAAAAYA//+AAAAABgD//+AAAAAGA///////AAf///////8AB//////gAAAH/////+AAAAf/////4AAAB//////hwAAH/////+PgAAf/////
4+AAB//////j4AAH/////+HAAA//////8AAAD//////4AAAf//////wAAH///////4AD/////////////////////////////////////////////////////////ygAAAAwAAAAYAAAAAEACAAAAAAAgAoAAAAAAAAAAAAAAAEAAAAAAAAAAAAAlmo2AJhrNgCZbDYAnW42AJltOACcbjgAn3A3AJ5wOQChcDcApHI3AKZ0NwCpdTcArHc3AK14
NwChcjgApHM6AKV1PACreDkArXg5AK16PQCweTgAsX0+AJtyQACpeUAArXxAAKx+RwCqfkkAsX9DAK+BSQCtgU0AtIBBALKBRQC2g0cAsYJLALaGSwCzhU4AuIdNALqJTwCug1AArIRVAKqGXAC5ilEAuoxUALGJWgCwi18AsoxfALSNXwC6jlkAuI9fALuQXAC1j2AAtpJmALmRYgC/lWIAuZNnALqUZwC9lmcAtZRuALiWbgC1lnIAu5pyAL2b
cQC8nXcAwJViAMCXZgDBmGcAxJ1tAMCfdwDFoXUAyqZ7ADnK/gA9yv4AO8z/AD3N/gA/0P8AQsz+AEXO/gBIzv4ATc7+AEHR/gBE0/4ARdX+AEnQ/gBI1v4AT9b+AEnY/wBM2v8ATtz+AFHS/gBU0P4AUdX+AFfU/gBZ0v4AX9P/AFrU/gBc1v4AV9n+AFLd/gBZ2f4AXdj+AGTU/gBo1/4Abdf+AGLb/gBm2f4AY9z+AGTc/gBq2f4Ab9n+AHDZ
/gB13f4AeNr+AHnf/gB+3f4AYuH+AHLg/gB14f4Af+H+AHjk/gDGqIUAyKqGAMKpjADNrogAy66MANKyjQDErJAAzrOSANe7mgCA3f4Aht7+AILg/gCF4f4AjOT+AIfo/gCL6P4AkeP+AJHk/gCZ5/4AnOb+AJ3o/gCa7P4A//bRAP///wAAAAAALxQAAFAiAABwMAAAkD4AALBNAADPWwAA8GkAAP95EQD/ijEA/51RAP+vcQD/wZEA/9KxAP/l
0QD///8AAAAAAC8DAABQBAAAcAYAAJAJAACwCgAAzwwAAPAOAAD/IBIA/z4xAP9cUQD/enEA/5eRAP+2sQD/1NEA////AAAAAAAvAA4AUAAXAHAAIQCQACsAsAA2AM8AQADwAEkA/xFaAP8xcAD/UYYA/3GcAP+RsgD/scgA/9HfAP///wAAAAAALwAgAFAANgBwAEwAkABiALAAeADPAI4A8ACkAP8RswD/Mb4A/1HHAP9x0QD/kdwA/7HlAP/R
8AD///8AAAAAACwALwBLAFAAaQBwAIcAkAClALAAxADPAOEA8ADwEf8A8jH/APRR/wD2cf8A95H/APmx/wD70f8A////AAAAAAAbAC8ALQBQAD8AcABSAJAAYwCwAHYAzwCIAPAAmRH/AKYx/wC0Uf8AwnH/AM+R/wDcsf8A69H/AP///wAAAAAACAAvAA4AUAAVAHAAGwCQACEAsAAmAM8ALADwAD4R/wBYMf8AcVH/AIxx/wCmkf8Av7H/ANrR
/wD///8AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAG9gW1NNTU1TWWWCAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAIVbUFBQS0tLSkpJSUlHSGUAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAdVJRUVFQUEtLSktKSU1aTEdPAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAVFJSUVFRUFBLS0tKUwAAAE5HgQAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAB1VFJSUlFRUVBQS0tKbAAAAG1HZwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAB0VlRSUlJRUVFQUEtLXwAAAF9JZwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAB0VlZUUlJSUVFRUEtLS2mJZkpJbQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAB0VlZWVFJSUlFRUVBQS0tKS0pJbgAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAB0V1ZWVlRSUlJUZGRkZGRgX19fggAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAB1V1ZWVlZSUlJkAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA3KCgoPwB1V1dXVlZUVlJVdoSEhIODg4OBgXZycnKBAAAAAAAAAAAAAAAAAAAARBAJBwcHLQB1WFdXVlZWVlJSUlJRUVBQUEtLSkpKSUlJR1oA
AAAAAAAAAAAAAAB8CgoPCQcHLgB1WFhXVldWVlZUUlJSUlBRUEtLS0pKSklJSUdOAAAAAAAAAAAAAAAaCgoKDwkHLgB3WFhXV1dWVlZWUlJSUlFRUFBQS0tKSklJSUlHXgAAAAAAAAAAAH8LCwoKCg8JLwB3WFhYWFdWV1ZWVFZSUlJSUFFQS0tLSkpJSUlHSAAAAAAAAAAAADUMCwoKCg8KLACHWFhYWFdXV1dWVlRSUlJSUVFRUEtLS0pKSklJ
R3AAAAAAAAAAACIMDAsLCgoJGwAAYmJYWFhXV1dWVlRWUlJSUlFRUFBLS0tKSklJSV0AAAAAAAAAABkMDAsLCwoKEAAAhmJiWFhXV1dXVlZWVFJSUlFRUVBQS0tLSkpJSVMAAAAAAAAAABQNDAwLCwoKCi8AAI1zYlhYWFdXVlZWVlRUUlJRUVFQUEtLSktKSU0AAAAAAAAAABINDAwMCwsLCgo+AAAAAAAAAAAAAAAAAAAAinVVUVFRUFBLS0pK
SkwAAAAAAAAAABMNDQwMDAsLCwoJJ3gAAAAAAAAAAAAAAAAAAAAAa1FRUVBQS0tLSkwAAAAAAAAAABQNDQwNDAwLCwsKCgkPDw8ICAgIBgYFBQUXKQAAAGNRUVFQUEtLS00AAAAAAAAAABYODQ0MDQwMCwsLCgoPDwkJBwcEBAQDAwMCAgV+AIxRUVFRUEtLS1MAAAAAAAAAACMODg0NDQwMDAsLCgoKDw8JBwcHBAQDBAMCAgIXAABVUlFRUVBL
S1wAAAAAAAAAAEEVDg4NDQ0MDAwLCwsKCgoJCQcHBwQEBAMDAwIBegBkUlJRUVBQS20AAAAAAAAAAIAVFQ4ODQ0MDQwMCwsLCgoPDwkHBwcEBAQDAwMCPABqUlJSUVFQUIsAAAAAAAAAAAAmFRUVDg0NDQwMDAsLCgoKDwkJCQcHBAQDBAMDOgBqVFRSUVFRWwAAAAAAAAAAAAAAFhUVDg4NDQwMDAwLCwoKCg8PCQcHBwQEBAMDOgBrVlRSUlJR
iQAAAAAAAAAAAAAAACEVFQ4ODQ0NDAwMCwsLCgoKDwcHBwcEBAMDOgBrVFRSUlJxAAAAAAAAAAAAAAAAAAB9Q0JCQUE5OTk5OTg4ODgzEQ8JBwcHBAQEOgB0YWFha4wAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAHgoPBwkHBwQEOwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAB7QUE5OTk5ODg1EQoPCQcJBwcEOwAAAAAAAAAA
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
BwcMBQAAAAAAAAAAAAAAAAAAAAAAAAAAGCJJGQsJCQkJBwccAAAAAAAAAAAAAAAAAAAAAAAAAAAAIBAPCwoJCQ4VIQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAABYVlYAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA/////////////////+AH///A
A///wBv//4AZ//+AAf//gAP//IB///AAAA/gAAAP4AAAB+BAAAfgQAAHwDAAB8AAHAfgAAIH4AACB+AAAgfgAAAH8AAAD/wAAR//wAP//4AD//+YA///mAP//8AD///gB////H////////////8oAAAAGAAAADAAAAABAAgAAAAAAKACAAAAAAAAAAAAAAABAAAAAAAAAAAAAJhrNgCabDYAnW42AJ9wNwCacD4AoXE3AKRzNwCmdDcAqHU3AKx3
NwCueDcAoXE5AKV0OQCpdjkAr3w/ALJ+PwCpekMArn5DAKl8RgCwf0IArIBKALOCRgCxgkkAtYVLALOETQCrg1MAr4dYAK6JXQCxh1UAtopVALuOVwC0i1oAtoxaALCLXwCyjF8AuY5aALyPWgC8kFoAuJBfAK+OZgC6k2QAu5huALeefQC5n30AuqB9AL2hfQDBl2UAwZhmAMWebwDHoXMAOsv+AD3N/gBFzf4AQdH+AETT/gBF1f4AS9D+AE3Q
/gBJ1v4ATNT+AEnY/gBM2v4ATdz+AFLR/gBQ1f4AVNT+AFjV/gBT3f4AWtr+AF/b/gBh1f0AZtb+AGfe/gBp2f4Abdv+AGje/gBu3f4Acdj9AH/b/gBq4P4AcuP+AHvg/AB+4vwAu6SFAMSohgDProcAyq+PANGzjwDNspAAzbOUAMe8pQDFvagAiN/+AIfm+wCD4f0AgOT8AJ7i9ACV4f4AkeT+AJbn/gCZ5f4AoOHwAKLr+wB4/xEAiv8xAJz/
UQCu/3EAwP+RANL/sQDk/9EA////AAAAAAAmLwAAQFAAAFpwAAB0kAAAjrAAAKnPAADC8AAA0f8RANj/MQDe/1EA4/9xAOn/kQDv/7EA9v/RAP///wAAAAAALyYAAFBBAABwWwAAkHQAALCOAADPqQAA8MMAAP/SEQD/2DEA/91RAP/kcQD/6pEA//CxAP/20QD///8AAAAAAC8UAABQIgAAcDAAAJA+AACwTQAAz1sAAPBpAAD/eREA/4oxAP+d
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
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAH///wI/3/8IRMz/Dz/M/xQ3x/4XN9L+FzzO/hU80v8R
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
QtL+0ELR/tBA0f7QQND+0D/Q/tA/0P7QPs/+0D7P/tA+zf7QPc3+0D3M/tA8zP7QOsv+0DrL/tA5y/7QOcr+0TjK/sY5yf6cNsj+TzbI/g4AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAqn8/DKJxN4WicDbyoXE3/6FwN/+gcDf/n3A3/55vN/+ebzf/nW428J1vNzdL3P4s
TNv+6Uzb//9M2v//S9r//0rZ//9K2f//Sdj//0nY//9I1///R9f//0fW//9G1v//RtX//0XV//9E1P//RNP//0PT//9C0v//QtL//0HR//9B0f//QND//z/Q//8/z///Ps///z7O//89zv//Pc3//zzN//87zP//O8z//zrL//85yv//Ocr//zjJ/vM3yP6pOcz/KAAA/wEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAf38/BKRzN3Oicjb2o3E3/6JxN/+hcTf/oXA3/6BwN/+fcDf/nm83/55uN/Cdbzc3Udz+LE3b/ulN2///TNv//0za//9L2v//Stn//0rZ//9J2P//Sdj//0jX//9H1///R9b//0bW//9G1f//RdX//0TU//9E0///Q9P//0LS//9C0v//QdH//0HR//9A0P//P9D//z/P//8+z///Ps7//z3O//88zf//PM3//zvM//87y///
Osv//znK//85yv//OMj+/jfI/sU5zP8oAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAKFwNTSkczfipHI3/6NyN/+jcTf/onE3/6FxN/+gcDf/oHA3/59wN/+ebjfwnW83N1Hc/ixN3f7pTdz//03b//9M2///TNr//0va//9K2f//Stn//0nY//9J2P//SNf//0fX//9H1v//Rtb//0XV//9F1f//
RNT//0TT//9D0///QtL//0LS//9B0f//QdH//0DQ//8/0P//P8///z7P//8+zv//Pc7//zzN//88zP//O8z//zvL//86y///Ocr//znK//84yP7+N8n+qzPM/w8AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAJlmMwWmcjaVpXM3/qVzN/+kcjf/o3I3/6NxN/+icTf/oXE3/6BwN/+gcDf/n2838KJvNzdR3P4s
Tt3+6U7c//9N3P//Tdv//0zb//9M2v//S9r//0rZ//9K2f//Sdj//0jY//9I1///R9f//0fW//9G1v//RdX//0XU//9E1P//RNP//0PT//9C0v//QtL//0HR//9B0f//QND//z/Q//8/z///Ps///z7O//89zf//PM3//zzM//87zP//O8v//zrL//85yv//Ocr//zfJ/vY3x/5cAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAACleDQipnM23KZzN/+lczf/pXM3/6RyN/+jcjf/o3E3/6JxN/+hcTf/oHA3/59vN/Cibzc3Tdv+K0/c/uhP3f//Ttz//03c//9N2///TNv//0za//9L2v//Stn//0rZ//9J2P//SNj//0jX//9H1///R9b//0bV//9F1f//RdT//0TU//9E0///Q9P//0LS//9C0v//QdH//0HR//9A0P//P9D//z/P//8+z///Ps7//z3N//88zf//
PMz//zvM//87y///Osv//znK//85yv//OMn+ujbI/g4AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAqHU2VaZzN/mndDf/pnM3/6VzN/+lczf/pHI3/6NyN/+jcTf/onE3/6FxN/+gcDfxnm00OlLe/h9P3v7dT93//0/d//9O3P//Tdz//03b//9M2///S9r//0va//9K2f//Stn//0nY//9I2P//SNf//0fW//9H1v//
RtX//0XV//9F1P//RNT//0TT//9D0///QtL//0LS//9B0f//QdH//0DQ//8/0P//P8///z7O//8+zv//Pc3//zzN//88zP//O8z//zrL//86y///Ocr//znJ/u03y/43AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA//8AAal0NoyodTf/p3Q3/6d0N/+mczf/pXM3/6VzN/+kcjf/o3I3/6NxN/+icTf/oXA2959wNktV1P8M
UN7+u1De//9P3f//Tt3//07c//9N3P//Tdv//0zb//9L2v//S9r//0rZ//9K2f//Sdj//0jY//9I1///R9b//0fW//9G1f//RdX//0XU//9E1P//RNP//0PT//9C0v//QtL//0HR//9B0f//QND//z/Q//8/z///Ps7//z3O//89zf//PM3//zzM//87zP//Osv//zrL//85yv79OMv+bQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAL9/PwipdDa1qXU3/6h1N/+ndDf/pnQ3/6ZzN/+lczf/pXM3/6RyN/+jcjf/o3E3/6FxN/6hcDd4////AU/e/m1Q3v76UN7//0/d//9O3f//Ttz//03c//9N2///TNv//0va//9L2v//Stn//0rZ//9J2P//SNf//0jX//9H1v//Rtb//0bV//9F1f//RdT//0TU//9E0///Q9P//0LS//9C0v//QdH//0HR//9A0P//P9D//z/P//8+zv//
Pc7//z3N//88zf//PMz//zvM//86y///Osv//znK/Z9Vqv8DAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACueDUTqXU2zql1N/+pdTf/qHU3/6d0N/+mdDf/pnM3/6VzN/+lczf/pHI3/6NyN/+icTf/onE2u6NtNg5N3f4XT93+uVDd/v5Q3v//T93//07d//9O3P//Tdz//03b//9M2///S9r//0va//9K2f//Sdj//0nY//9I1///
SNf//0fW//9G1v//RtX//0XV//9F1P//RNT//0TT//9D0///QtL//0LS//9B0f//QNH//0DQ//8/0P//P8///z7O//89zv//Pc3//zzN//88zP//O8z//zrL//85y/6+RdD+CwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAqnc7Hqp1N92qdjf/qXU3/6h1N/+odTf/p3Q3/6Z0N/+mczf/pXM3/6VzN/+kcjf/o3I3/6JxN/GicjZQ
AAAAAVDf/ilP3v62T97++VDe//9P3f//Tt3//07c//9N3P//Tdv//0zb//9L2v//S9r//0rZ//9J2P//Sdj//0jX//9I1///R9b//0bW//9G1f//RdX//0XU//9E1P//Q9P//0PT//9C0v//QtL//0HR//9A0f//QND//z/P//8/z///Ps7//z3O//89zf//PM3//zzM//87zP//Osv+0TzO/hUAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAKl1NCerdjblq3Y3/6p2N/+pdTf/qHU3/6h1N/+ndDf/pnQ3/6ZzN/+lczf/pXM3/6RyN/+jcjf/onE3yqFvNykAAAABVOb+FU/f/mpQ3v6/T93+50/d/vVN3P75Tdz++Uzb/vlM2/75S9r++Ura/vlK2f75Sdn++UnY/vlI2P75R9f++UfX/vlG1v75Rtb++UXV/vxF1f//RdT//0TU//9D0///Q9P//0LS//9C0v//QdH//0DQ//9A0P//
P8///z7P//8+zv//Pc7//z3N//88zf//O8z//zvL/ts/0f4cAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACrdjUrq3c26at3N/+rdjf/qnY3/6l1N/+odTf/qHU3/6d0N/+mdDf/pnM3/6VzN/+lczf/pHI3/6JxN/6jcTbDn283QJFtJAcA//8BVd3uD1Ph/itN2v5FTtv+Tk7b/k5O2/5OTtv+Tkvb/k5L2/5OS9v+TkvX/k5L1/5O
R9f+TkfX/k5H1/5OR9f+TkbV/1BF1/9gRdT+i0TV/slF1P73RNT//0PT//9D0///QtL//0LS//9B0f//QND//0DQ//8/z///Ps///z7O//89zv//Pc3//zzN//87zP7fP8//IAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAArXk5LKx3Numsdzf/q3c3/6t2N/+qdjf/qXU3/6h1N/+odTf/p3Q3/6Z0N/+mczf/pXM3/6VzN/+kcjf/
o3I3/6FwNumhcDajoHE2Xp9wODufbzUwoG43LqBuNy6gbjcuoG43LqBuNy6bbjcum243LptuNy6bbjcum243LptuNy6baTculWk3LpprNSaZZjMUfz8/BAB//wJF0P4WQ9X+aUPT/uFE0///Q9P//0PT//9C0v//QdH//0HR//9A0P//QND//z/P//8+z///Ps7//z3O//89zf//PMz+4D3I/iEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAKx5OSisdzfmrXc3/6x3N/+rdzf/q3Y3/6p2N/+pdTf/qHU3/6h1N/+ndDf/pnQ3/6ZzN/+lczf/pHM3/6RyN/+jcjf/onE3/6FwNvugcTfxn2837J9vN+uebzfrnm43651uN+udbTbrnG0265ttNuubbDbrmmw265prNuuYazbrl2s265hqNuqWazXklmk1zZVpNpaXazdAkW1IB1Wq/wNE0v5KRNP95ETU//9D0///Q9L//0LS//9B0f//
QdH//0DQ//9A0P//P8///z7P//8+zv//Pc7//z3N/tw90/4dAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACvdzcgrng33q14N/+tdzf/rHc3/6t3N/+rdjf/qnY3/6l1N/+odTf/qHU3/6d0N/+mdDf/pnM3/6VzN/+kczf/pHI3/6NyN/+icTf/onE3/6FxN/+gcDf/oHA3/59vN/+ebzf/nm83/51uN/+cbjb/nG02/5ttNv+abTb/
mmw2/5lsNv+Yazb/mGs2/5drNv+Wajb/lmk27JRoNYuTazUTVf//A0TV/nRE1P76RNT//0PT//9D0v//QtL//0HR//9B0f//QND//0DQ//8/z///Ps///z7O//89zf7UN8f+FwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAsn8zFK54N9CueDf/rXg3/613N/+sdzf/q3c3/6t2N/+qdjf/qXU3/6h1N/+odTf/p3Q3/6Z0N/+mczf/
pXM3/6RzN/+kcjf/o3I3/6JxN/+icTf/oXE3/6BwN/+gcDf/n283/55vN/+ebzf/nW43/5xuNv+cbTb/m202/5ptNv+abDb/mWw2/5hrNv+Yazb/l2s2/5ZqNv+Uajb6lGg2kplmMwpG0/4dRNT+00TU//9E0///Q9P//0PS//9C0v//QdH//0HR//9A0P//QND//z/P//8+z///Ps3+xTbI/g4AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAKlxOAmveDi2r3g3/654N/+teDf/rXc3/6x3N/+rdzf/q3Y3/6p2N/+pdTf/qHU3/6h1N/+ndDf/pnQ3/6ZzN/+lczf/pHM3/6RyN/+jcjf/onE3/6JxN/+hcTf/oHA3/6BwN/+fbzf/nm83/55vN/+dbjf/nG42/5xtNv+bbTb/mm02/5psNv+ZbDb/mGs2/5hrNv+Xazb/lmo2/5VpNfGVaTZLVar/A0TV/pVF1f//RNT//0TT//9D0///
Q9L//0LS//9B0f//QdH//0DQ//8/0P//P8///z7P/qszzP8FAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAD//wABr3g3iq95OP+veDf/rng3/614N/+tdzf/rHc3/6t3N/+qdjf/qnY3/6l1N/+odTf/qHU3/6d0N/+mdDf/pnM3/6VzN/+kczf/pHI3/6NyN/+icTf/onE3/6FxN/+gcDf/oHA3/59vN/+ebzf/nm83/51uNv+cbjb/
nG02/5ttNv+abTb/mmw2/5lsNv+Yazb/mGs2/5drNv+Wajb/lGo1oZlmMwVG1f5iRdX+/EXV//9E1P//RNP//0PT//9C0v//QtL//0HR//9B0f//QND//z/Q//8+z/6CAAD/AQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAK95NlCveDf3r3k4/694N/+ueDf/rXg3/613N/+sdzf/q3c3/6p2N/+qdjf/qXU3/6h1N/+odTf/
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
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAP//////////////////////////////////////////////4AP///////4AAD//////+AAAD//////wAAAH/////+AAAAf/////wAAAA//////AAAED/////8AAA4P/////wAADA//////AAAAD/////8AAAAP/////wAAAA//////AAAAD/////8AA
AAP///+AAAAAAAf//wAAAAAAAf/+AAAAAAAAf/wAAAAAAAB//AAAAAAAAD/4AAAAAAAAP/gAAAAAAAAf+AAAAAAAAB/wAAAAAAAAH/AAAAAAAAAP8AAAAAAAAA/wAAAAAAAAD/AAAAAAAAAP8AAAAAAAAA/wAAAAAAAAD/AAAAAAAAAP8AAAAAAAAA/wAAAAAAAAD/AAAAAAAAAP8AAAAAAAAA/4AAAAAAAAH/gAAAAAAAAf+AAAAAAAAB/8AAAA
AAAAP/wAAAAAAAA//gAAAAAAAH//AAAAAAAA///AAAAAAAH////AAAAD/////8AAAAP/////wAAAA//////AAAAD/////8AAAAP/////wIAAA//////BwAAD/////8CAAAP/////wAAAA//////AAAAH/////+AAAA//////8AAAH//////8AAB///////+AA///////////////////////////////////////////////KAAAADAAAABgAAAA
AQAgAAAAAACAJQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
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
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAD//wABkW02Dp9qNRiYcDIZmHAyGZlyMxRPz98QS9n+xUva//9K2f//Sdj//0jX//9H1///R9b//0bV//9F1f//Q9P+2kPQ+TE/0f4cP9H+HD/R/hw/0f4cP9H+HD/R/hw/0f4cP9H+HDzO/hU///8EP7//BD+//wQ/v/8EVar/AwAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAJ1tPBWhbzdyn3A3wZ5uNtadbzbXnW4215xuNatxqaAbTNr+xUva//9L2v//Stn//0nY//9I1///R9f//0fW//9G1f//RdT/8ETU/q5D0/6mQ9L+pkLS/qZA0P6mQND+pj7Q/qY+z/6mPc3+pj3N/qY7zf6mO8z+pjrM/qY6y/6nOMn+njjL/m01yf4m
AP//AgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAoHE4G6NyNqyhcTf6oXA3/6BwN/+fbzf/nm83/51uN8t3oZAeTNr+xUzb//9L2v//S9r//0rZ//9J2P//SNf//0fX//9G1v//RtX//0XV//9E1P//Q9P//0LS//9C0v//QdH//0DQ//8/0P//Ps///z7O//89zf//PM3//zvM//86y///Osv//zjK/vw3yP7Y
N8f+XDPM/wUAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAC2bUgHpXI2kaJyNvyjcTf/onE3/6FwN/+gcDf/n283/55uN8t3oZAeTdz+xU3c//9M2///S9r//0rZ//9K2f//Sdj//0jX//9H1///Rtb//0bV//9F1P//RNT//0PT//9C0v//QtL//0HR//9A0P//P9D//z7P//8+zv//Pc3//zzN//87zP//Osv//zrL//85yv//
N8n+6jfH/lMA//8BAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACncjQ6pXM36qRyN/+jcjf/o3E3/6JxN/+hcDf/oHA3/59vN8t/oZAeTtz+xU7c//9N2///TNv//0va//9K2f//Stn//0nY//9I1///R9f//0bW//9G1f//RdT//0TU//9D0///QtL//0LS//9B0f//QND//z/P//8+z///Ps7//z3N//88zf//O8z//zrL//86y///
Ocr//zjJ/8w2yP4cAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAH9/AAKmdDeKpnM3/qVzN/+kcjf/o3I3/6JxN/+icTf/oXA3/59vN8t7nowdTtz+wk/d//9O3P//Tdv//0zb//9L2v//Stn//0rZ//9J2P//SNf//0fW//9G1v//RtX//0XU//9E1P//Q9P//0LS//9C0v//QdH//0DQ//8/z///Ps///z7O//89zf//PM3//zvM//86y///
Ocr//znJ/vo4yf5kAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAJ9vLxCodDbFp3Q3/6Z0N/+lczf/pHI3/6NyN/+icTf/onE3/6FwNtGTiWIaUN3+qE/d//9O3f//Ttz//03b//9M2///S9r//0rZ//9K2f//Sdj//0jX//9H1v//Rtb//0bV//9F1P//RNT//0PT//9C0v//QtL//0HR//9A0P//P8///z7P//89zv//Pc3//zzN//87zP//
Osv//znK//85yf6tSNr+BwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAKd4NSaodDbkqHU3/6d0N/+mdDf/pXM3/6RyN/+jcjf/onE3/6FxNuajczYqT93+Y0/e/vlP3f//Tt3//07c//9N2///TNv//0va//9K2f//Sdj//0nY//9I1///R9b//0bW//9F1f//RdT//0TU//9D0///QtL//0HR//9B0f//QND//z/P//8+z///Pc7//z3N//88zP//
O8z//zrL//85yv7WOsT+GgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAKp3NzypdjbyqXU3/6h1N/+ndDf/pnQ3/6VzN/+kcjf/o3I3/6NxN/qhcDVoVNryFVDe/q5P3v78T93//07d//9N3P//Tdv//0zb//9L2v//Stn//0nY//9J2P//SNf//0fW//9G1v//RdX//0XU//9E0///Q9P//0LS//9B0f//QdH//0DQ//8/z///Ps///z3O//89zf//
PMz//zvM//85yv7qPM3+LgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAKt1NUyqdjf4qnY3/6l1N/+odTf/p3Q3/6Z0N/+lczf/pHI3/6NyN/+icTfMpXA8Ik/k/h1Q3/6ST97+40/d/vpO3P7+Tdz//03b//9M2v//S9r//0rZ//9J2P//Sdj//0jX//9H1v//Rtb//0XV//9F1P//RNP//0PT//9C0v//QdH//0HR//9A0P//P8///z7O//89zv//
Pc3//zzM//86y/7zOcn+PgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAKt4NlWqdjb7q3Y3/6p2N/+pdTf/qHU3/6d0N/+mdDf/pXM3/6RyN/+jcTf9onE2s6BuNy5msrIKTdv5K1Hf/lhO3f5yTdz+dk3c/nZL2v52S9r+dkva/nZJ2P52Sdj+dkfY/nZH1f52RtT/eEXU/otE1f66RNT+70TT//9D0///QtL//0HR//9B0f//QND//z/P//8+zv//
Pc7//z3N//88zP72Osv+RgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAKt2OFasdjb7q3c3/6t2N/+qdjf/qXU3/6h1N/+ndDf/pnQ3/6VzN/+kcjf/onE3/qNxN96icDaaoXA1aJ9xN1iebzdXnm83V55vN1ebbDRXm2w0V5tsNFeYbDRXmGw0V5hpNFeWazdTlGo3PJRqPxhIyOwORtP+TEPT/s9E0/7+Q9P//0LS//9B0f//QNH//0DQ//8/z///
Ps7//z3O//87zP73Pcn7RwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAK14N06tdzf5rHc3/6t3N/+qdjf/qnY3/6l1N/+odTf/p3Q3/6Z0N/+lczf/pHI3/6NyN/+icTf/oXA3/aBwNvufbzb7nm42+51uNvucbTb7nG01+5tsNfuabDX7mWs1+5hrNfuXazb6lmo18ZZpNc2UajVumXdED0bT/jpE0/7gRNP//0PT//9C0v//QdH//0DR//9A0P//
P8///z7O//89zf70O8v/QAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAK95Nj2udzbzrXg3/6x3N/+rdzf/qnY3/6p2N/+pdTf/qHU3/6d0N/+mczf/pXM3/6RyN/+jcjf/onE3/6FxN/+hcDf/oHA3/59vN/+ebzf/nW42/5xuNv+bbTb/mm02/5lsNv+YbDb/mGs2/5drNv+VajX3lWk2jHV1Yg1F1P6FRNP+/kTT//9D0///QtL//0HR//9A0P//
P9D//z/P//89zf7tPcv+MgAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAK54NSaueDbkrng3/614N/+sdzf/q3c3/6t2N/+qdjf/qXU3/6h1N/+ndDf/pnM3/6VzN/+kcjf/o3I3/6JxN/+hcTf/oXA3/6BwN/+fbzf/nm83/51uNv+cbjb/m202/5ptNv+ZbDb/mGw2/5hrNv+Xajb/lWo28JRqNUhE1P88RdT/8ETU//9E0///Q9P//0LS//9B0f//
QND//z/Q//8+zv7dQc3+HwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAKp3Mw+veDjDr3k3/654N/+teDf/rHc3/6t3N/+qdjf/qnY3/6l1N/+odTf/p3Q3/6ZzN/+lczf/pHI3/6NyN/+icTf/oXE3/6FwN/+gcDf/n283/55vN/+dbjb/nG42/5ttNv+abTb/mWw2/5hsNv+Yazb/lmo2/5VpNpFN0O8hRtT+3kXV//9E1P//RNP//0PT//9C0v//
QdH//0DQ//8/0P6+P9T/DAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAP//AAGxeTeAsHg4/a95N/+ueDf/rXg3/6x3N/+rdzf/qnY3/6p2N/+pdTf/qHU3/6d0N/+mczf/pXM3/6RyN/+jcjf/onE3/6FxN/+hcDf/oHA3/59vN/+ebzf/nW42/5xuNv+bbTb/mm02/5lsNv+YbDb/mGs2/5ZqNrJavdUfRdX+10bV//9F1f//RNT//0TT//9D0v//
QtL//0HQ/v5A0P6DAP//AQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACxeTcusXk34LB5OP+veTf/rng3/614N/+sdzf/q3c3/6p2N/+pdjf/qXU3/6h1N/+ndDf/pnM3/6VzN/+kcjf/o3I3/6JxN/+hcTf/oHA3/6BwN/+fbzf/nm83/51uNv+cbjb/m202/5ptNv+ZbDb/mGw2/5drNrdfv88gR9b+10fW//9G1f//RdX//0TU//9D0///
Q9L//0HS/ulA0P43AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAB/fz8EsXk3c7B5N/aweTj/r3k3/654N/+teDf/rHc3/6t3N/+qdjf/qnY3/6l1N/+odTf/p3Q3/6ZzN/+lczf/pHI3/6NyN/+icTf/oXE3/6FwN/+gcDf/n283/55vN/+dbjb/nG42/5ttNv+abTb/mWw2/5lrNrdfv88gSNb+10fX//9H1v//RtX//0XV//9E1P//
Q9P+/EPS/pRI2v4HAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAqn8/DLJ6OH+weTjrsHk4/695N/+ueDf/rXg3/6x3N/+rdzf/qnY3/6p2N/+pdTf/qHU3/6d0N/+mczf/pXM3/6RyN/+jcjf/onE3/6FxN/+gcDf/oHA3/59vN/+ebzf/nW42/5xuNv+bbTb/mm02/5lsNrdfv88gSNf+10jX//9H1///Rtb//0bV//9E1P78
RNP+tkTU/x4AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAANR/KgayeTg/sXk4ka95N7uveDfBrng3wa12N8GrdjfBqnY3wap1N8GpdTfBp3Q3wad0N8GmdDfBpXI3waVyN8GjcTfBonI2yaJxNvehcTf/oHA3/6BwN/+fbzf/nm83/51uNv+cbjb/m202/5psNrddu8weStf+xEnX/ulI1/7pR9b+6EbV/tNG1f6G
SNH+HAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA/39/ArJ/Mwqqfz8Mqn8/DKp/Pwyqfz8MqXkwFbF5NxexeTcXsXk3F6Z5NxemeTcXpnk3F6Z5NxembjcXpnA1NKNxN+KicTf/oXE3/6BwN/+gcDf/n283/55vN/+dbjb/nG42/5psNrd/lH8MS9X+JUXW/ixF1v4sSNr+KkfW/hlV//8D
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAC5cy4Lq3Y2lqt2N8GrdjfBqnU3wal1N8GndDfBp3Q3waZ0N8GlcjfBpXI2yKRyNvejcjf/onE3/6FxN/+gcDf/oHA3/59vN/+ebzf/nW42/5xuNrefXz8IAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAC2fzYOrXc3xq14N/+sdzf/q3c3/6p2N/+pdjf/qXU3/6h0N/+ndDf/pnM3/6VzN/+kcjf/o3I3/6JxN/+hcTf/oHA3/6BwN/+fbzf/nm83/51uNrefXz8IAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACqdzMPrng3x654N/+tdzf9rHY20qt2Nq6pdTbgqXU3/6l1N/+odDf/p3Q3/6ZzN/+lczf/pHI3/6NyN/+icTf/oXE3/6BwN/+fcDf/n283/51vN7efXz8IAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACqdzMPr3g4x695N/+tdzbRrHk5KKp/KgaodDhEqXY26al2N/+odTf/qHQ3/6d0N/+mczf/pXM3/6RyN/+jcjf/onE3/6FxN/+gcDf/n3A3/55vN7efXz8IAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACqdzMPr3k4yLB5OP+weTiomWYzBQAAAAClcjMUrHY2zqp2N/+pdjf/qXU3/6h0N/+ndDf/pnM3/6VzN/+kcjf/o3I3/6JxN/+hcTf/oHA3/59vNrKRbUgHAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACyfzMKsXk3uLF6OP+veTjar3Y5Oq9/LxCseDdXrHY27qt3N/+qdjf/qXY3/6h1N/+odDf/p3Q3/6ZzN/+lczf/pHI3/6NyN/+icTf/oXE2/J9vNXv/AAABAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAD/AAABsHo4XrF6N/KweTj+sHk44655NsitdzfsrXg3/6x3N/+rdzf/qnY3/6l2N/+odTf/qHQ3/6d0N/+mczf/pXM3/6RyN/+icTf+onE2w59vNyAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAqXE4CbF5OG2weTjesHk4/bB5OP+veTf/rng3/614N/+sdzf/q3c3/6p2N/+pdTf/qHU3/6h0N/+ndDf/pnM3/6VyNvKjcjasoHA1KwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAKqqVQOxdjUrsns3eK96OLqveTfdrnk37q13Nvetdzf6rHY2+6p2NvupdTf5qXU286d1N+endDfMpHI2maV1N0qjbTYOAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA/wAAAaJzLgu0ezkfsng5Nax2NUesdzdTqnY3WKl1N1epdTdOqXU4P6lzNiqueDUTqqpVAwAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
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
R9f//0bV//9F1P//RNP//0LS//9B0f//QND//z/P//8+zv//PM3//zvM//86y///Ocn++jjI/n9V//8DAAAAAAAAAAAAAAAAAAAAAKRxOC2mdDfmpXM3/6RyN/+icTf/oXE3/6BxN5JQ3P6FTt3//03c//9M2///S9r//0rZ//9I1///R9b//0bV//9F1P//RNP//0LS//9B0f//QND//z/P//8+zv//PM3//zvM//86y///OMn+2DnF/h8AAAAA
AAAAAAAAAAAAAAAAqnY3WKh1N/qmdDf/pXM3/6RyN/+icTf/oXE2qVXW81lP3f72Tt3//03c//9M2///S9r//0rY//9I1///R9b//0bV//9F1P//RNP//0LS//9B0f//QND//z/P//89zv//PM3//zvM//86y/72N8r+SQAAAAAAAAAAAAAAAAAAAACqdjZ5qXU3/6h1N/+mdDf/pXM3/6RyN/+icTbci49zN1He/p1P3f72Tt3//03c//9M2///
S9r//0nY//9I1///R9b//0bV//9F1P//Q9P//0LS//9B0f//QND//z/P//89zv//PM3//zvL/v45zP5qAAAAAAAAAAAAAAAAAAAAAKt3N4mrdjf/qXU3/6h1N/+mdDf/pXM3/6NxN/2icjelh5F3MVLb+VdP3f6RTdz+oU3c/qFM2v6hStj+oUjX/qFI1/6hRtb+okXU/rRE1P7jQ9L+/kLS//9B0f//QND//z7P//89zv//PM3//zzN/nsAAAAA
AAAAAAAAAAAAAAAArXg3iqx3N/+qdjf/qXU3/6h1N/+mdDf/pXM3/6NyNvyicTfVoXA2n59xOI2ccTuOnHE7jppvOY6YbzmOlm05jpZsOY2VbTp7jHZLR1LC4DtE0/67Q9L+/kLS//9B0f//QND//z7P//89zv//O83+fAAAAAAAAAAAAAAAAAAAAACteTZ6rXg3/6x3N/+qdjf/qXU3/6h1N/+mdDf/pXM3/6RyN/+icTf/oXE3/6BwN/+ebzf/
nW42/5xtNv+abTb/mWw2/5drNv6VajXulWk1hU/D30BE0/7nQ9P//0LS//9B0f//QND//z7O/v48zv5uAAAAAAAAAAAAAAAAAAAAALB5N1iueDf6rXg3/6x3N/+qdjf/qXU3/6h1N/+mdDf/pXM3/6RyN/+icTf/oXE3/6BwN/+ebzf/nW42/5xtNv+abTb/mWw2/5hrNv+VajbwjHhQTEXU/rhE1P//Q9P//0LS//9B0f//P8/++T/P/1AAAAAA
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
'@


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
# uv 不读取 pip.ini / PIP_INDEX_URL; PyManager 安装时以命令行参数透传当前镜像源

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

# ======================= [8] uv 工具链菜单 =======================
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
        if ($sel -eq '0') { Show-MainMenu; return }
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
    Write-Host ' 用法: PyManager.ps1 auto'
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
    else { Write-Host ' uv 引擎  : 未安装 (主菜单 [8] 可安装, 包安装提速 10-100 倍)' -ForegroundColor DarkGray }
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




# ======================= PyManager: 库管理环境引导 (融合自 PyStation) =======================

$script:StationReady     = $false
$script:SourcePrechecked = $false
$script:PyDesc           = ''

# 缓存目录自适应: 脚本目录有 pip_cache 则优先, 否则用用户级 pip 缓存
$script:PipCacheDir = if (Test-Path (Join-Path $script:ScriptDir 'pip_cache')) {
    Join-Path $script:ScriptDir 'pip_cache'
} else {
    Join-Path $env:LOCALAPPDATA 'pip\Cache'
}

# 标记库管理子系统就绪 (解释器可用); 首次就绪时做一次当前源连通性预检
function Set-StationReady {
    param([switch]$SkipSourcePrecheck)
    $r = Invoke-PyCapture @('-c', "import sys, platform; print(platform.python_version() + '  -  ' + sys.executable)")
    if ($r.Ok -and $r.Output) { $script:PyDesc = $r.Output } else { $script:PyDesc = $script:Py }
    if (-not $script:SourcePrechecked -and -not $SkipSourcePrecheck) {
        $script:SourcePrechecked = $true
        $src0 = Get-CurrentPipSource
        if ($src0) { Test-SourceReachability $src0 }
    }
    $script:StationReady = $true
    return $true
}

# 库管理功能 (菜单 4-7) 前置引导: 当前解释器不可用时按 PATH -> 已注册版本 顺序兜底
function Ensure-StationEnv {
    if ($script:StationReady -and (Test-PythonAvailable)) { return $true }
    $script:StationReady = $false

    # 1) PATH 中的 python
    $script:Py = 'python'
    if (Test-PythonAvailable) { return (Set-StationReady) }

    # 2) 已注册版本 (PEP 514 注册表, PyVersions 部署后自动注册) 罗列选择
    $regs = @(Get-RegisteredPythons | Where-Object {
        $_.InstallPath -and (Test-Path (Join-Path $_.InstallPath 'python.exe'))
    })
    if ($regs.Count -gt 0) {
        Write-Host ""
        Write-Host "检测到已注册的 Python 版本:" -ForegroundColor Cyan
        for ($i = 0; $i -lt $regs.Count; $i++) {
            Write-Host ("  [{0}] {1,-6} {2}" -f ($i + 1), $regs[$i].Tag, (Join-Path $regs[$i].InstallPath 'python.exe'))
        }
        $pick = Read-Input "选择编号使用该版本进行库管理 (直接回车取消)"
        if ($null -ne $pick -and $pick -match '^[0-9]+$' -and [int]$pick -ge 1 -and [int]$pick -le $regs.Count) {
            $script:Py = Join-Path $regs[[int]$pick - 1].InstallPath 'python.exe'
            if (Test-PythonAvailable) { return (Set-StationReady) }
        }
    }

    Write-Host "[提示] 未找到可用的 Python 解释器, 请先使用菜单 [1] 部署 Python。" -ForegroundColor Yellow
    return $false
}

# 主菜单状态行静默探测: 当前解释器 -> PATH python -> 已注册版本, 全程不交互不打扰
# 每轮主循环调用, 保证首屏与部署/卸载操作后状态行都能正确刷新
function Initialize-StationSilent {
    if ($script:StationReady -and (Test-PythonAvailable)) { return }
    $script:StationReady = $false

    if (Test-PythonAvailable) {
        $null = Set-StationReady -SkipSourcePrecheck
        return
    }

    # PATH 无 python 时, 尝试已注册版本中第一个可用解释器 (与 [4]-[7] 引导顺序一致)
    $regs = @(Get-RegisteredPythons | Where-Object {
        $_.InstallPath -and (Test-Path (Join-Path $_.InstallPath 'python.exe'))
    })
    foreach ($r in $regs) {
        $script:Py = Join-Path $r.InstallPath 'python.exe'
        if (Test-PythonAvailable) {
            $null = Set-StationReady -SkipSourcePrecheck
            return
        }
    }

    $script:Py = 'python'   # 无任何可用解释器, 恢复默认, 留给 [4]-[7] 引导
    $script:StationReady = $false
}

# ======================= 帮助 =======================

function Show-Help {
    Write-Host ""
    Write-Host "PyManager.ps1  -  Python 环境一体化管理工作站 (解释器管理 + 库管理)" -ForegroundColor Cyan
    Write-Host ""
    Write-Host "用法:"
    Write-Host "  PyManager.ps1                    进入交互主菜单"
    Write-Host "  PyManager.ps1 3.12               直接部署 3.12 系列 (在线优先, 失败降级本地离线包)"
    Write-Host "  PyManager.ps1 3.12.16            直接部署精确版本 (本地优先, 本地无则在线)"
    Write-Host "  PyManager.ps1 <离线包.tar.gz>    部署指定本地离线压缩包"
    Write-Host "  PyManager.ps1 <python.exe 路径>  以指定解释器进入库管理"
    Write-Host "  PyManager.ps1 requirements.txt   直接按清单进行依赖安装"
    Write-Host "  PyManager.ps1 auto              库纯离线静默部署 (自动搜索 requirements*.txt)"
    Write-Host "  PyManager.ps1 -h|--help          显示本帮助"
    Write-Host ""
    Write-Host "交互主菜单: [1]-[3] 解释器管理 (部署/卸载/切换), [4]-[7] 库管理 (源/在线/离线/诊断), [8] uv 工具链"
    Write-Host "退出码: 0 = 成功, 1 = 失败或参数无效"
    Write-Host ""
}

# ======================= PyManager: 统一主菜单 (扁平化) =======================

function Show-MainMenu {
    try { Clear-Host } catch { }
    Write-Host ""
    Write-Host "  ======================================================" -ForegroundColor Cyan
    Write-Host "    PyManager  " -ForegroundColor Cyan -NoNewline
    Write-Host "v3.3.1" -ForegroundColor Yellow
    Write-Host "    Python 环境一体化管理工作站 (解释器 + 库)" -ForegroundColor DarkGray
    Write-Host "  ======================================================" -ForegroundColor Cyan
    Write-Host "  当前权限: " -NoNewline
    if (Test-IsAdmin) {
        Write-Host "管理员" -ForegroundColor Green -NoNewline
        Write-Host " (写入系统级注册表 / 系统 PATH)" -ForegroundColor DarkGray
    } else {
        Write-Host "普通用户" -ForegroundColor Yellow -NoNewline
        Write-Host " (写入当前用户注册表 / 用户 PATH)" -ForegroundColor DarkGray
    }
    if ($script:StationReady) {
        Write-Host "  Python  : $script:PyDesc" -ForegroundColor Green
        $curSrc = Get-CurrentPipSource
        if ($curSrc) { Write-Host "  当前源  : $curSrc" }
        else { Write-Host "  当前源  : PyPI 官方默认源 (未配置 pip.ini)" }
    } else {
        Write-Host "  Python  : 未就绪 (使用 [4]-[7] 时自动引导选择)" -ForegroundColor DarkYellow
    }
    Write-Host "  ------------------------------------------------------"
    Write-Host "  ── 解释器管理 ──────────────────────────────────────" -ForegroundColor DarkCyan
    Write-Host "  [1] 部署 Python      离线包 / 在线下载, 注册表与 PATH 自动集成"
    Write-Host "  [2] 清理 / 卸载      指定版本的注册表 / PATH / 文件清理"
    Write-Host "  [3] 已注册版本       查看本机版本, 可切换主用"
    Write-Host "  ── 库管理 ──────────────────────────────────────────" -ForegroundColor DarkCyan
    Write-Host "  [4] 配置镜像源       查看 / 切换 / 恢复 / 自定义"
    Write-Host "  [5] 在线安装         依赖清单 / 单库 / PyTorch / pip 升级"
    Write-Host "  [6] 离线部署         制作离线包 / 仓库管理 / auto 静默"
    Write-Host "  [7] 环境诊断         库清单 / 查询 / 导出清单 / 清理缓存"
    Write-Host "  [8] uv 工具链       安装 / 升级 / 检测 uv, 包安装提速"
    Write-Host "  ------------------------------------------------------"
    Write-Host "  [0] 退出"
    Write-Host ""
}

# ----------------------- 入口分发 -----------------------

if ($Help -or $arg1 -match '^(?i:-{1,2}h(e(lp)?)?|/\?|-\?)\s*$') {
    Show-Help
    exit 0
}

if ($script:AutoMode) {
    if (-not (Test-PythonAvailable)) {
        Write-Host "[ERROR] 未找到有效的 Python 解释器: '$script:Py'" -ForegroundColor Red
        exit 1
    }
    $null = Set-StationReady
    Start-AutoOfflineInstall
    exit $LASTEXITCODE
}

if ($script:ReqTarget) {
    if (-not (Test-PythonAvailable)) {
        Write-Host "[ERROR] 未找到有效的 Python 解释器: '$script:Py'" -ForegroundColor Red
        Read-Host '按回车键退出' | Out-Null
        exit 1
    }
    $null = Set-StationReady
    Start-ReqInstall $true
    # 安装完成后进入主菜单 (与 PyStation 行为一致), 不再直接退出
}

if ($DeployVersion) {
    $deployOk = Invoke-DeployFlow $DeployVersion
    if ($deployOk) { exit 0 } else { exit 1 }
}

# ----------------------- 交互主菜单循环 -----------------------

while ($true) {
    Initialize-StationSilent
    Show-MainMenu
    $choice = Read-Input "请输入选项编号"
    if ($null -eq $choice) { break }   # 输入流结束 (EOF), 退出
    if ([string]::IsNullOrWhiteSpace($choice)) { continue }
    if ($choice -eq "0") {
        Write-Host "再见!" -ForegroundColor Cyan
        break
    }
    switch ($choice) {
        "1" { $null = Invoke-DeployFlow }
        "2" { Invoke-CleanOrUninstallFlow }
        "3" { Invoke-ShowFlow }
        "4" { if (Ensure-StationEnv) { Show-SourceMenu } }
        "5" { if (Ensure-StationEnv) { Show-OnlineMenu } }
        "6" { if (Ensure-StationEnv) { Show-OfflineMenu } }
        "7" { if (Ensure-StationEnv) { Show-DiagMenu } }
        "8" { Invoke-UvMenu }
        default { Write-Host "无效选项: [$choice], 请输入 0-8。" -ForegroundColor Red }
    }
}

