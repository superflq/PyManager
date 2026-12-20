@echo off
setlocal enabledelayedexpansion
title PyStation v1.6.3 - Python 库在线/离线一体化管理工具

:: ============================================================
::  PyStation.bat v1.6.3 - Python 库在线/离线一体化管理工具
::  融合: Python_PIP.bat (镜像源管理)
::        + Py_requirements.bat (在线安装/PyTorch/缓存)
::        + Deploy.bat (离线部署, 兼容 auto 静默模式)
::  用法: 双击运行 | 拖入 python.exe 指定环境 | 拖入 requirements*.txt 直接依赖安装
::        PyStation.bat auto 远程静默部署
:: ============================================================

set "SCRIPT_DIR=%~dp0"
set "PY=%~1"
if /i "%PY%"=="auto" (
    set "AUTO_MODE=1"
    set "PY=%~2"
) else (
    set "AUTO_MODE=0"
    if /i "%~x1"==".txt" (
        set "REQ_TARGET=%~f1"
        set "REQ_TNAME=%~nx1"
        set "PY=python"
    )
)
if "%PY%"=="" set "PY=python"
if defined REQ_TARGET if not exist "%REQ_TARGET%" (
    echo [ERROR] 拖入的清单文件不存在: "%REQ_TARGET%"
    pause
    exit /b 1
)
set "PIP_DISABLE_PIP_VERSION_CHECK=1"

:: ---------- 镜像源定义（1-5 公共源, 6-8 内网源） ----------
set "MIRROR_COUNT=8"
set "M1_NAME=清华大学源" & set "M1_URL=https://pypi.tuna.tsinghua.edu.cn/simple/"
set "M2_NAME=阿里云源"   & set "M2_URL=https://mirrors.aliyun.com/pypi/simple/"
set "M3_NAME=腾讯云源"   & set "M3_URL=https://mirrors.cloud.tencent.com/pypi/simple/"
set "M4_NAME=华为云源"   & set "M4_URL=https://repo.huaweicloud.com/repository/pypi/simple/"
set "M5_NAME=中科大源"   & set "M5_URL=https://pypi.mirrors.ustc.edu.cn/simple/"
set "M6_NAME=内网节点1"  & set "M6_URL=http://192.168.1.10:1616/root/pypi/+simple/"
set "M7_NAME=内网节点2"  & set "M7_URL=http://10.10.10.2:1616/root/pypi/+simple/"
set "M8_NAME=内网节点3"  & set "M8_URL=http://10.175.180.2:1616/root/pypi/+simple/"

set "USER_PIP=%APPDATA%\pip\pip.ini"
set "GLOBAL_PIP=C:\ProgramData\pip\pip.ini"
set "OFFICIAL_URL=https://pypi.org/simple"
set "BASE_PKG_DIR=%SCRIPT_DIR%packages"

:: ---------- 1. 校验 Python 可用性 ----------
"%PY%" -c "import sys, platform; print('[INFO] Python ' + platform.python_version() + ' -> ' + sys.executable)" <nul
if errorlevel 1 (
    echo [ERROR] 未找到有效的 Python 解释器: "%PY%"
    if "%AUTO_MODE%"=="1" exit /b 1
    echo         可将 python.exe 直接拖到本脚本图标上运行。
    pause
    exit /b 1
)

:: ---------- 1b. 解析 Python 实际版本与解释器路径 (界面显示用) ----------
"%PY%" -c "import sys, platform; print(platform.python_version() + '  -  ' + sys.executable)" <nul > "%TEMP%\pystation_py.txt" 2>nul
set "PY_DESC="
for /f "usebackq delims=" %%a in ("%TEMP%\pystation_py.txt") do set "PY_DESC=%%a"
if not defined PY_DESC set "PY_DESC=%PY%"

:: ---------- 2. 缓存目录自适应 ----------
if exist "%SCRIPT_DIR%pip_cache" (
    set "PIP_CACHE_DIR=%SCRIPT_DIR%pip_cache"
) else (
    set "PIP_CACHE_DIR=%LocalAppData%\pip\Cache"
)
echo [INFO] 缓存路径: %PIP_CACHE_DIR%

:: ---------- 3. auto 静默模式: 直接离线安装, 不进菜单 ----------
if "%AUTO_MODE%"=="1" goto OFFLINE_INSTALL

:: ---------- 4. 当前配置源连通性预检 (仅检测源可达性, 代理不在本脚本管理范畴) ----------

set "PIP_SRC_HOST="
set "PIP_SRC_PORT="
"%PY%" -m pip config list > "%TEMP%\pystation_src.txt" 2>nul <nul
for /f "tokens=2 delims==" %%u in ('findstr /i "index-url" "%TEMP%\pystation_src.txt" 2^>nul') do (
    for /f "tokens=2,3 delims=:/" %%h in ("%%u") do (
        set "PIP_SRC_HOST=%%h"
        set "PIP_SRC_PORT=%%i"
    )
)
if defined PIP_SRC_HOST if defined PIP_SRC_PORT (
    powershell -NoProfile -Command "$c=New-Object Net.Sockets.TcpClient; try{if($c.ConnectAsync('!PIP_SRC_HOST!',!PIP_SRC_PORT!).Wait(2000)){exit 0}else{exit 1}}catch{exit 1}finally{$c.Dispose()}" <nul >nul 2>&1
    if errorlevel 1 echo [WARN] 当前配置源 !PIP_SRC_HOST!:!PIP_SRC_PORT! 无法连接 ^(服务端可能未启动或端口未监听^), 联网安装将会失败!
)

:: ---------- 拖拽清单模式: 直接进入 [在线安装-依赖安装] ----------
if defined REQ_TARGET (
    for /f "tokens=2 delims==" %%u in ('findstr /i "index-url" "%TEMP%\pystation_src.txt" 2^>nul') do set "CUR_SRC_URL=%%u"
    if defined CUR_SRC_URL set "CUR_SRC_URL=!CUR_SRC_URL:'=!"
    set "CUR_SRC_DESC=PyPI 官方默认源 (未配置 pip.ini)"
    if defined CUR_SRC_URL set "CUR_SRC_DESC=!CUR_SRC_URL!"
    goto REQ_INSTALL
)

