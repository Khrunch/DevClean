# DevClean `v1.2.0`

A modular, zero-dependency Windows utility (inspired by [Chris Titus Tech's WinUtil](https://github.com/ChrisTitusTech/winutil)) for cleanly uninstalling unneeded developer environments and sweeping away the residual `AppData` caches, virtual disks, dotfiles, `PATH` entries, and terminal/editor integrations left behind after standard uninstallers finish.

## Features

- **Selective, Opt-In Cleanup** — Choose exactly which development suites to clean and toggle 4 granular cleanup scopes per tool:
  1. **Uninstall App** (winget / MSI / InnoSetup / Appx / WSL distros)
  2. **AppData, Caches & Residual Files** (virtual disks, daemon logs, package caches)
  3. **User Configs & Dotfiles** (`.gitconfig`, `.npmrc`, `.wslconfig`, `.docker` — *unchecked by default for safety*)
  4. **PATH, Environment Variables & Editor/Terminal Integrations** (Windows Terminal profiles, VS Code extensions, `PATH` pruning)
- **Supported Suites (17):**
  - **Containers & Linux:** WSL (Windows Subsystem for Linux), Docker Desktop
  - **Runtimes & Languages:** Node.js (`npm`/`yarn`/`pnpm`/`nvm`/`fnm`/`volta`), Python (`pip`/`uv`/`poetry`/`Jupyter`), Java JDK / Maven / Gradle, .NET SDK & NuGet, Rust (`rustup`/`cargo`), Go (Golang)
  - **Mobile & Cross-Platform SDKs:** Flutter & Dart SDK (auto-located git/zip SDK, `pub` cache, Dart analysis server cache, FVM/Puro caches)
  - **Compilers & Toolchains:** MSYS2 (`C:\msys64`), Portable MinGW-w64 / WinLibs / w64devkit (`C:\mingw64` & PATH-discovered standalone folders)
  - **Editors & IDEs:** Visual Studio Code, Cursor, Windsurf, Notepad++
  - **Version Control:** Git for Windows, GitHub Desktop
- **Built-In Safety Guardrails:**
  - **Dry Run / Preview Mode** — inspect every exact command and path before deleting a single byte.
  - **Dual-Layer Backup** — creates a native **Windows System Restore Point** *plus* a local snapshot of `PATH`, environment variables, and modified configs with an auto-generated `Restore-Backup.ps1` rollback script.
  - **Protected Path Guardrails** — blocks accidental deletion of drive roots, Windows system directories, `Program Files`, or base user folders.
- **Polyglot Plugin Architecture** — Currently built on native Windows PowerShell 5.1+ / WPF (XAML) with zero external runtime requirements, while supporting custom per-target handlers written in **PowerShell (`.ps1`), CMD (`.bat`/`.cmd`), Python (`.py`), or compiled C#/C++ executables (`.exe`)**.

## Quick Start

### GUI Mode
Double-click `Launch-DevClean.bat` (or run from PowerShell):
```powershell
.\Launch-DevClean.bat
```
To launch directly with Administrator privileges (recommended for uninstalling apps and creating a System Restore Point):
```powershell
.\Launch-DevClean.bat --admin
```

### CLI / Automation Mode
Scan installed tools and residual sizes without opening the GUI:
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\DevClean.ps1 -NoGui -ScanOnly
```

Run a safe Dry Run preview against specific targets:
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\DevClean.ps1 -NoGui -DryRun -Targets wsl,docker -Scopes app,residuals,integrations
```

## Scaling: Adding New Tools & Languages

### 1. Declarative JSON Entry
Add a new object to `config/targets.json` specifying `id`, `name`, `category`, `app`, `residuals`, `configs`, and `integrations`. The GUI automatically generates a new selectable card with inspection and size calculation—no XAML changes needed.

### 2. Optional Custom Handler (PowerShell, CMD, Python, C#/C++ `.exe`)
Attach a `handler` block in `config/targets.json`:
```json
"handler": {
  "type": "powershell",
  "path": "handlers/python/PythonHandler.ps1"
}
```
Supported `type` values in `src/HandlerRunner.ps1`:
- `powershell` — receives `-Action detect|remove -Target $target -Scopes $scopes -DryRun:$dryRun -LogCallback $cb`
- `cmd` — invoked with `--action <detect|remove> --dry-run <true|false> --payload <temp-json-path>`
- `python` — invoked via `python` / `py` with `--action <detect|remove> --dry-run <true|false> --payload <temp-json-path>` and returns JSON on stdout
- `executable` / `dotnet` — invokes a compiled C#/C++ `.exe` with the same CLI arguments and JSON stdout contract

## Running Automated Tests

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -STA -File .\tests\DevClean.Tests.ps1
```

## Changelog

### Unreleased
- Added **Flutter & Dart SDK** (`flutter`) under a new **Mobile & Cross-Platform SDKs** category:
  - Locates the installer-less SDK from `FLUTTER_ROOT`, `flutter` on `PATH`, and documented locations, and only accepts folders that contain `bin\flutter.bat` and `packages\flutter_tools` (junction/symlink roots from FVM/Puro are skipped).
  - Cleans SDK `bin\cache`, the `pub` cache (`%LOCALAPPDATA%\Pub\Cache`, custom `PUB_CACHE`), the Dart analysis server cache (`.dartServer`), DevTools data, and FVM/Puro SDK caches; Flutter/Dart tool settings stay opt-in configs.
  - Stops only processes running from inside the SDK before removing it, and prunes Flutter/`pub` `PATH` entries, related env vars, and the Dart/Flutter VS Code extensions.
- `Test-IsSafeDeletePath` now allows the documented Flutter SDK roots `C:\flutter`, `C:\src\flutter`, and `C:\tools\flutter`; other custom roots stay blocked and are reported for manual removal.

### v1.2.0
- Expanded DevClean from 7 to **16 supported suites**, adding full detection, backup, dry-run, and cleanup support for:
  - **Runtimes:** Python (`pip` / `uv` / `poetry` / `Jupyter`), Java JDK / Maven / Gradle, .NET SDK & NuGet, Rust (`rustup` & `cargo`), Go (Golang)
  - **AI Editors:** Cursor IDE, Windsurf IDE
  - **C/C++ Toolchains:** MSYS2 (`C:\msys64`) and installer-less **Portable MinGW-w64** (`C:\mingw64`, WinLibs, w64devkit, llvm-mingw, plus dynamic standalone `PATH` detection while ignoring IDE-bundled copies)
- Added dynamic `ExtraResiduals` discovery in `Detection.ps1` so handlers can surface custom portable roots and env-var paths (`CARGO_HOME`, `GOPATH`, `JAVA_HOME`, `C:\mingw64`, etc.).
- Updated `Test-IsSafeDeletePath` in `src/Core.ps1` with a strict allow-list for known portable dev toolchain roots (`C:\mingw64`, `C:\msys64`, `C:\w64devkit`, etc.) while keeping arbitrary drive-root folders blocked.
- Added `Invoke-QuickProcess` (2.5s async timeout) and `Invoke-DevCleanQuietUninstall` helpers in `src/Core.ps1` to prevent version-probe hangs and standardize silent MSI/EXE uninstalls.

### v1.1.0
- Added full detection, backup, dry-run, and silent uninstall support for **Visual Studio Code**, **Notepad++**, and **GitHub Desktop**.
- Updated system scanning to show **only present tools using disk space (`> 0 B`)**, automatically filtering out clean suites and 0-byte registry/folder stubs (pass `-IncludeClean` in CLI mode to view all catalog targets).
- Pinned **Preview Changes (Dry Run)** and **Delete Selected Items** buttons permanently to the bottom of the right sidebar inside a 2-row Grid with dynamic selection counts.
- Fixed Windows PowerShell 5.1 `StrictMode` `.Count` startup crash via `Get-SafeCount` and added a live WPF `ShowDialog()` startup & button-bounds smoke test.

### v1.0.0
- Initial release with WPF GUI, CLI mode, dual-layer backup (Windows System Restore Point + local PATH/config rollback script), protected-path guardrails, polyglot handler runner, and support for **WSL**, **Docker Desktop**, **Node.js**, and **Git for Windows**.
