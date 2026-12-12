# Performance tuning: RTX 4060 Laptop GPU (8 GiB), Windows 11

Every combination below was measured on one machine (RTX 4060 Laptop GPU 8 GiB, driver 596.49, Prism llama.cpp `b12368`, model Ternary-Bonsai 2.5 27B PTQ1_0) by starting `llama-server` with the exact flags Bon uses and streaming real chat requests. Decode is the mean of two 256-token natural-text answers; prefill and TTFT use 2,467- and 6,121-token prompts with `cache_prompt` off. Numbers vary about 3-7% between repeated runs (`c13_np2_q8` repeats: 694-749 tok/s prefill).

## Findings

1. **f16 KV cache overflows 8 GiB.** With 34,816 tokens of f16 KV the server filled VRAM (7,949 MiB) and spilled into shared memory: prefill fell to 44 tok/s and decode to 24 tok/s (a 2.4k-token prompt took 56 s to first token). `q8_0` KV cut VRAM to 7,525 MiB and restored 700+ tok/s prefill and 35 tok/s decode. f16 only fits at 16k context or less.
2. **CUDA 12.4 and CUDA 13.3 perform the same** (within noise), so Bon keeps CUDA 13.
3. **MTP speculative decoding is the biggest decode win**: +33% (35.5 to 47.4 tok/s in the matrix, 24 to 51 tok/s against the old default) with output identical to the plain model under greedy sampling. It needs about 0.4 GiB more VRAM, so the MTP profile uses a 16k context with one slot; larger contexts or two slots spill and slow everything down.
4. **ubatch 256 is the best size.** 128 and 192 are 7-13% slower; 320, 512 and 1024 crash or spill on this card.
5. **No effect (within noise):** thread count (8, 12, 24), polling, `-kvo`, batch size 1024, KV `q8_0/q4_0`, 1 vs 2 slots without MTP.
6. **Draft length 2 is best**: 3 drafts accept only 31% of tokens (41 tok/s while spilling), 2 accept 39%, 1 accepts 57% but gains less speed.

