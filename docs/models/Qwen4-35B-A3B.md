# Qwen4-35B-A3B

|      |      |
| ---- | ---- |
| 状态 | 待上线（2026-12-04 发布，Qwen4 开放系列首模型，Apache 2.0）。当前 vLLM / llama.cpp pin 均早于 Qwen4 支持，环境升级是前置条件（见「环境就绪度」） |
| 权重 | 官方 BF16 / FP8（vLLM：GPU 39.7G + host 20.5G）；官方 GGUF Q4_K_M 36G / Q6_K 51G / Q8_0 59.4G + MTP sidecar；Unsloth Dynamic 21 档（3-bit ~18G RAM）。下载记录待补 `docs/models.md` |
| 平台 | PRO6000（8×96G） |
| 测试版本 | vLLM 0.35.0rc1.dev85+gcd1ee5c4b（commit 2026-12-02，含 QFN `qwen4_exp`、**不含** Qwen4Moe #71659）；llama.cpp b12801（2026-11-26，**不含** #33626） |
| 资源占用 | 规划条目：vLLM FP8 单卡（GPU ~40G + RAM ~21G）；llama.cpp Q8_0 全显存 ~60G（96G 卡有余量） |

> 命令约定：`${PORT}` 由 llama-swap 加载时分配；`${env.HOME}` = `/home/shmilee`。
> 本文为**上线前初建快照**：无实测条目；cmd 按官方 recipe / 官方卡整理，仅作参考，
> 不是运行源（登记入 config 后以 config 为准）。

## 模型概览

Qwen3.8-Flash-Next 架构的产品化（QFN 是 2026-08 预览）。多模态 MoE：
文本 / 图像 / 视频进，文本出。

* 主干 35B，每 token 激活 ~3B（HF blog 口径 ~3.8B）；发布张量共 56.8B，
  其中 n-gram 表（PLE/engram）20.5B + 1 层 MTP 头 2B 单列、不计入 35B
* 40 层 = 10 × (3 × Gated DeltaNet → 1 × Qwen Sparse Attention)；
  256 专家 top-8 + 1 shared，expert ff 512
* QSA：16Q / 2KV，head_dim 256，indexer MQA 4Q/1KV（budget 512 blocks / 2048 tokens）；
  GDN：32V / 16QK 头，head_dim 128
* Gated Residual（hyper-connection）：4 分支，bottleneck rank 256
* 原生上下文 1,048,576；线性注意力使 KV 极小（vLLM NVFP4 KV 为 QAT 原生，
  比 BF16 K/V 小 ~3.6×），长上下文是本模型卖点
* tokenizer `qwen4`（官方参考实现，`trust_remote_code=True` + tiktoken）；
  `config.json`：`model_type=qwen4_moe`，
  `architectures=[Qwen4MoeForConditionalGeneration]` —— **与 QFN 的
  `qwen4_exp` 是不同 model_type，框架支持是独立事项**
* thinking：`reasoning_effort` = `xhigh` / `high`（默认）/ `low` / `off`
  （`enable_thinking=False` ≡ off；多轮 agent 任务降 effort 未必省总时长，官方提示）
* 官方采样：thinking `temp=1.0, top_p=0.95, top_k=20, min_p=0.0,
  presence_penalty=0.0`；non-thinking `temp=0.7, top_p=0.8, top_k=20,
  presence_penalty=1.5`

### 官方 benchmark（模型卡图；Terminal-Bench / FrontierCode / AA-Briefcase /
AutomationBench 引自 Artificial Analysis，APEX 引自 Mercor）

| Benchmark | Qwen4-35B-A3B | Qwen3.8-Flash-Next | Qwen3.8-27B | Inkling-2-Mini |
| --- | --- | --- | --- | --- |
| DeepSWE v1.1 | **61.8** | 58.7 | 42.2 | 48.2 |
| Terminal-Bench 4.1 | 21.2 | 24.2 | 5.6 | 5.6 |
| FrontierCode-AA 2.0 | 16.1 | 27.1 | 14.9 | 15.1 |
| NL2Repo | 51.7 | 48.1 | 42.3 | 41.8 |
| Work360 | 42.9 | 43.7 | 37.1 | 30.4 |
| APEX-Agents v1.1 | 59.0 | 61.0 | 47.5 | 50.9 |
| AA-Briefcase v1.1 (Elo) | 1486 | 1567 | 1391 | 1263 |
| AutomationBench-AA | 57.9 | 55.9 | 48.2 | 41.8 |
| HealthBench Professional | 47.4 | 34.8 | 29.8 | 45.7 |
| GPQA | 86.9 | 91.7 | 89.2 | 86.9 |
| ChartoGraphy | 27.8 | 24.6 | 27.8 | 22.1 |
| VideoIndex | 52.9 | 51.4 | 51.9 | 44.0 |

