"""CLI tool to download and validate local ONNX AI models for PhotoMyne."""

from __future__ import annotations

import argparse
import os
import struct
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any

import numpy as np

try:
    import onnxruntime as ort
except ImportError:  # pragma: no cover
    ort = None


BACKEND_DIR = Path(__file__).resolve().parent.parent
DEFAULT_MODELS_DIR = BACKEND_DIR / "models"


MODEL_REGISTRY: dict[str, dict[str, Any]] = {
    "face_restore": {
        "filename": "codeformer.onnx",
        "description": "CodeFormer yuz netlestirme ve restorasyon modeli (512x512)",
        "urls": [
            "https://github.com/facefusion/facefusion-assets/releases/download/models-3.0.0/codeformer.onnx",
            "https://huggingface.co/facefusion/models-3.0.0/resolve/main/codeformer.onnx",
        ],
        "min_bytes": 1_000_000,
        "mock_input_shape": [1, 3, 512, 512],
        "mock_scale": 1,
    },
    "face_restore_gfpgan": {
        "filename": "GFPGANv1.4.onnx",
        "description": "GFPGAN v1.4 yuz restorasyon alternatifi (512x512)",
        "urls": [
            "https://github.com/facefusion/facefusion-assets/releases/download/models-3.0.0/gfpgan_1.4.onnx",
            "https://huggingface.co/facefusion/models-3.0.0/resolve/main/gfpgan_1.4.onnx",
        ],
        "min_bytes": 1_000_000,
        "mock_input_shape": [1, 3, 512, 512],
        "mock_scale": 1,
        "optional": True,
    },
    "face_restore_gpen1024": {
        "filename": "gpen_bfr_1024.onnx",
        "description": "GPEN-BFR 1024 yuksek cozunurluklu yuz restorasyonu (Onerilen)",
        "urls": [
            "https://github.com/facefusion/facefusion-assets/releases/download/models-3.0.0/gpen_bfr_1024.onnx",
            "https://huggingface.co/facefusion/models-3.0.0/resolve/main/gpen_bfr_1024.onnx",
        ],
        "min_bytes": 1_000_000,
        "mock_input_shape": [1, 3, 1024, 1024],
        "mock_scale": 1,
        "optional": True,
    },
    "face_restore_restoreformer": {
        "filename": "restoreformer_plus_plus.onnx",
        "description": "RestoreFormer++ Transformer dogal yuz restorasyonu",
        "urls": [
            "https://github.com/facefusion/facefusion-assets/releases/download/models-3.0.0/restoreformer_plus_plus.onnx",
            "https://huggingface.co/facefusion/models-3.0.0/resolve/main/restoreformer_plus_plus.onnx",
        ],
        "min_bytes": 1_000_000,
        "mock_input_shape": [1, 3, 512, 512],
        "mock_scale": 1,
        "optional": True,
    },
    "colorize": {
        "filename": "ddcolor_modelscope.onnx",
        "description": "DDColor siyah-beyaz fotograf renklendirme modeli",
        "urls": [
            "https://github.com/facefusion/facefusion-assets/releases/download/models-3.0.0/ddcolor.onnx",
            "https://huggingface.co/facefusion/models-3.0.0/resolve/main/ddcolor.onnx",
            "https://github.com/facefusion/facefusion-assets/releases/download/models-3.0.0/ddcolor_artistic.onnx",
            "https://huggingface.co/facefusion/models-3.0.0/resolve/main/ddcolor_artistic.onnx",
        ],
        "min_bytes": 1_000_000,
        "mock_input_shape": [1, 3, 512, 512],
        "mock_scale": 1,
    },
    "colorize_artistic": {
        "filename": "ddcolor_artistic.onnx",
        "description": "DDColor Artistic canli ve sicak renklendirme (Onerilen)",
        "urls": [
            "https://github.com/facefusion/facefusion-assets/releases/download/models-3.0.0/ddcolor_artistic.onnx",
            "https://huggingface.co/facefusion/models-3.0.0/resolve/main/ddcolor_artistic.onnx",
        ],
        "min_bytes": 1_000_000,
        "mock_input_shape": [1, 3, 512, 512],
        "mock_scale": 1,
        "optional": True,
    },
    "upscale": {
        "filename": "realesr-general-x4v3.onnx",
        "description": "Real-ESRGAN super-cozunurluk (tile-based 2x/4x upscale) modeli",
        "urls": [
            "https://github.com/facefusion/facefusion-assets/releases/download/models-3.0.0/real_esrgan_x4.onnx",
            "https://github.com/facefusion/facefusion-assets/releases/download/models-3.0.0/real_esrgan_x4plus.onnx",
            "https://huggingface.co/facefusion/models-3.0.0/resolve/main/real_esrgan_x4.onnx",
            "https://huggingface.co/facefusion/models-3.0.0/resolve/main/real_esrgan_x4plus.onnx",
            "https://github.com/facefusion/facefusion-assets/releases/download/models-3.0.0/real_esrgan_x2.onnx",
        ],
        "min_bytes": 1_000_000,
        "mock_input_shape": [1, 3, "H", "W"],
        "mock_scale": 4,
    },
    "upscale_clear_reality": {
        "filename": "clear_reality_x4.onnx",
        "description": "ClearReality x4 dogal fotograf yukseltme (Onerilen)",
        "urls": [
            "https://github.com/facefusion/facefusion-assets/releases/download/models-3.0.0/clear_reality_x4.onnx",
            "https://huggingface.co/facefusion/models-3.0.0/resolve/main/clear_reality_x4.onnx",
        ],
        "min_bytes": 1_000_000,
        "mock_input_shape": [1, 3, "H", "W"],
        "mock_scale": 4,
        "optional": True,
    },
    "upscale_ultra_sharp": {
        "filename": "ultra_sharp_x4.onnx",
        "description": "4x-UltraSharp keskin detay yukseltme",
        "urls": [
            "https://github.com/facefusion/facefusion-assets/releases/download/models-3.0.0/ultra_sharp_x4.onnx",
            "https://huggingface.co/facefusion/models-3.0.0/resolve/main/ultra_sharp_x4.onnx",
        ],
        "min_bytes": 1_000_000,
        "mock_input_shape": [1, 3, "H", "W"],
        "mock_scale": 4,
        "optional": True,
    },
    "face_detector": {
        "filename": "face_detection_yunet_2023mar.onnx",
        "description": "OpenCV YuNet hizli yuz tespiti modeli",
        "urls": [
            "https://github.com/opencv/opencv_zoo/raw/main/models/face_detection_yunet/face_detection_yunet_2023mar.onnx",
        ],
        "min_bytes": 100_000,
        "mock_input_shape": [1, 3, 320, 320],
        "mock_scale": 1,
        "optional": True,
    },
    "scratch_repair": {
        "filename": "lama_fp32.onnx",
        "description": "LaMa (Large Mask Inpainting) cizik, toz ve kat izi onarma modeli",
        "urls": [
            "https://huggingface.co/Carve/LaMa-ONNX/resolve/main/lama_fp32.onnx",
        ],
        "min_bytes": 1_000_000,
        "mock_input_shape": [1, 3, 512, 512],
        "mock_scale": 1,
        "optional": True,
    },
    "denoise_deblur": {
        "filename": "scunet_color_real_gan.onnx",
        "description": "SCUNet film greni, gurultu ve hafif bulaniklik giderme modeli",
        "urls": [
            "https://huggingface.co/deepghs/image_restoration/resolve/main/SCUNet-GAN.onnx",
            "https://huggingface.co/deepghs/image_restoration/resolve/main/SCUNet-PSNR.onnx",
        ],
        "min_bytes": 1_000_000,
        "mock_input_shape": [1, 3, "H", "W"],
        "mock_scale": 1,
        "optional": True,
    },
    "deblur_nafnet": {
        "filename": "NAFNet-GoPro-width64_v1.onnx",
        "description": "NAFNet hareket bulanikligi ve odak kaybi giderme modeli",
        "urls": [
            "https://huggingface.co/deepghs/image_restoration/resolve/main/NAFNet-GoPro-width64_v1.onnx",
            "https://huggingface.co/opencv/deblurring_nafnet/resolve/main/deblurring_nafnet_2025may.onnx",
        ],
        "min_bytes": 1_000_000,
        "mock_input_shape": [1, 3, "H", "W"],
        "mock_scale": 1,
        "optional": True,
    },
}


