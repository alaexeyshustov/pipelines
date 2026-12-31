CREATE TABLE IF NOT EXISTS "schema_migrations" ("version" varchar NOT NULL PRIMARY KEY);
CREATE TABLE IF NOT EXISTS "ar_internal_metadata" ("key" varchar NOT NULL PRIMARY KEY, "value" varchar, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL);
CREATE TABLE IF NOT EXISTS "interviews" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "company" varchar NOT NULL, "job_title" varchar NOT NULL, "status" varchar DEFAULT 'pending_reply', "applied_at" date, "rejected_at" date, "first_interview_at" date, "second_interview_at" date, "third_interview_at" date, "fourth_interview_at" date, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL);
CREATE UNIQUE INDEX "index_interviews_on_company_and_job_title" ON "interviews" ("company", "job_title") /*application='ApplicationPipeline'*/;
CREATE TABLE IF NOT EXISTS "ruby_llm_models" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "model_id" varchar NOT NULL, "name" varchar NOT NULL, "provider" varchar NOT NULL, "family" varchar, "model_created_at" datetime(6), "context_window" integer, "max_output_tokens" integer, "knowledge_cutoff" date, "modalities" json DEFAULT '{}', "capabilities" json DEFAULT '[]', "pricing" json DEFAULT '{}', "metadata" json DEFAULT '{}', "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, "unlisted_at" datetime(6) /*application='ApplicationPipeline'*/);
CREATE TABLE IF NOT EXISTS "orchestration_pipeline_runs" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "pipeline_id" integer NOT NULL, "status" varchar DEFAULT 'pending' NOT NULL, "triggered_by" varchar, "started_at" datetime(6), "finished_at" datetime(6), "error" text, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, "initial_input" json /*application='ApplicationPipeline'*/, "heartbeat_at" datetime(6), "claim_token" varchar, "target_step_id" integer, "source_pipeline_run_id" integer, CONSTRAINT "fk_rails_7774d88070"
FOREIGN KEY ("pipeline_id")
  REFERENCES "orchestration_pipelines" ("id")
, CONSTRAINT "fk_rails_96c7b7eeff"
FOREIGN KEY ("target_step_id")
  REFERENCES "orchestration_steps" ("id")
 ON DELETE RESTRICT, CONSTRAINT "fk_rails_1d91a83424"
FOREIGN KEY ("source_pipeline_run_id")
  REFERENCES "orchestration_pipeline_runs" ("id")
 ON DELETE SET NULL);
CREATE TABLE IF NOT EXISTS "orchestration_pipelines" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "name" varchar NOT NULL, "description" text, "enabled" boolean DEFAULT TRUE NOT NULL, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, "cron_expression" varchar, "model" varchar /*application='ApplicationPipeline'*/, "initial_input_schema" json /*application='ApplicationPipeline'*/);
CREATE TABLE IF NOT EXISTS "ruby_llm_monitoring_events" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "allocations" integer, "cost" float, "cpu_time" float, "duration" float, "end" float, "gc_time" float, "idle_time" float, "name" varchar, "payload" json, "time" float, "transaction_id" varchar, "provider" varchar GENERATED ALWAYS AS (payload->>'provider') STORED, "model" varchar GENERATED ALWAYS AS (payload->>'model') STORED, "input_tokens" integer GENERATED ALWAYS AS (CAST(payload->>'input_tokens' AS INTEGER)) STORED, "output_tokens" integer GENERATED ALWAYS AS (CAST(payload->>'output_tokens' AS INTEGER)) STORED, "exception_class" varchar GENERATED ALWAYS AS (json_extract(payload, '$.exception[0]')) STORED, "exception_message" varchar GENERATED ALWAYS AS (json_extract(payload, '$.exception[1]')) STORED, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, "thinking_tokens" integer GENERATED ALWAYS AS (CAST(payload->>'thinking_tokens' AS INTEGER)) STORED);
CREATE TABLE IF NOT EXISTS "orchestration_action_runs" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "pipeline_run_id" integer NOT NULL, "step_action_id" integer NOT NULL, "status" varchar DEFAULT 'pending' NOT NULL, "input" json, "output" json, "error" text, "started_at" datetime(6), "finished_at" datetime(6), "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, "chat_id" integer, "agent_snapshot" json /*application='ApplicationPipeline'*/, "error_details" json /*application='ApplicationPipeline'*/, CONSTRAINT "fk_rails_98c536e7ea"
FOREIGN KEY ("step_action_id")
  REFERENCES "orchestration_step_actions" ("id")
, CONSTRAINT "fk_rails_e54391b086"
FOREIGN KEY ("pipeline_run_id")
  REFERENCES "orchestration_pipeline_runs" ("id")
