# Lightroom Classic 16.1 compatibility audit

Auto Lens reads installed LCP files in place. The public packages contain no Adobe
profiles or derived Adobe calibration tables. The full test library requires a
local installation at the default macOS path.

```text
/Applications/Adobe Lightroom Classic/Adobe Lightroom Classic.app/Contents/Resources/LensProfiles/1.0
```

The shared and per-user Camera Raw folders are searched next, each on its own.

On the first look-up, Auto Lens indexes the manufacturer, lens names, alternate
names and RAW flag. An explicit version suffix breaks ties only for the same
normalized design. Ambiguous records are skipped. Lens matching requires
ImageIO to expose the model, lens, focal length and f-number. A file with an
available calibration but no lens metadata can still be bypassed.

## Reproduce the check

Run `make audit` from a source checkout on macOS with Lightroom Classic installed.
To check another snapshot, run `build/bin/audit "/path/to/LensProfiles/1.0"`.
This reads the XML and tests a single parameter combination per file. It does
not write anything to the library. On the tested 16.1 installation:

| Check | Files |
| --- | ---: |
| XML read and indexed with a name | 3,656 |
| At least one unique manufacturer + name + RAW flag key before tie-breaking | 3,264 |
| Both geometry and shading selected | 2,207 |
| Geometry only selected | 1,373 |
| Shading only selected | 76 |
| Neither selected | 0 |

The last four rows partition the 3,656 files. The probe uses the first sample's
focal length and crop at f/4, deriving a representative focal length from
normalized focal length when necessary. A probe passing means the evaluator
selected a correction. It does not prove optical accuracy, nonzero output,
or automatic EXIF identification of a particular camera. These are file counts,
not distinct lens counts.

## Limits

The reader handles attribute and element forms of LCP XML. It interpolates
radial parameters and fits a gain curve to polynomial or sampled shading.
It approximates the optical center and frame geometry, favors far-focus
samples, and uses a radial fisheye approximation. Tangential decentering,
camera-specific embedded overrides, exact Adobe framing and chromatic
aberration are outside this version's two controls. Photos with existing
in-camera corrections may need one switch turned off.

After updating Lightroom, restart Resolve to rebuild the index. Switching
machines or installing another profile version can change rendering. Keep your
source and profile versions consistent for repeatable exports.
