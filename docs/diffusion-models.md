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

## Krea-2 Turbo（T2I，PRO6000 已部署）

* Krea，12.9B 单流 MMDiT（Qwen3-VL-4B 编码器 + Qwen-Image 系 VAE），8 步蒸馏
* 仓库: **ModelScope `krea/Krea-2-Turbo`**（官方 org 镜像，与 HF 官方仓库同布局；
  HF 直连 `krea/Krea-2-Turbo` gated 需申请，`unsloth/Krea-2-Turbo` 为非 gated 第三方镜像）
   - 选 ModelScope 的原因: PRO6000 出口实测 huggingface.co 不通、hf-mirror 单连接
     2.1MB/s，ModelScope 单连接 9MB/s、4 并行 ~38MB/s（34G 约 15min）
   - ⚠️ 仓库内含两套 DiT 存放（内容相同）：`transformer/` 分片（SGLang 用）
     和 `turbo.safetensors` 单文件（官方 OSS 代码用）——**排除单文件，省 24.5G**

```
# ModelScope 文件 URL 直下（resolve/master/<path>），wget -c 断点续传
# 3 transformer 分片 + text_encoder 并行拉，其余小文件补齐
hf download --local-dir /data/huggingface-downloads/Krea-2-Turbo \
  krea/Krea-2-Turbo --exclude "turbo.safetensors"   # 若 modelscope CLI 可用
```

* 落位: PRO6000 `/data/huggingface-downloads/Krea-2-Turbo/`（~34G：
  DiT 24.5G + 编码器 8.3G + VAE 0.5G，BF16，18 文件）
* 用法: SGLang Diffusion 原生 `Krea2Pipeline`（sglang ≥0.5.13；本环境 0.5.23），
  8 步 / guidance 1.0；参考 H200 单图 1.56s、峰值显存 37.5G → 96G 单卡全驻留
* **2026-12-01 PRO6000 冒烟通过**（RTX PRO 6000 Blackwell，GPU 0）:
  1024² / 8 步端到端 **14.5s**（denoise 均 1.31s/step + decode 1.2s），
  峰值显存 **37.1G**（与 H200 基准一致），attention=torch_sdpa，
  text_encoder 走原生 host mmap（"performance may be sub-optimal" 提示，
  编码仅 0.7s，无感）。出图照片级，prompt 遵循准确。
  ⚠️ sglang-cuda 环境需 diffusion extra（addict/diffusers/cache-dit 等 21 包）：
  本地 pixi.toml 已加 `extras = ["diffusion"]`（84960f7），PRO6000 环境暂以
  pip 补齐，仓库同步后重建环境即正
* llama-swap 接入: `config/llama-swap-config-PRO6000.yaml` 条目
  `krea-2-turbo`（group4，GPU 0，固定端口 16101 + 显式 proxy，
  OpenAI `/v1/images/generations`）
* **2026-12-02 经 llama-swap 端到端验证通过**：冷启动请求 43s 返回出图
  （OpenAI 格式，`file_path` 落盘 `outputs/`），出图见 `tests-pics/krea2-via-llama-swap.jpg`
* 端口分配/broker/reload 重启等接入坑见 `docs/llama-swap.md`「T2I 接入要点」

### 官方风格 LoRA（krea org，9 个，各 447MB）

`huggingface.co/collections/krea/krea-2-loras`（2026-06-23，开放权重发布次日）：
retroanime（下载 3.5K，触发词 `Purple retro anime style`）、darkbrush、
softwatercolor、dotmatrix、sunsetblur、neondrip、rainywindow、vintagetarot、
kidsdrawing。

* 推理挂 Turbo（`transformer.load_lora_adapter`），训练在 RAW 上；
  LoRA 权重 1.0、8 步、guidance 0.0
* SGLang 支持已确认并实测通过（2026-12-03）：`Krea2Pipeline` 继承 `LoRAPipeline`；
  端点带 `/v1` 前缀（源码 `common_api.py` router prefix，**不是**裸 `/set_lora`）：
  ```
  # llama-swap 不转发无 model 字段的控制端点，需直连上游端口（krea=16101）
  curl -X POST http://127.0.0.1:16101/v1/set_lora -H 'Content-Type: application/json' -d '{
    "lora_nickname":"retroanime",
    "lora_path":"/data/huggingface-downloads/Krea-2-LoRAs/retroanime.safetensors",
    "target":"all","strength":1.0}'
  # 之后正常 POST /v1/images/generations，prompt 带上触发词
  #   （retroanime: "Purple retro anime style"）
  # 换风格=再 POST 一次 /v1/set_lora（热切换已实测，无需重启，5.8-9.9s/图无减速）
  ```
* **9 个官方 LoRA 已全部落 PRO6000**: `/data/huggingface-downloads/Krea-2-LoRAs/`
  （ModelScope `krea/Krea-2-LoRA-<style>`，各 469MB；实测 retroanime/darkbrush
  两例风格正确，出图见 `test-results/tests-pics/krea-*-lora.png`）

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

---

## MiniMax-H3（视频+音频，PRO6000 已验证）

* 33B dense（~13B AdaLN 分支纯推理可不加载，官方 README 架构声明），
  视频+音频联合生成，768 短边 / 24fps / 32kHz 立体声，时长 4–15s
