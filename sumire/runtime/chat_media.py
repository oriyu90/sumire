"""Bounded, in-memory image and short-video input for the chat route."""
from __future__ import annotations

import base64
import binascii
from dataclasses import dataclass
from io import BytesIO
import math
import re

MAX_MEDIA_PARTS = 8
MAX_MEDIA_BYTES = 12 * 1024 * 1024
MAX_IMAGE_PIXELS = 12 * 1024 * 1024
MAX_VIDEO_PIXELS = 1920 * 1080
MAX_VIDEO_SECONDS = 30
MAX_VIDEO_FRAMES = 900
MAX_SAMPLED_FRAMES = 8
MAX_VISION_TOKENS = 4096
_IMAGE_FORMAT = {"image/png": "PNG", "image/jpeg": "JPEG", "image/webp": "WEBP"}
_MEDIA_URL = re.compile(r"data:(image/(?:png|jpeg|webp)|video/mp4);base64,([A-Za-z0-9+/]+={0,2})\Z")


class MediaInputError(ValueError):
    """A fixed, safe-to-return error message for invalid media."""


@dataclass(frozen=True)
class Media:
    mime: str
    encoded: str

    def data(self) -> bytes:
        try:
            return base64.b64decode(self.encoded, validate=True)
        except (ValueError, binascii.Error):
            raise MediaInputError("Invalid media data URL") from None


