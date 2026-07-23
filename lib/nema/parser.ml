let parse source =
  Parser_rich.parse source |> Result.map Parser_rich.to_legacy

module Rich = Parser_rich
