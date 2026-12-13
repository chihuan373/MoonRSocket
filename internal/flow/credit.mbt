///|
/// Add positive 31-bit grants without wrapping a signed 64-bit counter.
pub fn add(current : Int64, grant : Int32) -> Int64? {
  if grant <= 0 ||
    current < 0L ||
    current > 9223372036854775807L - grant.to_int64() {
    None
  } else {
    Some(current + grant.to_int64())
  }
}
