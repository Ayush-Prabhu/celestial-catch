"""Compress the Yale Bright Star Catalog (bsc5.json) into a compact stars.json."""

from __future__ import annotations

import json
import os
import re
import sys
from pathlib import Path

INPUT_DEFAULT = Path("assets/bsc5.json")
OUTPUT_DEFAULT = Path("data/stars.json")

MAG_LIMIT = 6.5
DEFAULT_DIST_LY = 1000.0
LY_PER_PARSEC = 3.26156

_RA_HMS_RE = re.compile(
    r"^\s*(\d+)\s*h\s*(\d+)\s*m\s*(\d+(?:\.\d+)?)\s*s\s*$",
    re.IGNORECASE,
)
_DEC_DMS_RE = re.compile(
    r"^\s*([+-]?)\s*(\d+)\s*[°d]\s*(\d+)\s*[′'m]\s*(\d+(?:\.\d+)?)\s*[″\"s]?\s*$",
    re.IGNORECASE,
)


def parse_ra_deg(value: object) -> float | None:
    """Convert RA from HMS string or decimal degrees into J2000.0 decimal degrees."""
    if value is None:
        return None
    if isinstance(value, (int, float)):
        return round(float(value) % 360.0, 3)

    text = str(value).strip()
    if not text:
        return None

    match = _RA_HMS_RE.match(text)
    if match:
        hours = float(match.group(1))
        minutes = float(match.group(2))
        seconds = float(match.group(3))
        deg = (hours + minutes / 60.0 + seconds / 3600.0) * 15.0
        return round(deg % 360.0, 3)

    try:
        return round(float(text) % 360.0, 3)
    except ValueError:
        return None


def parse_dec_deg(value: object) -> float | None:
    """Convert Dec from DMS string or decimal degrees into J2000.0 decimal degrees."""
    if value is None:
        return None
    if isinstance(value, (int, float)):
        dec = float(value)
        return round(dec, 3) if -90.0 <= dec <= 90.0 else None

    text = str(value).strip()
    if not text:
        return None

    match = _DEC_DMS_RE.match(text)
    if match:
        sign = -1.0 if match.group(1) == "-" else 1.0
        degrees = float(match.group(2))
        minutes = float(match.group(3))
        seconds = float(match.group(4))
        dec = sign * (degrees + minutes / 60.0 + seconds / 3600.0)
        return round(dec, 3) if -90.0 <= dec <= 90.0 else None

    try:
        dec = float(text)
        return round(dec, 3) if -90.0 <= dec <= 90.0 else None
    except ValueError:
        return None


def parse_float(value: object) -> float | None:
    if value is None:
        return None
    text = str(value).strip()
    if not text:
        return None
    try:
        return float(text)
    except ValueError:
        return None


def parse_int(value: object) -> int | None:
    if value is None:
        return None
    text = str(value).strip()
    if not text:
        return None
    try:
        return int(text)
    except ValueError:
        return None


def compress_catalog(input_path: Path, output_path: Path) -> None:
    with input_path.open("r", encoding="utf-8") as fh:
        raw_rows = json.load(fh)

    if not isinstance(raw_rows, list):
        raise ValueError(f"Expected a JSON array in {input_path}")

    compressed: list[dict[str, object]] = []
    dropped = 0

    for row in raw_rows:
        if not isinstance(row, dict):
            dropped += 1
            continue

        mag = parse_float(row.get("Vmag"))
        if mag is None:
            dropped += 1
            continue
        if mag > MAG_LIMIT:
            continue

        star_id = parse_int(row.get("HR"))
        ra = parse_ra_deg(row.get("RA"))
        dec = parse_dec_deg(row.get("Dec"))
        if star_id is None or ra is None or dec is None:
            dropped += 1
            continue

        parallax = parse_float(row.get("Parallax"))
        if parallax is not None and parallax > 0.0:
            dist_ly = round(LY_PER_PARSEC / parallax, 1)
        else:
            dist_ly = DEFAULT_DIST_LY

        bv_val = parse_float(row.get("B-V"))
        bv = round(bv_val, 2) if bv_val is not None else 0.0

        name_raw = row.get("Name")
        name = str(name_raw).strip() if name_raw is not None else ""

        compressed.append(
            {
                "id": star_id,
                "name": name,
                "ra": ra,
                "dec": dec,
                "mag": round(mag, 2),
                "dist_ly": dist_ly,
                "bv": bv,
            }
        )

    output_path.parent.mkdir(parents=True, exist_ok=True)
    with output_path.open("w", encoding="utf-8") as fh:
        json.dump(compressed, fh, separators=(",", ":"), ensure_ascii=False)

    size_bytes = os.path.getsize(output_path)
    size_mb = size_bytes / (1024.0 * 1024.0)
    print(f"Input rows:  {len(raw_rows)}")
    print(f"Dropped:     {dropped}")
    print(f"Total stars: {len(compressed)}")
    print(f"Output file: {output_path}")
    print(f"File size:   {size_mb:.3f} MB ({size_bytes} bytes)")


def main() -> None:
    input_path = Path(sys.argv[1]) if len(sys.argv) > 1 else INPUT_DEFAULT
    output_path = Path(sys.argv[2]) if len(sys.argv) > 2 else OUTPUT_DEFAULT
    compress_catalog(input_path, output_path)


if __name__ == "__main__":
    main()
