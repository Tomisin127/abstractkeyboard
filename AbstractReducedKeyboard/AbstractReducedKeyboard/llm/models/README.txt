Put one or more .gguf language models in this folder.

Good choices for scoring words as you type (small = fast on a normal CPU):
  * SmolLM2-135M or SmolLM2-360M   (Q8_0 or Q4_K_M)
  * Qwen2.5-0.5B                    (Q4_K_M)
Base ("not instruct") models and instruct models both work.  Anything llama.cpp can load works.

The keyboard uses the first .gguf found here unless you pick another in Options > AI ranking.
