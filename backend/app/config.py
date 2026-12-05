"""Application configuration for PhotoMyne backend."""

from __future__ import annotations

import os
from pathlib import Path

try:
    from pydantic_settings import BaseSettings, SettingsConfigDict
    _HAS_PYDANTIC_SETTINGS = True
except ImportError:
    from pydantic import BaseModel as BaseSettings
    SettingsConfigDict = None
    _HAS_PYDANTIC_SETTINGS = False


_BACKEND_ROOT = Path(__file__).resolve().parent.parent


class Settings(BaseSettings):
    """Runtime settings loaded from environment variables or defaults."""

    APP_NAME: str = "PhotoMyne AI Scanner & Restoration API"
    APP_VERSION: str = "1.0.0"
    API_V1_PREFIX: str = "/api/v1"

    BASE_DIR: Path = _BACKEND_ROOT
    OUTPUTS_DIR: Path = _BACKEND_ROOT / "outputs"
    ORIGINALS_DIR: Path = _BACKEND_ROOT / "outputs" / "originals"
    MODELS_DIR: Path = _BACKEND_ROOT / "models"

    MIN_PHOTO_AREA_RATIO: float = 0.015
    JPEG_QUALITY: int = 95
    MAX_UPSCALE_DIMENSION: int = 4096
    AUTO_DOWNLOAD_MODELS: bool = True
    CORS_ORIGINS: list[str] = ["*"]

    if _HAS_PYDANTIC_SETTINGS:
        model_config = SettingsConfigDict(
            env_prefix="PHOTOMYNE_",
            env_file=".env",
            extra="ignore",
        )
    else:
        def __init__(self, **data):
            env_overrides = {}
            for field_name in (
                "APP_NAME",
                "APP_VERSION",
                "API_V1_PREFIX",
                "MIN_PHOTO_AREA_RATIO",
                "JPEG_QUALITY",
                "MAX_UPSCALE_DIMENSION",
            ):
                env_val = os.getenv(f"PHOTOMYNE_{field_name}")
                if env_val is not None:
                    env_overrides[field_name] = env_val
            env_overrides.update(data)
            super().__init__(**env_overrides)

    def ensure_directories(self) -> None:
        """Create required runtime directories if they do not exist."""
        self.OUTPUTS_DIR.mkdir(parents=True, exist_ok=True)
        self.ORIGINALS_DIR.mkdir(parents=True, exist_ok=True)
        self.MODELS_DIR.mkdir(parents=True, exist_ok=True)


settings = Settings()
settings.ensure_directories()
