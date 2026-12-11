///|
// A region is absent, at its old site, or at either of two new sites.
// Probe actual membership after merging so the oracle does not rely on diff().
test "three-way merge matrix preserves neighboring keys and consumes only real changes" {
  let id = -2147483648
  let untouched = 2147483647
  let sites = [reviewed_box(0.0), reviewed_box(10.0), reviewed_box(20.0)]
  let states = [@moon-geo.RegionSnapshot::new([], revision=8)]
  for site in sites {
    states.push(@moon-geo.RegionSnapshot::new([(id, site)], revision=8))
  }
  let neighbor = reviewed_box(30.0)
  for b, base in states {
    for p, incoming in states {
      let proposal = base.diff(incoming)
      for c, current in states {
        let entries = current.entries()
        entries.push((untouched, neighbor))
        let live = @moon-geo.RegionSnapshot::new(entries, revision=8)
        let index = live.build_index()
        let divergent = c != b && p != b && c != p
        let patch = if divergent {
          let refused = try {
            ignore(proposal.rebase(live))
            false
          } catch {
            @moon-geo.MergeConflict(ids) => ids == [id]
            _ => false
          }
          assert_true(refused)
          let review = @moon-geo.RegionMergePlan::new(proposal, live)
          let keep = review.resolve([(id, @moon-geo.KeepCurrent)])
          assert_eq(index.apply_patch(keep, expected_revision=8), 8)
          review.resolve([(id, @moon-geo.TakeProposed)])
        } else {
          proposal.rebase(live)
        }
        let winner = if p == b { c } else { p }
        let expected = if c == winner { 8 } else { 9 }
        assert_eq(index.apply_patch(patch, expected_revision=8), expected)
        for i in 0..<4 {
          let sample = @moon-geo.Point::new(10.0 * i.to_double() + 1.0, 1.0)
          let hits = if i == 3 {
            [untouched]
          } else if winner == i + 1 {
            [id]
          } else {
            []
          }
          assert_eq(index.query_point(sample).hits, hits)
        }
        let replay = proposal.rebase(index.snapshot())
        assert_eq(
          index.apply_patch(replay, expected_revision=expected),
          expected,
        )
        assert_eq(index.validate(), [])
      }
    }
  }
}
