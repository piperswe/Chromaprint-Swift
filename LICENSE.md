License
=======

Chromaprint's fingerprinting code, Core Audio adapter, and C interface use the
MIT license. The fixed-point resampler in
[`Sources/ChromaprintFixedPointResampler`](Sources/ChromaprintFixedPointResampler)
derives from FFmpeg's `resample2.c` and uses the GNU Lesser General Public
License version 2.1 or later.

The default `FFmpegResampler` build includes the LGPL resampler. Builds of
`Chromaprint` or `ChromaprintC` that select `CoreAudioResampler` or
`NoResampler`, or disable all traits, exclude that implementation and may
be used under the MIT license. See the [build options](README.md#choose-a-resampler).

The optional `ChromaprintFFmpeg` decoder and `fpcalc` link to the FFmpeg
libraries installed on your system. Those libraries carry their own licenses
independent of the selected PCM resampler.

## MIT License

Copyright (C) 2010-2016  Lukas Lalinsky

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.

## GNU Lesser General Public License version 2.1 (LGPL 2.1)

The full license text is included in [COPYING.LESSER](COPYING.LESSER).

Third-party fixture notices and sources are recorded in
[Tests/Snapshots/PROVENANCE.md](Tests/Snapshots/PROVENANCE.md).
