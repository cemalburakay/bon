# User guide

## Start Bon

After setup, open a terminal and run:

```powershell
bon
```

The first run loads `bon2.5:27b-5gb-mtp`. A new prompt begins at `>>>`. Type a question and press Enter. Use `/exit` or Ctrl+C to leave.

Show command-line help without starting the model:

```powershell
bon --help
```

## When Bon is a good fit

Bon is aimed at individual local experimentation: trying prompts against the pinned model, running a small local demo, or handling occasional Q&A without sending ordinary turns to a hosted LLM API. If the computer and GPU are already available, it may reduce metered API usage for workloads that fit the model—but there is no cost study or guaranteed savings, and hardware, energy, downloads, and maintenance still cost money.

Bon is not a good fit for a multi-user production service, regulated or high-stakes decisions, guaranteed uptime/accuracy, central audit requirements, air-gapped first-time installation, or image/audio workflows. Treat those as unsupported unless you independently validate and secure a deployment.

## Models

- `bon2.5:27b-5gb-mtp` is the default on Windows and macOS and is installed by setup.
- `bon2.5:27b-5gb` and `bon2.5:27b-7gb` are optional and download only when requested.
- `bon run bon2.5:27b-7gb` starts the REPL directly with that model, downloading it first if it is not installed.
- `bon run bon2.5:27b-5gb-mtp` explicitly starts the REPL with the default model.
- `bon pull bon2.5:27b-7gb` downloads an optional model from the command line.
- `/pull bon2.5:27b-7gb` downloads it inside the REPL.
- `/model` shows the active model; `/model bon2.5:27b-7gb` switches to it after it is installed.

Each shared local server runs one model tag. If another Bon REPL still owns a server for a different model, `bon run` fails with a clear mismatch instead of silently claiming the wrong model is active. Exit the other REPLs before starting a different tag.

The short tags identify upstream quantized model files. They do not mean Bon trained or owns those weights. See [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).

## Conversation history

History is on by default: Bon remembers the conversation, so a follow-up question can refer to earlier ones. `/hist off` clears it and answers each question alone; `/hist on` turns it back on; `/clear` empties the conversation; `/hist` shows the state.

`/hist turn 6` keeps only the newest six turns (a turn is one question with its answer, including a web search made for it); older turns are dropped, oldest first. `/hist turn off` removes the limit, and the setting is remembered between sessions. A summary made by `/compact` is not counted and is not dropped. Dropping the oldest turn changes the beginning of the prompt, so once the limit is reached the remaining turns are read again on each question instead of coming from the prompt cache.

History exists in the running REPL process only and is not written as a conversation transcript by Bon.

The current build loads its default system prompt from `.instructions/bon-general-assistant.md`. The math and English-tutor files in that directory are templates, not selectable assistant modes.

## Search and privacy

The model may call `web_search` when it decides current or external information is needed. Bon then sends the extracted query to DuckDuckGo (or your SearXNG) and displays returned source links. To explicitly search, enter `/search your query` or `/web your query`.

### Using your own SearXNG (optional)

