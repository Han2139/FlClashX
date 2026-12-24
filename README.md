<div align="center">

<img src="assets/images/icon.png" alt="FlClashX" width="88">

# FlClashX

基于 [concord-net/FlClash](https://github.com/concord-net/FlClash) 的自用修改版（当前上游基线 `v0.9.7`）。

[![License](https://img.shields.io/github/license/Han2139/FlClashX?style=flat-square)](LICENSE)

</div>

## 说明

本仓库为 [FlClash](https://github.com/concord-net/FlClash) 的个人自用修改版，核心子模块（`concord`、`plugins/prism_ui`）与上游保持一致，主要围绕个人日常使用习惯做了一些功能扩展与平台体验微调，**不保证通用性与长期维护**。

## 主要修改内容

- **与原版共存隔离**：Android（独立包名 `com.follow.clashx`）与 Windows（独立进程、数据目录、托盘与 Helper 端口）均可与原版 FlClash 共存。
- **合并订阅（Bundle）**：支持多订阅本地合并去重、仅合并节点模式、全量成员用量展示（环形图 / 进度条 / 同心环）、可展开成员卡片，以及编辑页批量隐藏/反选节点。
- **带宽测速**：新增工具页带宽测速，支持 Apple / Cloudflare / Speedtest.net，展示负载延迟、出站 IP（跟随隐藏 IP 开关）与出站链路。
- **服务状态卡片增强**：手机端支持自选显示数量（2 / 4 / 6 / 8）；支持添加自定义测试网站，并显示对应出站国旗与 IP。
- **代理页与脚本增强**：保留下拉刷新并恢复顶部独立延迟测速按钮；宽松卡片支持 3 行节点名；合并订阅支持「跳转订阅」子菜单；支持长按/右键隐藏节点与恢复；覆写脚本支持批量应用到多个订阅。
- **平台体验优化**：
  - **Android**：控制中心快捷磁贴 / 原子控件点击不收回控制中心且支持无后台冷启动；常驻通知栏显示当前节点名。
  - **Windows / 桌面端**：新增「启动窗口」尺寸/位置/最大化设置；修复 Windows 下国旗 Emoji 显示为字母缩写的问题。

## 致谢与协议

- 上游项目：[concord-net/FlClash](https://github.com/concord-net/FlClash)
- 本项目沿用上游 [GPL-3.0](LICENSE) 开源协议。
