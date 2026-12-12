#!/usr/bin/env python3
"""Set a managed Windows executable's PE subsystem to GUI (no console)."""

import struct
import sys
from pathlib import Path


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit("usage: set_pe_subsystem.py <exe>")

    executable = Path(sys.argv[1])
    data = bytearray(executable.read_bytes())
    if len(data) < 0x40 or data[:2] != b"MZ":
        raise SystemExit(f"Not a PE executable: {executable}")

    pe_offset = struct.unpack_from("<I", data, 0x3C)[0]
    if pe_offset + 24 > len(data) or data[pe_offset : pe_offset + 4] != b"PE\0\0":
        raise SystemExit(f"Invalid PE header: {executable}")

    optional_header = pe_offset + 24
    magic = struct.unpack_from("<H", data, optional_header)[0]
    if magic == 0x10B:  # PE32
        data_directories = optional_header + 96
    elif magic == 0x20B:  # PE32+
        data_directories = optional_header + 112
    else:
        raise SystemExit(f"Unsupported PE optional-header type: {magic:#x}")

    # Verify this is a managed .NET executable before changing its subsystem.
    clr_directory = data_directories + 14 * 8
    clr_rva, clr_size = struct.unpack_from("<II", data, clr_directory)
    if clr_rva == 0 or clr_size == 0:
        raise SystemExit(f"Expected a managed .NET executable: {executable}")

    subsystem_offset = optional_header + 68
    current = struct.unpack_from("<H", data, subsystem_offset)[0]
    if current not in (2, 3):
        raise SystemExit(f"Unsupported PE subsystem: {current}")

    struct.pack_into("<H", data, subsystem_offset, 2)  # IMAGE_SUBSYSTEM_WINDOWS_GUI
    executable.write_bytes(data)


if __name__ == "__main__":
    main()