, CONSTRAINT "fk_rails_2f2096f1b1"
FOREIGN KEY ("chat_id")
  REFERENCES "chats" ("id")
);
CREATE TABLE IF NOT EXISTS "evaluation_datasets" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "name" varchar, "description" text, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, "agent_name" varchar /*application='ApplicationPipeline'*/, "source" varchar DEFAULT 'db' NOT NULL, "source_path" varchar, "metadata" json, "quality_report" json, "quality_computed_at" datetime(6), "quality_samples_digest" varchar, "quality_requested_at" datetime(6));
CREATE TABLE IF NOT EXISTS "evaluation_prompts" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "name" varchar, "version" integer, "system_prompt" text, "user_prompt" text, "metadata" text, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, "output_schema" json, "active" boolean DEFAULT FALSE NOT NULL, "activated_at" datetime(6) /*application='ApplicationPipeline'*/);
CREATE TABLE IF NOT EXISTS "evaluation_metrics" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "agent_name" varchar NOT NULL, "name" varchar NOT NULL, "description" text NOT NULL, "weight" decimal DEFAULT 1.0 NOT NULL, "active" boolean DEFAULT TRUE NOT NULL, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, "kind" varchar DEFAULT 'probability' NOT NULL, "levels" json, "minimum" float);
CREATE UNIQUE INDEX "index_evaluation_metrics_on_agent_name_and_name" ON "evaluation_metrics" ("agent_name", "name") /*application='ApplicationPipeline'*/;
CREATE TABLE IF NOT EXISTS "evaluation_justifications" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "evaluation_result_id" integer NOT NULL, "metric_name" varchar NOT NULL, "justification" text NOT NULL, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, CONSTRAINT "fk_rails_517f4d40a2"
FOREIGN KEY ("evaluation_result_id")
  REFERENCES "evaluation_evaluation_results" ("id")
);
CREATE INDEX "index_evaluation_justifications_on_evaluation_result_id" ON "evaluation_justifications" ("evaluation_result_id") /*application='ApplicationPipeline'*/;
CREATE TABLE IF NOT EXISTS "email_connectors" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "name" varchar NOT NULL, "provider" varchar NOT NULL, "configuration" text, "enabled" boolean DEFAULT TRUE NOT NULL, "last_connected_at" datetime(6), "status" varchar, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL);
CREATE TABLE IF NOT EXISTS "orchestration_steps" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "pipeline_id" integer NOT NULL, "name" varchar NOT NULL, "position" integer NOT NULL, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, "enabled" boolean DEFAULT TRUE NOT NULL, CONSTRAINT "fk_rails_bbcf3ea2ee"
FOREIGN KEY ("pipeline_id")
  REFERENCES "orchestration_pipelines" ("id")
);
CREATE TABLE IF NOT EXISTS "evaluation_wizard_drafts" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "session_token" varchar NOT NULL, "step" integer DEFAULT 1 NOT NULL, "payload" json, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL);
CREATE UNIQUE INDEX "index_evaluation_wizard_drafts_on_session_token" ON "evaluation_wizard_drafts" ("session_token") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_evaluation_prompts_on_name" ON "evaluation_prompts" ("name") /*application='ApplicationPipeline'*/;
CREATE UNIQUE INDEX "index_evaluation_prompts_on_name_where_active" ON "evaluation_prompts" ("name") WHERE active /*application='ApplicationPipeline'*/;
CREATE INDEX "index_orchestration_pipelines_on_enabled_and_cron_expression" ON "orchestration_pipelines" ("enabled", "cron_expression") /*application='ApplicationPipeline'*/;
CREATE INDEX "idx_on_pipeline_id_created_at_7642cfe1dd" ON "orchestration_pipeline_runs" ("pipeline_id", "created_at") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_orchestration_pipeline_runs_on_status" ON "orchestration_pipeline_runs" ("status") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_orchestration_pipeline_runs_on_pipeline_id" ON "orchestration_pipeline_runs" ("pipeline_id") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_orchestration_pipeline_runs_on_target_step_id" ON "orchestration_pipeline_runs" ("target_step_id") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_orchestration_pipeline_runs_on_source_pipeline_run_id" ON "orchestration_pipeline_runs" ("source_pipeline_run_id") /*application='ApplicationPipeline'*/;
CREATE UNIQUE INDEX "index_orchestration_steps_on_pipeline_id_and_position" ON "orchestration_steps" ("pipeline_id", "position") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_orchestration_steps_on_pipeline_id" ON "orchestration_steps" ("pipeline_id") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_orchestration_action_runs_on_chat_id" ON "orchestration_action_runs" ("chat_id") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_orchestration_action_runs_on_status" ON "orchestration_action_runs" ("status") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_orchestration_action_runs_on_step_action_id" ON "orchestration_action_runs" ("step_action_id") /*application='ApplicationPipeline'*/;
CREATE TABLE IF NOT EXISTS "settings" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "key" varchar NOT NULL, "value" varchar NOT NULL, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL);
CREATE UNIQUE INDEX "index_settings_on_key" ON "settings" ("key") /*application='ApplicationPipeline'*/;
CREATE TABLE IF NOT EXISTS "evaluation_dataset_samples" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "dataset_id" integer NOT NULL, "input" json NOT NULL, "expected_tool_calls" json, "source_run_id" integer, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, "content_key" varchar, "retired_at" datetime(6), CONSTRAINT "fk_rails_7b805cc745"
FOREIGN KEY ("dataset_id")
  REFERENCES "evaluation_datasets" ("id")
);
CREATE INDEX "index_evaluation_dataset_samples_on_dataset_id" ON "evaluation_dataset_samples" ("dataset_id") /*application='ApplicationPipeline'*/;
CREATE UNIQUE INDEX "index_eval_dataset_samples_on_dataset_and_source_run" ON "evaluation_dataset_samples" ("dataset_id", "source_run_id") WHERE source_run_id IS NOT NULL /*application='ApplicationPipeline'*/;
CREATE TABLE IF NOT EXISTS "evaluation_samples" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "experiment_id" integer NOT NULL, "dataset_sample_id" integer NOT NULL, "prompt_id" integer NOT NULL, "tool_calls" json, "output" text, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, "duration_ms" integer, "input_tokens" integer, "output_tokens" integer, "cost" decimal(16,10), CONSTRAINT "fk_rails_b9ea01d6cf"
FOREIGN KEY ("experiment_id")
  REFERENCES "evaluation_experiments" ("id")
