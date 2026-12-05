"""FastAPI application entrypoint for PhotoMyne backend with ONNX lifespan warm-up."""

from __future__ import annotations

import logging
import os
import sys
from contextlib import asynccontextmanager

from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware
from fastapi.staticfiles import StaticFiles

from app.api.routes import router as api_v1_router
from app.config import settings
from app.services.ai_restorer import model_manager

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
)

settings.ensure_directories()


def _is_test_env() -> bool:
    return (
        "pytest" in sys.modules
        or "unittest" in sys.modules
        or bool(os.getenv("PHOTOMYNE_TEST_MODE"))
    )


@asynccontextmanager
async def lifespan(_app: FastAPI):
    """Warm up lightweight face detector at startup and launch background model download."""
    settings.ensure_directories()
    if not _is_test_env():
        model_manager.get_session("face_detector", auto_download=False)
    if settings.AUTO_DOWNLOAD_MODELS and not _is_test_env():
        try:
            from app.services.model_downloader import model_downloader

            model_downloader.start_download_async(
                on_complete_callback=lambda task: model_manager.reload_session(task),
            )
        except Exception as exc:
            logging.getLogger(__name__).warning("Model auto-download baslatilamadi: %s", exc)

    yield
    model_manager.clear()


app = FastAPI(
    title=settings.APP_NAME,
    version=settings.APP_VERSION,
    description="Photomyne tarzi coklu fotograf tarama, perspektif duzeltme ve yerel ONNX AI restorasyon servisi.",
    lifespan=lifespan,
)

app.add_middleware(
    CORSMiddleware,
    allow_origins=settings.CORS_ORIGINS,
    allow_credentials=True,
    allow_methods=["*"],
    allow_headers=["*"],
)

app.mount("/outputs", StaticFiles(directory=str(settings.OUTPUTS_DIR)), name="outputs")
app.include_router(api_v1_router, prefix=settings.API_V1_PREFIX)


@app.get("/")
async def root() -> dict[str, str]:
    """Basic root endpoint."""
    return {
        "service": settings.APP_NAME,
        "version": settings.APP_VERSION,
        "docs": "/docs",
        "health": f"{settings.API_V1_PREFIX}/health",
    }