:: ============================================================
::  主菜单
:: ============================================================
:MENU
cls
echo ==========================================================
echo          PyStation v1.6.3 - Python 库一体化管理工作站
echo ==========================================================
echo  [环境信息]
echo   Python  : %PY_DESC%
set "CUR_SRC_URL="
"%PY%" -m pip config list > "%TEMP%\pystation_src.txt" 2>nul <nul
for /f "tokens=2 delims==" %%u in ('findstr /i "index-url" "%TEMP%\pystation_src.txt" 2^>nul') do set "CUR_SRC_URL=%%u"
if defined CUR_SRC_URL set "CUR_SRC_URL=!CUR_SRC_URL:'=!"
set "CUR_SRC_DESC=PyPI 官方默认源 (未配置 pip.ini)"
if defined CUR_SRC_URL set "CUR_SRC_DESC=%CUR_SRC_URL%"
echo   当前源  : %CUR_SRC_DESC%
echo ----------------------------------------------------------
echo  [功能菜单]
echo    1. 配置源     : 查看/切换/恢复/自定义 pip.ini 镜像源
echo    2. 在线安装   : 依赖安装 / 单库 / PyTorch / 升级 pip
echo    3. 离线部署   : 制作离线包 / 仓库管理 / auto 静默模式
echo    4. 环境诊断   : 库清单 / 查询 / 导出 requirements / 清缓存
echo    Q. 退出程序
echo ==========================================================
set "CHOICE="
set /p "CHOICE=请输入选项编号并按回车: "

if "%CHOICE%"=="1" goto MENU_SOURCE
if "%CHOICE%"=="2" goto MENU_ONLINE
if "%CHOICE%"=="3" goto MENU_OFFLINE
if "%CHOICE%"=="4" goto MENU_DIAG
if /i "%CHOICE%"=="Q" exit /b

echo [错误] 无效的选项，请重新输入！
ping -n 2 127.0.0.1 >nul
goto MENU

:: ============================================================
::  一级菜单: 在线安装
:: ============================================================
:MENU_ONLINE
cls
echo ==========================================================
echo                  [在线安装] 需要网络连接
echo ==========================================================
echo  当前源    : %CUR_SRC_DESC%
if defined TEMP_SRC_DESC echo  本次临时源: !TEMP_SRC_DESC!  ^(在 [6] 设置, 仅本次运行生效^)
echo ----------------------------------------------------------
echo    1. 依赖安装       : Requirements 批量, 离线包优先+在线补齐
echo    2. 单个库安装     : 输入库名或 版本 规格
echo    3. PyTorch 安装   : 自动检测 GPU / CUDA 版本 / CPU
echo    4. 升级 pip 工具链: 更新 pip / setuptools / wheel
echo    5. 临时指定源     : 为本次运行的安装统一指定源
echo    0. 返回主菜单
echo ==========================================================
set "CHOICE="
set /p "CHOICE=请输入选项编号: "
if "%CHOICE%"=="" goto MENU_ONLINE
if "%CHOICE%"=="0" goto MENU
if "%CHOICE%"=="1" (set "REQ_TARGET=" & set "REQ_TNAME=" & goto REQ_INSTALL)
if "%CHOICE%"=="2" goto SINGLE_INSTALL
if "%CHOICE%"=="3" goto TORCH_INSTALL
if "%CHOICE%"=="4" goto UPGRADE_PIP
if "%CHOICE%"=="5" goto SET_TEMP_SRC
echo [错误] 无效的选项！
ping -n 2 127.0.0.1 >nul
goto MENU_ONLINE

:: ------------------------------------------------------------
::  在线 1: Requirements 批量安装
:: ------------------------------------------------------------
:: ------------------------------------------------------------
::  在线 1: 依赖安装 (Requirements 批量, 在线+离线包智能合并)
:: ------------------------------------------------------------
:REQ_INSTALL
cls
echo ==========================================================
echo    [依赖安装] Requirements 批量 (在线 + 离线包智能合并)
echo ==========================================================
if defined REQ_TARGET (
    echo  [已选择] !REQ_TNAME! ^(外部传入^)
) else (
    call :PICK_REQ
    if not defined REQ_TARGET (
        pause
        goto MENU_ONLINE
    )
)

:: 检测当前 Python 版本, 并检查对应离线包仓库
set "FULL_VER="
set "CUR_VER="
for /f "tokens=2 delims= " %%i in ('"%PY%" --version 2^>^&1 ^<nul') do set "FULL_VER=%%i"
for /f "tokens=1,2 delims=." %%a in ("%FULL_VER%") do set "CUR_VER=%%a.%%b"
if "%CUR_VER%"=="" (
    echo [ERROR] 未检测到 Python 环境！
    pause
    goto MENU_ONLINE
)
set "PKG_DIR=%BASE_PKG_DIR%_%CUR_VER%"
set "HAS_PKG=0"
if exist "%PKG_DIR%\" set "HAS_PKG=1"
set "OFF_ARGS="

if "%HAS_PKG%"=="0" (
    echo [INFO] 本机 Python %CUR_VER% 暂无离线包目录 packages_%CUR_VER%, 将直接在线安装。
    set "OFF_MODE=2"
    goto REQ_SRC
)
echo.
echo  检测到本机离线包仓库: packages_%CUR_VER%, 请选择安装模式:
echo    1. 智能安装 (直接回车) : 本地包优先, 缺的在线补齐, 有新版自动升级
echo    2. 锁定本地版本        : 本地已有包不升级, 仅在线补装缺少的库
echo    3. 纯离线安装          : 严格脱网, 只用本地包, 缺库直接报错
echo    0. 返回上级菜单
:REQ_MODE
set "MODE_SEL="
set /p "MODE_SEL=请输入模式编号 (直接回车=1): "
if "%MODE_SEL%"=="" set "MODE_SEL=1"
if "%MODE_SEL%"=="0" goto MENU_ONLINE
if "%MODE_SEL%"=="1" (
    set "OFF_MODE=2"
    set "OFF_ARGS=--upgrade --find-links="%PKG_DIR%""
    goto REQ_SRC
)
if "%MODE_SEL%"=="2" (
    set "OFF_MODE=3"
    :: 从本地 wheel 文件名 (包名-版本-...) 生成本地版本约束文件
    set "CONST_FILE=%PKG_DIR%\_constraints.txt"
    type nul>"!CONST_FILE!"
    for %%f in ("%PKG_DIR%\*.whl") do (
        for /f "tokens=1,2 delims=-" %%a in ("%%~nf") do echo %%a==%%b>> "!CONST_FILE!"
    )
    set "OFF_ARGS=--find-links="%PKG_DIR%" -c "!CONST_FILE!""
    goto REQ_SRC
)
if "%MODE_SEL%"=="3" (
    set "OFF_MODE=1"
    set "OFF_ARGS=--no-index --find-links="%PKG_DIR%""
    goto REQ_PLAN
)
echo [错误] 无效的选项！
ping -n 2 127.0.0.1 >nul
goto REQ_MODE

