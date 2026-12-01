#!/usr/bin/env python3
"""Exact parent/candidate inventories for a full kernel closure."""
import re


def require(ok, message):
    if not ok:
        raise ValueError(message)


def digest(value):
    return isinstance(value, str) and re.fullmatch(r'[0-9a-f]{64}', value) is not None


def inventories(closure):
    parent, candidate = {}, {}
    for row in closure['modules'].values():
        name = row['filename']
        require(re.fullmatch(r'[a-zA-Z0-9_-]+[.]ko', name) and name not in candidate,
                'invalid or duplicate module filename')
        before, after = row['parent_sha256'], row['sha256']
        require((before is None or digest(before)) and digest(after), 'module digest')
        if before is not None:
            parent[name] = before
        candidate[name] = after
    require(parent and len(candidate) == closure['module_count'], 'incomplete closure')
    return parent, candidate


def pins(closure):
    parent, candidate = inventories(closure)
    return {name: [parent.get(name), after] for name, after in candidate.items()}


def verify(closure, parent, candidate):
    old, new = inventories(closure)
    require(old == parent and new == candidate, 'module closure digest mismatch')


def selftest():
    from copy import deepcopy
    a, b = 'a'*64, 'b'*64
    closure = dict(module_count=2, modules={
        'old': dict(filename='old.ko', parent_sha256=a, sha256=b),
        'new': dict(filename='new.ko', parent_sha256=None, sha256=a)})
    old, new = inventories(closure)
    assert old == {'old.ko':a} and new == {'old.ko':b,'new.ko':a}
    verify(closure, old, new)
    for wrong in ({}, {'old.ko':b}, {**old, 'new.ko':a}):
        try: verify(closure, wrong, new)
        except ValueError: pass
        else: raise AssertionError('accepted wrong parent')
    for key, value in (('filename','old.ko'),('filename','../new.ko'),('parent_sha256',''),('sha256',None)):
        bad=deepcopy(closure)
        bad['modules']['new'][key]=value
        try: inventories(bad)
        except ValueError: pass
        else: raise AssertionError('accepted invalid closure')
    print('KERNEL_MODULE_INVENTORY_SELFTEST_PASS')


if __name__ == '__main__':
    selftest()