, CONSTRAINT "fk_rails_bd05e89dc1"
FOREIGN KEY ("dataset_sample_id")
  REFERENCES "evaluation_dataset_samples" ("id")
, CONSTRAINT "fk_rails_2152db8e6b"
FOREIGN KEY ("prompt_id")
  REFERENCES "evaluation_prompts" ("id")
);
CREATE INDEX "index_evaluation_samples_on_experiment_id" ON "evaluation_samples" ("experiment_id") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_evaluation_samples_on_dataset_sample_id" ON "evaluation_samples" ("dataset_sample_id") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_evaluation_samples_on_prompt_id" ON "evaluation_samples" ("prompt_id") /*application='ApplicationPipeline'*/;
CREATE TABLE IF NOT EXISTS "evaluation_evaluation_results" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "experiment_id" integer, "evaluator_class" varchar NOT NULL, "score" float, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, "dataset_sample_id" integer, "sample_id" integer, "raw" json, "confidence" float, "passed" boolean, CONSTRAINT "fk_rails_6a68e87f09"
FOREIGN KEY ("dataset_sample_id")
  REFERENCES "evaluation_dataset_samples" ("id")
, CONSTRAINT "fk_rails_abd844afa6"
FOREIGN KEY ("experiment_id")
  REFERENCES "evaluation_experiments" ("id")
, CONSTRAINT "fk_rails_bf5da70aa5"
FOREIGN KEY ("sample_id")
  REFERENCES "evaluation_samples" ("id")
);
CREATE INDEX "index_evaluation_evaluation_results_on_experiment_id" ON "evaluation_evaluation_results" ("experiment_id") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_evaluation_evaluation_results_on_dataset_sample_id" ON "evaluation_evaluation_results" ("dataset_sample_id") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_evaluation_evaluation_results_on_sample_id" ON "evaluation_evaluation_results" ("sample_id") /*application='ApplicationPipeline'*/;
CREATE TABLE IF NOT EXISTS "evaluation_experiments" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "name" varchar, "description" text, "dataset_id" integer NOT NULL, "prompt_id" integer, "metadata" text, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, "sample_model" varchar, "evaluation_model" varchar, "status" varchar DEFAULT 'pending' NOT NULL, "pending_samples_count" integer DEFAULT 0 NOT NULL, "dataset_sample_ids" json DEFAULT '[]' NOT NULL, CONSTRAINT "fk_rails_8dce28380f"
FOREIGN KEY ("dataset_id")
  REFERENCES "evaluation_datasets" ("id")