# ---------------------------------------------------------------------------
# Minimal Protobuf wire encoder to emit valid ONNX graphs for offline tests
# ---------------------------------------------------------------------------

def _pb_varint(value: int) -> bytes:
    out = bytearray()
    v = int(value)
    while True:
        byte = v & 0x7F
        v >>= 7
        if v:
            out.append(byte | 0x80)
        else:
            out.append(byte)
            break
    return bytes(out)


def _pb_field_varint(field_num: int, value: int) -> bytes:
    return _pb_varint((field_num << 3) | 0) + _pb_varint(value)


def _pb_field_bytes(field_num: int, payload: bytes) -> bytes:
    return _pb_varint((field_num << 3) | 2) + _pb_varint(len(payload)) + payload


def _pb_field_str(field_num: int, text: str) -> bytes:
    return _pb_field_bytes(field_num, text.encode("utf-8"))


def _pb_value_info(name: str, dims: list[int | str], elem_type: int = 1) -> bytes:
    dim_msgs = bytearray()
    for d in dims:
        if isinstance(d, int):
            dim_msgs.extend(_pb_field_bytes(1, _pb_field_varint(1, d)))
        else:
            dim_msgs.extend(_pb_field_bytes(1, _pb_field_str(2, str(d))))
    tensor_type = _pb_field_varint(1, elem_type) + _pb_field_bytes(2, bytes(dim_msgs))
    type_proto = _pb_field_bytes(1, tensor_type)
    return _pb_field_str(1, name) + _pb_field_bytes(2, type_proto)