综合：12 项中对 27B 胜 10、对 Flash-Next 胜 6；弱于 Flash-Next 的集中在
FrontierCode / Terminal-Bench / GPQA / AA-Briefcase。第三方（Artificial
Analysis）Intelligence Index 25 分、<5B active 参数模型第一，单任务成本
~$0.55（约 27B 的 1/6）。

## 检查点

| 形态 | 来源 | 大小 | 备注 |
| --- | --- | --- | --- |
| BF16 | `Qwen/Qwen4-35B-A3B` | GPU 72.7G + host 41G | HF 张量 56.8B；vLLM recipe 有 bf16 变体 |
| FP8 | `Qwen/Qwen4-35B-A3B-FP8` | GPU 39.7G + host 20.5G | recipe 默认；NVFP4 KV（QAT）+ FP8 indexer KV |
| GGUF Q8_0 | `ggml-org/Qwen4-35B-A3B-GGUF` | 59.4G（engram 表 21.8G 按需懒读） | KLD 0.0359 vs BF16（top-1 94.0%）；`hc_*`/`ssm_*`/`ple_conv1d` 保持 BF16（KLD 再降 25-29%） |
| GGUF Q6_K | 同上 | 51.0G（表 21.8G） | KLD 0.0479（92.9%） |
| GGUF Q4_K_M | 同上 | 36.0G（表 14.1G，imatrix 校准） | KLD 0.1252（87.9%） |
| MTP sidecar | 同上 | BF16 3.76G / Q8_0 2.02G / Q4_K_M 1.29G | `--spec-type draft-mtp --spec-draft-n-max 3`，官方实测 M5 Q4 提速 22% |
| mmproj | 同上 | 903M（BF16） | 视觉编码器 |
| Unsloth Dynamic | `unsloth/Qwen4-35B-A3B-GGUF` | 21 档；3-bit 总 RAM ~18G | UD-Q4_K_XL：准确率 95.0%（BF16 95.3%）、KLD 0.0375；engram 可 SSD mmap 换档 |

## 环境就绪度（2026-12-04 上线前评估）

| 环境 | 当前 pin | Qwen4-35B-A3B | 结论 |
| --- | --- | --- | --- |
| vllm-cuda | 0.35.0rc1.dev85+gcd1ee5c4b（per-commit wheel，commit 2026-12-02） | ❌ | Qwen4Moe 在 vLLM PR **#71659**（12-03 提交，12-04 仍 open，未进 main）；最新 stable v0.34.0（11-16）也早于发布。registry 现只有 `Qwen4Exp*`（QFN），加载新 checkpoint 会报 `architectures ['Qwen4MoeForConditionalGeneration'] are not supported`。#71659 内容：qwen4_moe config、NVFP4 KV（QSA 层）、qwen4 reasoning/tool parser（Py+Rust）、NVIDIA 核调优（含本卡 SM120）。**在役 QFN 条目不受影响** |
| llamacpp-cuda | b12801（2026-11-26） | ❌ | 缺 `model: qwen4`（#33626，2026-12-03 18:18 合入：qwen4 tokenizer、MTP sidecar、官方 GGUF 元数据/PLE 分片）。b12801 有 `qwen4exp`（QFN）但跑不了新 checkpoint。最新 **b12977**（12-04）已含，重建即可 |
| sglang-cuda | >=0.5.23,<0.6（PyPI） | ⚠️ | Qwen4 day-0 在 main（cookbook 12-04 修订已合）；PyPI 最新 **1.0.0**，超出 pin 范围，torch 2.14.1+cu130 的 pin 也要重评。可选项，不是上线路线 |
| strata-cuda | v0.2.20（2026-11-22） | ❌ | 仅未合并社区 PR #7774（12-04 提交，3×V100 验证：UD-Q4_K_M q4_lite 104.3 t/s、1M ctx 可跑、MTP 接受率 40.3%、decode +15~27%）；等合并 + 发版 |
| maya-cuda | v1.1.76 | N/A | DeepSeek 引擎（maya-ds4），不接 Qwen4 |

## 规划条目（未登记）

命名按 `<家族>-<量化>-<上下文>`：家族 `qwen4-35b-a3b`。

### qwen4-35b-a3b-fp8-1m（主线规划：vLLM FP8，单卡 TP1，1M）

cmd 参考（官方 recipe `hardware=rtx_pro_6000` 按本仓库风格展开；
**当前 pin 跑不了，前置是「环境就绪度」的 vLLM 升级**）：

```
pixi run -m ${env.HOME}/local-llama -e vllm-cuda vllm serve \
  /data/huggingface-downloads/Qwen4-35B-A3B-FP8 \
  --host 127.0.0.1 --port ${PORT} \
  --trust-remote-code \
  --enable-prefix-caching \
  --tensor-parallel-size 1 \
  --max-model-len auto \
  --disable-flashinfer-autotune \
  --kv-cache-dtype nvfp4 \
  --attention-config.indexer_kv_dtype fp8 \
  --enable-auto-tool-choice \
  --tool-call-parser qwen4 \
  --reasoning-parser qwen4 \
  --speculative-config '{"method":"mtp","num_speculative_tokens":3,"index_share_for_mtp_iteration":true}' \
  --enable-per-request-metrics \
  --enable-prompt-tokens-details \
  --per-request-spec-decode-metrics summary
# env: CUDA_VISIBLE_DEVICES=<待定>, VLLM_USE_RUST_FRONTEND=1
```

