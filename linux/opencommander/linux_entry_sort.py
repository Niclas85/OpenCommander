"""Sort keys for the Linux file list's name column."""


def name_sort_keys(entries):
    """Build the current case-folded QString sort key for each source row."""
    # Qt compares UTF-16 code units for case-sensitive, non-locale-aware
    # string sorting. Big-endian bytes keep that ordering, including across
    # the BMP boundary. Equal folded names intentionally have equal keys.
    return tuple(entry.name.casefold().encode('utf-16-be', errors='surrogatepass')
                 for entry in entries)