def _pb_float_tensor(name: str, values: list[float]) -> bytes:
    raw = struct.pack(f"<{len(values)}f", *values)
    return (
        _pb_field_varint(1, len(values))
        + _pb_field_varint(2, 1)  # FLOAT
        + _pb_field_str(8, name)
        + _pb_field_bytes(9, raw)
    )


def build_minimal_onnx_bytes(
    input_dims: list[int | str],
    scale: int = 1,
) -> bytes:
    """Create a minimal valid ONNX v8 (opset 13) model performing Identity or Resize."""
    output_dims: list[int | str] = []
    for idx, d in enumerate(input_dims):
        if idx >= 2 and scale > 1:
            output_dims.append(d * scale if isinstance(d, int) else f"{d}_scaled")
        else:
            output_dims.append(d)

    input_info = _pb_value_info("input", input_dims)
    output_info = _pb_value_info("output", output_dims)

    initializers = bytearray()
    if scale > 1:
        scales_tensor = _pb_float_tensor("scales", [1.0, 1.0, float(scale), float(scale)])
        initializers.extend(_pb_field_bytes(5, scales_tensor))
        node = (
            _pb_field_str(1, "input")
            + _pb_field_str(1, "")
            + _pb_field_str(1, "scales")
            + _pb_field_str(2, "output")
            + _pb_field_str(3, "resize_upscale")
            + _pb_field_str(4, "Resize")
        )
    else:
        node = (
            _pb_field_str(1, "input")
            + _pb_field_str(2, "output")
            + _pb_field_str(3, "identity_node")
            + _pb_field_str(4, "Identity")
        )

    graph = (
        _pb_field_bytes(1, node)
        + _pb_field_str(2, "photomyne_graph")
        + bytes(initializers)
        + _pb_field_bytes(11, input_info)
        + _pb_field_bytes(12, output_info)
    )

    opset = _pb_field_str(1, "") + _pb_field_varint(2, 13)
    model = (
        _pb_field_varint(1, 8)
        + _pb_field_str(2, "PhotoMyne")
        + _pb_field_bytes(7, graph)
        + _pb_field_bytes(8, opset)
    )
    return model


def _render_progress(filename: str, downloaded: int, total: int | None, elapsed: float) -> None:
    mb_done = downloaded / (1024 * 1024)
    speed = (mb_done / elapsed) if elapsed > 0.05 else 0.0
    if total and total > 0:
        pct = min(100.0, (downloaded / total) * 100.0)
        bar_len = 24
        filled = int(round((pct / 100.0) * bar_len))
        bar = "#" * filled + "-" * (bar_len - filled)
        mb_total = total / (1024 * 1024)
        line = f"\r[{bar}] {pct:5.1f}%  {mb_done:6.2f}/{mb_total:6.2f} MB ({speed:5.2f} MB/s)  {filename}"
    else:
        line = f"\r[indirme] {mb_done:6.2f} MB ({speed:5.2f} MB/s)  {filename}"
    sys.stdout.write(line)
    sys.stdout.flush()


def download_file_with_progress(urls: list[str], dest_path: Path, timeout: int = 60) -> None:
    """Download a file from the first working mirror URL with terminal progress output."""
    dest_path.parent.mkdir(parents=True, exist_ok=True)
    temp_path = dest_path.with_suffix(dest_path.suffix + ".part")
    last_error: Exception | None = None

    for url in urls:
        try:
            req = urllib.request.Request(
                url,
                headers={"User-Agent": "PhotoMyne-ModelDownloader/1.0"},
            )
            with urllib.request.urlopen(req, timeout=timeout) as response:
                total_hdr = response.headers.get("Content-Length")
                total_bytes = int(total_hdr) if total_hdr and total_hdr.isdigit() else None
                downloaded = 0
                start = time.monotonic()

                with open(temp_path, "wb") as fh:
                    while True:
                        chunk = response.read(1024 * 256)
                        if not chunk:
                            break
                        fh.write(chunk)
                        downloaded += len(chunk)
                        _render_progress(dest_path.name, downloaded, total_bytes, time.monotonic() - start)

            sys.stdout.write("\n")
            sys.stdout.flush()
            if temp_path.stat().st_size == 0:
                raise IOError(f"Indirilen dosya bos: {url}")
            os.replace(temp_path, dest_path)
            return
        except (urllib.error.URLError, OSError, TimeoutError) as exc:
            last_error = exc
            if temp_path.exists():
                temp_path.unlink(missing_ok=True)
            sys.stdout.write("\n")
            print(f"[UYARI] Mirror basarisiz ({url}): {exc}")

    raise RuntimeError(f"Model indirilemedi ({dest_path.name}): {last_error}")


