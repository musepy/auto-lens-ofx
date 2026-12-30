# Changelog

## Unreleased

Contributed by [@breakdowndrums](https://github.com/breakdowndrums) in [#1](https://github.com/musepy/auto-lens-ofx/issues/1).

- Support L-mount bodies: Lensfun records, and LCPs shared between Sigma, Panasonic and Leica.
- Read the camera's own distortion correction from RW2 and RWL files.
- Search the Camera Raw profile folders after Lightroom Classic.
- Fill in distortion from Lensfun when an LCP only describes vignetting.
- Ignore spacing differences in lens names, such as `28 - 70mm`.
- Add a **Vignetting amount (%)** slider.
- Zoom in only as far as needed to hide empty edges. Framing changes slightly from 1.0.1.
- Resample the encoded image and apply only the gain in linear light, to reduce speckles.

## 1.0.1 · First public preview

- Match locally installed Lightroom Classic 16.1 profiles automatically.
- Read embedded Sony correction samples from the original ARW.
- Fall back to matched Sony E and Nikon Z profiles from the bundled Lensfun snapshot.
- Expose separate distortion and vignetting controls and show the detected source.
- Ship Apple silicon installer and manual bundle, checksums, English and Chinese controls.

High-contrast edges may show color speckles when both corrections run together.
