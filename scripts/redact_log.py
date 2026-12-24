#!/usr/bin/env python3
"""Tapa en un registro los identificadores de la app y de tu cuenta antes de publicarlo como artefacto.

Uso: scripts/redact_log.py build.log   (los valores, en las variables de entorno de abajo)
"""
import os
import sys

NAMES = ["GOOGLE_REVERSED_CLIENT_ID", "GOOGLE_IOS_CLIENT_ID", "APP_BUNDLE_ID", "APPLE_TEAM_ID"]


def redact(text: str, values: dict[str, str]) -> str:
    for name in NAMES:
        value = values.get(name, "").strip()
        if len(value) < 4:
            continue
        # En las rutas de compilación, Xcode escribe los identificadores con guiones en lugar de puntos.
        for form in {value, value.replace(".", "-"), value.replace(".", "_")}:
            text = text.replace(form, f"<{name}>")
    return text


def main() -> int:
    path = sys.argv[1]
    if not os.path.exists(path):
        return 0
    with open(path, encoding="utf-8", errors="replace") as f:
        text = f.read()
    with open(path, "w", encoding="utf-8") as f:
        f.write(redact(text, dict(os.environ)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
