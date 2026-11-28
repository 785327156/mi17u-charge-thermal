# 充电温控 PID（小米17U）

KSU/Magisk 脚本模块：基于电池温度做 PID 充电温控，带 WebUI 实时监控与强制快充/恢复温控切换。

当前版本 v1.1.0 / versionCode=110。

## 模块结构

- `module.prop` — 模块元数据
- `charge_daemon.sh` — 温度采集、PID 调控、状态写入的守护
- `service.sh` — 开机安全拉起守护
- `uninstall.sh` — 卸载时停守护并还原系统温控
- `webroot/index.html` — WebUI
- `webroot/config.json` — WebUI 配置
- `icon.png` / `webroot/icon.png` — 模块与浏览器标签图标
- `build.sh` — 打包 KSU zip（python3 标准库，零第三方依赖）
- `tools/paths.sh` — 产物路径唯一来源
- `tools/make_icon.py` — 离线绘制 128×128 PNG 图标
- `tools/harness.py` — 离线验证 harness
- `.todo.md` — 待改清单与构建记录

## 控制策略

- force：`T < 46°C` 满功率；`46~51°C` PID 稳在 49°C；`>= 51°C` 硬保护切回系统温控
- stock：`remove=0 + ctrl=0` 双写，系统接管；仅硬保护遗留的 auto 标记可在 `< 44°C` 自动回 force
- 传感器异常 / 节点写入失败：一律落保守态 `remove=0 + ctrl=0`，按实读值出 state
- 手动（WebUI 按钮写一次性 `manual` 标记）与自动（`auto_stock`）严格隔离

电池温度源 `/sys/class/power_supply/battery/temp`，运行时按「10~60°C」自动判定量纲系数（1/10/100/1000），统一成内部 0.001°C。

## 构建

```sh
sh build.sh
```

产物路径由 `tools/paths.sh` 的 `PROJ_OUT` 提供，默认落在 `/sdcard/Download/DSH-Go/充电温控PID/安装包/`。
打包用 `python3 zipfile`：8 条目，脚本 0755、其余 0644；不依赖 zip/unzip/apktool/aapt/java。

## 验证

```sh
python3 tools/harness.py
```

零第三方依赖，用 `/usr/bin/sh` 在 mock 节点上跑守护/服务/卸载，覆盖量纲判定、13 轮控制序列、PID 抗饱和、写入失败可观测、进程管理、图标 PNG、`sh -n`。当前 78/78 通过。

构建成功不等于真机通过；真机量纲、图标显示、长期守护与真实高温边界需装机后按实际工况观察。

## 装机与回滚

装机由用户执行：保留旧版目录、停旧守护、安装 zip；失败则恢复旧版并启动旧守护。
备份在 `.backup/<时间戳>/`，保留最近 3 份。
