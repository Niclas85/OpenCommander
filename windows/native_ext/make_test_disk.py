"""Make a uniquely named fixed VHD with one scratch Linux GPT partition. Never attach it."""
from datetime import datetime, timezone
from pathlib import Path
from struct import pack, pack_into
import gzip
import hashlib
import sys
import uuid
import zlib

SECTOR = 512
FIRST = 2048
LINUX = uuid.UUID('0fc63daf-8483-4772-8e79-3d69d8477de4')


def build(folder, fixture):
    image = gzip.decompress(fixture.read_bytes())
    if len(image) != 16 * 1024**2 or image[1080:1082] != b'\x53\xef':
        raise ValueError('Expected a 16 MiB synthetic ext image')
    sectors = 20 * 2048
    disk, part = uuid.uuid4(), uuid.uuid4()
    entries = bytearray(16384)
    pack_into('<16s16sQQQ72s', entries, 0, LINUX.bytes_le, part.bytes_le, FIRST,
              FIRST + len(image)//SECTOR - 1, 0, 'OC-QA'.encode('utf-16-le'))

    def header(primary, backup, table):
        data = bytearray(SECTOR)
        pack_into('<8sIIIIQQQQ16sQIII', data, 0, b'EFI PART', 65536, 92, 0, 0, primary, backup,
                  34, sectors-34, disk.bytes_le, table, 128, 128, zlib.crc32(entries))
        pack_into('<I', data, 16, zlib.crc32(data[:92]))
        return data

    mbr = bytearray(SECTOR)
    pack_into('<B3sB3sII', mbr, 446, 0, b'\0\2\0', 0xee, b'\xff'*3, 1, sectors-1)
    mbr[510:] = b'\x55\xaa'
    footer = bytearray(SECTOR)
    stamp = int(datetime.now(timezone.utc).timestamp()) - 946684800
    pack_into('>8sIIQI4sI4sQQHBBII16s', footer, 0, b'conectix', 2, 65536, (1<<64)-1,
              stamp, b'OCQA', 65536, b'Wi2k', sectors*SECTOR, sectors*SECTOR,
              sectors//(4*17), 4, 17, 2, 0, disk.bytes)
    pack_into('>I', footer, 64, ~sum(footer) & 0xffffffff)
    path = folder / f'OC-QA-{disk}.vhd'
    with path.open('xb') as f:
        f.write(mbr + header(1, sectors-1, 2) + entries)
        f.seek(FIRST * SECTOR)
        f.write(image)
        f.seek((sectors-33)*SECTOR)
        f.write(entries + header(sectors-1, 1, sectors-33) + footer)
    print(path, part, hashlib.sha256(path.read_bytes()).hexdigest())
    return path


if __name__ == '__main__':
    build(Path(sys.argv[1]), Path(sys.argv[2]))
