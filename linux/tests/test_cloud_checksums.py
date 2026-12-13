import pytest

from opencommander import cloud_checksums


# Repeated bytes 0..250, independently checked with rclone 1.75.2 hashsum.
@pytest.mark.parametrize('algorithm,size,expected', [
    ('quickxor', 0, '0000000000000000000000000000000000000000'),
    ('quickxor', 159, 'ffe1062e59d08b4755b393849275a1127cf9221d'),
    ('quickxor', 160, 'ffe1062e59d08b4755b39384ad75a1127cf9c20e'),
    ('quickxor', 161, '5fe1062e59d08b4755b39384ac75a1127cf9c20e'),
    ('quickxor', 1048589, 'c9d50597b54edb34cbea33328bd0b12666ac566e'),
    ('dropbox', 0, 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855'),
    ('dropbox', 4194304, 'b9654428408015906b44a00935b70af33830aa344b780b0eabd535a133150d04'),
    ('dropbox', 4194341, '3afc7fc0a8ed83c0968e9f40f33489a0cfaee2858752aca1bbc84785eba7c38a'),
])
def test_provider_digest_matches_rclone_across_stream_boundaries(algorithm, size, expected):
    payload = (bytes(range(251)) * (size // 251 + 1))[:size]
    for chunk_size in (size or 1, 917):
        digest = cloud_checksums.new_digest(algorithm)
        for offset in range(0, size, chunk_size):
            digest.update(payload[offset:offset + chunk_size])
            if offset == 0:
                # Querying an intermediate hash must leave streaming state intact.
                assert len(digest.hexdigest()) == len(expected)
        digest.update(b'')
        assert digest.hexdigest() == expected


@pytest.mark.parametrize('name,algorithm,length', [
    ('SHA-256', 'sha256', 64), ('SHA-1', 'sha1', 40), ('MD5', 'md5', 32),
    ('DropboxHash', 'dropbox', 64), ('QuickXorHash', 'quickxor', 40),
])
def test_provider_checksum_handles_rclone_listing_fields(name, algorithm, length):
    hashes = {name: 'A' * length}
    stamp = ('configuration', 'object', False, 1, '', hashes, '')
    assert cloud_checksums.provider_checksum(stamp) == (algorithm, 'a' * length)
    hashes[name] = 'x' * length
    assert cloud_checksums.provider_checksum(stamp) == (None, None)