, CONSTRAINT "fk_rails_84b997d884"
FOREIGN KEY ("prompt_id")
  REFERENCES "evaluation_prompts" ("id")
);
CREATE INDEX "index_evaluation_experiments_on_prompt_id" ON "evaluation_experiments" ("prompt_id") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_evaluation_experiments_on_dataset_id" ON "evaluation_experiments" ("dataset_id") /*application='ApplicationPipeline'*/;
CREATE TABLE IF NOT EXISTS "orchestration_agents" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "name" varchar NOT NULL, "description" text, "model" varchar, "tools" json DEFAULT '[]', "enabled" boolean DEFAULT TRUE NOT NULL, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, "prompt" text, "output_schema" json, "input_schema" json);
CREATE UNIQUE INDEX "index_orchestration_agents_on_name" ON "orchestration_agents" ("name") /*application='ApplicationPipeline'*/;
CREATE TABLE IF NOT EXISTS "orchestration_actions" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "name" varchar NOT NULL, "agent_class" varchar, "description" text, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, "kind" varchar DEFAULT 'service' NOT NULL, "agent_id" integer, CONSTRAINT "fk_rails_e75e7d130e"
FOREIGN KEY ("agent_id")
  REFERENCES "orchestration_agents" ("id")
);
CREATE INDEX "index_orchestration_actions_on_agent_id" ON "orchestration_actions" ("agent_id") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_orchestration_actions_on_agent_class" ON "orchestration_actions" ("agent_class") /*application='ApplicationPipeline'*/;
CREATE TABLE IF NOT EXISTS "orchestration_step_actions" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "step_id" integer NOT NULL, "action_id" integer NOT NULL, "position" integer NOT NULL, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, "input_mapping" json, "output_key" varchar NOT NULL, CONSTRAINT "fk_rails_f260603cab"
FOREIGN KEY ("step_id")
  REFERENCES "orchestration_steps" ("id")
