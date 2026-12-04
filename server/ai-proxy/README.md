# SlashWOD AI 代理服务

面向 TestFlight 公开测试与正式发布的轻量 DeepSeek 转发代理，使用 Python 3.10+ 标准库、SQLite 和系统自带 `openssl` CLI（零第三方 Python 依赖），可与 `server/box-channel` 部署在同一台 VPS 上。

## 安全机制

1. **密钥隔离**：`DEEPSEEK_API_KEY` 仅保存在服务端环境变量，iOS 发布包内完全不含任何 DeepSeek API 密钥。
2. **Apple App Attest 真机校验**：
   - `POST /api/v1/ai/challenge`：下发一次性 32 字节随机 challenge（120 秒过期，按 IP 限流）。
   - `POST /api/v1/ai/attest`：校验 CBOR Attestation、X.509 证书链（锚定 Apple App Attest Root CA）、叶子证书扩展 OID `1.2.840.113635.100.8.2` nonce、公钥 SHA-256 与 `key_id` 一致性、`rpIdHash`、`signCount == 0`、`AAGUID` 与 `credentialId`，校验通过后落库保存设备 P-256 公钥。
   - `POST /api/v1/ai/chat/completions`：校验并消费一次性 challenge，验签绑定 `challenge + method + path + SHA256(body)` 的 ECDSA-SHA256 Assertion，原子推进单调递增的 `signCount`，防止抓包重放与正文篡改。
3. **双层限流与全局熔断**：
   - 单设备每分钟限流（默认 `10` 次/分钟）与每日限流（默认 `60` 次/天）。
   - 全站每日总请求硬熔断（默认 `1000` 次/天）。
   - 同时建议在 DeepSeek 开放平台后台配置月度/每日账单硬上限作为最后一道兜底。
4. **模型白名单与零正文留存**：
   - 仅允许白名单模型，禁止 `stream: true`，禁止未知顶层字段，单请求体上限 12 MiB。
   - 服务端不记录、不持久化课表文字、白板图片、能力资料或 AI 回复正文，仅向 stderr 输出脱敏元信息（路径、状态码、耗时、模型名、结果码）。

## 1. 下载 Apple App Attest Root CA

```sh
mkdir -p /etc/slashwod
curl -fsSL https://www.apple.com/certificateauthority/Apple_App_Attestation_Root_CA.pem \
  -o /etc/slashwod/Apple_App_Attestation_Root_CA.pem
openssl x509 -in /etc/slashwod/Apple_App_Attestation_Root_CA.pem -noout -subject -fingerprint -sha256
```

请核对证书 Subject 为 `CN=Apple App Attest Root CA` 且来自官方 `apple.com`。

## 2. 启动服务

```sh
export DEEPSEEK_API_KEY="sk-your-real-deepseek-key"
export SLASHWOD_APP_ID="5CG5KNQGNH.com.slashwod.SlashWOD"
export APPLE_APP_ATTEST_ROOT_CA="/etc/slashwod/Apple_App_Attestation_Root_CA.pem"
export SLASHWOD_TRUST_PROXY_HEADERS=1
# 可选限流覆盖
export SLASHWOD_DEVICE_RPM=10
export SLASHWOD_DEVICE_DAILY_LIMIT=60
export SLASHWOD_GLOBAL_DAILY_LIMIT=1000

python3 server/ai-proxy/app.py \
  --host 127.0.0.1 \
  --port 8081 \
  --db /var/lib/slashwod/ai-proxy.sqlite3
```

> 本地真机 Debug 联调（使用开发签名 / Sandbox App Attest）时，可附加 `--allow-development` 或 `SLASHWOD_ALLOW_DEV_ATTEST=1`；**正式公测/生产环境请保持关闭**，仅接受 `production` AAGUID（TestFlight 与 App Store 分发包由 iOS 自动使用 production 环境）。

## 3. Nginx / Caddy HTTPS 反向代理关键配置

多图视觉解析可能耗时 30–120 秒、请求体可达数 MB，反代请显式放宽大小与超时：

```nginx
location /api/v1/ai/ {
    proxy_pass http://127.0.0.1:8081;
    proxy_http_version 1.1;
    proxy_set_header Host $host;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    client_max_body_size 15m;
    proxy_read_timeout 180s;
    proxy_send_timeout 180s;
}
```

## 4. 客户端与 Xcode Cloud 配置

- 在 **Apple Developer Portal → Identifiers → `com.slashwod.SlashWOD`** 启用 **App Attest** 能力。
- 在 **Xcode Cloud 工作流环境变量** 中配置：
  - `SLASHWOD_AI_PROXY_URL=https://你的域名`（指向代理根路径，客户端会自动拼接 `/api/v1/ai/challenge`、`/api/v1/ai/attest`、`/api/v1/ai/chat/completions`）。
  - **不再需要**（且发布包禁止）配置 `SLASHWOD_DEEPSEEK_API_KEY`。

## 5. 运行测试

```sh
python3 -m unittest discover -s server/ai-proxy -v
```
