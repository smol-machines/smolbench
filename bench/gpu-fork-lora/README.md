# GPU fork pool: QLoRA fine-tuning on one H100

A golden smolvm VM loads a 7B base model once, then forks into N learners that share the frozen 4-bit weights in GPU memory. Each learner trains its own LoRA adapter, with CUDA remoted to a host daemon. The same Unsloth QLoRA workload also runs as N cold Docker replicas for comparison.

On one H100 on 2026-07-20, 16 forked learners reached 9,628 tok/s in 43.9 GB. The container arm peaked at 7,088 tok/s at N=8 and ran out of GPU memory above about N=10.

- `QUICKSTART.md`: the fastest path to reproduce, from building smolvm with its CUDA shims to the baked machine.
- `BENCHMARKS.md`: every measured number.
- `REPRODUCIBILITY.md`: the host, guest and engine versions.
- `bench/`: the one-command head-to-head, `benchmark.sh`, smolvm forks against container replicas.
- `qlora_train.py`: the workload both arms run.

It needs Linux with an NVIDIA GPU and `/dev/kvm`, and smolvm built from source together with its CUDA shims.

These files moved here from smolvm's `demo/` folder, where they arrived with smolvm #695. They refer to `QA-LOG.md`, `PERF-LOG.md` and `OPTIMIZATIONS.md`, the defect and experiment logs from the same runs, which stay in [smolvm's history](https://github.com/smol-machines/smolvm/tree/216a40d6455fa876beb6b16af5c7cfec29036c26/demo). The two Python files are formatted for this repo's ruff; their code is unchanged.
