#!/usr/bin/env bash
# ==============================================================================
# 脚本名称: PyManager.sh
# 版本:     v3.3.1
# 由 ... 融合: PyVersions_pyenv.sh v1.9.2 (解释器管理) + PyStation.sh v1.3.1 (库管理)
# 适用系统: CentOS 7+, Debian 10+, Ubuntu 18.04+ (支持 x86_64 / aarch64)
# 功能描述: Python 环境一体化管理工作站 ——
#           [1-3] 解释器管理: python-build-standalone 预编译包免编译部署 (SHA256
#                 校验 + 标准库/pip 健康自检 + 缺陷构建自动回退), pyenv 统一托管,
#                 不修改系统全局默认 Python; 支持卸载与版本查看
#           [4-8] 库管理: pip 镜像源管理 / 在线安装(依赖/单库/PyTorch/升级pip) /
#                 离线部署(制作离线包/仓库管理/auto 静默) / 环境诊断
# 使用方法: bash PyManager.sh                  # 交互终端: 主菜单; 非交互: 默认部署 3.12
#           bash PyManager.sh 3.13             # 部署 3.13 系列上游最新
#           bash PyManager.sh 3.12.16          # 优先本地缓存部署精确版本
#           bash PyManager.sh requirements.txt # 直接按清单进行依赖安装
#           bash PyManager.sh auto              # 库纯离线静默部署 (自动搜索 requirements*.txt)
#           bash PyManager.sh --help           # 显示帮助
# 退出码:   0 = 成功, 1 = 失败或参数无效
# 可选环境变量: PYENV_ROOT 自定义 pyenv 目录 (默认 $HOME/.pyenv)
# 注意: 本脚本必须为 LF 行尾、UTF-8 编码; 从 Windows 拷贝先执行: sed -i 's/\r$//' PyManager.sh
# ==============================================================================

set -uo pipefail

VERSION="3.3.1"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export PIP_DISABLE_PIP_VERSION_CHECK=1

# ---------- 参数解析 (兼容 PyVersions 与 PyStation 两种语义) ----------
AUTO_MODE=0
REQ_PRESET=""
INPUT_VERSION=""
PY="python"
TEMP_SRC_ARGS=()      # 临时源参数 (set -u 下未初始化数组会在 menu_online 报 unbound variable)
TEMP_SRC_DESC=""
usage() {
    cat << 'USAGE'
用法: bash PyManager.sh [参数]
  不带参数 (交互终端): 进入统一主菜单
  不带参数 (非交互环境): 直接部署 3.12 系列最新 (保持旧行为, 适合 cron/CI)
  大版本号 (如 3.12):    在线优先获取该系列最新构建 (命中缓存免下载, 断网降级本地)
  精确版本 (如 3.12.16): 优先本地缓存, 本地无则在线检索
  requirements*.txt:     直接按该清单进行依赖安装
  auto:                  库纯离线静默部署 (自动搜索 requirements*.txt, 需先制作离线包)
  python命令或路径:      以指定解释器进入库管理
  -h, --help:            显示本帮助
USAGE
    exit 0
}
case "${1:-}" in
    -h|--help) usage ;;
esac
if [ $# -ge 1 ]; then
    _a1="$1"
    if [ "$_a1" = "auto" ]; then
        AUTO_MODE=1
        PY="${2:-python}"
    elif [[ "$_a1" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
        INPUT_VERSION="$_a1"
    elif [[ "${_a1,,}" == *.txt ]]; then
        REQ_PRESET="$_a1"
    else
        PY="$_a1"
    fi
fi


DEFAULT_VERSION="3.12"
# 下载加速线路 (按顺序尝试; 留空字符串表示 GitHub 直连。镜像失效会自动换下一线路)
# 镜像列表在此集中调整: 直接增删 URL 即可, 无需改动下载函数
DOWNLOAD_MIRRORS=(
    ""                           # GitHub 原始直链 (第一线路, 代理生效时 = 代理 + 直链)
    "https://gh-proxy.com/"      # 镜像 1
    "https://ghproxy.net/"       # 镜像 2
    "https://gh.llkk.cc/"        # 镜像 3
    "https://ghfast.top/"        # 镜像 4
)
# 局域网代理加速 (优先于系统代理; 逐个 TCP 探测, 0.2 秒内连通即启用)
LAN_PROXY_URLS=("http://localhost:56666" "http://192.168.1.10:56666" "http://192.168.1.88:56666" "http://10.175.167.167:56666")
# 探测超时(秒): 与 PyManager.ps1 的 200ms 对齐; 注意单位是秒, 勿误填 200 (那是 200 秒)
PROXY_PROBE_TIMEOUT="0.2"

# ---------- 1. 架构识别与基础环境 ----------
ARCH=$(uname -m)
case "$ARCH" in
    x86_64)  URL_ARCH="x86_64-unknown-linux-gnu" ;;
    aarch64) URL_ARCH="aarch64-unknown-linux-gnu" ;;
    i686|i386) URL_ARCH="i686-unknown-linux-gnu" ;;
    *)
        echo "错误: 不支持的架构: $ARCH"
        exit 1
        ;;
esac

PYENV_ROOT="${PYENV_ROOT:-$HOME/.pyenv}"
CACHE_DIR="$PYENV_ROOT/cache"

# ---------- 2. 基础依赖检查 ----------
MISSING_DEPS=""
for dep in curl git tar sha256sum mktemp awk sort head tr timeout getent; do
    command -v "$dep" >/dev/null 2>&1 || MISSING_DEPS="$MISSING_DEPS $dep"
done
if [ -n "$MISSING_DEPS" ]; then
    echo "错误: 缺失基础工具$MISSING_DEPS (请先使用 yum/apt 安装)"
    exit 1
fi

TMP_WORK_DIR=$(mktemp -d "${TMPDIR:-/tmp}/pyversions_pyenv.XXXXXX")
cleanup() { rm -rf "$TMP_WORK_DIR"; }
trap cleanup EXIT

# ---------- SHA256SUMS 清单缓存目录 ----------
# 按用户隔离存放于 /tmp (FHS 短命文件位; 重启/系统清理后缓存失效, 重下仅几十 KB 代价可忽略)
# 失败时回退本次运行的 mktemp 目录 (仍可用, 仅失去跨运行缓存)
SUMS_DIR="${TMPDIR:-/tmp}/pyversions_sums-$UID"
if ! mkdir -p "$SUMS_DIR" 2>/dev/null; then
    SUMS_DIR="$TMP_WORK_DIR"
