# Yerel ONNX AI Modelleri Rehberi (`backend/models/`)

PhotoMyne backend servisi, bulut GPU maliyeti olmadan yerel Windows/Linux **CUDA / DirectML / CPU** üzerinde çalışacak şekilde tasarlanmıştır.

## Otomatik İndirme ve Doğrulama Aracı

Tüm modelleri otomatik indirmek ve `onnxruntime.InferenceSession` ile bütünlüğünü doğrulamak için `backend/` dizininde aşağıdaki komutu çalıştırın:

```bash
python scripts/download_models.py
```

### İsteğe Bağlı Seçenekler
- `--include-optional`: Opsiyonel `GFPGANv1.4.onnx` ve OpenCV YuNet (`face_detection_yunet_2023mar.onnx`) modellerini de indirir.
- `--force`: Diskte zaten mevcut ve geçerli boyuttaki modelleri sıfırdan yeniden indirir.
- `--models face_restore colorize upscale`: Yalnızca belirtilen modelleri indirir.
- `--create-mock-onnx`: İnternet erişimi olmayan test ortamlarında geçerli minimal ONNX test dosyaları üretir.

## Desteklenen Model Dosyaları ve Öncelik Sırası

| Görev | Öncelikli Dosyalar (`backend/models/`) | Mimari / Ön & Son İşleme |
| :--- | :--- | :--- |
| **Yüz Netleştirme** | `codeformer.onnx`, `GFPGANv1.4.onnx` | YuNet / Haar yüz algılama -> `512x512` hizalama -> Gauss alfa maskesi ile birleştirme |
| **Siyah-Beyaz Renklendirme** | `ddcolor_modelscope.onnx`, `ddcolor_artistic.onnx` | CIE LAB `L` kanalı modele verilir; üretilen `AB` kanalları orijinal yüksek çözünürlüklü `L` ile birleştirilir |
| **Süper Çözünürlük (2x / 4x)** | `realesr-general-x4v3.onnx`, `realesrgan_x4.onnx`, `realesrgan_x2.onnx` | Bellek taşmasını önleyen `256x256` tile + `16px` overlap çıkarımı |
| **Yüz Algılama (Opsiyonel)** | `face_detection_yunet_2023mar.onnx` | OpenCV `FaceDetectorYN` |

## Donanım Sağlayıcı (Execution Provider) Öncelik Sırası
1. `CUDAExecutionProvider` (NVIDIA GPU)
2. `DmlExecutionProvider` (Windows DirectX 12 GPU)
3. `CPUExecutionProvider` (Çok çekirdekli CPU)

> Model dosyaları henüz diskte bulunamadığında uygulama çökmez; `GET /api/v1/health` üzerinde durumu bildirir ve OpenCV tabanlı yerel fallback pipeline ile devam eder (`strict_onnx=true` gönderildiğinde `python scripts/download_models.py` talimatı ile HTTP 503 döndürür).
