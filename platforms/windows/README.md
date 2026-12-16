# Windows / 小狼毫实现

本目录是当前可用的平台实现，支持 64 位 Windows、小狼毫和全拼。

## 目录

```text
windows/
├─ src/CloudPinyinAsyncHelper.cs
├─ lua/cloud_pinyin_async.lua
├─ examples/rime_frost.custom.yaml
├─ tests/weak_network_regression.ps1
├─ build.ps1
├─ manage-helper.ps1
└─ README.md
```

## 工作方式

- Lua processor 监听 Rime context，并把请求写到用户目录。
- C# helper 在 Weasel 进程之外完成防抖和并发 HTTP；主循环不等待网络。
- 搜狗和 Google 各自只有一个长期 worker 和一个“最新请求”槽。某一路 DNS
  阻塞时不会停止心跳、阻塞另一来源或无限创建任务。
- 搜狗或 Google 每完成一路，就发布新的响应 revision。
- helper 仅在前台窗口仍相同时注入私有 `F24`；Lua 吞掉该事件并刷新候选。
- 用户上屏后，Lua 显式调用 `Memory:update_userdict`。
- 与本地词典、用户词或大模型候选同文时，保留非云版本；首轮双源完成后自动扩大候选池补查一次。

完整时序见 [`../../docs/architecture.md`](../../docs/architecture.md)。

## 要求

- 64 位 Windows 10/11。
- 小狼毫，且包含 librime-lua。
- 源码构建需要 Windows 的 .NET Framework 4.x C# 编译器。

当前已在 Weasel 0.17.4 / librime 1.13.1 验证。

## 构建

从仓库根目录执行：

```powershell
Set-ExecutionPolicy -Scope Process Bypass
.\platforms\windows\build.ps1
```

输出：

```text
platforms/windows/dist/cloud_pinyin_async_helper.exe
```

构建后执行确定性弱网回归：

```powershell
.\platforms\windows\tests\weak_network_regression.ps1
```

测试模式不会访问公网或发送 `F24`。它会让 Google worker 阻塞 10 秒，验证搜狗
首个结果与下一次请求仍能及时返回、硬截止生效且心跳持续更新。

也可以指定输出路径：

```powershell
.\platforms\windows\build.ps1 -OutputPath 'C:\Temp\cloud_pinyin_async_helper.exe'
```

## 安装

先确定小狼毫实际用户目录。默认通常是 `%APPDATA%\Rime`；设置过自定义目录时，应读取 `HKCU\Software\Rime\Weasel` 的 `RimeUserDir`。

最终文件结构：

```text
<Rime 用户目录>/
├─ cloud_pinyin_async_helper.exe
└─ lua/
   └─ cloud_pinyin_async.lua
```

对应源文件：

- helper：`platforms/windows/dist/cloud_pinyin_async_helper.exe`
- Lua：`platforms/windows/lua/cloud_pinyin_async.lua`

复制文件后注册当前用户的登录任务，脚本默认读取小狼毫配置的用户目录，也可显式指定：

```powershell
.\platforms\windows\manage-helper.ps1 -Action Install -RimeUserDir $RimeUserDir
```

从旧版升级时先执行安装命令以接管旧任务，再执行 `.\platforms\windows\manage-helper.ps1 -Action Stop`、替换程序文件并重新安装。卸载时执行 `.\platforms\windows\manage-helper.ps1 -Action Uninstall`。

## 白霜配置：第 3 位开始、最多 5 个

参考 [`examples/rime_frost.custom.yaml`](examples/rime_frost.custom.yaml)，把以下内容合并到 `rime_frost.custom.yaml` 的 `patch:`：

```yaml
patch:
  "engine/processors/@before 0": lua_processor@*cloud_pinyin_async*processor
  "engine/translators/@before last": lua_translator@*cloud_pinyin_async*translator
  "engine/filters/@before 0": lua_filter@*cloud_pinyin_async*filter

  cloud_pinyin_async:
    delay_ms: 500
    timeout_ms: 1200
    candidates_per_source: 5
    max_candidates: 5
    insert_after: 2
    min_input_length: 2
    learn_to_user_dict: true
    refill_on_duplicate: true
    refill_delay_ms: 100
    refill_candidates_per_source: 10
    refill_max_candidates: 20
```

cloud filter 必须位于 `long_word_filter` 等改序 filter 和 `uniquifier` 之前。`insert_after: 2` 会先保留白霜原始前两个本地候选，因此云候选从第 3 位开始；`max_candidates: 5` 是两个来源去重合并后的总上限。

