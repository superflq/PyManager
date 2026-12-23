# PyManager

[English](README_en.md) | 简体中文

**PyManager** —— Python 环境一体化管理工作站。一个脚本同时管好 **Python 解释器**（部署 / 修复注册表 / 卸载 / 切换主用）与**第三方库**（镜像源 / 在线安装 / 离线部署 / 环境诊断），每平台一个文件：Windows 用 `PyManager.ps1`，Linux 用 `PyManager.sh`。

```
  ======================================================
    PyManager  v3.3.0
    Python 环境一体化管理工作站 (解释器 + 库)
  ======================================================
  当前权限: 管理员 (写入系统级注册表 / 系统 PATH)
  Python  : 3.12.16  -  C:\...\Python312\python.exe
  已注册版本: 1 个 | pip 缓存: C:\...\pip\Cache
  ------------------------------------------------------
  ── 解释器管理 ──────────────────────────────
  [1] 部署 Python      离线包 / 在线下载, 注册表与 PATH 自动集成
  [2] 清理 / 卸载      指定版本的注册表 / PATH / 文件清理
  [3] 已注册版本       查看本机版本, 可切换主用
  ── 库管理 ──────────────────────────────────
  [4] 配置镜像源       查看 / 切换 / 恢复 / 自定义
  [5] 在线安装         依赖清单 / 单库 / PyTorch / pip 升级
  [6] 离线部署         制作离线包 / 仓库管理 / auto 静默
  [7] 环境诊断         库清单 / 查询 / 导出清单 / 清理缓存
  ------------------------------------------------------
  [0] 退出
```

