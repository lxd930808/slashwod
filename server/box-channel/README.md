# SlashWOD Box 频道

轻量白板课表服务，使用 Python 3.10+ 标准库和 SQLite。

```sh
python3 server/box-channel/app.py --host 127.0.0.1 --port 8080 --db /path/to/box-channel.sqlite3
python3 -m unittest discover -s server/box-channel
```

将数据库路径指向可持久化目录。本机开发可直连 HTTP，设备接入使用 HTTPS 反向代理，并转发以下路径。App 的可选 Info.plist 键为 `SlashWODBoxServerURL`，可在构建时传入 `SLASHWOD_BOX_SERVER_URL=https://box.example.com`。地址指向服务根路径。留空时 App 使用本机示例频道与持久化口令簿。

## 接口

| 方法和路径 | 用途 |
| --- | --- |
| `GET /api/v1/boxes?q=...` | 按城市和名称检索，最多 100 条。 |
| `POST /api/v1/boxes` | 创建场馆。请求字段为 `name`、`city`，可选 `default_tracks`、`creation_id`。 |
| `GET /api/v1/boxes/{box_id}` | 读取邀请中的场馆。 |
| `GET /api/v1/boxes/{box_id}/daily?date=YYYY-MM-DD` | 读取班次。每项含 `track_name`、`latest` 和由新到旧的 `history`。当天未发布的默认班次返回 `latest: null`。 |
| `POST /api/v1/boxes/{box_id}/daily` | 发布某班次的课表或修订版。 |
| `GET /api/v1/share-codes/{code}` | 预览口令绑定的版本。 |
| `POST /api/v1/share-codes/{code}/claim` | 领取课表并增加同步次数。请求体可省略或使用 `{}`。 |
| `GET /s/{code}` | HTTPS 短链落地页，从页面打开 `slashwod://share?code=XXXXXX`。 |
| `GET /b/{box_id}` | 场馆邀请二维码落地页，在 App 内确认订阅。 |

发布请求包含 `workout_date`、`track_name`、`content` 和 `stages`。其中 `content` 为 Swift `TrainingContent` 的三个分区（`strengthAndSkill`、`wod`、`conditioning`），`stages` 单独传结构化阶段。例如：

```json
{
  "workout_date": "2026-11-25",
  "track_name": "常规团课 WOD",
  "content": {
    "strengthAndSkill": {"text": "", "unitStatus": "notApplicable"},
    "wod": {"text": "12min AMRAP · 30kg 火箭推", "unitStatus": "explicitInText"},
    "conditioning": {"text": "", "unitStatus": "notApplicable"}
  },
  "stages": [
    {"id": "wod", "title": "Part B", "partRole": "wod", "text": "12min AMRAP · 30kg 火箭推",
     "isWarmup": false, "timer": {"amrap": {"minutes": 12}}}
  ],
  "author_nickname": "馆友",
  "revision_note": "修正女子重量",
  "based_on_version": 1
}
```

请求可携带 UUID `publication_id`。首次创建返回 201，同一 ID、同一内容的重试返回 200。修订可携带当前 `based_on_version` 和 `revision_note`，过期修订返回 409。口令稳定指向发布时的版本，后续纠错会生成新口令。以 `L0` 开头的口令保留给本机模式。

POST 请求体上限为 256 KiB。服务只接收公开课表的数据结构和可选昵称、修订说明。订阅保存在设备本机。同步数统计成功领取的次数。服务端接口不要求账户，发布范围为公开频道。公开部署时可由反向代理控制访问频率。
