<p align="center">
  <img src="docs/logo.png" alt="GridVids Logo" width="200"/>
</p>

# 🎬 GridVids

[![Avalonia UI](https://img.shields.io/badge/UI-Avalonia-purple.svg)](https://avaloniaui.net/)
[![.NET](https://img.shields.io/badge/.NET-10.0-blue.svg)](https://dotnet.microsoft.com/)
[![mpv](https://img.shields.io/badge/Engine-mpv-red.svg)](https://mpv.io/)

**GridVids** is a high-performance, immersive video grid application built with C# and Avalonia UI. Leveraging the powerful `mpv` media player, GridVids allows users to experience multiple video streams simultaneously in high definitions, with dynamic layout transitions and advanced playback modes.

---

## ✨ Features

- **🚀 Instant Load**: Start playback immediately upon launch, ensuring a seamless experience.
- **🔳 Configurable Grids**: Seamlessly switch between different grid configurations, from a simple 2x2 to a dense 4x8 layout.
- **🔄 Auto-Swap**: Automatically cycle between two grid configurations at a set interval, perfect for monitoring multiple sources or creating a dynamic video wall.
- **🌊 Scrolling Wall**: Smooth vertical scrolling video canvas with configurable direction and speed.
- **🧱 Stackable**: Interactive multi-quadrant overlay mode that reveals videos step-by-step.
- **🪃 Boomerang**: Forward-reverse-swap cycling playback mode.
- **🎯 Intelligent Library**: Fast, cached video discovery in targeted folders with random selection logic.

---

## 🛠️ Tech Stack

- **Framework**: [.NET 10](https://dotnet.microsoft.com/download)
- **UI**: [Avalonia UI](https://avaloniaui.net/) (Cross-platform UI framework)
- **MVVM**: [CommunityToolkit.Mvvm](https://github.com/CommunityToolkit/dotnet)
- **Engine**: [mpv](https://mpv.io/) (via custom orchestrator for multiple instances)
- **Automation**: Lua scripts for `mpv` customization (like `slomo.lua`).

---

## 🏗️ Architecture

GridVids is built on a robust, asynchronous architecture designed to handle dozens of concurrent video processes efficiently.

- **`ScriptOrchestrator`**: Manages `mpv` binary paths, Lua script locations, and launches individual `mpv` instances with tailored arguments (wid embedding, hwdec, custom scripts).
- **`PlaybackService`**: Coordinates the launch and cleanup of video slots, ensuring that the UI remains responsive even during heavy transitions.
- **`MainViewModel`**: The core logic engine that manages grid states, display modes, and user settings using the MVVM pattern.
- **`VideoLibraryService`**: Handles high-performance directory scanning and caching of media files.

---

## ⚙️ Prerequisites

- **.NET 10.0 SDK**
- **mpv player**: Make sure `mpv` is either in your PATH or placed in the `Binaries` folder within the project. The application will search for:
    - `mpv` on system PATH
    - `MPV_PATH` environment variable
    - `Binaries/win-x64/mpv.exe` (on Windows)

---

## 🚀 Getting Started

1. **Clone the repository**:
   ```pwsh
   git clone https://github.com/MaxSwank/GridVids.git
   cd GridVids
   ```

2. **Build & Run**:
   ```pwsh
   cd GridVids
   dotnet run
   ```

3. **Select Media**: Once launched, select a folder containing `.mp4` files to start the experience.

---

## � Downloads

Check out the [Releases](https://github.com/MaxSwank/GridVids/releases) page for the latest **Windows** (`GridVids_Setup.exe`), **macOS** (`GridVids-<version>-macOS.zip`), and **iOS** (`GridVids-<version>-iOS.ipa`) builds.

---

## 📦 Compiling & Deploying All Releases to GitHub

GridVids ships for **Windows**, **macOS**, and **iOS** using [`scripts/release.sh`](scripts/release.sh) together with the GitHub Actions workflow [`.github/workflows/windows-release.yml`](.github/workflows/windows-release.yml).

### One-Time Setup (on macOS)
1. **Xcode** installed (for macOS & iOS builds)
2. **Homebrew `mpv`** installed (for macOS `libmpv` playback):
   ```bash
   brew install mpv
   ```
3. **GitHub CLI (`gh`)** installed and authenticated:
   ```bash
   brew install gh
   gh auth login
   ```
4. *(Optional)* **.NET 10+ SDK** if you also want to cross-compile a portable Windows `.zip` locally from macOS:
   ```bash
   brew install --cask dotnet-sdk
   ```

### Publishing a New Release (All 3 Platforms)
Make sure your latest changes are committed and pushed to `main`, then run:

```bash
./scripts/release.sh v1.0.6
```

What happens automatically:
1. **macOS (`GridVids-v1.0.6-macOS.zip`)** — Compiled in `Release` mode via `xcodebuild` from `macos/GridVids.xcodeproj` and packaged with `ditto`.
2. **iOS (`GridVids-v1.0.6-iOS.ipa`)** — Compiled in `Release` mode via `xcodebuild` from `ios/GridVids.xcodeproj` and packaged as a sideloadable `.ipa` (pass `--sign-ios` to sign with your dev profile).
3. **GitHub Release Created** — `scripts/release.sh` creates the GitHub Release for the tag with auto-generated release notes and uploads the macOS and iOS packages.
4. **Windows (`GridVids_Setup.exe`)** — Publishing the release automatically triggers `.github/workflows/windows-release.yml` on a GitHub `windows-latest` runner, which builds `GridPlayer/GridVids.csproj` with .NET 10, compiles `installer.iss` with Inno Setup, and attaches `GridVids_Setup.exe` directly to the same GitHub Release.

### Useful Release Script Options
```bash
./scripts/release.sh v1.0.6 --dry-run                 # Build locally into dist/v1.0.6/ without pushing to GitHub
./scripts/release.sh v1.0.6 --draft                   # Create as a draft release first
./scripts/release.sh v1.0.6 --notes "Release notes"   # Provide custom release notes
./scripts/release.sh v1.0.6 --skip-windows            # Skip local Windows zip (GitHub Actions still builds .exe)
./scripts/release.sh v1.0.6 --sign-ios                # Code-sign the iOS .ipa build
```

### Manually Re-running Only the Windows `.exe` Build
To rebuild and attach `GridVids_Setup.exe` to an existing release tag via GitHub Actions:
```bash
gh workflow run windows-release.yml -f tag=v1.0.6
```

### 🛠️ Building the Windows Installer Locally (on Windows)
If you are on Windows and want to compile the installer manually:
1. Install [.NET 10 SDK](https://dotnet.microsoft.com/download) and [Inno Setup 6+](https://jrsoftware.org/isdl.php).
2. Run:
   ```pwsh
   dotnet publish GridPlayer/GridVids.csproj -c Release -r win-x64 --self-contained true
   ```
3. Open `installer.iss` in Inno Setup and click **Compile** (outputs `Output\GridVids_Setup.exe`).

---

## �📜 License

Distributed under the MIT License. See `LICENSE` for more information.
