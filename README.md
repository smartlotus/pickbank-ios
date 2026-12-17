# PickBank iOS · 拾念记账（原生 SwiftUI 液态玻璃版）

Swift 6 和 SwiftUI 通用应用，支持 iOS 18 及以上版本的 iPhone 和 iPad。账本保存在本机 SQLite，卡藏和离线问账无需登录。

## 从卡面开始记账

1. 打开「卡藏」，上下滑动选卡。点卡面进入全屏，可翻面、收藏或绑定已有账户，也可以创建新账户。
2. 在已绑定的卡片下点「记一笔」。账户已预选，保存后点「问这个账户」，用「本月洞察」查看本月收支。
3. 在「问账」顶部切换账户。需要在线解读时，在「AI 设置」选择 OpenRouter，填写自己的密钥并主动开启。默认使用 `openrouter/free`，遇到限流或网络故障会显示本机结果。

公开源码自带 8 款原创示例卡。授权工作区可用同步脚本生成完整离线目录。素材边界、查询范围、备份规则和验证步骤见 [卡藏与问账使用说明](docs/CARDEX_AND_AI.md)。

## 核心原生特性

- **iOS 26 Liquid Glass & 双主题圆弧扩散动效**：在 iOS 26+ 使用原生 `GlassEffectContainer` / `.glassEffect` / `.glassEffectID` / `.buttonStyle(.glass)` 形态融合与折射；兼容 iOS 18 光学高光降级材质；一键切换经典 OLED 暖黑与 Hermes 皇室蓝全屏墨水扩散主题。
- **全能记账与智能解析引擎**：
  - `Int64` 整数分高精度 SQLite WAL 持久化底座 + 算术快捷键盘（`35+12.5*2`）。
  - 中英双语 NLP 一句话多笔记录解析（支持 `#标签` 自动识别建标与多钱包匹配）。
  - **分类月度支出限额（`CategoryMonthlyLimit`）**：首页限额进度看板与超支预警。
  - **周期固定账单 + 分类归档与永久分类名称快照**。
- **统计分析与本地 AI 问账**：
  - **月度收支热力日历（Monthly Calendar Heatmap）**、周期切换（周/月/年/自定义 + 锚点重置）、环比对比条、分类饼图与 7 日 Sparkline。
  - **本地检索优先问账（`AiLocalQueryEngine`）**：识别「今天 / 上个月 / 去年 / 关键词」并在调用 OpenAI 兼容接口前生成离线检索明细卡片与报告；按账户筛选并汇总。密钥按服务地址存入系统 Keychain，连接测试只发送固定测试语。
- **完整 8 物种像素伙伴生态（内嵌 Android 同源 1,813 份 MIT 素材）**：
  - 全量打包 8 大物种（小猫 / 小狗 / 小羊 / 小鱼 / 小牛 / 小马 / 熊猫 / 兔子）的昼夜同源小屋背景 (`rooms/`)、39 个演出动作槽位 (`slots`)、5 个真实日历生命阶段 (`infant / young / prime / middle_aged / senior`) + 清理补丁 (`stage_patches/`) 与 288 帧透明漫步/探头/游窗精灵 (`roaming/`)。
  - `HabitatHudIdleState` 5 秒无操作自动淡出全屏沉浸舞台；单点唤醒；双路线（30 天+好感40 或 成长120+好感30）渐进解锁无限新栏位；输入准确名字二次确认后**放生并永久封存纪念档案**。
  - **多动作/视频自定义伙伴工坊**：支持透明 PNG 序列帧（1–30 FPS）或循环 `.mp4`/`.mov` 视频、动作角色时段匹配（玩耍/进食/休息/陪伴）、自定义小屋背景与已领养删除锁定保护。
- **全量数据主权与自动定时本地备份**：
  - 无损全量 `.pickbank.json`（SHA-256 校验）、`PBKDF2-SHA256 + AES-256-GCM` 加密备份、原生 OpenXML `.xlsx` 工作簿、UTF-8 BOM `.csv`；智能识别微信支付 CSV、支付宝 CSV 与 Android `Pickbank` JSON 迁移包。
  - 可配置自动定时本地备份（关闭 / 每 6 小时 / 每日 / 每周 / 退后台变更即备）与上限保留清理，支持通过 `Security-Scoped Bookmark` 绑定「文件 App / iCloud Drive」外部同步目录。
  - 本地数据治理（占用体积可视化、重复账目扫描合并、一致性校验修复、快照时光机还原与防误删重置）。

## 直接打开 Xcode 工程与本地测试验证

本仓库根目录下即包含统一 **Swift 6 Package（[Package.swift](Package.swift)）** 与提交就绪的 **原生 Xcode 工程（[PickBank.xcodeproj](PickBank.xcodeproj)）**，克隆后可直接打开与编译：

```zsh
# 1. 运行全套 Swift Targets 编译和自动化测试（包含 1,813 份素材解析验证）
./scripts/run_tests.sh

# 2. 在已安装 Xcode 的 Mac 上直接打开工程真机运行（选择个人免费 Apple ID Team）
open PickBank.xcodeproj

# 3. 无付费证书本地打包通用未签名 PickBank-iOS.ipa（供 SideStore / AltStore / Sideloadly 安装）
./scripts/build_unsigned_ipa.sh
```

## GitHub Actions 云端自动构建未签名 `.ipa`

仓库内的 [ci/ios-release.yml](ci/ios-release.yml) 已完整配置 `macos-26` + Xcode 26 / iOS 26 SDK 云端编译链路，可自动运行 `./scripts/run_tests.sh` 并构建通用（iPhone + iPad）未签名 `PickBank-iOS.ipa` 与 `SHA256SUMS.txt` 发布至 GitHub Release。

> 注：由于终端初始 `gh` Token 缺少 `workflow` 作用域，`ci/ios-release.yml` 存放在 `ci/` 目录。执行附带脚本即可一键完成授权激活并推送至 `.github/workflows/ios-release.yml`：
>
> ```zsh
> ./scripts/enable_cloud_ipa_ci.sh
> ```

免付费开发者账号装机教程详见 [零费用安装指南](docs/SIDELOAD_GUIDE_CN.md)，系统架构与 Android 对照表详见 [架构与移植蓝图](docs/ARCHITECTURE_AND_PORTING.md)。

## License

[MIT License](LICENSE) · 素材归属声明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
