# 拆分配送区后，哪些订单要重新分配？

旧配送区 7 覆盖一个 8 × 6 的街区，内部有一处无法配送的院落。现在沿 x=4 把它拆成 11 和 12 两个区。希望先知道哪些订单受影响，确认后再更新，下一次打开文件还能恢复相同的区域和版本。

## 直接试用

在源码根目录安装好 MoonBit 和 Node.js 后运行下列命令。输入是[一份完整的请求](../testdata/service-change.json)。输出文件须与输入不同。

```sh
node scripts/query_geojson.mjs testdata/service-change.json work/areas.json
python scripts/check_service_change.py
```

第二条命令需要 Python 3.10+，还会在另一次进程中重新打开快照、尝试过期恢复和冲突合并。所有坐标在同一个局部平面中，长度按输入坐标单位计算。这里的数字仅用于演示，不能把经纬度差值直接当成公里。

| 结果位置 | 发生的事 | 可以核对的值 |
|---|---|---|
| `results[0]` | 保存原始快照 | 版本 1，区域 7 |
| `results[1..2]` | 先预览后重查 | 样本 0、2、3 变化，院落和远处的点无变化。共享边上的点此时仍命中 7 |
| `results[3]` | 原子删除旧区并插入两个新区 | 3 项编辑一起生效，版本只升至 2 |
| `results[4]` | 按优先级把四个订单分配给区域 | 共享边分给 12。11 区合计 4，12 区合计 11，院落内的 5 未分配 |
| `results[5]` | 从院落内找最近的两个区 | 到 11 的距离是 0.5，到 12 的距离是 1.5 |
| `results[6]` | 路线从 (-1,3) 走到 (9,3) | 在 11 内的参数段为 0.1–0.3 和 0.4–0.5，12 内为 0.5–0.9 |
| `results[7..9]` | 查询相交对、导出 WKB、保存新快照 | 11 和 12 共享边，输出两个十六进制 WKB 记录和版本 2 的快照 |

## 从另一个 MoonBit 项目使用

在消费端的 `moon.pkg` 中为测试导入这些包。把下一个代码块保存为 `service_test.mbt`，运行 `moon test --target js`。从注册表安装前须先确认对应版本已经上架。随项目提供的 `python scripts/check_consumer.py` 使用隔离本地工作区执行此例，无需发布。

```moonbit
import {
  "ZYK-ai-nb/moon-geo" @geo,
  "ZYK-ai-nb/moon-geo/interchange" @io,
  "ZYK-ai-nb/moon-geo/geojson" @gj,
  "ZYK-ai-nb/moon-geo/spatialjoin" @join,
} for "test"
```

```mbt
test "weighted delivery after saving and reopening an area" {
  let layer = @geo.RegionIndex::new()
  let shape = @io.parse_wkt("POLYGON ((0 0,4 0,4 6,0 6,0 0))").as_region()
  layer.insert(11, shape)
  let stored = @gj.snapshot_json(layer.snapshot()).stringify()
  let reopened = @gj.read_snapshot(stored).build_index()
  let result = @join.allocate(reopened, [
    { id: 101, point: @geo.Point::new(1.0, 3.0), weight: 4.0 },
    { id: 102, point: @geo.Point::new(7.0, 3.0), weight: 5.0 },
  ])
  assert_eq(result.totals[0].weight, 4.0)
  assert_eq(result.rows[1].assigned, [])
  assert_eq(result.unassigned_weight, 5.0)
  assert_eq(reopened.revision(), 1)
}
```

## 工作流字段

顶层使用 `regions` 或 `snapshot` 之一，并传入 `operations`。从 `regions` 新建时，初始版本等于成功载入的 Feature 数量。从 `snapshot` 载入时，版本和环的顶点顺序取自快照。只有同一索引历史中的版本号才可比较，两个不同文件的同一版本号不能证明内容相同。

以下均为操作对象中的字段，均需 `op`。问号标记可选项。请求和操作对多余字段报错。每次写入前要检查上次操作的结果，整个请求并不自动回滚。

