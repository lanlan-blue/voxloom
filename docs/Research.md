# 主流变声器采用了哪些交互

以下按功能比较代表性产品。厂商公布的功能无法直接说明市场占有率或延迟表现。

| 参考产品 | 官方资料中的使用方式 | 织声里的对应操作 |
| --- | --- | --- |
| [Voicemod](https://support.voicemod.net/hc/en-us/articles/360014300760-Voicemod-Features-Free-vs-PRO) 与 [VoiceLab](https://support.voicemod.net/hc/en-us/articles/360014369639-VoiceLab-How-does-it-work) | 选音色、边说边听、叠加音高和空间效果、保存自定义音色、触发音效 | 角色卡片、独立耳返、调音页、另存音色、快捷键 |
| [MagicMic for Mac](https://www.imyfone.com/support/imyfone-magicmic-mac/) | 真实麦克风输入，目标语音软件选虚拟设备 | 应用内选定设备，提供独立的 VoxLoom Cable |
| [Voice.ai for Mac](https://voice.ai/platforms/mac) | 实时转换、音效板和声音模型 | 音效板、流式语音转换、在本机绑定参考声线 |
| [w-okada Voice Changer](https://github.com/w-okada/voice-changer/blob/v.3/README_en.md) | 模型切换与单独的输入、输出设备，首次使用需准备模型 | 分开选择麦克风、耳返和虚拟声卡，开麦时可切换已启用 AI 的角色 |

## 工程选择

织声的普通预设使用可调参数。升降调使用短时波形匹配与交叉淡化，辅以声码器、滤波、过载、回声和混响。直接听原声时可以关闭效果。音色的自然度受说话人声线及变调幅度影响，大幅移调时可能出现合成感。

启用 [AI 变声](AI.md)后，程序从单人参考语音提取音色特征，再通过通用 MeanVC2 模型转换麦克风输入。通话和音质两档共用参考特征，支持在转换后叠加实时调音。项目不提供角色专用训练权重。

驱动按照 [Apple AudioServerPlugIn](https://developer.apple.com/documentation/coreaudio/creating-an-audio-server-driver-plug-in) 接口独立实现。应用也可以选已安装的 [BlackHole](https://github.com/ExistentialAudio/BlackHole) 等双向虚拟设备。下载包内含自研驱动安装器和通用推理模型。声线提取模型首次注册时单独安装。第三方驱动、角色参考音频和本机音色特征均未打包。
