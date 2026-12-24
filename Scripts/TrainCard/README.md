# 基于 MeanVC2 的本机音卡微调

使用 [ASLP-lab/MeanVC2](https://github.com/ASLP-lab/MeanVC2/tree/13acf84c1bf135ea5edad9c245b345289b06b33e) 已训练的[两套 EMA 权重](https://huggingface.co/ASLP-lab/MeanVC2/tree/39cdd19522fe896c227da691314d9a0e3b995486)。通话、音质分别微调。每档只更新预训练音色记忆层 `gtm.mlp_k.2.bias` 和 `gtm.mlp_v.2.bias` 的 16,384 个参数。ASR、说话人特征、其余 DiT 参数和声码器保持原样。

## 准备和运行

只处理获准使用的同一人、同一配音版本的单人对白。手动分好角色，避免重叠说话、配乐、长静音和合成试听。每文件 1.2–10 秒，WAV 或 FLAC，1–2 声道，16–192 kHz。至少 12 段，建议准备更多发音、语气各异的句子。请把录音保存在仓库外。

测试平台为 Apple Silicon、Python 3.11.14，计算使用 CPU。先通过「AI 变声」安装[声线提取模型](../../docs/AI.md)。在仓库根目录运行下列命令，替换对白目录和角色 ID。

```sh
python3.11 -m venv .build/cards
.build/cards/bin/python -m pip install -r Scripts/TrainCard/requirements.txt
.build/cards/bin/python -B Scripts/TrainCard/train.py "$HOME/Dialogue/nailong" \
    --role nailong --out .build/cards/nailong.voxvoice
VOXLOOM_TEST_CHECKPOINTS=1 .build/cards/bin/python -B Scripts/TrainCard/test_train.py
```

首次运行下载并校验两档预训练权重、ASR 和上游代码，默认缓存至 `.build/export40/inputs`。参数 `--threads` 默认为 4，`--steps` 每档 200 步，`--seed` 为 2026。训练输入不上传。音卡以 0600 权限写入新文件，已有文件不会被覆盖。角色 ID 见 [Voices.swift](../../Sources/StudioCore/Voices.swift)。

在织声中选对应角色，停麦后点「AI 变声 → 导入微调音卡」，核对两档记录再确认。已导出的卡无需 Python 或另装声线提取模型即可使用。「微调前」使用多段训练对白的平均声纹，「微调后」使用相同声纹和微调后的音色记忆，两者可随时切换。

## 如何评估

1. 先排除异常时长、削波、低电平、缺少有声段及对齐波形后高度重合的片段。按不同文件固定种子拆分，约 70% 拟合、15% 验证、15% 独立测试。片段级排重无法保证所有录音来自不同剧集。
2. 仅用训练集计算 WavLM + ECAPA 声纹中心，剔除离群值。这一步不能分离混音，也无法自动确认角色。平均声纹和参考基频只取自剩余训练片段。
3. 从每个原片段计算内容特征和真实梅尔频谱，用三步并行流预测反向传播，限制相对预训练偏置的改动。通过验证集选检查点。评分按实际分块、前瞻、缓存和三步推理方式重放浮点模型，统一校正三个 10 毫秒帧的时移。运行时另用量化 ONNX 和声码器。
4. 分别用微调前、后的模型重建测试对白。两档的测试集梅尔频谱平均绝对误差都下降才导出。每张卡含 256 维声纹、两档固定身份的 K/V、基频和统计，文件中没有对白。请把它当作私人声线数据保管。导入会检查结构、角色、数值和统计关系，无法验证来源声明。

## 一次本机实验

[pengyichen 的奶龙精选集](https://huggingface.co/datasets/pengyichen/NaiLong-Voice-Clone/tree/4d58d142e50d05c2e8a4871c125f97ff70d84e6c/nailong_selected)标注 CC BY-NC-SA 4.0。作者说明采用视频直录、人声分离和人工筛选，未列逐段集数，无法独立确认每段配音和原权利人授权。200 段中排除时长不合适的 2 段、重叠 20 段及训练集离群 5 段，共 594.961 秒，训练 119、验证 27、测试 27。角色录音和微调音卡不随软件分发。

| 模式 | 选中步数 | 微调前误差 | 微调后误差 |
| --- | ---: | ---: | ---: |
| 通话 | 150 | 0.20287 | 0.17052 |
| 音质 | 200 | 0.21413 | 0.16413 |

频谱误差只能反映重建效果。用另两段普通话男声输入，在两档上将输出声纹与 27 段留出对白逐一比较，旧参考卡、平均声纹、微调版的四组平均余弦相似度约为 0.248、0.364、0.320。这组小样本中平均声纹得分最高。需要在目标说话人、设备和说话速度下分别试听。声纹相似度无法衡量口音、演技或观众辨认度。
