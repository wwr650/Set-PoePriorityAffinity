# POE 优先级 / 核心亲和性 设置工具

监控《流放之路》(PathOfExile_x64) 进程，自动设置**进程优先级**与 **CPU 核心亲和性**。

## 功能

- **图形界面** (`PoePriorityGui.ps1` / `PoePriorityGui.exe`)
  - 目标进程名为可编辑下拉框：输入后需确认（回车 / 选中下拉项 / 点「检测」/ 点「应用设置」）且进程确实存在才记住，写入同目录 `PoePriorityGui.config`；点「删除」或展开列表按 `Delete` 可移除已记住的名字
  - 勾选要使用的 CPU 逻辑核心（默认取消最后两个核心）
  - 选择进程优先级（默认 `BelowNormal 低于正常`）
  - 一键「应用设置」，或开启「后台自动监控」对新启动的进程自动套用
  - 支持「开机自启（登录时最小化到托盘）」
  - 关闭窗口最小化到系统托盘，双击托盘图标恢复
  - 默认以管理员权限启动（非提权运行时自动申请 UAC），单实例运行；取消 UAC 则以普通权限继续，可点「以管理员重启」
- **命令行脚本** (`Set-PoePriorityAffinity.ps1`)
  - 持续监控，自动将优先级设为 `BelowNormal`、屏蔽最后两个逻辑核心

## 使用

### 图形界面
直接双击 `PoePriorityGui.exe`（会弹出 UAC 提权提示），或运行脚本：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\PoePriorityGui.ps1
```

### 命令行
```powershell
# 持续监控
powershell -NoProfile -ExecutionPolicy Bypass -File .\Set-PoePriorityAffinity.ps1

# 只处理当前已存在的进程一次
powershell -NoProfile -ExecutionPolicy Bypass -File .\Set-PoePriorityAffinity.ps1 -Once
```

参数：`-ProcessName`（默认 `PathOfExile_x64`）、`-IntervalSeconds`（默认 `3`）、`-Once`。

## 从源码打包 EXE

依赖 [`ps2exe`](https://github.com/MScholtes/PS2EXE) 模块：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\_build_exe.ps1
```

> 修改 `PoePriorityGui.ps1` 后需重新编译，`exe` 才会更新。

## 说明

- 亲和性掩码按逻辑核心数动态计算，例如 16 核保留 0–13、屏蔽 14–15。
- 若游戏以管理员权限运行，需以管理员身份启动本工具，否则设置会被拒绝访问。EXE 已嵌入 `requireAdmin` 清单，脚本自身也会在普通权限下启动时自动申请提权重启。
- 开机自启写入当前用户 Run 项；由于默认要求管理员权限，登录时会弹一次 UAC 提示。
- 日志文件 `PoePriorityGui.log` 与程序同目录。
