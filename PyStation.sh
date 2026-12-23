#!/usr/bin/env bash
# ============================================================
#  PyStation.sh v1.4.1 - Python 库在线/离线一体化管理工具 (Linux 版)
#  平台: Debian 12 + pyenv (兼容其他系统 Python 管理)
#  移植自: PyStation.bat v1.2.0 (Windows)
#  功能: 配置源管理 | 在线安装(依赖/单库/PyTorch/升级pip/临时源)
#        离线部署(制作离线包/仓库管理/auto静默模式) | 环境诊断
#        pyenv 版本管理
#  用法: ./PyStation.sh [python命令或路径]
#        ./PyStation.sh requirements.txt    <- 直接用该清单进行依赖安装
#        ./PyStation.sh auto               <- 纯离线静默部署 (自动搜索 requirements*.txt)
#  注意: 本脚本必须为 LF 行尾、UTF-8 编码。
#        若从 Windows 拷贝, 先执行: sed -i 's/\r$//' PyStation.sh
# ============================================================

VERSION="1.4.1"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export PIP_DISABLE_PIP_VERSION_CHECK=1

# ---------- 参数解析 ----------
AUTO_MODE=0
REQ_PRESET=""
if [ "${1:-}" = "auto" ]; then
    AUTO_MODE=1
    PY="${2:-python}"
elif [ -n "${1:-}" ] && [[ "${1,,}" == *.txt ]]; then
    # 传入 requirements 清单: 直接进入 [在线安装-依赖安装]
    REQ_PRESET="$1"
    PY="python"
else
    PY="${1:-python}"
fi

# ---------- 镜像源定义（1-5 公共源, 6-8 内网源） ----------
MIRROR_COUNT=8
MIR_NAME=(
    "清华大学源" "阿里云源" "腾讯云源" "华为云源" "中科大源"
    "内网节点1"  "内网节点2" "内网节点3"
)
MIR_URL=(
    "https://pypi.tuna.tsinghua.edu.cn/simple/"
    "https://mirrors.aliyun.com/pypi/simple/"
    "https://mirrors.cloud.tencent.com/pypi/simple/"
    "https://repo.huaweicloud.com/repository/pypi/simple/"
    "https://pypi.mirrors.ustc.edu.cn/simple/"
    "http://192.168.1.10:1616/root/pypi/+simple/"
    "http://10.10.10.2:1616/root/pypi/+simple/"
    "http://10.175.180.2:1616/root/pypi/+simple/"
)

OFFICIAL_URL="https://pypi.org/simple"
USER_CONF="$HOME/.config/pip/pip.conf"
GLOBAL_CONF="/etc/pip.conf"
BASE_PKG_DIR="$SCRIPT_DIR/packages"
DEFAULT_PLATFORM="manylinux2014_x86_64"

# ============================================================
#  工具函数
# ============================================================
pause() { echo; read -rp "按回车键继续..." _ || exit 0; }
ask()   { if ! read -rp "$1" "$2"; then echo; exit 0; fi; }
err_wait() { echo "[错误] $1"; sleep 1; }

# URL -> HOST_PART / PORT_PART
parse_hostport() {
    local hp
    hp="${1#*://}"          # 去协议
    hp="${hp%%/*}"          # 去路径
    HOST_PART="${hp%%:*}"
    PORT_PART=""
    case "$hp" in *:*) PORT_PART="${hp##*:}" ;; esac
}

# TCP 连通性探测 (bash /dev/tcp, 失败时用 Python socket 兜底)
tcp_ok() {
    local h="$1" p="$2"
    if ! [[ "$p" =~ ^[0-9]+$ ]]; then return 0; fi
    if command -v timeout >/dev/null 2>&1; then
        timeout 3 bash -c "</dev/tcp/$h/$p" 2>/dev/null && return 0
        return 1
    fi
    "$PY" - <<PYEOF 2>/dev/null
import socket, sys
s = socket.socket(); s.settimeout(3)
sys.exit(0 if s.connect_ex(("$h", $p)) == 0 else 1)
PYEOF
}

# 内网源连通性预检警告 (URL 作为参数)
warn_source() {
    local url="$1"
    parse_hostport "$url"
    if [ -n "$PORT_PART" ] && ! tcp_ok "$HOST_PART" "$PORT_PART"; then
        echo "[WARN] 源 $HOST_PART:$PORT_PART 无法连接 (服务端可能未启动或端口未监听), 安装可能失败!"
    fi
}

# 当前生效 index-url (pip config get, 兜底解析 config list)
get_current_url() {
    local u
    u="$("$PY" -m pip config get global.index-url 2>/dev/null | tail -n 1)"
    if [ -z "$u" ]; then
        u="$("$PY" -m pip config list 2>/dev/null \
            | grep -i "index-url" | head -n 1 | cut -d= -f2- | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
    fi
    echo "$u"
}

# 显示当前源描述
cur_src_desc() {
    local u="$1"
    if [ -n "$u" ]; then echo "$u"; else echo "PyPI 官方默认源 (未配置 pip.conf)"; fi
}

# ============================================================
#  启动检查
# ============================================================
if ! "$PY" -c "import sys" >/dev/null 2>&1; then
    echo "[错误] 未找到有效的 Python 解释器: $PY"
    echo "       用法: ./PyStation.sh [python命令或路径]"
    if [ "$AUTO_MODE" = "1" ]; then exit 1; fi
    echo "       提示: 使用 pyenv 时直接运行 ./PyStation.sh 即可 (跟随 pyenv 当前版本)"
    exit 1
fi

get_py_desc() {
    "$PY" -c 'import sys, platform; print(platform.python_version() + "  -  " + sys.executable)' 2>/dev/null
}
PY_DESC="$(get_py_desc)"
[ -z "$PY_DESC" ] && PY_DESC="$PY"

# 缓存目录自适应
if [ -d "$SCRIPT_DIR/pip_cache" ]; then
    export PIP_CACHE_DIR="$SCRIPT_DIR/pip_cache"
fi

# ---------- auto 静默模式: 纯离线安装 (函数定义在下方, 直接内联执行) ----------
if [ "$AUTO_MODE" = "1" ]; then
    full_ver="$("$PY" -c 'import platform; print(platform.python_version())' 2>/dev/null)"
    cur_ver="${full_ver%.*}"
    if [ -z "$cur_ver" ]; then
        echo "[错误] 未检测到 Python 环境！"
        exit 1
    fi
    req_file="$(find "$SCRIPT_DIR" -maxdepth 1 -name 'requirements*.txt' -type f 2>/dev/null | sort | head -n1)"
    if [ -z "$req_file" ]; then
        echo "[错误] 脚本目录下未找到任何 requirements*.txt 依赖清单"
        echo "       搜索目录: $SCRIPT_DIR"
        exit 1
    fi
    req_count="$(find "$SCRIPT_DIR" -maxdepth 1 -name 'requirements*.txt' -type f 2>/dev/null | wc -l)"
    if [ "$req_count" -gt 1 ]; then
        echo "[信息] 检测到 $req_count 个清单文件, 自动选用第一个: $(basename "$req_file")"
    else
        echo "[信息] 已自动选择清单: $(basename "$req_file")"
    fi
    pkg_dir="${BASE_PKG_DIR}_${cur_ver}"
    echo "[信息] 正在为 Python $full_ver 纯离线安装依赖 (目录: packages_$cur_ver)..."
    if "$PY" -m pip install --no-index --find-links "$pkg_dir" \
        -r "$req_file"; then
        echo "[完成] 离线安装成功"
        exit 0
    else
        rc=$?
        echo "[错误] 离线安装失败, 错误码 $rc"
        exit "$rc"
    fi
fi

