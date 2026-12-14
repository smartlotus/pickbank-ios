# PickBank iOS · 拾念记账

本地优先的 Swift 6 记账应用，目标为 iOS 18+ 和 iPadOS。App 是 Xcode 入口，Package.swift 组织 PickBankCore、PickBankUI、预览与测试。Core 负责 SQLite 账本、整数分统计、备份恢复和可选的自带密钥 AI，UI 负责 SwiftUI 视图及交互状态。无独立云端账本。修改数据契约时必须覆盖旧备份、恢复、合并与离线使用。

开发入口为 AGENTS.md 和 .ops/PROTOCOL.md。执行 python3 .ops/tools/ops.py status 核对当前登记，并读对应任务的交接。其他工具也应先读 AGENTS.md。已有公开 origin 的任务分支用于源代码检查点。不要提交个人账本、密钥、原始私有目录或二进制安装包。main 合并、部署、发布需另行授权。

验证用 ./scripts/run_tests.sh 和 ./scripts/build_unsigned_ipa.sh。工程为 PickBank.xcodeproj，scheme 为 PickBank。新功能的具体使用与验证见 README.md 和 docs/。
