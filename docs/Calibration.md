# 2.0 普通预设如何校准熊二、奶龙、奶娃的音高

以下是 2.0 普通预设的校准记录。3.2 已统一开麦与试听的[音域适配](VoiceRange.md)。AI 声线另见[参考音色提取和流式转换](AI.md)。

调音时，用织声自己的[音高分析器](../Sources/StudioCore/VoiceMatch.swift)测了 20 段 LinkAI 公开试听和第三方奶龙项目中的 4 段参考录音。每份只取开头至多 15 秒，混成单声道，转成 12 kHz 后按 16 毫秒步长做 YIN 周期估计。表中是有声帧基频中位数，四舍五入至整数。打开「参考调音」选择相同的本地文件即可复测。

这些数值描述具体片段。台词、配音版本、情绪和算法的倍频误判都会影响结果。表中没有官方标定值，其他人物的映射也只供调音参考。

## 怎么用这些数字

- **熊二**　这条合成样音有 240 Hz，单纯追求低音容易丢掉语气。预设加强鼻音和低频质感，再下移共振峰。可以试试「俺」字拉长、句尾上挑。
- **奶龙**　四段录音分布在 341–432 Hz。试听中心取 375 Hz，降低明亮度并加大语调起伏，保留圆润感。
- **奶娃**　两种童声都在 300 Hz 以上。试听中心取 330 Hz，让气声比奶龙多一些，减少鼻音，保留短促字头。

「角色台词」在 Mac 上合成独立台词，并对新增角色的朗读音高做最多五个半音的补偿。每个角色的试听目标保存在 [Performance.swift](../Sources/StudioCore/Performance.swift)。这是对系统朗读声线的近似校准，受到总移调上下各十二个半音的限制。角色间的台词、语速也不同。

「同句对比」「我的音频」、麦克风和文件变声都直接应用当前面板设置。想听同一段话在不同预设下的差别，建议先用自己的原声。「让角色适配我的声音」以 190 Hz 为设计基准，估算正负五个半音以内的校正量，同时反向补偿一部分共振峰。这个设计基准只用于内置角色，跟随参考录音时有独立的默认比较值。

## 旧版普通预设的本机试听复测

在本次构建的 Mac 上，把 36 句角色台词逐个通过应用的试听处理链导出。36 个 WAV 均能解码，长度为 3.27–6.85 秒。再用同一个分析器读回其中三段，方便检查不同原声经过校准后的差异。

| 预设 | 外部对照片段（Hz） | 本机角色台词（Hz） |
| --- | ---: | ---: |
| 熊二 | 240 | 238 |
| 奶龙 | 341–432 | 356 |
| 奶娃 | 335 | 340 |

频率相近只反映音高，不代表声纹、口音或表演相似度。不同版本的系统语音也可能产生不同结果。

另取下表中「儒雅青年」和「高冷御姐」两段不同音高的试听作输入，使用声线适配并分别转换前 3.5 秒。每组使用完全相同的原声依次渲染全部 36 个内置预设。组内 36 份 PCM 输出各不相同，峰值分别为满幅的 59% 和 78%。此项检查能查出重复输出、静音和触顶，无法代替相似度听评。

## 对照录音

| 外部来源 | 中位基频（Hz） |
| --- | ---: |
| [熊二 2.0](https://link-ai.tech/voices/zh_male_xionger_uranus_bigtts) | 240 |
| [奶气萌娃 2.0](https://link-ai.tech/voices/zh_male_naiqimengwa_uranus_bigtts) | 335 |
| [猴哥 2.0](https://link-ai.tech/voices/zh_male_sunwukong_uranus_bigtts) | 293 |
| [懒音绵宝 2.0](https://link-ai.tech/voices/zh_male_lanyinmianbao_uranus_bigtts) | 250 |
| [甜美桃子 2.0](https://link-ai.tech/voices/zh_female_tianmeitaozi_uranus_bigtts) | 246 |
| [亮嗓萌仔 2.0](https://link-ai.tech/voices/zh_male_liangsangmengzai_uranus_bigtts) | 239 |
| [温柔小雅 2.0](https://link-ai.tech/voices/zh_female_wenrouxiaoya_uranus_bigtts) | 224 |
| [高冷御姐 2.0](https://link-ai.tech/voices/zh_female_gaolengyujie_uranus_bigtts) | 192 |
| [开朗学长 2.0](https://link-ai.tech/voices/zh_male_kailangxuezhang_uranus_bigtts) | 152 |
| [傲娇霸总 2.0](https://link-ai.tech/voices/zh_male_aojiaobazong_uranus_bigtts) | 85 |
| [磁性解说男声/Morgan 2.0](https://link-ai.tech/voices/zh_male_cixingjieshuonan_uranus_bigtts) | 114 |
| [深夜播客 2.0](https://link-ai.tech/voices/zh_male_shenyeboke_uranus_bigtts) | 87 |
| [婆婆 2.0](https://link-ai.tech/voices/zh_female_popo_uranus_bigtts) | 225 |
| [擎苍 2.0](https://link-ai.tech/voices/zh_male_qingcang_uranus_bigtts) | 158 |
| [儒雅青年 2.0](https://link-ai.tech/voices/zh_male_ruyaqingnian_uranus_bigtts) | 136 |
| [天才童声 2.0](https://link-ai.tech/voices/zh_male_tiancaitongsheng_uranus_bigtts) | 321 |
| [猪八戒 2.0](https://link-ai.tech/voices/zh_male_zhubajie_uranus_bigtts) | 215 |
| [唐僧 2.0](https://link-ai.tech/voices/zh_male_tangseng_uranus_bigtts) | 129 |
| [温暖阿虎/Alvin 2.0](https://link-ai.tech/voices/zh_male_wennuanahu_uranus_bigtts) | 127 |
| [樱桃丸子 2.0](https://link-ai.tech/voices/zh_female_yingtaowanzi_uranus_bigtts) | 279 |
| [奶龙 · reference.wav](https://github.com/pengyichen2026/NaiLong-Voice-Clone/blob/main/Model/reference.wav) | 432 |
| [奶龙 · record136.wav](https://github.com/pengyichen2026/NaiLong-Voice-Clone/blob/main/Datasets/nailong_selected/32kHz%2C%2016-bit%2C%20Mono%20%281-channel%29/record136.wav) | 357 |
| [奶龙 · record137.wav](https://github.com/pengyichen2026/NaiLong-Voice-Clone/blob/main/Datasets/nailong_selected/32kHz%2C%2016-bit%2C%20Mono%20%281-channel%29/record137.wav) | 341 |
| [奶龙 · record138.wav](https://github.com/pengyichen2026/NaiLong-Voice-Clone/blob/main/Datasets/nailong_selected/32kHz%2C%2016-bit%2C%20Mono%20%281-channel%29/record138.wav) | 405 |

仓库只包含测量结果与链接。试听页、样音和参考工程归各自权利人所有，织声不内置这些录音，也不会在运行时下载它们。想看中文动画片段和其他配音参考，可读[角色试听指南](VoiceReferences.md)。
