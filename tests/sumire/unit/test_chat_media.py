import base64
from io import BytesIO
from types import SimpleNamespace
import unittest
from unittest.mock import patch

from sumire.runtime.chat_media import ContentDecoder, Media, VisionInput, _load_image, _video_frames


def upload(kind, data):
    url = f"data:{kind};base64,{base64.b64encode(data).decode('ascii')}"
    key = kind.split("/")[0] + "_url"
    return {"type": key, key: {"url": url}}


class TestChatMedia(unittest.TestCase):
    def test_rejects_paths_remote_urls_other_roles_and_total_limit(self):
        for url in ("/tmp/input.png", "file:///tmp/input.png", "http://127.0.0.1/other", "data:image/png;base64,!",
                    "data:video/mp4;base64,YWJj"):
            with self.subTest(url=url), self.assertRaises(ValueError):
                ContentDecoder()([{"type": "image_url", "image_url": {"url": url}}])
        with self.assertRaises(ValueError):
            ContentDecoder()([upload("image/png", b"abc")], role="assistant")
        with patch("sumire.runtime.chat_media.MAX_MEDIA_BYTES", 5):
            decode = ContentDecoder()
            decode([upload("image/png", b"abc")])
            with self.assertRaises(ValueError):
                decode([upload("image/png", b"abc")])
        self.assertEqual(ContentDecoder()([{"type": "text", "text": "A"}, {"type": "text", "text": "B"}]), "AB")

    def test_image_processed_in_part_order_with_trusted_token_expansion(self):
        from PIL import Image

        file = BytesIO()
        Image.new("RGB", (64, 64), (255, 0, 0)).save(file, format="PNG")
        contents = ContentDecoder()([{"type": "text", "text": "a"}, upload("image/png", file.getvalue()),
                                     {"type": "text", "text": "b"}])
        self.assertEqual((contents[0], contents[2]), ("a", "b"))
        visual = VisionInput(SimpleNamespace(patch_size=16, temporal_patch_size=2, spatial_merge_size=2))
        ids = visual.encode(contents[1], lambda s: [ord(c) for c in s])
        self.assertEqual(ids, [248053] + [248056] * 4 + [248054])
        pixels, grid = visual.arrays()
        self.assertEqual(pixels.shape, (16, 1536))
        self.assertEqual(grid.tolist(), [[1, 4, 4]])
        with patch("sumire.runtime.chat_media.MAX_IMAGE_PIXELS", 4), self.assertRaises(ValueError):
            _load_image(contents[1])
        with self.assertRaises(ValueError):
            _load_image(Media("image/jpeg", contents[1].encoded))

    def test_short_mp4_frames_are_distinct_and_ordered(self):
        decoded = _video_frames(self.make_video(4, ["red", "red", "blue", "blue"]))
        self.assertEqual([stamp for stamp, _ in decoded], [0, 0.25, 0.5, 0.75])
        red, _, blue = decoded[0][1].getpixel((0, 0))
        self.assertGreater(red, blue)
        red, _, blue = decoded[-1][1].getpixel((0, 0))
        self.assertGreater(blue, red)
        with patch("sumire.runtime.chat_media.MAX_VIDEO_FRAMES", 2), self.assertRaises(ValueError):
            _video_frames(self.make_video(4, ["red"] * 4))
        with self.assertRaises(ValueError):
            _video_frames(ContentDecoder()([upload("video/mp4", b"https://example.invalid/a.mp4")])[0])

    def test_sampled_mp4_includes_final_frame(self):
        decoded = _video_frames(self.make_video(10, ["red"] * 9 + ["blue"]))
        stamps = [stamp for stamp, _ in decoded]
        self.assertEqual(stamps[0], 0)
        self.assertLessEqual(len(stamps), 8)
        self.assertEqual(stamps, sorted(set(stamps)))
        self.assertAlmostEqual(stamps[-1], 0.9)
        red, _, blue = decoded[-1][1].getpixel((0, 0))
        self.assertGreater(blue, red)

    @staticmethod
    def make_video(rate, colors):
        import av
        from PIL import Image

        file = BytesIO()
        with av.open(file, mode="w", format="mp4") as output:
            stream = output.add_stream("libx264", rate=rate)
            stream.width = stream.height = 64
            stream.pix_fmt = "yuv420p"
            for color in colors:
                for packet in stream.encode(av.VideoFrame.from_image(Image.new("RGB", (64, 64), color))):
                    output.mux(packet)
            for packet in stream.encode():
                output.mux(packet)
        return ContentDecoder()([upload("video/mp4", file.getvalue())])[0]
