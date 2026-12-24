# VoxLoom

A native, offline voice changer for macOS 14 or later, with a Chinese UI and an optional stereo virtual microphone. Apple Silicon and Intel builds are in the [same ZIP](https://raw.githubusercontent.com/lanlan-blue/voxloom/builds/VoxLoom-macOS.zip).

- Select a voice and click **试听** for a local preview using the Mandarin system voice Tingting. Each new character line compensates for the system narrator’s pitch. Choose **同句对比** for a fixed voice and phrase or **我的音频** for your own clip. You can also drag a clip into **文件变声** to compare dry and processed audio and export a mono 16-bit WAV.
- **Local AI voice conversion** uses [MeanVC2](https://github.com/ASLP-lab/MeanVC2) and [kiarina’s ONNX export](https://huggingface.co/kiarina/MeanVC2-ONNX). The release includes the conversion engine. The green AI badges in the screenshot illustrate profiles configured on one Mac. No character voices or speaker vectors ship in the ZIP.
- Select a card and click **AI 变声**. Import a clear 5–8 second solo speech recording you have permission to use. The first import needs a separate 387 MB speaker encoder, downloadable in the app or installable from a verified local file. No speech is uploaded. Once registered, profiles work offline. Click **启动 AI 变声**. While live, switch among enabled AI profiles, or stop capture to return to regular presets.
- For calls, open **音频设置** and install VoxLoom Cable, then restart your Mac. This requires administrator approval. An existing BlackHole 2ch device also works.
- Select your hardware microphone and the virtual cable in VoxLoom. Click **启动变声** and allow mic access. In the receiving app choose the same virtual device as its microphone. Use headphones for monitoring (**耳返**). All apps sending to the cable share one mix.
- In ordinary mode, turning off effects sends your original voice. In AI mode the switch bypasses only the post-processing stage. The AI output remains active. **停止变声** stops capture. To uninstall the optional driver, quit audio clients, move only `/Library/Audio/Plug-Ins/HAL/VoxLoomCable.driver` to the Trash and restart.

Use **参考调音** to estimate pitch and timbre controls from a reference recording and an optional dry recording. The second tab adapts cartoon and human presets to your speaking pitch for this session. Both modes analyze up to 15 seconds locally.

The app uses local DSP with 36 presets (12 cartoon impressions, 12 human styles and 12 classics including dry passthrough) and 6 synthesized pads. These are style impressions. No account or telemetry. In a simulated 48 kHz mic-to-cable test AI latency was 430–440 ms before optional pitch processing, hardware and call buffers. Shortcuts work while the app is in focus. Press Command and 1 through 9 for presets, Option and 1 through 6 for pads, and Command and Return to toggle capture.

## Build

These ad hoc builds are not notarized. The installer package is unsigned. macOS may block downloads. Review the source and build locally with Swift 6 and the macOS SDK if needed.

```sh
./Scripts/prepare-ai.sh
./Scripts/test.sh
./Scripts/build.sh
open dist/VoxLoom.app
```

The build tests the packaged driver with an offline host. Actual HAL loading, microphone permission, device latency and call compatibility require testing on your Mac.

See [third-party licenses](../NOTICE) and [the AI guide in Chinese](AI.md). Run `./Tests/NeuralLoopback/run.sh` after building to exercise local streaming inference with a simulated microphone and cable.
