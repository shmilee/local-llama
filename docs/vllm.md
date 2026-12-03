# vLLM 要点

环境：pixi `vllm-cuda`（PyPI vLLM + torch cu130，工具链自包含）。
安装与验证见 `docs/pixi-environments.md`。
recipe 参考: <https://recipes.vllm.ai/Qwen/Qwen3.8-27B?hardware=rtx_pro_6000>

## 版本策略（commit 预编译 wheel，2026-12-03 起）

vllm-cuda 不再 pin PyPI 稳定版：选 vLLM main 上 **CI 全绿的 commit**，用
wheels.vllm.ai 的官方预编译 wheel（BuildKite 每次 push 到 main 自动构建，
非 GitHub Actions；per-commit 路径存 S3，不随 /nightly 滚动删除）。
**下载机制**：`scripts/vllm-download-wheel.sh` 把 wheel 预置到 `download/`
（幂等 + sha256 校验 + 断点续传，可走 http_proxy——直连 S3 在国内不稳），
feature 级 `find-links = [{ path = "download" }]` 本地解析，lock 记录
`./download/...` 相对路径（可移植，与 workspace 级 torch 镜像 find-links
并集合并）——pixi install/run 全程不碰 S3。
升级 = 选新 commit → 改四处（version pin + activation 的
VLLM_WHEEL_{COMMIT,VERSION,SHA256}）→ 跑下载脚本 → `pixi lock`。
原 vllm-nightly 独立环境（inkling2 专用）已并入 vllm-cuda 并退役。

* 当前 pin（2026-12-03 选）：`0.35.0rc1.dev85+gcd1ee5c4b`（commit
  `cd1ee5c4b`，CI 33 checks 全绿；0.35 dev 线，含 inkling2 完整包）。
  版本号 = setuptools-scm：`<最近 tag>.dev<距 tag 提交数>+g<short sha>`。
* torch 系 cu132 栈（官方构建口径，wheel 内扩展要求 nvidia runtime ≥13.2，
  cu130 栈不兼容）：`torch==2.14.0+cu132 / torchaudio==2.11.1+cu132 /
  torchvision==0.29.2+cu132 / torchcodec==0.17.0+cu132`。
* gcc/gxx 钉 15（cu132 的 nvcc 13.2.78 host_config 不支持 gcc 16，
  flashinfer JIT 实测 #error）。
* `flashinfer-python` 由 wheel METADATA pin（dev85 → 0.7.6）。
* `huggingface_hub>=2.0.0`（0.34 起的大版本跳 2.x）、`tokenizers>=0.23.3`、
  `mistral-common>=1.13.0`，由 vllm pin 自动带入。
* torch wheel 依赖的 `nvidia-*-cu13` pip 包自带 CUDA 运行时/头文件/nvcc，
  环境内不依赖系统 `/usr/local/cuda`，唯一系统依赖是 NVIDIA 驱动（`libcuda.so.1`）。
* 风险备注：commit wheel = 0.35 发布前代码（dev 线）；所选 commit CI 全绿，
  但无 release 级回归。0.35.0 稳定版上 PyPI 后建议迁回稳定版。

## vLLM 0.34 升级注意事项（官方 release notes 核对）

