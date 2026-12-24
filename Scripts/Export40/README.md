# 重新导出 MeanVC2 的 40 ms 模型

这是可选的开发工具。日常打包可直接运行 [prepare-ai.sh](../prepare-ai.sh)，从[固定版本](https://github.com/lanlan-blue/voxloom/tree/cd3ce11a9afcd0ece40deb1d683fba020bf38702)下载已导出的三个图。

## 从官方权重复现

下列命令从仓库根目录运行。测试环境是 Apple Silicon、Python 3.11.14 和 CPU。请使用带有 tar 安全解包过滤器的 Python 3.11.4 或更高的 3.11 版本。

```sh
python3.11 -m venv .build/export40/venv
.build/export40/venv/bin/python -m pip install -r Scripts/Export40/requirements.txt
.build/export40/venv/bin/python -B Scripts/Export40/export.py
```

程序用 curl 下载 [MeanVC2 源码](https://github.com/ASLP-lab/MeanVC2/tree/13acf84c1bf135ea5edad9c245b345289b06b33e)、[kiarina 的 ONNX 导出工具](https://github.com/kiarina/meanvc2_onnx/tree/2285344b29d23a1a76d8032a12fe38f5dbe21de4/tool)和[官方权重](https://huggingface.co/ASLP-lab/MeanVC2/tree/39cdd19522fe896c227da691314d9a0e3b995486)。每次运行都会核对四个输入文件的 SHA-256，再从经过验证的归档加载代码。下载缓存在 `.build/export40/inputs`。已有缓存时可以离线执行。

`fastu2pp_80ms.pt` 导出为 ASR 编码器，`meanvc2_40ms_40ms.safetensors` 导出为全局音色记忆 GTM 和 40 ms 分块、40 ms 前瞻的 DiT。导出使用 ONNX opset 17，ASR 与 DiT 的 MatMul、Gemm 权重进行逐通道 INT8 动态量化。三个发布文件为 `asr80.int8.onnx`、`gtm40.onnx` 和 `dit40.int8.onnx`。结果连同两个浮点对照图写入 `.build/export40/graphs`，不会替换应用里的模型。可将打印的摘要与[发布摘要](https://github.com/lanlan-blue/voxloom/blob/cd3ce11a9afcd0ece40deb1d683fba020bf38702/SHA256SUMS.txt)对照。

## 如何读验证结果

导出后自动对照 PyTorch。若要复查本次生成的五个图，可给最后一条命令加 `--check-only`。验证采用固定随机种子的数值输入，不读取个人录音或麦克风。PyTorch 和 ONNX 各自维护缓存，连续运行 16 个 ASR 窗口和 31 个 DiT 窗口，分别检查一步和三步推理。

FP32 输出的最大绝对误差应小于 0.0001，量化路径的整体余弦相似度应高于 0.995。测试机上，ASR 与 DiT 串联的三步预测分别得到约 0.00000191 和 0.99964。这些数值反映导出前后的计算一致性。角色听感和麦克风到声卡的延迟需要另外测试。

[上游署名](../../ThirdParty/MeanVC2/HostLoop-NOTICE) · [模型许可](../../NOTICE)