fi
# 迁移清扫: v1.8.1 及之前清单缓存在 pyenv cache 目录, 统一移至 SUMS_DIR


# ---------- 下载代理解析 (优先于系统代理, 与 PyManager.ps1 行为对齐) ----------
# 结果按次传给 curl (-x) / git (-c http.proxy), 不改写 http_proxy/https_proxy 环境变量,
# 也不改动任何系统代理配置 (局域网代理只是"拿来用", 不是"替换")
# 惰性解析: 不在启动时探测, 由 ensure_proxy 在真正触网前调用 (每次部署重新解析一次)
ACTIVE_PROXY=""
CURL_PROXY_ARGS=""
GIT_PROXY_ARGS=""
setup_proxy() {
    # 重置上次解析结果 (可在同一会话内多次调用, 始终反映当前网络状况)
    ACTIVE_PROXY=""
    CURL_PROXY_ARGS=""
    GIT_PROXY_ARGS=""
    # 1. 用户预设的代理环境变量: 直接沿用 (优先级最高, 不做任何改动)
    if [ -n "${http_proxy:-}" ] || [ -n "${https_proxy:-}" ] || [ -n "${HTTP_PROXY:-}" ] || [ -n "${HTTPS_PROXY:-}" ]; then
        local src_var
        if   [ -n "${http_proxy:-}"  ]; then src_var="http_proxy";  ACTIVE_PROXY="$http_proxy"
        elif [ -n "${https_proxy:-}" ]; then src_var="https_proxy"; ACTIVE_PROXY="$https_proxy"
        elif [ -n "${HTTP_PROXY:-}"  ]; then src_var="HTTP_PROXY";  ACTIVE_PROXY="$HTTP_PROXY"
        else                              src_var="HTTPS_PROXY"; ACTIVE_PROXY="$HTTPS_PROXY"
        fi
        echo "使用预设代理环境变量 ($src_var): $ACTIVE_PROXY (不改动任何配置)。"
        return 0
    fi
    # 2. 局域网代理探测: 连通即用于本次下载
    local url host port probe_ip ips probe_ok=0
    for url in "${LAN_PROXY_URLS[@]}"; do
        host=$(printf '%s' "$url" | sed -E 's#^https?://##; s#:[0-9]+$##')
        port=$(printf '%s' "$url" | grep -oE ':[0-9]+$' | tr -d ':')
        # 配置项白名单校验 (仅允许 host:port 形态, 防意外注入)
        if ! [[ "$host" =~ ^[A-Za-z0-9._-]+$ ]] || ! [[ "$port" =~ ^[0-9]+$ ]]; then
            continue
        fi
        echo "探测局域网代理: $url (超时 ${PROXY_PROBE_TIMEOUT}s) ..."
        # 解析主机名后优先探测 IPv4 地址 (localhost 可能先解析到 IPv6, /dev/tcp 直连会挂起)
        ips=$(getent ahosts "$host" 2>/dev/null | awk '{print $1}' | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' | awk '!seen[$0]++' || true)
        [ -n "$ips" ] || ips="$host"
        for probe_ip in $ips; do
            if timeout "$PROXY_PROBE_TIMEOUT" bash -c "exec 3<>/dev/tcp/$probe_ip/$port" 2>/dev/null; then
                probe_ok=1
                break
            fi
        done
        if [ "$probe_ok" -eq 1 ]; then
            ACTIVE_PROXY="$url"
            CURL_PROXY_ARGS="-x $url"
            GIT_PROXY_ARGS="-c http.proxy=$url"
            echo "已启用局域网代理加速: $url (仅用于本次下载, 不改动系统代理配置)。"
            return 0
        fi
    done
    echo "局域网代理均不可达, 转用系统代理/直连。"
    return 0
}
PROXY_READY=0
ensure_proxy() {
    [ "$PROXY_READY" -eq 1 ] && return 0
    setup_proxy
    PROXY_READY=1
}

# 多线路轮询下载: download_with_mirrors <原始GitHub_URL> <输出路径>
download_with_mirrors() {
    local raw_url="$1"
    local out_path="$2"
    local mirror try_url

    for mirror in "${DOWNLOAD_MIRRORS[@]}"; do
        try_url="${mirror}${raw_url}"
        if [ -n "$mirror" ]; then
            echo "尝试镜像线路: $mirror"
        else
            echo "尝试 GitHub 直连..."
        fi
        if curl $CURL_PROXY_ARGS --fail --location --retry 2 --retry-delay 2 \
                --connect-timeout 15 --progress-bar "$try_url" -o "$out_path"; then
            # 校验文件大小 (>1MB 排除网关错误页)
            if [ -s "$out_path" ] && [ "$(wc -c < "$out_path")" -gt 1048576 ]; then
                return 0
            fi
        fi
        rm -f "$out_path"
        echo "该线路下载失败，切换下一线路..."
    done
    return 1
}

# 多线路克隆 Git 仓库
git_clone_with_mirrors() {
    local repo_url="$1"
    local dest_dir="$2"
    local mirror try_url

    for mirror in "${DOWNLOAD_MIRRORS[@]}"; do
        try_url="${mirror}${repo_url}"
        if [ -n "$mirror" ]; then
            echo "尝试通过镜像克隆 pyenv: $mirror"
        else
            echo "尝试 GitHub 直连克隆 pyenv..."
        fi
        if GIT_TERMINAL_PROMPT=0 git $GIT_PROXY_ARGS -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=15 \
                clone --depth 1 "$try_url" "$dest_dir"; then
            return 0
        fi
        rm -rf "$dest_dir"
    done
    return 1
}

# ---------- 3. 本地缓存扫描与上游动态检索 ----------
# 扫描 $CACHE_DIR 中匹配目标版本与架构的本地压缩包, 按版本+构建日期降序输出: "版本|构建日期|文件路径"
scan_local_cache() {
    local target="$1"
    [ -d "$CACHE_DIR" ] || return 0
    local f base ver tag
    for f in "$CACHE_DIR"/cpython-*-"${URL_ARCH}"-install_only.tar.gz; do
        [ -f "$f" ] || continue
        base=$(basename "$f")
        if [[ "$base" =~ ^cpython-([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]{8})- ]]; then
            ver="${BASH_REMATCH[1]}"
            tag="${BASH_REMATCH[2]}"
            if [[ "$target" =~ ^[0-9]+\.[0-9]+$ ]]; then
                [[ "$ver" == "${target}."* ]] || continue
            else
                [[ "$ver" == "$target" ]] || continue
            fi
            echo "${ver}|${tag}|${f}"
        fi
    done | sort -t'|' -k1,1Vr -k2,2nr
}

# 轻量级查询上游构建列表 (绕过 GitHub API 限流):
# 1) 优先通过 releases/latest HTTP 302 重定向提取最新 Tag + releases.atom 获取次新 Tag (用于跨构建日期回退)
# 2) 下载对应 SHA256SUMS (仅几十 KB) 提取精确匹配项 (最多返回前 3 个最优构建)
query_upstream_candidates() {
    local target="$1"
    local tags=()
    local latest_tag=""
    local mirror
    # 注意: 本函数经 < <( ... ) 进程替换调用, stdout 会进入候选管道,
    # 因此 ensure_proxy (含交互提示) 必须在调用方的主 shell 上下文执行

    echo "正在查询上游 GitHub Releases [$target] ..." >&2

    # 1. 直连 HEAD 请求 releases/latest 获取最新 Tag
    latest_tag=$(curl $CURL_PROXY_ARGS -sI --connect-timeout 10 \
        "https://github.com/astral-sh/python-build-standalone/releases/latest" \
        | grep -i '^location:' | grep -oE '[0-9]{8}' | tail -n 1 || true)
    [ -n "$latest_tag" ] && tags+=("$latest_tag")

    # 2. 通过 releases.atom 获取最近 3 个 Release Tag (直连失败时兜底，同时为健康自检失败提供次新构建回退)
    local atom_tags=""
    for mirror in "${DOWNLOAD_MIRRORS[@]}"; do
        atom_tags=$(curl $CURL_PROXY_ARGS -fsSL --connect-timeout 10 \
            "${mirror}https://github.com/astral-sh/python-build-standalone/releases.atom" 2>/dev/null \
            | grep -oE 'releases/tag/[0-9]{8}' | grep -oE '[0-9]{8}' | awk '!seen[$0]++' | head -n 3 || true)
        [ -n "$atom_tags" ] && break
    done

    local t
    for t in $atom_tags; do
        local exists=0
        local existing
        for existing in "${tags[@]:-}"; do
            [ "$existing" = "$t" ] && exists=1 && break
        done
        [ "$exists" -eq 0 ] && tags+=("$t")
        [ ${#tags[@]} -ge 3 ] && break
    done

    # 3. 兜底: releases.atom 偶发滞后于 API, 通过 GitHub API 拉取最近 3 个标签
    #    (补齐旧大版本盲区, 对齐 PyManager.ps1 的 API 回退通道; 标签仍走 SHA256SUMS 精确匹配)
    if [ ${#tags[@]} -eq 0 ]; then
        local api_tags t2
        api_tags=$(curl $CURL_PROXY_ARGS -fsSL --connect-timeout 10 \
            "https://api.github.com/repos/astral-sh/python-build-standalone/releases?per_page=3" 2>/dev/null \
            | grep -oE '"tag_name":[ ]*"[0-9]{8}"' | grep -oE '[0-9]{8}' | awk '!seen[$0]++' | head -n 3 || true)
        if [ -n "$api_tags" ]; then
            echo "提示: 302/atom 均未取到标签, 已通过 GitHub API 兜底。" >&2
            for t2 in $api_tags; do
                tags+=("$t2")
                [ ${#tags[@]} -ge 3 ] && break
            done
        fi
    fi

    if [ ${#tags[@]} -eq 0 ]; then
        echo "提示: 无法获取上游 Release 标签 (网络不通或镜像暂不可用)。" >&2
        return 0
    fi

    # 3. 逐个检索候选 Tag 的 SHA256SUMS 清单
    local results=""
    for t in "${tags[@]}"; do
        local sums_cache="$SUMS_DIR/SHA256SUMS-${t}"
        local sums_file=""

        if [ -s "$sums_cache" ]; then
            sums_file="$sums_cache"
        else
            local sums_url="https://github.com/astral-sh/python-build-standalone/releases/download/${t}/SHA256SUMS"
            for mirror in "${DOWNLOAD_MIRRORS[@]}"; do
                if curl $CURL_PROXY_ARGS -fsSL --retry 2 --connect-timeout 12 "${mirror}${sums_url}" -o "${sums_cache}.part" 2>/dev/null; then
                    mv "${sums_cache}.part" "$sums_cache"
                    sums_file="$sums_cache"
                    break
                fi
                rm -f "${sums_cache}.part"
            done
        fi

        [ -n "$sums_file" ] || continue

        local tag_matches
        tag_matches=$(awk -v arch="$URL_ARCH" -v tag="$t" -v ver="$target" '
            BEGIN {
                v_esc = ver; gsub(/\./, "\\.", v_esc)
                if (ver ~ /^[0-9]+\.[0-9]+$/) {
                    pat = "^cpython-" v_esc "\\.[0-9]+\\+" tag "-" arch "-install_only\\.tar\\.gz$"
                } else {
                    pat = "^cpython-" v_esc "\\+" tag "-" arch "-install_only\\.tar\\.gz$"
                }
            }
            $2 ~ pat {
                fname = $2
                pyver = fname; sub("^cpython-", "", pyver); sub("\\+.*", "", pyver)
                url = "https://github.com/astral-sh/python-build-standalone/releases/download/" tag "/" fname
                print pyver "|" tag "|" fname "|" url
            }
        ' "$sums_file")

        if [ -n "$tag_matches" ]; then
            results=$(printf "%s\n%s" "$results" "$tag_matches" | sed '/^$/d')
            # 如果已在最新 Release 找到匹配，且只需要 1 个主构建，可继续顺带取 1 个次新 tag 作回退即停
            local found_count
            found_count=$(echo "$results" | wc -l)
            [ "$found_count" -ge 2 ] && break
        fi
    done

    if [ -n "$results" ]; then
        echo "$results" | sort -t'|' -k1,1Vr -k2,2nr -u | head -n 3
    fi
}

# (候选队列组装 / pyenv 环境安装 / 部署执行 已统一移入下方 deploy_flow,
#  以支持"无参数进入交互菜单"与"带参数直接部署"两种入口)

# 清理同版本的旧日期缓存包 (仅保留刚刚部署成功的最新包)
cleanup_old_caches() {
    local ver="$1"
    local keep_file="$2"
    local old_f
    for old_f in "$CACHE_DIR"/cpython-"${ver}"+*-"${URL_ARCH}"-install_only.tar.gz; do
        [ -f "$old_f" ] || continue
        if [ "$old_f" != "$keep_file" ]; then
            echo "清理同版本旧日期缓存: $(basename "$old_f")"
            rm -f "$old_f"
        fi
    done
}

# 启动清理: 缓存目录内同版本存在多个构建日期时仅保留最新一个, 旧日期包直接删除
cleanup_dup_caches() {
    [ -d "$CACHE_DIR" ] || return 0
    local f base ver
    local -A best=()
    for f in "$CACHE_DIR"/cpython-*-"${URL_ARCH}"-install_only.tar.gz; do
        [ -f "$f" ] || continue
        base=$(basename "$f")
        [[ "$base" =~ ^cpython-([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]{8})- ]] || continue
        ver="${BASH_REMATCH[1]}"
        if [ -z "${best[$ver]:-}" ] || [ "${BASH_REMATCH[2]}" \> "${best[$ver]%%|*}" ]; then
            best["$ver"]="${BASH_REMATCH[2]}|$f"
        fi
    done
    for f in "$CACHE_DIR"/cpython-*-"${URL_ARCH}"-install_only.tar.gz; do
        [ -f "$f" ] || continue
        base=$(basename "$f")
        [[ "$base" =~ ^cpython-([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]{8})- ]] || continue
        ver="${BASH_REMATCH[1]}"
        [ -n "${best[$ver]:-}" ] || continue
        if [ "${best[$ver]#*|}" != "$f" ]; then
            echo "启动清理: 删除同版本旧日期缓存包 $(basename "$f")"
            rm -f "$f"
        fi
    done
    return 0
}

# 收尾汇总与常用命令速查面板
print_summary_and_cheatsheet() {
    local ver="$1"
    local status_msg="$2"

    echo "刷新 pyenv 路由表..."
    "$PYENV_ROOT/bin/pyenv" rehash

    echo "=================================================="
    echo "$status_msg"
    echo "=================================================="
    echo "当前 pyenv 已管理的版本列表："
    "$PYENV_ROOT/bin/pyenv" versions
    echo "--------------------------------------------------"
    echo "本地缓存目录: $CACHE_DIR"
    echo "提示: 本脚本未修改系统的默认 Python 版本。"
    echo ""
    echo "【常用 pyenv 命令速查】"
    echo "  1. 刷新当前终端环境变量 (首次安装必执行):"
    echo "     exec \$SHELL"
    echo ""
    echo "  2. 查看状态与已安装版本:"
    echo "     pyenv versions                  # 列出所有已安装版本 (* 为当前生效版本)"
    echo "     pyenv version                   # 查看当前生效的 Python 版本及生效来源"
    echo "     pyenv which python              # 查看当前 python 可执行文件的实际路径"
    echo ""
    echo "  3. 切换 Python 版本 (三种作用域):"
    echo "     pyenv local $ver              # [推荐] 仅对当前目录及子目录生效 (生成 .python-version)"
    echo "     pyenv local --unset             # 取消当前目录的版本绑定"
    echo "     pyenv global $ver             # 设为当前用户的全局默认版本"
    echo "     pyenv global system             # 恢复使用系统自带的默认 Python"
    echo "     pyenv shell $ver              # 仅对当前终端会话临时生效"
    echo ""
    echo "  4. 虚拟环境与依赖管理 (基于指定版本):"
    echo "     $PYENV_ROOT/versions/$ver/bin/python -m venv .venv   # 创建独立虚拟环境"
    echo "     source .venv/bin/activate                                   # 激活虚拟环境"
    echo ""
    echo "  5. 卸载与重装:"
    echo "     pyenv uninstall $ver          # 卸载指定版本的 Python (保留本地缓存)"
    echo "     bash $0 $ver                   # 重新运行并交互确认是否覆盖重装"
    echo "=================================================="
}

# ---------- 5. 候选部署执行器 (含 SHA256 校验、标准库/pip 健康自检与次新自动回退) ----------
# (DEPLOY_SUCCESS / FINAL_VERSION 等状态变量统一在 deploy_flow 内初始化)

deploy_from_queue() {
    local cand
    for cand in "$@"; do
        IFS='|' read -r src_type EXACT_VERSION RELEASE_TAG TARBALL_NAME LOCATION <<< "$cand"
        TARGET_DIR="$PYENV_ROOT/versions/${EXACT_VERSION}"
        CACHE_FILE="$CACHE_DIR/$TARBALL_NAME"

        echo "=================================================="
        echo "候选版本: Python $EXACT_VERSION (构建日期: $RELEASE_TAG, 来源: $src_type)"
        echo "=================================================="

        # 幂等检查 + 交互确认是否覆盖重装 (默认 N 不覆盖, 同次运行已确认则不重复询问)
        if [ "$USER_CONFIRMED_REINSTALL" -ne 1 ] && [ -x "$TARGET_DIR/bin/python3" ] \
           && "$TARGET_DIR/bin/python3" --version 2>/dev/null | grep -qE "^Python ${EXACT_VERSION//./\\.}$"; then
            echo "检测到 Python $EXACT_VERSION 已安装于: $TARGET_DIR"
            local confirm_reinstall="N"
            if [ -t 0 ]; then
                read -r -p "是否强制覆盖重装？(此操作将清空该版本已装的第三方 pip 包) [y/N]: " confirm_reinstall || confirm_reinstall="N"
            elif [ -r /dev/tty ]; then
                read -r -p "是否强制覆盖重装？(此操作将清空该版本已装的第三方 pip 包) [y/N]: " confirm_reinstall </dev/tty || confirm_reinstall="N"
            else
                echo "当前为非交互式终端，默认不覆盖现有版本。"
            fi

            if [[ ! "$confirm_reinstall" =~ ^[Yy]$ ]]; then
                print_summary_and_cheatsheet "$EXACT_VERSION" "已保留现有 Python $EXACT_VERSION，跳过安装。"
                REINSTALL_SKIPPED=1
                return 0
            fi
            USER_CONFIRMED_REINSTALL=1
            echo "已确认强制覆盖重装 Python $EXACT_VERSION ..."
        fi

        # 获取压缩包 (命中本地缓存则免下载; 正常下载后保留于 $CACHE_DIR)
        if [ -f "$CACHE_FILE" ] && [ "$(wc -c < "$CACHE_FILE")" -gt 1048576 ]; then
            echo "发现本地有效缓存: $CACHE_FILE，跳过下载。"
        elif [ "$src_type" = "online" ]; then
            CACHE_TMP="$TMP_WORK_DIR/${TARBALL_NAME}.part"
            echo "下载预编译包: $TARBALL_NAME"
            if ! download_with_mirrors "$LOCATION" "$CACHE_TMP"; then
                echo "警告: $TARBALL_NAME 所有线路均下载失败，尝试回退次新构建..."
                continue
            fi
            mv "$CACHE_TMP" "$CACHE_FILE"
        else
            echo "警告: 本地缓存文件不可用: $LOCATION，尝试后续候选..."
            continue
        fi

        # SHA256 校验: 复用 SUMS_DIR 缓存清单, 缺失时按需下载
        SUMS_FILE="$SUMS_DIR/SHA256SUMS-${RELEASE_TAG}"
        if [ ! -f "$SUMS_FILE" ]; then
            ensure_proxy
            SUMS_URL="https://github.com/astral-sh/python-build-standalone/releases/download/${RELEASE_TAG}/SHA256SUMS"
            for mirror in "${DOWNLOAD_MIRRORS[@]}"; do
                if curl $CURL_PROXY_ARGS -fsSL --retry 2 --connect-timeout 10 "${mirror}${SUMS_URL}" -o "${SUMS_FILE}.part" 2>/dev/null; then
                    mv "${SUMS_FILE}.part" "$SUMS_FILE"
                    break
                fi
                rm -f "${SUMS_FILE}.part"
            done
        fi

        if [ -f "$SUMS_FILE" ]; then
            EXPECTED=$(awk -v t="$TARBALL_NAME" '$2 == t {print $1; exit}' "$SUMS_FILE")
            if [ -n "$EXPECTED" ]; then
                ACTUAL=$(sha256sum "$CACHE_FILE" | awk '{print $1}')
                if [ "$EXPECTED" != "$ACTUAL" ]; then
                    echo "警告: $TARBALL_NAME SHA256 校验失败！删除损坏缓存并尝试回退..."
                    rm -f "$CACHE_FILE"
                    continue
                fi
                echo "SHA256 校验通过"
            fi
        fi

        # 解压到暂存区并执行构建健康自检 (检查 glob/pathlib/pip 导入及 sitecustomize)
        STAGE_DIR="$TMP_WORK_DIR/stage-${EXACT_VERSION}-${RELEASE_TAG}"
        rm -rf "$STAGE_DIR" && mkdir -p "$STAGE_DIR"
        echo "解压并执行标准库与 pip 健康自检..."
        if ! tar -xzf "$CACHE_FILE" -C "$STAGE_DIR" --strip-components=1; then
            echo "警告: 解压失败，删除损坏缓存并尝试回退..."
            rm -f "$CACHE_FILE"
            continue
        fi

        HEALTH_OUT=$("$STAGE_DIR/bin/python3" -c "import glob, pathlib, pip; print('HEALTH_OK')" 2>&1 || true)
        if [[ "$HEALTH_OUT" != *"HEALTH_OK"* ]] || [[ "$HEALTH_OUT" == *"Error in sitecustomize"* ]] || [[ "$HEALTH_OUT" == *"ImportError"* ]]; then
            echo "警告: 构建自检未通过 (标准库或 pip 异常)，该构建可能存在上游缺陷！删除缺陷缓存并尝试回退..."
            echo "自检输出: $HEALTH_OUT"
            rm -f "$CACHE_FILE"
            continue
        fi
        echo "构建健康自检通过！"

        # 原子替换挂载至 pyenv
        mkdir -p "$(dirname "$TARGET_DIR")"
        rm -rf "$TARGET_DIR" && mv "$STAGE_DIR" "$TARGET_DIR"
        DEPLOY_SUCCESS=1
        FINAL_VERSION="$EXACT_VERSION"
        FINAL_CACHE_FILE="$CACHE_FILE"
        return 0
    done
    return 1
}

# ---------- 6. 统一部署流程 (队列组装 + pyenv 环境 + 执行 + 兜底 + 收尾) ----------
# 用法: deploy_flow <版本号> [force_online]
#   force_online=1: 跳过精确版本的"本地缓存优先", 直接收在线队列 (菜单 o [版本] 使用)
# 返回: 0 = 部署成功或已保留现有安装; 1 = 部署失败
deploy_flow() {
    local input_version="$1"
    local force_online="${2:-0}"
    local CANDIDATE_QUEUE=()
    local NEED_ONLINE_FALLBACK=0
    local cand ver tag fname url fpath
    REINSTALL_SKIPPED=0
    DEPLOY_SUCCESS=0
    FINAL_VERSION=""
    FINAL_CACHE_FILE=""
    USER_CONFIRMED_REINSTALL=0
    PROXY_READY=0   # 每次部署重新解析代理 (局域网代理可能在两次部署间上线/下线)

    # 启动清理: 缓存目录内同版本旧日期包仅保留最新 (使罗列结果与磁盘一致, 获取新版本后历史包自动清除)
    cleanup_dup_caches

    # 组装初始候选队列: 每项格式 "来源(local/online)|版本|ReleaseTag|文件名|路径或URL"
    if [ -n "${FORCED_LOCAL_QUEUE:-}" ]; then
        # 交互菜单指定编号: 强制使用某个本地缓存包
        while IFS= read -r cand; do
            [ -n "$cand" ] && CANDIDATE_QUEUE+=("$cand")
        done <<< "$FORCED_LOCAL_QUEUE"
        echo "使用指定的本地缓存包: ${FORCED_LOCAL_QUEUE##*|}"
    elif [[ "$input_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && [ "$force_online" != "1" ]; then
        # 精确版本: 本地缓存优先 (按构建日期降序排列, 命中则 0 秒秒装不触网)
        while IFS='|' read -r ver tag fpath; do
            [ -n "$ver" ] && CANDIDATE_QUEUE+=("local|${ver}|${tag}|$(basename "$fpath")|${fpath}")
        done < <(scan_local_cache "$input_version")

        if [ ${#CANDIDATE_QUEUE[@]} -gt 0 ]; then
            echo "命中本地缓存精确版本: $input_version (共 ${#CANDIDATE_QUEUE[@]} 个构建，优先使用最新)"
            NEED_ONLINE_FALLBACK=1
        else
            echo "本地缓存未命中精确版本 [$input_version]，转在线检索..."
            ensure_proxy
            while IFS='|' read -r ver tag fname url; do
                [[ "$ver" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ && "$tag" =~ ^[0-9]{8}$ && -n "$fname" ]] || continue
                CANDIDATE_QUEUE+=("online|${ver}|${tag}|${fname}|${url}")
            done < <(query_upstream_candidates "$input_version")
        fi
    else
        # 大版本号 (如 3.12): 在线优先获取最新构建 (本地命中同名缓存免下载), 断网自动降级本地缓存
        ensure_proxy
        while IFS='|' read -r ver tag fname url; do
            [[ "$ver" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ && "$tag" =~ ^[0-9]{8}$ && -n "$fname" ]] || continue
            CANDIDATE_QUEUE+=("online|${ver}|${tag}|${fname}|${url}")
        done < <(query_upstream_candidates "$input_version")

        # 强制在线 (o [版本]) 失败时不降级本地, 与 PyManager.ps1 的严格 o 语义一致
        if [ ${#CANDIDATE_QUEUE[@]} -eq 0 ] && [ "$force_online" != "1" ]; then
            echo "警告: 上游检索失败或无匹配资源，自动降级使用本地缓存 [$input_version.x]..."
            while IFS='|' read -r ver tag fpath; do
                [ -n "$ver" ] && CANDIDATE_QUEUE+=("local|${ver}|${tag}|$(basename "$fpath")|${fpath}")
            done < <(scan_local_cache "$input_version")
        fi
    fi

    if [ ${#CANDIDATE_QUEUE[@]} -eq 0 ]; then
        echo "错误: 未能找到任何可用的 [$input_version] ($ARCH) 安装包（在线检索失败且无本地缓存）。"
        return 1
    fi

    # ---------- 安装与配置 pyenv ----------
    if [ ! -x "$PYENV_ROOT/bin/pyenv" ]; then
        if [ -d "$PYENV_ROOT" ] && [ -n "$(ls -A "$PYENV_ROOT" 2>/dev/null)" ]; then
            echo "错误: $PYENV_ROOT 已存在但缺少可执行的 bin/pyenv，请检查处理后重试。"
            return 1
        fi
        echo "安装 pyenv 基础环境..."
        ensure_proxy
        rm -rf "$PYENV_ROOT"
        if ! git_clone_with_mirrors "https://github.com/pyenv/pyenv.git" "$PYENV_ROOT"; then
            echo "错误: 无法克隆 pyenv 仓库，请检查网络连接。"
            return 1
        fi
    fi
    export PYENV_ROOT
    export PATH="$PYENV_ROOT/bin:$PATH"

    local RC_FILE
    for RC_FILE in "$HOME/.bashrc" "$HOME/.bash_profile" "$HOME/.zshrc"; do
        if [ -f "$RC_FILE" ] && ! grep -q "pyenv init" "$RC_FILE"; then
            cat << EOF >> "$RC_FILE"

# pyenv env config
export PYENV_ROOT="$PYENV_ROOT"
command -v pyenv >/dev/null || export PATH="\$PYENV_ROOT/bin:\$PATH"
eval "\$(pyenv init -)"
EOF
        fi
    done

    mkdir -p "$CACHE_DIR"

    # ---------- 执行部署 ----------
    deploy_from_queue "${CANDIDATE_QUEUE[@]}" || true

    # 用户已确认保留现有安装: 直接收尾, 不再触发在线兜底
    if [ "${REINSTALL_SKIPPED:-0}" -eq 1 ]; then
        return 0
    fi

    # 若精确版本命中本地缓存但全部损坏，按需延迟触发在线检索兜底
    if [ "$DEPLOY_SUCCESS" -ne 1 ] && [ "$NEED_ONLINE_FALLBACK" -eq 1 ]; then
        echo "本地缓存未能成功部署 [$input_version]，触发在线检索兜底..."
        local ONLINE_QUEUE=()
        ensure_proxy
        while IFS='|' read -r ver tag fname url; do
            [[ "$ver" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ && "$tag" =~ ^[0-9]{8}$ && -n "$fname" ]] || continue
            ONLINE_QUEUE+=("online|${ver}|${tag}|${fname}|${url}")
        done < <(query_upstream_candidates "$input_version")

        if [ ${#ONLINE_QUEUE[@]} -gt 0 ]; then
            deploy_from_queue "${ONLINE_QUEUE[@]}" || true
        fi
    fi

    if [ "$DEPLOY_SUCCESS" -ne 1 ]; then
        echo "错误: 所有候选构建均部署失败（下载失败或自检未通过），请检查网络后重试。"
        return 1
    fi

    # 清理同版本旧日期缓存，仅保留本次成功部署的最新包
    cleanup_old_caches "$FINAL_VERSION" "$FINAL_CACHE_FILE"

    print_summary_and_cheatsheet "$FINAL_VERSION" "Python $FINAL_VERSION 部署完成！"

    # 交互终端下暂停, 确保完成信息与 pyenv 命令速查可见 (auto/参数模式 exit 后信息自然停留)
    if [ -t 0 ]; then
        echo ""
        read -r -p "按回车键返回..." _w
    fi
    return 0
}

# ---------- 7. 交互主菜单 (无参数 + 交互终端时进入, 设计对齐 PyManager.ps1) ----------
LISTED_PATHS=()
FORCED_LOCAL_QUEUE=""

# 扫描本地缓存包 (同精确版本多日期仅显示最新), 按版本降序存入全局数组 LISTED_PATHS
list_local_cache_menu() {
    LISTED_PATHS=()
    local f base ver lines="" sorted
    declare -A seen=()
    [ -d "$CACHE_DIR" ] || return 0
    for f in "$CACHE_DIR"/cpython-*-"${URL_ARCH}"-install_only.tar.gz; do
        [ -f "$f" ] || continue
        base=$(basename "$f")
        if [[ "$base" =~ ^cpython-([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]{8})- ]]; then
            ver="${BASH_REMATCH[1]}"
            # 同版本多构建日期仅保留日期最新者 (glob 按文件名升序, 首个未必最新)
            if [ -z "${seen[$ver]:-}" ] || [ "${BASH_REMATCH[2]}" \> "${seen[$ver]%%|*}" ]; then
                seen["$ver"]="${BASH_REMATCH[2]}|${f}"
            fi
        fi
    done
    for f in "$CACHE_DIR"/cpython-*-"${URL_ARCH}"-install_only.tar.gz; do
        [ -f "$f" ] || continue
        base=$(basename "$f")
        if [[ "$base" =~ ^cpython-([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]{8})- ]]; then
            ver="${BASH_REMATCH[1]}"
            [ -n "${seen[$ver]:-}" ] || continue
            if [ "${seen[$ver]#*|}" = "$f" ]; then
                lines="${lines}${ver}|${f}"$'\n'
            fi
        fi
    done
    [ -n "$lines" ] || return 0
    sorted=$(printf '%s' "$lines" | sed '/^$/d' | sort -t'|' -k1,1Vr)
    while IFS='|' read -r ver f; do
        [ -n "$ver" ] || continue
        LISTED_PATHS+=("$f")
    done <<< "$sorted"
}

show_installed_versions() {
    if [ ! -x "$PYENV_ROOT/bin/pyenv" ]; then
        echo "pyenv 尚未安装 (通过 [1] 完成首次部署后自动安装)。"
        return 0
    fi
    "$PYENV_ROOT/bin/pyenv" versions
}

uninstall_version() {
    if [ ! -x "$PYENV_ROOT/bin/pyenv" ]; then
        echo "pyenv 尚未安装, 无可卸载版本。"
        return 0
    fi
    "$PYENV_ROOT/bin/pyenv" versions
    local ver
    read -r -p "请输入要卸载的版本号 (如 3.12.16, 直接回车取消): " ver || return 0
    [ -n "$ver" ] || return 0
    if "$PYENV_ROOT/bin/pyenv" uninstall "$ver"; then
        echo "已卸载: $ver"
    else
        echo "卸载失败或版本不存在: $ver"
    fi
}

# 部署入口 (交互): 统一输入语义 编号=强制本地包 | o [版本]=强制在线 | 版本号=智能部署 | 回车=默认
deploy_interactive() {
    cleanup_dup_caches
    list_local_cache_menu
    echo ""
    echo "=================================================="
    echo "部署 Python (本地缓存优先, 支持在线)"
    echo "=================================================="
    if [ ${#LISTED_PATHS[@]} -gt 0 ]; then
        echo "发现 ${#LISTED_PATHS[@]} 个可用的本地缓存包:"
        local i=0 f base size_mb bdate
        for f in "${LISTED_PATHS[@]}"; do
            i=$((i + 1))
            base=$(basename "$f")
            size_mb=$(awk -v b="$(wc -c < "$f")" 'BEGIN{printf "%.1f", b/1048576}')
            bdate=$(printf '%s' "$base" | grep -oE '\+[0-9]{8}' | head -n1 || true); bdate=${bdate#+}
            bdate="${bdate:0:4}-${bdate:4:2}-${bdate:6:2}"
            printf "  [%d] %s  (%s, 约 %s MB)\n" "$i" "$base" "$bdate" "$size_mb"
        done
    else
        echo "本地缓存包: 无 (将按输入在线检索)"
    fi
    echo ""
    echo "输入说明:"
    echo "  - 编号 (如 1)           -> 使用对应本地缓存包部署 (强制本地)"
    echo "  - 完整版本 (如 3.12.16) -> 优先使用本地缓存, 本地没有则在线查找"
    echo "  - 大版本 (如 3.12)      -> 在线获取该系列最新构建 (命中缓存免下载), 失败降级本地"
    echo "  - o [版本] (如 o 3.13)  -> 强制在线 (忽略本地缓存)"
    echo "  - 直接回车              -> 等价输入 $DEFAULT_VERSION"
    echo ""
    local pick
    read -r -p "请输入编号 / 版本号 / o [版本] (直接回车 = $DEFAULT_VERSION): " pick || return 0
    if [ -z "$pick" ]; then
        pick="$DEFAULT_VERSION"
    fi

    # 编号 -> 强制使用对应本地缓存包
    if [[ "$pick" =~ ^[0-9]+$ ]]; then
        if [ "$pick" -lt 1 ] || [ "$pick" -gt ${#LISTED_PATHS[@]} ]; then
            echo "编号超出范围: [$pick]"
            return 0
        fi
        local f base
        f="${LISTED_PATHS[$((pick - 1))]}"
        base=$(basename "$f")
        if [[ "$base" =~ ^cpython-([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]{8})- ]]; then
            FORCED_LOCAL_QUEUE="local|${BASH_REMATCH[1]}|${BASH_REMATCH[2]}|${base}|${f}"
            deploy_flow "${BASH_REMATCH[1]}"
            FORCED_LOCAL_QUEUE=""
        fi
        return 0
    fi

    # o [版本] -> 强制在线
    if [[ "$pick" =~ ^[oO][[:space:]]*([0-9]+\.[0-9]+(\.[0-9]+)?)?[[:space:]]*$ ]]; then
        local oVer="${BASH_REMATCH[1]:-$DEFAULT_VERSION}"
        deploy_flow "$oVer" 1
        return 0
    fi

    # 版本号 -> 智能部署 (精确=本地优先, 大版本=在线优先)
    if [[ "$pick" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
        deploy_flow "$pick"
        return 0
    fi

    echo "无效输入: [$pick] (应为编号 / 版本号 / o [版本])"
}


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


get_py_desc() {
    "$PY" -c 'import sys, platform; print(platform.python_version() + "  -  " + sys.executable)' 2>/dev/null
}
PY_DESC="$(get_py_desc)"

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
            echo " uv 引擎  : 未安装 (主菜单 [8] 可安装, 包安装提速 10-100 倍)"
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
#  [8] uv 工具链菜单: 安装 / 升级 / 检测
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
    echo " 用法: ./PyManager.sh auto"
    echo " 行为: 自动检测当前 Python 版本, 自动搜索脚本目录下"
    echo "       第一个 requirements*.txt 清单 (多个时取名称排序"
    echo "       最前), 从 packages_版本 目录静默离线安装, 不显示"
    echo "       菜单、不暂停, 结束后返回状态码。"
    echo " 退出码: 0 = 成功, 非 0 = 失败 (供远程部署脚本调用)"
    echo " 示例: ./PyManager.sh auto            # 跟随 pyenv 当前版本"
    echo "       ./PyManager.sh auto python3.12 # 可选指定解释器"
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



# ---------- 镜像源定义 (1-5 公共源, 6-8 内网源) ----------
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

# pip 缓存目录自适应
if [ -d "$SCRIPT_DIR/pip_cache" ]; then
    export PIP_CACHE_DIR="$SCRIPT_DIR/pip_cache"
fi

# ---------- PyManager: 库管理环境引导 (融合自 PyStation) ----------
SOURCE_PRECHECKED=0
source_precheck() {
    [ "$SOURCE_PRECHECKED" = "1" ] && return 0
    SOURCE_PRECHECKED=1
    local u
    u="$(get_current_url)"
    if [ -n "$u" ]; then
        parse_hostport "$u"
        if [ -n "$PORT_PART" ] && ! tcp_ok "$HOST_PART" "$PORT_PART"; then
            echo "[警告] 当前配置源 $HOST_PART:$PORT_PART 无法连接 (服务端可能未启动), 联网安装将会失败!"
            sleep 1
        fi
    fi
}

# 库管理功能 (菜单 4-7) 前置引导: 当前解释器不可用时按 pyenv 已装版本兜底
ensure_py() {
    if "$PY" -c "import sys" >/dev/null 2>&1; then
        PY_DESC="$(get_py_desc)"; [ -z "$PY_DESC" ] && PY_DESC="$PY"
        source_precheck
        return 0
    fi
    local vers=() v i sel
    if mapfile -t vers < <("$PYENV_ROOT/bin/pyenv" versions --bare 2>/dev/null | grep -v '^[[:space:]]*$') && [ "${#vers[@]}" -gt 0 ]; then
        echo "[提示] 当前解释器不可用 (PY=$PY), 检测到 pyenv 已安装版本:"
        i=1
        for v in "${vers[@]}"; do echo "  $i. $v"; i=$((i+1)); done
        read -r -p "选择编号使用该版本进行库管理 (直接回车取消): " sel || return 1
        [ -n "$sel" ] || return 1
        if [ "$sel" -ge 1 ] 2>/dev/null && [ "$sel" -le "${#vers[@]}" ] 2>/dev/null; then
            PY="$PYENV_ROOT/versions/${vers[$((sel-1))]}/bin/python3"
        fi
    fi
    if "$PY" -c "import sys" >/dev/null 2>&1; then
        PY_DESC="$(get_py_desc)"; [ -z "$PY_DESC" ] && PY_DESC="$PY"
        source_precheck
        return 0
    fi
    echo "[错误] 未找到可用的 Python 解释器, 请先使用菜单 [1] 部署 Python。"
    return 1
}

# 主菜单状态行静默探测: 当前 PY -> pyenv 首个已装版本, 全程不交互不打扰
# 每轮主循环调用, 保证首屏与部署/卸载操作后状态行都能正确刷新
silent_detect_py() {
    "$PY" -c "import sys" >/dev/null 2>&1 && return 0
    local first
    first="$("$PYENV_ROOT/bin/pyenv" versions --bare 2>/dev/null | grep -v '^[[:space:]]*$' | head -n1)"
    if [ -n "$first" ] && "$PYENV_ROOT/versions/$first/bin/python3" -c "import sys" >/dev/null 2>&1; then
        PY="$PYENV_ROOT/versions/$first/bin/python3"
        return 0
    fi
    PY="python"
    return 1
}

# ---------- PyManager: 统一主菜单 (扁平化) ----------
main_menu() {
    while true; do
        clear
        silent_detect_py >/dev/null 2>&1
        echo "=========================================================="
        echo "      PyManager v$VERSION - Python 环境一体化管理工作站"
        echo "=========================================================="
        echo " [环境信息]"
        if "$PY" -c "import sys" >/dev/null 2>&1; then
            PY_DESC="$(get_py_desc)"; [ -z "$PY_DESC" ] && PY_DESC="$PY"
            echo "  Python  : $PY_DESC"
            echo "  当前源  : $(cur_src_desc "$(get_current_url)")"
        else
            echo "  Python  : 未就绪 (使用 [4]-[7] 时自动引导选择)"
        fi
        echo "  pyenv   : $(pyenv_desc)"
        echo "  pyenv 根: $PYENV_ROOT"
        echo "----------------------------------------------------------"
        echo " ── 解释器管理 ──────────────────────────────────────"
        echo "   1. 部署 Python     离线包 / 在线下载, SHA256 校验+健康自检"
        echo "   2. 清理 / 卸载     卸载指定 pyenv 版本"
        echo "   3. 已注册版本      查看已安装版本"
        echo " ── 库管理 ──────────────────────────────────────────"
        echo "   4. 配置镜像源      查看 / 切换 / 恢复 / 自定义"
        echo "   5. 在线安装        依赖清单 / 单库 / PyTorch / pip 升级"
        echo "   6. 离线部署        制作离线包 / 仓库管理 / auto 静默"
        echo "   7. 环境诊断        库清单 / 查询 / 导出清单 / 清理缓存"
        echo "   8. uv 工具链       安装 / 升级 / 检测 uv, 包安装提速"
        echo "----------------------------------------------------------"
        echo "   q. 退出程序"
        echo "=========================================================="
        ask "请输入选项编号并按回车: " CHOICE
        case "$CHOICE" in
            1) deploy_interactive ;;
            2) uninstall_version ;;
            3) show_installed_versions ;;
            4) if ensure_py; then menu_source; fi ;;
            5) if ensure_py; then menu_online; fi ;;
            6) if ensure_py; then menu_offline; fi ;;
            7) if ensure_py; then menu_diag; fi ;;
            8) menu_uv ;;
            q|Q) exit 0 ;;
            "") : ;;
            *) err_wait "无效的选项，请重新输入！" ;;
        esac
    done
}

# ---------- 入口分发 ----------
if [ -n "$REQ_PRESET" ]; then
    if [ -f "$REQ_PRESET" ]; then
        ensure_py || exit 1
        REQ_TARGET="$(cd "$(dirname "$REQ_PRESET")" && pwd)/$(basename "$REQ_PRESET")"
        REQ_TNAME="$(basename "$REQ_PRESET")"
        req_install
        TEMP_SRC_ARGS=(); TEMP_SRC_DESC=""
        # 安装完成后进入主菜单 (与 PyStation 行为一致), 仅 TTY 交互终端如此; 非交互保持退出
        if [ -t 0 ]; then
            main_menu
        fi
        exit 0
    else
        echo "[错误] 清单文件不存在: $REQ_PRESET"
        exit 1
    fi
fi

if [ -n "$INPUT_VERSION" ]; then
    if deploy_flow "$INPUT_VERSION"; then
        exit 0
    else
        exit 1
    fi
fi

if [ "$AUTO_MODE" = "1" ]; then
    ensure_py || exit 1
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

if [ -t 0 ]; then
    main_menu
    exit 0
fi

# 非交互环境 (cron/CI 管道): 保持旧行为, 直接部署默认版本
if deploy_flow "$DEFAULT_VERSION"; then
    exit 0
else
    exit 1
fi

