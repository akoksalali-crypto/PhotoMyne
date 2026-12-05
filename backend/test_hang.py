import asyncio
import tempfile
from pathlib import Path
import cv2
import numpy as np
import httpx
from app.main import app
from app.services.ai_restorer import ModelManager

async def run():
    print("step 1")
    with tempfile.TemporaryDirectory() as tmp_dir:
        print("step 2")
        empty_models = Path(tmp_dir) / "empty"
        ModelManager().reconfigure(empty_models)
        print("step 3")
        transport = httpx.ASGITransport(app=app)
        print("step 4")
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
            print("step 5: calling get health")
            health = await client.get("/api/v1/health")
            print("step 6: got health", health.status_code)
            sample = np.full((64, 64, 3), (100, 110, 120), dtype=np.uint8)
            ok, enc = cv2.imencode(".png", sample)
            print("step 7: calling post enhance")
            resp = await client.post(
                "/api/v1/restore/enhance",
                files={"file": ("s.png", enc.tobytes(), "image/png")},
                data={"face_restore": "true", "strict_onnx": "true"},
            )
            print("step 8: got enhance", resp.status_code)

if __name__ == "__main__":
    asyncio.run(run())
