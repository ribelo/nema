let parse source =
  Parser_rich.parse source |> Result.map Parser_rich.to_document

module Rich = Parser_rich
