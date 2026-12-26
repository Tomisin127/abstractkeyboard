"""Writes a tiny random-weight Llama-architecture GGUF (a few hundred KB).  It predicts nonsense, but it is a
real GGUF that llama.cpp loads, so it exercises the whole scoring path in tests without a download."""
import sys
import numpy as np
import gguf

def make(path: str, seed: int = 0) -> str:
    rng = np.random.default_rng(seed)
    words = ["the", "of", "and", "to", "a", "in", "is", "yellow", "hello", "world", "i", "you", "that", "was", "for", "it"]
    letters = list("abcdefghijklmnopqrstuvwxyz") + list(".,'!?")
    byte_toks = [f"<0x{b:02X}>" for b in range(256)]      # byte fallback, as every real SentencePiece model has
    tokens = ["<unk>", "<s>", "</s>"] + byte_toks + ["\u2581"] + letters + ["\u2581" + w for w in words]
    scores = [0.0, 0.0, 0.0] + [0.0] * 256 + [-5.0] + [-8.0] * len(letters) + [-1.0] * len(words)
    types = [2, 3, 3] + [6] * 256 + [1] + [1] * len(letters) + [1] * len(words)
    V, E, L, FF, H = len(tokens), 64, 2, 128, 4

    w = gguf.GGUFWriter(path, "llama")
    w.add_name("toy")
    w.add_context_length(256)
    w.add_embedding_length(E)
    w.add_block_count(L)
    w.add_feed_forward_length(FF)
    w.add_head_count(H)
    w.add_head_count_kv(H)
    w.add_layer_norm_rms_eps(1e-5)
    w.add_rope_dimension_count(E // H)
    w.add_vocab_size(V)
    w.add_tokenizer_model("llama")
    w.add_token_list(tokens)
    w.add_token_scores(scores)
    w.add_token_types(types)
    w.add_bos_token_id(1)
    w.add_eos_token_id(2)
    w.add_unk_token_id(0)

    def mat(*shape):
        return (rng.standard_normal(shape) * 0.15).astype(np.float32)

    w.add_tensor("token_embd.weight", mat(V, E))
    for i in range(L):
        w.add_tensor(f"blk.{i}.attn_norm.weight", np.ones(E, np.float32))
        w.add_tensor(f"blk.{i}.attn_q.weight", mat(E, E))
        w.add_tensor(f"blk.{i}.attn_k.weight", mat(E, E))
        w.add_tensor(f"blk.{i}.attn_v.weight", mat(E, E))
        w.add_tensor(f"blk.{i}.attn_output.weight", mat(E, E))
        w.add_tensor(f"blk.{i}.ffn_norm.weight", np.ones(E, np.float32))
        w.add_tensor(f"blk.{i}.ffn_gate.weight", mat(FF, E))
        w.add_tensor(f"blk.{i}.ffn_up.weight", mat(FF, E))
        w.add_tensor(f"blk.{i}.ffn_down.weight", mat(E, FF))
    w.add_tensor("output_norm.weight", np.ones(E, np.float32))
    w.add_tensor("output.weight", mat(V, E))
    w.write_header_to_file()
    w.write_kv_data_to_file()
    w.write_tensors_to_file()
    w.close()
    return path

if __name__ == "__main__":
    print(make(sys.argv[1] if len(sys.argv) > 1 else "toy.gguf"))
