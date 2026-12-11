# 业余挥杆验证集（外下 / 内下）

外下/内下的阈值只用职业球员（GolfDB）定过。这里量它在业余挥杆上的敏感度和特异度。

**硬规则：视频、截图、关键点（`.npy`）、填了结果的表都只放本地，不进仓库。** Reddit / YouTube / TikTok 的条款限制下载和再分发。仓库里只有空模板、脚本和流程。`eval_amateur.py` 拒绝把 `--videos` / `--out` 放在仓库里面。

## 1. 找片子

- 来源：Reddit r/GolfSwing、r/golf 的挥杆求点评帖；TikTok/YouTube 的业余求点评视频。
- 只要沿目标线（DTL）机位、整个挥杆在画面里、能看到双手。
- 正例和负例都要业余：职业负例 GolfDB 已经有，缺的是业余负例（打 draw/hook、被说「从内侧下」的帖）。
- 目标约 30 杆：外下 ~15、非外下 ~15（其中内下几杆）。

可用的搜索词：`over the top`、`OTT`、`slice`、`pull`、`out to in`、`coming over`；负例用 `draw`、`hook`、`push`、`stuck`、`too much from the inside`、`in to out`。

## 2. 定真值

| 真值 `ground_truth` | 条件 |
| --- | --- |
| `ott` | 自述球路是 slice / pull / pull-slice，**并且** ≥2 条评论说 over the top / out-to-in，没有人明确反对 |
| `in_to_out` | 自述 draw / hook / push / push-draw，**并且** ≥2 条评论说从内侧下 / stuck / in-to-out |
| `not_ott` | 评论明确说路径没问题或不是 OTT，自述球路不是 slice/pull |
| `exclude` | 自述和评论对不上、评论吵架、机位不是 DTL、看不清 |

置信度 `confidence`：`high` = 自述 + ≥3 条一致评论（或有教练/雷达数据）；`medium` = 自述 + 2 条；`low` = 其他但还想留着。

`label_source`：`reddit_consensus` / `coach` / `launch_monitor`。

## 3. 填表

复制 `clips_template.csv` 到本地（例如 `~/coachme-validation/clips.csv`），删掉两行示例。

| 列 | 写什么 |
| --- | --- |
| clip_id | 自己起的短名，也是本地视频文件名（`<clip_id>.mp4`） |
| source_url | 帖子链接 |
| start_s, end_s | 挥杆在原视频里的起止秒数 |
| camera_angle | `dtl` / `face_on` / `other`（只有 `dtl` 参与计算） |
| handedness | `R` / `L` |
| fps, slow_mo | 帧率；是不是慢动作（0/1） |
| club | driver / 7i 等 |
| self_reported_flight | slice / pull / pull-slice / fade / straight / draw / hook / push / push-draw / unknown |
| community_verdict | ott / in_to_out / neutral / mixed / none |
| n_agreeing_comments | 同意这个判断的评论数 |
| ground_truth, confidence, label_source | 见上 |
| labeler, notes | 谁标的；备注 |
| local_file | 本地文件名，空着就按 clip_id 找 |
| coachme_* | 脚本填，别手填 |

## 4. 跑

本地（Mac 或 Windows，装好 `tools/setup-windows.ps1` 那套依赖和姿态模型）：

```bash
# 剪出挥杆段（本地，按 start_s/end_s），文件名 = clip_id
ffmpeg -ss 3.0 -to 6.5 -i 原视频.mp4 -an ~/coachme-validation/videos/example_ott_01.mp4

python tools/validation/eval_amateur.py \
    --sheet ~/coachme-validation/clips.csv \
    --videos ~/coachme-validation/videos \
    --out ~/coachme-validation/run1
```

输出（都在 `--out`）：`clips_filled.csv`（填了 coachme_* 的表）、`report.md`、`landmarks/`（关键点缓存，第二次跑只要几秒）。
人在画面里太小时（整帧找不到人、认不出阶段），脚本会按画面里运动最大的区域找到人、放大后再判，`coachme_reason` 里注明「自动放大人物后判定（App 没有这一步）」；App 对这种片子是让重拍。只想看 App 原样的结果加 `--no-zoom`。

只想重算指标：`--metrics-only --sheet run1/clips_filled.csv`。`--min-confidence high` 只算高置信度。

## 5. 指标怎么算

- 正例 = 真值 `ott`；判阳性 = `外下过度`。`not_ott` 和 `in_to_out` 都是负例。
- 敏感度、特异度先在「给出判定」的杆里算，再给一版把「无法判断」算漏报 / 算没误报的。
- 每个比例带 Wilson 95% 置信区间。30 杆时区间会很宽（例如 12/15 = 80%，区间 55%–93%），结论要按区间说。
- offset AUC：不管阈值，只看外下真值的 offset 是否排在负例前面。AUC 高但敏感度低 = 阈值（职业范围）对业余太松，是改阈值的证据；改阈值要先问仓库所有者。

合成数据测试：`python tools/validation/test_eval_amateur.py`
