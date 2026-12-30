# MoonGeo

面向地图编辑与区域归属查询的纯 MoonBit 库。重点是可靠的拓扑判定、真正可修改的 R-tree，以及可复核的边界诊断。Apache-2.0，仅使用 `moonbitlang/core`；运行时无需 Python、C 几何库、FFI 或网络服务。

**0.4.1** 修复从源码或下载包严格构建 CLI 时 RC3 对全私有字段的 W0102。`Session::open` 和 `Session::execute` 的签名、版本及回滚规则不变。

**0.4.0** 增加 `workflow.Session`。同一图层可跨多次调用保留索引与版本。[离线工作台及会话示例](docs/atlas.md)包含预览、提交、撤销、快照恢复和结果下载。另见[连续错误输入复验](docs/stateful.md)、[索引与直接扫描](docs/benchmarks.md)、[配送区对照](docs/delivery-comparison.md)。

**0.3.0** 修复非整数编号可能误删或替换区域的问题，新增带版本检查的原子批量编辑。使用 0.2.x 的文件接口时，请升级后再处理外部编辑请求。已受影响的数据需从可信快照或原始请求恢复，升级无法还原此前误删的记录。详见[维护说明](docs/december-maintenance.md)和[验收复现](docs/验收说明.md)。

在源码根目录运行 `node scripts/query_geojson.mjs testdata/id-regression.json`。本例预期退出码为 1。编号 `1.0000000000000001` 遭拒，首尾查询都命中 `[1]`，版本保持 1。请保留原始 JSON 文本，避免宿主提前舍入编号。适用范围见[同任务实测](docs/package-comparison.md)。

## 文件编辑的兼容性

请求顶层接受 `operations`，同时提供 `regions` 和 `snapshot` 中的一项。插入或替换以唯一 Feature 或 encoded 记录的 `id` 为准，不能再传操作级 `id`。在 batch、preview、restore 和 merge 中传 `expected_revision`。额外的工作流字段会报错。区域索引只存编号和几何，应用自行保留业务属性。

在源码目录运行 `node scripts/query_geojson.mjs testdata/service-change.json work/areas.json` 可复现一次带孔配送区拆分。[完整流程](docs/service-changes.md)包含预览、加权点归属、路径、快照和重载。另见[空间查询](docs/spatial-queries.md)、[历史与合并](docs/revisions.md)及[几何格式交换](docs/interchange.md)。

调用 `workflow.run` 后先检查顶层 `ok`，再逐项检查 `results[i].ok`、`changed`、`revision` 和顶层 `invariant_errors`。顶层成功只表示请求处理完毕。输入文件和输出文件须不同，命令行遇到任何被拒操作将返回退出码 1。

## 本地运行

在工程根目录运行：

```sh
moon version --all
moon check --target all --deny-warn
moon test --target wasm --deny-warn
moon test --target wasm-gc --deny-warn
moon test --target js --deny-warn
moon run cmd/main --target js
```

Windows 可用 `powershell -ExecutionPolicy Bypass -File scripts/check.ps1` 复现核心本地检查，新增文件工作流和对照命令见实施方案；日志写入 `work/validation/`。Native 运行另需本机 C 编译工具链，安装好后可加 `-IncludeNative`。验收固定 MoonBit `1.0.0-rc3+59b6157b9`，CI 对 Wasm、Wasm-GC、JS 和 Native 分别执行 Debug、Release 严格检查、构建和测试。

