#!/usr/bin/env python3
"""Write the Finder's record of the disk image's window: scripts/disk-image/DS_Store.

scripts/package.sh copies the record into every image as .DS_Store. When the
image is opened, the Finder reads it and shows the window: icon view with no
toolbar, sidebar, path bar or status bar, content 720 x 440 points, 160-point
icons with 14-point names under them, the background picture, and the app and
the Applications link either side of the picture's arrow.

    python3 scripts/make-disk-image-window.py

The record is written whole from the numbers below; making it needs neither
the Finder nor a screen. It holds only the layout. The picture is found by
the volume's name, Snow Globe, and its path inside the volume,
/.background/background.tiff; nothing in the record comes from the Mac that
writes it: no dates, no volume or disk identifiers, no file numbers. Run it
again only when the layout or the picture's file name changes; a release
does not need it.

The numbers agree with scripts/draw-disk-image-background.py, which draws
the picture under the icons. Places are in points from the top left of the
window's content (the part under the title bar). Requires only Python 3.
"""

import plistlib
import struct
from pathlib import Path

OUT = Path(__file__).resolve().parent / "disk-image" / "DS_Store"

VOLUME = "Snow Globe"                  # the image's volume name (package.sh)
PICTURE_FOLDER = ".background"
PICTURE = "background.tiff"

CONTENT_WIDTH, CONTENT_HEIGHT = 720, 440
TITLE_BAR = 32                         # the height of the Finder window's title bar
# Where the window stands. The Finder counts from the bottom left of the main
# screen: 848 puts the window's top 120 points below the top of a screen 1,440
# points high. Where that place lies above the top of the screen, as it does
# on a screen less than 1,320 points high, the Finder opens the window whole,
# its title bar just under the menu bar, at the same left edge and size.
WINDOW_LEFT, WINDOW_BOTTOM = 200, 848
ICON_SIZE, TEXT_SIZE = 160, 14
# The centers of the icons. The picture's folder is hidden, but someone who
# shows hidden files sees it; it is placed below the content, where it covers
# nothing.
PLACES = {
    PICTURE_FOLDER: (360, 700),
    "Applications": (530, 185),
    "Snow Globe.app": (190, 185),
}


# The background picture's alias: the Alias Manager's record, version 2.
# It names the volume and the picture's path, and leaves unknown everything the
# Finder would otherwise take from the Mac that made the window: the volume's
# and the file's creation dates are 0 and their file numbers 0xFFFFFFFF, so the
# picture is found by name and path in whichever image is opened.

UNKNOWN_ID = 0xFFFFFFFF


def pascal(text, size):
    """A Pascal string (length byte, then the text) in a field of `size` bytes."""
    raw = text.encode("mac_roman")
    return bytes([len(raw)]) + raw.ljust(size - 1, b"\0")