:REQ_SRC
echo.
echo  请选择本次安装使用的源:
call :CHOOSE_SRC
set "OFF_ARGS=!OFF_ARGS! !SRC_ARGS!"
echo.
echo ----------------------------------------------------------
echo  安装计划:
echo    清单   : !REQ_TARGET!
if "%HAS_PKG%"=="1" echo    本地包 : %PKG_DIR%
if "%OFF_MODE%"=="2" echo    模式   : 智能安装 ^(本地优先 + 在线补齐/升级^)
if "%OFF_MODE%"=="3" echo    模式   : 锁定本地版本
echo    在线源 : !SRC_DESC!
if defined SRC_ARGS echo    参数   : !SRC_ARGS!
echo ----------------------------------------------------------
goto REQ_CONFIRM

:REQ_PLAN
echo.
echo ----------------------------------------------------------
echo  安装计划:
echo    清单   : !REQ_TARGET!
echo    本地包 : %PKG_DIR% ^(纯离线, 不联网^)
echo ----------------------------------------------------------
goto REQ_CONFIRM

:REQ_CONFIRM
set "CONFIRM="
set /p "CONFIRM=确认开始安装? (Y/N, 直接回车=Y): "
if /i "%CONFIRM%"=="N" goto MENU_ONLINE
goto OFFLINE_RUN

:: ------------------------------------------------------------
::  在线 2: 单个库安装
:: ------------------------------------------------------------
:SINGLE_INSTALL
cls
echo ==========================================================
echo                  [在线安装] 单个库安装
echo ==========================================================
echo  示例: numpy    requests==2.31.0    含比较符请加英文引号 "torch>=2.0"
echo ----------------------------------------------------------
set "PKGSPEC="
set /p "PKGSPEC=请输入库名 (直接回车返回): "
if "%PKGSPEC%"=="" goto MENU_ONLINE
call :CHOOSE_SRC
echo.
echo ----------------------------------------------------------
echo  安装计划:
echo    库     : %PKGSPEC%
echo    源     : !SRC_DESC!
if defined SRC_ARGS echo    参数   : !SRC_ARGS!
echo ----------------------------------------------------------
set "CONFIRM="
set /p "CONFIRM=确认开始安装? (Y/N, 直接回车=Y): "
if /i "%CONFIRM%"=="N" goto SINGLE_INSTALL
echo.
"%PY%" -m pip install %PKGSPEC% !SRC_ARGS!
if errorlevel 1 (
    echo [WARN] 安装异常，请检查上方报错信息。
) else (
    echo [DONE] 安装完成！可用 [环境诊断-查询指定库] 验证。
)
echo.
pause
goto MENU_ONLINE

:: ------------------------------------------------------------
::  在线 3: PyTorch 安装（独立模块）
:: ------------------------------------------------------------
:TORCH_INSTALL
cls
echo ==========================================================
echo                   [PyTorch 安装] 独立模块
echo ==========================================================
where /q nvidia-smi
if %errorlevel% == 0 (
    set "GPU_INFO=检测到 NVIDIA GPU"
    set "GPU_SUGGEST=cu135"
) else (
    set "GPU_INFO=未检测到 NVIDIA GPU"
    set "GPU_SUGGEST=CPU"
)
echo  [GPU 检测] !GPU_INFO!  -^>  推荐版本: !GPU_SUGGEST!
echo ----------------------------------------------------------
echo  说明: CUDA 版本需使用 PyTorch 官方源下载
echo        ^(国内镜像不含 CUDA 版 wheel 包^)，CPU 版可走镜像源。
echo ----------------------------------------------------------
echo    1. 自动检测安装 ^(直接回车^) : GPU -^> CUDA 13.5 / 无 GPU -^> CPU
echo    2. CUDA 13.5   ^(cu135^)
echo    3. CUDA 13.2   ^(cu132^)
echo    4. CUDA 12.6   ^(cu126^)
echo    5. CUDA 12.1   ^(cu121^)
echo    6. CPU 版本    ^(可选择镜像源加速^)
echo    0. 返回上级菜单
echo ==========================================================
set "T_SEL="
set /p "T_SEL=请输入选项编号 (直接回车=1): "
if "%T_SEL%"=="" set "T_SEL=1"
if "%T_SEL%"=="0" goto MENU_ONLINE
if "%T_SEL%"=="1" goto TORCH_AUTO
if "%T_SEL%"=="2" (set "TORCH_IDX=https://download.pytorch.org/whl/cu135" & goto TORCH_CUDA)
if "%T_SEL%"=="3" (set "TORCH_IDX=https://download.pytorch.org/whl/cu132" & goto TORCH_CUDA)
if "%T_SEL%"=="4" (set "TORCH_IDX=https://download.pytorch.org/whl/cu126" & goto TORCH_CUDA)
if "%T_SEL%"=="5" (set "TORCH_IDX=https://download.pytorch.org/whl/cu121" & goto TORCH_CUDA)
if "%T_SEL%"=="6" goto TORCH_CPU
echo [错误] 无效的选项！
ping -n 2 127.0.0.1 >nul
goto TORCH_INSTALL

:TORCH_AUTO
where /q nvidia-smi
if %errorlevel% == 0 (
    set "TORCH_IDX=https://download.pytorch.org/whl/cu135"
    goto TORCH_CUDA
) else (
    goto TORCH_CPU
)

:TORCH_CUDA
echo.
echo [INFO] 即将安装 CUDA 版 torch/torchvision:
echo        索引源: %TORCH_IDX%
set "CONFIRM="
set /p "CONFIRM=确认开始安装? (Y/N, 直接回车=Y): "
if /i "%CONFIRM%"=="N" goto TORCH_INSTALL
echo.
"%PY%" -m pip install -U torch torchvision --index-url %TORCH_IDX%
if errorlevel 1 (
    echo [WARN] PyTorch 安装异常，请检查上方报错信息。
) else (
    echo [DONE] PyTorch ^(CUDA^) 安装完成！
)
goto TORCH_VERIFY

