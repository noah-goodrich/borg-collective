# Source: FastContext: Training Efficient Repository Explorer for Coding Agents

**Citation:** Zhang, Shaoqiu; Wang, Maoquan; Shi, Yuling; Wang, Yuhang; Gu, Xiaodong; Yao, Yongqiang; Fu, Rao; Fu, Shengyu (Microsoft; Shanghai Jiao Tong University). arXiv:2606.14066, 2026.
**URL:** https://huggingface.co/papers/2606.14066 (arXiv: https://arxiv.org/abs/2606.14066)
**Date accessed:** 2026-12-10
**Perspective category:** Academic (with industry authors)
**Vendor interest:** Low to medium.

## Verbatim quotes

Location: abstract / introduction.

> We present FastContext, a dedicated exploration subagent that separates repository exploration from solving.

> returns evidence rather than a patch

> improves end-to-end resolution rates up to 5.5%

Location: cost analysis (main-agent tokens).

> up to 60%

(Context: main-agent token consumption reduced up to 60%; in one GPT-5.4 SWE-bench Multilingual audit, estimated main-agent cost dropped from $282.47 to $208.92.)

## Relevance note

The most controlled evidence found for exploration-subagent fan-out: a separate explorer that returns evidence reduces the main agent's tokens (up to 60%) and modestly improves outcomes (up to +5.5 points resolution). The explorer is a small RL-trained model, so total cost falls; with an Opus explorer it would not. Domain is code repositories, not transcripts.
