# VoxLoom Cable 虚拟声卡

VoxLoom Cable 是可单独使用的 macOS Core Audio 虚拟设备。写入它的立体声混音可以从同名的输入设备读取。由 VoxLoom 应用负责变声，驱动只负责转接。已有可用的回环设备时可以跳过安装。

```text
真实麦克风 → VoxLoom 变声 → VoxLoom Cable 输出端
                                    ↓
通话 / 录屏应用 ← 选择麦克风 VoxLoom Cable 输入端
```

## 安装与使用

1. 使用 macOS 14 或更高版本。打开 `VoxLoomCable.pkg`，按 macOS 安装器提示进行管理员授权。驱动安装在 `/Library/Audio/Plug-Ins/HAL/VoxLoomCable.driver`。
2. 保存工作并重启 Mac。打开「音频 MIDI 设置」确认列表中出现 **VoxLoom Cable**，应显示 2 入、2 出、48 kHz。
3. 在 VoxLoom 中选择真实麦克风，虚拟输出选 **VoxLoom Cable**。开始变声，并根据系统提示允许使用麦克风。
4. 在 Discord、OBS 或会议软件中将麦克风设为 **VoxLoom Cable**。扬声器保持使用耳机或实体设备。若软件在安装前已打开，请退出后重新打开。
5. 先在目标软件的麦克风测试页说一句话，查看输入电平或回放效果。使用耳机可避免啸叫。关闭 VoxLoom 输出后，在没有其他程序写入这张声卡时，输入应恢复静音。

**这是共享音频通道。** 任何同时向这张声卡输出声音的程序都会进入同一份混音。避免将会议扬声器也设为该设备，否则对方可能听到自己。录音或开会前请确认所选设备与音源。

默认构建仅对驱动使用临时签名，安装包没有 Developer ID 签名或 Apple 公证。系统可能拒绝打开下载的包。可检查源码后在本机编译，也可以使用已有的虚拟声卡。无需关闭系统安全保护。

## 卸载

1. 退出正在使用设备的软件。
2. 在 Finder 按 ⇧⌘G，前往 `/Library/Audio/Plug-Ins/HAL/`。只将 `VoxLoomCable.driver` 移到废纸篓，按系统提示授权。
3. 重启 Mac，在「音频 MIDI 设置」检查设备已消失。

删除应用不会移除系统级声卡。若还要清理安装收据，可在移除驱动后执行 `sudo pkgutil --forget io.github.lanlan-blue.voxloom.driver`。这条命令仅清理收据。

## 构建与验证

需要 macOS、Xcode Command Line Tools。在仓库根目录运行以下任一命令。

```sh
./Driver/test.sh    # 编译驱动，在独立进程中测试打包前的 .driver
./Driver/build.sh   # 执行相同的测试，成功后生成 dist/VoxLoomCable.pkg
```

这两个脚本都不会安装驱动、操作麦克风、重启服务或修改默认音频设备。分发时可通过环境变量 `DRIVER_SIGN_IDENTITY`、`INSTALLER_SIGN_IDENTITY` 指定自己的应用与安装器签名身份。公证需另行完成。

- 驱动是用户空间的 C11 AudioServerPlugIn，包含 Apple Silicon 和 Intel 两种架构。设备 UID 为 `io.github.lanlan-blue.voxloom.cable`。
- 音频格式固定为 48,000 Hz、双声道、交错 Float32 PCM。设备允许作为默认输入，不允许作为默认扬声器或系统提示音输出。
- 读取和写入使用同一个采样时间轴。每帧都有时间标签，遇到未写入的区间或过期数据时返回静音。音频回调不加锁、不分配内存、不执行磁盘或网络操作。
- `TestCable.c` 通过 CFPlugIn 发现并加载已编译的驱动，模拟宿主，验证属性、时钟、跨缓冲区传输、多客户端、启停和静音行为。离线测试未覆盖系统安装、真实音频服务加载或具体通话应用的兼容性，需要安装后按上面的步骤验收。

Apple 的[音频服务插件说明](https://developer.apple.com/documentation/coreaudio/creating-an-audio-server-driver-plug-in)介绍了 HAL 插件的安装与检查方法。[公证说明](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution/)介绍了下载插件的签名与系统限制。
