# EpubFlux 授权与第三方声明

## EPUB 排版与渲染引擎、阅读组件和示例

版权所有 © 2026 Compose EPUB 贡献者。两个库、接入示例及配套文档中有权授权的原创内容采用 [Apache License 2.0](LICENSE)。许可允许商业应用及闭源应用接入。分发时请遵守协议第 4 条，随附许可文本，保留适用的版权、归属及其他声明，并标明修改过的文件。

EPUB 解析、排版、绘制和阅读交互包含从 Spectacular Reader 的 Dart 实现移植、改写为 Kotlin 的部分。版权所有 © 2026 Spectacular Reader 贡献者。参考版本为 `9da4dc26870cc849df83b3e770aa829e7a96ba65`。本库相关原创代码由权利人另行授权，涵盖接续翻页等相关贡献。此授权仅适用于本库范围，不改变 Spectacular Reader 的项目许可。

## 随包数据

表情默认显示属性来自 [Unicode 17.0 的 emoji-data.txt](https://www.unicode.org/Public/17.0.0/ucd/emoji/emoji-data.txt)（© 2025 Unicode®, Inc.）。引擎在 `FloatEmoji.kt` 中将 `Emoji_Presentation` 的相邻码点合并为区间，用于浮动排版时判断字宽。

该数据适用 [Unicode License v3](https://www.unicode.org/license.txt)。完整版权和许可声明位于源码的 `epubflux-engine/src/commonMain/resources/licenses/Unicode-3.0.txt` 和 SDK 的 `licenses/Unicode-3.0.txt`。分发包含该数据的库或应用时，请随副本或配套文档保留完整声明。

英文自动断词使用 `hyph_en_US.dic` 的 11,125 条模式。Copyright (c) 2011 Laszlo Nemeth and contributors. 词表源自 Spectacular Reader 的 `en_us_hyphenation.dart`，分块嵌入 Kotlin 源码。原始模式文本 SHA-256 为 `77c387232e013f96fbc1b94b37ad257b446bda5e9dbbc143c0736305e19b855f`。

该数据保留 BSD 风格许可及 TeX、TUGboat 等原始声明。请随应用保留完整许可，见分发包 `licenses/hyph_en_US.txt`，源码位置为 `epubflux-engine/src/commonMain/resources/hyphenation/LICENSE.txt`。

## 宿主解析的依赖

以下直接依赖通过 Gradle 获取，各自保留原始许可。分发应用时还需根据实际平台核对运行时与传递依赖。

| 组件 | 许可 |
| --- | --- |
| Kotlin、Kotlin 协程、Compose Multiplatform、AndroidX Activity Compose、Okio | Apache-2.0 |
| Ksoup | MIT |

示例使用 Gradle Wrapper 启动脚本，Gradle 发行版由宿主单独获取。分发包不含示例阅读器及其内置字体，也不含样书和书内字体。
