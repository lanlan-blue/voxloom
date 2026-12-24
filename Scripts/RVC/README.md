# 可选的本机 RVC v2 适配器

公开应用内置 Swift 进程接口。本目录的 `worker.py` 适配独立安装的 [rvc-mlx-realtime](https://github.com/tizee/rvc-mlx-realtime/tree/95a69ae2467738c605762bb5e84e8cdcef09d83d)。Apple Silicon 上的 MLX 使用 Metal 推理。此仓库和发布包不包含该第三方引擎、Python 环境或角色模型。启用前应确认已获得所需权限，核对模型和配音版本。

## 本机目录约定

在 `~/Library/Application Support/VoxLoom/RVC/` 使用下列结构。目录和脚本应为当前用户所有且组及其他用户不可写。应用只查找固定路径，启动时不下载外部内容。

```text
worker.py
venv/bin/python
models/hubert.npz
models/rmvpe.npz
models/<role>.npz
models/<role>.json
```

- 使用可独立导入 `rvc_mlx_rt.engine.rvc_engine` 和 `rvc_mlx_rt.realtime.stream` 的本机 Python 虚拟环境。测试版本为 Python 3.12.8、MLX 0.33.0、NumPy 1.26.4、SciPy 1.16.3。将本目录的 worker.py 放到上述位置。先在安装目录检查 `venv/bin/python -I -B -c "from rvc_mlx_rt.realtime.stream import StreamProcessor"`。
- 输入为上游 MLX 格式的 RVC v2 F0 权重与同名配置。仅用可信来源预先转换的 NPZ，避免加载不可信的 pickle。公开包不会打开 PTH、索引或任意脚本路径。模型和依赖需要单独核验。
- 目前支持的本机角色 ID 为 `haimianbaobao`、`paidaxing`、`lanyangyang`、`sunwukong`、`labixiaoxin`（日版候选）、`xiongda`、`xionger`、`guangtouqiang`、`huitailang`。ID 只用于定位本机文件，不代表已取得对应模型。重启后可用模型显示「RVC·待核」或「RVC·日版」。已导入的用户声线优先。可在「AI 变声」关闭启用，恢复普通拟声。需要切换不同 RVC 角色或切换引擎时先停麦。
- 卸载时退出应用，移走上述可选目录。MeanVC2、个人音卡与虚拟声卡均独立。

## 验证范围

测试使用 [lowo 的两个 40 kHz 权重](https://huggingface.co/lowo/RVC-weights/tree/910b8a4256316aff898ec6f044709037eff76458)和 [chaye741 的 48 kHz 权重](https://huggingface.co/chaye741/RVC-Voice-Models/tree/acfd9f836ca1fc862a594bc303cfccee8d565e94/weights)，公共模型来自 [Applio](https://huggingface.co/IAHispano/Applio/tree/fa013c74c160d5d9964da9b128b0485f3312a105/Resources)。前两者所在仓库标注 AGPL-3.0，后者未核实权重授权。三个模型均直接推理，没有额外微调，也没有把生成结果作为训练数据。无法确认原片集数、配音地区或是否使用过合成数据。

Swift 在后台启动进程，通过本地管道收发 200 毫秒的单声道浮点音频。模型预热后才接入实时处理，输出异常、掉线和超时会停止处理。首次载入可能需要数十秒。软件不会把麦克风设备权限交给 Python，但变声期间该进程会收到原声 PCM，请只运行可信环境。

在一台 M4 Mac 上逐个测试 48 kHz 输入，22 块音频每块 200 毫秒，海绵宝宝、派大星、懒羊羊单块处理中位耗时约 88、85、95 毫秒。这些数字不含实际设备、输入积累、输出缓冲和通话软件延迟。并行运行其他模型时处理可能超过分块时长并导致卡顿。


## 3.4 的实时输入微调

本机验证使用 [thunderokc 发布的孙悟空](https://huggingface.co/thunderokc/RVC/tree/c7a15164bc9f6d7f3c0dfa2992f5b0d10d29e74d)和 [Hoga2 发布的日版蜡笔小新](https://huggingface.co/Hoga2/Rvc_shinosuke_JP/tree/52b2d175669dce366e8b66036d15d9b75e68fc6d)。检查点元数据分别为 RVC v2 48 kHz 525 轮、40 kHz 5 轮，均启用 F0。具体配音人、版本和训练素材没有独立验证，日版候选不能当成台配。软件不分发这些权重。

`stream_tune.py` 对齐完整句子和 570 毫秒滑窗的 HuBERT 特征。每次前进 200 毫秒，仅用窗口末端的 14 个特征帧做匹配。通过正则化最小二乘法更新原模型的 `enc_p.emb_phone.weight`，更新范数上限为原权重的 10%。用验证集选择正则系数。冻结说话人向量、音高层与解码器。模型没有接触新角色录音。

1. 准备获准使用的真人录音目录，分为 `train`、`dev`、`test`。每位说话人一句，文件名为不同的说话人 ID。每句 1–10 秒，16 kHz 单声道 16 位 PCM WAV。
2. 在此目录用上方 MLX 环境运行 `python stream_tune.py 录音目录 模型目录 新输出目录 sunwukong labixiaoxin`，按需只指定一个已安装的角色。输出文件不能已存在。无需启动麦克风。
3. 把输出的 `<role>.stream.npz` 放在对应本机模型旁。更新本机 worker.py，重启应用，在「AI 变声 → 实时输入」比较两种设置。首次使用默认选用已安装的分块微调。每次加载微调时校验原模型 SHA-256、张量形状和数值。若校验不通过，可切回「原模型」。运行 `python test_stream_tune.py` 可以用 NumPy 和 SciPy 做离线测试。

以 [AISHELL-1](https://huggingface.co/datasets/shenyunhang/AISHELL-1/tree/2724409d538167445e43ebf846990319f12a1cbf) 的 88 位说话人验证。训练、验证和测试分别为 64、12 和 12 人。测试集上，孙悟空短窗相对整句投影的均方误差从 0.2930 降至 0.2029，小新从 0.0977 降至 0.0664。这些数值只衡量输入特征一致性，无法验证角色还原度。

## 停顿降噪

RVC 有时会把说话间隙的微弱输入放大为嗡声。当前主分支的 `worker.py` 用 80 毫秒的原声均方根音量控制输出，在音量为 0.0025 到 0.0085 之间平滑过渡，再做 22 毫秒平滑。沿用转换器的 65 毫秒预读，避免把门限错用在下一块的语音上。原模型和分块微调共用此处理。说话特别轻时可能衰减，可用「试说」确认麦克风电平。

该脚本在可选的 RVC 目录中独立更新。更新前先停麦，替换脚本后再开麦。详见[辨字与停顿复测](../../docs/StreamEvaluation.md)。
