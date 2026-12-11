# Source Record: Google, "Introducing EmbeddingGemma" and DeepMind model page

- **Full citation:** Google Developers Blog, "Introducing EmbeddingGemma: The Best-in-Class Open Model for On-Device Embeddings", September 2025; Google DeepMind EmbeddingGemma model page. Read 2026-12-10.
- **URL:** https://developers.googleblog.com/en/introducing-embeddinggemma/ ; https://deepmind.google/models/gemma/embeddinggemma/
- **Date accessed:** 2026-12-10
- **Evidence level:** vendor announcement
- **Perspective:** institutional/vendor
- **Track:** T1 local index engines

## Verified Quote(s)

1. "The 308M parameter model is composed of roughly 100M model parameters and 200M embedding parameters."
2. "small enough to run on less than 200MB of RAM with quantization."
3. "a 2K token context window"
4. "smaller dimensions (128, 256, or 512)"
5. "already works with your favorite tools, such as sentence-transformers, llama.cpp, MLX, Ollama"
6. DeepMind page, EmbeddingGemma 2: "8K token context window"; "740M parameter form factor"

## Key finding

A capable local embedder fits in under 200 MB RAM and runs under Ollama, llama.cpp or MLX (MLX is Apple Silicon native). Its 2K-token window means transcript turns must be chunked; Matryoshka truncation to 256 or 128 dimensions shrinks a sqlite-vec table 3 to 6x at a small quality cost. A successor, EmbeddingGemma 2 (8K context, 740M), exists per the DeepMind page; its release date was not stated. No vendor number covers embedding throughput on an M-series laptop, so the one-time cost of embedding the corpus is unmeasured.

Access status: live
