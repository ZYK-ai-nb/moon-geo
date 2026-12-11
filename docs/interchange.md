# 从空间数据库导入区域

`ZYK-ai-nb/moon-geo/interchange` 把 WKT 文本和 WKB 字节解码成 MoonGeo 的二维几何对象。适用于从空间数据库导出面、在本地构建区域索引、查询归属并把几何写回文件的任务。模块只依赖 MoonBit 标准库及本工程根包。它不连接数据库，也不做坐标投影。

## 一次原子导入

以下示例写入消费者的 `regions_test.mbt`，在 `moon.pkg` 中为测试导入两个包。业务源码中使用时去掉 `for "test"`。

```moonbit
import {
  "ZYK-ai-nb/moon-geo" @geo,
  "ZYK-ai-nb/moon-geo/interchange" @io,
} for "test"
```

数据库可将整数主键和 `ST_AsText(geom)` 导出为无表头的两列文本，列间用一个制表符分隔。下面把服务区的内院排除在外。整表成功后索引版本为 1。

```moonbit
test "import a service area and keep its courtyard outside" {
  let data = "7\tPOLYGON ((0 0,8 0,8 8,0 8,0 0),(2 2,2 6,6 6,6 2,2 2))\n"
  let rows = @io.parse_region_rows(data, format=@io.Wkt)
  let index = rows.build_index()
  assert_eq(index.query_point(@geo.Point::new(1.0, 1.0)).hits, [7])
  assert_eq(index.query_point(@geo.Point::new(4.0, 4.0)).hits, [])
  let wire = rows.encode(format=@io.HexWkb)
  let decoded = @io.parse_region_rows(wire, format=@io.HexWkb)
  assert_eq(decoded.apply(index, mode=@io.ReplaceOnly, expected_revision=1), 2)
}
```

- 字段格式为十进制 Int32、制表符、单行 WKT 或无前缀十六进制标准 WKB。允许负号和前导零，`01` 与 `1` 冲突。拒绝浮点、指数、空字段、额外列、空行和残缺末行。接受 LF、CRLF，最后一个换行符可省略。
- 表中只能使用非空 Polygon 或 MultiPolygon。表最多 16,384 行，共计 16,777,216 个 UTF-16 码元。每个几何还要单独满足下方限制。
- `InsertOnly` 遇到已有 ID 失败，`ReplaceOnly` 遇到不存在的 ID 失败。版本过期返回 `StaleRevision`。冲突返回 `RejectedRow` 并携带从 1 起算的行号和目标 ID。任何一行失败都不改变索引。调用方可把 `rows.changes(mode=...)` 与删除操作合并成一次 `apply_batch`。
- 导入前请确认同一表使用相同的坐标系。标准 WKB 本身不携带 SRID。需要保留 SRID 时请使用下面的扩展接口。严格保持坐标位值的任务优先使用 WKB，避免上游文本输出的精度限制。

## 标准格式与带 SRID 的扩展格式

| 任务 | 入口 | 约束 |
|---|---|---|
| WKT、WKB、十六进制 WKB | `parse_wkt`、`parse_wkb`、`parse_hex_wkb`，以及对应的 `to_*` | 单个完整几何，拒绝多余文本、尾部字节、维度标志和 SRID |
| 经纬度 WKT | `parse_lonlat_wkt` | 逐个检查经度在 [−180, 180]、纬度在 [−90, 90] 内。数值舍入到端点时，按原始十进制文本复核 |
| EWKT、EWKB、十六进制 EWKB | `parse_ewkt`、`parse_ewkb`、`parse_hex_ewkb`，以及对应的 `to_*` | 要求根对象明确携带非负 Int32 SRID。二进制子项继承父值，也可重复相同值，冲突则拒绝 |
| 提取几何 | `as_point`、`as_line`、`as_polygon`、`as_region`、`members` | 保留分量顺序。提取区域时拒绝混合集合、空面和含空分量的多面 |
| 创建几何 | `from_point`、`from_line`、`from_polygon`、`from_region`、`collection`、`empty` | 数组接口复制数据，组装同类集合时验证成员类型和多面拓扑 |

```moonbit
test "preserve SRID across binary exchange" {
  let value = @io.parse_ewkt("SRID=4326;POINT (1 -2.5)")
  let bytes = @io.to_ewkb(value, big_endian=true)
  let restored = @io.parse_ewkb(bytes)
  let point = restored.geometry(expected_srid=4326).as_point()
  assert_eq(point, @geo.Point::new(1.0, -2.5))
}
```

`expected_srid` 应取自目标数据集的配置。模块只核对标识，不验证 EPSG 注册信息，也不转换地理坐标。所有几何仍按平面处理。带 SRID 的扩展可从 [PostGIS EWKB](https://postgis.net/docs/ST_AsEWKB.html) 及 [EWKT](https://postgis.net/docs/ST_GeomFromEWKT.html) 了解。

## 兼容边界和验证

普通 `parse_wkt` 与表格导入保留平面坐标范围。文件工作流的 `encoded.wkt` 采用 `parse_lonlat_wkt`，随后还会检查区域的经度跨度。比如 `POINT (+180.00000000000000001 0)` 在地理入口会被拒绝。所有 WKT 入口都拒绝非零坐标下溢到零，避免把未闭合的环变成闭合的环。`-0.00e-400` 是合法零值，`5e-324` 仍能表示为非零 Double。

遵循 [GEOS WKT](https://libgeos.org/specifications/wkt/) 和 [标准 WKB](https://libgeos.org/specifications/wkb/) 的二维子集。支持 Point、LineString、Polygon、MultiPoint、MultiLineString、MultiPolygon、GeometryCollection 和各自的 EMPTY。MultiPoint 允许平铺或成对括号写法。每个 WKB 子对象独立处理字节序，输出统一为小端或 `big_endian=true` 的大端。空点按两个 NaN 表示，其他位置不允许 NaN。拒绝三维、M、曲线、隐式闭环、非法洞和相交或接触的多面分量。对接触分量的限制比部分数据库更严格。

单个几何限制为 32 层（根为第一层）、16,384 个对象、200,000 个位置，其中面累计最多 8,192 个位置，包含闭环点。多边形验证包含二次复杂度的边对检测。输入 WKB 最多 4 MiB，WKT 最多 16,777,216 个 UTF-16 码元，每个数值最多 256 个字符。坐标由 Double 保存，绝对值不超过 1e100。当前接口一次读取完整输入。

运行 `moon test interchange --target js --deny-warn` 复验末尾截断、大小端、跨坐标系拒绝、重复 ID 及失败回滚。额外安装开发依赖 Shapely 2.2.0 后运行 `python scripts/check_interchange.py`。独立 JS 消费者使用 14 个自建几何，比对两种字节序、标准和扩展两种编码共 56 组。GEOS 验证输出字节与回读后的几何。该有限样本不证明所有数据库方言兼容。
