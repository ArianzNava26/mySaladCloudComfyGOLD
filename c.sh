#!/usr/bin/env bash
set -Eeuo pipefail

# Download the four files required by the ComfyUI FLUX 3 Image Klein
# Text-to-Image workflow shown in the user's screenshot.
# Usage:
#   bash download_flux3_klein_vastai.sh [/absolute/path/to/ComfyUI]

REPO="black-forest-labs/flux-3-image-klein-comfy"

# Locate the ComfyUI installation. Pass the path as the first argument
# if automatic detection does not find it.
COMFYUI_DIR="${1:-}"
if [[ -z "$COMFYUI_DIR" ]]; then
  for candidate in \
    "$PWD" \
    "$PWD/ComfyUI" \
    "$HOME/ComfyUI" \
    "/default-comfyui-bundle/ComfyUI" \
    "/root/ComfyUI" \
    "/opt/ComfyUI"; do
    if [[ -f "$candidate/main.py" && -d "$candidate/models" ]]; then
      COMFYUI_DIR="$candidate"
      break
    fi
  done
fi

if [[ -z "$COMFYUI_DIR" || ! -f "$COMFYUI_DIR/main.py" || ! -d "$COMFYUI_DIR/models" ]]; then
  echo "ERROR: Tidak dapat menemukan folder ComfyUI (main.py dan models/)."
  echo "Jalankan dengan path ComfyUI, contoh:"
  echo "  bash $0 /default-comfyui-bundle/ComfyUI"
  exit 1
fi

COMFYUI_DIR="$(cd "$COMFYUI_DIR" && pwd)"
MODELS_DIR="$COMFYUI_DIR/models"
mkdir -p "$MODELS_DIR/diffusion_models" "$MODELS_DIR/text_encoders" "$MODELS_DIR/vae"

echo "ComfyUI ditemukan: $COMFYUI_DIR"
echo "Folder model:      $MODELS_DIR"

echo
echo "Catatan: repo FLUX 3 Image Klein dikunci (gated)."
echo "Pastikan kamu sudah login ke Hugging Face dan klik Agree pada halaman repo:"
echo "https://huggingface.co/$REPO"
echo

# Install the official Hugging Face CLI if it is not already available.
if ! command -v hf >/dev/null 2>&1; then
  if ! command -v curl >/dev/null 2>&1; then
    echo "ERROR: curl belum tersedia. Install curl, lalu jalankan ulang script."
    exit 1
  fi
  echo "Menginstal Hugging Face CLI..."
  curl -LsSf https://hf.co/cli/install.sh | bash -s -- --exclude-skill
  export PATH="$HOME/.local/bin:$HOME/bin:$PATH"
fi

if ! command -v hf >/dev/null 2>&1; then
  echo "ERROR: perintah 'hf' belum ditemukan setelah instalasi."
  echo "Buka terminal baru, lalu jalankan script ini lagi."
  exit 1
fi

# Authenticate using Hugging Face's browser/device flow if not already logged in.
if ! hf auth whoami >/dev/null 2>&1; then
  echo "Login Hugging Face diperlukan. Ikuti URL dan kode yang muncul di terminal."
  hf auth login
fi

if ! hf auth whoami >/dev/null 2>&1; then
  echo "ERROR: autentikasi Hugging Face belum berhasil."
  exit 1
fi

echo
echo "Akun Hugging Face terautentikasi. Memulai download model..."
echo "Ukuran gabungan sekitar 17.7 GB; pastikan ruang disk mencukupi."
echo

# The exact filenames and subfolders below match the ComfyUI model card
# and the missing-model list from the user's workflow.
hf download "$REPO" \
  "diffusion_models/flux3-image-klein-base-int8-convrot.safetensors" \
  "text_encoders/qwen3vl_4b_int8_convrot.safetensors" \
  "vae/flux2-vae.safetensors" \
  "text_encoders/qwen3.5_9b_flux3_prompt_upsampler_w4a8.safetensors" \
  --local-dir "$MODELS_DIR"

echo
echo "Memeriksa file hasil download..."
required_files=(
  "$MODELS_DIR/diffusion_models/flux3-image-klein-base-int8-convrot.safetensors"
  "$MODELS_DIR/text_encoders/qwen3vl_4b_int8_convrot.safetensors"
  "$MODELS_DIR/vae/flux2-vae.safetensors"
  "$MODELS_DIR/text_encoders/qwen3.5_9b_flux3_prompt_upsampler_w4a8.safetensors"
)

missing=0
for file in "${required_files[@]}"; do
  if [[ -s "$file" ]]; then
    printf 'OK      %s\n' "$file"
  else
    printf 'MISSING %s\n' "$file"
    missing=1
  fi
done

if [[ "$missing" -ne 0 ]]; then
  echo
  echo "Ada file yang belum lengkap. Jalankan script ini lagi; hf download dapat melanjutkan file yang belum selesai."
  exit 1
fi

echo
echo "SELESAI. Empat model sudah tersedia di folder models ComfyUI."
echo "Kembali ke ComfyUI, tekan refresh pada Missing Models atau restart ComfyUI."

bash mySaladCloudComfyGOLD/selesai.sh
