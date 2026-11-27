# workspace-drop 的工作方式

![拖放浮层](preview.svg)

两条入口最终都调用 Host 的 `ctx.workspaceRegistry.create(path)`，与工作区选择器
使用同一个持久注册接口：路径会被规范化，同一目录重复调用返回已有工作区，插件
从不移动、修改或删除文件夹。浏览器端通过正常的 workspace 跟随流看到新行，无需
刷新或跳转。

## 拖放（浏览器半）

`client.js` 在 `window` 上以捕获阶段注册 dragenter/dragover/dragleave/drop。只有
同时满足以下条件才会接管拖放：桌面版 preload 暴露了
`__DSH_HOST_PATHS__.pathFor(file)`；拖动项全部是目录；指针不在聊天输入框
（`[data-composer-card]`）上。接管后会阻止事件继续传播，用工作区浮层替代附件
浮层，并通过 preload 取得每个目录的绝对路径，再调用
`ctx.workspaces.create({ path })`，与当前快照比较后用一个提示条报告结果。文件、
混合拖放、文本拖放和输入框上的拖放都保持原有行为。

浮层与提示条是插件自有样式表的普通 DOM 节点，使用 `--dsw-alias-*` 主题变量，
随插件 fiber 一起释放；HMR 重载后会先移除旧节点。

## 在 DSH 中打开（Host 半）

在桌面宿主中（`process.connected` 为 true），Host 会在启动两秒后调用
`tools/install-menu.ps1`：在 `<DSH_HOME>/workspace-intake/bin` 生成隐藏的
`open-in-dsh.vbs` 和 `helper.json` 标记，创建队列目录，并在当前用户下注册
`HKCU\Software\Classes\Directory\shell\DSH.OpenInDsh` 右键菜单（标签、图标、
`wscript.exe //B <helper> "%1"` 命令；可选地注册文件夹空白处的
`Directory\Background` 菜单）。

点击菜单时，隐藏的 VBS 把文件夹路径以 UTF-16LE 写入队列（`.path` 文件），并在
应用未运行时启动它。Host 按 `pollMs`（默认 500ms）轮询队列，解码（UTF-16LE 带/
不带 BOM、UTF-16BE、UTF-8），确认是绝对路径且目录存在后注册并删除队列文件；
无效项移到 `<intakeDirectory>/failed`，并通过 `ctx.logger("workspace-drop")` 记录。

菜单安装是幂等的：每次桌面版启动都会覆盖同样的键，标签或可执行文件变化会自动
修复。配置 `explorerMenu: false` 会调用 `tools/remove-menu.ps1`，依据标记只删除
它记录的键和助手文件，保留队列与待处理路径。

## 平台与失败处理

- Windows 桌面版：两个半区都启用，安装资源管理器菜单。
- Web profile：队列照常处理，但 `explorerMenu: auto` 不会安装 Windows 菜单。
- 普通浏览器标签页：Host 仍在运行，但没有 preload 的浏览器端不会接管文件夹拖放。
- 安装脚本缺失、执行策略拒绝或注册表写入失败只记录一条警告，队列仍可用；可手动
  运行同一脚本安装菜单。
- 目录已不存在、路径不是绝对路径等队列项会归档为失败，而不是无限重试。
- 注册幂等，重复点击或重复拖入同一目录只会得到一个工作区。
