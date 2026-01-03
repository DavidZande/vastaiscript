#!/bin/bash
set -euo pipefail

# Vast.ai ComfyUI provisioning script — modified for:
#   Phr00t/Qwen-Image-Edit-Rapid-AIO (AIO safetensors) + Comfy workflow JSON
#
# What it does:
#  - Ensures torch is installed (GPU wheel from PyTorch cu121 index by default)
#  - (Optionally) installs ComfyUI-Manager
#  - Downloads Qwen Rapid AIO workflow JSON into ComfyUI workflows
#  - Downloads the v18 checkpoint into ComfyUI/models/checkpoints/Qwen/
#  - Patches the workflow to point at the v18 checkpoint filename
#
# Toggle SFW/NSFW by setting MODEL_VARIANT env var:
#   MODEL_VARIANT=SFW  (default)
#   MODEL_VARIANT=NSFW

# --------- Environment / paths ----------
# The base template usually provides /venv/main
if [[ -f /venv/main/bin/activate ]]; then
  source /venv/main/bin/activate
fi

WORKSPACE="${WORKSPACE:-/opt/workspace}"
COMFYUI_DIR="${WORKSPACE}/ComfyUI"

MODEL_VARIANT="${MODEL_VARIANT:-NSFW}"  # SFW or NSFW
TORCH_INDEX_URL="${TORCH_INDEX_URL:-https://download.pytorch.org/whl/cu121}"

# --------- Packages / nodes / downloads ----------
APT_PACKAGES=(
  # add apt packages if needed
)

# Keep pip packages minimal; we install torch separately with the right index URL.
PIP_PACKAGES=(
  "aiohttp"   # helps with ComfyUI-Manager and various nodes
  "requests"
)

# Optional but very convenient:
NODES=(
  "https://github.com/ltdrdata/ComfyUI-Manager"
)

WORKFLOWS=(
  "https://huggingface.co/Phr00t/Qwen-Image-Edit-Rapid-AIO/resolve/main/Qwen-Rapid-AIO.json"
)

# v18 checkpoint (AIO = includes UNet+CLIP+VAE in one checkpoint)
if [[ "${MODEL_VARIANT^^}" == "NSFW" ]]; then
  CHECKPOINT_URL="https://huggingface.co/Phr00t/Qwen-Image-Edit-Rapid-AIO/resolve/main/v18/Qwen-Rapid-AIO-NSFW-v18.safetensors"
  CHECKPOINT_NAME="Qwen-Rapid-AIO-NSFW-v18.safetensors"
else
  CHECKPOINT_URL="https://huggingface.co/Phr00t/Qwen-Image-Edit-Rapid-AIO/resolve/main/v18/Qwen-Rapid-AIO-SFW-v18.safetensors"
  CHECKPOINT_NAME="Qwen-Rapid-AIO-SFW-v18.safetensors"
fi

# --------- Provisioning entry ----------
function provisioning_start() {
  provisioning_print_header

  provisioning_ensure_comfyui_present
  provisioning_update_comfyui

  provisioning_get_apt_packages
  provisioning_get_pip_packages
  provisioning_install_torch_if_missing

  provisioning_get_nodes

  workflows_dir="${COMFYUI_DIR}/user/default/workflows"
  mkdir -p "${workflows_dir}"
  provisioning_get_files "${workflows_dir}" "${WORKFLOWS[@]}"

  # Download checkpoint into models/checkpoints/Qwen/
  checkpoints_dir="${COMFYUI_DIR}/models/checkpoints/Qwen"
  mkdir -p "${checkpoints_dir}"
  provisioning_get_files "${checkpoints_dir}" "${CHECKPOINT_URL}"

  # Patch workflow to default to v18 checkpoint
  local wf_path="${workflows_dir}/Qwen-Rapid-AIO.json"
  if [[ -f "${wf_path}" ]]; then
    # The upstream JSON defaults to: Qwen\\Qwen-Rapid-AIO-v1.safetensors
    sed -i "s#Qwen\\\\\\\\Qwen-Rapid-AIO-v1\.safetensors#Qwen\\\\\\\\${CHECKPOINT_NAME}#g" "${wf_path}"
  fi

  provisioning_print_end
}

# --------- Helpers ----------
function provisioning_ensure_comfyui_present() {
  if [[ ! -d "${COMFYUI_DIR}" ]]; then
    echo "ComfyUI directory not found at ${COMFYUI_DIR}. Cloning..."
    git clone https://github.com/comfyanonymous/ComfyUI.git "${COMFYUI_DIR}"
  fi
}

function provisioning_update_comfyui() {
  if [[ -d "${COMFYUI_DIR}/.git" ]]; then
    if [[ "${AUTO_UPDATE:-true}" != "false" ]]; then
      echo "Updating ComfyUI..."
      ( cd "${COMFYUI_DIR}" && git pull )
    fi
  fi
}

