# rigor-activerecord parses only PostgreSQL structure.sql, and Rails' Ruby dumper crashes on our
# multi-line FTS5 virtual tables, so load structure.sql into memory and dump without FTS tables.
require "active_record"
require "fileutils"

ActiveRecord::Base.establish_connection(adapter: "sqlite3", database: ":memory:")
ActiveRecord::Base.connection.raw_connection.execute_batch(File.read("db/structure.sql").gsub(%r{/\*.*?\*/}m, ""))
ActiveRecord::SchemaDumper.ignore_tables = [ /_fts/ ]
FileUtils.mkdir_p("tmp/rigor")
File.open("tmp/rigor/schema.rb", "w") { |f| ActiveRecord::SchemaDumper.dump(ActiveRecord::Base.connection_pool, f) }
