"""Parse the unordered module dependency names reported by modinfo."""
import re


def dependencies(raw):
    value = raw.strip()
    names = value.split(',') if value else []
    if any(not re.fullmatch(r'[a-zA-Z0-9_-]+', name) for name in names):
        raise ValueError(f'invalid module dependency list: {raw!r}')
    names = [name.replace('-', '_') for name in names]
    if len(set(names)) != len(names):
        raise ValueError(f'duplicate module dependency: {raw!r}')
    return frozenset(names)
