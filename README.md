# VoxLoom · MeanVC2 40 ms

ONNX weights for the on-device short-chunk mode in [VoxLoom](https://github.com/lanlan-blue/voxloom). Licensed under [Apache 2.0](LICENSE).

The models are derived from [ASLP-lab/MeanVC2](https://huggingface.co/ASLP-lab/MeanVC2/tree/39cdd19522fe896c227da691314d9a0e3b995486) by Guobin Ma and collaborators, Northwestern Polytechnical University and collaborators. The source code is available at [ASLP-lab/MeanVC2](https://github.com/ASLP-lab/MeanVC2).

- asr80.int8.onnx is a streaming export of fastu2pp_80ms.pt, a WeNet Fast-U2++ encoder with a stride of 8 feature frames and a cache size of 4.
- gtm40.onnx and dit40.int8.onnx are the timbre memory and the 40 ms + 40 ms DiT of meanvc2_40ms_40ms.safetensors.
- VoxLoom adapted the [kiarina exporter](https://github.com/kiarina/meanvc2_onnx/tree/2285344b29d23a1a76d8032a12fe38f5dbe21de4/tool) for these checkpoints, with per-channel dynamic INT8 quantization of MatMul and Gemm weights for the ASR and DiT. The memory graph is FP32. See [attribution](EXPORTER-NOTICE).

No speaker-specific training, reference audio or target embeddings are included. Use only voices you have permission to use. No upstream endorsement is implied.
