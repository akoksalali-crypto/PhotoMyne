"""Unit tests for ModelManager, hardware provider selection, ONNX inference, and download script."""

from __future__ import annotations

import asyncio
import sys
import tempfile
import unittest
from pathlib import Path

import cv2
import httpx
import numpy as np

BACKEND_DIR = Path(__file__).resolve().parent.parent
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

from app.config import settings  # noqa: E402
from app.main import app  # noqa: E402
from app.services.ai_restorer import (  # noqa: E402
    AIRestorerService,
    ModelManager,
    ModelNotAvailableError,
    select_execution_providers,
)
from scripts.download_models import install_models, validate_onnx_file  # noqa: E402


class AIRestorerAndModelManagerTests(unittest.TestCase):
    """Verify ONNX model installation, singleton ModelManager, tiled inference, and health API."""

    def tearDown(self) -> None:
        ModelManager().reconfigure(settings.MODELS_DIR)

    def test_execution_provider_priority(self) -> None:
        self.assertEqual(
            select_execution_providers(
                ["CPUExecutionProvider", "DmlExecutionProvider", "CUDAExecutionProvider"]
            ),
            ["CUDAExecutionProvider", "DmlExecutionProvider", "CPUExecutionProvider"],
        )
        self.assertEqual(
            select_execution_providers(["CPUExecutionProvider", "DmlExecutionProvider"]),
            ["DmlExecutionProvider", "CPUExecutionProvider"],
        )
        self.assertEqual(
            select_execution_providers(["CPUExecutionProvider"]),
            ["CPUExecutionProvider"],
        )

    def test_singleton_model_manager_and_mock_onnx_inference(self) -> None:
        m1 = ModelManager()
        m2 = ModelManager()
        self.assertIs(m1, m2)

        with tempfile.TemporaryDirectory() as tmp_dir:
            tmp_path = Path(tmp_dir)
            models_dir = tmp_path / "models"
            out_dir = tmp_path / "outputs"

            installed = install_models(models_dir=models_dir, create_mock_onnx=True)
            self.assertIn("face_restore", installed)
            self.assertIn("colorize", installed)
            self.assertIn("upscale", installed)

            # Skip behavior when files already exist and force=False
            installed_again = install_models(models_dir=models_dir, force=False, create_mock_onnx=True)
            self.assertEqual(set(installed_again.keys()), {"face_restore", "colorize", "upscale"})

            # Validate individual file directly
            info = validate_onnx_file(models_dir / "realesr-general-x4v3.onnx")
            self.assertGreater(info["size_bytes"], 100)

            service = AIRestorerService(models_dir=models_dir)
            status = service.manager.preload_models()
            self.assertTrue(status["face_restore"]["loaded"])
            self.assertTrue(status["colorize"]["loaded"])
            self.assertTrue(status["upscale"]["loaded"])

            # Create a 320x300 sample image (exceeds 256x256 tile size to verify multi-tile stitching)
            sample = np.zeros((300, 320, 3), dtype=np.uint8)
            sample[:, :160] = (90, 120, 150)
            sample[:, 160:] = (180, 140, 110)
            cv2.circle(sample, (160, 150), 50, (210, 200, 190), -1)

            res = service.process_pipeline(
                image_bgr=sample,
                output_dir=out_dir,
                auto_color=True,
                face_restore=True,
                colorize=True,
                upscale=True,
                upscale_factor=4,
                strict_onnx=True,
            )

            self.assertEqual(res["engines_used"]["face_restore"], "onnx:codeformer")
            self.assertEqual(res["engines_used"]["colorize"], "onnx:ddcolor_modelscope")
            self.assertEqual(res["engines_used"]["upscale"], "onnx:realesr-general-x4v3")
            self.assertEqual(res["width"], 1280)
            self.assertEqual(res["height"], 1200)
            self.assertEqual(res["warnings"], [])
            self.assertTrue(Path(res["file_path"]).is_file())

            # Test 2x scale downsampling from the 4x ONNX model
            upscaled_2x, engine_2x = service.upscale_image(sample, scale=2, strict_onnx=True)
            self.assertEqual(engine_2x, "onnx:realesr-general-x4v3")
            self.assertEqual(upscaled_2x.shape[:2], (600, 640))

    def test_missing_models_hint_and_strict_error(self) -> None:
        with tempfile.TemporaryDirectory() as tmp_dir:
            tmp_path = Path(tmp_dir)
            empty_models = tmp_path / "missing_models"
            service = AIRestorerService(models_dir=empty_models)

            sample = np.full((128, 128, 3), (120, 120, 120), dtype=np.uint8)
            with self.assertRaises(ModelNotAvailableError) as ctx:
                service.process_pipeline(
                    image_bgr=sample,
                    output_dir=tmp_path,
                    face_restore=True,
                    strict_onnx=True,
                )
            self.assertIn("python scripts/download_models.py", str(ctx.exception))

            fallback_res = service.process_pipeline(
                image_bgr=sample,
                output_dir=tmp_path,
                colorize=True,
                strict_onnx=False,
            )
            self.assertEqual(fallback_res["engines_used"]["colorize"], "fallback:opencv_lab_colorize")
            self.assertTrue(
                any("python scripts/download_models.py" in w for w in fallback_res["warnings"])
            )

    def test_health_and_strict_endpoint_via_http(self) -> None:
        async def _run() -> None:
            with tempfile.TemporaryDirectory() as tmp_dir:
                empty_models = Path(tmp_dir) / "empty"
                ModelManager().reconfigure(empty_models)

                transport = httpx.ASGITransport(app=app)
                async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
                    health = await client.get("/api/v1/health")
                    self.assertEqual(health.status_code, 200)
                    h_data = health.json()
                    self.assertIn("active_provider", h_data)
                    self.assertIn("available_providers", h_data)
                    self.assertIn("loaded_models", h_data)
                    self.assertIn("python scripts/download_models.py", h_data["setup_hint"])

                    sample = np.full((64, 64, 3), (100, 110, 120), dtype=np.uint8)
                    ok, enc = cv2.imencode(".png", sample)
                    self.assertTrue(ok)

                    strict_resp = await client.post(
                        "/api/v1/restore/enhance",
                        files={"file": ("sample.png", enc.tobytes(), "image/png")},
                        data={"face_restore": "true", "strict_onnx": "true"},
                    )
                    self.assertEqual(strict_resp.status_code, 503)
                    self.assertIn("python scripts/download_models.py", strict_resp.json()["detail"])

        asyncio.run(_run())


if __name__ == "__main__":
    unittest.main(verbosity=2)