对照 [v0.34.0 release](https://github.com/vllm-project/vllm/releases/tag/v0.34.0)
的 "Before you upgrade" 逐条核对，与本部署相关的：

* **Extensible KV cache 默认开启，`gpu_memory_utilization` 缺省 1.0**（#56492）：
  KV 池按 CUDA graph 捕获 + warmup 后的**实际空闲显存**计算（而非估算），
  官方建议**不再显式设 `--gpu-memory-utilization`**；对保留 ≥1G 的显式
  (0.8,1.0) 值会打 warning。trade-off：高并发（conc 128，H200 实测）单 token
  decode 延迟可能 +6–18%；`--no-enable-extensible-kv-cache` 可退回旧行为。
  **本部署是共享 GPU：config 保留原 gmu（27B-1M 0.9 / Flash-Next 0.95）
  限制占用**——0.34 打 warning 但生效，同卡 A/B 实测对速率零影响、仅
  KV 池 -13%（见下方「0.34 实测」）；独占卡可去掉 gmu 换 +10.6% KV 池。
* **默认 `--block-size` 16 → 64**（#63231）：显式指定仍优先生效。本部署两个
  vLLM 模型都是 mamba 混合（GDN），块大小由 mamba 状态自动抬到 1600，
  默认值变化无影响；`--prefix-match-unit 64` 仍整除 1600。
* **Model Runner V1 移除**（#63373）：`VLLM_USE_V2_MODEL_RUNNER` 设非 1 值
  直接启动失败；本部署未使用该变量。
* **Marlin W4A8（INT8/FP8 activation）路径移除**（#65542）：此类 checkpoint
  改用 `--quantization humming` + `VLLM_HUMMING_INPUT_QUANT_CONFIG`（替代
  `VLLM_MARLIN_INPUT_DTYPE`）。本部署 NVFP4 走 `--quantization modelopt`
  （changelog 中 ModelOpt NVFP4 仍在演进，如 CSF 压缩 scale #64312），
  理论不受影响——Flash-Next dummy 启动实测确认。
* **NUMA best-effort 自动绑定默认开启**（#61258），`--no-numa-bind` 可关：
  Flash-Next 条目外层已有 `numactl --cpunodebind=1`，vLLM 的自动绑定应感知
  既有 affinity；实测观察启动日志有无冲突。
* QuTLASS/`fp_quant`、Keye-VL、ROCm 7.2 产物移除：均未使用。
* 性能亮点（1.95× decode、1.6× 吞吐、TTFT 1.24–1.40×）均标在
  GB200/GB300/H200/MI355X 上，**SM120（RTX PRO 6000）无专项提速**；
  通用项里 `idle sampler writes skipped`（#62748，small-batch decode
  ~10–11%）对单用户场景可能有小幅 decode 收益，见下方实测。

## 0.34 实测（2026-11-24，PRO6000 x8）

### Qwen3.8-27B-FP8 单卡 TP1（YaRN 1M + MTP3 + fp8 KV，A/B 同一配置）

| 指标 | 0.33（`--gpu-memory-utilization 0.9`） | 0.34（extensible KV，不设 gmu） | 变化 |
|---|---|---|---|
| KV 池 | 1,606,531 tokens | 1,777,604 tokens | **+10.6%** |
| 1M 并发 | 1.61x | 1.78x | +10.6% |
| prefill（109,166 tok 唯一 prompt） | TTFT 20.64s ≈ 5,290 t/s | TTFT 20.54s ≈ 5,314 t/s | **持平** |
| decode（streaming，MTP 生效） | 78.3 t/s | 81.2 t/s | **+3.7%** |

* SM120 无 prefill 提速，与 release notes 定位一致；decode 小幅上涨
  （方向与通用项 #62748 一致，幅度未达其宣称的 10–11%）。
* 实际收益是 KV 池 +10.6%（extensible KV 按 warmup 后真实空闲显存计算）。
* 0.34 默认显存占用贴近整卡（27B-1M 实测 ~95G）：**要限制占用**加回
  `--gpu-memory-utilization 0.9`（0.34 打 warning 但生效）或
  `--disable-extensible-kv-cache` 退回旧行为。同卡 A/B 实测（0.34，
  GPU4）：gmu 0.9 **对速率零影响**——prefill TTFT 20,976ms vs
  20,984ms（109k tok），decode 逐位相同 81.2 t/s；唯一代价是 KV 池
  1,777,604 → 1,547,433 tokens（-13%，1M 并发 1.78x → 1.55x）。
  0.34 官方 warning 原意：gmu 只在需要给「vLLM 测不到的显存」留余量时
  设（同卡其他进程、权重传输缓冲等）——共享 GPU 场景适用，独占卡建议
  不设。
* 启动变化：attention 候选变为 `['FLASHINFER', 'TRITON_ATTN']`；
  `VLLM_USE_BREAKABLE_CUDAGRAPH=1` 自动启用；单卡时 vLLM 自行
  `numactl --cpunodebind=<GPU 所在 node>`（best-effort，日志可查）。

### Flash-Next NVFP4 TP2（`--load-format dummy` 快速验证，生产 TP2 配置）

* 0.34 启动通过：`MARLIN NvFp4 MoE backend` ✓（W4A8 marlin 移除不影响
  modelopt NVFP4）、PLE 表 pinned CPU ✓、1M YaRN ✓、CUDA graph
  FULL+PIECEWISE ✓。
* KV 池：gmu 0.95（生产配置）dummy 实测 3,821,316 tokens（0.30 真实
  权重 3,819,165，基本一致）；不设 gmu 时 3,996,865。
* **速率（dummy 权重，计算路径与真实权重相同；TP2 无 MTP，同 0.30
  配置）**，2026-11-24 实测：

  | 指标 | 0.34（dummy） | 0.30 参考（真实权重，docs 旧数据） |
  |---|---|---|
  | prefill（109,166 tok 唯一 prompt） | TTFT 8.11s ≈ **13.5k t/s** | 8.5k–12.2k t/s（705k 深度尾部，不可直接比） |
  | decode（256 tok streaming，确定性） | **132.2 t/s** | ~117 t/s（**+13%**，跨两个版本） |

  * decode 提升来自 0.33/0.34 的通用优化（#62748 等），未单独对
    0.33 做 TP2 基线。
  * 待办（非本次范围）：0.34 移除了 marlin W4A8（0.30 时 TP2+MTP 失败
    的路径），TP2 下 MTP 是否可用值得单独验证——若可用，decode 还有
    进一步提升空间（参考 262k 单卡 MTP3 的 135.6 t/s）。
* `VLLM_PLE_CPU_OFFLOAD` **废弃**：0.34 报 unknown variable，PLE offload
  改为 `EngramConfig`（`--engram-config`），`cpu_offload` 默认 True
  （行为不变），config 已删该 env。
* 外层 `numactl --cpunodebind=1` 与 0.34 自动 NUMA 绑定不冲突：
  日志 `Automatic NUMA binding unavailable on this host; starting unbound`
  （进程已绑定时跳过）。
* **坑（非 0.34 bug）**：首次 dummy 启动失败且 worker 无 root-cause 栈
  （`WorkerProc initialization failed due to an exception in a background
  process`）——当时同一环境正有 pip 并发执行 `vllm download-kernels`
  替换 flashinfer 包。**引擎启动期间不要在同一环境跑 pip
  install/uninstall**。

## 启动参数（Qwen3.8-27B-FP8，单卡 96G TP1）

```
vllm serve <model> \
  --tensor-parallel-size 1 \
  --max-model-len 262144 \
  --kv-cache-dtype fp8 \
  --reasoning-parser qwen3
```

* `--reasoning-parser qwen3` 实际不可选：chat template 每个 assistant 轮以
  `<think>` 开头，不加它整个思考块会落在 `message.content` 里。
* MTP 投机解码：
  ```
  --speculative-config '{"method":"mtp","num_speculative_tokens":3}' --max-num-seqs 1016
  ```
  **`--max-num-seqs 1016` 必须同时给**：Qwen3.8-27B 是混合注意力模型
  （16 层全注意力 + 48 层 GDN 线性注意力），MTP 状态占显存后 Mamba cache
  blocks 只剩 1016，低于默认 max_num_seqs 1024 时 CUDA graph 捕获直接失败。
  MTP 接受率从 /metrics 的 `vllm:spec_decode_num_{draft,accepted}_tokens_total`
  读，吞吐本身区分不出 drafter 是否真的在工作。
* 思考强度：`chat_template_kwargs` 按请求或 `--default-chat-template-kwargs`
  全局，`{"enable_thinking": false}` 关闭思考，`{"reasoning_effort": "low"}`
  自适应思考（默认 xhigh）。
* 集群单卡实测（96G）：权重 ~28.5G，KV 池 ~170 万 tokens，
  262k 上下文可并发 6.5x。

### 长上下文（YaRN 1M）

Qwen3.8-27B 原生 262,144（模型卡），官方 recipe 支持用 YaRN 扩到 1,000,000。
配置见 `config/llama-swap-config-PRO6000.yaml` 的 `Qwen3.8-27B-vllm-1M` 条目。

```
VLLM_ALLOW_LONG_MAX_MODEL_LEN=1 vllm serve ${models_dir}/Qwen3.8-27B-FP8 \
  --max-model-len 1000000 \
  --hf-overrides '{"text_config":{"rope_parameters":{
    "mrope_interleaved":true,"mrope_section":[11,11,10],
    "rope_type":"yarn","rope_theta":10000000,"partial_rotary_factor":0.25,
    "factor":4.0,"original_max_position_embeddings":262144}}}' \
  --reasoning-parser qwen3
```

* `VLLM_ALLOW_LONG_MAX_MODEL_LEN=1` 必须，否则 vLLM 拒绝超过
  `max_position_embeddings`(262144) 的 `--max-model-len`。
* override 嵌在 `text_config` 下（2.4T 是扁平的），键名为 `rope_parameters`
  （模型卡新版写法，非 vLLM 老版的 `rope_scaling`）。
* `mrope_*` 字段说明该模型是多模态 RoPE（mRoPE）；`partial_rotary_factor`
  0.25 即只对 1/4 维度做旋转。
* `factor` 是**静态**缩放，与输入长度无关：仅在确实服务长 prompt 时启用；
  ~524K 负载可把 `factor` 降到 `2.0`。
* 显存：262k 实测 KV 池 ~170 万 tokens，1M 单请求可容纳（并发相应降为 ~1.7x）。
* 代价：YaRN 静态生效，短 prompt 同样受影响（模型卡原文 "potentially impact[s]
  performance on shorter texts"）。第三方评测（`malaiwah/Qwen3.8-27B-EXL3-K5K6-
  hydrated` 模型卡）报告 native-262k 与 1M-YaRN 的 mean top-20 KLD ≈ 1e-2
  （约 9× 启动本底，48 prompt 中 19 个贪心输出改变），其建议为默认仍服务 262k、
  长上下文另开端点。
* 速度：下降主要来自「上下文变长 / KV 填满」，与 factor 无关；据公开实测 1M 与
  512K 无本质差别（decode 随深度持续下滑，prefill 近似腰斩）。
* 参考：<https://recipes.vllm.ai/Qwen/Qwen3.8-27B>（Processing Ultra-Long Texts）。

## 前缀缓存（Mamba 混合模型的行为边界）

Qwen3.8-27B 是混合注意力模型（16 层全注意力 + 48 层 GDN 线性注意力）。
启用 prefix caching 时 vLLM 自动置 `mamba_cache_mode=align`，并把块大小抬到
1600 tokens（"attention page size >= mamba page size"，由 mamba 状态字节数
决定的内存最优值；不能用 `--mamba-block-size` 调小——attention 页会被
padding 到 mamba 页大小，浪费显存）。

* `--prefix-match-unit 64`：只控制前缀缓存键的**匹配粒度**（每 64 tokens 算
  一个 hash 键，允许在物理块内部命中），不控制 mamba 状态的存储频率。
  不设置时默认取 KV cache 各组块大小的 GCD（本模型 = 1600）。
  集群单卡实测同一 3828-token 长前缀的重复请求：默认命中 1600 tokens（42%），
  设 64 命中 3712（97%）——多轮对话场景每次请求少重算约 2100 tokens。
  开销仅为 hash 元数据（262k 序列约 4096 条），不影响显存与计算；
  取值须整除各组块大小（1600 % 64 = 0），否则启动时报错。
* mamba 状态检查点只在 prefill 分块边界与 prompt 末尾注册，且 vLLM 不缓存
  prompt 的最后一段（防截断污染）。因此：
  **短 prompt（不足 2 个完整 64-token 单元，约 <128 tokens）的重复请求
  无法命中前缀缓存**——`cached_tokens=0`、日志 hit rate 恒 0%，属预期行为；
  长共享前缀（多轮对话历史、共享 system prompt、RAG 上下文）命中正常。
* 集群单卡实测：3828-token 共享前缀的重复请求第二次命中 3712 tokens（97%）；
  81-token 短 prompt 重复请求命中 0。
* `--enable-mamba-fine-grained-prefix-cache`：在**当前请求**已命中的共享前缀
  交界处额外注册 mamba 检查点（需 MTP 投机解码 + prefix-match-unit 小于
  mamba 块大小）。对短 prompt 的重复请求不产生检查点（首次请求没有命中，
  交界处为 0），长前缀命中与不加时相同——不默认启用。

## Qwen3.8-Flash-Next 单卡（NVFP4，96G）

模型：176B 参数 = 125B 主体（512 experts，每 token 激活 10 个）+ 51B N-gram
嵌入表（PLE），每 token 激活 6B。GDN + QSA（Qwen Sparse Attention）混合注意力，
Qwen4 架构的早期预览（`Qwen4ExpForConditionalGeneration`）。

Checkpoint：nvidia ModelOpt 混合精度导出（NVFP4 routed experts + FP8 PLE +
FP8 MTP），磁盘 124GB，其中 50GB 是 PLE 表。`modules_to_not_convert` 只含
routed experts——注意力、GDN、共享专家、lm_head、视觉编码器保持高精度。

核心机制——PLE 走 CPU、其余上 GPU：

* PLE CPU offload：0.30–0.33 由 `VLLM_PLE_CPU_OFFLOAD=1` 控制（默认开启）；
  **0.34 起该 env 废弃**（报 unknown variable），改为 `EngramConfig`
  （`--engram-config`），`cpu_offload` 默认 True，行为不变，config 已删
  该 env。机制不变：PLE 表驻留 pinned host 内存，GPU 经 UVA 异步预取行
  （架构上 N-gram 层就放在 layer 2，取数与 layer 1 计算重叠）。host 内存
  需 51GB 余量（该表按 ETP 切分，TP>1 时每 rank 只需一部分：TP2 实测
  ~36G/rank，见「长上下文」节）。
* GPU 放 ~74.75 GiB 权重，其余留给 KV/激活/CUDA graph。单卡 96G 实测
  （gmu 0.95、bf16 KV、max-num-seqs 4、MTP3）：KV 池 10.17 GiB ≈ 357k
  tokens，262k 上下文并发 1.36x。单用户足够（并发受上下文长度限制，
  不受 seqs 限制）。
* **QSA 要求 BF16 主 KV**：`--kv-cache-dtype fp8` 直接报
  `NotImplementedError: Qwen4Exp QSA requires a BF16 main KV cache`。
  这是该条目不复用 `default-vllm` 宏（宏带 fp8 KV）的原因之一。
* `--quantization modelopt` 必须（nvidia 导出的要求，见 HF 页）。
* MTP：`--speculative-config '{"method":"mtp","num_speculative_tokens":3}'`。
  vLLM 提示 num>1 会在同一 MTP 层多次前向（本模型 MTP 单层），接受率可能
  降低；实测真实问题接受率 77.5%、平均接受长度 3.33/4、解码 135.6 t/s
  （TTFT ~0.9s）。
* `--per-request-spec-decode-metrics summary` 要求启用 speculative-config
  （否则 pydantic 校验直接失败）——这也是不能复用宏的原因。
* GDN `linear_num_key_heads=16`，TP 必须整除 16：TP∈{1,2,4,8,16}（TP3
  无效）。稀疏 MoE 单 token 计算量小，无 NVLink 的机器上 TP1 单流比多卡
  快（kubesimplify 实测 2 卡单流比 4 卡快 26%）。
* 加载 ~18min（124GB NVMe 读 ~12min + MTP ~4min + graph 捕获）。
  llama-swap 的 `healthCheckTimeout` 已相应调到 1500。
* 已知问题（vLLM 0.30.0）：`--reasoning-parser qwen3` 正确剥离思考块并计数
  `reasoning_tokens`，但响应 `reasoning_content` 为空（答案本身正确），
  chat UI 看不到思考过程。
* 第三方 NVFP4 导出（RadixArk）有 TP1 "加载完成但 API 不起"（warmup 死锁）
  的报告；nvidia 导出实测未复现。

### 长上下文（YaRN 1M，双卡 TP2）

配置见 `Qwen3.8-Flash-Next-vllm-1M` 条目（官方 recipe
"Extend to one million tokens with YaRN"，checkpoint 原生 262K）：

* override 嵌在 `text_config.rope_parameters` 下（该 checkpoint 原生
  `rope_type: default`，与 27B 同构）：加 `factor 4.0` +
  `original_max_position_embeddings 262144`，其余字段（theta 1e7、
  mrope_section [11,11,10]、partial_rotary_factor 0.25）已对照
  config.json 核验，与 27B 一致。
* `VLLM_ALLOW_LONG_MAX_MODEL_LEN=1` 必须，否则 vLLM 拒绝超过原生
  `max_position_embeddings`(262144) 的 `--max-model-len`。
* 显存：1M 单请求 KV ~29G，单卡（74.75G 权重 + 29G）> 96G 不可行；
  TP2 每卡权重 ~37G，实测（真实权重）KV 池 3,819,165 tokens，1M 请求
  并发 3.82×；每卡 GPU ~95G、host ~36G。
* cmd 以 `numactl --cpunodebind=1` 包裹，不加 `--membind`：PLE 表是 ETP
  切分的，TP2 下每 rank ~36G（实测 36G+36G），cpunodebind 已让其就近落在
  node 1；membind 只禁止回退、无额外收益。各参数含义与 node 编号查询见
  docs/llama-swap.md「NUMA / CPU 绑定」。
* **TP2 下必须关闭 MTP**（`--load-format dummy` 快速启动实测，三种组合全挂）：
  - `marlin`（现状）：MTP 头 intermediate 被 TP 切到 320，vLLM 把 FP8
    block scale 细化为 [64,64]，MARLIN FP8 不接受 → ValueError（原始报错）；
  - `auto`：主模型选 FLASHINFER_CUTLASS，在 SM120 上 warmup 阶段即崩；
  - `marlin` + `--enable-expert-parallel`：构造通过（EP 不再切 intermediate，
    无细化），但卡死在 CUDA graph 捕获；
  - `marlin` 无 MTP：✅ Application startup complete。
  根因：`--moe-backend` 只能全局指定一个值（无按量化分别指定），而本机
  SM120 上主模型必须 marlin（auto 的 FLASHINFER_CUTLASS 不可用），MTP 头
  又是 FP8、只有 Triton 能接受细化后的 block。上游只验证过本模型 TP4 的 MTP。
  故本条目不开 `--speculative-config`，同时去掉强依赖它的
  `--per-request-spec-decode-metrics`（pydantic 校验会失败）。
  实测（真实权重、无 MTP）decode ~117 t/s、prefill 8.5k–12.2k t/s
  （705k prompt）；对照 llama.cpp 1M 双卡（~90k 深度）decode ~49 t/s、
  prefill ~1.2k t/s —— 无 MTP 的 decode 仍约 2× llama.cpp，prefill ~7×。
* YaRN factor 静态生效，短 prompt 同样受影响；建议长上下文专用端点
  （与 27B 同结论）。
* QSA 注意力生来面向长上下文：Qwen 报 1M 时 prefill 注意力内核提速
  10.2×、decode 6.6×（长上下文的性能退化远小于全注意力二次项）。

参考：

* 官方 recipe：<https://recipes.vllm.ai/Qwen/Qwen3.8-Flash-Next>
* nvidia 导出 HF 页（`--quantization modelopt` 要求的出处）：
  <https://huggingface.co/nvidia/Qwen3.8-Flash-Next-NVFP4>
* 单卡 RTX PRO 6000 实测：
  <https://blog.kubesimplify.com/running-qwen3-8-flash-next-on-dgx-spark-and-rtx-pro-6000>

## 环境内工具链的关键点

1. **nvcc 必须在 PATH 里**：vLLM 的 `has_flashinfer()` 用
   `shutil.which("nvcc")` 判断 flashinfer 是否可用（JIT 编译 XQA 等 kernel
   需要 nvcc），找不到就报 `FlashInfer backend is not available`。
   `pixi.toml` 的 `activation.env` 已把 `$CONDA_PREFIX/vllm-cuda/bin` 放进 PATH。
2. **torch inductor 找 nvcc 的顺序**：`config.cuda.cuda_cxx → CUDACXX →
   CUDA_HOME → 裸名 "nvcc"`。`CUDACXX` 已显式指定，正常不走 PATH。
3. **flashinfer JIT 需要完整 CUDA 工具链**（运行时 ninja+nvcc 编译 kernel）：
   `vllm-cuda-prepare` 任务把 pip nvidia 包整理成标准 CUDA toolkit 布局
   （`$CONDA_PREFIX/vllm-cuda/{bin,include,lib,lib64}`），
   并补 `stubs/libcuda.so`（conda ld 搜索路径不含系统库目录，链接 `-lcuda` 需要）。
4. **flashinfer 对 SM12.x 要求 CUDA ≥ 12.9**（`compute_120f` 家族架构），
   显式 `FLASHINFER_CUDA_ARCH_LIST="12.0a"` 匹配 Blackwell (SM120) 硬件。
5. **CCCL 版本一致性检查**：PyPI 的 `nvidia-cuda-nvcc` (13.4) 与
   `nvidia-cuda-runtime` (13.0) 版本独立，CCCL 头文件的编译器/工具链
   minor 一致性检查会误报。用官方 define 关闭：
   `FLASHINFER_EXTRA_CUDAFLAGS="-DCCCL_DISABLE_CTK_COMPATIBILITY_CHECK"`
   （13.4 编译 13.0 头文件无实际兼容问题）。

## 集群注意事项

* 登录 PATH 末尾有 `/usr/bin/python3`（**文件**，不是目录）：裸名命令的
  PATH 查找（posix_spawn）碰到非目录项会 `ENOTDIR`。nvcc 已进 PATH 前部，
  正常启动不受影响；若新增裸名依赖且未进 PATH，需在启动侧过滤 PATH 非目录项。
* 共享集群：启动前 `nvidia-smi` 挑空闲卡（`CUDA_VISIBLE_DEVICES`）、查端口占用。
* 首次启动慢：torch.compile（inductor）+ flashinfer JIT + CUDA graph 捕获，
  几分钟量级；JIT 缓存在 `~/.cache/flashinfer/` 与 `~/.cache/vllm/`。

## 已知坑（Rust frontend）

`VLLM_USE_RUST_FRONTEND=1`（vLLM 0.30 的 vllm-rs）：

* 基本可用：chat / reasoning-parser / MTP 均工作。
* **`--enable-auto-tool-choice` 被显式忽略**（structured_outputs_config 同样），
  工具调用 XML 会直接漏进 `message.content`（finish_reason=stop 而非
  tool_calls）。Python frontend 同 flag 正常返回 `tool_calls`。
  **需要工具调用功能时不要开 Rust frontend**。
* 启动日志里 "OpenAI server is ready to accept requests" 来自 Rust 的
  server/src/lib.rs（非 Uvicorn），可确认 Rust frontend 生效。
