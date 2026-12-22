todo "archspec_todo.yml"

# Association targets, custom validators and conditional concern effects are
# resolved by Rails at runtime; `archspec reflect` captures them into
# archspec_facts/ (committed, so CI checks without booting the app).
reflect :rails

# Layers are ordered: a layer may depend on itself and on layers below it.
architecture :layered, layers: {
  interface:   %w[app/controllers/**/*.rb app/components/**/*.rb app/helpers/**/*.rb],
  application: %w[app/services/**/*.rb app/forms/**/*.rb app/jobs/**/*.rb
                  lib/orchestration/**/*.rb lib/evaluation/**/*.rb lib/tasks/**/*.rake],
  tools:       "app/tools/**/*.rb",
  persistence: "app/repositories/**/*.rb",
  domain:      "app/models/**/*.rb",
  infra:       %w[lib/emails/**/*.rb lib/embeddings/**/*.rb lib/async/**/*.rb lib/telemetry/**/*.rb]
}
architecture :ruby_conventions

# Layers cannot separate sibling subsystems, so add component rules.
component(:evaluation, in: %w[lib/evaluation/**/*.rb app/models/evaluation/**/*.rb
                              app/services/evaluation/**/*.rb])
component(:orchestration, in: %w[lib/orchestration/**/*.rb app/models/orchestration/**/*.rb
                                 app/repositories/orchestration/**/*.rb app/services/orchestration/**/*.rb])
  .cannot_use(:evaluation)

# Orchestration reads and writes records through the persistence layer (app/repositories), never ActiveRecord itself
# (GH #230). ArchSpec resolves only constant receivers (`Email.where`); App/NoActiveRecordInOrchestration covers calls
# on records, relations and associations (`run.update!`).
component(:orchestration_runtime, in: "lib/orchestration/**/*.rb")
  .cannot_call(:all, :where, :find_by, :find_by!, :find, :first, :last, :take, :find_each, :find_in_batches,
               :in_batches, :exists?, :count, :pluck, :pick, :ids, :maximum, :minimum, :select, :distinct, :limit,
               :includes, :preload, :eager_load, :joins, :left_joins, :order, :reorder, :group,
               :create, :create!, :update, :destroy, :delete, :insert_all, :upsert_all, :update_all, :delete_all,
               :destroy_all, :find_or_create_by, :find_or_create_by!, :find_or_initialize_by, :transaction,
               receiver: "ActiveRecord::Base",
               because: "orchestration goes through app/repositories")
  .cannot_reference_constants("ActiveRecord", because: "orchestration goes through app/repositories")

# Don't admit :orchestration/:evaluation in the layer allowlists: since archspec
# 1.2, a target passes when any component that owns it is allowed, so that would
# let every layer reach the subsystems' application-layer files.

# Side effects belong to the caller of #save or of an AASM event, not to forms or models.
component(:forms, in: "app/forms/**/*.rb")
  .cannot_call(:perform_later, :perform_now, :deliver_later, :deliver_now)
  .cannot_reference_constants("RubyLLM", "Emails", "Embeddings")
component(:models, in: "app/models/**/*.rb")
  .cannot_call(:perform_later, :perform_now, :deliver_later, :deliver_now)
