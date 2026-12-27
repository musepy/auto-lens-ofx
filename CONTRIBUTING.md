# Contributing

For an unrecognized lens, start with the lens request form. Include the exact
EXIF LensModel spelling and camera mount. Check the matching branch in
`src/Database.h` before adding an alias in `scripts/profiles.py`.
Two different optical designs can have similar names. Test both a match and a near miss.

Build using the README instructions. Run `make test` on an Apple silicon Mac.
You can also run `build/bin/test /path/to/your.ARW` with a supported local photo.
Never commit original images, serial numbers, GPS data or proprietary profiles.

For a database update run `scripts/refresh.sh`, inspect the revision and data
diff, then run `make clean package`. Submit the revision and data together.
New calibration measurements belong in [Lensfun](https://github.com/lensfun/lensfun).
Keep the license and attribution with any derived data.

For a rendering change, include the input transfer, test chart, CPU/Metal error,
and an off/on comparison. Check the bypass with the same timeline and scale.