* 权重组合（2026-12-02 落地，单卡 96G 首跑方案；官方 README + SGLang
  cookbook 双重依据，官方仅发布 BF16、量化文件为 Comfy-Org 社区重打包）:
   - DiT: `Comfy-Org/MiniMax-H3` → `diffusion_models/minimax_h3_fl2va_pruned_int8_convrot.safetensors` (20.97GB)
   - 文本编码器: 同仓库 `text_encoders/qwen3vl_32b_minimax_h3_nvfp4_awq.safetensors` (15.69GB)
   - video/audio VAE + 骨架配置（含自定义 VAE 代码）: 官方 `MiniMax/MiniMax-H3`
     `FL2VA/video_vae/source/model.safetensors` (10.4GB) + `FL2VA/audio_vae/` + config/tokenizer
   - 落位: `/data/huggingface-downloads/MiniMax-H3/`（**无根 model_index.json**，
     FL2VA/ 子目录布局）+ `MiniMax-H3-comfy/`（量化 DiT/TE）
   - SGLang 覆盖: `--transformer-weights-path` + `--component-weights-paths.text_encoder`，
     **不加** `--quantization`（权重自描述）；CC 12.0 走原生 INT8 ConvRot JIT
* **2026-12-02 实测**（RTX PRO 6000 单卡，SGLang 0.5.23）:
   - 服务 130s 就绪（含 warmup 2 步 64.7s）
   - 5s 1344×768：denoise 406s（8.1s/step）+ 解码 5.7s，端到端 **423s（~7min）**
   - 10s 同规格：denoise 1377s（27.5s/step）+ 解码，端到端 **1421s（~24min）**
     —— full attention 二次方缩放（帧数 ×1.94 → 步时 ×3.4），官方稀疏注意力未开源
   - **官方 A/B 通过**：官方 `reproducible-768p-t2va-request.sh`（三字段
     Context-IR prompt、seed 0、50 步默认）原样打本地服务，与官方参考片
     `assets/t2va.mp4` 帧级对比（`tests-pics/frame_{official,ours}_{a,b}.png`、
     `h3-ab-*.mp4`）：构图/人物/服饰/光影高度一致，无可见量化伪影；
     规格一致 h264 1344×768 + AAC 32kHz 立体声 10.125s
* ⚠️ 合规：minimax-h3-community-license，**开放权重地域限定 EU/UK/韩/US**，
  其他地区商用需 form 申请（platform.minimax.io/h3-license）；本地研发无碍
* ⚠️ 运行依赖：ffmpeg + ffprobe（sglang-cuda 环境已含，b0be333）
* llama-swap 已接入：`minimax-h3` 条目（group4，端口 16103 + broker 16104、GPU 0），`/v1/videos`
  异步 job API（POST 提交 → GET /v1/videos/{id} 轮询 → GET /content 取 mp4）

---

## Qwen-Image 2.1 Turbo（T2I，PRO6000 已验证）

* 阿里，~7B 单流 DiT（2.1 代较初代 20B 大幅瘦身：Q8 GGUF 仅 7.6GB）+
  Qwen3-VL-8B-Instruct 文本编码器 + 2.1 专用 VAE；**文字渲染最强档**，
  8 步蒸馏（sigmas 预设）
* 精度决策（2026-12-03，用户定）：**F16-only**——96G 卡上量化零收益
  （整链 F16 仅 ~23G）；base（50 步质量版）放弃；Q8_0 denoiser 不留对照。
  TE 用 Q8_0 即可（sd.cpp 官方文档档位；有实测警告 TE 降到 Q4 会明显漂移）
* 权重（hf-mirror/ModelScope 均可，落位
  `/data/huggingface-downloads/Qwen-Image-2.1-Turbo/`）：
   - `unsloth/Qwen-Image-2.1-Turbo-GGUF` → `qwen-image-2.1-turbo-F16.gguf`
     = 14,230,275,904 B（选择依据：unsloth 该系 GGUF 下载量第一，
     README 带 LPIPS 质量阶梯；AtomicChat/leejet 为次选/回退）
   - `Qwen/Qwen3-VL-8B-Instruct-GGUF` → `Qwen3VL-8B-Instruct-Q8_0.gguf`
     = 8,709,519,456 B（sd.cpp 官方文档点名的 Qwen 官方仓库；
     配套 `mmproj-*.gguf` 752MB 为图像编辑预留，未下载）
   - `Comfy-Org/Qwen-Image-2.1` → `vae/qwen_image_2.1_vae_bf16.safetensors`
     = 675,509,688 B（2.1 VAE 与初代/Wan2.2 VAE 不通用）
* **2026-12-03 PRO6000 实测**（sd.cpp CUDA，sdcpp-cuda 环境）:
   - `sd-cli`：1024²/8 步 **6.6s**（中文海报三层文字全对，见
     `test-results/tests-pics/qwen-image-2.1-turbo-test.png`）
   - `sd-server` + OpenAI `/v1/images/generations`：**4.4s**，b64 直回
     （"重庆森林/面馆"霓虹中文全对，`...-server-test.png`）
* 标准参数：`--steps 8 --cfg-scale 1.0 --sampling-method euler
  --sigmas qwen-image-2.1-turbo`（sigmas 是启动参数，非 SDAPI body 字段）
* llama-swap: `config/llama-swap-config-PRO6000.yaml` `qwen-image-2.1-turbo`
  （group4，端口 16105 + 显式 proxy，GPU 0）——**本地已提交，待维护窗口推送**
* ⚠️ **Blackwell 构建要求**：sd.cpp 的 CUTLASS 内核必须用
  `-DCMAKE_CUDA_ARCHITECTURES=native` 编译（上游 issue #2345：SD 目标默认
  sm_75 → sm_120 上 cp.async 桩崩溃；修复过程与验证见 docs/sd.cpp.md）
