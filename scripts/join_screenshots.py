#!/usr/bin/env python3
"""Une las páginas de cada pantalla capturada con PAGES > 1 en una sola imagen (doc. 11 §9.3).

Uso: scripts/join_screenshots.py <carpeta de capturas> [carpeta de salida]
"""
import collections
import pathlib
import re
import sys

from PIL import Image

# En puntos: lo que tapan la barra de arriba y la de pestañas.
TOP, BOTTOM = 140, 118


def join(pages):
    """pages: [(imagen, desplazamiento, altura de la pantalla)], en puntos."""
    first, _, height = pages[0]
    scale = first.height / height
    whole = Image.new("RGB", (first.width, round((pages[-1][1] + height) * scale)))
    whole.paste(first, (0, 0))
    for image, offset, _ in pages[1:]:
        band = image.crop((0, round(TOP * scale), image.width, image.height))
        whole.paste(band, (0, round((offset + TOP) * scale)))
    return whole


def main():
    source = pathlib.Path(sys.argv[1])
    target = pathlib.Path(sys.argv[2]) if len(sys.argv) > 2 else source / "enteras"
    target.mkdir(parents=True, exist_ok=True)
    screens = collections.OrderedDict()
    for line in (source / "paginas.txt").read_text().splitlines():
        name, offset, height = line.split()
        screens.setdefault(re.sub(r"-p\d+$", "", name), []).append((name, int(offset), int(height)))
    for screen, pages in screens.items():
        images = [(Image.open(source / f"{name}.png").convert("RGB"), offset, height) for name, offset, height in pages]
        join(images).save(target / f"{screen}.png")
        print(f"{screen}: {len(pages)}")


if __name__ == "__main__":
    main()
