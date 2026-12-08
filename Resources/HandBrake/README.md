# HandBrake video runtime

Bundled offline HandBrakeCLI 1.11.2, extracted as arm64 from the official universal macOS DMG. Run `python3 Scripts/bundle-handbrake.py` to fetch the pinned archive and verify its SHA-256. The app never downloads executables or resolves them from PATH. Runtime libraries are statically linked or provided by macOS.

Upstream: https://github.com/HandBrake/HandBrake
Corresponding source release: https://github.com/HandBrake/HandBrake/releases/download/1.11.2/HandBrake-1.11.2-source.tar.bz2
Licensing and third-party notices: `Licenses/COPYING`, `Licenses/LICENSE`, `Licenses/AUTHORS.markdown`.

MP4/MKV: Airy uses the official Fast 1080p30 preset (x264, RF22, fast). Superlight uses Very Fast 1080p30 (x264, RF24, veryfast). Audio is AAC 160 kb/s stereo for every source audio track.

WebM requires compatible codecs: Airy uses Fast 2160p60 4K AV1 (SVT-AV1 10-bit, RF34.5, preset 6); Superlight uses Very Fast 2160p60 4K AV1 (RF43, preset 7), with Opus audio. Airu overrides the preset container, dimension caps, automatic crop, and FPS limits to retain the requested format, original visual dimensions and chosen FPS.

Each profile keeps its preset RF unchanged; these are lossy encoder settings, not perceptual scores. A larger output is never exported. Original fallback is byte-identical and allowed only with Original FPS and a matching source/selected container. Otherwise no smaller output returns an error. Source duration, visual dimensions, audio-track count and requested FPS are checked after encoding. MKV/WebM metadata can use the HandBrake JSON scanner when native AVFoundation cannot read them. Alpha video detected by native analysis is rejected. The scanner fallback does not provide a general guarantee for alpha/HDR preservation. Originals are never overwritten.
