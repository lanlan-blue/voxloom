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
- 当前映射为 `haimianbaobao`、`paidaxing`、`lanyangyang`。重启后可用模型显示「RVC·待核」。已导入的用户声线优先。可在「AI 变声」关闭启用，恢复普通拟声。需要切换不同 RVC 角色或切换引擎时先停麦。
- 卸载时退出应用，移走上述可选目录。MeanVC2、个人音卡与虚拟声卡均独立。

## 验证范围

测试使用 [lowo 的两个 40 kHz 权重](https://huggingface.co/lowo/RVC-weights/tree/910b8a4256316aff898ec6f044709037eff76458)和 [chaye741 的 48 kHz 权重](https://huggingface.co/chaye741/RVC-Voice-Models/tree/acfd9f836ca1fc862a594bc303cfccee8d565e94/weights)，公共模型来自 [Applio](https://huggingface.co/IAHispano/Applio/tree/fa013c74c160d5d9964da9b128b0485f3312a105/Resources)。前两者所在仓库标注 AGPL-3.0，后者未核实权重授权。三个模型均直接推理，没有额外微调，也没有把生成结果作为训练数据。无法确认原片集数、配音地区或是否使用过合成数据。

Swift 在后台启动进程，通过本地管道收发 200 毫秒的单声道浮点音频。模型预热后才接入实时处理，输出异常、掉线和超时会停止处理。首次载入可能需要数十秒。软件不会把麦克风设备权限交给 Python，但变声期间该进程会收到原声 PCM，请只运行可信环境。

在一台 M4 Mac 上逐个测试 48 kHz 输入，22 块音频每块 200 毫秒，海绵宝宝、派大星、懒羊羊单块处理中位耗时约 88、85、95 毫秒。这些数字不含实际设备、输入积累、输出缓冲和通话软件延迟。并行运行其他模型时处理可能超过分块时长并导致卡顿。