class ContentDecoder:
    """Validate all parts before admission, but only expand them on the owner thread."""

    def __init__(self):
        self.count = 0
        self.encoded_bytes = 0

    def __call__(self, content, role="user"):
        if isinstance(content, str):
            return content
        if not isinstance(content, list):
            raise MediaInputError("Expected text or an ordered list of content parts")
        parts = []
        has_media = False
        for part in content:
            if not isinstance(part, dict):
                raise MediaInputError("Invalid content part")
            kind = part.get("type")
            if kind in ("text", "input_text", "output_text") and isinstance(part.get("text"), str):
                parts.append(part["text"])
                continue
            if kind not in ("image_url", "video_url") or role != "user":
                raise MediaInputError("Only user turns can contain image_url or video_url parts")
            value = part.get(kind)
            url = value.get("url") if isinstance(value, dict) else None
            tagged = self.parse_url(url, kind)
            has_media = True
            parts.append(tagged)
        return tuple(parts) if has_media else "".join(parts)

    def parse_url(self, url, kind):
        if not isinstance(url, str) or len(url) > (MAX_MEDIA_BYTES * 4 // 3) + 64:
            raise MediaInputError("Expected a bounded base64 media data URL")
        match = _MEDIA_URL.fullmatch(url)
        if match is None or not match[1].startswith(kind.split("_")[0] + "/"):
            raise MediaInputError("Use a base64 data URL with PNG, JPEG, WebP or MP4; paths and remote URLs are not supported")
        data = match[2]
        if len(data) % 4:
            raise MediaInputError("Invalid media data URL")
        self.count += 1
        self.encoded_bytes += len(data) // 4 * 3 - (len(data) - len(data.rstrip("=")))
        if self.count > MAX_MEDIA_PARTS or self.encoded_bytes > MAX_MEDIA_BYTES:
            raise MediaInputError("Too many media parts or media bytes")
        return Media(match[1], data)


def _load_image(media):
    from PIL import Image, ImageOps

    try:
        with Image.open(BytesIO(media.data()), formats=[_IMAGE_FORMAT[media.mime]]) as im:
            if im.width * im.height > MAX_IMAGE_PIXELS or getattr(im, "n_frames", 1) != 1:
                raise MediaInputError("Image is too large or animated")
            with ImageOps.exif_transpose(im) as upright:
                return upright.convert("RGB")
    except (OSError, Image.DecompressionBombError, SyntaxError):
        raise MediaInputError("Invalid image") from None


def _video_frames(media):
    import av
    from PIL import Image

    data = media.data()
    # Require a self-contained MP4 container, not a playlist or a reference URL.
    if len(data) < 24 or data[4:8] != b"ftyp":
        raise MediaInputError("Invalid MP4 video")
    try:
        with av.open(BytesIO(data), format="mp4", mode="r", options={
            "enable_drefs": "0", "use_absolute_path": "0", "protocol_whitelist": "pipe",
        }) as container:
            if len(container.streams.video) != 1:
                raise MediaInputError("Expected one video track")
            stream = container.streams.video[0]
            codec = stream.codec_context
            duration = stream.duration * stream.time_base if stream.duration is not None and stream.time_base else (
                container.duration / av.time_base if container.duration is not None else 0
            )
            if (codec.name not in {"h264", "hevc"} or not 0 < codec.width * codec.height <= MAX_VIDEO_PIXELS
                    or not 0 < duration <= MAX_VIDEO_SECONDS):
                raise MediaInputError("Use H.264 or HEVC MP4 up to 30 seconds and 1080p-equivalent")
            # Downsample by presentation time, not codec order. Explicit frame
            # and dimension caps also apply if container metadata is inaccurate.
            codec.thread_count = 1
            sample_interval = float(duration) / MAX_SAMPLED_FRAMES
            tolerance = min(0.001, sample_interval / 2)
            start_time = None
            images = []
            next_sample = 0.0
            last_sample_index = -1

            def sample(frame, elapsed):
                rgb = frame.to_image()
                rgb.thumbnail((448, 448), Image.Resampling.LANCZOS)
                images.append((elapsed, rgb))
            # Keep the decoded frame memory bounded; only sampled frames are retained.
            for index, frame in enumerate(container.decode(stream)):
                if index >= MAX_VIDEO_FRAMES or not 0 < frame.width * frame.height <= MAX_VIDEO_PIXELS:
                    raise MediaInputError("Video decode exceeds the frame limit")
                stamp = frame.time
                if stamp is None or not math.isfinite(stamp):
                    raise MediaInputError("Invalid video timestamps")
                if start_time is None:
                    start_time = stamp
                elapsed = stamp - start_time
                if not 0 <= elapsed <= MAX_VIDEO_SECONDS:
                    raise MediaInputError("Invalid video duration")
                if elapsed + tolerance >= next_sample and len(images) < MAX_SAMPLED_FRAMES - 1:
                    sample(frame, elapsed)
                    last_sample_index = index
                    next_sample = (math.floor((elapsed + tolerance) / sample_interval) + 1) * sample_interval
            if start_time is None:
                raise MediaInputError("No frames decoded from MP4")
            # A clip can change after the last sampling boundary.
            if last_sample_index != index:
                sample(frame, elapsed)
            return images
    except (av.FFmpegError, OSError, OverflowError):
        raise MediaInputError("Invalid MP4 video") from None


class VisionInput:
    """Private per-request tensors and trusted Qwen4 image-token expansion."""

    def __init__(self, settings):
        from mlx_vlm.models.qwen3_vl.processing_qwen3_vl import Qwen3VLImageProcessor

        if (settings.patch_size, settings.temporal_patch_size, settings.spatial_merge_size) != (16, 2, 2):
            raise MediaInputError("Unsupported Qwen4 vision configuration")
        self.processor = Qwen3VLImageProcessor(patch_size=16, temporal_patch_size=2, merge_size=2,
                                               min_pixels=32**2, max_pixels=512 * 32**2)
        self._patches = []
        self._grids = []
        self._token_count = 0

    def encode(self, media: Media, ordinary):
        frames = _video_frames(media) if media.mime == "video/mp4" else [(None, _load_image(media))]
        ids = []
        for timestamp, image in frames:
            try:
                if timestamp is not None:
                    ids.extend(ordinary(f"\n[{timestamp:.2f} seconds]\n"))
                height, width = image.height, image.width
                if max(height, width) > 200 * min(height, width):
                    raise MediaInputError("Image aspect ratio exceeds 200:1")
                count = self.processor.num_image_tokens(height, width)
                if count <= 0 or self._token_count + count > MAX_VISION_TOKENS:
                    raise MediaInputError("Media exceeds the vision token budget")
                pixels = self.processor(images=[image])
                self._patches.append(pixels["pixel_values"])
                self._grids.append(pixels["image_grid_thw"])
                self._token_count += count
                ids.extend([248053, *([248056] * count), 248054])
            finally:
                image.close()
        return ids

    def arrays(self):
        import mlx.core as mx
        import numpy as np

        if not self._patches:
            raise MediaInputError("Missing visual input")
        return (mx.array(np.concatenate(self._patches, axis=0)),
                mx.array(np.concatenate(self._grids, axis=0).astype(np.int32, copy=False)))
