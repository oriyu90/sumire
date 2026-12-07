"""Bounded Qwen4 text prefill snapshots, owned by the inference thread.

Only pristine single-row prefill state is saved, not a live generation or an
MTP transaction. The checkpoint format is private and versioned: a digest
binds the model revision, prefix tokens and prefill policy. No pickle, remote
state, or dynamic cache class loading is used.
"""
from collections import OrderedDict
import hashlib
import os
from pathlib import Path
import re
import struct
import tempfile


_FILE = re.compile(r"[0-9a-f]{64}\.safetensors\Z")
_GRANULARITY = 128


class PromptCache:
    def __init__(self, make_cache, namespace, *, hot_bytes=0, hot_entries=0,
                 directory: Path | None = None, disk_bytes=0, disk_entries=0):
        self.make_cache = make_cache
        self.namespace = namespace.encode()
        self.hot_bytes = hot_bytes
        self.hot_entries = hot_entries
        self.directory = directory if disk_bytes > 0 else None
        self.disk_bytes = disk_bytes
        self.disk_entries = disk_entries
        self._hot = OrderedDict()
        self._hot_size = 0
        self.hot_hits = 0
        self.ssd_hits = 0
        if self.directory is not None:
            self.directory.mkdir(mode=0o700, parents=True, exist_ok=True)
            if self.directory.is_symlink() or self.directory.stat().st_mode & 0o077:
                raise OSError("Qwen4 prompt cache directory is not private")
            self._trim_disk()

    def longest_boundary(self, ids):
        return (len(ids) - 1) // _GRANULARITY * _GRANULARITY

    def _keys(self, ids, prefill_size):
        digest = hashlib.sha256(b"sumire-qwen4-prefill-v1\0" + self.namespace + struct.pack(">I", prefill_size))
        for end in range(_GRANULARITY, len(ids), _GRANULARITY):
            digest.update(struct.pack(f">{_GRANULARITY}I", *ids[end - _GRANULARITY:end]))
            yield end, digest.hexdigest()

    def lookup(self, ids, prefill_size):
        if not self._hot and self.directory is None:
            return 0, None
        for end, key in reversed(list(self._keys(ids, prefill_size))):
            if key in self._hot:
                try:
                    caches = self._restore(self._hot[key][0], end)
                except (ValueError, TypeError, KeyError, RuntimeError):
                    self._hot_size -= self._hot.pop(key)[1]
                else:
                    self._hot.move_to_end(key)
                    self.hot_hits += 1
                    return end, caches
            if self.directory is not None:
                path = self.directory / (key + ".safetensors")
                try:
                    states = self._read(path, key)
                    if states is not None:
                        caches = self._restore(states, end)
                        self._remember(key, states)
                        os.utime(path, None)
                        self.ssd_hits += 1
                        return end, caches
                except (OSError, ValueError, TypeError, KeyError, RuntimeError):
                    # Missing or unreadable cache is never treated as model data.
                    continue
        return 0, None

    def store(self, ids, prefill_size, end, caches):
        import mlx.core as mx

        # Exact stock Qwen4 cache leaves only. Recurrent PLE history lives in
        # ArraysCache slots 2/3; QSA's indexer arrays travel with its K/V.
        if any(type(c).__name__ not in {"ArraysCache", "QSAKVCache"} for c in caches):
            return
        key = next((key for pos, key in self._keys(ids, prefill_size) if pos == end), None)
        if key is None:
            return
        states = tuple(tuple(None if x is None else mx.array(x) for x in c.state) for c in caches)
        self._remember(key, states)
        if self.directory is not None and self._bytes(states) <= self.disk_bytes:
            try:
                self._write(key, states)
            except (OSError, ValueError, RuntimeError):
                # Disk space or permissions may change while the app is open.
                pass

    @staticmethod
    def _bytes(states):
        return sum(x.nbytes for row in states for x in row if x is not None)

    def _remember(self, key, states):
        if self.hot_bytes <= 0 or self.hot_entries <= 0:
            return
        size = self._bytes(states)
        if size <= 0 or size > self.hot_bytes:
            return
        if key in self._hot:
            self._hot_size -= self._hot.pop(key)[1]
        self._hot[key] = (states, size)
        self._hot_size += size
        while self._hot_size > self.hot_bytes or len(self._hot) > self.hot_entries:
            self._hot_size -= self._hot.popitem(last=False)[1][1]

    def _restore(self, states, end):
        import mlx.core as mx

        caches = self.make_cache()
        if len(caches) != len(states):
            raise ValueError("Bad cache layer count")
        for cache, row in zip(caches, states):
            name = type(cache).__name__
            if name not in {"ArraysCache", "QSAKVCache"} or len(row) != len(cache.state):
                raise ValueError("Bad cache type or arity")
            copies = [None if a is None else mx.array(a) for a in row]
            if name == "QSAKVCache":
                if copies[0] is None or copies[0].ndim != 4 or copies[0].shape[2] != end:
                    raise ValueError("Bad cache offset")
                cache.state = tuple(copies)
            else:
                cache.state = copies
        return caches

    def _files(self):
        for item in self.directory.iterdir():
            if _FILE.fullmatch(item.name) and not item.is_symlink() and item.is_file():
                try:
                    yield item, item.stat()
                except FileNotFoundError:
                    continue

    def _trim_disk(self, reserve=0, replacing=None):
        # Count a replaced snapshot just once. The temporary write is not a
        # cache entry and never participates in the eviction ordering.
        files = sorted(((path, stat) for path, stat in self._files() if path != replacing),
                       key=lambda pair: (pair[1].st_mtime_ns, pair[0].name))
        used = sum(stat.st_size for _, stat in files)
        count = len(files) + (replacing is not None)
        for file, stat in files:
            if used + reserve <= self.disk_bytes and (not self.disk_entries or count <= self.disk_entries):
                break
            file.unlink(missing_ok=True)
            used -= stat.st_size
            count -= 1

    def _write(self, key, states):
        import mlx.core as mx

        target = self.directory / (key + ".safetensors")
        arrays = {f"{i}:{j}": a for i, row in enumerate(states) for j, a in enumerate(row) if a is not None}
        # Safetensors header overhead is small but must be included in the cap.
        estimate = self._bytes(states) + 1024 * (len(arrays) + 1)
        if estimate > self.disk_bytes or not arrays:
            return
        # Reserve bytes before writing; enforce the entry limit only once
        # serialization succeeds so a failed save cannot evict by count.
        self._trim_disk(estimate)
        fd, path = tempfile.mkstemp(dir=self.directory, prefix=".tmp-", suffix=".safetensors")
        os.close(fd)
        try:
            mx.save_safetensors(path, arrays, {"digest": key, "arity": ",".join(str(len(row)) for row in states)})
            size = os.stat(path).st_size
            if size <= self.disk_bytes:
                self._trim_disk(size, replacing=target)
                os.replace(path, target)
        finally:
            Path(path).unlink(missing_ok=True)

    def _read(self, path, key):
        import mlx.core as mx

        if path.is_symlink() or not path.is_file() or path.stat().st_size > self.disk_bytes:
            return None
        arrays, meta = mx.load(str(path), return_metadata=True)
        lengths = tuple(map(int, meta["arity"].split(",")))
        if meta.get("digest") != key or not lengths or len(lengths) > 128 or any(n not in (2, 4) for n in lengths):
            return None
        return tuple(tuple(arrays.get(f"{i}:{j}") for j in range(n)) for i, n in enumerate(lengths))
