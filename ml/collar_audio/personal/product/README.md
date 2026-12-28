# 多模态个体日报

根据已处理的声音事件、有效观测区间和运动分类结果，生成每只犬的日报、个人基线和周月对比。输入采用 JSON，原始预测和修订保存在本地 SQLite。无需模型权重、Flutter 或第三方 Python 包。

## 快速运行

需要 Python 3.10 或更新版本，以及系统 IANA 时区数据库。以下命令在仓库根目录执行，使用临时目录保存数据。

```bash
cd ml/collar_audio/personal/product
work=$(mktemp -d)
db="$work/daily.sqlite"
cat > "$work/day.json" <<'JSON'
{
  "schema_version": "collar.personal/1",
  "profile": {"dog_id":"dog1","timezone":"Asia/Shanghai","source":"manual"},
  "date":"2026-10-31",
  "observations":[
    {"id":"a1","dog_id":"dog1","device_id":"dev1","model_version":"v1",
     "start_timestamp":"2026-10-31T08:00:00+08:00","end_timestamp":"2026-10-31T09:00:00+08:00",
     "state":"valid","wear_status":"worn","background_quality":"normal"}
  ],
  "events":[
    {"event_id":"e1","dog_id":"dog1","device_id":"dev1","model_version":"v1",
     "start_timestamp":"2026-10-31T08:10:00+08:00","end_timestamp":"2026-10-31T08:10:02+08:00",
     "event_type":"bark_yelp","confidence":0.8}
  ],
  "motion":[
    {"id":"m1","dog_id":"dog1","device_id":"dev1","model_version":"v1",
     "start_timestamp":"2026-10-31T08:00:00+08:00","end_timestamp":"2026-10-31T08:15:00+08:00",
     "label":"walk","source":"manual","sampling_rate":100,"confidence":1,
     "quality_status":"valid","wear_status":"worn"}
  ],
  "corrections":[]
}
JSON
python3 multi_api.py import --db "$db" --dog dog1 < "$work/day.json" > "$work/report.json"
python3 multi_api.py report --db "$db" --dog dog1 --date 2026-10-31 |
  python3 -c 'import json,sys; print(json.load(sys.stdin)["daily"]["values"])'
```

预期 `M01` 为 1 条疑似犬声，`M03` 为 2 秒，`active` 为 15 分钟。其余时间没有运动观测，不能计为静止。首次使用没有历史比较。

## 本地服务

在同一终端继续使用上述数据库。服务只绑定本机回环地址，按 Ctrl+C 停止。服务没有鉴权，请勿暴露到公网。数据库含用户记录，请保存在仓库外。

```bash
python3 multi_api.py serve --db "$db" --port 8789
```

另开终端执行以下命令。标记为环境干扰后，日报中的声音条数降为 0，撤销后恢复为 1。

```bash
base=http://127.0.0.1:8789
curl -fsS "$base/daily?dog=dog1&date=2026-10-31"
curl -fsS -H 'Content-Type: application/json' "$base/correction?dog=dog1" -d '{"event_id":"e1","action":"background","model_version":"v1","revision_id":"r1","role":"owner","at":"2026-11-01T00:00:00Z"}'
curl -fsS -H 'Content-Type: application/json' "$base/undo?dog=dog1" -d '{"event_id":"e1","action":"undo","target":"r1","model_version":"v1","revision_id":"r2","role":"owner","at":"2026-11-01T00:01:00Z"}'
```

| 请求 | 用途 |
|---|---|
| GET /daily、/baseline | 完整报告、各指标基线 |
| GET /weekly、/monthly | 最近 7 天、30 天与此前同长度周期的比较 |
| GET /coverage、/minutes | 各传感器的覆盖与缺口、逐分钟统计 |
| GET /evidence、/revision | 当天的事件与片段、报告内容指纹 |
| POST /import | 首次导入完整快照，随后可追加观测、事件或运动片段 |
| POST /correction、/undo | 追加修订、按修订 ID 撤销 |

所有请求都需要 `dog`，可选 `date`，默认读取最新导入日期。POST 需要 JSON 请求体和 Content-Length，最多 32 MB。命令行 `correct` 与 `undo` 也从标准输入读取对应请求体。写入后按需重新计算历史及后续报告。

## 输入与结果

- 所有时间戳必须带时区偏移。跨午夜按本地日期切分，事件起点只计一次。可在快照中传 `as_of` 截止到当天某一时刻。
- 同一犬的记录 ID 需稳定。重复提交相同内容不会重复计数，同 ID 不同内容会被拒绝。首次导入的 `corrections` 为空数组，后续使用修订接口。
- 声音事件需匹配设备、版本和有效观测区间。仅将实际观测时间标为 `valid`。运动片段需互不重叠，标签支持 `still`、`walk`、`run`、`lick`、`scratch`、`shake` 和 `other`。未知、未佩戴与缺测不能当作静止。
- 声音修订支持 `confirm`、`background`、`other_dog`、`uncertain`、`category` 和 `bounds`。修改类别需传 `value`，修改边界需传起止时间。运动修订使用 `sensor=motion`、片段 `id`、`action=behavior` 和新标签 `value`，并附 `revision_id` 和 `at`。标记未佩戴使用 `action=off`，指定对应传感器及观测段 ID。
- 输出版本为 `collar.multi/1`。查看 `sections` 中的 `comparison_status` 与 `quality_status` 判断每项是否可比较。仅状态 3、4 提供变化值。数据不足、版本或环境变化时可能暂停比较。`null` 表示不可用，零条记录不代表没有发声。