# ---------- 当前配置源连通性预检 (仅检测可达性, 代理不在本脚本管理范畴) ----------
CUR_SRC_URL="$(get_current_url)"
if [ -n "$CUR_SRC_URL" ]; then
    parse_hostport "$CUR_SRC_URL"
    if [ -n "$PORT_PART" ] && ! tcp_ok "$HOST_PART" "$PORT_PART"; then
        echo "[警告] 当前配置源 $HOST_PART:$PORT_PART 无法连接 (服务端可能未启动), 联网安装将会失败!"
        sleep 1
    fi
fi

# ============================================================
#  主菜单
# ============================================================
menu_main() {
    while true; do
        clear
        echo "=========================================================="
        echo "      PyStation v$VERSION - Python 库一体化管理工作站 (Linux)"
        echo "=========================================================="
        echo " [环境信息]"
        echo "  Python  : $PY_DESC"
        echo "  pyenv   : $(pyenv_desc)"
        echo "  当前源  : $(cur_src_desc "$(get_current_url)")"
        echo "----------------------------------------------------------"
        echo " [功能菜单]"
        echo "   1. 配置源     : 查看/切换/恢复/自定义 pip.conf 镜像源"
        echo "   2. 在线安装   : 依赖安装 / 单库 / PyTorch / 升级 pip"
        echo "   3. 离线部署   : 制作离线包 / 仓库管理 / auto 静默模式"
        echo "   4. 环境诊断   : 库清单 / 查询 / 导出 requirements / 清缓存"
        echo "   5. pyenv 管理 : 查看/切换 Python 版本"
        echo "   6. uv 工具链 : 安装 / 升级 / 检测 uv, 包安装提速"
        echo "   Q. 退出程序"
        echo "=========================================================="
        ask "请输入选项编号并按回车: " CHOICE
        case "$CHOICE" in
            1) menu_source ;;
            2) TEMP_SRC_ARGS=(); TEMP_SRC_DESC=""; menu_online ;;
            3) menu_offline ;;
            4) menu_diag ;;
            5) menu_pyenv ;;
            6) menu_uv ;;
            q|Q) exit 0 ;;
            *) err_wait "无效的选项，请重新输入！" ;;
        esac
    done
}

# pyenv 当前版本描述
pyenv_desc() {
    if command -v pyenv >/dev/null 2>&1; then
        local v
        v="$(pyenv version-name 2>/dev/null)"
        echo "version=${v:-未知}"
    else
        echo "未安装"
    fi
}

# ============================================================
#  一级菜单: 在线安装
# ============================================================
menu_online() {
    while true; do
        clear
        echo "=========================================================="
        echo "                [在线安装] 需要网络连接"
        echo "=========================================================="
        echo " 当前源    : $(cur_src_desc "$(get_current_url)")"
        if [ "${#TEMP_SRC_ARGS[@]}" -gt 0 ]; then
            echo " 本次临时源: $TEMP_SRC_DESC  (在 [5] 设置, 仅本次运行生效)"
        fi
        if uv_available; then
            echo " uv 引擎  : $(uv --version 2>/dev/null)  (安装时可选用加速)"
        else
            echo " uv 引擎  : 未安装 (主菜单 [6] 可安装, 包安装提速 10-100 倍)"
        fi
        echo "----------------------------------------------------------"
        echo "   1. 依赖安装       : Requirements 批量, 离线包优先+在线补齐"
        echo "   2. 单个库安装     : 输入库名或 版本 规格"
        echo "   3. PyTorch 安装   : 自动检测 GPU / CUDA 版本 / CPU"
        echo "   4. 升级 pip 工具链: 更新 pip / setuptools / wheel"
        echo "   5. 临时指定源     : 为本次运行的安装统一指定源"
        echo "   0. 返回主菜单"
        echo "=========================================================="
        ask "请输入选项编号: " CHOICE
        case "$CHOICE" in
            "") : ;;
            0) return ;;
            1) REQ_TARGET=""; REQ_TNAME=""; req_install ;;
            2) single_install ;;
            3) torch_install ;;
            4) upgrade_pip ;;
            5) set_temp_src ;;
            *) err_wait "无效的选项！" ;;
        esac
    done
}

# ------------------------------------------------------------
#  在线 1: 依赖安装 (Requirements 批量, 在线+离线包智能合并)
# ------------------------------------------------------------
pick_req() {
    REQ_TARGET=""; REQ_TNAME=""
    local files=() names=() f base
    for f in "$SCRIPT_DIR"/requirements*.txt; do
        [ -f "$f" ] || continue
        files+=("$f")
        base="${f##*/}"; names+=("$base")
    done
    REQ_COUNT=${#files[@]}
    if [ "$REQ_COUNT" -eq 0 ]; then
        echo "[警告] 在脚本目录下未找到任何 requirements*.txt 文件:"
        echo "       $SCRIPT_DIR/requirements*.txt"
        return 1
    fi
    echo " [检测到 $REQ_COUNT 个依赖清单文件]"
    local i=1
    for f in "${files[@]}"; do
        echo "   $i. ${names[$((i-1))]}  ->  $f"
        i=$((i+1))
    done
    echo "   0. 返回"
    echo "----------------------------------------------------------"
    while true; do
        ask "请选择文件编号: " REQ_SEL
        case "$REQ_SEL" in
            "") continue ;;
            0) return 1 ;;
            *)
                if [ "$REQ_SEL" -ge 1 ] 2>/dev/null && [ "$REQ_SEL" -le "$REQ_COUNT" ] 2>/dev/null; then
                    REQ_TARGET="${files[$((REQ_SEL-1))]}"
                    REQ_TNAME="${names[$((REQ_SEL-1))]}"
                    echo "[已选择] $REQ_TNAME"
                    return 0
                fi
                err_wait "无效的选项！"
                ;;
        esac
    done
}

