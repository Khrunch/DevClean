# DevClean v1.2.0

**DevClean** is a modular, zero-dependency Windows developer-environment cleaner (inspired by Chris Titus Tech's WinUtil) designed to cleanly uninstall unneeded dev suites and sweep away leftover `AppData` caches, virtual disks, dotfiles, `PATH` entries, and terminal/editor integrations.

---

## What's New in v1.2.0

### 9 New Supported Suites (16 Total)
DevClean now ships with full detection, inspection, backup, dry-run preview, and selective removal for **16 development suites**:

- **Runtimes & Package Managers:**
  - **Python (`python`)** — Detects Python 3.x runtimes, Launcher, `pip`/`uv`/`poetry` caches, `pyenv`, Jupyter/IPython/Matplotlib data, and separates `pip.ini`/`.pypirc`/`.python_history` into opt-in configs.
  - **Java JDK, Maven & Gradle (`java`)** — Supports Oracle JDK, Eclipse Temurin, OpenJDK, Corretto, and Zulu; cleans `.m2/repository` and `.gradle` caches while protecting `settings.xml` and `gradle.properties`.
  - **.NET SDK & NuGet (`dotnet`)** — Separately reports installed `.NET SDKs` vs. shared `.NET Runtimes` in the Inspect panel (warning if only shared runtimes are installed), cleans `~/.nuget/packages` and caches, and keeps `NuGet.Config` opt-in.
  - **Rust (`rust`)** — Runs `rustup self uninstall -y`, cleans `.cargo` registry/git caches and `.rustup` (including custom `CARGO_HOME` / `RUSTUP_HOME`), and protects `config.toml`/`credentials.toml`.
  - **Go (`golang`)** — Detects Go toolchains and custom `GOPATH` / `GOMODCACHE`, cleans `go/pkg/mod` and `go-build` caches, and keeps `go/env` opt-in.
- **AI Editors:**
  - **Cursor IDE (`cursor`)** & **Windsurf IDE (`windsurf`)** — Separate selectable cards with InnoSetup silent uninstallers, Electron/extension/Codeium cache cleanup, and opt-in personal settings/keybindings/MCP configs.
- **C/C++ Toolchains:**
  - **MSYS2 (`msys2`)** — Detects `C:\msys64`/`C:\msys32` + pacman package cache sizes, runs silent `uninstall.exe pr --confirm-command`, and cleans `PATH`/Windows Terminal profiles.
  - **Portable MinGW-w64 (`mingw`)** — First-class support for **installer-less portable C/C++ toolchains** (`C:\mingw64`, `C:\mingw32`, `C:\w64devkit`, `C:\llvm-mingw`, `C:\winlibs`, and standalone `PATH`-configured roots). Reads WinLibs `version_info.txt` / `gcc --version`, removes the portable folder + `PATH` entries cleanly, and **explicitly ignores IDE-bundled copies** (e.g., `SASM\MinGW64`).

### Engine & Safety Upgrades
- **Dynamic Portable & Env-Var Path Discovery (`ExtraResiduals`):** Handlers can dynamically report discovered portable roots and environment-variable paths (`JAVA_HOME`, `GOPATH`, `CARGO_HOME`, standalone `PATH` MinGW roots) directly into size calculation, Dry Run, and removal.
- **Portable Root Safety Allow-List:** Updated `Test-IsSafeDeletePath` in `src/Core.ps1` with a strict allow-list for known portable toolchain roots (`C:\mingw64`, `C:\msys64`, `C:\w64devkit`, etc.) while keeping arbitrary drive-root folders (`C:\Projects`, `E:\Games`, etc.) 100% blocked.
- **Hang-Proof Scanning (`Invoke-QuickProcess`):** All external CLI version probes (`python`, `java`, `dotnet`, `gcc`, `go`, `rustc`) now run asynchronously with a 2.5-second timeout so a broken binary can never freeze a scan.
- **Unified Silent Uninstaller Helper (`Invoke-DevCleanQuietUninstall`):** Standardizes MSI GUID (`/qn /norestart`) and `QuietUninstallString` execution across handlers with full `-DryRun` logging.

---

## All 16 Supported Suites

| Category | Suites |
| :--- | :--- |
| **Containers & Linux** | WSL (Windows Subsystem for Linux), Docker Desktop |
| **Runtimes & Languages** | Node.js (`npm`/`yarn`/`pnpm`/`nvm`/`fnm`/`volta`), Python (`pip`/`uv`/`Jupyter`), Java JDK / Maven / Gradle, .NET SDK & NuGet, Rust (`rustup`/`cargo`), Go (Golang) |
| **Compilers & Toolchains** | MSYS2 (`C:\msys64`), Portable MinGW-w64 / WinLibs / w64devkit (`C:\mingw64`) |
| **Editors & IDEs** | Visual Studio Code, Cursor IDE, Windsurf IDE, Notepad++ |
| **Version Control** | Git for Windows, GitHub Desktop |

---

## Requirements & Quick Start
- **OS:** Windows 10 / Windows 11
- **Runtime:** Built-in Windows PowerShell 5.1+ (zero external dependencies)

```powershell
# Launch GUI (standard user)
.\Launch-DevClean.bat

# Launch GUI as Administrator (recommended for uninstalls & Restore Points)
.\Launch-DevClean.bat --admin

# Headless CLI scan (present tools > 0 B)
powershell -NoProfile -ExecutionPolicy Bypass -File .\DevClean.ps1 -NoGui -ScanOnly
```

## Verification
- Automated test suite (`tests/DevClean.Tests.ps1`): **98 passed, 0 failed**, covering all 16 catalog/handler definitions, portable-root safety guardrails, dynamic `ExtraResiduals` discovery, sandboxed detect/backup/dry-run/remove/restore, 0-byte ghost filtering, and a live WPF `ShowDialog()` startup & button-bounds smoke test.
