# 来源与许可

VibeMic 是一个独立构建的 macOS 应用，保留上游 MIT 许可和版权声明，见 [LICENSE](LICENSE)。

- [Misakago/dji-vibe-mic](https://github.com/Misakago/dji-vibe-mic)，MIT，© 2026 Misakago。沿用上游图标、6 款 DJI 麦克风 3D 网格与 Cycles 预渲染贴图（`Resources/Models/`）、Metal 渲染着色器与多机型识别逻辑，以及改编的 Shortcut、Keyboard、Instance、KeyRecorder、USB 和点击判定。保留的许可见 [Licenses/dji-vibe-mic.txt](Licenses/dji-vibe-mic.txt)。
- [SanMurakami/mic3-bridge](https://github.com/SanMurakami/mic3-bridge/tree/92840a2e407423caa55e0fd7dde7e0a392fea68a)，MIT，© 2026 MurakamiSan。`Sources/Bridge/bridge` 内的头文件负责识别、解析 DJI Mic 3 设备状态与按键设置。见 [Licenses/mic3-bridge.txt](Licenses/mic3-bridge.txt)。
- [Tabler Icons](https://github.com/tabler/tabler-icons)，MIT，© Paweł Kuna / Tabler。应用内矢量图标（`Sources/App/TablerIcons.swift`）基于 Tabler Icons 24×24 几何路径移植。
- [pyannote/segmentation-3.0](https://huggingface.co/pyannote/segmentation-3.0)（MIT，© 2023 CNRS）、[WeSpeaker](https://github.com/wenet-e2e/wespeaker) / [pyannote/wespeaker-voxceleb-resnet34-LM](https://huggingface.co/pyannote/wespeaker-voxceleb-resnet34-LM)（CC-BY-4.0）及 [FluidInference/speaker-diarization-coreml](https://huggingface.co/FluidInference/speaker-diarization-coreml)（CC-BY-4.0 Core ML 转换版）。应用在用户开启说话人识别时按需下载至本机运行本地声纹分离。
- [libusb](https://github.com/libusb/libusb)，LGPL 2.1 或更高版本，许可见 [Licenses/libusb.txt](Licenses/libusb.txt)。应用通过可替换的动态库连接 USB。

## 产品图与商标声明

DJI 名称、型号及产品外观标识归原权利人所有。本项目与 DJI 无官方关联，代码许可不授予商标权。
