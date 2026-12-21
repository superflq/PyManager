# PyManager

[简体中文](README.md) | English

**PyManager** — an all-in-one Python environment workstation. One script manages both your **Python interpreters** (deploy / registry repair / uninstall / switch default) and **third-party packages** (mirror sources / online install / offline deploy / environment diagnostics). One file per platform: `PyManager.ps1` for Windows, `PyManager.sh` for Linux.

```
  ======================================================
    PyManager  v3.2.7
    Python 环境一体化管理工作站 (解释器 + 库)
  ======================================================
  Privilege : Administrator (writes system registry / system PATH)
  Python    : 3.12.16  -  C:\...\Python312\python.exe
  Registered: 1 version(s) | pip cache: C:\...\pip\Cache
  ------------------------------------------------------
  -- Interpreter Management -------------------
  [1] Deploy Python     Local archives / online download, registry & PATH integrated
  [2] Clean / Uninstall Registry / PATH / files of a chosen version
  [3] Registered Vers.  List installed versions, switch the default
  -- Package Management -----------------------
  [4] Mirror Sources    View / switch / restore / custom
  [5] Online Install    requirements / single package / PyTorch / pip upgrade
  [6] Offline Deploy    Build offline bundles / repo mgmt / auto silent mode
  [7] Diagnostics       Package list / query / export requirements / cache
  ------------------------------------------------------
  [0] Exit
```