如果某个云候选已由本地词典、用户词库或大模型给出，filter 会保留非云版本并过滤带 `☁` 的版本。首轮搜狗和 Google 都结束后，只要发生过这种过滤，就用更大的候选池补查一次，尽量把 5 个云候选补满；扩大后仍不足时不再请求。

修改后重新部署小狼毫，并在 `build/rime_frost.schema.yaml` 中确认三个组件和参数已经生效。

## 第 1 位模式

如需云候选直接进入菜单前部，保留 cloud filter 并把 `insert_after` 改为 `0`：

```yaml
patch:
  cloud_pinyin_async:
    insert_after: 0
```

filter 仍会处理同文去重与补查，但显示时不再预留本地位置。

## 参数

| 配置项 | 默认值 | 说明 |
|---|---:|---|
| `delay_ms` | `500` | 输入停止多久后开始联网 |
| `timeout_ms` | `900` | 每个云源参与当前请求的硬截止时间；迟到结果会被忽略 |
| `candidates_per_source` | `5` | 每个来源最多读取多少候选 |
| `max_candidates` | `8` | 两个来源去重合并后的总上限 |
| `insert_after` | `3` | 插入云候选前保留多少个原始本地候选；设为 `0` 时云候选可从第 1 位开始 |
| `min_input_length` | `2` | 触发查询的最短输入长度 |
| `learn_to_user_dict` | `true` | 云候选上屏后是否写入当前方案用户词库 |
| `refill_on_duplicate` | `true` | 过滤本地/大模型重复项后是否补查一次 |
| `refill_delay_ms` | `100` | 补查防抖时间 |
| `refill_candidates_per_source` | `10` | 补查时每个来源最多解析多少候选 |
| `refill_max_candidates` | `20` | 补查合并池上限，最终显示仍受 `max_candidates` 限制 |

## 进程生命周期

helper 由当前 Windows 用户的计划任务启动：

- 注册后立即启动，并在用户登录时启动；电池供电时保持运行。任务每 5 分钟检查一次，进程退出后持续低频重启。
- Lua 在初始化和普通输入时只读写状态文件，不启动进程。
- session-local mutex 防止重复实例。
- 每 50 ms 检查请求文件元数据，仅在文件变化时读取内容；每 2 秒更新心跳。
- 主循环不等待 HTTP。每个来源只有一个 worker，忙碌期间的新请求覆盖旧 pending；当前请求达到 `timeout_ms` 后立即关闭，迟到结果丢弃。
- 关闭小狼毫后 helper 继续驻留，注销登录任务可停止并移除它。
- `manage-helper.ps1 -Action Status` 查看状态；`Stop` 停止并禁用自动恢复，`Start` 重新启用并启动。
- 计划任务检查进程退出，不检测活着但无响应的进程；同一用户并发交互会话不受支持。

详见 [`../../docs/architecture.md`](../../docs/architecture.md)。

## 运行时文件

helper 会在 Rime 用户目录生成：

```text
cloud_pinyin_async.request
cloud_pinyin_async.response
cloud_pinyin_async.heartbeat
cloud_pinyin_async.log
```

它们已被 `.gitignore` 排除。helper 未运行时可以删除，下次启动会重新创建。

## 验收

1. 输入本地词库不易命中的全拼并停止 500 ms。
2. 确认前两个位置为本地候选，云候选从第 3 位开始且不超过 5 个。
3. 确认能看到 `☁搜`、`☁谷` 或 `☁搜谷`。
4. 在网络请求期间继续输入，确认没有按键卡顿。
5. 快速修改输入，确认旧拼音结果不会进入新菜单。
6. 选中云候选后重复输入，确认用户词库已经记忆。
7. 用本地或大模型已经能给出的词测试，确认只显示非云版本；日志出现一次 `duplicate refill requested`，随后最多仍显示 5 个纯云新增候选。
8. 运行 `tests/weak_network_regression.ps1`，确认输出 `Result: PASS`。

## 故障排查

- 完全没有云候选：检查 exe 与 Lua 安装位置，以及 `cloud_pinyin_async.log`。
- 配置没有变化：检查最终生成的 `build/<方案>.schema.yaml`。
- 只有一个来源：另一端点可能超时或临时失效，本地输入不受影响。
- 双拼不触发：这是当前限制，Windows 实现只接受全拼。
- helper 未运行：检查当前用户的 `RimeCloudPinyinAsync-<用户SID>` 计划任务与 `cloud_pinyin_async.log`，必要时重新执行安装命令。