* vLLM 的 qwen4 parser 里关思考值是 `"none"`（模型卡写 `"off"`，vLLM 映射差异）
* vLLM 官方 12-04 已发 `vllm/vllm-openai:qwen4` docker 镜像（x86_64-cu132，
  与本机 CUDA 13.2 栈匹配）；升级窗口期可作临时桥梁，但偏离 pixi wheel 流程
* 外部参考实测（LocalMaxxing @puretensor，**同卡** BF16 + MTP，2026-12-04）：
  c1 decode 185.8 t/s（0 ctx）~ 175.2（128K ctx），c4 454.8，c16 1066.3，
  c32 1604.9（0 ctx）；prefill ~20-22K t/s（8K ctx TTFT 373ms）。
  FP8 权重更小、NVFP4 KV 长上下文并发余量更大，decode 预期不低于该值
* 4 卡 TP4 参考：c1 268-298 t/s、prefill 9.2K t/s（PCIe TP4 有开销）

### qwen4-35b-a3b-q8（备选规划：llama.cpp 官方 Q8_0，单卡全显存）

cmd 参考（llama.cpp 重建 ≥b12977 后；MTP 用 `-hf` 自动带 sidecar）：

```
pixi run -m ${env.HOME}/local-llama -e llamacpp-cuda llama-server \
  -hf ggml-org/Qwen4-35B-A3B-GGUF:Q8_0 \
  --spec-type draft-mtp --spec-draft-n-max 3 \
  --port ${PORT} \
  --n-gpu-layers all --device CUDA0 \
  --ctx-size 262144
# engram 表默认 --lazy-mode auto 驻磁盘按需读；全显存用
#   -ot per_layer_token_embd=GPU
```

* Q8_0 59.4G + mmproj 0.9G + KV，96G 卡全显存（含表）有余量，近无损
  （KLD 0.0359），单用户负载最轻、无 Docker 依赖
* 外部参考（同 1.79TB/s 带宽档 RTX 5090）：UD-Q4_K_XL+MTP 224 t/s；
  B200 官方 Q8 tg128 152.5 t/s。本卡 Q8 预期同量级（150-250 t/s），待实测
* 高并发吞吐弱于 vLLM 路线，定位单用户 / 交互备用

## 决策记录

* 2026-12-04 Qwen4-35B-A3B 发布（12-04 02:06 UTC，权重 + Apache 2.0）。
  评估结论：上线主线 vLLM FP8 单卡（官方 rtx_pro_6000 recipe + 同卡外部实测
  185 t/s@BF16），备选 llama.cpp Q8_0 全显存（官方 GGUF + MTP 开箱）；
  strata 等 #7774 合并，SGLang 等 PyPI 版本对齐，Maya 不涉及。
  当前 vllm-cuda（commit 12-02）与 llamacpp-cuda（b12801，11-26）均早于
  Qwen4 支持，**升级前置**：
  vLLM 按既有 per-commit wheel 策略，待 #71659 合入 main 后 pin 下一个
  CI 全绿 commit（四处同改：`vllm` version + `VLLM_WHEEL_{COMMIT,VERSION,SHA256}`
  → `scripts/vllm-download-wheel.sh` → `pixi lock`）；
  llama.cpp 重建到 b12977（或更新 b-tag）。

## 相关

* 权重：`Qwen/Qwen4-35B-A3B`（BF16）/ `Qwen/Qwen4-35B-A3B-FP8` /
  `ggml-org/Qwen4-35B-A3B-GGUF`（官方 GGUF + MTP sidecar + mmproj）/
  `unsloth/Qwen4-35B-A3B-GGUF`（Dynamic 21 档 + engram 换档）
* 官方：HF day-0 blog `huggingface.co/blog/qwen4`；
  vLLM recipe `recipes.vllm.ai/Qwen/Qwen4-35B-A3B?hardware=rtx_pro_6000`；
  SGLang cookbook（docs.sglang.io）；Unsloth 运行指南（unsloth.ai/docs/models/qwen4）
* 版本支持跟踪：vLLM PR #71659（open）、llama.cpp PR #33626（merged 12-03）、
  Strata PR #7774（open）
* 后端文档：`vllm.md`（版本策略 / 长上下文要点）、`llama.cpp.md`、
  `strata.md`、`maya.md`
* 同架构先行：`Qwen3.8-Flash-Next.md`（qwen4_exp；在役条目的参数风格参照）