, CONSTRAINT "fk_rails_5ad029fcf8"
FOREIGN KEY ("action_id")
  REFERENCES "orchestration_actions" ("id")
);
CREATE UNIQUE INDEX "index_orchestration_step_actions_on_step_id_and_output_key" ON "orchestration_step_actions" ("step_id", "output_key") /*application='ApplicationPipeline'*/;
CREATE UNIQUE INDEX "index_orchestration_step_actions_on_step_id_and_position" ON "orchestration_step_actions" ("step_id", "position") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_orchestration_step_actions_on_action_id" ON "orchestration_step_actions" ("action_id") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_orchestration_step_actions_on_step_id" ON "orchestration_step_actions" ("step_id") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_ruby_llm_models_on_family" ON "ruby_llm_models" ("family") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_ruby_llm_models_on_provider" ON "ruby_llm_models" ("provider") /*application='ApplicationPipeline'*/;
CREATE UNIQUE INDEX "index_ruby_llm_models_on_provider_and_model_id" ON "ruby_llm_models" ("provider", "model_id") /*application='ApplicationPipeline'*/;
CREATE TABLE IF NOT EXISTS "ruby_llm_batches" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "provider_batch_id" varchar NOT NULL, "provider" varchar NOT NULL, "status" varchar NOT NULL, "raw_status" varchar, "completed" boolean DEFAULT FALSE NOT NULL, "chat_type" varchar, "batch_protocol" varchar, "chat_ids" json DEFAULT '[]', "request_counts" json, "reported_cost" json, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL);
CREATE UNIQUE INDEX "index_ruby_llm_batches_on_provider_and_provider_batch_id" ON "ruby_llm_batches" ("provider", "provider_batch_id") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_ruby_llm_batches_on_status" ON "ruby_llm_batches" ("status") /*application='ApplicationPipeline'*/;
CREATE TABLE IF NOT EXISTS "chats" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, "ruby_llm_model_id" integer, "cancelled" boolean DEFAULT FALSE NOT NULL, "claim_token" varchar /*application='ApplicationPipeline'*/, "claimed_until" datetime(6) /*application='ApplicationPipeline'*/, CONSTRAINT "fk_rails_d8a12df187"
FOREIGN KEY ("ruby_llm_model_id")
  REFERENCES "ruby_llm_models" ("id")
);
CREATE INDEX "index_chats_on_ruby_llm_model_id" ON "chats" ("ruby_llm_model_id") /*application='ApplicationPipeline'*/;
CREATE TABLE IF NOT EXISTS "ruby_llm_tool_calls" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "tool_call_id" varchar NOT NULL, "name" varchar NOT NULL, "thought_signature" text, "arguments" json DEFAULT '{}', "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, "message_id" integer NOT NULL, "message_type" varchar NOT NULL, "result_type" varchar, "result_id" integer, "approval" varchar, "remote" boolean DEFAULT FALSE NOT NULL, "mcp_state" json /*application='ApplicationPipeline'*/, "mcp_result" json /*application='ApplicationPipeline'*/, "provider_call_id" varchar /*application='ApplicationPipeline'*/, "namespace" varchar /*application='ApplicationPipeline'*/, "claimed_until" datetime(6) /*application='ApplicationPipeline'*/);
CREATE INDEX "index_ruby_llm_tool_calls_on_name" ON "ruby_llm_tool_calls" ("name") /*application='ApplicationPipeline'*/;
CREATE UNIQUE INDEX "index_ruby_llm_tool_calls_on_tool_call_id" ON "ruby_llm_tool_calls" ("tool_call_id") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_ruby_llm_tool_calls_on_message_type_and_message_id" ON "ruby_llm_tool_calls" ("message_type", "message_id") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_ruby_llm_tool_calls_on_result_type_and_result_id" ON "ruby_llm_tool_calls" ("result_type", "result_id") /*application='ApplicationPipeline'*/;
CREATE TABLE IF NOT EXISTS "messages" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "role" varchar NOT NULL, "content" text, "thinking_text" text, "thinking_signature" text, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, "chat_id" integer NOT NULL, "cache_until_here" boolean DEFAULT FALSE NOT NULL, "finish_reason" varchar, "citations" json, "server_tool_calls" json, "raw_content" json, "raw_reasoning" json, "cache_ttl" varchar /*application='ApplicationPipeline'*/, "phase" varchar /*application='ApplicationPipeline'*/, "continuation" text /*application='ApplicationPipeline'*/, CONSTRAINT "fk_rails_0f670de7ba"
FOREIGN KEY ("chat_id")
  REFERENCES "chats" ("id")
);
CREATE INDEX "index_messages_on_chat_id" ON "messages" ("chat_id") /*application='ApplicationPipeline'*/;
CREATE TABLE IF NOT EXISTS "ruby_llm_mcp_credentials" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "owner_type" varchar, "owner_id" bigint, "key" varchar NOT NULL, "data" text, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL);
CREATE INDEX "index_ruby_llm_mcp_credentials_on_owner" ON "ruby_llm_mcp_credentials" ("owner_type", "owner_id") /*application='ApplicationPipeline'*/;
CREATE UNIQUE INDEX "index_ruby_llm_mcp_credentials_on_key" ON "ruby_llm_mcp_credentials" ("key") /*application='ApplicationPipeline'*/;
CREATE TABLE IF NOT EXISTS "ruby_llm_provider_files" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "blob_key" varchar NOT NULL, "provider" varchar NOT NULL, "account" varchar NOT NULL, "file_id" text NOT NULL, "expires_at" datetime(6), "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL);
CREATE UNIQUE INDEX "index_ruby_llm_provider_files_uniqueness" ON "ruby_llm_provider_files" ("blob_key", "provider", "account") /*application='ApplicationPipeline'*/;
CREATE TABLE IF NOT EXISTS "emails" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "provider" varchar NOT NULL, "provider_message_id" varchar NOT NULL, "from_address" varchar NOT NULL, "to_address" varchar, "subject" varchar, "date" datetime(6) NOT NULL, "body" text, "html_body" text, "source_url" varchar, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, "interview_id" integer, "classification_status" varchar DEFAULT 'pending' NOT NULL, CONSTRAINT "fk_rails_cc1315310c"
FOREIGN KEY ("interview_id")
  REFERENCES "interviews" ("id")
 ON DELETE SET NULL);
CREATE UNIQUE INDEX "index_emails_on_provider_and_provider_message_id" ON "emails" ("provider", "provider_message_id") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_emails_on_date" ON "emails" ("date") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_emails_on_interview_id" ON "emails" ("interview_id") /*application='ApplicationPipeline'*/;
CREATE VIRTUAL TABLE emails_fts USING fts5(
  subject, body, from_address, content='emails', content_rowid='id'
)
/* emails_fts(subject,body,from_address) */;
CREATE TRIGGER emails_fts_ai AFTER INSERT ON emails BEGIN
  INSERT INTO emails_fts(rowid, subject, body, from_address)
  VALUES (new.id, new.subject, new.body, new.from_address);
END;
CREATE TRIGGER emails_fts_ad AFTER DELETE ON emails BEGIN
  INSERT INTO emails_fts(emails_fts, rowid, subject, body, from_address)
  VALUES ('delete', old.id, old.subject, old.body, old.from_address);
END;
CREATE TRIGGER emails_fts_au AFTER UPDATE OF subject, body, from_address ON emails BEGIN
  INSERT INTO emails_fts(emails_fts, rowid, subject, body, from_address)
  VALUES ('delete', old.id, old.subject, old.body, old.from_address);
  INSERT INTO emails_fts(rowid, subject, body, from_address)
  VALUES (new.id, new.subject, new.body, new.from_address);