| op | 其余字段 | 返回或约束 |
|---|---|---|
| query | point, include_boundary? | 点归属和各候选的判定证据 |
| insert、replace | regions 或 encoded 二选一 | 前者仅一个区域 Feature。后者只含数字 id 和 wkt 或 wkb 之一，wkb 是十六进制字符串 |
| remove | id | 单独删除不存在的 ID 返回 changed=false |
| batch | expected_revision, changes | 仅接受 insert、replace、remove。缺失目标或冲突使整批失败 |
| preview | expected_revision, changes, points, include_boundary? | 在副本执行同样批次，返回 projected_revision、变化 ID 和按输入下标标识的受影响点。即使净变化为空，接受的 batch 仍增加版本 |
| checkpoint | 无 | 返回 snapshot，可作为后续请求的顶层输入。只含身份、几何及逻辑版本 |
| compare | snapshot, points, include_boundary? | 对照所给快照和当前状态。边界证据改变也可产生记录 |
| restore | expected_revision, snapshot | 用目标内容替换当前内容，版本保持单调。内容相同则不写入 |
| merge | expected_revision, base, incoming | 从共同基线提取来稿的净变化。保留本地不相关修改，冲突时给出 conflicts，不自动做多边形并集 |
| export | format, ids? | geojson、wkt 或 wkb。可指定编号子集，按编号排序，缺失或重复目标报错 |
| nearest | point, k, max_distance? | k 为正整数，返回区域、距离、位置及边界证据 |
| within_radius | point, radius | 包括恰在距离上限的区域 |
| query_box | bbox | 顺序为西、南、东、北，允许退化为点或线 |
| query_shape | regions 或 encoded | 与给定的单个区域做闭集相交判断 |
| query_segment、query_path | points | 前者恰好两个点，后者至少两个点，边界接触计入 |
| trace_path | points | 按路径段给出内部、沿边或孤立接触的参数区间 |
| corridor | points, radius | 路线到填充区域的最近距离不超过半径 |
| intersections | other? | 省略时在同层计算不重复的区域对。给出另一份区域 FeatureCollection 时计算跨层相交，允许两层出现相同 ID |
| join | points, assignment?, priority?, weight_property?, include_boundary? | 此处 points 是 Point FeatureCollection，其余操作的 points 为二维坐标数组 |

### 多重命中时的分配

每个采样点都有唯一 Int32 ID。输出保持输入点顺序，将结果写在 Feature 的 `moon_geo` 扩展成员。已有同名成员时拒绝覆盖。点的 `properties` 保留，区域的业务属性不存入空间索引。权重默认 1，也可指定属性名，必须是非负有限 Double。非零值下溢到零会报错。汇总使用补偿求和，发生溢出时整项拒绝。

- `all` 为默认策略。一个点同时分给所有命中区，各区合计之和可能超过输入总量。
- `unique` 只分给唯一命中区，多重命中列为 ambiguous。
- `priority` 按显式 ID 数组的先后顺序解决多重命中。未列出的唯一命中仍可分配。多个命中都不在名单中时保留歧义。名单不能为空，不能含重复或不存在的区域。

`hits` 是边界策略下的实际命中，`assigned` 是分配结果，`boundary_ids` 保留所有触边证据。无人命中和无法消歧的点都计入未分配重量。输出的遍历工作量计数以十进制字符串保存。命令行直接写入 MoonBit 输出的 JSON 文本，避免 JavaScript 重写超过安全整数范围的订单属性。下游解析这些订单属性时仍需选用保真数字解析方式。

### 数据边界与恢复责任

区域文件、WKT/WKB 文件操作和快照统一遵守局部二维经纬度范围。标准格式读写的坐标系转换由调用者负责。导出 GeoJSON 默认调整外环和洞的方向，可能改变边编号。需要复现边编号时使用 checkpoint。恢复前请确认快照来自可信来源，语法和拓扑检查不能证明文件来源真实。没有在线数据库锁、文件间并发控制或自动落盘。跨进程使用时请显式保存 snapshot 对象，并保留应用所需的原始业务属性。

更多细节见[路径与距离](spatial-queries.md)、[历史与合并](revisions.md)、[空间数据交换](interchange.md)和[原始编号反例](december-maintenance.md)。
