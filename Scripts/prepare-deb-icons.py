#!/usr/bin/env python3
"""Pad legacy system-app icons in the Debian staging bundle, without scaling."""

import argparse
from pathlib import Path

from PIL import Image


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("bundle", type=Path)
    args = parser.parse_args()

    if args.source.resolve() == args.bundle.resolve():
        parser.error("The staging bundle must differ from the source directory")
    if not args.bundle.is_dir():
        parser.error("The staging bundle does not exist")

    for name, scale in (("Localsend.png", 1), ("Localsend@2x.png", 2)):
        with Image.open(args.source / name) as image:
            if image.size != (57 * scale, 57 * scale):
                raise ValueError(f"Unexpected source icon dimensions: {name}: {image.size}")
            # 57x57 artwork in a 59x60 canvas (118x120 at Retina scale).
            # On Retina, one physical pixel at the top aligns the artwork with
            # neighboring icons. Keep the standard-resolution inset at zero.
            top_inset = 1 if scale == 2 else 0
            canvas = Image.new("RGBA", (59 * scale, 60 * scale), (0, 0, 0, 0))
            canvas.paste(image.convert("RGBA"), (scale, top_inset))
            canvas.save(args.bundle / name)
            print(f"Prepared Debian icon {name}: {canvas.width}x{canvas.height}")


if __name__ == "__main__":
    main()