req_install() {
    clear
    echo "=========================================================="
    echo "   [依赖安装] Requirements 批量 (在线 + 离线包智能合并)"
    echo "=========================================================="
    if [ -z "${REQ_TARGET:-}" ]; then
        pick_req || { pause; return; }
    else
        echo " [已选择] $REQ_TNAME (命令行传入)"
    fi

    local full_ver
    full_ver="$("$PY" -c 'import platform; print(platform.python_version())' 2>/dev/null)"
    CUR_VER="${full_ver%.*}"
    if [ -z "$CUR_VER" ]; then
        echo "[错误] 未检测到 Python 环境！"
        pause
        return
    fi
    PKG_DIR="${BASE_PKG_DIR}_${CUR_VER}"
    HAS_PKG=0; [ -d "$PKG_DIR" ] && HAS_PKG=1

    if [ "$HAS_PKG" -eq 0 ]; then
        echo
        echo "[信息] 本机 Python $CUR_VER 暂无离线包目录 packages_$CUR_VER, 将直接在线安装。"
        OFF_MODE=2
        OFF_ARGS=()
    else
        echo
        echo " 检测到本机离线包仓库: packages_$CUR_VER, 请选择安装模式:"
        echo "   1. 智能安装 (直接回车) : 本地包优先, 缺的在线补齐, 有新版自动升级"
        echo "   2. 锁定本地版本        : 本地已有包不升级, 仅在线补装缺少的库"
        echo "   3. 纯离线安装          : 严格脱网, 只用本地包, 缺库直接报错"
        echo "   0. 返回上级菜单"
        while true; do
            ask "请输入模式编号 (直接回车=1): " MODE_SEL
            case "$MODE_SEL" in
                ""|1) OFF_MODE=2; OFF_ARGS=(--upgrade --find-links "$PKG_DIR"); break ;;
                0) return ;;
                2)
                    OFF_MODE=3
                    # 从本地 wheel/sdist 文件名 (包名-版本-...) 生成本地版本约束文件
                    local constrain_file="$PKG_DIR/_constraints.txt" base name rest
                    : > "$constrain_file"
                    for base in "$PKG_DIR"/*.whl "$PKG_DIR"/*.tar.gz; do
                        [ -f "$base" ] || continue
                        base="${base##*/}"
                        if [[ "$base" == *.whl ]]; then base="${base%.whl}"; else base="${base%.tar.gz}"; fi
                        name="${base%%-*}"
                        rest="${base#*-}"
                        if [ "$name" != "$base" ]; then
                            echo "$name==${rest%%-*}" >> "$constrain_file"
                        fi
                    done
                    OFF_ARGS=(--find-links "$PKG_DIR" -c "$constrain_file")
                    break
                    ;;
                3) OFF_MODE=1; OFF_ARGS=(--no-index --find-links "$PKG_DIR"); break ;;
                *) err_wait "无效的选项！" ;;
            esac
        done
    fi

    pick_engine
    if [ "$OFF_MODE" -ne 1 ]; then
        echo
        echo " 请选择本次安装使用的源:"
        choose_src
        OFF_ARGS+=("${SRC_ARGS[@]}")
        echo
        echo "----------------------------------------------------------"
        echo " 安装计划:"
        echo "   清单   : $REQ_TARGET"
        [ "$HAS_PKG" -eq 1 ] && echo "   本地包 : $PKG_DIR"
        [ "$OFF_MODE" = "2" ] && echo "   模式   : 智能安装 (本地优先 + 在线补齐/升级)"
        [ "$OFF_MODE" = "3" ] && echo "   模式   : 锁定本地版本"
        echo "   在线源 : $SRC_DESC"
        [ "${#SRC_ARGS[@]}" -gt 0 ] && echo "   参数   : ${SRC_ARGS[*]}"
        if [ "$USE_UV" = "1" ]; then echo "   引擎   : uv (加速)"; else echo "   引擎   : pip"; fi
        echo "----------------------------------------------------------"
    else
        echo
        echo "----------------------------------------------------------"
        echo " 安装计划:"
        echo "   清单   : $REQ_TARGET"
        echo "   本地包 : $PKG_DIR (纯离线, 不联网)"
        if [ "$USE_UV" = "1" ]; then echo "   引擎   : uv (加速)"; else echo "   引擎   : pip"; fi
        echo "----------------------------------------------------------"
    fi

    ask "确认开始安装? (Y/N, 直接回车=Y): " CONFIRM
    case "$CONFIRM" in N|n) return ;; esac
    offline_run "$full_ver" "$CUR_VER"
}

# ------------------------------------------------------------
#  在线 2: 单个库安装
# ------------------------------------------------------------
single_install() {
    clear
    echo "=========================================================="
    echo "                [在线安装] 单个库安装"
    echo "=========================================================="
    echo " 示例: numpy    requests==2.31.0    含比较符请加英文引号 'torch>=2.0'"
    echo "----------------------------------------------------------"
    ask "请输入库名 (直接回车返回): " PKGSPEC
    [ -z "$PKGSPEC" ] && return
    choose_src
    pick_engine
    echo
    echo "----------------------------------------------------------"
    echo " 安装计划:"
    echo "   库     : $PKGSPEC"
    echo "   源     : $SRC_DESC"
    [ "${#SRC_ARGS[@]}" -gt 0 ] && echo "   参数   : ${SRC_ARGS[*]}"
    if [ "$USE_UV" = "1" ]; then echo "   引擎   : uv (加速)"; else echo "   引擎   : pip"; fi
    echo "----------------------------------------------------------"
    ask "确认开始安装? (Y/N, 直接回车=Y): " CONFIRM
    case "$CONFIRM" in N|n) return ;; esac
    echo
    if run_pip_install "$PKGSPEC" "${SRC_ARGS[@]}"; then
        echo "[完成] 安装完成！可用 [环境诊断-查询指定库] 验证。"
    else
        echo "[警告] 安装异常，请检查上方报错信息。"
    fi
    pause
}


# ------------------------------------------------------------
#  uv 加速引擎 (可选): uv 不读取 pip.conf, 镜像源经参数透传
# ------------------------------------------------------------
USE_UV=""        # ""=本会话未询问; 1=用 uv; 0=用 pip

uv_available() {
    command -v uv >/dev/null 2>&1 || return 1
    uv --version >/dev/null 2>&1
}

# 引擎选择: uv 可用且本会话未询问时询问一次, 结果会话级记忆 (uv 不可用静默走 pip)
pick_engine() {
    [ -n "$USE_UV" ] && return 0
    if ! uv_available; then
        USE_UV=0
        return 0
    fi
    echo
    echo " [uv] 检测到 uv 加速引擎: $(uv --version 2>/dev/null)"
    echo "      安装速度比 pip 快 10-100 倍, 镜像源自动透传 (uv 不读取 pip.conf)"
    local ans
    ask "本次安装是否使用 uv 引擎? (y/N, 直接回车=N): " ans
    case "$ans" in
        y|Y) USE_UV=1 ;;
        *)   USE_UV=0 ;;
    esac
    return 0
}

# pip 参数 -> uv 参数: 剔除 --timeout N (uv 不支持), 转为 UV_HTTP_TIMEOUT 环境变量
convert_args_for_uv() {
    UV_ARGS=()
    local a next_is_val=0
    for a in "$@"; do
        if [ "$next_is_val" -eq 1 ]; then
            export UV_HTTP_TIMEOUT="$a"
            next_is_val=0
            continue
        fi
        case "$a" in
            --timeout)   next_is_val=1 ;;
            --timeout=*) export UV_HTTP_TIMEOUT="${a#--timeout=}" ;;
            *)           UV_ARGS+=("$a") ;;
        esac
    done
    return 0
}

# 统一安装入口: 按引擎选择执行 uv pip install -p <解释器> 或 python -m pip install
run_pip_install() {
    if [ "$USE_UV" = "1" ]; then
        convert_args_for_uv "$@"
        uv pip install --python "$PY" ${UV_ARGS[@]+"${UV_ARGS[@]}"}
        local _rc=$?
        if [ "$_rc" -ne 0 ]; then
            echo
            echo "[警告] uv 引擎安装失败 (退出码 $_rc), 自动回退 pip 重试..."
            "$PY" -m pip install "$@"
            return $?
        fi
        return 0
    fi
    "$PY" -m pip install "$@"
}

# ------------------------------------------------------------
#  [6] uv 工具链菜单: 安装 / 升级 / 检测
# ------------------------------------------------------------
menu_uv() {
    while true; do
        clear
        echo "=========================================================="
        echo "                [uv 工具链] 包安装加速引擎"
        echo "=========================================================="
        if uv_available; then
            echo " uv 状态  : $(uv --version 2>/dev/null)"
        else
            echo " uv 状态  : 未安装"
            echo "          : uv 由 Astral 以 Rust 实现, 单二进制约 30MB,"
            echo "            安装依赖比 pip 快 10-100 倍, 命令与 pip 兼容"
        fi
        echo "----------------------------------------------------------"
        echo "   1. 查看详情       : 版本 / 路径 / 缓存目录 / 托管 Python"
        echo "   2. 安装 uv        : 官方脚本一键安装 (~/.local/bin)"
        echo "   3. 升级 uv        : uv self update"
        echo "   0. 返回主菜单"
        echo "=========================================================="
        ask "请输入选项编号: " CHOICE
        case "$CHOICE" in
            "") : ;;
            0) return ;;
            1)
                echo
                if uv_available; then
                    echo " 版本     : $(uv --version 2>/dev/null)"
                    echo " 路径     : $(command -v uv)"
                    echo " 缓存目录 : $(uv cache dir 2>/dev/null || echo '未知')"
                    local pylist
                    pylist="$(uv python list --only-installed 2>/dev/null | head -5)"
                    if [ -n "$pylist" ]; then
                        echo " 托管 Py  :"
                        echo "$pylist" | sed 's/^/   /'
                    else
                        echo " 托管 Py  : (无, uv 按需自动下载)"
                    fi
                else
                    echo "[提示] uv 未安装, 请先使用选项 2 安装。"
                fi
                pause
                ;;
            2)
                echo
                echo "[信息] 通过官方脚本安装 uv (需要网络)..."
                if curl -LsSf https://astral.sh/uv/install.sh | sh; then
                    [ -d "$HOME/.local/bin" ] && export PATH="$HOME/.local/bin:$PATH"
                    echo "[完成] 安装完成! 已将 $HOME/.local/bin 加入本次会话 PATH。"
                    echo "       新开的终端如无法直接使用 uv, 请确认该目录在 PATH 中。"
                else
                    echo "[警告] 安装失败, 请检查网络后重试,"
                    echo "       或参考 https://docs.astral.sh/uv/ 手动安装。"
                fi
                pause
                ;;
            3)
                echo
                if uv_available; then
                    uv self update || echo "[警告] 升级失败 (仅独立安装版支持 self update)。"
                else
                    echo "[提示] uv 未安装, 请先使用选项 2 安装。"
                fi
                pause
                ;;
            *) err_wait "无效的选项！" ;;
        esac
    done
}

