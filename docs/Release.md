**织声 3.4.0 · 本机实时 AI 变声 · macOS 14 及以上 · Apple Silicon 与 Intel**

下载 **VoxLoom-macOS.zip**，解压后打开应用。ZIP 内含可选的 VoxLoom Cable 安装器。仅单独安装虚拟声卡时需要另下 PKG。

## 3.4 本机模型与实时输入

- 新增可选的 [BiCodec 实时转换](https://github.com/lanlan-blue/voxloom/tree/v3.4.0/Scripts/BiCodec)。从预训练的 Spark 模型提取全局音色编码，开麦时只在本机处理语音。
- 扩展 RVC v2 角色映射。有适配参数时，在「AI 变声 → 实时输入」切换「原模型」和「分块微调」。微调针对普通话短窗的内容特征，冻结角色音色。模型保留输入口音。
- 支持单独比较本机待核参考和已绑定声线。候选默认关闭。旧绑定保持不变。

公开安装包不含可选环境、角色权重、参考录音或微调参数。RVC 与 BiCodec 需 Apple Silicon 和独立安装的本机 Python 环境。切换这两类模型前请先停麦。

[普通话辨字测试与模拟声卡延迟](https://github.com/lanlan-blue/voxloom/blob/v3.4.0/docs/StreamEvaluation.md)

## 已有模型与音卡

- 支持[基于两套 MeanVC2 预训练权重微调](https://github.com/lanlan-blue/voxloom/tree/v3.4.0/Scripts/TrainCard)，在「AI 变声」导入 .voxvoice 文件，核对对应角色和测试记录，切换微调前后的音色。原有录音绑定仍可使用。
- Apple Silicon 可另装[本机 RVC 适配器](https://github.com/lanlan-blue/voxloom/tree/v3.4.0/Scripts/RVC/)。RVC 角色权重、Python 环境和微调音卡均不包含在下载包中。配音版本待核。切换独立模型前请先停麦。
- 保留上一版的分块接缝修正与停顿降噪。下表适用于内置 MeanVC2。

## 通话优先模式

| 模式 | 模型分块 | 模拟麦克风到虚拟声卡 |
| --- | ---: | ---: |
| 通话优先（默认） | 40 毫秒 | 约 260–270 毫秒 |
| 音质优先 | 120 毫秒 | 约 410–420 毫秒 |

在一台 Apple Silicon Mac 上用四种声线测试，使用模拟 HAL 宿主和包内驱动，关闭调音台后期。移调另加约 27 毫秒。实际麦克风、输出设备和通话软件会增加延迟。

- 停麦后，点角色名上方的 AI 菜单或「AI 变声」切换模式。所有 AI 声线共用这一设置，已绑定的声线无需重新导入。
- 开麦时点其他 MeanVC2 卡片即可切换目标声线，无需重新加载模型。切回普通预设前请先停麦。
- 开麦时可查看应用内部延迟估算值。录音时建议说完最后一句再等半秒停麦。

## 试说与角色调音

- 点「试说」录一遍原声，再切换角色听同一句。最多 8 秒，录制时不接入虚拟声卡或耳返，关闭窗口时删除临时录音。
- 声线面板新增「尾音走向」。熊大和熊二绑定 AI 后还可打开「早期动画调音」，两档各自校准。

## 第一次使用

公开版包含 36 个 DSP 预设和通用 MeanVC2 模型。演示机上的熊二、奶龙、奶娃和熊大为本机绑定。参考录音和音色特征没有上传或打包。项目尚未核实这些角色有可公开分发的专用开源权重。AI 不会自动改变口音。

1. 选一张卡片，点「AI 变声」，导入获准使用的单人录音，推荐 5–8 秒。首次绑定需下载约 387 MB 的提取模型，或从文件安装。
2. 卡片出现绿色 AI 标记后，戴好耳机，选择麦克风和耳返或虚拟声卡，点「启动 AI 变声」。窗口在前台时，⌘1、⌘2、⌘3、⌘5 可分别选择已启用 AI 的熊二、奶龙、奶娃、熊大。
3. 需要接入通话时，在「音频设置」安装 VoxLoom Cable。管理员确认并重启 Mac 后，在织声和接收软件里选同一张声卡。

本版由 GitHub Actions 从版本标签构建并验证。校验和见本页的 **SHA256SUMS.txt**。应用和驱动使用临时签名，PKG 未签名，均未经 Apple 公证。若系统阻止打开，可[从源码构建](https://github.com/lanlan-blue/voxloom/tree/v3.4.0#从源码构建)。

[AI 操作和实测](https://github.com/lanlan-blue/voxloom/blob/v3.4.0/docs/AI.md) · [短分块模型导出](https://github.com/lanlan-blue/voxloom/tree/v3.4.0/Scripts/Export40) · [模型与许可](https://github.com/lanlan-blue/voxloom/blob/v3.4.0/NOTICE) · [声卡安装与卸载](https://github.com/lanlan-blue/voxloom/blob/v3.4.0/Driver/README.md)