下面的四个基本示例可使用 [Mooncakes 0.4.1](https://mooncakes.io/docs/ZYK-ai-nb/moon-geo)。

```sh
moon add ZYK-ai-nb/moon-geo@0.4.1
```

在消费者的 `moon.pkg` 中使用 `import { "ZYK-ai-nb/moon-geo" @geo }`。导入、工作流、格式交换和点分配分别位于子包 `geojson`、`workflow`、`interchange` 和 `spatialjoin`。`Session` 从 0.4.0 起可用。可用 `python scripts/check_registry_consumer.py --version 0.4.1` 验证下载包。

下面四个片段均为测试块。复制到只有测试的包时，导入应放在 `import { "ZYK-ai-nb/moon-geo" @geo } for "test"` 中。运行 `python scripts/check_consumer.py` 可在独立工作区编译并执行这四个片段，无需发布或登录。

## 示例 1：普通叉积丢失的方向符号

```mbt nocheck
///|
test {
  let a = @geo.Point::new(134217728.0, 134217729.0)
  let b = @geo.Point::new(134217729.0, 134217730.0)
  let c = @geo.Point::new(0.0, 0.0)
  let result = @geo.orientation_report(a, b, c)
  assert_eq(result.orientation, @geo.CW)
  assert_eq(result.arithmetic, @geo.ExactDyadic)
}
```

同样坐标在原点展开的普通 Double 叉积为 0，而精确行列式为 -1。浮点筛选不能确定符号时，库解码输入的 IEEE-754 二进制值，并用标准库 BigInt 求准确符号。可执行版本：

```sh
moon run examples/predicates --target js
```

## 示例 2：区域内、边界、区域外

```mbt nocheck
///|
test {
  let polygon = @geo.Polygon::new([
    @geo.Point::new(0.0, 0.0),
    @geo.Point::new(1.0, 0.0),
    @geo.Point::new(1.0, 1.0),
    @geo.Point::new(0.0, 1.0),
  ])
  assert_eq(polygon.locate(@geo.Point::new(0.5, 0.5)).location, @geo.Inside)
  let boundary = polygon.locate(@geo.Point::new(1.0, 0.5))
  assert_eq(boundary.location, @geo.OnBoundary)
  guard boundary.boundary is Some(witness) else { fail("missing boundary") }
  assert_eq(witness.ring, 0)
  assert_eq(witness.edge, 1)
}
```

`RegionIndex::query_point` 先查询 R-tree，再判定真实区域。包围盒候选可因孔洞或凹形而被排除；`decisions` 保留这些排除结果。`include_boundary=false` 只改变命中列表，边界诊断仍然保留。凹形区域演示：

```sh
moon run examples/regions --target js
```

### 真实工作流的可运行示例

假设服务区是平面方形，其中一块区域暂不提供服务：查询落在排除区的点时，包围盒会给出候选，实际区域判断会将其排除；排除区边界也按业务策略排除，但保留边界编号供检查。移除排除区并更新索引后，同一点变为内部命中；删除整个服务区后不再返回候选。该场景为自建示例，不代表真实用户案例，坐标也不是经纬度。

```sh
moon run examples/service_area --target js
```

程序包含断言，逐步检查候选、命中、边界、更新后的版本号和删除后的索引状态；持续集成也运行此示例。

## 示例 3：动态 R-tree

```mbt nocheck
///|
test {
  let tree = @geo.RTree::new(capacity=4)
  tree.insert(101, @geo.BBox::new(0.0, 0.0, 2.0, 2.0))
  tree.insert(102, @geo.BBox::new(10.0, 10.0, 12.0, 12.0))
  let found = tree.query(@geo.BBox::new(1.0, 1.0, 3.0, 3.0))
  assert_eq(found.entries.map(fn(e) { e.id }), [101])
  assert_true(tree.remove(101))
  assert_eq(tree.validate(), [])
}
```

Guttman 二次分裂、删除下溢后的条目重插、根节点收缩均已实现；结果按 ID 排序。演示会触发实际分裂和删除收缩：

```sh
moon run examples/dynamic_index --target js
```

## 示例 4　一起提交区域变更

第一次尝试删除区域 7 和不存在的区域 99，整批失败，7 仍可查询。第二次把区域 7 交给新编号 8，整批只增加一个版本。

```mbt nocheck
///|
test "replace a region identifier without losing the original on conflict" {
  let index = @geo.RegionIndex::new()
  let polygon = @geo.Polygon::new([
    @geo.Point::new(0.0, 0.0),
    @geo.Point::new(2.0, 0.0),
    @geo.Point::new(2.0, 2.0),
    @geo.Point::new(0.0, 2.0),
  ])
  let shape = @geo.MultiPolygon::from_polygon(polygon)
  let point = @geo.Point::new(1.0, 1.0)
  index.insert(7, shape)
  let failed = try {
    ignore(
      index.apply_batch([@geo.Remove(7), @geo.Remove(99)], expected_revision=1),
    )
    false
  } catch {
    @geo.ChangeRejected(1, _) => true
    _ => false
  }
  assert_true(failed)
  assert_eq(index.query_point(point).hits, [7])
  let version = index.apply_batch(
    [@geo.Remove(7), @geo.Insert(8, shape)],
    expected_revision=1,
  )
  assert_eq(version, 2)
  assert_eq(index.query_point(point).hits, [8])
}
```

文件入口也支持 `batch`。运行 `node scripts/query_geojson.mjs testdata/atomic-edits.json` 可复现一次服务区拆分。单项 `remove` 和 `replace` 遇到缺失编号仍返回 `changed=false`，批内缺失则整批失败。批次只保护当前内存索引，跨请求需由应用保存索引或重放原始请求。协议、代价和失败定位见[维护说明](docs/december-maintenance.md)。

## 精度与适用边界

- 核心坐标为同一平面、同一单位的 Double；绝对值不超过 `1.0e100`，NaN/Infinity 被拒绝。需要米制测量时，调用者应先选择合适投影。GeoJSON 子包直接使用局部二维经纬坐标的直线段作平面拓扑判断，不内置投影、球面面积或米制地理距离。
- **方向与拓扑判定**针对已输入的二进制坐标求可靠符号；测量误差、GPS 定位误差不在该保证内。
- **面积、质心、距离**是浮点近似测量，不保证精确。极小面积可能下溢，质心不可计算时返回 `None`，不会伪造一个质心。
- Polygon 要求简单外环和严格位于内部的互不相交孔洞；非法环被拒绝。普通自交环只可交给 `signed_area` 求代数面积，不能作为有效区域入索引。
- Polygon 输入与返回的环数组均防御性复制。MultiPolygon 的实区域分量须分离；孔洞中的独立岛可作为另一分量。
- 当前范围不含 KD-tree、geohash、多边形布尔、Delaunay 和 Voronoi。最近区域查询使用 R-tree。

## 验证与来源

主分支测试包括手算案例、四类带种子的 QuickCheck 属性、180 组独立 Python Fraction 方向符号、与 Shapely/GEOS 对照的 503 对线段及 507 个多边形定位点、500 个矩形的 200 次范围查询、1,000 次混合索引操作，以及孔洞、边界和区域更新场景。GEOS 对照限于三个多边形和小整数坐标，不能证明极端浮点或全部行为正确。生成器只用于开发：

```sh
python scripts/generate_oracle.py --check
```

如需重新核对 GEOS 对照数据，在独立开发环境安装 `shapely==2.2.0` 后运行 `python scripts/generate_geos_oracle.py --check`；CI 会安装该开发依赖并执行核对，库运行不需要 Shapely、GEOS 或 Python。

详细算法、复杂度、语义和限制见 [semantics](docs/semantics.md)。已有 MoonBit 几何和索引项目见 [related work](docs/related-work.md)；本项目不宣称生态首个或全球唯一。参考了 Shewchuk 的可靠谓词思路、Guttman 的 R-tree 算法和经典几何算法，未复制其他 MoonBit 项目源码，详见 [provenance](docs/provenance.md)。