Two **standalone lightweight tools** are also bundled for single-purpose use: [PyVersions](#pyversions--python-standalone-manager-bundled) (interpreters only) and [PyStation](#pystation--python-package-manager-bundled) (packages only).

## Highlights

- **Interpreter → packages, seamlessly** — Package tools auto-discover interpreters: Windows reads the PEP 514 registry and lists registered versions; Linux walks installed pyenv versions. No manual paths needed.
- **Unified deploy (local archives + online download)** — Automatically lists `*-install_only.tar.gz` archives in the script directory: a number forces local, an exact version prefers local, a major version prefers online (zero download on cache hit, auto-fallback to local when offline).
- **SHA256 + health check + auto rollback** — Every build is verified against the upstream `SHA256SUMS` manifest, extracted to a temp dir for an import smoke test, and only then atomically swapped in; defective builds roll back automatically.
- **One-click registry & PATH repair (Windows only)** — After reinstalling Windows with the install dir intact, choose `[R]` to restore the PythonCore registry (PEP 514), `.py/.pyc/.pyw` file associations, and PATH **without touching a single file**.
- **Fully automatic environment integration** — PEP 514 registry with privilege fallback (HKLM/HKCU), file associations, PATH de-duplicated and prepended, `WM_SETTINGCHANGE` broadcast.
- **Multi-version coexistence & safe uninstall** — One directory per version, version-locked `pip3.X.bat`; uninstalling redirects associations to the newest remaining version.
- **Full mirror management** — Tsinghua / Aliyun / Tencent / Huawei / USTC / intranet devpi / official PyPI / custom, one-click write to pip.ini (pip.conf), with the **currently active source** always shown.
- **Offline one-stop flow** — Build offline bundles → `auto` silent offline install; fully air-gapped machines covered in one run.
- **PyTorch channel** — Auto-detects NVIDIA GPU / CUDA and installs cu135/cu132/cu126/cu121 or CPU builds from the official index.
- **Rich CLI arguments** — See the table below; scriptable with exit codes (`0` success / `1` failure).
- **Fully Chinese interactive UI**.

## Requirements

| | Windows (`PyManager.ps1`) | Linux (`PyManager.sh`) |
|---|---|---|
| OS | Windows 10 (1803+) / 11 / Server 2019+ | CentOS 7+ / Debian 10+ / Ubuntu 18.04+ |
| Runtime | Windows PowerShell 5.1 (built-in) | bash + pyenv (auto-installable) |
| Tools | `curl.exe`, `tar.exe` (built-in) | curl git tar sha256sum mktemp awk getent |
| Network | Only for online features; offline works fully air-gapped | Same |
| Linux note | — | Must keep LF line endings; after copying from Windows run `sed -i 's/\r$//' PyManager.sh` |

## Quick Start

```powershell
# Windows: drop PyManager.ps1 anywhere
powershell.exe -ExecutionPolicy Bypass -File PyManager.ps1
```

```bash
# Linux
bash PyManager.sh
```

You can also **drag & drop onto the script icon** (Windows): a `requirements*.txt` runs a batch install, a `.tar.gz` deploys that interpreter build, a `python.exe` enters package management with that interpreter.

## CLI Arguments

| Command | Meaning |
|---|---|
| `PyManager.ps1` / `bash PyManager.sh` | Interactive main menu |
| `PyManager.ps1 3.12` | Deploy latest 3.12 series (online first, falls back to local) |
| `PyManager.ps1 3.12.16` | Deploy exact version (local first, then online) |
| `PyManager.ps1 <archive.tar.gz>` | Deploy a specific local archive |
| `PyManager.ps1 requirements.txt` | Install dependencies from the list, then return to the main menu |
| `PyManager.ps1 auto` | Silent pure-offline package deploy (auto-picks the first requirements*.txt in the script dir; requires a prepared bundle) |
| `PyManager.ps1 <python.exe path>` | Enter package management with the given interpreter |
| `-h` / `--help` / `/?` | Show help |

## Feature Zones

### Interpreter Management [1]-[3]

- **[1] Deploy Python** — Unified entry: number / exact version / major version / `o [version]` automatically chooses local or online; three built-in install locations (default `D:\Python\python<XY>`) or a custom path; when the target exists choose **overwrite / repair registry & PATH / keep existing (default) / relocate**.
- **[2] Clean / Uninstall** — [1] registry/associations/PATH only (files kept); [2] also removes the install directory (full version re-typed for confirmation).
- **[3] Registered versions** — Lists all registered Pythons (registry + PATH, both hives). One-click set-as-default (PATH prepend + association redirect); the current default is marked with a green `***`.

### Package Management [4]-[7]

- **[4] Mirror sources** — Public (Tsinghua / Aliyun / Tencent / Huawei / USTC) + intranet + custom + restore official + open config folder; the **active source** is always displayed on top.
- **[5] Online install** — requirements batch (hybrid: offline wheels first, online fill-in) / single package / PyTorch (GPU auto-detect) / pip toolchain upgrade / per-run temporary source.
- **[6] Offline deploy** — Build offline bundles (all wheels) / bundle repo management / `auto` silent offline deploy.
- **[7] Diagnostics** — Environment info / package list / query / export requirements / pip cache management.

## How It Works (Windows)

- Version discovery queries [astral-sh/python-build-standalone](https://github.com/astral-sh/python-build-standalone): zero-API channel first (`releases/latest` HTTP 302 + `releases.atom`), GitHub API as fallback; the tag's `SHA256SUMS` manifest both resolves assets and verifies downloads.
- Registry follows [PEP 514](https://peps.python.org/pep-0514/) (`PythonCore\<tag>`), recognized by `py.exe`, VS Code, etc.
- PATH changes are broadcast via `WM_SETTINGCHANGE`; already-open terminals need a restart.
- LAN proxy acceleration: TCP-probes candidate proxies (200 ms timeout) before each deploy and uses the first reachable one per-request (never touches system proxy or env vars); falls back to system proxy, then direct; GitHub mirror fallbacks included.

## FAQ

**Q: Do I need administrator rights?**
Only when choosing an All-Users location or writing system-level registry/PATH; otherwise everything runs as the current user (HKCU / user PATH).

**Q: How do I recover after reinstalling Windows?**
If the install dir (e.g. `D:\Python\python3.12`) still exists: run the script → `[1]` → select that directory → choose **[R]** at the "directory exists" prompt to restore registry/associations/PATH without reinstalling.

**Q: Will it affect an existing official Python install?**
Uninstall/clean only touches the version you specify; switching the default only reorders PATH and redirects associations.

**Q: pip keeps failing, what now?**
Check `[4] Mirror Sources` — is the active source reachable? (An intranet source fails outside the office LAN.) Switch to a public mirror and retry; transient download failures just need a re-run thanks to pip's cache.

---

## PyVersions — Python standalone manager (bundled)

Lightweight: interpreters only.

| File | Platform | Version |
|---|---|---|
| `PyVersions.ps1` | Windows PowerShell 5.1+ | v1.10.1 |
| `PyVersions_pyenv.sh` | Linux (pyenv-managed) | v1.9.3 |

```powershell
powershell.exe -ExecutionPolicy Bypass -File PyVersions.ps1            # menu
powershell.exe -ExecutionPolicy Bypass -File PyVersions.ps1 3.12.16    # deploy
```

Same capabilities as PyManager's [1]-[3] (unified deploy / SHA256 / health-check rollback / registry repair / safe uninstall / switch default), plus a force-online `o [version]` argument and finer cache housekeeping.

## PyStation — Python package manager (bundled)

Lightweight: packages only.

| File | Platform | Version |
|---|---|---|
| `PyStation.ps1` | Windows PowerShell 5.1+ | v2.0.11 |
| `PyStation.sh` | Linux (Debian 12 + pyenv, other system Pythons compatible) | v1.3.8 |
| `PyStation.bat` | Windows CMD (double-click / drag & drop / auto silent) | v1.6.3 |

Same capabilities as PyManager's [4]-[7] (mirrors / online install / offline deploy / diagnostics), with drag & drop for `requirements*.txt` and `python.exe`. `PyStation.bat` is a CMD edition for machines without PowerShell execution policy concerns (GBK encoded); `PyStation.bat auto` runs the silent offline deploy.

---

## License

MIT — see [LICENSE](LICENSE).

## Acknowledgements

- [astral-sh/python-build-standalone](https://github.com/astral-sh/python-build-standalone) — upstream builds
- [adang1345/PythonWindows](https://github.com/adang1345/PythonWindows) — historical standalone builds (reference)
- [ghfast.top](https://ghfast.top/) / [gh-proxy.com](https://gh-proxy.com/) — GitHub download mirrors