def unicode_name(text):
    """A name as the alias's tags hold it: its length in UTF-16 units, then UTF-16BE."""
    raw = text.encode("utf-16-be")
    return struct.pack(">H", len(raw) // 2) + raw


def alias():
    fixed = b"".join([
        pascal(VOLUME, 28),
        struct.pack(">I", 0),                      # the volume's creation date: unknown
        b"H+",                                     # the volume's file system: HFS+
        struct.pack(">H", 5),                      # the kind of disk: ejectable
        struct.pack(">I", UNKNOWN_ID),             # the picture's folder's file number
        pascal(PICTURE, 64),
        struct.pack(">I", UNKNOWN_ID),             # the picture's file number
        struct.pack(">I", 0),                      # the picture's creation date: unknown
        b"\0" * 8,                                 # file type and creator: none
        struct.pack(">hh", -1, -1),                # levels up from the file and down to it: unknown
        struct.pack(">I", 0),                      # volume attributes
        struct.pack(">H", 0),                      # the volume's file system number
        b"\0" * 10,                                # reserved
    ])
    tags = [
        (0, PICTURE_FOLDER.encode("mac_roman")),                                # the folder's name
        (2, f"{VOLUME}:{PICTURE_FOLDER}:{PICTURE}".encode("mac_roman")),        # the path, with colons
        (14, unicode_name(PICTURE)),                                            # the file's name
        (15, unicode_name(VOLUME)),                                             # the volume's name
        (18, f"/{PICTURE_FOLDER}/{PICTURE}".encode()),                          # the path inside the volume
        (19, f"/Volumes/{VOLUME}".encode()),                                    # where the volume is attached
    ]
    body = b""
    for tag, data in tags:
        body += struct.pack(">hH", tag, len(data)) + data + (b"\0" if len(data) % 2 else b"")
    body += struct.pack(">hH", -1, 0)              # the end of the tags
    header = struct.pack(">4sHHH", b"\0" * 4, 10 + len(fixed) + len(body), 2, 0)  # no application data, size, version 2, a file
    return header + fixed + body


# The records: for each item, a four-letter code and a value.

def window():
    return plistlib.dumps({
        "ContainerShowSidebar": False,
        "ShowSidebar": False,
        "ShowStatusBar": False,
        "ShowTabView": False,
        "ShowToolbar": False,
        "WindowBounds": "{{%d, %d}, {%d, %d}}" % (
            WINDOW_LEFT, WINDOW_BOTTOM, CONTENT_WIDTH, CONTENT_HEIGHT + TITLE_BAR),
    }, fmt=plistlib.FMT_BINARY, sort_keys=True)


def icon_view():
    return plistlib.dumps({
        "arrangeBy": "none",
        "backgroundColorBlue": 1.0,
        "backgroundColorGreen": 1.0,
        "backgroundColorRed": 1.0,
        "backgroundImageAlias": alias(),
        "backgroundType": 2,                       # a picture
        "gridOffsetX": 0.0,
        "gridOffsetY": 0.0,
        "gridSpacing": 100.0,
        "iconSize": float(ICON_SIZE),
        "labelOnBottom": True,
        "showIconPreview": True,
        "showItemInfo": False,
        "textSize": float(TEXT_SIZE),
        "viewOptionsVersion": 1,
    }, fmt=plistlib.FMT_BINARY, sort_keys=True)


def place(name):
    x, y = PLACES[name]
    # The last eight bytes are as the Finder writes them for an item it shows
    # and for a hidden one.
    return struct.pack(">II", x, y) + (b"\xff" * 8 if name.startswith(".") else b"\xff" * 6 + b"\0\0")


def records():
    found = [(".", "bwsp", "blob", window()),
             (".", "icvp", "blob", icon_view()),
             (".", "vSrn", "long", 1)]
    found += [(name, "Iloc", "blob", place(name)) for name in PLACES]
    # The Finder looks records up in the order of their names, case ignored,
    # then of their codes.
    return sorted(found, key=lambda r: (r[0].lower(), r[1]))


def encode(name, code, kind, value):
    raw = name.encode("utf-16-be")
    out = struct.pack(">I", len(raw) // 2) + raw + code.encode() + kind.encode()
    if kind == "blob":
        return out + struct.pack(">I", len(value)) + value
    return out + struct.pack(">I", value)


# The file: a buddy allocator holding three blocks, the bookkeeping block that
# lists the blocks and the free space, the header of the record tree, and the
# tree's one node, which holds every record. Offsets count from the fourth byte
# of the file. A block's address is its offset with the logarithm of its size
# in the low five bits.

SPACE = 1 << 31                                    # the allocator's whole space
ALLOCATOR_HEADER = (0x0, 0x20)
BOOKKEEPING = (0x2000, 0x800)
TREE_HEADER = (0x40, 0x20)
NODE = (0x1000, 0x1000)
BLOCKS = [BOOKKEEPING, TREE_HEADER, NODE]          # block numbers 0, 1 and 2


def address(block):
    offset, size = block
    return offset | (size.bit_length() - 1)


def free_blocks(offset=0, size=SPACE, used=(ALLOCATOR_HEADER, *BLOCKS)):
    """The free blocks of the space, as the buddy allocator keeps them: each
    block that holds nothing in use is free whole; one that does is split in
    two halves, down to the blocks in use."""
    if (offset, size) in used:
        return []
    if not any(offset <= start < offset + size for start, _ in used):
        return [(offset, size)]
    half = size // 2
    return free_blocks(offset, half, used) + free_blocks(offset + half, half, used)


def build():
    space = bytearray(BOOKKEEPING[0] + BOOKKEEPING[1])

    def put(block, data):
        offset, size = block
        assert len(data) <= size, (block, len(data))
        space[offset:offset + len(data)] = data

    entries = records()
    put(NODE, struct.pack(">II", 0, len(entries))  # 0: a leaf, with no child nodes
        + b"".join(encode(*entry) for entry in entries))
    put(TREE_HEADER, struct.pack(">5I", 2, 0, len(entries), 1, NODE[1]))  # root node, levels below it, records, nodes, node size

    bookkeeping = struct.pack(">II", len(BLOCKS), 0)
    addresses = [address(block) for block in BLOCKS]
    addresses += [0] * (-len(addresses) % 256)     # the address table is kept in steps of 256
    bookkeeping += struct.pack(">%dI" % len(addresses), *addresses)
    bookkeeping += struct.pack(">I", 1) + bytes([4]) + b"DSDB" + struct.pack(">I", 1)  # one tree, DSDB, at block 1
    free = free_blocks()
    for exponent in range(32):                     # a free list for each block size, 1 byte to 2 GB
        offsets = sorted(offset for offset, size in free if size == 1 << exponent)
        bookkeeping += struct.pack(">I%dI" % len(offsets), len(offsets), *offsets)
    put(BOOKKEEPING, bookkeeping)

    # The allocator's header: its name, where the bookkeeping block is (twice),
    # and sixteen bytes as the Finder writes them.
    put(ALLOCATOR_HEADER, b"Bud1" + struct.pack(">III", BOOKKEEPING[0], BOOKKEEPING[1], BOOKKEEPING[0])
        + struct.pack(">I", address(NODE)) + b"\0" * 12)
    return struct.pack(">I", 1) + bytes(space)


if __name__ == "__main__":
    OUT.write_bytes(build())
    print(f"Wrote {OUT}")