:TORCH_CPU
call :CHOOSE_SRC
echo.
echo [INFO] 即将安装 CPU 版 torch/torchvision:
echo        源: !SRC_DESC!
if defined SRC_ARGS echo        参数: !SRC_ARGS!
set "CONFIRM="
set /p "CONFIRM=确认开始安装? (Y/N, 直接回车=Y): "
if /i "%CONFIRM%"=="N" goto TORCH_INSTALL
echo.
"%PY%" -m pip install -U torch torchvision !SRC_ARGS!
if errorlevel 1 (
    echo [WARN] PyTorch 安装异常，请检查上方报错信息。
) else (
    echo [DONE] PyTorch ^(CPU^) 安装完成！
)
goto TORCH_VERIFY

:TORCH_VERIFY
echo.
echo [INFO] 正在验证安装结果...
"%PY%" -c "import torch; print('[INFO] torch ' + torch.__version__ + ', CUDA available: ' + str(torch.cuda.is_available()))" 2>nul <nul
if errorlevel 1 echo [WARN] torch 导入失败，请检查安装日志。
echo.
pause
goto MENU_ONLINE

:: ------------------------------------------------------------
::  在线 4: 升级 pip 工具链
:: ------------------------------------------------------------
:UPGRADE_PIP
cls
echo ==========================================================
echo                [在线安装] 升级 pip 工具链
echo ==========================================================
call :CHOOSE_SRC
echo.
set "CONFIRM="
set /p "CONFIRM=确认升级 pip / setuptools / wheel ? (Y/N, 直接回车=Y): "
if /i "%CONFIRM%"=="N" goto MENU_ONLINE
echo.
"%PY%" -m pip install -U pip setuptools wheel !SRC_ARGS!
if errorlevel 1 (
    echo [WARN] 升级异常，请检查上方报错信息。
) else (
    echo [DONE] 升级完成！
)
echo.
pause
goto MENU_ONLINE

:: ============================================================
::  一级菜单: 离线部署
:: ============================================================
:MENU_OFFLINE
cls
echo ==========================================================
echo                [离线部署] 无网络环境适用
echo ==========================================================
echo  离线包仓库: %BASE_PKG_DIR%_目标Python版本  (如 packages_3.11)
echo ----------------------------------------------------------
echo    1. 制作离线包   : 在【有网机器】下载依赖到 packages_X.Y
echo    2. 查看离线包仓库
echo    3. 清理离线包目录
echo    4. auto 静默模式说明 (供 Setup-PIP 远程调用)
echo    0. 返回主菜单
echo ==========================================================
set "CHOICE="
set /p "CHOICE=请输入选项编号: "
if "%CHOICE%"=="" goto MENU_OFFLINE
if "%CHOICE%"=="0" goto MENU
if "%CHOICE%"=="1" goto OFFLINE_MAKE
if "%CHOICE%"=="2" goto OFFLINE_VIEW
if "%CHOICE%"=="3" goto OFFLINE_CLEAN
if "%CHOICE%"=="4" goto OFFLINE_AUTO_HELP
echo [错误] 无效的选项！
ping -n 2 127.0.0.1 >nul
goto MENU_OFFLINE

:: ------------------------------------------------------------
::  离线 1: 制作离线包
:: ------------------------------------------------------------
:OFFLINE_MAKE
cls
echo ==========================================================
echo          [离线部署] 制作离线包 (在有网机器上运行)
echo ==========================================================
call :PICK_REQ
if not defined REQ_TARGET (
    pause
    goto MENU_OFFLINE
)
echo.
echo  请选择【目标机器】的 Python 版本:
echo    1. Python 3.10      2. Python 3.11
echo    3. Python 3.12      4. Python 3.13
echo    5. 手动输入其他版本 (如 3.9)
echo    0. 返回上级菜单
set "VER_SEL="
set /p "VER_SEL=请输入版本选项: "
if "%VER_SEL%"=="" goto OFFLINE_MAKE
if "%VER_SEL%"=="0" goto MENU_OFFLINE
if "%VER_SEL%"=="1" (set "TGT_VER=3.10" & goto OFFLINE_DL)
if "%VER_SEL%"=="2" (set "TGT_VER=3.11" & goto OFFLINE_DL)
if "%VER_SEL%"=="3" (set "TGT_VER=3.12" & goto OFFLINE_DL)
if "%VER_SEL%"=="4" (set "TGT_VER=3.13" & goto OFFLINE_DL)
if "%VER_SEL%"=="5" (
    set "TGT_VER="
    set /p "TGT_VER=请输入目标 Python 主次版本号 (例如 3.9): "
    if "!TGT_VER!"=="" goto OFFLINE_MAKE
    goto OFFLINE_DL
)
echo [错误] 无效的选项！
ping -n 2 127.0.0.1 >nul
goto OFFLINE_MAKE

:OFFLINE_DL
set "PKG_DIR=%BASE_PKG_DIR%_%TGT_VER%"
echo.
echo  请选择【下载离线包】使用的源:
call :CHOOSE_SRC
echo.
echo ----------------------------------------------------------
echo  下载计划:
echo    清单    : !REQ_TARGET!
echo    目标版本: Python %TGT_VER% (win_amd64, 仅二进制 wheel)
echo    保存至  : %PKG_DIR%
echo    源      : !SRC_DESC!
if defined SRC_ARGS echo    参数    : !SRC_ARGS!
echo ----------------------------------------------------------
set "CONFIRM="
set /p "CONFIRM=确认开始下载? (Y/N, 直接回车=Y): "
if /i "%CONFIRM%"=="N" goto MENU_OFFLINE
if not exist "%PKG_DIR%" mkdir "%PKG_DIR%"
echo.
echo [INFO] 正在下载离线包...
"%PY%" -m pip download -d "%PKG_DIR%" -r "!REQ_TARGET!" --python-version %TGT_VER% --only-binary=:all: --platform win_amd64 !SRC_ARGS!
if errorlevel 1 (
    echo [WARN] 部分依赖下载可能失败，请检查上方报错信息。
) else (
    echo [DONE] Python %TGT_VER% 离线包已全部下载至 "%PKG_DIR%"
)
echo.
pause
goto MENU_OFFLINE

