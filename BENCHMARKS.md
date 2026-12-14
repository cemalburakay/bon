# Performance tuning: RTX 4060 Laptop GPU (8 GiB), Windows 11

Everything here was measured on one machine (RTX 4060 Laptop GPU 8 GiB, driver 596.49, Prism llama.cpp `b12368`, Ternary-Bonsai 2.5 27B PTQ1_0) by starting `llama-server` with the flags Bon uses and streaming real chat requests. Decode is the mean of two 256-token natural-text answers; prefill and time-to-first-token (TTFT) use 2,467- and 6,121-token prompts with `cache_prompt` off. Repeated runs differ by about 3-7%. The same configuration is used on Windows and macOS; only the speculative draft length on macOS follows the vendor's Metal measurement and has not been measured here.

## The default profile

`bon2.5:27b-5gb-mtp`, CUDA 13.3, `-ngl 99` (all layers on the GPU), `-kvo` (KV cache on the GPU), `-fa on` (flash attention), q4_0 K and V cache, 40,960-token context in one slot (32,768 input + 8,192 output), ubatch 256, batch 2048, `draft-mtp` with 2 drafts, plus two small warm-up requests when the server starts.

| Final benchmark through Bon's own start path | Prompt tokens | Generated | TTFT | Prefill | Decode |
|---|---:|---:|---:|---:|---:|
| Short prompt | 116 | 256 | 0.32 s | 483 tok/s | 47.8 tok/s |
| 2.4k prompt | 2,467 | 512 | 3.7 s | 689 tok/s | 51.9 tok/s |
| 6.1k prompt | 6,121 | 512 | 9.0 s | 678 tok/s | 52.4 tok/s |
| 26k prompt | 26,131 | 512 | 43.0 s | 612 tok/s | 44.9 tok/s |
| 31.8k prompt (near the 32,768 input limit) | 31,778 | 129 | 53.4 s | 596 tok/s | 45.2 tok/s |

VRAM use is 7,715 MiB of 8,188 MiB. Before tuning (f16 KV, two slots, no MTP) the same 2.4k prompt took 56.7 s to the first token at 24 tok/s decode.

## Findings

1. **f16 KV overflows 8 GiB.** 34,816 tokens of f16 KV fill VRAM and spill into shared memory: prefill 44 tok/s, decode 24 tok/s. Quantized KV removes the spill. f16 only fits at 16k context or less.
2. **q4_0 is the best KV type here.** At the final context size q4_1, q5_0 and q8_0 all spill (7,922-7,949 MiB, prefill 157-660 tok/s); `iq4_nl` fits but its kernels are slow (prefill 50-100 tok/s); mixed K/V types (`q8_0/q4_0`, `q4_0/q8_0`) spill. q4_0/q4_0 uses 7,735 MiB with no loss of speed. Perplexity on 12 chunks of 2,048 tokens: f16 9.5043, q8_0 9.5059 (+0.02%), q4_0 9.5256 (+0.22%).
3. **Flash attention must be on.** `-fa off` cannot even create a context with a quantized V cache; `-fa auto` selects the same as `on`.
4. **Offload everything.** `-ngl 48` (partial offload) falls to 8.7 tok/s decode, `-nkvo` (KV on the CPU) to 10.8 tok/s, and `-fit on` is about 9% slower in prefill than a fixed `-ngl 99`. `--no-mmap` and `--mlock` are not accepted by this llama.cpp build.
5. **CUDA 12.4 and 13.3 perform the same** (within noise), so Bon keeps CUDA 13.
6. **MTP speculative decoding is the largest decode win**: about +33% (35.5 to 47.4 tok/s in the matrix) with output identical to the plain model under greedy sampling. It needs about 0.4 GiB more VRAM, so the profile is one slot; two slots or larger contexts spill.
7. **Draft length 2 is best.** 3 drafts accept 31% of tokens, 2 accept 39%, 1 accepts 57% but gains less speed.
8. **ubatch 256 is best.** 128 and 192 are 7-13% slower; 320, 512 and 1024 crash or spill on this card. Thread count, polling, `-kvo` and batch size are within noise.
9. **Context length is limited by a crash cliff, not only by VRAM.** With a cold server, a first large prompt crashed `llama-server` (CUDA allocation error) at every context of 34,816 or more (0/3 at 34,816, 0/3 at 35,840, 0/4 at 36,864, 0/4 at 40,960) while 32,768 passed 4/4. A tiny warm-up request first changes this: 40,960 then passed 4/4 and 45,056 3/4. Bon now sends that warm-up whenever it starts a server, and 5/5 cold starts through Bon passed at 40,960 with a 32,039-token prompt. Larger contexts spill (56k: prefill 325 tok/s). 40,960 keeps about 450 MiB of VRAM free and no measurable slowdown on normal prompts; 45,056 leaves less than 400 MiB and is not used.

