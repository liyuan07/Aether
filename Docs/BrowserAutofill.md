# 网页填写维护说明

## 来源与边界

参考仓库：https://github.com/Br1an67/OpenJobAutofill

移植基线：`005eda98841b3671ead615ebfde5922f0dfd7c36`，MIT，Copyright (c) 2026 Br1an67。

`ProfileFeature/Resources/AutofillEngine.js` 包含页面扫描、ATS 适配、重复记录的上下文匹配、规则与 AI 结果合并、控件写入、结果颜色标记。`AutofillMapping.js` 仅保留后台代码中无存储、无网络的元数据与响应处理函数。未移植扩展设置、独立资料存储、Release 检查或浏览器服务工作线程。许可证位于 `App/ThirdPartyNotices/OpenJobAutofill-LICENSE`，应用与仓库 NOTICE 同步。

## 原生集成

资料库持有一个 BrowserAutofill 控制器，由同一设置工作区与悬浮窗共享。浏览器操作使用独立 actor 执行 NSAppleScript，不堵塞主线程；Chrome、Edge、Brave 使用明确 Bundle ID。选择目标时记录窗口 ID、标签页 ID、完整 URL。之后所有执行都按 ID 定位并检查 URL，导航/关闭/刷新会中止。只允许 HTTP/HTTPS 页面，不自动启动浏览器、不读其他标签页。

Aether 将现有分类与有序条目转换成 OpenJobAutofill `profileV2` 重复分类；字段用 custom 数组表示，避免重复名称相互覆盖。保留原值和日期精度，不写回资料、不更改用户记录排序。JavaScript 使用局部 runtime 适配器，不覆盖网页的 `chrome` 全局对象。页面运行会话有唯一 ID；每次轮询和回复属于固定会话。单次 Apple Event 的超时为八秒，避免选择页面长时间挂起；权限拒绝、JavaScript 执行未开启与超时分别显示指导。隔离开发资料模式仅将数值错误码写入其独立目录，不记录脚本或资料正文。任务最长四分钟，AI 单次超时 45 秒。停止会向页面设置取消状态，释放资料引用；已经填入的值保留。

AI 默认关闭，开启后读取独立的 `profileAutofillAI` 配置及 `autofill-api-key` 钥匙串账户。资料侧栏使用 `profileAI` 配置及原 `api-key` 账户。两组模型在“设置 → 求职资料 → AI 模型”分别保存；首次迁移将旧有效连接快照为两组独立配置，已有新配置不覆盖，钥匙串保存失败可重试。后续提示词优化设置不会改变它们。网页只将字段目录与控件结构排队，Aether 使用无缓存/无 Cookie 的原生 URLSession 发送，不跟随重定向；密钥与服务地址不进入 JavaScript、日志或资料导出。AI 响应只可引用当前目录中存在的 sourcePath，不接受生成的个人值。失败时返回本地规则兜底；原生状态显示固定错误原因或 HTTP 状态码，不包含供应商错误正文。元数据剔除当前值、附近正文、分组正文、网页 URL/标题；页面适配器在序列化前移除已知资料值、条目标题与现有输入值；Aether 在发送前再次移除已知值。资料面板由原生窗口提供，不在网页 DOM 中渲染完整资料。

## 相对上游的调整

- 控件匹配不成功时标记待处理，避免原生 select 清空值后仍显示成功。
- 原生 date/month 要求资料精度匹配，不补造日期，写入后核对控件实际值。
- 通用点击与填写入口检查取消状态；禁止点击原生 submit 控件。
- 结束和停止时释放当前资料、排队请求与调试快照，不保存网页内容。
- 单选/多选的选项标签只读取关联 label 或该选项紧邻文本，避免混入相邻选项造成误选。
- 标签两端的必填星号清理；同义词按直接共享词组双向识别，不扩展传递关系（例如最高学历不自动扩散为所有学历字段）。
- 明确字段标签优先于相邻正文；同标签的重复经历使用条目顺序，不依赖标题包含数字；未知字段全部标为待处理。
- 不自动最终提交，不跨页，不上传附件。复杂控件、跨域 iframe、封闭 Shadow DOM 需人工处理。

## 权限与交付

用户需允许 Aether 的 macOS 自动化权限，并自行开启浏览器的「允许来自 Apple 事件的 JavaScript」。权限不足显示固定指导，不输出包含注入资料的 AppleScript 错误详情。应用提供 `com.apple.security.automation.apple-events` entitlement，安装脚本显式签入，并保留现有失败回滚机制。正式应用中 SPM 资源 bundle 与第三方许可证必须存在。

## 验证

`swift test --package-path Packages/AetherKit`：所有测试使用虚构资料。BrowserAutofillTests 验证重复字段/经历与日期无损转换、资料值脱敏、AppleScript 字符串转义，以及 WKWebView 的真实 DOM 扫描、填写、颜色标记、未知项保留、月精度不补日、重复运行、清除标记不清空内容和未提交表单；另验证 AI 排队请求脱敏、取消阻止写入、取消后重跑、重复教育经历顺序和未匹配下拉保留原值。原生 AI 链路通过隔离 URLProtocol 验证脱敏后的请求正文、模型/鉴权请求头、成功响应、截断响应、无效 JSON、服务拒绝与不安全 URL；未连接真实供应商。

安装：`sh LaunchAether.command` 完成 Rust 与 Swift 测试、Release 构建、签名、本机安装、二进制一致性及唯一正式主进程核验。真实招聘网站、多显示器、未授权浏览器及真实 AI 供应商需要单独验收，不能用编译成功替代。

## 2026-10-12 交付记录

七项 BrowserAutofillTests 与完整 Swift/Rust 测试通过；Release 包含 arm64/x86_64。正式签名包含自动化 entitlement，`/Applications/Aether.app` 的主程序、NOTICE、许可证及全部填写引擎资源与构建产物逐字节一致，唯一主进程从正式安装路径运行。隔离资料库下的原生工作区布局与八秒连接超时提示已验收。Chrome 端到端验收见下方记录。正常资料未用于测试。

## 2026-10-13 Chrome 实机验收

用户授予 macOS 自动化权限并开启 Chrome 的 Apple 事件 JavaScript 开关后，使用正式安装的 Aether、仓库内隔离资料库及本机 HTTP 夹具完成端到端验收。虚构姓名、邮箱和性别正确填写，未知字段保留空值并标记待处理，表单始终显示未提交。清除标记保留已填内容；切换其他标签页仍只填写选定标签；选定标签导航到新 URL 后拒绝继续，重新选择后恢复填写。

AI 验收使用本机模拟服务，通过真实 Chrome 页面、原生 URLSession、目录 sourcePath 响应及页面写入的完整链路；请求记录仅包含元数据检查结果，未含虚构资料值或页面 URL。将服务响应延迟十五秒后点击停止，延迟返回未写入空表单，随后重新启动填写成功。正常资料库和真实模型服务未用于测试；Edge、Brave、真实招聘网站及复杂控件仍需分别验收。