:: ------------------------------------------------------------
::  auto 静默模式: 纯离线安装 (供 PyStation.bat auto 远程调用)
::  自动搜索脚本目录下第一个 requirements*.txt (多个时取名称排序最前), 兼容原 Deploy.bat
:: ------------------------------------------------------------
:OFFLINE_INSTALL
set "FULL_VER="
set "CUR_VER="
for /f "tokens=2 delims= " %%i in ('"%PY%" --version 2^>^&1 ^<nul') do set "FULL_VER=%%i"
for /f "tokens=1,2 delims=." %%a in ("%FULL_VER%") do set "CUR_VER=%%a.%%b"
if "%CUR_VER%"=="" (
    echo [ERROR] 未检测到 Python 环境！
    exit /b 1
)
set "REQ_COUNT=0"
for /f "delims=" %%f in ('dir /b /on "%SCRIPT_DIR%requirements*.txt" 2^>nul') do set /a REQ_COUNT+=1
if "%REQ_COUNT%"=="0" (
    echo [ERROR] 脚本目录下未找到任何 requirements*.txt 依赖清单
    echo         搜索目录: %SCRIPT_DIR%
    exit /b 1
)
set "REQ_TARGET="
for /f "delims=" %%f in ('dir /b /on "%SCRIPT_DIR%requirements*.txt" 2^>nul') do (
    if not defined REQ_TARGET (
        set "REQ_TARGET=%SCRIPT_DIR%%%f"
        set "REQ_TNAME=%%f"
    )
)
if %REQ_COUNT% gtr 1 (
    echo [INFO] 检测到 %REQ_COUNT% 个清单文件, 自动选用第一个: !REQ_TNAME!
) else (
    echo [INFO] 已自动选择清单: !REQ_TNAME!
)
set "PKG_DIR=%BASE_PKG_DIR%_%CUR_VER%"
set "OFF_MODE=1"
set "OFF_ARGS=--no-index --find-links="%PKG_DIR%""
goto OFFLINE_RUN

:OFFLINE_RUN
if "%OFF_MODE%"=="1" (
    echo [INFO] 正在为 Python %FULL_VER% 纯离线安装依赖 ^(目录: packages_%CUR_VER%^)...
) else if "%OFF_MODE%"=="2" (
    echo [INFO] 正在为 Python %FULL_VER% 安装依赖 ^(智能混合, 自动选用更新版本^)...
) else (
    echo [INFO] 正在为 Python %FULL_VER% 安装依赖 ^(锁定本地版本, 仅补装缺少的库^)...
)
"%PY%" -m pip install !OFF_ARGS! -r "!REQ_TARGET!" <nul
set "INSTALL_ERR=%errorlevel%"

if "%AUTO_MODE%"=="1" (
    if %INSTALL_ERR% equ 0 (
        echo [DONE] 离线安装成功
    ) else (
        echo [ERROR] 离线安装失败, 错误码 %INSTALL_ERR%
    )
    exit /b %INSTALL_ERR%
)

if %INSTALL_ERR% neq 0 (
    echo [WARN] 部分依赖安装异常，请查看上方报错信息。
) else (
    echo [DONE] Python %CUR_VER% 所有依赖离线安装完毕！
)
echo.
pause
goto MENU_ONLINE

:: ------------------------------------------------------------
::  离线 2: 查看离线包仓库
:: ------------------------------------------------------------
:OFFLINE_VIEW
cls
echo ==========================================================
echo                [离线部署] 离线包仓库一览
echo ==========================================================
set "PKG_IDX=0"
for /d %%d in ("%SCRIPT_DIR%packages_*") do (
    set /a PKG_IDX+=1
    set "CNT="
    for /f %%c in ('dir /b "%%d" 2^>nul ^| find /c /v ""') do set "CNT=%%c"
    set "DIR_!PKG_IDX!=%%~ff"
    set "DIRNAME_!PKG_IDX!=%%~nxd"
    echo    [!PKG_IDX!] %%~nxd  -  !CNT! 个包文件
)
if %PKG_IDX%==0 echo    (空) 未发现任何 packages_* 离线包目录
echo ----------------------------------------------------------
echo    仓库根路径: %SCRIPT_DIR%
echo.
pause
goto MENU_OFFLINE

:: ------------------------------------------------------------
::  离线 3: 清理离线包目录
:: ------------------------------------------------------------
:OFFLINE_CLEAN
cls
echo ==========================================================
echo              [离线部署] 清理离线包目录
echo ==========================================================
set "PKG_IDX=0"
for /d %%d in ("%SCRIPT_DIR%packages_*") do (
    set /a PKG_IDX+=1
    set "DIR_!PKG_IDX!=%%~ff"
    set "DIRNAME_!PKG_IDX!=%%~nxd"
    echo    [!PKG_IDX!] %%~nxd
)
if %PKG_IDX%==0 (
    echo    ^(空^) 未发现任何离线包目录，无需清理。
    pause
    goto MENU_OFFLINE
)
echo    A. 清空以上全部目录
echo    0. 返回上级菜单
echo ----------------------------------------------------------
echo  [注意] 删除后需重新联网制作离线包，请确认目录不再需要！
set "CLEAN_SEL="
set /p "CLEAN_SEL=请输入要删除的目录编号 (A=全部, 0=返回): "
if "%CLEAN_SEL%"=="" goto OFFLINE_CLEAN
if "%CLEAN_SEL%"=="0" goto MENU_OFFLINE
if /i "%CLEAN_SEL%"=="A" goto CLEAN_CONFIRM
set "VALID="
for /l %%n in (1,1,%PKG_IDX%) do if "%CLEAN_SEL%"=="%%n" set "VALID=1"
if not defined VALID (
    echo [错误] 无效的选项！
    ping -n 2 127.0.0.1 >nul
    goto OFFLINE_CLEAN
)

:CLEAN_CONFIRM
echo.
if /i "%CLEAN_SEL%"=="A" (
    echo  即将删除以上全部 !PKG_IDX! 个离线包目录。
) else (
    echo  即将删除: !DIR_%CLEAN_SEL%!
)
set "CONFIRM="
set /p "CONFIRM=确认删除? (输入 Y 确认, 其他键取消): "
if /i not "%CONFIRM%"=="Y" goto OFFLINE_CLEAN
set "DEL_COUNT=0"
for /l %%n in (1,1,%PKG_IDX%) do (
    set "DEL_IT="
    if /i "%CLEAN_SEL%"=="A" set "DEL_IT=1"
    if "%CLEAN_SEL%"=="%%n" set "DEL_IT=1"
    if defined DEL_IT (
        set /a DEL_COUNT+=1
        if exist "!DIR_%%n!" rmdir /s /q "!DIR_%%n!"
        if exist "!DIR_%%n!" (
            echo [WARN] 删除失败: !DIR_%%n!
        ) else (
            echo [DONE] 已删除: !DIRNAME_%%n!
        )
    )
)
echo [INFO] 共删除 !DEL_COUNT! 个目录。
echo.
pause
goto MENU_OFFLINE

