(** Nema — Obsidian as a service: query layer over one Vault. *)

module Position = Position
module Parse_error = Parse_error
module Ast = Ast
module Frontmatter = Frontmatter
module Parser = Parser
module Output = Output
module Ast_json = Ast_json
module Error = Error
module Response_contract = Response_contract
module Paths = Paths
module Config = Config
module Embedding_config = Embedding_config
module Embedding = Embedding
module Embedding_retry = Embedding_retry
module Vault = Vault
module Note = Note
module Db = Db
module Schema = Schema
module Project = Project
module Property = Property
module Indexer = Indexer
module Query_embed = Query_embed
module Search = Search
module Graph_query = Graph_query
module Health = Health
module Cypher = Cypher
module Service_state = Service_state
module Gate = Gate
module Inotify = Inotify
module Watcher = Watcher
module Service = Service
module Filter = Filter
module Search_payload = Search_payload
module Ids = Ids
module Time_util = Time_util
module Unicode_string = Unicode_string

module Private : sig
  module Indexer_ast_collect = Indexer_ast_collect
  module Filter = Filter
  module Search_payload = Search_payload
  module Resolve = Resolve
  module Ids = Ids
  module Tag_catalog = Tag_catalog
end
