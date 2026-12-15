## ⚠️ 这个包要你在本机签名才能用

CI 拿不到你的 Apple 开发者证书，所以这里的 `.app` 是**未签名**的（构建显式关签名并剥掉 ad-hoc 签名）。
未签名的 App 从浏览器下载后带 quarantine 标记，双击会被 Gatekeeper 拦，报
「无法打开，因为无法验证开发者」——没有任何可归因的错误信息。

装法（资产都在同一个目录）：

```bash
shasum -a 256 -c checksums.txt                              # 先验完整性
bash MangoY-<ver>-install.sh MangoY-<ver>-arm64.zip         # 默认装到 ~/Applications 并启动
```

安装脚本做的：解包 → 清 quarantine → ad-hoc 重签 → `codesign --verify --strict` → 检查同名副本 → 启动验证。
也可手动等价操作（`.app` 已解到当前目录）：

```bash
/usr/bin/xattr -cr MangoY.app
codesign --force --sign - --timestamp=none MangoY.app
open MangoY.app
```

ad-hoc 签名只解除 Gatekeeper 的发布者校验，不做身份认证、不带时间戳、不走公证。
**适合自己和同事在本机用；要分发给陌生用户，必须上 Apple Developer 证书 + notarization。**

## 运行说明

- **Apple Silicon (arm64) 的 Mac，macOS 14+**（本 workflow 只出 arm64 包）。
- AI 能力（输入条生成 / 编辑、库内问答）需要 DeepSeek API Key：App 内「设置 → 模型」配置，Key 存系统钥匙串。
- 其余功能（画布、事件流、搜索、图谱、开放服务）离线可用；开放服务默认关闭、只监听 `127.0.0.1`。
- 数据默认在 `~/.mangoy/`（可用 `MANGOY_HOME` 指向隔离目录）。