:: ------------------------------------------------------------
::  离线 4: auto 静默模式说明
:: ------------------------------------------------------------
:OFFLINE_AUTO_HELP
cls
echo ==========================================================
echo              [离线部署] auto 静默模式说明
echo ==========================================================
echo  用法: PyStation.bat auto
echo  行为: 自动检测当前 Python 版本, 自动搜索脚本目录下
echo        第一个 requirements*.txt 清单 (多个时取名称排序
echo        最前), 从 packages_版本 目录静默离线安装, 不显示
echo        菜单、不暂停, 结束后返回状态码。
echo  退出码: 0 = 成功, 非 0 = 失败 (供 Setup-PIP 等远程调用)
echo ==========================================================
pause
goto MENU_OFFLINE

:: ============================================================
::  一级菜单: 配置源（pip.ini 管理）
:: ============================================================
:MENU_SOURCE
cls
echo ==========================================================
echo                    [配置源] pip.ini 管理
echo ==========================================================
echo  [当前生效配置]
"%PY%" -m pip config list > "%TEMP%\pystation_src.txt" 2>nul <nul
set "HAS_CFG="
for /f "delims=" %%i in ('findstr /v ":env:" "%TEMP%\pystation_src.txt" 2^>nul') do (
    echo   %%i
    set "HAS_CFG=1"
)
if not defined HAS_CFG echo   当前为 PyPI 官方默认源 - 无本地 pip.ini 配置文件
echo ----------------------------------------------------------
echo  [公共镜像源] - 选择后写入 pip.ini 作为全局默认
for /l %%n in (1,1,5) do (
    echo    %%n. !M%%n_NAME! : !M%%n_URL!
)
echo ----------------------------------------------------------
echo  [内网专用源] - 仅内网环境可达
for /l %%n in (6,1,%MIRROR_COUNT%) do (
    echo    %%n. !M%%n_NAME! : !M%%n_URL!
)
echo ----------------------------------------------------------
echo    9. 自定义源   : 手动输入 IP:端口 或完整 URL
echo    R. 恢复官方源 : 删除本地 pip.ini 配置文件
echo    D. 打开配置目录: %APPDATA%\pip
echo    0. 返回主菜单
echo ==========================================================
set "CHOICE="
set /p "CHOICE=请输入选项编号并按回车: "

if "%CHOICE%"=="0" goto MENU
if /i "%CHOICE%"=="R" goto RESET_OFFICIAL
if /i "%CHOICE%"=="D" goto OPEN_DIR
if "%CHOICE%"=="9" goto SRC_CUSTOM
set "VALID="
for /l %%n in (1,1,%MIRROR_COUNT%) do if "%CHOICE%"=="%%n" set "VALID=1"
if not defined VALID (
    echo [错误] 无效的选项，请重新输入！
    ping -n 2 127.0.0.1 >nul
    goto MENU_SOURCE
)
set "TARGET_URL=!M%CHOICE%_URL!"
goto APPLY_SOURCE

:SRC_CUSTOM
echo.
echo 示例 1 - devpi 简写 : 192.168.1.20:1616
echo 示例 2 - 完整地址   : http://192.168.1.20:1616/root/pypi/+simple/
set "CUSTOM_INPUT="
set /p "CUSTOM_INPUT=请输入自定义地址或 IP:端口: "
if "%CUSTOM_INPUT%"=="" goto MENU_SOURCE

echo %CUSTOM_INPUT% | findstr /i "^http" >nul
if errorlevel 1 (
    set "TARGET_URL=http://%CUSTOM_INPUT%/root/pypi/+simple/"
) else (
    set "TARGET_URL=%CUSTOM_INPUT%"
)
goto APPLY_SOURCE

:APPLY_SOURCE
echo.
echo 正在应用配置...
if exist "%GLOBAL_PIP%" del /f /q "%GLOBAL_PIP%" 2>nul
if not exist "%APPDATA%\pip" mkdir "%APPDATA%\pip"

for /f "tokens=2 delims=/" %%a in ("%TARGET_URL%") do set "TARGET_HOST=%%a"

echo [global]> "%USER_PIP%"
echo index-url = %TARGET_URL%>> "%USER_PIP%"
echo trusted-host = %TARGET_HOST%>> "%USER_PIP%"
echo timeout = 60>> "%USER_PIP%"

echo ----------------------------------------------------------
echo [成功] 已切换 pip 源！当前生效配置如下:
"%PY%" -m pip config list > "%TEMP%\pystation_src.txt" 2>nul <nul
for /f "delims=" %%i in ('findstr /v ":env:" "%TEMP%\pystation_src.txt" 2^>nul') do echo   %%i
echo ----------------------------------------------------------
pause
goto MENU_SOURCE

:RESET_OFFICIAL
echo.
echo 正在恢复 PyPI 官方默认源...
if exist "%USER_PIP%" del /f /q "%USER_PIP%" 2>nul
if exist "%GLOBAL_PIP%" del /f /q "%GLOBAL_PIP%" 2>nul
echo [成功] 已清除本地配置，恢复为官方默认源 - %OFFICIAL_URL%/
echo ----------------------------------------------------------
pause
goto MENU_SOURCE

:OPEN_DIR
if not exist "%APPDATA%\pip" mkdir "%APPDATA%\pip"
explorer "%APPDATA%\pip"
goto MENU_SOURCE

:: ============================================================
::  一级菜单: 环境诊断
:: ============================================================
:MENU_DIAG
cls
echo ==========================================================
echo                [环境诊断] 当前 Python 环境
echo ==========================================================
echo    1. 环境信息     : Python/pip 版本与路径
echo    2. 已装库列表   : pip list
echo    3. 查询指定库   : pip show 库名
echo    4. 导出环境清单 : pip freeze -^> requirements-exported.txt
echo    5. pip 缓存管理 : 查看占用 / 清理缓存
echo    0. 返回主菜单
echo ==========================================================
set "CHOICE="
set /p "CHOICE=请输入选项编号: "
if "%CHOICE%"=="" goto MENU_DIAG
if "%CHOICE%"=="0" goto MENU
if "%CHOICE%"=="1" goto DIAG_INFO
if "%CHOICE%"=="2" goto DIAG_LIST
if "%CHOICE%"=="3" goto DIAG_SHOW
if "%CHOICE%"=="4" goto DIAG_FREEZE
if "%CHOICE%"=="5" goto DIAG_CACHE
echo [错误] 无效的选项！
ping -n 2 127.0.0.1 >nul
goto MENU_DIAG