## Second pass: start-up, first answer, and staying alive

### Start-up and first answer

Measured through Bon's own start path, three runs each, model file already in the operating system's file cache (a first load after a reboot also has to read 6.2 GB from disk and was not measured):

| | Before | After |
|---|---:|---:|
| Process start to ready | 11.1 s | 3.9-4.4 s |
| Time to first token of the first answer | 0.99 s (515 prompt tokens evaluated) | 0.23 s (491 of them already cached) |
| Time to first token of the next answer | 0.11 s | 0.11-0.13 s |

- Bon's health check waited 2 s for a refused connection every time it ran while no server was listening, several times per start. It now returns at once when the port can still be bound, and the start loop checks every 0.1 s instead of every 2 s.
- The warm-up is two requests: a tiny one, then one with Bon's real system prompt and tool definition, which leaves that 491-token prefix in the prompt cache for the first question.
- A cold server whose first request is more than a few tokens crashes at this context size (3 of 3 runs when the system-prompt request was sent first; 0 of about 30 runs after a tiny first request). That is why the tiny request comes first.
- `llama-server` itself needs about 2.5 s from spawn to listening; `--no-warmup` did not change that.

### Staying alive when the GPU runs out of memory

If the server dies while starting or answering, Bon restarts it one step lower on this ladder and repeats the request. The context size is never reduced. Each step was started and measured with a 1,043-token prompt:

| Step | Prefill | Decode | VRAM |
|---|---:|---:|---:|
| 0. Full GPU profile | 687 tok/s | 60.1 tok/s | 7,715 MiB |
| 1. GPU without speculative decoding | 748 tok/s | 35.6 tok/s | 6,951 MiB |
| 2. Model on the GPU, KV cache in system RAM | 529 tok/s | 12.4 tok/s | 5,755 MiB |
| 3. Half of the model on the GPU | 179 tok/s | 6.1 tok/s | 3,051 MiB |
| 4. CPU and system RAM only | 101 tok/s | 2.8 tok/s | 347 MiB |

End-to-end checks in the real REPL: after the server was killed from outside, the next question was answered 6.6 s later on step 1. With a 65,536-token context and a prompt of about 47,000 tokens the server spilled into shared memory and answered in 236 s without stopping.

### Settings re-tested at the final context (no change)

Every row uses q4_0 KV, 40,960-token context, one slot. Prefill drifted from about 740 to 640 tok/s over the 40-minute run as the laptop warmed up (`p8_base` first, `p8_base_again` last), so differences of that size are not meaningful.

