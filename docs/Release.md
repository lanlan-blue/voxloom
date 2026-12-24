**织声 3.0 · 本机实时 AI 变声 · macOS 14 及以上 · Apple Silicon 与 Intel**

下载 **VoxLoom-macOS.zip**，解压后打开应用。36 个普通预设可直接试听。公开包内置 MeanVC2 转换模型，角色声线需要在自己的 Mac 上绑定。演示机的角色音色特征和参考录音未随包分发。

1. 选一个角色，点「AI 变声」，导入你有权使用的单人说话声，推荐 5–8 秒。首次绑定需另外下载约 387 MB 的提取模型，或从本地文件安装。
2. 看到绿色 AI 标记后，戴上耳机，选择麦克风和耳返或虚拟声卡，点「启动 AI 变声」。音频在本机处理。试听、文件变声和 WAV 录音也支持 AI。
3. 应用窗口在前台时，可用 ⌘1、⌘2、⌘3 切换已绑定的熊二、奶龙和奶娃。切换有短暂静音，跨普通模式和 AI 模式请先停麦。AI 模式里的后期开关不关闭 AI。
4. 需要将声音送进通话软件时，在「音频设置」安装 **VoxLoom Cable**，重启后在两边选同一张虚拟声卡。ZIP 内含安装器，无需重复下载 PKG。

**已知限制**　模拟麦克风至虚拟声卡约 430–440 毫秒，移调另加约 27 毫秒。硬件、负载和通话软件会影响实际表现。应用和驱动采用临时签名，PKG 未签名，均未经 Apple 公证。安装驱动需管理员授权并重启。若系统阻止打开，可[从源码构建](https://github.com/lanlan-blue/voxloom#从源码构建)。

[AI 操作和实测](https://github.com/lanlan-blue/voxloom/blob/v3.0.0/docs/AI.md) · [模型与许可](https://github.com/lanlan-blue/voxloom/blob/v3.0.0/NOTICE) · [声卡安装与卸载](https://github.com/lanlan-blue/voxloom/blob/v3.0.0/Driver/README.md)
