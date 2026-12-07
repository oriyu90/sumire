"""Test the local snapshot format without loading model weights."""
import os
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from sumire.runtime.prompt_cache import PromptCache

try:
    import mlx.core as mx
except ImportError:
    mx = None


class ArraysCache:
    def __init__(self):
        self.state = [None] * 4


class QSAKVCache:
    def __init__(self):
        self.state = (None,) * 4


def make_cache():
    return [ArraysCache(), QSAKVCache()]


@unittest.skipIf(mx is None, "MLX is required for cache I/O")
class TestPromptCache(unittest.TestCase):
    def fixture(self):
        r, kv = make_cache()
        r.state = [mx.array([7]), None, mx.array([9, 5]), mx.array([1, 2, 3])]
        kv.state = (mx.ones((1, 1, 128, 2)), mx.zeros((1, 1, 128, 2)), None, None)
        return [r, kv]

    def test_hot_snapshot_isolation_and_eviction(self):
        cache = PromptCache(make_cache, "rev1", hot_bytes=4096, hot_entries=1)
        ids = list(range(141))
        state = self.fixture()
        cache.store(ids, 128, 128, state)
        state[0].state[0][0] = 44
        end, reused = cache.lookup(ids, 128)
        self.assertEqual(end, 128)
        self.assertEqual(reused[0].state[0].item(), 7)
        reused[0].state[0][0] = 22
        self.assertEqual(cache.lookup(ids, 128)[1][0].state[0].item(), 7)
        self.assertEqual(cache.lookup(ids, 512), (0, None))
        cache.store([77] * 141, 128, 128, state)
        self.assertEqual(cache.lookup(ids, 128), (0, None))

    def test_invalid_hot_snapshot_is_a_miss(self):
        cache = PromptCache(make_cache, "rev1", hot_bytes=4096, hot_entries=1)
        ids = list(range(141))
        state = self.fixture()
        state[1].state = (None, *state[1].state[1:])
        cache.store(ids, 128, 128, state)
        self.assertEqual(cache.lookup(ids, 128), (0, None))
        self.assertEqual(cache.hot_hits, 0)
        self.assertEqual(cache._hot_size, 0)

    def test_ssd_entry_limit_evicts_lru_and_replacing_does_not_evict(self):
        with TemporaryDirectory() as parent:
            directory = Path(parent) / "snapshots"
            config = dict(directory=directory, disk_bytes=1 << 20)
            cache = PromptCache(make_cache, "rev", disk_entries=2, **config)
            a, b, c = ([number] * 141 for number in (11, 22, 33))
            for ids in (a, b):
                cache.store(ids, 128, 128, self.fixture())
                key = next(cache._keys(ids, 128))[1]
                os.utime(directory / (key + ".safetensors"), (ids[0], ids[0]))
            self.assertEqual(cache.lookup(a, 128)[0], 128)  # A was just used; evict B.
            cache.store(c, 128, 128, self.fixture())
            self.assertEqual(cache.lookup(b, 128), (0, None))
            self.assertEqual(cache.lookup(a, 128)[0], 128)
            cache.store(c, 128, 128, self.fixture())
            self.assertEqual(cache.lookup(a, 128)[0], 128)
            self.assertEqual(len(list(directory.glob("*.safetensors"))), 2)
            # Reducing the cap applies when the cache is initialized again.
            PromptCache(make_cache, "rev", disk_entries=1, **config)
            self.assertEqual(len(list(directory.glob("*.safetensors"))), 1)

    def test_ssd_roundtrip_revision_scope_and_inactive(self):
        with TemporaryDirectory() as parent:
            path = Path(parent) / "app-cache"
            initial = PromptCache(make_cache, "rev1", directory=path, disk_bytes=1 << 20)
            ids = list(range(141))
            initial.store(ids, 128, 128, self.fixture())
            files = list(path.iterdir())
            self.assertEqual(len(files), 1)
            self.assertEqual(files[0].stat().st_mode & 0o077, 0)
            reopened = PromptCache(make_cache, "rev1", directory=path, disk_bytes=1 << 20)
            end, layers = reopened.lookup(ids, 128)
            self.assertEqual(end, 128)
            self.assertEqual(reopened.ssd_hits, 1)
            self.assertEqual(layers[0].state[3].tolist(), [1, 2, 3])
            self.assertEqual(layers[1].state[0].shape, (1, 1, 128, 2))
            other_revision = PromptCache(make_cache, "rev2", directory=path, disk_bytes=1 << 20)
            self.assertEqual(other_revision.lookup(ids, 128), (0, None))
            disabled = PromptCache(make_cache, "rev1", directory=path, disk_bytes=0)
            self.assertEqual(disabled.lookup(ids, 128), (0, None))
            self.assertTrue(files[0].exists())
            files[0].write_bytes(b"broken test cache")
            self.assertEqual(reopened.lookup(ids, 128), (0, None))