:DIAG_INFO
cls
echo ==========================================================
echo                  [环境诊断] 环境信息
echo ==========================================================
"%PY%" -c "import sys, platform; print('Python version : ' + platform.python_version()); print('Interpreter    : ' + sys.executable); print('OS             : ' + platform.platform())" <nul
if errorlevel 1 echo [WARN] Python 环境异常。
"%PY%" -m pip --version <nul
echo 缓存目录       : %PIP_CACHE_DIR%
echo.
pause
goto MENU_DIAG

:DIAG_LIST
cls
echo ==========================================================
echo                [环境诊断] 已安装库列表 (pip list)
echo ==========================================================
"%PY%" -m pip list <nul
echo.
pause
goto MENU_DIAG

:DIAG_SHOW
cls
echo ==========================================================
echo                [环境诊断] 查询指定库 (pip show)
echo ==========================================================
set "SHOW_NAME="
set /p "SHOW_NAME=请输入要查询的库名 (直接回车返回): "
if "%SHOW_NAME%"=="" goto MENU_DIAG
echo.
"%PY%" -m pip show %SHOW_NAME% <nul
if errorlevel 1 echo [WARN] 未安装该库或查询失败。
echo.
pause
goto MENU_DIAG

:DIAG_FREEZE
cls
echo ==========================================================
echo         [环境诊断] 导出当前环境依赖清单
echo ==========================================================
set "EXPORT_FILE=%SCRIPT_DIR%requirements-exported.txt"
"%PY%" -m pip freeze > "%EXPORT_FILE%" 2>nul
if exist "%EXPORT_FILE%" (
    set "EXP_CNT="
    for /f %%c in ('find /c /v "" ^< "%EXPORT_FILE%"') do set "EXP_CNT=%%c"
    echo [DONE] 已导出 !EXP_CNT! 个依赖至:
    echo        %EXPORT_FILE%
    echo 提示: 可将其重命名为 requirements-xxx.txt, 用于
    echo       [在线安装] 或 [离线部署-制作离线包]。
) else (
    echo [WARN] 导出失败。
)
echo.
pause
goto MENU_DIAG

:DIAG_CACHE
cls
echo ==========================================================
echo                [环境诊断] pip 缓存管理
echo ==========================================================
echo  当前缓存目录: %PIP_CACHE_DIR%
echo.
"%PY%" -m pip cache info <nul
echo ----------------------------------------------------------
set "CACHE_PURGE="
set /p "CACHE_PURGE=是否清理全部 pip 下载缓存? (输入 Y 确认, 其他返回): "
if /i "%CACHE_PURGE%"=="Y" (
    "%PY%" -m pip cache purge <nul
    echo [DONE] 缓存已清理。
)
echo.
pause
goto MENU_DIAG

:: ============================================================
::  子程序: 扫描并列选 requirements*.txt
::  返回: REQ_TARGET(完整路径) REQ_TNAME(文件名), 未选则为空
:: ============================================================
:PICK_REQ
set "REQ_TARGET="
set "REQ_TNAME="
call :SCAN_REQ
if %REQ_COUNT%==0 (
    echo [WARN] 在脚本目录下未找到任何 requirements*.txt 文件:
    echo        %SCRIPT_DIR%requirements*.txt
    goto :eof
)
echo  [检测到 %REQ_COUNT% 个依赖清单文件]
for /l %%n in (1,1,%REQ_COUNT%) do (
    echo    %%n. !REQ_NAME_%%n!  -^>  !REQ_FILE_%%n!
)
echo    0. 返回
echo ----------------------------------------------------------
set "REQ_SEL="
set /p "REQ_SEL=请选择文件编号: "
if "%REQ_SEL%"=="" goto PICK_REQ
if "%REQ_SEL%"=="0" goto :eof
set "VALID="
for /l %%n in (1,1,%REQ_COUNT%) do if "%REQ_SEL%"=="%%n" set "VALID=1"
if not defined VALID (
    echo [错误] 无效的选项！
    goto PICK_REQ
)
set "REQ_TARGET=!REQ_FILE_%REQ_SEL%!"
set "REQ_TNAME=!REQ_NAME_%REQ_SEL%!"
echo [已选择] !REQ_TNAME!
goto :eof

:SCAN_REQ
set "REQ_COUNT=0"
for %%f in ("%SCRIPT_DIR%requirements*.txt") do (
    set /a REQ_COUNT+=1
    set "REQ_FILE_!REQ_COUNT!=%%~ff"
    set "REQ_NAME_!REQ_COUNT!=%%~nxf"
)
goto :eof

:: ============================================================
::  子程序: 临时源选择（用于本次安装/下载，不写入 pip.ini）
::  返回: SRC_ARGS（附加给 pip 的参数）, SRC_DESC（描述）
:: ============================================================
:CHOOSE_SRC
if defined TEMP_SRC_ARGS (
    set "SRC_ARGS=!TEMP_SRC_ARGS!"
    set "SRC_DESC=!TEMP_SRC_DESC! (本次临时源)"
    goto :eof
)
echo.
echo ----------------------------------------------------------
echo  请选择【本次操作】使用的源:
echo    0. 使用当前配置源 ^(pip.ini 全局配置，不附加参数^)
echo  [公共镜像源]
for /l %%n in (1,1,5) do (
    echo    %%n. !M%%n_NAME! : !M%%n_URL!  ^(临时^)
)
echo  [内网专用源]
for /l %%n in (6,1,%MIRROR_COUNT%) do (
    echo    %%n. !M%%n_NAME! : !M%%n_URL!  ^(临时^)
)
echo    9. PyPI 官方源 : %OFFICIAL_URL%  ^(临时^)
echo    C. 自定义源    : 手动输入 IP:端口 或完整 URL  ^(临时^)
set "SRC_SEL="
set /p "SRC_SEL=输入编号 (直接回车选 0): "
if "%SRC_SEL%"=="" set "SRC_SEL=0"

if "%SRC_SEL%"=="0" (
    set "SRC_ARGS="
    set "SRC_DESC=当前配置源"
    goto :eof
)
if /i "%SRC_SEL%"=="9" (
    set "SRC_ARGS=--index-url %OFFICIAL_URL%"
    set "SRC_DESC=PyPI 官方源 (临时)"
    goto :eof
)
if /i "%SRC_SEL%"=="C" goto CHOOSE_SRC_CUSTOM
set "VALID="
for /l %%n in (1,1,%MIRROR_COUNT%) do if "%SRC_SEL%"=="%%n" set "VALID=1"
if not defined VALID (
    echo [错误] 无效的选项，请重新选择！
    goto CHOOSE_SRC
)
set "TEMP_URL=!M%SRC_SEL%_URL!"
set "SRC_DESC=!M%SRC_SEL%_NAME! (临时)"
goto CHOOSE_SRC_BUILD