END;
CREATE TABLE IF NOT EXISTS "tags" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "name" varchar NOT NULL, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL);
CREATE UNIQUE INDEX "index_tags_on_name" ON "tags" ("name") /*application='ApplicationPipeline'*/;
CREATE TABLE IF NOT EXISTS "subtags" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "tag_id" integer NOT NULL, "name" varchar NOT NULL, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, CONSTRAINT "fk_rails_8f0a6d217b"
FOREIGN KEY ("tag_id")
  REFERENCES "tags" ("id")
);
CREATE INDEX "index_subtags_on_tag_id" ON "subtags" ("tag_id") /*application='ApplicationPipeline'*/;
CREATE UNIQUE INDEX "index_subtags_on_tag_id_and_name" ON "subtags" ("tag_id", "name") /*application='ApplicationPipeline'*/;
CREATE TABLE IF NOT EXISTS "taggings" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "taggable_type" varchar NOT NULL, "taggable_id" integer NOT NULL, "tag_id" integer NOT NULL, "subtag_id" integer, "source" varchar DEFAULT 'llm' NOT NULL, "confidence" float, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, CONSTRAINT "fk_rails_9fcd2e236b"
FOREIGN KEY ("tag_id")
  REFERENCES "tags" ("id")
, CONSTRAINT "fk_rails_bc23324ec4"
FOREIGN KEY ("subtag_id")
  REFERENCES "subtags" ("id")
);
CREATE INDEX "index_taggings_on_tag_id" ON "taggings" ("tag_id") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_taggings_on_subtag_id" ON "taggings" ("subtag_id") /*application='ApplicationPipeline'*/;
CREATE UNIQUE INDEX "index_taggings_on_taggable_type_and_taggable_id_and_tag_id" ON "taggings" ("taggable_type", "taggable_id", "tag_id") /*application='ApplicationPipeline'*/;
CREATE TABLE IF NOT EXISTS "documents" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "title" varchar NOT NULL, "mime_type" varchar NOT NULL, "text" text DEFAULT '' NOT NULL, "checksum" varchar NOT NULL, "source" varchar NOT NULL, "source_url" varchar, "source_ref" json DEFAULT '{}' NOT NULL, "email_id" integer, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, "classification_status" varchar DEFAULT 'pending' NOT NULL, CONSTRAINT "fk_rails_5607550914"
FOREIGN KEY ("email_id")
  REFERENCES "emails" ("id")
 ON DELETE SET NULL);
CREATE INDEX "index_documents_on_email_id" ON "documents" ("email_id") /*application='ApplicationPipeline'*/;
CREATE UNIQUE INDEX "index_documents_on_checksum" ON "documents" ("checksum") /*application='ApplicationPipeline'*/;
CREATE VIRTUAL TABLE documents_fts USING fts5(
  title, text, content='documents', content_rowid='id'
)
/* documents_fts(title,text) */;
CREATE TRIGGER documents_fts_ai AFTER INSERT ON documents BEGIN
  INSERT INTO documents_fts(rowid, title, text) VALUES (new.id, new.title, new.text);
END;
CREATE TRIGGER documents_fts_ad AFTER DELETE ON documents BEGIN
  INSERT INTO documents_fts(documents_fts, rowid, title, text)
  VALUES ('delete', old.id, old.title, old.text);
END;
CREATE TRIGGER documents_fts_au AFTER UPDATE OF title, text ON documents BEGIN
  INSERT INTO documents_fts(documents_fts, rowid, title, text)
  VALUES ('delete', old.id, old.title, old.text);
  INSERT INTO documents_fts(rowid, title, text) VALUES (new.id, new.title, new.text);
END;
CREATE TABLE IF NOT EXISTS "email_sync_cursors" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "provider" varchar NOT NULL, "account" varchar NOT NULL, "mailbox" varchar DEFAULT 'INBOX' NOT NULL, "history_id" varchar, "uid_validity" bigint, "last_uid" bigint, "last_synced_at" datetime(6), "last_rescan_at" datetime(6), "failed_runs" integer DEFAULT 0 NOT NULL, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL);
CREATE UNIQUE INDEX "index_email_sync_cursors_on_provider_and_account_and_mailbox" ON "email_sync_cursors" ("provider", "account", "mailbox");
CREATE TABLE IF NOT EXISTS "embeddings" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "embeddable_type" varchar NOT NULL, "embeddable_id" integer NOT NULL, "model" varchar NOT NULL, "dimensions" integer NOT NULL, "content_digest" varchar NOT NULL, "embedded_at" datetime(6) NOT NULL, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, "vector" blob NOT NULL);
CREATE UNIQUE INDEX "index_embeddings_on_embeddable_and_model" ON "embeddings" ("embeddable_type", "embeddable_id", "model");
CREATE TABLE IF NOT EXISTS "document_duplicates" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "document_id" integer NOT NULL, "duplicate_id" integer NOT NULL, "similarity" float NOT NULL, "status" varchar DEFAULT 'pending' NOT NULL, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, CONSTRAINT "fk_rails_635a9eabaa"
FOREIGN KEY ("document_id")
  REFERENCES "documents" ("id")