def validate_onnx_file(model_path: Path) -> dict[str, Any]:
    """Load an ONNX model via onnxruntime.InferenceSession to ensure it is intact."""
    if not model_path.is_file():
        raise FileNotFoundError(f"Model dosyasi bulunamadi: {model_path}")
    size_bytes = model_path.stat().st_size
    if size_bytes <= 0:
        raise ValueError(f"Model dosyasi bos: {model_path}")

    if ort is None:
        raise RuntimeError("onnxruntime kurulu degil. `pip install onnxruntime` calistirin.")

    providers = ort.get_available_providers()
    preferred = [p for p in ("CUDAExecutionProvider", "DmlExecutionProvider", "CPUExecutionProvider") if p in providers]
    session = ort.InferenceSession(str(model_path), providers=preferred or providers)
    inputs = [{"name": i.name, "shape": i.shape, "type": i.type} for i in session.get_inputs()]
    outputs = [{"name": o.name, "shape": o.shape, "type": o.type} for o in session.get_outputs()]

    return {
        "file": model_path.name,
        "size_bytes": size_bytes,
        "active_providers": session.get_providers(),
        "inputs": inputs,
        "outputs": outputs,
    }


def install_models(
    models_dir: Path,
    keys: list[str] | None = None,
    force: bool = False,
    include_optional: bool = False,
    create_mock_onnx: bool = False,
) -> dict[str, dict[str, Any]]:
    """Download (or generate mock) models and verify every ONNX file via InferenceSession."""
    models_dir.mkdir(parents=True, exist_ok=True)
    selected_keys = keys or [
        k for k, meta in MODEL_REGISTRY.items() if include_optional or not meta.get("optional", False)
    ]

    results: dict[str, dict[str, Any]] = {}
    for key in selected_keys:
        if key not in MODEL_REGISTRY:
            raise KeyError(f"Bilinmeyen model anahtari: {key}. Gecerliler: {list(MODEL_REGISTRY)}")

        spec = MODEL_REGISTRY[key]
        target_path = models_dir / spec["filename"]
        min_bytes = 32 if create_mock_onnx else int(spec["min_bytes"])

        already_valid = target_path.is_file() and target_path.stat().st_size >= min_bytes
        if already_valid and not force:
            print(f"[ATLANDI] {target_path.name} zaten mevcut ({target_path.stat().st_size} byte).")
        elif create_mock_onnx:
            onnx_bytes = build_minimal_onnx_bytes(
                input_dims=spec["mock_input_shape"],
                scale=int(spec.get("mock_scale", 1)),
            )
            target_path.write_bytes(onnx_bytes)
            print(f"[TEST-ONNX] {target_path.name} olusturuldu ({len(onnx_bytes)} byte).")
        else:
            print(f"[INDIRILIYOR] {spec['filename']} -> {spec['description']}")
            download_file_with_progress(spec["urls"], target_path)

        info = validate_onnx_file(target_path)
        print(
            f"[DOGRULANDI] {info['file']} | saglayici={info['active_providers'][0]} | "
            f"giris={info['inputs'][0]['shape']} -> cikis={info['outputs'][0]['shape']}"
        )
        results[key] = info

    return results


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="PhotoMyne yerel ONNX AI modellerini indirir ve onnxruntime ile dogrular."
    )
    parser.add_argument(
        "--models-dir",
        type=Path,
        default=DEFAULT_MODELS_DIR,
        help="Modellerin kaydedilecegi klasor (varsayilan: backend/models)",
    )
    parser.add_argument(
        "--models",
        nargs="+",
        choices=list(MODEL_REGISTRY.keys()),
        help="Yalnizca belirli model anahtarlarini indir",
    )
    parser.add_argument(
        "--include-optional",
        action="store_true",
        help="GFPGANv1.4 ve YuNet yuz algilayici gibi opsiyonel modelleri de indir",
    )
    parser.add_argument(
        "--force",
        action="store_true",
        help="Mevcut gecerli dosyalari yeniden indir",
    )
    parser.add_argument(
        "--create-mock-onnx",
        action="store_true",
        help="Ag erisimi olmadan dogrulama icin minimal gecerli ONNX test dosyalari uret",
    )
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    try:
        install_models(
            models_dir=args.models_dir,
            keys=args.models,
            force=args.force,
            include_optional=args.include_optional,
            create_mock_onnx=args.create_mock_onnx,
        )
        print("\nTum secilen ONNX modelleri hazir ve dogrulandi.")
        return 0
    except Exception as exc:
        print(f"\n[HATA] Model kurulumu basarisiz: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
