# diffusion 模型（文生图 / 视频）

文字生成图片（T2I）与视频生成模型的下载记录和本地落位。
语言模型（LLM）的下载记录在 [`docs/models.md`](models.md)，互不混放。

## 机器约定

| 机器 | models_dir | 引擎 | 精度取向 |
| ---- | --------- | ---- | -------- |
| PRO6000（8×96G Blackwell） | `/data/huggingface-downloads` | SGLang Diffusion（主力）/ sd.cpp（对照） | BF16 全精度为主 |
| T14p（Intel Arc 集显） | `/media/Data/huggingface-models` | sd.cpp（Vulkan） | GGUF 量化（Q4/Q5 档） |

---

## Z-Image Turbo（T2I，T14p 已部署）

* 阿里通义，6B 单流 DiT，8 步蒸馏，Apache 2.0
* 权重（GGUF 三件套）:
   - <https://huggingface.co/unsloth/Z-Image-Turbo-GGUF>, `z-image-turbo-Q4_K_M.gguf`
   - <https://huggingface.co/unsloth/Qwen3-4B-Instruct-2507-GGUF>, `Qwen3-4B-Instruct-2507-Q4_K_M.gguf`（文本编码器）
   - <https://huggingface.co/black-forest-labs/FLUX.1-schnell>, `ae.safetensors`（VAE）

```
hf download --local-dir ./Z-Image-Turbo hf://unsloth/Z-Image-Turbo-GGUF/z-image-turbo-Q4_K_M.gguf
hf download --local-dir ./Z-Image-Turbo hf://unsloth/Qwen3-4B-Instruct-2507-GGUF/Qwen3-4B-Instruct-2507-Q4_K_M.gguf
hf download --local-dir ./Z-Image-Turbo hf://black-forest-labs/FLUX.1-schnell/ae.safetensors
```

* 落位: T14p `/media/Data/huggingface-models/Z-Image-Turbo/`
* 用法: sd.cpp，llama-swap 条目见 `config/llama-swap-config-T14p.yaml`
  （`Z-Image-Turbo`，SDAPI txt2img），实测配方见 [`docs/sd.cpp.md`](sd.cpp.md)

---

## Krea-2 Turbo（T2I，PRO6000 部署中）

* Krea，12.9B 单流 MMDiT（Qwen3-VL-4B 编码器 + Qwen-Image 系 VAE），8 步蒸馏
* 仓库: **`unsloth/Krea-2-Turbo`**（官方 `krea/Krea-2-Turbo` 的完整镜像，
  文件树逐文件一致；官方仓库 gated，申请通过后可直接换用，布局相同）
   - 月下载 437K（官方 86.8K），2026-08-05 更新
   - ⚠️ 第三方镜像，文件清单/大小已核对，未逐字节校验 hash
* 仓库内含两套 DiT 存放（内容相同）：`transformer/` 分片（SGLang 用）
  和 `turbo.safetensors` 单文件（官方 OSS 代码用）——**排除单文件，省 24.5G**

```
hf download unsloth/Krea-2-Turbo \
  --local-dir /data/huggingface-downloads/Krea-2-Turbo \
  --exclude "turbo.safetensors"
```

* 落位: PRO6000 `/data/huggingface-downloads/Krea-2-Turbo/`（~33.2G：
  DiT 24.46G + 编码器 8.26G + VAE 0.47G，BF16）
* 用法: SGLang Diffusion 原生 `Krea2Pipeline`（sglang ≥0.5.13），
  8 步 / guidance 1.0；参考 H200 单图 1.56s、峰值显存 37.5G → 96G 单卡全驻留

* 许可证: **Krea 2 Community License**（非 Apache）——商用需 <$1M 年营收
  且 <50 席位；对外部署强制要求内容过滤（协议 §4.2）。本地研发使用无碍，
  产品化前须法务确认。
* 官方 gate 申请: huggingface.co/krea/Krea-2-Turbo（Name/Email/Company
  + 同意社区许可证与 AUP）

---

## 视频（规划中）

* **MiniMax-H3**（33B dense，视频+音频一体，2026-08-03 开放权重）：
  SGLang Diffusion 原生 pipeline；pruned INT8 权重 ~42.5G（全精 BF16 更大），
  96G 单卡可驻留。下载记录届时补在本节。
