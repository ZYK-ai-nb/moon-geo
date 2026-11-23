# MoonGeo 0.2.1 发布记录

- 发布日期：2026-11-23，模块 `ZYK-ai-nb/moon-geo@0.2.1`。`moon whoami` 核验 ZYK-ai-nb；正式 `moon publish` 退出 0，服务器返回 `200 OK`，演练返回 `202 Accepted`、退出 0。
- 源码：[6f202707c8ea9ec684d2cdafce786222dc0525ff](https://github.com/ZYK-ai-nb/moon-geo/commit/6f202707c8ea9ec684d2cdafce786222dc0525ff)，标签 [v0.2.1](https://github.com/ZYK-ai-nb/moon-geo/tree/v0.2.1)。[源码 CI](https://github.com/ZYK-ai-nb/moon-geo/actions/runs/45130444966) 已通过，Wasm、Wasm-GC、JS、Linux Native 各 107/107。
- 修复：workflow 输出补全 `component`，不同 MultiPolygon 分量的相同环与边编号可区分；错误新增可读 `message`，保留原 `error` 字段。增加聚焦回归和真实文件 CLI 混合状态验证，增强身份与独立消费者检查。
- 上传包 81 个文件，SHA-256：`9d9da972f522e44fff6a577a539209165966aaeddf0e5caf8b99e1d1ab5b0be4`。独立注册表下载的 81 个文件逐字节一致，无本地覆盖；包内无凭据、Git 或工作目录、私人手机号与邮箱。
- `python scripts/check_registry_consumer.py --version 0.2.1`：三个后端各 4/4，通过下载包文件工作流；下载包内 `check_workflow_contract.py` 的混合操作、边界、失败原因及退出码检查也通过。
- 本机工具链为 moon 0.1.20261117、moonc 0.10.21。Windows Native 未运行；Linux Native 由上述对应提交 CI 验证。

五轮维护过程见 [验收维护记录](validation/2026-11-23.md)，完成度和复现命令见 [验收说明](验收说明.md)。初审通过不代表最终验收通过。本记录在正式发布后补充，不属于上述上传归档；旧版本记录保持原样。