同仓库附赠两个**独立轻量版**，可单独使用：[PyVersions](#pyversions--python-独立版管理工具附赠)（只管解释器）与 [PyStation](#pystation--python-库管理工具附赠)（只管库）。

## 核心特性

- **解释器 → 库 无缝衔接** — 部署完成即可进入库管理；库管理自动发现解释器（Windows 读 PEP 514 注册表并罗列已注册版本，Linux 走 pyenv 已装版本），无需手动指定路径。
- **统一部署（离线包 + 在线下载融合）** — 自动罗列脚本目录内的 `*-install_only.tar.gz` 离线包；输入编号强制本地，精确版本本地优先，大版本在线优先（命中缓存零下载、断网自动降级本地）。
- **SHA256 校验 + 健康自检 + 自动回退** — 每个构建先对照上游 `SHA256SUMS` 清单校验，再解压到临时目录做 `import` 自检，通过后才整体替换；缺陷构建自动回退次新候选。
- **注册表与 PATH 一键修复（仅 Windows）** — 重装系统后安装目录还在时，选 `[R]` **不动任何文件**，直接恢复 PythonCore 注册表（PEP 514）、`.py/.pyc/.pyw` 文件关联与 PATH 环境变量，免重新解压。
- **环境全自动集成** — PEP 514 注册表按权限自动降级（HKLM/HKCU）、文件关联、PATH 去重置前、`WM_SETTINGCHANGE` 广播，新开终端即刻可用。
- **多版本共存与安全卸载** — 每版本独立目录，`pip3.X.bat` 版本锁定；卸载自动清理注册表/关联/PATH，关联自动重定向到剩余最新版本。
- **镜像源全管理** — 清华 / 阿里 / 腾讯 / 华为 / 中科大 / 内网 devpi 节点 / PyPI 官方 / 自定义，一键写入 pip.ini(pip.conf)，菜单实时显示**当前生效源**。
- **离线机一条龙** — 制作离线包 → `auto` 纯离线静默安装依赖，断网机器一次跑通。
- **PyTorch 专用通道** — 自动检测 NVIDIA GPU / CUDA，直连官方源装 cu135/cu132/cu126/cu121 或 CPU 版。
- **启动参数全兼容** — 详见下表，支持脚本化调用（退出码 `0` 成功 / `1` 失败）。
- **全中文交互界面**。

## 系统要求

| | Windows 版 (`PyManager.ps1`) | Linux 版 (`PyManager.sh`) |
|---|---|---|
| 系统 | Windows 10 (1803+) / 11 / Server 2019+ | CentOS 7+ / Debian 10+ / Ubuntu 18.04+ |
| 运行环境 | Windows PowerShell 5.1（系统自带） | bash + pyenv 托管（脚本可自动装） |
| 依赖工具 | `curl.exe`、`tar.exe`（系统自带） | curl git tar sha256sum mktemp awk getent |
| 网络 | 仅在线功能需要；离线功能完全断网可用 | 同左 |
| Linux 注意 | — | 必须保持 LF 行尾；从 Windows 拷贝先执行 `sed -i 's/\r$//' PyManager.sh` |

## 快速开始

```powershell
# Windows: 把 PyManager.ps1 放到任意目录
powershell.exe -ExecutionPolicy Bypass -File PyManager.ps1
```

```bash
# Linux
bash PyManager.sh
```

也支持把文件**直接拖到脚本图标上**运行（Windows）：拖 `requirements*.txt` 直接装库，拖 `.tar.gz` 直接部署解释器，拖 `python.exe` 以该解释器进入库管理。

## 启动参数

| 命令 | 语义 |
|---|---|
| `PyManager.ps1` / `bash PyManager.sh` | 进入交互主菜单 |
| `PyManager.ps1 3.12` | 直接部署 3.12 系列（在线优先，失败降级本地离线包） |
| `PyManager.ps1 3.12.16` | 直接部署精确版本（本地优先，本地无则在线） |
| `PyManager.ps1 <离线包.tar.gz>` | 部署指定本地离线压缩包 |
| `PyManager.ps1 requirements.txt` | 直接按清单进行依赖安装，完成后回主菜单 |
| `PyManager.ps1 auto` | 库纯离线静默部署（自动搜索目录下第一个 requirements*.txt，需先制作离线包） |
| `PyManager.ps1 <python.exe 路径>` | 以指定解释器进入库管理 |
| `-h` / `--help` / `/?` | 显示帮助 |

## 功能分区说明

### 解释器管理 [1]-[3]

- **[1] 部署 Python** — 融合入口：编号 / 精确版本 / 大版本 / `o [版本]` 自动选择本地或在线来源；安装目录内置三个备选（默认 `D:\Python\python<XY>`，也可自定义），目标目录已存在时可选 **覆盖安装 / 修复注册表与 PATH / 保留现有安装（默认）/ 更换目录**。
- **[2] 清理 / 卸载** — [1] 仅清理注册表、关联、PATH（文件保留）；[2] 连同安装目录删除（需完整输入版本号二次确认）。
- **[3] 已注册版本** — 罗列全部已注册 Python（注册表 + PATH 双 hive），一键设为主用（PATH 置前 + 关联指向），当前主用以绿色 `***` 标注。

### 库管理 [4]-[7]

- **[4] 配置镜像源** — 公共源（清华 / 阿里 / 腾讯 / 华为 / 中科大）+ 内网源 + 自定义源 + 恢复官方 + 打开配置目录；顶部实时显示**当前生效源**。
- **[5] 在线安装** — requirements 依赖（离线包优先 + 在线补齐的智能混合）/ 单库 / PyTorch（GPU 自动检测）/ pip 工具链升级 / 本次临时源。
- **[6] 离线部署** — 制作离线包（含全部依赖 wheel）/ 离线仓库管理 / `auto` 纯离线静默部署。
- **[7] 环境诊断** — 环境信息 / 库清单 / 查询指定库 / 导出 requirements / pip 缓存管理。

## 工作原理（Windows）

- 版本发现走 [astral-sh/python-build-standalone](https://github.com/astral-sh/python-build-standalone)：零 API 通道（`releases/latest` HTTP 302 + `releases.atom`）优先，GitHub API 兜底；按标签拉取 `SHA256SUMS` 清单匹配资源名并用于完整性校验。
- 注册表遵循 [PEP 514](https://peps.python.org/pep-0514/)（`PythonCore\<tag>`），`py.exe`、VS Code 等工具均按此扫描。
- PATH 变更通过 `WM_SETTINGCHANGE` 广播；已打开的终端需重开。
- 局域网代理加速：部署前 TCP 探测代理候选列表（200ms 超时），连通即按次使用（不改系统代理、不改环境变量）；失败自动回退系统代理 / 直连，另备 GitHub 加速镜像。

## 常见问题

**Q: 需要管理员权限吗？**
仅当选 All Users 安装位置或希望写系统级注册表 / PATH 时需要；否则全程按当前用户工作（HKCU / 用户 PATH）。

**Q: 重装系统后怎么恢复？**
安装目录（如 `D:\Python\python3.12`）还在的话，运行脚本 → `[1]` → 输入或回车选中该目录 → 在"目录已存在"界面选 **[R]**，即可不动文件恢复注册表 / 关联 / PATH。

**Q: 会影响已有的官方 Python 安装吗？**
卸载 / 清理只针对你输入的版本；切换主用只调整 PATH 顺序与关联指向。

**Q: pip 装包一直报错怎么办？**
先在 `[4] 配置镜像源` 确认"当前生效源"是否可达（内网源离开内网必失败），或换一个公共镜像源再试；单次下载失败重跑即可，pip 缓存不会重复下载。

---

## PyVersions — Python 独立版管理工具（附赠）

轻量版：只管解释器，不管库。适合只需要"装 / 切 / 卸 Python"的场景。

| 文件 | 平台 | 版本 |
|---|---|---|
| `PyVersions.ps1` | Windows PowerShell 5.1+ | v1.10.1 |
| `PyVersions_pyenv.sh` | Linux（pyenv 托管） | v1.9.5 |

```powershell
powershell.exe -ExecutionPolicy Bypass -File PyVersions.ps1            # 交互菜单
powershell.exe -ExecutionPolicy Bypass -File PyVersions.ps1 3.12.16    # 直接部署
```

功能与 PyManager 的 [1]-[3] 一致（统一部署 / SHA256 校验 / 自氎回退 / 注册表修复 / 安全卸载 / 切换主用），独有 `o [版本]` 强制在线参数与更细的缓存治理。

## PyStation — Python 库管理工具（附赠）

轻量版：只管库，不管解释器。适合解释器已就绪、只要"装 / 管 Python 库"的场景。

| 文件 | 平台 | 版本 |
|---|---|---|
| `PyStation.ps1` | Windows PowerShell 5.1+ | v2.0.11 |
| `PyStation.sh` | Linux（Debian 12 + pyenv，兼容其他系统 Python） | v1.3.8 |
| `PyStation.bat` | Windows CMD（双击运行 / 拖拽 / auto 静默） | v1.6.3 |

功能与 PyManager 的 [4]-[7] 一致（镜像源 / 在线安装 / 离线部署 / 环境诊断），支持拖拽 `requirements*.txt` 与 `python.exe` 运行；`PyStation.bat` 为免装 PowerShell 场景的 CMD 版（GBK 编码），`PyStation.bat auto` 即远程静默离线部署。

---

## 许可证

MIT — 见 [LICENSE](LICENSE)。

## 致谢

- [astral-sh/python-build-standalone](https://github.com/astral-sh/python-build-standalone) — 上游构建来源
- [adang1345/PythonWindows](https://github.com/adang1345/PythonWindows) — 历史独立版构建（备用参考）
- [ghfast.top](https://ghfast.top/) / [gh-proxy.com](https://gh-proxy.com/) — GitHub 下载加速镜像