# ------------------------------------------------------------
#  在线 3: PyTorch 安装（独立模块）
# ------------------------------------------------------------
gpu_detect() {
    if command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi >/dev/null 2>&1; then
        return 0
    fi
    return 1
}

# 从 PyTorch 官方 wheel 索引获取最新 CUDA 版本号 (纯数字, 如 136), 失败输出空串
fetch_latest_cuda() {
    local out=""
    out=$(curl -s --max-time 8 "https://download.pytorch.org/whl/" 2>/dev/null \
        | grep -oE '"cu[0-9]+/"' | grep -oE '[0-9]+' | sort -n | tail -n 1) || true
    if [ -z "$out" ]; then
        out=$(wget -q -T 8 -O - "https://download.pytorch.org/whl/" 2>/dev/null \
            | grep -oE '"cu[0-9]+/"' | grep -oE '[0-9]+' | sort -n | tail -n 1) || true
    fi
    printf '%s' "$out"
    return 0
}

torch_install() {
    clear
    echo "=========================================================="
    echo "                 [PyTorch 安装] 独立模块"
    echo "=========================================================="
    LATEST_TAG="cu135"; LATEST_NOTE=""
    if gpu_detect; then
        GPU_INFO="检测到 NVIDIA GPU"
        T_MAX=$(fetch_latest_cuda)
        case "$T_MAX" in
            ''|*[!0-9]*) LATEST_NOTE=" (官网获取失败, 已回退)" ;;
            *) LATEST_TAG="cu$T_MAX" ;;
        esac
        GPU_SUGGEST="$LATEST_TAG$LATEST_NOTE"
    else
        GPU_INFO="未检测到 NVIDIA GPU"; GPU_SUGGEST="CPU"
    fi
    echo " [GPU 检测] $GPU_INFO  ->  推荐版本: $GPU_SUGGEST"
    echo "----------------------------------------------------------"
    echo " 说明: CUDA 版本需使用 PyTorch 官方源下载"
    echo "       (国内镜像不含 CUDA 版 wheel 包)，CPU 版可走镜像源。"
    echo "       Linux 下 CUDA 版依赖驱动与 CUDA 运行时兼容性, 请确认"
    echo "       服务器 nvidia-smi 显示的驱动支持的 CUDA 上限。"
    echo "----------------------------------------------------------"
    echo "   1. 自动检测安装 (直接回车) : GPU -> 官网最新 CUDA / 无 GPU -> CPU"
    echo "   2. CUDA 13.5   (cu135)"
    echo "   3. CUDA 13.2   (cu132)"
    echo "   4. CUDA 12.6   (cu126)"
    echo "   5. CUDA 12.1   (cu121)"
    echo "   6. 自定义 CUDA 版本 (输入如 cu130 / 130, 自动验证存在性)"
    echo "   7. CPU 版本    (可选择镜像源加速)"
    echo "   0. 返回上级菜单"
    echo "=========================================================="
    ask "请输入选项编号 (直接回车=1): " T_SEL
    [ -z "$T_SEL" ] && T_SEL=1
    case "$T_SEL" in
        0) return ;;
        1)
            if gpu_detect; then
                TORCH_IDX="https://download.pytorch.org/whl/$LATEST_TAG"
                torch_cuda
            else
                torch_cpu
            fi
            ;;
        2) TORCH_IDX="https://download.pytorch.org/whl/cu135"; torch_cuda ;;
        3) TORCH_IDX="https://download.pytorch.org/whl/cu132"; torch_cuda ;;
        4) TORCH_IDX="https://download.pytorch.org/whl/cu126"; torch_cuda ;;
        5) TORCH_IDX="https://download.pytorch.org/whl/cu121"; torch_cuda ;;
        6)
            ask "请输入 CUDA 版本号 (如 cu130 或 130): " T_CUS
            T_CUS="${T_CUS#cu}"; T_CUS="${T_CUS#CU}"
            case "$T_CUS" in
                ''|*[!0-9]*)
                    err_wait "无效的 CUDA 版本号: $T_CUS (示例: cu130 或 130)"
                    torch_install
                    ;;
                *)
                    T_CODE=$(curl -s -o /dev/null -w '%{http_code}' --max-time 8 "https://download.pytorch.org/whl/cu$T_CUS/" 2>/dev/null)
                    case "$T_CODE" in
                        200) TORCH_IDX="https://download.pytorch.org/whl/cu$T_CUS"; torch_cuda ;;
                        403|404)
                            err_wait "CUDA 版本 cu$T_CUS 在官方索引不存在 ($T_CODE)"
                            torch_install
                            ;;
                        *)
                            echo "[警告] 无法在线验证 cu$T_CUS 存在性 (网络受限), 按输入继续..."
                            TORCH_IDX="https://download.pytorch.org/whl/cu$T_CUS"
                            torch_cuda
                            ;;
                    esac
                    ;;
            esac
            ;;
        7) torch_cpu ;;
        *) err_wait "无效的选项！" ;;
    esac
}

torch_cuda() {
    echo
    echo "[信息] 即将安装 CUDA 版 torch/torchvision:"
    echo "       索引源: $TORCH_IDX"
    pick_engine
    if [ "$USE_UV" = "1" ]; then echo "       引擎  : uv (加速)"; else echo "       引擎  : pip"; fi
    ask "确认开始安装? (Y/N, 直接回车=Y): " CONFIRM
    case "$CONFIRM" in N|n) return ;; esac
    echo
    if run_pip_install -U torch torchvision --index-url "$TORCH_IDX"; then
        echo "[完成] PyTorch (CUDA) 安装完成！"
    else
        echo "[警告] PyTorch 安装异常，请检查上方报错信息。"
    fi
    torch_verify
}

torch_cpu() {
    choose_src
    echo
    echo "[信息] 即将安装 CPU 版 torch/torchvision:"
    echo "       源: $SRC_DESC"
    [ "${#SRC_ARGS[@]}" -gt 0 ] && echo "       参数: ${SRC_ARGS[*]}"
    pick_engine
    if [ "$USE_UV" = "1" ]; then echo "       引擎  : uv (加速)"; else echo "       引擎  : pip"; fi
    ask "确认开始安装? (Y/N, 直接回车=Y): " CONFIRM
    case "$CONFIRM" in N|n) return ;; esac
    echo
    if run_pip_install -U torch torchvision "${SRC_ARGS[@]}"; then
        echo "[完成] PyTorch (CPU) 安装完成！"
    else
        echo "[警告] PyTorch 安装异常，请检查上方报错信息。"
    fi
    torch_verify
}

