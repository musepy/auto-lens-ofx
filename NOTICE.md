# Credits and distribution

Auto Lens adapts the OFX host bridge, CPU math and Metal renderer from
[Murtaza Tunio’s lenscorrect-ofx](https://github.com/murtazatunio/lenscorrect-ofx/tree/c654bf31bfbcac963ef4e443d18392e1ae28d798).
The MIT notice is included in LICENSE. The automatic source matching, database
adapter and simplified controls are maintained separately by musepy.

The [OpenFX headers](https://github.com/AcademySoftwareFoundation/openfx/tree/0759758d0fb57932b5c4698fff9ef6b4a3132309)
are BSD-3-Clause. See OpenFX-LICENSE.md in the binary resources or docs directory.

The file profiles.json is an adaptation of the [Lensfun database](https://github.com/lensfun/lensfun/tree/master/data/db)
by the [Lensfun contributors](https://lensfun.github.io/manual/latest/credits.html),
distributed under [CC BY-SA 3.0](https://creativecommons.org/licenses/by-sa/3.0/).
The exact upstream commit is in REVISION alongside the data. The generator
selects Sony E, Nikon Z and Leica L records, adds EXIF aliases, selects far-focus samples
and converts XML to JSON. The database retains its own license. See COPYING.CC_BY-SA_3.0.

The embedded Sony sample convention is described in [RawTherapee's metadata correction implementation](https://github.com/RawTherapee/RawTherapee/blob/dev/rtengine/lensmetadata.cc).
The Panasonic distortion tag layout is documented by [ExifTool](https://github.com/exiftool/exiftool/blob/master/lib/Image/ExifTool/PanasonicRaw.pm).
This project fits radial polynomials independently. No third-party RAW files or Adobe profiles are included.
Auto Lens is independent of Blackmagic Design and the camera manufacturers.
