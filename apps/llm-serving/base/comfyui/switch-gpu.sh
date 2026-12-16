#!/usr/bin/env bash
# Hand a GPU between vLLM (LLM serving) and ComfyUI (video generation).
# The 3090 belongs to Qwen3.8 27B by default; video borrows the 3080 Ti.
#
#   ./switch-gpu.sh video       3080 Ti -> ComfyUI (Wan 2.2 14B GGUF + 5B); 3090 keeps Qwen3.8
#   ./switch-gpu.sh video-3090  3090 -> ComfyUI (5B, fastest); vllm-service is offline meanwhile
#   ./switch-gpu.sh qwen4       3080 Ti -> llama.cpp Qwen4-35B-A3B (apps/llm-serving/base/llamacpp-qwen4-35b-a3b.yaml)
#   ./switch-gpu.sh llm         both GPUs back to vLLM
#   ./switch-gpu.sh status      show who owns what
#
# You don't have to switch back by hand: the comfyui-idle-return CronJob
# returns the GPU to vLLM after 30 idle minutes.
# ComfyUI is at https://comfyui.example.com (whichever worker is up).
set -euo pipefail
NS=llm-serving
TIMEOUT=${TIMEOUT:-1800s}

scale() { kubectl -n "$NS" scale deploy "$1" --replicas="$2" >/dev/null; echo "  $1 -> $2"; }
replicas() { kubectl -n "$NS" get deploy "$1" -o jsonpath='{.spec.replicas}'; }
wait_ready() { echo "  waiting for $1..."; kubectl -n "$NS" rollout status deploy "$1" --timeout="$TIMEOUT"; }
# Wait until no pod of the given app/gpu holds the GPU any more.
wait_gone() { kubectl -n "$NS" wait --for=delete pod -l "$1" --timeout=300s >/dev/null 2>&1 || true; }

# Only one ComfyUI at a time: comfyui.example.com load-balances over app=comfyui.
to_video() { # gpu-label comfy-deploy vllm-deploy other-comfy
  if [ "$(replicas "$4")" != "0" ]; then
    echo "  $4 is running; returning its GPU to vLLM first"; "$0" llm >/dev/null
  fi
  if [ "$1" = rtx3080ti ]; then scale llamacpp-qwen4-3080ti 0; wait_gone "app=llamacpp-qwen4,gpu=$1"; fi
  scale "$3" 0; wait_gone "app=vllm-architect,gpu=$1"
  scale "$2" 1; wait_ready "$2"
  echo "Open https://comfyui.example.com"
}

case "${1:-status}" in
  video)
    echo "3080 Ti: vLLM (Qwen3-14B) -> ComfyUI; 3090 keeps serving Qwen3.8"
    to_video rtx3080ti comfyui-3080ti vllm-architect-3080ti comfyui-3090
    ;;
  video-3090)
    echo "3090: vLLM (Qwen3.8 27B) -> ComfyUI. vllm-service has no backend until you switch back!"
    to_video rtx3090 comfyui-3090 vllm-architect-3090 comfyui-3080ti
    ;;
  qwen4)
    echo "3080 Ti: vLLM (Qwen3-14B) / ComfyUI -> llama.cpp Qwen4-35B-A3B; 3090 keeps serving Qwen3.8"
    scale comfyui-3080ti 0; scale vllm-architect-3080ti 0
    wait_gone "app=comfyui,gpu=rtx3080ti"; wait_gone "app=vllm-architect,gpu=rtx3080ti"
    scale llamacpp-qwen4-3080ti 1; wait_ready llamacpp-qwen4-3080ti
    echo "Endpoint: https://agent.example.com/v1 (model qwen4-35b-a3b-abliterated)"
    ;;
  llm)
    echo "ComfyUI / Qwen4 -> vLLM"
    scale comfyui-3090 0; scale comfyui-3080ti 0; scale llamacpp-qwen4-3080ti 0
    scale vllm-architect-3090 1; scale vllm-architect-3080ti 1
    echo "  waiting for vLLM to load models..."
    kubectl -n "$NS" rollout status deploy vllm-architect-3090 --timeout="$TIMEOUT"
    kubectl -n "$NS" rollout status deploy vllm-architect-3080ti --timeout="$TIMEOUT"
    ;;
  status)
    kubectl -n "$NS" get deploy vllm-architect-3090 vllm-architect-3080ti comfyui-3090 comfyui-3080ti llamacpp-qwen4-3080ti
    ;;
  *) echo "usage: $0 video|video-3090|qwen4|llm|status" >&2; exit 1 ;;
esac
