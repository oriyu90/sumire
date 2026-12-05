"""
Observability: bounded logging queue and root logger blocking.
"""

import logging
import queue
import threading
import time
from dataclasses import dataclass, field
from typing import Optional, Any


@dataclass
class BoundedQueue:
    max_items: int
    max_bytes: int
    _queue: queue.Queue = field(default_factory=queue.Queue, init=False)
    _bytes: int = field(default=0, init=False)
    _dropped: int = field(default=0, init=False)
    _lock: threading.Lock = field(default_factory=threading.Lock, init=False)

    def __post_init__(self) -> None:
        self._queue = queue.Queue(maxsize=self.max_items)

    def put(self, item: Any, item_bytes: int) -> bool:
        with self._lock:
            if self._queue.full() or self._bytes + item_bytes > self.max_bytes:
                self._dropped += 1
                return False
            self._queue.put(item)
            self._bytes += item_bytes
            return True

    def get(self, timeout: Optional[float] = None) -> Any:
        item = self._queue.get(timeout=timeout)
        with self._lock:
            self._bytes -= len(str(item).encode("utf-8"))
        return item

    def get_dropped(self) -> int:
        with self._lock:
            return self._dropped


class BoundedHandler(logging.Handler):
    def __init__(self, bounded_queue: BoundedQueue):
        super().__init__()
        self._bounded_queue = bounded_queue
        self.setLevel(logging.WARNING)

    def emit(self, record: logging.LogRecord) -> None:
        try:
            msg = self.format(record)
            item_bytes = len(msg.encode("utf-8"))
            self._bounded_queue.put(msg, item_bytes)
        except Exception:
            self.handleError(record)


def setup_observability(bounded_queue: BoundedQueue) -> None:
    root = logging.getLogger()
    root.setLevel(logging.WARNING)

    for handler in root.handlers[:]:
        root.removeHandler(handler)

    handler = BoundedHandler(bounded_queue)
    formatter = logging.Formatter("%(asctime)s %(levelname)s %(name)s %(message)s")
    handler.setFormatter(formatter)
    root.addHandler(handler)

    logging.getLogger("asyncio").setLevel(logging.WARNING)
    logging.getLogger("uvicorn").setLevel(logging.WARNING)
    logging.getLogger("uvicorn.access").disabled = True

    os.environ.setdefault("SUMIRE_USAGE", "off")


import os