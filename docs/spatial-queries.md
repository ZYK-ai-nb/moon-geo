# 动态区域的距离、相交与路径查询

服务区可能有内院，多个园区也可能共享一个区域编号。包围盒筛选会把院内位置和园区之间的空隙都列为候选。以下查询继续使用同一个 `RegionIndex`，每次读取当前索引的版本和几何。合法编辑立即生效，失败的批次不改变查询结果。

## 从一次穿过内院的路线开始

在下游包的 `moon.pkg` 里加入 `import { "ZYK-ai-nb/moon-geo" @geo } for "test"`，把下面的代码保存为 `route_test.mbt`，运行 `moon test --target js`。

```mbt
test "crossing a courtyard" {
  let region = @geo.Polygon::new([
    @geo.Point::new(0.0, 0.0), @geo.Point::new(10.0, 0.0),
    @geo.Point::new(10.0, 10.0), @geo.Point::new(0.0, 10.0),
  ], holes=[[
    @geo.Point::new(2.0, 2.0), @geo.Point::new(8.0, 2.0),
    @geo.Point::new(8.0, 8.0), @geo.Point::new(2.0, 8.0),
  ]])
  let layer = @geo.RegionIndex::new()
  layer.insert_polygon(10, region)
  let center = @geo.Point::new(5.0, 5.0)
  assert_eq(layer.query_point(center).hits, [])
  assert_eq(layer.nearest(center, 1).hits[0].distance, 3.0)
  let path = [@geo.Point::new(-3.0, 5.0), @geo.Point::new(13.0, 5.0)]
  assert_eq(layer.query_path(path).hits, [10])
  let trace = layer.trace_path(path)
  assert_eq(trace.spans.length(), 2)
  assert_eq(trace.spans[0].start_fraction, 3.0 / 16.0)
  assert_eq(trace.spans[0].end_fraction, 5.0 / 16.0)
  assert_eq(trace.spans[1].start_fraction, 11.0 / 16.0)
  assert_eq(trace.spans[1].end_fraction, 13.0 / 16.0)
  assert_true(layer.remove(10))
  assert_eq(layer.trace_path(path).spans.length(), 0)
}
```

路线长 16 个坐标单位，在横坐标 0 到 2 和 8 到 10 的两段落入服务区。服务区总穿行长度是 4。多条区域记录可能重叠，各记录的长度直接相加会重复计数。

## 接口选择

| 业务问题 | 根包接口 | 返回口径 |
|---|---|---|
| 离某点最近的 k 个服务区 | `nearest(point, k, max_distance=radius)` | 半径可省略。距离升序，再按有符号编号升序，最多 k 项 |
| 半径内的全部区域 | `within_radius(point, radius)` | 包含恰好位于半径上的区域。半径零只计内部与边界 |
| 视口或选框触及哪些区域 | `query_box(bounds)` | 闭矩形。宽或高为零时按线段处理，两者均为零按点处理 |
| 线段或折线经过哪些区域 | `query_segment(segment)`、`query_path(points)` | 每个编号只报告一次，按编号排序 |
| 在一条路线上何处进入或离开 | `trace_path(points)` | 按路径顺序报告全部穿行区间、沿边区间和孤立接触 |
| 一条路线附近有哪些区域 | `query_corridor(points, radius)` | 含端点圆帽，取每个编号的最小距离和相应路段 |
| 一个面触及哪些区域 | `query_shape(multi)` | 支持双方含孔洞和多分量。空查询面返回空结果 |
| 图层连接和同层相交对 | `join_regions(other)`、`intersecting_pairs()` | 双层保留不同图层间相同编号。同层专用接口每对只报一次，左编号小于右编号 |

`nearest` 要求 k 大于零，所有距离限制必须有限且非负。路径至少含两个点，允许相邻点相同。参数错误抛出 `InvalidSpatialQuery`。距离和半径一律使用平面坐标单位。对经纬度直接调用将得到角度坐标上的欧氏距离，米制任务请先在应用层投影。

## 如何读结果

- `nearest` 返回的每项包含编号、距离、点位置、分量和边界证据。填充内部距离为 0，没有边界证据。边界距离为 0，提供所在边。外部返回最近边，孔洞内的点可匹配到内环。多个分量或多条边等距时按输入的分量、环、边次序选取。仅检查矩形可直接使用 `RTree::nearest_boxes`。
- 闭集相交含孤立接触和共边。相交对不能直接用作正面积重叠结论。查询形状和已存形状的边界不相交时，双向检查外环顶点，排除落在对方孔洞内的情况。
- `contacts` 与 `hits` 一一对应。`part` 是查询路径段或查询面分量，`component` 是已存分量，从 0 起算。优先选首个相交的查询部分，再选首个相交的已存分量。边界证据引用已存几何，环 0 表示外环，1 及以上表示孔洞。
- `kind.label()` 描述一个具体证据。`Crossing` 表示边内部相穿，`SharedEdge` 表示共线区间，`Touching` 表示点接触证据，`QueryVertexInside` 和 `RegionVertexInside` 表示相应顶点落在对方内部，`InteriorPassage` 表示线段经顶点进入内部却没有边内部相穿。单条证据无法概括整条折线的所有关系。
- `nodes_visited`、`entries_tested` 统计遍历工作。路径各段重复访问同一节点会重复计数。`candidates` 是进入几何复核的不同区域数。双树连接的计数单位是节点对和记录对。

## 路径区间的边界语义

对第 i 段取 `P(t) = points[i] + t × (points[i+1] − points[i])`，其中 t 在 0 到 1 之间。每项 `PathSpan` 的 `part` 指向 i。非孤立项的 `location` 描述开区间内部，端点的 `start_boundary`、`end_boundary` 分别给出边界证据。沿边走时内部位置为 `OnBoundary`。端点接触和切点若不邻接任何命中区间，单独记为 `isolated=true`。一段完全静止的路线若在区域内或边界上，占用整个参数范围。相邻路段各自独立，公共顶点可能在两段都有证据。

实现把每段和相关多边形的 Double 输入对齐为同一二进制单位的整数，用行列式分数求相交参数。共线边裁剪到当前线段后保留两个端点。分数通过交叉乘积排序和去重，每对相邻分数之间取严格位于其间的中介分数，按奇偶规则判定位置。最终输出参数转换为 Double，极近的不同参数可能显示相等。应使用 `isolated` 判断孤立接触，不能仅比较输出数字。每个区域独立报告，区间按路段、精确起点参数、编号和分量排列。

## 复杂度和验证

最近邻使用节点与叶条目的最小堆，按矩形到点的最大轴向间隔作为距离下界。已接受的 k 个结果用最大堆维护，只有下界严格超过阈值才剪枝，保留等距小编号获选机会。最坏情况下仍需查看全部条目。走廊按两个矩形的轴向间隔剪枝，然后对实际线段与区域边求距离。图层连接同步遍历两棵树，同层相交对仅遍历兄弟节点矩阵的一半。

逐段裁剪在单个候选分量上有 E 条边和 C 个不同切点时，需要 O(E + C log C + E × C) 次几何或整数操作，整数位数会影响成本。普通相交查询只在需要区别穿顶点与相切时使用区间复核。没有持续时间、速度或全局路径长度的假设。

仓库中的 `spatial_contract_wbtest.mbt` 覆盖 160 步动态线性对照、孔洞距离、异高树连接、同层去重、退化矩形、圆帽、相切、反向穿行和输出时间挤在同一 Double 的极端情况。