| Config | Change from the default | VRAM MiB | Decode tok/s | TTFT 2.4k (s) | Prefill tok/s | Note |
|---|---|---:|---:|---:|---:|---|
| `p8_base` | `0 --spec-draft-n-max 2 --spec-draft-p-min 0` | 7735 | 48.0 | 3.425 | 739.4 | |
| `p8_dq4` | `0 --spec-draft-n-max 2 --spec-draft-p-min 0 --spec-draft-type-k q4_0 --spec-draft-type-v q4_0` | — | 47.0 | — | — | crashed on the 2.4k prompt |
| `p8_win1024` | `0 --spec-draft-n-max 2 --spec-draft-p-min 0 --spec-draft-window 1024` | — | 47.6 | — | — | crashed on the 2.4k prompt |
| `p8_win256` | `0 --spec-draft-n-max 2 --spec-draft-p-min 0 --spec-draft-window 256` | — | 47.2 | — | — | crashed on the 2.4k prompt |
| `p8_dq4_n3` | `0 --spec-draft-n-max 3 --spec-draft-p-min 0 --spec-draft-type-k q4_0 --spec-draft-type-v q4_0` | 7749 | 41.2 | 3.777 | 666.5 | |
| `p8_win1024_n3` | `0 --spec-draft-n-max 3 --spec-draft-p-min 0 --spec-draft-window 1024` | 7721 | 41.8 | 3.843 | 654.0 | |
| `p8_win1024_n4` | `0 --spec-draft-n-max 4 --spec-draft-p-min 0 --spec-draft-window 1024` | 7889 | 30.9 | 3.884 | 650.2 | |
| `p8_win1024_n3_p03` | `0 --spec-draft-n-max 3 --spec-draft-p-min 0.3 --spec-draft-window 1024` | 7753 | 42.6 | 3.904 | 645.0 | |
| `p8_win1024_n3_p06` | `0 --spec-draft-n-max 3 --spec-draft-p-min 0.6 --spec-draft-window 1024` | 7751 | 43.5 | 3.922 | 643.1 | |
| `p8_n2_p03` | `0 --spec-draft-n-max 2 --spec-draft-p-min 0.3` | 7745 | 46.5 | 3.862 | 650.5 | |
| `p8_n1` | `0 --spec-draft-n-max 1 --spec-draft-p-min 0` | — | 48.6 | — | — | crashed on the 2.4k prompt |
| `p8_chain` | `0 --spec-draft-n-max 2 --spec-draft-p-min 0 LLAMA_MTP_CHAIN=1` | 7743 | 47.2 | 3.925 | 641.6 | |
| `p8_chain_n3_win` | `0 --spec-draft-n-max 3 --spec-draft-p-min 0 --spec-draft-window 1024 LLAMA_MTP_CHAIN=1` | 7735 | 41.3 | 3.924 | 640.6 | |
| `p8_lean` | `0 --spec-draft-n-max 2 --spec-draft-p-min 0 LLAMA_MTP_PREFILL_LEAN=1` | 7733 | 46.6 | 3.841 | 656.7 | |
| `p8_kern` | `0 --spec-draft-n-max 2 --spec-draft-p-min 0 GGML_CUDA_GDN_L8P=1 GGML_CUDA_FWHT_MMQ=1 GGML_CUDA_FWHT_MMQ_GLU=1` | 7735 | 46.8 | 4.02 | 631.0 | |
| `p8_prio2` | `0 --spec-draft-n-max 2 --spec-draft-p-min 0 --prio 2 --prio-batch 2` | 7735 | 46.5 | 3.948 | 636.1 | |
| `p8_t6` | `0 --spec-draft-n-max 2 --spec-draft-p-min 0  -t 6` | 7735 | 46.7 | 3.932 | 639.1 | |
| `p8_t1` | `0 --spec-draft-n-max 2 --spec-draft-p-min 0  -t 1` | 7735 | 46.5 | 3.944 | 639.2 | |
| `p8_nobs` | `0 --spec-draft-n-max 2 --spec-draft-p-min 0 --no-spec-draft-backend-sampling` | 7735 | 46.6 | 3.925 | 642.2 | |
| `p8_ctxcp0` | `0 --spec-draft-n-max 2 --spec-draft-p-min 0 --ctx-checkpoints 0` | 7727 | 47.3 | 3.807 | 658.7 | |
| `p8_base_again` | `0 --spec-draft-n-max 2 --spec-draft-p-min 0` | 7735 | 46.9 | 3.975 | 635.4 | |

- Draft length 3 or 4 stays slower than 2 even when it fits in VRAM (41 and 31 tok/s against 47-48); a probability cut-off does not rescue it.
- A quantized or windowed draft cache, chained drafts, the kernels the vendor lists as "in testing", process priority, thread count (1, 6, 24) and draft sampling on the CPU do not beat the default. Three of the draft-cache variants crashed.
- Speculative decoding is not bit-exact here: different draft settings gave different text for one of the two test prompts.

## Prompt caching

Prompt caching is always on: `llama-server` keeps the evaluated prompt of the slot on the GPU and up to 8 GiB of earlier prompts in system RAM, and reuses the longest matching prefix. Bon keeps that prefix stable (system prompt first, the tool definition in every request) and warms it up when the server starts. Measured through Bon's request builder with prepared prompts; "cached" and "evaluated" are the token counts the server reports:

