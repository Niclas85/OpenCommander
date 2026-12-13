"""Decode rclone checksums and compute them incrementally over file bytes."""
import hashlib
import re


HEX_LENGTHS = {'sha256': 64, 'dropbox': 64, 'sha1': 40, 'md5': 32, 'quickxor': 40}
ALIASES = {'dropboxhash': 'dropbox', 'quickxorhash': 'quickxor'}


def checksum_value(hashes, algorithm):
    if not isinstance(hashes, dict):
        return None
    for name, value in hashes.items():
        if isinstance(name, str) and isinstance(value, str):
            name = name.lower().replace('-', '')
            if (ALIASES.get(name, name) == algorithm and len(value) == HEX_LENGTHS[algorithm] and
                    re.fullmatch('[0-9a-fA-F]+', value)):
                return value.lower()
    return None


def provider_checksum(stamp):
    for algorithm in HEX_LENGTHS:
        if expected := checksum_value(stamp[5], algorithm):
            return algorithm, expected
    return None, None


def new_digest(algorithm):
    if algorithm == 'quickxor':
        return QuickXorHash()
    if algorithm == 'dropbox':
        return DropboxHash()
    return hashlib.new(algorithm, usedforsecurity=(algorithm == 'sha256'))


class DropboxHash:
    BLOCK_SIZE = 4 * 1024 * 1024

    def __init__(self):
        self.blocks = hashlib.sha256()
        self.block = hashlib.sha256()
        self.used = 0

    def update(self, data):
        pending = memoryview(data)
        while pending:
            amount = min(len(pending), self.BLOCK_SIZE - self.used)
            self.block.update(pending[:amount])
            self.used += amount
            pending = pending[amount:]
            if self.used == self.BLOCK_SIZE:
                self.blocks.update(self.block.digest())
                self.block = hashlib.sha256()
                self.used = 0

    def hexdigest(self):
        result = self.blocks.copy()
        if self.used:
            result.update(self.block.digest())
        return result.hexdigest()


class QuickXorHash:
    WIDTH_BITS = 160
    SHIFT = 11
    CYCLE_BYTES = WIDTH_BITS
    CYCLE_BITS = 8 * CYCLE_BYTES

    def __init__(self):
        self.length = 0
        self.folded = 0

    def update(self, data):
        if not data:
            return
        # Every byte 160 positions later uses the same hash rotation. Fold the
        # input into those 160 lanes using integer XOR, processing whole chunks
        # without a Python loop over the bytes of a large file.
        cycles = (len(data) + self.CYCLE_BYTES - 1) // self.CYCLE_BYTES
        bits = self.CYCLE_BITS * (1 << (cycles - 1).bit_length())
        lanes = int.from_bytes(data, 'little')
        while bits > self.CYCLE_BITS:
            bits //= 2
            mask = (1 << bits) - 1
            lanes = (lanes & mask) ^ (lanes >> bits)
        lanes <<= 8 * (self.length % self.CYCLE_BYTES)
        self.folded ^= (lanes & ((1 << self.CYCLE_BITS) - 1)) ^ (lanes >> self.CYCLE_BITS)
        self.length += len(data)

    def hexdigest(self):
        mask = (1 << self.WIDTH_BITS) - 1
        value = 0
        for position, byte in enumerate(self.folded.to_bytes(self.CYCLE_BYTES, 'little')):
            shifted = byte << (position * self.SHIFT % self.WIDTH_BITS)
            value ^= (shifted & mask) ^ (shifted >> self.WIDTH_BITS)
        value ^= (self.length & ((1 << 64) - 1)) << (self.WIDTH_BITS - 64)
        return value.to_bytes(self.WIDTH_BITS // 8, 'little').hex()