torch_verify() {
    echo
    echo "[信息] 正在验证安装结果..."
    "$PY" -c "import torch; print('[信息] torch ' + torch.__version__ + ', CUDA available: ' + str(torch.cuda.is_available()))" 2>/dev/null \
        || echo "[警告] torch 导入失败，请检查安装日志。"
    pause
}

# ------------------------------------------------------------
#  在线 4: 升级 pip 工具链
# ------------------------------------------------------------
upgrade_pip() {
    clear
    echo "=========================================================="
    echo "              [在线安装] 升级 pip 工具链"
    echo "=========================================================="
    choose_src
    echo
    ask "确认升级 pip / setuptools / wheel ? (Y/N, 直接回车=Y): " CONFIRM
    case "$CONFIRM" in N|n) return ;; esac
    echo
    if "$PY" -m pip install -U pip setuptools wheel "${SRC_ARGS[@]}"; then
        echo "[完成] 升级完成！"
    else
        echo "[警告] 升级异常，请检查上方报错信息。"
    fi
    pause
}

# ============================================================
#  一级菜单: 离线部署
# ============================================================
menu_offline() {
    while true; do
        clear
        echo "=========================================================="
        echo "              [离线部署] 无网络环境适用"
        echo "=========================================================="
        echo " 离线包仓库: ${BASE_PKG_DIR}_目标Python版本  (如 packages_3.12)"
        echo "----------------------------------------------------------"
        echo "   1. 制作离线包   : 在【有网机器】下载依赖到 packages_X.Y"
        echo "   2. 查看离线包仓库"
        echo "   3. 清理离线包目录"
        echo "   4. auto 静默模式说明 (供远程脚本调用)"
        echo "   0. 返回主菜单"
        echo "=========================================================="
        ask "请输入选项编号: " CHOICE
        case "$CHOICE" in
            "") : ;;
            0) return ;;
            1) offline_make ;;
            2) offline_view ;;
            3) offline_clean ;;
            4) offline_auto_help ;;
            *) err_wait "无效的选项！" ;;
        esac
    done
}

# ------------------------------------------------------------
#  离线 1: 制作离线包
# ------------------------------------------------------------
offline_make() {
    clear
    echo "=========================================================="
    echo "        [离线部署] 制作离线包 (在有网机器上运行)"
    echo "=========================================================="
    pick_req || { pause; return; }

    echo
    echo " 请选择【目标机器】的 Python 版本:"
    echo "   1. Python 3.10      2. Python 3.11"
    echo "   3. Python 3.12      4. Python 3.13"
    echo "   5. 手动输入其他版本 (如 3.9)"
    echo "   0. 返回上级菜单"
    ask "请输入版本选项: " VER_SEL
    case "$VER_SEL" in
        ""|0) return ;;
        1) TGT_VER="3.10" ;;
        2) TGT_VER="3.11" ;;
        3) TGT_VER="3.12" ;;
        4) TGT_VER="3.13" ;;
        5)
            ask "请输入目标 Python 主次版本号 (例如 3.9): " TGT_VER
            [ -z "$TGT_VER" ] && return
            ;;
        *) err_wait "无效的选项！"; return ;;
    esac
    PKG_DIR="${BASE_PKG_DIR}_${TGT_VER}"

    echo
    echo " 请选择【目标机器】的平台标签 (Linux wheel 支持范围):"
    echo "   1. manylinux2014_x86_64 (通用, glibc>=2.17, 推荐)"
    echo "   2. manylinux_2_28_x86_64 (glibc>=2.28)"
    echo "   3. manylinux_2_36_x86_64 (Debian 12 本机, glibc>=2.36)"
    echo "   4. 手动输入平台标签"
    echo "   0. 返回上级菜单"
    ask "请输入平台选项: " PLAT_SEL
    case "$PLAT_SEL" in
        ""|0) return ;;
        1) TGT_PLATFORM="$DEFAULT_PLATFORM" ;;
        2) TGT_PLATFORM="manylinux_2_28_x86_64" ;;
        3) TGT_PLATFORM="manylinux_2_36_x86_64" ;;
        4)
            ask "请输入平台标签 (如 manylinux2014_aarch64): " TGT_PLATFORM
            [ -z "$TGT_PLATFORM" ] && return
            ;;
        *) err_wait "无效的选项！"; return ;;
    esac

    echo
    echo " 请选择【下载离线包】使用的源:"
    CHOOSE_SRC_PREV_SEL=""   # 重置上次的记忆
    DOWNLOAD_PREV_RESET=1    # 标记为下载流程
    choose_src
    echo
    echo "----------------------------------------------------------"
    echo " 下载计划:"
    echo "   清单    : $REQ_TARGET"
    echo "   目标版本: Python $TGT_VER ($TGT_PLATFORM, 仅二进制 wheel)"
    echo "   保存至  : $PKG_DIR"
    echo "   源      : $SRC_DESC"
    [ "${#SRC_ARGS[@]}" -gt 0 ] && echo "   参数    : ${SRC_ARGS[*]}"
    echo "----------------------------------------------------------"
    ask "确认开始下载? (Y/N, 直接回车=Y): " CONFIRM
    case "$CONFIRM" in N|n) return ;; esac
    mkdir -p "$PKG_DIR"
    echo
    echo "[信息] 正在下载离线包..."
    if "$PY" -m pip download -d "$PKG_DIR" -r "$REQ_TARGET" \
        --python-version "$TGT_VER" --only-binary=:all: \
        --platform "$TGT_PLATFORM" "${SRC_ARGS[@]}"; then
        echo "[完成] Python $TGT_VER 离线包已全部下载至 $PKG_DIR"
    else
        echo "[警告] 部分依赖下载可能失败，请检查上方报错信息。"
    fi
    pause
}

# ------------------------------------------------------------
#  auto 静默模式说明（实际执行逻辑内联在启动区）
#  自动搜索脚本目录下第一个 requirements*.txt + packages_版本 目录
# ------------------------------------------------------------

offline_run() {
    local full_ver="$1" cur_ver="$2"
    if [ "$OFF_MODE" = "1" ]; then
        echo "[信息] 正在为 Python $full_ver 纯离线安装依赖 (目录: packages_$cur_ver)..."
    elif [ "$OFF_MODE" = "2" ]; then
        echo "[信息] 正在为 Python $full_ver 安装依赖 (智能混合, 自动选用更新版本)..."
    else
        echo "[信息] 正在为 Python $full_ver 安装依赖 (锁定本地版本, 仅补装缺少的库)..."
    fi
    if run_pip_install "${OFF_ARGS[@]}" -r "$REQ_TARGET"; then
        echo "[完成] Python $cur_ver 所有依赖安装完毕！"
    else
        echo "[警告] 部分依赖安装异常，请查看上方报错信息。"
    fi
    pause
}

# ------------------------------------------------------------
#  离线 2: 查看离线包仓库
# ------------------------------------------------------------
offline_view() {
    clear
    echo "=========================================================="
    echo "              [离线部署] 离线包仓库一览"
    echo "=========================================================="
    local d found=0 base cnt
    for d in "$SCRIPT_DIR"/packages_*; do
        [ -d "$d" ] || continue
        found=1
        base="${d##*/}"
        cnt=$(ls -1 "$d" 2>/dev/null | wc -l)
        echo "   [$base]  -  $cnt 个包文件"
    done
    if [ "$found" -eq 0 ]; then
        echo "   (空) 未发现任何 packages_* 离线包目录"
    fi
    echo "----------------------------------------------------------"
    echo "   仓库根路径: $SCRIPT_DIR"
    pause
}

