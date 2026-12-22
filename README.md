# 织声 VoxLoom

一款中文原生 Mac 变声器。选个角色，戴上耳机，边说边调。通过附带的 **VoxLoom Cable 虚拟声卡**，把变声后的声音送进通话、直播或录屏软件。

**[下载 macOS 版](https://github.com/lanlan-blue/voxloom/releases/latest/download/VoxLoom-macOS.zip) · [备用下载](https://raw.githubusercontent.com/lanlan-blue/voxloom/builds/VoxLoom-macOS.zip) · [校验和](docs/SHA256SUMS.txt) · [虚拟声卡安装与卸载](Driver/README.md) · [设计参考](docs/Research.md) · [English](docs/English.md)**

![织声的十二种音色、调音台、麦克风与虚拟声卡选择器](docs/VoxLoom.jpg)

[发行记录与独立驱动安装包](https://github.com/lanlan-blue/voxloom/releases/latest)

## 从试听开始

1. 点击上方链接下载 `VoxLoom-macOS.zip`，解压后打开应用。需要 macOS 14 或更高版本，支持 Apple Silicon 与 Intel。
2. 选中「星际旅人」，点右上方的「试听」，再换成「复古电台」或「小黄叽」。预览由 macOS 的 Tingting 语音在本机生成，麦克风保持关闭。若缺少该语音，可在「文件变声」中导入自己的素材。
3. 想听自己的声音，可连接耳机，在「音频设置」选好麦克风与耳返设备，打开「耳返」并「启动变声」。首次启动时允许麦克风访问。录音、文件变声与本机试听均无需安装驱动。

> 当前构建使用临时签名，PKG 未签名，均未经 Apple 公证。macOS 可能拦截下载的应用或安装包。可检查源码后[在本机编译](#从源码构建)。请保留系统安全保护。

## 把声音接进通话

```text
实体麦克风 → 变声处理 ─┬→ VoxLoom Cable → 通话软件选择同名麦克风
            音效混入 ─┤
                      ├→ 耳机监听
                      └→ WAV 录音
```

- 在「音频设置」中点击「安装 VoxLoom Cable」，按系统提示用管理员身份确认，保存工作后重启 Mac。安装器随应用提供。已有 BlackHole 2ch 时也可以直接选择它。
- 回到织声，选择实体麦克风和虚拟声卡，启动变声。在 Discord、OBS 或会议软件中将**麦克风**设为同一张虚拟声卡，扬声器选耳机。先用目标软件的麦克风测试检查电平。
- 无声时看底部电平，确认没有选择「不发送 · 仅本地」。如果更换了设备，请停止变声，在音频设置里刷新。若效果被削弱，可试着降低通话软件的降噪强度。
- 这是一条共享通道，其他程序写到同一声卡的声音也会混入。**关闭效果会发送原声**，需要停止传输时请点「停止变声」。耳返只控制自己听见的声音。

## 可以怎么玩

| 功能 | 操作 |
| --- | --- |
| 12 种预设 | 从原声、低音炮到机械纪元和幽灵回声。悬停点爱心收藏，随机按钮切换 |
| 调音台 | 音高 ±12 半音、明亮度、混响、干湿比例、输出音量。进阶页可调机械感、无线电、失真、回声与噪声门 |
| 自定义 | 点「另存音色」保存调音参数。自定义卡片可右键删除。输出音量对所有音色生效 |
| 音效板 | 星光、过关、激光、鼓点、气泡、失误。开麦时混入输出与录音，待机时本地试听 |
| 录音与文件 | 开麦后可以录制处理结果。也可拖入系统能解码的音频，试听前 15 秒，导出完整单声道 16 位 WAV |
| 窗口快捷键 | ⌘ 1–9 切换前九种预设，⌥ 1–6 播放音效，⌘ ↩ 启停，⌘ O 打开音频，⌘ , 打开设置 |

应用无需账户和模型下载。变声使用本地数字信号处理，不含 AI 声音克隆。预览使用临时文件，收藏与自定义预设保存在系统偏好设置。织声本身不会上传音频，也不会改动系统默认输入输出。接收声音的通话软件有自己的数据处理方式。

## 从源码构建

在 Mac 上安装包含 Swift 6 和 Swift Testing 的 Xcode 或 Command Line Tools，确保选中了对应的开发工具目录。

```sh
git clone https://github.com/lanlan-blue/voxloom.git
cd voxloom
./Scripts/test.sh
./Scripts/build.sh
open dist/VoxLoom.app
```

构建脚本会生成通用应用、ZIP 和独立的 `dist/VoxLoomCable.pkg`，只做打包和验证，不安装驱动。建议用应用包启动，以便 macOS 正确显示麦克风权限用途。

| 模块 | 内容 |
| --- | --- |
| [VoxDSP](Sources/VoxDSP) | C 处理器、移调、声码器、滤波与六种合成音效 |
| [AudioKitCore](Sources/AudioKitCore) | AUHAL 麦克风采集、独立设备时钟、重采样、录音与路由保护 |
| [StudioCore](Sources/StudioCore) · [VoxLoom](Sources/VoxLoom) | 预设、流式文件转换、SwiftUI 界面与权限 |
| [Driver](Driver) | 独立 48 kHz、双声道 Core Audio 回环驱动 |
| [Loopback](Tests/Loopback) | 从安装包中解出驱动，模拟宿主比对 144,000 帧立体声音频 |

测试使用合成信号，不录取麦克风。真实系统加载、麦克风权限和不同通话软件的适配仍需在目标 Mac 上验证。蓝牙耳机切换通话模式时可能改变采样率，如遇提示请重新选择设备。音高变化引入约 27 毫秒的处理延迟，实际总延迟还受设备、缓冲和通话软件影响。

[MIT 许可证](LICENSE) · [角色图集与生成提示词](docs/Art.md)
