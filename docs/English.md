# VoxLoom 3.3.0

A native Mac voice changer with a Chinese interface and an optional virtual microphone. The [universal ZIP](https://github.com/lanlan-blue/voxloom/releases/latest/download/VoxLoom-macOS.zip) supports Apple Silicon and Intel running macOS 14 or later. [Release checksums](https://github.com/lanlan-blue/voxloom/releases/latest/download/SHA256SUMS.txt) accompany each build.

**原片** opens [episode listings](OriginalVoices.md) for ten cards. AI·合成 flags synthetic demo references, AI·待核 flags an unverified demo. The app does not capture these streams. Use the start and length controls to select 2–8 seconds of authorized dialogue from an audio file or the first audio track in a local movie. Listen to the unconverted excerpt with **听选段**.

## Pretrained models

Import a [fine-tuned MeanVC2 card](../Scripts/TrainCard/) under **AI 变声 → 导入微调音卡**. Compare **微调前** (the original checkpoint and the multi-clip speaker embedding) with **微调后** (the same embedding with fine-tuned timbre memory). Optional [RVC v2](../Scripts/RVC/) uses a separately installed Apple Silicon runtime. Stop capture before switching RVC voices. Character weights, recordings and local profiles are excluded from the public app.

## Try a voice

All 36 cards start as local DSP presets, including 12 cartoon impressions, 12 human styles and 12 classics. The demonstration Mac has four locally bound profiles for 熊二, 奶龙, 奶娃 and 熊大. Their reference audio and speaker vectors are neither uploaded nor distributed. We have not verified dedicated, openly licensed weights for these characters. The general [MeanVC2](https://github.com/ASLP-lab/MeanVC2) model changes timbre while retaining much of your delivery and accent.

1. Select a card and click **试听** to preview a Mandarin line using the system voice Tingting. Choose **同句对比** to compare a fixed phrase or **我的音频** to use your own source clip.
2. To enable AI, open **AI 变声** and choose a clear solo recording of the target voice that you have permission to use. Aim for 5–8 seconds. The first import needs a separate 387 MB speaker encoder. Download it in the app or install the verified model file locally. After setup, conversion works offline.
3. A green **AI** badge indicates an enabled profile. Plug in headphones, select your microphone and a monitoring device or virtual cable, and click **启动 AI 变声**. Use **耳返** to hear yourself.
4. With the app in focus, press ⌘1, ⌘2, ⌘3 or ⌘5 for the four cards listed above. During capture you can switch between enabled AI profiles without reloading the model. Stop capture before switching between DSP and AI or changing the AI mode.
5. For file conversion, drag a recording into **文件变声** to compare the original with the processed result and export a mono 16-bit WAV. Use **参考调音** to estimate DSP settings from a reference or adapt regular presets to your speaking pitch.

**试说** records up to eight seconds of your own speech after you click **开始录音**. The temporary take stays on this Mac and bypasses the virtual cable and monitoring. Click another card and **试听** to hear the same take again. Close the window or choose **删除上次试说** to delete the take.

**基础 → 音域适配** adjusts the pitch offset to the talker's typical register. The 24 cartoon and human presets use it during auditions, microphone capture and file export. Set it to zero for fixed transposition. User-imported AI profiles start with adaptation off. The [evaluation](VoiceRange.md) compares processed audio with the stored reference and does not establish resemblance to a broadcast character.

For 熊大 and 熊二, enable **早期动画调音** in the AI panel once a voice is bound. **尾音走向** bends fading syllables down or up. Pronunciation and dialect still come from the speaker.

## Choose the AI mode

With capture stopped, open **AI 变声** or the menu above the selected profile name. Your choice is saved and applies to all AI profiles, including previews, live input and file conversion.

| Mode | Decoder chunk | Simulated microphone to virtual cable |
| --- | ---: | ---: |
| 通话优先 · Conversation (default) | 40 ms | 260–270 ms |
| 音质优先 · Quality | 120 ms | 410–420 ms |

The results cover four voices on one Apple Silicon Mac using a simulated Core Audio host, a 48 kHz input and the packaged cable driver. DSP post-processing was bypassed. Pitch shifting adds about 27 ms. Audio hardware and calling apps add their own delays. The estimate shown during capture excludes these external delays. Physical microphones, live calls and end-to-end Intel latency were outside this test.

Conversation mode uses the official short-chunk checkpoints converted with [Scripts/Export40](../Scripts/Export40/). Quality mode uses [kiarina’s ONNX export](https://huggingface.co/kiarina/MeanVC2-ONNX). Both modes share a speaker encoder, feature extraction and vocoder. See the [AI guide in Chinese](AI.md) and [third-party licenses](../NOTICE).

## Route audio to a call

Open **音频设置** and install VoxLoom Cable, then restart your Mac. Installation requires administrator approval. An existing BlackHole 2ch device also works. Select your hardware microphone and the cable in VoxLoom. In the receiving app choose the same cable as its microphone and headphones as its output. All applications writing to the cable share one mix.

In DSP mode, turning off effects sends your original voice. In AI mode the switch bypasses only post-processing. **停止变声** stops capture. To uninstall the optional driver, quit audio clients, move only `/Library/Audio/Plug-Ins/HAL/VoxLoomCable.driver` to the Trash and restart.

## Build and verify

The app and driver use ad hoc signatures. The installer package is unsigned. None are notarized by Apple. macOS may block downloads. To build locally, use Swift 6 and the macOS SDK.

```sh
./Scripts/prepare-ai.sh
./Scripts/test.sh
./Scripts/build.sh
open dist/VoxLoom.app
```

The first build downloads and verifies ONNX Runtime and eight model files. After building, run `./Tests/NeuralLoopback/run.sh` and `VOXLOOM_MODE=120 ./Tests/NeuralLoopback/run.sh` to exercise both modes with simulated input.

Starting with 3.1, [GitHub Actions](../.github/workflows/macos.yml) builds and tests the tagged source, checks the version, hashes and embedded driver, then publishes the ZIP, standalone PKG and SHA256SUMS.txt together on [GitHub Releases](https://github.com/lanlan-blue/voxloom/releases).