| Scenario | Cached | Evaluated | Hit rate | Prompt time |
|---|---:|---:|---:|---:|
| One-shot question (first after start) | 491 | 24 | 95.3% | 0.22 s |
| Next one-shot question | 491 | 23 | 95.5% | 0.22 s |
| Web search turn, final answer after the tool result, before the fix | 0 | 292 | 0% | 0.66 s |
| Web search turn, final answer after the tool result, now | 507 | 80 | 86.4% | 0.27 s |
| History on, turn 2 | 633 | 25 | 96.2% | 0.26 s |
| History on, turn 3 | 777 | 22 | 97.2% | 0.25 s |
| 7.7k-token document, first question | 491 | 7,673 | 6.0% | 10.39 s |
| Same document, different question at the end | 7,904 | 258 | 96.8% | 0.50 s |
| Same question again after an unrelated short turn | 8,158 | 4 | 99.95% | 0.10 s |
| Document A again after a different 6.6k-token document B | 8,158 | 4 | 99.95% | 0.11 s |
| Document B again | 7,108 | 4 | 99.94% | 0.11 s |
| Same document with different text in front of it | 491 | 7,665 | 6.0% | 10.48 s |

- The only change needed was in the web search turn: the final request used to drop the tool definition, which changed the prompt from its first tokens. It now keeps the definition and sets `tool_choice` to `none`.
- The cache matches prefixes only. Text placed before a document shifts everything after it, and the document is evaluated again; `--cache-reuse 256` (reuse of shifted chunks) made no difference on this build and is not used.
- Put a long document first and the question after it to get the hit.

## Raw matrix

