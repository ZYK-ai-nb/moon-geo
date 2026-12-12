///|
#export_name("run")
pub fn run(request : String) -> String {
  @workflow.run(request)
}

///|
/// The host keeps one closure per document. Failed opens only yield an error
/// report, so a UI can validate the new document before replacing a live one.
#export_name("openLayer")
pub fn open_layer(source : String) -> (String) -> String {
  let layer = @workflow.Session::open(source) catch {
    error => {
      let message = (
        {
          "ok": false,
          "error": Json(error.to_string()),
          "message": Json(@workflow.error_message(error)),
        } : Json).stringify()
      return fn(_) { message }
    }
  }
  fn(input) { layer.execute(input) }
}
