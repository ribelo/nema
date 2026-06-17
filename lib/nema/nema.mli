(** Nema — markdown parser and query engine for linked notes. *)

module Position = Position
module Parse_error = Parse_error
module Ast = Ast
module Rich_ast = Rich_ast
module Document = Document
module Frontmatter = Frontmatter
module Parser = Parser
module Emitter = Emitter
module Output = Output
module Json_view = Json_view
module Config = Config
module Embedding_config = Embedding_config
module Embedding = Embedding
module Vault = Vault
module Note = Note
module Db = Db
module Schema = Schema
module Indexer = Indexer
module Query_embed = Query_embed
module Search = Search
module Graph_query = Graph_query
module Health = Health
module Cypher = Cypher
module Unicode_string = Unicode_string

module Private : sig
  module Slug = Slug
  module Indexer_sections = Indexer_sections
  module Indexer_ast_collect = Indexer_ast_collect
  module Indexer_link_resolver = Indexer_link_resolver
  module Indexer_embedding_queue = Indexer_embedding_queue
  module Indexer_freshness = Indexer_freshness
end