| Config | CUDA | Model | Slots | KV | Total ctx | ubatch | VRAM MiB | Decode tok/s | TTFT 2.4k prompt (s) | Prefill tok/s (2.4k / 6.1k) | Note |
|---|---|---|---|---|---|---|---|---|---|---|---|
| `cuda13_np2_f16` | 13 | plain | 2 | f16 | 34816 | 256 | 7949 | 24.4 | 56.333 | 43.7 / 44.5 | |
| `cuda13_np2_q8` | 13 | plain | 2 | q8_0 | 34816 | 256 | 7525 | 35.5 | 3.371 | 748.8 / 735.9 | |
| `cuda13_np1_f16` | 13 | plain | 1 | f16 | 34816 | 256 | 7949 | 34.4 | 16.604 | 148.9 / 159.7 | |
| `cuda13_np1_q8` | 13 | plain | 1 | q8_0 | 34816 | 256 | 7395 | 35.7 | 3.428 | 732.9 / 725.2 | |
| `cuda13_np1_q4` | 13 | plain | 1 | q4_0 | 34816 | 256 | 6851 | 35.4 | 3.597 | 702.6 / 709.9 | |
| `cuda12_np2_f16` | 12 | plain | 2 | f16 | 34816 | 256 | 7949 | 24.4 | 56.378 | 43.7 / 44.6 | |
| `cuda12_np2_q8` | 12 | plain | 2 | q8_0 | 34816 | 256 | 7525 | 35.7 | 3.273 | 770.6 / 756.9 | |
| `cuda12_np1_f16` | 12 | plain | 1 | f16 | 34816 | 256 | 7949 | 34.8 | 16.594 | 149.0 / 159.5 | |
| `cuda12_np1_q8` | 12 | plain | 1 | q8_0 | 34816 | 256 | 7395 | 35.7 | 3.456 | 730.2 / 721.1 | |
| `c13_np1_f16_c16k` | 13 | plain | 1 | f16 | 16384 | 256 | 7253 | 36.0 | 3.281 | 769.1 / 757.0 | |
| `c13_np1_f16_c24k` | 13 | plain | 1 | f16 | 24576 | 256 | 7769 | 36.0 | 3.502 | 720.0 / 725.7 | |
| `c13_np2_q8_ub128` | 13 | plain | 2 | q8_0 | 34816 | 128 | 7299 | 35.5 | 3.617 | 695.1 / 692.7 | |
| `c13_np2_q8_ub512` | 13 | plain | 2 | q8_0 | 34816 | 512 | — | — | — | — | failed to start or crashed |
| `c13_np2_q8_ub1024` | 13 | plain | 2 | q8_0 | 34816 | 1024 | 7947 | 35.5 | 9.951 | 249.0 / 225.0 | |
| `c13_np2_q8_t8` | 13 | plain | 2 | q8_0 | 34816 | 256 | 7525 | 35.7 | 3.582 | 703.2 / 705.9 | |
| `c13_np2_q8_t12` | 13 | plain | 2 | q8_0 | 34816 | 256 | 7525 | 35.4 | 3.638 | 692.3 / 700.4 | |
| `c13_np2_q8_nopoll` | 13 | plain | 2 | q8_0 | 34816 | 256 | 7525 | 35.5 | 3.654 | 689.6 / 697.1 | |
| `c13_np2_q8_nokvo` | 13 | plain | 2 | q8_0 | 34816 | 256 | 7525 | 35.5 | 3.63 | 691.7 / 693.8 | |
| `c13_np2_k8v4` | 13 | plain | 2 | q8_0/q4_0 | 34816 | 256 | 7361 | 35.3 | 3.668 | 685.5 / 696.7 | |
| `mtp3_np1_q8` | 13 | MTP | 1 | q8_0 | 34816 | 256 | 7949 | 40.9 | 12.814 | 193.1 / 193.9 | |
| `mtp2_np1_q8` | 13 | MTP | 1 | q8_0 | 34816 | 256 | 7949 | 47.0 | 8.633 | 287.3 / 282.8 | |
| `mtp3_np2_q8` | 13 | MTP | 2 | q8_0 | 34816 | 256 | 7929 | 1.1 | 50.35 | 48.9 / 50.1 | |
| `mtp3_np1_f16_c16k` | 13 | MTP | 1 | f16 | 16384 | 256 | 7949 | 43.0 | 6.034 | 414.0 / 413.8 | |
| `mtp3_np1_q8_lean` | 13 | MTP | 1 | q8_0 | 34816 | 256 | 7949 | 42.0 | 12.632 | 196.1 / 196.3 | |
| `mtp2_np1_q4` | 13 | MTP | 1 | q4_0 | 34816 | 256 | — | — | — | — | failed to start or crashed |
| `mtp2_np1_q4_c16k` | 13 | MTP | 1 | q4_0 | 16384 | 256 | 7183 | 47.5 | 3.563 | 705.0 / 706.7 | |
| `mtp2_np1_q8_c8k` | 13 | MTP | 1 | q8_0 | 8192 | 256 | 7139 | 47.2 | 3.725 | 676.0 / 688.5 | |
| `mtp2_np1_q4_c8k` | 13 | MTP | 1 | q4_0 | 8192 | 256 | 7011 | 47.5 | 3.75 | 671.6 / 686.0 | |
| `mtp2_np1_q4_c16k_ub128` | 13 | MTP | 1 | q4_0 | 16384 | 128 | 6937 | 47.0 | 3.78 | 664.6 / 674.7 | |
| `c13_np2_q8_repeat1` | 13 | plain | 2 | q8_0 | 34816 | 256 | 7525 | 35.6 | 3.622 | 694.3 / 702.8 | |
| `c13_np2_q8_repeat2` | 13 | plain | 2 | q8_0 | 34816 | 256 | 7525 | 35.5 | 3.602 | 697.7 / 702.3 | |
| `c13_np2_q8_ub192` | 13 | plain | 2 | q8_0 | 34816 | 192 | 7433 | 35.5 | 3.905 | 645.5 / 652.2 | |
| `c13_np2_q8_ub320` | 13 | plain | 2 | q8_0 | 34816 | 320 | — | — | — | — | failed to start or crashed |
| `c13_np2_q8_b1024` | 13 | plain | 2 | q8_0 | 34816 | 256 | 7525 | 35.5 | 3.685 | 686.2 / 696.0 | |
| `mtp2_np1_q8_c16k` | 13 | MTP | 1 | q8_0 | 16384 | 256 | 7439 | 47.4 | 3.461 | 728.4 / 731.5 | |
| `mtp2_np1_q8_c12k` | 13 | MTP | 1 | q8_0 | 12288 | 256 | 7295 | 47.2 | 3.627 | 697.4 / 704.3 | |
| `mtp2_np1_q8_c20k` | 13 | MTP | 1 | q8_0 | 20480 | 256 | — | — | — | — | failed to start or crashed |
| `mtp1_np1_q8_c16k` | 13 | MTP | 1 | q8_0 | 16384 | 256 | 7281 | 47.8 | 3.715 | 677.0 / 687.6 | |
| `mtp3p01_np1_q8_c16k` | 13 | MTP | 1 | q8_0 | 16384 | 256 | — | — | — | — | failed to start or crashed |
| `mtp2_np1_q8_c16k_12` | 12 | MTP | 1 | q8_0 | 16384 | 256 | 7439 | 46.5 | 3.812 | 660.3 / 679.9 | |
| `mtp2_np1_q8_c16k_repeat` | 13 | MTP | 1 | q8_0 | 16384 | 256 | 7439 | 46.8 | 3.828 | 659.5 / 673.5 | |
| `ab_q8_c16k_a` | 13 | MTP | 1 | q8_0 | 16384 | 256 | 7439 | 48.0 | 3.417 | 739.3 / 753.6 | |
| `ab_q4_c16k_a` | 13 | MTP | 1 | q4_0 | 16384 | 256 | 7183 | 47.9 | 3.416 | 736.5 / 752.9 | |
| `ab_q8_c16k_b` | 13 | MTP | 1 | q8_0 | 16384 | 256 | 7439 | 47.6 | 3.462 | 729.8 / 734.8 | |
| `ab_q4_c16k_b` | 13 | MTP | 1 | q4_0 | 16384 | 256 | 7183 | 47.6 | 3.55 | 707.6 / 714.5 | |
| `q4_c20k` | 13 | MTP | 1 | q4_0 | 20480 | 256 | 7275 | 47.9 | 3.663 | 687.0 / 703.7 | |
| `q4_c24k` | 13 | MTP | 1 | q4_0 | 24576 | 256 | 7367 | 47.6 | 3.668 | 687.2 / 698.6 | |
| `q4_c32k` | 13 | MTP | 1 | q4_0 | 32768 | 256 | 7551 | 47.7 | 3.699 | 678.7 / 694.0 | |
| `full_q4_c32k` | 13 | MTP | 1 | q4_0 | 32768 | 256 | 7551 | 48.0 | 3.404 | 740.9 / 756.1 | |
| `full_q4_c40k` | 13 | MTP | 1 | q4_0 | 40960 | 256 | 7735 | 47.5 | 3.47 | 724.0 / 729.1 | |
| `full_q4_c48k` | 13 | MTP | 1 | q4_0 | 49152 | 256 | 7919 | 46.8 | 3.81 | 663.2 / 680.5 | |
| `full_q4_c56k` | 13 | MTP | 1 | q4_0 | 57344 | 256 | 7949 | 47.4 | 7.664 | 325.1 / 320.4 | |
| `full_q4_c64k` | 13 | MTP | 1 | q4_0 | 65536 | 256 | — | — | — | — | failed to start or crashed |
| `p7_base` | 13 | MTP | 1 | q4_0 | 40960 | 256 | 7735 | 47.9 | 3.44 | 734.1 / 753.6 | |
| `p7_fa_off` | 13 | MTP | 1 | q4_0 | 40960 | 256 | — | — | — | — | failed to start or crashed |
| `p7_fa_auto` | 13 | MTP | 1 | q4_0 | 40960 | 256 | 7735 | 47.8 | 3.435 | 735.3 / 745.9 | |
| `p7_ngl48` | 13 | MTP | 1 | q4_0 | 40960 | 256 | 5879 | 8.7 | 7.877 | 316.4 / 332.6 | |
| `p7_fit_on` | 13 | MTP | 1 | q4_0 | 40960 | 256 | 7735 | 47.3 | 3.773 | 667.2 / 685.3 | |
| `p7_nkvo` | 13 | MTP | 1 | q4_0 | 40960 | 256 | 6185 | 10.8 | 6.246 | 400.4 / 414.5 | |
| `p7_nommap` | 13 | MTP | 1 | q4_0 | 40960 | 256 | — | — | — | — | failed to start or crashed |
| `p7_mlock` | 13 | MTP | 1 | q4_0 | 40960 | 256 | — | — | — | — | failed to start or crashed |
| `p7_kv_q4_1` | 13 | MTP | 1 | q4_1 | 40960 | 256 | 7941 | 45.9 | 3.832 | 659.5 / 677.1 | |
| `p7_kv_iq4nl` | 13 | MTP | 1 | iq4_nl | 40960 | 256 | 7331 | 39.1 | 24.542 | 100.7 / 50.9 | |
| `p7_kv_q5_0` | 13 | MTP | 1 | q5_0 | 40960 | 256 | 7949 | 48.0 | 5.361 | 465.7 / 466.9 | |
| `p7_kv_q8_0` | 13 | MTP | 1 | q8_0 | 40960 | 256 | 7949 | 37.3 | 15.75 | 157.2 / 158.2 | |
| `p7_kv_k8v4` | 13 | MTP | 1 | q8_0/q4_0 | 40960 | 256 | 7949 | 49.2 | 10.642 | 233.2 / 233.1 | |
| `p7_kv_k4v8` | 13 | MTP | 1 | q4_0/q8_0 | 40960 | 256 | 7949 | 49.3 | 10.275 | 241.7 / 240.0 | |
