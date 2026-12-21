# Third-party notices

Cordice iOS is licensed under AGPL-3.0-only (see [LICENSE](LICENSE)). This file lists the
third-party assets bundled in this repository (fonts, emoji graphics, icon glyphs, data files). Swift
package dependencies (SwiftProtobuf, LiveKit and their transitive packages) are not listed here; they
are resolved at build time and carry their own licenses.

## Onest (font)

Where: `Cordice/Resources/Fonts/Onest-*.ttf`
Source: https://github.com/simpals/onest (Copyright 2021 The Onest Project Authors)
License: SIL Open Font License 1.1. Full text: [Cordice/Resources/Fonts/OFL-Onest.txt](Cordice/Resources/Fonts/OFL-Onest.txt).

## Twemoji (emoji graphics)

Where: `Cordice/Resources/Emoji/png/`
Source: https://github.com/jdecked/twemoji (Copyright 2019 Twitter, Inc and other contributors;
Copyright 2024 jdecked and other contributors)
License: Creative Commons Attribution 4.0 International (CC-BY 4.0), https://creativecommons.org/licenses/by/4.0/
The same credit is in `Cordice/Resources/Emoji/LICENSE.txt` and in the in-app "Licenses" screen.

## Phosphor Icons (icon glyphs)

Where: `Cordice/Assets.xcassets/Phosphor/` (SVG image sets, cut from `@phosphor-icons/react` by `scripts/gen-phosphor.py`)
Source: https://phosphoricons.com, https://github.com/phosphor-icons/core
License: MIT.

```
MIT License

Copyright (c) 2020 Phosphor Icons

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Unicode CLDR annotations and emoji data

Where: `Cordice/Resources/Emoji/emoji.tsv` (the emoji list with Russian search keywords) and `text-default.txt`.
Source: Unicode `emoji-test.txt` and the Unicode CLDR annotations, https://www.unicode.org/cldr/
License: Unicode License v3 (https://www.unicode.org/license.txt).

```
UNICODE LICENSE V3

COPYRIGHT AND PERMISSION NOTICE

Copyright © 1991-2023 Unicode, Inc.

NOTICE TO USER: Carefully read the following legal agreement. BY
DOWNLOADING, INSTALLING, COPYING OR OTHERWISE USING DATA FILES, AND/OR
SOFTWARE, YOU UNEQUIVOCALLY ACCEPT, AND AGREE TO BE BOUND BY, ALL OF THE
TERMS AND CONDITIONS OF THIS AGREEMENT. IF YOU DO NOT AGREE, DO NOT
DOWNLOAD, INSTALL, COPY, DISTRIBUTE OR USE THE DATA FILES OR SOFTWARE.

Permission is hereby granted, free of charge, to any person obtaining a
copy of data files and any associated documentation (the "Data Files") or
software and any associated documentation (the "Software") to deal in the
Data Files or Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, and/or sell
copies of the Data Files or Software, and to permit persons to whom the
Data Files or Software are furnished to do so, provided that either (a)
this copyright and permission notice appear with all copies of the Data
Files or Software, or (b) this copyright and permission notice appear in
associated Documentation.

THE DATA FILES AND SOFTWARE ARE PROVIDED "AS IS", WITHOUT WARRANTY OF ANY
KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT OF
THIRD PARTY RIGHTS.

IN NO EVENT SHALL THE COPYRIGHT HOLDER OR HOLDERS INCLUDED IN THIS NOTICE
BE LIABLE FOR ANY CLAIM, OR ANY SPECIAL INDIRECT OR CONSEQUENTIAL DAMAGES,
OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS,
WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION,
ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THE DATA
FILES OR SOFTWARE.

Except as contained in this notice, the name of a copyright holder shall
not be used in advertising or otherwise to promote the sale, use or other
dealings in these Data Files or Software without prior written
authorization of the copyright holder.
```

## Cordice artwork (not third-party)

`Cordice/Assets.xcassets/mascot_*.imageset` (the Dice mascot), the app icon and the Cordice name and logo
are made for Cordice. They are not covered by the AGPL grant: see the trademark note in the README.