# ------------------------------------------------------------
#  离线 3: 清理离线包目录
# ------------------------------------------------------------
offline_clean() {
    clear
    echo "=========================================================="
    echo "            [离线部署] 清理离线包目录"
    echo "=========================================================="
    local dirs=() d idx=0 base
    for d in "$SCRIPT_DIR"/packages_*; do
        [ -d "$d" ] || continue
        dirs+=("$d"); idx=$((idx+1))
        echo "   [$idx] ${d##*/}"
    done
    if [ "$idx" -eq 0 ]; then
        echo "   (空) 未发现任何离线包目录，无需清理。"
        pause
        return
    fi
    echo "   A. 清空以上全部目录"
    echo "   0. 返回上级菜单"
    echo "----------------------------------------------------------"
    echo " [注意] 删除后需重新联网制作离线包，请确认目录不再需要！"
    ask "请输入要删除的目录编号 (A=全部, 0=返回): " CLEAN_SEL
    case "$CLEAN_SEL" in
        ""|0) return ;;
        A|a) : ;;
        *)
            if ! [ "$CLEAN_SEL" -ge 1 ] 2>/dev/null || ! [ "$CLEAN_SEL" -le "$idx" ] 2>/dev/null; then
                err_wait "无效的选项！"
                return
            fi
            ;;
    esac

    echo
    if [ "${CLEAN_SEL^^}" = "A" ]; then
        echo " 即将删除以上全部 $idx 个离线包目录: ${dirs[*]}"
    else
        echo " 即将删除: ${dirs[$((CLEAN_SEL-1))]}"
    fi
    ask "确认删除? (输入 Y 确认, 其他键取消): " CONFIRM
    [ "${CONFIRM^^}" = "Y" ] || return

    local del_count=0
    if [ "${CLEAN_SEL^^}" = "A" ]; then
        for d in "${dirs[@]}"; do
            rm -rf "$d"
            del_count=$((del_count+1))
            echo "[完成] 已删除: ${d##*/}"
        done
    else
        d="${dirs[$((CLEAN_SEL-1))]}"
        rm -rf "$d"
        del_count=$((del_count+1))
        if [ -d "$d" ]; then
            echo "[警告] 删除失败: $d"
        else
            echo "[完成] 已删除: ${d##*/}"
        fi
    fi
    echo "[信息] 共删除 $del_count 个目录。"
    pause
}

# ------------------------------------------------------------
#  离线 4: auto 静默模式说明
# ------------------------------------------------------------
offline_auto_help() {
    clear
    echo "=========================================================="
    echo "            [离线部署] auto 静默模式说明"
    echo "=========================================================="
    echo " 用法: ./PyStation.sh auto"
    echo " 行为: 自动检测当前 Python 版本, 自动搜索脚本目录下"
    echo "       第一个 requirements*.txt 清单 (多个时取名称排序"
    echo "       最前), 从 packages_版本 目录静默离线安装, 不显示"
    echo "       菜单、不暂停, 结束后返回状态码。"
    echo " 退出码: 0 = 成功, 非 0 = 失败 (供远程部署脚本调用)"
    echo " 示例: ./PyStation.sh auto            # 跟随 pyenv 当前版本"
    echo "       ./PyStation.sh auto python3.12 # 指定解释器"
    echo "=========================================================="
    pause
}

# ============================================================
#  一级菜单: 配置源（pip.conf 管理）
# ============================================================
menu_source() {
    while true; do
        clear
        echo "=========================================================="
        echo "                  [配置源] pip.conf 管理"
        echo "=========================================================="
        echo " [当前生效配置]"
        local has_cfg=0 line
        while IFS= read -r line; do
            case "$line" in *:env:*) continue ;; esac
            echo "   $line"
            has_cfg=1
        done < <("$PY" -m pip config list 2>/dev/null)
        if [ "$has_cfg" -eq 0 ]; then
            echo "   当前为 PyPI 官方默认源 - 无本地 pip.conf 配置文件"
        fi
        local cur_u
        cur_u="$(get_current_url)"
        if [ -n "$cur_u" ]; then
            echo "   当前生效源: $cur_u"
        else
            echo "   当前生效源: PyPI 官方源 https://pypi.org/simple"
        fi
        echo "----------------------------------------------------------"
        echo " [公共镜像源] - 选择后写入 pip.conf 作为全局默认"
        for i in 1 2 3 4 5; do
            echo "   $i. ${MIR_NAME[$((i-1))]} : ${MIR_URL[$((i-1))]}"
        done
        echo "----------------------------------------------------------"
        echo " [内网专用源] - 仅内网环境可达"
        for i in 6 7 8; do
            echo "   $i. ${MIR_NAME[$((i-1))]} : ${MIR_URL[$((i-1))]}"
        done
        echo "----------------------------------------------------------"
        echo "   9. 自定义源   : 手动输入 IP:端口 或完整 URL"
        echo "   R. 恢复官方源 : 删除本地 pip.conf 配置文件"
        echo "   D. 配置目录   : $HOME/.config/pip"
        echo "   0. 返回主菜单"
        echo "=========================================================="
        ask "请输入选项编号并按回车: " CHOICE
        case "$CHOICE" in
            0) return ;;
            R|r) reset_official; continue ;;
            D|d) mkdir -p "$(dirname "$USER_CONF")"; xdg-open "$(dirname "$USER_CONF")" >/dev/null 2>&1 \
                 || echo "[提示] 请自行打开目录: $(dirname "$USER_CONF")"; sleep 1; continue ;;
            9) src_custom; continue ;;
            1|2|3|4|5|6|7|8)
                target_url="${MIR_URL[$((CHOICE-1))]}"
                apply_source
                ;;
            *) err_wait "无效的选项，请重新输入！" ;;
        esac
    done
}

# devpi 简写支持: 192.168.1.20:1616 -> http://.../root/pypi/+simple/
src_custom() {
    echo
    echo " 示例 1 - devpi 简写 : 192.168.1.20:1616"
    echo " 示例 2 - 完整地址   : http://192.168.1.20:1616/root/pypi/+simple/"
    ask "请输入自定义地址或 IP:端口: " CUSTOM_INPUT
    [ -z "$CUSTOM_INPUT" ] && return
    case "$CUSTOM_INPUT" in
        http*|https*) target_url="$CUSTOM_INPUT" ;;
        *)            target_url="http://$CUSTOM_INPUT/root/pypi/+simple/" ;;
    esac
    apply_source
}

apply_source() {
    echo
    echo "正在应用配置..."
    mkdir -p "$(dirname "$USER_CONF")"
    [ -f "$GLOBAL_CONF" ] && rm -f "$GLOBAL_CONF" 2>/dev/null
    parse_hostport "$target_url"
    {
        echo "[global]"
        echo "index-url = $target_url"
        echo "trusted-host = $HOST_PART"
        echo "timeout = 60"
    } > "$USER_CONF"

    echo "----------------------------------------------------------"
    echo "[成功] 已切换 pip 源！当前生效配置如下:"
    "$PY" -m pip config list 2>/dev/null | while IFS= read -r line; do
        case "$line" in *:env:*) continue ;; esac
        echo "   $line"
    done
    echo "----------------------------------------------------------"
    pause
}

reset_official() {
    echo
    echo "正在恢复 PyPI 官方默认源..."
    rm -f "$USER_CONF" 2>/dev/null
    rm -f "$GLOBAL_CONF" 2>/dev/null
    echo "[成功] 已清除本地配置，恢复为官方默认源 - $OFFICIAL_URL/"
    echo "       (若 /etc/pip.conf 因无权限未删除, 请用 sudo 手动处理)"
    echo "----------------------------------------------------------"
    pause
}

