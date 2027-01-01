# SPDX-License-Identifier: GPL-3.0-or-later
"""Writes the .DS_Store that gives a disk image its window: size, icon positions, background.

  layout.py reserve FILE         a placeholder of the right size
  layout.py write IMAGE VOLUME APP   puts the layout for the volume with this name in place of it, in a raw image

Finder finds the background by an alias, which has the numbers and dates of the files in the image. They are only known
when the image is made, so the layout is put into the finished image. They are read from its catalog: macOS may show
other numbers when it is mounted. A .DS_Store is a small B-tree in blocks of a buddy allocator; this one has one leaf.
"""
import plistlib, struct, sys

LEAF, ROOT = 4096, 2048 # a leaf is one page, and Finder uses pages of 4096 bytes
SIZE = 4 + 2 * LEAF
WINDOW, ICON, TEXT = (300, 200, 680, 468), 112, 13
APP, APPLICATIONS = (170, 268), (510, 268)
BACKGROUND = ".background/background.tiff"


def placeholder():
    line = b"SDS Manager: the layout of this window comes here.\n"
    return (line * (SIZE // len(line) + 1))[:SIZE]


def find(image, parent, name):
    """The number and creation date of a file or folder in the HFS+ catalog of the image."""
    key = struct.pack(">IH", parent, len(name)) + name.encode("utf-16-be")
    found, at = set(), image.find(key)
    while at >= 0:
        kind, number, created = struct.unpack(">H6xII", image[at + len(key):at + len(key) + 16])
        if kind in (1, 2):
            found.add((number, created))
        at = image.find(key, at + 1)
    if len(found) != 1:
        sys.exit(f"error: {name} was not found in the image")
    return found.pop()


def show_icon(file, image, name):
    """Sets the flag of the root folder that says that the disk has an icon of its own, .VolumeIcon.icns."""
    key = struct.pack(">IH", 1, len(name)) + name.encode("utf-16-be")
    at = image.find(key)
    while at >= 0:
        record = at + len(key)
        if image[record:record + 2] == b"\0\1":
            file.seek(record + 56)
            file.write(struct.pack(">H", 0x0400))
        at = image.find(key, at + 1)


def alias(image, name):
    """An alias record, version 2."""
    folder_name, file_name = BACKGROUND.split("/")
    _, volume_date = find(image, 1, name)
    folder, _ = find(image, 2, folder_name)
    file, file_date = find(image, folder, file_name)
    text = lambda t: struct.pack(">h", len(t)) + t.encode("utf-16-be")
    record = struct.pack(">h28pI2shI64pII4s4shhI2s10s", 0, name.encode("ascii"), volume_date, b"H+", 5, folder, file_name.encode("ascii"),
                         file, file_date, b"\0" * 4, b"\0" * 4, -1, -1, 0xD02, b"\0" * 2, b"\0" * 10)
    tags = [(0, folder_name.encode()), (1, struct.pack(">I", folder)), (14, text(file_name)), (15, text(name)), (18, b"/" + BACKGROUND.encode()), (19, f"/Volumes/{name}".encode())]
    for tag, data in tags:
        record += struct.pack(">hh", tag, len(data)) + data + b"\0" * (len(data) % 2)
    record += struct.pack(">hh", -1, 0)
    return struct.pack(">4shh", b"\0" * 4, len(record) + 8, 2) + record


def free_lists(used):
    """The free blocks by size, for the space of 2 GB that the allocator has."""
    lists = [[] for _ in range(32)]
    def visit(start, bits):
        inside = [u for u in used if u[0] < start + (1 << bits) and u[0] + u[1] > start]
        if not inside:
            lists[bits].append(start)
        elif (start, 1 << bits) not in inside:
            visit(start, bits - 1)
            visit(start + (1 << bits - 1), bits - 1)
    visit(0, 31)
    return lists


def store(records):
    leaf = struct.pack(">II", 0, len(records))
    for name, code, kind, value in sorted(records, key=lambda r: (r[0].lower(), r[1])):
        leaf += struct.pack(">I", len(name)) + name.encode("utf-16-be") + code + kind
        leaf += struct.pack(">I", len(value)) + value if kind == b"blob" else value
    if len(leaf) > LEAF:
        sys.exit("error: the layout is too large")
    # Blocks: the list of blocks, the head of the tree, its leaf.
    blocks = [(ROOT, 2048), (32, 32), (LEAF, LEAF)]
    root = struct.pack(">II", len(blocks), 0) + b"".join(struct.pack(">I", start | size.bit_length() - 1) for start, size in blocks).ljust(1024, b"\0")
    root += struct.pack(">IB4sI", 1, 4, b"DSDB", 1)
    for starts in free_lists([(0, 32)] + blocks):
        root += struct.pack(f">I{len(starts)}I", len(starts), *starts)
    data = bytearray(SIZE)
    def put(at, part): data[4 + at:4 + at + len(part)] = part
    data[:4] = struct.pack(">I", 1)
    put(0, struct.pack(">4sIII", b"Bud1", ROOT, 2048, ROOT))
    put(32, struct.pack(">IIIII", 2, 0, len(records), 1, 0x1000))
    put(ROOT, root)
    put(LEAF, leaf)
    return bytes(data)


def layout(image, name, app):
    blob = lambda value: plistlib.dumps(value, fmt=plistlib.FMT_BINARY)
    x, y, width, height = WINDOW
    window = dict(WindowBounds=f"{{{{{x}, {y}}}, {{{width}, {height}}}}}", ShowToolbar=False, ShowStatusBar=False, ShowPathbar=False, ShowTabView=False, ShowSidebar=True, ContainerShowSidebar=True, SidebarWidth=0)
    icons = dict(viewOptionsVersion=1, backgroundType=2, backgroundImageAlias=alias(image, name), backgroundColorRed=1.0, backgroundColorGreen=1.0, backgroundColorBlue=1.0, gridOffsetX=0.0, gridOffsetY=0.0,
                 gridSpacing=100.0, arrangeBy="none", showIconPreview=True, showItemInfo=False, labelOnBottom=True, textSize=float(TEXT), iconSize=float(ICON), scrollPositionX=0.0, scrollPositionY=0.0)
    records = [(".", b"bwsp", b"blob", blob(window)), (".", b"icvp", b"blob", blob(icons)), (".", b"vSrn", b"long", struct.pack(">I", 1))]
    for item, (left, top) in {"Applications": APPLICATIONS, app: APP}.items():
        records.append((item, b"Iloc", b"blob", struct.pack(">IIII", left, top, 0xFFFFFF00, 0)))
    return store(records)


if sys.argv[1] == "reserve":
    with open(sys.argv[2], "wb") as f:
        f.write(placeholder())
else:
    with open(sys.argv[2], "r+b") as f:
        image = f.read()
        data = layout(image, sys.argv[3], sys.argv[4])
        if image.count(placeholder()) != 1:
            sys.exit("error: the place for the layout was not found")
        f.seek(image.index(placeholder()))
        f.write(data)
        show_icon(f, image, sys.argv[3])