function provisioning_get_apt_packages() {
  if (( ${#APT_PACKAGES[@]} )); then
    sudo ${APT_INSTALL:-apt-get install -y} "${APT_PACKAGES[@]}"
  fi
}

function provisioning_get_pip_packages() {
  if (( ${#PIP_PACKAGES[@]} )); then
    pip install --no-cache-dir "${PIP_PACKAGES[@]}"
  fi
}

function provisioning_install_torch_if_missing() {
  if python -c "import torch" >/dev/null 2>&1; then
    echo "torch already installed."
    return 0
  fi

  echo "torch not found — installing from: ${TORCH_INDEX_URL}"
  # Install GPU wheels (default cu121). If you need a different CUDA build, override TORCH_INDEX_URL.
  pip install --no-cache-dir --upgrade torch torchvision torchaudio --index-url "${TORCH_INDEX_URL}"

  # sanity check
  python - <<'PY'
import torch
print("torch:", torch.__version__)
print("cuda available:", torch.cuda.is_available())
if torch.cuda.is_available():
    print("cuda:", torch.version.cuda)
PY
}

function provisioning_get_nodes() {
  for repo in "${NODES[@]}"; do
    dir="${repo##*/}"
    path="${COMFYUI_DIR}/custom_nodes/${dir}"  # FIXED: missing slash in original template
    requirements="${path}/requirements.txt"

    if [[ -d "${path}" ]]; then
      if [[ "${AUTO_UPDATE:-true}" != "false" ]]; then
        printf "Updating node: %s...\n" "${repo}"
        ( cd "${path}" && git pull )
        if [[ -f "${requirements}" ]]; then
          pip install --no-cache-dir -r "${requirements}"
        fi
      fi
    else
      printf "Downloading node: %s...\n" "${repo}"
      git clone "${repo}" "${path}" --recursive
      if [[ -f "${requirements}" ]]; then
        pip install --no-cache-dir -r "${requirements}"
      fi
    fi
  done
}

function provisioning_get_files() {
  if [[ -z "${2:-}" ]]; then return 0; fi

  dir="$1"
  mkdir -p "$dir"
  shift
  arr=("$@")
  printf "Downloading %s file(s) to %s...\n" "${#arr[@]}" "$dir"
  for url in "${arr[@]}"; do
    printf "Downloading: %s\n" "${url}"
    provisioning_download "${url}" "${dir}"
    printf "\n"
  done
}

function provisioning_print_header() {
  printf "\n##############################################\n#                                            #\n#          Provisioning container            #\n#                                            #\n#         This will take some time           #\n#                                            #\n# Your container will be ready on completion #\n#                                            #\n##############################################\n\n"
  echo "MODEL_VARIANT=${MODEL_VARIANT}"
  echo "COMFYUI_DIR=${COMFYUI_DIR}"
  echo
}

function provisioning_print_end() {
  printf "\nProvisioning complete: Application will start now\n\n"
}

function provisioning_has_valid_hf_token() {
  [[ -n "${HF_TOKEN:-}" ]] || return 1
  url="https://huggingface.co/api/whoami-v2"

  response=$(curl -o /dev/null -s -w "%{http_code}" -X GET "$url" \
    -H "Authorization: Bearer $HF_TOKEN" \
    -H "Content-Type: application/json")

  [[ "$response" -eq 200 ]]
}

function provisioning_has_valid_civitai_token() {
  [[ -n "${CIVITAI_TOKEN:-}" ]] || return 1
  url="https://civitai.com/api/v1/models?hidden=1&limit=1"

  response=$(curl -o /dev/null -s -w "%{http_code}" -X GET "$url" \
    -H "Authorization: Bearer $CIVITAI_TOKEN" \
    -H "Content-Type: application/json")

  [[ "$response" -eq 200 ]]
}

# Download from $1 URL to directory $2
function provisioning_download() {
  local url="$1"
  local out_dir="$2"
  local auth_token=""

  if [[ -n "${HF_TOKEN:-}" && "${url}" =~ ^https://([a-zA-Z0-9_-]+\.)?huggingface\.co(/|$|\?) ]]; then
    auth_token="$HF_TOKEN"
  elif [[ -n "${CIVITAI_TOKEN:-}" && "${url}" =~ ^https://([a-zA-Z0-9_-]+\.)?civitai\.com(/|$|\?) ]]; then
    auth_token="$CIVITAI_TOKEN"
  fi

  if [[ -n "${auth_token}" ]]; then
    wget --header="Authorization: Bearer ${auth_token}" -qnc --content-disposition --show-progress -e dotbytes="${3:-4M}" -P "${out_dir}" "${url}"
  else
    wget -qnc --content-disposition --show-progress -e dotbytes="${3:-4M}" -P "${out_dir}" "${url}"
  fi
}

# Allow user to disable provisioning if they started with a script they didn't want
if [[ ! -f /.noprovisioning ]]; then
  provisioning_start
fi