:CHOOSE_SRC_CUSTOM
echo.
echo 示例 1 - devpi 简写 : 192.168.1.20:1616
echo 示例 2 - 完整地址   : http://192.168.1.20:1616/root/pypi/+simple/
set "CUSTOM_INPUT="
set /p "CUSTOM_INPUT=请输入自定义地址或 IP:端口: "
if "%CUSTOM_INPUT%"=="" goto CHOOSE_SRC
echo %CUSTOM_INPUT% | findstr /i "^http" >nul
if errorlevel 1 (
    set "TEMP_URL=http://%CUSTOM_INPUT%/root/pypi/+simple/"
) else (
    set "TEMP_URL=%CUSTOM_INPUT%"
)
set "SRC_DESC=自定义源 (临时)"

:CHOOSE_SRC_BUILD
for /f "tokens=2 delims=/" %%a in ("%TEMP_URL%") do set "TEMP_HOST=%%a"
for /f "tokens=2,3 delims=:/" %%h in ("%TEMP_URL%") do set "TMPH_HOST=%%h" & set "TMPH_PORT=%%i"
if defined TMPH_PORT (
    powershell -NoProfile -Command "$c=New-Object Net.Sockets.TcpClient; try{if($c.ConnectAsync('%TMPH_HOST%',%TMPH_PORT%).Wait(2000)){exit 0}else{exit 1}}catch{exit 1}finally{$c.Dispose()}" <nul >nul 2>&1
    if errorlevel 1 echo [WARN] 内网源 %TMPH_HOST%:%TMPH_PORT% 无法连接 ^(服务端可能未启动^), 安装可能失败!
)
set "SRC_ARGS=--index-url %TEMP_URL% --timeout 60"
echo %TEMP_URL% | findstr /i "^http://" >nul && set "SRC_ARGS=%SRC_ARGS% --trusted-host %TEMP_HOST%"
goto :eof

:: ============================================================
::  子程序: 设置本次运行的临时源 (不写入 pip.ini)
:: ============================================================
:SET_TEMP_SRC
cls
echo ==========================================================
echo        [临时指定源] 仅本次运行生效, 不写入 pip.ini
echo ==========================================================
if defined TEMP_SRC_DESC (
    echo  当前临时源: !TEMP_SRC_DESC!
    echo    X. 清除临时源 : 恢复跟随 pip.ini 配置源
) else (
    echo  当前未设置临时源, 各安装操作会逐次询问。
)
echo ----------------------------------------------------------
echo  [公共镜像源]
for /l %%n in (1,1,5) do (
    echo    %%n. !M%%n_NAME! : !M%%n_URL!
)
echo  [内网专用源]
for /l %%n in (6,1,%MIRROR_COUNT%) do (
    echo    %%n. !M%%n_NAME! : !M%%n_URL!
)
echo ----------------------------------------------------------
echo    9. PyPI 官方源 : %OFFICIAL_URL%
echo    C. 自定义源    : 手动输入 IP:端口 或完整 URL
echo    0. 返回上级菜单
echo ==========================================================
set "TS_SEL="
set /p "TS_SEL=请输入选项编号: "
if "%TS_SEL%"=="" goto SET_TEMP_SRC
if "%TS_SEL%"=="0" goto MENU_ONLINE
if /i "%TS_SEL%"=="X" (
    set "TEMP_SRC_ARGS="
    set "TEMP_SRC_DESC="
    echo [DONE] 已清除临时源, 恢复跟随 pip.ini 配置源。
    pause
    goto SET_TEMP_SRC
)
if /i "%TS_SEL%"=="C" goto TS_CUSTOM
if "%TS_SEL%"=="9" (
    set "TEMP_SRC_ARGS=--index-url %OFFICIAL_URL%"
    set "TEMP_SRC_DESC=PyPI 官方源"
    goto TS_DONE
)
set "VALID="
for /l %%n in (1,1,%MIRROR_COUNT%) do if "%TS_SEL%"=="%%n" set "VALID=1"
if not defined VALID (
    echo [错误] 无效的选项！
    ping -n 2 127.0.0.1 >nul
    goto SET_TEMP_SRC
)
set "TEMP_URL=!M%TS_SEL%_URL!"
set "TEMP_SRC_DESC=!M%TS_SEL%_NAME!"
goto TS_BUILD

:TS_CUSTOM
echo.
echo 示例 1 - devpi 简写 : 192.168.1.20:1616
echo 示例 2 - 完整地址   : http://192.168.1.20:1616/root/pypi/+simple/
set "CUSTOM_INPUT="
set /p "CUSTOM_INPUT=请输入自定义地址或 IP:端口: "
if "%CUSTOM_INPUT%"=="" goto SET_TEMP_SRC
echo %CUSTOM_INPUT% | findstr /i "^http" >nul
if errorlevel 1 (
    set "TEMP_URL=http://%CUSTOM_INPUT%/root/pypi/+simple/"
) else (
    set "TEMP_URL=%CUSTOM_INPUT%"
)
set "TEMP_SRC_DESC=自定义源"

:TS_BUILD
for /f "tokens=2 delims=/" %%a in ("%TEMP_URL%") do set "TEMP_HOST=%%a"
for /f "tokens=2,3 delims=:/" %%h in ("%TEMP_URL%") do set "TMPH_HOST=%%h" & set "TMPH_PORT=%%i"
if defined TMPH_PORT (
    powershell -NoProfile -Command "$c=New-Object Net.Sockets.TcpClient; try{if($c.ConnectAsync('%TMPH_HOST%',%TMPH_PORT%).Wait(2000)){exit 0}else{exit 1}}catch{exit 1}finally{$c.Dispose()}" <nul >nul 2>&1
    if errorlevel 1 echo [WARN] 内网源 %TMPH_HOST%:%TMPH_PORT% 无法连接 ^(服务端可能未启动^), 安装可能失败!
)
set "TEMP_SRC_ARGS=--index-url %TEMP_URL%"
echo %TEMP_URL% | findstr /i "^http://" >nul && set "TEMP_SRC_ARGS=%TEMP_SRC_ARGS% --trusted-host %TEMP_HOST%"

:TS_DONE
echo.
echo [DONE] 本次运行的安装源已设为: !TEMP_SRC_DESC!
echo        后续所有安装/下载操作将直接使用该源, 不再逐次询问。
pause
goto SET_TEMP_SRC