, CONSTRAINT "fk_rails_722e1646e3"
FOREIGN KEY ("duplicate_id")
  REFERENCES "documents" ("id")
);
CREATE INDEX "index_document_duplicates_on_duplicate_id" ON "document_duplicates" ("duplicate_id");
CREATE UNIQUE INDEX "index_document_duplicates_on_document_id_and_duplicate_id" ON "document_duplicates" ("document_id", "duplicate_id");
CREATE INDEX "index_chats_on_claimed_until" ON "chats" ("claimed_until") WHERE claim_token IS NOT NULL /*application='ApplicationPipeline'*/;
CREATE TABLE IF NOT EXISTS "ruby_llm_queued_messages" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "chat_type" varchar NOT NULL, "chat_id" bigint NOT NULL, "sender_type" varchar, "sender_id" bigint, "content" text, "steer" boolean DEFAULT TRUE NOT NULL, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL);
CREATE INDEX "index_ruby_llm_queued_messages_on_chat_type_and_chat_id" ON "ruby_llm_queued_messages" ("chat_type", "chat_id") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_ruby_llm_queued_messages_on_sender_type_and_sender_id" ON "ruby_llm_queued_messages" ("sender_type", "sender_id") /*application='ApplicationPipeline'*/;
CREATE TABLE IF NOT EXISTS "ruby_llm_chat_files" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "chat_type" varchar NOT NULL, "chat_id" bigint NOT NULL, "owner_type" varchar, "owner_id" bigint, "path" varchar NOT NULL, "content_type" varchar, "byte_size" bigint, "digest" varchar, "text" text, "read_digest" varchar, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL);
CREATE INDEX "index_ruby_llm_chat_files_on_chat_type_and_chat_id_and_path" ON "ruby_llm_chat_files" ("chat_type", "chat_id", "path") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_ruby_llm_chat_files_on_owner_type_and_owner_id" ON "ruby_llm_chat_files" ("owner_type", "owner_id") /*application='ApplicationPipeline'*/;
CREATE TABLE IF NOT EXISTS "ruby_llm_usages" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "chat_type" varchar, "chat_id" integer, "message_type" varchar, "message_id" integer, "operation" varchar NOT NULL, "provider" varchar NOT NULL, "model" varchar NOT NULL, "status" varchar NOT NULL, "input_tokens" integer, "output_tokens" integer, "cache_read_tokens" integer, "cache_write_tokens" integer, "thinking_tokens" integer, "input_cost" decimal(16,10), "output_cost" decimal(16,10), "cache_read_cost" decimal(16,10), "cache_write_cost" decimal(16,10), "thinking_cost" decimal(16,10), "total_cost" decimal(16,10), "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, "server_tool_use" json, "owner_type" varchar, "owner_id" bigint, "workflow_id" varchar, "workflow_name" varchar, "workflow_step_id" varchar, "workflow_step_name" varchar, "characters" integer, "audio_seconds" decimal(16,6), "search_units" integer, "characters_cost" decimal(16,10), "audio_seconds_cost" decimal(16,10), "search_units_cost" decimal(16,10), CONSTRAINT chk_rails_f50895962a CHECK (status IN ('pending', 'succeeded', 'failed', 'cancelled')), CONSTRAINT chk_rails_e83ed8b63c CHECK (operation IN ('chat', 'embedding', 'moderation', 'image', 'speech', 'transcription', 'ocr', 'rerank', 'judgment', 'video', 'research', 'code_execution')));
CREATE INDEX "index_ruby_llm_usages_on_chat_type_and_chat_id" ON "ruby_llm_usages" ("chat_type", "chat_id") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_ruby_llm_usages_on_message_type_and_message_id" ON "ruby_llm_usages" ("message_type", "message_id") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_ruby_llm_usages_on_status" ON "ruby_llm_usages" ("status") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_ruby_llm_usages_on_owner" ON "ruby_llm_usages" ("owner_type", "owner_id") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_ruby_llm_usages_on_workflow_id" ON "ruby_llm_usages" ("workflow_id") /*application='ApplicationPipeline'*/;
CREATE TABLE IF NOT EXISTS "users" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "email_address" varchar NOT NULL, "password_digest" varchar NOT NULL, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL);
CREATE UNIQUE INDEX "index_users_on_email_address" ON "users" ("email_address") /*application='ApplicationPipeline'*/;
CREATE TABLE IF NOT EXISTS "sessions" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "user_id" integer NOT NULL, "ip_address" varchar, "user_agent" varchar, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL, CONSTRAINT "fk_rails_758836b4f0"
FOREIGN KEY ("user_id")
  REFERENCES "users" ("id")
);
CREATE INDEX "index_sessions_on_user_id" ON "sessions" ("user_id") /*application='ApplicationPipeline'*/;
CREATE INDEX "index_emails_on_provider_and_classification_status" ON "emails" ("provider", "classification_status");
CREATE INDEX "index_documents_on_classification_status" ON "documents" ("classification_status");
CREATE UNIQUE INDEX "idx_on_pipeline_run_id_step_action_id_bea49a9b0c" ON "orchestration_action_runs" ("pipeline_run_id", "step_action_id");
CREATE TABLE IF NOT EXISTS "document_extraction_failures" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "source" varchar NOT NULL, "source_key" varchar NOT NULL, "version" varchar, "filename" varchar NOT NULL, "error_class" varchar NOT NULL, "message" text, "permanent" boolean DEFAULT FALSE NOT NULL, "attempts" integer DEFAULT 1 NOT NULL, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL);
CREATE UNIQUE INDEX "index_document_extraction_failures_on_source_and_source_key" ON "document_extraction_failures" ("source", "source_key") /*application='ApplicationPipeline'*/;
CREATE TABLE IF NOT EXISTS "google_oauth_tokens" ("id" integer PRIMARY KEY AUTOINCREMENT NOT NULL, "key" varchar NOT NULL, "token" text NOT NULL, "created_at" datetime(6) NOT NULL, "updated_at" datetime(6) NOT NULL);
CREATE UNIQUE INDEX "index_google_oauth_tokens_on_key" ON "google_oauth_tokens" ("key");
CREATE UNIQUE INDEX "index_evaluation_datasets_on_source_path" ON "evaluation_datasets" ("source_path") WHERE source_path IS NOT NULL;
CREATE UNIQUE INDEX "index_evaluation_dataset_samples_on_dataset_id_and_content_key" ON "evaluation_dataset_samples" ("dataset_id", "content_key") WHERE content_key IS NOT NULL;
INSERT INTO "schema_migrations" (version) VALUES
('20261230100000'),
('20261230090000'),
('20261222090200'),
('20261222090100'),
('20261222090000'),
('20261221090000'),
('20261217090000'),
('20261215100000'),
('20261215090000'),
('20261201090100'),
('20261201090000'),
('20261124090100'),
('20261124090000'),
('20261119090000'),
('20261119071332'),
('20261119071330'),
('20261117090000'),
('20261116112431'),
('20261104090000'),
('20261103120000'),
('20261103090700'),
('20261103090300'),
('20261103090200'),
('20261103090100'),
('20261103090000'),
('20261029100000'),
('20261029090000'),
('20261027082205'),
('20261027082146'),
('20261027082118'),
('20261027082117'),
('20261027082116'),
('20260616000000'),
('20260526115644'),
('20260525134853'),
('20260525133519'),
('20260523080923'),
('20260522000001'),
('20260521000005'),
('20260521000004'),
('20260521000003'),
('20260521000002'),
('20260521000001'),
('20260519000002'),
('20260519000001'),
('20260516212546'),
('20260516185423'),
('20260514000002'),
('20260514000001'),
('20260513143500'),
('20260512110721'),
('20260512110713'),
('20260510120000'),
('20260507091027'),
('20260507091026'),
('20260507091025'),
('20260507091024'),
('20260507091023'),
('20260507091022'),
('20260507091021'),
('20260507091020'),
('20260507091019'),
('20260507091018'),
('20260507091017'),
('20260506143458'),
('20260506133642'),
('20260506000001'),
('20260504140000'),
('20260504130000'),
('20260504120000'),
('20260503170000'),
('20260503160000'),
('20260503140000'),
('20260503133626'),
('20260429112350'),
('20260427135859'),
('20260427000001'),
('20260414120027'),
('20260414120026'),
('20260414120025'),
('20260414120024'),
('20260414120023'),
('20260414120022'),
('20260414120021'),
('20260411074607'),
('20260410145544'),
('20260410145543'),
('20260403000002'),
('20260403000001'),
('20260402000004'),
('20260402000003'),
('20260402000002'),
('20260402000001'),
('20260330160511'),
('20260330154456'),
('20260330145327'),
('20260321000006'),
('20260321000005'),
('20260321000004'),
('20260321000003'),
('20260321000002'),
('20260321000001'),
('20260316160148'),
('20260316160147'),
('20260316160146'),
('20260316160145'),
('20260316160144'),
('20260316000002');