# ============================================================
#  子程序: 临时源选择（用于本次安装/下载，不写入 pip.conf）
#  返回: SRC_ARGS 数组, SRC_DESC 描述
# ============================================================
build_src_args() {
    local url="$1"
    parse_hostport "$url"
    SRC_ARGS=(--index-url "$url" --timeout 60)
    case "$url" in
        http://*) SRC_ARGS+=(--trusted-host "$HOST_PART") ;;
    esac
    # 内网源连通性预检
    if [ -n "$PORT_PART" ] && ! tcp_ok "$HOST_PART" "$PORT_PART"; then
        echo "[警告] 内网源 $HOST_PART:$PORT_PART 无法连接 (服务端可能未启动), 安装可能失败!"
    fi
}

choose_src() {
    # 若已在 [5] 设置本次临时源, 直接沿用
    if [ "${#TEMP_SRC_ARGS[@]}" -gt 0 ]; then
        SRC_ARGS=("${TEMP_SRC_ARGS[@]}")
        SRC_DESC="$TEMP_SRC_DESC (本次临时源)"
        return
    fi
    while true; do
        echo
        echo "----------------------------------------------------------"
        echo " 请选择【本次操作】使用的源:"
        echo "   0. 使用当前配置源 (pip.conf 全局配置，不附加参数)"
        echo " [公共镜像源]"
        for i in 1 2 3 4 5; do
            echo "   $i. ${MIR_NAME[$((i-1))]} : ${MIR_URL[$((i-1))]}  (临时)"
        done
        echo " [内网专用源]"
        for i in 6 7 8; do
            echo "   $i. ${MIR_NAME[$((i-1))]} : ${MIR_URL[$((i-1))]}  (临时)"
        done
        echo "   9. PyPI 官方源 : $OFFICIAL_URL  (临时)"
        echo "   C. 自定义源    : 手动输入 IP:端口 或完整 URL  (临时)"
        ask "输入编号 (直接回车选 0): " SRC_SEL
        case "$SRC_SEL" in
            ""|0) SRC_ARGS=(); SRC_DESC="当前配置源"; return ;;
            9) SRC_ARGS=(--index-url "$OFFICIAL_URL"); SRC_DESC="PyPI 官方源 (临时)"; return ;;
            C|c)
                echo
                echo " 示例 1 - devpi 简写 : 192.168.1.20:1616"
                echo " 示例 2 - 完整地址   : http://192.168.1.20:1616/root/pypi/+simple/"
                ask "请输入自定义地址或 IP:端口: " CUSTOM_INPUT
                [ -z "$CUSTOM_INPUT" ] && continue
                case "$CUSTOM_INPUT" in
                    http*|https*) temp_url="$CUSTOM_INPUT" ;;
                    *)            temp_url="http://$CUSTOM_INPUT/root/pypi/+simple/" ;;
                esac
                SRC_DESC="自定义源 (临时)"
                build_src_args "$temp_url"
                return
                ;;
            1|2|3|4|5|6|7|8)
                temp_url="${MIR_URL[$((SRC_SEL-1))]}"
                SRC_DESC="${MIR_NAME[$((SRC_SEL-1))]} (临时)"
                build_src_args "$temp_url"
                return
                ;;
            *) err_wait "无效的选项，请重新选择！" ;;
        esac
    done
}

# ============================================================
#  子程序: 设置本次运行的临时源 (不写入 pip.conf)
# ============================================================
set_temp_src() {
    while true; do
        clear
        echo "=========================================================="
        echo "      [临时指定源] 仅本次运行生效, 不写入 pip.conf"
        echo "=========================================================="
        if [ "${#TEMP_SRC_ARGS[@]}" -gt 0 ]; then
            echo " 当前临时源: $TEMP_SRC_DESC"
            echo "   X. 清除临时源 : 恢复跟随 pip.conf 配置源"
        else
            echo " 当前未设置临时源, 各安装操作会逐次询问。"
        fi
        echo "----------------------------------------------------------"
        echo " [公共镜像源]"
        for i in 1 2 3 4 5; do
            echo "   $i. ${MIR_NAME[$((i-1))]} : ${MIR_URL[$((i-1))]}"
        done
        echo " [内网专用源]"
        for i in 6 7 8; do
            echo "   $i. ${MIR_NAME[$((i-1))]} : ${MIR_URL[$((i-1))]}"
        done
        echo "----------------------------------------------------------"
        echo "   9. PyPI 官方源 : $OFFICIAL_URL"
        echo "   C. 自定义源    : 手动输入 IP:端口 或完整 URL"
        echo "   0. 返回上级菜单"
        echo "=========================================================="
        ask "请输入选项编号: " TS_SEL
        case "$TS_SEL" in
            ""|0) return ;;
            X|x)
                TEMP_SRC_ARGS=(); TEMP_SRC_DESC=""
                echo "[完成] 已清除临时源, 恢复跟随 pip.conf 配置源。"
                pause
                ;;
            C|c)
                echo
                echo " 示例 1 - devpi 简写 : 192.168.1.20:1616"
                echo " 示例 2 - 完整地址   : http://192.168.1.20:1616/root/pypi/+simple/"
                ask "请输入自定义地址或 IP:端口: " CUSTOM_INPUT
                [ -z "$CUSTOM_INPUT" ] && continue
                case "$CUSTOM_INPUT" in
                    http*|https*) temp_url="$CUSTOM_INPUT" ;;
                    *)            temp_url="http://$CUSTOM_INPUT/root/pypi/+simple/" ;;
                esac
                TEMP_SRC_DESC="自定义源"
                TEMP_SRC_ARGS=(--index-url "$temp_url")
                parse_hostport "$temp_url"
                case "$temp_url" in http://*) TEMP_SRC_ARGS+=(--trusted-host "$HOST_PART") ;; esac
                ts_done
                ;;
            9)
                TEMP_SRC_ARGS=(--index-url "$OFFICIAL_URL")
                TEMP_SRC_DESC="PyPI 官方源"
                ts_done
                ;;
            1|2|3|4|5|6|7|8)
                temp_url="${MIR_URL[$((TS_SEL-1))]}"
                TEMP_SRC_DESC="${MIR_NAME[$((TS_SEL-1))]}"
                TEMP_SRC_ARGS=(--index-url "$temp_url")
                parse_hostport "$temp_url"
                case "$temp_url" in http://*) TEMP_SRC_ARGS+=(--trusted-host "$HOST_PART") ;; esac
                # 临时内网源连通性预检
                if [ -n "$PORT_PART" ] && ! tcp_ok "$HOST_PART" "$PORT_PART"; then
                    echo "[警告] 内网源 $HOST_PART:$PORT_PART 无法连接 (服务端可能未启动), 安装可能失败!"
                fi
                ts_done
                ;;
            *) err_wait "无效的选项！" ;;
        esac
    done
}

ts_done() {
    echo
    echo "[完成] 本次运行的安装源已设为: $TEMP_SRC_DESC"
    echo "       后续所有安装/下载操作将直接使用该源, 不再逐次询问。"
    pause
}

# ============================================================
#  一级菜单: 环境诊断
# ============================================================
menu_diag() {
    while true; do
        clear
        echo "=========================================================="
        echo "              [环境诊断] 当前 Python 环境"
        echo "=========================================================="
        echo "   1. 环境信息     : Python/pip 版本与路径"
        echo "   2. 已装库列表   : pip list"
        echo "   3. 查询指定库   : pip show 库名"
        echo "   4. 导出环境清单 : pip freeze -> requirements-exported.txt"
        echo "   5. pip 缓存管理 : 查看占用 / 清理缓存"
        echo "   0. 返回主菜单"
        echo "=========================================================="
        ask "请输入选项编号: " CHOICE
        case "$CHOICE" in
            "") : ;;
            0) return ;;
            1) diag_info ;;
            2)
                clear
                echo "=========================================================="
                echo "             [环境诊断] 已安装库列表 (pip list)"
                echo "=========================================================="
                "$PY" -m pip list
                pause
                ;;
            3) diag_show ;;
            4) diag_freeze ;;
            5) diag_cache ;;
            *) err_wait "无效的选项！" ;;
        esac
    done
}

