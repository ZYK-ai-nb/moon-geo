///|
pub(all) enum Failure {
  Fractional
  NotInt32
}

///|
/// Geographic coordinates normally use binary64. Check the original decimal
/// at zero and the two hard limits so rounding cannot manufacture a valid
/// point from an underflow or an out-of-range longitude/latitude.
pub fn valid_ordinate(value : Json, latitude~ : Bool) -> Bool {
  guard value is Number(x, repr=Some(raw)) else { return false }
  valid_decimal_ordinate(x, raw[:], latitude~)
}

///|
/// The caller has already validated JSON or WKT decimal syntax. WKT can
/// include a positive sign, a leading decimal point or a trailing point.
pub fn valid_decimal_ordinate(
  x : Double,
  raw : StringView,
  latitude~ : Bool,
) -> Bool {
  if !x.is_finite() {
    return false
  }
  let limit = if latitude { 90.0 } else { 180.0 }
  if x != 0.0 && x.abs() != limit {
    return x.abs() < limit
  }
  // For a value that rounds to the limit, the base-10 order is already
  // known. Compare significands only, ignoring decimal-point placement,
  // leading zeroes, sign and exponent. Pad the limit with trailing zeroes.
  // At zero every digit before the exponent must also be zero.
  let prefix = if x == 0.0 { "" } else if latitude { "9" } else { "18" }
  let mut i = 0
  for c in raw {
    if c == 'e' || c == 'E' {
      break
    }
    if c == '-' || c == '+' || c == '.' || (i == 0 && c == '0') {
      continue
    }
    let expected = if i < prefix.length() { prefix[i].to_int() } else { 48 }
    if c.to_int() != expected {
      return c.to_int() < expected
    }
    i += 1
  }
  true
}

///|
/// Only for numbers produced by core/json with preserve_number_repr=true.
/// A rounded Double alone cannot distinguish 1 from 1.0000000000000001.
/// JSON syntax is checked by the parser. Never fall back to the Double.
pub fn decode(value : Json) -> Result[Int32, Failure] {
  guard value is Number(_, repr=Some(text)) else { return Err(NotInt32) }
  let mut negative = false
  let mut fraction = false
  let mut in_exponent = false
  let mut exponent_negative = false
  let mut exponent = 0L
  let mut fraction_digits = 0L
  let mut significant = 0L
  let mut last_nonzero = 0L
  let mut prefix = 0L
  // Beyond this magnitude no decimal point shift can bring a nonzero
  // coefficient back into the Int32 range. Never construct 10^exponent.
  let limit = text.length().to_int64() + 10L
  for c in text {
    match c {
      '-' =>
        if in_exponent {
          exponent_negative = true
        } else {
          negative = true
        }
      '+' => ()
      '.' => fraction = true
      'e' | 'E' => in_exponent = true
      '0'..<='9' => {
        let digit = (c.to_int() - 48).to_int64()
        if in_exponent {
          if exponent < limit {
            exponent = (exponent * 10L + digit).min(limit)
          }
        } else {
          if fraction {
            fraction_digits += 1L
          }
          if significant != 0L || digit != 0L {
            significant += 1L
            if digit != 0L {
              last_nonzero = significant
            }
            if significant <= 10L {
              prefix = prefix * 10L + digit
            }
          }
        }
      }
      _ => return Err(NotInt32)
    }
  }
  if significant == 0L {
    return Ok(0)
  }
  let shift = if exponent_negative { -exponent } else { exponent }
  let width = significant - fraction_digits + shift
  // Every digit discarded to the right of the decimal point must be zero.
  if width < last_nonzero {
    return Err(Fractional)
  }
  if width > 10L {
    return Err(NotInt32)
  }
  let mut stored = significant.min(10L)
  while stored > width {
    prefix = prefix / 10L
    stored -= 1L
  }
  while stored < width {
    prefix = prefix * 10L
    stored += 1L
  }
  let signed = if negative { -prefix } else { prefix }
  if signed < -2147483648L || signed > 2147483647L {
    Err(NotInt32)
  } else {
    Ok(signed.to_int())
  }
}
