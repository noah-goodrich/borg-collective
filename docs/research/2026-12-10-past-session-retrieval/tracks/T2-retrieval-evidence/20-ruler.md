# Source: RULER: What's the Real Context Size of Your Long-Context Language Models?

**Citation:** Hsieh, Cheng-Ping; Sun, Simeng; Kriman, Samuel; Acharya, Shantanu; Rekesh, Dima; Jia, Fei; Zhang, Yang; Ginsburg, Boris (NVIDIA). arXiv:2404.06654 (Apr 9, 2024; rev. Aug 6, 2024). COLM 2024.
**URL:** https://arxiv.org/abs/2404.06654
**Date accessed:** 2026-12-10
**Perspective category:** Academic
**Vendor interest:** Low to medium (NVIDIA).

## Verbatim quotes

Location: abstract.

> these models all claim context sizes of 32K tokens or greater

> only half of them can maintain satisfactory performance at the length of 32K

> Despite achieving nearly perfect accuracy in the vanilla NIAH test

> almost all models exhibit large performance drops as the context length increases

## Relevance note

Establishes that the vanilla needle-in-a-haystack test overstates usable context: models that pass it still degrade on harder retrieval and aggregation tasks well inside their advertised window. Dated (2024 models); newer frontier models have moved the curve (see the Opus 4.6 record), but the gap between claimed and effective context persists in later benchmarks.
