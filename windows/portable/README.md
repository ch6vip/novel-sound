# Windows x64 便携 ZIP 更新

这是可选的独立发行方式。默认构建保留原来的 Windows 目录、数据迁移和手动检查更新。当前工作流只增加回归测试，不发布便携包，也不接触项目签名密钥。

## 用户操作

首次使用需将完整便携包解压到空的、本地可写的短路径。仅运行根目录 `fqapp.exe`。请勿覆盖普通版或将旧版的 Hive 目录复制进来。便携版的 `profile/` 单独保存数据，系统加密的凭据不保证能在另一台机器上使用。

在「关于 → 检查更新」查看当前频道。只有正式版或预览版找到同频道的后续提交、GitHub 资产符合预期、启动器验签通过且当前构建在兼容名单内，才会出现「更新并重启」。不满足条件时仍可打开发布页。点击确认后才下载 ZIP，下载或校验时可以取消。下载意外中断后，重新检查并确认同一份更新即可续传。服务器忽略区间请求时会重新下载，切换前仍会校验完整 ZIP。

根目录的启动器保持不变。程序放在 `versions/A` 或 `versions/B`，下载断点按签名清单摘要保存在 `state/`，校验和解压使用其中的临时子目录。需要给现用程序、另一份程序、下载文件和临时解压留出空间。发生中断时确保旧进程已退出，再从原快捷方式打开。不要手动编辑状态或删除数据。若两个程序目录或已确认版本的记录损坏，保留目录和 `state/events.log` 以便排查。

## 构建和发布边界

1. 对官方仓库的同一份 Windows 源码，独立生成普通包和便携版应用目录。便携版沿用 Windows 的 x64 Release 构建、许可证和依赖收集流程，额外传入 `--dart-define=FQAPP_WINDOWS_PORTABLE=true`。同时传入 `FQAPP_BUILD_CHANNEL`（`release` 或 `preview`）、`FQAPP_BUILD_REPOSITORY=ch6vip/novel-sound` 和 `FQAPP_BUILD_SHA`（Windows 实际编译提交的 40 位小写 SHA）。不能用普通版 EXE 代替便携版。
2. 在隔离的受保护环境用审核过的工具构建启动器和签名工具。运行 `build.ps1 -PublicKey $publicXml -OutDir $newToolsDir`，传入 RSA-3072 公开参数。启动器只有公钥。签名工具从标准输入接收对应的私钥 XML，不能将私钥放进参数、代码、普通构建任务、日志或产物。禁止在持有密钥的任务里运行待签程序或来自 PR 的脚本。
3. 调用 `Signer.exe pack <频道> <Windows提交> <三段版本号> <普通ZIP路径> <便携程序目录> <新输出目录>`。它签署程序目录内的 `slot.signed`，再生成最终的 `fqapp-windows-portable-v<版本>.zip`。包中只有根启动器和 `versions/A/`。记录输出的清单和 ZIP 摘要。首次分发或未经兼容验证时，只提供手动安装。
4. 在无签名权限的隔离环境测试源版本和目标版本。至少验证下节的数据往返和实际 Windows 启动、阅读、升级、失败恢复。不能据版本号自动批准。对照构建记录检查普通 ZIP、便携 ZIP 和 Windows 提交，确认内容对应。
5. 由受保护的发布任务调用 `Signer.exe approve <最终便携ZIP> <ZIP摘要> <目标清单摘要> <已测试的旧程序目录> <旧清单摘要>`。可追加多组经验证的旧目录和摘要。目录应直接包含 `slot.signed`，均使用隔离的发布产物副本。摘要为小写 SHA-256，清单摘要包含签名行。批准仅生成外层 `.zip.signed`，不再改动 ZIP。
6. 同一 GitHub Release 保留 `fqapp-windows-v<版本>.zip` 和原更新检查需要的报告，另上传便携 ZIP 和同名附加 `.signed` 的清单。发布时复核三个资产的摘要，客户端也会核对。滚动预览复用旧构建时必须保留原始文件和签名，不能用新的标签或发布基准重标旧包。

当前只信任启动器内的单个公钥。没有内置项目密钥、在线换钥或启动器自更新。更换密钥或更新启动器协议需要重新下发经核实的启动器，旧版校验失败时保留手动入口。正式的密钥托管、轮换和发布审批由项目方确定。

## 验收

在 Windows x64、PowerShell 7、.NET Framework 4.8、Python 3 和项目 Flutter 工具链下执行。所有测试只用临时目录和合成数据。

- `package_test.ps1` 验证签名、频道、提交、确认后换包、文件路径、大小和架构。
- `launcher_test.ps1` 用独立小程序和快捷方式验证连续更新、中断、互斥、健康检查和回滚。超时后等待试启进程真正退出。试启未成功时上一个版本仍是已确认版本。
- `release_test.ps1` 在内存中生成临时密钥并签发三个测试构建，通过回环 HTTP 验证下载、断点续传、错误区间、取消、验签、两次切换、损坏恢复和重试。测试网络入口只编进独立测试工具，发行启动器固定使用官方 GitHub Release。
- 将同一份 `compatibility_test.dart` 放入待测的两个隔离源码副本的 `windows/portable/`。各自运行 `flutter pub get --enforce-lockfile`，共用同一临时根目录和新的 32 位小写十六进制运行标识。依次在旧版、新版、旧版执行以下命令，阶段分别用 `seed`、`write`、`verify`。每次都用新进程。测试会保留临时目录中的 `fq-profile-<运行标识>` 供复查。

```powershell
flutter test --no-pub --dart-define=FQAPP_COMPAT_RUN=$runId --dart-define=FQAPP_COMPAT_PHASE=$phase windows/portable/compatibility_test.dart
```

该测试覆盖书架、进度、书签、划线、设置、离线章节和插图。它验证两份源码的数据读写，不能代替对最终 ZIP 的验收。涉及未经验证的启动迁移时，请勿签发升级许可。
