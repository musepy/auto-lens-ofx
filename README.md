# Auto Lens for DaVinci Resolve

[中文说明](README.zh-CN.md) · [Download installer](https://github.com/musepy/auto-lens-ofx/releases/latest/download/AutoLens-macOS-arm64.pkg) · [Releases](https://github.com/musepy/auto-lens-ofx/releases) · [Report a lens](https://github.com/musepy/auto-lens-ofx/issues/new/choose)

[![Build](https://github.com/musepy/auto-lens-ofx/actions/workflows/build.yml/badge.svg)](https://github.com/musepy/auto-lens-ofx/actions/workflows/build.yml)
![Apple silicon](https://img.shields.io/badge/macOS-Apple_silicon-202c38)
![OpenFX](https://img.shields.io/badge/OpenFX-Metal_%2B_CPU-19654b)

**Correct RAW lens distortion and dark corners in one node.** Copy that node to a different photo and Auto Lens reads the new source. You can move from a 28 mm street shot to an 85 mm portrait without choosing a preset.

![Illustrative grid showing barrel distortion and corner falloff before and after correction](docs/optics.svg)

*Optical diagram. Actual framing and corner brightness depend on the lens, sensor crop and working gamma.*

## Install on an Apple silicon Mac

1. Quit Resolve. Download [AutoLens-macOS-arm64.pkg](https://github.com/musepy/auto-lens-ofx/releases/latest/download/AutoLens-macOS-arm64.pkg) from the latest release. Run the installer with an administrator account.
2. Open Resolve, go to **Color → Effects**, search for **Auto Lens** and drag it onto a node before creative grading or resizing.
3. Both corrections start enabled. Click **Show detected lens** to check the lens, focal length, aperture, crop and calibration source. Copy the node to the remaining photos.

The public preview is **ad-hoc signed and not Apple-notarized**. macOS may block the unsigned installer. Verify the release checksums or build from source if needed. For manual installation, extract the [ZIP](https://github.com/musepy/auto-lens-ofx/releases/latest/download/AutoLens-macOS-arm64.zip) and put `AutoLens.ofx.bundle` in `/Library/OFX/Plugins/`. Quit Resolve and remove only this bundle to uninstall.

**Lightroom Classic 16.1 compatibility.** If installed in the default location, Auto Lens automatically indexes the local library. It then searches the shared and per-user Camera Raw folders. [The 16.1 audit](docs/compatibility.md) read all 3,656 LCP files. Some records have ambiguous names or only one correction. The package does not contain Adobe profiles or reproduce Adobe’s renderer.

Without Lightroom, embedded Sony metadata and the bundled Lensfun database work offline. No Python, ExifTool, profile download or account is required at runtime. The plug-in makes no network requests. English is the fallback language. Chinese is selected for a Chinese macOS application language preference.

## What gets corrected?

| Input | Calibration path |
| --- | --- |
| Local LCP with a matching manufacturer, lens and RAW status | Use the installed profile first. Rendered JPEGs and TIFFs require a matching non-RAW profile. |
| Sony ARW with usable distortion and shading samples | Read both curves from the original file, including the capture-specific crop. |
| RW2 or RWL with in-camera distortion correction | Use the camera’s geometry from the original file. Take vignetting from the LCP or Lensfun match. |
| Other supported ARW, NEF, RW2, RWL or DNG with complete EXIF | Match the bundled Lensfun data by camera family, lens name, focal range and crop. Interpolate available samples. |
| Missing shading data | Apply geometry only and report **distortion only**. |
| Ambiguous model, offline source or missing host path | Pass through unchanged. Never reuse another photo’s match. |

The release includes [Sony E, Nikon Z and L-mount records](data/profiles.json). A database entry does not guarantee that every body writes a matching EXIF name. The data includes 383 mount/profile combinations, 231 with shading samples. The embedded Sony path also works for compatible lenses missing from that list.

**Check the input gamma once per workflow.** It defaults to DaVinci Intermediate. Select the transfer function entering this node. Use separate **Distortion** and **Vignetting** toggles if the RAW decoder has already applied one correction. Use the original 3:2 or 2:3 frame where possible. A shared timeline with baked-in bars or a cropped export can change the optical center.

## Validation and limits

The public build matched all seven ARW files across five lenses using local 16.1 profiles. The embedded fallback was also tested on these files. CPU and Metal were compared on test patterns using those parameters. The earlier local prototype was tested in Resolve Studio 21.1. The public release uses different calibration sources and has not had the same end-to-end Resolve comparison.

| Lens | Samples |
| --- | --- |
| Sony FE PZ 16–35mm F4 G | 16 mm, full frame and APS-C |
| Tamron 28–75mm F2.8 G2 A063 | 28 and 74 mm |
| Sony FE 24–70mm F2.8 GM II | 24 mm |
| Sigma 85mm F1.4 DG DN Art | 85 mm |
| Sigma 16mm F1.4 DC DN Contemporary | 16 mm APS-C |

High-contrast edges can show color speckles with both corrections enabled. Toggle each correction separately to isolate the effect. Nikon, converted DNGs and other host versions need more field testing. This is a spatial OFX effect for Resolve, with a macOS 12+ build target. Intel Macs, Windows and Linux are unsupported.

## Profile updates

[REVISION](data/REVISION) pins the upstream [Lensfun database](https://github.com/lensfun/lensfun/tree/master/data/db) in each release. [Daily builds](https://github.com/musepy/auto-lens-ofx/actions/workflows/build.yml) fetch the latest database commit, rebuild and test the installer. Select a successful scheduled run and download its artifact for the freshest data. A daily build can differ from the stable download. The bundled snapshot stays fixed until you install a newer package. Local LCP data follows your Lightroom installation after a Resolve restart.

## Build and contribute

Use Xcode Command Line Tools on Apple silicon.

```sh
git clone --recurse-submodules https://github.com/musepy/auto-lens-ofx.git
cd auto-lens-ofx
make package
```

The build writes the installer, bundle ZIP and SHA-256 checksums to `build/`. Run `make test` for synthetic tests or `scripts/refresh.sh` to regenerate the database with Python 3. See [contributing](CONTRIBUTING.md), [release history](CHANGELOG.md) and [security reporting](SECURITY.md).

Built on [Murtaza Tunio’s lenscorrect-ofx](https://github.com/murtazatunio/lenscorrect-ofx). Code is [MIT](LICENSE). Adapted Lensfun data is [CC BY-SA 3.0](data/COPYING.CC_BY-SA_3.0). [Full credits](NOTICE.md).
