"""Sort keys for the Linux file list."""

from pathlib import Path


def sort_text(value):
    # QString compares UTF-16 code units. Big-endian bytes preserve that
    # ordering, including across the BMP boundary and for undecodable names.
    return value.encode('utf-16-be', errors='surrogatepass')


def entry_sort_key(entry, column, descending):
    if column == 0:
        value = sort_text(entry.name.casefold())
    elif column == 1:
        value = entry.size
    elif column == 2:
        value = sort_text('0' if entry.directory else Path(entry.name).suffix)
    else:
        value = entry.modified
    # Sort folders first in both directions while keeping equal keys stable.
    return (entry.directory if descending else not entry.directory), value
