# SlashWOD 服务端一体化部署指南

本目录包含两个零第三方 Python 依赖的轻量服务（Python 3.10+ 标准库 + SQLite + OpenSSL），推荐部署在**同一台 VPS、同一个 HTTPS 域名**下：

| 服务目录 | 默认监听 | 职责 | 安全机制 |
| --- | --- | --- | --- |
| [ai-proxy/](ai-proxy/README.md) | `127.0.0.1:8081` | DeepSeek 转发代理 | Apple App Attest 真机校验、单设备 RPM/日限流、全站每日硬熔断、零正文日志 |
| [box-channel/](box-channel/README.md) | `127.0.0.1:8080` | 同馆课表频道与分享口令/落地页 | SQLite 分级限流 + 可选共享 `ai-proxy.sqlite3` 的 Apple App Attest 写接口校验 |

---

## 1. 服务器基础准备

```sh
sudo mkdir -p /etc/slashwod /var/lib/slashwod
sudo curl -fsSL https://www.apple.com/certificateauthority/Apple_App_Attestation_Root_CA.pem \
  -o /etc/slashwod/Apple_App_Attestation_Root_CA.pem
openssl x509 -in /etc/slashwod/Apple_App_Attestation_Root_CA.pem -noout -subject -fingerprint -sha256
```

创建仅 root/服务用户可读的环境文件 `/etc/slashwod/server.env`（权限 `0600`）：

```sh
DEEPSEEK_API_KEY=sk-your-real-deepseek-key
SLASHWOD_APP_ID=5CG5KNQGNH.com.slashwod.SlashWOD
APPLE_APP_ATTEST_ROOT_CA=/etc/slashwod/Apple_App_Attestation_Root_CA.pem
SLASHWOD_PROXY_DB=/var/lib/slashwod/ai-proxy.sqlite3
SLASHWOD_BOX_DB=/var/lib/slashwod/box-channel.sqlite3
SLASHWOD_TRUST_PROXY_HEADERS=1
# 开启同馆写接口（建场馆、发布课表）复用 App Attest 真机校验
SLASHWOD_BOX_REQUIRE_ATTEST=1
# 可选限流覆盖
SLASHWOD_DEVICE_RPM=10
SLASHWOD_DEVICE_DAILY_LIMIT=60
SLASHWOD_GLOBAL_DAILY_LIMIT=1000
```

---

## 2. systemd 服务配置

`/etc/systemd/system/slashwod-ai-proxy.service`：

```ini
[Unit]
Description=SlashWOD AI Proxy
After=network.target

[Service]
Type=simple
EnvironmentFile=/etc/slashwod/server.env
WorkingDirectory=/opt/slashwod/server/ai-proxy
ExecStart=/usr/bin/python3 /opt/slashwod/server/ai-proxy/app.py --host 127.0.0.1 --port 8081
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
```

`/etc/systemd/system/slashwod-box-channel.service`：

```ini
[Unit]
Description=SlashWOD Box Channel
After=network.target slashwod-ai-proxy.service

[Service]
Type=simple
EnvironmentFile=/etc/slashwod/server.env
WorkingDirectory=/opt/slashwod/server/box-channel
ExecStart=/usr/bin/python3 /opt/slashwod/server/box-channel/app.py --host 127.0.0.1 --port 8080
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
```

启用并启动：

```sh
sudo systemctl daemon-reload
sudo systemctl enable --now slashwod-ai-proxy slashwod-box-channel
curl -fsS http://127.0.0.1:8081/healthz
curl -fsS http://127.0.0.1:8080/healthz
```

---

## 3. Nginx 同域 HTTPS 反向代理

两个服务按路径清晰分流，外部只需一个 HTTPS 域名（如 `https://api.example.com`）：

```nginx
server {
    listen 443 ssl http2;
    server_name api.example.com;

    # ssl_certificate / ssl_certificate_key 按你的证书配置

    # 1. AI 代理（含多图视觉解析：需放宽包体与超时）
    location /api/v1/ai/ {
        proxy_pass http://127.0.0.1:8081;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        client_max_body_size 15m;
        proxy_read_timeout 180s;
        proxy_send_timeout 180s;
    }

    # 2. 同馆计划 API 与浏览器分享落地页
    location ~ ^/(api/v1/boxes|api/v1/share-codes|s/|b/) {
        proxy_pass http://127.0.0.1:8080;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        client_max_body_size 512k;
        proxy_read_timeout 15s;
    }
}
```

---

## 4. Xcode Cloud 环境变量

在 App Store Connect → SlashWOD → Xcode Cloud 工作流中配置：

- `SLASHWOD_AI_PROXY_URL=https://api.example.com`
- `SLASHWOD_BOX_SERVER_URL=https://api.example.com`

并删除旧的 `SLASHWOD_DEEPSEEK_API_KEY`。

## 5. 一键跑全部服务端单测

```sh
python3 -m unittest discover -s server/ai-proxy -v
python3 -m unittest discover -s server/box-channel -v
```
