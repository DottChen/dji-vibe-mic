# 来源与许可

Vibe Mic 3 是一个独立构建的 macOS 应用，保留上游 MIT 许可和版权声明，见 [LICENSE](LICENSE)。

- [Misakago/dji-vibe-mic v0.3.3](https://github.com/Misakago/dji-vibe-mic/tree/6e6e709974ea10b351b5349d309ed8d8cd697956)，MIT，© 2026 Misakago。沿用上游图标，改编了 Shortcut、Keyboard、Instance、KeyRecorder、USB 和点击判定。新入口将范围收窄到 Mic 3 的 USB 快捷键控制，采用独立应用标识，移除了对原音频驱动、升级流程及特定听写客户端的依赖。保留的许可见 [Licenses/dji-vibe-mic.txt](Licenses/dji-vibe-mic.txt)。
- [SanMurakami/mic3-bridge](https://github.com/SanMurakami/mic3-bridge/tree/92840a2e407423caa55e0fd7dde7e0a392fea68a)，MIT，© 2026 MurakamiSan。Sources/Bridge/bridge 内的三个头文件负责识别、解析设备状态与按键设置。应用只使用停止新内录和还原降噪两类控制操作。见 [Licenses/mic3-bridge.txt](Licenses/mic3-bridge.txt)。
- [libusb](https://github.com/libusb/libusb)，LGPL 2.1 或更高版本，许可见 [Licenses/libusb.txt](Licenses/libusb.txt)。应用通过可替换的动态库连接 USB。预编译测试包使用 [libusb 1.0.30 源码对应版本](https://github.com/libusb/libusb/tree/v1.0.30)，构建时使用原版 Xcode 配置并调整动态库加载路径和本地签名。原始源码归档在 Dependencies 目录，构建脚本会验证 SHA-256。可从对应源码自行编译，在运行构建脚本前设置 LIBUSB_PREFIX 指向包含 include 和 lib 的目录来替换库。

## 产品图与模型

README 首图是为本项目生成的 DJI Mic 3 外观示意图，参考了 [DJI Mic 3 单发单收套装展示](https://www.hobbydynamics.ph/products/dji-mic-3-1-tx-1-rx)。图中设备比例和显示内容仅供示意。DJI 名称和标识归原权利人所有。设置窗口图片来自本应用的离线预览。

应用内的发射器由本项目的 Metal 着色器绘制，外壳、侧键、背夹和触点为外观示意。铭牌纹理根据上游 [Artwork/Inlay.json](https://github.com/Misakago/dji-vibe-mic/blob/6e6e709974ea10b351b5349d309ed8d8cd697956/Artwork/Inlay.json) 的轮廓生成，沿用上游 MIT 许可和版权声明。项目与 DJI 无官方关联，代码许可不授予商标权。