Run a [SearXNG](https://docs.searxng.org/admin/installation-docker.html) instance with the `json` output format enabled, then copy `bon.env.example` to `bon.env` and set `SEARXNG_URL`. SearXNG forwards each query to the search engines it has enabled. If it is unreachable, Bon reports the error and does not fall back to DuckDuckGo.

Search snippets are external, untrusted text. Verify important claims at their sources. Ordinary local inference sends prompts to the local server at `127.0.0.1`; when a search is invoked, the query leaves the computer. Initial model/runtime/package downloads also contact their upstream services. More detail: [PRIVACY.md](PRIVACY.md).

## Context, output, and concurrency

- `/context` (or `/context status`) shows how much of the context the conversation uses, in tokens and percent, with the input limit, the output limit and the server context. `/context length <value>` sets the total context length: a token count such as `/context length 24000`, or `min` (the smallest that still holds the output limit), `avg` (the model's default, 40,960 for the default model, measured to fit an 8 GiB GPU) or `max` (the model's native 262,144; much slower on a GPU that cannot hold it). The input limit becomes the length minus the output limit.
- `/context input 32768 output 8192` sets the input and the output limit separately; `/context input 16k` or `/context output 2048` sets one and keeps the other. The change applies to the next question. Limits that fit in the running server apply without a restart, so the prompt cache survives; a larger total restarts the model server, and the conversation is kept. Numbers may be written as `32768`, `32,768`, `32.768` or `32k`.
- A question that does not fit in the input limit is not sent; Bon says how many tokens it needs. An answer that stops at the output limit is marked as such.
- `/help` lists every command.

## Compacting a long conversation

The conversation grows until it fills the input limit. Compaction replaces it with a summary written by the model, so you can keep going:

- `/compact` summarizes the conversation to at most 10% of its size (never less than about 64 tokens, so a very short conversation shrinks less). `/compact 25%` uses another target, and text after the command tells the summary what to keep, for example `/compact 20% the dates and prices`.
- Auto-compaction is on by default: when 1% or less of the input limit is left, Bon compacts before sending your question. `/compact auto 10%` changes that threshold, `/compact auto off` turns it off, and `/compact auto on` (or `/compact auto`) turns it back on with the last threshold. The setting is remembered between sessions.
- `/compact status` shows the share of the context in use, its token count, how far the conversation is from auto-compaction, and the threshold.

A summary keeps goals, names, numbers and decisions, but it is shorter than the conversation and details can be lost; the smaller the target, the more is lost. In a measured run a 5,539-token conversation of nine exchanges became 407 tokens (7.3%) and Bon still answered questions about its project code, budget, date, adviser and all eight topics.
- The model-native limit is 262,144 tokens, but actual usable input depends on slot count and the output allowance. The default profile is 40,960 tokens in one slot: up to 32,768 input tokens and an 8,192-token output ceiling. The optional plain `bon2.5:27b-5gb` can run two slots (`/slot 2`), which splits the context.
- `/slot 1` reduces concurrency to one slot; `/slot 2` requests two. More slots divide the total context and can increase VRAM pressure.
- Eight GiB VRAM is nearly full while the default model runs on the tested RTX 4060 Laptop GPU. Larger contexts, `bon2.5:27b-7gb`, other GPU use, or different hardware can fail to fit.

The server uses temperature zero, top-k one, and a fixed seed. These settings improve repeatability but cannot promise bit-identical output on all hardware and runtime combinations.

## Measuring performance

`/test` runs the checks that were used to tune Bon and prints each result as soon as it is measured: time to first token, input and output tokens per second for a short question and for 2.4k- and 6k-token prompts, the share of speculative drafts accepted, GPU memory, and the prompt-cache hit rate in four situations. It takes about half a minute. `/test full` also restarts the model server to time the start-up and the first answer, and adds a 26k-token prompt and the largest prompt the input limit allows; it takes about two and a half minutes. The test texts are sized with the real tokenizer, and the conversation is not changed.

## Prompt caching

Bon always reuses what the model has already read. The system prompt is cached when the server starts, a follow-up question about the same long text skips that text, and earlier prompts are kept in system RAM so returning to one is immediate. The cache matches from the beginning of the prompt, so paste a long text first and write the question after it; changing anything before the text makes Bon read it again. There is nothing to configure.

## If the GPU runs out of memory

Bon restarts the model server by itself and repeats your question when the server dies, each time on a profile that needs less GPU memory: without speculative decoding, then with the KV cache in system RAM, then with half of the model on the GPU, and finally on the CPU only. A `[REPL] ... Restarting with: ...` line tells you which profile is active. Answers get slower but the session continues. `/context`, `/slot` or `/model` (or restarting Bon) return to the full GPU profile.

## Configuration environment variables

Bon reads optional `BON_`-prefixed environment variables for advanced tuning. Common ones are:

| Variable | Purpose |
| --- | --- |
| `BON_PORT` | Local server port (default 8080) |
| `BON_SERVER_CONTEXT_TOKENS` | Explicit context override, capped by model support |
| `BON_PARALLEL_SLOTS` | Default slot count (default 1; the MTP default model supports one) |
| `BON_MAX_OUTPUT_TOKENS` | Output limit, at most 8,192 |
| `BON_KV_CACHE_TYPE` | Override the model's KV cache type |
| `BON_FLASH_ATTN` | Flash-attention runtime setting |
| `BON_THREADS`, `BON_BATCH_SIZE`, `BON_UBATCH_SIZE` | CPU and batch tuning |

Treat overrides as experiments. Unsupported values or VRAM requirements can prevent server startup. For all implementation defaults, see `scripts/bon.py` and `tools/tool-lock.json`.