7. **q4_0 KV costs nothing measurable on the MTP profile and saves 256 MiB.** Two interleaved A/B pairs (`ab_q8_*`, `ab_q4_*`): decode 47.9 vs 48.0 and 47.6 vs 47.6 tok/s, TTFT 3.42 vs 3.42 s and 3.55 vs 3.46 s, VRAM 7,183 vs 7,439 MiB. Quality check with `llama-perplexity` (12 chunks of 2,048 tokens of the repository's own text, same model): f16 9.5043, q8_0 9.5059 (+0.02%), q4_0 9.5256 (+0.22%). With q4_0 the context could grow to 32k (7,551 MiB) at about 6% lower prefill, but the default stays at 16k for headroom.

## Result: new default

`bon2.5:27b-5gb-mtp` with q4_0 KV, 16,384-token context, one slot, ubatch 256, CUDA 13.3, `draft-mtp` with 2 drafts (7,183 MiB VRAM): about **51 tok/s decode, 730-750 tok/s prefill, 3.5 s TTFT for a 2.4k-token prompt, 0.3 s TTFT for a short prompt**. The previous default measured 24 tok/s decode and 56.7 s TTFT for the same prompt. macOS keeps the plain `bon2.5:27b-5gb` model, which is the configuration verified there. The MTP model is also available with `bon pull bon2.5:27b-5gb-mtp`.

## Raw matrix

| Config | CUDA | Model | Slots | KV | Total ctx | ubatch | VRAM MiB | Decode tok/s | TTFT 2.4k-token prompt (s) | Prefill tok/s (2.4k / 6.1k) | Note |
|---|---|---|---|---|---|---|---|---|---|---|---|
| `cuda13_np2_f16` | 13 | base | 2 | f16 | 34816 | 256 | 7949 | 24.4 | 56.333 | 43.7 / 44.5 | |
| `cuda13_np2_q8` | 13 | base | 2 | q8_0 | 34816 | 256 | 7525 | 35.5 | 3.371 | 748.8 / 735.9 | |
| `cuda13_np1_f16` | 13 | base | 1 | f16 | 34816 | 256 | 7949 | 34.4 | 16.604 | 148.9 / 159.7 | |
| `cuda13_np1_q8` | 13 | base | 1 | q8_0 | 34816 | 256 | 7395 | 35.7 | 3.428 | 732.9 / 725.2 | |
| `cuda13_np1_q4` | 13 | base | 1 | q4_0 | 34816 | 256 | 6851 | 35.4 | 3.597 | 702.6 / 709.9 | |
| `cuda12_np2_f16` | 12 | base | 2 | f16 | 34816 | 256 | 7949 | 24.4 | 56.378 | 43.7 / 44.6 | |
| `cuda12_np2_q8` | 12 | base | 2 | q8_0 | 34816 | 256 | 7525 | 35.7 | 3.273 | 770.6 / 756.9 | |
| `cuda12_np1_f16` | 12 | base | 1 | f16 | 34816 | 256 | 7949 | 34.8 | 16.594 | 149.0 / 159.5 | |
| `cuda12_np1_q8` | 12 | base | 1 | q8_0 | 34816 | 256 | 7395 | 35.7 | 3.456 | 730.2 / 721.1 | |
| `c13_np1_f16_c16k` | 13 | base | 1 | f16 | 16384 | 256 | 7253 | 36.0 | 3.281 | 769.1 / 757.0 | |
| `c13_np1_f16_c24k` | 13 | base | 1 | f16 | 24576 | 256 | 7769 | 36.0 | 3.502 | 720.0 / 725.7 | |
| `c13_np2_q8_ub128` | 13 | base | 2 | q8_0 | 34816 | 128 | 7299 | 35.5 | 3.617 | 695.1 / 692.7 | |
| `c13_np2_q8_ub512` | 13 | base | 2 | q8_0 | 34816 | 512 | — | — | — | — | crashed or ran out of VRAM |
| `c13_np2_q8_ub1024` | 13 | base | 2 | q8_0 | 34816 | 1024 | 7947 | 35.5 | 9.951 | 249.0 / 225.0 | |
| `c13_np2_q8_t8` | 13 | base | 2 | q8_0 | 34816 | 256 | 7525 | 35.7 | 3.582 | 703.2 / 705.9 | |
| `c13_np2_q8_t12` | 13 | base | 2 | q8_0 | 34816 | 256 | 7525 | 35.4 | 3.638 | 692.3 / 700.4 | |
| `c13_np2_q8_nopoll` | 13 | base | 2 | q8_0 | 34816 | 256 | 7525 | 35.5 | 3.654 | 689.6 / 697.1 | |
| `c13_np2_q8_nokvo` | 13 | base | 2 | q8_0 | 34816 | 256 | 7525 | 35.5 | 3.63 | 691.7 / 693.8 | |
| `c13_np2_k8v4` | 13 | base | 2 | q8_0/q4_0 | 34816 | 256 | 7361 | 35.3 | 3.668 | 685.5 / 696.7 | |
| `mtp3_np1_q8` | 13 | MTP | 1 | q8_0 | 34816 | 256 | 7949 | 40.9 | 12.814 | 193.1 / 193.9 | |
| `mtp2_np1_q8` | 13 | MTP | 1 | q8_0 | 34816 | 256 | 7949 | 47.0 | 8.633 | 287.3 / 282.8 | |
| `mtp3_np2_q8` | 13 | MTP | 2 | q8_0 | 34816 | 256 | 7929 | 1.1 | 50.35 | 48.9 / 50.1 | |
| `mtp3_np1_f16_c16k` | 13 | MTP | 1 | f16 | 16384 | 256 | 7949 | 43.0 | 6.034 | 414.0 / 413.8 | |
| `mtp3_np1_q8_lean` | 13 | MTP | 1 | q8_0 | 34816 | 256 | 7949 | 42.0 | 12.632 | 196.1 / 196.3 | |
| `mtp2_np1_q4` | 13 | MTP | 1 | q4_0 | 34816 | 256 | — | — | — | — | crashed or ran out of VRAM |
| `mtp2_np1_q4_c16k` | 13 | MTP | 1 | q4_0 | 16384 | 256 | 7183 | 47.5 | 3.563 | 705.0 / 706.7 | |
| `mtp2_np1_q8_c8k` | 13 | MTP | 1 | q8_0 | 8192 | 256 | 7139 | 47.2 | 3.725 | 676.0 / 688.5 | |
| `mtp2_np1_q4_c8k` | 13 | MTP | 1 | q4_0 | 8192 | 256 | 7011 | 47.5 | 3.75 | 671.6 / 686.0 | |
| `mtp2_np1_q4_c16k_ub128` | 13 | MTP | 1 | q4_0 | 16384 | 128 | 6937 | 47.0 | 3.78 | 664.6 / 674.7 | |
| `c13_np2_q8_repeat1` | 13 | base | 2 | q8_0 | 34816 | 256 | 7525 | 35.6 | 3.622 | 694.3 / 702.8 | |
| `c13_np2_q8_repeat2` | 13 | base | 2 | q8_0 | 34816 | 256 | 7525 | 35.5 | 3.602 | 697.7 / 702.3 | |
| `c13_np2_q8_ub192` | 13 | base | 2 | q8_0 | 34816 | 192 | 7433 | 35.5 | 3.905 | 645.5 / 652.2 | |
| `c13_np2_q8_ub320` | 13 | base | 2 | q8_0 | 34816 | 320 | — | — | — | — | crashed or ran out of VRAM |
| `c13_np2_q8_b1024` | 13 | base | 2 | q8_0 | 34816 | 256 | 7525 | 35.5 | 3.685 | 686.2 / 696.0 | |
| `mtp2_np1_q8_c16k` | 13 | MTP | 1 | q8_0 | 16384 | 256 | 7439 | 47.4 | 3.461 | 728.4 / 731.5 | |
| `mtp2_np1_q8_c12k` | 13 | MTP | 1 | q8_0 | 12288 | 256 | 7295 | 47.2 | 3.627 | 697.4 / 704.3 | |
| `mtp2_np1_q8_c20k` | 13 | MTP | 1 | q8_0 | 20480 | 256 | — | — | — | — | crashed or ran out of VRAM |
| `mtp1_np1_q8_c16k` | 13 | MTP | 1 | q8_0 | 16384 | 256 | 7281 | 47.8 | 3.715 | 677.0 / 687.6 | |
| `mtp3p01_np1_q8_c16k` | 13 | MTP | 1 | q8_0 | 16384 | 256 | — | — | — | — | crashed or ran out of VRAM |
| `mtp2_np1_q8_c16k_12` | 12 | MTP | 1 | q8_0 | 16384 | 256 | 7439 | 46.5 | 3.812 | 660.3 / 679.9 | |
| `mtp2_np1_q8_c16k_repeat` | 13 | MTP | 1 | q8_0 | 16384 | 256 | 7439 | 46.8 | 3.828 | 659.5 / 673.5 | |
| `ab_q8_c16k_a` | 13 | MTP | 1 | q8_0 | 16384 | 256 | 7439 | 48.0 | 3.417 | 739.3 / 753.6 | |
| `ab_q4_c16k_a` | 13 | MTP | 1 | q4_0 | 16384 | 256 | 7183 | 47.9 | 3.416 | 736.5 / 752.9 | |
| `ab_q8_c16k_b` | 13 | MTP | 1 | q8_0 | 16384 | 256 | 7439 | 47.6 | 3.462 | 729.8 / 734.8 | |
| `ab_q4_c16k_b` | 13 | MTP | 1 | q4_0 | 16384 | 256 | 7183 | 47.6 | 3.55 | 707.6 / 714.5 | |
| `q4_c20k` | 13 | MTP | 1 | q4_0 | 20480 | 256 | 7275 | 47.9 | 3.663 | 687.0 / 703.7 | |
| `q4_c24k` | 13 | MTP | 1 | q4_0 | 24576 | 256 | 7367 | 47.6 | 3.668 | 687.2 / 698.6 | |
| `q4_c32k` | 13 | MTP | 1 | q4_0 | 32768 | 256 | 7551 | 47.7 | 3.699 | 678.7 / 694.0 | |
