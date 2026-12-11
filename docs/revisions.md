# 区域版本、变更审阅与影响分析

地图编辑器准备把服务区 7 从旧址移到新址。编辑前先保存区域内容，拿待审版本查询哪些地址会失去或获得服务。审核期间如果其他编辑者修改了同一服务区，先对照三方几何，再决定如何提交。以下接口均在根包 `ZYK-ai-nb/moon-geo`，导入别名为 `@geo`。

## 预览一次搬迁

把以下片段放进下游测试文件，并在消费者的 `moon.pkg` 中声明 `import { "ZYK-ai-nb/moon-geo" @geo } for "test"`。

```mbt
test "review a service area proposal" {
  let box = fn(x : Double) raise {
    @geo.MultiPolygon::from_polygon(@geo.Polygon::new([
      @geo.Point::new(x, 0.0),
      @geo.Point::new(x + 2.0, 0.0),
      @geo.Point::new(x + 2.0, 2.0),
      @geo.Point::new(x, 2.0),
    ]))
  }
  let index = @geo.RegionIndex::new()
  index.insert(7, box(0.0))
  let original = index.snapshot()
  let proposal = index.preview_batch([@geo.Replace(7, box(10.0))], expected_revision=1)
  let points = [@geo.Point::new(1.0, 1.0), @geo.Point::new(11.0, 1.0)]
  let impact = original.impact(proposal.target(), points)
  assert_eq(impact.changes[0].removed, [7])
  assert_eq(impact.changes[1].added, [7])
  assert_eq(index.query_point(points[0]).hits, [7])
  assert_eq(index.apply_patch(proposal, expected_revision=1), 2)
  assert_eq(index.query_point(points[1]).hits, [7])
  assert_eq(index.apply_patch(proposal.inverse(), expected_revision=2), 3)
  assert_true(index.snapshot().same_content(original))
}
```

## 保存与恢复

- `index.snapshot()` 捕获逻辑版本、按有符号 Int32 升序排列的 ID 和几何。保存内容不含树形、分裂次数和缓存。公开数组均为副本，几何对象沿用只读访问器。
- `RegionSnapshot::new(entries, revision~)` 接收 `Array[(Int32, MultiPolygon)]`。空集合合法，负版本、重复 ID 或单个空区域会被拒绝。一次批量操作可新增多个区域，不能用区域数量推算版本号。
- `snapshot.build_index()` 从快照重建独立索引并保留记录版本，适合重新打开文件。导入的版本来自调用方，不能单独证明两个数据集来自同一分支。
- `index.restore(snapshot, expected_revision~)` 把目标内容作为新编辑恢复。成功且有内容变化时只增长一个版本。失败时不动原索引，恢复到相同内容也要检查当前版本。
- `same_content` 比较 ID、分量顺序、环顺序和每个归一化顶点的 Double 数值。即使覆盖范围不变，换环起点或调整分量顺序也可能改变边界证据，故会记为修改。

## 分支合并与审批

`base.diff(proposed)` 按 ID 产生 `Created`、`Deleted`、`Updated`，完整保留两端快照。可用 `select(ids)` 只批准一部分，重复编号或不属于此补丁的编号会被拒绝。`compose(next)` 仅连接内容匹配的相邻状态。把 `changes()` 直接交给批量接口会失去完整来源校验，审阅后应使用 `apply_patch`。

`apply_patch` 先检查调用方给出的当前版本，再核对来源中所有 ID 和几何，包括未修改区域。版本相同但内容不同会报告 `SourceMismatch(id)`。版本是索引内的写入序号，补丁两端携带的历史编号不会覆盖现场版本。逆补丁也必须传入新的现场版本。

`proposal.rebase(current)` 保留其他人对无关区域的修改。两人同时删除或编辑到相同表示时自动合并。若同一 ID 的修改分歧，`RegionMergePlan::new(proposal, current).conflicts()` 提供原始、现场、来稿三方几何，区分两边新建、两边替换和任一方删除。使用 `resolve(choices)` 给每个冲突 ID 恰好一次选择，支持 `KeepCurrent`、`TakeProposed`、`ChooseShape(shape)` 和 `ChooseDeletion`。只生成新补丁，调用方仍需检查并提交。

**净变化与命令执行**　`preview_batch` 生成净内容补丁。先插入再删除同一新 ID，会生成空补丁，其目标版本仍为原版本。应用空补丁不增长版本。直接执行非空 `apply_batch` 的原命令即使净内容相同也会增长一次版本。

## 有界撤销与重做

`RegionHistory::new(index, limit=32)` 创建独立编辑会话，复制索引并保留当前版本。`checkout()` 导出可写副本。原始索引、导出副本和会话之间的写入相互隔离。会话通过 `apply_batch`、`apply_patch`、`restore` 编辑，`undo`、`redo` 支持 `steps=2` 等多步移动。单次移动先校验整个操作链，成功时原子提交且只增长一个版本。用 `preview_undo`、`preview_redo` 可取得移动后的预期状态，再做影响分析。

历史按完整操作组淘汰最旧记录。每个 ID 在一组内仅保留第一次修改前和最后一次修改后的几何。撤销后提交新的内容变化会清除旧的重做分支，失败编辑及净零编辑不清除。记录上限约束组数，不能限制某一组的顶点数。调用 `forget()` 可清除历史而保留现场。会话不提供跨进程锁或自动落盘。

## 批量影响分析

`ImpactPlan::new(before, after)` 为旧、新变化范围分别建立 R-tree，避免长距离搬迁造成两地之间大量无效精判。对多批地址复用 `plan.evaluate(points)`。每批下标重新从 0 开始，重复地址各自保留。接触任一变化包围盒后，再在完整的新旧索引中查询，从而同时保留未改动的重叠服务区。

`changes` 只列归属、分量或边界证据变化的点。每项有完整的 `before`、`after` 命中列表、`added`、`removed` 和逐区 `transitions`。区域不存在和未覆盖该点均记为 None。只改变包围盒候选而实际仍在孔中，不算服务变化。关闭边界计入时，边界与外部的转换仍保留证据。可用 `report.by_region()` 按区域查看受影响的样本下标。

`points_refined` 是进入完整新旧查询的样本数。`candidates` 统计实际精判的候选区域，节点和条目计数还包括变化范围筛选。聚合计数到 Int32 上限后饱和。准备阶段需要重建索引，适合大量观测点或重复批次。单个点查询可直接使用已有索引。

## 回归入口

在源码目录执行 `moon test --target js --deny-warn`。`revision_contract_test.mbt` 覆盖同版本错源、冲突选择、部分批准、回滚和版本语义。`revision_impact_test.mbt` 用 5 种记录上限各走 180 步，与独立数组状态模型比较，并覆盖带孔区域、边界证据、重复点、极值版本和历史分支。
