# 什锦铺朗读功能的许可与源码

Listen Time — Copyright (c) 2026 Listen Time contributors.
GNU Affero General Public License v3.0 or later (AGPL-3.0-or-later).
本目录 LICENSE 是 AGPL 全文，NOTICE 原样保留上游声明及其上游项目致谢。其中所述全部功能和依赖仅描述 Listen Time。

2026-12-30 至 2026-12-31，novel-sound 贡献者对照上游实现适配了 HTTP 请求与响应格式、语速换算、文本规范化、音源选择、预取、跨章预热和暂停续播，接入本项目的 Flutter 控制器和 Android 文件播放队列。上游没有为这些修改背书。软件按各自许可提供，不附带担保。

重点对照文件为 lib/services 下的 legado_http_tts_rule.dart、legado_http_tts_synthesizer.dart、legado_http_tts_cache.dart 和 system_tts.dart。来自 Listen Time 的代码及其改编部分保留 AGPL-3.0-or-later。原有 GPL-3.0 代码继续适用 GPLv3。组合使用见两份许可第 13 条。以下列出行为对应关系，不将通用 Android API、格式规范或独立实现视为上游代码。

- HTTP 规则和播放策略参考 https://github.com/marckuku/listen-time/tree/05b984d0accea8dd35e2fcf33ce1c24486e8e073
- 原生后台会话参考 https://github.com/marckuku/listen-time/tree/0198717516c770a42bf493650399d55f55f02833
- 应用、原生适配、构建脚本及逐文件记录（android/TTS_PROVENANCE.md）见 https://github.com/ch6vip/novel-sound
- Rust 核心、构建工作流和 release.json 见 https://github.com/ui70/novel-core

在「关于 → 开源许可」点击源码链接。提供构建提交号时，应用源码链接指向对应提交。没有提交号的本地构建请按实际检出版本查找，未提交的修改需由构建者另行提供。核心按 pubspec.yaml 的版本和构建号匹配 core-v版本号+构建号 标签。分发修改版时请向接收者提供对应版本的完整源码、构建和安装脚本，并更新失效的链接。若修改的程序支持用户通过网络远程交互，请依 AGPL 第 13 条向这些用户显著提供免费获取对应源码的方式。
