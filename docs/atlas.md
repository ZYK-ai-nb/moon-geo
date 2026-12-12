# 离线区域工作台

一张区域图更新后，哪些点会失去服务，哪些点会被重复分配？工作台把图层留在同一个 MoonBit 会话中。先看修改影响，再决定是否提交。每次提交后，点清单重新计算，地图与导出结果使用同一版本。

![南非居民点归属工作台](atlas.png)

## 打开和复现

在仓库根目录运行 `python scripts/build_atlas.py`，使用 Python 3.10+ 和 MoonBit 工具链。双击 `work/atlas/MoonGeo.html` 即可离线打开。也可从 [GitHub Actions](https://github.com/ZYK-ai-nb/moon-geo/actions/workflows/ci.yml) 最近一次成功运行下载 `moon-geo-atlas`，解压后打开其中的 HTML。构建文件包含示例数据、编译后的 MoonBit 代码和许可文本。直接打开源码模板 `atlas/index.html` 无法运行。

1. **居民点归属**。初始 9 个区域、72 个点，71 个点唯一命中。点“定位未分配点”可查看 Mossel Bay。点击地图查看候选数、命中区域和边界状态。拖动平移，滚轮或加减按钮缩放。
2. **暂停服务模拟**。点“预览两省暂停服务”。西开普和东开普共 26 个点将失去分配。预览中的图层仍是版本 9，导出也保留这两个区域。取消后数据保持原样。确认提交后，版本 10 只剩 45 个点已分配。撤销后恢复 71 个，版本递增到 11。编辑只发生在内存中。
3. **共享边订单**。切换到配送区图层，预览拆分，提交后订单 103 同时命中 11 和 12。内置订单优先交给编号较大的区域。关闭“计入边界”，共享边订单变成未分配，内院中的订单始终未分配。点“分配结果”下载逐点结果和按区汇总。数值属性 `9007199254740993` 保留原值。
4. **复验非法编号删除**。两个临时索引读取[同一个输入](../testdata/id-regression.json)，分别尝试删除 `1.0000000000000001` 和 `100e-2`。前者必须拒绝并保留命中，后者精确等于 1，删除后命中为空。两个试验均不写入正在编辑的图层。

## 在自己的数据上编辑

- 导入区域时选择 UTF-8 GeoJSON FeatureCollection 或 MoonGeoSnapshot。区域须有唯一的 Int32 数字编号、闭合的 Polygon 或 MultiPolygon。再单独导入 Point FeatureCollection。各图层须使用相同坐标系，限制见[输入规范](semantics.md)。自行导入的点集按唯一命中分配，多重命中会保留全部命中并留待核对。
- 点“新增”并输入编号，依次点按至少三个顶点。点“预览修改”后可取消或提交。从列表选中区域可以重绘或删除。重绘会以一个新外环替换整个区域，包括旧孔洞和其他分量。复杂几何建议从文件导入。
- “保存快照”只保留已提交的编号、几何与版本。区域名称、点集和业务属性需另行保存。重开快照后可重新导入点集。“分配结果”下载工作流 JSON，`results[0].points` 是带归属信息的 FeatureCollection。重新导入原点集时使用原始文件。
- 撤销只回退最后一次区域修改。刷新页面、切换图层或成功导入新区域会重建会话，请事先保存快照。文件校验失败时旧图层仍可用。浏览器演示每个文件限 2 MiB、3,000 条记录、15,000 对坐标，单个坐标数组最多 3,000 项。复杂环的校验成本可能很高。

## 在 MoonBit 程序中保留图层

在调用者的 `moon.pkg` 测试依赖中导入 `"ZYK-ai-nb/moon-geo/workflow" @wf` 和 `"moonbitlang/core/json"`。以下示例由[独立使用方测试](../scripts/check_consumer.py)从本文提取并运行。

```moonbit
test "rejected edit keeps a live layer queryable" {
  let layer = @wf.Session::open(
    (
      #|{"type":"FeatureCollection","features":[{"type":"Feature","id":1,"properties":null,"geometry":{"type":"Polygon","coordinates":[[[0,0],[2,0],[2,2],[0,2],[0,0]]]}}]}
    ),
  )
  let rejected = @json.parse(layer.execute(
    (
      #|[{"op":"remove","id":1.0000000000000001}]
    ),
  ))
  guard rejected is Object(report) &&
    report.get("results") is Some(Array([Object(bad)])) else {
    fail("missing rejection")
  }
  assert_eq(bad.get("ok"), Some(Json(false)))
  let query = @json.parse(layer.execute(
    (
      #|[{"op":"query","point":[1,1]}]
    ),
  ))
  guard query is Object(next) &&
    next.get("results") is Some(Array([Object(row)])) else {
    fail("missing query")
  }
  assert_eq(row.get("hits"), Some(Json([1])))
  assert_eq(next.get("revision"), Some(Json(1)))
  assert_true(next.get("invariant_errors") is Some(Array([])))
}
```

`Session::open` 接受原始区域或快照文本。打开失败时用 `@wf.error_message(error)` 获取与文件工作流一致的诊断文字。传给 `execute` 的每个操作数组先做完整 JSON 解析，语法错误和重复键会拒绝整次输入。合法数组中，各项按序执行，单项失败不撤销已成功的其他项。要求整体成败时，请把这些编辑放入同一个带 `expected_revision` 的 `batch` 中。依次检查顶层 `ok`、每项 `ok` 和 `invariant_errors`。会话每次返回时做一次完整的索引自检。大量只读查询可合成一个数组，或直接使用 `RegionIndex`。

浏览器在调用 `preview` 后，额外从快照创建临时会话，在其中执行同一批修改和点分配，显示分配变化。只有按下“提交修改”才把同一批操作发送给当前会话。这样可以区分“命中列表变了”和“实际接单者变了”。预览和撤销涉及复制，耗时不等同于[索引微基准](benchmarks.md)。浏览器脚本只处理输入、展示和会话调用，区域判定由 MoonBit 完成。

## 来源和独立校验

[固定版 Natural Earth](https://github.com/nvkelso/natural-earth-vector/tree/ca96624a56bd078437bca8184e78163e5039ad19/geojson) 的 [公有领域数据](https://www.naturalearthdata.com/about/terms-of-use/) 提供 五千万分之一省界和邻国背景、千万分之一居民点。按源数据国家代码 ZAF 筛选，省份按 adm1_code 排序并分配本地编号，点位沿用 ne_id。六个邻国只绘制背景。材料使用平面坐标，显示时横向缩放不改变求值坐标。数据比例尺和采集口径不同，Mossel Bay 在本组几何中未被覆盖。这个结果不能用于判定真实行政归属。暂停服务和配送订单均为模拟。

- `python scripts/prepare_atlas.py --check` 下载固定的三个源文件，核对 SHA-256，再与仓库内的摘录逐项比较。已有缓存时无需联网。去掉 `--check` 可重新生成。
- 开发环境安装 `shapely==2.2.0`，运行 `python scripts/check_atlas_data.py`。程序用 GEOS 全扫描独立计算点覆盖，逐点核对预览、提交、快照重开、旧版本拒绝和恢复，再写出 `work/atlas-data/assigned.geojson`。
- 安装 `playwright==1.60.0` 并运行 `python -m playwright install chromium` 或使用 PATH 中的 `google-chrome`。运行 `python scripts/check_atlas.py` 会重新构建 HTML，在离线 Chromium 的桌面和手机宽度下操作页面，校验实际下载文件、非法输入与跨操作状态。以上开发工具均不随运行库分发。
