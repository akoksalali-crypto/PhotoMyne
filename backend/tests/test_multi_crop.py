"""Unit and API integration tests for multi-photo perspective detection, crop, and restoration."""

from __future__ import annotations

import asyncio
import json
import sys
import tempfile
import unittest
from pathlib import Path

import cv2
import httpx
import numpy as np

# Ensure backend/ is importable when tests run from repository root or backend/
BACKEND_DIR = Path(__file__).resolve().parent.parent
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

from app.config import settings  # noqa: E402
from app.main import app  # noqa: E402
from app.services.ai_restorer import AIRestorerService, ModelManager  # noqa: E402
from app.services.color_enhance import auto_color_enhance  # noqa: E402
from app.services.multi_crop import (  # noqa: E402
    detect_and_crop_photos,
    detect_photo_quads,
    four_point_warp,
    manual_perspective_crop,
    order_corners,
)


def _create_patterned_photo(width: int, height: int, base_bgr: tuple[int, int, int]) -> np.ndarray:
    """Create a realistic synthetic photo with gradients and shapes."""
    img = np.zeros((height, width, 3), dtype=np.uint8)
    for y in range(height):
        alpha = y / max(height - 1, 1)
        row_color = (
            int(np.clip(base_bgr[0] * (1.0 - 0.35 * alpha) + 30, 0, 255)),
            int(np.clip(base_bgr[1] * (0.8 + 0.25 * alpha), 0, 255)),
            int(np.clip(base_bgr[2] * (0.7 + 0.3 * (1.0 - alpha)), 0, 255)),
        )
        img[y, :, :] = row_color

    cv2.rectangle(img, (25, 25), (width - 25, height - 25), (245, 245, 245), 4)
    cv2.circle(img, (width // 2, height // 2), min(width, height) // 5, (40, 90, 200), -1)
    cv2.line(img, (35, height - 45), (width - 35, 45), (235, 210, 80), 5)
    return img


def _paste_warped_photo(
    canvas: np.ndarray,
    photo: np.ndarray,
    dst_quad: np.ndarray,
) -> None:
    """Warp a synthetic photo into dst_quad on an album page canvas."""
    ph, pw = photo.shape[:2]
    src_quad = np.array(
        [[0.0, 0.0], [float(pw - 1), 0.0], [float(pw - 1), float(ph - 1)], [0.0, float(ph - 1)]],
        dtype=np.float32,
    )
    matrix = cv2.getPerspectiveTransform(src_quad, dst_quad.astype(np.float32))
    warped = cv2.warpPerspective(photo, matrix, (canvas.shape[1], canvas.shape[0]))

    mask = np.zeros(canvas.shape[:2], dtype=np.uint8)
    cv2.fillConvexPoly(mask, np.int32(dst_quad), 255)
    canvas[mask == 255] = warped[mask == 255]


def generate_synthetic_album_page() -> tuple[np.ndarray, list[np.ndarray]]:
    """Build a 1600x1200 album page containing 3 distinct tilted/straight synthetic photos."""
    canvas = np.full((1200, 1600, 3), (242, 240, 236), dtype=np.uint8)

    rng = np.random.default_rng(42)
    noise = rng.integers(-4, 5, size=canvas.shape, dtype=np.int16)
    canvas = np.clip(canvas.astype(np.int16) + noise, 0, 255).astype(np.uint8)

    quad_1 = np.array([[90, 85], [560, 105], [540, 445], [75, 425]], dtype=np.float32)
    photo_1 = _create_patterned_photo(470, 340, (190, 110, 60))
    _paste_warped_photo(canvas, photo_1, quad_1)

    quad_2 = np.array([[920, 95], [1345, 70], [1385, 555], [955, 580]], dtype=np.float32)
    photo_2 = _create_patterned_photo(425, 485, (70, 150, 90))
    _paste_warped_photo(canvas, photo_2, quad_2)

    quad_3 = np.array([[410, 690], [1110, 665], [1135, 1085], [390, 1105]], dtype=np.float32)
    photo_3 = _create_patterned_photo(700, 410, (65, 85, 185))
    _paste_warped_photo(canvas, photo_3, quad_3)

    return canvas, [quad_1, quad_2, quad_3]


class MultiCropAndRestoreTests(unittest.TestCase):
    """Test suite runnable via both pytest and python -m unittest."""

    def tearDown(self) -> None:
        ModelManager().reconfigure(settings.MODELS_DIR)

    def test_order_corners_handles_arbitrary_permutation(self) -> None:
        pts = np.array([[500, 400], [100, 100], [120, 410], [520, 90]], dtype=np.float32)
        ordered = order_corners(pts)
        self.assertTrue(np.allclose(ordered[0], [100, 100]))
        self.assertTrue(np.allclose(ordered[1], [520, 90]))
        self.assertTrue(np.allclose(ordered[2], [500, 400]))
        self.assertTrue(np.allclose(ordered[3], [120, 410]))

    def test_detect_and_crop_synthetic_album_page(self) -> None:
        album_img, gt_quads = generate_synthetic_album_page()

        detected_quads = detect_photo_quads(album_img, min_area_ratio=0.015)
        self.assertEqual(
            len(detected_quads),
            3,
            f"3 fotograf beklenirken {len(detected_quads)} tespit edildi.",
        )

        with tempfile.TemporaryDirectory() as tmp_dir:
            result = detect_and_crop_photos(album_img, output_dir=Path(tmp_dir), scan_id="test_album")
            self.assertEqual(result["count"], 3)
            self.assertEqual(result["original_width"], 1600)
            self.assertEqual(result["original_height"], 1200)

            for photo_meta, gt_quad in zip(result["photos"], gt_quads):
                out_file = Path(photo_meta["file_path"])
                self.assertTrue(out_file.is_file())
                cropped = cv2.imread(str(out_file), cv2.IMREAD_COLOR)
                self.assertIsNotNone(cropped)
                self.assertGreater(cropped.shape[1], 350)
                self.assertGreater(cropped.shape[0], 280)

                norm = np.array(photo_meta["corners_normalized"], dtype=np.float32)
                self.assertTrue(np.all(norm >= 0.0) and np.all(norm <= 1.0))

                det_px = np.array(photo_meta["corners_px"], dtype=np.float32)
                gt_ordered = order_corners(gt_quad)
                mean_corner_error = float(np.mean(np.linalg.norm(det_px - gt_ordered, axis=1)))
                self.assertLess(
                    mean_corner_error,
                    20.0,
                    f"Kose tespit hatasi beklenenden yuksek: {mean_corner_error:.2f}px",
                )

    def test_manual_perspective_crop_accuracy(self) -> None:
        canvas = np.full((800, 1000, 3), (240, 240, 240), dtype=np.uint8)
        card = np.zeros((300, 400, 3), dtype=np.uint8)
        card[:150, :200] = (200, 40, 40)    # Top-left: Blue
        card[:150, 200:] = (40, 200, 40)    # Top-right: Green
        card[150:, 200:] = (40, 40, 200)    # Bottom-right: Red
        card[150:, :200] = (40, 200, 200)   # Bottom-left: Yellow

        tilted_quad = np.array([[220, 140], [640, 180], [600, 500], [180, 450]], dtype=np.float32)
        _paste_warped_photo(canvas, card, tilted_quad)

        rectified = four_point_warp(canvas, tilted_quad)
        rh, rw = rectified.shape[:2]
        self.assertLess(abs(rw - 420), 30)
        self.assertLess(abs(rh - 320), 30)

        norm_corners = [[float(x / 999.0), float(y / 799.0)] for x, y in tilted_quad]
        with tempfile.TemporaryDirectory() as tmp_dir:
            manual_res = manual_perspective_crop(
                canvas,
                norm_corners,
                output_dir=Path(tmp_dir),
                photo_id="quad_check",
            )
            cropped = cv2.imread(manual_res["file_path"], cv2.IMREAD_COLOR)
            self.assertIsNotNone(cropped)

            ch, cw = cropped.shape[:2]
            tl_px = cropped[ch // 4, cw // 4]
            tr_px = cropped[ch // 4, (3 * cw) // 4]
            br_px = cropped[(3 * ch) // 4, (3 * cw) // 4]
            bl_px = cropped[(3 * ch) // 4, cw // 4]

            self.assertGreater(tl_px[0], 160)
            self.assertLess(tl_px[2], 80)
            self.assertGreater(tr_px[1], 160)
            self.assertLess(tr_px[0], 80)
            self.assertGreater(br_px[2], 160)
            self.assertLess(br_px[1], 80)
            self.assertGreater(bl_px[1], 160)
            self.assertGreater(bl_px[2], 160)
            self.assertLess(bl_px[0], 80)

    def test_color_enhance_and_ai_fallback(self) -> None:
        faded = np.full((180, 240, 3), (120, 135, 145), dtype=np.uint8)
        cv2.circle(faded, (120, 90), 40, (90, 95, 110), -1)

        enhanced = auto_color_enhance(faded)
        self.assertEqual(enhanced.shape, faded.shape)
        self.assertEqual(enhanced.dtype, np.uint8)

        with tempfile.TemporaryDirectory() as tmp_dir:
            tmp_path = Path(tmp_dir)
            service = AIRestorerService(models_dir=tmp_path / "empty_models")
            status = service.get_model_status()
            self.assertEqual(status["face_restore"]["mode"], "opencv_fallback")

            pipeline_res = service.process_pipeline(
                image_bgr=faded,
                output_dir=tmp_path,
                auto_color=True,
                face_restore=True,
                colorize=True,
                upscale=True,
                upscale_factor=2,
            )
            self.assertTrue(Path(pipeline_res["file_path"]).is_file())
            self.assertEqual(pipeline_res["width"], 480)
            self.assertEqual(pipeline_res["height"], 360)
            self.assertEqual(
                set(pipeline_res["applied_operations"]),
                {"colorize", "auto_color", "face_restore", "upscale_2x"},
            )

    def test_fastapi_endpoints(self) -> None:
        album_img, _ = generate_synthetic_album_page()
        ok, encoded = cv2.imencode(".png", album_img)
        self.assertTrue(ok)

        async def _run_api_checks() -> None:
            created_urls: list[str] = []
            transport = httpx.ASGITransport(app=app)
            async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
                try:
                    health_resp = await client.get("/api/v1/health")
                    self.assertEqual(health_resp.status_code, 200)
                    self.assertEqual(health_resp.json()["status"], "ok")

                    scan_resp = await client.post(
                        "/api/v1/scan/detect-and-crop",
                        files={"file": ("album.png", encoded.tobytes(), "image/png")},
                    )
                    self.assertEqual(scan_resp.status_code, 200)
                    scan_data = scan_resp.json()
                    self.assertEqual(scan_data["count"], 3)
                    created_urls.append(scan_data["original_url"])
                    for p in scan_data["photos"]:
                        created_urls.append(p["crop_url"])

                    first_photo = scan_data["photos"][0]
                    manual_resp = await client.post(
                        "/api/v1/scan/manual-crop",
                        data={
                            "scan_id": scan_data["scan_id"],
                            "photo_id": first_photo["id"],
                            "corners": json.dumps(first_photo["corners_normalized"]),
                        },
                    )
                    self.assertEqual(manual_resp.status_code, 200)
                    manual_data = manual_resp.json()
                    self.assertTrue(manual_data["crop_url"].startswith("/outputs/"))
                    created_urls.append(manual_data["crop_url"])

                    enhance_resp = await client.post(
                        "/api/v1/restore/enhance",
                        json={
                            "image_url": manual_data["crop_url"],
                            "auto_color": True,
                            "face_restore": True,
                            "colorize": False,
                            "upscale": True,
                            "upscale_factor": 2,
                        },
                    )
                    self.assertEqual(enhance_resp.status_code, 200)
                    enhance_data = enhance_resp.json()
                    self.assertTrue(enhance_data["result_url"].startswith("/outputs/"))
                    self.assertIn("auto_color", enhance_data["applied_operations"])
                    created_urls.append(enhance_data["result_url"])

                    img_fetch = await client.get(enhance_data["result_url"])
                    self.assertEqual(img_fetch.status_code, 200)
                    self.assertGreater(len(img_fetch.content), 100)
                finally:
                    for url in created_urls:
                        rel = url.replace("/outputs/", "", 1).lstrip("/")
                        target = (settings.OUTPUTS_DIR / rel).resolve()
                        if target.is_file() and target.is_relative_to(settings.OUTPUTS_DIR.resolve()):
                            target.unlink(missing_ok=True)

        asyncio.run(_run_api_checks())


if __name__ == "__main__":
    unittest.main(verbosity=2)
