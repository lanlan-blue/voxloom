# 可选的 BiCodec 实时转换

适用于 Apple Silicon。当前适配的角色 ID 为 `huitailang`，其国语配音版本与训练语料未经独立验证。角色权重、特征和 Python 环境需另行准备，公开应用内不含这些文件。请先确认模型、数据和使用场景的授权。

## 工作原理

[微调后的 Spark 模型](https://huggingface.co/wesjos/spark-tts-genshin-charactors-new/tree/15d4ca3dc31389edd906e6f52bc2c56b2563c57b/%E7%81%B0%E5%A4%AA%E7%8B%BC)使用 [Spark 格式的提示词](https://github.com/nonwesjoe/genshin-sparktts/blob/main/infer.py)。离线阶段仅预测全局音色的 32 个离散编码，不生成台词或参考音频。用 [SparkAudio 官方 BiCodec](https://github.com/SparkAudio/Spark-TTS/tree/2f1ea9082400547242641f5271b6f941c9f439d1/sparktts) 的有限标量量化规则和投影层，将它们还原为 1024 维说话人向量。对不同的文本提示取余弦相似度均值最高的候选。此步骤是提取预训练模型的音色，无需在本机训练语言模型。

开麦时麦克风样本直接送进本机 MLX 进程。XLSR-53 第 11、14、16 层的特征均值经 BiCodec 编码和量化后，与离线选定的音色向量一起解码。没有语音转文字、网络请求或语言模型生成环节。内部为 16 kHz 单声道，使用 600 毫秒滑窗，每 200 毫秒输出一个音频块，另有约 100 毫秒前瞻。实际延迟还包含推理、音频设备和发送软件。转换保留输入的原始发音，无法自动改变方言。

## 离线导出

在独立的工作目录中准备受信任的源文件。导出脚本固定核对三个大权重的 SHA-256，限定加载本地 safetensors 和官方 XLSR-53 的 weights-only 文件。不要使用陌生的 Python 环境或脚本。

- 复制 [官方 BiCodec 权重](https://huggingface.co/SparkAudio/Spark-TTS-0.5B/tree/642071559bfc6346c2359d19dcb6be3f9dd8a05d/BiCodec)至 `base/BiCodec/model.safetensors`。
- 复制 [官方 XLSR 权重](https://huggingface.co/SparkAudio/Spark-TTS-0.5B/tree/642071559bfc6346c2359d19dcb6be3f9dd8a05d/wav2vec2-large-xlsr-53)至 `base/wav2vec2-large-xlsr-53/pytorch_model.bin`。
- 把上方微调模型的灰太狼目录文件直接放入 `wolf/`，含 tokenizer、配置和 `model.safetensors`。没有核验原始素材授权，请勿公开转发。
- 在独立 Python 3.11 环境安装 torch 2.10.0、transformers 4.52.4、numpy 和 safetensors。运行 `python export.py`。保留审计文件 `speaker-audit.npz` 在离线工作区。可按需分别执行 `python export.py encoder`、`python export.py codec`、`python export.py role`。

## 本机安装

使用已安装的本机转换环境 `~/Library/Application Support/VoxLoom/RVC/venv/bin/python`。已测试 Python 3.12.8、MLX 0.33.0、NumPy 1.26.4 和 SciPy 1.16.3。单独运行转换进程时不需要安装 torch 和 transformers。把下列文件放在 `~/Library/Application Support/VoxLoom/BiCodec/`，目录与脚本应为当前用户所有，禁止组或其他用户写入。

```text
worker.py
models/bicodec.npz
models/wav2vec.npz
models/huitailang.npz
```

重新打开应用后选择灰太狼，先用「试说」测试。切换引擎时先停麦。卸载时退出应用后移走上述 BiCodec 目录即可。Python 子进程可以读取变声期间的原声 PCM，请只使用可信运行环境。

## 可选的实时分块微调

在包含 MLX、NumPy 和 SciPy 的环境中运行 `python adapt.py 训练目录 验证目录 测试目录`。每个目录放不同说话人的 16 kHz、16 位、单声道真人普通话 WAV。仅微调现成 BiCodec 的量化前投影层，冻结角色声纹和解码器。完整句子产生目标内容特征，在相同输入的短窗上用带正则化的最小二乘法拟合投影残差。训练过程不生成参考音频。输出 `models/huitailang.stream.npz` 绑定本地音色文件的 SHA-256，随音卡复制。微调开关通过命令行的 `--stream` 传给 worker。未启用时直接读取导出模型。可运行 `python test_worker.py` 验证适配文件、停顿和异常处理，无需打开麦克风。

测试选取 [AISHELL-1 语料](https://huggingface.co/datasets/shenyunhang/AISHELL-1/tree/2724409d538167445e43ebf846990319f12a1cbf)中 88 位说话人，每人一句，训练、验证、测试分别为 64、12、12 句。该微调针对实时分块造成的内容特征偏差，不衡量或改变角色音色相似度。没有可核实的原片对白用于额外声纹微调。

本机留出测试共 2,840 个内容帧。短窗与原模型整句特征的平均余弦相似度，微调前后分别为 0.6802 与 0.7553，量化后为 0.6147 与 0.6817。该结果仅说明短窗与整句模式的差距缩小，无法替代原片听感验证。