diag_info() {
    clear
    echo "=========================================================="
    echo "                [环境诊断] 环境信息"
    echo "=========================================================="
    "$PY" -c "import sys, platform; print('Python version : ' + platform.python_version()); print('Interpreter    : ' + sys.executable); print('OS             : ' + platform.platform())"
    "$PY" -m pip --version
    if command -v pyenv >/dev/null 2>&1; then
        echo "pyenv version  : $(pyenv version-name 2>/dev/null)"
        echo "pyenv root     : $(pyenv root 2>/dev/null)"
    fi
    echo "缓存目录       : ${PIP_CACHE_DIR:-\$HOME/.cache/pip}"
    pause
}

diag_show() {
    clear
    echo "=========================================================="
    echo "              [环境诊断] 查询指定库 (pip show)"
    echo "=========================================================="
    ask "请输入要查询的库名 (直接回车返回): " SHOW_NAME
    [ -z "$SHOW_NAME" ] && return
    echo
    if ! "$PY" -m pip show "$SHOW_NAME"; then
        echo "[警告] 未安装该库或查询失败。"
    fi
    pause
}

diag_freeze() {
    clear
    echo "=========================================================="
    echo "         [环境诊断] 导出当前环境依赖清单"
    echo "=========================================================="
    local export_file="$SCRIPT_DIR/requirements-exported.txt"
    if "$PY" -m pip freeze > "$export_file" 2>/dev/null; then
        local n
        n=$(wc -l < "$export_file")
        echo "[完成] 已导出 $n 个依赖至:"
        echo "       $export_file"
        echo " 提示: 可将其重命名为 requirements-xxx.txt, 用于"
        echo "       [在线安装] 或 [离线部署-制作离线包]。"
    else
        echo "[警告] 导出失败。"
    fi
    pause
}

diag_cache() {
    clear
    echo "=========================================================="
    echo "                [环境诊断] pip 缓存管理"
    echo "=========================================================="
    echo " 当前缓存目录: ${PIP_CACHE_DIR:-\$HOME/.cache/pip}"
    echo
    "$PY" -m pip cache info
    echo "----------------------------------------------------------"
    ask "是否清理全部 pip 下载缓存? (输入 Y 确认, 其他返回): " CACHE_PURGE
    if [ "${CACHE_PURGE^^}" = "Y" ]; then
        "$PY" -m pip cache purge
        echo "[完成] 缓存已清理。"
    fi
    pause
}

# ============================================================
#  一级菜单: pyenv 版本管理
# ============================================================
menu_pyenv() {
    while true; do
        clear
        echo "=========================================================="
        echo "                  [pyenv 管理] Python 版本"
        echo "=========================================================="
        if ! command -v pyenv >/dev/null 2>&1; then
            echo " [错误] 未检测到 pyenv！"
            echo "        Debian 12 安装: git clone https://github.com/pyenv/pyenv.git ~/.pyenv"
            echo "        并将 ~/.pyenv/bin 加入 PATH, 按 pyenv 官方 README 配置 shell。"
            echo "----------------------------------------------------------"
            pause
            return
        fi
        echo " 当前生效版本 : $(pyenv version-name 2>/dev/null)"
        [ -n "${PYENV_VERSION:-}" ] && echo " 会话级覆盖   : \$PYENV_VERSION=$PYENV_VERSION"
        echo " pyenv root   : $(pyenv root 2>/dev/null)"
        echo "----------------------------------------------------------"
        local vers=() v i
        mapfile -t vers < <(pyenv versions --bare 2>/dev/null | grep -v '^[[:space:]]*$')
        if [ "${#vers[@]}" -eq 0 ]; then
            echo " (空) pyenv 尚未安装任何 Python 版本"
            echo " 安装一个: pyenv install 3.12.16"
            echo "----------------------------------------------------------"
            pause
            return
        fi
        echo " 已安装版本列表:"
        i=1
        for v in "${vers[@]}"; do
            echo "   $i. $v"
            i=$((i+1))
        done
        echo "----------------------------------------------------------"
        echo " 选择编号后可应用到: 终端会话 (pyenv shell) 或 当前目录 (pyenv local)"
        echo "   R. 安装新版本   : pyenv install <版本> (交互输入)"
        echo "   0. 返回主菜单"
        echo "=========================================================="
        ask "请输入版本编号: " PV_SEL
        case "$PV_SEL" in
            ""|0) return ;;
            R|r)
                ask "请输入要安装的 Python 版本 (如 3.12.16): " NEW_VER
                [ -z "$NEW_VER" ] && continue
                echo
                if pyenv install -s "$NEW_VER"; then
                    echo "[完成] Python $NEW_VER 安装完毕。"
                else
                    echo "[警告] 安装失败, Debian 12 需先安装编译依赖:"
                    echo "  sudo apt install -y build-essential libssl-dev zlib1g-dev \\"
                    echo "    libbz2-dev libreadline-dev libsqlite3-dev curl git \\"
                    echo "    libncursesw5-dev xz-utils tk-dev libxml2-dev \\"
                    echo "    libxmlsec1-dev libffi-dev liblzma-dev"
                fi
                pause
                ;;
            1|2|3|4|5|6|7|8|9|10|11|12|13|14|15)
                if [ "$PV_SEL" -lt 1 ] 2>/dev/null || [ "$PV_SEL" -gt "${#vers[@]}" ] 2>/dev/null; then
                    err_wait "无效的选项！"
                    continue
                fi
                local sel="${vers[$((PV_SEL-1))]}"
                echo
                echo " 选择应用方式: $sel"
                echo "   1. 当前终端会话 (pyenv shell, 关闭终端失效)"
                echo "   2. 当前目录 (pyenv local, 写入 .python-version)"
                echo "   0. 放弃"
                ask "请选择: " SCOPE_SEL
                case "$SCOPE_SEL" in
                    1)
                        export PYENV_VERSION="$sel"
                        hash -r
                        PY="python"
                        PY_DESC="$(get_py_desc)"; [ -z "$PY_DESC" ] && PY_DESC="$PY"
                        echo "[完成] 本会话 Python 已切换为: $sel"
                        ;;
                    2)
                        (cd "$SCRIPT_DIR" && pyenv local "$sel")
                        export PYENV_VERSION="$sel"
                        hash -r
                        PY="python"
                        PY_DESC="$(get_py_desc)"; [ -z "$PY_DESC" ] && PY_DESC="$PY"
                        echo "[完成] 当前目录已固定为: $sel (终端会话同步生效)"
                        ;;
                    *) echo "[信息] 已放弃。" ;;
                esac
                pause
                ;;
            *) err_wait "无效的选项！" ;;
        esac
    done
}

# ============================================================
#  入口
# ============================================================
# ---------- 清单文件直入模式: 直接进入 [在线安装-依赖安装] ----------
if [ -n "$REQ_PRESET" ]; then
    if [ -f "$REQ_PRESET" ]; then
        REQ_TARGET="$(cd "$(dirname "$REQ_PRESET")" && pwd)/$(basename "$REQ_PRESET")"
        REQ_TNAME="$(basename "$REQ_PRESET")"
        req_install
        TEMP_SRC_ARGS=(); TEMP_SRC_DESC=""
        menu_online
        exit 0
    else
        echo "[错误] 清单文件不存在: $REQ_PRESET"
        sleep 1
    fi
fi
menu_main
