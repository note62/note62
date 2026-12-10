#!/usr/bin/env python3
"""Vygeneruje malé binární přílohy do Fixtures/SampleVault (PNG, PDF, ZIP; SVG je psané ručně).

Spuštění: python3 Fixtures/make-sample-attachments.py
Výstup je deterministický (pevné časy v ZIP, žádná náhoda), takže opakované spuštění nic nezmění.
"""
import struct
import zipfile
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parent / "SampleVault"


def png(path: Path, w: int, h: int, color, stripe) -> None:
    rows = b""
    for y in range(h):
        rows += b"\x00"
        for x in range(w):
            rows += bytes(stripe if (x // 4 + y // 4) % 2 == 0 else color)

    def chunk(kind: bytes, data: bytes) -> bytes:
        body = kind + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)

    data = b"\x89PNG\r\n\x1a\n"
    data += chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
    data += chunk(b"IDAT", zlib.compress(rows, 9))
    data += chunk(b"IEND", b"")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)


def pdf(path: Path, text: str) -> None:
    stream = f"BT /F1 18 Tf 24 100 Td ({text}) Tj ET"
    objs = [
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 144] /Contents 4 0 R "
        "/Resources << /Font << /F1 5 0 R >> >> >>",
        f"<< /Length {len(stream)} >>\nstream\n{stream}\nendstream",
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
    ]
    out = b"%PDF-1.4\n"
    offsets = []
    for i, body in enumerate(objs, 1):
        offsets.append(len(out))
        out += f"{i} 0 obj\n{body}\nendobj\n".encode("latin-1")
    xref = len(out)
    out += f"xref\n0 {len(objs) + 1}\n0000000000 65535 f \n".encode()
    for off in offsets:
        out += f"{off:010d} 00000 n \n".encode()
    out += f"trailer\n<< /Size {len(objs) + 1} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode()
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(out)


def zip_file(path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as z:
        info = zipfile.ZipInfo("podklady.txt", date_time=(2026, 9, 1, 12, 0, 0))
        z.writestr(info, "Ukázkový obsah archivu.\n")


png(ROOT / "attachments/Kolo schema-2026-12-10-1530.png", 32, 24, (59, 130, 246), (219, 234, 254))
png(ROOT / "attachments/Kolo schema-2026-12-10-1530-2.png", 32, 24, (16, 185, 129), (209, 250, 229))
png(ROOT / "attachments/Pohled zepředu-2026-12-02-0815.png", 24, 24, (245, 158, 11), (254, 243, 199))
png(ROOT / "attachments/Nepouzita-2026-10-01-0800.png", 16, 16, (239, 68, 68), (254, 226, 226))
png(ROOT / "Projects/Kolo/attachments/Retez-2026-11-15-1700.png", 32, 16, (107, 114, 128), (229, 231, 235))
png(ROOT / "format/attachments/Rám-2026-11-02-1000.png", 16, 32, (139, 92, 246), (237, 233, 254))
pdf(ROOT / "attachments/Faktura-2026-11-30-1200.pdf", "Faktura 2026-11-30")
zip_file(ROOT / "attachments/Archiv-2026-09-01-1200.zip")
